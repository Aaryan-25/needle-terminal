-- extensions.lua: finding extensions, loading them in the right order, turning them on and off, and
-- remembering everything about each one for the extension menu.
--
-- Where extensions live:
--   <needle>/extensions/NAME/          the ones that come with Needle
--   ~/.config/needle/extensions/NAME/  yours (one with the same name as a built-in one replaces it)
-- Each is a folder with an `extension.txt` (see docs/EXTENSIONS.md) and its code:
--   kind: lua       Needle runs `run` (default init.lua) inside itself, with the same power as its own code
--                   (or, with `power: limited`, in a fenced world: lua/sandbox.lua)
--   kind: program   Needle starts `run` (any command: "python3 main.py", "./main.sh", "mask run cage -- …")
--                   and talks to it through the bridge (lua/bridge.lua)
--
-- Each extension's record (needle.extensions.by_name[NAME]):
--   status   "on" · "off" · "failed" · "waiting" (something it needs isn't on) · "stopped" (a program that ended)
--            ("loading" only while its code runs the first time)
--   why      the reason, in words, when it isn't on
--   error, where, trace     the failure: the message, "file:line", the whole traceback
--   load_ms, problems (mistakes in extension.txt), runtime_errors (errors after it loaded), last_error
-- Turning one off removes every hook, command, key, overlay and program it made; nothing is left behind.

local touch = require "touch"
local journal = require "journal"
local settings = require "settings"
local commands = require "commands"

local ext = { list = {}, by_name = {} }
ext.places = {
  { dir = nc.data_dir .. "/extensions", origin = "comes with Needle" },
  { dir = nc.config_dir .. "/extensions", origin = "yours" },
}
local off_file = nc.config_dir .. "/extensions-off.txt"
local FIELDS = { name = true, about = true, kind = true, run = true, needs = true, version = true, author = true,
                 power = true, key = true, needle = true }
-- "needle" is Needle's own name for what it owns: an extension with that name would take the core away with it
local RESERVED = { needle = true }

-- "1.2" → 1.002 (to compare versions)
local function version_number(v)
  local a, b = tostring(v):match("^%s*(%d+)%.?(%d*)")
  return a and (tonumber(a) + (tonumber(b) or 0) / 1000) or nil
end

-- ------------------------------------------------------------------ extension.txt
-- read_about(folder) → about (a table). Mistakes don't stop it: they go into about.problems, with their line.
function ext.read_about(dir, folder_name)
  local a = { name = folder_name, needs = {}, problems = {}, kind = nil, power = "normal" }
  local f = io.open(dir .. "/extension.txt", "r")
  if not f then
    a.problems[#a.problems + 1] = { fatal = true, text = "there's no extension.txt in its folder" }
    return a
  end
  local n = 0
  for line in f:lines() do
    n = n + 1
    if line:match("%S") and not line:match("^%s*#") then
      local k, v = line:match("^%s*([%w_]+)%s*:%s*(.-)%s*$")
      if not k then
        a.problems[#a.problems + 1] = { where = "extension.txt:" .. n, text = "not a `field: value` line: " .. line }
      elseif k:match("^x_") then
        a[k] = v                                         -- x_anything: the extension's own fields, kept for it
      elseif not FIELDS[k] then
        a.problems[#a.problems + 1] = { where = "extension.txt:" .. n, text = "\"" .. k .. "\" isn't a field Needle knows (ignored; your own fields start with x_)" }
      elseif k == "needs" then
        for need in v:gmatch("[^,%s]+") do a.needs[#a.needs + 1] = need end
      else
        a[k] = v
      end
    end
  end
  f:close()
  if not a.kind then a.kind = a.run and not a.run:match("%.lua$") and "program" or "lua" end
  if a.kind == "lua" then
    a.run = a.run or "init.lua"
    if not nc.info(dir .. "/" .. a.run) then
      a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "its code, " .. a.run .. ", isn't in the folder" }
    end
  elseif a.kind == "program" then
    if not a.run then a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "kind is program, but there's no `run:` line saying what to start" } end
  else
    a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "kind must be lua or program, not \"" .. a.kind .. "\"" }
  end
  if RESERVED[a.name] then
    a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "\"" .. a.name .. "\" is Needle's own name: give it another" }
  end
  if a.needle then                                       -- needle: 1.2   (the oldest Needle it works with)
    local want, have = version_number(a.needle), version_number(needle.version)
    if not want then
      a.problems[#a.problems + 1] = { where = "extension.txt", text = "needle: should be a version like 1.0" }
    elseif want > have then
      a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "needs Needle " .. a.needle .. " or newer (this is " .. needle.version .. ")" }
    end
  end
  if a.power ~= "normal" and a.power ~= "full" and a.power ~= "limited" then
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "power must be limited, normal or full (using normal)" }
    a.power = "normal"
  end
  if a.power == "limited" and a.kind ~= "lua" then
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "power: limited is for Lua extensions (a program's own fence is a cage)" }
  end
  return a
