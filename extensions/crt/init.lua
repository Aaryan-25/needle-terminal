-- crt: the old Needle's CRT screen, ported. The same two passes as its renwindow.c, now as two layers of the glass:
--   1. burn     the new frame, plus what's left of the last one fading (burn-in)
--   2. screen   curved glass, jitter, horizontal sync, colour bleed, bloom, phosphor colour, brightness and contrast,
--               scanlines or a pixel grid, static, flicker, ambient light, and the frame around the glass
-- Every part is a setting (Ctrl+, → crt; they apply at once). The presets are the old Needle's own files, in
-- presets/ (shadow, amber, green, dos, mainframe, futuristic, vintage, clean): add your own the same way.
-- Ctrl+Alt+C turns it on and off. With no GPU (nc.gpu() false) there's no glass: it says so and does nothing.
-- Clicks are bent the same way as the picture, so you click what you see.

local ext = ...

-- pass 1: phosphor (burn-in): what's there now, or what was there fading, whichever is brighter
local BURN = [[
uniform float crt_burn;
void main() {
  vec3 now = texture(u_screen, v_uv).rgb;
  vec3 old = texture(u_previous, v_uv).rgb * crt_burn;
  color = vec4(max(now, old), 1.0);
}
]]

-- pass 2: the glass (the old FS_SCREEN; v_uv is the same top-left-first place the old uv0 was)
local SCREEN = [[
uniform float crt_curvature; uniform float crt_bloom; uniform float crt_static; uniform float crt_chroma;
uniform float crt_jitter; uniform float crt_sync; uniform float crt_flicker; uniform float crt_scan;
uniform float crt_raster; uniform float crt_ambient; uniform float crt_frame; uniform float crt_brightness;
uniform float crt_contrast; uniform float crt_saturation;
uniform vec3 crt_phosphor; uniform vec3 crt_ground; uniform vec3 crt_framec;
float rnd(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
vec2 bend(vec2 uv) {
  vec2 c = uv - 0.5; float d = dot(c, c) * crt_curvature;
  c = c * (1.0 + (1.0 + d) * d);
  float e = 0.25 * crt_curvature;
  c /= 1.0 + e + e * e;
  float m = (crt_curvature > 0.0 || crt_frame > 0.0) ? 0.03 : 0.0;
  return 0.5 + c * (1.0 + m);
}
vec3 look(vec2 uv) { return texture(u_screen, uv).rgb; }
vec3 glow(vec2 uv) {
  vec3 s = vec3(0.0); vec2 px = 1.0 / u_size;
  for (int i = 0; i < 12; i++) {
    float a = float(i) * 0.5236; vec2 d = vec2(cos(a), sin(a));
    s += look(uv + d * px * 3.0) + look(uv + d * px * 7.0);
  }
  return s / 24.0;
}
void main() {
  vec2 uv0 = v_uv;
  vec2 uv = bend(uv0);
  float t = u_time;
  float tf = floor(t * 30.0);
  uv += (vec2(rnd(vec2(tf, 1.0)), rnd(vec2(tf, 2.0))) - 0.5) * crt_jitter * 0.0025;
  float band = exp(-pow((uv.y - fract(t * 0.21)) * 9.0, 2.0));
  uv.x += crt_sync * 0.018 * band * sin(uv.y * 140.0 + t * 25.0);
  bool outside = uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0;
  if (outside) {
    vec2 m = clamp(uv, 0.0, 1.0); vec2 r = m + (m - uv) * 0.6;
    float lit = dot(glow(clamp(r, 0.0, 1.0)), vec3(0.33));
    float edge = 1.0 - clamp(length(uv - m) * 25.0, 0.0, 1.0);
    color = vec4(crt_framec * (0.35 + 0.65 * crt_frame) + crt_phosphor * lit * crt_frame * 0.35 * edge, 1.0);
    return;
  }
  float dx = crt_chroma * 0.0025;
  vec3 c = vec3(look(uv + vec2(dx, 0.0)).r, look(uv).g, look(uv - vec2(dx, 0.0)).b);
  c += glow(uv) * crt_bloom * 1.4;
  float lum = dot(c, vec3(0.299, 0.587, 0.114));
  vec3 tinted = crt_ground + crt_phosphor * lum;
  c = mix(tinted, c, crt_saturation);
  c *= 0.4 + crt_brightness * 1.2;
  c = (c - 0.5) * (0.5 + crt_contrast) + 0.5;
  vec2 fc = uv0 * u_size;
  if (crt_raster > 0.5) {
    float line = 0.5 + 0.5 * cos(6.2831853 * fc.y / 3.0);
    c *= mix(1.0, 0.45 + 0.55 * line, crt_scan);
    if (crt_raster > 1.5) {
      int k = int(mod(fc.x, 3.0));
      vec3 mask = k == 0 ? vec3(1.0, 0.6, 0.6) : k == 1 ? vec3(0.6, 1.0, 0.6) : vec3(0.6, 0.6, 1.0);
      c *= mix(vec3(1.0), mask, crt_scan);
    }
  }
  c += (rnd(uv0 * u_size + vec2(t * 61.0, t * 17.0)) - 0.5) * crt_static * 0.35 * (0.4 + crt_phosphor);
  c *= 1.0 - crt_flicker * 0.25 * rnd(vec2(tf, 7.0));
  vec2 cc = uv - 0.5;
  c += crt_phosphor * crt_ambient * 0.12 * (1.0 - smoothstep(0.0, 0.5, length(cc)));
  float edge = smoothstep(0.0, 0.003, 0.5 - abs(uv.x - 0.5)) * smoothstep(0.0, 0.003, 0.5 - abs(uv.y - 0.5));
  c *= edge * (1.0 - 0.5 * crt_curvature * dot(cc, cc) * 4.0);
  color = vec4(clamp(c, 0.0, 1.0), 1.0);
}
]]

-- NUMBERS: the settings sent to the shaders as numbers, each as "crt_<name>" (scanlines is sent as crt_scan).
-- RASTER: the raster setting's words as the numbers the shader compares with (0, 1, 2).
-- rgb(): "#rrggbb" -> three numbers 0..1 (what shaders use). num(): a setting as a number (0 if not one).
local NUMBERS = { "saturation", "brightness", "contrast", "curvature", "bloom", "burn_in", "static", "chroma",
                  "jitter", "sync", "flicker", "scanlines", "ambient", "frame" }
local RASTER = { none = 0, scanlines = 1, pixels = 2 }

local function rgb(hex)
  local r, g, b = tostring(hex or ""):match("^#?(%x%x)(%x%x)(%x%x)")
  if not r then return 0, 0, 0 end
  return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end
local function num(name) return tonumber(ext.get(name)) or 0 end

-- values(): sends every setting to the glass. burn_in is capped at 0.97 so old pictures always fade away.
local function values()
  for _, k in ipairs(NUMBERS) do nc.glass_value("crt_" .. (k == "scanlines" and "scan" or k), num(k)) end
  nc.glass_value("crt_burn", math.min(0.97, num("burn_in")))
  nc.glass_value("crt_raster", RASTER[tostring(ext.get("raster"))] or 1)
  nc.glass_value("crt_phosphor", rgb(ext.get("phosphor")))
  nc.glass_value("crt_ground", rgb(ext.get("background")))
  nc.glass_value("crt_framec", rgb(ext.get("frame_colour")))
end

-- ------------------------------------------------------------------ presets: the old Needle's .conf files
-- lines of "name value" (# starts a note); every name that's one of this extension's settings is used
-- HOW PRESETS WORK: a preset file has "name value" lines; only names that are real crt. settings are taken.
-- use_preset() sets each of them; setting_preset is true meanwhile so apply() doesn't run once per setting.
local function read_preset(name)
  local f = io.open(ext.file("presets/" .. name .. ".conf"), "r")
  if not f then return nil end
  local out = {}
  for line in f:lines() do
    local k, v = line:match("^%s*([%w_]+)%s+(%S+)")
    if k and k ~= "preset" and k ~= "enabled" and needle.settings.list["crt." .. k] then out[k] = v end
  end
  f:close()
  return out
end
local setting_preset = false
local function use_preset(name)
  local p = read_preset(tostring(name))
  if not p then return end
  setting_preset = true
  for k, v in pairs(p) do
    local ok, why = ext.set(k, v)
    if not ok then ext.log("preset " .. tostring(name) .. ": " .. tostring(why)) end
  end
  setting_preset = false
end

-- HOW apply() WORKS: off -> remove both glass layers and stop animating. No GPU -> say so. Otherwise send the values,
-- add the "burn" layer (order 50) and the "screen" layer (order 51, so it comes after burn); if either shader fails,
-- remove both and say why. If anything moves by itself, ask for glass-only frames (cheap); else none.
local function apply()
  if not ext.get("on") then needle.glass(nil); needle.animate(false) return true end
  if not nc.gpu() then needle.say("No GPU here, so no CRT glass (Needle is drawing plain)"); return false end
  values()
  local ok, why = needle.glass(BURN, 50, "burn")
  if ok then ok, why = needle.glass(SCREEN, 51, "screen") end
  if not ok then needle.glass(nil); needle.say("CRT: " .. tostring(why), 8) return false end
  -- it moves by itself (flicker, static, jitter, sync, burn-in fading): only the glass needs new frames
  local moving = num("flicker") > 0 or num("static") > 0 or num("burn_in") > 0 or num("jitter") > 0 or num("sync") > 0
  needle.animate(moving and "glass" or false)
  return true
end

-- Choosing a preset copies its values into the settings; any crt. setting change re-applies (not during a preset).
needle.on("setting.changed", function(name, value)
  if name == "crt.preset" then use_preset(value) end
  if name:match("^crt%.") and not setting_preset then apply() end
end)
needle.command("crt:toggle", "Turns the CRT screen on or off.", function()
  ext.set("on", not ext.get("on"))                     -- (apply runs, and says what went wrong, if anything)
  if nc.gpu() then needle.say("CRT " .. (ext.get("on") and "on" or "off")) end
end)
needle.key("ctrl+alt+c", "crt:toggle")
if needle.dashboard then needle.dashboard.add { title = "CRT screen on/off", key = "Ctrl+Alt+C", run = function() needle.run("crt:toggle") end } end

-- clicks are bent the way the picture is (the same bend as the glass), so the mouse lands on what you see
-- HOW CLICKS ARE BENT: the picture is curved by the shader's bend(); this does the same sum on the mouse position
-- (same curvature, same 3% margin), so a click lands where the thing appears. Without curvature or frame, unchanged.
needle.replace("mouse", function(original, kind, x, y, ...)
  local k = num("curvature")
  if ext.get("on") and nc.gpu() and (k ~= 0 or num("frame") > 0) then
    local w, h = nc.size()
    local cx, cy = x / w - 0.5, y / h - 0.5
    local d = (cx * cx + cy * cy) * k
    local f = 1 + (1 + d) * d
    local e = 0.25 * k
    local m = 0.03
    f = f / (1 + e + e * e) * (1 + m)
    x, y = math.floor((0.5 + cx * f) * w), math.floor((0.5 + cy * f) * h)
  end
  return original(kind, x, y, ...)
end)

apply()
