-- the extension system: loading, failing in every way, needs, on/off, reload, hooks, programs, the menu
local E = needle.extensions
local home = nc.config_dir .. "/extensions/"

local function write(path, text)
  nc.make_folder(path:match("^(.*)/"))
  local f = io.open(path, "w"); f:write(text); f:close()
end
local function make(name, about_lines, code, file)
  write(home .. name .. "/extension.txt", "name: " .. name .. "\n" .. (about_lines or ""))
  if code then write(home .. name .. "/" .. (file or "init.lua"), code) end
  E.find_new()
  E.turn_on(name, true)                -- (as the manager does: you allow what it asks for)
  return E.by_name[name]
end

-- ------------------------------------------------------------ the menu comes with Needle and is on
test.check(E.by_name.menu and E.by_name.menu.status == "on", "the menu is on")

-- ------------------------------------------------------------ a good Lua extension
local good = make("good", "about: A good one.\nkind: lua\n", [[
local ext = ...
ext.setting("word", "hi", "a word")
needle.command("good:say", "says", function() needle.say(ext.get("word")) end)
needle.key("ctrl+alt+g", "good:say")
needle.after("doc.save", function(ok) good_saves = (good_saves or 0) + 1 end)
needle.action("good.point", "good's own point", function(x) return x * 2 end, { args = "x" })
]])
test.check(good.status == "on", "a good extension turns on (" .. tostring(good.why) .. ")")
test.check(needle.commands.list["good:say"] ~= nil, "its command exists")
test.key("ctrl+alt+g")
test.check(needle.line.message == "hi", "its key runs its command, with its setting")
test.check(needle.call("good.point", 21) == 42, "its own touch point works")
needle.main.doc:save(nc.config_dir .. "/x.txt")
test.check(good_saves == 1, "its after-hook ran")
test.check(#needle.touch.hooks_of("good") == 1, "the menu can see its hook")

-- ------------------------------------------------------------ failing in every way
local syn = make("syntax", "", "local x = = 1\n")
test.check(syn.status == "failed", "a syntax error fails")
test.check(syn.where and syn.where:match("syntax/init.lua:1$"), "…with the file and line (" .. tostring(syn.where) .. ")")

local run = make("runtime", "", "needle.command('runtime:x', 'x', function() end)\nlocal t = nil\nprint(t.oops)\n")
test.check(run.status == "failed", "an error while loading fails")
test.check(run.where and run.where:match("runtime/init.lua:3$"), "…at the right line (" .. tostring(run.where) .. ")")
test.check(needle.commands.list["runtime:x"] == nil, "…and what it made before failing is taken away")
test.check(run.trace and run.trace:find("traceback"), "…with a traceback")

local none = make("no-about", nil, nil)
test.check(none.status == "failed" and none.why:find("init.lua"), "no code file: fails, saying which file")

write(home .. "noabout/init.lua", "x = 1")
E.find_new(); E.turn_on("noabout")
test.check(E.by_name.noabout.status == "failed" and E.by_name.noabout.why:find("extension.txt"), "no extension.txt: fails, saying so")

local odd = make("odd", "colour: blue\nnot a line\n", "")
test.check(odd.status == "on" and #odd.problems == 2, "mistakes in extension.txt are listed, not fatal")

local wrongkind = make("wrongkind", "kind: python\n", "")
test.check(wrongkind.status == "failed", "an unknown kind fails")

-- ------------------------------------------------------------ needs
local waits = make("waits", "needs: nothing-like-this\n", "")
test.check(waits.status == "waiting" and waits.why:find("nothing%-like%-this"), "a missing need: waiting, with why")
local child = make("child", "needs: good\n", "needle.command('child:x', 'x', function() end)")
test.check(child.status == "on", "a need that's on: on")
E.turn_off("good")
test.check(good.status == "off" and child.status == "waiting", "turning off what it needs puts it to sleep")
test.check(needle.commands.list["good:say"] == nil and needle.commands.list["child:x"] == nil, "…and their commands go")
test.check(#needle.touch.hooks_of("good") == 0, "…and their hooks go")
E.turn_on("good")
test.check(good.status == "on" and child.status == "on", "turning it on again wakes what waited")

-- ------------------------------------------------------------ errors after loading never stop Needle
local flaky = make("flaky", "", [[
needle.before("doc.insert", function() error("flaky before") end)
needle.replace("page.draw_line", function(original, ...) error("flaky draw") end)
]])
test.check(flaky.status == "on", "flaky loads")
local d = needle.main.doc
needle.show(needle.Doc.new())
test.type("still works")
test.check(needle.main.doc.lines[1] == "still works", "a failing before-hook is skipped: typing still works")
test.draw()
test.check(flaky.runtime_errors >= 2, "its errors are counted (" .. flaky.runtime_errors .. ")")
test.check(test.journal_has("flaky draw"), "…and written in the journal")
E.turn_off("flaky")

-- ------------------------------------------------------------ STOP
local stopper = make("stopper", "", [[needle.before("key", function(k) if k == "ctrl+a" then return needle.STOP, true end end)]])
needle.main.doc:set_cursor(1, 1)
test.key("ctrl+a")
test.check(needle.main.doc:selection() == nil, "before + needle.STOP stops a key's command")
E.turn_off("stopper")
test.key("ctrl+a")
test.check(needle.main.doc:selection() ~= nil, "turned off, the key works again")

-- ------------------------------------------------------------ reload after a fix
write(home .. "syntax/init.lua", "needle.command('syntax:fixed', 'x', function() end)\n")
E.reload("syntax")
test.check(syn.status == "on" and needle.commands.list["syntax:fixed"], "fixed and reloaded: on")
needle.open(home .. "syntax/init.lua")
needle.main.doc:insert("oops(\n")
needle.main.doc:save()
test.check(syn.status == "failed", "saving an extension's file reloads it (and shows the new failure)")

-- ------------------------------------------------------------ programs: shell and python templates, the bridge
local mk = loadfile(nc.data_dir .. "/extensions/menu/make.lua")(E.by_name.menu.api)
test.check(mk.create("shell", "sh-ext"), "made a shell extension from the template")
local sh = E.by_name["sh-ext"]
test.check(sh.status == "on", "the shell extension is on (" .. tostring(sh.why) .. ")")
test.wait(3, function() return needle.commands.list["sh-ext:hello"] ~= nil end)
test.check(needle.commands.list["sh-ext:hello"], "the shell program registered its command")
needle.run("sh-ext:hello")
test.wait(3, function() return needle.line.message and needle.line.message:find("sh%-ext") end)
test.check(needle.line.message and needle.line.message:find("Hello from sh%-ext"), "running its command makes it talk back")
needle.show(needle.Doc.new()); needle.main.doc:save(nc.config_dir .. "/y.txt")
test.wait(3, function() return test.journal_has("saved: " .. nc.config_dir .. "/y.txt") end)
test.check(test.journal_has("saved: " .. nc.config_dir .. "/y.txt"), "it hears touch points it asked for")

if os.execute("command -v python3 >/dev/null 2>&1") then
  test.check(mk.create("python", "py-ext"), "made a python extension from the template")
  test.wait(3, function() return needle.commands.list["py-ext:count"] ~= nil end)
  needle.show(needle.Doc.new()); needle.main.doc:insert("one two three")
  needle.run("py-ext:count")
  test.wait(3, function() return needle.line.message == "3 words (hello)" end)
  test.check(needle.line.message == "3 words (hello)", "python (with needle.py) reads the page and its setting, and answers (" .. tostring(needle.line.message) .. ")")
  needle.main.doc:insert(" TODO!")
  local ok, why = needle.main.doc:save(nc.config_dir .. "/todo.txt")
  test.check(not ok and not nc.info(nc.config_dir .. "/todo.txt"), "its before doc.save stops a save with TODO! on the page")
end

local crash = make("crash", "kind: program\nrun: echo broken on purpose >&2; exit 3\n")
test.wait(3, function() return crash.status == "failed" end)
test.check(crash.status == "failed" and crash.why:find("exit code 3") and crash.why:find("broken on purpose"), "a crashing program fails with its code and last words")

local weak = make("weak", "kind: program\nrun: printf 'call\\t1\\tlua\\treturn 1\\n'; read l; read l; echo \"$l\" >&2; sleep 5\n")
test.wait(3, function() return test.journal_has("power: full") end)
test.check(test.journal_has("power: full"), "the lua call needs power: full")
local strong = make("strong", "kind: program\npower: full\nrun: printf 'call\\t1\\tlua\\treturn 40+2\\n'; read l; read l; echo \"$l\" >&2; sleep 5\n")
test.wait(3, function() return test.journal_has("reply\t1\tok\t42") end)
test.check(test.journal_has("reply\t1\tok\t42"), "with power: full it runs Lua inside Needle")
E.turn_off("weak"); E.turn_off("strong")
test.check(not weak.program and not strong.program, "turning a program extension off stops its program")

-- ------------------------------------------------------------ the menu shows everything without failing
test.key("ctrl+e")
test.check(needle.views.top() == needle.menu, "Ctrl+E opens the menu")
local before = #needle.journal.of("menu")
for tab = 1, 5 do
  test.key(tostring(tab))
  for _ = 1, 60 do test.draw(); test.key("down") end
end
local menu_errors = 0
for _, e in ipairs(needle.journal.of("menu")) do if e.kind == "error" then menu_errors = menu_errors + 1 end end
test.check(menu_errors == 0, "every item of every tab draws (" .. menu_errors .. " errors)")
test.key("escape")
test.check(needle.views.top() == nil, "Escape closes it")
-- the menu: "/" finds in a tab's list
needle.run("menu")
test.key("/"); test.type("dashb"); test.key("return")
local items = needle.menu and needle.views.top() and true
test.draw()
test.check(needle.views.top() and needle.views.top().find == "dashb", "/ in the menu finds in the list as you type")
test.key("escape"); test.key("escape")
-- one of yours changed by another editor: reloaded
local od = nc.config_dir .. "/extensions/outside"
nc.make_folder(od)
local of = io.open(od .. "/extension.txt", "w"); of:write("name: outside\n"); of:close()
of = io.open(od .. "/init.lua", "w"); of:write("needle.command('outside:a', 'a', function() end)\n"); of:close()
needle.extensions.find_new(); needle.extensions.turn_on("outside")
needle.emit("extension.loaded", needle.extensions.by_name.outside)
test.wait(0.2)
of = io.open(od .. "/init.lua", "w"); of:write("needle.command('outside:b', 'b', function() end)\n"); of:close()
test.check(test.wait(3, function() return needle.commands.list["outside:b"] ~= nil end), "a change made outside Needle reloads it")
