-- host.lua: what `needle --host DIR/init.lua` runs: a Lua extension that asked for a wall (`wall: yes`), in its
-- own process, inside the bridge's wall. Its init.lua runs here with a `needle` table shaped like the real one,
-- made of messages to Needle (needle_sdk.lua). It's the same code you'd write inside Needle, with these limits:
--   + commands, keys, before / after / on / replace on any touch point, actions, signals, settings, ask, say,
--     the page and any open document (needle.main.doc), panels and overlays, marks and line looks, timers
--   - no views drawn with nc.rect (draw a panel with needle.panel(name):draw(ops) instead), no nc, no glass,
--     no hooks on every frame: those need Needle's own process (a Lua extension without a wall)
-- HOW THIS FILE FITS: main.c runs this for `needle --host FILE` (with no window), inside the bridge's wall.
-- needle_sdk.lua does the talking (lines over stdin/stdout, exactly like any program extension). This file only
-- dresses that up as a `needle` table, so the same init.lua can run inside Needle or walled.
-- Step 1: make the file's path absolute (it starts in its own folder), and note its folder.
local file = ...
local ext = require("needle_sdk")
if file:sub(1, 1) ~= "/" then                          -- (it starts in its own folder)
  local pwd = io.popen("pwd"); file = pwd:read("l") .. "/" .. file; pwd:close()
end
local dir = file:match("^(.*)/[^/]*$") or "."

-- a document, read and changed through Needle (`doc` is its path; nil: the page shown)
-- HOW A DOCUMENT WORKS HERE: it holds only its path (nil = the page shown). Reading doc.lines, doc.path, doc.l or
-- doc.c asks Needle each time (so it is always fresh, but each read is a round trip). Its methods send calls.
local Doc = {}
local function doc_of(path)
  return setmetatable({ _path = path }, Doc)
end
Doc.__index = function(d, k)
  if k == "lines" then
    local t, out = ext.text(d._path), {}
    for line in (t .. "\n"):gmatch("(.-)\n") do out[#out + 1] = line end
    return out
  elseif k == "path" then return d._path or ext.path()
  elseif k == "l" or k == "c" then local l, c = ext.cursor(); return k == "l" and l or c
  end
  return Doc[k]
end
function Doc:text() return ext.text(self._path) end
function Doc:insert(t) ext.insert(t, self._path) end
function Doc:remove(l1, c1, l2, c2) ext.remove(l1, c1, l2, c2, self._path) end
function Doc:set_cursor(l, c, select) if select then local l0, c0 = ext.cursor(); ext.select(l0, c0, l, c, self._path) else ext.set_cursor(l, c, self._path) end end
function Doc:selected_text() return ext.selection() end
function Doc:save() ext.save(self._path); return true end

-- THE needle TABLE: each entry passes the work to the SDK. Differences from the real one: `after` gets nil as the
-- answer; in `replace`, calling original() means "do it the usual way" (it can't run here); `ask` waits for the
-- answer. Anything not listed raises a clear error (the metatable below) instead of silently being nil.
local STOP = ext.STOP
needle = {
  STOP = STOP, walled = true,
  say = function(w) ext.say(w) end,
  command = function(name, about, fn) ext.command(name, about, fn) end,
  key = function(keys, cmd) ext.key(keys, cmd) end,
  run = function(name, ...) return ext.run_command(name, ...) end,
  on = function(point, fn) ext.on(point, fn) end,
  after = function(point, fn) ext.on(point, function(...) fn(nil, ...) end) end,   -- (the answer isn't sent: nil)
  before = function(point, fn) ext.before(point, fn) end,
  replace = function(point, fn)
    -- original(...) can't run here: calling it means "do it the usual way", and that's what's answered
    ext.replace(point, function(...) return fn(function() return ext.ORIGINAL end, ...) end)
  end,
  action = function(name, about, fn) ext.action(name, about, fn) end,
  signal = function(name, about) ext.signal(name, about) end,
  emit = function(name, ...) ext.emit(name, ...) end,
  setting = function(name) return ext.setting(name) end,
  set = function(name, v) local ok, e = pcall(ext.set, name, v); if ok then return true end return nil, e end,
  ask = function(q)
    local answer = ext.ask(q.label or "? ", q.text or "", q.choices)
    if answer ~= nil then if q.done then q.done(answer) end elseif q.cancel then q.cancel() end
  end,
  later = function(s, fn) ext.later(s, fn) end,
  every = function(s, fn) ext.every(s, fn) end,
  panel = function(name, side, size) return ext.panel(name, side, size) end,
  overlay = function(name) return ext.overlay(name) end,
  docs = function() local out = {} for _, p in ipairs(ext.docs()) do out[#out + 1] = doc_of(p ~= "(new page)" and p or nil) end return out end,
  journal = { add = function(_, _, text) ext.log(text) end },
}
needle.main = { doc = doc_of(nil) }
setmetatable(needle, { __index = function(_, k)
  error("needle." .. tostring(k) .. " isn't there for a walled Lua extension (it runs in its own process: " ..
        "see sdk/lua/host.lua for what is)", 2)
end })

-- api: the `...` table its init.lua receives, like extensions.lua's make_api. cleanup does nothing: when it is turned
-- off, its whole process simply ends.
-- Then: load the extension's file (a mistake -> exit 2), run it (an error -> exit 3, the bridge shows the message),
-- and finally ext.run(): the SDK's loop that waits for Needle's lines and calls the hooks, forever.
local api = {
  name = ext.name, dir = dir, data = ext.data,
  file = function(p) return dir .. "/" .. p end,
  get = function(k) return ext.setting(k) end,
  set = function(k, v) return ext.set(k, v) end,
  say = function(w) ext.say(w) end,
  log = function(w) ext.log(w) end,
  cleanup = function() end,                              -- (its process just ends)
  setting = function(k) return ext.setting(k) end,
}
local chunk, err = loadfile(file)
if not chunk then io.stderr:write(err, "\n"); os.exit(2) end
local ok, why = xpcall(chunk, debug.traceback, api)
if not ok then io.stderr:write(tostring(why), "\n"); os.exit(3) end
ext.run()
