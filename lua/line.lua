-- line.lua: the bottom line. It says things, shows where you are, and asks questions.
--
--   needle.say(words [, seconds])       show words for a few seconds (4 if not told)
--   needle.ask{ label = "Open: ", text = "start text", done = function(answer) … end,
--               suggest = function(text) return { "choice", … } end,    -- optional: Tab takes the first
--               cancel = function() … end }                            -- optional: Escape
-- Touch point "status" (doc) → { left = {…}, right = {…} }: the words shown when nothing is said or asked.
-- An extension adds its own: needle.after("status", function(s) table.insert(s.right, 1, "words") end).

-- HOW THIS FILE FITS: start.lua makes one Line as needle.line; views.lua puts it at the bottom of the window.
-- It shows, in order of priority: a question being asked -> a message being said -> the "status" words.
local touch = require "touch"

local Line = needle.View:extend()
Line.name = "bottom line"

-- message/until_time: what needle.say showed and until when. asking: the current question (or nil).
function Line:init() self.message, self.until_time, self.asking = nil, 0, nil end

-- say(): remember the words and until when, and make sure Needle wakes up to take them away on time.
function needle.say(words, seconds)
  local line = needle.line
  line.message, line.until_time = tostring(words), nc.time() + (seconds or 4)
  needle.wake_in(seconds or 4)
  nc.redraw()
end

-- asking while already asking: the first question is cancelled (its cancel runs), never silently dropped
-- ask(): the new question replaces any old one; the old one's cancel runs, so it's never silently lost.
function needle.ask(q)
  q.text = q.text or ""
  q.owner = touch.owner                                  -- its answers run as whoever asked (fences stay up)
  local before = needle.line.asking
  needle.line.asking = q
  if before and before.cancel then touch.guard(touch.owner, before.cancel, before.text) end
  nc.redraw()
end

-- The default status: the document's name, with a dot if it has unsaved changes. Extensions add more after it.
touch.action("status", "The words on the bottom line when nothing is said or asked.", function(doc)
  local s = { left = {}, right = {} }
  if doc then s.left[1] = doc:name() .. (doc:modified() and "  •" or "") end
  return s
end, { args = "doc (the page's document, if any)", answer = "{ left = {…}, right = {…} }" })

-- suggestions(): asks the question's suggest function (as the asker) for choices; anything wrong -> none.
local function suggestions(q)
  if not q.suggest then return {} end
  local ok, list = touch.guard(q.owner or touch.owner, q.suggest, q.text)
  return (ok and type(list) == "table") and list or {}
end

-- HOW draw() WORKS: background -> if asking: the label (dim), the answer so far, a cursor, and up to 6
-- suggestions after "Tab:" -> else if a message is still in time: it -> else the status: left words on the
-- left, right words pushed against the right edge.
function Line:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.line_background)
  local ty = y + math.floor((h - font:height()) / 2)
  local q = self.asking
  if q then
    local after = font:text(q.label or "", x + 12, ty, look.dim)
    local cx = font:text(q.text, after, ty, look.text)
    nc.rect(cx + 1, ty, 2, font:height(), look.cursor)
    local hint = table.concat(suggestions(q), "   ", 1, math.min(6, #suggestions(q)))
    if hint ~= "" then font:text("Tab: " .. hint, cx + 30, ty, look.dim) end
    return
  end
  if self.message and nc.time() < self.until_time then
    font:text(self.message, x + 12, ty, look.text)
    return
  end
  local doc = needle.current_doc and needle.current_doc() or (needle.focus and needle.focus.doc)   -- (the page's, even while a tree has the keyboard)
  local s = touch.call("status", doc) or { left = {}, right = {} }
  font:text(table.concat(s.left or {}, "   "), x + 12, ty, look.dim)
  local right = table.concat(s.right or {}, "   ")
  font:text(right, x + w - 12 - font:width(right), ty, look.dim)
end

-- Typed letters go into the answer while asking (and are ignored otherwise).
function Line:text(t) if self.asking then self.asking.text = self.asking.text .. t; nc.redraw() end end

function Line:mouse(kind) end

-- ------------------------------------------------------------------ keys while asking
-- HOW ANSWERING WORKS: these commands only run while asking (asking() is their `when`), so Return, Escape,
-- Backspace and Tab mean "answer/cancel/delete/complete" only then; otherwise the page's own bindings get them.
-- finish(): close the question first, then run done or cancel with the answer (as the asker).
-- ask:back removes one whole letter (UTF-8 aware, so a Hindi letter isn't cut in half).
local function asking() return needle.line.asking ~= nil end
local function finish(how)
  local q = needle.line.asking
  needle.line.asking = nil
  nc.redraw()
  local fn = how == "done" and q.done or q.cancel
  if fn then touch.guard(q.owner or touch.owner, fn, q.text) end
end
needle.command("ask:answer", "Gives the answer to what the bottom line asks.", function() finish("done") end, asking)
needle.command("ask:cancel", "Stops asking.", function() finish("cancel") end, asking)
needle.command("ask:back", "Deletes a letter of the answer.", function()
  local q = needle.line.asking
  q.text = q.text:sub(1, (utf8.offset(q.text, -1) or 1) - 1)
  nc.redraw()
end, asking)
needle.command("ask:complete", "Takes the first suggestion.", function()
  local list = suggestions(needle.line.asking)
  if list[1] then needle.line.asking.text = list[1]; nc.redraw() end
end, asking)
needle.key("return", "ask:answer"); needle.key("keypad-enter", "ask:answer")
needle.key("escape", "ask:cancel"); needle.key("backspace", "ask:back"); needle.key("tab", "ask:complete")

return Line
