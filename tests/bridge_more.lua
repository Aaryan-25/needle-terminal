-- programs: marks on lines, overlays, any open document, what changed, and a slow program not asked again
if not os.execute("command -v python3 >/dev/null 2>&1") then test.check(true, "no python3: skipped") return end
local E = needle.extensions
local dir = nc.config_dir .. "/extensions/marker"
nc.make_folder(dir)
local function write(p, t) local f = assert(io.open(p, "w")); f:write(t); f:close() end
write(dir .. "/extension.txt", "name: marker\nkind: program\nrun: python3 -u main.py\n")
write(dir .. "/main.py", [[
import sys
def say(*w): print("\t".join(str(x) for x in w), flush=True)
say("on", "doc.changed")
say("before", "doc.save")
say("command", "marker:go", "marks and an overlay")
for line in sys.stdin:
    w = line.rstrip("\n").split("\t")
    if w[0] == "run" and w[1] == "marker:go":
        say("mark", "", 1, 1, 4, "back", "#ff0000")
        say("margin", "", 1, "#00ff00", "!")
        say("overlay", "big"); say("draw", "big", "clear #000080")
        say("call", "c1", "docs")
        say("line-look", "", 1, 1, 5, "#00ffff")
        say("cursor-look", "block", "#ff00ff")
    elif w[0] == "reply" and w[1] == "c1":
        other = [d for d in w[3:] if d.endswith("other.txt")][0]
        say("call", "c2", "text", "doc=" + other)
    elif w[0] == "reply" and w[1] == "c2":
        say("log", "other doc says: " + (w[3] if len(w) > 3 else ""))
    elif w[0] == "event" and w[1] == "doc.changed":
        say("log", "changed: " + w[3])
    elif w[0] == "ask":
        pass                      # never answers: slow on purpose
]])
local other = nc.config_dir .. "/other.txt"
write(other, "from the other one")
needle.open(other)
needle.show(needle.Doc.new())
E.find_new(); E.turn_on("marker")
test.wait(5, function() return needle.commands.list["marker:go"] ~= nil end)
needle.main.doc:insert("word here")
test.wait(3, function() return test.journal_has("changed: ") end)
test.check(test.journal_has("kind=insert") and test.journal_has("text=word\\shere"), "a program hears what changed (kind=insert text=…)")
needle.run("marker:go")
test.wait(3, function() test.draw(); return test.journal_has("other doc says") end)
local top = needle.views.top()
test.check(top and top.pname == "big", "a program opens an overlay over everything")
test.check(test.journal_has("other doc says: from the other one"), "a program reads another open document (doc=<path>)")
local w, _, px = nc.pixels()
local function at(x, y) local i = (y * w + x) * 4; return px:byte(i + 1), px:byte(i + 2), px:byte(i + 3) end
local r, g, b = at(20, 20)
test.check(b > 100 and r < 30, "it draws in its overlay")
needle.close_overlay(top)
test.draw()
w, _, px = nc.pixels()
local red = 0
for y = 0, 60 do for x = 0, 600 do local rr, gg, bb = at(x, y); if rr > 60 and gg < 40 and bb < 40 then red = red + 1 end end end
test.check(red > 20 and E.by_name.bridge.runtime_errors == 0, "its marks are drawn on the page (" .. red .. " red pixels)")
local cyan, magenta = 0, 0
for y = 0, 60 do for x = 0, 600 do local rr, gg, bb = at(x, y)
  if rr < 40 and gg > 150 and bb > 150 then cyan = cyan + 1 end
  if rr > 120 and gg < 60 and bb > 120 then magenta = magenta + 1 end
end end
test.check(cyan > 5, "a line's look (its first word in cyan) is drawn without asking (" .. cyan .. ")")
test.check(magenta > 5, "and the cursor's look (a magenta block) (" .. magenta .. ")")
-- a slow before-hook: asked once, then not for 10 s
local t0 = nc.time()
needle.main.doc:save(nc.config_dir .. "/a.txt")
local first = nc.time() - t0
t0 = nc.time()
needle.main.doc:save(nc.config_dir .. "/a.txt")
local second = nc.time() - t0
test.check(first >= 0.25 and second < 0.1, ("a slow program makes Needle wait once (%.2f s), then not (%.2f s)"):format(first, second))
test.check(test.journal_has("won't ask it for 10 s"), "and the journal says so")
