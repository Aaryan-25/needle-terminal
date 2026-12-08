-- sdk/python/needle.py: a Python extension written with the helper, every piece working
if not os.execute("command -v python3 >/dev/null 2>&1") then test.check(true, "no python3: skipped") return end
local E = needle.extensions
local dir = nc.config_dir .. "/extensions/pysdk"
nc.make_folder(dir)
for _, f in ipairs { "extension.txt", "main.py" } do
  local i = io.open(nc.data_dir .. "/tests/programs/pysdk/" .. f); local o = io.open(dir .. "/" .. f, "w"); o:write(i:read("a")); i:close(); o:close()
end
E.find_new(); E.turn_on("pysdk")
test.check(test.wait(5, function() return needle.commands.list["pysdk:hi"] ~= nil end), "its @ext.command arrives (named pysdk:hi)")
test.key("ctrl+alt+f9")
test.check(test.wait(3, function() return needle.line.message == "hi 3" end), "its key runs it, and ext.setting reads extension.txt's default")
test.check(needle.call("pysdk.double", 21) == "42", "@ext.action makes a touch point that answers")
test.check(test.journal_has("can't replace doc.save"), "@ext.replace on a core point is refused, with the reason")
needle.show(needle.Doc.new()); test.type("aqb")
test.check(needle.main.doc.lines[1] == "ab", "@ext.before stops a letter (ext.STOP)")
needle.set("pysdk.size", 5)
test.check(test.wait(3, function() return test.journal_has("heard size=5") end), "@ext.setting_changed hears it as a number")
needle.main.doc:insert("mark me")
test.wait(2, function() local r = E.by_name.pysdk; return r.marks and next(r.marks) ~= nil end)
test.check(#test.marks("pysdk") == 1 and test.marks("pysdk")[1].c2 == 5 and E.by_name.pysdk.looks, "ext.fields reads a change; ext.mark and ext.line_look send marks and looks (test.marks sees them)")
needle.run("pysdk:panel"); test.wait(1, function() test.draw(); return test.journal_has("panel is") end)
test.check(test.journal_has("panel is 200x") and test.panel("pysdk", "box")[1] == "clear #0000ff", "ext.panel docks one, @p.on_size hears its size, test.panel sees what it drew")
needle.run("pysdk:errors")
test.check(test.wait(3, function() return test.journal_has("cursor ") end), "calls answer: measure, cursor")
test.check(test.journal_has("refused: look.text isn't pysdk's setting"), "a refused call raises NeedleError with Needle's reason")
