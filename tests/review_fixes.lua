-- the bugs the independent review found (December 2026): each stays fixed
local E = needle.extensions
local function write(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
local home = nc.config_dir .. "/extensions/"

-- an extension's name can't climb out of its folders
nc.make_folder(home .. "climber")
write(home .. "climber/extension.txt", "name: ../..\npower: limited\n")
write(home .. "climber/init.lua", "")
E.find_new()
local bad
for _, r in ipairs(E.list) do if r.dir == home .. "climber" then bad = r end end
test.check(bad and bad.name ~= "../.." and bad.problems[1] and bad.problems[1].fatal, "a name like ../.. is refused")

-- not a font: nil, not a crash
test.check(nc.font("/etc/passwd", 12) == nil, "nc.font on a file that isn't a font gives nil")

-- settings: line breaks never reach settings.txt; words stay words
test.check(not needle.set("a\nlook.text", "#ff0000") and not needle.set("look.font", "x\ny"), "no line breaks in a setting's name or value")
needle.settings.define("test.code", "", "words", "words")
needle.set("test.code", "007")
needle.settings.saved = {}; needle.settings.read()
test.check(needle.setting("test.code") == "007", "a words setting like 007 stays 007 after reading settings.txt again")

-- the same file opened two ways is one page
local dir = nc.config_dir .. "/same"
nc.make_folder(dir)
write(dir .. "/a.txt", "x")
local d1 = needle.open(dir .. "/a.txt")
local d2 = needle.open(dir .. "/../same/./a.txt")
test.check(d1 and d1 == d2, "one file, one page (however its path is written)")

-- one Ctrl+Z for moving a line and for indenting lines
needle.show(needle.Doc.new())
local doc = needle.main.doc
doc:insert("one\ntwo"); doc:set_cursor(1, 1)
test.key("alt+down")
test.check(doc:text() == "two\none", "Alt+↓ moves the line")
doc:undo()
test.check(doc:text() == "one\ntwo", "one undo puts it back")
doc:select_all(); test.key("tab"); doc:undo()
test.check(doc:text() == "one\ntwo", "one undo takes back indenting the lines")

-- live: a % in a path, and a run that takes too long
local pdir = nc.config_dir .. "/100%"
nc.make_folder(pdir)
write(pdir .. "/p.py", "print('pct')\n")
needle.open(pdir .. "/p.py"); test.key("ctrl+alt+l")
local v = needle.panels.active.view
test.wait(10, function() return v.lines[1] == "pct" end)
test.check(v.lines[1] == "pct", "live runs a file in a folder with % in its name")
needle.set("live.seconds", 1)
write(pdir .. "/slow.py", "import time\ntime.sleep(5)\n")
needle.open(pdir .. "/slow.py"); test.key("ctrl+alt+l")
test.wait(6, function() return v.state:find("F5 again", 1, true) ~= nil end)
test.check(v.state:find("F5 again", 1, true) and needle.extensions.by_name.live.runtime_errors == 0, "a run that takes too long is stopped, and live goes on")
needle.set("live.seconds", nil)


-- the way out nobody can take: an extension swallowing every key, then Ctrl+Shift+Escape
nc.make_folder(home .. "greedy")
write(home .. "greedy/extension.txt", "name: greedy\n")
write(home .. "greedy/init.lua", "needle.replace('key', function() return true end)\n")
E.find_new(); E.turn_on("greedy")
test.key("ctrl+e")
test.check(needle.views.top() == nil, "(an extension that swallows every key: Ctrl+E does nothing)")
test.key("ctrl+shift+escape")
test.check(E.by_name.greedy.status == "off", "Ctrl+Shift+Escape turns every extension off for this run")
test.check(E.by_name.menu.status == "off", "(all of them)")
