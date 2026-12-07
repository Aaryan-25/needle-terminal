-- dashboard: the start screen
local E = needle.extensions
test.check(E.by_name.dashboard.status == "on", "dashboard comes with Needle and is on")
needle_event("key", "ctrl+alt+d"); needle_event("tick")
local v = needle.views.top()
test.check(v and v.name == "dashboard", "Ctrl+Alt+D opens it")
test.draw()
test.check(E.by_name.dashboard.runtime_errors == 0, "it draws")
test.key("1")
test.check(needle.views.top() == nil, "1 does the first entry (a new page) and closes it")
-- recent files
local path = nc.config_dir .. "/r.txt"
local f = io.open(path, "w"); f:write("x"); f:close()
needle.open(path)
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.draw()
local recent_seen = false
local f2 = io.open(nc.config_dir .. "/data/dashboard/recent.txt"); local txt = f2 and f2:read("a") or ""; if f2 then f2:close() end
test.check(txt:find("r.txt", 1, true), "an opened file is remembered as recent")
needle.show(needle.Doc.new())
-- choose the recent one with the arrows: it's after the menu entries
for _ = 1, 20 do test.key("down") end
test.key("return")
test.check(needle.main.doc.path and needle.main.doc.path:find("r.txt", 1, true) and needle.views.top() == nil, "choosing a recent file opens it")
-- another extension adds an entry
needle.dashboard.add { title = "Hello", key = "", run = function() HELLO = true end }
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("6")                                      -- New, Open, Folder, Extensions, Keys, How …, then Hello is 7
test.key("escape"); needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("7")
test.check(HELLO == true, "another extension's entry is on it, and works")
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("escape")
test.check(needle.views.top() == nil, "Escape goes to the page")
