-- panels: the area on the right where extensions show things.
--
-- What you see: when something opens a panel, the page gets narrower and the panel area appears on its right.
-- Several panels sit in it as tabs. Its top row: the tabs, then [_] (minimise) and [x] (close the panel).
-- Drag the area's left edge to make it wider or narrower; minimised, it's a thin strip (click it to open again).
--
-- Keys (change them with needle.unkey / needle.key, or the shortcut-keys manager later):
--   Ctrl+Alt+O        open a file beside (a second page, in a panel)
--   F6                the keyboard goes between the page and the panel
--   Ctrl+Alt+M        minimise / open the panel area
--   Ctrl+Alt+W        close the panel that's showing
--   Ctrl+Alt+PageDown / PageUp   next / previous panel
--   Ctrl+Alt+→ / ←    wider / narrower
--
-- For other extensions:
--   local p = needle.panels.add{ title = "Files", view = my_view [, closable = false] }   → the panel (shown)
--   needle.panels.show(p)   needle.panels.remove(p)   needle.panels.minimise(true / false)   needle.panels.list
--   needle.panels.open_beside(path)   a file on a second page, in a panel
-- A panel belongs to the extension that added it, and goes when that extension is turned off.
-- Touch points it makes: "panels.opened" (panel), "panels.closed" (panel).

local ext = ...

-- HOW THIS FILE FITS: other extensions (live, media, map, files ...) call needle.panels.add{...}. All panels live in
-- ONE docked view (the "area") on the right; it shows the active panel's view under a row of tabs.
-- panels.list: every panel, in order. active: the one shown. minimised: only a thin strip is shown.
local panels = { list = {}, active = nil, minimised = false }
needle.panels = panels
needle.signal("panels.opened", "A panel was added.", { args = "panel" })
needle.signal("panels.closed", "A panel was closed.", { args = "panel" })

local EDGE = 6                                            -- how many pixels of the left edge grab for resizing

-- ------------------------------------------------------------------ the area (one docked view holding the panels)
local Area = needle.View:extend()
Area.name = "panel area"
local area = Area:new()
local dock

local dragging_width                                      -- while the edge is dragged (saved once, when let go)
-- width(): the area's width: while dragging, the dragged width; else the panels.width setting. Never under 120 px,
-- and always leaving 160 px for the page.
-- place(): no panels -> undock the area; otherwise dock it (or just change its size): the strip width if minimised.
local function width()
  local w = nc.size()
  return math.max(120, math.min(dragging_width or tonumber(ext.get("width")) or 440, w - 160))
end
local function place()
  if #panels.list == 0 then
    if dock then needle.undock(area); dock = nil end
    return
  end
  local size = panels.minimised and (tonumber(ext.get("strip")) or 26) or width()
  if not dock then dock = needle.dock(area, "right", size) else dock.size = size end
  nc.redraw()
end

local function header_h() return needle.look.font:height() + 10 end

