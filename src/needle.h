/* needle.h: what the C core's files share.
 *
 * The C core is small on purpose. It only does what Lua can't do by itself:
 *   main.c      start-up, and the loop: events → Lua, then draw when something changed
 *   canvas.c    the picture in memory: rectangles, pictures, clipping (no GPU here)
 *   letters.c   fonts: loading a TTF, drawing and measuring words on the canvas
 *   glass.c     showing the canvas on the screen: through the GPU (with an optional shader, "the glass")
 *               or plain, with SDL's own drawing when there's no GPU
 *   programs.c  starting other programs and talking to them through pipes (the bridge's base)
 *   watch.c     telling Lua when files change on disk
 *   door.c      the door between C and Lua: every C function Lua can call, in one table called `nc`
 *
 * Everything else (the notepad, touch points, extensions, the bridge's messages) is Lua, in lua/.
 */
// HOW THIS FILE FITS: every .c file in src/ includes this one. It lists each file's functions so the others can
// call them. Changing a function's shape here means changing it in its .c file AND in every caller.
// #pragma once = read this file only once per .c file even if included twice.
#pragma once
#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stdint.h>
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

/* ---------------------------------------------------------------- the canvas (canvas.c) */
/* One pixel is 4 bytes in the order R, G, B, A (SDL_PIXELFORMAT_RGBA32). */
typedef struct {
    int w, h;
    uint32_t *px;
    int cx, cy, cw, ch;          /* the clip: nothing is drawn outside it */
} Canvas;
extern Canvas CV;

uint32_t rgba(int r, int g, int b, int a);
uint32_t color_parse(const char *hex);           /* "#rrggbb" or "#rrggbbaa" */
void canvas_resize(int w, int h);
void canvas_clip(int x, int y, int w, int h);    /* w < 0: no clip */
void canvas_rect(int x, int y, int w, int h, uint32_t color);
void canvas_blend(int x, int y, uint32_t color, int alpha);   /* one pixel, alpha 0..255 on top of the colour's own */
void canvas_picture(const uint32_t *src, int sw, int sh, int x, int y, int w, int h);  /* scaled */

/* ---------------------------------------------------------------- letters (letters.c) */
typedef struct Font Font;
Font *font_load(const char *path, float px);      /* NULL when the file isn't a usable font */
void font_free(Font *f);
int font_text(Font *f, const char *s, int x, int y, uint32_t color);   /* returns x after the last letter */
int font_width(Font *f, const char *s);
int font_height(Font *f);
int font_ascent(Font *f);                         /* from the top of a line to where letters stand */
void font_fallback(Font *f, Font *other);        /* letters f lacks are drawn by other (NULL: none) */
Font *font_fallback_of(Font *f);
typedef struct { unsigned index; int cluster; float x, y, advance; } Shaped;    /* one shaped glyph */
bool font_can_shape(void);                        /* built with HarfBuzz? */
int font_shape(Font *f, const char *text, const char *direction, const char *script, const char *language, Shaped **out);
void font_glyphs(Font *f, const unsigned *index, const int *gx, const int *gy, int n, int x, int y, uint32_t color);

/* ---------------------------------------------------------------- the glass (glass.c) */
SDL_Window *glass_open(const char *title, int w, int h, bool want_gpu);   /* NULL: no window could be made */
bool glass_gpu(void);                             /* true when the GPU draws (shaders possible) */
void glass_show(void);                            /* put the canvas on the screen */
const char *glass_layer(const char *name, const char *fragment, double order);   /* NULL = it worked; "" removes */
int glass_layers(const char **names, double *orders, int max);                   /* the layers, in order */
const char *glass_value(const char *name, const float *v, int n);   /* 1-4 numbers → uniform float/vec2/3/4 NAME; NULL = ok */
void glass_end(void);

/* ---------------------------------------------------------------- programs (programs.c) */
typedef struct Program Program;
Program *program_start(const char *const argv[], const char *cwd, const char *const env[], char *err, int errlen);
int program_write(Program *p, const char *data, int len);  /* -1 when it can't take any more */
int program_read(Program *p, bool err_stream, char *buf, int len);   /* 0 = nothing now, -1 = closed */
bool program_alive(Program *p, int *exit_code);
void program_close_input(Program *p);
void program_kill(Program *p);
void program_free(Program *p);
int programs_running(void);

/* ---------------------------------------------------------------- watching files (watch.c) */
int watch_add(const char *path);                  /* → its number, or -1 (errno says why) */
void watch_remove(int number);
void watch_poll(void (*fn)(const char *path, const char *kind));

/* ---------------------------------------------------------------- the door (door.c) */
extern SDL_Window *WIN;
extern bool WANT_FRAMES;      /* Lua asked for frames all the time (an animation, the glass moving) */
extern bool WANT_DRAW;        /* something changed: draw once */
extern bool WANT_GLASS_FRAMES; /* only the glass moves: show the last picture through it again, every frame */
extern bool WANT_QUIT;
extern int EXIT_CODE;          /* nc.quit(code): what needle returns (tests use it) */
extern const char *DATA_DIR;  /* where lua/, extensions/, docs/ are */
void door_open(lua_State *L);
double now_seconds(void);
