-- crt: a glass layer with its settings (fully only with a GPU: NEEDLE_TEST_GPU=1 under a screen)
local E = needle.extensions
test.check(E.by_name.crt.status == "on" and needle.setting("crt.on") == false, "crt comes with Needle, the screen effect off at first")
test.key("ctrl+alt+c")
test.check(needle.setting("crt.on") == true, "Ctrl+Alt+C turns it on")
if not nc.gpu() then
  test.check(needle.line.message and needle.line.message:find("No GPU"), "with no GPU it says so")
  test.key("ctrl+alt+c")
  return
end
local layers = nc.glass_layers()
test.check(#layers == 1 and layers[1].name == "crt", "its glass layer is on")
test.draw(); test.draw()
needle.set("crt.phosphor", "amber"); needle.set("crt.curvature", 0.2)
test.check(E.by_name.crt.runtime_errors == 0, "changing its settings applies them")
test.key("ctrl+alt+c")
test.check(#nc.glass_layers() == 0, "Ctrl+Alt+C again: off, the layer is gone")
-- presets
needle.set("crt.preset", "green")
test.check(needle.setting("crt.phosphor") == "#33ff66" and needle.setting("crt.scanlines") == 0.5, "a preset sets the other settings at once")
needle.set("crt.preset", nil)
