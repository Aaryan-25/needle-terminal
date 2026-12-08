-- manager: extensions on/off, install from Git, remove, Enter → its settings
local E = needle.extensions
test.check(E.by_name.manager.status == "on", "manager comes with Needle and is on")
needle_event("key", "ctrl+shift+x"); needle_event("tick")
local v = needle.views.top()
test.check(v and v.name == "manager", "Ctrl+Shift+X opens it")
test.draw()
for i, r in ipairs(E.list) do if r.name == "editor-basics" then v.left = i end end
-- turning an extension off and on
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
-- update it from where it came
f = io.open(repo .. "/init.lua", "w"); f:write("needle.command('hello-ext:hi', 'hi', function() end)\nneedle.command('hello-ext:new', 'new', function() end)"); f:close()
os.execute("cd '" .. repo .. "' && git -c user.email=t@t -c user.name=t commit -qam y")
for i, r in ipairs(E.list) do if r.name == "hello-ext" then v.left = i end end
test.key("u")
test.wait(10, function() return needle.commands.list["hello-ext:new"] ~= nil end)
test.check(needle.commands.list["hello-ext:new"], "U updates one installed from Git (git pull) and reloads it")
-- remove it (yours: moved aside, not deleted)
local idx
for i, r in ipairs(E.list) do if r.name == "hello-ext" then idx = i end end
v.left = idx
test.key("x"); needle.line.asking.text = "y"; test.key("return")
test.check(not E.by_name["hello-ext"] and not nc.info(nc.config_dir .. "/extensions/hello-ext") and nc.info(nc.config_dir .. "/removed"), "X removes one of yours (moved to removed/)")
test.check(not needle.commands.list["hello-ext:hi"], "its commands went with it")
for i, r in ipairs(E.list) do if r.name == "menu" then v.left = i end end
test.key("x")
test.check(not needle.line.asking and E.by_name.menu, "one that comes with Needle can't be removed (only turned off)")
-- Enter opens the chosen one in settings
for i, r in ipairs(E.list) do if r.name == "files" then v.left = i end end
test.key("return")
local top = needle.views.top()
test.check(top and top.name == "settings", "Enter opens the chosen extension in settings")
test.key("escape")
needle.run("manager")
test.key("escape")
test.check(needle.views.top() == nil, "Escape closes it")
