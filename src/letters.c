/* letters.c: fonts. Loads a TTF with stb_truetype, keeps each letter's little picture once it's been made
 * (the glyph cache), and draws words on the canvas. Words are UTF-8; a letter the font doesn't have is drawn as
 * the font's "missing letter" box.
 * Shaping (when built with HarfBuzz): font_shape turns words into the font's own glyphs, joined and placed the way
 * the script needs (Hindi conjuncts, Arabic joining, ligatures), and font_glyphs draws them.
 */
// HOW THIS FILE FITS: door.c lets Lua load fonts (nc.font) and draw/measure words with them.
// Letters end up on the canvas through canvas_blend (canvas.c). stb_truetype (vendor/) does the font reading;
// HarfBuzz (optional) does the joining of letters for scripts that need it.
#include "needle.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#ifdef NEEDLE_HARFBUZZ
#include <hb.h>
#endif

// A Glyph is one letter made ready to draw: its grey-level picture, size, where it sits relative to the pen
// (xoff, yoff), and how far the pen moves after it (advance). advance = -1 means "not made yet".
typedef struct {
    unsigned char *bitmap;      /* how dark each pixel is, 0..255 */
    int w, h, xoff, yoff, advance;
    bool other;                 /* this font doesn't have it: the fallback font draws it */
} Glyph;

// PAGES: every possible Unicode letter (0x110000 of them) split into pages of 256. A page is only made when one
// of its letters is first used, so memory is spent only on letters actually drawn.
#define PAGES (0x110000 / 256)
struct Font {
    unsigned char *file;        /* the TTF's bytes (stb_truetype reads them from here) */
    stbtt_fontinfo info;
    float scale;
    int ascent, height;
    Glyph *pages[PAGES];        /* 256 letters per page, made the first time one of them is drawn */
    Font *fallback;             /* asked for letters this font doesn't have (font_fallback) */
    long file_len;
    Glyph *by_index[256];       /* glyphs by their number in the font (shaping gives numbers, not letters) */
#ifdef NEEDLE_HARFBUZZ
    hb_font_t *hb;              /* made the first time this font shapes */
#endif
};

/* letters f lacks are drawn by other; the letters made so far are forgotten, so they're asked again */
// Sets the "second font" for missing letters. Every page made so far is thrown away, because each letter's
// "draw it with the other font?" answer was decided with the old fallback and may now be wrong.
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
/* Is it a font at all? stb_truetype trusts the file completely, so anything else (a text file, a picture)
   would make it read past the end. This checks the shape before stb sees it: the tag, the table list, every
   table inside the file, and the tables stb needs. (A font damaged inside its tables can still fool it.) */
// be32(): reads a 4-byte number stored "big end first", the way font files store numbers.
// HOW looks_like_font() WORKS: refuse anything under 12 bytes -> if it's a collection ("ttcf"), look at its first
// font -> the first 4 bytes must be one of the three font tags -> the table list must fit in the file ->
// every table must fit in the file -> the tables stb needs (cmap, head, hhea, hmtx, and glyf or CFF) must exist.
// Any "no" means it isn't loaded, so stb never reads past the end of a bad file.
static uint32_t be32(const unsigned char *p) { return (uint32_t) p[0] << 24 | (uint32_t) p[1] << 16 | (uint32_t) p[2] << 8 | p[3]; }
static bool looks_like_font(const unsigned char *d, long n) {
    if (n < 12) return false;
    uint32_t tag = be32(d), at = 0;
    if (tag == 0x74746366) {                                   /* "ttcf": a collection: check its first font */
        if (n < 16) return false;
        at = be32(d + 12);
        if (at > (uint32_t) n - 12) return false;
        tag = be32(d + at);
    }
    if (tag != 0x00010000 && tag != 0x74727565 && tag != 0x4f54544f) return false;   /* 1.0, "true", "OTTO" */
    unsigned tables = (unsigned) (d[at + 4] << 8 | d[at + 5]);
    if (tables == 0 || (uint64_t) at + 12 + (uint64_t) tables * 16 > (uint64_t) n) return false;
    bool cmap = false, head = false, hhea = false, hmtx = false, outlines = false;
    for (unsigned i = 0; i < tables; i++) {
        const unsigned char *e = d + at + 12 + i * 16;
        uint64_t off = be32(e + 8), len = be32(e + 12);
        if (off + len > (uint64_t) n) return false;
        if (!memcmp(e, "cmap", 4)) cmap = true;
        if (!memcmp(e, "head", 4)) head = len >= 54;
        if (!memcmp(e, "hhea", 4)) hhea = len >= 36;
        if (!memcmp(e, "hmtx", 4)) hmtx = true;
        if (!memcmp(e, "glyf", 4) || !memcmp(e, "CFF ", 4)) outlines = true;
    }
    return cmap && head && hhea && hmtx && outlines;
}

