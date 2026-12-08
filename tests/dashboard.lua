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
-- choose the recent one with the arrows: it's under CONTINUE, after the START entries
needle_event("key", "ctrl+alt+d"); needle_event("tick")
for _ = 1, 3 do test.key("down") end
test.draw()
test.key("return")
test.check(needle.main.doc.path and needle.main.doc.path:find("r.txt", 1, true) and needle.views.top() == nil, "choosing a recent file opens it")
-- a failed extension is on it, in red, and Enter shows why (its INFO in settings)
local d = nc.config_dir .. "/extensions/broken"; nc.make_folder(d)
local fb = io.open(d .. "/extension.txt", "w"); fb:write("name: broken\n"); fb:close()
fb = io.open(d .. "/init.lua", "w"); fb:write("oops(\n"); fb:close()
E.find_new(); E.turn_on("broken")
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.draw()
test.key("up"); test.key("return")
local top = needle.views.top()
test.check(top and top.name == "settings" and top.tab == 1, "a failed extension's entry opens its INFO, which says why")
needle.run("settings:close")
E.turn_off("broken")
-- another extension adds an entry
needle.dashboard.add { title = "Hello", key = "", run = function() HELLO = true end }
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("7")                                      -- New, Open, Folder, Settings, Extensions, Keys, How …, then Hello is 8
test.key("escape"); needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("8")
test.check(HELLO == true, "another extension's entry is on it, and works")
needle_event("key", "ctrl+alt+d"); needle_event("tick")
test.key("escape")
test.check(needle.views.top() == nil, "Escape goes to the page")
