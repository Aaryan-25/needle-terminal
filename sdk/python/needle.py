"""needle.py: write a Needle extension in Python, with the same names as Lua's.

    from needle import ext

    @ext.command("hello", "Says hello.", key="ctrl+alt+h")
    def hello():
        ext.say("Hello from " + ext.name + ", on " + (ext.path() or "a new page"))

    @ext.on("doc.save")
    def saved(doc, path):
        ext.log("saved " + path)

    ext.run()

Needle starts your program (extension.txt: `kind: program`, `run: python3 -u main.py`) and finds this file for
you (NEEDLE_SDK). Everything here is the bridge's line protocol underneath (docs/EXTENSIONS.md, "Program
extensions and the bridge"), so you never write a TAB, an escape or a call id yourself.

The pieces, all on `ext`:
  ext.name, ext.data                       your extension's name; your own data folder (keep files there)
  ext.say(words) · ext.log(words)          the bottom line · the journal
  @ext.command(name, about, key=None)      a command ("name" becomes "<ext>:name"); key binds it
  ext.key(keys, command)                   a key for any command
  @ext.on(point)                           hear a touch point: fn(*args)
  @ext.before(point)                       fn(*args) → ext.STOP (or (ext.STOP, answer)) to stop it, else nothing
  @ext.replace(point)                      fn(*args) → ext.ORIGINAL (do the usual), or what to answer instead
  @ext.action(name, about)                 a touch point of your own: fn(*args) → answers
  ext.signal(name, about) · ext.emit(name, *args)
  ext.setting(name) → value                one of your settings (written in extension.txt), as a Python value
  ext.set(name, value)                     change one of your settings
  @ext.setting_changed                     fn(name, value), when you (or the user) change one
  ext.call(what, *args) → [answers]        any bridge call; raises NeedleError with Needle's reason
  ext.text(doc=None) · ext.path() · ext.cursor() → (line, col) · ext.selection() · ext.docs()
  ext.insert(text) · ext.select(l1, c1, l2, c2) · ext.remove(l1, c1, l2, c2) · ext.set_cursor(l, c)
  ext.open(path) · ext.save() · ext.run_command(name, *args) · ext.measure(words) → (width, line height)
  ext.ask(question, text="", choices=()) → the answer, or None if they cancelled
  ext.mark(doc, line, c1, c2, how="underline", colour="#ff5050") · ext.margin(doc, line, colour, words)
  ext.clear_marks(doc) · ext.line_look(doc, line, [(c1, c2, colour), …]) · ext.cursor_look(shape, colour=None)
  p = ext.panel(name, side="right", size=300)   (or ext.overlay(name))
      p.draw(*ops) ("clear #000", "rect 0 0 10 10 #fff", "text 4 4 #fff hi", "picture …", "pixels …")
      p.keys(*keys) · p.close() · @p.on_size(w, h) · @p.on_mouse(kind, x, y, button, clicks)
      @p.on_wheel(dx, dy) · @p.on_key(keys) · @p.on_text(letters)
  ext.every(seconds, fn) · ext.later(seconds, fn)   timers, while ext.run() runs
  ext.watch(file_object, fn)               fn() when a file or pipe of yours has something to read (or a fd)
  ext.unwatch(file_object)                 stop
  ext.fields("c=3 kind=insert text=hi") → {"c": 3, "kind": "insert", "text": "hi"}   (a change, as Needle sends it)
  ext.run()                                the loop: call it last
Documents are named by their path ("" or None is the page shown).
"""
# HOW THIS FILE FITS: a Python program extension does `from needle import ext` (the bridge puts sdk/python on
# PYTHONPATH). Everything here is the bridge's line language (extensions/bridge/init.lua), in Python. It is the
# twin of sdk/lua/needle_sdk.lua: same names, same behaviour.
import os, select, selectors, sys, time

__all__ = ["ext", "NeedleError"]


class NeedleError(Exception):
    """Needle refused a call; the message is its reason."""


# _esc(): backslash first, then tab and line break (the bridge's escaping). _unesc(): reads it back in ONE pass,
# so "\\" followed by "n" is never mistaken for a line break.
def _esc(w):
    return str(w).replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")


def _unesc(w):
    out, i = [], 0
    while i < len(w):
        if w[i] == "\\" and i + 1 < len(w):
            n = w[i + 1]
            out.append("\t" if n == "t" else "\n" if n == "n" else n)
            i += 2
        else:
            out.append(w[i])
            i += 1
    return "".join(out)


