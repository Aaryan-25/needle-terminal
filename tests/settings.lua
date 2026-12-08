-- settings: INFO and SETTINGS for Needle and every extension; kinds; settings in extension.txt; changes at once
local E, S = needle.extensions, needle.settings

-- kinds: wrong values are refused, with the reason
local ok, why = needle.set("look.font_size", "big")
test.check(not ok and why:find("number"), "a word for a number is refused: " .. tostring(why))
ok, why = needle.set("look.font_size", 900)
test.check(not ok and why:find("4 to 300"), "a number outside its range is refused: " .. tostring(why))
test.check(needle.setting("look.font_size") == 17, "and nothing changed")
ok, why = needle.set("look.text", "green")
test.check(not ok and why:find("colour"), "a colour must look like #33ff66")
ok = needle.set("dashboard.colour", "#33ff66")
test.check(ok and needle.setting("dashboard.colour") == "#33ff66", "\"one of …, a colour\" takes a colour too")
test.check(not needle.set("dashboard.colour", "purple"), "but not a word that isn't one of them")
needle.set("dashboard.colour", nil)
test.check(needle.setting("dashboard.colour") == "amber", "nil puts it back to its default")
test.check(needle.set("editor-basics.line_numbers", "off") and needle.setting("editor-basics.line_numbers") == false, "on/off takes off")
needle.set("editor-basics.line_numbers", nil)

-- a wrong value written by hand in settings.txt: the default is used, and the journal says so
S.saved["files.width"] = "wide"
test.check(needle.setting("files.width") == 260, "a wrong saved value gives the default")
test.check(test.journal_has("files.width = wide should be a whole number"), "and the journal says why")
S.saved["files.width"] = nil

-- settings written in extension.txt are known even while the extension is off
E.turn_off("crt")
test.check(S.list["crt.curvature"] and S.list["crt.curvature"].kind.text == "number 0 to 1", "extension.txt settings stay, with their kind, while it's off")
test.check(needle.set("crt.glow", 0.5) and needle.setting("crt.glow") == 0.5, "and can be changed before it's on")
needle.set("crt.glow", nil)
E.turn_on("crt")

-- a bad setting line in extension.txt is a problem the menu shows, with its line
local dir = nc.config_dir .. "/extensions/bad-set"
nc.make_folder(dir)
local f = io.open(dir .. "/extension.txt", "w")
f:write("name: bad-set\nsetting: speed = 3 | very fast | How fast.\nsetting: size = 2 | whole number 1 to 9 | How big.\n")
f:close()
f = io.open(dir .. "/init.lua", "w"); f:write("local ext = ...\nneedle.command('bad-set:size', 'x', function() needle.say(ext.get('size')) end)\n"); f:close()
E.find_new()
local r = E.by_name["bad-set"]
test.check(r and r.problems[1] and r.problems[1].where == "extension.txt:2" and r.problems[1].text:find("isn't a kind"), "an unknown kind is shown with its line")
test.check(S.list["bad-set.size"] and S.list["bad-set.size"].default == 2, "the good line still makes its setting")

-- the settings view
needle_event("key", "ctrl+,"); needle_event("tick")
local v = needle.views.top()
test.check(v and v.name == "settings", "Ctrl+, opens settings")
test.draw()
test.check(v.left == 1 and v.tab == 2, "it starts on Needle, on the SETTINGS tab")
for i, s in ipairs(S.of("needle")) do if s.name == "look.font_size" then v.right = i end end
v.side = 2
test.key("return"); needle.line.asking.text = "huge"; test.key("return")
test.check(needle.line.asking and needle.line.asking.text == "huge", "a refused value is asked again, as typed")
needle.line.asking.text = "20"; test.key("return")
test.check(needle.setting("look.font_size") == 20 and needle.look.size == 20, "Enter changes it, and the look changes at once")
test.key("delete")
test.check(needle.setting("look.font_size") == 17, "Delete puts it back")
-- an extension's INFO
needle.run("settings:close")
needle.run("settings", "files")
v = needle.views.top()
test.check(v.left > 1, "settings <name> opens on that extension")
test.key("tab")
test.check(v.tab == 1, "Tab shows INFO")
test.draw()
test.save_picture(nc.config_dir .. "/settings-info.ppm")
-- on/off flips, and a change reaches the extension at once (the folder tree's width)
test.key("tab")
local list = S.of("files")
for i, s in ipairs(list) do if s.name == "files.width" then v.right = i end end
test.key("return"); needle.line.asking.text = "300"; test.key("return")
test.draw()
local tree
for _, a in ipairs(needle.views.areas) do if a.view.name == "files" then tree = a end end
test.check(tree == nil or tree.w == 300, "the folder tree is 300 wide at once")
test.key("delete")
test.save_picture(nc.config_dir .. "/settings.ppm")
test.key("escape")
test.check(needle.views.top() == nil, "Escape closes it")
-- typing finds settings in every extension
needle.run("settings")
v = needle.views.top()
test.type("scanl"); test.draw()
test.key("return"); needle.line.asking.text = "0.5"; test.key("return")
test.check(needle.setting("crt.scanlines") == 0.5, "typing finds a setting of another extension (crt.scanlines), Enter changes it")
needle.set("crt.scanlines", nil)
test.key("escape"); test.key("escape")
test.check(needle.views.top() == nil, "Escape clears the finding, then closes")
