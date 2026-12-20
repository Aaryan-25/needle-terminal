-- sandbox.lua: `power: limited` for Lua extensions.
--
-- A limited Lua extension runs in its own little world instead of next to Needle's code:
--   files      it reads, writes, lists, watches and opens only in its own folder and its data folder
--              (~/.config/needle/data/NAME); it can still read the pages YOU open (that's what editing
--              extensions are for), and load fonts
--   programs   it can't start any (no nc.run, no io.popen, no os.execute): so no network either
--   Needle     it uses needle.* like any extension (hooks, commands, keys, views, docks, timers, the glass …),
--              but can't reach the parts that run other extensions: needle.extensions, needle.bridge,
--              needle.touch, needle.settings (its own settings: ext.setting / ext.get / ext.set), the journal's
--              list, the menu, the sandbox, other extensions' commands. needle, nc, needle.Doc, needle.DocView,
--              needle.View and needle.look can't be changed by it; it opens files only inside its folders.
--   Lua        no debug, no package/require (use loadfile on its own files), no bytecode, no getmetatable on
--              strings or on Needle's tables
-- This is a fence, not a wall: it keeps a limited extension from doing most harm by mistake or by a simple
-- trick, but objects it's handed (the page, a document, needle.View) are Needle's real ones and can be changed.
-- Code you don't trust at all belongs in a program extension inside a cage.

