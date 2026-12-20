-- explain.lua: when an extension gets something wrong, say what's right.
--   explain.closest(word, list) → the nearest of `list` to `word` (a likely typo), or nil
--   explain.check(fname, signature, args…) → raises "needle.key(keys, command): …" when an argument is the wrong kind
--   at start, and whenever an extension loads: hooks on points nobody defines, and keys for commands nobody has,
--   go in the journal with "did you mean …?"
-- HOW THIS FILE FITS: commands.lua calls explain.check for friendly errors; extensions.lua uses did_you_mean for
-- unknown fields; and explain.look() runs at start and after each extension loads to spot typos in hooks and keys.
local touch = require "touch"
local journal = require "journal"

local explain = {}

-- how many single-letter edits turn a into b (Levenshtein), stopping early past `most`
-- HOW distance() WORKS: the classic "edit distance": the fewest letters to add, remove or swap to turn a into b,
-- computed row by row. It gives up early (returns most + 1) once every value in a row is already too big.
local function distance(a, b, most)
  if math.abs(#a - #b) > most then return most + 1 end
  local prev = {}
  for j = 0, #b do prev[j] = j end
  for i = 1, #a do
    local cur, best = { [0] = i }, i
    for j = 1, #b do
      cur[j] = math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a:byte(i) == b:byte(j) and 0 or 1))
      if cur[j] < best then best = cur[j] end
    end
    if best > most then return most + 1 end
    prev = cur
  end
  return prev[#b]
end

-- closest(): the word in `list` with the smallest distance, allowed up to a third of the word's length (at least
-- 2). If none is that close, a word CONTAINING it (3+ letters) is suggested instead.
function explain.closest(word, list)
  word = tostring(word or "")
  local best, best_d = nil, math.max(2, math.floor(#word / 3))
  for _, w in ipairs(list) do
    if w ~= word then
      local d = distance(word:lower(), w:lower(), best_d)
      if d < best_d or (d == best_d and not best) then best, best_d = w, d end
      if w:lower():find(word:lower(), 1, true) and #word >= 3 and not best then best = w end
    end
  end
  return best
end
function explain.did_you_mean(word, list)
  local c = explain.closest(word, list)
  return c and (" (did you mean " .. c .. "?)") or ""
end

-- explain.check("needle.key", "keys, command", { "string", "keys" }, { "string", "command" }, keys, command)
-- each spec is { lua type, what it is }; types may be "string|nil" and the like
-- check(): for each argument, its Lua type must be one of the allowed ones ("string|nil" = text or nothing);
-- otherwise raise a plain error naming which argument (first, second ...) and what it should be.
-- Level 3 = the error points at the extension's line, not at Needle's.
function explain.check(fname, signature, specs, ...)
  local args = table.pack(...)
  for i, spec in ipairs(specs) do
    local t = type(args[i])
    local ok = false
    for want in spec[1]:gmatch("[^|]+") do if t == want then ok = true end end
    if not ok then
      error(fname .. "(" .. signature .. "): the " .. ({ "first", "second", "third", "fourth", "fifth" })[i] ..
            " (" .. spec[2] .. ") should be " .. spec[1]:gsub("|", " or ") .. ", not " .. (t == "nil" and "nothing" or t), 3)
    end
  end
end

-- ------------------------------------------------------------------ looking around: points and keys nobody has
local said = {}
-- HOW look() WORKS: list every defined point. For each point nobody defined but somebody hooked: tell the
-- journal once per extension, with the nearest real name. Then for every key bound to a command that doesn't
-- exist: tell the journal once, with the nearest command name. `said` makes sure nothing is said twice.
function explain.look()
  local defined = {}
  for name, p in pairs(touch.points) do if p.kind ~= "not defined yet" then defined[#defined + 1] = name end end
  for name, p in pairs(touch.points) do
    if p.kind == "not defined yet" then
      local who = {}
      for _, how in ipairs { "before", "after", "replace", "on" } do
        for _, h in ipairs(p[how]) do who[h.owner] = true end
      end
      for owner in pairs(who) do
        local key = owner .. ">" .. name
        if not said[key] then
          said[key] = true
          journal.add("error", owner, "hooks \"" .. name .. "\", but no one defines that touch point" ..
            explain.did_you_mean(name, defined) .. " (it waits, in case an extension that defines it loads later)")
        end
      end
    end
  end
  local commands = needle.commands
  local names = commands.names()
  for keys, list in pairs(commands.keys) do
    for _, b in ipairs(list) do
      if not commands.list[b.command] then
        local key = b.owner .. ">" .. keys .. ">" .. b.command
        if not said[key] then
          said[key] = true
          journal.add("error", b.owner, keys .. " is for \"" .. b.command .. "\", but no command has that name" ..
            explain.did_you_mean(b.command, names))
        end
      end
    end
  end
end
touch.on("start", explain.look)
touch.on("extension.loaded", function() if needle.started then explain.look() end end)

return explain