-- HOW Area:draw() WORKS: background and the left edge line. Minimised: just an arrow and how many panels. Otherwise the
-- header: one tab per panel (stopping when there's no room before the buttons), the active one highlighted; the
-- places of the tabs are remembered (spots) for clicks; then the _ and x buttons; then the active panel's view below.
function Area:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.background)
  nc.rect(x, y, 1, h, look.dim)                           -- its left edge (drag it)
  if panels.minimised then
    font:text("◂", x + 7, y + 8, look.text)
    font:text(tostring(#panels.list), x + 7, y + 8 + font:height() + 4, look.dim)
    return
  end
  local hh = header_h()
  nc.rect(x + 1, y, w - 1, hh, look.line_background)
  self.spots = {}
  local tx = x + 8
  local buttons_x = x + w - font:width(" _  x ") - 8
  for _, p in ipairs(panels.list) do                      -- the tabs
    local label = " " .. p.title .. " "
    local tw = font:width(label)
    if tx + tw > buttons_x then break end
    if p == panels.active then nc.rect(tx, y + 3, tw, hh - 6, look.text) end
    font:text(label, tx, y + 5, p == panels.active and look.background or look.dim)
    self.spots[#self.spots + 1] = { x1 = tx, x2 = tx + tw, panel = p }
    tx = tx + tw + 4
  end
  font:text(" _ ", buttons_x, y + 5, look.dim)            -- minimise
  self.min_x = buttons_x
  self.close_x = buttons_x + font:width(" _ ")
  if panels.active and panels.active.closable ~= false then font:text(" x ", self.close_x, y + 5, look.dim) end
  local p = panels.active                                 -- the panel's own view, under the header
  if p then needle.views.draw_view(p.view, x + 1, y + hh, w - 1, h - hh) end
end

-- in_panels(): is this view the area or one of the panels' views?
local function in_panels(v)
  if v == area then return true end
  for _, p in ipairs(panels.list) do if p.view == v then return true end end
  return false
end

-- HOW Area:mouse() WORKS: on a press: the area itself never keeps the keyboard (pass it to the panel or the page);
-- a press on the left edge starts resizing; on the strip, it opens again; in the header: x closes, _ minimises, a tab
-- shows that panel. While resizing, moving changes the width, letting go saves it as the setting.
-- Anything else below the header goes to the active panel's own view (as its owner, guarded).
function Area:mouse(kind, mx, my, button, clicks)
  if kind == "down" then
    if needle.focus == area then                         -- (the area itself never keeps the keyboard)
      needle.views.focus((panels.active and not panels.minimised) and panels.active.view or needle.main)
    end
    if mx < self.x + EDGE and not panels.minimised then  -- the edge: resizing
      self.resizing = true
      nc.pointer("resize-ew")
      return
    end
    if panels.minimised then panels.minimise(false) return end
    if my < self.y + header_h() then                      -- the header
      if mx >= (self.close_x or 1e9) then if panels.active and panels.active.closable ~= false then panels.remove(panels.active) end return end
      if mx >= (self.min_x or 1e9) then panels.minimise(true) return end
      for _, s in ipairs(self.spots or {}) do if mx >= s.x1 and mx < s.x2 then panels.show(s.panel) return end end
      return
    end
  elseif kind == "move" and self.resizing then
    dragging_width = nc.size() - mx
    place()
    return
  elseif kind == "up" and self.resizing then
    self.resizing = false
    if dragging_width then ext.set("width", width()); dragging_width = nil end
    return
  end
  if kind == "move" and not panels.minimised then
    nc.pointer(mx < self.x + EDGE and "resize-ew" or "arrow")
  end
  local p = panels.active                                 -- everything else belongs to the panel's view
  if p and not panels.minimised and my >= self.y + header_h() then
    if kind == "down" then needle.views.focus(p.view) end
    needle.touch.guard(p.owner, p.view.mouse, p.view, kind, mx, my, button, clicks)
  end
end

function Area:wheel(dx, dy)
  local p = panels.active
  if p and not panels.minimised then needle.touch.guard(p.owner, p.view.wheel, p.view, dx, dy) end
end
function Area:text(t)
  local p = panels.active
  if p then needle.touch.guard(p.owner, p.view.text, p.view, t) end
end

-- ------------------------------------------------------------------ for other extensions
-- add(): a panel needs a view; its title defaults to the view's name; it belongs to the extension adding it. It becomes
-- the active one and the area opens. show(): make one active (and un-minimise). remove(): take it out, pick a
-- neighbour as active, give the keyboard back to the page if needed, run its on_close, and tell everyone.
-- minimise(): strip or full; when minimising, the keyboard goes back to the page.
function panels.add(p)
  assert(type(p) == "table" and type(p.view) == "table", "needle.panels.add{ title =, view = }")
  p.title = p.title or p.view.name or "panel"
  p.owner = p.owner or needle.touch.owner
  panels.list[#panels.list + 1] = p
  panels.active = p
  panels.minimised = false
  place()
  needle.emit("panels.opened", p)
  return p
end

function panels.show(p)
  panels.active, panels.minimised = p, false
  place()
end

function panels.remove(p)
  for i, q in ipairs(panels.list) do
    if q == p then
      table.remove(panels.list, i)
      if panels.active == p then panels.active = panels.list[math.min(i, #panels.list)] end
      if needle.focus == p.view or needle.focus == area then needle.views.focus(needle.main) end
      if p.on_close then needle.touch.guard(p.owner, p.on_close, p) end
      needle.emit("panels.closed", p)
      break
    end
  end
  place()
end

function panels.minimise(yes)
  panels.minimised = yes and true or false
  if yes and in_panels(needle.focus) then needle.views.focus(needle.main) end
  place()
end

-- a file on a second page, in a panel (the same document if it's open already)
-- open_beside(): use the document if it's already open, else open it (and add it to needle.docs so quitting asks about
-- it). Then show it on a second DocView inside a new panel, with the keyboard.
function panels.open_beside(path)
  local doc
  for _, d in ipairs(needle.docs) do if d.path == path then doc = d end end
  if not doc then
    local why
    doc, why = needle.Doc.open(path)
    if not doc then needle.say("Can't open: " .. tostring(why), 6) return nil end
    needle.docs[#needle.docs + 1] = doc                  -- (so quitting asks about it if it isn't saved)
  end
  local page = needle.DocView:new(doc)
  local p = panels.add { title = doc:name(), view = page }
  needle.views.focus(page)
  return p
end

-- an extension that's turned off takes its panels with it
-- When an extension goes off, its panels go too. After "Save as", a page's tab takes the new file name.
needle.on("extension.off", function(rec)
  for i = #panels.list, 1, -1 do if panels.list[i].owner == rec.name then panels.remove(panels.list[i]) end end
end)
-- a second page's tab follows its document's name (after Save as)
needle.after("doc.save", function(ok, doc)
  if not ok then return end
  for _, p in ipairs(panels.list) do if p.view.doc == doc then p.title = doc:name() end end
end)

-- ------------------------------------------------------------------ commands and keys
-- free(): nothing asked and no menu open. some(): that, plus at least one panel exists.
-- step(): the next/previous panel, wrapping around.
local function free() return not needle.line.asking and not needle.views.top() end
local function some() return free() and #panels.list > 0 end

needle.command("panels:open-beside", "Opens a file beside the page, in a panel.", function()
  local start = needle.current_doc().path and needle.current_doc().path:match("^(.*/)") or ((os.getenv("PWD") or nc.home) .. "/")
  needle.ask { label = "Open beside: ", text = start, done = function(path)
    if path ~= "" then panels.open_beside((path:gsub("^~", nc.home))) end
  end }
end, free)
needle.command("panels:focus", "The keyboard goes between the page and the panel.", function()
  local p = panels.active
  if not in_panels(needle.focus) and p then
    if panels.minimised then panels.minimise(false) end
    needle.views.focus(p.view)
  else needle.views.focus(needle.main) end
end, some)
needle.command("panels:minimise", "Minimises (or opens) the panel area.", function() panels.minimise(not panels.minimised) end, some)
needle.command("panels:close", "Closes the panel that's showing.", function()
  if panels.active and panels.active.closable ~= false then panels.remove(panels.active) end
end, some)
local function step(by)
  for i, p in ipairs(panels.list) do
    if p == panels.active then panels.show(panels.list[(i - 1 + by) % #panels.list + 1]) return end
  end
end
needle.command("panels:next", "The next panel.", function() step(1) end, some)
needle.command("panels:previous", "The previous panel.", function() step(-1) end, some)
needle.command("panels:wider", "Makes the panel area wider.", function() ext.set("width", width() + 40); place() end, some)
needle.command("panels:narrower", "Makes the panel area narrower.", function() ext.set("width", width() - 40); place() end, some)

needle.key("ctrl+alt+o", "panels:open-beside")
needle.key("f6", "panels:focus")
needle.key("ctrl+alt+m", "panels:minimise")
needle.key("ctrl+alt+w", "panels:close")
needle.key("ctrl+alt+pagedown", "panels:next")
needle.key("ctrl+alt+pageup", "panels:previous")
needle.key("ctrl+alt+right", "panels:wider")
needle.key("ctrl+alt+left", "panels:narrower")

-- a panel's page has the keyboard: the bottom line says which file
needle.after("status", function(s)
  if s and needle.focus ~= needle.main and needle.focus and needle.focus.doc and panels.active and needle.focus == panels.active.view then
    s.left[#s.left + 1] = "(in the panel)"
  end
end)

ext.cleanup(function()
  if dock then needle.undock(area) end
  needle.panels = nil
end)
