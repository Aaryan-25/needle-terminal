-- files: a folder tree on the left, like VS Code's.
--
-- What you see: the folder's name on top, then its folders (▸ closed, ▾ open) and files, folders first.
-- The file on the page is marked with •. It updates itself when files change on disk (needle.watch).
-- Drag its right edge to make it wider or narrower.
--
-- Keys anywhere:  Ctrl+B show / hide it   Ctrl+Shift+E put the keyboard in it   (and "files:open-folder")
-- Keys in it:     ↑ ↓ choose   → open a folder / go in   ← close it / go to its parent   Enter open
--                 Ctrl+Enter open beside (in a panel)   n new file   m new folder   F2 rename   Delete delete
--                 h show / hide hidden files   Escape back to the page
-- The mouse:      click a folder to open or close it, click a file to open it, the wheel scrolls.
--
-- For other extensions: needle.files.root (the folder), needle.files.open_folder(path), needle.files.selected().
-- Touch point "files.row" (row) → words: what a row says (an icons or git-status extension changes it).
-- Touch point "files.row_colour" (row) → a colour, or nil for the usual one (the map extension uses it).

local ext = ...

-- HOW THIS FILE FITS: a Lua extension that docks a View (the tree) on the left. It reads folders with nc.list, watches
-- them with needle.watch (services.lua -> watch.c) and opens files with needle.open. Other extensions (map,
-- tiny-screen) use needle.files. files.open: the set of folders shown open; rows: the flat list of visible lines;
-- pick: the chosen row; top: the first row on screen.
local files = { open = {}, watches = {}, rows = {}, pick = 1, top = 1 }
needle.files = files

-- the folder to show: the first file's folder, else where Needle was started
-- The root folder: the first file given on the command line's folder, else where Needle was started, else home.
local start_file = FILES and FILES[1]
local function folder_of(p) return p:match("^(.*)/[^/]*$") or "." end
files.root = nc.real_path(start_file and folder_of(start_file) or (os.getenv("PWD") or nc.home)) or nc.home
files.open[files.root] = true

-- remembered between runs (data/files/state.txt): the folder, then the folders that were open in it.
-- Started with no file from your home folder (a desktop launcher does that), the tree comes back as you left it.
-- HOW THE TREE IS REMEMBERED: state.txt = the root on the first line, then each open folder.
-- load_state(): if Needle was started from home with no file (like a desktop launcher), go back to the saved root and
-- its open folders; if started in the same root as saved, just reopen the saved folders. save_state(): writes it.
local state_file = nc.config_dir .. "/data/files/state.txt"
local function load_state()
  local f = io.open(state_file, "r")
  if not f then return end
  local root = f:read("l")
  local open = {}
  for l in f:lines() do if nc.info(l) then open[l] = true end end
  f:close()
  if root and nc.info(root) and not start_file and files.root == nc.real_path(nc.home) then
    files.root, files.open = root, open
    files.open[root] = true
  elseif root == files.root then
    for k in pairs(open) do files.open[k] = true end
  end
end
local function save_state()
  nc.make_folder(nc.config_dir .. "/data/files")
  local f = io.open(state_file, "w")
  if not f then return end
  f:write(files.root, "\n")
  for k in pairs(files.open) do if k ~= files.root then f:write(k, "\n") end end
  f:close()
end
load_state()

-- join(): "dir/name" (without doubling the "/" at the very top). name_of(): the last part of a path.
-- watch()/unwatch(): one watch per folder shown (false if it couldn't be watched, so it isn't tried again).
local function join(dir, name) return dir == "/" and ("/" .. name) or (dir .. "/" .. name) end
local function name_of(path) return path:match("[^/]+$") or path end

-- ------------------------------------------------------------------ the rows (rebuilt when something changes)
local function watch(dir)
  if not files.watches[dir] then files.watches[dir] = needle.watch(dir) or false end
end
local function unwatch(dir)
  if files.watches[dir] then files.watches[dir]:stop() end
  files.watches[dir] = nil
end

