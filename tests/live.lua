-- live: a program's output, and an HTML page as a picture, made again on every save
local dir = nc.config_dir
local f = io.open(dir .. "/hi.py", "w"); f:write("print('hello from python')\n"); f:close()
needle.open(dir .. "/hi.py")
test.key("ctrl+alt+l")
local P = needle.panels
test.check(P.active and P.active.title == "live", "Ctrl+Alt+L opens the live view in a panel")
local v = P.active.view
test.wait(10, function() return v.lines[1] == "hello from python" end)
test.check(v.lines[1] == "hello from python", "it shows what the program printed (" .. tostring(v.lines[1]) .. ")")
needle.main.doc:set_cursor(1, 1); needle.main.doc:insert("print('again')\n"); needle.main.doc:save()
test.wait(10, function() return v.lines[1] == "again" end)
test.check(v.lines[1] == "again" and v.lines[2] == "hello from python", "saving makes it again")
-- typing, then a pause: it runs what's on the page, without saving
needle.set("live.pause", 0.3); needle.set("live.while_typing", true)
needle.main.doc:set_cursor(1, 1); needle.main.doc:insert("print('typed')\n")
test.wait(10, function() return v.lines[1] == "typed" end)
test.check(v.lines[1] == "typed" and needle.main.doc:modified(), "a pause in typing runs it again, unsaved")
needle.set("live.pause", nil)
f = io.open(dir .. "/bad.py", "w"); f:write("raise SystemExit('broken on purpose')\n"); f:close()
needle.open(dir .. "/bad.py"); test.key("ctrl+alt+l")
test.wait(10, function() return v.state:find("exit code", 1, true) end)
test.check(v.state:find("exit code 1", 1, true) and table.concat(v.lines, "\n"):find("broken on purpose"), "errors and the exit code are shown")
