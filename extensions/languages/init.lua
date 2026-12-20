-- languages: writing in other languages.
--   languages.list    the languages you write, by code ("hi" Hindi, "mr" Marathi, "pa" Punjabi, "ar" Arabic …)
--   languages.fonts   their fonts (TTF paths, by commas); empty: found by asking the system (fc-match :lang=code)
-- What it does:
--   letters    the page's font gets the language fonts as fallbacks, so every letter shows everywhere
--   joining    on the page, words in those scripts are shaped (font:shape, needs HarfBuzz) so letters join:
--              क + ् + ष → क्ष. The cursor and clicks follow the joined shapes (DocView.measure).
--   typing     what an input method is still composing shows at the cursor, underlined (signal "composing")
-- Not yet: lines that mix left-to-right and right-to-left words are drawn left to right (no bidi).

local ext = ...
local DocView = needle.DocView

local L = { fonts = {}, composing = "" }
needle.languages = L

-- ------------------------------------------------------------------ fonts
-- HOW find_fonts() WORKS: if languages.fonts lists files, use them. Otherwise ask fontconfig for a font for each
-- language code in languages.list (the code is cleaned first so it can't break the shell command). Load each
-- once; a file that isn't a font is noted in the journal.
local function find_fonts()
  local paths = {}
  local given = tostring(ext.get("fonts") or "")
  if given ~= "" then
    for p in given:gmatch("[^,]+") do paths[#paths + 1] = p:match("^%s*(.-)%s*$") end
  else
    for code in tostring(ext.get("list") or ""):gmatch("[^,%s]+") do
      local h = io.popen("fc-match -f '%{file}' ':lang=" .. code:gsub("[^%w_-]", "") .. "' 2>/dev/null")
      local p = h and h:read("a") or ""
      if h then h:close() end
      if p ~= "" then paths[#paths + 1] = p end
    end
  end
  local fonts, seen = {}, {}
  for _, p in ipairs(paths) do
    if not seen[p] then
      seen[p] = true
      local f = nc.font(p, needle.look.size or 17)
      if f then fonts[#fonts + 1] = f else ext.log("not a font: " .. p) end
    end
  end
  return fonts
end

-- apply(): chain the fonts as fallbacks: page font -> first language font -> second ... so any letter the page font
-- lacks is found further down the chain. Shaping is on only if Needle has HarfBuzz and a language font exists.
-- The shape cache is emptied (sizes may have changed). Re-run when a languages. or look. setting changes (one tick
-- later, so look.lua has already made its new font).
local function apply()
  L.fonts = find_fonts()
  local last = needle.look.font                        -- the page's font → first language font → second …
  for _, f in ipairs(L.fonts) do
    if f ~= last then pcall(last.fallback, last, f); last = f end
  end
  L.script = L.fonts[1]
  L.shaping = nc.can_shape() and L.script ~= nil
  L.cache = {}
  nc.redraw()
end
needle.on("setting.changed", function(name)
  if name:match("^languages%.") or name:match("^look%.") then needle.later(0, apply) end   -- (after look has made its new font)
end)

-- ------------------------------------------------------------------ cutting a line: plain letters / other scripts
-- runs(): cuts a line into pieces: plain ASCII text, and stretches of non-ASCII bytes (other scripts).
-- shaped(): shapes a piece once and remembers the result (glyph list and width) by its text.
-- needs_us(): only lines with non-ASCII letters, and only if shaping is possible, are drawn here.
local function runs(s)                                 -- { {text, other_script}, … }
  local out, i = {}, 1
  while i <= #s do
    local a, b = s:find("^[\1-\127]+", i)
    if a then out[#out + 1] = { s:sub(a, b), false }; i = b + 1
    else
      a, b = s:find("^[\128-\255]+", i)
      out[#out + 1] = { s:sub(a, b), true }; i = b + 1
    end
  end
  return out
end
local function shaped(text)                            -- (each run shaped once, then remembered)
  local c = L.cache[text]
  if not c then
    local list, w = L.script:shape(text)
    c = { list = list or {}, w = w or 0 }
    L.cache[text] = c
  end
  return c
end
local function needs_us(s) return L.shaping and s:find("[\128-\255]") ~= nil end

-- ------------------------------------------------------------------ drawing joined letters
-- Drawing a line with other scripts: ASCII pieces with the normal font, other pieces as shaped glyphs from the
-- language font, lifted so both stand on the same baseline. Other lines are drawn the usual way.
needle.replace("page.draw_line", function(original, view, doc, l, x, y)
  local s = DocView.expand(doc.lines[l])
  if not needs_us(s) then return original(view, doc, l, x, y) end
  local font = needle.look.font
  local lift = font:ascent() - L.script:ascent()        -- (both stand on the same line)
  for _, r in ipairs(runs(s)) do
    if r[2] then
      local sh = shaped(r[1])
      L.script:glyphs(sh.list, x, y + lift, needle.look.text)
      x = x + sh.w
    else
      x = font:text(r[1], x, y, needle.look.text)
    end
  end
end)

-- the cursor and clicks: measured the same way
-- DocView.measure is replaced so the cursor and clicks use the SAME widths as the drawing above (else the cursor
-- would drift on joined letters). The old one is put back when this extension goes off.
local plain = DocView.measure
DocView.measure = function(view, s, c)
  local prefix = DocView.expand(s:sub(1, c - 1))
  if not needs_us(prefix) then return plain(view, s, c) end
  local w, font = 0, needle.look.font
  for _, r in ipairs(runs(prefix)) do w = w + (r[2] and shaped(r[1]).w or font:width(r[1])) end
  return w
end

-- ------------------------------------------------------------------ what an input method is composing
-- What an input method is still composing is drawn dim and underlined just after the cursor.
needle.on("composing", function(text) L.composing = text or ""; nc.redraw() end)
needle.after("page.draw_cursor", function(_, view, doc, x, y, h)
  if L.composing == "" then return end
  local font = needle.look.font
  local w = font:text(L.composing, x + 3, y, needle.look.dim) - (x + 3)
  nc.rect(x + 3, y + h - 3, w, 1, needle.look.dim)
end)

ext.cleanup(function()
  DocView.measure = plain
  pcall(needle.look.font.fallback, needle.look.font, nil)
  needle.languages = nil
end)
apply()
if not nc.can_shape() then ext.log("Needle was built without HarfBuzz: other scripts show their letters, but don't join") end
