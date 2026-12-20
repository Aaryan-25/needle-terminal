/* door.c: the door between C and Lua. Every C function Lua can call is here, in one table called `nc`
 * (needle core). Lua's own `io`, `os`, `string`, `table` … work too; `nc` adds only what Lua lacks: drawing,
 * fonts, pictures, the glass, the clipboard, folders, and running programs.
 * The whole list, with examples, is in docs/EXTENSIONS.md ("The C door").
 */
// HOW THIS FILE FITS: main.c calls door_open() once, before lua/start.lua runs. Each l_xxx function below is
// what Lua runs when it calls nc.xxx. Each one: read its arguments from Lua's stack (checking them),
// call the matching C part (canvas.c, letters.c, glass.c, programs.c, watch.c), push the answers back.
// The number a l_ function returns = how many answers it pushed for Lua.
#include "needle.h"
#include <dirent.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_HDR
#include "stb_image.h"

// The shared switches main.c's loop reads. WANT_DRAW starts true so the very first picture is drawn.
SDL_Window *WIN;
bool WANT_FRAMES, WANT_GLASS_FRAMES, WANT_DRAW = true, WANT_QUIT;
int EXIT_CODE;
const char *DATA_DIR = "./";

// arg_color(): the colour at argument i ("#rrggbb"), white if missing.
static uint32_t arg_color(lua_State *L, int i) { return color_parse(luaL_optstring(L, i, "#ffffff")); }
/* a position or size: a whole number, kept within ±10 million so sums of them never overflow */
static int I(lua_State *L, int i) {
    double v = luaL_checknumber(L, i);
    return v > 1e7 ? 10000000 : v < -1e7 ? -10000000 : v == v ? (int) v : 0;   /* (v == v: not NaN) */
}
// OPT_I(): like I(), but if the argument is left out, use `def` instead.
static int OPT_I(lua_State *L, int i, int def) { return lua_isnoneornil(L, i) ? def : I(L, i); }

/* ------------------------------------------------------------------ drawing */
/* nc.rect(x, y, w, h, "#rrggbb[aa]") */
static int l_rect(lua_State *L) {
    canvas_rect(I(L, 1), I(L, 2), I(L, 3), I(L, 4), arg_color(L, 5));
    return 0;
}
/* nc.clip(x, y, w, h) — or nc.clip() for no clip */
static int l_clip(lua_State *L) {
    if (lua_isnoneornil(L, 1)) canvas_clip(0, 0, -1, -1);
    else {                                                    /* a negative size is an empty clip, never "no clip" */
        int w = I(L, 3), h = I(L, 4);
        canvas_clip(I(L, 1), I(L, 2), w < 0 ? 0 : w, h < 0 ? 0 : h);
    }
    return 0;
}
/* nc.size() → width, height of the canvas, in pixels */
static int l_size(lua_State *L) { lua_pushinteger(L, CV.w); lua_pushinteger(L, CV.h); return 2; }
/* nc.pixels([x, y, w, h]) → w, h, bytes: what's drawn so far (R G B A per pixel, row by row). For extensions that
 * send the screen somewhere else (a tiny OLED, a recording, a phone) or look at what was drawn. */
// HOW l_pixels() WORKS: the asked rectangle (default: the whole canvas) is first cut to fit the canvas
// (a part sticking out left/top shrinks it). Nothing left -> 0, 0, "". Otherwise copy each row's bytes into one
// long string, then reorder the stack so Lua gets w, h, bytes in that order.
static int l_pixels(lua_State *L) {
    int x = OPT_I(L, 1, 0), y = OPT_I(L, 2, 0), w = OPT_I(L, 3, CV.w), h = OPT_I(L, 4, CV.h);
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > CV.w) w = CV.w - x;
    if (y + h > CV.h) h = CV.h - y;
    if (w <= 0 || h <= 0) { lua_pushinteger(L, 0); lua_pushinteger(L, 0); lua_pushstring(L, ""); return 3; }
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    for (int j = 0; j < h; j++) luaL_addlstring(&b, (const char *) &CV.px[(y + j) * CV.w + x], (size_t) w * 4);
    luaL_pushresult(&b);                                         /* (the buffer uses the stack: finish it first) */
    lua_pushinteger(L, w); lua_pushinteger(L, h);
    lua_rotate(L, -3, 2);                                        /* → w, h, bytes */
    return 3;
}
/* nc.from_base64(text) → bytes: how a program sends pixels or files through the bridge (lines are text) */
// HOW l_from_base64() WORKS: build (once) a table from each base64 letter to its 6-bit value; -1 = not base64.
// Then for each letter: stop at "=", skip anything not base64, push its 6 bits into `acc`; every time 8 bits
// are ready, take them out as one byte. Both the normal (+ /) and URL-safe (- _) alphabets are understood.
static int l_from_base64(lua_State *L) {
    size_t len; const unsigned char *s = (const unsigned char *) luaL_checklstring(L, 1, &len);
    static signed char val[256];
    static bool ready;
    if (!ready) {
        memset(val, -1, sizeof val);
        const char *abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (int i = 0; i < 64; i++) val[(unsigned char) abc[i]] = (signed char) i;
        val['-'] = 62; val['_'] = 63;                                  /* the URL-safe kind too */
        ready = true;
    }
    luaL_Buffer b; luaL_buffinit(L, &b);
    unsigned acc = 0; int bits = 0;
    for (size_t i = 0; i < len; i++) {
        if (s[i] == '=') break;
        if (val[s[i]] < 0) continue;                                   /* line breaks, spaces: skipped */
        acc = acc << 6 | (unsigned) val[s[i]]; bits += 6;
        if (bits >= 8) { bits -= 8; luaL_addchar(&b, (char) (acc >> bits & 255)); }
    }
    luaL_pushresult(&b);
    return 1;
}

