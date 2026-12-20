-- command-palette: Ctrl+Shift+P asks for a command on the bottom line and runs it.
--   Typing narrows the list: the letters in order ("ofl" finds open-folder), or words from what it does.
--   The ones you ran last come first; only commands that can run right now are offered; Tab takes the first.
--   Enter with a part of a name runs the best match. Recent ones are kept in data/command-palette/recent.txt.

local ext = ...
-- recent: the last 20 commands run, newest first, read from recent.txt at start.
-- remember(): move this name to the front (removing an older copy), keep 20, write the file again.
local file = nc.config_dir .. "/data/command-palette/recent.txt"
local recent = {}
do
  local f = io.open(file, "r")
  if f then for l in f:lines() do if l ~= "" then recent[#recent + 1] = l end end f:close() end
end
local function remember(name)
  for i = #recent, 1, -1 do if recent[i] == name then table.remove(recent, i) end end
  table.insert(recent, 1, name)
  while #recent > 20 do table.remove(recent) end
  nc.make_folder(nc.config_dir .. "/data/command-palette")
  local f = io.open(file, "w")
  if f then f:write(table.concat(recent, "\n"), "\n"); f:close() end
end

-- how well `t` matches a command: nil (not at all) or a score, higher is better
-- HOW score() WORKS (higher = better match): exact name 1000; the typed text inside the name 500 minus where it
-- starts; the typed letters appear in the name in order ("ofl" in "open-folder") 300 minus the gaps between them;
-- found in the description 100; otherwise no match (nil).
local function score(t, c)
  if t == "" then return 0 end
  local name, lt = c.name:lower(), t:lower()
  if name == lt then return 1000 end
  local at = name:find(lt, 1, true)
  if at then return 500 - at end                        -- a part of the name: earlier is better
  local i, gaps = 1, 0                                  -- the letters in order
  for ch in lt:gmatch(".") do
    local j = name:find(ch, i, true)
    if not j then i = nil break end
    gaps, i = gaps + (j - i), j + 1
  end
  if i then return 300 - gaps end
  if (c.about or ""):lower():find(lt, 1, true) then return 100 end   -- words from what it does
end

-- candidates(): every command that could run when the palette opened (not itself, not the ask: ones) that matches,
-- with a bonus for recently used ones, best first (ties: A-Z).
local ready = {}                                       -- what could run when the palette opened
local function candidates(t)
  local rank = {}
  for i, n in ipairs(recent) do rank[n] = 50 - i end
  local out = {}
  for _, n in ipairs(needle.commands.names()) do
    local c = needle.commands.list[n]
    local s = c and n ~= "run-command" and not n:match("^ask:") and ready[n] and score(t, c)
    if s then out[#out + 1] = { name = n, s = s + (rank[n] or 0) } end
  end
  table.sort(out, function(a, b) if a.s ~= b.s then return a.s > b.s end return a.name < b.name end)
  return out
end

-- HOW IT WORKS: note which commands can run right now (before the question opens, since asking changes that), ask
-- with live suggestions; on Enter: an exact name runs; otherwise the best match runs; remember it, show its key.
needle.command("run-command", "Runs any command by its name.", function()
  ready = {}
  for n, c in pairs(needle.commands.list) do if needle.commands.ready(c) then ready[n] = true end end
  needle.ask { label = "Command: ", suggest = function(t)
    local out = {}
    for _, c in ipairs(candidates(t)) do out[#out + 1] = c.name end
    return out
  end, done = function(name)
    if name == "" then return end
    if not needle.commands.list[name] then
      local best = candidates(name)[1]
      if not best then return needle.say("No command like \"" .. name .. "\"") end
      name = best.name
    end
    remember(name)
    local k = needle.commands.keys_for(name)
    if k ~= "" then needle.say(name .. "   (its key: " .. k .. ")", 3) end
    needle.run(name)
  end }
end, function() return not needle.line.asking and not needle.views.top() end)
needle.key("ctrl+shift+p", "run-command")
