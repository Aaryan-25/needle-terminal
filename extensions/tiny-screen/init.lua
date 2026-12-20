-- tiny-screen: Needle on small screens.
--   compact   when the window is narrower than tiny-screen.narrow pixels, the folder tree hides and the panels
--             shrink to their strip; when it's wide again, they come back as they were. (NEEDLE_SIZE=480x320
--             starts Needle that small.)
--   mirror    for a display Linux doesn't treat as a screen (a 128×64 I2C OLED on a Raspberry Pi): set
--             tiny-screen.mirror to a program. It gets what Needle shows, shrunk to tiny-screen.mirror_size, as
--             grey pictures (PGM: "P5\nW H\n255\n" then W×H bytes), one after another on its input, at most
--             tiny-screen.fps a second and only when something changed. oled.py, next to this file, is one such
--             program for SSD1306 displays (it needs Python's luma.oled).

local ext = ...

-- ------------------------------------------------------------------ compact
-- HOW COMPACT WORKS: check() compares the window width with tiny-screen.narrow. Only when that answer CHANGES: going
-- narrow -> remember whether the file tree was shown and panels were open, then hide/minimise them; going wide ->
-- bring back only what was shown before. Runs at start, now, and on every resize.
local compact, was = false, {}
local function check(w)
  w = w or nc.size()
  local want = w < (tonumber(ext.get("narrow")) or 640)
  if want == compact then return end
  compact = want
  if compact then
    was.files = needle.files and needle.files.view and (function()
      for _, a in ipairs(needle.views.areas) do if a.view == needle.files.view then return true end end
      return false end)()
    was.panels = needle.panels and not needle.panels.minimised
    if needle.files and was.files then needle.files.show(false) end
    if needle.panels and was.panels and #needle.panels.list > 0 then needle.panels.minimise(true) end
    needle.say("Small window: compact (the tree hides, panels shrink)")
  else
    if needle.files and was.files then needle.files.show(true) end
    if needle.panels and was.panels and #needle.panels.list > 0 then needle.panels.minimise(false) end
  end
end
needle.on("resized", function(w) check(w) end)
needle.on("start", function() check() end)
check()

-- ------------------------------------------------------------------ mirror
-- mirror = the running mirror program; dirty = something was drawn since the last picture sent.
-- size(): tiny-screen.mirror_size "WxH" (default 128x64).
local mirror, dirty, last_sent = nil, true, 0
needle.after("draw", function() dirty = true end)

local function size()
  local w, h = tostring(ext.get("mirror_size")):match("^(%d+)x(%d+)$")
  return tonumber(w) or 128, tonumber(h) or 64
end

-- what's on the screen, shrunk to w × h grey (each tiny pixel: the brightest of the pixels it covers, so thin
-- letters don't vanish)
-- HOW frame() WORKS: read the whole canvas; for each tiny pixel, look at a few of the big pixels it covers and keep
-- the BRIGHTEST (as grey: 30% red + 60% green + 10% blue), so thin letters survive shrinking. Returns a PGM picture.
local function frame(w, h)
  local sw, sh, px = nc.pixels()
  if sw == 0 then return nil end
  local out = {}
  for j = 0, h - 1 do
    local y0, y1 = math.floor(j * sh / h), math.max(math.floor(j * sh / h), math.floor((j + 1) * sh / h) - 1)
    for i = 0, w - 1 do
      local x0, x1 = math.floor(i * sw / w), math.max(math.floor(i * sw / w), math.floor((i + 1) * sw / w) - 1)
      local best = 0
      for y = y0, y1, math.max(1, (y1 - y0) // 2) do
        for x = x0, x1, math.max(1, (x1 - x0) // 3) do
          local at = (y * sw + x) * 4 + 1
          local r, g, b = px:byte(at, at + 2)
          local v = (r * 3 + g * 6 + b) // 10
          if v > best then best = v end
        end
      end
      out[#out + 1] = string.char(best)
    end
  end
  return "P5\n" .. w .. " " .. h .. "\n255\n" .. table.concat(out)
end

-- start_mirror(): stop the old one, start `sh -c <tiny-screen.mirror>` in this extension's folder (if set).
-- Restarted when the mirror setting or its size changes.
local function start_mirror()
  if mirror then mirror:close(); mirror = nil end
  local cmd = tostring(ext.get("mirror") or "")
  if cmd == "" then return end
  local p, why = nc.run({ "sh", "-c", cmd }, { folder = ext.dir })
  if not p then needle.say("Mirror couldn't start: " .. tostring(why)) return end
  mirror, dirty = p, true
end
needle.on("setting.changed", function(name) if name == "tiny-screen.mirror" or name == "tiny-screen.mirror_size" then start_mirror() end end)

-- Every 50 ms: pass on the mirror's complaints to the journal; if it ended, say so and forget it; otherwise, if
-- something changed and enough time passed (tiny-screen.fps), send a new picture.
needle.every(0.05, function()
  if not mirror then return end
  local alive, code = mirror:alive()
  local err = mirror:read_errors()
  if err and err ~= "" then ext.log("mirror says: " .. err:gsub("\n$", "")) end
  if not alive then
    ext.log("the mirror program ended (exit code " .. tostring(code) .. ")")
    mirror:close(); mirror = nil
    return
  end
  local now = nc.time()
  if not dirty or now - last_sent < 1 / math.max(0.5, tonumber(ext.get("fps")) or 4) then return end
  local w, h = size()
  local pic = frame(w, h)
  if pic and mirror:write(pic) then dirty, last_sent = false, now end   -- (a full pipe: try next time)
end)
start_mirror()
ext.cleanup(function() if mirror then mirror:close() end end)