/* ------------------------------------------------------------------ fonts: nc.font(path, size) → font */
// check_font(): argument 1 must be a font made by nc.font (otherwise Lua gets an error).
// l_font(): loads a font; on failure gives nil + why. A font is stored as a Lua "userdata" holding the C pointer,
// with one spare slot (used by fallback to keep the other font alive).
static Font **check_font(lua_State *L) { return luaL_checkudata(L, 1, "needle.font"); }
static int l_font(lua_State *L) {
    Font *f = font_load(luaL_checkstring(L, 1), (float) luaL_checknumber(L, 2));
    if (!f) { lua_pushnil(L); lua_pushfstring(L, "not a font I can read, or a size that isn't 1 to 1000: %s", lua_tostring(L, 1)); return 2; }
    *(Font **) lua_newuserdatauv(L, sizeof(Font *), 1) = f;
    luaL_setmetatable(L, "needle.font");
    return 1;
}
/* font:text(words, x, y, colour) → x after the words */
static int l_font_text(lua_State *L) {
    lua_pushinteger(L, font_text(*check_font(L), luaL_checkstring(L, 2), I(L, 3), I(L, 4), arg_color(L, 5)));
    return 1;
}
static int l_font_width(lua_State *L) { lua_pushinteger(L, font_width(*check_font(L), luaL_checkstring(L, 2))); return 1; }
static int l_font_height(lua_State *L) { lua_pushinteger(L, font_height(*check_font(L))); return 1; }
static int l_font_ascent(lua_State *L) { lua_pushinteger(L, font_ascent(*check_font(L))); return 1; }
/* font:fallback(other_font): letters this font doesn't have are drawn with the other (Hindi, emoji …) */
// Refuses a fallback that would lead back to this same font (following the chain), because drawing would then
// go round forever. Then sets it, and stores the other font in this font's spare slot so Lua's garbage
// collector can't free the other font while this one still uses it.
static int l_font_fallback(lua_State *L) {
    Font *self = *check_font(L);
    Font *other = lua_isnoneornil(L, 2) ? NULL : *(Font **) luaL_checkudata(L, 2, "needle.font");
    for (Font *f = other; f; f = font_fallback_of(f))          /* a circle (a → b → a) would ask forever */
        if (f == self) return luaL_error(L, "font:fallback: that would make a circle of fonts");
    font_fallback(self, other);
    lua_pushvalue(L, 2); lua_setiuservalue(L, 1, 1);           /* keep the other font alive as long as this one */
    return 0;
}
/* font:shape(words [, {direction = "ltr"/"rtl", script = "deva", language = "hi"}]) →
 *   { {glyph =, at = byte (1-based), x =, y =, advance =}, … }, width   (nil + why when built without HarfBuzz)
 * Joins and places letters the way their script needs. Draw the result with font:glyphs(list, x, y, colour). */
