-- media: opening what isn't text. It replaces the "open" touch point: a picture, a PDF, a document or a song is
-- shown the right way instead of as unreadable text.
--   pictures   png jpg jpeg gif bmp tga psd pgm ppm: in a panel, fitted; + / - (or the wheel) zoom, 0 fits again,
--              ← → the next picture in the same folder,
--              drag to move around
--   PDF        with pdftoppm (poppler): its pages as pictures, PageUp / PageDown between them;
--              else with pdftotext: its words, on a new page
--   documents  docx odt rtf epub: their words on a new page (with pandoc)
--   audio and video  given to your system's player (xdg-open), since Needle has no sound
-- What's missing is said on the bottom line ("install poppler for PDFs"), never a crash. Converted pages are kept
-- in ~/.config/needle/data/media for a while.

-- HOW THIS FILE FITS: replaces the "open" touch point (basics.lua): for picture/PDF/document/audio-video endings it
-- does its own thing; everything else goes to the usual open. Pictures show in a panel (panels extension).
local players = {}   -- players started for audio/video, kept so they aren't stopped when cleaned up
local ext = ...
local cache = nc.config_dir .. "/data/media"
local PICTURES = { png = 1, jpg = 1, jpeg = 1, gif = 1, bmp = 1, tga = 1, psd = 1, pgm = 1, ppm = 1, pnm = 1 }
local DOCS = { docx = 1, odt = 1, rtf = 1, epub = 1 }
local PLAYED = { mp3 = 1, wav = 1, ogg = 1, flac = 1, m4a = 1, opus = 1, mp4 = 1, mkv = 1, webm = 1, avi = 1, mov = 1 }

-- ending(): the file ending in small letters. has(): is a program installed (asks the shell)? quote(): wraps text in
-- single quotes for the shell (a ' inside becomes '\'' ), so file names with spaces or quotes are safe.
local function ending(path) return (path:match("%.([%w]+)$") or ""):lower() end
local function has(program) return os.execute("command -v " .. program .. " >/dev/null 2>&1") == true end
local function quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

