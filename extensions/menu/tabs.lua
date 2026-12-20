-- tabs.lua: the extension menu's five tabs. Each tab is a table:
--   title          its name on top
--   items()        the list on the left
--   label(item)    → the words for one item in the list, and a mark on its right
--   details(item)  → the lines on the right: { {text = "…", style = "title" | "head" | "text" | "dim" | "bad" | "code"}, … }
--   keys           the hint at the bottom
--   enter(item, menu)   what Enter (or a double click) does
--   actions        more keys: { {name=, key=, about=, fn = function(item, menu) end}, … }

-- HOW THIS FILE FITS: init.lua loads this with loadfile and gets back `tabs` (a list of 5 tab tables). init.lua does all
-- the drawing and keys; each tab here only answers "what's in the list" and "what to show about one item".
-- T()/add(): make one detail line {text, style} / add it to a list. when(): a time as hh:mm:ss.
local ext = ...
local tabs = {}

local function T(text, style) return { text = text, style = style } end
local function add(list, text, style) list[#list + 1] = T(text, style) end
local function when(t) return os.date("%H:%M:%S", t) end

-- open a file on the page, at a line ("/path/init.lua:12" or a path and a number)
-- open_at(): "path:line" (or just a path) -> open the file and put the cursor on that line, then close the menu.
-- Only full paths (starting with "/") are opened, because a short name could be any file.
local function open_at(where, menu)
  if not where then return end
  local path, line = where:match("^(.-):(%d+)$")
  path = path or where
  if path:sub(1, 1) ~= "/" then return needle.say("I don't know where " .. path .. " is") end
  needle.open(path)
  if line then needle.main.doc:set_cursor(tonumber(line), 1); needle.main:show_cursor() end
  menu.close()
end
tabs.open_at = open_at

local STATUS = { on = "on", off = "off", failed = "FAILED", waiting = "waiting", stopped = "stopped" }

-- ================================================================== 1 EXTENSIONS
-- TAB 1 EXTENSIONS: items = every extension; label = its name and status (+ error count).
local E = { title = "EXTENSIONS", keys = "Space on/off · R reload · Enter edit its code · F edit extension.txt · J its journal" }

function E.items() return needle.extensions.list end
function E.label(r)
  local n = r.runtime_errors or 0
  return r.name, (STATUS[r.status] or r.status) .. (n > 0 and (" · " .. n .. (n == 1 and " error" or " errors")) or "")
end

-- HOW E.details() WORKS: builds the right side, top to bottom: name and status, about; if failed, why (in the loud
-- style), where, and the traceback lines that are the extension's own (Needle's own loading lines are left out); else
-- why it isn't on; errors since it loaded; non-fatal mistakes in extension.txt; what it is (kind, where from, folder,
-- version, power, load time); kinds it gives; what it needs (each with its status) and who needs it; every hook with
-- how often it ran/failed; its commands and keys; its timers, watches, glass, docks, keys taken away; its settings.
function E.details(r)
  local d = {}
  add(d, r.name .. "   " .. (STATUS[r.status] or r.status):upper(), "title")
  add(d, r.about or "(its extension.txt has no `about:` line)", r.about and "text" or "dim")
  add(d, "")
  if r.status == "failed" then
    add(d, "WHY IT FAILED", "head")
    add(d, r.error or r.why or "?", "bad")
    if r.where then add(d, "at " .. r.where .. "   (Enter opens it there)", "dim") end
    if r.trace then
      add(d, "how it got there (the traceback):", "dim")
      for line in r.trace:gmatch("[^\n]+") do          -- only the extension's own lines, not Needle's loading machinery
        line = line:match("^%s*(.-)$")
        if line ~= "stack traceback:" and not line:find(nc.data_dir .. "/lua/", 1, true) and not line:find("[C]: in function 'xpcall'", 1, true) then
          add(d, line, "code")
        end
      end
    end
    add(d, "")
  elseif r.status ~= "on" and r.why then
    add(d, "WHY IT ISN'T ON", "head"); add(d, r.why); add(d, "")
  end
  if (r.runtime_errors or 0) > 0 and r.last_error then
    add(d, "ERRORS SINCE IT LOADED: " .. r.runtime_errors, "head")
    add(d, r.last_error.text .. (r.last_error.where and ("   (" .. r.last_error.where .. ")") or ""), "bad")
    add(d, "It keeps running: Needle skips the part that failed. J shows every one.", "dim"); add(d, "")
  end
  local problems = {}
  for _, p in ipairs(r.problems or {}) do if not p.fatal then problems[#problems + 1] = p end end
  if #problems > 0 then
    add(d, "MISTAKES IN extension.txt", "head")
    for _, p in ipairs(problems) do add(d, p.text .. (p.where and ("   (" .. p.where .. ")") or "")) end
    add(d, "")
  end

  add(d, "WHAT IT IS", "head")
  if r.kind == "lua" then add(d, "Lua, running inside Needle: " .. (r.run or "init.lua"))
  else
    local k = needle.extensions.kinds[r.kind]
    add(d, "kind " .. tostring(r.kind or "unknown") .. " (given by " .. (k and k.owner or "nobody right now") .. "): " .. tostring(r.run))
  end
  add(d, "from: " .. r.origin .. (r.replaces and " (replaces the one that comes with Needle)" or ""))
  add(d, "folder: " .. r.dir, "dim")
  if r.version or r.author then add(d, "version " .. (r.version or "?") .. (r.author and (" · by " .. r.author) or ""), "dim") end
  if r.power == "full" then add(d, "power: full (through the bridge it may run any Lua inside Needle)") end
  if r.power == "limited" then add(d, "power: limited (its own folder only, no programs, can't reach other extensions)") end
  if r.load_ms then add(d, "loaded in " .. r.load_ms .. " ms at " .. when(r.loaded_at), "dim") end
  add(d, "")

  for kname, k in pairs(needle.extensions.kinds) do
    if k.owner == r.name then add(d, "GIVES THE KIND \"" .. kname .. "\"", "head"); add(d, k.about); add(d, "") end
  end
  add(d, "WHAT IT NEEDS", "head")
  if #r.needs == 0 then add(d, "nothing but Needle", "dim") end
  for _, n in ipairs(r.needs) do
    local dep = needle.extensions.by_name[n]
    add(d, n .. ": " .. (dep and (STATUS[dep.status] or dep.status) or "NOT INSTALLED"), (dep and dep.status == "on") and "text" or "bad")
  end
  local by = needle.extensions.needed_by(r.name)
  if #by > 0 then
    local names = {}
    for _, b in ipairs(by) do names[#names + 1] = b.name end
    add(d, "needed by: " .. table.concat(names, ", "), "dim")
  end
  add(d, "")

  local hooks = needle.touch.hooks_of(r.name)
  add(d, "WHAT IT TOUCHES (" .. #hooks .. ")", "head")
  if #hooks == 0 then add(d, r.status == "on" and "no touch points" or "nothing while it isn't on", "dim") end
  for _, h in ipairs(hooks) do
    add(d, h.how .. "  " .. h.point .. "   ran " .. h.calls .. "×" .. (h.fails > 0 and (", failed " .. h.fails .. "×") or ""), h.fails > 0 and "bad" or "text")
  end
  add(d, "")

  local cmds = needle.commands.of(r.name)
  if #cmds > 0 then
    add(d, "ITS COMMANDS (" .. #cmds .. ")", "head")
    for _, c in ipairs(cmds) do
      local k = needle.commands.keys_for(c.name)
      add(d, c.name .. (k ~= "" and ("   [" .. k .. "]") or "") .. "  " .. c.about)
    end
    add(d, "")
  end
  local sv = needle.services.of(r.name)
  local hidden = {}
  for _, h in ipairs(needle.commands.hidden) do if h.owner == r.name then hidden[#hidden + 1] = h.keys .. (h.command and (" from " .. h.command) or "") end end
  local docks = 0
  for _, dk in ipairs(needle.views.docks) do if dk.owner == r.name or dk.view.owner == r.name then docks = docks + 1 end end
  if sv.timers > 0 or #sv.watches > 0 or sv.glass or sv.animating or #hidden > 0 or docks > 0 then
    add(d, "WHAT ELSE IT HAS", "head")
    if sv.timers > 0 then add(d, sv.timers .. " timer(s) running") end
    for _, w in ipairs(sv.watches) do add(d, "watching " .. w) end
    if sv.glass then add(d, "a layer of the glass") end
    if sv.animating then add(d, "asks for a frame every frame (animating)") end
    if docks > 0 then add(d, docks .. " docked panel(s)") end
    for _, h in ipairs(hidden) do add(d, "took the key " .. h .. " away") end
    add(d, "(all of it goes when it's turned off)", "dim")
    add(d, "")
  end
  local sets = needle.settings.of(r.name)
  if #sets > 0 then
    add(d, "ITS SETTINGS", "head")
    for _, s in ipairs(sets) do add(d, s.name .. " = " .. tostring(needle.setting(s.name)) .. "   " .. s.about) end
    add(d, "(change them in settings, Ctrl+,  or in " .. nc.config_dir .. "/settings.txt)", "dim")
    add(d, "")
  end
  if r.kind == "program" then
    add(d, "THE BRIDGE", "head")
    add(d, r.program and ("running · Needle sent " .. (r.sent or 0) .. " lines, heard " .. (r.heard or 0)) or "not running", "text")
    if r.last_said then add(d, "it last said (on its error output): " .. r.last_said, "dim") end
    add(d, "")
  end
  local j = needle.journal.of(r.name)
  if #j > 0 then
    add(d, "LAST IN THE JOURNAL", "head")
    for i = math.max(1, #j - 5), #j do add(d, when(j[i].time) .. "  " .. j[i].kind .. "  " .. j[i].text, j[i].kind == "error" and "bad" or "dim") end
  end
  return d
end

-- E.enter(): Enter on a failed extension opens the failing line; otherwise its code (Lua) or its extension.txt.
-- E.actions: Space turns it on/off (not the menu itself, or you'd lose the menu), R reloads, F opens extension.txt,
-- J shows only its journal entries.
local function edit(path, menu) needle.open(path); menu.close() end
function E.enter(r, menu)
  if r.status == "failed" and r.where and r.where:match(":%d+$") and r.where:sub(1, 1) == "/" then return open_at(r.where, menu) end
  if r.kind == "lua" then edit(r.dir .. "/" .. (r.run or "init.lua"), menu)
  else edit(r.dir .. "/extension.txt", menu) end
end
E.actions = {
  { name = "switch", key = "space", about = "Turns the chosen extension on or off.", fn = function(r)
      if r.name == ext.name then return needle.say("This is the menu itself: turn it off with `needle --safe` or extensions-off.txt") end
      if r.status == "on" then needle.extensions.turn_off(r.name); needle.say(r.name .. " is off")
      else
        local on = needle.extensions.turn_on(r.name)
        needle.say(on and (r.name .. " is on") or (r.name .. " didn't turn on: " .. tostring(r.why)), 6)
      end
    end },
  { name = "reload", key = "r", about = "Reads the chosen extension again and reloads it.", fn = function(r)
      local on = needle.extensions.reload(r.name)
      needle.say(on and ("Reloaded " .. r.name) or (r.name .. ": " .. r.status .. ", " .. tostring(r.why)), 6)
    end },
  { name = "edit-about", key = "f", about = "Opens the chosen extension's extension.txt.", fn = function(r, menu) edit(r.dir .. "/extension.txt", menu) end },
  { name = "its-journal", key = "j", about = "Shows only the chosen extension in JOURNAL.", fn = function(r, menu)
      tabs.journal_filter = r.name
      menu.go("JOURNAL")
    end },
}
tabs[1] = E

-- ================================================================== 2 TOUCH POINTS
-- TAB 2 TOUCH POINTS: every touch point A-Z; the mark counts how many extensions' hooks are on it (Needle's own
-- hooks don't count). Details: what it is, its arguments/answer, and every hook on it.
local P = { title = "TOUCH POINTS", keys = "Every place an extension can change Needle. The number: how many extensions hook it." }

function P.items()
  local out = {}
  for _, n in ipairs(needle.touch.names()) do out[#out + 1] = needle.touch.points[n] end
  return out
end
local function hooks_of(p)
  local n = 0
  for _, how in ipairs { "before", "replace", "after", "on" } do
    for _, h in ipairs(p[how]) do if h.owner ~= "needle" then n = n + 1 end end
  end
  return n
end
function P.label(p)
  local n = hooks_of(p)
  return p.name, (p.kind == "action" and "action" or p.kind == "signal" and "signal" or "?") .. (n > 0 and ("  " .. n) or "")
end

-- names to use in example code: "doc, l1, c1 (…)" → "doc, l1, c1"
local function arg_names(p)
  local names = {}
  for a in tostring(p.args or ""):gsub("%b()", ""):gmatch("[^,]+") do
    local w = a:match("[%a_][%w_]*")
    if w and w ~= "nil" then names[#names + 1] = w end
  end
  return table.concat(names, ", ")
end

function P.details(p)
  local d = {}
  add(d, p.name, "title")
  add(d, p.about ~= "" and p.about or "Nobody has defined this point yet: an extension hooked it before the one that makes it loaded (or that one is off).", p.about ~= "" and "text" or "bad")
  add(d, "")
  add(d, "WHAT IT IS", "head")
  add(d, p.kind == "action" and "an action: Needle does something here, and hooks can run before, after or instead"
       or p.kind == "signal" and "a signal: news that something happened; hooks listen" or "not defined yet")
  add(d, "made by: " .. tostring(p.owner or "?"), "dim")
  if p.args then add(d, "it's given: " .. p.args) end
  if p.answer then add(d, "it answers: " .. p.answer) end
  add(d, "happened " .. p.calls .. " times since Needle started", "dim")
  add(d, "")
  local any = false
  for _, how in ipairs { "before", "replace", "after", "on" } do
    if #p[how] > 0 then
      any = true
      add(d, (how == "replace" and "REPLACED BY (the last one runs first, and decides whether the others run)" or how:upper()), "head")
      for i = #p[how], 1, -1 do
        local h = p[how][i]
        add(d, h.owner .. "   ran " .. h.calls .. "×" .. (h.fails > 0 and (", failed " .. h.fails .. "×: " .. tostring(h.last_error)) or ""), h.fails > 0 and "bad" or "text")
      end
    end
  end
  if not any then add(d, "No hooks yet: Needle does it the usual way.", "dim") end
  add(d, "")
  add(d, "HOW TO HOOK IT", "head")
  local a = arg_names(p)
  local sep = a ~= "" and ", " or ""
  if p.kind ~= "signal" then
    add(d, "-- run first (return needle.STOP to stop it there):", "dim")
    add(d, 'needle.before("' .. p.name .. '", function(' .. a .. ') … end)', "code")
    add(d, "-- run after, and see the answer:", "dim")
    add(d, 'needle.after("' .. p.name .. '", function(answer' .. sep .. a .. ') … end)', "code")
    add(d, "-- run instead (call original to still do the usual):", "dim")
    add(d, 'needle.replace("' .. p.name .. '", function(original' .. sep .. a .. ')\n  return original(' .. a .. ')\nend)', "code")
  else
    add(d, 'needle.on("' .. p.name .. '", function(' .. a .. ') … end)', "code")
  end
  add(d, "-- from a program, through the bridge (you get \"event " .. p.name .. " …\" lines):", "dim")
  add(d, "on\t" .. p.name, "code")
  return d
end
tabs[2] = P

-- ================================================================== 3 JOURNAL
-- TAB 3 JOURNAL: the journal, newest first. tabs.journal_filter: nil = all, "errors" = only errors, or an extension's
-- name = only that one's. Enter opens the place an entry names. X / A switch the filter.
local J = { title = "JOURNAL", keys = "Enter open the file at its line · X only errors · A everything" }
tabs.journal_filter = nil

function J.items()
  local out, f = {}, tabs.journal_filter
  local list = needle.journal.entries
  for i = #list, 1, -1 do
    local e = list[i]
    if not f or (f == "errors" and e.kind == "error") or e.who == f then out[#out + 1] = e end
  end
  return out
end
J.empty = "nothing yet"
function J.label(e) return when(e.time) .. "  " .. e.who .. ": " .. e.text, e.kind end
function J.details(e)
  local d = {}
  if tabs.journal_filter then add(d, "showing only: " .. tabs.journal_filter .. "   (A shows everything)", "dim") end
  add(d, e.who .. "   " .. e.kind:upper(), "title")
  add(d, when(e.time), "dim")
  add(d, e.text, e.kind == "error" and "bad" or "text")
  if e.where then add(d, "at " .. e.where .. "   (Enter opens it there)", "dim") end
  if e.trace then
    add(d, ""); add(d, "THE TRACEBACK (how it got there, newest first)", "head")
    for line in e.trace:gmatch("[^\n]+") do add(d, line, "code") end
  end
  add(d, "")
  add(d, "WHAT THE KINDS MEAN", "head")
  add(d, "load: an extension loaded · error: something failed (Needle kept going) · off: not loaded, and why · bridge: a program extension started, stopped or wrote to the journal · says: a program's error output · info: anything else", "dim")
  return d
end
function J.enter(e, menu) open_at(e.where, menu) end
J.actions = {
  { name = "only-errors", key = "x", about = "JOURNAL: only errors.", fn = function() tabs.journal_filter = "errors" end },
  { name = "everything", key = "a", about = "JOURNAL: everything.", fn = function() tabs.journal_filter = nil end },
}
tabs[3] = J

-- ================================================================== 4 BRIDGE
-- TAB 4 BRIDGE: explains program extensions, and lists every call a program can make (from needle.bridge.calls).
local B = { title = "BRIDGE", keys = "How a program in any language becomes an extension, and what it can ask Needle" }
function B.items()
  local out = { { kind = "guide" } }
  for _, r in ipairs(needle.extensions.list) do if r.kind == "program" then out[#out + 1] = { kind = "program", rec = r } end end
  local names = {}
  local calls = needle.bridge and needle.bridge.calls or {}   -- (the bridge is an extension: it may be off)
  for n in pairs(calls) do names[#names + 1] = n end
  table.sort(names)
  for _, n in ipairs(names) do out[#out + 1] = { kind = "call", call = calls[n] } end
  return out
end
function B.label(it)
  if it.kind == "guide" then return "how the bridge works" end
  if it.kind == "program" then return it.rec.name, it.rec.program and "running" or (STATUS[it.rec.status] or it.rec.status) end
  return "call " .. it.call.name, it.call.full and "full power" or ""
end
function B.details(it)
  local d = {}
  if it.kind == "program" then
    local r = it.rec
    add(d, r.name, "title")
    add(d, "runs: " .. tostring(r.run)); add(d, "in: " .. r.dir, "dim")
    add(d, r.program and ("running · Needle sent " .. (r.sent or 0) .. " lines, heard " .. (r.heard or 0)) or ("not running: " .. tostring(r.why)))
    add(d, "")
    add(d, "WHAT IT SAID", "head")
    local j = needle.journal.of(r.name)
    for i = math.max(1, #j - 12), #j do add(d, when(j[i].time) .. "  " .. j[i].kind .. "  " .. j[i].text, j[i].kind == "error" and "bad" or "dim") end
    return d
  elseif it.kind == "call" then
    local c = it.call
    add(d, "call " .. c.name, "title")
    add(d, c.about)
    add(d, "made by: " .. c.owner, "dim")
    if c.full then add(d, "needs `power: full` in the extension's extension.txt", "bad") end
    add(d, ""); add(d, "EXAMPLE (the program writes, Needle answers)", "head")
    add(d, "call\t7\t" .. c.name .. "\t…\nreply\t7\tok\t…", "code")
    return d
  end
  add(d, "The bridge", "title")
  if not needle.bridge then add(d, "The bridge extension is off, so program extensions wait. Turn it on in EXTENSIONS.", "bad"); add(d, "") end
  add(d, "A program extension is any program. Needle starts it (the `run:` line of its extension.txt), and from then on they send each other lines of text: what Needle says arrives on the program's input, what the program prints goes to Needle. One message per line; the words in a message are separated by TABs. Inside a word, write a tab as \\t, a line break as \\n and a backslash as \\\\.")
  add(d, "What it prints on its error output goes to the JOURNAL, so print debugging just works.", "dim")
  add(d, "")
  add(d, "In the lines below, → is a TAB.", "dim")
  add(d, "")
  add(d, "THE PROGRAM CAN SAY", "head")
  for _, l in ipairs {
    { "say\t<words>", "words on the bottom line" },
    { "log\t<words>", "a line in the journal" },
    { "on\t<touch point>", "tell me when it happens: Needle sends event → <point> → <args…>" },
    { "command\t<name>\t<about>", "a new command: Needle sends run → <name> when it runs" },
    { "key\t<keys>\t<command>", "a key for a command" },
    { "setting\t<name>\t<default>\t<about>", "a setting (<extension>.<name>)" },
    { "call\t<id>\t<what>\t<args…>", "ask Needle something (the calls are in the list on the left); Needle answers reply → <id> → ok or error → …" },
    { "before\t<point>", "Needle asks first (ask → <id> → before → …); answer → <id> → go, or stop → <answers…>" },
    { "replace\t<point>", "Needle asks instead of doing it; answer → <id> → original, or done → <answers…>" },
    { "action\t<name>\t<about>", "a touch point of its own (ask → <id> → do → …; answer → <id> → done → …); also signal, emit" },
    { "panel\t<name>\t<side>\t<size>", "a panel docked left, right, top or bottom" },
    { "draw\t<name>\t<op>\t<op>…", "what's in it: clear, rect, text, picture, pixels (see the guide)" },
    { "panel-keys\t<name>\t<keys…>", "keys it gets while its panel has focus; panel-close → <name> removes it" },
    { "bye", "I'm done" } } do add(d, l[1], "code"); add(d, l[2], "dim") end
  add(d, "")
  add(d, "NEEDLE SAYS", "head")
  for _, l in ipairs {
    { "hello\t<protocol>\t<its name>", "once, first" },
    { "event\t<point>\t<args…>", "a touch point it asked for happened (a document is sent as its path)" },
    { "run\t<command>\t<args…>", "one of its commands ran" },
    { "reply\t<id>\tok\t<answers…>", "the answer to a call (or reply → <id> → error → <why>)" },
    { "ask\t<id>\tbefore|replace|do\t<point>\t<args…>", "answer within bridge.answer_ms (300 ms), or Needle goes on without it" },
    { "panel-size, panel-mouse, panel-wheel, panel-text, panel-key", "what happens in its panels (positions inside the panel)" },
    { "bye", "Needle is stopping it" } } do add(d, l[1], "code"); add(d, l[2], "dim") end
  add(d, "")
  add(d, "Its environment has NEEDLE=1, NEEDLE_EXTENSION=<name>, NEEDLE_PROTOCOL=1, and it runs inside its own folder. To run it in one of Mask's cages, make the run line start the cage: run: mask run <cage> -- python3 main.py", "dim")
  add(d, "A program that ends with exit code 0, or says bye, is \"stopped\"; any other code is \"failed\", with its last error line as the reason. Its commands and hooks go with it.", "dim")
  add(d, "Without power: full, a program can't use the lua call, and while its calls run it can't change files in Needle's or any extension's folder. That's a fence, not a wall: only a cage is a wall.", "dim")
  add(d, "Lua extensions can give programs new calls: needle.bridge.add(name, about, function(rec, …) return answers end)", "dim")
  return d
end
tabs[4] = B

-- ================================================================== 5 MAKE ONE
-- TAB 5 MAKE ONE: three "make a new extension" items, then the guides.
local M = { title = "MAKE ONE", keys = "Enter makes it (or opens that part of the guides on the page): using, inside, pieces, the guide, the reference" }
local guide_cache
-- HOW guide() WORKS: reads the five docs/*.md files once (then remembers them) and cuts each at its "## " headings:
-- each heading becomes one item with its lines and line number (so Enter can open the file right there).
local function guide()
  if guide_cache then return guide_cache end
  guide_cache = {}
  -- using Needle, how it works inside, its outside pieces; then the guide to making extensions (with examples),
  -- then the reference (every piece, made from Needle itself)
  for _, doc in ipairs { { "USING.md", "using: " }, { "HOW-IT-WORKS.md", "inside: " }, { "PIECES.md", "pieces: " },
                         { "EXTENSIONS.md", "" }, { "REFERENCE.md", "reference: " } } do
    local f = io.open(nc.data_dir .. "/docs/" .. doc[1], "r")
    if f then
      local section, n = nil, 0
      for line in f:lines() do
        n = n + 1
        local head = line:match("^## (.+)")
        if head then
          section = { kind = "guide", title = doc[2] .. head, lines = {}, at = n, file = doc[1] }
          guide_cache[#guide_cache + 1] = section
        elseif section then section.lines[#section.lines + 1] = line end
      end
      f:close()
    end
  end
  return guide_cache
end

function M.items()
  local out = {
    { kind = "new", template = "lua", title = "a new Lua extension", about = "Runs inside Needle, with the same power as Needle's own code. The fastest, and it can change anything." },
    { kind = "new", template = "shell", title = "a new program extension (shell)", about = "A shell script talking to Needle through the bridge." },
    { kind = "new", template = "python", title = "a new program extension (Python)", about = "A Python program talking to Needle through the bridge. Any other language works the same way." },
  }
  for _, s in ipairs(guide()) do out[#out + 1] = s end
  return out
end
function M.label(it) return it.kind == "new" and ("+ " .. it.title) or it.title, it.kind == "guide" and "guide" or nil end
-- M.details(): for a "new" item, what will happen; for a guide section, its lines made plain: ``` blocks shown as code,
-- ### as headings, table rows as name + description, ** and ` marks removed.
-- M.enter(): a "new" item asks for a name (make.lua); a guide section opens the .md file at that heading.
function M.details(it)
  local d = {}
  if it.kind == "new" then
    add(d, "Make " .. it.title, "title")
    add(d, it.about); add(d, "")
    add(d, "Press Enter and give it a name. Needle then:", "head")
    add(d, "1. makes the folder ~/.config/needle/extensions/<name>/ with an extension.txt and working code (from extensions/menu/templates/" .. it.template .. "/)")
    add(d, "2. turns it on")
    add(d, "3. opens its code on the page")
    add(d, "")
    add(d, "Then change it and save (Ctrl+S): it reloads by itself. If it fails, the bottom line says so, and EXTENSIONS shows why, with the file and line.", "dim")
    return d
  end
  add(d, it.title, "title")
  local code = false
  for _, l in ipairs(it.lines) do
    if l:match("^```") then code = not code
    elseif code then add(d, l, "code")
    elseif l:match("^### ") then add(d, ""); add(d, l:sub(5), "head")
    elseif l:match("^|%-%-%-") then                     -- (a table's rule line)
    elseif l:match("^| ") then
      local a, b = l:match("^| `?(.-)`? | (.*) |$")
      if a then add(d, a, "code"); add(d, "    " .. b:gsub("`", ""):gsub("\\|", "|"), "dim") else add(d, l) end
    else add(d, (l:gsub("%*%*", ""):gsub("`", ""))) end
  end
  return d
end
function M.enter(it, menu)
  if it.kind == "new" then return tabs.make.ask(it.template, menu) end
  open_at(nc.data_dir .. "/docs/" .. (it.file or "EXTENSIONS.md") .. ":" .. it.at, menu)
end
tabs[5] = M

return tabs
