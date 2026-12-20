-- settings.lua: every setting Needle or an extension has, in one place.
-- Saved in ~/.config/needle/settings.txt as lines `name = value` (you can edit that file by hand too).
--
--   needle.settings.define(name, default, about [, kind])
--   needle.setting(name)          → its value (true/false, a number, or words); a wrong saved value gives the default
--   needle.set(name, value)       → true, or nil and why it was refused. Saves, and sends the signal "setting.changed".
-- An extension's settings are named "EXTENSION.name"; ext.setting("name", default, about [, kind]) does that for you,
-- and so does a `setting:` line in its extension.txt (then they show even while it's off).
--
-- Every setting has a kind, which says what it may be. Written as words:
--   on/off                         true or false
--   number   number 0 to 1         any number (between two, if given)
--   whole number 1 to 120          a whole number
--   one of a, b, c                 one of those words (add "a colour" to the list to also allow #rrggbb)
--   colour                         #rgb, #rrggbb or #rrggbbaa
--   key                            a key, like ctrl+alt+o
--   file   folder                  a path that exists (or empty)
--   words                          anything on one line
-- With no kind, it's guessed from the default: true/false → on/off, a number → number, "#…" → colour, else words.
-- (A list of words as the kind, like { "mono", "colour" }, means "one of" those.)

-- HOW THIS FILE FITS: start.lua calls settings.read() early (before look.lua needs the font settings).
-- settings.list = every defined setting (name -> {kind, default, about, owner}).
-- settings.saved = what settings.txt says (only the ones you changed). A value = saved if valid, else the default.
local touch = require "touch"
local journal = require "journal"

local settings = { list = {}, saved = {} }
local file = nc.config_dir .. "/settings.txt"

-- parse(): text from a file -> true/false, a number, or the text itself.
local function parse(v)
  if v == "true" then return true elseif v == "false" then return false end
  return tonumber(v) or v
end
settings.parse = parse

-- ------------------------------------------------------------------ kinds
local function is_colour(v) return type(v) == "string" and (v:match("^#%x%x%x$") or v:match("^#%x%x%x%x%x%x$") or v:match("^#%x%x%x%x%x%x%x%x$")) ~= nil end

-- "whole number 1 to 120" → { type = "number", whole = true, min = 1, max = 120, text = "…" }; nil, why if it isn't a kind
-- HOW kind() WORKS: turns the words describing a kind into a table the checker uses.
-- Already a table -> use it. A list of words -> "one of" those. No kind -> guess from the default.
-- Then by the words: on/off -> bool; "number"/"whole number" (with an optional "A to B" range; the smallest
-- must come first) -> number; "one of a, b" (and maybe "a colour") -> choice; colour; key; file; folder; words.
-- Anything else -> nil and why.
function settings.kind(spec, default)
  if type(spec) == "table" and spec.type then return spec end
  if type(spec) == "table" then                         -- a list of words: one of them
    local k = { type = "choice", choices = {} }
    for _, c in ipairs(spec) do k.choices[#k.choices + 1] = tostring(c) end
    k.text = "one of " .. table.concat(k.choices, ", ")
    return k
  end
  if spec == nil or spec == "" then                     -- guess from the default
    if type(default) == "boolean" then spec = "on/off"
    elseif type(default) == "number" then spec = math.type(default) == "integer" and "whole number" or "number"
    elseif is_colour(default) then spec = "colour"
    else spec = "words" end
  end
  local s = tostring(spec):lower():gsub("^%s+", ""):gsub("%s+$", "")
  local k = { text = s }
  if s == "on/off" or s == "on or off" then k.type = "bool"
  elseif s:match("^whole number") or s:match("^number") then
    k.type, k.whole = "number", s:match("^whole") ~= nil
    local rest = s:gsub("^whole number", ""):gsub("^number", "")
    if rest:match("%S") then
      local a, b = rest:match("^%s*(%-?[%d%.]+)%s+to%s+(%-?[%d%.]+)%s*$")
      if not (tonumber(a) and tonumber(b)) then return nil, "a number kind is written \"number 0 to 1\" or \"whole number 1 to 120\"" end
      k.min, k.max = tonumber(a), tonumber(b)
      if k.min > k.max then return nil, "the smallest number comes first (" .. a .. " is more than " .. b .. ")" end
    end
  elseif s:match("^one of") then
    k.type, k.choices = "choice", {}
    for c in s:gsub("^one of:?", ""):gmatch("[^,]+") do
      c = c:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^or%s+", "")
      if c == "a colour" or c == "any colour" then k.colour_ok = true elseif c ~= "" then k.choices[#k.choices + 1] = c end
    end
    if #k.choices == 0 and not k.colour_ok then return nil, "\"one of\" needs the words, by commas: one of red, green" end
  elseif s == "colour" or s == "color" then k.type = "colour"
  elseif s == "key" then k.type = "key"
  elseif s == "file" or s == "folder" then k.type = s
  elseif s == "words" or s == "text" then k.type = "words"
  else return nil, "\"" .. s .. "\" isn't a kind (on/off, number, whole number, one of …, colour, key, file, folder, words)" end
  return k
end

-- check(setting, value) → the value as it should be stored, or nil and why not
-- HOW check() WORKS: no kind -> accept anything. Text is trimmed first. Then by kind:
-- bool: true/on/yes or false/off/no. number: must be a number, whole if asked, inside the range if given.
-- choice: one of the words (any capitals, stored as written in the kind), or a colour if allowed.
-- colour: #rgb / #rrggbb / #rrggbbaa. key: only key letters, no "++", not starting with "+".
-- file/folder: empty is fine; else (with ~ as home) it must exist and be the right type. words: one line.
-- Returns the cleaned value, or nil + why.
function settings.check(s, v)
  local k = s and s.kind
  if not k then return v end
  if type(v) == "string" then v = v:gsub("^%s+", ""):gsub("%s+$", "") end
  if k.type == "bool" then
    if type(v) == "boolean" then return v end
    local w = tostring(v):lower()
    if w == "true" or w == "on" or w == "yes" then return true end
    if w == "false" or w == "off" or w == "no" then return false end
    return nil, "should be on or off"
  elseif k.type == "number" then
    local n = tonumber(v)
    if not n then return nil, "should be a " .. (k.whole and "whole number" or "number") end
    if k.whole and n ~= math.floor(n) then return nil, "should be a whole number" end
    if k.min and (n < k.min or n > k.max) then return nil, "should be from " .. k.min .. " to " .. k.max end
    if k.whole then n = math.tointeger(n) or n end
    return n
  elseif k.type == "choice" then
    local w = tostring(v)
    for _, c in ipairs(k.choices) do if c:lower() == w:lower() then return c end end
    if k.colour_ok and is_colour(w) then return w end
    return nil, "should be " .. (#k.choices > 0 and ("one of " .. table.concat(k.choices, ", ")) or "") ..
      (k.colour_ok and ((#k.choices > 0 and ", or " or "") .. "a colour like #33ff66") or "")
  elseif k.type == "colour" then
    if is_colour(tostring(v)) then return tostring(v) end
    return nil, "should be a colour like #33ff66 (or #33ff6680 to see through it)"
  elseif k.type == "key" then
    local w = tostring(v):lower()
    if w == "" or w:match("^[%w%+%-%.,;/'%[%]=`\\]+$") and not w:match("%+%+") and not w:match("^%+") then return w end
    return nil, "should be a key like ctrl+alt+o"
  elseif k.type == "file" or k.type == "folder" then
    local w = tostring(v)
    if w == "" then return w end
    local path = w:gsub("^~", os.getenv("HOME") or "~")
    local info = nc.info(path)
    if not info then return nil, "there's no " .. k.type .. " " .. w end
    if (k.type == "folder") ~= (info.folder == true) then return nil, w .. " isn't a " .. k.type end
    return w
  else
    local w = tostring(v)
    if w:find("\n") then return nil, "should be on one line" end
    return w
  end
end

-- ------------------------------------------------------------------ saved values
local warned = {}
-- Reads settings.txt: each "name = value" line is kept as written; anything else (not blank, not "#")
-- goes to the journal as unreadable, with its line number.
function settings.read()
  local f = io.open(file, "r")
  if not f then return end
  local n = 0
  for line in f:lines() do
    n = n + 1
    local k, v = line:match("^%s*([^#=%s][^=]-)%s*=%s*(.-)%s*$")
    if k then settings.saved[k] = v                  -- kept as written: its kind decides what it is (words stay words)
    elseif line:match("%S") and not line:match("^%s*#") then
      journal.add("error", "needle", "settings.txt: I can't read this line: " .. line, file .. ":" .. n)
    end
  end
  f:close()
end

-- Writes every saved value back, sorted by name, under a one-line explanation. Your "#" notes aren't kept.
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

-- ------------------------------------------------------------------ defining, reading, changing
-- define(name, default, about, kind [, owner, from_file]).
-- A setting written in an extension.txt is "declared": the extension's code saying it again doesn't change it.
-- HOW define() WORKS: if extension.txt already declared it and this is the code defining it again, keep
-- extension.txt's version (note a different default in the journal). Otherwise work out the kind (a bad kind
-- becomes "words", with an error), check the default against it (a bad default is noted but kept), store it.
-- Returns the setting's current value.
function settings.define(name, default, about, kind, owner, declared)
  local s = settings.list[name]
  if s and s.declared and not declared then
    if default ~= nil and s.default ~= nil and tostring(default) ~= tostring(s.default) then
      journal.add("info", s.owner or "needle", name .. ": extension.txt says the default is " .. tostring(s.default) ..
        ", the code says " .. tostring(default) .. " (using extension.txt)")
    end
    if (s.about or "") == "" then s.about = about or "" end
    return settings.get(name)
  end
  s = s or {}
  local k, why = settings.kind(kind, default)
  if not k then
    journal.add("error", owner or touch.owner or "needle", name .. ": " .. why .. " (using words)")
    k = settings.kind("words")
  end
  s.name, s.about, s.kind, s.owner, s.declared = name, about or "", k, owner or touch.owner or s.owner, declared or nil
  local d, bad = settings.check(s, default)
  if d == nil and default ~= nil then
    journal.add("error", s.owner or "needle", name .. ": its default, " .. tostring(default) .. ", " .. bad)
    d = default
  end
  s.default = d
  settings.list[name] = s
  return settings.get(name)
end

-- HOW get() WORKS: a saved value exists -> if the setting isn't defined (yet), return it parsed; if it passes
-- check, return it; if not, warn once per bad value and fall through. -> the default.
function settings.get(name)
  local v = settings.saved[name]
  local s = settings.list[name]
  if v ~= nil then
    if not s then return type(v) == "string" and parse(v) or v end
    local good, why = settings.check(s, v)
    if good ~= nil then return good end
    if not warned[name .. "=" .. tostring(v)] then
      warned[name .. "=" .. tostring(v)] = true
      journal.add("error", s.owner or "needle", "settings.txt: " .. name .. " = " .. tostring(v) .. " " .. why .. " (using " .. tostring(s.default) .. ")", file)
    end
  end
  return s and s.default
end

-- set(name, value) → true, or nil and why. nil as the value puts it back to its default.
-- HOW set() WORKS: check the name and that the value is one line -> nil means "back to default" -> else
-- check it against its kind (a not-yet-defined setting gets parsed) -> save in memory and in the file ->
-- tell everyone "setting.changed" with the value now in effect -> redraw.
function settings.set(name, value)
  if type(name) ~= "string" or not name:match("^[%w_][%w_%.%-]*$") then return nil, "a setting's name is letters, digits, . - and _" end
  if value ~= nil and tostring(value):find("[\r\n]") then return nil, name .. " should be on one line" end
  local s = settings.list[name]
  if value ~= nil then
    if type(value) == "string" and not s then value = parse(value) end
    local good, why = settings.check(s, value)
    if good == nil then return nil, name .. " " .. why end
    value = good
  end
  settings.saved[name] = value
  settings.write()
  local now = settings.get(name)
  touch.emit("setting.changed", name, now)
  nc.redraw()
  return true
end

-- is it changed from its default?
function settings.changed(name) return settings.saved[name] ~= nil end

-- every setting of one owner (an extension's name, or "needle"), sorted by name
function settings.of(owner)
  local out = {}
  for _, s in pairs(settings.list) do if s.owner == owner then out[#out + 1] = s end end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

return settings
