-- doc.lua: a document, the words of one file. It knows nothing about drawing.
--
--   doc.lines          { "first line", "second line", … } (never empty; the line breaks aren't stored)
--   doc.l, doc.c       the cursor: line number, and byte position in that line (1 = before the first letter)
--   doc.al, doc.ac     the anchor: where the selection started (nil when nothing is selected)
--   doc.path           its file (nil for a new page)
--
-- Changes go through touch points, so extensions see and can change every one:
--   "doc.insert"  (doc, text)              types text at the cursor (replacing the selection)
--   "doc.remove"  (doc, l1, c1, l2, c2)    removes a piece
--   "doc.open"    (path) → doc             reads a file
--   "doc.save"    (doc, path) → true | nil, why
--   "doc.changed" (doc, change)            signal: after any change, undo and redo too (change says what:
--                                          {kind = "insert"/"remove", l, c, to_l, to_c, text, undo, redo})
--   "doc.moved"   (doc)                    signal: the cursor moved

local touch = require "touch"

local Doc = {}
-- a document's path is kept apart (so a power: limited extension can't point your next save somewhere else)
local paths = setmetatable({}, { __mode = "k" })
Doc.__index = function(t, k) if k == "path" then return paths[t] end return Doc[k] end
-- an extension with power: limited can't put its own function in place of a document's (doc.save = …):
-- that would run instead of Needle's, past every hook and fence
Doc.__newindex = function(t, k, v)
  local who = touch.owner
  if k == "path" then
    if needle.sandbox and needle.sandbox.limited[who] then error("a document's path can't be changed by " .. tostring(who) .. " (power: limited)", 2) end
    paths[t] = v
    return
  end
  if type(Doc[k]) == "function" and needle.sandbox and needle.sandbox.limited[who] then
    error("a document's " .. tostring(k) .. " can't be replaced by " .. tostring(who) .. " (power: limited)", 2)
  end
  rawset(t, k, v)
end

function Doc.new(path)
  local d = setmetatable({ lines = { "" }, l = 1, c = 1, crlf = false,
                           undo_list = {}, redo_list = {}, change = 0, saved_change = 0, want = nil }, Doc)
  d.path = path
  return d
end

-- ------------------------------------------------------------------ letters (UTF-8: one letter can be 1-4 bytes)
local function is_middle(byte) return byte and byte >= 0x80 and byte < 0xC0 end

-- the byte position one letter left / right of c in line s
function Doc.left_of(s, c)
  if c <= 1 then return 1 end
  c = c - 1
  while c > 1 and is_middle(s:byte(c)) do c = c - 1 end
  return c
end
function Doc.right_of(s, c)
  if c > #s then return #s + 1 end
  c = c + 1
  while c <= #s and is_middle(s:byte(c)) do c = c + 1 end
  return c
