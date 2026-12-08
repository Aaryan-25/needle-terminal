-- the bridge, the full way: a Python program that blocks, replaces, defines its own touch point and draws a panel
if not os.execute("command -v python3 >/dev/null 2>&1") then test.check(true, "no python3: skipped") return end
local E = needle.extensions
local dest = nc.config_dir .. "/extensions/talker"
nc.make_folder(dest)
for _, f in ipairs { "extension.txt", "main.py" } do
  local i = io.open(nc.data_dir .. "/tests/programs/talker/" .. f); local text = i:read("a"); i:close()
  local o = io.open(dest .. "/" .. f, "w"); o:write(text); o:close()
end
E.find_new(); E.turn_on("talker", true)   -- (power: full: turning it on yourself allows it)
local t = E.by_name.talker
test.check(t.status == "on", "the program extension starts")
test.wait(3, function() return needle.touch.points["talker.double"] and needle.touch.points["talker.double"].kind == "action" end)

-- its own touch point, answered by the program
test.check(needle.call("talker.double", 21) == "42", "a program's own touch point answers (" .. tostring(needle.call("talker.double", 21)) .. ")")
-- before: it blocks one letter
needle.show(needle.Doc.new())
test.type("aqb")
test.check(needle.main.doc.lines[1] == "ab", "a program's before-hook stopped the letter q (" .. needle.main.doc.lines[1] .. ")")
-- replace: saving is done by the program (and it asked for the text while answering)
local ok = needle.main.doc:save(nc.config_dir .. "/never.txt")
test.check(ok == true and not nc.info(nc.config_dir .. "/never.txt"), "a program's replace did the save instead")
test.wait(2, function() return test.journal_has("text was: ab") end)
test.check(test.journal_has("text was: ab"), "while answering, it could call Needle")
-- its panel
test.wait(1)
test.draw()
local w = nc.size()
local area
for _, a in ipairs(needle.views.areas) do if a.view.pname == "side" then area = a end end
test.check(area and area.w == 200 and area.x == w - 200, "its panel is docked on the right, 200 wide")
local _, _, px = nc.pixels(area.x + 20, area.y + 15, 1, 1)
test.check(px:byte(1) == 255 and px:byte(2) == 255, "it drew a white rectangle")
_, _, px = nc.pixels(area.x + 70, area.y + 10, 1, 1)
test.check(px:byte(1) == 255 and px:byte(2) == 0, "it drew pixels it sent (red)")
local news = false
needle.on("talker.news", function(what) news = what end)
test.click(area.x + 30, area.y + 50)
test.wait(2, function() return test.journal_has("clicked at 30 50") and news end)
test.check(test.journal_has("clicked at 30 50"), "it hears clicks in its panel, in its own coordinates")
test.check(news == "clicked", "its own signal reached a Lua listener")
test.key("down")
test.wait(2, function() return test.journal_has("key down") end)
test.check(test.journal_has("key down"), "a focused panel gets the keys it asked for")
-- an answer that never comes: Needle goes on
needle.set("bridge.answer_ms", 100)
local silent = nc.config_dir .. "/extensions/silent"
nc.make_folder(silent)
local f = io.open(silent .. "/extension.txt", "w"); f:write("name: silent\nkind: program\nrun: printf 'before\\tdoc.insert\\n'; sleep 20\n"); f:close()
E.find_new(); E.turn_on("silent")
test.wait(2, function() return #needle.touch.hooks_of("silent") > 0 end)
needle.show(needle.Doc.new())
local t0 = nc.time(); test.type("z")
test.check(needle.main.doc.lines[1] == "z" and nc.time() - t0 < 0.5, "a program that never answers: Needle waits 100 ms, then goes on")
test.check(test.journal_has("didn't answer"), "…and the journal says so")
E.turn_off("silent")
-- turning it off: its panel, points and hooks go
E.turn_off("talker")
test.draw()
local still = false
for _, a in ipairs(needle.views.areas) do if a.view.pname then still = true end end
test.check(not still, "turned off, its panel is gone")
needle.show(needle.Doc.new()); test.type("q")
test.check(needle.main.doc.lines[1] == "q", "turned off, its before-hook is gone")
test.check(needle.call("talker.double", 2) == nil, "turned off, its touch point does nothing")

-- a program that crashes is started again, a few times, then stays failed
local cdir = nc.config_dir .. "/extensions/crasher"
nc.make_folder(cdir)
local cf = io.open(cdir .. "/extension.txt", "w"); cf:write("name: crasher\nkind: program\nrun: sh crash.sh\n"); cf:close()
cf = io.open(cdir .. "/crash.sh", "w"); cf:write("echo started >> \"$NEEDLE_DATA/starts.txt\"\nexit 3\n"); cf:close()
needle.set("bridge.restarts", 2)
E.find_new(); E.turn_on("crasher")
test.wait(8, function() return E.by_name.crasher.restarts == 3 and E.by_name.crasher.status == "failed" end)
local sf = io.open(nc.config_dir .. "/data/crasher/starts.txt"); local starts = 0; for _ in sf:lines() do starts = starts + 1 end; sf:close()
test.check(starts == 3, "a crashed program is started again (bridge.restarts = 2 → 3 starts, got " .. starts .. ")")
test.check(test.journal_has("starting it again (1 of 2)"), "each start again is in the journal")
needle.set("bridge.restarts", nil)
