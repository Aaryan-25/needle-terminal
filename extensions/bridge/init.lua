-- The bridge: an extension that gives Needle the kind "program". It lets a program written in anything
-- (Python, shell, C, Rust, a program in one of Mask's cages …) be a Needle extension: Needle starts it and they
-- send each other lines of text. (Turn the bridge off and every program extension waits until it's back.)
--
-- Originally the pipe. Lets a program written in anything (Python, shell, C, Rust, a program in one of
-- Mask's cages …) be a Needle extension. Needle starts it and they send each other lines of text.
--
-- A line is words separated by TABs. Inside a word, a real tab is written \t, a line break \n, a backslash \\.
--
-- What the program can send (it writes these to its output; anything it writes to its error output
-- goes to the journal):
--   say <words>                       show words on the bottom line
--   log <words>                       write in the journal
--   on <point>                        tell me when this touch point happens → "event <point> <args…>"
--   command <name> <about>            a new command; when it runs Needle sends "run <name>"
--   key <keys> <command>              a key for a command ("ctrl+alt+h")
--   setting <name> <default> <about>  a setting, shown as "<extension>.<name>"
--   call <id> <what> <args…>          ask Needle for something → "reply <id> ok <answers…>" or "reply <id> error <why>"
--   before <point>                    Needle asks before it happens: "ask <id> before <point> <args…>"
--                                     → answer <id> go   or   answer <id> stop [answers…]
--   replace <point>                   Needle asks instead of doing it: "ask <id> replace <point> <args…>"
--                                     → answer <id> original   or   answer <id> done [answers…]
--   action <name> <about>             a touch point of its own (doing it asks "ask <id> do <name> <args…>"
--                                     → answer <id> done [answers…]); signal <name> <about>; emit <name> <args…>
--   panel / draw / panel-keys / panel-close    a panel it draws (see "panels a program draws" below)
--   bye                               I'm done (Needle stops it)
--
-- What Needle sends it:
--   hello <protocol version> <its name>   once, at the start
--   event <point> <args…>                 something it asked to hear about happened
--   run <command> <args…>                 one of its commands was run
--   reply <id> ok|error <…>               the answer to a call
--   ask <id> before|replace|do <point> <args…>   it must answer (within bridge.answer_ms)
--   panel-size / panel-mouse / panel-wheel / panel-text / panel-key   things happening in its panels
--
-- The calls (<what>): see needle.bridge.calls below, or the BRIDGE tab of the extension menu.
-- Lua extensions can add more: needle.bridge.add(name, about, fn [, needs_full_power]).
-- Calls that need `power: full` in extension.txt: lua (run any Lua inside Needle).

local ext = ...
local touch, journal, settings, commands = needle.touch, needle.journal, needle.settings, needle.commands

local bridge = { calls = {}, running = {}, PROTOCOL = 1 }

-- ------------------------------------------------------------------ lines
local function escape(s)
  return (tostring(s):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"))
end
local function unescape(s)
  return (s:gsub("\\(.)", function(c) return c == "t" and "\t" or c == "n" and "\n" or c end))
end
function bridge.encode(...)
  local out = {}
  for i = 1, select("#", ...) do out[i] = escape((select(i, ...))) end
  return table.concat(out, "\t") .. "\n"
end
function bridge.decode(line)
  local out = {}
  for word in (line .. "\t"):gmatch("(.-)\t") do out[#out + 1] = unescape(word) end
  return out
end

-- how a touch point's arguments are sent: a document becomes its path, a table "(table)"
local function plain(v)
  if type(v) == "table" and v.lines then return v.path or "(new page)" end
  if type(v) == "table" then return "(table)" end
  if v == nil then return "" end
  return tostring(v)
end

-- Lines wait in the program's outbox and go when its pipe has room (tried now, and again every tick).
-- A program that stops reading can't freeze Needle: past 4 MB waiting, it's stopped as stuck.
local OUTBOX_MAX = 4 * 1024 * 1024
local function flush(rec)
  if not rec.program or rec.outbox == "" then return end
  local n = rec.program:write(rec.outbox)
  if n == nil then rec.outbox = "" return end           -- it stopped listening: the tick notices it ended
  rec.outbox = rec.outbox:sub(n + 1)
end
function bridge.send(rec, ...)
  if not rec.program then return false end
  rec.sent = (rec.sent or 0) + 1
  rec.outbox = (rec.outbox or "") .. bridge.encode(...)
  if #rec.outbox > OUTBOX_MAX then
    journal.add("error", rec.name, "isn't reading what Needle sends (over 4 MB waiting): stopped")
    rec.status, rec.why, rec.error = "failed", "it stopped reading what Needle sends", "it stopped reading what Needle sends"
    needle.extensions.clean(rec)
    return false
  end
  flush(rec)
  return true
end

-- A program with `power: normal` may not change Needle's own files or any extension's (else it could write
-- itself Lua code and be reloaded with full power). While its call runs, saving or editing those is refused.
-- This is a fence against mistakes and simple tricks, not a wall: only a cage (Mask) is a real wall.
local function protected(path)
  if not path then return false end
  local dir = path:match("^(.*)/[^/]*$") or "."
  local real = (nc.real_path(dir) or dir) .. "/"
  for _, root in ipairs { nc.config_dir, nc.data_dir } do
    local r = (nc.real_path(root) or root) .. "/"
    if real:sub(1, #r) == r then return true end
  end
  return false
end
bridge.calling = nil                                     -- the program extension whose call is running now
touch.before("doc.save", function(doc, path)
  local rec = bridge.calling
  if rec and rec.power ~= "full" and protected(path or doc.path) then
    return needle.STOP, nil, "a program extension without power: full can't save into Needle's or an extension's folder"
  end
end)
local function no_edit(doc)
  local rec = bridge.calling
  if rec and rec.power ~= "full" and protected(doc.path) then
    error("a program extension without power: full can't change files in Needle's or an extension's folder", 0)
  end
end
touch.before("doc.insert", no_edit)
touch.before("doc.remove", no_edit)

-- ------------------------------------------------------------------ the calls a program can make
-- bridge.add(name, about, fn(rec, args…) → answers…, needs_full)
function bridge.add(name, about, fn, needs_full)
  bridge.calls[name] = { name = name, about = about, fn = fn, full = needs_full, owner = touch.owner }
end
local function doc() return needle.main.doc end
bridge.add("text", "→ all the words of the page", function() return doc():text() end)
bridge.add("path", "→ the page's file (empty for a new page)", function() return doc().path or "" end)
bridge.add("selection", "→ the selected words", function() return doc():selected_text() end)
bridge.add("cursor", "→ line, column (in bytes)", function() return doc().l, doc().c end)
bridge.add("set_cursor", "<line> <column>: move the cursor", function(_, l, c) doc():set_cursor(tonumber(l) or 1, tonumber(c) or 1) end)
bridge.add("insert", "<words>: type words at the cursor", function(_, t) doc():insert(t or "") end)
bridge.add("replace_all", "<words>: the page becomes these words", function(_, t)
  local d = doc(); d:remove(1, 1, #d.lines, #d.lines[#d.lines] + 1); d:insert(t or "")
end)
bridge.add("open", "<path>: open a file", function(_, p) needle.open(p) end)
bridge.add("save", "save the page", function() local ok, why = doc():save(); if not ok then error(why) end end)
bridge.add("command", "<name> <args…>: run any command", function(_, name, ...) return plain(needle.run(name, ...)) end)
bridge.add("setting", "<name> → its value", function(_, n) return plain(settings.get(n)) end)
bridge.add("set", "<name> <value>: change a setting", function(_, n, v) settings.set(n, v) end)
bridge.add("commands", "→ every command's name", function() return table.unpack(commands.names()) end)
bridge.add("lua", "<code>: run Lua inside Needle → what it returns (needs power: full)", function(rec, code)
  local fn, why = load(code, "=" .. rec.name .. " (bridge)", "t")
  if not fn then error(why) end
  local r = table.pack(fn())
  for i = 1, r.n do r[i] = plain(r[i]) end
  return table.unpack(r, 1, r.n)
end, true)

-- ------------------------------------------------------------------ one line from a program
local handlers = {}
function handlers.say(rec, words) needle.say(words or "") end
function handlers.log(rec, words) journal.add("bridge", rec.name, words or "") end
function handlers.on(rec, point)
  touch.on(point, function(...)
    local args = table.pack(...)
    for i = 1, args.n do args[i] = plain(args[i]) end
    bridge.send(rec, "event", point, table.unpack(args, 1, args.n))
  end)
end
function handlers.command(rec, name, about)
  needle.command(name, about or ("from " .. rec.name), function(...) bridge.send(rec, "run", name, ...) end)
end
function handlers.key(rec, keys, name) needle.key(keys, name) end
function handlers.setting(rec, name, default, about) rec.api.setting(name, default, about) end
function handlers.call(rec, id, what, ...)
  local c = bridge.calls[what]
  if not c then return bridge.send(rec, "reply", id, "error", "no call named \"" .. tostring(what) .. "\"") end
  if c.full and rec.power ~= "full" then
    return bridge.send(rec, "reply", id, "error", "\"" .. what .. "\" needs `power: full` in extension.txt")
  end
  bridge.calling = rec
  local r = table.pack(pcall(c.fn, rec, ...))
  bridge.calling = nil
  if r[1] then bridge.send(rec, "reply", id, "ok", table.unpack(r, 2, r.n))
  else bridge.send(rec, "reply", id, "error", tostring(r[2])) end
end
function handlers.bye(rec)
  rec.status, rec.why = "stopped", "it said bye"
  journal.add("bridge", rec.name, "stopped: it said bye")
  needle.extensions.clean(rec)                         -- its commands and hooks go with it
end

-- ------------------------------------------------------------------ asking a program, and waiting (a little)
-- Some things can't wait for the next tick: a program's `before` or `replace` hook must answer before Needle goes
-- on. Needle sends "ask <id> …" and waits for "answer <id> …", at most bridge.answer_ms (a setting, 300 ms).
-- While it waits, the program's `call`s are answered (so it can ask for the text first); its other lines wait
-- for the next tick. A hook of that same program hit while it's being asked is skipped (no deadlock).
-- No answer in time: Needle goes on the usual way, and the journal says so.
settings.define("bridge.answer_ms", 300, "How long Needle waits for a program extension's before/replace answer (ms).")
local asked = 0
local handle
local function ask(rec, ...)
  if not rec.program or rec.waiting then return nil end
  asked = asked + 1
  local id = tostring(asked)
  bridge.send(rec, "ask", id, ...)
  rec.waiting = id
  local limit = (tonumber(settings.get("bridge.answer_ms")) or 300) / 1000
  local stop_at = nc.time() + limit
  local answer
  while rec.program and nc.time() < stop_at do
    flush(rec)
    local out = rec.program:read()
    if out == nil then break end                       -- it ended
    rec.inbox = rec.inbox .. out
    while not answer do
      local e = rec.inbox:find("\n", 1, true)
      if not e then break end
      local line = rec.inbox:sub(1, e - 1)
      rec.inbox = rec.inbox:sub(e + 1)
      local w = bridge.decode(line)
      if w[1] == "answer" and w[2] == id then answer = table.pack(table.unpack(w, 3))
      elseif w[1] == "call" then handle(rec, line)
      elseif line ~= "" then rec.held[#rec.held + 1] = line end
    end
    if answer then break end
    nc.sleep(0.0005)
  end
  rec.waiting = nil
  if not answer then
    rec.timeouts = (rec.timeouts or 0) + 1
    journal.add("error", rec.name, "didn't answer \"" .. table.concat({ ... }, " ", 1, 2) .. "\" within " .. math.floor(limit * 1000) .. " ms: Needle went on the usual way")
  end
  return answer
end

local function plain_args(...)
  local args = table.pack(...)
  for i = 1, args.n do args[i] = plain(args[i]) end
  return table.unpack(args, 1, args.n)
end

-- before <point>: Needle asks "ask <id> before <point> <args…>"; answer "go" or "stop [answers…]"
function handlers.before(rec, point)
  touch.before(point, function(...)
    local a = ask(rec, "before", point, plain_args(...))
    if a and a[1] == "stop" then return needle.STOP, table.unpack(a, 2, a.n) end
  end)
end
-- replace <point>: Needle asks "ask <id> replace <point> <args…>"; answer "original" (do it the usual way) or
-- "done [answers…]" (it's done; these are the answers)
function handlers.replace(rec, point)
  touch.replace(point, function(original, ...)
    local a = ask(rec, "replace", point, plain_args(...))
    if a and a[1] == "done" then return table.unpack(a, 2, a.n) end
    return original(...)
  end)
end
-- action <name> <about>: a touch point of its own; doing it asks "ask <id> do <name> <args…>", answer "done [answers…]"
function handlers.action(rec, name, about)
  touch.action(name, about or ("from " .. rec.name), function(...)
    local a = ask(rec, "do", name, plain_args(...))
    if a and a[1] == "done" then return table.unpack(a, 2, a.n) end
  end, { args = "(words)", answer = "(words)" })
end
function handlers.signal(rec, name, about) touch.signal(name, about or ("from " .. rec.name), { args = "(words)" }) end
function handlers.emit(rec, name, ...) touch.emit(name, ...) end

-- ------------------------------------------------------------------ panels a program draws
-- panel <name> <side> <size>      a panel docked at left/right/top/bottom (size in pixels; 0 hides it)
-- draw <name> <op> <op> …         what's in it, replacing what was there. Each op is one word (spaces inside):
--     clear <colour>   rect <x> <y> <w> <h> <colour>   text <x> <y> <colour> <words…>
--     picture <x> <y> <w> <h> <path>   pixels <x> <y> <w> <h> <base64 of w×h×4 bytes R G B A>
-- panel-keys <name> <keys…>       keys it wants while it has focus ("up down return")
-- panel-close <name>
-- Needle tells it: panel-size <name> <w> <h> · panel-mouse <name> <down/up/move> <x> <y> <button> <clicks>
--                  panel-wheel <name> <dx> <dy> · panel-text <name> <letters> · panel-key <name> <keys>
-- (x, y are inside the panel: 0, 0 is its top-left corner)
local Panel = needle.View:extend()
Panel.name = "program panel"
local function panel_of(rec, name)
  rec.panels = rec.panels or {}
  return rec.panels[name]
end
function Panel:draw(x, y, w, h)
  if self.w_sent ~= w or self.h_sent ~= h then
    self.w_sent, self.h_sent = w, h
    bridge.send(self.rec, "panel-size", self.pname, w, h)
  end
  nc.rect(x, y, w, h, needle.look.background)
  local font = needle.look.font
  for _, op in ipairs(self.ops or {}) do
    local kind, rest = op:match("^(%S+)%s*(.*)$")
    if kind == "clear" then nc.rect(x, y, w, h, rest ~= "" and rest or needle.look.background)
    elseif kind == "rect" then
      local a, b, c, d, col = rest:match("^(%-?%d+) (%-?%d+) (%d+) (%d+) (%S+)")
      if a then nc.rect(x + a, y + b, tonumber(c), tonumber(d), col) end
    elseif kind == "text" then
      local a, b, col, words = rest:match("^(%-?%d+) (%-?%d+) (%S+) ?(.*)$")
      if a then font:text(words, x + a, y + b, col) end
    elseif kind == "picture" then
      local a, b, c, d, path = rest:match("^(%-?%d+) (%-?%d+) (%d+) (%d+) (.+)$")
      if a then
        local info = nc.info(path)
        local cached = self.pictures[path]
        if info and (not cached or cached.modified ~= info.modified or cached.size ~= info.size) then
          cached = { pic = nc.picture(path), modified = info.modified, size = info.size }
          self.pictures[path] = cached
        end
        if cached and cached.pic then cached.pic:draw(x + a, y + b, tonumber(c), tonumber(d)) end
      end
    elseif kind == "pixels" then
      local a, b, c, d, data = rest:match("^(%-?%d+) (%-?%d+) (%d+) (%d+) (%S+)")
      if a then
        local key = c .. "x" .. d .. ":" .. #data .. ":" .. data:sub(1, 64) .. data:sub(-64)
        if self.pix_key ~= key then
          local ok, pic = pcall(nc.picture_from_pixels, tonumber(c), tonumber(d), nc.from_base64(data))
          self.pix, self.pix_key = ok and pic or nil, key
        end
        if self.pix then self.pix:draw(x + a, y + b) end
      end
    end
  end
end
function Panel:mouse(kind, mx, my, button, clicks)
  bridge.send(self.rec, "panel-mouse", self.pname, kind, mx - self.x, my - self.y, button or 0, clicks or 0)
end
function Panel:wheel(dx, dy) bridge.send(self.rec, "panel-wheel", self.pname, dx, dy) end
function Panel:text(t) bridge.send(self.rec, "panel-text", self.pname, t) end

function handlers.panel(rec, name, side, size)
  local p = panel_of(rec, name)
  if not p then
    p = Panel:new()
    p.rec, p.pname, p.pictures, p.keys = rec, name, {}, {}
    rec.panels[name] = p
  end
  needle.dock(p, side or "right", tonumber(size) or 300)
end
function handlers.draw(rec, name, ...)
  local p = panel_of(rec, name)
  if not p then return journal.add("error", rec.name, "drew on panel \"" .. tostring(name) .. "\" before making it (send: panel " .. tostring(name) .. " right 300)") end
  p.ops = { ... }
  nc.redraw()
end
handlers["panel-keys"] = function(rec, name, ...)
  local p = panel_of(rec, name)
  if p then p.keys = {}; for _, k in ipairs { ... } do p.keys[k] = true end end
end
handlers["panel-close"] = function(rec, name)
  local p = panel_of(rec, name)
  if p then needle.undock(p); rec.panels[name] = nil; if needle.focus == p then needle.views.focus(needle.main) end end
end
-- a focused program panel gets the keys it asked for (and nothing else is done with them)
touch.before("key", function(keys)
  local p = needle.focus
  if getmetatable(p) == Panel and p.keys[keys] and p.rec.program and not needle.views.top() and not needle.line.asking then
    bridge.send(p.rec, "panel-key", p.pname, keys)
    return needle.STOP, true
  end
end)

function handle(rec, line)
  rec.heard = (rec.heard or 0) + 1
  local words = bridge.decode(line)
  local h = handlers[words[1]]
  if not h then
    journal.add("error", rec.name, "sent a line Needle doesn't understand: " .. line:sub(1, 120))
    return
  end
  touch.guard(rec.name, h, rec, table.unpack(words, 2))
end

-- ------------------------------------------------------------------ starting and stopping
function bridge.start(rec)
  local p, why = nc.run({ "sh", "-c", rec.run }, { folder = rec.dir,
    env = { "NEEDLE=1", "NEEDLE_EXTENSION=" .. rec.name, "NEEDLE_PROTOCOL=" .. bridge.PROTOCOL } })
  if not p then return false, "couldn't start `" .. rec.run .. "`: " .. tostring(why) end
  rec.program, rec.inbox, rec.err_inbox, rec.outbox, rec.sent, rec.heard = p, "", "", "", 0, 0
  rec.held, rec.panels, rec.waiting = {}, {}, nil
  bridge.running[rec] = true
  bridge.send(rec, "hello", bridge.PROTOCOL, rec.name)
  return true
end

function bridge.stop(rec, why)
  if not rec.program then return end
  local p = rec.program
  rec.program = nil
  bridge.running[rec] = nil
  p:write(bridge.encode("bye"))                          -- (if it's still listening)
  p:close()                                              -- stops it, and collects it: no zombie
  if why then journal.add("bridge", rec.name, "stopped: " .. why) end
end

-- remove the calls an extension added (it's turned off)
function bridge.remove_owner(owner)
  for name, c in pairs(bridge.calls) do if c.owner == owner then bridge.calls[name] = nil end end
end

-- lines in a buffer → handled; what's left (no line break yet) stays. At most `max` lines now.
local function lines_of(rec, field, each, max, final)
  local buf, n, from = rec[field], 0, 1
  while n < max do
    local e = buf:find("\n", from, true)
    if not e then break end
    local line = buf:sub(from, e - 1)
    from = e + 1
    if line ~= "" then each(line); n = n + 1 end
  end
  buf = buf:sub(from)
  if final and buf ~= "" and n < max then each(buf); buf = "" end   -- its last words, even without a line break
  rec[field] = buf
end

-- every tick: send what waits, read what each program said, and notice programs that ended.
-- At most 500 lines per program per tick, so one that floods can't stall Needle (the rest come next tick).
touch.on("tick", function()
  local now = {}
  for rec in pairs(bridge.running) do now[#now + 1] = rec end   -- (a copy: handlers may start or stop programs)
  for _, rec in ipairs(now) do
    local p = rec.program
    if p then
      flush(rec)
      local alive, code = p:alive()                     -- asked first: what it said before ending is still read
      local out = p:read()
      if out then rec.inbox = rec.inbox .. out end
      local held = rec.held or {}                       -- lines that came while Needle was asking it something
      rec.held = {}
      for _, line in ipairs(held) do if rec.program then handle(rec, line) end end
      lines_of(rec, "inbox", function(line) if rec.program then handle(rec, line) end end, 500, not alive)
      local err = p:read_errors()
      if err then rec.err_inbox = rec.err_inbox .. err end
      lines_of(rec, "err_inbox", function(line) journal.add("says", rec.name, line); rec.last_said = line end, 500, not alive)
      if not alive and rec.program then
        bridge.running[rec] = nil
        rec.program = nil
        if code == 0 then
          rec.status, rec.why = "stopped", "its program ended (exit code 0)"
          journal.add("bridge", rec.name, rec.why)
        else
          local text = "its program ended with exit code " .. code .. (rec.last_said and (": " .. rec.last_said) or "")
          journal.add("error", rec.name, text)
          rec.status, rec.why, rec.error = "failed", text, text
        end
        needle.extensions.clean(rec)
        nc.redraw()
      end
    end
  end
end)

-- ------------------------------------------------------------------ giving Needle the kind "program"
needle.extensions.give_kind("program", {
  about = "a program in any language, started with `run:` and talking through the bridge",
  start = function(rec) return bridge.start(rec) end,
  stop = function(rec) bridge.stop(rec) end,
})
touch.on("extension.off", function(rec) bridge.remove_owner(rec.name) end)   -- calls a Lua extension gave programs
touch.on("bye", function() for rec in pairs(bridge.running) do bridge.stop(rec) end end)
needle.bridge = bridge
ext.cleanup(function()
  for rec in pairs(bridge.running) do bridge.stop(rec, "the bridge was turned off") end
  needle.bridge = nil
end)
