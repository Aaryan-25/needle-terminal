# netsurf: NetSurf (netsurf-fb) in a Needle panel.
# NetSurf's framebuffer version can draw into a VNC screen: this program starts it that way (on this computer
# only), reads its screen with a small VNC client (raw pixels), writes each picture to its data folder and
# tells Needle to show it; clicks, the wheel and keys in the panel go back to NetSurf as VNC events.
# NetSurf's own log (-v) says every address it loads: each one goes in Needle's journal.
# HOW THIS FILE FITS: a program extension (the bridge starts it). Two conversations at once, in one selector loop:
# with Needle (tab-separated lines on stdin/stdout) and with NetSurf (its log on a pipe, its screen over VNC on a
# local network port). Pictures go to Needle as files in this extension's data folder (NEEDLE_DATA).
import os, re, selectors, shutil, socket, struct, subprocess, sys, time

sel = selectors.DefaultSelector()
needle_in = sys.stdin.buffer.raw if hasattr(sys.stdin.buffer, "raw") else sys.stdin.buffer
os.set_blocking(needle_in.fileno(), False)
DATA = os.environ.get("NEEDLE_DATA", "/tmp")

# The bridge's line format, and call() that doesn't wait (the answer goes to `then` later, like in lsp.py).
def esc(w): return str(w).replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")
def unesc(w):
    out, i = [], 0
    while i < len(w):
        if w[i] == "\\" and i + 1 < len(w):
            n = w[i + 1]; out.append("\t" if n == "t" else "\n" if n == "n" else n); i += 2
        else: out.append(w[i]); i += 1
    return "".join(out)
def send(*words): sys.stdout.write("\t".join(esc(w) for w in words) + "\n"); sys.stdout.flush()
calls, call_n = {}, [0]
def call(what, *args, then=None):
    call_n[0] += 1; cid = "n%d" % call_n[0]; calls[cid] = then; send("call", cid, what, *args)

# cfg: settings (asked from Needle at start, updated when they change). state: the panel's size, whether it's shown,
# and the address shown now.
cfg = {"home": "about:welcome", "width": 640, "fps": 12}
state = {"w": 0, "h": 0, "shown": False, "url": None}

