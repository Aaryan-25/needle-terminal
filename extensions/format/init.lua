-- format: tidies code with its language's formatter. Needle doesn't format anything itself: it hands the page's
-- words to a formatter program (through nc.run, on its input) and puts back what it answers.
--   Ctrl+Shift+I formats the page. Setting format.on_save: format every time you save.
--   Which program for which file ending is the setting format.<ending> ("" = none). If a program isn't installed,
--   it says so; nothing is changed if the formatter fails (its complaint goes to the bottom line and the journal).
-- The formatter gets 3 seconds (setting format.seconds); a cursor stays on the same line.

local ext = ...
-- One setting per file ending, holding the formatter command (format.py, format.lua ...). You can change them.
local DEFAULTS = {
  c = "clang-format", h = "clang-format", cpp = "clang-format", hpp = "clang-format",
  py = "black -q -", lua = "stylua -", sh = "shfmt", go = "gofmt", rs = "rustfmt --emit stdout",
  js = "prettier --stdin-filepath x.js", ts = "prettier --stdin-filepath x.ts", json = "prettier --stdin-filepath x.json",
  css = "prettier --stdin-filepath x.css", html = "prettier --stdin-filepath x.html", md = "",
}
for ending, cmd in pairs(DEFAULTS) do ext.setting(ending, cmd, "The formatter for ." .. ending .. " files (\"\" = none).") end

-- command_for(): the file ending decides the command. "on_save" and "seconds" are skipped because they are this
-- extension's other settings, not endings. No ending / no command set -> nil + why.
local function command_for(doc)
  local e = doc.path and doc.path:match("%.([%w]+)$")
  if not e then return nil, "this page has no file ending, so I don't know its language" end
  local cmd = e:lower() ~= "on_save" and e:lower() ~= "seconds" and ext.get(e:lower()) or nil
  if type(cmd) ~= "string" then cmd = nil end
  if not cmd or cmd == "" then return nil, "no formatter set for ." .. e .. " (setting format." .. e:lower() .. ")" end
  return cmd
end

-- run the formatter on the words; → the tidied words, or nil + why. (Waits, at most format.seconds.)
-- HOW run() WORKS: start `sh -c <command>` in the file's folder. Until the time limit: feed it the text in 64 KB
-- pieces (then close its input so it knows the text is complete), collect its output and errors, and check if it
-- ended. Exit 127 = not installed; other non-zero = its first error line; 0 = the output is the tidy text.
-- Too slow -> stop it. Note: Needle waits (is frozen) while this runs, at most format.seconds.
local function run(cmd, text, folder)
  local argv = { "sh", "-c", cmd }                    -- (through the shell: quotes in the setting work as typed)
  local p, why = nc.run(argv, { folder = folder })
  if not p then return nil, why end
  local sent, out, err = 1, {}, {}
  local stop_at = nc.time() + (tonumber(ext.get("seconds")) or 3)
  while nc.time() < stop_at do
    if sent <= #text then
      local n = p:write(text:sub(sent, sent + 65535))
      if n == nil then sent = #text + 1 else sent = sent + n end
      if sent > #text then p:close_input() end
    end
    local o = p:read(); if o then out[#out + 1] = o end
    local e = p:read_errors(); if e then err[#err + 1] = e end
    local alive, code = p:alive()
    if not alive then
      local o2 = p:read(); if o2 then out[#out + 1] = o2 end
      local e2 = p:read_errors(); if e2 then err[#err + 1] = e2 end
      p:close()
      if code == 127 then return nil, (cmd:match("^%S+") or cmd) .. " isn't installed" end
      if code ~= 0 then return nil, (table.concat(err):match("[^\n]+") or ("it ended with code " .. code)) end
      return table.concat(out)
    end
    nc.sleep(0.005)
  end
  p:close()
  return nil, (cmd:match("^%S+") or cmd) .. " took too long"
end

-- HOW format() WORKS: find the command (none -> say why unless quiet) -> run it -> failure: say and log, change nothing
-- -> same text: "Already tidy" -> else replace the whole page as ONE undo step, and put the cursor back on the same
-- line number (start of the line).
local function format(doc, quiet)
  local cmd, why = command_for(doc)
  if not cmd then if not quiet then needle.say(why, 6) end return false end
  local text = doc:text() .. "\n"
  local tidy, err = run(cmd, text, doc.path and doc.path:match("^(.*)/"))
  if not tidy then needle.say("Not formatted: " .. tostring(err), 8); ext.log("not formatted: " .. tostring(err)); return false end
  tidy = tidy:gsub("\n$", "")
  if tidy == doc:text() then if not quiet then needle.say("Already tidy") end return true end
  local l = doc.l
  doc:together(function()                              -- one Ctrl+Z puts it back as it was
    doc:remove(1, 1, #doc.lines, #doc.lines[#doc.lines] + 1)
    doc:insert(tidy)
  end)
  doc:set_cursor(math.min(l, #doc.lines), 1)
  if not quiet then needle.say("Formatted with " .. cmd:match("^%S+")) end
  return true
end
needle.format = format

needle.DocView.command("format", "Tidies the page with its language's formatter.", "ctrl+shift+i", function(v, doc) format(doc) end)
-- Format on save: before every save, if format.on_save is on and there's a formatter, tidy first. `formatting`
-- stops it from running again if formatting itself causes a save.
local formatting = false
needle.before("doc.save", function(doc)
  if ext.get("on_save") and not formatting and command_for(doc) then
    formatting = true
    format(doc, true)
    formatting = false
  end
end)