-- ------------------------------------------------------------------ the picture view (zoom, pan, pages)
-- THE PICTURE VIEW: pages = a list of pictures (or file paths, loaded only when first shown: picture() swaps the path
-- for the loaded picture, or false if it can't be loaded). zoom nil = "fit"; dx, dy = how far it was dragged.
local Pic = needle.View:extend()
Pic.name = "picture"
function Pic:init(pages, title) self.pages, self.page, self.zoom, self.dx, self.dy, self.title = pages, 1, nil, 0, 0, title end
function Pic:picture()
  local p = self.pages[self.page]
  if type(p) == "string" then
    local pic, why = nc.picture(p)
    self.pages[self.page] = pic or false
    if not pic then self.why = why end
    p = pic
  end
  return p
end
-- Pic:draw(): fit = the scale that makes it fit (never bigger than 100%); draw it centred plus the drag offset; a
-- bottom bar with its size, zoom and page.
function Pic:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.background)
  local pic = self:picture()
  if not pic then font:text("can't show it: " .. tostring(self.why), x + 10, y + 10, look.dim) return end
  local pw, ph = pic:size()
  local fit = math.min((w - 20) / pw, (h - 40) / ph, 1)
  local z = self.zoom or fit
  local dw, dh = math.floor(pw * z), math.floor(ph * z)
  pic:draw(x + math.floor((w - dw) / 2) + self.dx, y + math.floor((h - 24 - dh) / 2) + self.dy, dw, dh)
  local info = pw .. " × " .. ph .. "  " .. math.floor(z * 100 + 0.5) .. "%" .. (#self.pages > 1 and ("   page " .. self.page .. " of " .. #self.pages) or "")
  nc.rect(x, y + h - 22, w, 22, look.line_background)
  font:text(info, x + 8, y + h - 20, look.dim)
end
-- Dragging moves the picture. The wheel zooms (one picture, or with Ctrl) or turns pages (a PDF).
-- zoom_by(): multiply the zoom, kept between 5% and 1600%.
function Pic:mouse(kind, mx, my, button)
  if kind == "down" then self.drag = { mx, my, self.dx, self.dy }
  elseif kind == "move" and self.drag then self.dx, self.dy = self.drag[3] + mx - self.drag[1], self.drag[4] + my - self.drag[2]; nc.redraw()
  elseif kind == "up" then self.drag = nil end
end
function Pic:wheel(dx, dy)
  if nc.held().ctrl or (#self.pages == 1 and self.path) then self:zoom_by(dy > 0 and 1.25 or 0.8) else self:turn(dy > 0 and -1 or 1) end
end
function Pic:zoom_by(f)
  local pic = self:picture()
  if not pic then return end
  local pw, ph = pic:size()
  local fit = math.min(((self.w or 400) - 20) / pw, ((self.h or 400) - 40) / ph, 1)
  self.zoom = math.max(0.05, math.min(16, (self.zoom or fit) * f))
  nc.redraw()
end
-- turn(): one picture from a folder -> load the next/previous picture file in that folder (A-Z, wrapping round);
-- a PDF -> the next/previous page.
function Pic:turn(by)
  if #self.pages == 1 and self.path then               -- one picture: the next one in its folder
    local dir, name = self.path:match("^(.*)/([^/]+)$")
    local list = {}
    for _, e in ipairs(nc.list(dir) or {}) do
      if not e.folder and PICTURES[ending(e.name)] then list[#list + 1] = e.name end
    end
    table.sort(list)
    local at = 1
    for i, n in ipairs(list) do if n == name then at = i end end
    local next_name = list[(at - 1 + by) % #list + 1]
    if not next_name or next_name == name then return end
    local pic = nc.picture(dir .. "/" .. next_name)
    if not pic then return needle.say("Can't show " .. next_name) end
    self.pages, self.path, self.zoom, self.dx, self.dy, self.title = { pic }, dir .. "/" .. next_name, nil, 0, 0, next_name
    if self.panel then self.panel.title = next_name end
    needle.say(next_name .. "   (" .. ((at - 1 + by) % #list + 1) .. " of " .. #list .. ")", 2)
    return nc.redraw()
  end
  local n = math.max(1, math.min(#self.pages, self.page + by))
  if n ~= self.page then self.page, self.dx, self.dy = n, 0, 0; nc.redraw() end
end

local function show_pictures(pages, title, path)
  local v = Pic:new(pages, title)
  v.path = path
  v.panel = needle.panels.add { title = title, view = v }
  needle.views.focus(v)
  return v
end

-- These keys only work while a picture view has the keyboard (so + - 0 arrows are normal keys elsewhere).
local function in_picture() return needle.focus and getmetatable(needle.focus) == Pic and not needle.line.asking and not needle.views.top() end
local function pcmd(name, about, keys, fn)
  needle.command("media:" .. name, about, function() fn(needle.focus); nc.redraw() end, in_picture)
  for k in keys:gmatch("[^ ]+") do needle.key(k, "media:" .. name) end
end
pcmd("zoom-in", "Zooms in.", "= + shift+= keypad-+", function(v) v:zoom_by(1.25) end)
pcmd("zoom-out", "Zooms out.", "- keypad--", function(v) v:zoom_by(0.8) end)
pcmd("fit", "Fits it in again.", "0", function(v) v.zoom, v.dx, v.dy = nil, 0, 0 end)
pcmd("next-page", "The next page (or the next picture in its folder).", "pagedown down right", function(v) v:turn(1) end)
pcmd("previous-page", "The page before (or the picture before, in its folder).", "pageup up left", function(v) v:turn(-1) end)

-- ------------------------------------------------------------------ converting
-- run a command (through the shell), waiting at most `seconds`: → true, or false + its complaint
-- run(): runs a shell command and WAITS for it (Needle is frozen meanwhile, up to `seconds`). true, or false + its first
-- error line.
-- text_page(): shows text as a new (unsaved) page whose name ends in "(as text)".
-- folder_for(): a cache folder per file AND its last-change time, so a changed file is converted again.
local function run(cmd, seconds)
  local p = nc.run({ "sh", "-c", cmd })
  if not p then return false, "couldn't start" end
  local stop_at, err = nc.time() + (seconds or 20), {}
  while nc.time() < stop_at do
    local e = p:read_errors(); if e then err[#err + 1] = e end
    p:read()
    local alive, code = p:alive()
    if not alive then p:close(); return code == 0, table.concat(err):match("[^\n]+") end
    nc.sleep(0.01)
  end
  p:close()
  return false, "took too long"
end

local function text_page(title, text)
  local doc = needle.Doc.new()
  doc.lines = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do doc.lines[#doc.lines + 1] = line end
  if #doc.lines == 0 then doc.lines = { "" } end
  doc.title = title
  doc.name = function() return title .. " (as text)" end
  needle.show(doc)
  return doc
end

local function folder_for(path)
  local info = nc.info(path) or {}
  local key = (path:gsub("[^%w]", "_")) .. "_" .. tostring(info.modified or 0)
  local dir = cache .. "/" .. key:sub(-120)
  nc.make_folder(dir)
  return dir
end

-- open_pdf(): with pdftoppm: convert the pages to PNGs once (kept in the cache), then show them as pages. Else with
-- pdftotext: its words on a page. Else say what to install. open_doc(): pandoc turns docx/odt/rtf/epub into plain text.
local function open_pdf(path)
  local name = path:match("[^/]+$")
  if has("pdftoppm") then
    local dir = folder_for(path)
    local list = nc.list(dir) or {}
    if #list == 0 then
      needle.say("Turning " .. name .. " into pictures …")
      local ok, why = run("pdftoppm -r 100 -png " .. quote(path) .. " " .. quote(dir .. "/page"), 60)
      if not ok then needle.say("Couldn't read the PDF: " .. tostring(why), 8) return true end
      list = nc.list(dir) or {}
    end
    local pages = {}
    for _, e in ipairs(list) do if e.name:match("%.png$") then pages[#pages + 1] = dir .. "/" .. e.name end end
    table.sort(pages)
    show_pictures(pages, name)
    return true
  end
  if has("pdftotext") then
    local out = folder_for(path) .. "/text.txt"
    local ok, why = run("pdftotext -layout " .. quote(path) .. " " .. quote(out), 60)
    if ok then local f = io.open(out); text_page(name, f:read("a")); f:close() return true end
    needle.say("Couldn't read the PDF: " .. tostring(why), 8) return true
  end
  needle.say("To open PDFs, install poppler (pdftoppm / pdftotext)", 8)
  return true
end

local function open_doc(path)
  local name = path:match("[^/]+$")
  if not has("pandoc") then needle.say("To open " .. ending(path) .. " documents, install pandoc", 8) return true end
  local out = folder_for(path) .. "/text.txt"
  local ok, why = run("pandoc -t plain --wrap=none " .. quote(path) .. " -o " .. quote(out), 60)
  if not ok then needle.say("Couldn't read it: " .. tostring(why), 8) return true end
  local f = io.open(out); text_page(name, f:read("a")); f:close()
  return true
end

-- ------------------------------------------------------------------ open
-- HOW THE "open" REPLACEMENT WORKS: by ending (and only if the file exists): picture -> panel; pdf -> open_pdf;
-- document -> open_doc; audio/video -> hand it to xdg-open (your system's player). Anything else -> the usual open.
-- These answer nil (no document), because nothing was opened on the page.
needle.replace("open", function(original, path)
  local e = ending(path)
  if PICTURES[e] and nc.info(path) then
    local pic, why = nc.picture(path)
    if not pic then needle.say("Can't show " .. path .. ": " .. tostring(why), 6) return nil end
    show_pictures({ pic }, path:match("[^/]+$"), nc.real_path(path) or path)
    return nil
  end
  if e == "pdf" and nc.info(path) then open_pdf(path) return nil end
  if DOCS[e] and nc.info(path) then open_doc(path) return nil end
  if PLAYED[e] and nc.info(path) then
    if not has("xdg-open") then needle.say("Needle has no sound; install xdg-utils to open it in your player", 8) return nil end
    -- keep the handle: if it were thrown away, cleaning it up later would stop the player mid-song
    players[#players + 1] = nc.run({ "xdg-open", path })
    needle.say("Opened " .. path:match("[^/]+$") .. " in your player")
    return nil
  end
  return original(path)
end)