# ------------------------------------------------------------------ NetSurf and its VNC screen
# HOW A Browser STARTS: run netsurf-fb drawing into a VNC screen of the panel's size, with its log (-v) on a pipe.
# read_log(): each log line is checked: the VNC port it picked (then connect to it), every address it fetches (to the
# journal), the address it navigated to (remembered).
class Browser:
    def __init__(self, url, w, h):
        self.url, self.w, self.h = url, w, h
        self.p = subprocess.Popen(["netsurf-fb", "-v", "-f", "vnc", "-b", "32", "-w", str(w), "-h", str(h), url],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        os.set_blocking(self.p.stdout.fileno(), False)
        sel.register(self.p.stdout, selectors.EVENT_READ, ("log", self))
        self.logbuf, self.sock, self.inbuf, self.fb = b"", None, b"", None
        self.port, self.stage, self.dirty, self.last_frame, self.frame_n, self.buttons = None, "none", False, 0, 0, 0
        send("log", "starting NetSurf at " + url)
    def read_log(self):
        try: data = self.p.stdout.read()
        except (BlockingIOError, OSError): data = None
        if data == b"":
            sel.unregister(self.p.stdout); send("say", "NetSurf stopped"); return
        if not data: return
        self.logbuf += data
        while b"\n" in self.logbuf:
            line, self.logbuf = self.logbuf.split(b"\n", 1)
            text = line.decode("utf-8", "replace")
            m = re.search(r"selected TCP port (\d+)", text)
            if m and not self.port: self.port = int(m.group(1)); self.connect()
            m = re.search(r"content__init: url (\S+)", text)
            if m and not m.group(1).startswith("resource:"): send("log", "NetSurf fetches " + m.group(1))
            m = re.search(r"browser_window_navigate: bw \S+ url (\S+)", text)
            if m: state["url"] = m.group(1)
    # connect(): try for up to ~10 s to reach NetSurf's VNC port on this computer, then read it without waiting.
    # out(): send bytes to VNC (if the socket is busy, send them waiting just this once).
    # need(n): take n bytes from what VNC sent, or None if not all there yet.
    # read_vnc(): read what came, then run step() as long as it can make progress.
    def connect(self):
        for _ in range(50):
            try: self.sock = socket.create_connection(("127.0.0.1", self.port), timeout=0.2); break
            except OSError: time.sleep(0.05)
        if not self.sock: return send("say", "netsurf: couldn't reach NetSurf's screen")
        self.sock.settimeout(None); self.sock.setblocking(False)
        sel.register(self.sock, selectors.EVENT_READ, ("vnc", self))
        self.stage = "version"
    def out(self, b):
        try: self.sock.sendall(b)
        except (BlockingIOError, OSError):
            try: self.sock.setblocking(True); self.sock.sendall(b); self.sock.setblocking(False)
            except OSError: pass
    def need(self, n):
        if len(self.inbuf) < n: return None
        d, self.inbuf = self.inbuf[:n], self.inbuf[n:]; return d
    def read_vnc(self):
        try: data = self.sock.recv(1 << 20)
        except (BlockingIOError, OSError): return
        if not data: sel.unregister(self.sock); return
        self.inbuf += data
        while self.step(): pass
    # HOW step() WORKS (the VNC "RFB" protocol, one stage at a time; returning False means "wait for more bytes"):
    # version -> answer 3.8; security -> choose "none" (a password is refused); result -> say "shared";
    # init -> read the screen size, make an empty picture of it, ask for 32-bit R G B X pixels and the "raw" encoding,
    # and ask for the first full picture; run -> handle the server's messages: a screen update (copy each rectangle's
    # rows into the picture, then ask for the next update), a colour map, a bell or clipboard text (skipped).
    # An update is only used once ALL its bytes have arrived.
    def step(self):                                  # the RFB protocol, as a small state machine
        if self.stage == "version":
            if self.need(12) is None: return False
            self.out(b"RFB 003.008\n"); self.stage = "security"; return True
        if self.stage == "security":
            if len(self.inbuf) < 1: return False
            n = self.inbuf[0]
            if len(self.inbuf) < 1 + n: return False
            types = self.inbuf[1:1 + n]; self.inbuf = self.inbuf[1 + n:]
            if 1 not in types: send("say", "netsurf: its screen wants a password"); return False
            self.out(b"\x01"); self.stage = "result"; return True
        if self.stage == "result":
            if self.need(4) is None: return False
            self.out(b"\x01"); self.stage = "init"; return True          # ClientInit: shared
        if self.stage == "init":
            if len(self.inbuf) < 24: return False
            w, h = struct.unpack(">HH", self.inbuf[:4]); nl = struct.unpack(">I", self.inbuf[20:24])[0]
            if len(self.inbuf) < 24 + nl: return False
            self.inbuf = self.inbuf[24 + nl:]
            self.fw, self.fh = w, h
            self.fb = bytearray(w * h * 4)
            # 32 bits a pixel, little-endian, true colour: red at bit 0, green 8, blue 16 → bytes R G B X
            self.out(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 0, 8, 16))
            self.out(struct.pack(">BxHi", 2, 1, 0))                    # encodings: raw only
            self.request(False); self.stage = "run"; return True
        if self.stage == "run":
            if len(self.inbuf) < 1: return False
            kind = self.inbuf[0]
            if kind == 0:                                               # FramebufferUpdate
                if len(self.inbuf) < 4: return False
                n = struct.unpack(">H", self.inbuf[2:4])[0]
                pos, rects = 4, []
                for _ in range(n):
                    if len(self.inbuf) < pos + 12: return False
                    x, y, w, h, enc = struct.unpack(">HHHHi", self.inbuf[pos:pos + 12])
                    if enc != 0: send("log", "netsurf: unexpected encoding %d" % enc); self.inbuf = b""; return False
                    size = w * h * 4
                    if len(self.inbuf) < pos + 12 + size: return False
                    rects.append((x, y, w, h, pos + 12)); pos += 12 + size
                for x, y, w, h, at in rects:
                    for row in range(h):
                        src = at + row * w * 4
                        dst = ((y + row) * self.fw + x) * 4
                        self.fb[dst:dst + w * 4] = self.inbuf[src:src + w * 4]
                self.inbuf = self.inbuf[pos:]
                self.dirty = True
                self.request(True); return True
            if kind == 1:                                               # colour map: not used
                if len(self.inbuf) < 6: return False
                n = struct.unpack(">H", self.inbuf[4:6])[0]
                if len(self.inbuf) < 6 + 6 * n: return False
                self.inbuf = self.inbuf[6 + 6 * n:]; return True
            if kind == 2: self.inbuf = self.inbuf[1:]; return True    # bell
            if kind == 3:                                               # cut text
                if len(self.inbuf) < 8: return False
                n = struct.unpack(">I", self.inbuf[4:8])[0]
                if len(self.inbuf) < 8 + n: return False
                self.inbuf = self.inbuf[8 + n:]; return True
            self.inbuf = b""; return False
        return False
    # request(): ask for the next screen picture (incremental = only what changed).
    # show(): at most fps times a second and only if something changed: write the picture as a PPM file (dropping the X
    # byte of each pixel), tell Needle to draw it in the "web" panel, and delete the picture from two frames ago (the
    # one before may still be on screen).
    # pointer()/key(): mouse and key events to VNC. stop(): end NetSurf (politely, then forced) and stop watching it.
    def request(self, incremental): self.out(struct.pack(">BBHHHH", 3, 1 if incremental else 0, 0, 0, self.fw, self.fh))
    def show(self):
        if not self.dirty or not self.fb: return
        if time.time() - self.last_frame < 1.0 / max(1, int(cfg["fps"])): return
        self.dirty, self.last_frame = False, time.time()
        self.frame_n += 1
        path = os.path.join(DATA, "frame-%d.ppm" % self.frame_n)
        rgb = bytearray(self.fw * self.fh * 3)
        rgb[0::3] = self.fb[0::4]; rgb[1::3] = self.fb[1::4]; rgb[2::3] = self.fb[2::4]
        with open(path, "wb") as f: f.write(b"P6\n%d %d\n255\n" % (self.fw, self.fh)); f.write(rgb)
        send("draw", "web", "picture 0 0 %d %d %s" % (self.fw, self.fh, path))
        old = os.path.join(DATA, "frame-%d.ppm" % (self.frame_n - 2))
        if os.path.exists(old): os.remove(old)
    def pointer(self, x, y, buttons):
        if self.sock: self.out(struct.pack(">BBHH", 5, buttons, max(0, int(x)), max(0, int(y))))
    def key(self, sym, down):
        if self.sock: self.out(struct.pack(">BBxxI", 4, 1 if down else 0, sym))
    def stop(self):
        try: self.p.terminate(); self.p.wait(timeout=2)
        except Exception:
            try: self.p.kill()
            except Exception: pass
        for f in (self.p.stdout, self.sock):
            try: sel.unregister(f)
            except Exception: pass

