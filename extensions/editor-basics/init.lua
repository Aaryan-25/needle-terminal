-- editor-basics: what every code editor has. Each part is a setting, so you can turn off the ones you don't want.
--   line numbers          page.margin + page.draw_margin (the current line's number is brighter)
--   the current line      a faint band behind it (before page.draw_line)
--   matching brackets     ( [ { next to the cursor: it and its partner are underlined (after page.draw_line)
--   auto-indent           Enter keeps the line's indent, one more after an opening bracket (replace doc.insert)
--   closing pairs         typing ( [ { " ' adds the closing one; typing it again steps over it;
--                         with words selected, they're wrapped instead
--   indenting             Tab / Shift+Tab with lines selected indents / un-indents them
--   lines                 Alt+↑ / Alt+↓ move the line, Ctrl+Shift+D copies it, Ctrl+Shift+K deletes it

local ext = ...
local DocView = needle.DocView
ext.setting("line_numbers", true, "Line numbers on the left of the page.")
ext.setting("current_line", true, "A faint band behind the line the cursor is on.")
ext.setting("brackets", true, "Underline the bracket next to the cursor and its partner.")
ext.setting("auto_indent", true, "Enter keeps the indent (and adds one after an opening bracket).")
ext.setting("close_pairs", true, "Typing ( [ { \" ' adds the closing one.")
ext.setting("indent", "tab", "What one indent is: tab, or a number of spaces (2, 4 …).")

local function on(name) return ext.get(name) end
local function indent_unit()
  local n = tonumber(ext.get("indent"))
  return n and string.rep(" ", n) or "\t"
end
local function focused_page(view) return needle.focus == view end

-- ------------------------------------------------------------------ line numbers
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
needle.before("page.draw_line", function(view, doc, l, x, y)
  if on("current_line") and l == doc.l and focused_page(view) and not doc:selection() then
    nc.rect(view.text_x, y, view.x + view.w - view.text_x, view:line_h(), "#ffffff12")
  end
end)

-- ------------------------------------------------------------------ matching brackets
local OPEN, CLOSE = { ["("] = ")", ["["] = "]", ["{"] = "}" }, { [")"] = "(", ["]"] = "[", ["}"] = "{" }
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
local typing = false                                   -- (only letters you type are helped, not pastes or programs)
needle.replace("text", function(original, t) typing = true; local r = original(t); typing = false; return r end)

local PAIRS = { ["("] = ")", ["["] = "]", ["{"] = "}", ['"'] = '"', ["'"] = "'" }
needle.replace("doc.insert", function(original, doc, text)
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
local function selected_lines(doc)
  local l1, _, l2, c2 = doc:selection()
  if not l1 then return nil end
  if c2 == 1 and l2 > l1 then l2 = l2 - 1 end         -- (a selection ending at a line's start doesn't take that line)
  return l1, l2
end
local function each_line(doc, l1, l2, fn)
  for l = l1, l2 do
    local s = doc.lines[l]
    local new = fn(s)
    if new ~= s then doc:remove(l, 1, l, #s + 1); doc:set_cursor(l, 1); doc:insert(new) end
  end
  doc:set_cursor(l1, 1); doc:set_cursor(l2, #doc.lines[l2] + 1, true)
end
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
local function move_line(doc, by)
  local l = doc.l
  local to = l + by
  if to < 1 or to > #doc.lines then return end
  local a, b = doc.lines[l], doc.lines[to]
  local c = doc.c
  local first = math.min(l, to)
  doc:remove(first, 1, first + 1, #doc.lines[first + 1] + 1)
  doc:set_cursor(first, 1)
  doc:insert(by > 0 and (b .. "\n" .. a) or (a .. "\n" .. b))
  doc:set_cursor(to, c)
end
DocView.command("editor:line-up", "Moves the line up.", "alt+up", function(v, doc) move_line(doc, -1) end)
DocView.command("editor:line-down", "Moves the line down.", "alt+down", function(v, doc) move_line(doc, 1) end)
DocView.command("editor:copy-line", "Copies the line below itself.", "ctrl+shift+d", function(v, doc)
  local l, c = doc.l, doc.c
  doc:set_cursor(l, #doc.lines[l] + 1)
  doc:insert("\n" .. doc.lines[l])
  doc:set_cursor(l + 1, c)
end)
DocView.command("editor:delete-line", "Deletes the line.", "ctrl+shift+k", function(v, doc)
  local l = doc.l
  if #doc.lines == 1 then doc:remove(1, 1, 1, #doc.lines[1] + 1) return end
  if l < #doc.lines then doc:remove(l, 1, l + 1, 1) else doc:remove(l - 1, #doc.lines[l - 1] + 1, l, #doc.lines[l] + 1) end
  doc:set_cursor(math.min(l, #doc.lines), 1)
end)
