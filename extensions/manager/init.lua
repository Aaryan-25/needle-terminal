-- manager: the extension manager, and every setting in one place.
--   Ctrl+, opens it. On the left: "Needle" (its own settings, like the look) and every extension, on or off.
--   On the right: the chosen one's settings, each with what it does.
--   Keys:  ↑ ↓ choose · Tab / ← → between the two sides · Space turn the extension on/off · Enter change the
--          setting (on/off flips; choices go round; words and numbers are asked) · Delete back to its default ·
--          I install from a Git link · X remove one of yours (moved to ~/.config/needle/removed) · Esc close
-- The extension menu (Ctrl+E) is for seeing how extensions work; this is for choosing what you want.

local ext = ...
local E, S = needle.extensions, needle.settings

local M = needle.View:extend()
M.name = "manager"
local view = M:new()
view.side, view.left, view.right = 1, 1, 1

local function groups()                                -- "Needle", then every extension
  local out = { { name = "Needle", owner = "needle" } }
  for _, r in ipairs(E.list) do out[#out + 1] = { name = r.name, owner = r.name, rec = r } end
  return out
end
local function settings_of(g) return S.of(g.owner) end
local function chosen_group() local gs = groups(); view.left = math.max(1, math.min(view.left, #gs)); return gs[view.left] end
local function chosen_setting()
  local list = settings_of(chosen_group())
  view.right = math.max(1, math.min(view.right, #list))
  return list[view.right], list
end

local function show(v)
  if type(v) == "boolean" then return v and "on" or "off" end
  return tostring(v)
end

function M:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh = font:height() + 4
  nc.rect(x, y, w, h, look.background)
  font:text("EXTENSIONS AND SETTINGS", x + 16, y + 12, look.text)
  local top = y + 20 + lh * 2
  local bottom = y + h - needle.views.line_height() - lh * 3
  local lw = math.floor(w * 0.32)
  -- left: the groups
  local gs = groups()
  for i, g in ipairs(gs) do
    local ry = top + (i - 1) * lh
    if ry + lh > bottom then break end
    local picked = i == view.left
    if picked then nc.rect(x + 8, ry, lw - 8, lh, view.side == 1 and look.text or look.dim) end
    local color = picked and look.background or look.text
    font:text(g.name, x + 16, ry + 2, color)
    local status = g.rec and g.rec.status or ""
    font:text(status, x + lw - 12 - font:width(status), ry + 2, picked and color or look.dim)
  end
  -- right: its settings
  local g = chosen_group()
  local rx, rw = x + lw + 20, w - lw - 36
  nc.rect(rx - 10, top, 1, bottom - top, look.dim)
  if g.rec then font:text(g.rec.about or "", rx, top - lh, look.dim) end
  local _, list = chosen_setting()
  local ry = top
  for i, s in ipairs(list) do
    if ry + lh * 2 > bottom then break end
    local picked = i == view.right and view.side == 2
    if picked then nc.rect(rx - 6, ry, rw, lh * 2, look.text) end
    local color = picked and look.background or look.text
    local value = S.get(s.name)
    local changed = S.saved[s.name] ~= nil and value ~= s.default
    font:text(s.name:gsub("^[^%.]+%.", "") .. " = " .. show(value) .. (changed and "   (changed)" or ""), rx, ry + 2, color)
    nc.clip(rx, ry, rw - 12, lh * 2)
    font:text(s.about or "", rx + 16, ry + lh + 1, picked and color or look.dim)
    nc.clip(x, y, w, h)
    ry = ry + lh * 2 + 4
  end
  if #list == 0 then font:text("(no settings)", rx, top + 2, look.dim) end
  nc.rect(x + 16, bottom + 6, w - 32, 1, look.dim)
  font:text("↑↓ choose · Tab other side · Space on/off · Enter change · Delete default · I install from Git · X remove · Esc close", x + 16, bottom + 14, look.dim)
end

function M:mouse(kind, mx, my, button, clicks)
  if kind ~= "down" then return end
  local lh = needle.look.font:height() + 4
  local top = self.y + 20 + lh * 2
  if mx < self.x + math.floor(self.w * 0.32) then
    local i = math.floor((my - top) / lh) + 1
    if groups()[i] then view.side, view.left, view.right = 1, i, 1 end
  else
    local i = math.floor((my - top) / (lh * 2 + 4)) + 1
    if settings_of(chosen_group())[i] then
      view.side, view.right = 2, i
      if clicks == 2 then needle.run("manager:change") end
    end
  end
  nc.redraw()
end

-- ------------------------------------------------------------------ doing things
local function change(s)
  local v = S.get(s.name)
  if type(v) == "boolean" then S.set(s.name, not v) return end
  if s.choices then                                    -- go round the choices
    local at = 1
    for i, c in ipairs(s.choices) do if c == v then at = i end end
    S.set(s.name, s.choices[at % #s.choices + 1])
    return
  end
  needle.ask { label = s.name .. " = ", text = show(v), done = function(answer)
    if type(s.default) == "number" and not tonumber(answer) then return needle.say(s.name .. " needs a number") end
    S.set(s.name, answer)
    needle.say(s.name .. " = " .. answer)
  end }
end

local function install()
  needle.ask { label = "Install from a Git link: ", done = function(url)
    url = url:match("^%s*(.-)%s*$")
    if url == "" then return end
    local name = url:match("([^/]+)$"):gsub("%.git$", "")
    if not name:match("^[%w_%-]+$") then return needle.say("I can't make a name from that link") end
    local dest = nc.config_dir .. "/extensions/" .. name
    if nc.info(dest) then return needle.say(name .. " is already there: " .. dest) end
    nc.make_folder(nc.config_dir .. "/extensions")
    local p, why = nc.run({ "git", "clone", "--depth", "1", url, dest })
    if not p then return needle.say("Couldn't start git: " .. tostring(why)) end
    needle.say("Installing " .. name .. " …", 30)
    local t
    t = needle.every(0.2, function()
      local alive, code = p:alive()
      if alive then return end
      t:stop()
      local err = p:read_errors() or ""
      p:close()
      if code ~= 0 then return needle.say("Install failed: " .. (err:match("[^\n]+") or ("git exit code " .. code)), 10) end
      E.find_new()
      local on = E.turn_on(name)
      local r = E.by_name[name]
      needle.say(on and (name .. " is installed and on. Read it first if you didn't write it: a Lua extension can do anything.")
                    or (name .. " is installed but " .. (r and r.status or "?") .. ": " .. tostring(r and r.why)), 10)
    end)
  end }
end

local function remove(r)
  if r.origin ~= "yours" then return needle.say(r.name .. " comes with Needle: turn it off instead (Space)") end
  needle.ask { label = "Remove " .. r.name .. "? It's moved to " .. nc.config_dir .. "/removed (y = remove) ", done = function(a)
    if a:lower() ~= "y" and a:lower() ~= "yes" then return end
    E.turn_off(r.name)
    nc.make_folder(nc.config_dir .. "/removed")
    local to = nc.config_dir .. "/removed/" .. r.name .. "-" .. os.date("%Y%m%d-%H%M%S")
    local ok, why = os.rename(r.dir, to)
    if not ok then return needle.say("Couldn't move it: " .. tostring(why)) end
    for i, x in ipairs(E.list) do if x == r then table.remove(E.list, i) end end
    E.by_name[r.name] = nil
    needle.say(r.name .. " removed (it's in " .. to .. ")", 8)
  end }
end

-- ------------------------------------------------------------------ keys
local function open() return needle.views.top() == view and not needle.line.asking end
local function vcmd(name, about, keys, fn)
  needle.command("manager:" .. name, about, function() fn(); nc.redraw() end, open)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "manager:" .. name) end
end
vcmd("close", "Closes the manager.", "escape", function() needle.close_overlay(view) end)
vcmd("side", "The other side.", "tab left right shift+tab", function() view.side = view.side == 1 and 2 or 1 end)
vcmd("up", "The one above.", "up", function()
  if view.side == 1 then view.left, view.right = math.max(1, view.left - 1), 1 else view.right = math.max(1, view.right - 1) end
end)
vcmd("down", "The one below.", "down", function()
  if view.side == 1 then view.left, view.right = view.left + 1, 1 else view.right = view.right + 1 end
end)
vcmd("switch", "Turns the chosen extension on or off.", "space", function()
  local g = chosen_group()
  if not g.rec then return end
  if g.rec.name == ext.name then return needle.say("This is the manager itself") end
  if g.rec.status == "on" then E.turn_off(g.rec.name); needle.say(g.rec.name .. " is off")
  else
    local on = E.turn_on(g.rec.name)
    needle.say(on and (g.rec.name .. " is on") or (g.rec.name .. ": " .. g.rec.status .. ", " .. tostring(g.rec.why)), 6)
  end
end)
vcmd("change", "Changes the chosen setting.", "return", function()
  if view.side == 1 then view.side = 2 return end
  local s = chosen_setting()
  if s then change(s) end
end)
vcmd("default", "Puts the chosen setting back to its default.", "delete", function()
  local s = chosen_setting()
  if view.side == 2 and s then S.saved[s.name] = nil; S.write(); needle.emit("setting.changed", s.name, s.default); needle.say(s.name .. " is back to " .. show(s.default)) end
end)
vcmd("install", "Installs an extension from a Git link.", "i", install)
vcmd("remove", "Removes the chosen extension (if it's yours).", "x", function()
  local g = chosen_group()
  if g.rec then remove(g.rec) end
end)

needle.command("manager", "Opens the extension manager and settings.", function()
  needle.extensions.find_new()
  view.side = 1
  needle.overlay(view)
end, function() return not needle.line.asking end)
needle.key("ctrl+,", "manager")
