/* door.c: the door between C and Lua. Every C function Lua can call is here, in one table called `nc`
 * (needle core). Lua's own `io`, `os`, `string`, `table` … work too; `nc` adds only what Lua lacks: drawing,
 * fonts, pictures, the glass, the clipboard, folders, and running programs.
 * The whole list, with examples, is in docs/EXTENSIONS.md ("The C door").
 */
#include "needle.h"
#include <dirent.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_HDR
#include "stb_image.h"

SDL_Window *WIN;
bool WANT_FRAMES, WANT_DRAW = true, WANT_QUIT;
int EXIT_CODE;
const char *DATA_DIR = "./";

static uint32_t arg_color(lua_State *L, int i) { return color_parse(luaL_optstring(L, i, "#ffffff")); }

/* ------------------------------------------------------------------ drawing */
/* nc.rect(x, y, w, h, "#rrggbb[aa]") */
static int l_rect(lua_State *L) {
    canvas_rect(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2), luaL_checkinteger(L, 3), luaL_checkinteger(L, 4), arg_color(L, 5));
    return 0;
}
/* nc.clip(x, y, w, h) — or nc.clip() for no clip */
static int l_clip(lua_State *L) {
    if (lua_isnoneornil(L, 1)) canvas_clip(0, 0, -1, -1);
    else canvas_clip(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2), luaL_checkinteger(L, 3), luaL_checkinteger(L, 4));
    return 0;
}
/* nc.size() → width, height of the canvas, in pixels */
static int l_size(lua_State *L) { lua_pushinteger(L, CV.w); lua_pushinteger(L, CV.h); return 2; }
/* nc.save_picture(path): the canvas as a PPM file */
static int l_save_picture(lua_State *L) { lua_pushboolean(L, canvas_save_ppm(luaL_checkstring(L, 1))); return 1; }

/* ------------------------------------------------------------------ fonts: nc.font(path, size) → font */
static Font **check_font(lua_State *L) { return luaL_checkudata(L, 1, "needle.font"); }
static int l_font(lua_State *L) {
    Font *f = font_load(luaL_checkstring(L, 1), (float) luaL_checknumber(L, 2));
    if (!f) { lua_pushnil(L); lua_pushfstring(L, "not a font I can read: %s", lua_tostring(L, 1)); return 2; }
    *(Font **) lua_newuserdatauv(L, sizeof(Font *), 1) = f;
    luaL_setmetatable(L, "needle.font");
    return 1;
}
/* font:text(words, x, y, colour) → x after the words */
static int l_font_text(lua_State *L) {
    lua_pushinteger(L, font_text(*check_font(L), luaL_checkstring(L, 2), luaL_checkinteger(L, 3), luaL_checkinteger(L, 4), arg_color(L, 5)));
    return 1;
}
static int l_font_width(lua_State *L) { lua_pushinteger(L, font_width(*check_font(L), luaL_checkstring(L, 2))); return 1; }
static int l_font_height(lua_State *L) { lua_pushinteger(L, font_height(*check_font(L))); return 1; }
/* font:fallback(other_font): letters this font doesn't have are drawn with the other (Hindi, emoji …) */
static int l_font_fallback(lua_State *L) {
    Font *other = lua_isnoneornil(L, 2) ? NULL : *(Font **) luaL_checkudata(L, 2, "needle.font");
    font_fallback(*check_font(L), other);
    lua_pushvalue(L, 2); lua_setiuservalue(L, 1, 1);           /* keep the other font alive as long as this one */
    return 0;
}
static int l_font_gc(lua_State *L) { Font **f = check_font(L); font_free(*f); *f = NULL; return 0; }

/* ------------------------------------------------------------------ pictures: nc.picture(path) → picture */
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
static int l_picture_size(lua_State *L) { Picture *p = check_picture(L); lua_pushinteger(L, p->w); lua_pushinteger(L, p->h); return 2; }
/* picture:draw(x, y [, w, h]) */
static int l_picture_draw(lua_State *L) {
    Picture *p = check_picture(L);
    canvas_picture(p->px, p->w, p->h, luaL_checkinteger(L, 2), luaL_checkinteger(L, 3), luaL_optinteger(L, 4, p->w), luaL_optinteger(L, 5, p->h));
    return 0;
}
static int l_picture_gc(lua_State *L) { Picture *p = check_picture(L); stbi_image_free(p->px); p->px = NULL; return 0; }