/* stb_truetype also trusts what's inside the tables (glyph offsets, outlines, the character map), so a damaged
   or hostile font could still make it read out of bounds once drawn. So a new font is first tried in a child
   process: every character's glyph looked up, every glyph's outline read and drawn small. If the child crashes
   (or takes over 5 s), the font is refused and Needle goes on. Each font is tried once per run (by its bytes). */
// tried_ok[]: fingerprints of fonts that already passed the test below, so each is tested only once.
// fnv(): a quick fingerprint of the file's bytes (FNV-1a hash).
static uint64_t tried_ok[64];
static int tried_n = 0;
static uint64_t fnv(const unsigned char *d, long n) {
    uint64_t h = 1469598103934665603ULL;
    for (long i = 0; i < n; i++) { h ^= d[i]; h *= 1099511628211ULL; }
    return h;
}
// HOW survives() WORKS: already passed? yes -> fork a copy of Needle -> the copy (with a 5 s alarm) looks up every
// letter up to 0x30000 and draws every glyph small; any strange answer -> exit 1; a crash or the alarm also
// ends it -> Needle waits for the copy -> only a clean exit 0 counts as "safe", and its fingerprint is kept.
// Needle waits here, so loading a big font can pause it (up to 5 s).
static bool survives(const unsigned char *d, long n) {
    uint64_t h = fnv(d, n) ^ (uint64_t) n;
    for (int i = 0; i < tried_n; i++) if (tried_ok[i] == h) return true;
    pid_t pid = fork();
    if (pid < 0) return false;
    if (pid == 0) {                                            /* the child: try everything, then just exit */
        alarm(5);
        stbtt_fontinfo info;
        if (!stbtt_InitFont(&info, d, stbtt_GetFontOffsetForIndex(d, 0))) _exit(1);
        int glyphs = info.numGlyphs;
        for (int cp = 0; cp < 0x30000; cp++) {
            int g = stbtt_FindGlyphIndex(&info, cp);
            if (g < 0 || g > glyphs) _exit(1);
        }
        float scale = stbtt_ScaleForPixelHeight(&info, 24);
        unsigned char *buf = malloc(512 * 512);
        if (!buf) _exit(1);
        for (int g = 0; g < glyphs; g++) {
            int adv, lsb, x0, y0, x1, y1;
            stbtt_GetGlyphHMetrics(&info, g, &adv, &lsb);
            stbtt_vertex *v;
            int nv = stbtt_GetGlyphShape(&info, g, &v);
            if (nv > 0) stbtt_FreeShape(&info, v);
            stbtt_GetGlyphBitmapBox(&info, g, scale, scale, &x0, &y0, &x1, &y1);
            int w = x1 - x0, h2 = y1 - y0;
            if (w < 0 || h2 < 0 || w > 512 || h2 > 512) _exit(1);  /* (a 24 px letter is never that big) */
            stbtt_MakeGlyphBitmap(&info, buf, w, h2, 512, scale, scale, g);
        }
        _exit(0);
    }
    int status = 0;
    if (waitpid(pid, &status, 0) != pid) return false;
    bool ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    if (ok) tried_ok[tried_n++ % 64] = h, tried_n = tried_n > 64 ? 64 : tried_n;
    return ok;
}

