-- make.lua: making a new extension from a template (templates/lua, templates/shell, templates/python).
-- Every {{name}} in a template's files becomes the new extension's name.

local ext = ...
local make = {}

local CODE = { lua = "init.lua", shell = "main.sh", python = "main.py" }

-- HOW create() WORKS: refuse "needle", an existing folder or an existing extension name -> copy each file of the
-- template folder into ~/.config/needle/extensions/<name>/, replacing every {{name}} with the name -> let Needle
-- find it and turn it on -> return the path of its main code file (to open it).
function make.create(template, name)
  if name == "needle" then return nil, "\"needle\" is Needle's own name" end
  local from = ext.file("templates/" .. template)
  local to = nc.config_dir .. "/extensions/" .. name
  if nc.info(to) then return nil, "there's already a folder called " .. name .. " in " .. nc.config_dir .. "/extensions" end
  if needle.extensions.by_name[name] then return nil, "there's already an extension called " .. name end
  local files = nc.list(from)
  if not files then return nil, "the template " .. template .. " is missing (" .. from .. ")" end
  nc.make_folder(to)
  for _, f in ipairs(files) do
    local i = io.open(from .. "/" .. f.name, "r")
    local text = i:read("a"); i:close()
    local o = io.open(to .. "/" .. f.name, "w")
    o:write((text:gsub("{{name}}", name))); o:close()
  end
  needle.extensions.find_new()
  needle.extensions.turn_on(name)
  return to .. "/" .. CODE[template]
end

-- ask(): asks for a name (letters, numbers, - and _ only), makes it, closes the menu, opens its code, and says
-- whether it is on.
function make.ask(template, menu)
  needle.ask { label = "Name for the new extension (letters, numbers, - and _): ", done = function(name)
    if name == "" then return end
    if not name:match("^[%w_%-]+$") then return needle.say("\"" .. name .. "\" can only have letters, numbers, - and _", 6) end
    if name == "needle" then return needle.say("\"needle\" is Needle's own name: pick another", 6) end
    local code, why = make.create(template, name)
    if not code then return needle.say("Couldn't make it: " .. why, 8) end
    menu.close()
    needle.open(code)
    local r = needle.extensions.by_name[name]
    needle.say(name .. " is " .. r.status .. ". Change it and save: it reloads by itself.", 8)
  end }
end

return make
