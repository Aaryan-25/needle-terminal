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
// HOW THIS FILE FITS: main.c is the only file with main(). It uses glass.c (window), canvas.c (picture),
// door.c (gives Lua the `nc` table) and then hands every decision to lua/start.lua.
// Order at start: read options -> start SDL -> find lua/ -> open window -> start Lua -> run start.lua -> loop.
#include "needle.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// L is the one Lua "world" Needle runs in. Every send() below talks to it.
static lua_State *L;
static volatile sig_atomic_t stop_asked;   /* Ctrl+C / kill: the first asks Needle to quit, the second ends it at once */

// Runs when Ctrl+C or `kill` reaches Needle. First time: only sets a flag; the main loop sees the flag
// and asks Lua to quit politely. Second time: Lua didn't listen, so end at once (exit code 128 + signal,
// the usual Unix way). Only a flag is set here because almost nothing is safe to do inside a signal handler.
static void on_stop_signal(int sig) {
    if (stop_asked) _exit(128 + sig);       /* asked twice: Needle (or an extension) isn't listening, so it ends now */
    stop_asked = 1;
}

// A clock that only goes forward (MONOTONIC): changing the computer's time can't confuse timers.
double now_seconds(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

/* ------------------------------------------------------------------ calling Lua */
// Used as Lua's "error handler": when Lua code fails, this adds the list of calls that led there.
static int traceback(lua_State *L) { luaL_traceback(L, L, lua_tostring(L, 1), 1); return 1; }

/* needle_event(kind, …) in Lua; returns what Lua returned (a number) or -1. Errors are printed, never fatal. */
// HOW send() WORKS: `fmt` says what the extra values are, one letter each:
// s = text, i = whole number, n = number with a fraction, b = yes/no.
// Steps: put the error handler on Lua's stack -> find Lua's needle_event -> if it isn't a function,
// give up (-1) -> push the kind -> push each extra value -> call it safely (pcall) -> read the answer.
// n counts what was pushed (kind + extras); -n - 2 is where traceback sits on the stack.
// If you change the stack order, the error handler position (-n - 2) must change too.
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
// Turns a key press into the text Lua sees: lower case, spaces become "-", and held modifiers in a
// fixed order: ctrl+, alt+, super+, shift+. Key bindings in Lua must use this same order or they won't match.
static void key_name(SDL_KeyboardEvent *k, char *out, int len) {
    const char *base = SDL_GetKeyName(k->key);
    char low[64]; int i = 0;
    for (; base[i] && i < 63; i++) low[i] = (base[i] >= 'A' && base[i] <= 'Z') ? base[i] + 32 : base[i];
    low[i] = 0;
    for (char *c = low; *c; c++) if (*c == ' ') *c = '-';     /* "Keypad Enter" → "keypad-enter" */
    snprintf(out, len, "%s%s%s%s%s", (k->mod & SDL_KMOD_CTRL) ? "ctrl+" : "", (k->mod & SDL_KMOD_ALT) ? "alt+" : "",
             (k->mod & SDL_KMOD_GUI) ? "super+" : "", (k->mod & SDL_KMOD_SHIFT) ? "shift+" : "", low);
}

// True for Ctrl/Shift/Alt/Super pressed alone. Those aren't sent as keys by themselves; they only appear
// as part of a name like "ctrl+s".
static bool only_modifier(SDL_Keycode k) {
    return k == SDLK_LCTRL || k == SDLK_RCTRL || k == SDLK_LSHIFT || k == SDLK_RSHIFT || k == SDLK_LALT ||
           k == SDLK_RALT || k == SDLK_LGUI || k == SDLK_RGUI;
}

/* ------------------------------------------------------------------ one event → Lua */
// HOW handle() WORKS: one SDL event in, one named message to Lua out. Nothing is decided here.
// d = pixel density: on a high-DPI screen SDL gives the mouse in "points", the canvas is in pixels,
// so mouse positions are multiplied by d.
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
    // Window changed size or needs repainting: tell Lua and set WANT_DRAW so the loop draws again.
    case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED: send("resized", "ii", (int) e->window.data1, (int) e->window.data2); WANT_DRAW = true; break;
    case SDL_EVENT_WINDOW_EXPOSED: WANT_DRAW = true; break;
    default: break;
    }
}

/* ------------------------------------------------------------------ where lua/ is */
// HOW find_data_dir() WORKS: looks for lua/start.lua in three places, in this order:
// 1. the folder in NEEDLE_DATA (if set), 2. the folder the needle program is in (running from the source),
// 3. ../share/needle/ next to it (after `make install`). The first that has it wins.
// If none has it, "./" is used and start-up will fail with "couldn't start".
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
// HOW main() WORKS, step by step:
// 1. read the options (--safe, --check, --test FILE) into `mode`.
// 2. special case --host: run a walled Lua extension with no window, then stop.
// 3. set up signals, SDL, the data folder, the window and the canvas.
// 4. start Lua, give it `nc` (door_open), FILES, MODE and TEST_FILE, then run lua/start.lua.
// 5. the loop, until Lua sets WANT_QUIT.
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
    // If the program is started as `needle --host FILE.lua`: build a bare Lua (no window, no door),
    // point its package.path at the SDK folder, and run sdk/lua/host.lua with the file name.
    // NEEDLE_SDK says where the SDK is (inside a wall the normal folders aren't visible); if unset, DATA/sdk.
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
    // headless = no real window (for --check and --test), so tests run on machines with no screen.
    bool headless = (!strcmp(mode, "check") || !strcmp(mode, "test")) && !getenv("NEEDLE_TEST_GPU");   /* NEEDLE_TEST_GPU=1: a real window */
    signal(SIGPIPE, SIG_IGN);                                   /* a program that ended can't take Needle with it */
    SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");              /* Needle handles Ctrl+C / kill itself (above) */
    struct sigaction sa = { 0 };
    sa.sa_handler = on_stop_signal;
    sigaction(SIGINT, &sa, NULL); sigaction(SIGTERM, &sa, NULL);
    // For headless runs, SDL's "offscreen" driver gives a pretend window, unless the user picked a driver.
    if (headless && !getenv("SDL_VIDEO_DRIVER")) SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "offscreen");
    if (!SDL_Init(SDL_INIT_VIDEO)) { fprintf(stderr, "needle: can't start SDL: %s\n", SDL_GetError()); return 1; }
    DATA_DIR = find_data_dir();

    // Use the GPU unless headless or NEEDLE_DRAW=plain. Window size: 1000x680 unless NEEDLE_SIZE gives "WxH";
    // a badly written NEEDLE_SIZE falls back to the default, and sizes under 1 become 1.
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
    // FILES for Lua: every command-line word except options starting with "--" and the file after --test.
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
    // HOW THE LOOP WORKS (once per round):
    // 1. work out how long to sleep: 0 if something must be drawn, else until Lua's next tick (at most 0.5 s).
    // 2. if Ctrl+C came, send "quit" once (stop_asked = 2 so it isn't sent again).
    // 3. wait for an event (or the timeout), then handle every waiting event.
    // 4. send "tick": Lua answers how many seconds until it wants the next one (no answer: 0.5 s).
    //    While programs (extensions) run, tick at least every 16 ms so their output appears quickly.
    // 5. draw if WANT_DRAW or WANT_FRAMES: resize the canvas to the window, clear the clip, Lua draws, glass shows.
    //    Without a GPU, sleep so it's at most 60 pictures a second (the GPU paces itself).
    // 6. else, if only the glass (shader) moves, show the same picture again.
    // After the loop: tell Lua "bye", close Lua, the glass and SDL, and return EXIT_CODE.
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
