-- start.lua: Needle's Lua starts here (main.c runs this file once).
--
-- It builds the `needle` table, the one thing every extension uses, from the core's parts, in this order:
--   journal.lua    what happens (needle.journal)
--   touch.lua      touch points: needle.before / after / replace / on / call / emit / action / signal
--   settings.lua   needle.setting(name), needle.set(name, value), needle.settings.define(…)
--   commands.lua   needle.command(name, about, fn, when), needle.key(keys, name), needle.run(name)
--   look.lua       needle.look: the font and colours
--   views.lua      needle.View, needle.overlay(v), needle.close_overlay(v), needle.focus, needle.dock(v, side, size)
--   services.lua   needle.later / every (timers), needle.watch (files), needle.glass (a glass layer), needle.animate
--   doc.lua        needle.Doc: a document
--   docview.lua    needle.DocView, needle.main: the page, and the notepad's keys
--   line.lua       needle.line, needle.say(words), needle.ask{…}
--   basics.lua     needle.open(path), needle.show(doc): new, open, save, quit, run any command
--   extensions.lua needle.extensions: finding, loading, turning on and off
-- then loads the extensions, opens the files from the command line, and sends the signal "start".
--
-- needle_event(kind, …) at the bottom is the only function main.c calls: every key, letter, click and frame.

-- Lets require "journal" find lua/journal.lua etc. (nc.data_dir comes from door.c).
package.path = nc.data_dir .. "/lua/?.lua;" .. package.path

-- `needle` is a global table: every extension sees it. The ORDER of the requires below matters:
-- each part may use the parts loaded before it (e.g. settings must exist before look reads the font size).
needle = { version = "1.0" }

local journal = require "journal"
needle.journal = journal

local touch = require "touch"
needle.touch, needle.STOP = touch, touch.STOP
needle.before, needle.after, needle.replace, needle.on = touch.before, touch.after, touch.replace, touch.on
needle.call, needle.emit, needle.action, needle.signal = touch.call, touch.emit, touch.action, touch.signal

local settings = require "settings"
settings.read()
needle.settings, needle.setting, needle.set = settings, settings.get, settings.set

local commands = require "commands"
needle.commands, needle.command, needle.key, needle.run = commands, commands.add, commands.bind, commands.run
needle.unkey = commands.unbind

-- wake_in(seconds): "tick me again by then" (the loop otherwise sleeps up to half a second between ticks)
-- wake_at: the earliest time someone asked to be woken (math.huge = nobody). The tick handler below
-- uses it to tell main.c how long it may sleep.
local wake_at = math.huge
function needle.wake_in(seconds) wake_at = math.min(wake_at, nc.time() + seconds) end

needle.look = require "look"
needle.look.apply()

local views = require "views"
needle.views, needle.View, needle.overlay, needle.close_overlay = views, views.View, views.overlay, views.close_overlay
needle.dock, needle.undock = views.dock, views.undock

local services = require "services"
needle.services = services
needle.later, needle.every, needle.watch, needle.task = services.later, services.every, services.watch, services.task
needle.glass, needle.animate = services.glass, services.animate

-- needle.main = the one page (DocView) that always exists; needle.focus = the view that gets the keys.
needle.Doc = require "doc"
needle.DocView = require "docview"
needle.main = needle.DocView:new()
needle.focus = needle.main
needle.line = (require "line"):new()
require "basics"
needle.sandbox = require "sandbox"
needle.explain = require "explain"                    -- "did you mean …?" for extensions' mistakes
needle.extensions = require "extensions"

-- Signals are announced here with a description, so the extension reference can list them.
touch.signal("start", "Needle has started: every extension is loaded and the files are open.")
touch.signal("tick", "About 2 to 60 times a second (more while programs run or something animates).", { args = "time in seconds" })
touch.signal("focus", "The window got or lost the keyboard.", { args = "true / false" })
touch.signal("key_up", "A key was let go.", { args = "keys" })
touch.signal("bye", "Needle is closing.")
touch.signal("composing", "Typing in progress from an input method (Hindi, Japanese …): not typed yet.", { args = "text, start, length" })
touch.signal("touch", "A finger on a touch screen.", { args = "kind (down/up/move), finger, x, y, pressure" })
touch.signal("resized", "The window changed size.", { args = "w, h (pixels)" })
touch.signal("setting.changed", "A setting changed.", { args = "name, value" })

-- ------------------------------------------------------------------ events from main.c
local swallow_text = false    -- a key that ran a command also sends its letter: that letter isn't typed

