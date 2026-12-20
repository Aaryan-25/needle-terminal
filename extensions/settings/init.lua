-- settings: one place to read about anything in Needle, and change what it lets you change.
--   Ctrl+, opens it. Left: "Needle" (its own settings, like the look) and every extension.
--   Right: two tabs for the one you picked.
--     INFO      what it is, on or off (and why not), its keys and commands, what it needs, what it touches
--     SETTINGS  each setting: its value, what kind of value it takes, and what it does
--   Keys:  ↑ ↓ choose · ← → between the two sides · Tab INFO / SETTINGS · Enter change (on/off flips, a choice goes
--          round, anything else is asked) · Delete back to its default · Esc close
-- Turning extensions on and off, installing and removing them is the manager's job (Ctrl+Shift+X).
-- Everything here comes from needle.settings and needle.extensions: no other extension is needed.

-- HOW THIS FILE FITS: one overlay view reading lua/settings.lua (needle.settings) and lua/extensions.lua
-- (needle.extensions). view.side: 1 = the list on the left, 2 = the tab on the right. view.left: the chosen extension
-- row; view.right: the chosen setting; view.tab: 1 INFO, 2 SETTINGS; view.find: what you typed to search.
local ext = ...
local E, S = needle.extensions, needle.settings

local V = needle.View:extend()
V.name = "settings"
local view = V:new()
view.side, view.left, view.right, view.tab, view.info_top, view.find = 1, 1, 1, 2, 0, ""

local TABS = { "INFO", "SETTINGS" }
local STATUS = { on = "on", off = "off", failed = "FAILED", waiting = "waiting", stopped = "stopped" }

