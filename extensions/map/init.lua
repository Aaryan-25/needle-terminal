-- map: the map from Mask, on the right.
--   Ctrl+Alt+I   what the file you're on is (or the one chosen in the folder tree), and where it came from:
--                a Guix program and its version, text you can read, or a closed program with no recipe.
--   Ctrl+Alt+G   fetch that program's source (mask source) and open it in the folder tree.
--   Ctrl+Alt+S   quick save: a save of the whole system, named by the time (mask save).
--   Commands: "map:saves" opens your saves in the folder tree.
--   The folder tree shows each file in the map's colours: from Guix, yours, or closed / unknown.
-- Mask does the work; this only asks it and shows the answer. Programs run in the background:
-- Needle never waits for them.

local ext = ...

-- ------------------------------------------------------------------ the view
-- HOW THIS FILE FITS: asks the separate "mask" program (Mask, another project) questions in the background with nc.run,
-- and shows the answers in a panel (panels extension). It also colours the folder tree (files extension) through the
-- "files.row_colour" touch point. Both are listed in its extension.txt `needs:`.
-- LABEL: which "key: value" lines from `mask where` are shown, and with what short label.
local Map = needle.View:extend()
Map.name = "map"
local view = Map:new()
view.rows, view.state = {}, "Ctrl+Alt+I on a file shows where it came from"
local panel

-- How each line from `mask where` is shown: its key as a short label, then its value.
local LABEL = { file = "file", save = "save", really = "really", kind = "kind", from = "from", program = "program",
  version = "version", item = "store", recipe = "recipe", source = "source", readable = "readable" }

-- Map:draw(): a status line, then each answer row (label in the quiet colour, value after it); the wheel scrolls.
-- show(): open (or re-show) the "map" panel, keeping the keyboard on the page.
function Map:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.background)
  local lh = font:height() + 4
  font:text(view.state, x + 8, y + 4, look.dim)
  local top = y + lh + 8
  for i, row in ipairs(view.rows) do
    local ly = top + (i - 1 - (view.scroll or 0)) * lh
    if ly > y + h then break end
    if ly >= top then
      if row.key then
        font:text(row.key, x + 8, ly, look.dim)
        font:text(row.value, x + 8 + font:width("readable  "), ly, look.text)
      else
        font:text(row.value, x + 8, ly, look.text)
      end
    end
  end
end
function Map:wheel(dx, dy) view.scroll = math.max(0, (view.scroll or 0) - math.floor(dy * 3)); nc.redraw() end

local function show()
  if not panel then panel = needle.panels.add { title = "map", view = view, on_close = function() panel = nil end } end
  needle.panels.show(panel)
  needle.views.focus(needle.main)
end