// HOW l_font_shape() WORKS: read the optional direction/script/language -> no HarfBuzz: nil + why ->
// shape -> make one small table per glyph (glyph number, byte position made 1-based for Lua, x, y rounded,
// advance) -> add up the advances for the total width -> free the C list -> return the list and the width.
static int l_font_shape(lua_State *L) {
    Font *f = *check_font(L);
    const char *text = luaL_checkstring(L, 2);
    const char *dir = NULL, *script = NULL, *lang = NULL;
    if (lua_istable(L, 3)) {
        lua_getfield(L, 3, "direction"); dir = lua_tostring(L, -1);
        lua_getfield(L, 3, "script"); script = lua_tostring(L, -1);
        lua_getfield(L, 3, "language"); lang = lua_tostring(L, -1);   /* (left on the stack: alive until we return) */
    }
    if (!font_can_shape()) { lua_pushnil(L); lua_pushstring(L, "Needle was built without HarfBuzz (install it and run make again)"); return 2; }
    Shaped *s;
    int n = font_shape(f, text, dir, script, lang, &s);
    lua_createtable(L, n, 0);
    float width = 0;
    for (int i = 0; i < n; i++) {
        lua_createtable(L, 0, 5);
        lua_pushinteger(L, s[i].index); lua_setfield(L, -2, "glyph");
        lua_pushinteger(L, s[i].cluster + 1); lua_setfield(L, -2, "at");
        lua_pushinteger(L, (lua_Integer) (s[i].x + 0.5f)); lua_setfield(L, -2, "x");
        lua_pushinteger(L, (lua_Integer) (s[i].y + 0.5f)); lua_setfield(L, -2, "y");
        lua_pushnumber(L, s[i].advance); lua_setfield(L, -2, "advance");
        lua_rawseti(L, -2, i + 1);
        width += s[i].advance;
    }
    free(s);
    lua_pushinteger(L, (lua_Integer) (width + 0.5f));
    return 2;
}
/* font:glyphs(shaped_list, x, y, colour): draws what font:shape gave */
// Copies the glyph number, x and y out of each table in the list into three C arrays (a missing entry stays 0),
// draws them, then frees the arrays.
static int l_font_glyphs(lua_State *L) {
    Font *f = *check_font(L);
    luaL_checktype(L, 2, LUA_TTABLE);
    int n = (int) luaL_len(L, 2);
    unsigned *index = calloc(n ? n : 1, sizeof *index);
    int *gx = calloc(n ? n : 1, sizeof *gx), *gy = calloc(n ? n : 1, sizeof *gy);
    for (int i = 0; i < n; i++) {
        lua_rawgeti(L, 2, i + 1);
        if (lua_istable(L, -1)) {
            lua_getfield(L, -1, "glyph"); index[i] = (unsigned) lua_tointeger(L, -1); lua_pop(L, 1);
            lua_getfield(L, -1, "x"); gx[i] = (int) lua_tointeger(L, -1); lua_pop(L, 1);
            lua_getfield(L, -1, "y"); gy[i] = (int) lua_tointeger(L, -1); lua_pop(L, 1);
        }
        lua_pop(L, 1);
    }
    font_glyphs(f, index, gx, gy, n, I(L, 3), I(L, 4), arg_color(L, 5));
    free(index); free(gx); free(gy);
    return 0;
}
// Runs when Lua throws the font away: free the C font, and clear the pointer so it can't be used again.
static int l_font_gc(lua_State *L) { Font **f = check_font(L); font_free(*f); *f = NULL; return 0; }

/* ------------------------------------------------------------------ pictures: nc.picture(path) → picture */
// A picture lives inside its Lua userdata: size plus pixels (in the canvas's byte order, R G B A).
// l_picture(): loads PNG/JPG/... with stb_image, always as 4 bytes per pixel; failure -> nil + stb's reason.
typedef struct { int w, h; uint32_t *px; } Picture;
static Picture *check_picture(lua_State *L) { return luaL_checkudata(L, 1, "needle.picture"); }
static int l_picture(lua_State *L) {
    int w, h, n;
    unsigned char *px = stbi_load(luaL_checkstring(L, 1), &w, &h, &n, 4);
    if (!px) { lua_pushnil(L); lua_pushstring(L, stbi_failure_reason()); return 2; }
    Picture *p = lua_newuserdatauv(L, sizeof *p, 0);
    p->w = w; p->h = h; p->px = (uint32_t *) px;
    luaL_setmetatable(L, "needle.picture");
    return 1;
}
/* nc.picture_from_pixels(w, h, bytes) → picture: bytes are R G B A for each pixel, row by row (as nc.pixels gives) */
// Checks the size is 1..16384 each way and the bytes are exactly w*h*4, then copies them into a new picture.
static int l_picture_from_pixels(lua_State *L) {
    lua_Integer w = luaL_checkinteger(L, 1), h = luaL_checkinteger(L, 2);
    size_t len; const char *bytes = luaL_checklstring(L, 3, &len);
    if (w < 1 || h < 1 || w > 16384 || h > 16384 || len != (size_t) (w * h * 4))
        return luaL_error(L, "nc.picture_from_pixels: need 1..16384 × 1..16384 and exactly w × h × 4 bytes");
    Picture *p = lua_newuserdatauv(L, sizeof *p, 0);
    p->w = (int) w; p->h = (int) h; p->px = malloc(len);
    memcpy(p->px, bytes, len);
    luaL_setmetatable(L, "needle.picture");
    return 1;
}
static int l_picture_size(lua_State *L) { Picture *p = check_picture(L); lua_pushinteger(L, p->w); lua_pushinteger(L, p->h); return 2; }
/* picture:draw(x, y [, w, h]) */
// Draws it at (x, y), at its own size unless w and h are given. A freed picture (px NULL) draws nothing.
static int l_picture_draw(lua_State *L) {
    Picture *p = check_picture(L);
    if (!p->px) return 0;
    canvas_picture(p->px, p->w, p->h, I(L, 2), I(L, 3), OPT_I(L, 4, p->w), OPT_I(L, 5, p->h));
    return 0;
}
// Frees the pixels when Lua throws the picture away (stbi_image_free is plain free(), so it suits both kinds).
static int l_picture_gc(lua_State *L) { Picture *p = check_picture(L); stbi_image_free(p->px); p->px = NULL; return 0; }

