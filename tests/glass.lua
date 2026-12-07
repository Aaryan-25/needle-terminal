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
test.check(nc.glass("") == true, "the plain glass comes back")
