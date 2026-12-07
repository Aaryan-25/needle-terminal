-- word-editing: everything about words. Needle's own page only knows letters; this adds:
--   moves      "word-left" and "word-right" (Ctrl+← / Ctrl+→, Shift to select), a smarter Home
--   deleting   Ctrl+Backspace / Ctrl+Delete delete a word
--   the mouse  double click selects a word, triple click a line
-- What counts as a word: letters, digits, _ and any non-English letter.

local ext = ...
local Doc, DocView = needle.Doc, needle.DocView
local WORD, NOT_WORD = "[%w_\128-\255]", "[^%w_\128-\255]"

-- ------------------------------------------------------------------ moves (Doc.moves: see lua/doc.lua)
local before = { home = Doc.moves.home }              -- (put back when this extension is turned off)
Doc.moves["word-left"] = function(d)
  if d.c == 1 then return Doc.moves.left(d) end
  local at = d.lines[d.l]:sub(1, d.c - 1):find(WORD .. "*" .. NOT_WORD .. "*$")
  return d.l, at or 1
end
Doc.moves["word-right"] = function(d)
  local s = d.lines[d.l]
  if d.c > #s then return Doc.moves.right(d) end
  local _, e = s:find("^" .. NOT_WORD .. "*" .. WORD .. "*", d.c)
  return d.l, (e or d.c) + 1
end
Doc.moves.home = function(d)                           -- first to the words, then to the very start
  local indent = #(d.lines[d.l]:match("^%s*"))
  return d.l, (d.c == indent + 1) and 1 or indent + 1
end
ext.cleanup(function()
  Doc.moves["word-left"], Doc.moves["word-right"], Doc.moves.home = nil, nil, before.home
end)

DocView.move_commands("word-left", "ctrl+left")
DocView.move_commands("word-right", "ctrl+right")
DocView.command("delete:word-back", "Deletes the word before the cursor.", "ctrl+backspace", function(v, d) d:delete("word-left") end)
DocView.command("delete:word-forward", "Deletes the word after the cursor.", "ctrl+delete", function(v, d) d:delete("word-right") end)

-- ------------------------------------------------------------------ double and triple click
needle.before("mouse", function(kind, x, y, button, clicks)
  if kind ~= "down" or button ~= 1 or (clicks or 1) < 2 or needle.views.top() then return end
  local v = needle.views.view_at(x, y)
  if not (v and v.doc and v.spot) then return end
  local d = v.doc
  local l, c = v:spot(x, y)
  if clicks == 2 then                                  -- the word around that spot
    local s, a = d.lines[l], c
    while a > 1 and s:sub(a - 1, a - 1):match(WORD) do a = a - 1 end
    local _, e = s:find("^" .. WORD .. "*", c)
    d:set_cursor(l, a); d:set_cursor(l, (e or c - 1) + 1, true)
  else                                                 -- the line
    d:set_cursor(l, 1); d:set_cursor(l, #d.lines[l] + 1, true)
  end
  needle.views.focus(v)
  nc.redraw()
  return needle.STOP
end)