/* ------------------------------------------------------------------ the window */
// nc.redraw(): asks main.c's loop to draw once more.
static int l_redraw(lua_State *L) { WANT_DRAW = true; return 0; }
/* nc.show_now(): put what's drawn on the screen this moment, through the glass (tests use it to see the glass) */
static int l_show_now(lua_State *L) { glass_show(); return 0; }
/* nc.frames(true): draw every frame (animations); nc.frames("glass"): only the glass moves, so each frame shows the
 * last picture through it again, without drawing the page (cheap); nc.frames(false): only when something changed */
// nc.frames("glass") -> only the glass animates; anything else -> true/false switches full redraws on/off.
static int l_frames(lua_State *L) {
    if (lua_type(L, 1) == LUA_TSTRING && !strcmp(lua_tostring(L, 1), "glass")) { WANT_FRAMES = false; WANT_GLASS_FRAMES = true; }
    else { WANT_FRAMES = lua_toboolean(L, 1); WANT_GLASS_FRAMES = false; }
    return 0;
}
/* nc.quit([exit_code]) */
static int l_quit(lua_State *L) { WANT_QUIT = true; EXIT_CODE = (int) luaL_optinteger(L, 1, 0); return 0; }
static int l_title(lua_State *L) { if (WIN) SDL_SetWindowTitle(WIN, luaL_checkstring(L, 1)); return 0; }
/* nc.window_size() → w, h (in window points);  nc.window_size(w, h) asks for that size */
// With two numbers: ask for that window size (at least 1x1) and redraw. With none: answer the current size.
// No window (headless): returns nothing.
static int l_window_size(lua_State *L) {
    if (!WIN) return 0;
    if (lua_gettop(L) >= 2) { SDL_SetWindowSize(WIN, I(L, 1) < 1 ? 1 : I(L, 1), I(L, 2) < 1 ? 1 : I(L, 2)); WANT_DRAW = true; return 0; }
    int w, h; SDL_GetWindowSize(WIN, &w, &h);
    lua_pushinteger(L, w); lua_pushinteger(L, h);
    return 2;
}
static int l_fullscreen(lua_State *L) { if (WIN) SDL_SetWindowFullscreen(WIN, lua_toboolean(L, 1)); return 0; }
/* nc.pointer("text" | "arrow" | "hand" | "wait" | "move" | "resize-ew" | "resize-ns") */
// Picks the mouse pointer shape by name (unknown name: an error). Each SDL cursor is made once, then reused.
static int l_pointer(lua_State *L) {
    static const char *names[] = { "arrow", "text", "wait", "hand", "move", "resize-ew", "resize-ns", NULL };
    static const SDL_SystemCursor ids[] = { SDL_SYSTEM_CURSOR_DEFAULT, SDL_SYSTEM_CURSOR_TEXT, SDL_SYSTEM_CURSOR_WAIT,
        SDL_SYSTEM_CURSOR_POINTER, SDL_SYSTEM_CURSOR_MOVE, SDL_SYSTEM_CURSOR_EW_RESIZE, SDL_SYSTEM_CURSOR_NS_RESIZE };
    static SDL_Cursor *made[7];
    int i = luaL_checkoption(L, 1, "arrow", names);
    if (!made[i]) made[i] = SDL_CreateSystemCursor(ids[i]);
    if (made[i]) SDL_SetCursor(made[i]);
    return 0;
}
/* nc.held() → {ctrl=, shift=, alt=, super=}: which of those keys are down right now */
static int l_held(lua_State *L) {
    SDL_Keymod m = SDL_GetModState();
    lua_createtable(L, 0, 4);
    lua_pushboolean(L, m & SDL_KMOD_CTRL); lua_setfield(L, -2, "ctrl");
    lua_pushboolean(L, m & SDL_KMOD_SHIFT); lua_setfield(L, -2, "shift");
    lua_pushboolean(L, m & SDL_KMOD_ALT); lua_setfield(L, -2, "alt");
    lua_pushboolean(L, m & SDL_KMOD_GUI); lua_setfield(L, -2, "super");
    return 1;
}
static int l_time(lua_State *L) { lua_pushnumber(L, now_seconds()); return 1; }
/* nc.sleep(seconds): wait (only tests should need this: it freezes Needle meanwhile) */
static int l_sleep(lua_State *L) {
    double t = luaL_checknumber(L, 1);
    if (t > 0) SDL_Delay((Uint32) (t > 10 ? 10000 : t * 1000));       /* at most 10 s; nothing for ≤ 0 */
    return 0;
}
/* nc.clipboard() → its text;  nc.clipboard(text) puts text there */
// With an argument: put text on the clipboard. Without: return what's there ("" if nothing).
static int l_clipboard(lua_State *L) {
    if (lua_gettop(L) >= 1) { SDL_SetClipboardText(luaL_checkstring(L, 1)); return 0; }
    char *t = SDL_GetClipboardText();
    lua_pushstring(L, t ? t : "");
    SDL_free(t);
    return 1;
}

