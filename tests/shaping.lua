-- shaping (HarfBuzz): Hindi letters join. Skipped when Needle was built without HarfBuzz or no Hindi font is here.
if not nc.can_shape() then
  local f = nc.font(needle.look.font_file, 17)
  test.check(f:shape("x") == nil, "without HarfBuzz, font:shape answers nil and why")
  return
end
local p = io.popen("fc-match -f '%{file}' ':lang=hi' 2>/dev/null"); local path = p:read("a"); p:close()
local font = path ~= "" and nc.font(path, 30)
if not font then test.check(true, "no Hindi font: skipped") return end
local list, width = font:shape("नमस्ते")
test.check(#list < utf8.len("नमस्ते"), "स्त joins into fewer glyphs than letters (" .. #list .. " for " .. utf8.len("नमस्ते") .. ")")
test.check(width > 0 and list[1].at == 1, "each glyph says which byte it came from")
font:glyphs(list, 0, 0, "#ffffff")
local ar = font:shape("abc", { direction = "rtl" })
test.check(ar[1].at == 3, "right-to-left shaping puts the last letter first")