/* ------------------------------------------------------------------ the window */
static int l_redraw(lua_State *L) { WANT_DRAW = true; return 0; }
/* nc.frames(true): draw every frame (animations); nc.frames(false): only when something changed */
static int l_frames(lua_State *L) { WANT_FRAMES = lua_toboolean(L, 1); return 0; }
/* nc.quit([exit_code]) */
static int l_quit(lua_State *L) { WANT_QUIT = true; EXIT_CODE = (int) luaL_optinteger(L, 1, 0); return 0; }
static int l_title(lua_State *L) { if (WIN) SDL_SetWindowTitle(WIN, luaL_checkstring(L, 1)); return 0; }
static int l_fullscreen(lua_State *L) { if (WIN) SDL_SetWindowFullscreen(WIN, lua_toboolean(L, 1)); return 0; }
/* nc.pointer("text" | "arrow" | "hand" | "wait" | "move" | "resize-ew" | "resize-ns") */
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
static int l_sleep(lua_State *L) { SDL_Delay((Uint32) (luaL_checknumber(L, 1) * 1000)); return 0; }
/* nc.clipboard() → its text;  nc.clipboard(text) puts text there */
static int l_clipboard(lua_State *L) {
    if (lua_gettop(L) >= 1) { SDL_SetClipboardText(luaL_checkstring(L, 1)); return 0; }
    char *t = SDL_GetClipboardText();
    lua_pushstring(L, t ? t : "");
    SDL_free(t);
    return 1;
}

/* ------------------------------------------------------------------ the glass (see glass.c) */
/* nc.glass(fragment_shader_source) → true, or false + why;  nc.glass("") → the plain glass again */
static int l_glass(lua_State *L) {
    const char *why = glass_shader(luaL_optstring(L, 1, ""));
    WANT_DRAW = true;
    if (!why) { lua_pushboolean(L, 1); return 1; }
    lua_pushboolean(L, 0); lua_pushstring(L, why); return 2;
}
static int l_glass_value(lua_State *L) { glass_value(luaL_checkstring(L, 1), (float) luaL_checknumber(L, 2)); WANT_DRAW = true; return 0; }
static int l_gpu(lua_State *L) { lua_pushboolean(L, glass_gpu()); return 1; }

/* ------------------------------------------------------------------ folders and files (reading/writing files: Lua's io) */
/* nc.list(folder) → { {name=, folder=true/false}, … } sorted by name, or nil + why */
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
/* nc.info(path) → {size=, modified=, folder=} or nil */
static int l_info(lua_State *L) {
    struct stat st;
    if (stat(luaL_checkstring(L, 1), &st)) { lua_pushnil(L); lua_pushstring(L, strerror(errno)); return 2; }
    lua_createtable(L, 0, 3);
    lua_pushinteger(L, st.st_size); lua_setfield(L, -2, "size");
    lua_pushinteger(L, st.st_mtime); lua_setfield(L, -2, "modified");
    lua_pushboolean(L, S_ISDIR(st.st_mode)); lua_setfield(L, -2, "folder");
    return 1;
}
/* nc.make_folder(path): makes it and any folders above it that are missing */
static int l_make_folder(lua_State *L) {
    char p[4096];
    snprintf(p, sizeof p, "%s", luaL_checkstring(L, 1));
    for (char *s = p + 1; *s; s++) if (*s == '/') { *s = 0; mkdir(p, 0755); *s = '/'; }
    lua_pushboolean(L, mkdir(p, 0755) == 0 || errno == EEXIST);
    return 1;
}

