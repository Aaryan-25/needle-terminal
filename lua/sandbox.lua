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
--              list, the menu. needle and nc themselves can't be changed by it.
--   Lua        no debug, no package/require (use loadfile on its own files), no bytecode, no getmetatable on
--              strings or on Needle's tables
-- This is a fence, not a wall: it keeps a limited extension from doing most harm by mistake or by a simple
-- trick, but objects it's handed (the page, a document, needle.View) are Needle's real ones and can be changed.
-- Code you don't trust at all belongs in a program extension inside a cage.

local touch = require "touch"
local journal = require "journal"
local settings = require "settings"

local sandbox = { limited = {} }                         -- limited[name] = the folders it may use

-- the folder a path really is in (links and .. resolved), even for a file that doesn't exist yet
local function real(path)
  local r = nc.real_path(path)
  if r then return r end
  local dir, base = path:match("^(.*)/([^/]*)$")
  if not dir then dir, base = ".", path end
  local rd = nc.real_path(dir ~= "" and dir or "/")
  return rd and (rd .. "/" .. base) or nil
end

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
touch.before("doc.save", function(doc, path)
  local who = touch.caller
  if who and sandbox.limited[who] and not sandbox.inside(who, path or doc.path) then
    return needle.STOP, nil, who .. " has power: limited, so it can only save inside its own folder"
  end
end)

-- a table that can be read but not changed (needle, nc and friends, as a limited extension sees them)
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

local function copy(t, leave_out)
  local c = {}
  for k, v in pairs(t) do if not (leave_out and leave_out[k]) then c[k] = v end end
  return c
end

-- the world a limited extension's code runs in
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
  env.getmetatable = function(v) if type(v) ~= "table" then return nil end return getmetatable(v) end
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
    save_picture = function(path) if not allowed(path) then return false end return nc.save_picture(path) end,
  }, "nc")
  local views = needle.views
  env.needle = read_only(needle, {
    extensions = true, bridge = true, touch = true, settings = true, menu = true, services = true, commands = true,
  }, {
    set = function(key, value)                           -- only its own settings
      if type(key) ~= "string" or key:sub(1, #name + 1) ~= name .. "." then error("needle.set: " .. name .. " may only change its own settings (" .. name .. ".…)", 2) end
      return settings.set(key, value)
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
