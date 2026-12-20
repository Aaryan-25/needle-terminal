-- keys: the shortcut-keys manager.
--   Ctrl+Alt+K opens it: every command, its keys, and whose it is. Type to find one (any part of its name or
--   what it does); ↑ ↓ choose; Enter, then press the new keys (Escape: never mind); Delete takes its keys away;
--   Ctrl+R puts its keys back to how they were; Escape closes.
-- Your keys are kept in ~/.config/needle/keys.txt as lines `command = keys, keys`, and put back every start (and
-- whenever an extension loads, for its commands). It only hides keys (needle.unkey) and adds yours (needle.key):
-- turn this extension off and every key is exactly as Needle and the extensions made it.

-- HOW THIS FILE FITS: works only through commands.lua's public pieces: needle.key (add a key), needle.unkey (hide
-- someone else's key), C.keys / C.list (read). Because it never deletes anyone's key, turning it off undoes everything.
local ext = ...
local file = nc.config_dir .. "/keys.txt"
local C = needle.commands

-- ------------------------------------------------------------------ keys.txt
-- mine: your chosen keys per command (read from keys.txt). read(): each "command = keys, keys" line into mine.
-- write(): mine back to keys.txt, sorted.
local mine = {}                                        -- mine[command] = { "keys", … } (an empty list: no keys)
local function read()
  mine = {}
  local f = io.open(file, "r")
  if not f then return end
  for line in f:lines() do
    local name, keys = line:match("^%s*([^#=%s][^=]-)%s*=%s*(.-)%s*$")
    if name then
      local list = {}
      for k in keys:gmatch("[^,%s]+") do list[#list + 1] = k end
      mine[name] = list
    end
  end
  f:close()
end
local function write()
  nc.make_folder(nc.config_dir)
  local f = io.open(file, "w")
  if not f then return needle.say("Couldn't save " .. file) end
  f:write("# Your keys. command = keys, keys (nothing after = means no keys). Ctrl+Alt+K changes them.\n")
  local names = {}
  for n in pairs(mine) do names[#names + 1] = n end
  table.sort(names)
  for _, n in ipairs(names) do f:write(n, " = ", table.concat(mine[n], ", "), "\n") end
  f:close()
end

-- every key bound to a command by someone else (not hidden)
-- others(): keys for this command that someone else bound and that aren't hidden.
-- has_mine(): is this key already bound by this extension for this command as YOUR choice (custom)?
local function others(name)
  local out = {}
  for keys, list in pairs(C.keys) do
    for _, b in ipairs(list) do
      if b.command == name and b.owner ~= ext.name and not C.is_hidden(b) then out[#out + 1] = keys end
    end
  end
  return out
end
local function has_mine(keys, name)
  for _, b in ipairs(C.keys[keys] or {}) do if b.command == name and b.owner == ext.name and b.custom then return true end end
  return false
end

-- put my keys in place: hide the others' keys for those commands, add mine (safe to do again and again)
-- HOW apply() WORKS (safe to run any number of times): 1. remove this extension's custom bindings you no longer want.
-- 2. for each command in mine: hide every other key for it, and add each of your keys (marked custom) if not there.
-- Runs at load, at start, and after any other extension loads (its commands may be in keys.txt).
local function apply()
  for keys, list in pairs(C.keys) do                   -- my own old keys that aren't wanted any more go
    for i = #list, 1, -1 do
      local b = list[i]
      if b.owner == ext.name and b.custom then           -- (only the keys you chose; not this extension's own)
        local still = false
        for _, k in ipairs(mine[b.command] or {}) do if k == keys then still = true end end
        if not still then table.remove(list, i) end
      end
    end
  end
  for name, list in pairs(mine) do
    for _, k in ipairs(others(name)) do needle.unkey(k, name) end
    for _, k in ipairs(list) do
      if not has_mine(k, name) then needle.key(k, name); C.keys[k][1].custom = true end
    end
  end
  nc.redraw()
end
-- forget my keys for one command (they stay hidden until reload, so reload)
-- reset(): forget your keys for one command and reload this extension, which removes all its hides and keys at once
-- and then applies the rest again (the simplest way to give the old keys back).
local function reset(name)
  mine[name] = nil
  write()
  needle.extensions.reload(ext.name)                   -- (the cleanest way to give the old keys back)
end

-- ------------------------------------------------------------------ the overlay
local K = needle.View:extend()
K.name = "keys"
local view = K:new()
view.filter, view.pick, view.top, view.capturing = "", 1, 1, nil

-- rows(): every command (not ask: or keys: ones) whose name or description contains what you typed.
-- clash(): other commands on the same key.
local function rows()
  local out, f = {}, view.filter:lower()
  for _, name in ipairs(C.names()) do
    local c = C.list[name]
    if not name:match("^ask:") and not name:match("^keys:")
       and (f == "" or name:lower():find(f, 1, true) or (c.about or ""):lower():find(f, 1, true)) then
      out[#out + 1] = c
    end
  end
  return out
end

-- which other commands use these keys
local function clash(keys, name)
  local who = {}
  for _, b in ipairs(C.keys[keys] or {}) do
    if b.command ~= name and not C.is_hidden(b) then who[#who + 1] = b.command end
  end
  return who
end

-- a real clash: two commands that work everywhere (no "only when …") on the same key: only one of them can run
-- (both work right now, on the page with nothing open: commands that only work inside a view don't count)
-- HOW A "REAL" CLASH IS DECIDED: two commands on one key only matter if both can run in the same situation. everywhere():
-- while something is open, only commands with no `when` count; otherwise, those whose `when` says yes right now.
-- real_clashes(): for each of this command's keys, the other commands (from another extension) that also count.
-- check_clashes(): reports each clashing key once in the journal and once on the bottom line. Runs at start and 0.3 s
-- after extensions load.
local function everywhere(c)
  if not c then return false end
  if needle.views.top() or needle.line.asking then return not c.when end   -- (while something is open: only "always")
  return C.ready(c)
end
local function real_clashes(name)
  local c = C.list[name]
  if not everywhere(c) then return {} end
  local out = {}
  for k in C.keys_for(name):gmatch("[^,%s]+") do
    for _, o in ipairs(clash(k, name)) do
      local oc = C.list[o]
      if everywhere(oc) and oc.owner ~= c.owner then out[#out + 1] = k .. " is also " .. o end
    end
  end
  return out
end
local function check_clashes()                           -- say so in the journal and on the bottom line
  local said, n = {}, 0
  for name in pairs(C.list) do
    for _, text in ipairs(real_clashes(name)) do
      local key = text:match("^(%S+)")
      if not said[key] then said[key] = true; n = n + 1; needle.journal.add("error", ext.name, "two commands on one key: " .. name .. " and " .. text:gsub("^%S+ is also ", "")  .. " (" .. key .. "); change one in Ctrl+Alt+K") end
    end
  end
  if n > 0 then needle.say(n .. " key" .. (n == 1 and " is" or "s are") .. " used twice: Ctrl+Alt+K shows them (marked !)", 6) end
  return n
end
needle.on("start", check_clashes)
local pending                                            -- an extension turned on later: check again (once, soon)
needle.on("extension.loaded", function()
  if pending then return end
  pending = needle.later(0.3, function() pending = nil; check_clashes() end)
end)
needle.command("keys:clashes", "Says which keys two commands share.", function()
  if check_clashes() == 0 then needle.say("No key is used twice") end
end)

-- HOW K:draw() WORKS: title and what you're finding; three columns: command, its keys ("!" in red for a real clash),
-- and whose it is ("(changed)" if you changed it); the chosen row highlighted (or "press the new keys" while
-- capturing); underneath, its description and what else uses its keys.
function K:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh = font:height() + 4
  nc.rect(x, y, w, h, look.background)
  font:text("KEYS", x + 16, y + 12, look.text)
  font:text("find: " .. view.filter .. "_", x + 120, y + 12, look.dim)
  local list = rows()
  view.pick = math.max(1, math.min(view.pick, #list))
  local top = y + 20 + lh * 2
  local bottom = y + h - needle.views.line_height() - lh * 4
  local n = math.max(1, math.floor((bottom - top) / lh))
  if view.pick < view.top then view.top = view.pick end
  if view.pick >= view.top + n then view.top = view.pick - n + 1 end
  local col2, col3 = x + math.floor(w * 0.36), x + math.floor(w * 0.66)
  font:text("command", x + 16, top - lh, look.dim); font:text("keys", col2, top - lh, look.dim); font:text("from", col3, top - lh, look.dim)
  nc.clip(x, top, w, bottom - top)
  for i = view.top, math.min(#list, view.top + n - 1) do
    local c = list[i]
    local ry = top + (i - view.top) * lh
    local picked = i == view.pick
    if picked then nc.rect(x + 8, ry, w - 16, lh, look.text) end
    local color = picked and look.background or look.text
    font:text(c.name, x + 16, ry + 2, color)
    local keys = C.keys_for(c.name)
    if picked and view.capturing then keys = "press the new keys …" end
    font:text(keys ~= "" and keys or "–", col2, ry + 2, (keys ~= "" and not picked) and look.text or (picked and color or look.dim))
    if #real_clashes(c.name) > 0 then font:text("!", col2 - 14, ry + 2, picked and color or "#ff5050") end
    font:text(c.owner .. (mine[c.name] and "  (changed)" or ""), col3, ry + 2, picked and color or look.dim)
  end
  nc.clip(x, y, w, h)
  local c = list[view.pick]
  local by = bottom + 8
  nc.rect(x + 16, by - 4, w - 32, 1, look.dim)
  if c then
    font:text(c.about or "", x + 16, by + 4, look.text)
    for _, k in ipairs(C.keys_for(c.name) == "" and {} or { C.keys_for(c.name) }) do
      local who = {}
      for kk in k:gmatch("[^,%s]+") do for _, o in ipairs(clash(kk, c.name)) do who[#who + 1] = kk .. " also: " .. o end end
      local bad = real_clashes(c.name)
      if #bad > 0 then font:text("! " .. table.concat(bad, " · ") .. " (only one can work: change one)", x + 16, by + 4 + lh, "#ff5050")
      elseif #who > 0 then font:text(table.concat(who, " · "), x + 16, by + 4 + lh, look.dim) end
    end
  end
  font:text("type to find · ↑↓ choose · Enter change · Delete no keys · Ctrl+R back to how it was · Esc close", x + 16, by + 4 + lh * 2, look.dim)
end

-- Typed letters narrow the list (not while capturing new keys).
function K:text(t)
  if view.capturing then return end
  view.filter = view.filter .. t
  view.pick, view.top = 1, 1
  nc.redraw()
end

-- while capturing, the next keys pressed are the new keys (nothing else happens with them)
-- HOW CAPTURING WORKS: after Enter, the NEXT key pressed (anything, even Ctrl+S) is caught here before Needle uses it:
-- Escape cancels; any other key becomes the command's only key (saved and applied). STOP keeps it from doing anything else.
needle.before("key", function(keys)
  if not view.capturing or needle.views.top() ~= view then return end
  local name = view.capturing
  view.capturing = nil
  if keys == "escape" then needle.say("Not changed") nc.redraw() return needle.STOP, true end
  mine[name] = { keys }
  write()
  apply()
  local who = clash(keys, name)
  needle.say(name .. " is now " .. keys .. (#who > 0 and ("  (also: " .. table.concat(who, ", ") .. ")") or ""), 6)
  nc.redraw()
  return needle.STOP, true
end)

-- The manager's own keys only work while it is the top overlay (see commands.lua's `when`).
local function open() return needle.views.top() == view and not needle.line.asking end
local function vcmd(name, about, keys, fn)
  needle.command("keys:" .. name, about, function() fn(); nc.redraw() end, open)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "keys:" .. name) end
end
vcmd("close", "Closes the keys manager.", "escape", function()
  if view.filter ~= "" then view.filter = "" else needle.close_overlay(view) end
end)
vcmd("up", "The command above.", "up", function() view.pick = math.max(1, view.pick - 1) end)
vcmd("down", "The command below.", "down", function() view.pick = view.pick + 1 end)
vcmd("page-up", "A screen up.", "pageup", function() view.pick = math.max(1, view.pick - 15) end)
vcmd("page-down", "A screen down.", "pagedown", function() view.pick = view.pick + 15 end)
vcmd("back", "Deletes a letter of what you're finding.", "backspace", function()
  view.filter = view.filter:sub(1, (utf8.offset(view.filter, -1) or 1) - 1)
end)
vcmd("change", "Change the chosen command's keys: press the new ones.", "return", function()
  local c = rows()[view.pick]
  if c then view.capturing = c.name end
end)
vcmd("none", "Takes the chosen command's keys away.", "delete", function()
  local c = rows()[view.pick]
  if not c then return end
  mine[c.name] = {}
  write(); apply()
  needle.say(c.name .. " has no keys now (Ctrl+R puts them back)")
end)
vcmd("reset", "Puts the chosen command's keys back to how they were.", "ctrl+r", function()
  local c = rows()[view.pick]
  if c and mine[c.name] then
    local name = c.name
    reset(name)
    needle.say(name .. ": keys back to how they were")
  end
end)

needle.command("keys", "Opens the shortcut-keys manager.", function()
  view.filter, view.pick, view.top, view.capturing = "", 1, 1, nil
  needle.overlay(view)
end, function() return not needle.line.asking end)
needle.key("ctrl+alt+k", "keys")

-- my keys, now and whenever an extension loads (its commands might be in keys.txt)
read()
apply()
needle.on("extension.loaded", function(rec) if rec.name ~= ext.name then apply() end end)
needle.on("start", apply)