end

-- ------------------------------------------------------------------ on / off, remembered between runs
local function read_off()
  local off = {}
  local f = io.open(off_file, "r")
  if f then for line in f:lines() do local n = line:match("^%s*(%S+)") if n and not n:match("^#") then off[n] = true end end f:close() end
  return off
end
local function write_off(off)
  nc.make_folder(nc.config_dir)
  local f = io.open(off_file, "w")
  if not f then return end
  f:write("# Extensions that are turned off, one name per line.\n")
  local names = {}
  for n in pairs(off) do names[#names + 1] = n end
  table.sort(names)
  for _, n in ipairs(names) do f:write(n, "\n") end
  f:close()
end

-- ------------------------------------------------------------------ finding them
function ext.find()
  ext.list, ext.by_name = {}, {}
  for _, place in ipairs(ext.places) do
    for _, e in ipairs(nc.list(place.dir) or {}) do
      if e.folder then
        local dir = place.dir .. "/" .. e.name
        local rec = ext.read_about(dir, e.name)
        rec.dir, rec.origin, rec.status, rec.runtime_errors = dir, place.origin, "off", 0
        rec.cleanups = {}
        local old = ext.by_name[rec.name]
        if old then                                       -- yours replaces the built-in one of the same name
          for i, r in ipairs(ext.list) do if r == old then table.remove(ext.list, i) end end
          rec.replaces = old.dir
          journal.add("info", rec.name, "yours replaces the one that comes with Needle (" .. old.dir .. ")")
        end
        ext.list[#ext.list + 1] = rec
        ext.by_name[rec.name] = rec
      end
    end
  end
  table.sort(ext.list, function(a, b) return a.name < b.name end)
end

-- look for extension folders that appeared since start (a new one you just made); returns their names
function ext.find_new()
  local found = {}
  for _, place in ipairs(ext.places) do
    for _, e in ipairs(nc.list(place.dir) or {}) do
      local dir = place.dir .. "/" .. e.name
      local known = false
      for _, r in ipairs(ext.list) do if r.dir == dir then known = true end end
      if e.folder and not known then
        local rec = ext.read_about(dir, e.name)
        if not ext.by_name[rec.name] then
          rec.dir, rec.origin, rec.status, rec.why, rec.runtime_errors, rec.cleanups = dir, place.origin, "off", "new: not loaded yet", 0, {}
          ext.list[#ext.list + 1] = rec
          ext.by_name[rec.name] = rec
          found[#found + 1] = rec.name
          journal.add("info", rec.name, "found a new extension in " .. dir)
        end
      end
    end
  end
  table.sort(ext.list, function(a, b) return a.name < b.name end)
  return found
end

-- every extension that needs this one
function ext.needed_by(name)
  local out = {}
  for _, r in ipairs(ext.list) do
    for _, n in ipairs(r.needs) do if n == name then out[#out + 1] = r end end
  end
  return out
end

-- ------------------------------------------------------------------ what an extension's code is given
-- The extension's code runs with everything (needle, nc, require …). It also gets its own little table as `...`:
local function make_api(rec)
  local api = { name = rec.name, dir = rec.dir, record = rec }
  function api.file(rel) return rec.dir .. "/" .. rel end
  function api.setting(key, default, about, choices) return settings.define(rec.name .. "." .. key, default, about, choices) end
  function api.get(key) return settings.get(rec.name .. "." .. key) end
  function api.set(key, value) return settings.set(rec.name .. "." .. key, value) end
  function api.cleanup(fn) rec.cleanups[#rec.cleanups + 1] = fn end   -- runs when it's turned off or reloaded
  function api.say(words, seconds) needle.say(words, seconds) end
  function api.log(words) journal.add("info", rec.name, words) end
  return api
end

-- ------------------------------------------------------------------ loading and unloading one
-- take away everything it made (its hooks, commands, keys, overlays, program)
function ext.clean(rec)
  if RESERVED[rec.name] then return end                  -- never: that would take away Needle's own things
  for i = #rec.cleanups, 1, -1 do touch.guard(rec.name, rec.cleanups[i]) end
  rec.cleanups = {}
  touch.unhook_owner(rec.name)
  touch.forget_owner(rec.name)                           -- touch points it made stop running its code
  commands.remove_owner(rec.name)                        -- (commands it replaced come back)
  needle.views.remove_owner(rec.name)
  needle.services.remove_owner(rec.name)                 -- its timers, watches, glass layer, animation
  needle.sandbox.forget(rec.name)
  if needle.bridge then
    needle.bridge.stop(rec)
    needle.bridge.remove_owner(rec.name)                 -- calls it gave programs
  end
  nc.redraw()
end

local function fail(rec, text, where, trace)
  rec.status, rec.why, rec.error, rec.where, rec.trace = "failed", text, text, where, trace
  ext.clean(rec)
end

local function load_one(rec)
  rec.status, rec.error, rec.where, rec.trace, rec.why = "loading", nil, nil, nil, nil
  for _, p in ipairs(rec.problems) do
    if p.fatal then
      journal.add("error", rec.name, p.text, p.where and (rec.dir .. "/" .. p.where))
      return fail(rec, p.text, p.where)
    end
  end
  for _, need in ipairs(rec.needs) do
    local dep = ext.by_name[need]
    if not dep then
      rec.status, rec.why = "waiting", "needs \"" .. need .. "\", which isn't installed"
      journal.add("off", rec.name, rec.why)
      return
    end
    if dep.status ~= "on" then
      rec.status, rec.why = "waiting", "needs \"" .. need .. "\", which is " .. dep.status
      journal.add("off", rec.name, rec.why)
      return
    end
  end
  local t0 = nc.time()
  if rec.kind == "lua" then
    local file = rec.dir .. "/" .. rec.run
    local env = rec.power == "limited" and needle.sandbox.world(rec) or nil   -- power: limited: its own little world
    local chunk, why
    if env then chunk, why = loadfile(file, "t", env) else chunk, why = loadfile(file, "t") end   -- (a nil env would mean none)
    if not chunk then                                    -- a mistake in the writing itself (a syntax error)
      local where, text = journal.split_error(why)
      journal.add("error", rec.name, text, where)
      return fail(rec, text, where)
    end
    rec.api = make_api(rec)
    local ok, err = touch.guard(rec.name, chunk, rec.api)
    if not ok then
      local first = tostring(err):match("^[^\n]*")
      local where, text = journal.split_error(first)
      return fail(rec, text, where, err)
    end
  else
    rec.api = make_api(rec)
    local ok, why = needle.bridge.start(rec)
    if not ok then
      journal.add("error", rec.name, why)
      return fail(rec, why)
    end
  end
  rec.status, rec.load_ms, rec.loaded_at = "on", math.floor((nc.time() - t0) * 1000 + 0.5), os.time()
  journal.add("load", rec.name, "loaded (" .. rec.kind .. ") in " .. rec.load_ms .. " ms")
  touch.emit("extension.loaded", rec)
end

-- load in an order where everything an extension needs comes before it
local function in_order()
  local done, out, visiting, stack = {}, {}, {}, {}
  local function visit(rec)
    if done[rec] then return end
    if visiting[rec] then                                -- a circle: every extension in it fails, saying so
      local circle, inside = {}, false
      for _, r in ipairs(stack) do
        if r == rec then inside = true end
        if inside then circle[#circle + 1] = r end
      end
      local names = {}
      for _, r in ipairs(circle) do names[#names + 1] = r.name end
      names[#names + 1] = rec.name
      for _, r in ipairs(circle) do
        r.problems[#r.problems + 1] = { fatal = true, where = "extension.txt", text = "its needs go round in a circle: " .. table.concat(names, " → ") }
      end
      return
    end
    visiting[rec] = true
    stack[#stack + 1] = rec
    for _, n in ipairs(rec.needs) do if ext.by_name[n] then visit(ext.by_name[n]) end end
    stack[#stack] = nil
    visiting[rec] = nil
    done[rec] = true
    out[#out + 1] = rec
  end
  for _, rec in ipairs(ext.list) do visit(rec) end
  return out
end

-- ------------------------------------------------------------------ for everyone
function ext.load_all()
  ext.find()
  local off = read_off()
  for _, rec in ipairs(in_order()) do
    if MODE == "safe" then
      rec.status, rec.why = "off", "safe mode (needle --safe): no extensions run"
    elseif off[rec.name] then
      rec.status, rec.why = "off", "turned off"
      journal.add("off", rec.name, "turned off")
    else
      load_one(rec)
    end
  end
end

-- load again whatever was waiting for this one
local function wake_waiting(name)
  for _, r in ipairs(ext.needed_by(name)) do
    if r.status == "waiting" then load_one(r); if r.status == "on" then wake_waiting(r.name) end end
  end
end
-- and put to sleep whatever needs this one
local function stop_needing(name)
  for _, r in ipairs(ext.needed_by(name)) do
    if r.status == "on" then
      ext.clean(r)
      r.status, r.why = "waiting", "needs \"" .. name .. "\", which is off"
      journal.add("off", r.name, r.why)
      stop_needing(r.name)
    end
  end
end

function ext.turn_off(name)
  local rec = ext.by_name[name]
  if not rec then return false end
  local off = read_off(); off[name] = true; write_off(off)
  ext.clean(rec)
  rec.status, rec.why = "off", "turned off"
  journal.add("off", name, "turned off")
  stop_needing(name)
  return true
end

function ext.turn_on(name)
  local rec = ext.by_name[name]
  if not rec then return false end
  local off = read_off(); off[name] = nil; write_off(off)
  load_one(rec)
  if rec.status == "on" then wake_waiting(name) end
  return rec.status == "on"
end

-- read its extension.txt and code again, and load it again (and whatever needs it)
function ext.reload(name)
  local rec = ext.by_name[name]
  if not rec then return false end
  ext.clean(rec)
  local fresh = ext.read_about(rec.dir, rec.dir:match("[^/]+$"))
  for k, v in pairs(fresh) do rec[k] = v end
  rec.runtime_errors, rec.last_error = 0, nil
  journal.add("info", name, "reloading")
  stop_needing(name)
  load_one(rec)
  if rec.status == "on" then wake_waiting(name) end
  return rec.status == "on"
end

-- an extension's code failed after it loaded (in a hook, a command, drawing …)
touch.on_error = function(owner, text, where)
  local rec = ext.by_name[owner]
  if rec and rec.status == "on" then rec.runtime_errors = rec.runtime_errors + 1; rec.last_error = { text = text, where = where, time = os.time() } end
end

touch.signal("extension.loaded", "An extension finished loading.", { args = "its record" })

-- ------------------------------------------------------------------ the report (needle --check)
function ext.report()
  local lines, failed = {}, 0
  for _, r in ipairs(ext.list) do
    lines[#lines + 1] = string.format("%-9s %-18s %-8s %s", r.status:upper(), r.name, r.kind, r.origin)
    if r.why and r.status ~= "on" then lines[#lines + 1] = "          why: " .. r.why .. (r.where and ("  (" .. r.where .. ")") or "") end
    for _, p in ipairs(r.problems) do
      if not p.fatal then lines[#lines + 1] = "          note: " .. p.text .. (p.where and ("  (" .. p.where .. ")") or "") end
    end
    if r.status == "failed" then failed = failed + 1 end
  end
  return lines, failed
end

return ext