-- ------------------------------------------------------------------ asking Mask (in the background)
-- Split a setting like "sudo -n" into words.
local function words(s)
  local list = {}
  for w in tostring(s or ""):gmatch("%S+") do list[#list + 1] = w end
  return list
end

-- The mask command, with the admin words in front when root is needed.
-- mask(): the full command: [the admin words, e.g. "doas -n", only when root is needed] + the map.mask setting + args.
local function mask(args, as_root)
  local argv = as_root and words(ext.get("admin")) or {}
  for _, w in ipairs(words(ext.get("mask"))) do argv[#argv + 1] = w end
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return argv
end

-- Run Mask, then call done(output, code). One question at a time; a new one replaces the old.
-- HOW ASKING WORKS: ask() starts the command and remembers the job (a new question stops the old one). A timer every
-- 0.1 s collects its output; when it ends (or after 600 s, for slow source downloads) it calls done(output, code).
-- Needle never waits.
local job
local function ask(argv, done)
  if job then job.p:close() end
  local p, why = nc.run(argv)
  if not p then view.state = "couldn't start mask: " .. tostring(why) .. " (is Mask installed? setting map.mask)"; nc.redraw() return end
  job = { p = p, out = {}, done = done, started = nc.time() }
end

needle.every(0.1, function()
  if not job then return end
  local o = job.p:read(); if o then job.out[#job.out + 1] = o end
  local e = job.p:read_errors(); if e then job.out[#job.out + 1] = e end
  local alive, code = job.p:alive()
  if alive and nc.time() - job.started < 600 then return end   -- a source download can take a while
  if not alive then local o2 = job.p:read(); if o2 then job.out[#job.out + 1] = o2 end end
  job.p:close()
  local j = job
  job = nil
  j.done(table.concat(j.out), alive and "too slow" or code)
  nc.redraw()
end)

-- ------------------------------------------------------------------ which file
-- The file chosen in the folder tree when it has the keyboard; otherwise the page's file.
-- chosen(): the file chosen in the folder tree if the tree has the keyboard, otherwise the page's file.
local function chosen()
  if needle.files and needle.focus and needle.focus.name == "folder tree" then
    local row = needle.files.selected()
    if row then return row.path end
  end
  local doc = needle.current_doc()
  return doc and doc.path
end

-- ------------------------------------------------------------------ the commands
local shown_path
-- where(): ask `mask where <file>`; each "key: value" line it prints becomes a row; other lines are shown as they are.
-- source(): ask `mask source <file>`; the LAST line it prints is the folder with the source, opened in the folder tree.
-- quick_save(): ask `mask -y save` as root; shows the "saved '...'" part of the answer, or why it couldn't.
local function where(path)
  path = path or chosen()
  if not path then view.state = "this page has no file yet: save it first"; show(); nc.redraw() return end
  shown_path = path
  view.state = "asking mask about " .. (path:match("[^/]+$") or path) .. " …"
  show()
  ask(mask { "where", path }, function(out, code)
    view.rows, view.scroll = {}, 0
    for line in (out .. "\n"):gmatch("(.-)\n") do
      local k, v = line:match("^(%a+): (.*)$")
      if k and LABEL[k] then view.rows[#view.rows + 1] = { key = LABEL[k], value = v }
      elseif line ~= "" then view.rows[#view.rows + 1] = { value = line } end
    end
    view.state = (code == 0) and ("the map · " .. os.date("%H:%M:%S") .. " · Ctrl+Alt+G opens the source")
      or ("mask couldn't say (" .. tostring(code) .. ")")
  end)
end

local function source()
  local path = shown_path or chosen()
  if not path then needle.say("Choose a file first (Ctrl+Alt+I)") return end
  view.state = "fetching the source (the first time can take a while) …"
  show()
  ask(mask { "source", path }, function(out, code)
    local folder = out:match("([^\n]+)\n*$")              -- Mask prints the folder last
    if code == 0 and folder and needle.files.open_folder(folder) then
      view.state = "source opened in the folder tree: " .. folder
      needle.say("Source of " .. (path:match("[^/]+$") or path) .. " is in the folder tree")
    else
      view.state = "no source: " .. ((out:match("mask: ([^\n]+)")) or tostring(code))
    end
  end)
end

local function quick_save()
  view.state = "saving …"
  show()
  ask(mask({ "-y", "save" }, true), function(out, code)
    view.state = (code == 0) and ((out:match("(saved '[^']+')")) or "saved")
      or ("couldn't save: " .. ((out:match("mask: ([^\n]+)")) or ("needs root: setting map.admin")))
    needle.say(view.state)
  end)
end

local free = function() return not needle.line.asking and not needle.views.top() end
needle.command("map", "The map: what this file is and where it came from (from Mask).", function() where() end, free)
needle.command("map:source", "Fetches the source of the program this file belongs to, and opens it.", source, free)
needle.command("map:save", "Quick save: a save of the whole system, named by the time.", quick_save, free)
needle.command("map:saves", "Opens your saves in the folder tree.", function()
  if needle.files.open_folder(ext.get("saves")) then needle.say("Your saves are in the folder tree") end
end, free)
needle.key("ctrl+alt+i", "map")
needle.key("ctrl+alt+g", "map:source")
needle.key("ctrl+alt+s", "map:save")

-- ------------------------------------------------------------------ the folder tree in the map's colours
-- From Guix (readable, with a recipe and source), yours, or closed / unknown (firmware, programs with no recipe).
-- Worked out here, from the file itself, so the tree stays fast: no program is asked for each row.
-- HOW THE TREE COLOURS ARE DECIDED (no program is run, so it stays fast): inside the Guix store -> "guix" (or "closed"
-- if it looks like firmware/microcode); a folder elsewhere -> usual colour; a file starting with the ELF mark is a
-- compiled program -> "closed"; a file with a zero byte in its first 512 is data -> usual colour; else "yours" (text).
-- Answers are kept in kind_of until any watched file changes or a map. setting changes.
local kind_of = {}                                     -- path -> "guix" | "yours" | "closed" | false (kept until files change)
local function classify(path, folder)
  local real = nc.real_path(path) or path
  local store = ext.get("store")
  if real:sub(1, #store + 1) == store .. "/" then
    return (real:find("firmware", 1, true) or real:find("microcode", 1, true)) and "closed" or "guix"
  end
  if folder then return false end
  local f = io.open(real, "rb")
  if not f then return false end
  local head = f:read(512) or ""
  f:close()
  if head:sub(1, 4) == "\127ELF" then return "closed" end      -- a program with no recipe
  if head:find("\0", 1, true) then return false end            -- data, not code: the usual colour
  return "yours"
end

needle.replace("files.row_colour", function(original, row)
  if not ext.get("colours") then return original(row) end
  if kind_of[row.path] == nil then kind_of[row.path] = classify(row.path, row.folder) end
  local kind = kind_of[row.path]
  if not kind then return original(row) end
  return ext.get("colour_" .. kind)
end)
needle.on("file.changed", function() kind_of = {} end)
needle.on("setting.changed", function(name) if name:find("^map%.") then kind_of = {}; nc.redraw() end end)

-- Follow: while the map is open, moving to another file shows that file.
-- Follow: while the map panel is open, opening another file asks about that file.
needle.after("open", function(_, path)
  if panel and ext.get("follow") and type(path) == "string" and path ~= shown_path then where(path) end
end)

ext.cleanup(function() if job then job.p:close() end end)
