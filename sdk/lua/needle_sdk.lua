-- needle_sdk.lua: a Needle extension in its own process, in Lua. The same pieces as sdk/python/needle.py, and
-- what `needle --host` gives a Lua extension that asks for a wall (`wall: yes` in its extension.txt): its
-- init.lua then runs here, walled, with a `needle` table shaped like the real one (see host.lua).
--
--   local ext = require("needle_sdk")
--   ext.command("hello", "Says hello.", function() ext.say("hello") end, "ctrl+alt+h")
--   ext.on("doc.save", function(doc, path) ext.log("saved " .. path) end)
--   ext.run()
--
--   ext.name, ext.data · ext.say(w) · ext.log(w) · ext.command(name, about, fn [, key]) · ext.key(keys, command)
--   ext.on(point, fn) · ext.before(point, fn → ext.STOP [, answers…]) · ext.replace(point, fn → ext.ORIGINAL | answers…)
--   ext.action(name, about, fn → answers…) · ext.signal(name, about) · ext.emit(name, …)
--   ext.setting(name) · ext.set(name, value) · ext.setting_changed(fn(name, value))
--   ext.call(what, …) → answers… (errors with Needle's reason) · ext.ask(question, text, choices) → answer | nil
--   ext.text([doc]) · ext.path() · ext.cursor() → l, c · ext.insert(t) · ext.select/remove(l1, c1, l2, c2) · ext.set_cursor(l, c)
--   ext.open(path) · ext.save() · ext.run_command(name, …) · ext.measure(words) → w, h · ext.docs()
--   ext.mark(doc, l, c1, c2, how, colour) · ext.margin(doc, l, colour, words) · ext.clear_marks(doc)
--   ext.line_look(doc, l, { {c1, c2, colour}, … }) · ext.cursor_look(shape [, colour])
--   ext.panel(name, side, size) / ext.overlay(name) → p: p:draw(ops…) p:keys(…) p:close(), p.on_size/mouse/wheel/key/text = fn
--   ext.later(s, fn) / ext.every(s, fn) · ext.fields(word) → table · ext.run()

-- HOW THIS FILE FITS: a program extension written in Lua (or a walled Lua extension, through host.lua) requires this.
-- It speaks the bridge's language (extensions/bridge/init.lua) over stdin/stdout. STOP and ORIGINAL are unique
-- empty tables a hook can return to mean "stop" / "do it the usual way". ext.name and ext.data come from the
-- environment the bridge sets (NEEDLE_EXTENSION, NEEDLE_DATA).
local ext = { STOP = {}, ORIGINAL = {} }
ext.name = os.getenv("NEEDLE_EXTENSION") or "extension"
ext.data = os.getenv("NEEDLE_DATA") or "."

-- esc()/unesc(): the bridge's escaping (\\ \t \n). word(): nil becomes "". value(): "true"/"false"/numbers back
-- into Lua values. send(): one line of words to Needle, flushed at once (else it would sit in a buffer).
-- split(): a line back into words.
local function esc(w) return (tostring(w):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n")) end
local function unesc(w) return (w:gsub("\\(.)", function(c) return c == "t" and "\t" or c == "n" and "\n" or c end)) end
local function word(v) if v == nil then return "" end return tostring(v) end
local function value(w)
  if w == "true" then return true elseif w == "false" then return false end
  return tonumber(w) or w
end
local function send(...)
  local t = table.pack(...)
  for i = 1, t.n do t[i] = esc(word(t[i])) end
  io.stdout:write(table.concat(t, "\t", 1, t.n), "\n")
  io.stdout:flush()
end
ext.send = send
local function split(line)
  local out = {}
  for part in (line .. "\t"):gmatch("(.-)\t") do out[#out + 1] = unesc(part) end
  return out
end

-- ------------------------------------------------------------------ reading Needle (lines can wait their turn)
-- HOW ext.call() WORKS: send "call <id> <what> ...", then read lines until "reply <id>" comes. Other lines that arrive
-- meanwhile are queued, and run() handles them afterwards in order. "ok" -> the answers; else an error with the reason.
local queue = {}
local function next_line() return io.stdin:read("l") end
local ids = 0
function ext.call(what, ...)
  ids = ids + 1
  local id = "lua" .. ids
  send("call", id, what, ...)
  while true do
    local line = next_line()
    if not line then error("Needle went away", 2) end
    local w = split(line)
    if w[1] == "reply" and w[2] == id then
      if w[3] == "ok" then return table.unpack(w, 4) end
      error(table.concat(w, " ", 4) ~= "" and table.concat(w, " ", 4) or (what .. " was refused"), 2)
    end
    queue[#queue + 1] = w
  end
end

-- ------------------------------------------------------------------ what it says
function ext.say(w) send("say", w) end
function ext.log(w) send("log", w) end
-- The tables below remember this program's functions by name, so that when Needle's lines arrive ("run x",
-- "event p", "ask ..."), handle() knows which function to call. A command name without ":" gets "<name>:" in front.
-- on(): tells Needle only once per point, however many functions listen.
local commands, ons, befores, replaces, actions, changed, panels = {}, {}, {}, {}, {}, {}, {}
function ext.command(name, about, fn, key)
  local full = name:find(":", 1, true) and name or (ext.name .. ":" .. name)
  commands[full] = fn
  send("command", full, about)
  if key then send("key", key, full) end
end
function ext.key(keys, command) send("key", keys, command) end
function ext.on(point, fn)
  ons[point] = ons[point] or {}
  ons[point][#ons[point] + 1] = fn
  if #ons[point] == 1 then send("on", point) end
end
function ext.before(point, fn) befores[point] = fn; send("before", point) end
function ext.replace(point, fn) replaces[point] = fn; send("replace", point) end
function ext.action(name, about, fn) actions[name] = fn; send("action", name, about) end
function ext.signal(name, about) send("signal", name, about) end
function ext.emit(name, ...) send("emit", name, ...) end
-- full(): a setting name without a "." is this extension's own ("<name>.x").
local function full(name) return name:find(".", 1, true) and name or (ext.name .. "." .. name) end
function ext.setting(name) return value((ext.call("setting", full(name)))) end
function ext.set(name, v) ext.call("set", full(name), word(v)) end
function ext.setting_changed(fn) changed[#changed + 1] = fn end
function ext.ask(question, text, choices)
  local ok, answer = pcall(ext.call, "ask", question, text or "", table.unpack(choices or {}))
  return ok and answer or nil
end

-- doc_arg()/with_doc(): if a document path is given, "doc=<path>" goes first in the call's words (the bridge reads
-- it); otherwise the call works on the page shown. The functions below are thin wrappers around ext.call / send.
local function doc_arg(d) if d and d ~= "" then return "doc=" .. d end end
local function with_doc(d, ...) if doc_arg(d) then return doc_arg(d), ... end return ... end
function ext.text(d) return ext.call("text", with_doc(d)) or "" end
function ext.path() local p = ext.call("path"); return p ~= "" and p or nil end
function ext.cursor() local l, c = ext.call("cursor"); return tonumber(l), tonumber(c) end
function ext.selection() return ext.call("selection") end
function ext.docs() return { ext.call("docs") } end
function ext.insert(t, d) ext.call("insert", with_doc(d, t)) end
function ext.select(l1, c1, l2, c2, d) ext.call("select", with_doc(d, l1, c1, l2, c2)) end
function ext.remove(l1, c1, l2, c2, d) ext.call("remove", with_doc(d, l1, c1, l2, c2)) end
function ext.set_cursor(l, c, d) ext.call("set_cursor", with_doc(d, l, c)) end
function ext.open(p) ext.call("open", p) end
function ext.save(d) ext.call("save", with_doc(d)) end
function ext.run_command(name, ...) return ext.call("command", name, ...) end
function ext.measure(w) local a, b = ext.call("measure", w); return tonumber(a), tonumber(b) end
function ext.mark(d, l, c1, c2, how, colour) send("mark", d or "", l, c1, c2, how or "underline", colour or "#ff5050") end
function ext.margin(d, l, colour, words) send("margin", d or "", l, colour, words) end
function ext.clear_marks(d) send("marks-clear", d or "") end
function ext.line_look(d, l, parts)
  local w = {}
  for _, p in ipairs(parts) do w[#w + 1] = p[1]; w[#w + 1] = p[2]; w[#w + 1] = p[3] end
  send("line-look", d or "", l, table.unpack(w))
end
function ext.cursor_look(shape, colour) send("cursor-look", shape, colour) end

-- A panel object only remembers its name; draw/keys/close send lines. on_size/on_mouse/... functions set on it are
-- called when Needle sends the matching panel- lines.
local Panel = {}
Panel.__index = Panel
function Panel:draw(...) send("draw", self.name, ...) end
function Panel:keys(...) send("panel-keys", self.name, ...) end
function Panel:close() send(self.overlay and "overlay-close" or "panel-close", self.name); panels[self.name] = nil end
function ext.panel(name, side, size)
  panels[name] = panels[name] or setmetatable({ name = name }, Panel)
  send("panel", name, side or "right", size or 300)
  return panels[name]
end
function ext.overlay(name)
  panels[name] = panels[name] or setmetatable({ name = name, overlay = true }, Panel)
  send("overlay", name)
  return panels[name]
end

-- fields(): "k=v k=v" (how the bridge sends a table) back into a table.
function ext.fields(w)
  local out = {}
  for part in (w or ""):gmatch("[^ ]+") do
    local k, v = part:match("^([^=]+)=(.*)$")
    if k then out[k] = value((v:gsub("\\s", " "):gsub("\\n", "\n"):gsub("\\\\", "\\"))) end
  end
  return out
end

-- timers: run between lines (Lua's io can't wait with a time limit, so they're checked as lines come and on
-- a small "tick" line the host asks Needle for: see run())
-- Timers are only checked between lines in run() (see the bug note there), in whole seconds (os.time).
local timers = {}
function ext.later(s, fn) timers[#timers + 1] = { at = os.time() + s, fn = fn } end
function ext.every(s, fn) timers[#timers + 1] = { at = os.time() + s, every = s, fn = fn } end

-- ------------------------------------------------------------------ the loop
-- HOW handle() WORKS (one line from Needle), all inside pcall so one failing hook can't end the program:
-- run -> the command; event -> every listener; ask before -> the before hook; returning STOP answers "stop" (with
-- any answers after it), anything else "go"; ask replace -> nothing or ORIGINAL answers "original", else "done" +
-- answers; ask do -> the action's answers; setting -> every setting_changed listener; panel-x -> that panel's on_x.
-- If it fails: print and log the error, and if Needle was asking, still answer (go / original) so Needle never waits.
local function answers(r)
  local out = {}
  for i = 1, r.n do out[i] = word(r[i]) end
  return table.unpack(out, 1, r.n)
end
local function handle(w)
  local kind = w[1]
  local ok, err = pcall(function()
    if kind == "run" and commands[w[2]] then commands[w[2]](table.unpack(w, 3))
    elseif kind == "event" then for _, fn in ipairs(ons[w[2]] or {}) do fn(table.unpack(w, 3)) end
    elseif kind == "ask" then
      local id, how, point = w[2], w[3], w[4]
      local args = { table.unpack(w, 5) }
      if how == "before" then
        local r = table.pack()                           -- (not `f and f()`: that keeps only the first answer)
        if befores[point] then r = table.pack(befores[point](table.unpack(args))) end
        if r[1] == ext.STOP then send("answer", id, "stop", answers(table.pack(table.unpack(r, 2, r.n))))
        else send("answer", id, "go") end
      elseif how == "replace" then
        local r = table.pack()
        if replaces[point] then r = table.pack(replaces[point](table.unpack(args))) end
        if r.n == 0 or r[1] == ext.ORIGINAL then send("answer", id, "original")
        else send("answer", id, "done", answers(r)) end
      elseif how == "do" then
        local r = table.pack()
        if actions[point] then r = table.pack(actions[point](table.unpack(args))) end
        send("answer", id, "done", answers(r))
      end
    elseif kind == "setting" then for _, fn in ipairs(changed) do fn(w[2], value(w[3] or "")) end
    elseif kind and kind:match("^panel%-") and panels[w[2]] then
      local p, what = panels[w[2]], kind:sub(7)
      local fn = p["on_" .. what]
      if fn then
        if what == "size" then fn(tonumber(w[3]), tonumber(w[4]))
        elseif what == "mouse" then fn(w[3], tonumber(w[4]), tonumber(w[5]), tonumber(w[6]), tonumber(w[7]))
        elseif what == "wheel" then fn(tonumber(w[3]), tonumber(w[4]))
        else fn(w[3]) end
      end
    end
  end)
  if not ok then
    io.stderr:write(tostring(err), "\n")
    ext.log((kind or "?") .. " " .. tostring(w[2]) .. " failed: " .. tostring(err))
    if kind == "ask" then send("answer", w[2], w[3] == "before" and "go" or "original") end
  end
end
function ext.handle(w) handle(w) end
-- HOW run() WORKS: forever: handle queued lines, run due timers, then WAIT for the next line from Needle; Needle
-- closing the pipe or saying "bye" ends it.
function ext.run()
  while true do
    while #queue > 0 do handle(table.remove(queue, 1)) end
    local now = os.time()
    for i = #timers, 1, -1 do
      local t = timers[i]
      if now >= t.at then
        if t.every then t.at = now + t.every else table.remove(timers, i) end
        local ok, e = pcall(t.fn); if not ok then ext.log("a timer failed: " .. tostring(e)) end
      end
    end
    local line = next_line()
    if not line then return end
    local w = split(line)
    if w[1] == "bye" then return end
    handle(w)
  end
end

return ext
