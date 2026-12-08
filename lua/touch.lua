-- touch.lua: touch points, the heart of Needle.
--
-- A touch point is a named spot where Needle does something ("doc.save", "key", "draw" …). Everything
-- Needle does goes through one, so an extension can change anything without editing Needle's files.
--
-- Two kinds:
--   action   does something, and has Needle's own way of doing it (the default). Extensions can hook it:
--              before(point, fn)    fn(…) runs first; returning needle.STOP stops it there
--                                   (`return needle.STOP, a, b` makes a, b the answers)
--              after(point, fn)     fn(answer, …) runs after, and sees the answer
--              replace(point, fn)   fn(original, …) runs *instead*; call original(…) to still do the usual
--   signal   just news ("doc.changed", "tick", "start" …). Extensions listen with on(point, fn).
--            on(point, fn) works on actions too: fn(…) after it happened, with the same arguments.
--
-- Safety: every hook runs protected. If it errors, the error goes to the journal with the extension's name
-- and the file and line, and Needle carries on: a broken `before`/`after` is skipped, a broken `replace`
-- falls back to the original (unless it already called it). Code that runs longer than touch.limit seconds
-- (an endless loop) is stopped the same way.
--
-- Ownership: every hook remembers which extension made it (touch.owner while that extension runs), so the
-- extension menu can list who touches what, and turning an extension off removes all its hooks.

local journal = require "journal"

local touch = { points = {}, owner = "needle" }
local STOP = setmetatable({}, { __tostring = function() return "needle.STOP" end })
touch.STOP = STOP

-- ------------------------------------------------------------------ defining points
local function point(name)
  local p = touch.points[name]
  if not p then
    -- hooked before anyone defined it (an extension touching another extension's point that loads later)
    p = { name = name, kind = "not defined yet", about = "", before = {}, after = {}, replace = {}, on = {}, calls = 0 }
    touch.points[name] = p
  end
  return p
end

-- touch.action(name, about, default_fn, {args = "…", answer = "…"})
function touch.action(name, about, default, info)
  local p = point(name)
  p.kind, p.about, p.default, p.owner = "action", about, default, touch.owner
  p.args, p.answer = info and info.args, info and info.answer
  return p
end

-- touch.signal(name, about, {args = "…"})
function touch.signal(name, about, info)
  local p = point(name)
  p.kind, p.about, p.owner = "signal", about, touch.owner
  p.args = info and info.args
  return p
end

-- ------------------------------------------------------------------ running someone's code safely
-- An extension's code may run for at most touch.limit seconds at a time (an endless loop is stopped with an
-- error, instead of freezing Needle). The clock is checked every 100 000 Lua steps, so it costs nothing.
touch.limit = 2
local deadline = nil
local function watchdog()
  if deadline and nc.time() > deadline then
    deadline = nil                                       -- (so the error itself can unwind)
    error("took longer than " .. touch.limit .. " seconds, so Needle stopped it", 2)
  end
end

-- touch.guard(owner, fn, …) → true, answers…   or false, error   (the error is already in the journal)
function touch.guard(owner, fn, ...)
  local before = touch.owner
  touch.owner = owner
  local outer = deadline == nil and owner ~= "needle"
  if outer then deadline = nc.time() + touch.limit; debug.sethook(watchdog, "", 100000) end
  local r = table.pack(xpcall(fn, debug.traceback, ...))
  if outer then deadline = nil; debug.sethook() end
  touch.owner = before
  if not r[1] then
    local trace = tostring(r[2])
    local first = trace:match("^[^\n]*")
    local where, text = journal.split_error(first)
    journal.add("error", owner, text, where).trace = trace
    if touch.on_error then touch.on_error(owner, text, where, trace) end
  end
  return table.unpack(r, 1, r.n)
end

local function run_hook(h, ...)
  h.calls = h.calls + 1
  local r = table.pack(touch.guard(h.owner, h.fn, ...))
  if not r[1] then h.fails = h.fails + 1; h.last_error = r[2] end
  return r
end

-- ------------------------------------------------------------------ hooking
-- Some extensions may not take over Needle's own core (a limited Lua extension, a program without power: full):
-- touch.may_hook[i](owner, point, how) → nil, or why not. The sandbox and the bridge add one each.
touch.may_hook = {}
touch.CORE = { ["doc.save"] = true, ["doc.open"] = true, key = true, command = true, text = true, quit = true,
               draw = true, layout = true, open = true }   -- replacing these could make Needle useless or lie
