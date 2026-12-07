-- {{name}}: a Needle extension written in Lua. It runs inside Needle with the same power as Needle's own code.
-- Save this file (Ctrl+S) and it reloads by itself. If something breaks, Ctrl+E shows what and where.
-- The guide: Ctrl+E → MAKE ONE. Every touch point, with examples: Ctrl+E → TOUCH POINTS.

local ext = ...                       -- this extension's own table: ext.name, ext.dir, ext.setting, ext.cleanup …

-- 1. a setting (shows in the extension menu, saved in ~/.config/needle/settings.txt as {{name}}.greeting)
ext.setting("greeting", "Hello from {{name}}", "What {{name}} says.")

-- 2. a command, and a key for it
needle.command("{{name}}:hello", "Says hello.", function()
  needle.say(ext.get("greeting"))
end)
needle.key("ctrl+alt+h", "{{name}}:hello")

-- 3. a hook on a touch point: after every save, say how many lines were saved
needle.after("doc.save", function(ok, doc)
  if ok then needle.say("{{name}}: saved " .. #doc.lines .. " lines") end
end)

-- 4. (try it) change how Needle does something: put a mark beside every line with TODO in it
-- needle.replace("page.draw_line", function(original, view, doc, l, x, y)
--   original(view, doc, l, x, y)
--   if doc.lines[l]:find("TODO") then nc.rect(x - 8, y + 2, 3, needle.look.font:height() - 4, needle.look.text) end
-- end)

-- 5. anything to undo when it's turned off? (hooks, commands and keys are removed for you)
ext.cleanup(function() end)
