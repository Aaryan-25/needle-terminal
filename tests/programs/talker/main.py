# A test program extension (tests/bridge.lua): every kind of thing the bridge lets a program do.
import base64, re, sys

def send(*words):
    print("\t".join(str(w).replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n") for w in words), flush=True)

def read(line):
    un = lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1))
    return [re.sub(r"\\(.)", un, p) for p in line.rstrip("\n").split("\t")]

send("before", "doc.insert")          # refuse to type the letter q
send("replace", "doc.save")           # saving is done by me (pretend)
send("action", "talker.double", "Doubles a number")
send("signal", "talker.news", "Talker's news")
send("panel", "side", "right", "200")
send("panel-keys", "side", "up", "down")
red = base64.b64encode(bytes([255, 0, 0, 255]) * 4).decode()
send("draw", "side", "clear #000000", "rect 10 10 50 20 #ffffff", "text 10 40 #ffffff hello panel", "pixels 70 10 2 2 " + red)

for line in sys.stdin:
    w = read(line)
    if w[0] == "ask":
        id, how, point = w[1], w[2], w[3]
        args = w[4:]
        if how == "before" and point == "doc.insert":
            send("answer", id, "stop" if args[1:2] == ["q"] else "go")
        elif how == "replace" and point == "doc.save":
            send("call", "9", "text")            # it may ask Needle things before answering
            send("answer", id, "done", "true")
        elif how == "do" and point == "talker.double":
            send("answer", id, "done", str(int(args[0]) * 2))
    elif w[0] == "panel-mouse":
        send("log", "clicked at " + w[3] + " " + w[4])
        send("emit", "talker.news", "clicked")
    elif w[0] == "panel-key":
        send("log", "key " + w[2])
    elif w[0] == "panel-size":
        send("log", "panel is " + w[2] + "x" + w[3])
    elif w[0] == "reply" and w[1] == "9":
        send("log", "text was: " + (w[3] if len(w) > 3 else ""))
    elif w[0] == "bye":
        break
