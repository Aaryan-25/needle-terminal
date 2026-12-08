-- litehtml: the browser program draws a page in a panel, links work, every fetch is in the journal
local E = test.extension("litehtml")
test.check(E ~= nil, "litehtml comes with Needle")
if not (E and nc.info(E.dir .. "/build/browser")) then
  print("  (litehtml isn't built here, so the rest is skipped: run extensions/litehtml/run.sh once)")
  return
end
test.check(test.wait(20, function()
  for _, n in ipairs(needle.commands.names()) do if n == "litehtml:open" then return true end end
end), "the program starts and adds its commands")

-- a little site in a folder
local dir = nc.config_dir .. "/data/litehtml/site"   -- (inside its wall it reads your home and its own folders; tests live in /tmp)
os.execute("mkdir -p '" .. dir .. "'")
local function write(name, text) local f = assert(io.open(dir .. "/" .. name, "w")); f:write(text); f:close() end
write("one.html", [[<html><head><title>Page one</title><style>body{margin:0;background:#123456}
a{display:block;height:200px;background:#ff0000}</style></head><body><a href="two.html">to two</a></body></html>]])
write("two.html", [[<html><head><title>Page two</title></head><body style="margin:0;background:#00ff00">two</body></html>]])

local function panel()
  for _, a in ipairs(needle.views.areas) do if a.view.name == "program panel" and a.view.pname == "page" then return a end end
end
local function colour_at(x, y)
  local w, _, px = nc.pixels()
  local i = (y * w + x) * 4
  return px:byte(i + 1), px:byte(i + 2), px:byte(i + 3)
end
local function shows(r0, g0, b0)
  return function()
    test.draw()
    local a = panel()
    if not a then return false end
    local r, g, b = colour_at(a.x + 40, a.y + 60)
    return math.abs(r - r0) < 12 and math.abs(g - g0) < 12 and math.abs(b - b0) < 12
  end
end

-- asking for the address on the bottom line (the bridge's "ask" call answers when you've answered)
needle.run("litehtml:open")
test.check(test.wait(5, function() return needle.line.asking ~= nil end), "Ctrl+Alt+U asks for an address on the bottom line")
test.type("file://" .. dir .. "/one.html")
test.key("return")
test.check(test.wait(10, function() test.draw() return panel() ~= nil end), "a panel opens on the right")
test.check(test.wait(10, shows(255, 0, 0)), "page one is drawn in it (its red link)")
test.check(test.journal_has("read " .. dir .. "/one.html"), "the journal says what was read")

-- clicking the link opens page two
local a = panel()
test.click(a.x + 40, a.y + 60)
test.check(test.wait(10, shows(0, 255, 0)), "clicking the link shows page two")
-- back (a key the panel asked for, while it has focus)
needle.views.focus(a.view)
test.key("alt+left")
test.check(test.wait(10, shows(255, 0, 0)), "Alt+Left goes back to page one")
test.save_picture(nc.config_dir .. "/litehtml.ppm")

-- bookmarks: kept in its own data folder, offered when it asks for an address
needle.run("litehtml:bookmark")
local bm = nc.config_dir .. "/data/litehtml/bookmarks.txt"
test.check(test.wait(5, function() return nc.info(bm) ~= nil end), "litehtml:bookmark keeps the page in data/litehtml/bookmarks.txt")
needle.run("litehtml:open")
test.wait(5, function() return needle.line.asking ~= nil end)
local offered = needle.line.asking and needle.line.asking.suggest and needle.line.asking.suggest("one")[1]
test.check(offered and offered:find("one.html", 1, true), "Ctrl+Alt+U offers your bookmarks as you type")
test.key("escape")
-- a setting changed while it's open reaches the program at once (its panel width)
test.check(needle.set("litehtml.width", 360), "litehtml.width can be set (its kind is in extension.txt)")
test.check(test.wait(5, function() test.draw() local p = panel() return p and p.w == 360 end), "the panel is 360 wide at once")
test.check(not needle.set("litehtml.width", 50), "a width below its range is refused")
needle.set("litehtml.width", nil)

-- cancelling the question doesn't break anything
needle.run("litehtml:open")
test.wait(5, function() return needle.line.asking ~= nil end)
test.key("escape")
test.wait(1)
test.check(needle.line.asking == nil, "Escape cancels the question")

needle.run("litehtml:close")
test.check(test.wait(5, function() test.draw() return panel() == nil end), "litehtml:close closes the panel")