// HOW font_load() WORKS: refuse silly sizes (under 1 or over 1000 px, or not a number) -> read the whole file ->
// check it (looks_like_font, then survives, then stb's own start-up); any failure frees everything, returns NULL ->
// work out the scale for the asked pixel size, the ascent (top of line to the baseline) and the line height.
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
    font->file_len = n;
    fclose(f);
    if (!ok || !looks_like_font(font->file, n) || !survives(font->file, n) || !stbtt_InitFont(&font->info, font->file, stbtt_GetFontOffsetForIndex(font->file, 0))) {
        free(font->file); free(font); return NULL;
    }
    font->scale = stbtt_ScaleForPixelHeight(&font->info, px);
    int asc, desc, gap;
    stbtt_GetFontVMetrics(&font->info, &asc, &desc, &gap);
    font->ascent = (int) (asc * font->scale + 0.5f);
    font->height = (int) ((asc - desc + gap) * font->scale + 0.5f);
    return font;
}

// Frees everything a font made: the glyphs by number, the HarfBuzz font, the glyphs by letter, the file.
void font_free(Font *f) {
    if (!f) return;
    for (int p = 0; p < 256; p++) {
        if (!f->by_index[p]) continue;
        for (int i = 0; i < 256; i++) free(f->by_index[p][i].bitmap);
        free(f->by_index[p]);
    }
#ifdef NEEDLE_HARFBUZZ
    if (f->hb) hb_font_destroy(f->hb);
#endif
    for (int p = 0; p < PAGES; p++) {
        if (!f->pages[p]) continue;
        for (int i = 0; i < 256; i++) free(f->pages[p][i].bitmap);
        free(f->pages[p]);
    }
    free(f->file);
    free(f);
}

int font_height(Font *f) { return f->height; }
int font_ascent(Font *f) { return f->ascent; }

/* ------------------------------------------------------------------ one letter */
// HOW glyph() WORKS: impossible letters become the "replacement" letter (U+FFFD) -> find its page (make it if
// needed) -> if the letter isn't made yet: find it in the font; if the font lacks it (index 0), there's a
// fallback, and it isn't a space/control letter, mark it "other"; then measure it and make its picture.
// -> if marked "other", ask the fallback font for it instead (which can itself pass it on).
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
// HOW next_letter() WORKS (UTF-8): the first byte says how many bytes the letter has: under 0x80 = 1,
// 110xxxxx = 2, 1110xxxx = 3, 11110xxx = 4. Each following byte must look like 10xxxxxx and adds 6 bits.
// A byte that breaks these rules gives U+FFFD (shown as a box) and reading goes on after it, never crashing.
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
// Draws a line of words starting at (x, y), y being the top of the line. For each letter: find its glyph,
// place it (ascent moves it down to the baseline), skip it if fully left/right of the clip, else blend each
// pixel by how dark it is. Returns where the pen ended, so the next words can continue from there.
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

// How wide the words would be: the sum of every letter's advance. Must match font_text, or the cursor drifts.
int font_width(Font *f, const char *s) {
    const unsigned char *p = (const unsigned char *) s;
    int w = 0;
    while (*p) w += glyph(f, next_letter(&p))->advance;
    return w;
}

/* ------------------------------------------------------------------ shaping */
// Like glyph(), but by the glyph's number inside the font (what shaping gives), with no fallback.
// Numbers over 65535 become 0 (the "missing" glyph), because only 256 pages of 256 are kept.
static Glyph *glyph_by_index(Font *f, unsigned index) {
    if (index > 65535) index = 0;
    Glyph **page = &f->by_index[index >> 8];
    if (!*page) {
        *page = calloc(256, sizeof(Glyph));
        for (int i = 0; i < 256; i++) (*page)[i].advance = -1;
    }
    Glyph *g = &(*page)[index & 255];
    if (g->advance < 0) {
        int adv, lsb;
        stbtt_GetGlyphHMetrics(&f->info, (int) index, &adv, &lsb);
        g->advance = (int) (adv * f->scale + 0.5f);
        g->bitmap = stbtt_GetGlyphBitmap(&f->info, f->scale, f->scale, (int) index, &g->w, &g->h, &g->xoff, &g->yoff);
    }
    return g;
}

