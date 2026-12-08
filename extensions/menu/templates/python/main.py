# {{name}}: a Needle extension written in Python, with Needle's helper (sdk/python/needle.py: every piece is
# listed at its top). Save this file and it restarts. print() to stderr goes to the JOURNAL.
from needle import ext


# 1. a command, with a key: counts the words on the page
@ext.command("count", "Counts the words on the page.", key="ctrl+alt+y")
def count():
    words = len(ext.text().split())
    ext.say(f"{words} words ({ext.setting('greeting')})")


# 2. hear a touch point: after every save
@ext.on("doc.save")
def saved(doc, path=""):
    ext.log("saved " + (path or doc))


# 3. stop one: a save of a page with "TODO!" on it. Stopped, it answers in its place: false and the reason
#    (what a failed save gives back)
@ext.before("doc.save")
def no_todo(doc, path=""):
    if "TODO!" in ext.text(doc if doc != "(new page)" else None):
        return ext.STOP, False, "there's a TODO! on the page"


ext.run()      # last: hear Needle until it says bye