/* ------------------------------------------------------------------ the glass (see glass.c) */
/* nc.glass(name, fragment_shader_source [, order]) → true, or false + why
 *   adds (or changes) the glass layer called name; layers run from the lowest order to the highest (0 if not said)
 * nc.glass(name, "") removes it.  (In Lua extensions use needle.glass(source, order): it names the layer after the
 * extension and removes it when the extension is turned off.) */
// Adds/changes/removes a glass layer (see glass.c), then asks for a redraw. true, or false + the GPU's reason.
static int l_glass(lua_State *L) {
    const char *why = glass_layer(luaL_checkstring(L, 1), luaL_optstring(L, 2, ""), luaL_optnumber(L, 3, 0));
    WANT_DRAW = true;
    if (!why) { lua_pushboolean(L, 1); return 1; }
    lua_pushboolean(L, 0); lua_pushstring(L, why); return 2;
}
/* nc.glass_layers() → { {name=, order=}, … } in the order the canvas goes through them */
// Builds the list of layers for Lua: { {name=, order=}, ... } (at most 16, the glass's own limit).
static int l_glass_layers(lua_State *L) {
    const char *names[16]; double orders[16];
    int n = glass_layers(names, orders, 16);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) {
        lua_createtable(L, 0, 2);
        lua_pushstring(L, names[i]); lua_setfield(L, -2, "name");
        lua_pushnumber(L, orders[i]); lua_setfield(L, -2, "order");
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}
/* nc.glass_value(name, a [, b, c, d]): one to four numbers → uniform float / vec2 / vec3 / vec4 NAME */
// Counts the numbers after the name: must be 1 to 4, else an error. Turns them into floats, stores them.
static int l_glass_value(lua_State *L) {
    const char *name = luaL_checkstring(L, 1);
    float v[4] = { 0, 0, 0, 0 };
    int n = lua_gettop(L) - 1;
    if (n < 1 || n > 4) return luaL_error(L, "nc.glass_value(name, a [, b, c, d]): one to four numbers");
    for (int i = 0; i < n; i++) v[i] = (float) luaL_checknumber(L, i + 2);
    const char *why = glass_value(name, v, n);
    if (why) return luaL_error(L, "nc.glass_value: %s", why);
    WANT_DRAW = true;
    return 0;
}
static int l_gpu(lua_State *L) { lua_pushboolean(L, glass_gpu()); return 1; }
/* nc.can_shape() → true when built with HarfBuzz (font:shape works) */
static int l_can_shape(lua_State *L) { lua_pushboolean(L, font_can_shape()); return 1; }

