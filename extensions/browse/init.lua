-- browse: one key for opening a page, whichever browser extensions are on. Each browser is a separate
-- extension with an "<name>:open" command; with more than one, this asks which (Tab takes the first).
local BROWSERS = { "litehtml", "netsurf" }                 -- (a new browser extension: add its name here)

-- HOW IT WORKS: find which browser extensions are on (they have a "<name>:open" command). None -> say so. One ->
-- run it. Several -> ask which (Tab suggests); the chosen one runs a moment later (needle.later 0), after the
-- question has closed, so its own question can appear. The `when` function hides this command while asking.
needle.command("browse", "Opens a web page in a browser panel (asks which browser, if there are several).", function()
  local have = {}
  for _, b in ipairs(BROWSERS) do if needle.commands.list[b .. ":open"] then have[#have + 1] = b end end
  if #have == 0 then return needle.say("No browser extension is on: turn on litehtml or netsurf (Ctrl+Shift+X)") end
  if #have == 1 then return needle.run(have[1] .. ":open") end
  needle.ask { label = "Which browser (" .. table.concat(have, " or ") .. ")? ", text = "",
    suggest = function(t)
      local out = {}
      for _, b in ipairs(have) do if b:find(t, 1, true) then out[#out + 1] = b end end
      return out
    end,
    done = function(b)
      for _, h in ipairs(have) do if h == b then return needle.later(0, function() needle.run(b .. ":open") end) end end
      needle.say("Not one of them: " .. b)
    end }
end, function() return not needle.line.asking end)
needle.key("ctrl+alt+u", "browse")
