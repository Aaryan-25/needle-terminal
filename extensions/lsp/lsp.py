# lsp: language servers for Needle. Needle starts this program (the bridge); this program starts a language
# server for each kind of file you open (a setting per ending), and translates between the two:
#   Needle → this: a page was shown, its words changed, it was saved, a command (hover, complete, definition)
#   server → this: errors and warnings (shown as marks), answers to hover / completion / definition
# Everything here is plain Python 3 (no packages). Columns: Needle counts bytes, servers count UTF-16 units.
import json, os, selectors, shlex, shutil, subprocess, sys, time

sel = selectors.DefaultSelector()
needle_in = sys.stdin.buffer.raw if hasattr(sys.stdin.buffer, "raw") else sys.stdin.buffer
os.set_blocking(needle_in.fileno(), False)

# ------------------------------------------------------------------ talking to Needle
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

calls, call_n = {}, [0]
def call(what, *args, then=None):          # ask Needle; `then(words)` gets the reply ("ok", answers…) later
    call_n[0] += 1
    cid = "l%d" % call_n[0]
    calls[cid] = then
    send("call", cid, what, *args)

# ------------------------------------------------------------------ the servers
def to_utf16(line, byte_col):              # Needle's column (bytes, from 1) → the server's (UTF-16 units, from 0)
    s = line.encode("utf-8")[:byte_col - 1].decode("utf-8", "ignore")
    return len(s.encode("utf-16-le")) // 2
def from_utf16(line, unit):                # and back
    b = line.encode("utf-16-le")[:unit * 2].decode("utf-16-le", "ignore")
    return len(b.encode("utf-8")) + 1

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

servers, docs, settings = {}, {}, {}      # docs: path → {"text": …, "changed": time or None}

def root_of(path):
    d = os.path.dirname(path)
    while d and d != "/":
        if any(os.path.exists(os.path.join(d, m)) for m in (".git", "pyproject.toml", "package.json", "Cargo.toml", "go.mod", "compile_commands.json")):
            return d
        d = os.path.dirname(d)
    return os.path.dirname(path)

def ending(path): return {"h": "c", "hpp": "cpp", "cc": "cpp", "tsx": "ts", "jsx": "js"}.get(path.rsplit(".", 1)[-1].lower(), path.rsplit(".", 1)[-1].lower()) if "." in os.path.basename(path) else ""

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
send("command", "lsp:hover", "Says what's under the cursor (and its error, if it has one).")
send("command", "lsp:complete", "Completes the word at the cursor (Tab takes the first).")
send("command", "lsp:definition", "Goes to where the thing under the cursor is defined.")
send("key", "f1", "lsp:hover"); send("key", "ctrl+space", "lsp:complete"); send("key", "f12", "lsp:definition")
send("on", "page.shown"); send("on", "doc.changed"); send("on", "doc.save")
call("setting", "lsp.wait", then=lambda w: settings.__setitem__("wait", w[1] if len(w) > 1 else "0.4"))
call("docs", then=lambda w: [opened(p) for p in w[1:]])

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

sel.register(needle_in, selectors.EVENT_READ, None)
while True:
    for key, _ in sel.select(timeout=0.1):
        if key.data is None: from_needle()
        else: key.data.readable()
    push_changes()
