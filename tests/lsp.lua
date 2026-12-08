-- lsp: a language server's errors as marks, hover, completion, go to definition (with pyright, if installed)
local E = needle.extensions
if not os.execute("command -v pyright-langserver >/dev/null 2>&1") or not os.execute("command -v python3 >/dev/null 2>&1") then
  test.check(true, "no pyright or python3 here: skipped") return
end
local proj = nc.config_dir .. "/data/lsp/proj"        -- (inside its wall: its own data folder)
nc.make_folder(nc.config_dir .. "/data"); nc.make_folder(nc.config_dir .. "/data/lsp"); nc.make_folder(proj)
local f = io.open(proj .. "/main.py", "w")
f:write("def greet(name: str) -> str:\n    return 'hi ' + name\n\nprint(greet(42))\nprint(undefined_thing)\ngre")
f:close()
test.wait(5, function() return needle.commands.list["lsp:hover"] ~= nil end)
needle.open(proj .. "/main.py")
local rec = E.by_name.lsp
test.check(test.wait(30, function() return rec.marks and rec.marks[proj .. "/main.py"] and #rec.marks[proj .. "/main.py"] > 0 end),
  "pyright's errors arrive as marks on the page")
local lines = {}
for _, m in ipairs(rec.marks[proj .. "/main.py"] or {}) do lines[m.l] = true end
test.check(lines[4] and lines[5], "on the right lines (4: a number for a str, 5: an unknown name)")
test.draw()
-- go to definition: from greet( on line 4 to line 1
local doc = needle.main.doc
doc:set_cursor(4, 8)
test.key("f12")
test.check(test.wait(15, function() return doc.l == 1 end), "F12 goes to where greet is defined")
-- hover
doc:set_cursor(1, 6)
test.key("f1")
test.check(test.wait(15, function() return (needle.line.message or ""):find("greet", 1, true) ~= nil end), "F1 says what's under the cursor (" .. tostring(needle.line.message) .. ")")
-- completion: "gre" at the end → greet
doc:set_cursor(6, 4)
test.key("ctrl+space")
test.check(test.wait(15, function() return needle.line.asking ~= nil end), "Ctrl+Space offers completions")
if needle.line.asking then
  local first = needle.line.asking.suggest("gre")[1]
  test.check(first == "greet", "greet is offered (" .. tostring(first) .. ")")
  needle.line.asking.text = "greet"; test.key("return")
  test.check(test.wait(5, function() return doc.lines[6] == "greet" end), "Enter completes the word")
end
