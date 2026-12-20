-- The extension menu: an extension like any other, made only from what every extension can use.
-- Read it as a worked example: it adds an overlay (a full-screen view), commands with keys that only work
-- while it's open, two settings, and hooks on three touch points.
--
--   init.lua    opening and closing, drawing, keys and the mouse          (this file)
--   tabs.lua    what each of the five tabs lists, and what it shows about the chosen one
--   make.lua    making a new extension from a template (templates/)
--
-- Five tabs, all made the same way: a list on the left, everything about the chosen item on the right.
--   EXTENSIONS    every extension: on, off, failed, waiting · what it needs · what it touches · its commands
--   TOUCH POINTS  every place an extension can change Needle, and who hooks each one
--   JOURNAL       what happened, newest first (loads, failures with file and line, programs talking)
--   BRIDGE        how a program in any language becomes an extension; the calls it can make
--   MAKE ONE      make a new extension (Lua, shell or Python), and the guide

-- HOW THE FILES JOIN: tabs.lua and make.lua are loaded with loadfile and given this extension's `ext`, so they run as
-- part of this extension. tabs is a list of 5 tables; each has title, items(), label(item), details(item), keys,
-- and maybe enter() and actions.
local ext = ...                                   -- this extension's own table (name, dir, setting, cleanup …)
local tabs = loadfile(ext.file("tabs.lua"))(ext)
local make = loadfile(ext.file("make.lua"))(ext)
tabs.make = make


-- The menu is ONE overlay view. menu.tab: the tab shown. menu.pick[tab]: the chosen row in each tab (kept when you
-- switch tabs). list_top: each tab's scroll. detail_top: how far the details are scrolled. last_key: shown at the bottom.
local Menu = needle.View:extend()
Menu.name = "extension menu"
local menu = Menu:new()
menu.tab, menu.pick, menu.list_top, menu.detail_top = 1, {}, {}, 0
menu.last_key = ""

