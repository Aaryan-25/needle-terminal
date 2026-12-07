-- the panels extension: a file beside the page, tabs, resizing by dragging, minimising, closing, ownership
local P = needle.panels
test.check(P ~= nil and needle.extensions.by_name.panels.status == "on", "panels comes with Needle and is on")
local file = nc.config_dir .. "/beside.txt"
local f = io.open(file, "w"); f:write("on the right\n"); f:close()
local W = nc.size()
needle.ask = needle.ask                              -- (open through the command, as you would)
test.key("ctrl+alt+o")
test.check(needle.line.asking ~= nil, "Ctrl+Alt+O asks which file")
needle.line.asking.text = file; test.key("return")
test.draw()
local main, area
for _, a in ipairs(needle.views.areas) do
  if a.view == needle.main then main = a elseif a.view.name == "panel area" then area = a end
end
test.check(area and area.w == 440 and area.x + area.w == W, "the panel area is on the right, 440 wide")
test.check(main and main.x + main.w == area.x, "the page got narrower to make room")
test.check(needle.focus.doc and needle.focus.doc.path == file, "the file beside has the keyboard")
test.type("X")
test.check(needle.focus.doc.lines[1] == "Xon the right" and needle.main.doc.lines[1] == "", "typing goes to the page in the panel")
test.key("ctrl+s")
local g = io.open(file); local saved = g:read("a"); g:close()
test.check(saved == "Xon the right\n", "Ctrl+S saves the page that has the keyboard")
test.key("f6"); test.check(needle.focus == needle.main, "F6: back to the page")
test.key("f6"); test.check(needle.focus ~= needle.main and needle.focus.doc, "F6: to the panel again")
-- drag the edge to resize
needle_event("mouse_down", area.x + 2, area.y + 200, 1, 1)
needle_event("mouse_move", area.x - 100, area.y + 200)
needle_event("mouse_up", area.x - 100, area.y + 200, 1)
test.draw()
for _, a in ipairs(needle.views.areas) do if a.view.name == "panel area" then area = a end end
test.check(area.w == 540, "dragging the edge 100 px left makes it 100 px wider (" .. area.w .. ")")
test.check(needle.setting("panels.width") == 540, "the width is remembered (saved once, when let go)")
-- a second panel from another extension, as a tab
local home = nc.config_dir .. "/extensions/other/"
nc.make_folder(home)
f = io.open(home .. "extension.txt", "w"); f:write("name: other\n"); f:close()
f = io.open(home .. "init.lua", "w"); f:write([[
local V = needle.View:extend()
function V:draw(x, y, w, h) needle.look.font:text("other's panel", x + 10, y + 10, needle.look.text) end
needle.panels.add{ title = "Other", view = V:new() }]]); f:close()
needle.extensions.find_new(); needle.extensions.turn_on("other")
test.check(#P.list == 2 and P.active.title == "Other", "another extension's panel is a second tab, showing")
test.key("ctrl+alt+pagedown")
test.check(P.active.title == "beside.txt", "Ctrl+Alt+PageDown: the next tab")
-- minimise
test.key("ctrl+alt+m"); test.draw()
for _, a in ipairs(needle.views.areas) do if a.view.name == "panel area" then area = a end end
test.check(area.w == 26 and needle.focus == needle.main, "minimised: a 26 px strip, the page has the keyboard")
test.click(area.x + 10, area.y + 10); test.draw()
for _, a in ipairs(needle.views.areas) do if a.view.name == "panel area" then area = a end end
test.check(area.w == 540, "clicking the strip opens it again")
-- an extension turned off takes its panel
needle.extensions.turn_off("other")
test.check(#P.list == 1, "turned off, its panel goes")
-- closing the last panel gives the page its room back
test.key("ctrl+alt+w"); test.draw()
area = nil
for _, a in ipairs(needle.views.areas) do if a.view.name == "panel area" then area = a end end
test.check(area == nil and #P.list == 0, "closing the last panel: no area left")
test.check(needle.views.areas[1].x + needle.views.areas[1].w == W, "the page reaches the right edge again")
