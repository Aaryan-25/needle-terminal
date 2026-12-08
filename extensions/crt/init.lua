-- crt: an old CRT screen, as one layer of the glass (needle.glass). Like cool-retro-term, every part is a setting
-- (Ctrl+, to change them; they apply at once):
--   curvature   how much the glass bulges          scanlines   the dark lines between rows
--   glow        light bleeding around letters       burn_in     letters fading slowly after they move
--   flicker     the brightness trembling            static      noise over the screen
--   fringes     red and blue edges (pixels)         brightness  overall
--   vignette    darker corners                      phosphor    white, green, amber, or a colour "#rrggbb"
-- Ctrl+Alt+C turns it on and off. With no GPU (nc.gpu() false) there's no glass: it says so and does nothing.
-- Clicks are bent the same way as the picture, so you click what you see.

local ext = ...

local SHADER = [[
uniform float crt_curve; uniform float crt_scan; uniform float crt_glow; uniform float crt_burn;
uniform float crt_flicker; uniform float crt_static; uniform float crt_fringe; uniform float crt_bright;
uniform float crt_vignette; uniform vec3 crt_tint;

float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
vec2 bend(vec2 uv) { vec2 p = uv * 2.0 - 1.0; p *= 1.0 + crt_curve * dot(p, p); return p * 0.5 + 0.5; }

void main() {
  vec2 uv = bend(v_uv);
  if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { color = vec4(0.0, 0.0, 0.0, 1.0); return; }
  vec2 px = 1.0 / u_size;
  float r = texture(u_screen, uv + vec2(crt_fringe * px.x, 0.0)).r;
  float g = texture(u_screen, uv).g;
  float b = texture(u_screen, uv - vec2(crt_fringe * px.x, 0.0)).b;
  vec3 c = vec3(r, g, b);
  vec3 blur = (texture(u_screen, uv + vec2(px.x * 2.0, 0.0)).rgb + texture(u_screen, uv - vec2(px.x * 2.0, 0.0)).rgb
             + texture(u_screen, uv + vec2(0.0, px.y * 2.0)).rgb + texture(u_screen, uv - vec2(0.0, px.y * 2.0)).rgb) * 0.25;
  c += blur * crt_glow;
  float light = dot(c, vec3(0.299, 0.587, 0.114));
  c = mix(c, light * crt_tint, crt_tint == vec3(1.0) ? 0.0 : 1.0);
  c *= 1.0 - crt_scan * (0.5 + 0.5 * sin(uv.y * u_size.y * 3.14159));
  c += (hash(uv * u_size + u_time) - 0.5) * crt_static;
  c *= 1.0 - crt_flicker * hash(vec2(u_time, 1.0));
  vec2 q = uv * 2.0 - 1.0;
  c *= 1.0 - crt_vignette * dot(q, q) * 0.5;
  c *= crt_bright;
  vec3 old = texture(u_previous, v_uv).rgb;
  color = vec4(max(c, old * crt_burn), 1.0);
}
]]

local TINTS = { white = { 1, 1, 1 }, green = { 0.35, 1.0, 0.45 }, amber = { 1.0, 0.72, 0.25 } }
local function tint()
  local p = tostring(ext.get("phosphor"))
  if TINTS[p] then return TINTS[p] end
  local r, g, b = p:match("^#(%x%x)(%x%x)(%x%x)$")
  if r then return { tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255 } end
  return TINTS.white
end
local function num(name) return tonumber(ext.get(name)) or 0 end

local function values()
  nc.glass_value("crt_curve", num("curvature")); nc.glass_value("crt_scan", num("scanlines"))
  nc.glass_value("crt_glow", num("glow")); nc.glass_value("crt_burn", math.min(0.97, num("burn_in")))
  nc.glass_value("crt_flicker", num("flicker")); nc.glass_value("crt_static", num("static"))
  nc.glass_value("crt_fringe", num("fringes")); nc.glass_value("crt_bright", num("brightness"))
  nc.glass_value("crt_vignette", num("vignette"))
  local t = tint(); nc.glass_value("crt_tint", t[1], t[2], t[3])
end

-- the presets of the old Needle's CRT (default/mods/crt/presets), as values of these settings
local PRESETS = {
  amber = { phosphor = "#ffb000", curvature = 0.06, scanlines = 0.5, glow = 0.5, burn_in = 0.4, flicker = 0.04, static = 0.05, fringes = 0.6, brightness = 1.15, vignette = 0.4 },
  clean = { phosphor = "#f2efe6", curvature = 0.0, scanlines = 0.0, glow = 0.0, burn_in = 0.0, flicker = 0.0, static = 0.0, fringes = 0.0, brightness = 1.1, vignette = 0.0 },
  dos = { phosphor = "#d8d8e8", curvature = 0.045, scanlines = 0.35, glow = 0.3, burn_in = 0.15, flicker = 0.02, static = 0.025, fringes = 0.4, brightness = 1.1, vignette = 0.35 },
  futuristic = { phosphor = "#4fd8ff", curvature = 0.0, scanlines = 0.2, glow = 0.8, burn_in = 0.3, flicker = 0.0, static = 0.0, fringes = 0.8, brightness = 1.15, vignette = 0.0 },
  green = { phosphor = "#33ff66", curvature = 0.054, scanlines = 0.5, glow = 0.55, burn_in = 0.45, flicker = 0.032, static = 0.04, fringes = 0.4, brightness = 1.1, vignette = 0.4 },
  mainframe = { phosphor = "#46ff8c", curvature = 0.015, scanlines = 0.45, glow = 0.4, burn_in = 0.2, flicker = 0.012, static = 0.015, fringes = 0.2, brightness = 1.15, vignette = 0.25 },
  shadow = { phosphor = "#f2efe6", curvature = 0.036, scanlines = 0.4, glow = 0.35, burn_in = 0.25, flicker = 0.024, static = 0.03, fringes = 0.4, brightness = 1.1, vignette = 0.35 },
  vintage = { phosphor = "#ffcf7a", curvature = 0.105, scanlines = 0.65, glow = 0.7, burn_in = 0.6, flicker = 0.1, static = 0.125, fringes = 1.6, brightness = 1.1, vignette = 0.6 },
}
local setting_preset = false
local function use_preset(name)
  local p = PRESETS[name]
  if not p then return end
  setting_preset = true
  for k, v in pairs(p) do ext.set(k, v) end
  setting_preset = false
end

local function apply()
  if not ext.get("on") then needle.glass(nil); needle.animate(false) return true end
  if not nc.gpu() then needle.say("No GPU here, so no CRT glass (Needle is drawing plain)"); return false end
  values()
  local ok, why = needle.glass(SHADER, 50)
  if not ok then needle.say("CRT: " .. tostring(why), 8) return false end
  -- it moves by itself (flicker, static, burn-in fading): only the glass needs new frames, not the page
  local moving = num("flicker") > 0 or num("static") > 0 or num("burn_in") > 0
  needle.animate(moving and "glass" or false)
  return true
end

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

-- clicks are bent the way the picture is, so the mouse lands on what you see
needle.replace("mouse", function(original, kind, x, y, ...)
  local k = num("curvature")
  if ext.get("on") and nc.gpu() and k ~= 0 then
    local w, h = nc.size()
    local px, py = x / w * 2 - 1, y / h * 2 - 1
    local f = 1 + k * (px * px + py * py)
    x, y = math.floor(((px * f) * 0.5 + 0.5) * w), math.floor(((py * f) * 0.5 + 0.5) * h)
  end
  return original(kind, x, y, ...)
end)

apply()
