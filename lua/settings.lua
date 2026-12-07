-- settings.lua: every setting Needle or an extension has, in one place.
-- Saved in ~/.config/needle/settings.txt as lines `name = value` (you can edit that file by hand too).
--
--   needle.settings.define(name, default, about [, choices])   choices: a list of allowed values, if any
--   needle.setting(name)          → its value (a number, true/false, or words)
--   needle.set(name, value)       changes it, saves the file, and sends the signal "setting.changed"
-- An extension's settings are named "EXTENSION.name"; ext.setting("name", default, about) does that for you.

local touch = require "touch"
local journal = require "journal"

local settings = { list = {}, saved = {} }
local file = nc.config_dir .. "/settings.txt"

local function parse(v)
  if v == "true" then return true elseif v == "false" then return false end
  return tonumber(v) or v
end

-- read what was saved (at start)
function settings.read()
  local f = io.open(file, "r")
  if not f then return end
  local n = 0
  for line in f:lines() do
    n = n + 1
    local k, v = line:match("^%s*([^#=%s][^=]-)%s*=%s*(.-)%s*$")
    if k then settings.saved[k] = parse(v)
    elseif line:match("%S") and not line:match("^%s*#") then
      journal.add("error", "needle", "settings.txt: I can't read this line: " .. line, file .. ":" .. n)
    end
  end
  f:close()
end

function settings.write()
  nc.make_folder(nc.config_dir)
  local f = io.open(file, "w")
  if not f then return false end
  f:write("# Needle's settings. name = value. Change them here or in Needle; both work.\n")
  local names = {}
  for k in pairs(settings.saved) do names[#names + 1] = k end
  table.sort(names)
  for _, k in ipairs(names) do f:write(k, " = ", tostring(settings.saved[k]), "\n") end
  f:close()
  return true
end

function settings.define(name, default, about, choices)
  local s = settings.list[name] or {}
  s.name, s.default, s.about, s.choices, s.owner = name, default, about or "", choices, touch.owner
  settings.list[name] = s
  return settings.get(name)
end

function settings.get(name)
  local v = settings.saved[name]
  if v ~= nil then return v end
  local s = settings.list[name]
  return s and s.default
end

function settings.set(name, value)
  if type(value) == "string" then value = parse(value) end
  settings.saved[name] = value
  settings.write()
  touch.emit("setting.changed", name, value)
  nc.redraw()
end

-- every setting an extension defined (for the menu), sorted by name
function settings.of(owner)
  local out = {}
  for _, s in pairs(settings.list) do if s.owner == owner then out[#out + 1] = s end end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

return settings
