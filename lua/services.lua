-- services.lua: things an extension asks Needle for, which Needle takes back by itself when it's turned off.
--
--   needle.later(seconds, fn) → timer      fn() once, after that long          timer:stop()
--   needle.every(seconds, fn) → timer      fn() again and again                 timer:stop()
--   needle.watch(path) → watch | nil, why  a file or folder; changes arrive as the signal
--                                          "file.changed" (path, kind: changed / made / gone / moved)  watch:stop()
--   needle.glass(shader [, order])         this extension's layer of the glass (true, or false + why);
--   needle.glass(nil)                      removes it. Layers stack: lower order first. (See glass.c.)
--   needle.animate(true / "glass" / false) draw every frame while something moves ("glass": only the glass)
--   needle.task(fn [, {done=, failed=}]) → task   background work, in small pieces between frames (below)
-- Each belongs to the extension that asked (touch.owner), runs as it (errors are its errors), and goes when it's off.

-- HOW THIS FILE FITS: start.lua puts these in `needle` (needle.later, needle.every, needle.watch, needle.task,
-- needle.glass, needle.animate). Each thing made remembers touch.owner, so extensions.lua's clean() can call
-- remove_owner() and nothing an extension started is left running. All the work happens on the "tick" signal.
local touch = require "touch"
local journal = require "journal"

local services = { timers = {}, watches = {}, animating = {}, layers = {} }

-- ------------------------------------------------------------------ timers
local Timer = {}
Timer.__index = Timer
-- stop() only marks the timer; the tick handler removes it later (removing during the loop would skip one).
function Timer:stop() self.stopped = true end

