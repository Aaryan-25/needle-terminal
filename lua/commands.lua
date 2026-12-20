-- commands.lua: commands (named things Needle can do) and the keys that run them.
--
--   needle.command(name, about, fn [, when])   when: a function that says if it can run right now
--   needle.key("ctrl+s", "save")               a key for a command (the newest key binding wins)
--   needle.unkey("ctrl+s" [, "save"])          take a key away (back when the extension that did it is off)
--   needle.run("save", …)                      run a command by its name
-- Key names: "ctrl+", "alt+", "super+", "shift+" (in that order) then the key: "a", "f5", "return", "escape",
-- "tab", "backspace", "delete", "left", "pagedown", "home", "space", "keypad-enter" … The extension menu shows the
-- exact name of the last key you pressed, at its bottom.
--
-- Touch points: "command" (running any command) and "key" (any key press) are actions, so an extension can
-- watch or change what every command and every key does.

-- HOW THIS FILE FITS: start.lua puts add/bind/run/unbind into needle (needle.command, needle.key, needle.run,
-- needle.unkey). The "key" action below is what start.lua's needle_event calls for every key press.
-- extensions.lua calls remove_owner() when an extension goes off. The keys extension shows/changes bindings.
local touch = require "touch"
local journal = require "journal"

local commands = { list = {}, keys = {}, hidden = {} }    -- keys["ctrl+s"] = { {command=, owner=}, … } newest first
-- hidden: keys an extension took away (needle.unkey): { {keys=, command= or nil (all), owner=}, … }

-- A command can be replaced by another extension; the one it replaced is kept underneath, and comes back
-- when the replacer is turned off.
-- HOW add() WORKS: check the arguments (explain.lua gives a friendly error) -> if the name belongs to someone
-- else and this extension is fenced (power: limited, or a program without power: full), refuse -> note a
-- takeover in the journal -> the new command goes on top, keeping the old one underneath (`under`), skipping
-- this extension's own older versions so redefining doesn't pile up copies.
function commands.add(name, about, fn, when)
  require("explain").check("needle.command", "name, about, fn [, when]",
    { { "string", "name" }, { "string|nil", "about" }, { "function", "fn" }, { "function|nil", "when" } }, name, about, fn, when)
  local old = commands.list[name]
  -- taking over another extension's command (or Needle's: save, quit …) needs full trust, like replacing a core
  -- point: a limited Lua extension or a program without power: full makes its own commands only
  if old and old.owner ~= touch.owner and needle.extensions then
    local rec = needle.extensions.by_name[touch.owner]
    local fenced = (needle.sandbox and needle.sandbox.limited[touch.owner]) or (rec and rec.kind == "program" and rec.power ~= "full")
    if fenced then
      error("needle.command: \"" .. name .. "\" is " .. old.owner .. "'s; " .. touch.owner ..
            " can't take it over without power: full (name yours \"" .. touch.owner .. ":…\")", 2)
    end
  end
  if old and old.owner ~= touch.owner then
    journal.add("info", touch.owner, "replaces the command \"" .. name .. "\" (it was " .. old.owner .. "'s)")
  end
  local under = old
  while under and under.owner == touch.owner do under = under.under end   -- redefining your own: no pile-up
  commands.list[name] = { name = name, about = about or "", fn = fn, when = when, owner = touch.owner, under = under }
end

-- bind(): adds the key at the FRONT of that key's list, so the newest binding is tried first.
function commands.bind(keys, name)
  require("explain").check("needle.key", "keys, command", { { "string", "keys" }, { "string", "command" } }, keys, name)
  local list = commands.keys[keys] or {}
  table.insert(list, 1, { command = name, owner = touch.owner, keys = keys })
  commands.keys[keys] = list
end

-- needle.unkey(keys [, command]): take a key away from a command (or from every command, if none is named),
-- even one Needle or another extension bound. It isn't deleted, just hidden: when the extension that hid it is
-- turned off, the key works again. (A shortcut-keys manager: unkey the old, needle.key the new.)
function commands.unbind(keys, name)
  commands.hidden[#commands.hidden + 1] = { keys = keys, command = name, owner = touch.owner }
end
-- is_hidden(): a binding is hidden if someone OTHER than its owner unkeyed that key (for that command, or for all).
local function is_hidden(b)
  for _, h in ipairs(commands.hidden) do
    if h.keys == b.keys and (h.command == nil or h.command == b.command) and h.owner ~= b.owner then return true end
  end
  return false
end
commands.is_hidden = is_hidden

-- can this command run right now?
-- ready(): no `when` -> always. Else ask `when` (guarded, as the command's owner); an error counts as "no".
function commands.ready(c)
  if not c.when then return true end
  local ok, yes = touch.guard(c.owner, c.when)
  return ok and yes
end

-- run a command (through the "command" touch point)
function commands.run(name, ...) return touch.call("command", name, ...) end

-- The "command" action: unknown name -> say so, answer false. Otherwise run it as its owner (guarded);
-- on failure say who failed. Answers what guard answered (true + the command's answers, or false + error).
touch.action("command", "Runs a command by its name.", function(name, ...)
  local c = commands.list[name]
  if not c then needle.say("No command called \"" .. tostring(name) .. "\"") return false end
  local r = table.pack(touch.guard(c.owner, c.fn, ...))
  if not r[1] then needle.say(c.owner .. " failed doing \"" .. name .. "\": see the journal (Ctrl+E)") end
  return table.unpack(r, 1, r.n)
end, { args = "name, …", answer = "whatever the command answers" })

-- The "key" action: try each binding of this key, newest first; the first one whose command exists, isn't hidden
-- and is ready right now runs, and the answer is true (start.lua then doesn't type the key's letter).
-- This is how one key (e.g. Return) can mean different things: "ask:answer" only when asking, else the page's.
touch.action("key", "A key was pressed: runs the command bound to it, if it can run now.", function(keys, repeating)
  for _, b in ipairs(commands.keys[keys] or {}) do
    local c = commands.list[b.command]
    if c and not is_hidden(b) and commands.ready(c) then commands.run(b.command) return true end
  end
  return false
end, { args = "keys (\"ctrl+s\"), repeating (true while held down)", answer = "true when a command ran" })

-- the keys bound to a command, as one string ("ctrl+s, f2")
function commands.keys_for(name)
  local out = {}
  for keys, list in pairs(commands.keys) do
    for _, b in ipairs(list) do if b.command == name and not is_hidden(b) then out[#out + 1] = keys end end
  end
  table.sort(out)
  return table.concat(out, ", ")
end

-- remove an extension's commands and keys (turned off / reloading)
-- HOW remove_owner() WORKS: for every command, walk its stack of layers (top to bottom) and cut out this owner's
-- layers; whatever was under comes back. Then remove its key bindings (dropping empty keys) and its unkeys.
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
  for i = #commands.hidden, 1, -1 do if commands.hidden[i].owner == owner then table.remove(commands.hidden, i) end end
end

-- of(): one extension's commands, A-Z. names(): every command's name, A-Z.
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
