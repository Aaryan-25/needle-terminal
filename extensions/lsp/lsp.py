# lsp: language servers for Needle. Needle starts this program (the bridge); this program starts a language
# server for each kind of file you open (a setting per ending), and translates between the two:
#   Needle → this: a page was shown, its words changed, it was saved, a command (hover, complete, definition)
#   server → this: errors and warnings (shown as marks), answers to hover / completion / definition
# Everything here is plain Python 3 (no packages). Columns: Needle counts bytes, servers count UTF-16 units.
# HOW THIS FILE FITS: a program extension (the bridge starts it; extension.txt says kind: program). It talks to Needle
# in the bridge's tab-separated lines on stdin/stdout, and to each language server in LSP's JSON messages over the
# server's pipes. Everything waits in one `selector` loop at the bottom, so neither side can block the other.
# needle_in is made non-blocking: reading gives what has arrived, never waits.
import json, os, selectors, shlex, shutil, subprocess, sys, time

sel = selectors.DefaultSelector()
needle_in = sys.stdin.buffer.raw if hasattr(sys.stdin.buffer, "raw") else sys.stdin.buffer
os.set_blocking(needle_in.fileno(), False)

# ------------------------------------------------------------------ talking to Needle
# esc/unesc/send: the bridge's line format (same as the SDKs). log(): a line in Needle's journal.
def esc(w): return str(w).replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")
def unesc(w):
    out, i = [], 0
    while i < len(w):
        if w[i] == "\\" and i + 1 < len(w):
            n = w[i + 1]; out.append("\t" if n == "t" else "\n" if n == "n" else n); i += 2
        else: out.append(w[i]); i += 1
    return "".join(out)
def send(*words): sys.stdout.write("\t".join(esc(w) for w in words) + "\n"); sys.stdout.flush()
def log(text): send("log", text)

# HOW call() WORKS here (different from the SDK): it does NOT wait. It sends "call <id> ..." and remembers `then`
# under that id; when Needle's "reply <id> ..." arrives, from_needle() runs then(words). So everything below is
# written as "ask, and continue in a function when the answer comes".
calls, call_n = {}, [0]
def call(what, *args, then=None):          # ask Needle; `then(words)` gets the reply ("ok", answers…) later
    call_n[0] += 1
    cid = "l%d" % call_n[0]
    calls[cid] = then
    send("call", cid, what, *args)

# ------------------------------------------------------------------ the servers
# to_utf16(): Needle's column (a byte number, from 1) -> LSP's column (UTF-16 units, from 0): take the bytes before it,
# turn them into text, count UTF-16 units. from_utf16(): the reverse. Needed for any non-English letter.
def to_utf16(line, byte_col):              # Needle's column (bytes, from 1) → the server's (UTF-16 units, from 0)
    s = line.encode("utf-8")[:byte_col - 1].decode("utf-8", "ignore")
    return len(s.encode("utf-16-le")) // 2
def from_utf16(line, unit):                # and back
    b = line.encode("utf-16-le")[:unit * 2].decode("utf-16-le", "ignore")
    return len(b.encode("utf-8")) + 1

