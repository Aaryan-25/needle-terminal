-- the terminal: asks once (wall: no), then a real shell in a panel, colours, keys, full window, and its end
local E = needle.extensions
local rec = E.by_name.terminal
if not (rec and io.open(rec.dir .. "/terminal")) then test.check(false, "the terminal isn't built (make)") return end
test.check(rec and rec.no_wall, "it's there, and asks for no wall")
test.check(E.asks(rec):find("wall: no", 1, true), "no wall is asked for, even of one that comes with Needle")
E.turn_off("terminal"); E.turn_on("terminal")
test.check(rec.status ~= "on", "not on until you allow it")
test.check(E.turn_on("terminal", true), "allowed in the manager: on")
needle.set("terminal.shell", "/bin/sh")
test.check(test.wait(5, function() return needle.commands.list["terminal:toggle"] ~= nil end), "its commands arrive")
test.check(rec.wall and rec.wall:find("^no wall: it asked"), "it runs with no wall, and says why")

local function shows(words)
  return test.wait(5, function()
    test.draw()
    for _, op in ipairs(test.panel("terminal", "terminal")) do if op:find(words, 1, true) then return true end end
    return false
  end)
end
test.key("ctrl+`")
test.check(test.wait(5, function() return rec.panels and rec.panels.terminal and needle.focus == rec.panels.terminal end), "Ctrl+`: a panel at the bottom, with the keyboard")
test.type("echo hi-$((40+2))\n")
test.check(shows("hi-42"), "typing goes to the shell; what it writes is drawn")
test.type("printf '\\033[31mRED\\033[0m\\n'\n")
test.check(shows("#d75f5f RED"), "colours")
test.type("printf 'a\\tb' | od -c | head -1\n")
test.check(shows("a  \\t   b") or shows("a   \\t   b"), "a tab typed in the shell's words arrives as written")
test.type("cat\n"); test.wait(0.3); test.type("xyz"); test.key("ctrl+c"); test.wait(0.3)
test.type("echo after-$?\n")
test.check(shows("after-130"), "Ctrl+C goes to the shell (it stops cat), not to Needle's copy")
test.key("ctrl+shift+x")
test.check(test.wait(2, function() local t = needle.views.top(); return t ~= nil and t ~= rec.panels.terminal end), "Ctrl+Shift+X still opens the manager (Ctrl+Shift+… stays Needle's)")
needle.views.overlays = {}; needle.views.focus(rec.panels.terminal)
test.type("seq 1 60\n"); test.check(shows("60"), "a lot of lines")
local p = rec.panels.terminal
needle_event("mouse_move", p.x + 40, p.y + 40); needle_event("wheel", 0, 5)
test.check(shows("lines back"), "the wheel scrolls back")
test.type(" "); test.key("backspace")
test.check(test.wait(3, function() test.draw(); for _, op in ipairs(test.panel("terminal", "terminal")) do if op:find("lines back", 1, true) then return false end end return true end), "typing goes back down")
test.type("printf '\\033[?1049hOTHER'; sleep 1.5; printf '\\033[?1049l'\n")
test.check(shows("OTHER"), "a full-screen program's own screen")
test.check(test.wait(4, function() test.draw(); local o = test.panel("terminal", "terminal"); for _, op in ipairs(o) do if op:find("OTHER", 1, true) and not op:find("printf", 1, true) then return false end end return true end) and shows("59"), "and yours back as it was after")
nc.clipboard("echo pasted-$((2*3))")
test.key("ctrl+shift+v"); test.key("return")
test.check(shows("pasted-6"), "Ctrl+Shift+V pastes")
test.key("ctrl+`")
test.check(test.wait(3, function() return needle.focus == needle.main end), "Ctrl+` from the terminal: back to the page")
needle.main.doc:insert("q")
test.check(needle.main.doc:text() == "q", "the page types again")
test.key("ctrl+`")
test.check(test.wait(3, function() return needle.focus == rec.panels.terminal end), "and Ctrl+` from the page: back to the terminal")

test.key("ctrl+shift+`")
test.check(test.wait(3, function() return needle.views.top() ~= nil and needle.views.top() == rec.panels.full end), "Ctrl+Shift+`: over the whole window")
test.type("echo full-$((1+1))\n")
test.check(test.wait(5, function()
  test.draw()
  for _, op in ipairs(test.panel("terminal", "full")) do if op:find("full-2", 1, true) then return true end end
end), "the same shell, there")
test.key("ctrl+`")
test.check(test.wait(3, function() return needle.views.top() == nil and rec.panels.terminal and needle.focus == needle.main end), "Ctrl+` there: back to the panel, and the page")
test.key("ctrl+shift+`"); test.wait(3, function() return needle.views.top() ~= nil end)
test.key("ctrl+shift+`")
test.check(test.wait(3, function() return needle.views.top() == nil and rec.panels.terminal and needle.focus == rec.panels.terminal end), "Ctrl+Shift+` again: back to the panel")

test.type("exit\n")
test.check(test.wait(5, function() return rec.panels.terminal == nil end), "exit: the panel goes")
test.check(test.wait(3, function() return needle.focus == needle.main end), "and the page has the keyboard")
test.check(test.wait(2, function() return (needle.line.message or ""):find("shell ended", 1, true) end), "it says so")
test.check(rec.status == "on", "the extension stays on (Ctrl+` starts a new shell)")

-- wall: no is only for a program with power: full
local dir = nc.config_dir .. "/extensions/nowall"
nc.make_folder(dir)
local f = io.open(dir .. "/extension.txt", "w"); f:write("name: nowall\nkind: program\nrun: cat\nwall: no\n"); f:close()
E.find_new()
local bad = false
for _, p in ipairs(E.by_name.nowall.problems) do if p.text:find("wall: no is for a program with power: full", 1, true) then bad = true end end
test.check(bad and not E.by_name.nowall.no_wall, "wall: no without power: full is refused, with the reason")
