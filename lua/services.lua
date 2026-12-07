-- services.lua: things an extension asks Needle for, which Needle takes back by itself when it's turned off.
--
--   needle.later(seconds, fn) → timer      fn() once, after that long          timer:stop()
--   needle.every(seconds, fn) → timer      fn() again and again                 timer:stop()
--   needle.watch(path) → watch | nil, why  a file or folder; changes arrive as the signal
--                                          "file.changed" (path, kind: changed / made / gone / moved)  watch:stop()
--   needle.glass(shader [, order])         this extension's layer of the glass (true, or false + why);
--   needle.glass(nil)                      removes it. Layers stack: lower order first. (See glass.c.)
--   needle.animate(true / "glass" / false) draw every frame while something moves ("glass": only the glass)
-- Each belongs to the extension that asked (touch.owner), runs as it (errors are its errors), and goes when it's off.

local touch = require "touch"
local journal = require "journal"

local services = { timers = {}, watches = {}, animating = {}, layers = {} }

-- ------------------------------------------------------------------ timers
local Timer = {}
Timer.__index = Timer
function Timer:stop() self.stopped = true end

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

-- ------------------------------------------------------------------ watching files
local Watch = {}
Watch.__index = Watch
function Watch:stop()
  if self.stopped then return end
  self.stopped = true
  local still = false                                  -- (two extensions may watch the same path: keep it for the other)
  for _, w in ipairs(services.watches) do if w ~= self and not w.stopped and w.id == self.id then still = true end end
  if not still then nc.unwatch(self.id) end
  for i, w in ipairs(services.watches) do if w == self then table.remove(services.watches, i) break end end
end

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

-- ------------------------------------------------------------------ the glass, a layer per extension
function services.glass(shader, order)
  local name = touch.owner
  if shader == nil or shader == "" then
    services.layers[name] = nil
    if nc.gpu() then nc.glass(name, "") end
    return true
  end
  local ok, why = nc.glass(name, shader, order or 0)
  if ok then services.layers[name] = true end
  return ok, why
end

-- ------------------------------------------------------------------ animating
-- needle.animate(true): the page is drawn every frame; needle.animate("glass"): only the glass moves (cheaper);
-- needle.animate(false): stop. Frames come while anyone wants them; drawing the page wins over glass-only.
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
function services.remove_owner(owner)
  for _, t in ipairs(services.timers) do if t.owner == owner then t.stopped = true end end
  for i = #services.watches, 1, -1 do if services.watches[i].owner == owner then services.watches[i]:stop() end end
  if services.layers[owner] then services.layers[owner] = nil; if nc.gpu() then nc.glass(owner, "") end end
  if services.animating[owner] then services.animating[owner] = nil; frames() end
end

-- what an extension has (for the menu)
function services.of(owner)
  local n = { timers = 0, watches = {}, glass = services.layers[owner] and true or false, animating = services.animating[owner] and true or false }
  for _, t in ipairs(services.timers) do if t.owner == owner and not t.stopped then n.timers = n.timers + 1 end end
  for _, w in ipairs(services.watches) do if w.owner == owner then n.watches[#n.watches + 1] = w.path end end
  return n
end

return services