browser = None
# open_page(): needs netsurf-fb; open the panel the first time (and say which keys it wants); NetSurf is restarted for
# every address, at the panel's current size.
def open_page(url):
    global browser
    if not shutil.which("netsurf-fb"): return send("say", "netsurf: install the netsurf-fb package first")
    if not state["shown"]:
        send("panel", "web", "right", cfg["width"]); state["shown"] = True
        send("panel-keys", "web", *KEYS.keys())
    if browser: browser.stop()
    w, h = max(320, state["w"] or int(cfg["width"])), max(240, state["h"] or 600)
    state["url"] = url
    browser = Browser(url, w, h)

# keys NetSurf gets (X keysyms), and letters as they're typed
# KEYS: Needle's key names -> the X key numbers VNC uses. MODS: the modifier keys, pressed around the key.
KEYS = {"return": 0xff0d, "backspace": 0xff08, "tab": 0xff09, "escape": 0xff1b, "delete": 0xffff,
        "left": 0xff51, "up": 0xff52, "right": 0xff53, "down": 0xff54, "pageup": 0xff55, "pagedown": 0xff56,
        "home": 0xff50, "end": 0xff57, "f5": 0xffc2, "alt+left": 0xff51, "alt+right": 0xff53, "ctrl+l": 0x6c}
MODS = {"alt": 0xffe9, "ctrl": 0xffe3, "shift": 0xffe1}

