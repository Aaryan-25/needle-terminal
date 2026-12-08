# {{name}}: a Needle extension written in Python. Any language works the same way: read lines, print lines.
# A line is words separated by TABs (Ctrl+E → BRIDGE has the full list). print() goes to Needle;
# what Needle says arrives on stdin; anything on stderr goes to the JOURNAL. Save this file and it restarts.
import re
import sys

def send(*words):
    esc = [str(w).replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n") for w in words]
    print("\t".join(esc), flush=True)

def read(line):
    unescape = lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1))
    return [re.sub(r"\\(.)", unescape, part) for part in line.rstrip("\n").split("\t")]

send("command", "{{name}}:count", "Counts the words on the page")
send("key", "ctrl+alt+y", "{{name}}:count")

for line in sys.stdin:
    words = read(line)
    if words[0] == "hello":
        print("{{name}} started", file=sys.stderr)
    elif words[0] == "run" and words[1] == "{{name}}:count":
        send("call", "1", "text")                       # ask Needle for the page's words
    elif words[0] == "reply" and words[1] == "1" and words[2] == "ok":
        text = words[3] if len(words) > 3 else ""
        send("say", f"{len(text.split())} words")
    elif words[0] == "bye":
        break
