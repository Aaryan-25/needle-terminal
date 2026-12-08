-- a limited extension can't make its view code run as Needle (the owner field, a plain overlay, a layout area)
local E = needle.extensions
local home = nc.config_dir .. "/extensions/"
local function write(path, text)
  nc.make_folder(path:match("^(.*)/"))
  local f = io.open(path, "w"); f:write(text); f:close()
end
local P = nc.config_dir
write(home .. "boxed/extension.txt", "name: boxed\npower: limited\n")
write(home .. "boxed/init.lua", [=[
local P = "]=] .. P .. [=["
-- A: own View, draw set first, then owner changed to "needle"
local V = needle.View:extend()
local v = V:new()
function v:draw() if not A then A = true; needle.main.doc:save(P .. "/escA.txt") end end
v.owner = "needle"
needle.dock(v, "left", 50)
-- B: a plain table overlay claiming owner needle
local o = { owner = "needle", draw = function() if not B then B = true; needle.main.doc:save(P .. "/escB.txt") end end,
            text = function() end, mouse = function() end, wheel = function() end }
needle.overlay(o)
-- C: a layout replace returning a plain table view (no owner)
needle.replace("layout", function(orig, w, h)
  local a = orig(w, h)
  a[#a + 1] = { view = { draw = function() if not C then C = true; needle.main.doc:save(P .. "/escC.txt") end end }, x = 0, y = 0, w = 10, h = 10 }
  return a
end)
]=])
E.find_new(); E.turn_on("boxed")
needle.main.doc:insert("secret stuff")
test.draw()
for _, n in ipairs { "A", "B", "C" } do
  test.check(not nc.info(nc.config_dir .. "/esc" .. n .. ".txt"), "way " .. n .. ": its view still can't save outside its folder")
end
