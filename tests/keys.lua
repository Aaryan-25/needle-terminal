-- keys: the shortcut-keys manager
local E = needle.extensions
test.check(E.by_name.keys.status == "on", "keys comes with Needle and is on")
test.key("ctrl+alt+k")
test.check(needle.views.top() and needle.views.top().name == "keys", "Ctrl+Alt+K opens it")
test.type("save-as")
test.key("return")                                   -- change: press the new keys
test.key("ctrl+alt+s")
test.check(needle.commands.keys_for("save-as") == "ctrl+alt+s", "save-as is now Ctrl+Alt+S only (" .. needle.commands.keys_for("save-as") .. ")")
local f = io.open(nc.config_dir .. "/keys.txt"); local txt = f:read("a"); f:close()
test.check(txt:find("save-as = ctrl+alt+s", 1, true), "kept in keys.txt")
test.key("delete")
test.check(needle.commands.keys_for("save-as") == "", "Delete takes its keys away")
test.key("ctrl+r")
test.check(needle.commands.keys_for("save-as") == "ctrl+shift+s", "Ctrl+R puts them back (" .. needle.commands.keys_for("save-as") .. ")")
test.key("escape"); test.key("escape")
test.check(needle.views.top() == nil, "Escape clears what you typed, then closes")
-- kept between runs, and off means back to normal
f = io.open(nc.config_dir .. "/keys.txt", "w"); f:write("save = ctrl+alt+w\n"); f:close()
E.reload("keys")
test.check(needle.commands.keys_for("save"):find("ctrl+alt+w", 1, true) and not needle.commands.keys_for("save"):find("ctrl+s", 1, true), "keys.txt is put back when it loads")
E.turn_off("keys")
test.check(needle.commands.keys_for("save") == "ctrl+s", "turned off: every key back to normal")