# _value(): tries true/false, then a whole number, then a decimal number; otherwise keeps the text.
# _word(): Python values into Needle's words (None becomes empty).
def _value(v):
    """Needle's words → Python values: true/false, numbers, else the words."""
    if v == "true": return True
    if v == "false": return False
    try: return int(v)
    except ValueError: pass
    try: return float(v)
    except ValueError: return v


def _word(v):
    if v is True: return "true"
    if v is False: return "false"
    if v is None: return ""
    return str(v)


# _Panel: remembers its name; draw/keys/close send lines. The on_size/on_mouse/... decorators store the function
# in handlers, and _handle() calls it when Needle sends the matching "panel-..." line.
class _Panel:
    def __init__(self, ext, name, overlay):
        self.ext, self.name, self.overlay = ext, name, overlay
        self.handlers = {}
    def draw(self, *ops): self.ext._send("draw", self.name, *ops)
    def keys(self, *keys): self.ext._send("panel-keys", self.name, *keys)
    def close(self):
        self.ext._send("overlay-close" if self.overlay else "panel-close", self.name)
        self.ext._panels.pop(self.name, None)
    def _on(kind):
        def register(self, fn):
            self.handlers[kind] = fn
            return fn
        return register
    on_size, on_mouse, on_wheel, on_key, on_text = _on("size"), _on("mouse"), _on("wheel"), _on("key"), _on("text")


