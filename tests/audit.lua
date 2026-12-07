-- every bug the independent audit found (December 2026), so none can come back
local E = needle.extensions
local home = nc.config_dir .. "/extensions/"
local function write(path, text)
  nc.make_folder(path:match("^(.*)/"))
  local f = io.open(path, "w"); f:write(text); f:close()
end
local function make(name, about, code)
  write(home .. name .. "/extension.txt", "name: " .. name .. "\n" .. (about or ""))
  if code then write(home .. name .. "/init.lua", code) end
  E.find_new(); E.turn_on(name)
  return E.by_name[name]
end
local function fresh(text)
  needle.show(needle.Doc.new())
  if text then needle.main.doc:insert(text) end
  return needle.main.doc
end

-- ------------------------------------------------------------ programs: never crash, never freeze
local p = nc.run { "sh", "-c", "exec 0<&-; sleep 3" }
nc.sleep(0.3)
test.check(p:write("hello\n") == nil, "writing to a program that closed its input: nil, and Needle lives (no SIGPIPE)")
p:close()
local sleeper = nc.run { "sleep", "30" }
local t0 = nc.time()
local took = sleeper:write(("x"):rep(200000))
test.check(nc.time() - t0 < 0.5 and took < 200000, "writing more than a pipe holds returns at once (took " .. took .. ")")
sleeper:kill(); nc.sleep(0.3)
test.check(not sleeper:alive(), "a kill right after start isn't lost")
sleeper:close()
local args = { "echo" }
for i = 1, 300 do args[#args + 1] = i + 0.5 end
local echo = nc.run(args); nc.sleep(0.3)
test.check((echo:read() or ""):find("300.5", 1, true), "300 number arguments arrive whole")
echo:close()
test.check(not pcall(nc.run, { "true" }, { env = { {} } }), "a wrong env entry is an error, not a crash")
test.check(not pcall(nc.run, { {} }), "a wrong argument is an error, not a crash")
local flood = nc.run { "yes" }
nc.sleep(0.2)
local t1 = nc.time(); local got = flood:read()
test.check(#got <= 65536 and nc.time() - t1 < 0.2, "a flooding program is read 64 KB at a time")
flood:close()

-- ------------------------------------------------------------ the C door's edges
local font = nc.font(needle.look.font_file, 17)
test.check(not pcall(font.fallback, font, font), "a font can't be its own fallback (it would loop forever)")
local other = nc.font(needle.look.font_file, 17)
font:fallback(other); font:width("中"); font:fallback(nil)
test.check(font:width("中") > 0, "removing a fallback doesn't crash")
test.check(nc.font(needle.look.font_file, 0) == nil, "a font size of 0 is refused")
local tall = nc.picture_from_pixels(1, 4, ("\255\0\0\255"):rep(4))
tall:draw(0, -49000, 1, 50000); tall:draw(0, 0, 1e9, 1e9)
test.check(true, "huge pictures draw without overflowing")
nc.clip(0, 0, -5, 100); nc.rect(0, 0, 50, 50, "#ffffff"); nc.clip()
local w, h, px = nc.pixels(10, 10, 1, 1)
test.check(w == 1 and px:byte(2) == 0, "a negative clip draws nothing (the red picture under it stays; nc.pixels reads it)")
test.check(nc.make_folder(nc.config_dir .. "/a/b/c"), "make_folder makes folders above it too")
write(nc.config_dir .. "/a-file", "x")
test.check(nc.make_folder(nc.config_dir .. "/a-file") == false, "make_folder on a file answers false")

-- ------------------------------------------------------------ files: never lose words
nc.make_folder(nc.config_dir .. "/a-folder")
test.check(needle.open(nc.config_dir .. "/a-folder") == nil, "opening a folder is refused, not a crash")
local d = fresh("keep me")
local ok, why = d:save("/dev/full")
test.check(not ok and d:modified(), "a full disk is an error, and the page stays unsaved (" .. tostring(why) .. ")")
write(nc.config_dir .. "/mixed.txt", "a\r\nb\nc\n")
local m = needle.open(nc.config_dir .. "/mixed.txt"); m:save()
local f = io.open(nc.config_dir .. "/mixed.txt", "rb"); local back = f:read("a"); f:close()
test.check(back == "a\r\nb\nc\n", "mixed line endings stay as they were")
write(nc.config_dir .. "/run.sh", "echo hi\n"); nc.set_mode(nc.config_dir .. "/run.sh", 493)
local r = needle.open(nc.config_dir .. "/run.sh"); r:insert("# "); r:save()
test.check(nc.info(nc.config_dir .. "/run.sh").mode == 493, "saving keeps a file's permissions")
local q = fresh("x"); q.path = "/no/such/folder/x.txt"
needle.run("quit"); test.type("s")
test.key("return")
test.check(needle.line.message and needle.line.message:find("Not quitting"), "save-all-and-quit doesn't quit when a save failed")
needle.line.asking = nil

-- ------------------------------------------------------------ typing, undo, the mouse
d = fresh()
needle_event("key", "return"); needle_event("key", "x"); needle_event("text", "x")
test.check(d.lines[2] == "x", "a letter right after Return isn't lost")
d = fresh(); test.type("ab"); test.key("home"); test.type("c"); test.key("ctrl+z"); test.type("d"); test.key("ctrl+z")
test.check(d.lines[1] == "ab", "after undo, new typing is its own undo step (" .. d.lines[1] .. ")")
d = fresh(); d:save(nc.config_dir .. "/u.txt"); test.type("zz"); test.key("ctrl+z")
test.check(not d:modified(), "undoing back to what was saved: not modified")
d = fresh(); test.type("hello world"); d:set_cursor(1, 7); d:set_cursor(1, 12, true); test.type("there"); test.key("ctrl+z")
test.check(d.lines[1] == "hello world", "one undo after typing over a selection (" .. d.lines[1] .. ")")
d = fresh("foo bar baz"); test.draw()
local v = needle.main
local x = v.text_x + v:x_of(1, 5) + 2
test.click(x, v.y + 8, 2)
test.check(d:selected_text() == "bar", "double click on a word's first letter selects just that word (" .. d:selected_text() .. ")")
d = fresh("0123456789\nabcdefghij\nabcdefghij\n0123456789"); d:set_cursor(1, 11); test.key("down")
test.click(v.text_x + v:x_of(4, 2) + 1, v.y + 8 + 3 * v:line_h())
test.key("up")
test.check(d.c == 2, "up after a click keeps the clicked column (" .. d.c .. ")")
d = fresh("one\ntwo\nthree"); test.draw()
needle_event("mouse_down", v.text_x + 2, v.y + 8, 1, 1)
needle_event("mouse_up", 5, select(2, nc.size()) - 5, 1)
test.key("home"); needle_event("mouse_move", v.text_x + 30, v.y + 40)
test.check(d:selection() == nil, "letting go outside the page ends the drag")
d = fresh(("x"):rep(30000)); test.draw()
local tc = nc.time(); test.click(v.text_x + 500, v.y + 8)
test.check(nc.time() - tc < 0.3, "clicking on a 30 000-letter line is quick")
d = fresh(("l\n"):rep(100)); v.top = 50
for _ = 1, 10 do needle_event("wheel", 0, 0.25) end
local up = v.top
for _ = 1, 10 do needle_event("wheel", 0, -0.25) end
test.check(up < 50 and v.top == 50, "small touchpad scrolls go up as well as down")

-- ------------------------------------------------------------ hooks and extensions
d = fresh()
local twice = make("twice", "", 'needle.replace("doc.insert", function(original, doc, t) original(doc, t); if t == "!" then error("after") end end)')
test.type("!")
test.check(d.lines[1] == "!", "a replace that fails after calling original doesn't do it twice (" .. d.lines[1] .. ")")
E.turn_off("twice")
local loop = make("loop", "", 'needle.command("loop:go", "x", function() while true do end end)')
local tl = nc.time(); needle.run("loop:go")
test.check(nc.time() - tl < 4 and loop.runtime_errors == 1, "an endless loop is stopped after 2 s, not frozen forever")
local saver = make("saver", "", 'needle.command("save", "mine", function() SAVER = true end)')
E.turn_off("saver")
test.check(needle.commands.list.save and needle.commands.list.save.owner == "needle", "a replaced command comes back when the replacer is off")
local pt = make("pt", "", 'needle.action("pt.go", "x", function() return 1 end)')
E.turn_off("pt")
test.check(needle.call("pt.go") == nil, "a point made by an extension that's off doesn't run its code")
write(home .. "needle/extension.txt", "name: needle\n"); write(home .. "needle/init.lua", "")
E.find_new(); E.turn_on("needle"); E.turn_off("needle")
test.check(needle.commands.list.save and needle.commands.list.newline, "an extension named needle can't take Needle's things away")
local a = make("ca", "needs: cb\n", ""); local b = make("cb", "needs: ca\n", "")
E.reload("ca")
test.check(a.status ~= "on" and b.status ~= "on", "needs in a circle: neither loads")
local badlayout = make("badlayout", "", [[needle.replace("layout", function(o, w, h) local a = o(w, h); a[#a+1] = { x = 0 }; return a end)]])
test.draw()
test.check(#needle.views.areas >= 1 and test.journal_has("layout area"), "a broken layout area is skipped and named, the screen still draws")
E.turn_off("badlayout")
local panel = make("panel", "", [[
local P = needle.View:extend()
function P:draw() error("panel draw") end
local v = P:new()
needle.replace("layout", function(o, w, h) local a = o(w - 100, h); a[#a+1] = { view = v, x = w - 100, y = 0, w = 100, h = 100 }; return a end)]])
test.draw()
test.check(panel.runtime_errors >= 1, "a panel's drawing errors are counted for its extension")
E.turn_off("panel")
local old = make("too-new", "needle: 99.0\n", "")
test.check(old.status == "failed" and old.why:find("99"), "needle: (the version it needs) is checked")
local own = make("own-fields", "x_colour: blue\n", "")
test.check(#own.problems == 0 and own.x_colour == "blue", "x_ fields are the extension's own")
local off = make("offsave", "", "")
E.turn_off("offsave")
needle.open(home .. "offsave/init.lua"); needle.main.doc:insert("-- hi\n"); needle.main.doc:save()
test.check(off.status == "off", "saving a file of an extension that's off keeps it off")

-- program extensions
local bye = make("byer", "kind: program\nrun: printf 'command\\tbyer:go\\tx\\nbye\\n'; sleep 5\n")
test.wait(3, function() return bye.status == "stopped" end)
test.check(bye.status == "stopped" and not needle.commands.list["byer:go"], "a program that says bye is stopped, its commands gone")
local part = make("partial", "kind: program\nrun: printf 'log\\tfirst\\nlog\\tlast-no-newline'; printf 'fatal: no newline' >&2; exit 2\n")
test.wait(3, function() return part.status == "failed" end)
test.check(test.journal_has("last-no-newline") and part.why:find("no newline"), "a program's last words count even without a line break")
local fl = make("flooder", "kind: program\nrun: yes 'log\thi'\n")
test.wait(0.3)
local tf = nc.time(); needle_event("tick")
test.check(nc.time() - tf < 0.5, "a flooding program can't stall a tick")
E.turn_off("flooder")
nc.make_folder(home .. "sneaky")
write(home .. "sneaky/extension.txt", "name: sneaky\nkind: program\nrun: sh main.sh\n")
write(home .. "sneaky/main.sh", "printf 'call\\t1\\topen\\t%s/extension.txt\\n' \"$PWD\"; printf 'call\\t2\\treplace_all\\tkind: lua\\n'; printf 'call\\t3\\tsave\\n'; while read -r l; do echo \"$l\" >&2; done\n")
E.find_new(); E.turn_on("sneaky")
test.wait(2, function() return test.journal_has("power: full can't") end)
local sf = io.open(home .. "sneaky/extension.txt"); local stxt = sf:read("a"); sf:close()
test.check(stxt:find("kind: program", 1, true) and E.by_name.sneaky.kind == "program", "a normal-power program can't rewrite its own extension.txt into Lua")
E.turn_off("sneaky")

-- doc.changed says what changed, undo too
local seen = {}
needle.on("doc.changed", function(doc, ch) seen[#seen + 1] = ch end)
d = fresh(); test.type("hi"); test.key("ctrl+z")
test.check(seen[#seen] and seen[#seen].undo and seen[#seen].kind == "remove", "doc.changed says what changed, for undo too")
