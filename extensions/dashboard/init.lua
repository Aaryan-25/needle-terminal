-- dashboard: the start screen, made like an old arcade game's menu.
--   It opens when Needle starts with no file (setting dashboard.at_start), and with Ctrl+Alt+D any time.
--   ↑ ↓ (or the mouse) choose, Enter does it, a number does it at once, Escape goes to the page.
--   Every entry shows its own key: using the dashboard teaches you the keys.
--   Sections: START, CONTINUE (recent files), OPTIONS, LEARN, and ATTENTION when an extension failed.
--   Other extensions add entries: needle.dashboard.add{ title =, key =, run = function() … end [, section =] }
-- Recent files are kept in ~/.config/needle/data/dashboard/recent.txt.
-- Drawn with rectangles only (nc.rect) and Needle's font: the big letters are a 5×7 pixel font, below.

local ext = ...

-- HOW THIS FILE FITS: a full-screen overlay view. Other extensions (crt, ...) add entries with needle.dashboard.add.
-- It remembers recent files by hooking "open" and "doc.save".
local data = nc.config_dir .. "/data/dashboard"
local recent_file = data .. "/recent.txt"
local dash = { extra = {} }
needle.dashboard = dash

-- ------------------------------------------------------------------ recent files
-- recent: up to 8 recent files, newest first. remember(): move the file (by its real path) to the front, keep 8, save.
-- ago(): "how long ago" in words.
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

local function ago(t)
  local s = os.time() - (t or os.time())
  if s < 60 then return "JUST NOW" end
  if s < 3600 then return math.floor(s / 60) .. " MIN AGO" end
  if s < 86400 then return math.floor(s / 3600) .. " H AGO" end
  return math.floor(s / 86400) .. " DAYS AGO"
end

-- ------------------------------------------------------------------ the entries
local D = needle.View:extend()
D.name = "dashboard"
local view = D:new()
view.pick = 1

-- has(): does a command exist (its extension is on)? close_then(fn): an action that first closes the dashboard.
local function has(cmd) return needle.commands.list[cmd] ~= nil end
local function close_then(fn) return function() needle.close_overlay(view); fn() end end

