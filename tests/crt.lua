-- crt: the old Needle's CRT (two passes on the glass), its presets, its settings
local E = needle.extensions
test.check(E.by_name.crt and E.by_name.crt.status == "on", "crt comes with Needle")
needle.set("crt.preset", "green")
test.check(needle.setting("crt.phosphor") == "#33ff66" and needle.setting("crt.raster") ~= nil, "a preset (from presets/green.conf) sets the others at once")
needle.set("crt.preset", "vintage")
test.check(needle.setting("crt.curvature") > 0.2, "another preset changes them again")
needle.set("crt.preset", nil)
needle.set("crt.on", true)
test.draw()
local svc = needle.services.of("crt")
if nc.gpu() then
  test.check(svc.glass, "on a GPU: its two layers are on the glass")
else
  test.check(not svc.glass, "with no GPU: no glass, and it says so")
end
needle.set("crt.on", false)
test.check(not needle.services.of("crt").glass, "off: its layers are gone")
for _, k in ipairs { "phosphor", "curvature", "bloom", "raster", "frame_colour" } do needle.set("crt." .. k, nil) end
