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
--   setting <name> <default> <about> [kind]   a setting, shown as "<extension>.<name>" (better: a `setting:` line
--                                     in extension.txt, so it shows while the program is off; kinds: lua/settings.lua)
--   call <id> <what> <args…>          ask Needle for something → "reply <id> ok <answers…>" or "reply <id> error <why>"
--   before <point>                    Needle asks before it happens: "ask <id> before <point> <args…>"
--                                     → answer <id> go   or   answer <id> stop [answers…]
--   replace <point>                   Needle asks instead of doing it: "ask <id> replace <point> <args…>"
--                                     → answer <id> original   or   answer <id> done [answers…]
--   action <name> <about>             a touch point of its own (doing it asks "ask <id> do <name> <args…>"
--                                     → answer <id> done [answers…]); signal <name> <about>; emit <name> <args…>
--   panel / draw / panel-keys / panel-close    a panel it draws (see "panels a program draws" below)
--   overlay <name> / overlay-close <name>      the same, over the whole window (draw on it the same way)
--   mark <doc> <line> <col> <col> <underline|box|back> <colour>   marks on a document's words, drawn every frame
--   margin <doc> <line> <colour> <words>  ·  marks-clear <doc>     (doc: its path; "" the page shown)
--   line-look <doc> <line> <col> <col> <colour> …   colours for parts of a line, kept until that line changes
--   cursor-look <bar|block|underline|usual> [colour]
-- Any call can work on another open document: call <id> <what> doc=<path> … ("docs" lists them).
-- Tables arrive as one word of their plain fields: "c=3 kind=insert l=2 text=hi" (in text, \s is a space).
--   bye                               I'm done (Needle stops it)
--
-- What Needle sends it:
--   hello <protocol version> <its name>   once, at the start (its environment also has NEEDLE_DATA: a folder of its own)
--   event <point> <args…>                 something it asked to hear about happened
--   run <command> <args…>                 one of its commands was run
--   reply <id> ok|error <…>               the answer to a call
--   setting <name> <value>                one of its settings was changed (its short name, without "<extension>.")
--   ask <id> before|replace|do <point> <args…>   it must answer (within bridge.answer_ms)
--   panel-size / panel-mouse / panel-wheel / panel-text / panel-key   things happening in its panels
--
-- The calls (<what>): see needle.bridge.calls below, or the BRIDGE tab of the extension menu.
-- Lua extensions can add more: needle.bridge.add(name, about, fn [, needs_full_power]).
-- Calls that need `power: full` in extension.txt: lua (run any Lua inside Needle).

-- HOW THIS FILE FITS: a normal Lua extension. At the bottom it calls needle.extensions.give_kind("program"), so
-- from then on extensions.lua hands every "program" extension to bridge.start / bridge.stop. Programs are
-- started with nc.run (programs.c); each tick it reads their lines and acts on them (the `handlers` below).
-- Each running program's state lives on its extension record (rec): rec.program, rec.inbox (bytes read but
-- not yet a whole line), rec.outbox (bytes waiting to be sent), rec.panels, rec.marks, rec.looks ...
local ext = ...
local touch, journal, settings, commands = needle.touch, needle.journal, needle.settings, needle.commands

-- bridge.calls: what a program may ask for with "call". bridge.running: the records whose program runs now.
local bridge = { calls = {}, running = {}, PROTOCOL = 1 }