-- HOW needle_event() WORKS: main.c calls this for everything. It decides, by `kind`:
-- - tick: emit "tick"; then answer how long main.c may sleep: until wake_at (at most 0.5 s).
--   If wake_at has passed, forget it, ask for a redraw, and sleep 0.5 s.
-- - draw: the "draw" touch point gets the canvas size; extensions and views draw there.
-- - ctrl+shift+escape: handled here, before any extension can see it, so it ALWAYS works:
--   every extension that is on is cleaned away (for this run only), overlays and questions are closed.
-- - key: goes through the "key" touch point. If something used the key (a command ran), the letter that SDL
--   also sends for that key must not be typed: swallow_text remembers this until the next key or tick.
-- - text: typed letters, unless swallowed.
-- - the rest: passed on through their touch point (call = can be stopped/replaced; emit = only heard).
-- After anything except tick/draw/mouse_move/bye: ask for a redraw.
function needle_event(kind, a, b, c, d, ...)
  if kind == "tick" then
    swallow_text = false
    local now = nc.time()
    touch.emit("tick", now)
    local wait = wake_at - now
    if wait <= 0 then wake_at = math.huge; nc.redraw(); return 0.5 end
    return math.min(wait, 0.5)
  elseif kind == "draw" then
    touch.call("draw", nc.size())
    return
  elseif kind == "key" and a == "ctrl+shift+escape" then
    -- the way out that no extension can take: every extension off for this run (they're back next start)
    local n = 0
    for _, r in ipairs(needle.extensions.list) do
      if r.status == "on" then touch.guard("needle", needle.extensions.clean, r); r.status, r.why = "off", "Ctrl+Shift+Escape (for this run)"; n = n + 1 end
    end
    needle.views.overlays = {}
    needle.line.asking = nil
    needle.say(n .. " extensions off for now (Ctrl+Shift+Escape). They're back next time Needle starts.", 10)
    swallow_text = true
  elseif kind == "key" then
    swallow_text = touch.call("key", a, b) and true or false   -- (decided again at every key: fast typing loses nothing)
  elseif kind == "text" then
    if swallow_text then swallow_text = false else touch.call("text", a) end
  elseif kind == "composing" then touch.emit("composing", a, b, c)
  elseif kind == "touch" then touch.emit("touch", a, b, c, d, ...)
  elseif kind == "resized" then touch.emit("resized", a, b)
  elseif kind == "key_up" then touch.emit("key_up", a)
  elseif kind == "mouse_down" then touch.call("mouse", "down", a, b, c, d)
  elseif kind == "mouse_up" then touch.call("mouse", "up", a, b, c)
  elseif kind == "mouse_move" then touch.call("mouse", "move", a, b); return
  elseif kind == "wheel" then touch.call("wheel", a, b)
  elseif kind == "drop" then touch.call("drop", a)
  elseif kind == "focus" then touch.emit("focus", a)
  elseif kind == "quit" then touch.call("quit")
  elseif kind == "bye" then
    touch.emit("bye")
    return
  end
  nc.redraw()
end

-- ------------------------------------------------------------------ start
-- START-UP ORDER: an empty page first (so there's always something), then the extensions, then the files from
-- the command line (each guarded: a bad path is reported, not fatal), then the "start" signal.
needle.show(needle.Doc.new())
needle.extensions.load_all()
for _, path in ipairs(FILES) do touch.guard("needle", needle.open, path) end   -- a folder or unreadable file: said, not fatal
needle.started = true
touch.emit("start")

-- needle --check: print what loaded and every error from the journal, then quit with 0 (all good) or 1.
-- needle --test FILE: run lua/testing.lua, which runs the test file.
if MODE == "check" then
  local lines, failed = needle.extensions.report()
  print("Needle " .. needle.version .. ": extensions in " .. nc.data_dir .. "/extensions and " .. nc.config_dir .. "/extensions")
  for _, l in ipairs(lines) do print(l) end
  local errors = 0
  for _, e in ipairs(journal.entries) do
    if e.kind == "error" then errors = errors + 1; print("error  " .. e.who .. ": " .. e.text .. (e.where and ("  (" .. e.where .. ")") or "")) end
  end
  print(failed == 0 and errors == 0 and "all good" or (failed .. " failed, " .. errors .. " errors"))
  nc.quit((failed == 0 and errors == 0) and 0 or 1)
elseif MODE == "test" then
  dofile(nc.data_dir .. "/lua/testing.lua")
end
