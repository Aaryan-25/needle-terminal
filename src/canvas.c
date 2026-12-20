/* canvas.c: the picture in memory. Lua draws on it (through door.c), glass.c shows it.
 * No GPU here: plain loops over pixels, so it works everywhere and is easy to read.
 */
// HOW THIS FILE FITS: CV (the canvas) is one block of pixels the size of the window.
// door.c lets Lua call these functions; letters.c draws letters onto CV with canvas_blend;
// glass.c copies CV to the screen. Everything drawn respects the clip (cx, cy, cw, ch).
#include "needle.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

Canvas CV;

/* ------------------------------------------------------------------ colours */
// Packs four 0..255 numbers into one 32-bit pixel: red in the lowest byte, alpha in the highest.
// Every other function here relies on that order (R at bits 0-7, G 8-15, B 16-23, A 24-31).
uint32_t rgba(int r, int g, int b, int a) {
    return (uint32_t) r | (uint32_t) g << 8 | (uint32_t) b << 16 | (uint32_t) a << 24;   /* bytes R G B A */
}

/* "#rrggbb" or "#rrggbbaa"; anything else is white, so a typo is visible, never a crash */
uint32_t color_parse(const char *hex) {
    unsigned r = 255, g = 255, b = 255, a = 255;
    if (hex && hex[0] == '#') {
        size_t n = strlen(hex + 1);
        if (n == 6) sscanf(hex + 1, "%2x%2x%2x", &r, &g, &b);
        else if (n == 8) sscanf(hex + 1, "%2x%2x%2x%2x", &r, &g, &b, &a);
        else if (n == 3 || n == 4) {          /* short form "#f00" / "#f00c": each digit doubled (f -> ff) */
            unsigned d[4] = { 15, 15, 15, 15 };
            for (size_t i = 0; i < n; i++) sscanf((char[]){ hex[1 + i], 0 }, "%1x", &d[i]);
            r = d[0] * 17, g = d[1] * 17, b = d[2] * 17, a = d[3] * 17;
        }
    }
    return rgba(r, g, b, a);
}

/* ------------------------------------------------------------------ size and clip */
// If the size is the same and pixels exist, do nothing (this runs before every draw).
// Otherwise throw away the old pixels and make new, all-zero (transparent black) ones,
// and reset the clip to the whole canvas. The old picture is NOT kept.
void canvas_resize(int w, int h) {
    if (w < 1) w = 1;
    if (h < 1) h = 1;
    if (w == CV.w && h == CV.h && CV.px) return;
    free(CV.px);
    CV.px = calloc((size_t) w * h, 4);
    CV.w = w; CV.h = h;
    canvas_clip(0, 0, -1, -1);
}

// w < 0 means "no clip": the whole canvas. Otherwise the rectangle is cut down to fit inside the canvas,
// and a rectangle that ends up empty gets width/height 0, so nothing is drawn at all.
void canvas_clip(int x, int y, int w, int h) {
    if (w < 0) { CV.cx = 0; CV.cy = 0; CV.cw = CV.w; CV.ch = CV.h; return; }
    int x2 = x + w, y2 = y + h;                    /* keep the clip inside the canvas */
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x2 > CV.w) x2 = CV.w;
    if (y2 > CV.h) y2 = CV.h;
    CV.cx = x; CV.cy = y; CV.cw = x2 > x ? x2 - x : 0; CV.ch = y2 > y ? y2 - y : 0;
}

/* ------------------------------------------------------------------ drawing */
/* mix one pixel: `alpha` (0..255) times the colour's own alpha */
// HOW mix() WORKS: a = how strongly the new colour covers the old (its own alpha times `alpha`).
// If fully covering, just use the new colour; if invisible, keep the old one;
// otherwise each of R, G, B is a weighted average: new * a + old * (255 - a). The result is always opaque.
static inline uint32_t mix(uint32_t dst, uint32_t src, int alpha) {
    int a = (int) (src >> 24) * alpha / 255;
    if (a >= 255) return src | 0xff000000u;
    if (a <= 0) return dst;
    int r = ((src & 255) * a + (dst & 255) * (255 - a)) / 255;
    int g = ((src >> 8 & 255) * a + (dst >> 8 & 255) * (255 - a)) / 255;
    int b = ((src >> 16 & 255) * a + (dst >> 16 & 255) * (255 - a)) / 255;
    return rgba(r, g, b, 255);
}

// One pixel: skipped if outside the clip, otherwise mixed in. Letters are drawn with this.
void canvas_blend(int x, int y, uint32_t color, int alpha) {
    if (x < CV.cx || y < CV.cy || x >= CV.cx + CV.cw || y >= CV.cy + CV.ch) return;
    uint32_t *p = &CV.px[y * CV.w + x];
    *p = mix(*p, color, alpha);
}

// A filled rectangle, cut to the clip. A fully opaque colour is copied straight (fast);
// a see-through colour is mixed with what's already there.
void canvas_rect(int x, int y, int w, int h, uint32_t color) {
    int x1 = x < CV.cx ? CV.cx : x, y1 = y < CV.cy ? CV.cy : y;
    int x2 = x + w, y2 = y + h;
    if (x2 > CV.cx + CV.cw) x2 = CV.cx + CV.cw;
    if (y2 > CV.cy + CV.ch) y2 = CV.cy + CV.ch;
    bool solid = (color >> 24) == 255;
    for (int j = y1; j < y2; j++) {
        uint32_t *row = &CV.px[j * CV.w];
        for (int i = x1; i < x2; i++) row[i] = solid ? color : mix(row[i], color, 255);
    }
}

/* a picture (RGBA pixels), stretched to w × h with nearest-neighbour: simple and sharp.
 * Only the part inside the clip is visited, and the sums are 64-bit, so any size is safe. */
// HOW canvas_picture() WORKS: for each target pixel (i, j) inside the clip, pick the source pixel at the
// same relative place (i * sw / w, j * sh / h) and mix it in. j0..j1 and i0..i1 are only the rows and
// columns that fall inside the clip, so nothing outside is visited.
void canvas_picture(const uint32_t *src, int sw, int sh, int x, int y, int w, int h) {
    if (w <= 0 || h <= 0 || sw <= 0 || sh <= 0) return;
    int j0 = CV.cy - y > 0 ? CV.cy - y : 0, j1 = CV.cy + CV.ch - y < h ? CV.cy + CV.ch - y : h;
    int i0 = CV.cx - x > 0 ? CV.cx - x : 0, i1 = CV.cx + CV.cw - x < w ? CV.cx + CV.cw - x : w;
    for (int j = j0; j < j1; j++) {
        const uint32_t *srow = &src[(int64_t) j * sh / h * sw];
        uint32_t *drow = &CV.px[(y + j) * CV.w];
        for (int i = i0; i < i1; i++) drow[x + i] = mix(drow[x + i], srow[(int64_t) i * sw / w], 255);
    }
}