end
-- letters are counted the same way left_of / right_of step, so broken UTF-8 (Latin-1, binary) never errors:
-- a byte that isn't in the middle of a letter starts one
local function letters_before(s, c)
  local n = 0
  for i = 1, math.min(c - 1, #s) do if i == 1 or not is_middle(s:byte(i)) then n = n + 1 end end
  return n
end
local function byte_of_letter(s, n)                    -- the byte where letter n+1 starts
  local seen = 0
  for i = 1, #s do
    if i == 1 or not is_middle(s:byte(i)) then
      if seen == n then return i end
      seen = seen + 1
    end
  end
  return #s + 1
end

-- ------------------------------------------------------------------ reading
function Doc:name() return self.path and self.path:match("[^/]+$") or "new page" end
function Doc:modified() return self.change ~= self.saved_change end
function Doc:text() return table.concat(self.lines, "\n") end

function Doc:range(l1, c1, l2, c2)
  if l1 == l2 then return self.lines[l1]:sub(c1, c2 - 1) end
  local parts = { self.lines[l1]:sub(c1) }
  for l = l1 + 1, l2 - 1 do parts[#parts + 1] = self.lines[l] end
  parts[#parts + 1] = self.lines[l2]:sub(1, c2 - 1)
  return table.concat(parts, "\n")
end

-- the selection, first point first: l1, c1, l2, c2 (nil when nothing is selected)
function Doc:selection()
  if not self.al or (self.al == self.l and self.ac == self.c) then return nil end
  local l1, c1, l2, c2 = self.al, self.ac, self.l, self.c
  if l1 > l2 or (l1 == l2 and c1 > c2) then l1, c1, l2, c2 = l2, c2, l1, c1 end
  return l1, c1, l2, c2
end
function Doc:selected_text()
  local l1, c1, l2, c2 = self:selection()
  return l1 and self:range(l1, c1, l2, c2) or ""
end

-- keep a position inside the document
function Doc:clamp(l, c)
  l = math.max(1, math.min(l, #self.lines))
  c = math.max(1, math.min(c, #self.lines[l] + 1))
  return l, c
end

-- ------------------------------------------------------------------ changing (raw: no touch points, no undo)
function Doc:raw_insert(l, c, text)
  local line = self.lines[l]
  local before, after = line:sub(1, c - 1), line:sub(c)
  local parts = {}
  for piece in (text .. "\n"):gmatch("(.-)\n") do parts[#parts + 1] = piece end
  if #parts == 1 then
    self.lines[l] = before .. text .. after
    return l, c + #text
  end
  self.lines[l] = before .. parts[1]
  for i = 2, #parts - 1 do table.insert(self.lines, l + i - 1, parts[i]) end
  local last_l = l + #parts - 1
  table.insert(self.lines, last_l, parts[#parts] .. after)
  return last_l, #parts[#parts] + 1
end

function Doc:raw_remove(l1, c1, l2, c2)
  local gone = self:range(l1, c1, l2, c2)
  self.lines[l1] = self.lines[l1]:sub(1, c1 - 1) .. self.lines[l2]:sub(c2)
  for _ = l1 + 1, l2 do table.remove(self.lines, l1 + 1) end
  return gone
end

-- ------------------------------------------------------------------ undo
-- Each change is a step; steps made quickly one after another (typing a word) form one group, undone together.
-- doc.change is the id of the newest step that's in the text (0: none), so undoing back to where it was
-- saved makes it "not modified" again.
local next_id = 0
local function remember(doc, step, join)
  local now = nc.time()
  local last = doc.undo_list[#doc.undo_list]
  local same = last and (join or (now - last.time < 0.8 and last.kind == step.kind and not doc.break_group))
  step.group = doc.together_group or (same and last.group or now)
  step.time = now
  next_id = next_id + 1
  step.id = next_id
  doc.break_group = false
  doc.undo_list[#doc.undo_list + 1] = step
  doc.redo_list = {}
  doc.change = step.id
end

local function replay(doc, from, to, redoing)
  local last = from[#from]
  if not last then return false end
  local group = last.group
  local changes = {}
  while from[#from] and from[#from].group == group do
    local s = table.remove(from)
    if s.kind == "insert" then
      doc:raw_remove(s.l, s.c, s.l2, s.c2)
      to[#to + 1] = { kind = "remove", l = s.l, c = s.c, text = s.text, group = s.group, time = s.time, cursor = s.cursor, id = s.id }
      if redoing then doc.l, doc.c = s.l, s.c end
      changes[#changes + 1] = { kind = "remove", l = s.l, c = s.c, to_l = s.l2, to_c = s.c2, text = s.text, undo = not redoing, redo = redoing }
    else
      local l2, c2 = doc:raw_insert(s.l, s.c, s.text)
      to[#to + 1] = { kind = "insert", l = s.l, c = s.c, l2 = l2, c2 = c2, text = s.text, group = s.group, time = s.time, cursor = s.cursor, id = s.id }
      if redoing then doc.l, doc.c = l2, c2 end
      changes[#changes + 1] = { kind = "insert", l = s.l, c = s.c, to_l = l2, to_c = c2, text = s.text, undo = not redoing, redo = redoing }
    end
    if not redoing then doc.l, doc.c = doc:clamp(s.cursor[1], s.cursor[2]) end   -- undo: back where it was before
  end
  doc.al, doc.want, doc.break_group = nil, nil, true      -- what's typed next is a new step, not part of an old one
  local top = doc.undo_list[#doc.undo_list]
  doc.change = top and top.id or 0
  for _, ch in ipairs(changes) do touch.emit("doc.changed", doc, ch) end
  return true
end
-- doc:together(fn): every change fn makes is one step of undo (replace all, a formatter …)
function Doc:together(fn)
  if self.together_group then return fn() end
  next_id = next_id + 1
  self.together_group = "together-" .. next_id
  local ok, err = pcall(fn)
  self.together_group, self.break_group = nil, true
  if not ok then error(err, 0) end
end
function Doc:undo() return replay(self, self.undo_list, self.redo_list) end
function Doc:redo() return replay(self, self.redo_list, self.undo_list, true) end

-- ------------------------------------------------------------------ changing (through touch points)
touch.action("doc.insert", "Types text at the cursor, replacing what's selected.", function(doc, text)
  local l1, c1, l2, c2 = doc:selection()
  if l1 then touch.call("doc.remove", doc, l1, c1, l2, c2) end
  local cursor = { doc.l, doc.c }
  local l, c = doc.l, doc.c
  local el, ec = doc:raw_insert(l, c, text)
  remember(doc, { kind = "insert", l = l, c = c, l2 = el, c2 = ec, text = text, cursor = cursor }, l1 ~= nil)   -- (one undo with the removal)
  doc.l, doc.c, doc.al, doc.want = el, ec, nil, nil
  touch.emit("doc.changed", doc, { kind = "insert", l = l, c = c, to_l = el, to_c = ec, text = text })
end, { args = "doc, text" })

touch.action("doc.remove", "Removes the words from (l1, c1) up to (l2, c2).", function(doc, l1, c1, l2, c2)
  if l1 == l2 and c1 == c2 then return "" end
  local cursor = { doc.l, doc.c }
  local gone = doc:raw_remove(l1, c1, l2, c2)
  remember(doc, { kind = "remove", l = l1, c = c1, text = gone, cursor = cursor })
  doc.l, doc.c, doc.al, doc.want = l1, c1, nil, nil
  touch.emit("doc.changed", doc, { kind = "remove", l = l1, c = c1, to_l = l2, to_c = c2, text = gone })
  return gone
end, { args = "doc, l1, c1, l2, c2", answer = "the words removed" })

function Doc:insert(text) return touch.call("doc.insert", self, text) end
function Doc:remove(l1, c1, l2, c2) return touch.call("doc.remove", self, l1, c1, l2, c2) end

-- delete the selection, or from the cursor to where a move would go: "left" (Backspace), "right" (Delete),
-- or any move in Doc.moves ("word-left" when an extension gives it)
function Doc:delete(toward)
  local l1, c1, l2, c2 = self:selection()
  if l1 then return self:remove(l1, c1, l2, c2) end
  local ml, mc = self:where(toward)
  local a, b, x, y = self.l, self.c, ml, mc
  if x < a or (x == a and y < b) then a, b, x, y = x, y, a, b end
  return self:remove(a, b, x, y)
end

-- ------------------------------------------------------------------ moving the cursor
-- Doc.moves[how](doc, n) → l, c: where a move goes, without moving. Needle's own: left right up down home end
-- start end-of-doc page-up page-down. An extension adds more (or changes one) by setting Doc.moves[name].
Doc.moves = {}
local M = Doc.moves
function M.left(d)
  local l, c = d.l, d.c
  if c > 1 then return l, Doc.left_of(d.lines[l], c) elseif l > 1 then return l - 1, #d.lines[l - 1] + 1 end
  return l, c
end
function M.right(d)
  local l, c, s = d.l, d.c, d.lines[d.l]
  if c <= #s then return l, Doc.right_of(s, c) elseif l < #d.lines then return l + 1, 1 end
  return l, c
end
function M.home(d) return d.l, 1 end
M["end"] = function(d) return d.l, #d.lines[d.l] + 1 end
function M.start() return 1, 1 end
M["end-of-doc"] = function(d) return #d.lines, #d.lines[#d.lines] + 1 end
local function vertical(d, by)                            -- up and down keep the column they started in
  local nl = math.max(1, math.min(#d.lines, d.l + by))
  d.want = d.want or letters_before(d.lines[d.l], d.c)
  local target = d.lines[nl]
  return nl, byte_of_letter(target, math.min(d.want, utf8.len(target) or #target))
end
function M.up(d) return vertical(d, -1) end
function M.down(d) return vertical(d, 1) end
M["page-up"] = function(d, n) return vertical(d, -(n or 20)) end
M["page-down"] = function(d, n) return vertical(d, n or 20) end

function Doc:where(how, n)
  local fn = M[how]
  if not fn then return self.l, self.c end
  return fn(self, n)
end

function Doc:move(how, select, n)
  local vertical = how == "up" or how == "down" or how == "page-up" or how == "page-down"
  local l, c = self:where(how, n)
  local want = self.want
  self:set_cursor(l, c, select)
  if vertical then self.want = want end                -- going up and down keeps its column
end

function Doc:set_cursor(l, c, select)
  self.want = nil
  if select then if not self.al then self.al, self.ac = self.l, self.c end else self.al = nil end   -- (a stale ac never leaks in)
  self.l, self.c = self:clamp(l, c)
  self.break_group = true
  touch.emit("doc.moved", self)
end

function Doc:select_all() self.al, self.ac = 1, 1; self.l, self.c = #self.lines, #self.lines[#self.lines] + 1 end

-- ------------------------------------------------------------------ files
touch.action("doc.open", "Reads a file into a new document.", function(path)
  local d = Doc.new(path)
  local info = nc.info(path)
  if not info then return d end                        -- a file that doesn't exist yet: an empty page with that name
  if info.folder then return nil, path .. " is a folder" end
  local f, why = io.open(path, "rb")
  if not f then return nil, why end                    -- there but unreadable: never pretend it's empty
  local all = f:read("a")
  f:close()
  if not all then return nil, "couldn't read " .. path end
  d.mode = info.mode
  -- CRLF only when every line ends that way; mixed endings keep their \r inside the lines, untouched
  local crlf, lf = select(2, all:gsub("\r\n", "")), select(2, all:gsub("\n", ""))
  d.crlf = crlf > 0 and crlf == lf
  if d.crlf then all = all:gsub("\r\n", "\n") end
  d.lines = {}
  for line in (all .. "\n"):gmatch("(.-)\n") do d.lines[#d.lines + 1] = line end
  if #d.lines > 1 and all:sub(-1) == "\n" then table.remove(d.lines) end   -- the last line break isn't a line
  if #d.lines == 0 then d.lines = { "" } end
  d.ends_with_newline = all:sub(-1) == "\n"
  return d
end, { args = "path", answer = "the document, or nil + why" })

touch.action("doc.save", "Writes a document to its file.", function(doc, path)
  path = path or doc.path
  if not path then return nil, "this page has no file name yet" end
  -- the last fence for power: limited (a limited extension's replace of doc.save runs as it, right here)
  local sb = needle.sandbox
  if sb and sb.limited[touch.owner] and not sb.inside(touch.owner, path) then
    return nil, touch.owner .. " has power: limited, so it can only save inside its own folder"
  end
  local text = doc:text()
  if doc.ends_with_newline ~= false then text = text .. "\n" end
  if doc.crlf then text = text:gsub("\n", "\r\n") end
  -- written next to it first, then put in its place: a full disk or a crash never leaves half a file
  local real = nc.real_path(path) or path              -- (a link: the file it points to is the one changed)
  local info = nc.info(real)
  if info and info.folder then return nil, path .. " is a folder" end
  if info and not info.file then                       -- a device or pipe: written straight into, never replaced
    local f, why = io.open(real, "wb")
    if not f then return nil, why end
    local ok, werr = f:write(text)
    local closed, cerr = f:close()
    if not ok or not closed then return nil, werr or cerr or "couldn't write" end
    doc.path, doc.saved_change = path, doc.change
    return true
  end
  local tmp = real .. ".needle-saving"
  local f, why = io.open(tmp, "wb")
  if not f then return nil, why end
  local ok, werr = f:write(text)
  local closed, cerr = f:close()
  if not ok or not closed then os.remove(tmp); return nil, werr or cerr or "couldn't write" end
  if info then nc.set_mode(tmp, info.mode) elseif doc.mode then nc.set_mode(tmp, doc.mode) end   -- keep its permissions
  local moved, merr = os.rename(tmp, real)
  if not moved then os.remove(tmp); return nil, merr end
  doc.path = path
  doc.saved_change = doc.change
  return true
end, { args = "doc, path (nil: its own)", answer = "true, or nil + why" })

function Doc.open(path) return touch.call("doc.open", path) end
function Doc:save(path) return touch.call("doc.save", self, path) end

touch.signal("doc.changed", "A document changed (typing, removing, undo, redo): once per change, saying what changed.",
  { args = "doc, change {kind = insert/remove, l, c, to_l, to_c, text, undo, redo}" })
touch.signal("doc.moved", "A document's cursor moved.", { args = "doc" })

return Doc
