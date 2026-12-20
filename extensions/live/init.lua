-- live: the live view on the right. Ctrl+Alt+L starts it for the page you're on; from then on, every save runs
-- it again (F5 does too), and so does a pause in your typing (live.while_typing, live.pause). It runs in the background: Needle never waits for it.
--   programs   run, and what they print (and their errors) is shown: .py .js .sh .lua .c .go …
-- How each ending is run is a setting, live.<ending>: a command with {file} (the page's file) and {w} {h} (the
-- panel's size). A command can also write a picture to {out}: the live view then shows the picture. (An HTML
-- page drawn by a browser engine comes with the litehtml extension; no outside browser is used.)
-- Programs get 10 seconds (live.seconds).

local ext = ...
-- One setting per file ending: the command that "makes" it. {file}, {out}, {w}, {h}, {bin} are filled in later.
-- out_dir: where pictures and the typing copy go (its own data folder).
local DEFAULTS = {
  py = "python3 {file}", js = "node {file}", sh = "sh {file}", lua = "lua {file}", rb = "ruby {file}",
  c = "cc -o {bin} {file} && {bin}", go = "go run {file}",
}
for e, cmd in pairs(DEFAULTS) do ext.setting(e, cmd, "How the live view makes ." .. e .. " files ({file}, {out}, {w}, {h}, {bin}: a program it builds).") end

local out_dir = nc.config_dir .. "/data/live"
nc.make_folder(out_dir)

-- ------------------------------------------------------------------ the view
-- THE VIEW: one line saying what it's doing, then either a picture (shrunk to fit, never enlarged) or the program's
-- printed lines (the wheel scrolls them).
local Live = needle.View:extend()
Live.name = "live"
local view = Live:new()
view.lines, view.state = {}, "waiting for a save"
local panel

function Live:draw(x, y, w, h)
  local font, look = needle.look.font, needle.look
  nc.rect(x, y, w, h, look.background)
  local lh = font:height() + 2
  font:text(view.state, x + 8, y + 4, look.dim)
  local top = y + lh + 8
  if view.picture then
    local pw, ph = view.picture:size()
    local z = math.min((w - 8) / pw, (h - lh - 12) / ph, 1)
    view.picture:draw(x + 4, top, math.floor(pw * z), math.floor(ph * z))
  else
    for i, line in ipairs(view.lines) do
      local ly = top + (i - 1 - (view.scroll or 0)) * lh
      if ly > y + h then break end
      if ly >= top then font:text(line, x + 8, ly, look.text) end
    end
  end
end
function Live:wheel(dx, dy) view.scroll = math.max(0, (view.scroll or 0) - math.floor(dy * 3)); nc.redraw() end

