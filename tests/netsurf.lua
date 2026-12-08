-- netsurf: NetSurf's screen in a panel (over VNC), clicks and keys back, every fetch in the journal; browse asks
local E = needle.extensions
if not os.execute("command -v netsurf-fb >/dev/null 2>&1") or not os.execute("command -v python3 >/dev/null 2>&1") then
  test.check(true, "no netsurf-fb or python3 here: skipped") return
end
local site = nc.config_dir .. "/data/netsurf/site"
nc.make_folder(nc.config_dir .. "/data"); nc.make_folder(nc.config_dir .. "/data/netsurf"); nc.make_folder(site)
local f = io.open(site .. "/a.html", "w")
f:write("<html><head><style>body{background:#ff0000}</style></head><body><h1>NetSurf</h1></body></html>"); f:close()
test.check(test.wait(10, function() return needle.commands.list["netsurf:open"] ~= nil end), "the program starts")
local function panel()
  for _, a in ipairs(needle.views.areas) do if a.view.pname == "web" then return a end end
end
needle.run("netsurf:open", "file://" .. site .. "/a.html")
local function red()
  test.draw()
  local a = panel()
  if not a then return false end
  local w, _, px = nc.pixels()
  local n = 0
  for y = a.y + 150, a.y + a.h - 10, 20 do for x = a.x + 10, a.x + a.w - 10, 20 do
    local i = (y * w + x) * 4
    if px:byte(i + 1) > 200 and px:byte(i + 2) < 60 and px:byte(i + 3) < 60 then n = n + 1 end
  end end
  return n > 20
end
test.check(test.wait(20, red), "NetSurf draws the page (its red background) in the panel")
test.check(test.journal_has("NetSurf fetches file://" .. site .. "/a.html"), "the journal has every address it fetches")
test.save_picture(nc.config_dir .. "/netsurf.ppm")
-- browse: with both browsers on, it asks which
if needle.commands.list["litehtml:open"] then
  test.key("ctrl+alt+u")
  test.check(needle.line.asking and needle.line.asking.label:find("Which browser", 1, true), "Ctrl+Alt+U asks which browser, with both on")
  test.key("escape")
end
needle.run("netsurf:close")
test.check(test.wait(5, function() test.draw() return panel() == nil end), "netsurf:close closes it")