# HOW A Server WORKS: start the server program in the project folder; watch its output in the selector; send
# "initialize". Messages sent before the server says it's ready are queued; initialized() sends them.
# write(): one LSP message = a "Content-Length: N" header, a blank line, then N bytes of JSON.
# request(): a message with an id, whose answer goes to `then`. notify(): a message with no answer.
class Server:
    def __init__(self, ending, cmd, root):
        self.ending, self.cmd, self.buf, self.next_id, self.waiting = ending, cmd, b"", 0, {}
        self.ready, self.queue, self.versions = False, [], {}
        self.p = subprocess.Popen(shlex.split(cmd), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, cwd=root)
        os.set_blocking(self.p.stdout.fileno(), False)
        sel.register(self.p.stdout, selectors.EVENT_READ, self)
        log("started %s for .%s files (in %s)" % (cmd, ending, root))
        self.request("initialize", {"processId": os.getpid(), "rootUri": "file://" + root,
            "capabilities": {"textDocument": {"publishDiagnostics": {}, "hover": {"contentFormat": ["plaintext"]},
                             "completion": {"completionItem": {"snippetSupport": False}}}},
            "workspaceFolders": [{"uri": "file://" + root, "name": os.path.basename(root)}]},
            lambda r: self.initialized())
    def initialized(self):
        self.notify("initialized", {})
        self.ready = True
        for m in self.queue: self.write(m)
        self.queue = []
    def write(self, msg):
        body = json.dumps(msg).encode("utf-8")
        try:
            self.p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body); self.p.stdin.flush()
        except (BrokenPipeError, OSError): pass
    def send(self, msg):
        if self.ready or msg.get("method") == "initialize": self.write(msg)
        else: self.queue.append(msg)
    def request(self, method, params, then):
        self.next_id += 1
        self.waiting[self.next_id] = then
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params})
    def notify(self, method, params): self.send({"jsonrpc": "2.0", "method": method, "params": params})
    # readable(): read what the server sent (b"" = it ended: forget it). Then cut out every COMPLETE message: find the
    # blank line after the header, read Content-Length, wait until that many bytes are there, parse the JSON, handle it.
    # handle(): a question from the server -> answer "nothing"; an answer -> its waiting `then`; diagnostics -> marks.
    def readable(self):
        try: data = self.p.stdout.read()
        except (BlockingIOError, OSError): data = None
        if data == b"":
            sel.unregister(self.p.stdout); log("the .%s server stopped" % self.ending); servers.pop(self.ending, None); return
        if data: self.buf += data
        while True:
            head_end = self.buf.find(b"\r\n\r\n")
            if head_end < 0: return
            length = 0
            for h in self.buf[:head_end].split(b"\r\n"):
                if h.lower().startswith(b"content-length:"): length = int(h.split(b":")[1])
            if len(self.buf) < head_end + 4 + length: return
            body = self.buf[head_end + 4: head_end + 4 + length]
            self.buf = self.buf[head_end + 4 + length:]
            try: msg = json.loads(body)
            except ValueError: continue
            self.handle(msg)
    def handle(self, msg):
        if "id" in msg and "method" in msg:              # the server asks us something: say "nothing"
            self.write({"jsonrpc": "2.0", "id": msg["id"], "result": None}); return
        if "id" in msg:
            then = self.waiting.pop(msg["id"], None)
            if then: then(msg.get("result"))
            return
        if msg.get("method") == "textDocument/publishDiagnostics": show_problems(msg["params"])

# servers: one per file ending. docs: what this program knows of each open file (its text, when it last changed,
# its version number for the server). settings: values asked from Needle.
servers, docs, settings = {}, {}, {}      # docs: path → {"text": …, "changed": time or None}

# root_of(): the project folder: the nearest folder above the file that has .git, pyproject.toml, package.json ...;
# otherwise the file's own folder. ending(): the file ending, with h -> c, hpp/cc -> cpp, tsx -> ts, jsx -> js.
def root_of(path):
    d = os.path.dirname(path)
    while d and d != "/":
        if any(os.path.exists(os.path.join(d, m)) for m in (".git", "pyproject.toml", "package.json", "Cargo.toml", "go.mod", "compile_commands.json")):
            return d
        d = os.path.dirname(d)
    return os.path.dirname(path)

def ending(path): return {"h": "c", "hpp": "cpp", "cc": "cpp", "tsx": "ts", "jsx": "js"}.get(path.rsplit(".", 1)[-1].lower(), path.rsplit(".", 1)[-1].lower()) if "." in os.path.basename(path) else ""

# server_for(): the server for this file's ending, started if needed: ask Needle for the lsp.<ending> setting; if
# the program isn't installed, say so once; else start it and give it to `then`.
def server_for(path, then):
    e = ending(path)
    if not e: return
    if e in servers: return then(servers[e])
    def got(words):
        cmd = words[1] if len(words) > 1 and words[0] == "ok" else ""
        if not cmd: return
        if not shutil.which(shlex.split(cmd)[0]):
            if e not in settings: log("no server for .%s files: %s isn't installed (setting lsp.%s)" % (e, shlex.split(cmd)[0], e)); settings[e] = False
            return
        if e not in servers: servers[e] = Server(e, cmd, root_of(path))
        then(servers[e])
    call("setting", "lsp." + e, then=got)

# opened(): the first time a file is shown: get its text from Needle and tell its server "didOpen".
def opened(path):
    if not path or path == "(new page)" or path in docs: return
    docs[path] = {"text": None, "changed": None, "version": 1}
    def with_text(words):
        if words[0] != "ok": return
        docs[path]["text"] = words[1] if len(words) > 1 else ""
        server_for(path, lambda s: s.notify("textDocument/didOpen", {"textDocument": {
            "uri": "file://" + path, "languageId": language(path), "version": 1, "text": docs[path]["text"]}}))
    call("text", "doc=" + path, then=with_text)

def language(path):
    return {"py": "python", "c": "c", "cpp": "cpp", "lua": "lua", "go": "go", "rs": "rust", "js": "javascript",
            "ts": "typescript", "sh": "shellscript"}.get(ending(path), ending(path))