-- ------------------------------------------------------------------ making it
local job                                              -- the program running now (one at a time)
-- HOW make() WORKS: the page needs a file (for its ending and folder) -> find the command for its ending (its own
-- settings' names are skipped) -> stop a job still running (one at a time) -> a fresh picture name -> while typing,
-- write the page's current words to a copy instead of using your file -> fill in the {…} parts, each quoted for
-- the shell -> start it in the file's folder -> remember the job. It does NOT wait: the timer below watches it.
local function make(doc, unsaved)
  if not doc or not doc.path then view.state = "this page has no file yet: save it first"; nc.redraw() return end
  local e = (doc.path:match("%.([%w]+)$") or ""):lower()
  local OWN = { seconds = true, pause = true, while_typing = true }   -- its other settings aren't endings
  local cmd = not OWN[e] and ext.get(e) or nil
  if type(cmd) ~= "string" then cmd = nil end
  if not cmd or cmd == "" then view.state = "nothing set to make ." .. e .. " files (setting live." .. e .. ")"; nc.redraw() return end
  if job then job.p:close(); job = nil end
  local w, h = math.max(200, view.w or 440), math.max(200, (view.h or 600) - 30)
  local out = out_dir .. "/view-" .. os.time() .. "-" .. math.random(1000, 9999) .. ".png"
  local q = function(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
  local file = doc.path
  if unsaved then                                      -- while typing: what's on the page now, in a copy (your file isn't touched)
    file = out_dir .. "/typing." .. e
    local f = io.open(file, "w")
    if not f then return end
    f:write(doc:text()); f:close()
  end
  local fill = { file = q(file), out = q(out), w = tostring(w), h = tostring(h), bin = q(out_dir .. "/program") }   -- (a function: a % in a path stays a %)
  local line = cmd:gsub("{(%w+)}", function(k) return fill[k] end)
  local p, why = nc.run({ "sh", "-c", line }, { folder = doc.path:match("^(.*)/") })
  if not p then view.state = "couldn't start: " .. tostring(why); nc.redraw() return end
  job = { p = p, out = out, wants_picture = cmd:find("{out}", 1, true) ~= nil, started = nc.time(), text = {}, name = doc:name() }
  view.state = "making " .. doc:name() .. " …"
  nc.redraw()
end

-- HOW THE WATCHER WORKS (10 times a second): collect output and errors; still running and within the time limit ->
-- wait. Otherwise stop it, then show the picture (if the command makes one and it exists; the file is deleted after
-- loading) or the printed lines, and a status line with the time taken and any error code.
needle.every(0.1, function()                           -- watching the running job (Needle never waits for it)
  if not job then return end
  local o = job.p:read(); if o then job.text[#job.text + 1] = o end
  local e = job.p:read_errors(); if e then job.text[#job.text + 1] = e end
  local alive, code = job.p:alive()
  local took = nc.time() - job.started
  if alive and took < (tonumber(ext.get("seconds")) or 10) then return end
  if not alive then local o2 = job.p:read(); if o2 then job.text[#job.text + 1] = o2 end end
  job.p:close()                                        -- (stops it, if it's still going)
  if alive then job.text[#job.text + 1] = "\n(stopped: it took more than " .. tostring(ext.get("seconds")) .. " s)" end
  local text = table.concat(job.text)
  view.picture, view.lines, view.scroll = nil, {}, 0
  if job.wants_picture and nc.info(job.out) then
    view.picture = nc.picture(job.out)
    os.remove(job.out)
  end
  if not view.picture then for l in (text .. "\n"):gmatch("(.-)\n") do view.lines[#view.lines + 1] = l end end
  view.state = string.format("%s · %s · %.1f s · F5 again", job.name, os.date("%H:%M:%S"), took) .. ((code and code ~= 0) and ("  (exit code " .. code .. ")") or "")
  job = nil
  nc.redraw()
end)

-- ------------------------------------------------------------------ when
-- start(): remember which document to follow, make (or show) the "live" panel (from the panels extension, which
-- this one needs), keep the keyboard on the page, and make it now.
-- After each save of that document -> make again. While typing (if live.while_typing): each change restarts a
-- short timer; when you pause for live.pause seconds, it makes from the unsaved words.
local following                                        -- the document the live view follows
local function start(doc)
  following = doc
  if not panel or not needle.panels then panel = needle.panels.add { title = "live", view = view, on_close = function() panel, following = nil, nil end } end
  needle.panels.show(panel)
  needle.views.focus(needle.main)
  make(doc)
end
needle.after("doc.save", function(ok, doc) if ok and doc == following then make(doc) end end)
-- as you type: once you pause (live.pause seconds), it runs what's on the page (not saved yet)
local pending
needle.on("doc.changed", function(doc)
  if doc ~= following or not ext.get("while_typing") then return end
  if pending then pending:stop() end
  pending = needle.later(tonumber(ext.get("pause")) or 1, function() pending = nil; if following == doc then make(doc, true) end end)
end)
needle.command("live", "Shows the live view of the page you're on (and makes it again every time you save).", function()
  start(needle.current_doc())
end, function() return not needle.line.asking and not needle.views.top() end)
needle.command("live:again", "Makes the live view again.", function() if following then make(following) end end,
  function() return following ~= nil and not needle.line.asking end)
needle.key("ctrl+alt+l", "live")
needle.key("f5", "live:again")
ext.cleanup(function() if job then job.p:close() end end)
