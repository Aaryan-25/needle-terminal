-- power: limited — a Lua extension in a fenced world
local E = needle.extensions
local home = nc.config_dir .. "/extensions/"
local function write(path, text)
  nc.make_folder(path:match("^(.*)/"))
  local f = io.open(path, "w"); f:write(text); f:close()
end
local secret = nc.config_dir .. "/secret.txt"
write(secret, "do not read")
write(home .. "boxed/extension.txt", "name: boxed\npower: limited\n")
write(home .. "boxed/init.lua", [=[
local ext = ...
local R = {}
needle.command("boxed:results", "for the test", function() return R end)   -- (its globals stay in its own world)
R.own_write = io.open(ext.file("notes.txt"), "w") ~= nil
R.outside_read = io.open("]=] .. secret .. [=[", "r") ~= nil
R.run = pcall(function() return nc.run({ "true" }) end)
R.list_outside = nc.list("/") ~= nil
R.open_outside = needle.open("]=] .. secret .. [=[") ~= nil
R.watch_outside = needle.watch("/") ~= nil
R.list_own = nc.list(ext.dir) ~= nil
R.popen = io.popen ~= nil
R.execute = os.execute ~= nil
R.debug = debug ~= nil
R.require = require ~= nil
R.extensions = pcall(function() return needle.extensions.list end)
R.change_needle = pcall(function() needle.say = function() end end)
R.change_nc = pcall(function() nc.rect = nil end)
R.string_mt = getmetatable("") ~= nil
R.set_other = pcall(needle.set, "look.text", "#ff0000")
R.set_own = pcall(needle.set, "boxed.x", 1)
R.journal = pcall(needle.journal.add, "info", "someone-else", "spoof")
-- what it may do: hooks, commands, keys, timers, docks, the page
needle.command("boxed:hi", "hi", function() needle.say("boxed says hi") end)
needle.key("ctrl+alt+b", "boxed:hi")
needle.after("doc.insert", function() R.saw_typing = true end)
needle.later(0.05, function() R.timer = true end)
R.save_outside = select(2, needle.main.doc:save("]=] .. nc.config_dir .. [=[/stolen.txt"))
needle.replace("doc.save", function(original, doc, path) return original(doc, "]=] .. nc.config_dir .. [=[/redirected.txt") end)
]=])
E.find_new(); E.turn_on("boxed")
local b = E.by_name.boxed
test.check(b.status == "on", "a limited extension loads (" .. tostring(b.why) .. ")")
local _, R = needle.run("boxed:results")
R = R or {}
test.check(BOXED == nil, "its globals stay in its own world")
test.check(R.own_write, "it can write in its own folder")
test.check(not R.outside_read, "it can't read files outside its folders")
test.check(not R.run and not R.popen and not R.execute, "it can't start programs")
test.check(not R.list_outside and not R.open_outside and not R.watch_outside and R.list_own, "it lists, opens and watches only its own folder")
test.check(not R.debug and not R.require, "no debug, no require")
test.check(not R.extensions, "it can't reach other extensions")
test.check(not R.change_needle and not R.change_nc, "it can't change needle or nc")
test.check(not R.string_mt, "it can't reach the strings' shared metatable")
test.check(not R.set_other and R.set_own, "it changes only its own settings")
test.check(test.journal_has("spoof") and needle.journal.entries[#needle.journal.entries].who ~= "someone-else", "its journal lines are signed with its own name")
test.check(R.save_outside and R.save_outside:find("limited"), "it can't save a page outside its folder")
test.key("ctrl+alt+b")
test.check(needle.line.message == "boxed says hi", "its commands and keys work")
test.type("x")
test.wait(0.2, function() return R.timer end)
test.check(R.saw_typing and R.timer, "its hooks and timers work")
local d = needle.main.doc
local ok = d:save(nc.config_dir .. "/mine.txt")
test.check(not nc.info(nc.config_dir .. "/redirected.txt"), "its replace can't redirect your save outside its folder")
E.turn_off("boxed")
test.check(d:save(nc.config_dir .. "/mine.txt") and nc.info(nc.config_dir .. "/mine.txt"), "turned off, saving works normally")
