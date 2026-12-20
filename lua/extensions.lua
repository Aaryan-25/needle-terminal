-- extensions.lua: finding extensions, loading them in the right order, turning them on and off, and
-- remembering everything about each one for the extension menu.
--
-- Where extensions live:
--   <needle>/extensions/NAME/          the ones that come with Needle
--   ~/.config/needle/extensions/NAME/  yours (one with the same name as a built-in one replaces it)
-- Each is a folder with an `extension.txt` (see docs/EXTENSIONS.md) and its code:
--   kind: lua       Needle runs `run` (default init.lua) inside itself, with the same power as its own code
--                   (or, with `power: limited`, in a fenced world: lua/sandbox.lua)
--   any other kind  is given by an extension: needle.extensions.give_kind(name, {start =, stop =, about =}).
--                   The bridge extension gives "program": Needle starts `run` (any command) and talks to it.
--                   An extension whose kind nobody gives (yet) waits, and starts when its giver loads.
--
-- Each extension's record (needle.extensions.by_name[NAME]):
--   status   "on" · "off" · "failed" · "waiting" (something it needs isn't on) · "stopped" (a program that ended)
--            ("loading" only while its code runs the first time)
--   why      the reason, in words, when it isn't on
--   error, where, trace     the failure: the message, "file:line", the whole traceback
--   load_ms, problems (mistakes in extension.txt), runtime_errors (errors after it loaded), last_error
-- Turning one off removes every hook, command, key, overlay and program it made; nothing is left behind.

-- HOW THIS FILE FITS: start.lua requires it last and calls ext.load_all() once. The extension manager (Ctrl+E,
-- extensions/manager) calls turn_on / turn_off / reload. The bridge extension calls give_kind("program", ...).
-- Everything an extension makes is tagged with its name (its "owner"), which is how ext.clean can remove it all.
local touch = require "touch"
local journal = require "journal"
local settings = require "settings"
local commands = require "commands"

-- ext.list = every extension found (sorted by name); ext.by_name = the same, looked up by name;
-- ext.kinds = who starts which non-Lua kind. places: built-in first, then yours, so yours can replace one.
-- off_file: the names you turned off (kept between runs). FIELDS: the field names extension.txt may use.
local ext = { list = {}, by_name = {}, kinds = {} }
ext.places = {
  { dir = nc.data_dir .. "/extensions", origin = "comes with Needle" },
  { dir = nc.config_dir .. "/extensions", origin = "yours" },
}
local off_file = nc.config_dir .. "/extensions-off.txt"
local FIELDS = { name = true, about = true, kind = true, run = true, needs = true, version = true, author = true,
                 power = true, key = true, needle = true, setting = true, network = true, reads = true, wall = true }
-- "needle" is Needle's own name for what it owns: an extension with that name would take the core away with it
local RESERVED = { needle = true }

-- "1.2" → 1.002 (to compare versions)
-- "1.2" -> 1.002: the part after the dot is divided by 1000, so 1.10 (1.010) is newer than 1.9 (1.009).
local function version_number(v)
  local a, b = tostring(v):match("^%s*(%d+)%.?(%d*)")
  return a and (tonumber(a) + (tonumber(b) or 0) / 1000) or nil
end

-- ------------------------------------------------------------------ extension.txt
-- read_about(folder) → about (a table). Mistakes don't stop it: they go into about.problems, with their line.
-- HOW read_about() WORKS: reads extension.txt line by line. Blank lines and "# ..." lines are skipped.
-- Each line must be "field: value". Then, per field:
-- - x_something: kept as is (the extension's own data).
-- - unknown field: noted as a problem (with a "did you mean" hint), ignored.
-- - setting: split "name = default | kind | about" on "|" (2 or 3 parts); the default is checked against the kind.
-- - needs: split on commas/spaces into a list.
-- - anything else: stored.
-- After reading, it fills in and checks (each failure becomes a problem; "fatal" ones stop it loading):
-- the kind (a run that isn't .lua means "program"), that the code file exists, the name's letters, not "needle",
-- the oldest Needle version it needs, network / reads / wall / power values.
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
        a.problems[#a.problems + 1] = { where = "extension.txt:" .. n, text = "\"" .. k .. "\" isn't a field Needle knows" .. (function()
          local list = {}
          for f in pairs(FIELDS) do list[#list + 1] = f end
          table.sort(list)
          return needle.explain and needle.explain.did_you_mean(k, list) or ""
        end)() .. " (ignored; your own fields start with x_)" }
      elseif k == "setting" then
        -- setting: timeout = 20 | whole number 1 to 120 | Seconds to wait for a site.   (the kind may be left out)
        local name, rest = v:match("^([%w_%-]+)%s*=%s*(.*)$")
        local parts = {}
        for part in ((rest or "") .. "|"):gmatch("(.-)|") do parts[#parts + 1] = part:gsub("^%s+", ""):gsub("%s+$", "") end
        if not name or #parts < 2 or #parts > 3 then
          a.problems[#a.problems + 1] = { where = "extension.txt:" .. n, text = "a setting is written `setting: name = default | kind | what it does` (the kind may be left out)" }
        else
          local default, kind, about = parts[1], #parts == 3 and parts[2] or nil, parts[#parts]
          local ok, why = settings.kind(kind, settings.parse(default))
          if not ok then a.problems[#a.problems + 1] = { where = "extension.txt:" .. n, text = "setting " .. name .. ": " .. why } end
          a.settings = a.settings or {}
          a.settings[#a.settings + 1] = { name = name, default = settings.parse(default), kind = ok and kind or nil, about = about, line = n }
        end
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
  elseif not a.kind:match("^[%w_%-]+$") then
    a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "kind should be one word (lua, program …), not \"" .. a.kind .. "\"" }
  elseif not a.run then
    a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "kind is " .. a.kind .. ", but there's no `run:` line saying what to start" }
  end
  if type(a.name) ~= "string" or not a.name:match("^[%w_][%w_%-]*$") then   -- a name is also a folder: no / or ..
    a.problems[#a.problems + 1] = { fatal = true, where = "extension.txt", text = "a name is letters, digits, - and _ (not \"" .. tostring(a.name) .. "\")" }
    a.name = (tostring(folder_name or "bad")):gsub("[^%w_%-]", "_")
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
  -- what a program may reach when it runs inside a wall (see the bridge): network: yes · reads: own | home | everything
  a.network = a.network == "yes" and "yes" or (a.network == nil or a.network == "no") and "no" or (function()
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "network is yes or no (using no)" }; return "no" end)()
  if a.reads ~= nil and a.reads ~= "own" and a.reads ~= "home" and a.reads ~= "everything" then
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "reads is own, home or everything (using own)" }
    a.reads = nil
  end
  a.reads = a.reads or "own"
  -- wall: yes on a Lua extension: it runs in its own walled process (needle --host, through the bridge),
  -- with a `needle` shaped like the real one (sdk/lua/host.lua says what it has). Code you don't trust can be Lua too.
  -- wall: yes on a Lua extension turns it into a "program": `needle --host FILE` (see main.c) in a wall.
  if a.wall == "yes" and (a.kind or "lua") == "lua" then
    a.walled_lua = true
    a.kind = "program"
    a.run = "'" .. ext.needle_binary() .. "' --host '" .. (a.run or "init.lua") .. "'"
  elseif a.wall ~= nil and a.wall ~= "yes" and a.wall ~= "no" then
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "wall is yes or no" }
  end
  -- wall: no on a program with power: full: it runs as you, unwalled (a terminal, say). You allow it the first time.
  a.no_wall = a.wall == "no" and a.kind == "program" and a.power == "full" or nil
  if a.wall == "no" and not a.no_wall then
    a.problems[#a.problems + 1] = { where = "extension.txt", text = "wall: no is for a program with power: full (it runs as you, with no wall)" }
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
-- read_off(): the set of names in extensions-off.txt (first word of each line, "#" lines skipped).
-- write_off(): writes that set back, sorted, one name per line.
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

-- the program that is Needle (for needle --host): the one running now, wherever it was installed
-- /proc/self/exe is Linux's name for "the program running right now", so --host uses the same needle.
function ext.needle_binary() return nc.real_path("/proc/self/exe") or (nc.data_dir .. "/needle") end

-- ------------------------------------------------------------------ what you allowed
-- One of yours that asks for more than an ordinary extension (power: full, network: yes, reads: home or
-- everything) doesn't start until you allow it: turning it on in the manager (Space) is allowing it. What you
-- allowed is kept in allowed.txt; if its extension.txt later asks for more (it changed it itself, say), it
-- stops and waits for you again.
local allowed_file = nc.config_dir .. "/allowed.txt"
-- asks(): the list (as text) of extra powers this extension wants. Built-in ones only "ask" for wall: no.
function ext.asks(rec)
  local out = {}
  if rec.no_wall then out[#out + 1] = "wall: no" end   -- (no wall at all: asked even of the ones that come with Needle)
  if rec.origin ~= "yours" then return table.concat(out, ", ") end   -- (the rest: they come with Needle, you have them)
  if rec.power == "full" then out[#out + 1] = "power: full" end
  if rec.network == "yes" then out[#out + 1] = "network: yes" end
  if rec.reads == "home" or rec.reads == "everything" then out[#out + 1] = "reads: " .. rec.reads end
  return table.concat(out, ", ")
end
-- read_allowed(): allowed.txt lines are "name<TAB>what was allowed". ext.allow(): adds/updates this one, rewrites the file.
local function read_allowed()
  local a = {}
  local f = io.open(allowed_file, "r")
  if f then for line in f:lines() do local n, what = line:match("^([^\t]+)\t(.*)$"); if n then a[n] = what end end f:close() end
  return a
end
function ext.allow(rec)
  local a = read_allowed()
  a[rec.name] = ext.asks(rec)
  nc.make_folder(nc.config_dir)
  local f = io.open(allowed_file, "w")
  if not f then return end
  f:write("# Extensions you allowed to have more (power, network, reads), and what they asked for then.\n")
  for n, what in pairs(a) do if what ~= "" then f:write(n, "\t", what, "\n") end end
  f:close()
end
-- allowed(): asks for nothing extra -> yes. Never allowed -> no. Otherwise every power it asks for NOW must be
-- in what was allowed BEFORE (each looked up as ", power," inside ", had,"), else -> no (it asks again).
local function allowed(rec)
  local asks = ext.asks(rec)
  if asks == "" then return true end
  local had = read_allowed()[rec.name]
  if had == nil then return false, asks end
  for want in asks:gmatch("[^,]+") do                    -- everything it asks for now, you allowed before
    want = want:gsub("^%s+", "")
    if not (", " .. had .. ","):find(", " .. want .. ",", 1, true) then return false, asks end
  end
  return true
end

-- the settings written in its extension.txt: known (and changeable) even while it's off
-- Its settings are made known even before (or without) loading it, named "extension.setting".
function ext.declare_settings(rec)
  for _, d in ipairs(rec.settings or {}) do
    settings.define(rec.name .. "." .. d.name, d.default, d.about, d.kind, rec.name, true)
  end
end

-- ------------------------------------------------------------------ finding them
-- HOW find() WORKS: start empty; for each place (built-in, then yours), every folder is an extension: read its
-- extension.txt, give it a fresh record (status "off"). If the name is already known (a built-in one), the
-- new one (yours) replaces it in the list. Finally sort the list by name.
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
        ext.declare_settings(rec)
      end
    end
  end
  table.sort(ext.list, function(a, b) return a.name < b.name end)
end

-- look for extension folders that appeared since start (a new one you just made); returns their names
-- Like find(), but only adds folders that aren't known yet (by folder or by name); returns the new names.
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
          ext.declare_settings(rec)
          journal.add("info", rec.name, "found a new extension in " .. dir)
        end
      end
    end
  end
  table.sort(ext.list, function(a, b) return a.name < b.name end)
  return found
end

-- every extension that needs this one
-- Every extension whose `needs` names this one.
function ext.needed_by(name)
  local out = {}
  for _, r in ipairs(ext.list) do
    for _, n in ipairs(r.needs) do if n == name then out[#out + 1] = r end end
  end
  return out
end

-- ------------------------------------------------------------------ what an extension's code is given
-- The extension's code runs with everything (needle, nc, require …). It also gets its own little table as `...`:
-- The table an extension's code receives as `...`: its name and folder, its own settings (names prefixed
-- with the extension's name), cleanup(fn) to run when it's turned off, say() and log().
local function make_api(rec)
  local api = { name = rec.name, dir = rec.dir, record = rec }
  function api.file(rel) return rec.dir .. "/" .. rel end
  function api.setting(key, default, about, kind) return settings.define(rec.name .. "." .. key, default, about, kind, rec.name) end
  function api.get(key) return settings.get(rec.name .. "." .. key) end
  function api.set(key, value) return settings.set(rec.name .. "." .. key, value) end
  function api.cleanup(fn) rec.cleanups[#rec.cleanups + 1] = fn end   -- runs when it's turned off or reloaded
  function api.say(words, seconds) needle.say(words, seconds) end
  function api.log(words) journal.add("info", rec.name, words) end
  return api
end

-- ------------------------------------------------------------------ loading and unloading one
-- take away everything it made (its hooks, commands, keys, overlays, program)
-- HOW clean() WORKS, in this order: run its cleanup functions (newest first) -> remove its hooks and touch
-- points -> its commands and keys (anything it replaced comes back) -> its views -> its timers/watches/glass ->
-- its sandbox -> ask its kind's giver to stop it (e.g. the bridge stops its program) -> tell everyone
-- "extension.off" -> if it gave a kind, that kind disappears and every extension of that kind goes to "waiting".
-- Never runs for "needle" itself.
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
  local kind = ext.kinds[rec.kind]                       -- its program (or whatever its kind runs) stops
  if kind and kind.stop then touch.guard(kind.owner, kind.stop, rec) end
  touch.emit("extension.off", rec)                       -- (givers of kinds take back what it had from them)
  for name, k in pairs(ext.kinds) do                     -- the kinds it gave go, and so do the extensions of them
    if k.owner == rec.name then
      ext.kinds[name] = nil
      for _, r in ipairs(ext.list) do
        if r.kind == name and r.status == "on" then
          ext.clean(r)
          r.status, r.why = "waiting", "its kind, " .. name .. ", was given by " .. rec.name .. ", which is off"
          journal.add("off", r.name, r.why)
        end
      end
    end
  end
  nc.redraw()
end

-- fail(): mark it failed with the reason and where, and take away anything it made before failing.
local function fail(rec, text, where, trace)
  rec.status, rec.why, rec.error, rec.where, rec.trace = "failed", text, text, where, trace
  ext.clean(rec)
end

local load_one
-- HOW load_one() WORKS, in this order (the first "no" stops it):
-- 1. not allowed yet -> "off", with what it asks for.
-- 2. a fatal problem in extension.txt -> "failed".
-- 3. something it needs isn't installed or isn't on -> "waiting".
-- 4. Lua kind: load the file (in a sandbox world if power: limited); a writing mistake -> "failed";
--    run it with its api, guarded; an error while running -> "failed" with the traceback.
--    Other kind: no giver for that kind yet -> "waiting"; else the giver's start(rec) must say true.
-- 5. "on": note how long it took, tell everyone "extension.loaded", and if it gives a kind, start
--    whatever was waiting for that kind.
function load_one(rec)
  rec.status, rec.error, rec.where, rec.trace, rec.why = "loading", nil, nil, nil, nil
  local ok_to, asks = allowed(rec)
  if not ok_to then
    rec.status = "off"
    rec.why = "asks for " .. asks .. ": turn it on in the manager (Ctrl+Shift+X, Space) to allow that"
    journal.add("off", rec.name, rec.why)
    return
  end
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
    local kind = ext.kinds[rec.kind]
    if not kind then
      rec.status = "waiting"
      rec.why = "no extension gives the kind \"" .. rec.kind .. "\" (\"program\" comes from the bridge extension)"
      journal.add("off", rec.name, rec.why)
      return
    end
    rec.api = make_api(rec)
    local ok, started, why = touch.guard(kind.owner, kind.start, rec)
    if not ok or not started then
      why = ok and (why or "its kind's giver couldn't start it") or tostring(started)
      journal.add("error", rec.name, why)
      return fail(rec, why)
    end
  end
  rec.status, rec.load_ms, rec.loaded_at = "on", math.floor((nc.time() - t0) * 1000 + 0.5), os.time()
  journal.add("load", rec.name, "loaded (" .. rec.kind .. ") in " .. rec.load_ms .. " ms")
  touch.emit("extension.loaded", rec)
  for name, k in pairs(ext.kinds) do                     -- it gave a kind: what was waiting for it starts now
    if k.owner == rec.name then
      for _, r in ipairs(ext.list) do if r.kind == name and r.status == "waiting" then ext.load_one(r) end end
    end
  end
end

-- give_kind(name, {start = fn(rec) → true | false, why;  stop = fn(rec);  about = "…"}): extensions of that kind
-- are started by start (and stopped by stop). Only one giver per kind.
-- Registers who starts extensions of a kind. Refuses "lua" and a kind already given by someone else.
-- touch.owner = the extension whose code is running right now (so the giver is known without asking).
function ext.give_kind(name, how)
  assert(type(name) == "string" and name ~= "lua", "give_kind: a kind needs a name (and lua is Needle's own)")
  assert(type(how) == "table" and type(how.start) == "function", "give_kind: needs {start = function(rec) … end}")
  local giver = ext.kinds[name]
  if giver and giver.owner ~= touch.owner then error("the kind " .. name .. " is already given by " .. giver.owner, 2) end
  ext.kinds[name] = { name = name, start = how.start, stop = how.stop, about = how.about or "", owner = touch.owner }
end

-- load in an order where everything an extension needs comes before it
-- HOW in_order() WORKS: a depth-first walk. Before adding an extension, first visit what it needs, so needs come
-- first. `visiting` marks the ones on the current path: meeting one again means a circle (a needs b needs a),
-- and every extension in the circle gets a fatal problem naming the circle.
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
-- Find all, then load in needs-first order: with --safe nothing loads; ones you turned off stay off.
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
-- wake_waiting(): after `name` came on, try again whatever needed it (and, if those come on, what needs them).
-- stop_needing(): after `name` went off, put whatever needs it (and what needs those) to "waiting".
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

-- Remember it as off (for next start), take away everything it made, and put its dependants to sleep.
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

-- turn_on(name [, allow]): allow = you said so (the manager), so what it asks for is allowed too
-- If allow: remember that you allowed its extra powers. Remove it from the off list, load it, and if it came on,
-- wake whatever was waiting for it. Returns true if it is on.
function ext.turn_on(name, allow)
  local rec = ext.by_name[name]
  if not rec then return false end
  if allow then ext.allow(rec) end
  local off = read_off(); off[name] = nil; write_off(off)
  load_one(rec)
  if rec.status == "on" then wake_waiting(name) end
  return rec.status == "on"
end

-- read its extension.txt and code again, and load it again (and whatever needs it)
-- HOW reload() WORKS: clean it away -> read extension.txt again and copy the new values onto the same record
-- (so the menu keeps pointing at it) -> settings again -> reset error counts -> its dependants wait ->
-- load it -> if on, wake its dependants.
function ext.reload(name)
  local rec = ext.by_name[name]
  if not rec then return false end
  ext.clean(rec)
  local fresh = ext.read_about(rec.dir, rec.dir:match("[^/]+$"))
  for k, v in pairs(fresh) do rec[k] = v end
  rec.settings = fresh.settings
  ext.declare_settings(rec)
  rec.runtime_errors, rec.last_error = 0, nil
  journal.add("info", name, "reloading")
  stop_needing(name)
  load_one(rec)
  if rec.status == "on" then wake_waiting(name) end
  return rec.status == "on"
end

-- an extension's code failed after it loaded (in a hook, a command, drawing …)
-- Errors after loading don't turn an extension off; they are counted and the last one kept for the manager.
touch.on_error = function(owner, text, where)
  local rec = ext.by_name[owner]
  if rec and rec.status == "on" then rec.runtime_errors = rec.runtime_errors + 1; rec.last_error = { text = text, where = where, time = os.time() } end
end

ext.load_one = function(rec) return load_one(rec) end
touch.signal("extension.loaded", "An extension finished loading.", { args = "its record" })
touch.signal("extension.off", "An extension was turned off, failed or is reloading: everything it made is being taken away.", { args = "its record" })

-- ------------------------------------------------------------------ the report (needle --check)
-- For needle --check: one line per extension (status, name, kind, where from), plus why and any notes.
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
