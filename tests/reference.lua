-- the reference can't go wrong: everything Needle has is in lua/reference.lua, everything there exists,
-- docs/REFERENCE.md is what it makes now, and every Lua example in the guide at least reads as Lua
local R = require "reference"
local function names(rows) local s = {} for _, r in ipairs(rows) do s[r[1]:match("^[%w_]+")] = true end return s end
local function missing(tbl, listed, skip)
  local out = {}
  for k in pairs(tbl) do if not listed[k] and not (skip and skip[k]) then out[#out + 1] = k end end
  table.sort(out)
  return table.concat(out, ", ")
end
local function extra(tbl, listed)
  local out = {}
  for k in pairs(listed) do if tbl[k] == nil then out[#out + 1] = k end end
  table.sort(out)
  return table.concat(out, ", ")
end
local n = names(R.needle)
local m = missing(needle, n)
test.check(m == "", "every part of needle is in the reference (missing: " .. m .. ")")
local x = extra(needle, n)
test.check(x == "", "everything in the reference's needle exists (not there: " .. x .. ")")
local c = names(R.nc)
test.check(missing(nc, c) == "", "every part of nc is in the reference (missing: " .. missing(nc, c) .. ")")
test.check(extra(nc, c) == "", "everything in the reference's nc exists (not there: " .. extra(nc, c) .. ")")
local api = needle.extensions.by_name.position.api
local e = names(R.ext)
test.check(missing(api, e) == "" and extra(api, e) == "", "an extension's ext table matches the reference (" .. missing(api, e) .. extra(api, e) .. ")")
local lines = {}
for k in pairs(R.lines) do lines[k] = true end
test.check(missing(needle.bridge.handlers, lines) == "", "every line a program can say is in the reference (missing: " .. missing(needle.bridge.handlers, lines) .. ")")
local no_about = {}
for k, call in pairs(needle.bridge.calls) do if (call.about or "") == "" then no_about[#no_about + 1] = k end end
test.check(#no_about == 0, "every call says what it does (" .. table.concat(no_about, ", ") .. ")")
local f = io.open(nc.data_dir .. "/docs/REFERENCE.md")
local now = f and f:read("a") or ""
if f then f:close() end
test.check(now == R.markdown() .. "\n", "docs/REFERENCE.md is up to date (make reference writes it)")
-- the guide's Lua examples read as Lua
local guide = io.open(nc.data_dir .. "/docs/EXTENSIONS.md"):read("a")
local bad, count = {}, 0
for block in guide:gmatch("```lua\n(.-)```") do
  count = count + 1
  local ok, why = load(block, "example", "t")
  if not ok then bad[#bad + 1] = why end
end
test.check(count > 5 and #bad == 0, count .. " Lua examples in the guide all read as Lua (" .. table.concat(bad, " | ") .. ")")
