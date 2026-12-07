-- dashboard: the start screen, like Neovim's, made to feel like a game's menu.
--   It opens when Needle starts with no file (setting dashboard.at_start), and with Ctrl+Alt+D any time.
--   ↑ ↓ (or the mouse) choose, Enter does it, a number does it at once, Escape goes to the page.
--   Every entry shows its own key: using the dashboard teaches you the keys.
--   Its entries are a list other extensions can add to: needle.dashboard.add{ title =, key =, run = function() … end }
-- Recent files are kept in ~/.config/needle/data/dashboard/recent.txt.

local ext = ...
ext.setting("at_start", true, "Show the dashboard when Needle starts with no file.")
ext.setting("animate", true, "A slow pulse on the chosen entry (draws every frame while the dashboard is open).")

local data = nc.config_dir .. "/data/dashboard"
local recent_file = data .. "/recent.txt"
local dash = { extra = {} }
needle.dashboard = dash

-- ------------------------------------------------------------------ recent files
local recent = {}
do
  local f = io.open(recent_file, "r")
  if f then for line in f:lines() do if line ~= "" then recent[#recent + 1] = line end end f:close() end
end
local function remember(path)
  if not path then return end
  path = nc.real_path(path) or path
  for i = #recent, 1, -1 do if recent[i] == path then table.remove(recent, i) end end
  table.insert(recent, 1, path)
  while #recent > 8 do table.remove(recent) end
  nc.make_folder(data)
  local f = io.open(recent_file, "w")
  if f then f:write(table.concat(recent, "\n"), "\n"); f:close() end
end
needle.after("open", function(doc) if doc then remember(doc.path) end end)
needle.after("doc.save", function(ok, doc) if ok then remember(doc.path) end end)

-- ------------------------------------------------------------------ the entries
local D = needle.View:extend()
D.name = "dashboard"
local view = D:new()
view.pick = 1

local function has(cmd) return needle.commands.list[cmd] ~= nil end
local function entries()
  local out = {}
  local function add(e) out[#out + 1] = e end
  local function close_then(fn) return function() needle.close_overlay(view); fn() end end
  add { title = "New page", key = "Ctrl+N", run = close_then(function() needle.run("new") end) }
  add { title = "Open a file", key = "Ctrl+O", run = close_then(function() needle.run("open") end) }
  if has("files:open-folder") then add { title = "Open a folder", key = "Ctrl+B for the tree", run = close_then(function() needle.run("files:open-folder") end) } end
  if has("manager") then add { title = "Extensions and settings", key = "Ctrl+,", run = close_then(function() needle.run("manager") end) } end
  if has("keys") then add { title = "Keys", key = "Ctrl+Alt+K", run = close_then(function() needle.run("keys") end) } end
  if has("menu") then add { title = "How Needle works (and making extensions)", key = "Ctrl+E", run = close_then(function() needle.run("menu") end) } end
  for _, e in ipairs(dash.extra) do add { title = e.title, key = e.key or "", run = close_then(e.run) } end
  add { title = "Quit", key = "Ctrl+Q", run = function() needle.close_overlay(view); needle.run("quit") end }
  for _, path in ipairs(recent) do
    if nc.info(path) then
      add { title = (path:gsub("^" .. nc.home:gsub("%p", "%%%0"), "~")), key = "", recent = true,
            run = close_then(function() needle.open(path) end) }
    end
  end
  return out
end

function dash.add(e)
  assert(type(e) == "table" and e.title and type(e.run) == "function", "needle.dashboard.add{ title =, run = function() end }")
  e.owner = needle.touch.owner
  dash.extra[#dash.extra + 1] = e
end
needle.on("extension.off", function(rec)
  for i = #dash.extra, 1, -1 do if dash.extra[i].owner == rec.name then table.remove(dash.extra, i) end end
end)

-- ------------------------------------------------------------------ drawing
local big
local function big_font()
  if not big or big.size ~= needle.look.font_file then
    big = { font = nc.font(needle.look.font_file, 64) or needle.look.font, size = needle.look.font_file }
  end
  return big.font
end

function D:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh = font:height() + 10
  nc.rect(x, y, w, h, look.background)
  local list = entries()
  view.pick = math.max(1, math.min(view.pick, #list))
  local title = big_font()
  local tw = title:width("NEEDLE")
  local cx = x + math.floor(w / 2)
  local top = y + math.max(30, math.floor(h * 0.12))
  title:text("NEEDLE", cx - math.floor(tw / 2), top, look.text)
  local sub = "a notepad that's all extensions"
  font:text(sub, cx - math.floor(font:width(sub) / 2), top + title:height() + 2, look.dim)
  -- the thread: a line from the title, through the chosen entry
  local col_w = math.min(620, w - 80)
  local lx = cx - math.floor(col_w / 2)
  local ey = top + title:height() + font:height() + 36
  local pulse = ext.get("animate") and (0.55 + 0.45 * math.sin(nc.time() * 2.4)) or 1
  self.spots = {}
  local shown_recent = false
  local n = 0
  for i, e in ipairs(list) do
    if e.recent and not shown_recent then
      shown_recent = true
      ey = ey + 12
      font:text("RECENT", lx, ey + 4, look.dim)
      ey = ey + lh
    end
    if not e.recent then n = n + 1 end
    if ey + lh > y + h - needle.views.line_height() - 30 then break end
    local picked = i == view.pick
    if picked then                                     -- solid, always readable; only the needle at its edge pulses
      nc.rect(lx - 12, ey, col_w + 24, lh, look.text)
      nc.rect(lx - 26, ey + 3, 6, lh - 6, string.format("#ffffff%02x", math.floor(60 + 195 * pulse)))
    end
    local color = picked and look.background or look.text
    local label = (e.recent and "  " or (n <= 9 and (n .. "  ") or "   ")) .. e.title
    font:text(label, lx, ey + 5, color)
    if e.key ~= "" then font:text(e.key, lx + col_w - font:width(e.key), ey + 5, picked and color or look.dim) end
    self.spots[#self.spots + 1] = { y1 = ey, y2 = ey + lh, i = i }
    ey = ey + lh
  end
  local hint = "↑↓ choose · Enter · a number · Esc to the page · Ctrl+Alt+D brings this back"
  font:text(hint, cx - math.floor(font:width(hint) / 2), y + h - needle.views.line_height() - lh, look.dim)
end

function D:mouse(kind, mx, my, button, clicks)
  for _, s in ipairs(self.spots or {}) do
    if my >= s.y1 and my < s.y2 then
      if view.pick ~= s.i then view.pick = s.i; nc.redraw() end
      if kind == "down" then local e = entries()[s.i]; if e then e.run() end end
      return
    end
  end
end

-- ------------------------------------------------------------------ opening, closing, keys
local function open_it()
  view.pick = 1
  needle.overlay(view)
  if ext.get("animate") then needle.animate(true) end
end
local close_overlay = needle.close_overlay
needle.after("open", function() if needle.views.top() == view then close_overlay(view) end end)

local function is_open() return needle.views.top() == view and not needle.line.asking end
local function vcmd(name, about, keys, fn)
  needle.command("dashboard:" .. name, about, function() fn(); nc.redraw() end, is_open)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "dashboard:" .. name) end
end
vcmd("close", "Closes the dashboard.", "escape", function() close_overlay(view) end)
vcmd("up", "The entry above.", "up", function() view.pick = math.max(1, view.pick - 1) end)
vcmd("down", "The entry below.", "down", function() view.pick = math.min(#entries(), view.pick + 1) end)
vcmd("do", "Does the chosen entry.", "return keypad-enter space", function() local e = entries()[view.pick]; if e then e.run() end end)
for i = 1, 9 do
  vcmd("do-" .. i, "Does entry " .. i .. ".", tostring(i), function()
    local n = 0
    for _, e in ipairs(entries()) do
      if not e.recent then n = n + 1; if n == i then e.run() return end end
    end
  end)
end
needle.command("dashboard", "Opens the start screen.", open_it, function() return not needle.line.asking end)
needle.key("ctrl+alt+d", "dashboard")

-- animation runs only while it's showing
needle.on("tick", function()
  if needle.views.top() ~= view then needle.animate(false) end
end)

needle.on("start", function()
  if ext.get("at_start") and #FILES == 0 and MODE ~= "test" and MODE ~= "check" then open_it() end
end)
ext.cleanup(function() needle.dashboard = nil end)
