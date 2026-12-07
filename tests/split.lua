-- what comes with Needle as extensions really is separate: the core works without them, and they come back
local E = needle.extensions
for _, name in ipairs { "bridge", "word-editing", "command-palette", "position", "menu" } do
  test.check(E.by_name[name] and E.by_name[name].status == "on", name .. " comes with Needle and is on")
end
-- a program extension waits for the bridge
local home = nc.config_dir .. "/extensions/prog/"
nc.make_folder(home)
local f = io.open(home .. "extension.txt", "w"); f:write("name: prog\nkind: program\nrun: printf 'command\\tprog:x\\tx\\n'; sleep 30\n"); f:close()
E.find_new(); E.turn_on("prog")
test.wait(2, function() return needle.commands.list["prog:x"] end)
test.check(E.by_name.prog.status == "on" and needle.commands.list["prog:x"], "a program extension runs while the bridge is on")
E.turn_off("bridge")
test.check(E.by_name.prog.status == "waiting" and needle.bridge == nil and not needle.commands.list["prog:x"], "bridge off: program extensions wait, their commands go")
E.turn_on("bridge")
test.wait(2, function() return needle.commands.list["prog:x"] end)
test.check(E.by_name.prog.status == "on" and needle.commands.list["prog:x"], "bridge back: they start again")
E.turn_off("prog")
-- the bare notepad without the word, palette and position extensions
for _, name in ipairs { "word-editing", "command-palette", "position" } do E.turn_off(name) end
needle.show(needle.Doc.new())
test.type("hello world")
test.key("ctrl+left")
test.check(needle.main.doc.c == 12, "word-editing off: Ctrl+← does nothing")
test.key("home"); test.check(needle.main.doc.c == 1, "core Home goes to the line's start")
test.key("shift+end"); test.key("ctrl+c")
test.check(nc.clipboard() == "hello world", "core selecting and copying still work")
test.key("backspace")
test.check(needle.main.doc.lines[1] == "", "core deleting still works")
test.check(needle.commands.list["run-command"] == nil, "palette off: no run-command")
local s = needle.call("status", needle.main.doc)
test.check(not table.concat(s.right, " "):find("line "), "position off: no line/col on the bottom line")
for _, name in ipairs { "word-editing", "command-palette", "position" } do E.turn_on(name) end
needle.main.doc:insert("one two"); test.key("ctrl+left")
test.check(needle.main.doc.c == 5, "word-editing back on: Ctrl+← jumps a word")
