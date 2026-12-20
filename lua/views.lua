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
-- Needle's own layout: the docks (needle.dock(view, side, size)) around the edges, the page (needle.main) in what's
-- left, all above the bottom line. A panel only needs needle.dock; replacing "layout" is for whole new arrangements.
-- Overlays cover the whole screen above everything (the extension menu is one): needle.overlay(view) to
-- open, needle.close_overlay(view) to close. The newest overlay gets the keys' letters and the mouse.
--
-- Touch points: "layout" (w, h) → areas · "draw" (w, h) · "draw.line" (x, y, w, h) · "mouse" · "wheel" · "text"

-- HOW THIS FILE FITS: start.lua puts View, overlay, dock ... into `needle`. Every panel, menu and page is a View.
-- The "draw" action here is what start.lua calls each frame; "mouse", "wheel" and "text" route input to views.
local touch = require "touch"

local View = {}
View.__index = View
View.name = "view"
-- owners: a "weak" table (view -> extension name) that the view's own code can't change. Weak = when a view is
-- thrown away, its entry disappears by itself.
-- guard(): runs whenever a NEW field is set on a view. If a power: limited extension tries to put its own
-- function on a view it doesn't own, refuse; otherwise store the field normally (rawset).
-- Who a view belongs to is kept here, not only in v.owner (a field its code could change): its code runs as that one.
local owners = setmetatable({}, { __mode = "k" })
-- (a limited extension can't put its own function in place of a view's that isn't its own: needle.main.draw = …)
local function guard(t, k, v)
  local who = touch.owner
  if type(v) == "function" and needle.sandbox and needle.sandbox.limited[who] and owners[t] ~= who then
    error("a view's " .. tostring(k) .. " can't be replaced by " .. tostring(who) .. " (power: limited)", 2)
  end
  rawset(t, k, v)
end
View.__newindex = guard
-- extend(): makes a "class" (a new kind of view) that inherits from this one. new(): makes one view of that kind,
-- records its owner, and runs its init(). The empty draw/text/mouse/wheel below are the do-nothing defaults.
function View:extend() local c = setmetatable({}, { __index = self }); c.__index = c; c.__newindex = guard; return c end
-- a view belongs to the extension that made it: its errors are counted there, and it goes when that one is off
local function own(v, who) if type(v) == "table" and owners[v] == nil then owners[v] = who or touch.owner or "needle" end end
function View:new(...) local v = setmetatable({ owner = touch.owner }, self); own(v); if v.init then v:init(...) end; return v end
function View:draw(x, y, w, h) end
function View:text(t) end
function View:mouse(kind, x, y, button, clicks) end
function View:wheel(dx, dy) end

local views = { View = View, overlays = {}, areas = {}, mouse_x = 0, mouse_y = 0 }
function views.owner_of(v) return owners[v] or "needle" end

-- focus(): which view gets the keyboard. overlay(): add a full-screen view on top (once only).
-- close_overlay(): remove it. top(): the newest overlay, or nil.
function views.focus(v) if v ~= needle.focus then needle.focus = v; nc.redraw() end end

function views.overlay(v)
  own(v)
  v.owner = owners[v]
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
-- Typed letters go to: the bottom line if it is asking a question; else the newest overlay; else the focused view.
function views.input_view()
  if needle.line and needle.line.asking then return needle.line end
  return views.top() or needle.focus
end

-- remove overlays an extension opened (it's turned off)
-- When an extension is off: remove its overlays, its drawn areas, its docks; give the keyboard back to the page
-- if it had it; and release the mouse if one of its views was holding it.
function views.remove_owner(owner)
  for i = #views.overlays, 1, -1 do if owners[views.overlays[i]] == owner then table.remove(views.overlays, i) end end
  for i = #views.areas, 1, -1 do if owners[views.areas[i].view] == owner then table.remove(views.areas, i) end end
  if needle.focus and owners[needle.focus] == owner then needle.focus = needle.main end
  if views.captured and owners[views.captured] == owner then views.captured = nil end
  for i = #views.docks, 1, -1 do
    if views.docks[i].owner == owner or owners[views.docks[i].view] == owner then table.remove(views.docks, i) end
  end
end

-- ------------------------------------------------------------------ drawing
-- HOW draw_view() WORKS: remember where the view is (the mouse needs it) -> clip to its rectangle (it can't draw
-- outside) -> draw it as its owner (guarded) -> unclip -> if it failed, paint a note in its place instead.
local function draw_view(v, x, y, w, h)
  v.x, v.y, v.w, v.h = x, y, w, h                     -- views remember where they were drawn (for the mouse)
  nc.clip(x, y, w, h)
  local ok = touch.guard(views.owner_of(v), v.draw, v, x, y, w, h)
  nc.clip()
  if not ok then                                       -- a view that fails to draw says so where it should be
    nc.rect(x, y, w, h, needle.look.background)
    needle.look.font:text("(" .. views.owner_of(v) .. "'s view failed to draw: see the journal, Ctrl+E)", x + 8, y + 8, needle.look.dim)
  end
end
views.draw_view = draw_view

function views.line_height() return needle.look.font:height() + 10 end

-- Docks: views stuck to an edge of the window, each with its size. needle.dock(view, "right", 300) puts one there;
-- the page gets what's left. Docks from different extensions sit side by side (first docked is outermost), so
-- panels never overlap. dock.size can change any time (dragging, minimising to 0); needle.undock(view) removes it.
views.docks = {}
-- dock(): side must be left/right/top/bottom; any old dock of this view is removed first; the size is a whole
-- number of at least 0. undock(): removes every dock of this view.
function views.dock(view, side, size)
  assert(side == "left" or side == "right" or side == "top" or side == "bottom", "needle.dock: side is left, right, top or bottom")
  views.undock(view)
  own(view)
  local d = { view = view, side = side, size = math.max(0, math.floor(size or 300)), owner = touch.owner }
  views.docks[#views.docks + 1] = d
  nc.redraw()
  return d
end
function views.undock(view)
  for i = #views.docks, 1, -1 do if views.docks[i].view == view then table.remove(views.docks, i) end end
  nc.redraw()
end

-- HOW THE LAYOUT WORKS: start with the whole window minus the bottom line. Take each dock in the order docked:
-- it gets a strip from the remaining space on its side (at most the space minus 40 px, so the page keeps a
-- little; size 0 = hidden), and the remaining space shrinks. The page (needle.main) gets what's left, and is put
-- FIRST in the list (so it is drawn first, under the docks' edges).
touch.action("layout", "Decides where each view goes: the docks around the edges, the page in what's left. Answers { {view=, x=, y=, w=, h=}, … }.", function(w, h)
  local x, y, rw, rh = 0, 0, w, h - views.line_height()
  local areas = {}
  for _, d in ipairs(views.docks) do
    local horizontal = d.side == "left" or d.side == "right"
    local size = math.min(d.size, math.max(0, (horizontal and rw or rh) - 40))   -- the page always keeps a little
    if size > 0 then
      if d.side == "left" then areas[#areas + 1] = { view = d.view, x = x, y = y, w = size, h = rh }; x, rw = x + size, rw - size
      elseif d.side == "right" then areas[#areas + 1] = { view = d.view, x = x + rw - size, y = y, w = size, h = rh }; rw = rw - size
      elseif d.side == "top" then areas[#areas + 1] = { view = d.view, x = x, y = y, w = rw, h = size }; y, rh = y + size, rh - size
      else areas[#areas + 1] = { view = d.view, x = x, y = y + rh - size, w = rw, h = size }; rh = rh - size end
    end
  end
  table.insert(areas, 1, { view = needle.main, x = x, y = y, w = rw, h = rh })
  return areas
end, { args = "w, h", answer = "the areas" })

-- HOW "draw" WORKS: paint the background -> ask "layout" for the areas (guarded) -> keep only areas that are
-- proper (a view with a draw function and four numbers); the first bad one is reported once -> if none are left,
-- the page fills the screen -> views a layout hook invented are owned by that hook's extension -> draw every
-- area, then every overlay full-screen, then the bottom line (through "draw.line").
touch.action("draw", "Draws the whole screen: the areas, the overlays, then the bottom line.", function(w, h)
  nc.rect(0, 0, w, h, needle.look.background)
  local ok, areas = touch.guard("needle", touch.call, "layout", w, h)
  -- only areas that make sense are drawn: one broken layout never blanks the screen (or the menu)
  local good = {}
  for i, a in ipairs((ok and type(areas) == "table") and areas or {}) do
    if type(a) == "table" and type(a.view) == "table" and type(a.view.draw) == "function"
       and math.type(a.x) and math.type(a.y) and math.type(a.w) and math.type(a.h) then
      good[#good + 1] = a
    elseif not views.warned then
      views.warned = true
      needle.journal.add("error", touch.points.layout.replace[#touch.points.layout.replace] and touch.points.layout.replace[#touch.points.layout.replace].owner or "needle",
        "layout area " .. i .. " isn't { view = a view, x =, y =, w =, h = numbers }: it's skipped")
    end
  end
  if #good == 0 then good = { { view = needle.main, x = 0, y = 0, w = w, h = h - views.line_height() } } end
  -- a view a layout hook put there, that nobody made with View:new: it belongs to that hook's extension
  local lr = touch.points.layout.replace
  for _, a in ipairs(good) do own(a.view, lr[#lr] and lr[#lr].owner or "needle") end
  views.areas = good
  for _, a in ipairs(views.areas) do draw_view(a.view, math.floor(a.x), math.floor(a.y), math.floor(a.w), math.floor(a.h)) end
  for _, o in ipairs(views.overlays) do draw_view(o, 0, 0, w, h) end
  local lh = views.line_height()
  touch.call("draw.line", 0, h - lh, w, lh)
end, { args = "w, h" })

touch.action("draw.line", "Draws the bottom line (where Needle says things and asks).", function(x, y, w, h)
  draw_view(needle.line, x, y, w, h)
end, { args = "x, y, w, h" })

-- ------------------------------------------------------------------ the mouse and letters
-- inside(): is (x, y) within the rectangle where the view was last drawn?
-- view_at(): which view the mouse is over: the bottom line if asking; else the top overlay (overlays catch every
-- click); else the bottom line; else the areas, checked from last (top-most) to first.
local function inside(v, x, y) return v.x and x >= v.x and y >= v.y and x < v.x + v.w and y < v.y + v.h end

function views.view_at(x, y)
  if needle.line and needle.line.asking and inside(needle.line, x, y) then return needle.line end
  local top = views.top()
  if top then return top end
  if inside(needle.line, x, y) then return needle.line end
  for i = #views.areas, 1, -1 do if inside(views.areas[i].view, x, y) then return views.areas[i].view end end
end

-- A view that's pressed keeps the mouse until it's let go (views.captured), so dragging out of it still
-- reaches it: selecting text past the edge, resizing a panel.
-- HOW "mouse" WORKS: remember where the mouse is -> the view holding the mouse (pressed earlier) gets it, else
-- the view under it -> on "up", let go of the hold -> on "down", hold it, and give it the keyboard (unless an
-- overlay is open or it's the bottom line) -> pass the event to that view, as its owner.
touch.action("mouse", "The mouse was pressed, let go or moved: goes to the view under it (or the one being dragged).", function(kind, x, y, button, clicks)
  views.mouse_x, views.mouse_y = x, y
  local v = views.captured or views.view_at(x, y)
  if kind == "up" then views.captured = nil end
  if not v then return end
  if kind == "down" then
    views.captured = v
    if not views.top() and v ~= needle.line then views.focus(v) end
  end
  touch.guard(views.owner_of(v), v.mouse, v, kind, x, y, button, clicks)
end, { args = "kind (down/up/move), x, y, button, clicks" })

-- Wheel: to the view under the mouse. Text: to the view that gets letters (see input_view).
touch.action("wheel", "The mouse wheel turned: goes to the view under the mouse.", function(dx, dy)
  local v = views.view_at(views.mouse_x, views.mouse_y)
  if v then touch.guard(views.owner_of(v), v.wheel, v, dx, dy) end
end, { args = "dx, dy" })

touch.action("text", "Letters were typed: go to the view that has the keyboard.", function(t)
  local v = views.input_view()
  if v then touch.guard(views.owner_of(v), v.text, v, t) end
end, { args = "text" })

return views
