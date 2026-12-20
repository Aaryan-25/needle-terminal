-- docview.lua: the page. Draws a document and edits it with the keys every notepad has.
--
--   needle.main          the page on the screen (a DocView); needle.main.doc is the document in it
--   needle.DocView       make more pages (a panels extension can put a second one beside the first)
--   needle.docs          every open document, newest last
--
-- Drawing is cut into touch points so an extension can change one part and keep the rest:
--   "page.draw_line"    (view, doc, l, x, y)   one line of words: colouring extensions replace this one
--   "page.draw_cursor"  (view, doc, x, y, h)
--   "page.margin"       (view, doc) → pixels   space on the left (a line-numbers extension makes room here)
--   "page.draw_margin"  (view, doc, l, x, y, w) draws in that space, once per line

-- HOW THIS FILE FITS: start.lua makes needle.main = DocView:new(). views.lua lays it out and calls its draw,
-- text, mouse and wheel. It changes the document only through doc.lua's functions (so every hook sees it).
local touch = require "touch"
local Doc = require "doc"

local DocView = needle.View:extend()
DocView.name = "page"

-- init(): a page shows one document; `top` = first visible line, `left` = how far it's scrolled sideways.
function DocView:init(doc)
  self.doc = doc or Doc.new()
  self.top = 1               -- the first line on the screen
  self.left = 0              -- pixels scrolled to the right
end

