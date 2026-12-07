-- colours: cutting lines into pieces, comments over many lines, drawing
local C = needle.colours
test.check(C and needle.extensions.by_name.colours.status == "on", "colours comes with Needle and is on")
local function kinds(lang, s, state)
  local pieces, st = C.cut(C.languages[lang], s, state)
  local out = {}
  for _, p in ipairs(pieces) do out[#out + 1] = p[1] .. ":" .. p[2] end
  return table.concat(out, "|"), st
end
test.check(kinds("lua", 'local x = "hi" -- note') == 'keyword:local|plain: x = |string:"hi"|plain: |comment:-- note', "Lua: keyword, string, comment (" .. kinds("lua", 'local x = "hi" -- note') .. ")")
test.check(kinds("lua", "x = 42") == "plain:x = |number:42", "numbers")
local k, st = kinds("c", "int a; /* starts")
test.check(st == "comment" and k:find("comment:/* starts", 1, true), "a comment that goes on: the next line starts inside it")
test.check(kinds("c", "still */ int b", "comment"):find("^comment:still %*/|plain: |keyword:int"), "…and ends where it ends")
test.check(kinds("c", "#include <stdio.h>"):find("^hash:"), "C: # lines")
test.check(kinds("python", "def f(): return 'x'"):find("keyword:def", 1, true), "Python")
test.check(kinds("markdown", "# Title") == "heading:# Title", "Markdown headings")
test.check(kinds("lua", 's = "a \\" b"') == 'plain:s = |string:"a \\" b"', "an escaped quote stays inside")
-- drawing a whole file, and editing in the middle of a block comment
local p = nc.config_dir .. "/x.c"
local f = io.open(p, "w"); f:write("int a;\n/* one\ntwo */\nint b;\n"); f:close()
needle.open(p); test.draw()
needle.main.doc:set_cursor(2, 1); needle.main.doc:insert("// ")
test.draw()
test.check(needle.extensions.by_name.colours.runtime_errors == 0, "draws a file, and again after an edit, without errors")
needle.set("colours.theme", "colour"); test.draw()
test.check(needle.call("colours.kind", "keyword") == "#c792ea", "theme colour")
needle.set("colours.theme", "mono")
