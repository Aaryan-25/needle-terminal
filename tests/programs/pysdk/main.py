from needle import ext, NeedleError

@ext.command("hi", "Says hi.", key="ctrl+alt+f9")
def hi(): ext.say("hi %d" % ext.setting("size"))

@ext.action("pysdk.double", "Doubles a number.")
def double(n): return int(n) * 2

@ext.replace("doc.save")
def save(doc, path=""):
    return ext.ORIGINAL                      # (a program without power: full can't replace doc.save: never asked)

@ext.before("text")
def no_q(letters):
    if letters == "q": return ext.STOP

@ext.setting_changed
def changed(name, value): ext.log("heard %s=%r" % (name, value))

@ext.on("doc.changed")
def on_change(doc, change):
    c = ext.fields(change)
    if c.get("kind") == "insert" and c.get("text") == "mark me":
        ext.mark("", 1, 1, 5, "underline", "#ff0000")
        ext.line_look("", 1, [(6, 8, "#00ffff")])

@ext.command("panel", "Opens a panel.")
def panel():
    p = ext.panel("box", "right", 200)
    p.draw("clear #0000ff")
    @p.on_size
    def size(w, h): ext.log("panel is %dx%d" % (w, h))

@ext.command("errors", "Tries a call Needle refuses.")
def errors():
    try: ext.call("set", "look.text", "#ff0000")
    except NeedleError as e: ext.log("refused: " + str(e))
    w, h = ext.measure("abc")
    ext.log("measured %d %d" % (w, h))
    l, c = ext.cursor()
    ext.log("cursor %d %d" % (l, c))

ext.run()