-- HOW rebuild() WORKS: save the state, then walk from the root: list each folder, sort it (folders first, then A-Z
-- ignoring capitals), skip hidden "." names unless shown, add a row for each, and go into folders that are open
-- (watching them). Then keep the same row chosen if it's still there (else the first).
function files.rebuild()
  save_state()
  local rows = {}
  local hidden = ext.get("show_hidden")
  local function walk(dir, depth)
    local list = nc.list(dir) or {}
    table.sort(list, function(a, b)                     -- folders first, then by name (ignoring case)
      if a.folder ~= b.folder then return a.folder end
      return a.name:lower() < b.name:lower()
    end)
    for _, e in ipairs(list) do
      if hidden or e.name:sub(1, 1) ~= "." then
        local path = join(dir, e.name)
        rows[#rows + 1] = { path = path, name = e.name, folder = e.folder, depth = depth }
        if e.folder and files.open[path] then watch(path); walk(path, depth + 1) end
      end
    end
  end
  watch(files.root)
  walk(files.root, 0)
  local keep = files.rows[files.pick] and files.rows[files.pick].path
  files.rows = rows
  files.pick = 1
  for i, r in ipairs(rows) do if r.path == keep then files.pick = i end end
  nc.redraw()
end

function files.selected() return files.rows[files.pick] end

-- open_folder(): a new root: must be a real folder; stop all old watches; only the root open; rebuild.
function files.open_folder(path)
  local real = nc.real_path((path:gsub("^~", nc.home)))
  local info = real and nc.info(real)
  if not (info and info.folder) then needle.say("Not a folder: " .. path) return false end
  for dir in pairs(files.watches) do unwatch(dir) end
  files.root, files.open, files.top, files.pick = real, { [real] = true }, 1, 1
  files.rebuild()
  return true
end

-- Two touch points so other extensions can change what a row says and its colour (the defaults: its name, usual colour).
needle.action("files.row", "What one row of the folder tree says.", function(row)
  return row.name
end, { args = "row {path, name, folder, depth}", answer = "words" })
needle.action("files.row_colour", "The colour of one row's words (nil: the usual colour).", function(row)
  return nil
end, { args = "row {path, name, folder, depth}", answer = "colour or nil" })

-- something changed on disk in a folder we show: read it again
-- A change on disk inside any watched folder -> rebuild 0.1 s later. `pending` makes a burst of changes cause just one.
local pending = false
needle.on("file.changed", function(path)
  if pending then return end
  for dir in pairs(files.watches) do
    if path == dir or path:sub(1, #dir + 1) == dir .. "/" then
      pending = true                                   -- (many changes at once: one rebuild)
      needle.later(0.1, function() pending = false; files.rebuild() end)
      return
    end
  end
end)

-- ------------------------------------------------------------------ the view
local Tree = needle.View:extend()
Tree.name = "folder tree"
local tree = Tree:new()
files.view = tree
local dock
local EDGE = 6

-- row_h()/header_h(): sizes from the font. rows_shown(): how many rows fit. keep_in_sight(): scroll so the chosen
-- row is visible.
local function row_h() return needle.look.font:height() + 4 end
local function header_h() return needle.look.font:height() + 12 end
local function rows_shown() return math.max(1, math.floor(((tree.h or 400) - header_h()) / row_h())) end
local function keep_in_sight()
  if files.pick < files.top then files.top = files.pick end
  if files.pick >= files.top + rows_shown() then files.top = files.pick - rows_shown() + 1 end
  files.top = math.max(1, files.top)
end

-- HOW Tree:draw() WORKS: background, the edge line, the root's name in capitals; then each visible row: the chosen one
-- highlighted (full bar if the tree has the keyboard, else a thin mark), indented by depth, an arrow for folders,
-- the words and colour from the two touch points (guarded: a broken hook can't break the tree), and a dot on the file
-- that is on the page.
function Tree:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.background)
  nc.rect(x + w - 1, y, 1, h, look.dim)                 -- its right edge (drag it)
  font:text(name_of(files.root):upper(), x + 10, y + 6, look.dim)
  local current = needle.current_doc().path
  current = current and (nc.real_path(current) or current)
  local rh, top = row_h(), y + header_h()
  local focused = needle.focus == tree
  for i = files.top, math.min(#files.rows, files.top + rows_shown() - 1) do
    local r = files.rows[i]
    local ry = top + (i - files.top) * rh
    local picked = i == files.pick
    if picked and focused then nc.rect(x, ry, w - 1, rh, look.text)
    elseif picked then nc.rect(x, ry, 3, rh, look.dim) end
    local color = (picked and focused) and look.background or (r.folder and look.text or look.text)
    local ix = x + 10 + r.depth * 14
    if r.folder then font:text(files.open[r.path] and "▾" or "▸", ix, ry + 2, color) end
    local ok, words = needle.touch.guard(ext.name, needle.call, "files.row", r)
    local cok, own = needle.touch.guard(ext.name, needle.call, "files.row_colour", r)
    local wcolor = (not (picked and focused) and cok and type(own) == "string") and own or color
    font:text(ok and tostring(words) or r.name, ix + 14, ry + 2, wcolor)
    if not r.folder and r.path == current then font:text("•", x + w - 18, ry + 2, color) end
  end
  if #files.rows == 0 then font:text("(empty)", x + 24, top + 2, look.dim) end
end

-- row_at(): which row is at that height (nil above the rows or past the end).
-- open_file(): open on the page (or beside, in a panel, if the panels extension is on). toggle(): open/close a folder.
-- width(): the tree's width: dragged or the setting; at least 120 px, leaving 200 px for the page.
local function row_at(my)
  local i = files.top + math.floor((my - tree.y - header_h()) / row_h())
  return (my >= tree.y + header_h() and files.rows[i]) and i or nil
end

local function open_file(r, beside)
  if beside and needle.panels then needle.panels.open_beside(r.path) return end
  needle.open(r.path)
  needle.views.focus(needle.main)
end

local function toggle(r)
  if files.open[r.path] then files.open[r.path] = nil; unwatch(r.path) else files.open[r.path] = true end
  files.rebuild()
end

local dragging_width
local function width()
  local w = nc.size()
  return math.max(120, math.min(dragging_width or tonumber(ext.get("width")) or 260, w - 200))
end

-- Tree:mouse(): the right edge resizes (saved as the setting when let go). A click on a row chooses it: a folder opens or
-- closes, a file opens (middle button: beside).
function Tree:mouse(kind, mx, my, button, clicks)
  if kind == "down" and mx >= self.x + self.w - EDGE then self.resizing = true; nc.pointer("resize-ew") return end
  if kind == "move" and self.resizing then dragging_width = mx - self.x; dock.size = width(); nc.redraw() return end
  if kind == "up" and self.resizing then
    self.resizing = false
    if dragging_width then ext.set("width", width()); dragging_width = nil end
    return
  end
  if kind == "move" then nc.pointer(mx >= self.x + self.w - EDGE and "resize-ew" or "arrow") return end
  if kind ~= "down" then return end
  local i = row_at(my)
  if not i then return end
  files.pick = i
  local r = files.rows[i]
  if r.folder then toggle(r)
  elseif button == 2 then open_file(r, true)            -- middle click: beside
  else open_file(r, false) end
end

function Tree:wheel(dx, dy)
  self.wheel_y = (self.wheel_y or 0) + dy * 3
  local n = self.wheel_y >= 0 and math.floor(self.wheel_y) or math.ceil(self.wheel_y)
  self.wheel_y = self.wheel_y - n
  files.top = math.max(1, math.min(math.max(1, #files.rows - rows_shown() + 1), files.top - n))
  nc.redraw()
end

-- ------------------------------------------------------------------ showing and hiding
-- show(): dock the tree (and read the folders) or undock it (giving the keyboard back to the page).
local function show(yes)
  if yes and not dock then dock = needle.dock(tree, "left", width()); files.rebuild()
  elseif not yes and dock then
    needle.undock(tree); dock = nil
    if needle.focus == tree then needle.views.focus(needle.main) end
  end
  nc.redraw()
end
files.show = show

-- ------------------------------------------------------------------ commands and keys
-- in_tree(): the tree's keys only work while it is shown and has the keyboard, so arrows etc. stay the page's otherwise.
-- here(): where new things go: the chosen folder, or the chosen file's folder.
-- tcmd(): makes a tree command with its keys; after each, the chosen row is kept in sight.
local function free() return not needle.line.asking and not needle.views.top() end
local function in_tree() return free() and needle.focus == tree and dock ~= nil end
local function here()                                   -- the folder new things go in: the chosen folder, or the chosen file's
  local r = files.selected()
  if not r then return files.root end
  if r.folder then return r.path end
  return folder_of(r.path)
end

needle.command("files:toggle", "Shows or hides the folder tree.", function() show(not dock) end, free)
needle.command("files:focus", "Puts the keyboard in the folder tree.", function()
  if not dock then show(true) end
  needle.views.focus(tree)
end, free)
needle.command("files:open-folder", "Shows another folder in the tree.", function()
  needle.ask { label = "Folder: ", text = files.root .. "/", done = function(p) if p ~= "" and files.open_folder(p) then show(true) end end }
end, free)
local function tcmd(name, about, keys, fn)
  needle.command("files:" .. name, about, function() fn(); keep_in_sight(); nc.redraw() end, in_tree)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "files:" .. name) end
end
tcmd("up", "Chooses the row above.", "up", function() files.pick = math.max(1, files.pick - 1) end)
tcmd("down", "Chooses the row below.", "down", function() files.pick = math.min(#files.rows, files.pick + 1) end)
tcmd("page-up", "A screen up.", "pageup", function() files.pick = math.max(1, files.pick - rows_shown()) end)
tcmd("page-down", "A screen down.", "pagedown", function() files.pick = math.min(#files.rows, files.pick + rows_shown()) end)
tcmd("in", "Opens the chosen folder, or goes into it.", "right", function()
  local r = files.selected()
  if r and r.folder then
    if not files.open[r.path] then toggle(r) elseif files.rows[files.pick + 1] then files.pick = files.pick + 1 end
  end
end)
tcmd("out", "Closes the chosen folder, or goes to its parent.", "left", function()
  local r = files.selected()
  if not r then return end
  if r.folder and files.open[r.path] then toggle(r) return end
  local parent = folder_of(r.path)
  for i, q in ipairs(files.rows) do if q.path == parent then files.pick = i end end
end)
tcmd("open", "Opens the chosen file (or folder).", "return keypad-enter", function()
  local r = files.selected()
  if r and r.folder then toggle(r) elseif r then open_file(r, false) end
end)
tcmd("open-beside", "Opens the chosen file beside the page.", "ctrl+return", function()
  local r = files.selected()
  if r and not r.folder then open_file(r, true) end
end)
tcmd("back", "Back to the page.", "escape", function() needle.views.focus(needle.main) end)
tcmd("hidden", "Shows or hides hidden files.", "h", function() ext.set("show_hidden", not ext.get("show_hidden")) end)
needle.on("setting.changed", function(name) if name == "files.show_hidden" then files.rebuild() end end)   -- at once, from anywhere

-- ask_name(): asks for a name; refuses names starting with "/" or containing "." or ".." parts, so nothing can be made
-- outside the chosen folder. choose(): rebuild and choose the new path.
local function ask_name(label, start, done)
  needle.ask { label = label, text = start or "", done = function(name)
    if name == "" then return end
    local bad = name:sub(1, 1) == "/"                    -- inside the chosen folder only: "a/b" yes, "../x" or "/x" no
    for part in name:gmatch("[^/]+") do if part == ".." or part == "." then bad = true end end
    if bad then return needle.say("Just a name inside this folder, please (no .. and no leading /)") end
    done(name)
  end }
end
local function choose(path)                             -- after a change: choose what was made
  files.rebuild()
  for i, r in ipairs(files.rows) do if r.path == path then files.pick = i end end
  keep_in_sight()
end

-- new-file: refuse if it exists; make missing folders; create the empty file; open it. new-folder: the same for folders.
-- rename: os.rename, then every open page whose file was it (or inside it) follows the new path.
-- delete: asks "y" first; os.remove only deletes files and EMPTY folders, so a whole folder can't vanish by accident.
tcmd("new-file", "Makes a new file in the chosen folder.", "n", function()
  local dir = here()
  ask_name("New file in " .. name_of(dir) .. ": ", nil, function(name)
    local path = join(dir, name)
    if nc.info(path) then return needle.say(name .. " is already there") end
    nc.make_folder(folder_of(path))
    local f, why = io.open(path, "w")
    if not f then return needle.say("Couldn't make it: " .. tostring(why)) end
    f:close()
    files.open[dir] = true
    choose(path)
    needle.open(path); needle.views.focus(needle.main)
  end)
end)
tcmd("new-folder", "Makes a new folder in the chosen folder.", "m", function()
  local dir = here()
  ask_name("New folder in " .. name_of(dir) .. ": ", nil, function(name)
    local path = join(dir, name)
    if nc.info(path) then return needle.say(name .. " is already there") end
    if not nc.make_folder(path) then return needle.say("Couldn't make it") end
    files.open[dir] = true
    choose(path)
  end)
end)
tcmd("rename", "Renames the chosen file or folder.", "f2", function()
  local r = files.selected()
  if not r then return end
  ask_name("Rename " .. r.name .. " to: ", r.name, function(name)
    local path = join(folder_of(r.path), name)
    if nc.info(path) then return needle.say(name .. " is already there") end
    local ok, why = os.rename(r.path, path)
    if not ok then return needle.say("Couldn't rename: " .. tostring(why)) end
    for _, d in ipairs(needle.docs) do                   -- open pages follow their file
      if d.path == r.path then d.path = path
      elseif d.path and d.path:sub(1, #r.path + 1) == r.path .. "/" then d.path = path .. d.path:sub(#r.path + 1) end
    end
    if files.open[r.path] then files.open[r.path] = nil; files.open[path] = true end
    choose(path)
  end)
end)
tcmd("delete", "Deletes the chosen file (or empty folder), after asking.", "delete", function()
  local r = files.selected()
  if not r then return end
  needle.ask { label = "Delete " .. r.name .. "? It can't be undone. (y = delete) ", done = function(a)
    if a:lower() ~= "y" and a:lower() ~= "yes" then return end
    local ok, why = os.remove(r.path)
    if not ok then return needle.say("Couldn't delete" .. (r.folder and " (only empty folders can be deleted here)" or "") .. ": " .. tostring(why), 6) end
    needle.say("Deleted " .. r.name)
    files.rebuild()
  end }
end)

needle.key("ctrl+b", "files:toggle")
needle.key("ctrl+shift+e", "files:focus")

if ext.get("shown") then show(true) end
ext.cleanup(function()
  for dir in pairs(files.watches) do unwatch(dir) end
  needle.files = nil
end)
