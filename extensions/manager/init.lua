-- manager: the extension manager. Ctrl+Shift+X opens it.
--   On the left: every extension, on or off. On the right: what the chosen one is.
--   Keys:  ↑ ↓ choose · Space turn it on/off · Enter its info and settings (the settings extension, Ctrl+,) ·
--          I install from a Git link · U update one installed from Git · X remove one of yours (moved to ~/.config/needle/removed) · Esc close
-- The extension menu (Ctrl+E) is for seeing how extensions work; this is for choosing which ones you have.

-- HOW THIS FILE FITS: an overlay view, like the menu, but for choosing which extensions you have. It only uses
-- needle.extensions (lua/extensions.lua): turn_on / turn_off / reload / find_new, and runs git through nc.run.
-- view.left: the chosen row.
local ext = ...
local E = needle.extensions

local M = needle.View:extend()
M.name = "manager"
local view = M:new()
view.left = 1

-- groups(): one row per extension. chosen_group(): the chosen row (kept inside the list).
local function groups()                                -- every extension
  local out = {}
  for _, r in ipairs(E.list) do out[#out + 1] = { name = r.name, owner = r.name, rec = r } end
  return out
end
local function chosen_group() local gs = groups(); view.left = math.max(1, math.min(view.left, #gs)); return gs[view.left] end

-- HOW M:draw() WORKS: on the left, every extension with its status (scrolled so the chosen one is visible, the chosen
-- one highlighted); on the right, the chosen one's name, status, where it's from, its "about" wrapped to fit, and why
-- it isn't on (if it's waiting or failed); the keys at the bottom.
function M:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh = font:height() + 4
  nc.rect(x, y, w, h, look.background)
  font:text("EXTENSIONS", x + 16, y + 12, look.text)
  local top = y + 20 + lh * 2
  local bottom = y + h - needle.views.line_height() - lh * 3
  local lw = math.floor(w * 0.32)
  -- left: every extension, on or off
  local gs = groups()
  local first = math.max(1, view.left - math.floor((bottom - top) / lh) + 1)
  for i = first, #gs do
    local g, ry = gs[i], top + (i - first) * lh
    if ry + lh > bottom then break end
    local picked = i == view.left
    if picked then nc.rect(x + 8, ry, lw - 8, lh, look.text) end
    local color = picked and look.background or look.text
    font:text(g.name, x + 16, ry + 2, color)
    local status = g.rec.status or ""
    font:text(status, x + lw - 12 - font:width(status), ry + 2, picked and color or look.dim)
  end
  -- right: what the chosen one is
  local g = chosen_group()
  local rx, rw = x + lw + 20, w - lw - 36
  nc.rect(rx - 10, top, 1, bottom - top, look.dim)
  if g then
    local r = g.rec
    font:text(r.name .. "   " .. r.status .. (r.origin == "yours" and "   (yours)" or "   (comes with Needle)"), rx, top + 2, look.text)
    local ry, line = top + lh * 2, ""
    for word in tostring(r.about or ""):gmatch("%S+") do
      local try = line == "" and word or (line .. " " .. word)
      if font:width(try) > rw and line ~= "" then font:text(line, rx, ry, look.dim); ry, line = ry + lh, word else line = try end
    end
    font:text(line, rx, ry, look.dim)
    if r.status ~= "on" and r.status ~= "off" and r.why then font:text(tostring(r.why), rx, ry + lh * 2, look.error or "#ff6060") end
  end
  nc.rect(x + 16, bottom + 6, w - 32, 1, look.dim)
  font:text("↑↓ choose · Space on/off · Enter its info and settings · I install from Git · U update · X remove · Esc close", x + 16, bottom + 14, look.dim)
end

-- A click on the left list chooses a row (the same sums as drawing); a double click opens its settings.
function M:mouse(kind, mx, my, button, clicks)
  if kind ~= "down" then return end
  local lh = needle.look.font:height() + 4
  local top = self.y + 20 + lh * 2
  local bottom = self.y + self.h - needle.views.line_height() - lh * 3
  if mx < self.x + math.floor(self.w * 0.32) then
    local first = math.max(1, view.left - math.floor((bottom - top) / lh) + 1)
    local i = math.floor((my - top) / lh) + first
    if my >= top and groups()[i] then
      view.left = i
      if clicks == 2 then needle.run("manager:settings") end
    end
  end
  nc.redraw()
end

-- ------------------------------------------------------------------ doing things
-- HOW install() WORKS: ask for a Git link; the name is its last part without ".git" (must be a valid name); refuse if
-- that folder exists; start `git clone --depth 1` WITHOUT waiting. A timer checks every 0.2 s (reading git's output
-- so its pipe never fills); when git ends: failure -> say git's first error line; success -> find it, turn it on, and
-- remind you to read code you didn't write.
local function install()
  needle.ask { label = "Install from a Git link: ", done = function(url)
    url = url:match("^%s*(.-)%s*$"):gsub("/+$", "")
    if url == "" then return end
    local name = (url:match("([^/:]+)$") or ""):gsub("%.git$", "")
    if not name:match("^[%w_][%w_%-]*$") then return needle.say("I can't make a name from that link") end
    local dest = nc.config_dir .. "/extensions/" .. name
    if nc.info(dest) then return needle.say(name .. " is already there: " .. dest) end
    nc.make_folder(nc.config_dir .. "/extensions")
    local p, why = nc.run({ "git", "clone", "--depth", "1", url, dest })
    if not p then return needle.say("Couldn't start git: " .. tostring(why)) end
    needle.say("Installing " .. name .. " …", 30)
    local t, outs, errs = nil, {}, {}
    t = needle.every(0.2, function()
      local alive, code = p:alive()
      outs[#outs + 1] = p:read(); errs[#errs + 1] = p:read_errors()   -- read as it goes: a full pipe would stop git
      if alive then return end
      t:stop()
      local err = table.concat(errs)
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

-- remove(): only your own extensions. After a "y": turn it off, MOVE its folder to ~/.config/needle/removed/<name>-<time>
-- (nothing is deleted, so it can be brought back), and forget it.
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
-- open(): the manager's keys only work while it's the top overlay and nothing is asked. vcmd(): makes such a command.
-- Space: turning one ON from here counts as you allowing what it asks for (power, network ...), noted in the journal.
-- U: `git pull --ff-only` in its folder (only for yours installed from Git), then reload if anything changed.
local function open() return needle.views.top() == view and not needle.line.asking end
local function vcmd(name, about, keys, fn)
  needle.command("manager:" .. name, about, function() fn(); nc.redraw() end, open)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "manager:" .. name) end
end
vcmd("close", "Closes the manager.", "escape", function() needle.close_overlay(view) end)
vcmd("up", "The one above.", "up", function() view.left = math.max(1, view.left - 1) end)
vcmd("down", "The one below.", "down", function() view.left = view.left + 1 end)
vcmd("switch", "Turns the chosen extension on or off.", "space", function()
  local g = chosen_group()
  if not g then return end
  if g.rec.name == ext.name then return needle.say("This is the manager itself") end
  if g.rec.status == "on" then E.turn_off(g.rec.name); needle.say(g.rec.name .. " is off")
  else
    local asks = E.asks(g.rec)
    local on = E.turn_on(g.rec.name, true)                -- (you turned it on: what it asks for is allowed)
    if on and asks ~= "" then needle.journal.add("info", g.rec.name, "you allowed it: " .. asks) end
    needle.say(on and (g.rec.name .. " is on") or (g.rec.name .. ": " .. g.rec.status .. ", " .. tostring(g.rec.why)), 6)
  end
end)
vcmd("settings", "Opens the chosen extension's info and settings (the settings extension).", "return", function()
  local g = chosen_group()
  if not g then return end
  if not needle.commands.list["settings"] then return needle.say("The settings extension is off: Space on it turns it on") end
  needle.close_overlay(view)
  needle.run("settings", g.rec.name)
end)
vcmd("install", "Installs an extension from a Git link.", "i", install)
vcmd("update", "Updates the chosen extension from where it was installed (git pull), then reloads it.", "u", function()
  local g = chosen_group()
  if not g then return end
  local r = g.rec
  if r.origin ~= "yours" or not nc.info(r.dir .. "/.git") then return needle.say(r.name .. " wasn't installed from Git: nothing to update from") end
  local p, why = nc.run({ "git", "-C", r.dir, "pull", "--ff-only" })
  if not p then return needle.say("Couldn't start git: " .. tostring(why)) end
  needle.say("Updating " .. r.name .. " …", 30)
  local t, outs, errs = nil, {}, {}
  t = needle.every(0.2, function()
    local alive, code = p:alive()
    outs[#outs + 1] = p:read(); errs[#errs + 1] = p:read_errors()   -- read as it goes: a full pipe would stop git
    if alive then return end
    t:stop()
    local out, err = table.concat(outs), table.concat(errs)
    p:close()
    if code ~= 0 then return needle.say("Update failed: " .. (err:match("[^\n]+") or ("git exit code " .. code)), 10) end
    if out:find("Already up to date", 1, true) then return needle.say(r.name .. " is already up to date") end
    E.reload(r.name)
    needle.journal.add("info", r.name, "updated: " .. (out:match("[^\n]+") or ""))
    needle.say(r.name .. " updated and reloaded. Read what changed if you didn't write it.", 8)
  end)
end)
vcmd("remove", "Removes the chosen extension (if it's yours).", "x", function()
  local g = chosen_group()
  if g.rec then remove(g.rec) end
end)

needle.command("manager", "Opens the extension manager: on and off, install, remove.", function()
  needle.extensions.find_new()
  needle.overlay(view)
end, function() return not needle.line.asking end)
needle.key("ctrl+shift+x", "manager")
