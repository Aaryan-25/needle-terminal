-- testing.lua: what `needle --test FILE.lua` gives a test (only in test mode, never otherwise).
--   test.key("ctrl+s")           press a key            test.type("words\nmore")   type (\n presses Return)
--   test.check(ok, "what")       one check              test.wait(seconds [, until_fn])  let time pass (programs run)
--   test.click(x, y [, clicks])  click                  test.draw()                draw once (to catch drawing errors)
--   test.extension(name)         its record             test.journal_has(words)    did the journal say it?
--   test.save_picture(path)      the screen as a PPM picture (any image viewer opens it)
-- The test ends by itself when the file ends; Needle quits with 1 if anything failed.

-- HOW THIS FILE FITS: start.lua runs this only for `needle --test FILE`. It makes the global `test`, then runs the
-- test file. The helpers below pretend to be main.c: they call needle_event directly, exactly as real keys would.
test = { passed = 0, failed = 0, name = TEST_FILE:match("[^/]+$") }

-- key(): a key press, then a tick (so timers and programs get their turn). type(): each letter as typed text,
-- except "\n", which presses Return. click(): a left press and release at (x, y).
function test.key(k) needle_event("key", k); needle_event("tick") end
function test.type(s)
  for ch in s:gmatch(utf8.charpattern) do
    if ch == "\n" then test.key("return") else needle_event("text", ch) end
  end
  needle_event("tick")
end
function test.click(x, y, clicks) needle_event("mouse_down", x, y, 1, clicks or 1); needle_event("mouse_up", x, y, 1) end
function test.draw() needle_event("draw") end
-- check(): counts a pass, or counts a fail and prints what failed (the test keeps going).
function test.check(ok, what)
  if ok then test.passed = test.passed + 1
  else test.failed = test.failed + 1; print("  FAIL  " .. test.name .. ": " .. what) end
end
-- wait(): keep ticking for up to `seconds` (sleeping 10 ms each time); stops early when until_fn() says yes.
-- Answers true if until_fn became true (or there was none), false if time ran out.
function test.wait(seconds, until_fn)
  local stop = nc.time() + seconds
  while nc.time() < stop do
    needle_event("tick")
    if until_fn and until_fn() then return true end
    nc.sleep(0.01)
  end
  return until_fn == nil
end
-- save_picture(): writes the canvas as a PPM file: a short text header, then 3 bytes per pixel (the A of each
-- R G B A is dropped by the gsub).
function test.save_picture(path)
  local w, h, px = nc.pixels()
  local f = assert(io.open(path, "wb"))
  f:write("P6\n", w, " ", h, "\n255\n")
  f:write((px:gsub("(...).", "%1")))                    -- R G B A → R G B
  f:close()
end
function test.extension(name) return needle.extensions.by_name[name] end
-- what a program extension drew or marked, to check in a test:
--   test.marks(name [, doc]) → its marks on a document ({ l, c1, c2, how, colour } or { l, margin, colour })
--   test.panel(name, panel) → its panel's draw ops (the words it sent: "clear #000", "text 4 4 #fff hi" …)
function test.marks(name, doc)
  local r = needle.extensions.by_name[name]
  local key = doc or needle.main.doc.path or "(new page)"
  return r and r.marks and r.marks[key] or {}
end
function test.panel(name, panel)
  local r = needle.extensions.by_name[name]
  local p = r and r.panels and r.panels[panel]
  return p and p.ops or {}
end
function test.journal_has(words)
  for _, e in ipairs(needle.journal.entries) do if e.text:find(words, 1, true) then return true end end
  return false
end

-- Run the test file; an error in it counts as one fail. Print the summary, then quit with 0 (all passed) or 1.
local ok, err = xpcall(dofile, debug.traceback, TEST_FILE)
if not ok then test.failed = test.failed + 1; print("  FAIL  " .. test.name .. " stopped: " .. tostring(err)) end
print(string.format("%s %s: %d passed, %d failed", test.failed == 0 and "ok  " or "FAIL", test.name, test.passed, test.failed))
nc.quit(test.failed == 0 and 0 or 1)
