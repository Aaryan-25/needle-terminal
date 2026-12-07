-- the glass: without a GPU (as in `make test`) it says so; with one (NEEDLE_TEST_GPU=1 under a screen) shaders work
if not nc.gpu() then
  local ok, why = nc.glass("t", "void main() { color = vec4(1.0); }")
  test.check(ok == false and why:find("no GPU"), "with no GPU, the glass says why")
  return
end
local ok, why = nc.glass("t", "uniform float curve;\nvoid main() {\n  vec2 p = v_uv * 2.0 - 1.0;\n  p *= 1.0 + curve * dot(p, p);\n  color = texture(u_screen, p * 0.5 + 0.5);\n}")
test.check(ok, "a glass compiles: " .. tostring(why))
nc.glass_value("curve", 0.1)
test.draw()
local bad, why2 = nc.glass("t", "void main() {\n  color = vec4(1.0);\n  nope\n}")
test.check(bad == false and why2:find("0:4"), "a broken glass says why, counting its own lines: " .. tostring(why2))
local ok3, why3 = nc.glass("t", "uniform vec3 tint;\nvoid main() {\n  vec4 now = texture(u_screen, v_uv);\n  vec4 before = texture(u_previous, v_uv);\n  color = vec4(max(now.rgb * tint, before.rgb * 0.9), 1.0);\n}")
test.check(ok3, "a burn-in glass with last frame (u_previous) and a vec3 value compiles: " .. tostring(why3))
nc.glass_value("tint", 0.2, 1.0, 0.4)
test.draw(); test.draw()
test.check(not pcall(nc.glass_value, ("n"):rep(60), 1), "a too-long value name is an error, not silently lost")
test.check(not pcall(nc.glass_value, "x"), "glass_value needs one to four numbers")
test.check(nc.glass("t", "") == true, "removing a layer")
-- layers stack, in order: a red layer then a "keep only green" layer = black; the other way round = red
local red = "void main() { color = vec4(1.0, 0.0, 0.0, 1.0); }"
local green_only = "void main() { vec4 c = texture(u_screen, v_uv); color = vec4(0.0, c.g, 0.0, 1.0); }"
nc.glass("a", red, 1); nc.glass("b", green_only, 2)
local names = {}
for _, l in ipairs(nc.glass_layers()) do names[#names + 1] = l.name end
test.check(table.concat(names, ",") == "a,b", "layers run in their order (" .. table.concat(names, ",") .. ")")
nc.glass("a", ""); nc.glass("b", "")
-- an extension's layer goes when it's off
local home = nc.config_dir .. "/extensions/crt/"
nc.make_folder(home)
local f = io.open(home .. "extension.txt", "w"); f:write("name: crt\n"); f:close()
f = io.open(home .. "init.lua", "w"); f:write("assert(needle.glass('void main() { color = texture(u_screen, v_uv) * 0.5 + texture(u_previous, v_uv) * 0.5; }', 5))"); f:close()
needle.extensions.find_new(); needle.extensions.turn_on("crt")
test.check(needle.extensions.by_name.crt.status == "on" and #nc.glass_layers() == 1, "an extension's glass layer (with its own last frame) is on")
test.draw(); test.draw()
needle.extensions.turn_off("crt")
test.check(#nc.glass_layers() == 0, "turned off, its glass layer is gone")
