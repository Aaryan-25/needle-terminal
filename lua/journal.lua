-- journal.lua: what happens. Every load, every failure, every message from a program extension is written
-- here, with who did it and when. The extension menu's JOURNAL tab shows it; `needle --check` prints it.
--
--   needle.journal.add(kind, who, text [, where])
--     kind   "load" | "error" | "off" | "bridge" | "says" | "info"
--     who    the extension's name ("needle" for Needle itself)
--     where  "file:line" when known
--   needle.journal.entries        newest last, at most 2000

-- HOW THIS FILE FITS: the very first core file start.lua loads, because every other part writes here.
local journal = { entries = {}, max = 2000, started = os.time() }

-- HOW add() WORKS: make an entry (time, kind, who, text, where) -> add it at the end -> if over 2000, drop the
-- oldest -> in tests with NEEDLE_VERBOSE set, also print errors -> ask for a redraw (the menu may show it).
-- Returns the entry so the caller can add more to it (touch.guard adds .trace).
function journal.add(kind, who, text, where)
  local e = { time = os.time(), kind = kind, who = who or "needle", text = tostring(text), where = where }
  local list = journal.entries
  list[#list + 1] = e
  if #list > journal.max then table.remove(list, 1) end
  if MODE == "test" and kind == "error" and os.getenv("NEEDLE_VERBOSE") then
    io.stderr:write("[journal] ", e.who, ": ", e.text, "\n")
  end
  if nc then nc.redraw() end
  return e
end

-- the entries for one extension (or all, when who is nil)
function journal.of(who)
  local out = {}
  for _, e in ipairs(journal.entries) do
    if not who or e.who == who then out[#out + 1] = e end
  end
  return out
end

-- "file.lua:12: oops" → "file.lua:12", "oops"   (Lua puts the place first in its error messages)
-- The pattern takes the text up to the first ":number" (no new lines) as `where`, the rest as `text`.
-- No place found -> where is nil and the whole message is the text.
function journal.split_error(msg)
  msg = tostring(msg)
  local where, text = msg:match("^([^\n]-:%d+): (.*)$")
  if where then return where, text end
  return nil, msg
end

return journal