-- ------------------------------------------------------------------ measuring
-- tabs become spaces up to the next tab stop
-- HOW expand() WORKS: no tab -> unchanged. Else walk the letters counting columns; a tab becomes enough spaces
-- to reach the next multiple of tab_width (so columns line up), any other letter counts as one column.
function DocView.expand(s)
  if not s:find("\t", 1, true) then return s end
  local tw, col, out = needle.look.tab_width, 0, {}
  for ch in s:gmatch(utf8.charpattern) do
    if ch == "\t" then
      local n = tw - col % tw
      out[#out + 1] = string.rep(" ", n); col = col + n
    else out[#out + 1] = ch; col = col + 1 end
  end
  return table.concat(out)
end

-- line_h(): a line's height = the font's + 2 px. rows(): how many whole lines fit (minus one, for breathing room).
-- measure()/x_of(): how many pixels from the start of the text to byte c (tabs expanded first).
function DocView:line_h() return needle.look.font:height() + 2 end
-- DocView.measure(view, line_text, c): how wide the line's first c-1 bytes are drawn. An extension that draws lines
-- differently (joined letters, other fonts) replaces DocView.measure so the cursor and clicks stay right.
function DocView.measure(view, s, c) return needle.look.font:width(DocView.expand(s:sub(1, c - 1))) end
DocView.plain_measure = DocView.measure
function DocView:x_of(l, c) return DocView.measure(self, self.doc.lines[l], c) end
function DocView:rows() return math.max(1, math.floor((self.h or 600) / self:line_h()) - 1) end

-- the line and byte under a point on the screen
-- HOW spot() WORKS (a click -> line and byte): the line from the height (kept inside the document). Then the
-- column: walk the letters adding their widths; stop at the first letter whose MIDDLE is past the click, so a
-- click on a letter's left half puts the cursor before it, on its right half after it.
-- If an extension replaced measure(), it is asked letter by letter instead (slower but always right).
function DocView:spot(px, py)
  local doc = self.doc
  local l = math.max(1, math.min(#doc.lines, self.top + math.floor((py - self.y - 6) / self:line_h())))
  local s, want = doc.lines[l], px - self.text_x + self.left
  if DocView.measure ~= DocView.plain_measure then     -- measured another way: ask it, letter by letter
    local c = 1
    while c <= #s do
      local nxt = Doc.right_of(s, c)
      if want < (DocView.measure(self, s, c) + DocView.measure(self, s, nxt)) / 2 then break end
      c = nxt
    end
    return l, c
  end
  local font, tw = needle.look.font, needle.look.tab_width
  local c, x, col = 1, 0, 0                            -- walk the line once, adding each letter's width
  while c <= #s do
    local nxt = Doc.right_of(s, c)
    local ch = s:sub(c, nxt - 1)
    local w
    if ch == "\t" then local n = tw - col % tw; w = font:width(string.rep(" ", n)); col = col + n
    else w = font:width(ch); col = col + 1 end
    if want < x + w / 2 then break end
    x, c = x + w, nxt
  end
  return l, c
end

-- scroll so the cursor can be seen
-- show_cursor(): scroll up/down so the cursor's line is on screen, and sideways (with 40 px to spare) so its
-- column is too.
function DocView:show_cursor()
  local doc, rows = self.doc, self:rows()
  if doc.l < self.top then self.top = doc.l end
  if doc.l > self.top + rows - 1 then self.top = doc.l - rows + 1 end
  local x, w = self:x_of(doc.l, doc.c), (self.w or 800) - (self.text_x and self.text_x - self.x or 0) - 20
  if x < self.left then self.left = math.max(0, x - 40) end
  if x > self.left + w then self.left = x - w + 40 end
end

-- ------------------------------------------------------------------ drawing
-- The four drawing touch points with Needle's own plain defaults: a 12 px margin, nothing in it,
-- each line in the text colour, and a 2 px wide cursor.
touch.action("page.margin", "How much room the page leaves on its left (for line numbers and such).", function(view, doc)
  return 12
end, { args = "view, doc", answer = "pixels" })
touch.action("page.draw_margin", "Draws in the left margin, once per line.", function(view, doc, l, x, y, w) end,
  { args = "view, doc, line, x, y, w" })
touch.action("page.draw_line", "Draws one line of the page's words.", function(view, doc, l, x, y)
  needle.look.font:text(DocView.expand(doc.lines[l]), x, y, needle.look.text)
end, { args = "view, doc, line, x, y" })
touch.action("page.draw_cursor", "Draws the cursor.", function(view, doc, x, y, h)
  nc.rect(x, y, 2, h, needle.look.cursor)
end, { args = "view, doc, x, y, h" })

-- HOW draw() WORKS: ask how wide the margin is -> for each line that fits on screen (from `top`): draw the
-- selection's background (from c1 on its first line, to c2 on its last, whole lines in between, plus a space
-- to show the line break) -> clip to the text area and draw the line -> unclip and draw the margin ->
-- if this line has the cursor and this page has the keyboard, draw the cursor.
function DocView:draw(x, y, w, h)
  local doc, lh, font = self.doc, self:line_h(), needle.look.font
  local margin = touch.call("page.margin", self, doc) or 12
  self.text_x = x + margin
  local l1, c1, l2, c2 = doc:selection()
  for i = 0, math.floor(h / lh) + 1 do
    local l = self.top + i
    if l > #doc.lines then break end
    local ly = y + 6 + i * lh
    if l1 and l >= l1 and l <= l2 then                 -- the selection behind the words
      local sx = (l == l1) and self:x_of(l, c1) or 0
      local ex = (l == l2) and self:x_of(l, c2) or self:x_of(l, #doc.lines[l] + 1) + font:width(" ")
      nc.rect(self.text_x + sx - self.left, ly, ex - sx, lh, needle.look.selection)
    end
    nc.clip(self.text_x, y, w - margin, h)
    touch.call("page.draw_line", self, doc, l, self.text_x - self.left, ly)
    nc.clip(x, y, w, h)
    touch.call("page.draw_margin", self, doc, l, x, ly, margin)
    if l == doc.l and needle.focus == self then
      touch.call("page.draw_cursor", self, doc, self.text_x + self:x_of(l, doc.c) - self.left, ly, lh)
    end
  end
end

-- ------------------------------------------------------------------ typing and the mouse
-- Typed letters: insert them, keep the cursor in sight.
function DocView:text(t) self.doc:insert(t); self:show_cursor() end

-- Only the left button. Press: put the cursor there (Shift held: select up to there) and start dragging.
-- Move while dragging: select. Let go: stop dragging. The pointer becomes the text "I-beam".
function DocView:mouse(kind, x, y, button, clicks)
  if button and button ~= 1 then return end
  if kind == "down" then
    local l, c = self:spot(x, y)
    self.doc:set_cursor(l, c, nc.held().shift)
    self.dragging = true
  elseif kind == "move" and self.dragging then
    local l, c = self:spot(x, y)
    self.doc:set_cursor(l, c, true)
  elseif kind == "up" then
    self.dragging = false
  end
  nc.pointer("text")
  nc.redraw()
end

-- Wheel: 3 lines per notch. Fractions (smooth touchpads) are saved up in wheel_y until they make a whole line.
-- Sideways: 30 px per notch.
function DocView:wheel(dx, dy)
  self.wheel_y = (self.wheel_y or 0) + dy * 3
  local lines = self.wheel_y >= 0 and math.floor(self.wheel_y) or math.ceil(self.wheel_y)
  self.wheel_y = self.wheel_y - lines
  self.top = math.max(1, math.min(#self.doc.lines, self.top - lines))
  self.left = math.max(0, self.left - math.floor(dx * 30 + 0.5))
  nc.redraw()
end

-- ------------------------------------------------------------------ the notepad's commands and keys
-- DocView.command(name, about, "key key …", fn(view, doc, …)): a command for the page with keys. It only runs
-- when a page has the keyboard (not while asking or with the menu open), and keeps the cursor in sight after.
-- page(): the view with the keyboard, if it shows a document. on_page(): page commands run only then, and
-- only when no menu is open and nothing is being asked.
-- DocView.command(): makes a command that runs fn(view, doc), then keeps the cursor in sight and redraws;
-- `keys` is a space-separated list of keys bound to it.
local function page() return needle.focus and needle.focus.doc and needle.focus end
local function on_page() return page() ~= nil and not needle.views.top() and not needle.line.asking end
function DocView.command(name, about, keys, fn)
  needle.command(name, about, function(...)
    local v = page()
    fn(v, v.doc, ...)
    v:show_cursor()
    nc.redraw()
  end, on_page)
  for k in (keys or ""):gmatch("[^ ]+") do needle.key(k, name) end
end
local cmd = DocView.command

-- moves, and the same with Shift to select (an extension adds its own the same way: see word-editing)
-- move_commands(): for each move, two commands: "move:x" on its key, and "select:x" on the same key with
-- Shift added (ctrl+home -> ctrl+shift+home; left -> shift+left).
function DocView.move_commands(how, key)
  cmd("move:" .. how, "Moves the cursor (" .. how .. ").", key, function(v, d) d:move(how, false) end)
  cmd("select:" .. how, "Selects while moving (" .. how .. ").", key:gsub("^ctrl%+", "ctrl+shift+"):gsub("^(%a+)$", "shift+%1"),
      function(v, d) d:move(how, true) end)
end
for _, m in ipairs { { "left", "left" }, { "right", "right" }, { "up", "up" }, { "down", "down" }, { "home", "home" },
                     { "end", "end" }, { "start", "ctrl+home" }, { "end-of-doc", "ctrl+end" } } do
  DocView.move_commands(m[1], m[2])
end
-- The rest of the notepad: page up/down (moves the cursor AND the view by a screenful), select all, delete,
-- new line, tab, undo/redo, copy/cut/paste (pasted Windows line breaks become plain ones).
cmd("move:page-up", "One screen up.", "pageup", function(v, d) d:move("page-up", false, v:rows()); v.top = math.max(1, v.top - v:rows()) end)
cmd("move:page-down", "One screen down.", "pagedown", function(v, d) d:move("page-down", false, v:rows()); v.top = math.min(#d.lines, v.top + v:rows()) end)
cmd("select:all", "Selects everything.", "ctrl+a", function(v, d) d:select_all() end)
cmd("delete:back", "Deletes the letter before the cursor (or the selection).", "backspace shift+backspace", function(v, d) d:delete("left") end)
cmd("delete:forward", "Deletes the letter after the cursor (or the selection).", "delete", function(v, d) d:delete("right") end)
cmd("newline", "Starts a new line.", "return keypad-enter shift+return", function(v, d) d:insert("\n") end)
cmd("tab", "Types a tab.", "tab", function(v, d) d:insert("\t") end)
cmd("undo", "Undoes the last change.", "ctrl+z", function(v, d) if not d:undo() then needle.say("Nothing to undo") end end)
cmd("redo", "Does again what was undone.", "ctrl+y ctrl+shift+z", function(v, d) if not d:redo() then needle.say("Nothing to redo") end end)
cmd("copy", "Copies the selection.", "ctrl+c", function(v, d) local t = d:selected_text(); if t ~= "" then nc.clipboard(t) end end)
cmd("cut", "Cuts the selection.", "ctrl+x", function(v, d)
  local t = d:selected_text()
  if t ~= "" then nc.clipboard(t); d:delete("left") end
end)
cmd("paste", "Pastes.", "ctrl+v shift+insert", function(v, d) local t = nc.clipboard():gsub("\r\n", "\n"); if t ~= "" then d:insert(t) end end)

return DocView
