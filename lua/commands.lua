-- commands.lua: commands (named things Needle can do) and the keys that run them.
--
--   needle.command(name, about, fn [, when])   when: a function that says if it can run right now
--   needle.key("ctrl+s", "save")               a key for a command (the newest key binding wins)
--   needle.run("save", …)                      run a command by its name
-- Key names: "ctrl+", "alt+", "super+", "shift+" (in that order) then the key: "a", "f5", "return", "escape",
-- "tab", "backspace", "delete", "left", "pagedown", "home", "space", "keypad-enter" … The extension menu shows the
-- exact name of the last key you pressed, at its bottom.
--
-- Touch points: "command" (running any command) and "key" (any key press) are actions, so an extension can
-- watch or change what every command and every key does.

local touch = require "touch"
local journal = require "journal"

local commands = { list = {}, keys = {} }    -- keys["ctrl+s"] = { {command=, owner=}, … } newest first

-- A command can be replaced by another extension; the one it replaced is kept underneath, and comes back
-- when the replacer is turned off.
function commands.add(name, about, fn, when)
  local old = commands.list[name]
  if old and old.owner ~= touch.owner then
    journal.add("info", touch.owner, "replaces the command \"" .. name .. "\" (it was " .. old.owner .. "'s)")
  end
  local under = old
  while under and under.owner == touch.owner do under = under.under end   -- redefining your own: no pile-up
  commands.list[name] = { name = name, about = about or "", fn = fn, when = when, owner = touch.owner, under = under }
end

function commands.bind(keys, name)
  local list = commands.keys[keys] or {}
  table.insert(list, 1, { command = name, owner = touch.owner, keys = keys })
  commands.keys[keys] = list
end

-- can this command run right now?
function commands.ready(c)
  if not c.when then return true end
  local ok, yes = touch.guard(c.owner, c.when)
  return ok and yes
end

-- run a command (through the "command" touch point)
function commands.run(name, ...) return touch.call("command", name, ...) end

touch.action("command", "Runs a command by its name.", function(name, ...)
  local c = commands.list[name]
  if not c then needle.say("No command called \"" .. tostring(name) .. "\"") return false end
  local r = table.pack(touch.guard(c.owner, c.fn, ...))
  if not r[1] then needle.say(c.owner .. " failed doing \"" .. name .. "\": see the journal (Ctrl+E)") end
  return table.unpack(r, 1, r.n)
end, { args = "name, …", answer = "whatever the command answers" })

touch.action("key", "A key was pressed: runs the command bound to it, if it can run now.", function(keys, repeating)
  for _, b in ipairs(commands.keys[keys] or {}) do
    local c = commands.list[b.command]
    if c and commands.ready(c) then commands.run(b.command) return true end
  end
  return false
end, { args = "keys (\"ctrl+s\"), repeating (true while held down)", answer = "true when a command ran" })

-- the keys bound to a command, as one string ("ctrl+s, f2")
function commands.keys_for(name)
  local out = {}
  for keys, list in pairs(commands.keys) do
    for _, b in ipairs(list) do if b.command == name then out[#out + 1] = keys end end
  end
  table.sort(out)
  return table.concat(out, ", ")
end

-- remove an extension's commands and keys (turned off / reloading)
function commands.remove_owner(owner)
  for name, c in pairs(commands.list) do
    local keep, prev = c, nil                          -- take the owner's layers out; what's under comes back
    local layer = c
    while layer do
      if layer.owner == owner then
        if prev then prev.under = layer.under else keep = layer.under end
      else prev = layer end
      layer = layer.under
    end
    commands.list[name] = keep
  end
  for keys, list in pairs(commands.keys) do
    for i = #list, 1, -1 do if list[i].owner == owner then table.remove(list, i) end end
    if #list == 0 then commands.keys[keys] = nil end
  end
end

function commands.of(owner)
  local out = {}
  for _, c in pairs(commands.list) do if c.owner == owner then out[#out + 1] = c end end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

function commands.names()
  local out = {}
  for n in pairs(commands.list) do out[#out + 1] = n end
  table.sort(out)
  return out
end

return commands
