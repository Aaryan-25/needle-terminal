-- the glass: without a GPU (as in `make test`) it says so; with one (NEEDLE_TEST_GPU=1 under a screen) shaders work
if not nc.gpu() then
  local ok, why = nc.glass("void main() { color = vec4(1.0); }")
  test.check(ok == false and why:find("no GPU"), "with no GPU, the glass says why")
  return
end
local ok, why = nc.glass("uniform float curve;\nvoid main() {\n  vec2 p = v_uv * 2.0 - 1.0;\n  p *= 1.0 + curve * dot(p, p);\n  color = texture(u_screen, p * 0.5 + 0.5);\n}")
test.check(ok, "a glass compiles: " .. tostring(why))
nc.glass_value("curve", 0.1)
test.draw()
local bad, why2 = nc.glass("void main() {\n  color = vec4(1.0);\n  nope\n}")
test.check(bad == false and why2:find("0:4"), "a broken glass says why, counting its own lines: " .. tostring(why2))
local ok3, why3 = nc.glass("uniform vec3 tint;\nvoid main() {\n  vec4 now = texture(u_screen, v_uv);\n  vec4 before = texture(u_previous, v_uv);\n  color = vec4(max(now.rgb * tint, before.rgb * 0.9), 1.0);\n}")
test.check(ok3, "a burn-in glass with last frame (u_previous) and a vec3 value compiles: " .. tostring(why3))
nc.glass_value("tint", 0.2, 1.0, 0.4)
test.draw(); test.draw()
test.check(not pcall(nc.glass_value, ("n"):rep(60), 1), "a too-long value name is an error, not silently lost")
test.check(not pcall(nc.glass_value, "x"), "glass_value needs one to four numbers")
test.check(nc.glass("") == true, "the plain glass comes back")
