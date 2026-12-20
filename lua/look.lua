-- look.lua: the font and the colours. Black paper, white letters, nothing else, until an extension says otherwise.
--   needle.look.font            the font everything is written in (nc.font: :text, :width, :height)
--   needle.look.background, .text, .dim, .selection, .cursor, .line_background   colours ("#rrggbb[aa]")
-- They come from settings ("look.font_size", "look.text" …), so changing a setting changes the look at once.
-- An extension can also just write needle.look.text = "#33ff66".

-- HOW THIS FILE FITS: start.lua loads this right after settings, and calls look.apply() once. Every view
-- reads needle.look.font and the colours when drawing. A change to any "look." setting runs apply() again.
local settings = require "settings"
local touch = require "touch"

local look = {}

-- The look's settings with their defaults, descriptions and kinds (the settings screen lists these).
settings.define("look.font", "", "A TTF file to write with. Empty: fonts/needle.ttf, else your system's monospace font.", "file")
settings.define("look.font_size", 17, "How big the letters are, in pixels.", "whole number 4 to 300")
settings.define("look.background", "#000000", "The paper.")
settings.define("look.text", "#ffffff", "The letters.")
settings.define("look.dim", "#8c8c8c", "Quiet things: the bottom line, hints.")
settings.define("look.selection", "#ffffff38", "Behind selected words.")
settings.define("look.cursor", "#ffffff", "The cursor.")
settings.define("look.line_background", "#101010", "Behind the bottom line.")
settings.define("look.tab_width", 4, "How many spaces a tab looks like.", "whole number 1 to 16")

-- the first font that exists: the setting, fonts/needle.ttf, the system's monospace, then common places
-- HOW find_font() WORKS: a list of candidates in order: your look.font setting -> fonts/needle.ttf ->
-- what fontconfig (fc-match) calls "monospace" -> four usual DejaVu/Liberation places. The first one that
-- nc.font can load wins. None -> an error (Needle can't draw letters without a font).
local function find_font()
  local want = tostring(settings.get("look.font") or "")
  local tries = { want ~= "" and want or nil, nc.data_dir .. "/fonts/needle.ttf" }
  local p = io.popen("fc-match -f '%{file}' monospace 2>/dev/null")
  if p then local f = p:read("*a"); p:close(); if f ~= "" then tries[#tries + 1] = f end end
  for _, f in ipairs { "/usr/share/fonts/TTF/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
                       "/usr/share/fonts/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/liberation/LiberationMono-Regular.ttf" } do
    tries[#tries + 1] = f
  end
  for _, f in ipairs(tries) do
    if f then
      local font = nc.font(f, look.size)
      if font then return font, f end
    end
  end
  error("no font found: put any .ttf file at " .. nc.data_dir .. "/fonts/needle.ttf")
end

-- a setting typed wrong (font_size = big) never stops Needle: the default is used, and the journal says so
-- number_setting(): the setting as a number kept between low and high; not a number -> the default, and a note.
local function number_setting(name, default, low, high)
  local v = tonumber(settings.get(name))
  if not v then
    needle.journal.add("error", "needle", "settings: " .. name .. " should be a number, not \"" .. tostring(settings.get(name)) .. "\" (using " .. default .. ")")
    return default
  end
  return math.max(low, math.min(high, v))
end

-- apply(): size first (the font needs it) -> load the font (an error stops start-up with its message) ->
-- copy the colours -> tab width -> redraw.
function look.apply()
  look.size = number_setting("look.font_size", 17, 4, 300)
  local ok, font, file = pcall(find_font)
  if not ok then error(font, 0) end
  look.font, look.font_file = font, file
  for _, k in ipairs { "background", "text", "dim", "selection", "cursor", "line_background", "tab_width" } do
    look[k] = settings.get("look." .. k)
  end
  look.tab_width = number_setting("look.tab_width", 4, 1, 16)
  nc.redraw()
end

touch.on("setting.changed", function(name)
  if name:match("^look%.") then look.apply() end
end)

return look