-- groups(): "Needle" first, then every extension. chosen_group(): the chosen one (kept inside the list).
-- found(): typing searches settings of EVERY extension at once (by name or description), A-Z.
-- chosen_setting(): the chosen setting in the list shown (search results, or the chosen extension's settings).
-- show(): a value as words (true/false as on/off, "" as (empty)).
local function groups()                                  -- "Needle", then every extension
  local out = { { name = "Needle", owner = "needle" } }
  for _, r in ipairs(E.list) do out[#out + 1] = { name = r.name, owner = r.name, rec = r } end
  return out
end
local function chosen_group()
  local gs = groups()
  view.left = math.max(1, math.min(view.left, #gs))
  return gs[view.left]
end
local function found()                                   -- typing finds settings of every extension at once
  local out, f = {}, view.find:lower()
  for _, s in pairs(S.list) do
    if s.name:lower():find(f, 1, true) or (s.about or ""):lower():find(f, 1, true) then out[#out + 1] = s end
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end
local function chosen_setting()
  local list = view.find ~= "" and found() or S.of(chosen_group().owner)
  view.right = math.max(1, math.min(view.right, #list))
  return list[view.right], list
end
local function show(v)
  if type(v) == "boolean" then return v and "on" or "off" end
  if v == "" then return "(empty)" end
  return tostring(v)
end

-- ------------------------------------------------------------------ what INFO says
-- a list of { text, style } lines: style is "head", "text", "dim" or "bad"
-- HOW info() WORKS: the INFO tab's lines. For "Needle": what it is, where its files are. For an extension: name and
-- status, about, why it isn't on (and its extension.txt mistakes), its commands with keys, what it needs and who needs it,
-- what it hooks, what it is (kind, power, version), its wall (red if it has none), and its folder.
local function info(g)
  local d = {}
  local function add(text, style, right) d[#d + 1] = { text = text, style = style or "text", right = right } end
  if not g.rec then
    add("NEEDLE", "head")
    add("The notepad itself: open, type, save, undo, one window. Everything else is an extension.")
    add("version " .. tostring(needle.version), "dim")
    add("")
    add("ITS SETTINGS", "head")
    add(#S.of("needle") .. " (the look: font, sizes, colours). See the SETTINGS tab.")
    add("")
    add("WHERE THINGS ARE", "head")
    add("settings: " .. nc.config_dir .. "/settings.txt", "dim")
    add("your extensions: " .. nc.config_dir .. "/extensions", "dim")
    return d
  end
  local r = g.rec
  add(r.name:upper() .. "   " .. (STATUS[r.status] or r.status), "head")
  add(r.about or "(it doesn't say what it does: add an `about:` line to its extension.txt)", r.about and "text" or "dim")
  add("")
  if r.status ~= "on" then
    add("WHY IT ISN'T ON", "head")
    if r.status == "off" then add("It's turned off. The manager (Ctrl+Shift+X) turns it on.")
    else add(tostring(r.why or "nobody said"), "bad") end
    for _, p in ipairs(r.problems or {}) do add((p.where and (p.where .. ": ") or "") .. p.text, p.fatal and "bad" or "dim") end
    add("")
  elseif #(r.problems or {}) > 0 then
    add("SMALL MISTAKES IN ITS extension.txt", "head")
    for _, p in ipairs(r.problems) do add((p.where and (p.where .. ": ") or "") .. p.text, "dim") end
    add("")
  end
  local cmds = needle.commands.of(r.name)
  add("ITS KEYS AND COMMANDS (" .. #cmds .. ")", "head")
  if #cmds == 0 then add(r.status == "on" and "none" or "(shown while it's on)", "dim") end
  for _, c in ipairs(cmds) do
    add(c.about, "text", needle.commands.keys_for(c.name))
  end
  add("")
  add("WHAT IT NEEDS", "head")
  if #r.needs == 0 then add("nothing but Needle", "dim") end
  for _, n in ipairs(r.needs) do
    local dep = E.by_name[n]
    add(n .. ": " .. (dep and (STATUS[dep.status] or dep.status) or "not installed"), (dep and dep.status == "on") and "text" or "bad")
  end
  local by = E.needed_by(r.name)
  if #by > 0 then
    local names = {}
    for _, b in ipairs(by) do names[#names + 1] = b.name end
    add("needed by " .. table.concat(names, ", "), "dim")
  end
  add("")
  local hooks = needle.touch.hooks_of(r.name)
  add("WHAT IT TOUCHES (" .. #hooks .. ")", "head")
  if #hooks == 0 then add(r.status == "on" and "nothing in Needle's own work" or "(shown while it's on)", "dim") end
  for _, h in ipairs(hooks) do add(h.how .. " " .. h.point, h.fails > 0 and "bad" or "text") end
  add("")
  add("WHAT IT IS", "head")
  add((r.kind == "lua" and "Lua, runs inside Needle" or (r.kind .. ": a separate program, `" .. tostring(r.run) .. "`")) ..
      " · power " .. r.power .. " · version " .. tostring(r.version or "?") .. (r.author and (" · by " .. r.author) or ""))
  if r.kind == "program" then
    add("ITS WALL", "head")
    add(r.wall or ("it asks for: network " .. tostring(r.network) .. ", reads " .. tostring(r.reads) .. " (shown fully once it runs)"),
      (r.wall and r.wall:find("^no wall")) and "bad" or "text")
  end
  add((r.origin == "yours" and "yours: " or "comes with Needle: ") .. r.dir, "dim")
  add("The extension menu (Ctrl+E) shows everything about it, for making extensions.", "dim")
  return d
end

-- ------------------------------------------------------------------ drawing
-- wrap(): text cut into lines that fit. layout(): the shared sizes (line height, top, bottom, left width, right side),
-- used by both drawing and the mouse so a click lands on what was drawn.
local function wrap(font, text, width)
  local out, line = {}, ""
  for word in tostring(text):gmatch("%S+") do
    local try = line == "" and word or (line .. " " .. word)
    if font:width(try) > width and line ~= "" then out[#out + 1] = line; line = word else line = try end
  end
  out[#out + 1] = line
  return out
end

local function layout(v)
  local font = needle.look.font
  local lh = font:height() + 4
  local top = v.y + 20 + lh * 3
  local bottom = v.y + v.h - needle.views.line_height() - lh * 2
  local lw = math.min(260, math.floor(v.w * 0.3))
  return lh, top, bottom, lw, v.x + lw + 24, v.w - lw - 40
end

local setting_rows = {}                                  -- where each setting was drawn (for the mouse)

function V:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  local lh, top, bottom, lw, rx, rw = layout(self)
  nc.rect(x, y, w, h, look.background)
  font:text("SETTINGS", x + 16, y + 12, look.text)
  font:text(view.find ~= "" and ("find: " .. view.find .. "_   (in every extension · Esc clears)") or "type to find a setting", x + 140, y + 12, look.dim)
  -- left: Needle and the extensions
  local gs = groups()
  local first = math.max(1, view.left - math.floor((bottom - top) / lh) + 1)
  for i = first, #gs do
    local g, ry = gs[i], top + (i - first) * lh
    if ry + lh > bottom then break end
    local picked = i == view.left
    if picked then nc.rect(x + 8, ry, lw - 8, lh, view.side == 1 and look.text or look.dim) end
    local color = picked and look.background or look.text
    font:text(g.name, x + 16, ry + 2, color)
    local st = g.rec and (STATUS[g.rec.status] or g.rec.status) or ""
    font:text(st, x + lw - 8 - font:width(st), ry + 2, picked and color or look.dim)
  end
  nc.rect(rx - 12, top - lh * 2, 1, bottom - top + lh * 2, look.dim)
  -- right: the tabs
  local g = chosen_group()
  local tx = rx
  for i, t in ipairs(TABS) do
    local tw = font:width(t) + 16
    if i == view.tab then nc.rect(tx - 8, top - lh * 2, tw, lh, view.side == 2 and look.text or look.dim) end
    font:text(t, tx, top - lh * 2 + 2, i == view.tab and look.background or look.dim)
    tx = tx + tw + 8
  end
  font:text(g.name, rx + rw - font:width(g.name), top - lh * 2 + 2, look.dim)
  nc.clip(rx - 6, top - 4, rw + 6, bottom - top + 4)
  setting_rows = {}
  if view.tab == 1 then
    local lines = {}
    for _, d in ipairs(info(g)) do
      local room = rw - 8 - (d.right and d.right ~= "" and font:width(d.right) + 24 or 0)
      for n, t in ipairs(wrap(font, d.text, room)) do lines[#lines + 1] = { text = t, style = d.style, right = n == 1 and d.right or nil } end
    end
    local fit = math.floor((bottom - top) / lh)
    view.info_top = math.max(0, math.min(view.info_top, #lines - fit))
    for i = view.info_top + 1, math.min(#lines, view.info_top + fit) do
      local l, ry = lines[i], top + (i - view.info_top - 1) * lh
      local color = l.style == "dim" and look.dim or l.style == "bad" and (look.error or "#ff6060") or look.text
      font:text(l.text, rx, ry + 2, color)
      if l.style == "head" then nc.rect(rx, ry + lh - 2, font:width(l.text), 1, look.dim) end
      if l.right and l.right ~= "" then font:text(l.right, rx + rw - 8 - font:width(l.right), ry + 2, look.dim) end
    end
    if #lines > fit then font:text("↑↓ more", rx + rw - font:width("↑↓ more"), bottom + 2, look.dim) end
  else
    local s0, list = chosen_setting()
    local function rows(s) return math.min(2, #wrap(font, s.about or "", rw - 24)) end
    local function height(s) return lh * (1 + rows(s)) + 10 end
    local first_s, used = view.right, height(list[view.right] or {})   -- the chosen one is always shown
    while first_s > 1 and used + height(list[first_s - 1]) <= bottom - top do first_s = first_s - 1; used = used + height(list[first_s]) end
    local ry = top
    for i = first_s, #list do
      local s = list[i]
      local row_h = height(s)
      if ry + row_h > bottom + 4 then break end
      local picked = s == s0 and view.side == 2
      if picked then nc.rect(rx - 6, ry, rw + 6, row_h - 6, look.text) end
      local color, quiet = picked and look.background or look.text, picked and look.background or look.dim
      local value = S.get(s.name)
      local text = (view.find ~= "" and s.name or s.name:gsub("^[^%.]+%.", "")) .. " = " .. show(value)
      font:text(text, rx, ry + 2, color)
      local after = rx + font:width(text) + 10
      if s.kind.type == "colour" or (s.kind.colour_ok and tostring(value):match("^#")) then   -- a little swatch
        nc.rect(after, ry + 4, lh * 2, lh - 8, quiet)
        nc.rect(after + 1, ry + 5, lh * 2 - 2, lh - 10, tostring(value))
        after = after + lh * 2 + 10
      end
      if S.changed(s.name) then font:text("(changed)", after, ry + 2, quiet) end
      local kind = s.kind.text                            -- shortened if it would run into the value
      local room = rw - 8 - (after - rx) - 90
      if font:width(kind) > room then
        kind = s.kind.type == "choice" and ("one of " .. #s.kind.choices .. (s.kind.colour_ok and ", or a colour" or " · Enter goes round")) or kind
        while #kind > 3 and font:width(kind) > room do kind = kind:sub(1, -3) end
      end
      font:text(kind, rx + rw - 8 - font:width(kind), ry + 2, quiet)
      font:text(wrap(font, s.about or "", rw - 24)[1] or "", rx + 16, ry + lh + 1, quiet)
      local more = wrap(font, s.about or "", rw - 24)[2]
      if more then font:text(more, rx + 16, ry + lh * 2, quiet) end
      setting_rows[#setting_rows + 1] = { i = i, y = ry, h = row_h }
      ry = ry + row_h
    end
    if #list == 0 then font:text(g.rec and "It has no settings." or "(none)", rx, top + 2, look.dim) end
  end
  nc.clip(x, y, w, h)
  nc.rect(x + 16, bottom + 6, w - 32, 1, look.dim)
  local hint = view.tab == 2 and "↑↓ choose · ← → sides · Tab INFO/SETTINGS · Enter change · Delete default · Esc close"
    or "↑↓ choose (or scroll) · ← → sides · Tab INFO/SETTINGS · Esc close"
  font:text(hint, x + 16, bottom + 12, look.dim)
end

-- Clicks: on the left, choose an extension; on the tab names, switch tab; on a setting row (positions kept by draw in
-- setting_rows), choose it, and a double click changes it. Typed letters search; the wheel scrolls INFO.
function V:mouse(kind, mx, my, button, clicks)
  if kind == "wheel" then return end
  if kind ~= "down" then return end
  local font = needle.look.font
  local lh, top, bottom, lw, rx = layout(self)
  if mx < rx - 12 then
    local gs = groups()
    local first = math.max(1, view.left - math.floor((bottom - top) / lh) + 1)
    local i = math.floor((my - top) / lh) + first
    if my >= top and gs[i] then view.side, view.left, view.right, view.info_top = 1, i, 1, 0 end
  elseif my < top - lh then                              -- the tabs
    local tx = rx
    for i, t in ipairs(TABS) do
      local tw = font:width(t) + 16
      if mx >= tx - 8 and mx < tx - 8 + tw then view.tab, view.side = i, 2 end
      tx = tx + tw + 8
    end
  elseif view.tab == 2 then
    for _, r in ipairs(setting_rows) do
      if my >= r.y and my < r.y + r.h then
        view.side, view.right = 2, r.i
        if clicks == 2 then needle.run("settings:change") end
      end
    end
  end
  nc.redraw()
end
function V:text(t)
  view.find, view.tab, view.side, view.right = view.find .. t, 2, 2, 1
  nc.redraw()
end
function V:wheel(_, dy)
  if view.tab == 1 then view.info_top = math.max(0, view.info_top - dy * 3) end
  nc.redraw()
end

-- ------------------------------------------------------------------ changing one
-- ask(): asks for a new value on the bottom line; if settings.lua refuses it, say why and ask again with what you typed.
-- HOW change() WORKS: on/off -> flip it at once; a list of choices -> the next choice (going round); anything else -> ask.
local function ask(s, start)
  needle.ask { label = s.name .. " (" .. s.kind.text .. ") = ", text = start, done = function(answer)
    local ok, why = S.set(s.name, answer)
    if ok then needle.say(s.name .. " = " .. show(S.get(s.name)))
    else needle.say(why, 6); ask(s, answer) end            -- refused: say why and let them fix it
  end }
end
local function change(s)
  local v, k = S.get(s.name), s.kind
  if k.type == "bool" then S.set(s.name, not v); return needle.say(s.name .. " is " .. show(not v)) end
  if k.type == "choice" and not k.colour_ok then          -- go round the choices
    local at = 1
    for i, c in ipairs(k.choices) do if c == tostring(v) then at = i end end
    S.set(s.name, k.choices[at % #k.choices + 1])
    return needle.say(s.name .. " = " .. show(S.get(s.name)))
  end
  ask(s, v == nil and "" or tostring(v))
end

-- ------------------------------------------------------------------ keys
-- The settings keys only work while this is the top overlay. Enter on the left or on INFO moves to the SETTINGS tab;
-- on a setting, changes it. Delete puts a setting back to its default (set to nil).
local function open() return needle.views.top() == view and not needle.line.asking end
local function vcmd(name, about, keys, fn)
  needle.command("settings:" .. name, about, function() fn(); nc.redraw() end, open)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "settings:" .. name) end
end
vcmd("close", "Clears what you typed to find, or closes settings.", "escape", function()
  if view.find ~= "" then view.find, view.right = "", 1 else needle.close_overlay(view) end
end)
vcmd("back", "Deletes a letter of what you're finding.", "backspace", function()
  view.find = view.find:sub(1, (utf8.offset(view.find, -1) or 1) - 1)
end)
vcmd("left", "The list of extensions.", "left", function() view.side = 1 end)
vcmd("right", "The tab on the right.", "right", function() view.side = 2 end)
vcmd("tab", "INFO or SETTINGS.", "tab shift+tab", function() view.tab, view.side, view.info_top = view.tab % 2 + 1, 2, 0 end)
vcmd("up", "The one above (or scrolls INFO).", "up", function()
  if view.side == 1 then view.left, view.right, view.info_top = math.max(1, view.left - 1), 1, 0
  elseif view.tab == 1 then view.info_top = math.max(0, view.info_top - 1)
  else view.right = math.max(1, view.right - 1) end
end)
vcmd("down", "The one below (or scrolls INFO).", "down", function()
  if view.side == 1 then view.left, view.right, view.info_top = view.left + 1, 1, 0
  elseif view.tab == 1 then view.info_top = view.info_top + 1
  else view.right = view.right + 1 end
end)
vcmd("change", "Changes the chosen setting.", "return", function()
  if view.side == 1 or view.tab == 1 then view.side, view.tab = 2, 2 return end
  local s = chosen_setting()
  if s then change(s) end
end)
vcmd("default", "Puts the chosen setting back to its default.", "delete", function()
  local s = chosen_setting()
  if view.side == 2 and view.tab == 2 and s then
    S.set(s.name, nil)
    needle.say(s.name .. " is back to " .. show(S.get(s.name)))
  end
end)

-- settings [extension name [info]]: opens it, on that extension if one is named (on its INFO tab with "info")
-- "settings [name [info]]": other extensions (the manager) open it straight on one extension, on a tab.
needle.command("settings", "Opens settings (on an extension, if you name one).", function(name, tab)
  E.find_new()
  view.side, view.info_top, view.find = 1, 0, ""
  if name then
    for i, g in ipairs(groups()) do if g.name == name then view.left, view.side, view.right = i, 2, 1 end end
  end
  if tab == "info" then view.tab = 1 elseif name then view.tab = 2 end
  needle.overlay(view)
end, function() return not needle.line.asking end)
needle.key("ctrl+,", "settings")
