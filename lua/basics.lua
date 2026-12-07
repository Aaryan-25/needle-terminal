-- basics.lua: opening, saving, new pages, quitting, and running any command by its name.
--
--   needle.open(path)    open a file on the page (touch point "open")
--   needle.show(doc)     put a document on the page
-- Keys: Ctrl+N new · Ctrl+O open · Ctrl+S save · Ctrl+Shift+S save as · Ctrl+Q quit · Ctrl+Shift+P any command

local touch = require "touch"
local Doc = require "doc"

needle.docs = {}

function needle.show(doc)
  local known = false
  for _, d in ipairs(needle.docs) do if d == doc then known = true end end
  if not known then needle.docs[#needle.docs + 1] = doc end
  needle.main.doc, needle.main.top, needle.main.left = doc, 1, 0
  needle.views.focus(needle.main)
  nc.title(doc:name() .. " — Needle")
  touch.emit("page.shown", needle.main, doc)
  nc.redraw()
end
touch.signal("page.shown", "A document was put on a page.", { args = "view, doc" })

touch.action("open", "Opens a file on the page.", function(path)
  for _, d in ipairs(needle.docs) do                   -- already open: just show it
    if d.path == path then needle.show(d) return d end
  end
  local doc, why = Doc.open(path)
  if not doc then needle.say("Can't open: " .. tostring(why), 6) return nil, why end
  needle.show(doc)
  return doc
end, { args = "path", answer = "the document, or nil + why" })
function needle.open(path) return touch.call("open", path) end

touch.action("drop", "A file was dropped on the window: opens it.", function(path) needle.open(path) end, { args = "path" })

-- ------------------------------------------------------------------ asking for a path, with Tab completing it
local function folder_of(path) return path:match("^(.*)/[^/]*$") or "." end
local function suggest_path(text)
  local t = text:gsub("^~", nc.home)
  local dir, start = folder_of(t), t:match("[^/]*$")
  local out = {}
  for _, e in ipairs(nc.list(dir ~= "" and dir or "/") or {}) do
    if e.name:sub(1, #start) == start and (start:sub(1, 1) == "." or e.name:sub(1, 1) ~= ".") then
      out[#out + 1] = (t:match("^(.*/)") or "") .. e.name .. (e.folder and "/" or "")
    end
  end
  return out
end
local function ask_path(label, start, done)
  needle.ask { label = label, text = start, suggest = suggest_path, done = function(answer)
    if answer == "" then return end
    done((answer:gsub("^~", nc.home)))
  end }
end
local function here()
  local d = needle.main.doc
  return d.path and (folder_of(d.path) .. "/") or ((os.getenv("PWD") or nc.home) .. "/")
end

-- ------------------------------------------------------------------ commands
local function free() return not needle.line.asking and not needle.views.top() end

needle.command("new", "A new, empty page.", function() needle.show(Doc.new()) end, free)
needle.command("open", "Opens a file (Tab completes the path).", function()
  ask_path("Open: ", here(), function(p) needle.open(p) end)
end, free)

local function save_as(doc, after)
  ask_path("Save as: ", doc.path or here(), function(p)
    local ok, why = doc:save(p)
    if ok then needle.say("Saved " .. p); nc.title(doc:name() .. " — Needle"); if after then after() end
    else needle.say("Couldn't save: " .. tostring(why)) end
  end)
end
local function save(doc, after)
  if not doc.path then return save_as(doc, after) end
  local ok, why = doc:save()
  if ok then needle.say("Saved " .. doc.path); if after then after() end
  else needle.say("Couldn't save: " .. tostring(why)) end
end
needle.command("save", "Saves the page.", function() save(needle.main.doc) end, free)
needle.command("save-as", "Saves the page under a new name.", function() save_as(needle.main.doc) end, free)

-- quit: if something isn't saved, ask first
touch.action("quit", "Closes Needle (asks first if something isn't saved).", function()
  local unsaved = {}
  for _, d in ipairs(needle.docs) do if d:modified() then unsaved[#unsaved + 1] = d:name() end end
  if #unsaved == 0 then nc.quit() return end
  needle.ask { label = "Not saved: " .. table.concat(unsaved, ", ") .. ". Quit anyway? (y = quit, s = save all and quit) ",
    done = function(a)
      a = a:lower()
      if a == "y" or a == "yes" then nc.quit()
      elseif a == "s" then
        local unnamed, failed = 0, {}
        for _, d in ipairs(needle.docs) do
          if d:modified() and d.path then
            local ok, why = d:save()
            if not ok then failed[#failed + 1] = d:name() .. " (" .. tostring(why) .. ")" end
          elseif d:modified() then unnamed = unnamed + 1 end
        end
        if #failed > 0 then needle.say("Not quitting: couldn't save " .. table.concat(failed, ", "), 10)
        elseif unnamed > 0 then needle.say(unnamed .. " page(s) have no file name: save them first", 8)
        else nc.quit() end
      end
    end }
end)
needle.command("quit", "Closes Needle.", function() touch.call("quit") end, free)

-- run any command by its name
needle.command("run-command", "Runs any command by its name.", function()
  needle.ask { label = "Command: ", suggest = function(t)
    local out = {}
    for _, n in ipairs(needle.commands.names()) do
      if n:find(t, 1, true) and n ~= "run-command" and not n:match("^ask:") then out[#out + 1] = n end
    end
    return out
  end, done = function(name) if name ~= "" then needle.run(name) end end }
end, free)

needle.key("ctrl+n", "new"); needle.key("ctrl+o", "open"); needle.key("ctrl+s", "save")
needle.key("ctrl+shift+s", "save-as"); needle.key("ctrl+q", "quit"); needle.key("ctrl+shift+p", "run-command")
