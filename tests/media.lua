-- media: pictures in a panel, zoom and pages; PDFs and documents need their tools (and say so when missing)
local dir = nc.config_dir
-- a 4 × 2 picture, written as PPM (stb reads it)
local f = io.open(dir .. "/pic.ppm", "wb"); f:write("P6\n4 2\n255\n", string.rep("\255\0\0", 8)); f:close()
needle.open(dir .. "/pic.ppm")
local P = needle.panels
test.check(P.active and P.active.title == "pic.ppm" and needle.focus == P.active.view, "a picture opens in a panel, with the keyboard")
test.draw()
test.check(needle.extensions.by_name.media.runtime_errors == 0, "it draws")
local v = needle.focus
test.key("=")
test.check(v.zoom ~= nil, "= zooms in")
test.key("0")
test.check(v.zoom == nil, "0 fits it again")
f = io.open(dir .. "/pic2.ppm", "wb"); f:write("P6\n2 2\n255\n", string.rep("\0\255\0", 4)); f:close()
test.key("right")
test.check(v.path:match("pic2.ppm$") and P.active.title == "pic2.ppm", "→ shows the next picture in its folder")
test.key("right")
test.check(v.path:match("/pic.ppm$"), "and goes round")
local text = nc.config_dir .. "/plain.txt"
f = io.open(text, "w"); f:write("words"); f:close()
needle.open(text)
test.check(needle.main.doc.lines[1] == "words", "text files still open on the page")
-- a PDF (made with a tool if one is here; else checked that it says what's missing)
if os.execute("command -v pdftoppm >/dev/null 2>&1") and os.execute("command -v convert >/dev/null 2>&1") then
  os.execute("convert -size 200x100 xc:white -draw 'text 10,50 \"page one\"' " .. dir .. "/p1.png && convert " .. dir .. "/p1.png " .. dir .. "/p1.png " .. dir .. "/two.pdf 2>/dev/null")
  if nc.info(dir .. "/two.pdf") then
    needle.open(dir .. "/two.pdf")
    test.check(P.active.title == "two.pdf" and #needle.focus.pages == 2, "a PDF opens as its pages (" .. tostring(needle.focus.pages and #needle.focus.pages) .. ")")
    test.key("pagedown")
    test.check(needle.focus.page == 2, "PageDown: the next page")
  end
else
  f = io.open(dir .. "/x.pdf", "w"); f:write("%PDF-1.4"); f:close()
  needle.open(dir .. "/x.pdf")
  test.check(needle.line.message and needle.line.message:find("poppler"), "no PDF tools: it says what to install")
end
-- a Word document, as its words (when pandoc is here)
if os.execute("command -v pandoc >/dev/null 2>&1") then
  local md = dir .. "/w.md"
  f = io.open(md, "w"); f:write("Hello from a **Word** file\n"); f:close()
  os.execute("pandoc " .. md .. " -o " .. dir .. "/w.docx")
  needle.open(dir .. "/w.docx")
  test.check(needle.main.doc.lines[1] == "Hello from a Word file", "a .docx opens as its words (" .. tostring(needle.main.doc.lines[1]) .. ")")
  test.check(needle.main.doc.path == nil, "…on a new page, so saving never overwrites the document")
end