# changed(): only notes WHEN it changed. push_changes() (every loop) sends the whole new text to the server once
# typing has paused for lsp.wait seconds, so the server isn't flooded on every letter.
def changed(path):
    if path in docs: docs[path]["changed"] = time.time()

def push_changes():                         # after a pause in typing: the whole text, once
    wait = float(settings.get("wait") or 0.4)
    for path, d in docs.items():
        if d["changed"] and time.time() - d["changed"] >= wait:
            d["changed"] = None
            def with_text(words, path=path):
                if words[0] != "ok": return
                d = docs[path]; d["text"] = words[1] if len(words) > 1 else ""; d["version"] += 1
                s = servers.get(ending(path))
                if s: s.notify("textDocument/didChange", {"textDocument": {"uri": "file://" + path, "version": d["version"]},
                                                          "contentChanges": [{"text": d["text"]}]})
            call("text", "doc=" + path, then=with_text)

# HOW show_problems() WORKS: for one file, clear its old marks, then for each problem the server reported: turn its
# columns into Needle's, underline it (red error, amber warning, blue note), and keep the worst one per line, which
# also gets a dot in the margin and is kept in `problems` for hover.
def show_problems(params):
    path = params["uri"].replace("file://", "", 1)
    d = docs.get(path)
    if not d or d["text"] is None: return
    lines = d["text"].split("\n")
    send("marks-clear", path)
    worst = {}
    for p in params.get("diagnostics", []):
        r = p["range"]; sev = p.get("severity", 1)
        l1, l2 = r["start"]["line"], r["end"]["line"]
        if l1 >= len(lines): continue
        line = lines[l1]
        c1 = from_utf16(line, r["start"]["character"])
        c2 = from_utf16(line, r["end"]["character"]) if l2 == l1 else len(line.encode("utf-8")) + 1
        if c2 <= c1: c2 = c1 + 1
        colour = "#ff5050" if sev == 1 else "#ffb000" if sev == 2 else "#5fa8ff"
        send("mark", path, l1 + 1, c1, c2, "underline", colour)
        if l1 not in worst or sev < worst[l1][0]: worst[l1] = (sev, colour, p.get("message", ""))
    for l, (sev, colour, message) in worst.items():
        send("margin", path, l + 1, colour, "●")
    problems[path] = {l + 1: m for l, (s, c, m) in worst.items()}

problems = {}

# ------------------------------------------------------------------ commands
# at_cursor(): asks Needle for the page's path, then the cursor, then gives `then` the path, line, column, server and
# the line's text. position(): that place in LSP's form.
def at_cursor(then):                        # → path, line (from 1), byte column, the server, the line's text
    def got_path(w):
        path = w[1] if len(w) > 1 and w[0] == "ok" else ""
        if not path: return send("say", "lsp: save the page to a file first")
        def got_cursor(c):
            l, col = int(c[1]), int(c[2])
            s = servers.get(ending(path))
            if not s: return send("say", "lsp: no language server for this file (Ctrl+, → lsp)")
            d = docs.get(path)
            line = (d["text"] or "").split("\n")[l - 1] if d and d["text"] is not None and l - 1 < len((d["text"] or "").split("\n")) else ""
            then(path, l, col, s, line)
        call("cursor", then=got_cursor)
    call("path", then=got_path)

def position(path, l, col, line):
    return {"textDocument": {"uri": "file://" + path}, "position": {"line": l - 1, "character": to_utf16(line, col)}}

# hover (F1): say this line's problem (if any), then ask the server what's under the cursor and show its answer as one
# short line (at most 300 letters).
def hover():
    def go(path, l, col, s, line):
        if path in problems and l in problems[path]: send("say", "lsp: " + problems[path][l])
        def got(r):
            if not r: return
            c = r.get("contents")
            text = c.get("value", "") if isinstance(c, dict) else " ".join(x.get("value", x) if isinstance(x, dict) else x for x in c) if isinstance(c, list) else str(c or "")
            text = " ".join(t for t in text.replace("```", "").split("\n") if t.strip())[:300]
            if text: send("say", text)
        s.request("textDocument/hover", position(path, l, col, line), got)
    at_cursor(go)

