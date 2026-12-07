-- views.lua: what's on the screen, and who gets the letters and the mouse.
--
-- A view is a table that draws itself in a rectangle. Make one with needle.View:extend():
--   function MyView:draw(x, y, w, h)   draw with nc.rect / font:text (already clipped to the rectangle)
--   function MyView:text(t)            letters typed while it has focus
--   function MyView:mouse(kind, x, y, button, clicks)   kind: "down" | "up" | "move"
--   function MyView:wheel(dx, dy)
--   MyView.name = "…"                  shown in the extension menu
--
-- The screen is laid out by the "layout" touch point: it answers a list of areas { {view=, x=, y=, w=, h=}, … }.
-- Needle's own layout is one area, the page (needle.main), above the bottom line. An extension that wants
-- panels replaces "layout" and adds its areas next to the page.
-- Overlays cover the whole screen above everything (the extension menu is one): needle.overlay(view) to
-- open, needle.close_overlay(view) to close. The newest overlay gets the keys' letters and the mouse.
--
-- Touch points: "layout" (w, h) → areas · "draw" (w, h) · "draw.line" (x, y, w, h) · "mouse" · "wheel" · "text"

local touch = require "touch"

local View = {}
View.__index = View
View.name = "view"
function View:extend() local c = setmetatable({}, { __index = self }); c.__index = c; return c end
function View:new(...) local v = setmetatable({}, self); if v.init then v:init(...) end; return v end
function View:draw(x, y, w, h) end
function View:text(t) end
function View:mouse(kind, x, y, button, clicks) end
function View:wheel(dx, dy) end

local views = { View = View, overlays = {}, areas = {}, mouse_x = 0, mouse_y = 0 }

function views.focus(v) if v ~= needle.focus then needle.focus = v; nc.redraw() end end

function views.overlay(v)
  v.owner = v.owner or touch.owner
  for _, o in ipairs(views.overlays) do if o == v then return end end
  table.insert(views.overlays, v)
  nc.redraw()
end
function views.close_overlay(v)
  for i, o in ipairs(views.overlays) do if o == v then table.remove(views.overlays, i) end end
  nc.redraw()
end
function views.top() return views.overlays[#views.overlays] end

-- who gets typed letters: the bottom line when it's asking, else the newest overlay, else the focused view
function views.input_view()
  if needle.line and needle.line.asking then return needle.line end
  return views.top() or needle.focus
end

-- remove overlays an extension opened (it's turned off)
function views.remove_owner(owner)
  for i = #views.overlays, 1, -1 do if views.overlays[i].owner == owner then table.remove(views.overlays, i) end end
  for i = #views.areas, 1, -1 do if views.areas[i].view.owner == owner then table.remove(views.areas, i) end end
  if needle.focus and needle.focus.owner == owner then needle.focus = needle.main end
end

-- ------------------------------------------------------------------ drawing
local function draw_view(v, x, y, w, h)
  v.x, v.y, v.w, v.h = x, y, w, h                     -- views remember where they were drawn (for the mouse)
  nc.clip(x, y, w, h)
  local ok = touch.guard(v.owner or "needle", v.draw, v, x, y, w, h)
  nc.clip()
  if not ok then                                       -- a view that fails to draw says so where it should be
    nc.rect(x, y, w, h, needle.look.background)
    needle.look.font:text("(" .. (v.owner or "?") .. "'s view failed to draw: see the journal, Ctrl+E)", x + 8, y + 8, needle.look.dim)
  end
end
views.draw_view = draw_view

function views.line_height() return needle.look.font:height() + 10 end

touch.action("layout", "Decides where each view goes: answers { {view=, x=, y=, w=, h=}, … }.", function(w, h)
  return { { view = needle.main, x = 0, y = 0, w = w, h = h - views.line_height() } }
end, { args = "w, h", answer = "the areas" })

touch.action("draw", "Draws the whole screen: the areas, the overlays, then the bottom line.", function(w, h)
  nc.rect(0, 0, w, h, needle.look.background)
  local ok, areas = touch.guard("needle", touch.call, "layout", w, h)
  views.areas = (ok and type(areas) == "table") and areas or { { view = needle.main, x = 0, y = 0, w = w, h = h - views.line_height() } }
  for _, a in ipairs(views.areas) do draw_view(a.view, a.x, a.y, a.w, a.h) end
  for _, o in ipairs(views.overlays) do draw_view(o, 0, 0, w, h) end
  local lh = views.line_height()
  touch.call("draw.line", 0, h - lh, w, lh)
end, { args = "w, h" })

touch.action("draw.line", "Draws the bottom line (where Needle says things and asks).", function(x, y, w, h)
  draw_view(needle.line, x, y, w, h)
end, { args = "x, y, w, h" })

-- ------------------------------------------------------------------ the mouse and letters
local function inside(v, x, y) return v.x and x >= v.x and y >= v.y and x < v.x + v.w and y < v.y + v.h end

function views.view_at(x, y)
  if needle.line and needle.line.asking and inside(needle.line, x, y) then return needle.line end
  local top = views.top()
  if top then return top end
  if inside(needle.line, x, y) then return needle.line end
  for i = #views.areas, 1, -1 do if inside(views.areas[i].view, x, y) then return views.areas[i].view end end
end

touch.action("mouse", "The mouse was pressed, let go or moved: goes to the view under it.", function(kind, x, y, button, clicks)
  views.mouse_x, views.mouse_y = x, y
  local v = views.view_at(x, y)
  if not v then return end
  if kind == "down" and not views.top() and v ~= needle.line then views.focus(v) end
  touch.guard(v.owner or "needle", v.mouse, v, kind, x, y, button, clicks)
end, { args = "kind (down/up/move), x, y, button, clicks" })

touch.action("wheel", "The mouse wheel turned: goes to the view under the mouse.", function(dx, dy)
  local v = views.view_at(views.mouse_x, views.mouse_y)
  if v then touch.guard(v.owner or "needle", v.wheel, v, dx, dy) end
end, { args = "dx, dy" })

touch.action("text", "Letters were typed: go to the view that has the keyboard.", function(t)
  local v = views.input_view()
  if v then touch.guard(v.owner or "needle", v.text, v, t) end
end, { args = "text" })

return views
