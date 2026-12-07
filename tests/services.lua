-- timers, watching files, taking keys away: and all of it taken back when the extension is off
local E = needle.extensions
local home = nc.config_dir .. "/extensions/"
local function write(path, text)
  nc.make_folder(path:match("^(.*)/"))
  local f = io.open(path, "w"); f:write(text); f:close()
end
local watched = nc.config_dir .. "/watched"
nc.make_folder(watched)
write(home .. "svc/extension.txt", "name: svc\n")
write(home .. "svc/init.lua", [=[
SVC = { once = 0, many = 0, files = {} }
needle.later(0.05, function() SVC.once = SVC.once + 1 end)
SVC.ticker = needle.every(0.02, function() SVC.many = SVC.many + 1 end)
SVC.watch = needle.watch("]=] .. watched .. [=[")
needle.on("file.changed", function(path, kind) SVC.files[#SVC.files + 1] = kind .. " " .. path end)
needle.unkey("ctrl+a")                                  -- take select-all's key away
needle.command("svc:mine", "x", function() SVC.mine = true end)
needle.key("ctrl+a", "svc:mine")                         -- and give it something else
needle.later(0.01, function() error("timer oops") end)
]=])
E.find_new(); E.turn_on("svc")
test.check(E.by_name.svc.status == "on", "loads")
test.wait(0.4)
test.check(SVC.once == 1, "needle.later runs once (" .. SVC.once .. ")")
test.check(SVC.many >= 5, "needle.every keeps running (" .. SVC.many .. ")")
test.check(E.by_name.svc.runtime_errors >= 1, "a timer's error is its extension's error")
write(watched .. "/new.txt", "hi")
test.wait(2, function() return #SVC.files > 0 end)
test.check(#SVC.files > 0 and SVC.files[1]:find("new.txt", 1, true), "needle.watch hears a file made in a watched folder (" .. tostring(SVC.files[1]) .. ")")
needle.show(needle.Doc.new()); needle.main.doc:insert("abc")
test.key("ctrl+a")
test.check(SVC.mine and needle.main.doc:selection() == nil, "needle.unkey took ctrl+a from select-all, its new command got it")
test.check(not needle.commands.keys_for("select:all"):find("ctrl+a"), "the menu no longer lists ctrl+a for select-all")
SVC.ticker:stop(); local n = SVC.many; test.wait(0.1)
test.check(SVC.many == n, "timer:stop() stops it")
E.turn_off("svc")
local before = #SVC.files
write(watched .. "/after.txt", "x")
test.wait(1)
test.check(#SVC.files == before, "turned off: no more file news")
test.key("ctrl+a")
test.check(needle.main.doc:selection() ~= nil, "turned off: ctrl+a selects all again")
test.check(#needle.services.timers == 0 or (function() for _, t in ipairs(needle.services.timers) do if not t.stopped then return false end end return true end)(), "turned off: its timers are gone")
