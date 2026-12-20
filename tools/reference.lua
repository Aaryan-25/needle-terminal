-- needle --test tools/reference.lua: writes docs/REFERENCE.md from Needle itself (make reference)
-- Opens docs/REFERENCE.md for writing (replacing it), writes what lua/reference.lua makes, closes it.
local f = assert(io.open(nc.data_dir .. "/docs/REFERENCE.md", "w"))
f:write((require "reference").markdown(), "\n")
f:close()
print("wrote docs/REFERENCE.md")
