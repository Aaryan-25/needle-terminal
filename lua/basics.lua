-- basics.lua: opening, saving, new pages, quitting.
--
--   needle.open(path)    open a file on the page (touch point "open")
--   needle.show(doc)     put a document on the page
-- Keys: Ctrl+N new · Ctrl+O open · Ctrl+S save · Ctrl+Shift+S save as · Ctrl+Q quit

-- HOW THIS FILE FITS: start.lua requires this after the page and bottom line exist. It adds the "open" and "quit"
-- touch points and the basic file commands with their keys. needle.docs lists every document ever shown.
local touch = require "touch"
local Doc = require "doc"

needle.docs = {}

-- the document of the page that has the keyboard (a second page in a panel, say), else the main page's
-- current_doc(): if the view with the keyboard has a document, that one; else the main page's.
function needle.current_doc()
  local f = needle.focus
  return (f and f.doc) or needle.main.doc
end

-- show(): add the document to needle.docs (once), put it on the main page at the top-left, give the page the
-- keyboard, set the window title, tell everyone "page.shown", redraw.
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

-- HOW "open" WORKS: work out the file's real path (links and ".." resolved) -> if any open document is that same
-- file, just show it -> else load it (Doc.open); failure -> say why, answer nil + why -> show it.
touch.action("open", "Opens a file on the page.", function(path)
  local real = nc.real_path(path) or path              -- the same file however it's named (links, "..", ./)
  for _, d in ipairs(needle.docs) do                   -- already open: just show it
    if d.path and (d.path == path or (nc.real_path(d.path) or d.path) == real) then needle.show(d) return d end
  end
  local doc, why = Doc.open(path)
  if not doc then needle.say("Can't open: " .. tostring(why), 6) return nil, why end
  needle.show(doc)
  return doc
end, { args = "path", answer = "the document, or nil + why" })
function needle.open(path) return touch.call("open", path) end

touch.action("drop", "A file was dropped on the window: opens it.", function(path) needle.open(path) end, { args = "path" })

-- ------------------------------------------------------------------ asking for a path, with Tab completing it
-- folder_of(): everything before the last "/" ("." if none).
-- HOW suggest_path() WORKS (Tab in "Open:"): "~" becomes your home -> split into folder + the start of a name ->
-- list the folder -> keep names that begin with what's typed (hidden "." names only if you typed a ".") ->
-- each suggestion is the full path, with "/" after folders.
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
-- ask_path(): asks on the bottom line with Tab completion; an empty answer does nothing; "~" becomes home.
-- here(): the folder of the current document, or the folder Needle was started from (PWD), or home.
local function ask_path(label, start, done)
  needle.ask { label = label, text = start, suggest = suggest_path, done = function(answer)
    if answer == "" then return end
    done((answer:gsub("^~", nc.home)))
  end }
end
local function here()
  local d = needle.current_doc()
  return d.path and (folder_of(d.path) .. "/") or ((os.getenv("PWD") or nc.home) .. "/")
end

-- ------------------------------------------------------------------ commands
-- free(): these commands only run when nothing is being asked and no overlay is open (their `when`).
local function free() return not needle.line.asking and not needle.views.top() end

needle.command("new", "A new, empty page.", function() needle.show(Doc.new()) end, free)
needle.command("open", "Opens a file (Tab completes the path).", function()
  ask_path("Open: ", here(), function(p) needle.open(p) end)
end, free)

-- save_as(): ask for a name (starting with the current one), save there, say so, retitle, then run `after`.
-- save(): no file name yet -> save_as; else save in place. Both say what happened.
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
needle.command("save", "Saves the page that has the keyboard.", function() save(needle.current_doc()) end, free)
needle.command("save-as", "Saves the page that has the keyboard under a new name.", function() save_as(needle.current_doc()) end, free)

-- quit: if something isn't saved, ask first
-- HOW "quit" WORKS: list every unsaved document. None -> quit now. Else ask: "y"/"yes" -> quit without saving;
-- "s" -> save every unsaved document that has a name; if any failed, or some have no name, don't quit and say
-- why; else quit. Any other answer -> nothing happens (stay).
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

needle.key("ctrl+n", "new"); needle.key("ctrl+o", "open"); needle.key("ctrl+s", "save")
needle.key("ctrl+shift+s", "save-as"); needle.key("ctrl+q", "quit")
