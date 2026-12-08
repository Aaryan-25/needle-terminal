"""terminal.py: your shell, in a Needle panel.

How it works, in four parts:
  1. the shell runs on a pty (a pretend terminal) that this program holds;
  2. what the shell writes goes into pyte (vendor/pyte, LGPL), which keeps the screen: letters, colours, cursor;
  3. the screen is drawn on a panel as `rect` and `text` ops (one row at a time, runs of the same colours);
  4. keys and typed letters from the panel are turned into the bytes a terminal sends, and written to the pty.
"""
import codecs, collections, copy, fcntl, os, pty, signal, struct, sys, termios, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "vendor"))
import pyte                                           # noqa: E402
from pyte import modes as mo                          # noqa: E402
from needle import ext, NeedleError                   # noqa: E402

PANEL, FULL = "terminal", "full"
DEFAULTS = {"shell": "", "height": 280, "scrollback": 5000, "foreground": "#d8d8d8", "background": "#101014", "cursor": "#e8c060"}
conf = {}                                             # its settings (read once, then kept up to date)


def setting(name):
    if name not in conf:
        try: conf[name] = ext.setting(name)
        except NeedleError: conf[name] = None
        if conf[name] in (None, ""): conf[name] = DEFAULTS[name]
    return conf[name]                      # the panel at the bottom; the overlay over the whole window
PAD = 4                                               # pixels around the letters

# ------------------------------------------------------------------ colours
PALETTE = {                                           # the 16 named colours (pyte's names; "brown" is yellow)
    "black": "#1c1c1c", "red": "#d75f5f", "green": "#87af5f", "brown": "#d7af5f", "blue": "#5f87d7",
    "magenta": "#af87d7", "cyan": "#5fafaf", "white": "#c8c8c8",
    "brightblack": "#6c6c6c", "brightred": "#ff8787", "brightgreen": "#afd787", "brightbrown": "#ffd787",
    "brightblue": "#87afff", "brightmagenta": "#d7afff", "brightcyan": "#87d7d7", "brightwhite": "#ffffff",
}


def colour(name, default, bold=False):
    if name == "default":
        return default
    if bold and name in PALETTE and not name.startswith("bright"):
        name = "bright" + name                         # bold letters in a named colour: its bright one
    if name in PALETTE:
        return PALETTE[name]
    if len(name) == 6:
        return "#" + name                              # 256 colours and true colour come as rrggbb
    return default


# ------------------------------------------------------------------ the screen, with scrollback and the other screen
class Screen(pyte.Screen):
    ALT = (47 << 5, 1047 << 5, 1049 << 5)             # (pyte keeps private modes shifted by 5)

    def __init__(self, columns, lines, send):
        self.history = collections.deque(maxlen=max(0, int(setting("scrollback"))))
        self.alt, self.send = None, send
        super().__init__(columns, lines)

    def write_process_input(self, data):              # the screen answers questions ("where's the cursor?")
        self.send(data.encode())

    def index(self):
        top, bottom = self.margins or pyte.screens.Margins(0, self.lines - 1)
        if self.cursor.y == bottom and top == 0 and self.alt is None and self.history.maxlen:
            self.history.append(self.buffer[0])        # the top line scrolls off: keep it
        super().index()

    # full-screen programs (vim, less, htop) draw on another screen, and leave yours as it was
    def set_mode(self, *modes, **kw):
        if kw.get("private") and self.alt is None and any((m << 5) in self.ALT for m in modes):
            self.alt = (self.buffer, copy.copy(self.cursor))
            self.buffer = collections.defaultdict(lambda: pyte.screens.StaticDefaultDict(self.default_char))
            self.dirty.update(range(self.lines))
        super().set_mode(*modes, **kw)

    def reset_mode(self, *modes, **kw):
        if kw.get("private") and self.alt is not None and any((m << 5) in self.ALT for m in modes):
            self.buffer, self.cursor = self.alt
            self.alt = None
            for y in [y for y in self.buffer if y >= self.lines]:   # (rows left from a bigger size)
                del self.buffer[y]
            self.cursor.y = min(self.cursor.y, self.lines - 1)
            self.cursor.x = min(self.cursor.x, self.columns - 1)
            self.dirty.update(range(self.lines))
        super().reset_mode(*modes, **kw)


