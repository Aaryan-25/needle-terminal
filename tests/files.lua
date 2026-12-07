-- the folder tree: what it shows, opening, making, renaming, deleting, hidden files, changes on disk
local F = needle.files
test.check(F and needle.extensions.by_name.files.status == "on", "files comes with Needle and is on")
local root = nc.config_dir .. "/project"
local function write(path, text) nc.make_folder(path:match("^(.*)/")); local f = io.open(path, "w"); f:write(text or ""); f:close() end
write(root .. "/b.txt", "bee"); write(root .. "/A.txt", "ay"); write(root .. "/src/main.lua", "print(1)")
write(root .. "/.hidden", "secret")
test.check(F.open_folder(root), "opens a folder")
local function names() local out = {} for _, r in ipairs(F.rows) do out[#out + 1] = r.name end return table.concat(out, ",") end
test.check(names() == "src,A.txt,b.txt", "folders first, then files by name, hidden ones hidden (" .. names() .. ")")
test.draw()
local tree
for _, a in ipairs(needle.views.areas) do if a.view == F.view then tree = a end end
test.check(tree and tree.x == 0 and tree.w == 260, "it's docked on the left, 260 wide")
-- click the folder: it opens
local rh, hh = needle.look.font:height() + 4, needle.look.font:height() + 12
local function click_row(i, button) test.click(tree.x + 40, tree.y + hh + (i - 1) * rh + 3, 1); test.draw() end
click_row(1)
test.check(names() == "src,main.lua,A.txt,b.txt", "clicking a folder opens it (" .. names() .. ")")
click_row(2)
test.check(needle.main.doc.path == root .. "/src/main.lua" and needle.focus == needle.main, "clicking a file opens it on the page")
-- the keyboard
test.key("ctrl+shift+e")
test.check(needle.focus == F.view, "Ctrl+Shift+E: the keyboard is in the tree")
F.pick = 1; test.key("left")
test.check(names() == "src,A.txt,b.txt", "← closes a folder")
test.key("down"); test.key("return")
test.check(needle.main.doc.path == root .. "/A.txt", "↓ and Enter open a file")
-- make, rename, delete
test.key("ctrl+shift+e"); F.pick = 1                      -- (src chosen: new things go in it)
test.key("n"); needle.line.asking.text = "new.lua"; test.key("return")
test.check(nc.info(root .. "/src/new.lua") and needle.main.doc.path == root .. "/src/new.lua", "n makes a new file in the chosen folder, and opens it")
test.key("ctrl+shift+e")
for i, r in ipairs(F.rows) do if r.name == "b.txt" then F.pick = i end end
test.key("f2"); needle.line.asking.text = "c.txt"; test.key("return")
test.check(nc.info(root .. "/c.txt") and not nc.info(root .. "/b.txt"), "F2 renames")
needle.open(root .. "/c.txt")
test.key("ctrl+shift+e")
for i, r in ipairs(F.rows) do if r.name == "c.txt" then F.pick = i end end
test.key("delete"); needle.line.asking.text = "n"; test.key("return")
test.check(nc.info(root .. "/c.txt"), "Delete asks first (n keeps it)")
test.key("delete"); needle.line.asking.text = "y"; test.key("return")
test.check(not nc.info(root .. "/c.txt"), "Delete with y deletes it")
for i, r in ipairs(F.rows) do if r.name == "A.txt" then F.pick = i end end   -- (a top-level file: new things go beside it)
test.key("m"); needle.line.asking.text = "docs"; test.key("return")
test.check(nc.info(root .. "/docs") and nc.info(root .. "/docs").folder, "m makes a new folder")
test.key("h")
test.check(names():find(".hidden", 1, true), "h shows hidden files")
test.key("h")
-- a change on disk shows by itself
write(root .. "/made-outside.txt", "x")
test.wait(2, function() return names():find("made-outside", 1, true) end)
test.check(names():find("made-outside", 1, true), "a file made outside Needle appears by itself")
-- Ctrl+B hides and shows it
test.key("escape")
test.key("ctrl+b"); test.draw()
local shown = false
for _, a in ipairs(needle.views.areas) do if a.view == F.view then shown = true end end
test.check(not shown and needle.views.areas[1].x == 0, "Ctrl+B hides it, the page takes the room")
test.key("ctrl+b"); test.draw()
for _, a in ipairs(needle.views.areas) do if a.view == F.view then shown = true end end
test.check(shown, "Ctrl+B shows it again")
needle.extensions.turn_off("files"); test.draw()
test.check(needle.files == nil and needle.views.areas[1].x == 0, "turned off, it's gone")