local function add(name, how, fn)
  if type(name) ~= "string" then error("needle." .. how .. "(point, fn): the point is a touch point's name, like \"doc.save\"", 3) end
  if type(fn) ~= "function" then error("needle." .. how .. "(\"" .. name .. "\", fn): the second should be a function, not " .. type(fn), 3) end
  for _, check in ipairs(touch.may_hook) do
    local why = check(touch.owner, name, how)
    if why then error(why, 3) end
  end
  local p = point(name)
  local h = { fn = fn, owner = touch.owner, how = how, point = name, calls = 0, fails = 0 }
  table.insert(p[how], h)
  return h
end
function touch.before(name, fn) return add(name, "before", fn) end
function touch.after(name, fn) return add(name, "after", fn) end
function touch.replace(name, fn) return add(name, "replace", fn) end
function touch.on(name, fn) return add(name, "on", fn) end

-- remove one hook (what before/after/replace/on returned)
function touch.unhook(h)
  local list = touch.points[h.point] and touch.points[h.point][h.how]
  for i, x in ipairs(list or {}) do if x == h then table.remove(list, i) return true end end
  return false
end

-- remove everything an extension hooked (when it's turned off or reloaded)
function touch.unhook_owner(owner)
  for _, p in pairs(touch.points) do
    for _, how in ipairs { "before", "after", "replace", "on" } do
      local list = p[how]
      for i = #list, 1, -1 do if list[i].owner == owner then table.remove(list, i) end end
    end
  end
end

-- an extension is off: the points it made stop doing its things (they wait for it, "not defined yet")
function touch.forget_owner(owner)
  for _, p in pairs(touch.points) do
    if p.owner == owner and (p.kind == "action" or p.kind == "signal") then
      p.kind, p.default, p.about = "not defined yet", nil, p.about .. " (its extension, " .. owner .. ", is off)"
      p.owner = nil
    end
  end
end

-- every hook an extension has, for the menu: { {point=, how=, calls=, fails=}, … }
function touch.hooks_of(owner)
  local out = {}
  for _, p in pairs(touch.points) do
    for _, how in ipairs { "before", "replace", "after", "on" } do
      for _, h in ipairs(p[how]) do if h.owner == owner then out[#out + 1] = h end end
    end
  end
  table.sort(out, function(a, b) return a.point < b.point end)
  return out
end

-- ------------------------------------------------------------------ doing it
-- the replace chain: the newest replacement is outermost; its `original` is the one under it, down to the default
local function chain(p, i)
  if i == 0 then
    return p.default or function() end
  end
  local h = p.replace[i]
  local under = chain(p, i - 1)
  return function(...)
    local called = false
    local function original(...) called = true; return under(...) end
    local r = run_hook(h, original, ...)
    if r[1] then return table.unpack(r, 2, r.n) end
    if not called then return under(...) end          -- it failed before doing anything: do it the usual way
  end
end

-- touch.call(name, …): do an action, with every hook
function touch.call(name, ...)
  local p = point(name)
  p.calls = p.calls + 1
  local caller_before = touch.caller
  touch.caller = touch.owner                             -- who asked for it (hooks run as their own owners)
  local results = table.pack(touch.call_inner(p, ...))
  touch.caller = caller_before                           -- (after an error it stays: each call sets its own anyway)
  return table.unpack(results, 1, results.n)
end

function touch.call_inner(p, ...)
  for _, h in ipairs(p.before) do
    local r = run_hook(h, ...)
    if r[1] and r[2] == STOP then return table.unpack(r, 3, r.n) end
  end
  local answer = table.pack(chain(p, #p.replace)(...))
  for _, h in ipairs(p.after) do run_hook(h, answer[1], ...) end
  for _, h in ipairs(p.on) do run_hook(h, ...) end      -- on() works on actions too: news that it happened
  return table.unpack(answer, 1, answer.n)
end

-- touch.emit(name, …): send a signal to everyone listening; a listener returning needle.STOP ends it there
function touch.emit(name, ...)
  local p = point(name)
  p.calls = p.calls + 1
  for _, h in ipairs(p.on) do
    local r = run_hook(h, ...)
    if r[1] and r[2] == STOP then return true end
  end
  return false
end

-- every point's name, sorted
function touch.names()
  local out = {}
  for n in pairs(touch.points) do out[#out + 1] = n end
  table.sort(out)
  return out
end

return touch