# ------------------------------------------------------------------ the shell
class Shell:
    def __init__(self):
        self.fd = self.pid = None
        self.cw, self.lh = 8, 16                       # a letter's width and a line's height (measured)
        self.columns, self.lines = 80, 24
        self.size = (0, 0)                             # the panel's, in pixels
        self.screen = self.stream = None
        self.decoder = None
        self.scrolled = 0                              # lines scrolled back (0 = at the bottom)
        self.drawing = False                           # a frame is on its way
        self.picking = None                            # a mouse drag: ((row, col), (row, col)), rows in the whole history
        self.picked = None
        self.where = None                              # PANEL or FULL: where it's shown now

    def alive(self): return self.fd is not None

    def start(self):
        try:
            self.cw, self.lh = ext.measure("M")
        except (NeedleError, ValueError):
            pass
        shell = str(setting("shell")).strip() or os.environ.get("SHELL") or "/bin/sh"
        try:
            path = ext.path()
        except NeedleError:
            path = None
        folder = os.path.dirname(path) if path else os.path.expanduser("~")
        if not os.path.isdir(folder):
            folder = os.path.expanduser("~")
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("NEEDLE") and k not in ("PYTHONPATH", "LUA_PATH")}
        env.update(TERM="xterm-256color", COLORTERM="truecolor")
        pid, fd = pty.fork()
        if pid == 0:                                   # the child: becomes the shell
            try:
                os.chdir(folder)
                os.execvpe(shell, [shell], env)
            except Exception as e:
                os.write(2, ("couldn't start %s: %s\n" % (shell, e)).encode())
            os._exit(127)
        self.pid, self.fd = pid, fd
        self.screen = Screen(self.columns, self.lines, self.write)
        self.stream = pyte.Stream(self.screen)
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self.scrolled, self.picked = 0, None
        self.resize()
        ext.watch(fd, self.heard)

    def write(self, data):
        if self.fd is None:
            return
        while data:
            try:
                n = os.write(self.fd, data)
            except BlockingIOError:
                time.sleep(0.005); continue
            except OSError:
                return
            data = data[n:]

    def heard(self):
        try:
            data = os.read(self.fd, 65536)
        except OSError:
            data = b""
        if not data:
            return self.ended()
        self.stream.feed(self.decoder.decode(data))
        self.soon()

    def ended(self):
        ext.unwatch(self.fd)
        try: os.close(self.fd)
        except OSError: pass
        try: os.waitpid(self.pid, 0)
        except OSError: pass
        self.fd = self.pid = None
        self.hide()
        ext.say("The shell ended. Ctrl+` starts a new one.")

    # ------------------------------------------------------------------ where it's shown
    def show(self, where):
        if self.where == where:
            return
        self.hide()
        if where == PANEL:
            p = ext.panel(PANEL, "bottom", int(setting("height")))
        else:
            p = ext.overlay(FULL)
        # every key that isn't typing (its own commands' keys excepted), but Ctrl+Shift+… stays Needle's (the
        # manager, settings …) except copy and paste and the page keys
        p.keys("*", "-ctrl+shift+*", "-ctrl+,", "ctrl+shift+c", "ctrl+shift+v", "shift+pageup", "shift+pagedown")
        p.on_size(self.sized)
        p.on_key(self.key)
        p.on_text(lambda t: self.typed(t.encode()))
        p.on_wheel(self.wheel)
        p.on_mouse(self.mouse)
        self.where = where
        self.focus()
        self.soon()

    def hide(self):
        if self.where:
            panel = ext._panels.get(self.where)
            if panel:
                panel.close()
            self.where = None
            try: ext.call("focus")
            except NeedleError: pass

    def focus(self):
        try: ext.call("focus", self.where)
        except NeedleError: pass

    def focused(self):
        try: return bool(ext.call("focused"))
        except NeedleError: return False

    # ------------------------------------------------------------------ size
    def sized(self, w, h):
        self.size = (w, h)
        try:
            self.cw, self.lh = ext.measure("M")
        except (NeedleError, ValueError):
            pass
        self.resize()
        self.soon()

    def resize(self):
        w, h = self.size
        if w <= 0 or h <= 0 or not self.screen:
            return
        columns, lines = max(2, (w - 2 * PAD) // max(1, self.cw)), max(1, (h - 2 * PAD) // max(1, self.lh))
        if (columns, lines) == (self.screen.columns, self.screen.lines):
            return
        sc = self.screen
        if lines < sc.lines:
            # fewer rows: rows go off the top only as far as needed to keep the cursor on screen (into the
            # scrollback); the rest come off the bottom. (pyte's own resize drops them from the top.)
            cut = max(0, sc.cursor.y - (lines - 1))
            for y in range(cut):
                if sc.alt is None and sc.history.maxlen:
                    sc.history.append(sc.buffer[y])
            for y in range(sc.lines):
                if y + cut < sc.lines and y < lines:
                    sc.buffer[y] = sc.buffer[y + cut]
                else:
                    sc.buffer.pop(y, None)
            sc.cursor.y -= cut
            sc.lines = lines
        self.screen.resize(lines, columns)
        self.columns, self.lines = columns, lines
        try:
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", lines, columns, w, h))
        except (OSError, TypeError):
            pass

    # ------------------------------------------------------------------ drawing
    def soon(self):
        if not self.drawing and self.where:
            self.drawing = True
            ext.later(1 / 60, self.draw)               # (output that comes in pieces: drawn once)

    def rows(self):
        """The rows on show now (scrolled back or not), and how many history rows are above the first."""
        s = self.screen
        hist = list(s.history) if self.scrolled else []
        self.scrolled = min(self.scrolled, len(s.history))
        if self.scrolled:
            start = len(hist) - self.scrolled
            rows = hist[start:start + s.lines] + [s.buffer[y] for y in range(max(0, s.lines - self.scrolled))]
            return rows, start
        return [s.buffer[y] for y in range(s.lines)], len(s.history)

    def draw(self):
        self.drawing = False
        if not self.where or not self.screen:
            return
        fg0, bg0 = setting("foreground"), setting("background")
        ops = ["clear " + bg0]
        s = self.screen
        rows, first = self.rows()
        picked = self.picked_range()
        for r, line in enumerate(rows):
            y = PAD + r * self.lh
            run, run_x, run_fg, run_bg = [], 0, None, None

            def flush():
                if not run:
                    return
                text = "".join(run)
                if run_bg == bg0:
                    text = text.rstrip()
                if run_bg != bg0:
                    ops.append("rect %d %d %d %d %s" % (PAD + run_x * self.cw, y, len(run) * self.cw, self.lh, run_bg))
                if text.strip():
                    ops.append("text %d %d %s %s" % (PAD + run_x * self.cw, y, run_fg, text))

            for x in range(s.columns):
                ch = line[x]
                if ch.data == "":                       # the second half of a wide letter
                    flush(); run, run_x = [], x + 1
                    continue
                fg, bg = colour(ch.fg, fg0, ch.bold), colour(ch.bg, bg0)
                if ch.reverse:
                    fg, bg = bg, fg
                if picked and picked[0] <= (first + r, x) < picked[1]:
                    fg, bg = bg0, fg0
                if (fg, bg) != (run_fg, run_bg) or (run and not run[-1].isascii()):
                    flush()
                    run, run_x, run_fg, run_bg = [], x, fg, bg
                run.append(ch.data if ch.data.isprintable() else " ")
            flush()
        if not self.scrolled and not s.cursor.hidden:
            cx, cy = PAD + min(s.cursor.x, s.columns - 1) * self.cw, PAD + s.cursor.y * self.lh
            c = setting("cursor")
            ops.append("rect %d %d %d %d %s" % (cx, cy, self.cw, self.lh, c + "99"))
        if self.scrolled:
            note = "↑ %d lines back (type to go down)" % self.scrolled
            nx = max(PAD, self.size[0] - PAD - len(note) * self.cw)
            ops.append("rect %d %d %d %d %s" % (nx - PAD, 0, len(note) * self.cw + 2 * PAD, self.lh + PAD, "#303038"))
            ops.append("text %d %d %s %s" % (nx, PAD // 2, "#c0c0c0", note))
        panel = ext._panels.get(self.where)
        if panel:
            panel.draw(*ops)

    # ------------------------------------------------------------------ input
    def typed(self, data):
        if self.scrolled:
            self.scrolled = 0
            self.soon()
        self.picked = None
        self.write(data)

    def key(self, keys):
        if keys == "ctrl+shift+c":
            return self.copy()
        if keys in ("ctrl+shift+v", "shift+insert"):
            return self.paste()
        if keys in ("shift+pageup", "shift+pagedown"):
            return self.scroll((1 if keys.endswith("up") else -1) * max(1, self.screen.lines - 1))
        data = bytes_for(keys, self.screen)
        if data:
            self.typed(data)

    def paste(self):
        try:
            text = (ext.call("clipboard") or [""])[0]
        except NeedleError:
            return
        text = text.replace("\r\n", "\r").replace("\n", "\r")
        if (2004 << 5) in self.screen.mode:            # bracketed paste: the shell knows it's pasted, not typed
            text = "\x1b[200~" + text.replace("\x1b", "") + "\x1b[201~"
        self.typed(text.encode())

    def copy(self):
        text = self.picked_text()
        if text:
            ext.call("clipboard", text)
            ext.say("Copied %d letters." % len(text))
        else:
            ext.say("Drag across the terminal to pick what to copy.")

    def scroll(self, n):
        before = self.scrolled
        self.scrolled = max(0, min(len(self.screen.history), self.scrolled + n))
        if self.scrolled != before:
            self.soon()

    def wheel(self, dx, dy):
        if not self.screen:
            return
        steps = int(round(dy * 3)) or (3 if dy > 0 else -3 if dy < 0 else 0)
        if self.screen.alt is not None:                # a full-screen program: the wheel is arrow keys
            self.write((b"\x1bOA" if (mo.DECCKM << 5) in self.screen.mode else b"\x1b[A") * steps if steps > 0 else
                       (b"\x1bOB" if (mo.DECCKM << 5) in self.screen.mode else b"\x1b[B") * -steps)
        else:
            self.scroll(steps)

    # ------------------------------------------------------------------ picking with the mouse
    def cell(self, x, y):
        rows, first = self.rows()
        r = max(0, min(len(rows) - 1, int((y - PAD) // self.lh)))
        c = max(0, min(self.screen.columns, int(round((x - PAD) / self.cw))))
        return first + r, c

    def mouse(self, kind, x, y, button, clicks):
        if not self.screen:
            return
        if kind == "down":
            if not self.focused():
                self.focus()
            self.picking, self.picked = self.cell(x, y), None
            self.soon()
        elif kind == "move" and self.picking:
            self.picked = (self.picking, self.cell(x, y))
            self.soon()
        elif kind == "up":
            if self.picking and self.picked and self.picked[0] == self.picked[1]:
                self.picked = None
            self.picking = None

    def picked_range(self):
        if not self.picked:
            return None
        a, b = sorted(self.picked)
        return (a, b) if a != b else None

    def picked_text(self):
        span = self.picked_range()
        if not span:
            return ""
        s = self.screen
        every = list(s.history) + [s.buffer[y] for y in range(s.lines)]
        out = []
        for r in range(span[0][0], span[1][0] + 1):
            if r >= len(every):
                break
            c1 = span[0][1] if r == span[0][0] else 0
            c2 = span[1][1] if r == span[1][0] else s.columns
            out.append("".join(every[r][x].data for x in range(c1, c2)).rstrip())
        return "\n".join(out)


# ------------------------------------------------------------------ keys → what a terminal sends
CSI_LETTER = {"up": "A", "down": "B", "right": "C", "left": "D", "home": "H", "end": "F"}
CSI_TILDE = {"insert": 2, "delete": 3, "pageup": 5, "pagedown": 6,
             "f5": 15, "f6": 17, "f7": 18, "f8": 19, "f9": 20, "f10": 21, "f11": 23, "f12": 24}
SS3 = {"f1": "P", "f2": "Q", "f3": "R", "f4": "S"}
CTRL_SIGNS = {"space": 0, "2": 0, "@": 0, "[": 27, "3": 27, "\\": 28, "4": 28, "]": 29, "5": 29,
              "6": 30, "^": 30, "/": 31, "-": 31, "7": 31, "8": 127}


def bytes_for(keys, screen):
    parts = keys.split("+")
    base = parts[-1] if parts[-1] else "+"            # ("ctrl++" is the + key)
    mods = set(parts[:-1])
    ctrl, alt, shift = "ctrl" in mods, "alt" in mods, "shift" in mods
    m = 1 + (1 if shift else 0) + (2 if alt else 0) + (4 if ctrl else 0)   # xterm's modifier number
    if base.startswith("keypad-"):
        rest = base[7:]
        if rest in ("enter",):
            base = "return"
        elif len(rest) == 1:
            return (("\x1b" if alt else "") + rest).encode()
        elif rest == "period":
            return b"."
    if base in ("return", "enter"):
        return b"\x1b\r" if alt else b"\r"
    if base == "backspace":
        return b"\x1b\x7f" if alt else b"\x08" if ctrl else b"\x7f"
    if base == "tab":
        return b"\x1b[Z" if shift else b"\t"
    if base == "escape":
        return b"\x1b"
    if base in CSI_LETTER:
        if m > 1:
            return ("\x1b[1;%d%s" % (m, CSI_LETTER[base])).encode()
        app = (mo.DECCKM << 5) in screen.mode           # "application cursor keys" (vim, less ask for them)
        return ("\x1bO" if app else "\x1b[").encode() + CSI_LETTER[base].encode()
    if base in CSI_TILDE:
        return ("\x1b[%d%s~" % (CSI_TILDE[base], ";%d" % m if m > 1 else "")).encode()
    if base in SS3:
        return ("\x1b[1;%d%s" % (m, SS3[base]) if m > 1 else "\x1bO" + SS3[base]).encode()
    if ctrl:
        if len(base) == 1 and base.isalpha() and base.isascii():
            out = bytes([ord(base.lower()) & 31])
        elif base in CTRL_SIGNS:
            out = bytes([CTRL_SIGNS[base]])
        else:
            return b""
        return (b"\x1b" if alt else b"") + out
    if alt:
        letter = "space" == base and " " or base
        if len(letter) == 1:
            return ("\x1b" + (letter.upper() if shift else letter)).encode()
    return b""


# ------------------------------------------------------------------ commands
shell = Shell()


@ext.command("toggle", "The terminal: opens it at the bottom (starting your shell); from the page, goes to it; from it, back to the page.", key="ctrl+`")
def toggle():
    if not shell.alive():
        shell.start()
        shell.show(PANEL)
    elif not shell.where:
        shell.show(PANEL)
    elif shell.where == FULL:                          # over the whole window: back to the panel, and the page
        shell.show(PANEL)
        ext.call("focus")
    elif shell.focused():
        ext.call("focus")
    else:
        shell.focus()


@ext.command("full", "The terminal over the whole window, or back to the panel at the bottom.", key="ctrl+shift+`")
def full():
    if not shell.alive():
        shell.start()
    shell.show(PANEL if shell.where == FULL else FULL)


@ext.command("hide", "Hides the terminal (your shell keeps running: Ctrl+` brings it back).")
def hide():
    shell.hide()


@ext.command("new", "Ends the shell and starts a new one.")
def new():
    if shell.alive():
        os.kill(shell.pid, signal.SIGHUP)
        shell.ended()
    shell.start()
    shell.show(PANEL)


@ext.setting_changed
def changed(name, value):
    name = name.split(".")[-1]
    conf.pop(name, None)
    if name == "height" and shell.where == PANEL:
        ext.panel(PANEL, "bottom", int(setting("height")))
    elif name == "scrollback" and shell.screen:
        shell.screen.history = collections.deque(shell.screen.history, maxlen=max(0, int(value)))
    shell.soon()


def bye(*_):
    if shell.pid:
        try: os.kill(shell.pid, signal.SIGHUP)
        except OSError: pass


signal.signal(signal.SIGTERM, lambda *a: (bye(), sys.exit(0)))
try:
    ext.run()
finally:
    bye()