/* ------------------------------------------------------------------ folders and files (reading/writing files: Lua's io) */
/* nc.list(folder) → { {name=, folder=true/false}, … } sorted by name, or nil + why */
// HOW l_list() WORKS: read every name in the folder (except "." and ".."), growing the list as needed ->
// sort by name (plain byte order, so capitals come before small letters) -> for each, check with stat()
// whether it's a folder -> return { {name=, folder=}, ... }. A folder that can't be opened -> nil + why.
static int cmp_names(const void *a, const void *b) { return strcmp(*(char *const *) a, *(char *const *) b); }
static int l_list(lua_State *L) {
    const char *dir = luaL_checkstring(L, 1);
    DIR *d = opendir(dir);
    if (!d) { lua_pushnil(L); lua_pushstring(L, strerror(errno)); return 2; }
    char **names = NULL; int n = 0, cap = 0;
    for (struct dirent *e; (e = readdir(d));) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        if (n == cap) names = realloc(names, (cap = cap ? cap * 2 : 64) * sizeof *names);
        names[n++] = strdup(e->d_name);
    }
    closedir(d);
    qsort(names, n, sizeof *names, cmp_names);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) {
        char path[4096]; struct stat st;
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        lua_createtable(L, 0, 2);
        lua_pushstring(L, names[i]); lua_setfield(L, -2, "name");
        lua_pushboolean(L, stat(path, &st) == 0 && S_ISDIR(st.st_mode)); lua_setfield(L, -2, "folder");
        lua_rawseti(L, -2, i + 1);
        free(names[i]);
    }
    free(names);
    return 1;
}
/* nc.info(path) → {size=, modified=, folder=, file=, mode=} or nil */
// stat() the path: nil + why if it fails; else its mode (permissions), size, last change time, folder?, file?
static int l_info(lua_State *L) {
    struct stat st;
    if (stat(luaL_checkstring(L, 1), &st)) { lua_pushnil(L); lua_pushstring(L, strerror(errno)); return 2; }
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, st.st_mode & 07777); lua_setfield(L, -2, "mode");
    lua_pushinteger(L, st.st_size); lua_setfield(L, -2, "size");
    lua_pushinteger(L, st.st_mtime); lua_setfield(L, -2, "modified");
    lua_pushboolean(L, S_ISDIR(st.st_mode)); lua_setfield(L, -2, "folder");
    lua_pushboolean(L, S_ISREG(st.st_mode)); lua_setfield(L, -2, "file");     /* false for devices, pipes … */
    return 1;
}
/* nc.real_path(path) → the path with every link and .. resolved (nil when it doesn't exist) */
static int l_real_path(lua_State *L) {
    char *r = realpath(luaL_checkstring(L, 1), NULL);
    if (!r) { lua_pushnil(L); lua_pushstring(L, strerror(errno)); return 2; }
    lua_pushstring(L, r); free(r);
    return 1;
}
/* nc.set_mode(path, mode): its permissions (as nc.info gives them) */
static int l_set_mode(lua_State *L) { lua_pushboolean(L, chmod(luaL_checkstring(L, 1), (mode_t) luaL_checkinteger(L, 2)) == 0); return 1; }
/* nc.make_folder(path): makes it and any folders above it that are missing */
// Like `mkdir -p`: walks the path, and at every "/" makes the folder up to there (errors ignored);
// then makes the whole path. true if it was made or already is a folder.
static int l_make_folder(lua_State *L) {
    char p[4096];
    snprintf(p, sizeof p, "%s", luaL_checkstring(L, 1));
    for (char *s = p + 1; *s; s++) if (*s == '/') { *s = 0; mkdir(p, 0755); *s = '/'; }
    struct stat st;
    lua_pushboolean(L, mkdir(p, 0755) == 0 || (stat(p, &st) == 0 && S_ISDIR(st.st_mode)));
    return 1;
}

/* ------------------------------------------------------------------ watching (see watch.c) */
/* nc.watch(path) → a number (changes then arrive as the "file.changed" signal), or nil + why
 * (in Lua extensions use needle.watch: it stops watching when the extension is turned off) */
// nc.watch / nc.unwatch: thin wrappers around watch.c.
static int l_watch(lua_State *L) {
    int n = watch_add(luaL_checkstring(L, 1));
    if (n < 0) { lua_pushnil(L); lua_pushstring(L, strerror(errno)); return 2; }
    lua_pushinteger(L, n);
    return 1;
}
static int l_unwatch(lua_State *L) { watch_remove((int) luaL_checkinteger(L, 1)); return 0; }
/* nc.watch_news() → { {path, kind}, … }: what changed since last asked (lua/services.lua asks every tick) */
// HOW nc.watch_news() WORKS: makes an empty list, then lets watch_poll call add_news for each change;
// add_news appends {path, kind} to that list. news_L remembers which Lua stack the list is on,
// because watch_poll's callback can't be given it directly.
static lua_State *news_L;
static void add_news(const char *path, const char *kind) {
    lua_createtable(news_L, 2, 0);
    lua_pushstring(news_L, path); lua_rawseti(news_L, -2, 1);
    lua_pushstring(news_L, kind); lua_rawseti(news_L, -2, 2);
    lua_rawseti(news_L, -2, (lua_Integer) luaL_len(news_L, -2) + 1);
}
static int l_watch_news(lua_State *L) {
    lua_newtable(L);
    news_L = L;
    watch_poll(add_news);
    return 1;
}

