-- command-palette: Ctrl+Shift+P asks for a command's name on the bottom line and runs it.
-- Typing narrows the list (any part of the name); Tab takes the first.

needle.command("run-command", "Runs any command by its name.", function()
  needle.ask { label = "Command: ", suggest = function(t)
    local out = {}
    for _, n in ipairs(needle.commands.names()) do
      if n:find(t, 1, true) and n ~= "run-command" and not n:match("^ask:") then out[#out + 1] = n end
    end
    return out
  end, done = function(name) if name ~= "" then needle.run(name) end end }
end, function() return not needle.line.asking and not needle.views.top() end)
needle.key("ctrl+shift+p", "run-command")