# _Ext: the one `ext` object. In __init__: its name and data folder from the environment the bridge sets; tables of
# the functions it registers; and Needle's input made NON-blocking and watched by a "selector", so run() can wait
# for Needle, files and timers all at once.
class _Ext:
    STOP = "stop"
    ORIGINAL = "original"

    def __init__(self):
        self.name = os.environ.get("NEEDLE_EXTENSION", "extension")
        self.data = os.environ.get("NEEDLE_DATA", ".")
        self._commands, self._on, self._before, self._replace, self._actions = {}, {}, {}, {}, {}
        self._setting_changed, self._panels, self._timers, self._watches = [], {}, [], {}
        self._buf, self._queue, self._ids = b"", [], 0
        self._in = sys.stdin.buffer.raw if hasattr(sys.stdin.buffer, "raw") else sys.stdin.buffer
        os.set_blocking(self._in.fileno(), False)
        self._sel = selectors.DefaultSelector()
        self._sel.register(self._in, selectors.EVENT_READ, None)

    # ------------------------------------------------------------------ the line protocol
    # _send(): one line, flushed at once (otherwise Python keeps it in a buffer and Needle waits).
    # _read(): more bytes from Needle (waits first if block); b"" means Needle closed the pipe.
    # _lines(): takes whole lines off the front of the buffer, one at a time, split into unescaped words.
    def _send(self, *words):
        sys.stdout.write("\t".join(_esc(w) for w in words) + "\n")
        sys.stdout.flush()

    def _read(self, block):
        """More bytes from Needle (waiting for them if block). False when Needle has gone."""
        if block:
            select.select([self._in], [], [])
        try:
            data = self._in.read()
        except (BlockingIOError, OSError):
            return True
        if data == b"":
            return False
        if data:
            self._buf += data
        return True

    def _lines(self):
        while b"\n" in self._buf:
            line, self._buf = self._buf.split(b"\n", 1)
            yield [_unesc(w) for w in line.decode("utf-8", "replace").split("\t")]

    # HOW call() WORKS: send "call <id> <what> <args>", then read until "reply <id>" arrives; other lines are queued for
    # run(). "ok" -> the answers (a list); otherwise NeedleError with Needle's reason.
    def call(self, what, *args):
        """Ask Needle; wait for its answer (other lines wait their turn). → list of answers."""
        self._ids += 1
        cid = "py%d" % self._ids
        self._send("call", cid, what, *[_word(a) for a in args])
        while True:
            for w in self._lines():
                if w[0] == "reply" and len(w) > 2 and w[1] == cid:
                    if w[2] == "ok": return w[3:]
                    raise NeedleError(" ".join(w[3:]) or what + " was refused")
                self._queue.append(w)
            if not self._read(True):
                raise NeedleError("Needle went away")

    # ------------------------------------------------------------------ what an extension says
    def say(self, words): self._send("say", words)
    def log(self, words): self._send("log", words)

    def command(self, name, about, key=None):
        full = name if ":" in name else self.name + ":" + name
        def register(fn):
            self._commands[full] = fn
            self._send("command", full, about)
            if key: self._send("key", key, full)
            return fn
        return register

    def key(self, keys, command): self._send("key", keys, command)

    def on(self, point):
        def register(fn):
            self._on.setdefault(point, []).append(fn)
            if len(self._on[point]) == 1: self._send("on", point)
            return fn
        return register

    def before(self, point):
        def register(fn):
            self._before[point] = fn
            self._send("before", point)
            return fn
        return register

    def replace(self, point):
        def register(fn):
            self._replace[point] = fn
            self._send("replace", point)
            return fn
        return register

    def action(self, name, about):
        def register(fn):
            self._actions[name] = fn
            self._send("action", name, about)
            return fn
        return register

    def signal(self, name, about): self._send("signal", name, about)
    def emit(self, name, *args): self._send("emit", name, *[_word(a) for a in args])

    def setting(self, name):
        r = self.call("setting", name if "." in name else self.name + "." + name)
        return _value(r[0]) if r else None
    def set(self, name, value): self.call("set", name if "." in name else self.name + "." + name, _word(value))
    def setting_changed(self, fn):
        self._setting_changed.append(fn)
        return fn

    # ------------------------------------------------------------------ the page and documents
    def _doc(self, doc): return ["doc=" + doc] if doc else []
    def text(self, doc=None): return (self.call("text", *self._doc(doc)) or [""])[0]
    def path(self): return (self.call("path") or [""])[0] or None
    def cursor(self):
        r = self.call("cursor")
        return int(r[0]), int(r[1])
    def selection(self): return (self.call("selection") or [""])[0]
    def docs(self): return self.call("docs")
    def insert(self, text, doc=None): self.call("insert", *self._doc(doc), text)
    def select(self, l1, c1, l2, c2, doc=None): self.call("select", *self._doc(doc), l1, c1, l2, c2)
    def remove(self, l1, c1, l2, c2, doc=None): self.call("remove", *self._doc(doc), l1, c1, l2, c2)
    def set_cursor(self, l, c, doc=None): self.call("set_cursor", *self._doc(doc), l, c)
    def open(self, path): self.call("open", path)
    def save(self, doc=None): self.call("save", *self._doc(doc))
    def run_command(self, name, *args): return self.call("command", name, *[_word(a) for a in args])
    def measure(self, words):
        r = self.call("measure", words)
        return int(r[0]), int(r[1])
    def ask(self, question, text="", choices=()):
        try: return (self.call("ask", question, text, *choices) or [""])[0]
        except NeedleError: return None

    # marks and looks
    def mark(self, doc, line, c1, c2, how="underline", colour="#ff5050"): self._send("mark", doc or "", line, c1, c2, how, colour)
    def margin(self, doc, line, colour, words): self._send("margin", doc or "", line, colour, words)
    def clear_marks(self, doc): self._send("marks-clear", doc or "")
    def line_look(self, doc, line, parts):
        words = []
        for c1, c2, colour in parts: words += [c1, c2, colour]
        self._send("line-look", doc or "", line, *words)
    def cursor_look(self, shape, colour=None): self._send("cursor-look", shape, *([colour] if colour else []))

    # panels and overlays
    def panel(self, name, side="right", size=300):
        p = self._panels.get(name) or _Panel(self, name, False)
        self._panels[name] = p
        self._send("panel", name, side, size)
        return p
    def overlay(self, name):
        p = self._panels.get(name) or _Panel(self, name, True)
        self._panels[name] = p
        self._send("overlay", name)
        return p

    # ------------------------------------------------------------------ time and other files
    # Timers: [when, repeat-every (None = once), fn]. watch(): another file (e.g. a socket) whose readiness calls fn.
    def every(self, seconds, fn): self._timers.append([time.time() + seconds, seconds, fn])
    def later(self, seconds, fn): self._timers.append([time.time() + seconds, None, fn])
    def watch(self, file, fn):
        self._watches[file] = fn
        self._sel.register(file, selectors.EVENT_READ, fn)
    def unwatch(self, file):
        if self._watches.pop(file, None) is not None: self._sel.unregister(file)

    # fields(): "k=v k=v" (a table from the bridge) into a dict. (See the bug note in the bug list: the order of the
    # three replace() calls can change a real backslash followed by s or n.)
    @staticmethod
    def fields(word):
        out = {}
        for part in word.split(" "):
            if "=" in part:
                k, v = part.split("=", 1)
                v = v.replace("\\s", " ").replace("\\n", "\n").replace("\\\\", "\\")
                out[k] = _value(v)
        return out

    # ------------------------------------------------------------------ the loop
    # HOW _handle() WORKS (one line from Needle): run -> the command; event -> every listener; ask before -> STOP (or a
    # tuple starting with STOP) answers "stop" + the rest, else "go"; ask replace -> None/ORIGINAL answers "original",
    # else "done" + the answers; ask do -> "done" + answers; setting -> listeners; panel-x -> that panel's handler;
    # bye -> exit. Any error is logged, and if Needle was asking it still gets an answer, so it never waits.
    def _handle(self, w):
        kind = w[0]
        try:
            if kind == "run" and len(w) > 1 and w[1] in self._commands:
                self._commands[w[1]](*w[2:])
            elif kind == "event" and len(w) > 1:
                for fn in self._on.get(w[1], []): fn(*w[2:])
            elif kind == "ask" and len(w) > 3:
                aid, how, point, args = w[1], w[2], w[3], w[4:]
                if how == "before":
                    r = self._before[point](*args) if point in self._before else None
                    if r == self.STOP or (isinstance(r, tuple) and r and r[0] == self.STOP):
                        extra = [_word(x) for x in r[1:]] if isinstance(r, tuple) else []
                        self._send("answer", aid, "stop", *extra)
                    else:
                        self._send("answer", aid, "go")
                elif how == "replace":
                    r = self._replace[point](*args) if point in self._replace else self.ORIGINAL
                    if r is None or r == self.ORIGINAL: self._send("answer", aid, "original")   # (nothing: the usual way)
                    else: self._send("answer", aid, "done", *([_word(x) for x in r] if isinstance(r, (list, tuple)) else [_word(r)]))
                elif how == "do":
                    r = self._actions[point](*args) if point in self._actions else None
                    self._send("answer", aid, "done", *([_word(x) for x in r] if isinstance(r, (list, tuple)) else ([] if r is None else [_word(r)])))
            elif kind == "setting" and len(w) > 1:
                for fn in self._setting_changed: fn(w[1], _value(w[2]) if len(w) > 2 else "")
            elif kind.startswith("panel-") and len(w) > 1 and w[1] in self._panels:
                h = self._panels[w[1]].handlers
                what = kind[6:]
                if what == "size" and "size" in h: h["size"](int(w[2]), int(w[3]))
                elif what == "mouse" and "mouse" in h: h["mouse"](w[2], float(w[3]), float(w[4]), int(w[5] or 0), int(w[6] or 0))
                elif what == "wheel" and "wheel" in h: h["wheel"](float(w[2]), float(w[3]))
                elif what == "key" and "key" in h: h["key"](w[2])
                elif what == "text" and "text" in h: h["text"](w[2])
            elif kind == "bye":
                sys.exit(0)
        except NeedleError as e:
            self.log("%s: %s" % (" ".join(w[:2]), e))
        except SystemExit:
            raise
        except Exception as e:
            import traceback
            sys.stderr.write(traceback.format_exc())
            self.log("%s failed: %s" % (" ".join(w[:2]), e))
            if kind == "ask" and len(w) > 2:
                self._send("answer", w[1], "go" if w[2] == "before" else "original")

    # HOW run() WORKS: forever: handle queued lines, then new whole lines, then run due timers (repeating ones get
    # their next time), then wait (at most until the next timer, at most 1 s) for Needle or a watched file.
    def run(self):
        """Hear Needle until it says bye (or goes away). Call it last."""
        while True:
            while self._queue: self._handle(self._queue.pop(0))
            for w in self._lines(): self._handle(w)
            now = time.time()
            due = [t for t in self._timers if t[0] <= now]
            for t in due:
                if t[1]: t[0] = now + t[1]
                else: self._timers.remove(t)
                try: t[2]()
                except Exception as e: self.log("a timer failed: %s" % e)
            wait = min([t[0] for t in self._timers], default=now + 1) - time.time()
            for key, _ in self._sel.select(max(0, min(wait, 1))):
                if key.data is None:
                    if not self._read(False): sys.exit(0)
                else:
                    try: key.data()
                    except Exception as e: self.log("a watch failed: %s" % e)


ext = _Ext()
