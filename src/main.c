/* main.c: Needle starts here.
 *   main()     reads the command line, finds lua/, opens the window, starts Lua, then loops
 *   the loop   events (keys, letters, the mouse, the window) → Lua's needle_event(kind, …)
 *              → Lua's tick → draw (only when something changed, or every frame while animating)
 *
 *   needle [FILE …]          open files (none: an empty page)
 *   needle --safe            no extensions at all, to fix one that breaks things
 *   needle --check           load every extension, print what loaded and what failed, then quit
 *   needle --test FILE.lua   run a test script with no window on screen (see tests/)
 *   NEEDLE_DRAW=plain        never use the GPU
 *   NEEDLE_SIZE=320x240      the window's size at start (small screens; nc.window_size changes it later)
 *
 * All C does with an event is give it a name and pass it on. What a key *does* is decided in Lua, so every
 * key can be changed by an extension.
 */
#include "needle.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static lua_State *L;
static volatile sig_atomic_t stop_asked;   /* Ctrl+C / kill: the first asks Needle to quit, the second ends it at once */

static void on_stop_signal(int sig) {
    if (stop_asked) _exit(128 + sig);       /* asked twice: Needle (or an extension) isn't listening, so it ends now */
    stop_asked = 1;
}

double now_seconds(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

/* ------------------------------------------------------------------ calling Lua */
static int traceback(lua_State *L) { luaL_traceback(L, L, lua_tostring(L, 1), 1); return 1; }

/* needle_event(kind, …) in Lua; returns what Lua returned (a number) or -1. Errors are printed, never fatal. */
static double send(const char *kind, const char *fmt, ...) {
    lua_pushcfunction(L, traceback);
    lua_getglobal(L, "needle_event");
    if (!lua_isfunction(L, -1)) { lua_pop(L, 2); return -1; }
    lua_pushstring(L, kind);
    int n = 1;
    va_list ap; va_start(ap, fmt);
    for (const char *f = fmt; f && *f; f++, n++) {
        if (*f == 's') lua_pushstring(L, va_arg(ap, const char *));
        else if (*f == 'i') lua_pushinteger(L, va_arg(ap, int));
        else if (*f == 'n') lua_pushnumber(L, va_arg(ap, double));
        else if (*f == 'b') lua_pushboolean(L, va_arg(ap, int));
    }
    va_end(ap);
    double r = -1;
    if (lua_pcall(L, n, 1, -n - 2)) fprintf(stderr, "needle: %s\n", lua_tostring(L, -1));
    else if (lua_isnumber(L, -1)) r = lua_tonumber(L, -1);
    lua_pop(L, 2);
    return r;
}

/* ------------------------------------------------------------------ key names: "ctrl+shift+s", "return", "f5" */
static void key_name(SDL_KeyboardEvent *k, char *out, int len) {
    const char *base = SDL_GetKeyName(k->key);
    char low[64]; int i = 0;
    for (; base[i] && i < 63; i++) low[i] = (base[i] >= 'A' && base[i] <= 'Z') ? base[i] + 32 : base[i];
    low[i] = 0;
    for (char *c = low; *c; c++) if (*c == ' ') *c = '-';     /* "Keypad Enter" → "keypad-enter" */
    snprintf(out, len, "%s%s%s%s%s", (k->mod & SDL_KMOD_CTRL) ? "ctrl+" : "", (k->mod & SDL_KMOD_ALT) ? "alt+" : "",
             (k->mod & SDL_KMOD_GUI) ? "super+" : "", (k->mod & SDL_KMOD_SHIFT) ? "shift+" : "", low);
}

static bool only_modifier(SDL_Keycode k) {
    return k == SDLK_LCTRL || k == SDLK_RCTRL || k == SDLK_LSHIFT || k == SDLK_RSHIFT || k == SDLK_LALT ||
           k == SDLK_RALT || k == SDLK_LGUI || k == SDLK_RGUI;
}

/* ------------------------------------------------------------------ one event → Lua */
static void handle(SDL_Event *e) {
    float d = WIN ? SDL_GetWindowPixelDensity(WIN) : 1;          /* mouse in window points → canvas pixels */
    char name[96];
    switch (e->type) {
    case SDL_EVENT_QUIT: send("quit", NULL); break;
    case SDL_EVENT_KEY_DOWN:
        if (only_modifier(e->key.key)) break;
        key_name(&e->key, name, sizeof name);
        send("key", "sb", name, (int) e->key.repeat);          /* repeat: the key is being held down */
        break;
    case SDL_EVENT_KEY_UP:
        if (only_modifier(e->key.key)) break;
        key_name(&e->key, name, sizeof name);
        send("key_up", "s", name);
        break;
    case SDL_EVENT_TEXT_INPUT: send("text", "s", e->text.text); break;
    case SDL_EVENT_TEXT_EDITING:                               /* typing in progress (input methods: Hindi, Japanese …) */
        send("composing", "sii", e->edit.text ? e->edit.text : "", (int) e->edit.start, (int) e->edit.length); break;
    case SDL_EVENT_FINGER_DOWN: case SDL_EVENT_FINGER_UP: case SDL_EVENT_FINGER_MOTION: {
        int pw = 1, ph = 1; if (WIN) SDL_GetWindowSizeInPixels(WIN, &pw, &ph);   /* touch is 0..1: made into pixels */
        const char *kind = e->type == SDL_EVENT_FINGER_DOWN ? "down" : e->type == SDL_EVENT_FINGER_UP ? "up" : "move";
        send("touch", "siiin", kind, (int) e->tfinger.fingerID, (int) (e->tfinger.x * pw), (int) (e->tfinger.y * ph), (double) e->tfinger.pressure);
        break;
    }
    case SDL_EVENT_MOUSE_BUTTON_DOWN:
        send("mouse_down", "iiii", (int) (e->button.x * d), (int) (e->button.y * d), e->button.button, e->button.clicks); break;
    case SDL_EVENT_MOUSE_BUTTON_UP:
        send("mouse_up", "iii", (int) (e->button.x * d), (int) (e->button.y * d), e->button.button); break;
    case SDL_EVENT_MOUSE_MOTION: send("mouse_move", "ii", (int) (e->motion.x * d), (int) (e->motion.y * d)); break;
    case SDL_EVENT_MOUSE_WHEEL: send("wheel", "nn", (double) e->wheel.x, (double) e->wheel.y); break;
    case SDL_EVENT_DROP_FILE: send("drop", "s", e->drop.data); break;
    case SDL_EVENT_WINDOW_FOCUS_GAINED: send("focus", "b", 1); break;
    case SDL_EVENT_WINDOW_FOCUS_LOST: send("focus", "b", 0); break;
    case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED: send("resized", "ii", (int) e->window.data1, (int) e->window.data2); WANT_DRAW = true; break;
    case SDL_EVENT_WINDOW_EXPOSED: WANT_DRAW = true; break;
    default: break;
    }
}

/* ------------------------------------------------------------------ where lua/ is */
static const char *find_data_dir(void) {
    static char dir[4096];
    const char *env = getenv("NEEDLE_DATA");
    const char *base = SDL_GetBasePath();                       /* the folder needle itself is in */
    const char *tries[] = { env, base, NULL, NULL };
    char share[4096];
    if (base) { snprintf(share, sizeof share, "%s../share/needle/", base); tries[2] = share; }
    for (int i = 0; i < 3; i++) {
        if (!tries[i]) continue;
        char probe[4200];
        snprintf(probe, sizeof probe, "%s/lua/start.lua", tries[i]);
        if (access(probe, R_OK) == 0) {
            snprintf(dir, sizeof dir, "%s", tries[i]);
            size_t n = strlen(dir);
            while (n > 1 && dir[n - 1] == '/') dir[--n] = 0;       /* "/x/needle/" → "/x/needle" */
            return dir;
        }
    }
    return "./";
}

/* ------------------------------------------------------------------ start */
int main(int argc, char **argv) {
    const char *mode = "normal", *test_file = NULL;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--safe")) mode = "safe";
        else if (!strcmp(argv[i], "--check")) mode = "check";
        else if (!strcmp(argv[i], "--test") && i + 1 < argc) { mode = "test"; test_file = argv[++i]; }
        else if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
            puts("needle [FILE …] | --safe | --check | --test FILE.lua      (see README.md)"); return 0;
        }
    }
    /* needle --host FILE.lua: a Lua extension that asked for a wall runs here, in its own process, with no window:
       just Lua and sdk/lua/host.lua, talking to Needle through the bridge (stdin / stdout) */
    if (argc == 3 && !strcmp(argv[1], "--host")) {
        const char *sdk = getenv("NEEDLE_SDK");               /* (the bridge says where; inside a wall, lua/ isn't there) */
        char sdkdir[4200];
        snprintf(sdkdir, sizeof sdkdir, "%s", sdk && *sdk ? sdk : "");
        if (!*sdkdir) snprintf(sdkdir, sizeof sdkdir, "%s/sdk", find_data_dir());
        lua_State *H = luaL_newstate();
        luaL_openlibs(H);
        char path[4400];
        snprintf(path, sizeof path, "package.path = '%s/lua/?.lua;' .. package.path", sdkdir);
        (void) luaL_dostring(H, path);
        snprintf(path, sizeof path, "%s/lua/host.lua", sdkdir);
        lua_pushcfunction(H, traceback);
        if (luaL_loadfile(H, path)) { fprintf(stderr, "%s\n", lua_tostring(H, -1)); return 1; }
        lua_pushstring(H, argv[2]);
        if (lua_pcall(H, 1, 0, -3)) { fprintf(stderr, "%s\n", lua_tostring(H, -1)); return 1; }
        return 0;
    }
    bool headless = (!strcmp(mode, "check") || !strcmp(mode, "test")) && !getenv("NEEDLE_TEST_GPU");   /* NEEDLE_TEST_GPU=1: a real window */
    signal(SIGPIPE, SIG_IGN);                                   /* a program that ended can't take Needle with it */
    SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");              /* Needle handles Ctrl+C / kill itself (above) */
    struct sigaction sa = { 0 };
    sa.sa_handler = on_stop_signal;
    sigaction(SIGINT, &sa, NULL); sigaction(SIGTERM, &sa, NULL);
    if (headless && !getenv("SDL_VIDEO_DRIVER")) SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "offscreen");
    if (!SDL_Init(SDL_INIT_VIDEO)) { fprintf(stderr, "needle: can't start SDL: %s\n", SDL_GetError()); return 1; }
    DATA_DIR = find_data_dir();

    const char *draw = getenv("NEEDLE_DRAW");
    bool want_gpu = !headless && !(draw && !strcmp(draw, "plain"));
    int start_w = 1000, start_h = 680;
    const char *size = getenv("NEEDLE_SIZE");
    if (size && sscanf(size, "%dx%d", &start_w, &start_h) != 2) { start_w = 1000; start_h = 680; }
    if (start_w < 1) start_w = 1;
    if (start_h < 1) start_h = 1;
    WIN = glass_open("Needle", start_w, start_h, want_gpu);
    if (!WIN) { fprintf(stderr, "needle: can't open a window: %s\n", SDL_GetError()); return 1; }
    SDL_StartTextInput(WIN);
    int pw, ph; SDL_GetWindowSizeInPixels(WIN, &pw, &ph);
    canvas_resize(pw, ph);

    /* Lua: its own libraries, the door (nc), the command line, then lua/start.lua */
    L = luaL_newstate();
    luaL_openlibs(L);
    door_open(L);
    lua_createtable(L, argc, 0);
    for (int i = 1, n = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--test")) { i++; continue; }
        if (argv[i][0] == '-' && argv[i][1] == '-') continue;
        lua_pushstring(L, argv[i]); lua_rawseti(L, -2, n++);
    }
    lua_setglobal(L, "FILES");
    lua_pushstring(L, mode); lua_setglobal(L, "MODE");
    if (test_file) { lua_pushstring(L, test_file); lua_setglobal(L, "TEST_FILE"); }
    char start[4200];
    snprintf(start, sizeof start, "%s/lua/start.lua", DATA_DIR);
    lua_pushcfunction(L, traceback);
    if (luaL_loadfile(L, start) || lua_pcall(L, 0, 0, -2)) {
        fprintf(stderr, "needle: Needle's own Lua couldn't start, so nothing can run.\n%s\n", lua_tostring(L, -1));
        return 1;
    }
    lua_pop(L, 1);

    /* the loop */
    double last_frame = 0, next_tick = 0;
    while (!WANT_QUIT) {
        double t = now_seconds();
        int wait_ms = (WANT_DRAW || WANT_FRAMES || WANT_GLASS_FRAMES) ? 0 : (int) ((next_tick - t) * 1000);
        if (wait_ms < 0) wait_ms = 0;
        if (wait_ms > 500) wait_ms = 500;
        if (stop_asked == 1) { stop_asked = 2; send("quit", NULL); }   /* Ctrl+C in the terminal: like closing the window */
        SDL_Event e;
        if (SDL_WaitEventTimeout(&e, wait_ms)) {
            handle(&e);
            while (SDL_PollEvent(&e)) handle(&e);
        }
        double again = send("tick", NULL);                    /* Lua answers: seconds until it wants the next tick */
        next_tick = now_seconds() + (again >= 0 ? again : 0.5);
        if (programs_running() && next_tick > now_seconds() + 0.016) next_tick = now_seconds() + 0.016;
        if (WANT_DRAW || WANT_FRAMES) {
            WANT_DRAW = false;
            SDL_GetWindowSizeInPixels(WIN, &pw, &ph);
            canvas_resize(pw, ph);
            canvas_clip(0, 0, -1, -1);
            send("draw", NULL);
            glass_show();
            if (!glass_gpu()) {                                 /* the GPU waits for the screen itself; plain doesn't */
                double spent = now_seconds() - last_frame;
                if (spent < 1.0 / 60) SDL_Delay((Uint32) ((1.0 / 60 - spent) * 1000));
            }
            last_frame = now_seconds();
        } else if (WANT_GLASS_FRAMES && glass_gpu()) {
            glass_show();                                       /* the same picture, through a moving glass */
        }
    }
    send("bye", NULL);
    lua_close(L);
    glass_end();
    SDL_Quit();
    return EXIT_CODE;
}