-- one key to learn, chosen when it opens: a command that works anywhere and has a key
local tip
-- choose_tip(): picks one random command that works anywhere and has a key, to teach it (its first key, capitalised).
local function choose_tip()
  local pool = {}
  for name, c in pairs(needle.commands.list) do
    local k = needle.commands.keys_for(name)
    if not c.when and k ~= "" and c.about ~= "" and not name:match("^dashboard") then
      k = (k:match("^[^,]+") or k):gsub("%f[%w]%l", string.upper)   -- ctrl+alt+c → Ctrl+Alt+C (the first key only)
      pool[#pool + 1] = { keys = k, about = c.about }
    end
  end
  table.sort(pool, function(a, b) return a.keys < b.keys end)
  tip = #pool > 0 and pool[math.random(#pool)] or nil
end

-- every entry, in its section; numbers go to the ones that aren't recent files
-- HOW entries() WORKS: builds the list every time (so it's always current): ATTENTION (failed extensions) first, then
-- START, CONTINUE (recent files), OPTIONS, LEARN, other extensions' entries, QUIT. Only entries whose extension is on are
-- included. The first 9 entries that aren't recent files or warnings get the numbers 1-9.
local function entries()
  local out = {}
  local function add(section, e) e.section = section; out[#out + 1] = e end
  for _, r in ipairs(needle.extensions.list) do
    if r.status == "failed" then
      add("ATTENTION", { title = r.name:upper() .. " FAILED", key = "see why", bad = true,
        run = close_then(function()
          if has("settings") then needle.run("settings", r.name, "info") elseif has("menu") then needle.run("menu") end
        end) })
    end
  end
  add("START", { title = "NEW PAGE", key = "Ctrl+N", run = close_then(function() needle.run("new") end) })
  add("START", { title = "OPEN A FILE", key = "Ctrl+O", run = close_then(function() needle.run("open") end) })
  if has("files:open-folder") then add("START", { title = "OPEN A FOLDER", key = "Ctrl+B", run = close_then(function() needle.run("files:open-folder") end) }) end
  local slot = 0
  for _, path in ipairs(recent) do
    local info = nc.info(path)
    if info and slot < 4 then
      slot = slot + 1
      add("CONTINUE", { title = (path:match("[^/]+$") or path), where = (path:gsub("^" .. nc.home:gsub("%p", "%%%0"), "~")),
        key = ago(info.modified), recent = true, run = close_then(function() needle.open(path) end) })
    end
  end
  if has("settings") then add("OPTIONS", { title = "SETTINGS", key = "Ctrl+,", run = close_then(function() needle.run("settings") end) }) end
  if has("manager") then add("OPTIONS", { title = "EXTENSIONS", key = "Ctrl+Shift+X", run = close_then(function() needle.run("manager") end) }) end
  if has("keys") then add("OPTIONS", { title = "KEYS", key = "Ctrl+Alt+K", run = close_then(function() needle.run("keys") end) }) end
  if has("menu") then add("LEARN", { title = "HOW NEEDLE WORKS", key = "Ctrl+E", run = close_then(function() needle.run("menu") end) }) end
  for _, e in ipairs(dash.extra) do
    add(e.section and tostring(e.section):upper() or "MORE", { title = tostring(e.title):upper(), key = e.key or "", run = close_then(e.run) })
  end
  add("", { title = "QUIT", key = "Ctrl+Q", run = function() needle.close_overlay(view); needle.run("quit") end })
  local n = 0
  for _, e in ipairs(out) do if not e.recent and not e.bad and n < 9 then n = n + 1; e.number = n end end
  return out
end

-- dash.add(): another extension's entry, owned by it; removed again when that extension is turned off.
function dash.add(e)
  assert(type(e) == "table" and e.title and type(e.run) == "function", "needle.dashboard.add{ title =, run = function() end }")
  e.owner = needle.touch.owner
  dash.extra[#dash.extra + 1] = e
end
needle.on("extension.off", function(rec)
  for i = #dash.extra, 1, -1 do if dash.extra[i].owner == rec.name then table.remove(dash.extra, i) end end
end)

-- ------------------------------------------------------------------ the look
local SCREENS = { amber = "#ffb000", green = "#33ff66", cyan = "#33e0ff", white = "#f0f0f0" }
-- colours(): the main colour from the dashboard.colour setting ("look" = the text colour, a named screen, or a colour),
-- made 7 letters long (#rgb is widened), plus see-through versions for dim and faint.
local function colours()
  local c = tostring(ext.get("colour"))
  local main = c == "look" and needle.look.text or SCREENS[c] or c
  main = main:sub(1, 7)
  if #main == 4 then main = "#" .. main:sub(2, 2):rep(2) .. main:sub(3, 3):rep(2) .. main:sub(4, 4):rep(2) end
  return main, main .. "b0", main .. "50"                 -- bright, dim, faint
end

-- the big letters: 5×7 pixels each ("#" is a pixel)
local LETTERS = {
  N = { "#...#", "##..#", "#.#.#", "#..##", "#...#", "#...#", "#...#" },
  E = { "#####", "#....", "#....", "####.", "#....", "#....", "#####" },
  D = { "####.", "#...#", "#...#", "#...#", "#...#", "#...#", "####." },
  L = { "#....", "#....", "#....", "#....", "#....", "#....", "#####" },
}
-- pixel_word(): draws big letters from the 5x7 patterns above: one small square for every "#".
-- STARS: a fixed list made by a tiny repeatable random-number formula, so the sky looks the same every time.
-- blink_on(): true half the time (when blinking is on), so things can flash.
local function pixel_word(word, x, y, p, colour)
  for i = 1, #word do
    local g = LETTERS[word:sub(i, i)]
    for r, row in ipairs(g) do
      for c = 1, 5 do
        if row:sub(c, c) == "#" then nc.rect(x + (c - 1) * p, y + (r - 1) * p, p - (p > 3 and 1 or 0), p - (p > 3 and 1 or 0), colour) end
      end
    end
    x = x + 6 * p
  end
end

-- stars: the same every time (a fixed list), drifting left
local STARS = {}
do
  local seed = 7
  local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
  for i = 1, 90 do STARS[i] = { x = rnd(), y = rnd(), speed = 0.004 + rnd() * 0.02, size = rnd() < 0.15 and 3 or 2 } end
end

local function blink_on(rate) return not ext.get("blink") or math.floor(nc.time() * (rate or 2)) % 2 == 0 end

-- D:draw(): the arcade-style screen: background, drifting stars, the big NEEDLE title, the entries by section (the
-- chosen one highlighted and blinking), each with its key on the right, the tip, and optional scanlines. Where each
-- entry was drawn is kept (spots) for the mouse.
function D:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local bright, dim, faint = colours()
  local fh = font:height()
  local bottom_line = needle.views.line_height()
  h = h - bottom_line
  nc.rect(x, y, w, h + bottom_line, look.background)
  local col_w = math.min(640, w - 60)
  local lx = x + math.floor(w / 2) - math.floor(col_w / 2)
  if ext.get("stars") then                           -- behind everything, but not through the words of the menu
    local t = nc.time()
    for _, s in ipairs(STARS) do
      local sx = x + math.floor(((s.x - t * s.speed) % 1) * w)
      local sy = y + math.floor(s.y * h)
      if sx < lx - 40 or sx > lx + col_w + 10 or sy < y + h * 0.25 then
        nc.rect(sx, sy, s.size, s.size, s.size == 3 and dim or faint)
      end
    end
  end
  -- the frame: two lines, like an arcade cabinet's screen
  local m = math.max(6, math.floor(math.min(w, h) * 0.03))
  for _, k in ipairs { 0, 5 } do
    local fx, fy, fw, fhh = x + m + k, y + m + k, w - 2 * (m + k), h - 2 * (m + k)
    local c = k == 0 and bright or dim
    nc.rect(fx, fy, fw, 2, c); nc.rect(fx, fy + fhh - 2, fw, 2, c)
    nc.rect(fx, fy, 2, fhh, c); nc.rect(fx + fw - 2, fy, 2, fhh, c)
  end
  -- the title
  local p = math.max(2, math.min(12, math.floor(w * 0.5 / 35), math.floor(h * 0.13 / 7)))
  local tw = 35 * p
  local cx = x + math.floor(w / 2)
  local ty = y + m + 12 + math.floor(h * 0.03)
  pixel_word("NEEDLE", cx - math.floor(tw / 2) + math.max(2, p // 2), ty + math.max(2, p // 2), p, faint)   -- its shadow
  pixel_word("NEEDLE", cx - math.floor(tw / 2), ty, p, bright)
  local sub = "A NOTEPAD THAT'S ALL EXTENSIONS"
  local sy = ty + 7 * p + 10
  font:text(sub, cx - math.floor(font:width(sub) / 2), sy, dim)

  -- the menu
  local list = entries()
  view.pick = math.max(1, math.min(view.pick, #list))
  local ey = sy + fh + 18
  local row = fh + 6
  local foot = y + h - m - 14 - fh * 2               -- where the menu must stop
  -- the chosen one must be visible: skip from the top if the window is short
  local rows, last_section = {}, nil
  for i, e in ipairs(list) do
    if e.section ~= last_section then rows[#rows + 1] = { head = e.section }; last_section = e.section end
    rows[#rows + 1] = { i = i, e = e }
  end
  local fit = math.max(1, math.floor((foot - ey) / row))
  local at = 1
  for k, r in ipairs(rows) do if r.i == view.pick then at = k end end
  local first = math.max(1, at - fit + 1)
  if first > 1 and rows[first].i and rows[first - 1].head then first = first - 1 end
  self.spots = {}
  for k = first, #rows do
    local r = rows[k]
    if ey + row > foot then break end
    if r.head then
      if r.head ~= "" then
        font:text(r.head, lx, ey + 2, r.head == "ATTENTION" and "#ff5050" or dim)
        nc.rect(lx + font:width(r.head) + 10, ey + math.floor(fh / 2) + 1, col_w - font:width(r.head) - 10, 1, faint)
      end
      ey = ey + row
    else
      local e, picked = r.e, r.i == view.pick
      local c = e.bad and "#ff5050" or (picked and bright or dim)
      if picked then font:text("▶", lx - font:width("▶ "), ey + 2, blink_on(2.5) and c or dim) end
      local label = (e.number and (e.number .. "  ") or "   ") .. e.title
      font:text(label, lx + 10, ey + 2, picked and bright or c)
      if e.where and picked then font:text(e.where, lx + 10 + font:width(label .. "   "), ey + 2, faint) end
      if e.key ~= "" then font:text(e.key, lx + col_w - font:width(e.key), ey + 2, picked and bright or dim) end
      self.spots[#self.spots + 1] = { y1 = ey, y2 = ey + row, i = r.i }
      ey = ey + row
    end
  end

  -- the bottom: status, a tip, PRESS ENTER
  local on, failed = 0, 0
  for _, r in ipairs(needle.extensions.list) do
    if r.status == "on" then on = on + 1 elseif r.status == "failed" then failed = failed + 1 end
  end
  local status = on .. " EXTENSIONS ON" .. (failed > 0 and ("   " .. failed .. " FAILED") or "")
  local by = y + h - m - 12 - fh
  font:text(status, lx, by, failed > 0 and "#ff5050" or dim)
  if blink_on(1.2) then
    local press = "PRESS ENTER"
    font:text(press, lx + col_w - font:width(press), by, bright)
  end
  if tip then
    local t = "TIP  " .. tip.keys .. "  " .. tip.about
    while #t > 4 and font:width(t) > col_w do t = t:sub(1, -6) .. "…" end
    font:text(t, lx, by - fh - 6, dim)
  end

  if ext.get("scanlines") then
    for sy2 = y, y + h + bottom_line - 1, 3 do nc.rect(x, sy2, w, 1, "#00000040") end
  end
end

-- Moving over an entry chooses it; pressing does it.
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
-- open_it(): choose a tip, start on the first normal entry, show it, and animate only if stars or blinking are on.
-- Opening a file closes it. Its keys (arrows, Enter, Space, 1-9, Escape) only work while it's the top overlay.
-- Each tick, if it isn't showing any more, stop animating (so it costs nothing when closed).
-- At start, it opens if dashboard.at_start is on and no file was given (never in tests or --check).
local function animating() return ext.get("stars") or ext.get("blink") end
local function open_it()
  view.pick = 1
  choose_tip()
  for i, e in ipairs(entries()) do if not e.bad then view.pick = i break end end   -- start on NEW PAGE
  needle.overlay(view)
  if animating() then needle.animate(true) end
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
    for _, e in ipairs(entries()) do if e.number == i then e.run() return end end
  end)
end
needle.command("dashboard", "Opens the start screen.", open_it, function() return not needle.line.asking end)
needle.key("ctrl+alt+d", "dashboard")

-- it draws every frame only while it's showing (and only for stars or blinking)
needle.on("tick", function()
  if needle.views.top() ~= view then needle.animate(false) end
end)
needle.on("setting.changed", function(name)
  if name:match("^dashboard%.") and needle.views.top() == view then needle.animate(animating() == true) end
end)

needle.on("start", function()
  if ext.get("at_start") and #FILES == 0 and MODE ~= "test" and MODE ~= "check" then open_it() end
end)
ext.cleanup(function() needle.dashboard = nil end)