/* ------------------------------------------------------------------ programs (see programs.c) */
static Program **check_program(lua_State *L) {
    Program **p = luaL_checkudata(L, 1, "needle.program");
    if (!*p) luaL_error(L, "this program was already freed");
    return p;
}
/* nc.run({"python3", "x.py"}, {folder = "...", env = {"KEY=VALUE"}}) → program, or nil + why */
static int l_run(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    int n = (int) luaL_len(L, 1);
    if (n < 1) return luaL_error(L, "nc.run needs at least the program's name");
    const char **argv = calloc(n + 1, sizeof *argv);
    for (int i = 1; i <= n; i++) { lua_rawgeti(L, 1, i); argv[i - 1] = lua_tostring(L, -1); lua_pop(L, 1); }
    const char *cwd = NULL; const char **env = NULL;
    if (lua_istable(L, 2)) {
        lua_getfield(L, 2, "folder"); cwd = lua_tostring(L, -1); lua_pop(L, 1);
        lua_getfield(L, 2, "env");
        if (lua_istable(L, -1)) {
            int m = (int) luaL_len(L, -1);
            env = calloc(m + 1, sizeof *env);
            for (int i = 1; i <= m; i++) { lua_rawgeti(L, -1, i); env[i - 1] = strdup(lua_tostring(L, -1)); lua_pop(L, 1); }
        }
        lua_pop(L, 1);
    }
    char err[256] = "";
    Program *p = program_start(argv, cwd, env, err, sizeof err);    /* (the strings stay alive: they're in Lua's tables) */
    free(argv);
    for (int i = 0; env && env[i]; i++) free((char *) env[i]);     /* the child has its own copies now */
    free(env);
    if (!p) { lua_pushnil(L); lua_pushstring(L, err); return 2; }
    *(Program **) lua_newuserdatauv(L, sizeof(Program *), 0) = p;
    luaL_setmetatable(L, "needle.program");
    return 1;
}
/* program:write(text) → true, or false when it stopped listening */
static int l_program_write(lua_State *L) {
    size_t len; const char *s = luaL_checklstring(L, 2, &len);
    Program *p = *check_program(L);
    size_t done = 0;
    while (done < len) {
        int n = program_write(p, s + done, (int) (len - done));
        if (n < 0) { lua_pushboolean(L, 0); return 1; }
        if (n == 0) SDL_Delay(1);                                    /* its pipe is full: give it a moment */
        done += n;
    }
    lua_pushboolean(L, 1);
    return 1;
}
static int read_stream(lua_State *L, bool err) {
    Program *p = *check_program(L);
    luaL_Buffer b; luaL_buffinit(L, &b);
    char buf[4096]; int n, got = 0; bool closed = false;
    while ((n = program_read(p, err, buf, sizeof buf)) > 0) { luaL_addlstring(&b, buf, n); got += n; }
    if (n < 0) closed = true;
    if (closed && !got) { lua_pushnil(L); return 1; }               /* nil: it won't say anything more */
    luaL_pushresult(&b);
    return 1;
}
/* program:read() → what it printed since last time ("" when nothing yet, nil when it closed its output) */
static int l_program_read(lua_State *L) { return read_stream(L, false); }
static int l_program_read_errors(lua_State *L) { return read_stream(L, true); }
/* program:alive() → true while running; else false, exit code */
static int l_program_alive(lua_State *L) {
    int code; bool alive = program_alive(*check_program(L), &code);
    lua_pushboolean(L, alive);
    if (alive) return 1;
    lua_pushinteger(L, code);
    return 2;
}
static int l_program_close_input(lua_State *L) { program_close_input(*check_program(L)); return 0; }
static int l_program_kill(lua_State *L) { program_kill(*check_program(L)); return 0; }
static int l_program_gc(lua_State *L) {
    Program **p = luaL_checkudata(L, 1, "needle.program");
    program_free(*p); *p = NULL;
    return 0;
}

/* ------------------------------------------------------------------ opening the door */
static void kind(lua_State *L, const char *name, const luaL_Reg *methods, lua_CFunction gc) {
    luaL_newmetatable(L, name);
    lua_newtable(L); luaL_setfuncs(L, methods, 0); lua_setfield(L, -2, "__index");
    lua_pushcfunction(L, gc); lua_setfield(L, -2, "__gc");
    lua_pop(L, 1);
}

void door_open(lua_State *L) {
    kind(L, "needle.font", (luaL_Reg[]){ {"text", l_font_text}, {"width", l_font_width}, {"height", l_font_height}, {"fallback", l_font_fallback}, {NULL, NULL} }, l_font_gc);
    kind(L, "needle.picture", (luaL_Reg[]){ {"size", l_picture_size}, {"draw", l_picture_draw}, {NULL, NULL} }, l_picture_gc);
    kind(L, "needle.program", (luaL_Reg[]){ {"write", l_program_write}, {"read", l_program_read}, {"read_errors", l_program_read_errors},
        {"alive", l_program_alive}, {"close_input", l_program_close_input}, {"kill", l_program_kill}, {NULL, NULL} }, l_program_gc);
    luaL_newlib(L, ((luaL_Reg[]){
        {"rect", l_rect}, {"clip", l_clip}, {"size", l_size}, {"save_picture", l_save_picture},
        {"font", l_font}, {"picture", l_picture},
        {"redraw", l_redraw}, {"frames", l_frames}, {"quit", l_quit}, {"title", l_title}, {"fullscreen", l_fullscreen},
        {"pointer", l_pointer}, {"time", l_time}, {"held", l_held}, {"sleep", l_sleep}, {"clipboard", l_clipboard},
        {"glass", l_glass}, {"glass_value", l_glass_value}, {"gpu", l_gpu},
        {"list", l_list}, {"info", l_info}, {"make_folder", l_make_folder},
        {"run", l_run},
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
