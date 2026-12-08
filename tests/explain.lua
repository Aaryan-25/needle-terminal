-- explain: an extension's mistakes come with what's right ("did you mean …?", the right shape of a call)
local E = needle.extensions
local function write(p, t) local f = assert(io.open(p, "w")); f:write(t); f:close() end
local dir = nc.config_dir .. "/extensions/typos"
nc.make_folder(dir)
write(dir .. "/extension.txt", "name: typos\nabuot: misspelt\n")
write(dir .. "/init.lua", [[
needle.before("doc.sav", function() end)
needle.key("ctrl+alt+f11", "typos:helo")
needle.command("typos:hello", "hi", function() end)
local ok, why = pcall(needle.key, "ctrl+alt+f11")
needle.journal.add("info", "typos", "key without a command: " .. tostring(why))
ok, why = pcall(needle.command, "typos:x", "about", "not a function")
needle.journal.add("info", "typos", "command without fn: " .. tostring(why))
]])
E.find_new(); E.turn_on("typos")
local r = E.by_name.typos
test.check(r.problems[1] and r.problems[1].text:find("did you mean about%?"), "a misspelt field in extension.txt: did you mean about? (" .. tostring(r.problems[1] and r.problems[1].text) .. ")")
test.check(test.journal_has('hooks "doc.sav", but no one defines that touch point (did you mean doc.save?)'), "a misspelt touch point: did you mean doc.save?")
test.check(test.journal_has('is for "typos:helo", but no command has that name (did you mean typos:hello?)'), "a key for a misspelt command: did you mean typos:hello?")
test.check(test.journal_has("needle.key(keys, command): the second (command) should be string, not nothing"), "a call missing a piece says its right shape")
test.check(test.journal_has("needle.command(name, about, fn [, when]): the third (fn) should be function, not string"), "and which piece is wrong")
-- a program's misspelt call
if os.execute("command -v python3 >/dev/null 2>&1") then
  local pd = nc.config_dir .. "/extensions/typo-prog"
  nc.make_folder(pd)
  write(pd .. "/extension.txt", "name: typo-prog\nkind: program\nrun: python3 -u main.py\n")
  write(pd .. "/main.py", "from needle import ext, NeedleError\ntry: ext.call('txt')\nexcept NeedleError as e: ext.log('refused: ' + str(e))\next.run()\n")
  E.find_new(); E.turn_on("typo-prog")
  test.check(test.wait(5, function() return test.journal_has('refused: no call named "txt" (did you mean text?)') end), "a program's misspelt call: did you mean text?")
end
