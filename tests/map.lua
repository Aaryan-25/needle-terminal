-- map: asks Mask what a file is and shows it; opens a program's source; quick save.
-- A pretend mask (a shell script) answers like the real one, so this runs anywhere.
local dir = nc.config_dir
local src = dir .. "/source/grep-3.11"
nc.make_folder(dir .. "/source"); nc.make_folder(src)
local f = io.open(src .. "/grep.c", "w"); f:write("int main(void) { return 0; }\n"); f:close()
f = io.open(dir .. "/mask", "w")
f:write([[#!/bin/sh
case "$1" in
  where)  printf 'file: %s\nkind: program\nfrom: guix\nprogram: grep\nversion: 3.11\nrecipe: guix edit grep\nreadable: yes (its source is on the map)\n' "$2" ;;
  source) echo "asking guix for the source of grep@3.11 …"; echo "]] .. src .. [[" ;;
  -y)     [ "$2" = save ] && echo "saved 'quick-test'" ;;
  *)      echo "mask: no command called '$1'" >&2; exit 1 ;;
esac
]]); f:close()
nc.set_mode(dir .. "/mask", tonumber("755", 8))
needle.set("map.mask", dir .. "/mask")
needle.set("map.admin", "")

f = io.open(dir .. "/grep", "w"); f:write("pretend\n"); f:close()
needle.open(dir .. "/grep")
test.key("ctrl+alt+i")
local P = needle.panels
test.check(P.active and P.active.title == "map", "Ctrl+Alt+I opens the map in a panel")
local v = P.active.view
local function row(key) for _, r in ipairs(v.rows) do if r.key == key then return r.value end end end
test.wait(10, function() return row("program") ~= nil end)
test.check(row("program") == "grep" and row("version") == "3.11", "it shows the program and its version (" .. tostring(row("program")) .. ")")
test.check(row("file") == dir .. "/grep", "it asked about the page's file")

test.key("ctrl+alt+g")
test.wait(10, function() return needle.files.root == nc.real_path(src) end)
test.check(needle.files.root == nc.real_path(src), "Ctrl+Alt+G opens the source in the folder tree (" .. tostring(needle.files.root) .. ")")

test.key("ctrl+alt+s")
test.wait(10, function() return v.state:find("saved", 1, true) end)
test.check(v.state == "saved 'quick-test'", "Ctrl+Alt+S makes a quick save (" .. tostring(v.state) .. ")")

-- No mask at all: it says so, instead of breaking.
needle.set("map.mask", dir .. "/no-such-mask")
test.key("ctrl+alt+i")
test.wait(5, function() return v.state:find("couldn", 1, true) end)
test.check(v.state:find("couldn", 1, true) ~= nil, "a missing mask is explained (" .. tostring(v.state) .. ")")

-- The folder tree in the map's colours.
local store = dir .. "/store"
nc.make_folder(store); nc.make_folder(store .. "/hash-grep-3.11"); nc.make_folder(store .. "/hash-linux-firmware-1")
f = io.open(store .. "/hash-grep-3.11/grep", "w"); f:write("\127ELF a Guix program\n"); f:close()
f = io.open(store .. "/hash-linux-firmware-1/blob", "w"); f:write("blob\n"); f:close()
f = io.open(dir .. "/notes.txt", "w"); f:write("my notes\n"); f:close()
f = io.open(dir .. "/downloaded", "w"); f:write("\127ELF from a website\n"); f:close()
needle.set("map.store", store)
local function colour(path, folder) return needle.call("files.row_colour", { path = path, name = path:match("[^/]+$"), folder = folder, depth = 0 }) end
test.check(colour(store .. "/hash-grep-3.11/grep") == "#5dcaa5", "a Guix program is teal")
test.check(colour(store .. "/hash-linux-firmware-1/blob") == "#f0997b", "firmware is closed")
test.check(colour(dir .. "/notes.txt") == "#afa9ec", "your text is yours")
test.check(colour(dir .. "/downloaded") == "#f0997b", "a program with no recipe is closed")
test.check(colour(dir, true) == nil, "a folder of yours keeps the usual colour")
needle.set("map.colours", false)
test.check(colour(dir .. "/notes.txt") == nil, "colours can be turned off")