/* ------------------------------------------------------------------ programs (see programs.c) */
// Argument 1 must be a program from nc.run, and not already closed.
static Program **check_program(lua_State *L) {
    Program **p = luaL_checkudata(L, 1, "needle.program");
    if (!*p) luaL_error(L, "this program was already closed");
    return p;
}
/* nc.run({"python3", "x.py"}, {folder = "...", env = {"KEY=VALUE"}}) → program, or nil + why */
// HOW l_run() WORKS: arg 1 must be a list with at least the program's name -> copy each entry into argv
// (each must be text or a number) -> from the options table: `folder` (must be text) and `env` (each entry must
// contain "=") -> start it -> free the C lists -> put the stack back (the strings were kept on it until the
// program started, so Lua couldn't free them) -> return the program, or nil + why.
static int l_run(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    int n = (int) luaL_len(L, 1);
    if (n < 1) return luaL_error(L, "nc.run needs at least the program's name");
    int base = lua_gettop(L);                                        /* the strings stay on the stack until started */
    luaL_checkstack(L, n + 8, "nc.run: too many arguments");
    const char **argv = calloc(n + 1, sizeof *argv);
    for (int i = 1; i <= n; i++) {
        lua_rawgeti(L, 1, i);
        if (!lua_isstring(L, -1)) { free(argv); return luaL_error(L, "nc.run: argument %d isn't words or a number", i); }
        argv[i - 1] = lua_tostring(L, -1);
    }
    const char *cwd = NULL; const char **env = NULL;
    if (lua_istable(L, 2)) {
        lua_getfield(L, 2, "folder");
        if (!lua_isnil(L, -1) && !lua_isstring(L, -1)) { free(argv); return luaL_error(L, "nc.run: folder must be a path"); }
        cwd = lua_tostring(L, -1);
        lua_getfield(L, 2, "env");
        if (lua_istable(L, -1)) {
            int envt = lua_gettop(L), m = (int) luaL_len(L, envt);
            luaL_checkstack(L, m + 8, "nc.run: too many env entries");
            env = calloc(m + 1, sizeof *env);
            for (int i = 1; i <= m; i++) {
                lua_rawgeti(L, envt, i);
                if (!lua_isstring(L, -1) || !strchr(lua_tostring(L, -1), '=')) {
                    free(argv); free(env); return luaL_error(L, "nc.run: env entry %d must be \"KEY=VALUE\"", i);
                }
                env[i - 1] = lua_tostring(L, -1);
            }
        }
    }
    char err[256] = "";
    Program *p = program_start(argv, cwd, env, err, sizeof err);
    free(argv); free(env);
    lua_settop(L, base);
    if (!p) { lua_pushnil(L); lua_pushstring(L, err); return 2; }
    *(Program **) lua_newuserdatauv(L, sizeof(Program *), 0) = p;
    luaL_setmetatable(L, "needle.program");
    return 1;
}
/* program:write(text) → how many bytes it took right now (maybe fewer than all: send the rest later),
 * or nil when it stopped listening. Never waits. */
// Writes in pieces of up to 64 KB until all is taken, the pipe is full (stop: the rest is the caller's to send
// later), or the program stopped listening (nil). Returns how many bytes were taken.
static int l_program_write(lua_State *L) {
    size_t len; const char *s = luaL_checklstring(L, 2, &len);
    Program *p = *check_program(L);
    size_t done = 0;
    while (done < len) {
        int n = program_write(p, s + done, (int) (len - done > 65536 ? 65536 : len - done));
        if (n < 0) { lua_pushnil(L); return 1; }
        if (n == 0) break;                                           /* its pipe is full: the rest waits */
        done += n;
    }
    lua_pushinteger(L, (lua_Integer) done);
    return 1;
}
/* at most 64 KB per read: a program that floods can't stall a frame */
// HOW read_stream() WORKS: read 4 KB pieces until nothing more is waiting, the program closed, or 64 KB
// were read this time. If it closed AND nothing was read: nil (it will never say more). Else the text ("" if none).
static int read_stream(lua_State *L, bool err) {
    Program *p = *check_program(L);
    luaL_Buffer b; luaL_buffinit(L, &b);
    char buf[4096]; int n, got = 0; bool closed = false;
    while (got < 65536 && (n = program_read(p, err, buf, sizeof buf)) > 0) { luaL_addlstring(&b, buf, n); got += n; }
    if (got < 65536 && n < 0) closed = true;
    if (closed && !got) { lua_pushnil(L); return 1; }               /* nil: it won't say anything more */
    luaL_pushresult(&b);
    return 1;
}
/* program:read() → what it printed since last time ("" when nothing yet, nil when it closed its output) */
static int l_program_read(lua_State *L) { return read_stream(L, false); }
static int l_program_read_errors(lua_State *L) { return read_stream(L, true); }
/* program:alive() → true while running; else false, exit code */
// true while running; otherwise false and the exit code.
static int l_program_alive(lua_State *L) {
    int code; bool alive = program_alive(*check_program(L), &code);
    lua_pushboolean(L, alive);
    if (alive) return 1;
    lua_pushinteger(L, code);
    return 2;
}
/* program:close(): stop it now (politely, then not) and let it go; nothing waits for it afterwards */
// Stops the program for good (see program_free) and marks it closed. Also used when Lua throws it away (gc).
static int l_program_close(lua_State *L) {
    Program **p = luaL_checkudata(L, 1, "needle.program");
    program_free(*p); *p = NULL;
    return 0;
}
static int l_program_close_input(lua_State *L) { program_close_input(*check_program(L)); return 0; }
static int l_program_kill(lua_State *L) { program_kill(*check_program(L)); return 0; }
static int l_program_gc(lua_State *L) { return l_program_close(L); }

