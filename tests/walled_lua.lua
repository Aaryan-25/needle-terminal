-- wall: yes: a Lua extension in its own walled process (needle --host), with a needle shaped like the real one
local E = needle.extensions
if not os.execute("command -v bwrap >/dev/null 2>&1") then test.check(true, "no bubblewrap: skipped") return end
local secret = nc.config_dir .. "/secret.txt"
local f = io.open(secret, "w"); f:write("do not read"); f:close()
local dir = nc.config_dir .. "/extensions/walled-lua"
nc.make_folder(dir)
f = io.open(dir .. "/extension.txt", "w"); f:write("name: walled-lua\nwall: yes\nsetting: word = hi | words | A word.\n"); f:close()
f = io.open(dir .. "/init.lua", "w"); f:write([=[
local ext = ...
needle.command("walled-lua:hello", "Says hello.", function()
  needle.say(ext.get("word") .. " from " .. ext.name .. ", " .. #needle.main.doc.lines .. " lines")
end)
needle.key("ctrl+alt+f10", "walled-lua:hello")
needle.before("text", function(t) if t == "z" then return needle.STOP end end)
local f = io.open("]=] .. secret .. [=[")
needle.journal.add("info", ext.name, "secret: " .. (f and "read it" or "can't see it"))
needle.command("walled-lua:panel", "A panel.", function()
  local p = needle.panel("wl", "right", 150)
  p:draw("clear #00ff00")
end)
]=]); f:close()
E.find_new(); E.turn_on("walled-lua")
local r = E.by_name["walled-lua"]
test.check(r.kind == "program" and r.walled_lua, "wall: yes makes a Lua extension run in its own process")
test.check(test.wait(5, function() return needle.commands.list["walled-lua:hello"] ~= nil end), "its init.lua runs there, and its command arrives (" .. tostring(r.why) .. ")")
test.check(test.journal_has("secret: can't see it"), "inside its wall, it can't read your files")
needle.show(needle.Doc.new()); needle.main.doc:insert("a\nb")
test.key("ctrl+alt+f10")
test.check(test.wait(3, function() return needle.line.message == "hi from walled-lua, 2 lines" end), "needle.say, ext.get and needle.main.doc work as usual (" .. tostring(needle.line.message) .. ")")
test.type("xzy")
test.check(needle.main.doc.lines[2] == "bxy", "needle.before stops a letter, from its process")
needle.run("walled-lua:panel")
test.check(test.wait(3, function() test.draw() for _, a in ipairs(needle.views.areas) do if a.view.pname == "wl" then return true end end end), "it can draw a panel")
-- a walled before-hook's answers all arrive (stop, false, the reason): the save fails with why
f = io.open(dir .. "/init.lua", "a"); f:write('\nneedle.before("doc.save", function() return needle.STOP, false, "walled says no" end)\n'); f:close()
E.reload("walled-lua")
test.wait(5, function() return needle.commands.list["walled-lua:hello"] ~= nil end)
test.wait(0.5)
local ok2, why2 = needle.main.doc:save(nc.config_dir .. "/no.txt")
test.check(ok2 == false and why2 == "walled says no", "every answer of a walled before-hook arrives (" .. tostring(ok2) .. ", " .. tostring(why2) .. ")")