# complete (Ctrl+Space): find the part of the word already typed (walking left over letters, digits, _), ask the server,
# keep the suggestions that start with it (no duplicates, at most 200), let you choose on the bottom line, then
# insert only the missing rest.
def complete():
    def go(path, l, col, s, line):
        start = col
        b = line.encode("utf-8")
        while start > 1 and (chr(b[start - 2]).isalnum() or b[start - 2] in b"_"): start -= 1
        typed = b[start - 1:col - 1].decode("utf-8", "ignore")
        def got(r):
            items = r.get("items", []) if isinstance(r, dict) else (r or [])
            labels = []
            for it in items:
                word = it.get("insertText") or it.get("label", "")
                if word and word.startswith(typed) and word not in labels: labels.append(word)
            if not labels: return send("say", "lsp: nothing to complete here")
            labels = labels[:200]
            def chosen(w):
                if w[0] == "ok" and len(w) > 1 and w[1].startswith(typed):
                    call("insert", w[1][len(typed):])
            call("ask", "Complete: ", typed, *labels, then=chosen)
        s.request("textDocument/completion", position(path, l, col, line), got)
    at_cursor(go)

# definition (F12): ask the server where it's defined; open that file, then move the cursor to that line and column.
def definition():
    def go(path, l, col, s, line):
        def got(r):
            if not r: return send("say", "lsp: not found")
            loc = r[0] if isinstance(r, list) else r
            uri = loc.get("uri") or loc.get("targetUri")
            rng = loc.get("range") or loc.get("targetSelectionRange")
            if not uri: return
            target = uri.replace("file://", "", 1)
            tl = rng["start"]["line"] + 1
            def opened_it(w):
                if w[0] != "ok": return send("say", "lsp: can't open " + target + ": " + (w[1] if len(w) > 1 else ""))
                def with_text(t):
                    lines = (t[1] if len(t) > 1 else "").split("\n")
                    c = from_utf16(lines[tl - 1], rng["start"]["character"]) if tl - 1 < len(lines) else 1
                    call("set_cursor", tl, c)
                call("text", then=with_text)
            call("open", target, then=opened_it)
        s.request("textDocument/definition", position(path, l, col, line), got)
    at_cursor(go)

COMMANDS = {"lsp:hover": hover, "lsp:complete": complete, "lsp:definition": definition}

# ------------------------------------------------------------------ start
# START: tell Needle the commands, keys and events wanted, read the wait setting, and open every file already open.
send("command", "lsp:hover", "Says what's under the cursor (and its error, if it has one).")
send("command", "lsp:complete", "Completes the word at the cursor (Tab takes the first).")
send("command", "lsp:definition", "Goes to where the thing under the cursor is defined.")
send("key", "f1", "lsp:hover"); send("key", "ctrl+space", "lsp:complete"); send("key", "f12", "lsp:definition")
send("on", "page.shown"); send("on", "doc.changed"); send("on", "doc.save")
call("setting", "lsp.wait", then=lambda w: settings.__setitem__("wait", w[1] if len(w) > 1 else "0.4"))
call("docs", then=lambda w: [opened(p) for p in w[1:]])

# HOW from_needle() WORKS: read what Needle sent; b"" = Needle closed the pipe: exit. For each whole line: a reply ->
# its waiting function; an event -> opened / changed / tell the server it was saved; run -> the command; setting ->
# remember it, and if a server's command changed, stop that server (it restarts with the new one next time); bye -> exit.
inbuf = b""
def from_needle():
    global inbuf
    try: data = needle_in.read()
    except (BlockingIOError, OSError): data = None
    if data == b"": sys.exit(0)
    if data: inbuf += data
    while b"\n" in inbuf:
        line, inbuf = inbuf.split(b"\n", 1)
        w = [unesc(x) for x in line.decode("utf-8", "replace").split("\t")]
        if w[0] == "reply":
            then = calls.pop(w[1], None)
            if then: then(w[2:])
        elif w[0] == "event":
            if w[1] == "page.shown" and len(w) > 3: opened(w[3])
            elif w[1] == "doc.changed" and len(w) > 2: changed(w[2])
            elif w[1] == "doc.save" and len(w) > 2:
                s = servers.get(ending(w[2]))
                if s: s.notify("textDocument/didSave", {"textDocument": {"uri": "file://" + w[2]}})
        elif w[0] == "run" and w[1] in COMMANDS: COMMANDS[w[1]]()
        elif w[0] == "setting":
            settings[w[1]] = w[2] if len(w) > 2 else ""
            if w[1] in servers: servers.pop(w[1]).p.terminate()
        elif w[0] == "bye": sys.exit(0)

# THE LOOP: wait up to 0.1 s for Needle or any server to say something, handle it, then push pending changes.
sel.register(needle_in, selectors.EVENT_READ, None)
while True:
    for key, _ in sel.select(timeout=0.1):
        if key.data is None: from_needle()
        else: key.data.readable()
    push_changes()