-- HOW THIS FILE FITS: extensions.lua calls sandbox.world(rec) when loading a "power: limited" Lua extension, and
-- runs its code with that world as its globals (instead of Needle's real ones). doc.lua, views.lua and
-- commands.lua check sandbox.limited[owner] to refuse certain changes. clean() calls sandbox.forget().
-- sandbox.limited: name -> the two folders that extension may use (its own folder and its data folder).
local touch = require "touch"
local journal = require "journal"
local settings = require "settings"

local sandbox = { limited = {} }                         -- limited[name] = the folders it may use

-- the folder a path really is in (links and .. resolved), even for a file that doesn't exist yet
-- real(): the true full path (links and ".." resolved). For a file that doesn't exist yet, resolve its folder
-- and add the name back. nil if even the folder doesn't exist.
local function real(path)
  local r = nc.real_path(path)
  if r then return r end
  local dir, base = path:match("^(.*)/([^/]*)$")
  if not dir then dir, base = ".", path end
  local rd = nc.real_path(dir ~= "" and dir or "/")
  return rd and (rd .. "/" .. base) or nil
end

-- HOW inside() WORKS: not a limited extension -> always yes. Otherwise resolve the path, then it must be one of
-- its folders or start with "folder/" (the "/" stops "/data/abc" from matching a folder called "/data/ab").
function sandbox.inside(name, path)
  local dirs = sandbox.limited[name]
  if not dirs then return true end                      -- not limited
  if type(path) ~= "string" then return false end
  local r = real(path)
  if not r then return false end
  for _, d in ipairs(dirs) do
    local rd = nc.real_path(d) or d
    if r == rd or r:sub(1, #rd + 1) == rd .. "/" then return true end
  end
  return false
end

-- a limited extension saving a document somewhere outside its folders: refused (whoever's hook does the saving)
-- These hooks check the CALLER (touch.caller: who asked for the save/open), not the hook's owner, so a limited
-- extension can't get around them by asking someone else's code to do it.
touch.before("doc.save", function(doc, path)
  local who = touch.caller
  if who and sandbox.limited[who] and not sandbox.inside(who, path or doc.path) then
    return needle.STOP, nil, who .. " has power: limited, so it can only save inside its own folder"
  end
end)

-- a limited extension may watch and stop Needle's core points, not replace them (a save that silently does
-- nothing, every key swallowed …)
-- A limited extension may add before/after/on hooks anywhere, but may not REPLACE Needle's core points.
table.insert(touch.may_hook, function(owner, point, how)
  if sandbox.limited[owner] and how == "replace" and touch.CORE[point] then
    return owner .. " has power: limited, so it can't replace " .. point .. " (before and after hooks are fine)"
  end
end)

-- a limited extension opening a file outside its folders (through doc.open or open, however it asks): refused
for _, point in ipairs { "doc.open", "open" } do
  touch.before(point, function(path)
    local who = touch.caller
    if who and sandbox.limited[who] and not sandbox.inside(who, path) then
      return needle.STOP, nil, who .. " has power: limited, so it can only open files inside its own folder"
    end
  end)
end

-- a table that can be read but not changed (needle, nc and friends, as a limited extension sees them)
-- HOW read_only() WORKS: gives back an empty "proxy" table that pretends to be `t`. Reading a key: `extra` (safe
-- replacements) first, then refuse anything in `deny`, else the real value. Writing any key: an error.
-- __metatable = false hides the proxy's metatable, so it can't be taken off.
local function read_only(t, deny, extra, label)
  local seen = setmetatable({}, { __mode = "k" })
  local proxy = setmetatable({}, {
    __index = function(_, k)
      if extra and extra[k] ~= nil then return extra[k] end
      if deny and deny[k] then error(label .. "." .. tostring(k) .. " isn't for extensions with power: limited", 2) end
      return t[k]
    end,
    __newindex = function(_, k) error(label .. " can't be changed by an extension with power: limited (" .. tostring(k) .. ")", 2) end,
    __metatable = false,                                 -- getmetatable gives nothing, setmetatable fails
  })
  seen[proxy] = true
  return proxy
end

-- copy(): a shallow copy of a table, minus some keys (so changing env.math can't change Needle's math).
local function copy(t, leave_out)
  local c = {}
  for k, v in pairs(t) do if not (leave_out and leave_out[k]) then c[k] = v end end
  return c
end

-- the world a limited extension's code runs in
-- HOW world() WORKS: builds the table that will be the extension's globals:
-- 1. note its folders (its own and ~/.config/needle/data/NAME, which is made).
-- 2. copy only harmless basic functions (no debug, no require, no os.execute, no io.popen).
-- 3. setmetatable/getmetatable/rawset only on tables whose metatable IT made (Needle's classes are off limits).
-- 4. copies of math/table/utf8/coroutine/string (string without dump); load only text, into this world.
-- 5. file functions (io.open, io.lines, os.remove, os.rename, loadfile, dofile) only inside its folders.
-- 6. nc: read-only; no running programs, no sleep, no frames, no glass, no raw watches; file functions fenced.
-- 7. needle: read-only; the parts that control other extensions are denied; set only its own settings;
--    key only keys no one else uses; run only its own or Needle's commands; open/watch only inside its folders.
function sandbox.world(rec)
  local name = rec.name
  local data = nc.config_dir .. "/data/" .. name
  nc.make_folder(data)
  sandbox.limited[name] = { rec.dir, data }
  local function allowed(path) return sandbox.inside(name, path) end
  local function refuse(what) return nil, what .. ": " .. name .. " has power: limited (only its own folder: " .. rec.dir .. " and " .. data .. ")" end

  local env = {}
  for _, k in ipairs { "assert", "error", "ipairs", "next", "pairs", "pcall", "xpcall", "select", "tonumber", "tostring",
                       "type", "print", "rawequal", "rawlen", "rawget", "rawset", "setmetatable", "_VERSION" } do
    env[k] = _G[k]
  end
  -- metatables: only the ones it set itself (Needle's are its classes: Doc, DocView … reaching them changes Needle)
  local its_own = setmetatable({}, { __mode = "k" })
  env.setmetatable = function(t, mt)
    local old = getmetatable(t)
    if old ~= nil and not its_own[old] then error("setmetatable: that table is Needle's", 2) end
    if mt then its_own[mt] = true end
    return setmetatable(t, mt)
  end
  env.getmetatable = function(v)
    if type(v) ~= "table" then return nil end
    local mt = getmetatable(v)
    if mt and its_own[mt] then return mt end
    return nil
  end
  env.rawset = function(t, k, v)
    if getmetatable(t) ~= nil and not its_own[getmetatable(t)] then error("rawset: that table is Needle's", 2) end
    return rawset(t, k, v)
  end
  env.collectgarbage = function(what) if what == "count" then return collectgarbage("count") end return 0 end
  env.math, env.table, env.utf8, env.coroutine = copy(math), copy(table), copy(utf8), copy(coroutine)
  env.string = copy(string, { dump = true })
  env.load = function(chunk, chunkname, _, _) return load(chunk, chunkname, "t", env) end
  env.loadfile = function(path) if not allowed(path) then return refuse("loadfile " .. tostring(path)) end return loadfile(path, "t", env) end
  env.dofile = function(path)
    local fn, why = env.loadfile(path)
    if not fn then error(why, 2) end
    return fn()
  end
  env.io = {
    open = function(path, mode) if not allowed(path) then return refuse("io.open " .. tostring(path)) end return io.open(path, mode) end,
    lines = function(path, ...) if not allowed(path) then error(select(2, refuse("io.lines " .. tostring(path))), 2) end return io.lines(path, ...) end,
    write = io.write, read = io.read, type = io.type,
  }
  env.os = {
    time = os.time, clock = os.clock, date = os.date, difftime = os.difftime, getenv = os.getenv,
    remove = function(path) if not allowed(path) then return refuse("os.remove " .. tostring(path)) end return os.remove(path) end,
    rename = function(a, b) if not (allowed(a) and allowed(b)) then return refuse("os.rename") end return os.rename(a, b) end,
  }
  local function only_inside(fn, what)                 -- the same function, for paths in its folders only
    return function(path, ...)
      if not allowed(path) then return refuse(what .. " " .. tostring(path)) end
      return fn(path, ...)
    end
  end
  env.nc = read_only(nc, { run = true, sleep = true, frames = true, glass = true, unwatch = true, watch = true, watch_news = true }, {
    list = only_inside(nc.list, "nc.list"), info = only_inside(nc.info, "nc.info"),
    picture = only_inside(nc.picture, "nc.picture"), real_path = only_inside(nc.real_path, "nc.real_path"),
    make_folder = function(path) if not allowed(path) then return false end return nc.make_folder(path) end,
    set_mode = function(path, mode) if not allowed(path) then return false end return nc.set_mode(path, mode) end,
  }, "nc")
  local views = needle.views
  env.needle = read_only(needle, {
    extensions = true, bridge = true, touch = true, settings = true, menu = true, services = true, commands = true,
    sandbox = true,
  }, {
    set = function(key, value)                           -- only its own settings, and only ones it defined
      local s = type(key) == "string" and settings.list[key]
      if not s or s.owner ~= name then error("needle.set: " .. name .. " may only change its own settings (" .. name .. ".…)", 2) end
      return settings.set(key, value)
    end,
    -- Needle's classes and look: usable, not changeable (a function put in them would later run as Needle)
    Doc = read_only(needle.Doc, nil, { moves = read_only(needle.Doc.moves, nil, nil, "needle.Doc.moves") }, "needle.Doc"),
    DocView = read_only(needle.DocView, nil, { new = function(_, ...) return needle.DocView:new(...) end }, "needle.DocView"),
    View = read_only(needle.View, nil, nil, "needle.View"),
    look = read_only(needle.look, nil, nil, "needle.look"),
    key = function(keys, cmd)                            -- a key nobody else's command has (it can't take Ctrl+S)
      for _, b in ipairs(needle.commands.keys[keys] or {}) do
        local c = needle.commands.list[b.command]
        if c and c.owner ~= name and not needle.commands.is_hidden(b) then
          error("needle.key: " .. keys .. " is " .. b.command .. "'s; " .. name .. " has power: limited, so it can't take it", 2)
        end
      end
      return needle.key(keys, cmd)
    end,
    unkey = function() error("needle.unkey isn't for extensions with power: limited", 2) end,
    run = function(cmd, ...)                             -- its own commands, and Needle's; not other extensions'
      local c = needle.commands.list[cmd]
      if c and c.owner ~= name and c.owner ~= "needle" then error("needle.run: " .. name .. " has power: limited, so it can't run " .. cmd .. " (" .. c.owner .. "'s)", 2) end
      return needle.run(cmd, ...)
    end,
    journal = read_only({ add = function(kind, _, text) return journal.add(kind, name, text) end }, nil, nil, "needle.journal"),
    open = only_inside(needle.open, "needle.open"),     -- (what YOU open, it may still read on the page)
    watch = only_inside(needle.watch, "needle.watch"),
    views = read_only({ top = views.top, line_height = views.line_height, focus = views.focus, input_view = views.input_view,
                        view_at = views.view_at }, nil, nil, "needle.views"),
  }, "needle")
  env._G = env
  return env
end

function sandbox.forget(name) sandbox.limited[name] = nil end

return sandbox