-- ------------------------------------------------------------------ lines
-- escape(): backslash first (so it isn't doubled again later), then tab -> \t, line break -> \n.
-- unescape(): the reverse: "\x" becomes the letter x, except \t and \n.
-- encode(): words -> one line (escaped, joined by tabs, ending in a line break). decode(): the reverse.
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

-- how a touch point's arguments are sent: a document becomes its path ("(new page)" if it has none); another table
-- becomes its plain fields as one word, "name=value name=value …" (sorted), so a change says what changed:
-- doc.changed → "/x.py" "c=3 kind=insert l=2 text=hi to_c=5 to_l=2"
-- HOW plain() WORKS: turns a Lua value into one word for a program: a document -> its path; another table ->
-- its simple fields "k=v k=v" in A-Z order (spaces inside written \s); nil -> ""; anything else -> tostring.
local function plain(v)
  if type(v) == "table" and v.lines then return v.path or "(new page)" end
  if type(v) == "table" then
    local keys = {}
    for k, x in pairs(v) do
      if type(k) == "string" and (type(x) == "string" or type(x) == "number" or type(x) == "boolean") then keys[#keys + 1] = k end
    end
    table.sort(keys)
    for i, k in ipairs(keys) do   -- (\\ is a backslash, \n a line break, \s a space: read them back in that order)
      keys[i] = k .. "=" .. tostring(v[k]):gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub(" ", "\\s")
    end
    return #keys > 0 and table.concat(keys, " ") or "(table)"
  end
  if v == nil then return "" end
  return tostring(v)
end

-- Lines wait in the program's outbox and go when its pipe has room (tried now, and again every tick).
-- A program that stops reading can't freeze Needle: past 4 MB waiting, it's stopped as stuck.
local OUTBOX_MAX = 4 * 1024 * 1024
-- flush(): sends as much of the outbox as the pipe takes now; the rest stays for the next try.
-- send(): adds a line to the outbox. If over 4 MB is waiting, the program isn't reading: it is failed and cleaned.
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
-- protected(): is the path's folder inside Needle's own folder or the config folder (where extensions live)?
-- The three hooks below use bridge.calling (the program whose call is running now) to refuse a program
-- without power: full saving or editing a document there (it could otherwise rewrite an extension's code).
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
-- add(): registers a call. doc(): the document a call works on (doc=<path> sets target_doc, else the page).
-- doc_named(): finds an open document by its path ("" or "(new page)" = the page shown).
function bridge.add(name, about, fn, needs_full)
  bridge.calls[name] = { name = name, about = about, fn = fn, full = needs_full, owner = touch.owner }
end
-- the document a call works on: the page shown, or the one the call names first with doc=<path> (see "docs")
bridge.target_doc = nil
local function doc() return bridge.target_doc or needle.main.doc end
local function doc_named(name)
  if name == "" or (name == "(new page)" and not needle.main.doc.path) then return needle.main.doc end
  for _, d in ipairs(needle.docs) do if plain(d) == name then return d end end
end
-- THE CALLS: each takes the asking record plus the words after the call's name, and returns answers (words).
-- An error() inside one becomes "reply <id> error <why>" for the program.
bridge.add("docs", "→ every open document (its path, or \"(new page)\"); the page shown first", function()
  local out = { plain(needle.main.doc) }
  for _, d in ipairs(needle.docs) do if d ~= needle.main.doc then out[#out + 1] = plain(d) end end
  return table.unpack(out)
end)
bridge.add("text", "→ all the words of the page", function() return doc():text() end)
bridge.add("path", "→ the page's file (empty for a new page)", function() return doc().path or "" end)
bridge.add("selection", "→ the selected words", function() return doc():selected_text() end)
bridge.add("cursor", "→ line, column (in bytes)", function() return doc().l, doc().c end)
bridge.add("select", "<line> <col> <line> <col>: select from one place to the other", function(_, l1, c1, l2, c2)
  local d = doc()
  d:set_cursor(tonumber(l1) or 1, tonumber(c1) or 1); d:set_cursor(tonumber(l2) or 1, tonumber(c2) or 1, true)
end)
bridge.add("remove", "<line> <col> <line> <col>: delete the words between two places", function(_, l1, c1, l2, c2)
  doc():remove(tonumber(l1) or 1, tonumber(c1) or 1, tonumber(l2) or 1, tonumber(c2) or 1)
end)
bridge.add("measure", "<words> → how wide they are on the page, and a line's height (pixels)", function(_, t)
  return needle.look.font:width(t or ""), needle.views.line_height()
end)
bridge.add("set_cursor", "<line> <column>: move the cursor", function(_, l, c) doc():set_cursor(tonumber(l) or 1, tonumber(c) or 1) end)
bridge.add("insert", "<words>: type words at the cursor", function(_, t) doc():insert(t or "") end)
bridge.add("replace_all", "<words>: the page becomes these words", function(_, t)
  local d = doc()
  d:together(function() d:remove(1, 1, #d.lines, #d.lines[#d.lines] + 1); d:insert(t or "") end)
end)
-- A walled program's calls run inside Needle, outside its wall: so what they reach is held to the same wall.
-- walled(): does this program run inside a bwrap wall? (rec.wall is the description; "no wall..." means not.)
-- inside(): is the path in that folder (after resolving links)?
-- may_read(): a walled program may only open files its wall would let it read: its folders, plus home or
-- everything if extension.txt asked (reads:).
local function walled(rec) return rec.wall and not rec.wall:find("^no wall") end
local function inside(path, dir)
  local r, d = nc.real_path(path), nc.real_path(dir) or dir
  return r ~= nil and (r == d or r:sub(1, #d + 1) == d .. "/")
end
function bridge.may_read(rec, path)
  if not walled(rec) or rec.reads == "everything" then return true end
  if type(path) ~= "string" then return false end
  if inside(path, rec.dir) or inside(path, nc.config_dir .. "/data/" .. rec.name) then return true end
  return rec.reads == "home" and nc.home ~= nil and inside(path, nc.home)
end
bridge.add("open", "<path>: open a file (a walled program: only what its wall lets it read)", function(rec, p)
  if not bridge.may_read(rec, p) then error(tostring(p) .. " is outside " .. rec.name .. "'s wall", 0) end
  needle.open(p)
end)
bridge.add("save", "save the page", function() local ok, why = doc():save(); if not ok then error(why) end end)
bridge.add("command", "<name> <args…>: run a command (a walled program: its own and Needle's, not other extensions')", function(rec, name, ...)
  local c = commands.list[name]
  if walled(rec) and rec.power ~= "full" and c and c.owner ~= rec.name and c.owner ~= "needle" then
    error(name .. " is " .. c.owner .. "'s: a walled program runs only its own commands and Needle's", 0)
  end
  return plain(needle.run(name, ...))
end)
bridge.add("setting", "<name> → its value", function(_, n) return plain(settings.get(n)) end)
bridge.add("set", "<name> <value>: change one of its own settings (error: why it was refused)", function(rec, n, v)
  local s = settings.list[n]                           -- its own only (else it could switch its wall off)
  if rec.power ~= "full" and not (s and s.owner == rec.name) then
    error(tostring(n) .. " isn't " .. rec.name .. "'s setting (a program changes only its own, unless it has power: full)", 0)
  end
  local ok, why = settings.set(n, v)
  if not ok then error(why, 0) end
end)
bridge.add("commands", "→ every command's name", function() return table.unpack(commands.names()) end)
-- A call whose answer comes later (the user has to answer first): the call's function calls bridge.later() and
-- gets a function to reply with when it knows; the program just waits for its reply as usual.
-- HOW A LATE ANSWER WORKS: a call that needs to wait (e.g. for you to answer a question) calls bridge.later()
-- while it runs; that marks the call "deferred" and gives back a reply function, to be called once the answer
-- is known. The `done` flag makes sure only one reply is ever sent.
local LATER = setmetatable({}, { __tostring = function() return "bridge.LATER" end })
function bridge.later()
  local rec, id = bridge.calling, bridge.calling_id
  bridge.deferred = true
  local done = false
  return function(ok, ...)
    if done or not rec.program then return end
    done = true
    bridge.send(rec, "reply", id, ok and "ok" or "error", ...)
  end
end
bridge.add("ask", "<question> [start text] [choices…]: ask on the bottom line → the answer (error \"cancelled\" if they don't); choices are offered as they type", function(_, label, text, ...)
  local reply = bridge.later()
  local choices = { ... }
  needle.ask { label = label or "? ", text = text or "",
    suggest = #choices > 0 and function(t)
      local out = {}
      for _, c in ipairs(choices) do if c:lower():find(t:lower(), 1, true) then out[#out + 1] = c end end
      return out
    end or nil,
    done = function(answer) reply(true, answer) end,
    cancel = function() reply(false, "cancelled") end }
  return LATER
end)
bridge.add("clipboard", "[text]: put text on the clipboard; with none → what's there (reading it needs power: full)", function(rec, t)
  if t ~= nil then nc.clipboard(t); return end
  if rec.power ~= "full" then error("reading the clipboard needs power: full", 0) end
  return nc.clipboard()
end)
bridge.add("focus", "[panel name]: give that panel (or overlay) of its own the keyboard; none → the page", function(rec, name)
  local p = name and name ~= "" and rec.panels and rec.panels[name]
  if name and name ~= "" and not p then error("it has no panel called " .. name, 0) end
  needle.views.focus(p or needle.main)
end)
bridge.add("focused", "→ the name of its panel that has the keyboard, or nothing", function(rec)
  for n, p in pairs(rec.panels or {}) do if needle.focus == p or needle.views.top() == p then return n end end
end)
bridge.add("lua", "<code>: run Lua inside Needle → what it returns (needs power: full)", function(rec, code)
  local fn, why = load(code, "=" .. rec.name .. " (bridge)", "t")
  if not fn then error(why) end
  local r = table.pack(fn())
  for i = 1, r.n do r[i] = plain(r[i]) end
  return table.unpack(r, 1, r.n)
end, true)

-- ------------------------------------------------------------------ one line from a program
-- THE HANDLERS: one function per first word of a line from a program. Each gets the record and the other words.
local handlers = {}
bridge.handlers = handlers                            -- (lua/reference.lua says what each line is)
function handlers.say(rec, words) needle.say(words or "") end
function handlers.log(rec, words) journal.add("bridge", rec.name, words or "") end
-- on: listen to a touch point; each time it happens, send "event <point> <args as words>".
-- command: make a command that, when run, sends "run <name> <args>". key, setting: as in Lua.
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
function handlers.setting(rec, name, default, about, kind) rec.api.setting(name, settings.parse(default or ""), about, kind) end
-- HOW handlers.call() WORKS: unknown call -> error reply (with "did you mean"). Needs power: full and doesn't
-- have it -> error reply. "doc=<path>" as the first word -> that document (must be open). Then run the call
-- protected, with bridge.calling set (the fences above use it), and reset afterwards. If it deferred itself, send
-- nothing now; otherwise reply ok + answers, or error + why.
function handlers.call(rec, id, what, ...)
  local c = bridge.calls[what]
  if not c then
    local names = {}
    for k in pairs(bridge.calls) do names[#names + 1] = k end
    table.sort(names)
    return bridge.send(rec, "reply", id, "error", "no call named \"" .. tostring(what) .. "\"" .. needle.explain.did_you_mean(what, names))
  end
  if c.full and rec.power ~= "full" then
    return bridge.send(rec, "reply", id, "error", "\"" .. what .. "\" needs `power: full` in extension.txt")
  end
  local args = table.pack(...)
  local target                                         -- call <id> <what> doc=<path> …: on that document
  if type(args[1]) == "string" and args[1]:match("^doc=") then
    target = doc_named(args[1]:sub(5))
    if not target then return bridge.send(rec, "reply", id, "error", "no open document " .. args[1]:sub(5)) end
    args = table.pack(table.unpack(args, 2, args.n))
  end
  bridge.calling, bridge.calling_id, bridge.deferred, bridge.target_doc = rec, id, false, target
  local r = table.pack(pcall(c.fn, rec, table.unpack(args, 1, args.n)))
  local later = bridge.deferred
  bridge.calling, bridge.calling_id, bridge.deferred, bridge.target_doc = nil, nil, false, nil
  if r[1] and later then return end                    -- it answers later, through bridge.later()
  if r[1] then bridge.send(rec, "reply", id, "ok", table.unpack(r, 2, r.n))
  else bridge.send(rec, "reply", id, "error", tostring(r[2])) end
end
-- bye: the program says it's done: mark it "stopped" and take away everything it made.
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
-- HOW ask() WORKS (Needle waits for a program's answer):
-- 1. don't ask if it isn't running, is already being asked, or was slow in the last 10 s (just go on).
-- 2. send "ask <id> ...", then loop until the time limit (bridge.answer_ms): send what's waiting, read what came,
--    and look at each whole line: the matching "answer <id>" ends the wait; a "call" is answered right away (so
--    it can ask for the text while deciding); anything else is held for the next tick.
-- 3. no answer in time: count it, don't ask it again for 10 s, and say so in the journal.
-- Returns the answer's words (or nil).
local asked = 0
local handle
local function ask(rec, ...)
  if not rec.program or rec.waiting then return nil end
  if rec.slow_until and nc.time() < rec.slow_until then return nil end   -- it was slow: not asked for a while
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
    rec.slow_until = nc.time() + 10                    -- so a slow program can't make every key wait: 10 s without asking
    journal.add("error", rec.name, "didn't answer \"" .. table.concat({ ... }, " ", 1, 2) .. "\" within " .. math.floor(limit * 1000) ..
      " ms: Needle went on the usual way, and won't ask it for 10 s")
  end
  return answer
end

local function plain_args(...)
  local args = table.pack(...)
  for i = 1, args.n do args[i] = plain(args[i]) end
  return table.unpack(args, 1, args.n)
end

-- a program's answers are words; "true", "false" and "nil" become Lua's (so "stop false why" makes a save fail)
-- answers(): the words from position `from` on, with "true"/"false"/"nil" turned into Lua's values.
local function answers(a, from)
  local n = a.n or #a
  local out = { n = n - from + 1 }
  for i = from, n do
    local w = a[i]
    local v = w
    if w == "true" then v = true elseif w == "false" then v = false elseif w == "nil" then v = nil end
    out[i - from + 1] = v
  end
  return table.unpack(out, 1, out.n)
end

-- before <point>: Needle asks "ask <id> before <point> <args…>"; answer "go" or "stop [answers…]"
-- before/replace/action: put a Lua hook on the point that asks the program each time. before: "stop" stops it.
-- replace: "done" means the program did it (its answers are used); anything else (or no answer) -> the usual way.
function handlers.before(rec, point)
  touch.before(point, function(...)
    local a = ask(rec, "before", point, plain_args(...))
    if a and a[1] == "stop" then return needle.STOP, answers(a, 2) end
  end)
end
-- replace <point>: Needle asks "ask <id> replace <point> <args…>"; answer "original" (do it the usual way) or
-- "done [answers…]" (it's done; these are the answers)
function handlers.replace(rec, point)
  touch.replace(point, function(original, ...)
    local a = ask(rec, "replace", point, plain_args(...))
    if a and a[1] == "done" then return answers(a, 2) end
    return original(...)
  end)
end
-- action <name> <about>: a touch point of its own; doing it asks "ask <id> do <name> <args…>", answer "done [answers…]"
function handlers.action(rec, name, about)
  touch.action(name, about or ("from " .. rec.name), function(...)
    local a = ask(rec, "do", name, plain_args(...))
    if a and a[1] == "done" then return answers(a, 2) end
  end, { args = "(words)", answer = "(words)" })
end
function handlers.signal(rec, name, about) touch.signal(name, about or ("from " .. rec.name), { args = "(words)" }) end
function handlers.emit(rec, name, ...) touch.emit(name, ...) end

-- ------------------------------------------------------------------ panels a program draws
-- panel <name> <side> <size>      a panel docked at left/right/top/bottom (size in pixels; 0 hides it)
-- draw <name> <op> <op> …         what's in it, replacing what was there. Each op is one word (spaces inside):
--     clear <colour>   rect <x> <y> <w> <h> <colour>   text <x> <y> <colour> <words…>
--     picture <x> <y> <w> <h> <path>   pixels <x> <y> <w> <h> <base64 of w×h×4 bytes R G B A>
-- panel-keys <name> <keys…>       keys it wants while it has focus ("up down return"; "*" every key but typing,
--                                 "-ctrl+shift+*" but not those)
-- panel-close <name>
-- Needle tells it: panel-size <name> <w> <h> · panel-mouse <name> <down/up/move> <x> <y> <button> <clicks>
--                  panel-wheel <name> <dx> <dy> · panel-text <name> <letters> · panel-key <name> <keys>
-- (x, y are inside the panel: 0, 0 is its top-left corner)
-- A Panel is a View that draws what a program sent. panel_of(): this program's panel by name (or nil).
local Panel = needle.View:extend()
Panel.name = "program panel"
local function panel_of(rec, name)
  rec.panels = rec.panels or {}
  return rec.panels[name]
end
-- HOW Panel:draw() WORKS: if its size changed since last told, tell the program (panel-size). Paint the background,
-- then each op in order: clear, rect, text, picture (loaded once and kept until the file changes), pixels (base64
-- decoded into a picture, kept until the data changes). Positions are relative to the panel's top-left.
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
-- The panel's mouse/wheel/letters go to the program, with x, y made relative to the panel.
function Panel:mouse(kind, mx, my, button, clicks)
  bridge.send(self.rec, "panel-mouse", self.pname, kind, mx - self.x, my - self.y, button or 0, clicks or 0)
end
function Panel:wheel(dx, dy) bridge.send(self.rec, "panel-wheel", self.pname, dx, dy) end
function Panel:text(t) bridge.send(self.rec, "panel-text", self.pname, t) end

-- panel: make the panel the first time, then dock it (side and size may change each time).
-- draw: replace the panel's ops with the new ones, and forget pictures no longer used.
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
  -- forget pictures it no longer shows (a program that sends a new file each time would fill memory otherwise)
  local used = {}
  for _, op in ipairs(p.ops) do local path = op:match("^picture %-?%d+ %-?%d+ %d+ %d+ (.+)$"); if path then used[path] = true end end
  for path in pairs(p.pictures) do if not used[path] then p.pictures[path] = nil end end
  nc.redraw()
end
-- overlay <name>: the same kind of view, over the whole window (like the menu); overlay-close <name>
-- overlay: the same kind of panel, shown over the whole window. overlay-close: removes it.
function handlers.overlay(rec, name)
  local p = panel_of(rec, name)
  if not p then
    p = Panel:new()
    p.rec, p.pname, p.pictures, p.keys = rec, name, {}, {}
    rec.panels[name] = p
  end
  p.is_overlay = true
  needle.overlay(p)
end
handlers["overlay-close"] = function(rec, name)
  local p = panel_of(rec, name)
  if p then needle.close_overlay(p); rec.panels[name] = nil end
end

-- marks on a document's lines, drawn by Needle every frame (no asking): for linters, spell checkers, highlighters
--   mark <doc> <line> <from col> <to col> <underline|box|back> <colour>   (doc: its path; "" the page shown)
--   margin <doc> <line> <colour> <words>     a word or sign in the margin of that line
--   marks-clear <doc>                        takes away all of this program's marks on it
-- MARKS: each program keeps its own marks per document (by path). each_mark() finds every running program's marks
-- for one line. The two hooks draw them after Needle draws the line (underline, box, or a see-through background)
-- and in the margin.
local function marks_of(rec, d)
  local key = plain(d == "" and needle.main.doc or doc_named(d) or { lines = true, path = d })
  rec.marks = rec.marks or {}
  rec.marks[key] = rec.marks[key] or {}
  return rec.marks[key]
end
function handlers.mark(rec, d, l, c1, c2, how, colour)
  local m = marks_of(rec, d)
  m[#m + 1] = { l = tonumber(l) or 1, c1 = tonumber(c1) or 1, c2 = tonumber(c2) or 1, how = how or "underline", colour = colour or "#ff5050" }
  nc.redraw()
end
function handlers.margin(rec, d, l, colour, ...)
  local m = marks_of(rec, d)
  m[#m + 1] = { l = tonumber(l) or 1, margin = table.concat({ ... }, " "), colour = colour or "#ff5050" }
  nc.redraw()
end
handlers["marks-clear"] = function(rec, d)
  local key = plain(d == "" and needle.main.doc or doc_named(d) or { lines = true, path = d })
  if rec.marks then rec.marks[key] = nil end
  nc.redraw()
end
local function each_mark(doc, l, fn)
  local key = plain(doc)
  for rec in pairs(bridge.running) do
    for _, m in ipairs(rec.marks and rec.marks[key] or {}) do if m.l == l then fn(m) end end
  end
end
touch.after("page.draw_line", function(_, view, doc, l, x, y)
  each_mark(doc, l, function(m)
    if m.margin then return end
    local x1, x2 = view:x_of(l, m.c1), view:x_of(l, math.max(m.c1 + 1, m.c2))
    local lh = view:line_h()
    if m.how == "back" then nc.rect(x + x1, y, x2 - x1, lh, m.colour .. (#m.colour == 7 and "40" or ""))
    elseif m.how == "box" then
      nc.rect(x + x1, y, x2 - x1, 1, m.colour); nc.rect(x + x1, y + lh - 1, x2 - x1, 1, m.colour)
      nc.rect(x + x1, y, 1, lh, m.colour); nc.rect(x + x2 - 1, y, 1, lh, m.colour)
    else nc.rect(x + x1, y + lh - 2, x2 - x1, 2, m.colour) end
  end)
end)
touch.after("page.draw_margin", function(_, view, doc, l, x, y, w)
  each_mark(doc, l, function(m) if m.margin then needle.look.font:text(m.margin, x + 2, y, m.colour) end end)
end)

-- How a line looks, sent once and kept: Needle draws it every frame without asking, until that line's words
-- change (then it's drawn the usual way again, until the program sends a new look).
--   line-look <doc> <line> <from col> <to col> <colour> [<from> <to> <colour> …]   colours for parts of the line
--   cursor-look <bar|block|underline|usual> [colour]                                 how the cursor looks
-- LINE LOOKS: a program sends colours for parts of a line; it is kept together with the line's text at that moment.
-- While the line's text is unchanged, the replace hook below draws the line, then repaints those parts in colour.
-- Once the line is edited, it's drawn the usual way until the program sends a new look.
local function looks_of(rec, d)
  local key = plain(d == "" and needle.main.doc or doc_named(d) or { lines = true, path = d })
  rec.looks = rec.looks or {}
  rec.looks[key] = rec.looks[key] or {}
  return rec.looks[key], d == "" and needle.main.doc or doc_named(d)
end
handlers["line-look"] = function(rec, d, l, ...)
  local looks, document = looks_of(rec, d)
  l = tonumber(l) or 1
  local parts, a = {}, { ... }
  for i = 1, #a - 2, 3 do parts[#parts + 1] = { tonumber(a[i]) or 1, tonumber(a[i + 1]) or 1, a[i + 2] } end
  looks[l] = { text = document and document.lines[l], parts = parts }
  nc.redraw()
end
handlers["cursor-look"] = function(rec, shape, colour)
  rec.cursor = shape ~= "usual" and { shape = shape, colour = colour } or nil
  nc.redraw()
end
touch.replace("page.draw_line", function(original, view, doc, l, x, y)
  local key = plain(doc)
  for rec in pairs(bridge.running) do
    local look = rec.looks and rec.looks[key] and rec.looks[key][l]
    if look and look.text == doc.lines[l] then          -- (the line changed since: drawn the usual way)
      original(view, doc, l, x, y)                       -- the words, then the coloured parts over them
      local font, line = needle.look.font, doc.lines[l]
      for _, p in ipairs(look.parts) do
        local c1, c2 = math.max(1, p[1]), math.min(#line + 1, p[2])
        if c2 > c1 then
          local x1, x2 = view:x_of(l, c1), view:x_of(l, c2)
          nc.rect(x + x1, y, x2 - x1, view:line_h(), needle.look.background)
          font:text(needle.DocView.expand(line:sub(c1, c2 - 1)), x + x1, y, p[3])
        end
      end
      return
    end
  end
  return original(view, doc, l, x, y)
end)
-- cursor-look: the first running program that set a cursor shape decides how it's drawn (block, underline, bar).
touch.replace("page.draw_cursor", function(original, view, doc, x, y, h)
  for rec in pairs(bridge.running) do
    local c = rec.cursor
    if c then
      local colour = c.colour or needle.look.cursor
      local w = needle.look.font:width("M")
      if c.shape == "block" then nc.rect(x, y, w, h, colour .. ((#colour == 7) and "99" or ""))
      elseif c.shape == "underline" then nc.rect(x, y + h - 2, w, 2, colour)
      else nc.rect(x, y, 2, h, colour) end
      return
    end
  end
  return original(view, doc, x, y, h)
end)

-- panel-keys: which keys the panel wants ("*" = all keys that aren't typing; "-x" = leave x to Needle).
-- panel-close: undock it and give the keyboard back to the page if it had it.
handlers["panel-keys"] = function(rec, name, ...)
  local p = panel_of(rec, name)
  if p then
    p.keys, p.not_keys = {}, {}
    for _, k in ipairs { ... } do
      if k:sub(1, 1) == "-" and #k > 1 then p.not_keys[#p.not_keys + 1] = k:sub(2) else p.keys[k] = true end
    end
  end
end
handlers["panel-close"] = function(rec, name)
  local p = panel_of(rec, name)
  if p then needle.undock(p); rec.panels[name] = nil; if needle.focus == p then needle.views.focus(needle.main) end end
end
-- a focused program panel gets the keys it asked for (and nothing else is done with them). "*" = every key
-- that isn't typing a letter (those come as panel-text), except the ones Needle keeps (Ctrl+Shift+Escape),
-- keys bound to the program's own commands (so its own "leave" key still works), and ones it leaves to
-- Needle with a "-": "-ctrl+," or "-ctrl+shift+*" (every key that starts so). Keys named exactly always win.
-- HOW not_for_panel() WORKS (with "*"): a key is NOT sent to the panel if it is excluded with "-", if it is a typed
-- letter or space (those arrive as panel-text), or if it is bound to one of the program's own commands.
local function not_for_panel(keys, p)
  for _, n in ipairs(p.not_keys or {}) do                -- "-ctrl+," leaves that key to Needle; "-ctrl+shift+*" all of them
    if n == keys or (n:sub(-1) == "*" and keys:sub(1, #n - 1) == n:sub(1, -2)) then return true end
  end
  local rec = p.rec
  local k = keys:gsub("^shift%+", "")
  if k == "space" or (utf8.len(k) == 1 and k ~= " ") then return true end   -- typing: it comes as panel-text
  for _, b in ipairs(commands.keys[keys] or {}) do
    local c = commands.list[b.command]
    if c and c.owner == rec.name then return true end    -- its own command's key: the command runs
  end
  return false
end
-- Before Needle handles a key: if a program panel has the keyboard (or a program overlay is on top), nothing is
-- being asked, and the panel wants this key, send it to the program and STOP Needle from using it.
touch.before("key", function(keys)
  local p = needle.focus
  local top = needle.views.top()
  if top and getmetatable(top) == Panel then p = top end   -- a program's overlay has the keys while it's open
  if getmetatable(p) == Panel and (p.keys[keys] or (p.keys["*"] and not not_for_panel(keys, p))) and p.rec.program and (top == nil or top == p) and not needle.line.asking then
    bridge.send(p.rec, "panel-key", p.pname, keys)
    return needle.STOP, true
  end
end)

-- handle(): one line from a program: count it, split it, find the handler for its first word (unknown -> journal
-- with a hint), and run it guarded AS the program's extension (so what it makes is owned by it).
function handle(rec, line)
  rec.heard = (rec.heard or 0) + 1
  local words = bridge.decode(line)
  local h = handlers[words[1]]
  if not h then
    local kinds = {}
    for k in pairs(handlers) do kinds[#kinds + 1] = k end
    table.sort(kinds)
    journal.add("error", rec.name, "sent a line Needle doesn't understand: " .. line:sub(1, 120) ..
      needle.explain.did_you_mean(words[1], kinds))
    return
  end
  touch.guard(rec.name, h, rec, table.unpack(words, 2))
end

-- ------------------------------------------------------------------ starting and stopping
-- The wall: with bubblewrap (bwrap) installed, a program runs where it sees only the system's programs and
-- libraries (read-only), its own folder and its data folder, an empty /tmp, and no network. extension.txt can
-- ask for more: `network: yes`, `reads: home` (your home folder, read-only) or `reads: everything` (read-only).
-- Setting bridge.wall: auto (a wall when bwrap is there), on (never start a program without one), off.
-- have_bwrap(): asks the shell whether the bwrap program exists.
local function have_bwrap() return os.execute("command -v bwrap >/dev/null 2>&1") == true end
-- HOW wall_for() WORKS: returns (bwrap's words, description), or (nil, why: run without a wall), or (false, why:
-- refuse to run). bridge.wall=off -> no wall. wall: no -> no wall, unless bridge.wall=on (refuse). No bwrap -> no
-- wall, unless bridge.wall=on (refuse). Otherwise build bwrap's words: everything private, no environment, a fresh
-- /proc /dev /tmp; system folders read-only (or all files / home if asked); its own folder read-only; its data
-- folder writable; the SDK; needle itself for walled Lua; network only if asked; a few variables; then "--".
function bridge.wall_for(rec)
  local mode = tostring(settings.get("bridge.wall") or "auto")
  if mode == "off" then return nil, "no wall (bridge.wall is off)" end
  if rec.no_wall then
    if mode == "on" then return false, "it asks for no wall (wall: no), and bridge.wall is on" end
    return nil, "no wall: it asked for none (wall: no, power: full) and you allowed it; it runs as you"
  end
  if not have_bwrap() then
    if mode == "on" then return false, "bridge.wall is on, but bubblewrap (bwrap) isn't installed" end
    return nil, "no wall: install bubblewrap (bwrap) for one"
  end
  local data = nc.config_dir .. "/data/" .. rec.name
  -- --clearenv: it gets only the environment below (no tokens or keys from yours); --new-session: no way to
  -- type into the terminal Needle started from
  local argv = { "bwrap", "--die-with-parent", "--new-session", "--unshare-all", "--clearenv",
                 "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp" }
  local function add(...) for _, x in ipairs { ... } do argv[#argv + 1] = x end end
  if rec.reads == "everything" then add("--ro-bind", "/", "/")
  else
    for _, d in ipairs { "/usr", "/bin", "/sbin", "/lib", "/lib32", "/lib64", "/etc", "/opt", "/nix", "/run/current-system" } do
      if nc.info(d) then add("--ro-bind", d, d) end
    end
    if rec.reads == "home" and nc.home then add("--ro-bind", nc.home, nc.home) end
  end
  add("--tmpfs", "/tmp")                                 -- (after the binds: an empty /tmp even with reads: everything)
  -- its own folder: read-only (its code and extension.txt can't be changed from inside, so it can't give itself
  -- more power); it writes in its data folder
  add("--ro-bind", rec.dir, rec.dir, "--bind", data, data)
  if nc.info(nc.data_dir .. "/sdk") then add("--ro-bind", nc.data_dir .. "/sdk", nc.data_dir .. "/sdk") end   -- the helpers
  if rec.walled_lua then local bin = needle.extensions.needle_binary(); add("--ro-bind", bin, bin) end   -- needle --host
  if rec.network == "yes" then add("--share-net") end
  add("--setenv", "HOME", data, "--setenv", "PATH", os.getenv("PATH") or "/usr/bin:/bin",
      "--setenv", "LANG", os.getenv("LANG") or "C.UTF-8")
  if rec.network == "yes" then                          -- (a proxy, if yours goes through one)
    for _, v in ipairs { "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy", "SSL_CERT_FILE", "CURL_CA_BUNDLE" } do
      if os.getenv(v) then add("--setenv", v, os.getenv(v)) end
    end
  end
  add("--chdir", rec.dir, "--")
  local what = "a wall: sees " .. (rec.reads == "everything" and "every file (read-only)" or rec.reads == "home" and "your home (read-only)" or "only its own folders") ..
    ", writes only its data folder, network " .. (rec.network == "yes" and "yes" or "no") .. ", none of your environment"
  return argv, what
end

-- HOW start() WORKS: reset its restart count (unless this IS a restart) -> make its data folder -> decide the wall
-- (false = refuse) -> the environment it gets (NEEDLE_* and the SDK paths) -> with a wall: bwrap's words, the
-- environment as --setenv (bwrap clears the rest), then "--" -> then `sh -c <run line>` -> start it, set up
-- its inbox/outbox/panels, mark it running, and send "hello".
function bridge.start(rec)
  if not rec.restarting then rec.restarts = 0 end       -- you turned it on: it gets its starts again back
  nc.make_folder(nc.config_dir .. "/data"); nc.make_folder(nc.config_dir .. "/data/" .. rec.name)
  local wall, what = bridge.wall_for(rec)
  if wall == false then return false, what end
  rec.wall = what
  local env = { "NEEDLE=1", "NEEDLE_EXTENSION=" .. rec.name, "NEEDLE_PROTOCOL=" .. bridge.PROTOCOL,
                "NEEDLE_DATA=" .. nc.config_dir .. "/data/" .. rec.name,      -- a folder of its own, for what it keeps
                "NEEDLE_SDK=" .. nc.data_dir .. "/sdk",                         -- the helper libraries (sdk/python/needle.py …)
                "PYTHONPATH=" .. nc.data_dir .. "/sdk/python",
                "LUA_PATH=" .. nc.data_dir .. "/sdk/lua/?.lua;;" }
  local argv = {}
  if wall then                                          -- inside a wall its environment is only these (--clearenv)
    local cut = #wall                                   -- (they go before the "--" that ends bwrap's own words)
    for i = 1, cut - 1 do argv[#argv + 1] = wall[i] end
    for _, e in ipairs(env) do local k, v = e:match("^([^=]+)=(.*)$"); argv[#argv + 1] = "--setenv"; argv[#argv + 1] = k; argv[#argv + 1] = v end
    argv[#argv + 1] = "--"
  end
  for _, x in ipairs { "sh", "-c", rec.run } do argv[#argv + 1] = x end
  journal.add("bridge", rec.name, "starting: " .. what)
  local p, why = nc.run(argv, { folder = rec.dir, env = env })
  if not p then return false, "couldn't start `" .. rec.run .. "`: " .. tostring(why) end
  rec.program, rec.inbox, rec.err_inbox, rec.outbox, rec.sent, rec.heard = p, "", "", "", 0, 0
  rec.held, rec.panels, rec.waiting = {}, {}, nil
  bridge.running[rec] = true
  bridge.send(rec, "hello", bridge.PROTOCOL, rec.name)
  return true
end

-- stop(): forget the program first (so nothing else uses it), say "bye", then close it (stops and collects it).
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
-- remove_owner(): calls a Lua extension added go when that extension goes off.
function bridge.remove_owner(owner)
  for name, c in pairs(bridge.calls) do if c.owner == owner then bridge.calls[name] = nil end end
end

-- lines in a buffer → handled; what's left (no line break yet) stays. At most `max` lines now.
-- The lines are taken out of the buffer before any is handled: a handler that asks the same program something
-- reads the buffer again, and must find only what came after (never a line handled twice).
-- lines_of(): cut up to `max` whole lines off the front of a buffer; with `final` (the program ended), also the
-- last unfinished words. The buffer is updated BEFORE any line is handled (see the note above).
local function lines_of(rec, field, each, max, final)
  local buf, from, take = rec[field], 1, {}
  while #take < max do
    local e = buf:find("\n", from, true)
    if not e then break end
    local line = buf:sub(from, e - 1)
    from = e + 1
    if line ~= "" then take[#take + 1] = line end
  end
  buf = buf:sub(from)
  if final and buf ~= "" and #take < max then take[#take + 1] = buf; buf = "" end   -- its last words, even without a line break
  rec[field] = buf
  for _, line in ipairs(take) do each(line) end
end

-- every tick: send what waits, read what each program said, and notice programs that ended.
-- At most 500 lines per program per tick, so one that floods can't stall Needle (the rest come next tick).
-- HOW THE TICK WORKS, per running program: send what waits -> ask if it's alive (first, so its last words are
-- still read) -> read its output -> handle lines held during an ask, then up to 500 new lines -> its error
-- output goes to the journal line by line -> if it ended: exit code 0 = "stopped"; otherwise "failed", and if it
-- has restarts left (bridge.restarts), reload it after 1 s. Either way, clean away what it made.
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
          -- it crashed: start it again, a few times (each in the journal); then it stays failed
          rec.restarts = (rec.restarts or 0) + 1
          local most = tonumber(settings.get("bridge.restarts")) or 3
          if rec.restarts <= most then
            journal.add("bridge", rec.name, "starting it again (" .. rec.restarts .. " of " .. most .. ")")
            needle.later(1, function()
              if rec.status ~= "failed" then return end
              rec.restarting = true                     -- (so its count of starts again isn't reset)
              needle.extensions.reload(rec.name)
              rec.restarting = nil
            end)
          else
            rec.why = text .. " (started again " .. most .. " times; it keeps failing)"
          end
        end
        needle.extensions.clean(rec)
        nc.redraw()
      end
    end
  end
end)

-- ------------------------------------------------------------------ giving Needle the kind "program"
-- From here on, extensions with kind "program" are started/stopped by the bridge. A program without power: full
-- may not replace Needle's core points (this check is removed when the bridge goes off).
needle.extensions.give_kind("program", {
  about = "a program in any language, started with `run:` and talking through the bridge",
  start = function(rec) return bridge.start(rec) end,
  stop = function(rec) bridge.stop(rec) end,
})
-- a program without power: full may watch and stop Needle's core points, not replace them
local function program_may_hook(owner, point, how)
  local rec = needle.extensions.by_name[owner]
  if rec and rec.kind == "program" and rec.power ~= "full" and how == "replace" and touch.CORE[point] then
    return owner .. " is a program without power: full, so it can't replace " .. point
  end
end
table.insert(touch.may_hook, program_may_hook)
ext.cleanup(function()
  for i = #touch.may_hook, 1, -1 do if touch.may_hook[i] == program_may_hook then table.remove(touch.may_hook, i) end end
end)

-- a program hears at once when one of its own settings changes
-- A program hears when one of ITS settings ("<name>.x") changes, as "setting x <value>". When the bridge goes off
-- or Needle ends, every program is stopped.
touch.on("setting.changed", function(name, value)
  for rec in pairs(bridge.running) do
    local short = name:sub(#rec.name + 2)
    if name:sub(1, #rec.name + 1) == rec.name .. "." and short ~= "" then bridge.send(rec, "setting", short, plain(value)) end
  end
end)
touch.on("extension.off", function(rec) bridge.remove_owner(rec.name) end)   -- calls a Lua extension gave programs
touch.on("bye", function() for rec in pairs(bridge.running) do bridge.stop(rec) end end)
needle.bridge = bridge
ext.cleanup(function()
  for rec in pairs(bridge.running) do bridge.stop(rec, "the bridge was turned off") end
  needle.bridge = nil
end)