/* draw glyphs by their numbers, each at (x + gx[i], y + gy[i]); y is the top of the line, as for font_text */
// Draws already-shaped glyphs, each at its own offset (gx, gy) from (x, y). Same pixel loop as font_text.
void font_glyphs(Font *f, const unsigned *index, const int *gx, const int *gy, int n, int x, int y, uint32_t color) {
    for (int k = 0; k < n; k++) {
        Glyph *g = glyph_by_index(f, index[k]);
        int ox = x + gx[k] + g->xoff, oy = y + gy[k] + f->ascent + g->yoff;
        if (!g->bitmap || ox + g->w < CV.cx || ox >= CV.cx + CV.cw) continue;
        for (int j = 0; j < g->h; j++)
            for (int i = 0; i < g->w; i++) {
                int a = g->bitmap[j * g->w + i];
                if (a) canvas_blend(ox + i, oy + j, color, a);
            }
    }
}

// True only if Needle was built with HarfBuzz (the Makefile decides, with NEEDLE_HARFBUZZ).
bool font_can_shape(void) {
#ifdef NEEDLE_HARFBUZZ
    return true;
#else
    return false;
#endif
}

#ifdef NEEDLE_HARFBUZZ
/* words → glyphs. Each: its number, the byte it came from (cluster, 0-based), where it goes (x, y from the
 * start, in pixels) and how far it moves the pen. direction/script/language may be NULL: then guessed. */
// HOW font_shape() WORKS: make HarfBuzz's view of the font the first time -> put the words in a buffer -> set the
// direction/script/language if given, guess the rest -> shape -> for every glyph out: its number, which byte it
// came from, where to draw it (pen + offset, scaled from font units to pixels), how far it moves the pen.
// y goes down on screen but up in fonts, so y numbers are flipped (the minus signs).
// The caller must free *out.
int font_shape(Font *f, const char *text, const char *direction, const char *script, const char *language, Shaped **out) {
    if (!f->hb) {
        hb_blob_t *blob = hb_blob_create((const char *) f->file, (unsigned) f->file_len, HB_MEMORY_MODE_READONLY, NULL, NULL);
        hb_face_t *face = hb_face_create(blob, 0);
        f->hb = hb_font_create(face);                  /* in font units; f->scale turns them into pixels */
        hb_face_destroy(face);
        hb_blob_destroy(blob);
    }
    hb_buffer_t *buf = hb_buffer_create();
    hb_buffer_add_utf8(buf, text, -1, 0, -1);
    if (direction) hb_buffer_set_direction(buf, hb_direction_from_string(direction, -1));
    if (script) hb_buffer_set_script(buf, hb_script_from_string(script, -1));
    if (language) hb_buffer_set_language(buf, hb_language_from_string(language, -1));
    hb_buffer_guess_segment_properties(buf);
    hb_shape(f->hb, buf, NULL, 0);
    unsigned n;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &n);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, &n);
    Shaped *s = calloc(n ? n : 1, sizeof *s);
    float pen_x = 0, pen_y = 0;
    for (unsigned i = 0; i < n; i++) {
        s[i].index = info[i].codepoint;                /* (after shaping, "codepoint" is the glyph's number) */
        s[i].cluster = (int) info[i].cluster;
        s[i].x = pen_x + pos[i].x_offset * f->scale;
        s[i].y = pen_y - pos[i].y_offset * f->scale;
        s[i].advance = pos[i].x_advance * f->scale;
        pen_x += pos[i].x_advance * f->scale;
        pen_y -= pos[i].y_advance * f->scale;
    }
    hb_buffer_destroy(buf);
    *out = s;
    return (int) n;
}
#else
// Without HarfBuzz: nothing to shape, -1 tells Lua "shaping isn't available".
int font_shape(Font *f, const char *text, const char *direction, const char *script, const char *language, Shaped **out) {
    *out = NULL;
    return -1;
}
#endif
