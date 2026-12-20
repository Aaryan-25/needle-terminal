-- editor-basics: what every code editor has. Each part is a setting, so you can turn off the ones you don't want.
--   line numbers          page.margin + page.draw_margin (the current line's number is brighter)
--   the current line      a faint band behind it (before page.draw_line)
--   matching brackets     ( [ { next to the cursor: it and its partner are underlined (after page.draw_line)
--   auto-indent           Enter keeps the line's indent, one more after an opening bracket (replace doc.insert)
--   closing pairs         typing ( [ { " ' adds the closing one; typing it again steps over it;
--                         with words selected, they're wrapped instead
--   indenting             Tab / Shift+Tab with lines selected indents / un-indents them
--   lines                 Alt+↑ / Alt+↓ move the line, Ctrl+Shift+D copies it, Ctrl+Shift+K deletes it
--   find and replace      Ctrl+F find (matches light up as you type), F3 / Shift+F3 next / before,
--                         Ctrl+H replace all (one undo), Escape stops the lights

local ext = ...
local DocView = needle.DocView

-- on(): is this part's setting switched on? indent_unit(): editor-basics.indent spaces, or a tab if not a number.
-- focused_page(): does this page have the keyboard (the band and brackets only show on that one)?
local function on(name) return ext.get(name) end
local function indent_unit()
  local n = tonumber(ext.get("indent"))
  return n and string.rep(" ", n) or "\t"
end
local function focused_page(view) return needle.focus == view end

-- ------------------------------------------------------------------ line numbers
-- LINE NUMBERS: the margin is made wide enough for the biggest line number (at least 3 digits) plus room; each line's
-- number is drawn right-aligned in it, the cursor's line in the bright colour.
needle.replace("page.margin", function(original, view, doc)
  if not on("line_numbers") then return original(view, doc) end
  return needle.look.font:width(string.rep("0", math.max(3, #tostring(#doc.lines)))) + 24
end)
needle.after("page.draw_margin", function(_, view, doc, l, x, y, w)
  if not on("line_numbers") then return end
  local n = tostring(l)
  local font = needle.look.font
  font:text(n, x + w - 14 - font:width(n), y, l == doc.l and needle.look.text or needle.look.dim)
end)

-- ------------------------------------------------------------------ the current line
-- CURRENT LINE: before the cursor's line is drawn (and only without a selection), paint a faint band behind it.
needle.before("page.draw_line", function(view, doc, l, x, y)
  if on("current_line") and l == doc.l and focused_page(view) and not doc:selection() then
    nc.rect(view.text_x, y, view.x + view.w - view.text_x, view:line_h(), "#ffffff12")
  end
end)

-- ------------------------------------------------------------------ matching brackets
local OPEN, CLOSE = { ["("] = ")", ["["] = "]", ["{"] = "}" }, { [")"] = "(", ["]"] = "[", ["}"] = "{" }
-- HOW partner() WORKS: if (l, c) is an opening bracket, walk forward; if a closing one, walk backward. Count the same
-- bracket up (depth + 1) and its partner down; when the count returns to 0, that's the match. Gives up after 4000
-- lines. (Brackets inside quotes are counted too.)
local function partner(doc, l, c)                     -- where the bracket at (l, c) is matched, or nil
  local ch = doc.lines[l]:sub(c, c)
  local step, want = 1, OPEN[ch]
  if not want then step, want = -1, CLOSE[ch] end
  if not want then return nil end
  local depth, limit = 0, 4000                         -- (never more than 4000 lines away)
  while l >= 1 and l <= #doc.lines and limit > 0 do
    local s = doc.lines[l]
    while c >= 1 and c <= #s do
      local x = s:sub(c, c)
      if x == ch then depth = depth + 1 elseif x == want then depth = depth - 1; if depth == 0 then return l, c end end
      c = c + step
    end
    l, limit = l + step, limit - 1
    if doc.lines[l] then c = step == 1 and 1 or #doc.lines[l] end
  end
  return nil
end
-- brackets(): which pair to underline: the bracket just after the cursor, else just before. The answer is kept until
-- the text changes or the cursor moves (the key), because drawing asks for every line, every frame.
local cache = {}
local function brackets(doc)                           -- the pair to show, worked out once per change or move
  local key = doc.change .. ":" .. doc.l .. ":" .. doc.c
  if cache.doc == doc and cache.key == key then return cache.a, cache.b end
  local a, b
  for _, c in ipairs { doc.c, doc.c - 1 } do           -- the bracket after the cursor, else the one before
    if c >= 1 then
      local pl, pc = partner(doc, doc.l, c)
      if pl then a, b = { doc.l, c }, { pl, pc } break end
    end
  end
  cache = { doc = doc, key = key, a = a, b = b }
  return a, b
end
needle.after("page.draw_line", function(_, view, doc, l, x, y)
  if not on("brackets") or not focused_page(view) then return end
  local a, b = brackets(doc)
  if not a then return end
  for _, p in ipairs { a, b } do
    if p[1] == l then
      local x1 = x + view:x_of(l, p[2])
      local w = view:x_of(l, p[2] + 1) - view:x_of(l, p[2])
      nc.rect(x1, y + view:line_h() - 3, w, 2, needle.look.text)
    end
  end
end)

-- ------------------------------------------------------------------ typing: auto-indent and closing pairs
-- typing: true only while a TYPED letter is being handled (the "text" touch point), so pastes and programs
-- inserting text don't get brackets added.
local typing = false                                   -- (only letters you type are helped, not pastes or programs)
needle.replace("text", function(original, t) typing = true; local r = original(t); typing = false; return r end)

local PAIRS = { ["("] = ")", ["["] = "]", ["{"] = "}", ['"'] = '"', ["'"] = "'" }
local replacing = false                                  -- (find and replace's own inserts are just text)
-- HOW THE INSERT HOOK WORKS:
-- 1. inserts made by this extension itself (replacing = true) pass straight through.
-- 2. Enter (a single "\n", no selection): keep the line's indent. After an opening bracket, one more indent; if the
--    closing bracket comes right after the cursor, put it on its own line and the cursor on the middle line.
-- 3. a typed closing letter when the same letter is next: just step over it.
-- 4. a typed opening letter: with words selected, wrap them; otherwise add the closing one (not before a word, and
--    not a quote right after a word, e.g. don't) and put the cursor between them.
-- 5. anything else: insert as usual.
needle.replace("doc.insert", function(original, doc, text)
  if replacing then return original(doc, text) end
  local line, c = doc.lines[doc.l], doc.c
  if text == "\n" and on("auto_indent") and not doc:selection() then
    local indent = line:match("^[ \t]*")
    local before = line:sub(1, c - 1)
    local after = line:sub(c)
    if before:match("[%(%[{]%s*$") then
      if after:match("^%s*[%)%]}]") then              -- between ( and ): the closing one goes on its own line
        original(doc, "\n" .. indent .. indent_unit() .. "\n" .. indent)
        local l = doc.l - 1
        doc:set_cursor(l, #doc.lines[l] + 1)
        return
      end
      return original(doc, "\n" .. indent .. indent_unit())
    end
    return original(doc, "\n" .. indent)
  end
  if typing and on("close_pairs") and #text == 1 then
    local next_ch = line:sub(c, c)
    if (text == ")" or text == "]" or text == "}" or text == '"' or text == "'") and next_ch == text and not doc:selection() then
      doc:set_cursor(doc.l, c + 1)                     -- typing the closing one: step over it
      return
    end
    local close = PAIRS[text]
    if close then
      local l1, c1, l2, c2 = doc:selection()
      if l1 then                                       -- words selected: wrap them
        local inside = doc:selected_text()
        original(doc, text .. inside .. close)
        return
      end
      local word_next = next_ch:match("[%w_]")
      local quote_in_word = (text == '"' or text == "'") and line:sub(c - 1, c - 1):match("[%w_]")
      if not word_next and not quote_in_word then
        original(doc, text .. close)
        doc:set_cursor(doc.l, doc.c - 1)
        return
      end
    end
  end
  return original(doc, text)
end)

-- Backspace between an empty pair deletes both
-- Backspace between an empty pair, e.g. (|), deletes both, and stops the normal Backspace.
needle.before("command", function(name)
  if name ~= "delete:back" or not on("close_pairs") then return end
  local v = needle.focus
  local doc = v and v.doc
  if not doc or doc:selection() then return end
  local s, c = doc.lines[doc.l], doc.c
  local a, b = s:sub(c - 1, c - 1), s:sub(c, c)
  if a ~= "" and PAIRS[a] == b then
    doc:remove(doc.l, c - 1, doc.l, c + 1)
    v:show_cursor(); nc.redraw()
    return needle.STOP, true
  end
end)

-- ------------------------------------------------------------------ indenting selected lines
-- selected_lines(): first and last selected line (a selection ending at the very start of a line doesn't count that line).
-- plain(): runs fn as ONE undo step, with replacing = true so the insert hook above leaves the text alone.
-- each_line(): replaces each line by fn(line), then selects the lines again.
local function selected_lines(doc)
  local l1, _, l2, c2 = doc:selection()
  if not l1 then return nil end
  if c2 == 1 and l2 > l1 then l2 = l2 - 1 end         -- (a selection ending at a line's start doesn't take that line)
  return l1, l2
end
-- text put back as it is (not typed: no auto-indent, no closing pair), as one step of undo
local function plain(doc, fn)
  doc:together(function()
    replacing = true
    local ok, err = pcall(fn)
    replacing = false
    if not ok then error(err, 0) end
  end)
end
local function each_line(doc, l1, l2, fn)
  plain(doc, function()
    for l = l1, l2 do
      local s = doc.lines[l]
      local new = fn(s)
      if new ~= s then doc:remove(l, 1, l, #s + 1); doc:set_cursor(l, 1); doc:insert(new) end
    end
  end)
  doc:set_cursor(l1, 1); doc:set_cursor(l2, #doc.lines[l2] + 1, true)
end
-- Tab with lines selected: indent them all (empty lines stay empty). Tab without a selection: insert the indent unit
-- if it's spaces; if it's a tab, let Needle's own "tab" command do it.
-- Shift+Tab: remove one indent unit (or else one space/tab) from each line.
needle.before("command", function(name)
  if name ~= "tab" then return end
  local v = needle.focus
  local doc = v and v.doc
  local l1, l2
  if doc then l1, l2 = selected_lines(doc) end
  if not l1 then
    if doc and indent_unit() ~= "\t" then doc:insert(indent_unit()); v:show_cursor(); return needle.STOP, true end
    return
  end
  each_line(doc, l1, l2, function(s) return s == "" and s or indent_unit() .. s end)
  nc.redraw()
  return needle.STOP, true
end)
DocView.command("editor:dedent", "Un-indents the line (or the selected lines).", "shift+tab", function(v, doc)
  local l1, l2 = selected_lines(doc)
  if not l1 then l1, l2 = doc.l, doc.l end
  local unit = indent_unit()
  each_line(doc, l1, l2, function(s)
    if s:sub(1, #unit) == unit then return s:sub(#unit + 1) end
    return (s:gsub("^[ \t]", ""))
  end)
end)

-- ------------------------------------------------------------------ lines
-- move_line(): swap this line with the one above/below by removing both and inserting them the other way round (as one
-- undo), then put the cursor on the moved line, same column. copy-line and delete-line work the same simple way.
local function move_line(doc, by)
  local l = doc.l
  local to = l + by
  if to < 1 or to > #doc.lines then return end
  local a, b = doc.lines[l], doc.lines[to]
  local c = doc.c
  local first = math.min(l, to)
  plain(doc, function()
    doc:remove(first, 1, first + 1, #doc.lines[first + 1] + 1)
    doc:set_cursor(first, 1)
    doc:insert(by > 0 and (b .. "\n" .. a) or (a .. "\n" .. b))
  end)
  doc:set_cursor(to, c)
end
DocView.command("editor:line-up", "Moves the line up.", "alt+up", function(v, doc) move_line(doc, -1) end)
DocView.command("editor:line-down", "Moves the line down.", "alt+down", function(v, doc) move_line(doc, 1) end)
DocView.command("editor:copy-line", "Copies the line below itself.", "ctrl+shift+d", function(v, doc)
  local l, c = doc.l, doc.c
  doc:set_cursor(l, #doc.lines[l] + 1)
  plain(doc, function() doc:insert("\n" .. doc.lines[l]) end)
  doc:set_cursor(l + 1, c)
end)
DocView.command("editor:delete-line", "Deletes the line.", "ctrl+shift+k", function(v, doc)
  local l = doc.l
  if #doc.lines == 1 then doc:remove(1, 1, 1, #doc.lines[1] + 1) return end
  if l < #doc.lines then doc:remove(l, 1, l + 1, 1) else doc:remove(l - 1, #doc.lines[l - 1] + 1, l, #doc.lines[l] + 1) end
  doc:set_cursor(math.min(l, #doc.lines), 1)
end)

-- ------------------------------------------------------------------ find and replace (see the top for keys)
-- Ctrl+F asks what to find (every match lights up while you type); Enter goes to the next one.
-- F3 / Shift+F3 the next / the one before. Ctrl+H replaces every match, as one undo. Escape stops the lights.
-- HOW FIND WORKS: find.word is what's being searched for (nil = nothing lit up).
-- matches_in(): every place the word is in a line, ignoring capitals (plain search, no patterns).
local find = { word = nil }
local function matches_in(line, word)
  local out, from = {}, 1
  if not word or word == "" then return out end
  local lower, w = line:lower(), word:lower()
  while true do
    local a, b = lower:find(w, from, true)
    if not a then break end
    out[#out + 1] = { a, b }
    from = b + 1
  end
  return out
end
-- go(): look from the cursor (going back: from the selection's start) line by line, wrapping around the end, for the
-- next (or previous) match, and select it. None at all -> say so.
local function go(doc, back)
  local w = find.word
  if not w or w == "" then return needle.say("Nothing to find: Ctrl+F") end
  local n = #doc.lines
  local sl, sc = doc:selection()
  local l, c = doc.l, doc.c
  if back and sl then l, c = sl, sc end
  for step = 0, n do
    local li = back and ((l - 1 - step) % n) + 1 or ((l - 1 + step) % n) + 1
    local ms = matches_in(doc.lines[li], w)
    if back then
      for i = #ms, 1, -1 do
        if step > 0 or ms[i][1] < c then doc:set_cursor(li, ms[i][1]); doc:set_cursor(li, ms[i][2] + 1, true); return true end
      end
    else
      for _, m in ipairs(ms) do
        if step > 0 or m[1] >= c then doc:set_cursor(li, m[1]); doc:set_cursor(li, m[2] + 1, true); return true end
      end
    end
  end
  needle.say("\"" .. w .. "\" isn't on this page")
end
-- Every match on the main page is underlined while find.word is set.
-- ask_find(): asks "Find:"; each letter typed updates find.word (through suggest, used here just to hear typing),
-- so matches light up live; Enter goes to the next one (or runs then_fn, for replace); Escape clears.
needle.after("page.draw_line", function(_, view, doc, l, x, y)
  if not find.word or view ~= needle.main then return end
  for _, m in ipairs(matches_in(doc.lines[l], find.word)) do
    local x1, x2 = view:x_of(l, m[1]), view:x_of(l, m[2] + 1)
    nc.rect(x + x1, y + view:line_h() - 3, x2 - x1, 2, needle.look.text)
  end
end)
local function ask_find(then_fn)
  local doc = needle.main.doc
  local start = doc:selected_text()
  if start == "" or start:find("\n") then start = find.word or "" end
  needle.ask { label = "Find: ", text = start,
    suggest = function(text) find.word = text ~= "" and text or nil; nc.redraw(); return {} end,   -- lights up as you type
    done = function(text) find.word = text ~= "" and text or nil; if then_fn then then_fn(text) else go(needle.main.doc) end end,
    cancel = function() find.word = nil end }
end
DocView.command("editor:find", "Finds words on the page (every match lights up).", "ctrl+f", function() ask_find() end)
DocView.command("editor:find-next", "The next match.", "f3", function(v, doc) go(doc) end)
DocView.command("editor:find-before", "The match before.", "shift+f3", function(v, doc) go(doc, true) end)
DocView.command("editor:find-off", "Stops lighting up matches.", "escape", function() if find.word then find.word = nil; nc.redraw() end end)
-- HOW REPLACE ALL WORKS: ask what to find, then what to put instead. Walk the lines from the LAST to the first, and the
-- matches in each line from last to first, so each replacement can't move the places of the ones still to do.
-- Everything is one undo step.
DocView.command("editor:replace", "Replaces every match on the page (one undo puts them all back).", "ctrl+h", function()
  ask_find(function(word)
    if word == "" then return end
    needle.ask { label = "Replace \"" .. word .. "\" with: ", done = function(with)
      local doc, count = needle.main.doc, 0
      doc:together(function()
        for l = #doc.lines, 1, -1 do
          local ms = matches_in(doc.lines[l], word)
          for i = #ms, 1, -1 do
            doc:set_cursor(l, ms[i][1]); doc:set_cursor(l, ms[i][2] + 1, true)
            replacing = true
            local ok, err = pcall(doc.insert, doc, with)
            replacing = false
            if not ok then error(err, 0) end
            count = count + 1
          end
        end
      end)
      find.word = nil
      needle.say(count .. " replaced" .. (count > 0 and " (Ctrl+Z puts them back)" or ""))
    end }
  end)
end)