-- open(): is the menu the overlay on top? current(): the tab shown.
-- items(): the tab's list, narrowed by menu.find (matched against what each row says, ignoring capitals).
-- chosen(): the chosen item of the shown tab.
local function open() return needle.views.top() == menu end
local function current() return tabs[menu.tab] end
menu.find = ""                                    -- "/" finds in the tab's list (by what each row says)
local function items()
  local all = current().items()
  if menu.find == "" then return all end
  local out, f = {}, menu.find:lower()
  for _, it in ipairs(all) do
    local a, b = current().label(it)
    if (tostring(a) .. " " .. tostring(b or "")):lower():find(f, 1, true) then out[#out + 1] = it end
  end
  return out
end
local function chosen() return items()[menu.pick[menu.tab] or 1] end

-- ------------------------------------------------------------------ drawing
-- wrap(): cuts text into lines that fit `width`, word by word, keeping each paragraph's leading spaces.
local function wrap(font, text, width)
  local out = {}
  for para in (tostring(text) .. "\n"):gmatch("(.-)\n") do
    local indent = para:match("^%s*")
    local line = ""
    for word in para:gmatch("%S+") do
      local try = line == "" and (indent .. word) or (line .. " " .. word)
      if font:width(try) > width and line ~= "" then out[#out + 1] = line; line = indent .. word
      else line = try end
    end
    out[#out + 1] = line
  end
  return out
end

-- one line of details: { text = "…", style = "title" | "head" | "text" | "dim" | "bad" | "code" }
-- draw_detail(): draws one detail line in its style: "bad" white box with dark letters, "code" with a bar on the left
-- and its spaces kept (tabs shown as arrows), "dim"/"head" quiet colour, otherwise normal. Returns the next y.
local function draw_detail(font, look, d, x, y, w)
  local lh = font:height() + 2
  local style = d.style or "text"
  local indent = style == "code" and 14 or 0
  local text = style == "code" and tostring(d.text):gsub("\t", " → ") or d.text   -- in code, → is a TAB
  local lines = style == "code" and {} or wrap(font, text, w - indent - 8)
  if style == "code" then for l in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l end end   -- code keeps its spaces
  for _, t in ipairs(lines) do
    if style == "bad" then
      nc.rect(x - 4, y, font:width(t) + 8, lh, look.text)       -- black on white: the one loud thing
      font:text(t, x, y + 1, look.background)
    elseif style == "code" then
      nc.rect(x + 2, y, 2, lh, look.dim)
      font:text(t, x + indent, y + 1, look.text)
    else
      font:text(t, x, y + 1, (style == "dim" or style == "head") and look.dim or look.text)
    end
    y = y + lh
  end
  return y + (style == "title" and 6 or 0)
end

-- HOW Menu:draw() WORKS: background -> the tab names (the shown one highlighted; their places kept for clicks) -> the list
-- on the left (36% of the width): keep the chosen row in view, draw each row clipped so a long label stops before its
-- mark -> the details on the right for the chosen item (asked from the tab, guarded: if that fails, a note instead),
-- scrolled by detail_top -> the key help and the last key pressed at the bottom.
function Menu:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh = font:height() + 4
  nc.rect(x, y, w, h, look.background)
  -- the tabs
  local tx = x + 16
  self.tab_spots = {}
  for i, t in ipairs(tabs) do
    local label = " " .. i .. " " .. t.title .. " "
    local tw = font:width(label)
    if i == self.tab then nc.rect(tx, y + 10, tw, lh, look.text); font:text(label, tx, y + 12, look.background)
    else font:text(label, tx, y + 12, look.dim) end
    self.tab_spots[i] = { tx, tx + tw }
    tx = tx + tw + 10
  end
  local top, bottom = y + 16 + lh + 8, y + h - needle.views.line_height() - lh * 2 - 12   -- the bottom line stays visible
  nc.rect(x + 16, top - 6, w - 32, 1, look.dim)
  -- the list
  local list_w = math.floor(w * 0.36)
  local list = items()
  local pick = math.max(1, math.min(self.pick[self.tab] or 1, #list))
  self.pick[self.tab] = pick
  local rows = math.max(1, math.floor((bottom - top) / lh))
  local first = self.list_top[self.tab] or 1
  if pick < first then first = pick end
  if pick >= first + rows then first = pick - rows + 1 end
  self.list_top[self.tab] = first
  self.list_spot = { x = x + 16, y = top, w = list_w, lh = lh, first = first, bottom = top + rows * lh }
  nc.clip(x + 16, top, list_w, bottom - top)
  for i = first, math.min(#list, first + rows - 1) do
    local ry = top + (i - first) * lh
    local label, mark = current().label(list[i])
    if i == pick then nc.rect(x + 16, ry, list_w, lh, look.text) end
    local color = i == pick and look.background or look.text
    local mark_w = mark and (font:width(mark) + 16) or 0
    nc.clip(x + 16, math.max(top, ry), list_w - mark_w, lh)          -- a long label stops before its mark
    font:text(label, x + 24, ry + 2, color)
    nc.clip(x + 16, top, list_w, bottom - top)
    if mark then font:text(mark, x + 16 + list_w - 8 - font:width(mark), ry + 2, i == pick and look.background or look.dim) end
  end
  if #list == 0 then font:text(current().empty or "(nothing here)", x + 24, top + 2, look.dim) end
  nc.clip(x, y, w, h)
  -- the details
  local dx, dw = x + 16 + list_w + 28, w - list_w - 76
  nc.rect(dx - 14, top, 1, bottom - top, look.dim)
  self.detail_spot = { x = dx, y = top, w = dw, h = bottom - top }
  nc.clip(dx, top, dw + 12, bottom - top)
  local dy = top - self.detail_top
  if list[pick] then
    local ok, details = needle.touch.guard(ext.name, current().details, list[pick])
    for _, d in ipairs(ok and details or { { text = "couldn't show this: see JOURNAL", style = "bad" } }) do
      dy = draw_detail(font, look, d, dx, dy, dw)
    end
  end
  self.detail_h = dy + self.detail_top - top
  nc.clip(x, y, w, h)
  -- the keys, and the last key's name
  nc.rect(x + 16, bottom + 6, w - 32, 1, look.dim)
  font:text((menu.find ~= "" and ("found: \"" .. menu.find .. "\" (Esc shows all) · ") or "/ find · ") .. current().keys, x + 16, bottom + 14, look.dim)
  font:text("Tab / 1-5 next tab · ↑↓ choose · PageUp/PageDown read · Esc close", x + 16, bottom + 14 + lh, look.dim)
  local k = "last key: " .. (self.last_key ~= "" and self.last_key or "–")
  font:text(k, x + w - 16 - font:width(k), bottom + 14 + lh, look.dim)
end

-- ------------------------------------------------------------------ the mouse
-- Clicks: right button closes; a tab name switches tab; a row chooses it (double click "enters" it).
-- Wheel: over the details it scrolls them; over the list it moves the choice (fractions add up, for touchpads).
function Menu:mouse(kind, mx, my, button, clicks)
  if kind ~= "down" then return end
  if button == 3 then needle.close_overlay(self) return end       -- right click: close
  for i, s in ipairs(self.tab_spots or {}) do
    if mx >= s[1] and mx < s[2] and my < self.list_spot.y then self.tab, self.detail_top = i, 0; nc.redraw() return end
  end
  local l = self.list_spot
  if l and mx >= l.x and mx < l.x + l.w and my >= l.y and my < l.bottom then
    local i = l.first + math.floor((my - l.y) / l.lh)
    if items()[i] then
      self.pick[self.tab], self.detail_top = i, 0
      if clicks == 2 and current().enter then needle.run("menu:enter") end
    end
    nc.redraw()
  end
end

function Menu:wheel(dx, dy)
  local d = self.detail_spot
  if d and needle.views.mouse_x >= d.x then
    self.detail_top = math.max(0, math.min(math.max(0, (self.detail_h or 0) - d.h + 40), self.detail_top - dy * 40))
  else
    self.wheel_y = (self.wheel_y or 0) + dy * 3                -- small touchpad steps add up, both ways
    local rows = self.wheel_y >= 0 and math.floor(self.wheel_y) or math.ceil(self.wheel_y)
    self.wheel_y = self.wheel_y - rows
    self.pick[self.tab] = math.max(1, math.min(#items(), (self.pick[self.tab] or 1) - rows))
    if rows ~= 0 then self.detail_top = 0 end
  end
  nc.redraw()
end

-- ------------------------------------------------------------------ keys (only while the menu is open)
-- key(): makes a "menu:x" command whose `when` is "the menu is open and nothing is asked". So Escape, arrows, digits,
-- "/" etc. only mean menu things while it's open; otherwise those keys go to their usual owners.
local function key(name, keys, about, fn)
  needle.command("menu:" .. name, about, function() fn(); nc.redraw() end, function() return open() and not needle.line.asking end)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "menu:" .. name) end
end

-- Ctrl+E: if open, close. Otherwise first look for extension folders that appeared since start, and turn on each new one
-- that isn't in the off list, then open the menu.
needle.command("menu", "Opens the extension menu.", function()
  if open() then needle.close_overlay(menu) else
    for _, name in ipairs(needle.extensions.find_new()) do   -- a folder you just copied in shows up, and starts
      local off = false
      local f = io.open(nc.config_dir .. "/extensions-off.txt", "r")
      if f then for line in f:lines() do if line:match("^%s*(%S+)") == name then off = true end end f:close() end
      if not off then needle.extensions.turn_on(name) end
    end
    needle.overlay(menu)
  end
end, function() return not needle.line.asking end)
needle.key("ctrl+e", "menu")

key("close", "escape", "Clears what you found, or closes the extension menu.", function()
  if menu.find ~= "" then menu.find = "" else needle.close_overlay(menu) end
end)
key("find", "/", "Finds in this tab's list: type, and the list narrows as you type.", function()
  needle.ask { label = "Find in " .. current().title .. ": ", text = menu.find,
    suggest = function(t) menu.find = t; menu.pick[menu.tab] = 1; nc.redraw(); return {} end,
    done = function(t) menu.find = t end, cancel = function() menu.find = "" end }
end)
key("next-tab", "tab right", "Next tab.", function() menu.tab = menu.tab % #tabs + 1; menu.detail_top = 0 end)
key("previous-tab", "shift+tab left", "Previous tab.", function() menu.tab = (menu.tab - 2) % #tabs + 1; menu.detail_top = 0 end)
for i = 1, #tabs do key("tab-" .. i, tostring(i), "Tab " .. i .. ".", function() menu.tab, menu.detail_top = i, 0 end) end
-- move(): choose another row, kept inside the list; the details scroll back to the top.
local function move(by)
  menu.pick[menu.tab] = math.max(1, math.min(#items(), (menu.pick[menu.tab] or 1) + by))
  menu.detail_top = 0
end
key("up", "up", "Choose the one above.", function() move(-1) end)
key("down", "down", "Choose the one below.", function() move(1) end)
key("first", "home", "Choose the first.", function() move(-1e9) end)
key("last", "end", "Choose the last.", function() move(1e9) end)
key("read-up", "pageup", "Scroll the details up.", function() menu.detail_top = math.max(0, menu.detail_top - 300) end)
key("read-down", "pagedown", "Scroll the details down.", function() menu.detail_top = menu.detail_top + 300 end)
key("enter", "return", "Does the chosen thing (opens a file at its line, makes an extension …).", function()
  local item = chosen()
  if item and current().enter then current().enter(item, menu) end
end)
-- the tab's own keys: each tab lists { key = …, about = …, fn = function(item, menu) … end }
-- Each tab's own actions become commands that only work while that tab is shown.
for _, t in ipairs(tabs) do
  for _, a in ipairs(t.actions or {}) do
    needle.command("menu:" .. a.name, a.about, function()
      local item = chosen()
      if item then a.fn(item, menu) end
      nc.redraw()
    end, function() return open() and not needle.line.asking and current() == t end)
    needle.key(a.key, "menu:" .. a.name)
  end
end

function menu.close() needle.close_overlay(menu) end
-- menu.go(): jump to a tab by its title, and choose the first item matcher() says yes to (other extensions use it).
function menu.go(tab_title, matcher)               -- jump to a tab, and to the item matcher(item) picks
  for i, t in ipairs(tabs) do
    if t.title == tab_title then
      menu.tab, menu.detail_top = i, 0
      for j, it in ipairs(t.items()) do if matcher and matcher(it) then menu.pick[i] = j break end end
    end
  end
end

-- ------------------------------------------------------------------ hooks: the last key, reload on save, warn at start
needle.on("key", function(keys) menu.last_key = keys end)
needle.after("status", function(s) if s then s.right[#s.right + 1] = "Ctrl+E extensions" end end)

-- RELOAD ON SAVE: after saving a file that is inside an extension's folder, reload that extension (not this menu itself,
-- not one that is off or still loading, not when a program extension did the save, and not when the extension saved
-- its own file, which would reload it forever).
needle.after("doc.save", function(ok, doc)
  if not ok or not ext.get("reload_on_save") or not doc.path then return end
  if needle.bridge and needle.bridge.calling then return end   -- saved by a program extension: never reloads code
  for _, r in ipairs(needle.extensions.list) do
    -- (never while it's loading, nor for a save it made itself: that would reload it forever)
    if r.name ~= ext.name and r.status ~= "off" and r.status ~= "loading" and needle.touch.caller ~= r.name
       and doc.path:sub(1, #r.dir + 1) == r.dir .. "/" then
      local on = needle.extensions.reload(r.name)
      needle.say(on and ("Reloaded " .. r.name .. ": it's on") or ("Reloaded " .. r.name .. ": " .. r.status .. ", " .. tostring(r.why) .. " (Ctrl+E)"), 6)
    end
  end
end)

-- your extensions changed by another editor (or git pull): reloaded too. Their folders are watched.
-- RELOAD ON CHANGE: your extensions' folders are watched; when a .lua or extension.txt changes on disk (another editor,
-- git pull), the extension is reloaded 0.3 s later (one reload for a burst of changes).
local watching, due = {}, {}
local function watch_yours()
  for _, r in ipairs(needle.extensions.list) do
    if r.origin == "yours" and not watching[r.dir] then watching[r.dir] = needle.watch(r.dir) or false end
  end
end
needle.on("file.changed", function(path)
  if not ext.get("reload_on_save") or not (path:match("%.lua$") or path:match("extension%.txt$")) then return end
  for _, r in ipairs(needle.extensions.list) do
    if r.origin == "yours" and path:sub(1, #r.dir + 1) == r.dir .. "/" and r.status ~= "off" and r.status ~= "loading" and not due[r.name] then
      due[r.name] = needle.later(0.3, function()             -- (an editor writes a file in a few steps: wait for the last)
        due[r.name] = nil
        local on = needle.extensions.reload(r.name)
        needle.say(on and ("Reloaded " .. r.name .. " (changed on disk)") or ("Reloaded " .. r.name .. ": " .. r.status .. " (Ctrl+E)"), 6)
      end)
    end
  end
end)
needle.on("extension.loaded", watch_yours)

-- At start: watch your extensions, and if any failed, say so on the bottom line (setting menu.warn_at_start).
needle.on("start", function()
  watch_yours()
  if not ext.get("warn_at_start") then return end
  local bad = {}
  for _, r in ipairs(needle.extensions.list) do if r.status == "failed" then bad[#bad + 1] = r.name end end
  if #bad > 0 then needle.say(#bad .. " extension(s) failed: " .. table.concat(bad, ", ") .. ". Ctrl+E to see why.", 8) end
end)

ext.cleanup(function() needle.close_overlay(menu); needle.menu = nil end)
needle.menu = menu                                   -- other extensions can open it: needle.menu.go("JOURNAL")