/* ------------------------------------------------------------------ opening the door */
// kind(): registers a type of Lua object (font, picture, program): its methods (font:text ...) and
// the function that frees it when Lua throws it away.
static void kind(lua_State *L, const char *name, const luaL_Reg *methods, lua_CFunction gc) {
    luaL_newmetatable(L, name);
    lua_newtable(L); luaL_setfuncs(L, methods, 0); lua_setfield(L, -2, "__index");
    lua_pushcfunction(L, gc); lua_setfield(L, -2, "__gc");
    lua_pop(L, 1);
}

// HOW door_open() WORKS: register the three object types -> make the `nc` table with every function ->
// add three paths: data_dir (where lua/ is), home, and config_dir, chosen in this order:
// NEEDLE_CONFIG if set, else $XDG_CONFIG_HOME/needle, else ~/.config/needle -> make `nc` a global.
// Adding a new nc function = write an l_ function above and add its name to the list here.
void door_open(lua_State *L) {
    kind(L, "needle.font", (luaL_Reg[]){ {"text", l_font_text}, {"width", l_font_width}, {"height", l_font_height}, {"ascent", l_font_ascent}, {"fallback", l_font_fallback},
        {"shape", l_font_shape}, {"glyphs", l_font_glyphs}, {NULL, NULL} }, l_font_gc);
    kind(L, "needle.picture", (luaL_Reg[]){ {"size", l_picture_size}, {"draw", l_picture_draw}, {NULL, NULL} }, l_picture_gc);
    kind(L, "needle.program", (luaL_Reg[]){ {"write", l_program_write}, {"read", l_program_read}, {"read_errors", l_program_read_errors},
        {"alive", l_program_alive}, {"close_input", l_program_close_input}, {"kill", l_program_kill}, {"close", l_program_close},
        {NULL, NULL} }, l_program_gc);
    luaL_newlib(L, ((luaL_Reg[]){
        {"rect", l_rect}, {"clip", l_clip}, {"size", l_size},
        {"font", l_font}, {"picture", l_picture}, {"picture_from_pixels", l_picture_from_pixels}, {"pixels", l_pixels}, {"from_base64", l_from_base64},
        {"redraw", l_redraw}, {"show_now", l_show_now}, {"frames", l_frames}, {"quit", l_quit}, {"title", l_title}, {"fullscreen", l_fullscreen}, {"window_size", l_window_size},
        {"pointer", l_pointer}, {"time", l_time}, {"held", l_held}, {"sleep", l_sleep}, {"clipboard", l_clipboard},
        {"glass", l_glass}, {"glass_layers", l_glass_layers}, {"glass_value", l_glass_value}, {"gpu", l_gpu}, {"can_shape", l_can_shape},
        {"list", l_list}, {"info", l_info}, {"make_folder", l_make_folder}, {"real_path", l_real_path}, {"set_mode", l_set_mode},
        {"run", l_run}, {"watch", l_watch}, {"unwatch", l_unwatch}, {"watch_news", l_watch_news},
        {NULL, NULL} }));
    lua_pushstring(L, DATA_DIR); lua_setfield(L, -2, "data_dir");
    const char *home = getenv("HOME");
    lua_pushstring(L, home ? home : "/tmp"); lua_setfield(L, -2, "home");
    const char *xdg = getenv("XDG_CONFIG_HOME"), *own = getenv("NEEDLE_CONFIG");
    if (own && *own) lua_pushstring(L, own);                      /* NEEDLE_CONFIG: another config folder (tests use it) */
    else if (xdg && *xdg) lua_pushfstring(L, "%s/needle", xdg); else lua_pushfstring(L, "%s/.config/needle", home ? home : "/tmp");
    lua_setfield(L, -2, "config_dir");
    lua_setglobal(L, "nc");
}
