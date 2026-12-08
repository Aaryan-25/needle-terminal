-- the wall: a program (with bubblewrap) sees only its folders, writes only there, and has no network unless asked
if not os.execute("command -v bwrap >/dev/null 2>&1") then test.check(true, "no bubblewrap: skipped") return end
local E = needle.extensions
local function write(p, t) local f = assert(io.open(p, "w")); f:write(t); f:close() end
local secret = nc.config_dir .. "/secret.txt"
write(secret, "do not read")
local dir = nc.config_dir .. "/extensions/walled"
nc.make_folder(dir)
write(dir .. "/extension.txt", "name: walled\nkind: program\nrun: sh probe.sh\n")
write(dir .. "/probe.sh", table.concat({
  'if cat "' .. secret .. '" >/dev/null 2>&1; then echo "log\tread: yes"; else echo "log\tread: no"; fi',
  'if echo x > "' .. nc.config_dir .. '/escaped.txt" 2>/dev/null; then echo "log\twrite: yes"; else echo "log\twrite: no"; fi',
  'if echo x > "$NEEDLE_DATA/mine.txt"; then echo "log\tdata: yes"; else echo "log\tdata: no"; fi',
  'if ls /sys/class/net 2>/dev/null | grep -qv "^lo$"; then echo "log\tnet: yes"; else echo "log\tnet: no"; fi',
  'cat >/dev/null',
}, "\n"))
E.find_new(); E.turn_on("walled")
test.wait(5, function() return test.journal_has("net: ") end)
test.check(test.journal_has("starting: a wall"), "a program starts inside a wall (journal)")
test.check(test.journal_has("read: no"), "it can't read your files")
test.check(not nc.info(nc.config_dir .. "/escaped.txt"), "what it writes outside its folders never reaches the real disk")
test.check(test.journal_has("data: yes"), "it writes in its own data folder")
test.check(test.journal_has("net: no"), "no network unless extension.txt says network: yes")
test.check(E.by_name.walled.wall:find("network no", 1, true), "its record says what it was given")
-- a program changes only its own settings: it can't switch its wall off
write(dir .. "/probe.sh", 'printf "call\\tc1\\tset\\tbridge.wall\\toff\\n"; cat >/dev/null\n')
E.reload("walled")
test.wait(3, function() return false end)
test.check(needle.setting("bridge.wall") == "auto", "a program can't change another's setting (bridge.wall stays auto)")
-- its calls are held to its wall too: no opening a file it can't see, no running another extension's command
write(dir .. "/probe.sh", 'printf "call\\tc1\\topen\\t' .. secret .. '\\n"; printf "call\\tc2\\tcommand\\tlive\\n"; while read -r l; do printf "log\\tgot: %s\\n" "$(printf %s "$l" | tr "\\t" " ")"; done\n')
E.reload("walled")
test.wait(3, function() return test.journal_has("got: reply c2") end)
test.check(test.journal_has("is outside walled's wall"), "a walled program can't open a file outside its wall through Needle")
test.check(test.journal_has("a walled program runs only its own commands"), "nor run another extension's command")