-- HOW add_timer() WORKS: the time must be a number of at least 0 (repeating ones at least 0.01 s) ->
-- make the timer with when it is due (`at`) and who owns it -> add it -> ask start.lua to wake by then.
local function add_timer(seconds, fn, again)
  assert(type(fn) == "function", "needle.later / needle.every: the second thing must be a function")
  seconds = math.max(0, tonumber(seconds) or 0)
  if again then seconds = math.max(seconds, 0.01) end   -- (every 0 s would never let Needle breathe)
  local t = setmetatable({ fn = fn, every = again and seconds or nil, at = nc.time() + seconds, owner = touch.owner }, Timer)
  services.timers[#services.timers + 1] = t
  needle.wake_in(seconds)
  return t
end
function services.later(seconds, fn) return add_timer(seconds, fn, false) end
function services.every(seconds, fn) return add_timer(seconds, fn, true) end

-- HOW THE TIMER TICK WORKS: 1. walk the timers backwards: stopped ones are removed; due ones are collected;
-- a repeating one gets its next time (never in the past, so a slow tick doesn't cause a burst of catch-up calls),
-- a one-off one is removed. 2. run the due ones (oldest first), each as its owner, guarded.
-- 3. find the next due time and ask to be woken then.
touch.on("tick", function(now)
  local due = {}
  for i = #services.timers, 1, -1 do
    local t = services.timers[i]
    if t.stopped then table.remove(services.timers, i)
    elseif now >= t.at then
      due[#due + 1] = t
      if t.every then t.at = math.max(t.at + t.every, now) else table.remove(services.timers, i) end
    end
  end
  for i = #due, 1, -1 do if not due[i].stopped then touch.guard(due[i].owner, due[i].fn) end end
  local soonest = math.huge                            -- wake in time for the next one
  for _, t in ipairs(services.timers) do if not t.stopped then soonest = math.min(soonest, t.at) end end
  if soonest < math.huge then needle.wake_in(math.max(0, soonest - nc.time())) end
end)

-- ------------------------------------------------------------------ background work
-- needle.task(function(task) … end [, { done = fn(results…), failed = fn(why) }]) → task
-- The function runs a little at a time, between frames, so typing never waits for it. Inside it:
--   task.pause()            give Needle its turn if this piece has run long enough (cheap: call it often)
--   task.sleep(seconds)     wait without blocking anything
--   task.run(argv [, opts]) start a program and wait for it to end → output, errors, exit code
-- task:stop() ends it; task.running says if it still is. A piece that runs 2 s without pausing is stopped
-- (the journal says where). Tasks go when their extension is turned off.
services.tasks = {}
local SLICE = 0.006                                     -- how long one piece may run before pause() gives way
local Task = {}
Task.__index = Task
function Task:stop() self.running = false end
-- HOW task() WORKS: the work runs in a coroutine (a function that can pause in the middle and continue later).
-- api.pause(): only pauses if this piece has already used its 6 ms. api.sleep(): sets when to wake, pauses.
-- api.run(): (not for power: limited) starts a program, then collects its output, pausing 10 ms each round,
-- until it ends; returns output, errors, exit code.
function services.task(fn, how)
  assert(type(fn) == "function", "needle.task(function(task) … end)")
  how = how or {}
  local t = setmetatable({ owner = touch.owner, running = true, wake = 0, done = how.done, failed = how.failed }, Task)
  local api = {}
  function api.pause() if nc.time() - t.slice_start >= SLICE then coroutine.yield() end end
  function api.sleep(seconds) t.wake = nc.time() + (tonumber(seconds) or 0); coroutine.yield() end
  function api.run(argv, opts)
    if needle.sandbox and needle.sandbox.limited[t.owner] then return nil, t.owner .. " has power: limited: no programs", -1 end
    local p, why = nc.run(argv, opts)
    if not p then return nil, why, -1 end
    local out, err = {}, {}
    while true do
      local alive, code = p:alive()
      out[#out + 1] = p:read(); err[#err + 1] = p:read_errors()
      if not alive then p:close(); return table.concat(out), table.concat(err), code end
      t.wake = nc.time() + 0.01; coroutine.yield()
    end
  end
  t.api = api
  t.co = coroutine.create(function() return fn(api) end)
  services.tasks[#services.tasks + 1] = t
  needle.wake_in(0)
  return t
end
-- step(): run one piece of a task. A watchdog stops a piece that runs 2 s without pausing.
-- An error -> the task ends, the journal and `failed` are told. Finished -> `done` gets its answers.
local function step(t)
  local deadline = nc.time() + touch.limit
  t.slice_start = nc.time()
  debug.sethook(t.co, function()                       -- the same watchdog as hooks have, inside the task
    if nc.time() > deadline then error("a task ran " .. touch.limit .. " s without task.pause()", 2) end
  end, "", 100000)
  local r = table.pack(coroutine.resume(t.co))
  if not r[1] then
    t.running = false
    journal.add("error", t.owner, "its task failed: " .. tostring(r[2]))
    if t.failed then touch.guard(t.owner, t.failed, tostring(r[2])) end
  elseif coroutine.status(t.co) == "dead" then
    t.running = false
    if t.done then touch.guard(t.owner, t.done, table.unpack(r, 2, r.n)) end
  end
end
-- HOW THE TASK TICK WORKS: tasks get at most ~12 ms per tick in total. Walk them backwards: finished ones are
-- removed; a task whose wake time has come runs one piece (as its owner). Then ask to be woken for the next one.
touch.on("tick", function(now)
  if #services.tasks == 0 then return end
  local stop_at = nc.time() + 0.012                     -- at most ~12 ms of tasks per tick: the screen stays smooth
  local soon = math.huge
  for i = #services.tasks, 1, -1 do
    local t = services.tasks[i]
    if not t.running then table.remove(services.tasks, i)
    elseif now >= t.wake and nc.time() < stop_at then
      local before = touch.owner
      touch.owner = t.owner                              -- (what it makes belongs to its extension)
      step(t)
      touch.owner = before
      if not t.running then table.remove(services.tasks, i) end
    end
    if t.running then soon = math.min(soon, t.wake) end
  end
  if soon < math.huge then needle.wake_in(math.max(0, soon - nc.time())) end
end)

-- ------------------------------------------------------------------ watching files
local Watch = {}
Watch.__index = Watch
-- Stops one watch. If another watch (another extension) still uses the same Linux watch number, Linux keeps
-- watching; only the last one to stop really unwatches. Then it's removed from the list.
function Watch:stop()
  if self.stopped then return end
  self.stopped = true
  local still = false                                  -- (two extensions may watch the same path: keep it for the other)
  for _, w in ipairs(services.watches) do if w ~= self and not w.stopped and w.id == self.id then still = true end end
  if not still then nc.unwatch(self.id) end
  for i, w in ipairs(services.watches) do if w == self then table.remove(services.watches, i) break end end
end

-- services.watch(): ask C (nc.watch) for a watch, and remember it with its owner.
-- Every tick (only if any watches exist), the news from C is sent out as the "file.changed" signal.
function services.watch(path)
  local id, why = nc.watch(path)
  if not id then return nil, why end
  local w = setmetatable({ id = id, path = path, owner = touch.owner }, Watch)
  services.watches[#services.watches + 1] = w
  return w
end
touch.signal("file.changed", "A file or folder being watched (needle.watch) changed on disk.", { args = "path, kind (changed/made/gone/moved)" })
touch.on("tick", function()
  if #services.watches == 0 then return end
  for _, n in ipairs(nc.watch_news()) do touch.emit("file.changed", n[1], n[2]) end
end)

-- ------------------------------------------------------------------ the glass, layers per extension
-- needle.glass(shader [, order [, part]]): an extension's layer; with `part` ("burn", "screen" …) it can have
-- several, each its own pass (one's output is the next one's u_screen). needle.glass(nil [, nil, part]) removes one;
-- needle.glass(nil) removes all of its layers.
-- HOW glass() WORKS: each extension's layers are named after it ("crt", or "crt:burn" for a part).
-- No shader -> remove that part, or (no part) all of this extension's layers. Otherwise add/replace the layer
-- through C; it is remembered only if it worked.
function services.glass(shader, order, part)
  local owner = touch.owner
  services.layers[owner] = services.layers[owner] or {}
  local mine = services.layers[owner]
  local name = part and (owner .. ":" .. tostring(part)) or owner
  if shader == nil or shader == "" then
    local names = {}
    if part then names[1] = name else for n in pairs(mine) do names[#names + 1] = n end end
    for _, n in ipairs(names) do mine[n] = nil; if nc.gpu() then nc.glass(n, "") end end
    if next(mine) == nil then services.layers[owner] = nil end
    return true
  end
  local ok, why = nc.glass(name, shader, order or 0)
  if ok then mine[name] = true elseif next(mine) == nil then services.layers[owner] = nil end
  return ok, why
end

-- ------------------------------------------------------------------ animating
-- needle.animate(true): the page is drawn every frame; needle.animate("glass"): only the glass moves (cheaper);
-- needle.animate(false): stop. Frames come while anyone wants them; drawing the page wins over glass-only.
-- frames(): one answer for main.c from everyone's wish: anyone wanting full frames -> true; else anyone
-- wanting glass-only -> "glass"; else false. animate(): records this extension's wish and recalculates.
local function frames()
  local mode = false
  for _, how in pairs(services.animating) do
    if how == "glass" then mode = mode or "glass" else mode = true end
  end
  nc.frames(mode)
end
function services.animate(on)
  services.animating[touch.owner] = on and (on == "glass" and "glass" or true) or nil
  frames()
end

-- ------------------------------------------------------------------ taking it all back
-- Takes back everything one extension had here: timers, tasks, watches, glass layers, animation.
function services.remove_owner(owner)
  for _, t in ipairs(services.timers) do if t.owner == owner then t.stopped = true end end
  for _, t in ipairs(services.tasks) do if t.owner == owner then t.running = false end end
  for i = #services.watches, 1, -1 do if services.watches[i].owner == owner then services.watches[i]:stop() end end
  if services.layers[owner] then
    for n in pairs(services.layers[owner]) do if nc.gpu() then nc.glass(n, "") end end
    services.layers[owner] = nil
  end
  if services.animating[owner] then services.animating[owner] = nil; frames() end
end

-- what an extension has (for the menu)
-- What one extension has right now, counted, for the extension manager.
function services.of(owner)
  local n = { timers = 0, watches = {}, glass = services.layers[owner] and true or false, animating = services.animating[owner] and true or false }
  for _, t in ipairs(services.timers) do if t.owner == owner and not t.stopped then n.timers = n.timers + 1 end end
  n.tasks = 0
  for _, t in ipairs(services.tasks) do if t.owner == owner and t.running then n.tasks = n.tasks + 1 end end
  for _, w in ipairs(services.watches) do if w.owner == owner then n.watches[#n.watches + 1] = w.path end end
  return n
end

return services
