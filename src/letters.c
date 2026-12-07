/* letters.c: fonts. Loads a TTF with stb_truetype, keeps each letter's little picture once it's been made
 * (the glyph cache), and draws words on the canvas. Words are UTF-8; a letter the font doesn't have is drawn as
 * the font's "missing letter" box.
 */
#include "needle.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

typedef struct {
    unsigned char *bitmap;      /* how dark each pixel is, 0..255 */
    int w, h, xoff, yoff, advance;
    bool other;                 /* this font doesn't have it: the fallback font draws it */
} Glyph;

#define PAGES (0x110000 / 256)
struct Font {
    unsigned char *file;        /* the TTF's bytes (stb_truetype reads them from here) */
    stbtt_fontinfo info;
    float scale;
    int ascent, height;
    Glyph *pages[PAGES];        /* 256 letters per page, made the first time one of them is drawn */
    Font *fallback;             /* asked for letters this font doesn't have (font_fallback) */
};

/* letters f lacks are drawn by other; the letters made so far are forgotten, so they're asked again */
void font_fallback(Font *f, Font *other) {
    f->fallback = other;
    for (int p = 0; p < PAGES; p++) {
        if (!f->pages[p]) continue;
        for (int i = 0; i < 256; i++) free(f->pages[p][i].bitmap);
        free(f->pages[p]); f->pages[p] = NULL;
    }
}
Font *font_fallback_of(Font *f) { return f->fallback; }

/* ------------------------------------------------------------------ loading */
Font *font_load(const char *path, float px) {
    if (!(px >= 1 && px <= 1000)) return NULL;                /* (also catches NaN) */
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    Font *font = calloc(1, sizeof *font);
    font->file = malloc(n > 0 ? n : 1);
    bool ok = n > 0 && fread(font->file, 1, n, f) == (size_t) n;
    fclose(f);
    if (!ok || !stbtt_InitFont(&font->info, font->file, stbtt_GetFontOffsetForIndex(font->file, 0))) {
        free(font->file); free(font); return NULL;
    }
    font->scale = stbtt_ScaleForPixelHeight(&font->info, px);
    int asc, desc, gap;
    stbtt_GetFontVMetrics(&font->info, &asc, &desc, &gap);
    font->ascent = (int) (asc * font->scale + 0.5f);
    font->height = (int) ((asc - desc + gap) * font->scale + 0.5f);
    return font;
}

void font_free(Font *f) {
    if (!f) return;
    for (int p = 0; p < PAGES; p++) {
        if (!f->pages[p]) continue;
        for (int i = 0; i < 256; i++) free(f->pages[p][i].bitmap);
        free(f->pages[p]);
    }
    free(f->file);
    free(f);
}

int font_height(Font *f) { return f->height; }

/* ------------------------------------------------------------------ one letter */
static Glyph *glyph(Font *f, unsigned cp) {
    if (cp >= 0x110000) cp = 0xFFFD;
    Glyph **page = &f->pages[cp >> 8];
    if (!*page) {
        *page = calloc(256, sizeof(Glyph));
        for (int i = 0; i < 256; i++) (*page)[i].advance = -1;     /* -1: not made yet */
    }
    Glyph *g = &(*page)[cp & 255];
    if (g->advance < 0) {
        int adv, lsb;
        int index = stbtt_FindGlyphIndex(&f->info, cp);
        if (index == 0 && f->fallback && cp > 32) g->other = true;
        stbtt_GetGlyphHMetrics(&f->info, index, &adv, &lsb);
        g->advance = (int) (adv * f->scale + 0.5f);
        g->bitmap = stbtt_GetGlyphBitmap(&f->info, f->scale, f->scale, index, &g->w, &g->h, &g->xoff, &g->yoff);
    }
    if (g->other && f->fallback) return glyph(f->fallback, cp);   /* (a chain can't loop: door.c refuses circles) */
    return g;
}

/* read one UTF-8 letter from s; moves s past it */
static unsigned next_letter(const unsigned char **s) {
    const unsigned char *p = *s;
    unsigned cp; int extra;
    if (p[0] < 0x80) { cp = p[0]; extra = 0; }
    else if ((p[0] & 0xE0) == 0xC0) { cp = p[0] & 0x1F; extra = 1; }
    else if ((p[0] & 0xF0) == 0xE0) { cp = p[0] & 0x0F; extra = 2; }
    else if ((p[0] & 0xF8) == 0xF0) { cp = p[0] & 0x07; extra = 3; }
    else { *s = p + 1; return 0xFFFD; }                          /* a broken byte: show it, move on */
    for (int i = 1; i <= extra; i++) {
        if ((p[i] & 0xC0) != 0x80) { *s = p + i; return 0xFFFD; }
        cp = cp << 6 | (p[i] & 0x3F);
    }
    *s = p + extra + 1;
    return cp;
}

/* ------------------------------------------------------------------ words */
int font_text(Font *f, const char *s, int x, int y, uint32_t color) {
    const unsigned char *p = (const unsigned char *) s;
    while (*p) {
        Glyph *g = glyph(f, next_letter(&p));
        int gx = x + g->xoff, gy = y + f->ascent + g->yoff;
        if (g->bitmap && gx + g->w >= CV.cx && gx < CV.cx + CV.cw)   /* skip letters fully outside the clip */
            for (int j = 0; j < g->h; j++)
                for (int i = 0; i < g->w; i++) {
                    int a = g->bitmap[j * g->w + i];
                    if (a) canvas_blend(gx + i, gy + j, color, a);
                }
        x += g->advance;
    }
    return x;
}

int font_width(Font *f, const char *s) {
    const unsigned char *p = (const unsigned char *) s;
    int w = 0;
    while (*p) w += glyph(f, next_letter(&p))->advance;
    return w;
}
