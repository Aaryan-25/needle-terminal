-- manager: extensions on/off, settings, install from Git, remove
local E = needle.extensions
test.check(E.by_name.manager.status == "on", "manager comes with Needle and is on")
needle_event("key", "ctrl+,"); needle_event("tick")
local v = needle.views.top()
test.check(v and v.name == "manager", "Ctrl+, opens it")
test.draw()
-- Needle's own settings: change the font size by asking
v.side, v.left = 2, 1
local list = needle.settings.of("needle")
for i, s in ipairs(list) do if s.name == "look.font_size" then v.right = i end end
test.key("return"); needle.line.asking.text = "20"; test.key("return")
test.check(needle.setting("look.font_size") == 20, "Enter changes a setting (font size 20)")
test.key("delete")
test.check(needle.setting("look.font_size") == 17, "Delete puts it back to its default")
-- an on/off setting flips
for i, g in ipairs({ "Needle", table.unpack((function() local n = {} for _, r in ipairs(E.list) do n[#n + 1] = r.name end return n end)()) }) do
  if g == "editor-basics" then v.left = i end
end
v.side, v.right = 2, 1
local s1 = needle.settings.of("editor-basics")[1]
local before = needle.setting(s1.name)
test.key("return")
test.check(needle.setting(s1.name) == not before, "Enter flips an on/off setting (" .. s1.name .. ")")
test.key("return")
-- turning an extension off and on
v.side = 1
test.key("space")
test.check(E.by_name["editor-basics"].status == "off", "Space turns the chosen extension off")
test.key("space")
test.check(E.by_name["editor-basics"].status == "on", "and on again")
-- install from a Git link (a local repository, so no network is needed)
local repo = nc.config_dir .. "/src/hello-ext"
nc.make_folder(repo)
local f = io.open(repo .. "/extension.txt", "w"); f:write("name: hello-ext\n"); f:close()
f = io.open(repo .. "/init.lua", "w"); f:write("needle.command('hello-ext:hi', 'hi', function() end)"); f:close()
os.execute("cd '" .. repo .. "' && git init -q && git add -A && git -c user.email=t@t -c user.name=t commit -qm x")
test.key("i"); needle.line.asking.text = repo; test.key("return")
test.wait(10, function() return E.by_name["hello-ext"] and E.by_name["hello-ext"].status == "on" end)
test.check(E.by_name["hello-ext"] and E.by_name["hello-ext"].status == "on" and needle.commands.list["hello-ext:hi"], "I installs from a Git link and turns it on")
-- remove it (yours: moved aside, not deleted)
for i, g in ipairs(groups and groups() or {}) do end
local idx
for i, r in ipairs(E.list) do if r.name == "hello-ext" then idx = i + 1 end end
v.side, v.left = 1, idx
test.key("x"); needle.line.asking.text = "y"; test.key("return")
test.check(not E.by_name["hello-ext"] and not nc.info(nc.config_dir .. "/extensions/hello-ext") and nc.info(nc.config_dir .. "/removed"), "X removes one of yours (moved to removed/)")
test.check(not needle.commands.list["hello-ext:hi"], "its commands went with it")
for i, r in ipairs(E.list) do if r.name == "menu" then v.left = i + 1 end end
test.key("x")
test.check(not needle.line.asking and E.by_name.menu, "one that comes with Needle can't be removed (only turned off)")
test.key("escape")
test.check(needle.views.top() == nil, "Escape closes it")