# HOW handle() WORKS (one line from Needle): reply -> its waiting function; run netsurf:open -> open the given address
# or ask for one; run netsurf:close -> stop and close the panel; setting -> remember (and resize for width);
# panel-size -> if the size changed by more than 8 px, start NetSurf again at the new size; panel-mouse -> button
# state and position to VNC; panel-wheel -> VNC's wheel buttons (4 up = 8, 5 down = 16); panel-key -> modifiers down,
# the key, modifiers up; panel-text -> each letter as its key number; bye -> stop and exit.
def handle(w):
    global browser
    if w[0] == "reply":
        then = calls.pop(w[1], None)
        if then: then(w[2:])
    elif w[0] == "run":
        if w[1] == "netsurf:open":
            if len(w) > 2 and w[2]: return open_page(fix(w[2]))
            call("ask", "NetSurf address: ", state["url"] or cfg["home"], then=lambda r: r[0] == "ok" and len(r) > 1 and r[1] and open_page(fix(r[1])))
        elif w[1] == "netsurf:close":
            if browser: browser.stop(); browser = None
            if state["shown"]: send("panel-close", "web"); state["shown"] = False
    elif w[0] == "setting" and len(w) > 2:
        cfg[w[1]] = w[2]
        if w[1] == "width" and state["shown"]: send("panel", "web", "right", w[2])
    elif w[0] == "panel-size":
        nw, nh = int(w[2]), int(w[3])
        if (nw, nh) != (state["w"], state["h"]):
            state["w"], state["h"] = nw, nh
            if browser and (abs(browser.w - nw) > 8 or abs(browser.h - nh) > 8): open_page(state["url"] or cfg["home"])
    elif w[0] == "panel-mouse" and browser:
        kind, x, y, button = w[2], float(w[3]), float(w[4]), int(w[5] or 0)
        bit = {1: 1, 2: 2, 3: 4}.get(button, 1)
        if kind == "down": browser.buttons |= bit
        elif kind == "up": browser.buttons &= ~bit
        browser.pointer(x, y, browser.buttons)
    elif w[0] == "panel-wheel" and browser:
        b = 8 if float(w[3]) > 0 else 16
        for _ in range(max(1, int(abs(float(w[3]))))):
            browser.pointer(0, 0, b); browser.pointer(0, 0, 0)
    elif w[0] == "panel-key" and browser:
        k = w[2]; mods = [m for m in k.split("+")[:-1] if m in MODS]
        for m in mods: browser.key(MODS[m], True)
        sym = KEYS.get(k) or KEYS.get(k.split("+")[-1])
        if sym: browser.key(sym, True); browser.key(sym, False)
        for m in reversed(mods): browser.key(MODS[m], False)
    elif w[0] == "panel-text" and browser:
        for ch in w[2]:
            cp = ord(ch); sym = cp if cp < 256 else 0x01000000 + cp
            browser.key(sym, True); browser.key(sym, False)
    elif w[0] == "bye":
        if browser: browser.stop()
        sys.exit(0)

# fix(): a path becomes file://..., a bare "example.com" becomes https://example.com.
def fix(url):
    url = url.strip()
    if url.startswith("/"): return "file://" + url
    if "://" not in url and not url.startswith(("about:", "data:")): return "https://" + url
    return url

send("command", "netsurf:open", "Opens a web address in the NetSurf panel.")
send("command", "netsurf:close", "Closes the NetSurf panel (and NetSurf).")
send("key", "ctrl+alt+n", "netsurf:open")
for k in ("home", "width", "fps"): call("setting", "netsurf." + k, then=lambda r, k=k: cfg.__setitem__(k, r[1]) if r[0] == "ok" and len(r) > 1 and r[1] else None)

inbuf = b""
# from_needle(): read Needle's bytes, handle each whole line. THE LOOP below waits up to 50 ms for Needle, NetSurf's
# log or its screen, then shows a new picture if one is due.
def from_needle():
    global inbuf
    try: data = needle_in.read()
    except (BlockingIOError, OSError): data = None
    if data == b"":
        if browser: browser.stop()
        sys.exit(0)
    if data: inbuf += data
    while b"\n" in inbuf:
        line, inbuf = inbuf.split(b"\n", 1)
        handle([unesc(x) for x in line.decode("utf-8", "replace").split("\t")])

sel.register(needle_in, selectors.EVENT_READ, ("needle", None))
while True:
    for key, _ in sel.select(timeout=0.05):
        what, b = key.data
        if what == "needle": from_needle()
        elif what == "log": b.read_log()
        elif what == "vnc": b.read_vnc()
    if browser: browser.show()
