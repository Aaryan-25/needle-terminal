/* terminal.c: your shell in a Needle panel, in C. Needle starts it (extension.txt: `run: ./terminal`; `make`
 * builds it) and they talk in lines of words (docs/EXTENSIONS.md, "Program extensions and the bridge").
 *
 * How it works, in four parts:
 *   1. the shell runs on a pty (a pretend terminal) that this program holds;
 *   2. what the shell writes is read here, letter by letter, into a grid of cells: letters, colours, cursor
 *      (part "THE SCREEN" keeps the grid, part "READING THE SHELL" understands the escape codes);
 *   3. the grid is drawn on a panel as `rect` and `text` ops (one row at a time, runs of the same colours);
 *   4. keys and typed letters from the panel become the bytes a terminal sends, and go to the pty.
 *
 * The parts, top to bottom:
 *   TALKING TO NEEDLE     the bridge's lines: send, read, call (ask and wait for the reply)
 *   SETTINGS              shell, height, scrollback, colours (asked once, forgotten when one changes)
 *   THE SCREEN            the grid, scrollback, the other screen (full-screen programs), scrolling, erasing
 *   READING THE SHELL     UTF-8 and the escape codes: cursor moves, colours, clearing, modes
 *   DRAWING               the grid as ops; the cursor; the "lines back" note; picking with the mouse
 *   KEYS                  keys → the bytes a terminal sends
 *   THE SHELL             starting it, its size, reading it, its end
 *   COMMANDS              toggle, full, hide, new
 *   THE LOOP              waits for Needle, the shell and the next frame
 *
 * Not here (on purpose, for now): mouse reporting to programs, underline and italics drawn, the rare codes.
 * `./terminal --feed COLS ROWS < bytes` runs part 2 alone and prints the screen: for tests (tests/terminal_screen.lua). */
// HOW THIS FILE FITS: a separate program (built by `make`). The bridge (extensions/bridge/init.lua) starts it,
// because extension.txt says kind: program. It never touches Needle's memory: it only reads lines on its input
// (stdin) and writes lines on its output (stdout), as described in the bridge. It has NO wall (wall: no) because
// your shell must be able to do everything you can.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <math.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wchar.h>

#define PAD 4                       /* pixels around the letters */
static const char PANEL[] = "terminal";    /* the panel at the bottom */
static const char FULL[] = "full";         /* the view over the whole window */

static char NAME[64] = "terminal";       /* this extension's name (NEEDLE_EXTENSION) */

// now(): seconds from a clock that only goes forward.
static double now(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

/* a growing string */
// Buf: text that grows as needed. buf_add() doubles the room when full and always keeps a 0 at the end.
// buf_fmt(): like printf into the Buf (at most 511 letters at a time).
typedef struct { char *s; size_t n, cap; } Buf;
static void buf_add(Buf *b, const char *s, size_t n) {
    if (b->n + n + 1 > b->cap) {
        b->cap = (b->n + n + 1) * 2;
        b->s = realloc(b->s, b->cap);
    }
    memcpy(b->s + b->n, s, n); b->n += n; b->s[b->n] = 0;
}
static void buf_str(Buf *b, const char *s) { buf_add(b, s, strlen(s)); }
static void buf_fmt(Buf *b, const char *fmt, ...) {
    char tmp[512]; va_list ap; va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof tmp, fmt, ap); va_end(ap);
    if (n > 0) buf_add(b, tmp, (size_t) n < sizeof tmp ? (size_t) n : sizeof tmp - 1);
}
/* a codepoint as UTF-8 */
// utf8(): writes one letter number as 1-4 UTF-8 bytes (the more bits it needs, the more bytes), returns how many.
static int utf8(uint32_t c, char *out) {
    if (c < 0x80) { out[0] = c; return 1; }
    if (c < 0x800) { out[0] = 0xc0 | c >> 6; out[1] = 0x80 | (c & 63); return 2; }
    if (c < 0x10000) { out[0] = 0xe0 | c >> 12; out[1] = 0x80 | (c >> 6 & 63); out[2] = 0x80 | (c & 63); return 3; }
    out[0] = 0xf0 | c >> 18; out[1] = 0x80 | (c >> 12 & 63); out[2] = 0x80 | (c >> 6 & 63); out[3] = 0x80 | (c & 63);
    return 4;
}

/* ================================================================== TALKING TO NEEDLE */
/* Words in a line are split by TABs; inside a word a tab is \t, a line break \n, a backslash \\. */
// word_add(): adds a word, escaped the bridge's way (\\ \t \n). out_line(): adds the line break and writes the
// whole line to Needle, retrying if the pipe is busy; if Needle is gone, this program exits.
// send(): builds one line from its words (the list ends with NULL) and writes it.
static void word_add(Buf *b, const char *w) {
    for (; *w; w++) {
        if (*w == '\\') buf_add(b, "\\\\", 2);
        else if (*w == '\t') buf_add(b, "\\t", 2);
        else if (*w == '\n') buf_add(b, "\\n", 2);
        else buf_add(b, w, 1);
    }
}
static void out_line(Buf *b) {           /* write a whole line to Needle */
    buf_add(b, "\n", 1);
    size_t off = 0;
    while (off < b->n) {
        ssize_t k = write(1, b->s + off, b->n - off);
        if (k < 0) { if (errno == EINTR || errno == EAGAIN) { poll(NULL, 0, 1); continue; } exit(0); }
        off += k;
    }
    b->n = 0;
}
/* send words (NULL ends them) */
static void send(const char *first, ...) {
    static Buf b;
    b.n = 0; word_add(&b, first);
    va_list ap; va_start(ap, first);
    for (const char *w; (w = va_arg(ap, const char *));) { buf_add(&b, "\t", 1); word_add(&b, w); }
    va_end(ap);
    out_line(&b);
}

// Line: one line from Needle, split into words. inbuf: bytes read but not yet a whole line.
// queue: lines that arrived while waiting for a reply; they are handled later, in order.
typedef struct { char **w; int n; } Line;
static Buf inbuf;                        /* bytes from Needle not yet made into lines */
static Line *queue; static int nqueue, capqueue;   /* lines heard while waiting for a reply */

// split(): cuts the line at each tab and unescapes each word IN PLACE (the words point into the same memory,
// so line_free frees the first word's memory, which is the whole line).
static Line split(char *s) {             /* one line → its words (unescaped, in place) */
    Line l = { 0 };
    int cap = 8; l.w = malloc(cap * sizeof *l.w);
    char *start = s;
    for (char *p = s;; p++) {
        if (*p == '\t' || *p == 0) {
            bool end = *p == 0; *p = 0;
            char *o = start;                       /* unescape */
            for (char *i = start; *i; i++) {
                if (*i == '\\' && i[1]) { i++; *o++ = *i == 't' ? '\t' : *i == 'n' ? '\n' : *i; }
                else *o++ = *i;
            }
            *o = 0;
            if (l.n == cap) l.w = realloc(l.w, (cap *= 2) * sizeof *l.w);
            l.w[l.n++] = start;
            if (end) break;
            start = p + 1;
        }
    }
    return l;
}
/* the next whole line from what's been read, or false */
// next_line(): if inbuf holds a whole line, copy it out, remove it from inbuf, and split it.
// read_needle(): reads what Needle sent (waiting first if asked); false means Needle closed the pipe.
static bool next_line(Line *out) {
    char *nl = inbuf.s ? memchr(inbuf.s, '\n', inbuf.n) : NULL;
    if (!nl) return false;
    size_t len = nl - inbuf.s;
    char *copy = malloc(len + 1); memcpy(copy, inbuf.s, len); copy[len] = 0;
    memmove(inbuf.s, nl + 1, inbuf.n - len - 1); inbuf.n -= len + 1;
    *out = split(copy);
    return true;
}
static void line_free(Line *l) { if (l->n) free(l->w[0]); free(l->w); l->w = NULL; l->n = 0; }
/* read what Needle sent; false when Needle has gone */
static bool read_needle(bool wait) {
    if (wait) { struct pollfd p = { 0, POLLIN, 0 }; while (poll(&p, 1, -1) < 0 && errno == EINTR) {} }
    char tmp[65536];
    ssize_t k = read(0, tmp, sizeof tmp);
    if (k == 0) return false;
    if (k < 0) return errno == EAGAIN || errno == EINTR;
    buf_add(&inbuf, tmp, k);
    return true;
}

/* Ask Needle something and wait: the words after "ok", or NULL (refused). The answer lasts until the next call. */
// HOW call() WORKS: send "call <id> <what> <args>", with a new id each time; then read lines until the one
// "reply <id> ..." arrives. Other lines meanwhile are queued, not lost. "ok" -> the words after it; else NULL.
// The answer lives in `reply` and is only valid until the next call (it is freed then).
static Line reply;
static char **call(int *n, const char *what, ...) {
    static int ids;
    char id[32]; snprintf(id, sizeof id, "c%d", ++ids);
    static Buf b; b.n = 0;
    buf_str(&b, "call\t"); word_add(&b, id); buf_add(&b, "\t", 1); word_add(&b, what);
    va_list ap; va_start(ap, what);
    for (const char *w; (w = va_arg(ap, const char *));) { buf_add(&b, "\t", 1); word_add(&b, w); }
    va_end(ap);
    out_line(&b);
    line_free(&reply);
    for (;;) {
        Line l;
        while (next_line(&l)) {
            if (l.n >= 3 && !strcmp(l.w[0], "reply") && !strcmp(l.w[1], id)) {
                reply = l;
                if (strcmp(l.w[2], "ok")) { if (n) *n = 0; return NULL; }
                if (n) *n = l.n - 3;
                return l.w + 3;
            }
            if (nqueue == capqueue) queue = realloc(queue, (capqueue = capqueue * 2 + 8) * sizeof *queue);
            queue[nqueue++] = l;                   /* not ours: its turn comes later */
        }
        if (!read_needle(true)) exit(0);
    }
}
static void say(const char *words) { send("say", words, NULL); }

/* ================================================================== SETTINGS */
// SETTINGS: each is asked from Needle the first time it is needed and kept in conf[]; when Needle says a setting
// changed, forget_setting() drops the kept value so the next use asks again. In --feed mode nothing is asked.
static const char *DEFAULTS[][2] = {
    { "shell", "" }, { "height", "280" }, { "scrollback", "5000" },
    { "foreground", "#d8d8d8" }, { "background", "#101014" }, { "cursor", "#e8c060" },
};
#define NSET (int) (sizeof DEFAULTS / sizeof *DEFAULTS)
static char *conf[NSET];
static bool feeding;                     /* --feed: no Needle to ask */

static const char *setting(const char *name) {
    for (int i = 0; i < NSET; i++) if (!strcmp(DEFAULTS[i][0], name)) {
        if (!conf[i]) {
            const char *v = NULL;
            if (!feeding) {
                char full[128]; snprintf(full, sizeof full, "%s.%s", NAME, name);
                int n; char **r = call(&n, "setting", full, NULL);
                if (r && n > 0 && r[0][0]) v = r[0];
            }
            conf[i] = strdup(v ? v : DEFAULTS[i][1]);
        }
        return conf[i];
    }
    return "";
}
static void forget_setting(const char *name) {
    const char *dot = strrchr(name, '.'); if (dot) name = dot + 1;
    for (int i = 0; i < NSET; i++) if (!strcmp(DEFAULTS[i][0], name)) { free(conf[i]); conf[i] = NULL; }
}

/* ================================================================== THE SCREEN */
// HOW A COLOUR IS STORED in 32 bits: 0 = "the default"; top byte 0x01 + a number 0-15 = one of the 16 named
// colours; top byte 0x02 + 24 bits = an exact red-green-blue colour.
/* A cell: a letter and its look. A colour is 0 (the default), an index (one of the 16 named colours), or RGB. */
#define C_DEF 0u
#define C_IDX 0x01000000u
#define C_RGB 0x02000000u
#define AT_BOLD 1
#define AT_REV 2
#define AT_WIDE2 4                       /* the second half of a wide letter (drawn by the first half) */
typedef struct { uint32_t ch, fg, bg; uint8_t at; } Cell;
typedef struct { Cell *c; int cols; } Row;   /* a row kept in the scrollback */

typedef struct { int x, y; bool wrapnext, origin; Cell pen; int cs[2], gl; } Saved;

// T = the whole terminal screen state. The main screen and the "alt" screen (full-screen programs use it) are
// each cols x rows cells; buf points at the one shown. The scrollback is a RING: hist_start is where the oldest
// row sits, and it wraps around, so adding a row when full only overwrites the oldest one (no shifting).
static struct {
    int cols, rows;
    Cell *main, *alt, *buf;              /* buf: the screen shown (main, or alt while a full-screen program runs) */
    bool in_alt;
    int x, y;                            /* the cursor */
    bool wrapnext;                       /* the last letter filled the row: the next one goes on the next row */
    Cell pen;                            /* the look new letters get */
    int top, bot;                        /* the scrolling region's first and last row */
    bool app_keys, autowrap, cursor_on, paste, insert, origin;
    int cs[2], gl;                       /* G0 and G1: 0 plain, 1 DEC line drawing; gl: which is in use */
    Saved saved, saved_alt;              /* ESC 7 / CSI s, and the one 1049 keeps */
    uint8_t *tabs;
    Row *hist; int hist_max, hist_len, hist_start;   /* the scrollback, a ring */
} T;

// blank(): an empty cell keeping the current background (that's how terminals erase). row(y): the cells of row y.
static Cell blank(void) { return (Cell) { ' ', C_DEF, T.pen.bg, 0 }; }   /* erasing keeps the background */
static Cell *row(int y) { return T.buf + (size_t) y * T.cols; }

// hist_push(): copy a row into the scrollback; when full, free the oldest and put it in its place.
// hist_at(i): the i-th row, 0 = oldest. hist_clear(): free all.
static void hist_push(const Cell *c, int cols) {
    if (T.hist_max <= 0) return;
    Row r = { malloc(sizeof(Cell) * cols), cols };
    memcpy(r.c, c, sizeof(Cell) * cols);
    if (T.hist_len < T.hist_max) T.hist[(T.hist_start + T.hist_len++) % T.hist_max] = r;
    else { free(T.hist[T.hist_start].c); T.hist[T.hist_start] = r; T.hist_start = (T.hist_start + 1) % T.hist_max; }
}
static Row *hist_at(int i) { return &T.hist[(T.hist_start + i) % T.hist_max]; }   /* 0 = the oldest */
static void hist_clear(void) {
    for (int i = 0; i < T.hist_len; i++) free(hist_at(i)->c);
    T.hist_len = T.hist_start = 0;
}
// hist_resize(): a new scrollback size: copies over the NEWEST rows that fit, frees the rest.
static void hist_resize(int max) {        /* a new scrollback length: the newest rows stay */
    if (max < 0) max = 0;
    Row *h = calloc(max ? max : 1, sizeof *h);
    int keep = T.hist_len < max ? T.hist_len : max, n = 0;
    for (int i = 0; i < T.hist_len; i++) {
        Row *r = hist_at(i);
        if (i >= T.hist_len - keep) h[n++] = *r; else free(r->c);
    }
    free(T.hist); T.hist = h; T.hist_max = max; T.hist_len = n; T.hist_start = 0;
}

static void clear_cells(Cell *c, int n) { Cell b = blank(); for (int i = 0; i < n; i++) c[i] = b; }

// reset_tabs(): a tab stop every 8 columns.
// screen_reset(): everything back to the start: plain colours, cursor top-left, whole-screen scroll region, modes
// off, both screens cleared. screen_init(): makes the two screens and the scrollback, then resets.
static void reset_tabs(void) {
    free(T.tabs); T.tabs = calloc(T.cols, 1);
    for (int i = 8; i < T.cols; i += 8) T.tabs[i] = 1;
}

static void screen_reset(void) {          /* ESC c, and the start */
    T.pen = (Cell) { ' ', C_DEF, C_DEF, 0 };
    T.x = T.y = 0; T.wrapnext = false;
    T.top = 0; T.bot = T.rows - 1;
    T.app_keys = T.paste = T.insert = T.origin = false; T.autowrap = T.cursor_on = true;
    T.cs[0] = T.cs[1] = 0; T.gl = 0;
    T.buf = T.main; T.in_alt = false;
    clear_cells(T.main, T.cols * T.rows); clear_cells(T.alt, T.cols * T.rows);
    T.saved = T.saved_alt = (Saved) { 0, 0, false, false, T.pen, { 0, 0 }, 0 };
    reset_tabs();
}

static void screen_init(int cols, int rows, int scrollback) {
    T.cols = cols; T.rows = rows;
    T.main = malloc(sizeof(Cell) * cols * rows); T.alt = malloc(sizeof(Cell) * cols * rows);
    hist_resize(scrollback);
    screen_reset();
}

/* scroll the region up by n: its top rows go (into the scrollback, when the region is the whole main screen) */
// scroll_up(n): the rows of the scroll region move up n; the top rows are pushed into the scrollback only if the
// region starts at the top of the MAIN screen (a full-screen program's scrolling isn't history); new blank rows at
// the bottom. scroll_down(n): the opposite, nothing saved.
static void scroll_up(int n) {
    int h = T.bot - T.top + 1;
    if (n > h) n = h;
    if (n <= 0) return;
    if (T.top == 0 && !T.in_alt) for (int i = 0; i < n; i++) hist_push(row(i), T.cols);
    memmove(row(T.top), row(T.top + n), sizeof(Cell) * T.cols * (h - n));
    clear_cells(row(T.bot - n + 1), T.cols * n);
}
static void scroll_down(int n) {
    int h = T.bot - T.top + 1;
    if (n > h) n = h;
    if (n <= 0) return;
    memmove(row(T.top + n), row(T.top), sizeof(Cell) * T.cols * (h - n));
    clear_cells(row(T.top), T.cols * n);
}

// go(): move the cursor, never outside the screen. go_in_region(): if the cursor is inside the scroll region,
// up/down moves stop at the region's edges.
// index_down(): line feed: at the region's bottom, scroll; else one row down. index_up(): the reverse.
static void go(int x, int y) {            /* move the cursor, kept on the screen */
    T.wrapnext = false;
    T.x = x < 0 ? 0 : x >= T.cols ? T.cols - 1 : x;
    T.y = y < 0 ? 0 : y >= T.rows ? T.rows - 1 : y;
}
static void go_in_region(int x, int y) {  /* a move that stops at the region's edges when the cursor is inside it */
    if (T.y >= T.top && T.y <= T.bot) { if (y < T.top) y = T.top; if (y > T.bot) y = T.bot; }
    go(x, y);
}

static void index_down(void) { T.wrapnext = false; if (T.y == T.bot) scroll_up(1); else if (T.y < T.rows - 1) T.y++; }
static void index_up(void) { T.wrapnext = false; if (T.y == T.top) scroll_down(1); else if (T.y > 0) T.y--; }

/* the DEC line-drawing letters (ESC ( 0): what `j` .. `x` become */
// dec_graphics(): the old "line drawing" letters: when that set is on, j..x etc. become box corners and lines.
static uint32_t dec_graphics(uint32_t c) {
    static const uint16_t map[] = {      /* 0x5f .. 0x7e */
        0x00a0, 0x25c6, 0x2592, 0x2409, 0x240c, 0x240d, 0x240a, 0x00b0, 0x00b1, 0x2424, 0x240b, 0x2518, 0x2510,
        0x250c, 0x2514, 0x253c, 0x23ba, 0x23bb, 0x2500, 0x23bc, 0x23bd, 0x251c, 0x2524, 0x2534, 0x252c, 0x2502,
        0x2264, 0x2265, 0x03c0, 0x2260, 0x00a3, 0x00b7 };
    return c >= 0x5f && c <= 0x7e ? map[c - 0x5f] : c;
}

/* a letter at the cursor */
// HOW put() WORKS (a letter arrives): line-drawing set? translate -> how many columns wide (0 = an accent that joins
// the letter before: skipped) -> if the last letter filled the row, wrap first -> a 2-wide letter at the last
// column wraps (or is dropped without autowrap) -> in insert mode, push the rest of the row right -> if it
// overwrites half of a wide letter, blank the other half -> write it (a 2-wide letter also marks the next cell
// as its second half) -> move the cursor; at the end of a row, stay and remember to wrap next time.
static void put(uint32_t c) {
    if (T.cs[T.gl] == 1) c = dec_graphics(c);
    int w = wcwidth((wchar_t) c);
    if (w == 0) return;                  /* marks that join the letter before: left out */
    if (w < 0) w = 1;
    if (T.wrapnext && T.autowrap) { T.x = 0; index_down(); }
    T.wrapnext = false;
    if (w == 2 && T.x == T.cols - 1) {    /* a wide letter doesn't fit on this row */
        if (!T.autowrap) return;
        row(T.y)[T.x] = blank(); T.x = 0; index_down();
    }
    if (w > T.cols) return;
    Cell *r = row(T.y);
    if (T.insert) memmove(r + T.x + w, r + T.x, sizeof(Cell) * (T.cols - T.x - w));
    if (r[T.x].at & AT_WIDE2 && T.x > 0) r[T.x - 1] = blank();             /* half of a wide letter left behind */
    if (T.x + w < T.cols && r[T.x + w].at & AT_WIDE2) r[T.x + w] = blank();
    r[T.x] = (Cell) { c, T.pen.fg, T.pen.bg, T.pen.at };
    if (w == 2) r[T.x + 1] = (Cell) { ' ', T.pen.fg, T.pen.bg, T.pen.at | AT_WIDE2 };
    if (T.x + w >= T.cols) { T.x = T.cols - 1; T.wrapnext = true; }
    else T.x += w;
}

/* the size changes: fewer rows push the top ones into the scrollback only as far as needed to keep the cursor
 * on screen (the rest come off the bottom); no rewrapping of long lines */
// HOW screen_resize() WORKS: when getting shorter, the top rows go into the scrollback only as far as needed to keep
// the cursor on screen. Both screens are copied into new blank ones (cut on the right if narrower). Scroll region
// and tabs are reset. Long lines are NOT re-wrapped.
static void screen_resize(int cols, int rows) {
    if (cols == T.cols && rows == T.rows) return;
    int cut = rows < T.rows && T.y > rows - 1 ? T.y - (rows - 1) : 0;
    if (!T.in_alt) for (int i = 0; i < cut; i++) hist_push(T.main + (size_t) i * T.cols, T.cols);
    Cell *bufs[2] = { T.main, T.alt };
    for (int b = 0; b < 2; b++) {
        int bcut = (b == 0) == !T.in_alt ? cut : 0;
        Cell *n = malloc(sizeof(Cell) * cols * rows);
        Cell bl = { ' ', C_DEF, C_DEF, 0 };
        for (int i = 0; i < cols * rows; i++) n[i] = bl;
        for (int y = 0; y < rows && y + bcut < T.rows; y++)
            memcpy(n + (size_t) y * cols, bufs[b] + (size_t) (y + bcut) * T.cols, sizeof(Cell) * (cols < T.cols ? cols : T.cols));
        free(bufs[b]); bufs[b] = n;
    }
    T.main = bufs[0]; T.alt = bufs[1]; T.buf = T.in_alt ? T.alt : T.main;
    T.y -= cut;
    T.cols = cols; T.rows = rows;
    T.top = 0; T.bot = rows - 1;
    go(T.x, T.y);
    reset_tabs();
}

// erase_display(how): 0 = cursor to the end of the screen, 1 = start to the cursor, 2 = all, 3 = all + scrollback.
// erase_line(how): the same, within the cursor's row.
static void erase_display(int how) {
    if (how == 0) { clear_cells(row(T.y) + T.x, T.cols - T.x); if (T.y + 1 < T.rows) clear_cells(row(T.y + 1), T.cols * (T.rows - T.y - 1)); }
    else if (how == 1) { clear_cells(row(0), T.cols * T.y); clear_cells(row(T.y), T.x + 1); }
    else if (how == 2) clear_cells(row(0), T.cols * T.rows);
    else if (how == 3) { clear_cells(row(0), T.cols * T.rows); hist_clear(); }
}
static void erase_line(int how) {
    if (how == 0) clear_cells(row(T.y) + T.x, T.cols - T.x);
    else if (how == 1) clear_cells(row(T.y), T.x + 1);
    else clear_cells(row(T.y), T.cols);
}

// save/restore_cursor(): position, wrap state, origin mode, colours and letter sets (ESC 7 / ESC 8).
static void save_cursor(Saved *s) { *s = (Saved) { T.x, T.y, T.wrapnext, T.origin, T.pen, { T.cs[0], T.cs[1] }, T.gl }; }
static void restore_cursor(Saved *s) {
    go(s->x, s->y); T.wrapnext = s->wrapnext; T.origin = s->origin; T.pen = s->pen;
    T.cs[0] = s->cs[0]; T.cs[1] = s->cs[1]; T.gl = s->gl;
}

/* full-screen programs (less, htop, menus) draw on the other screen, and leave yours as it was */
// enter_alt()/leave_alt(): switch to the other screen (cleared on the way in) and back. With keep_cursor (mode 1049)
// the cursor is saved on entry and restored on leaving, so your prompt is where it was.
static void enter_alt(bool keep_cursor) {
    if (T.in_alt) return;
    if (keep_cursor) save_cursor(&T.saved_alt);
    T.in_alt = true; T.buf = T.alt;
    clear_cells(T.alt, T.cols * T.rows);
}
static void leave_alt(bool keep_cursor) {
    if (!T.in_alt) return;
    T.in_alt = false; T.buf = T.main;
    if (keep_cursor) restore_cursor(&T.saved_alt);
}

/* ================================================================== READING THE SHELL */
// HOW READING WORKS: the shell's bytes go through a small "state machine". `state` says what is being read:
// GROUND (normal letters), ESC (just saw the Escape byte), ESC_INT (ESC + a middle letter), CSI ("ESC [": numbers
// separated by ";" then a final letter), OSC/STR (a text, e.g. the window title, read and thrown away).
// par[]/npar: the numbers of a CSI. csi_mark: a "?" or ">" before them. u8/u8_need: a UTF-8 letter in pieces.
// answer(): how the screen replies to questions (to the shell normally; to nothing in --feed mode).
static void (*answer)(const char *bytes, size_t n);   /* the screen answers questions ("where's the cursor?") */

static enum { GROUND, ESC, ESC_INT, CSI, OSC, STR } state;
static char esc_int;                     /* ESC ( / ESC ) / ESC # …: the middle letter */
static int par[32], npar; static bool par_some; static char csi_mark, csi_int;
static bool str_esc;                     /* an ESC seen inside a string: the next "\" ends it */
static uint32_t u8; static int u8_need;  /* a letter coming in pieces */

// P(i, dflt): the i-th number, or dflt if missing or 0. P0(i): the i-th number, 0 if missing.
static int P(int i, int dflt) { return i < npar && par[i] > 0 ? par[i] : dflt; }   /* a parameter, 0 = default */
static int P0(int i) { return i < npar ? par[i] : 0; }

// HOW sgr() WORKS ("ESC [ ... m", colours and styles): no numbers or 0 -> back to plain. 1/22 bold on/off, 7/27
// reverse on/off, 30-37/40-47 the 8 colours (letters/background), 90-97/100-107 the bright 8, 39/49 default.
// 38/48 then 5;n -> one of 256 colours (0-15 named, 16-231 a 6x6x6 colour cube, 232-255 greys);
// 38/48 then 2;r;g;b -> an exact colour. Anything else is ignored.
static void sgr(void) {
    if (npar == 0) { T.pen.fg = T.pen.bg = C_DEF; T.pen.at = 0; return; }
    for (int i = 0; i < npar; i++) {
        int p = par[i];
        if (p == 0) { T.pen.fg = T.pen.bg = C_DEF; T.pen.at = 0; }
        else if (p == 1) T.pen.at |= AT_BOLD;
        else if (p == 22) T.pen.at &= ~AT_BOLD;
        else if (p == 7) T.pen.at |= AT_REV;
        else if (p == 27) T.pen.at &= ~AT_REV;
        else if (p >= 30 && p <= 37) T.pen.fg = C_IDX | (p - 30);
        else if (p >= 40 && p <= 47) T.pen.bg = C_IDX | (p - 40);
        else if (p >= 90 && p <= 97) T.pen.fg = C_IDX | (p - 90 + 8);
        else if (p >= 100 && p <= 107) T.pen.bg = C_IDX | (p - 100 + 8);
        else if (p == 39) T.pen.fg = C_DEF;
        else if (p == 49) T.pen.bg = C_DEF;
        else if (p == 38 || p == 48) {      /* 38;5;n (256 colours) or 38;2;r;g;b (true colour) */
            uint32_t col = C_DEF;
            if (P0(i + 1) == 5 && i + 2 < npar) {
                int n = par[i + 2] & 255;
                if (n < 16) col = C_IDX | n;
                else if (n < 232) {
                    static const int lv[] = { 0, 95, 135, 175, 215, 255 };
                    n -= 16; col = C_RGB | lv[n / 36] << 16 | lv[n / 6 % 6] << 8 | lv[n % 6];
                } else { int g = 8 + 10 * (n - 232); col = C_RGB | g << 16 | g << 8 | g; }
                i += 2;
            } else if (P0(i + 1) == 2 && i + 4 < npar) {
                col = C_RGB | (par[i + 2] & 255) << 16 | (par[i + 3] & 255) << 8 | (par[i + 4] & 255);
                i += 4;
            } else break;
            if (p == 38) T.pen.fg = col; else T.pen.bg = col;
        }
        /* 2 dim, 3 italic, 4 underline, 5 blink, 8 hidden, 9 struck: not drawn */
    }
}

// set_mode() ("ESC [ ? n h" = on, "l" = off): 1 arrow keys in "application" form, 6 positions relative to the scroll
// region, 7 wrap at the end of rows, 25 show the cursor, 47/1047/1049 the other screen, 2004 bracketed paste;
// without "?": 4 insert mode.
static void set_mode(bool on) {
    for (int i = 0; i < npar; i++) {
        int m = par[i];
        if (csi_mark == '?') {
            if (m == 1) T.app_keys = on;
            else if (m == 6) { T.origin = on; go(0, on ? T.top : 0); }
            else if (m == 7) T.autowrap = on;
            else if (m == 25) T.cursor_on = on;
            else if (m == 47 || m == 1047) { if (on) enter_alt(false); else leave_alt(false); }
            else if (m == 1049) { if (on) enter_alt(true); else leave_alt(true); }
            else if (m == 2004) T.paste = on;
        } else if (m == 4) T.insert = on;
    }
}

// HOW csi() WORKS: the final letter f decides. Codes with ">" or "=" marks are ignored (except "c").
// @ insert blanks, A-F and G/H/d move the cursor, I/Z tab forward/back, J/K erase screen/line, L/M insert/delete
// rows, P delete letters, S/T scroll, X erase letters, b repeat, c "who are you", g clear tabs, h/l modes,
// m colours, n reports ("are you ok", "where is the cursor"), r set the scroll region, s/u save/restore cursor.
// n = the first number (1 if missing): how many.
static void csi(char f) {
    char out[64];
    if (csi_mark && csi_mark != '?' && f != 'c') return;     /* CSI > … and CSI = …: not ours (but DA2 below) */
    if (csi_int == ' ') return;                              /* CSI n SP q: the cursor's shape, not drawn */
    int n = P(0, 1);
    switch (f) {
    case '@': {                                   /* make room for n letters */
        Cell *r = row(T.y); if (n > T.cols - T.x) n = T.cols - T.x;
        memmove(r + T.x + n, r + T.x, sizeof(Cell) * (T.cols - T.x - n)); clear_cells(r + T.x, n); T.wrapnext = false;
    } break;
    case 'A': go_in_region(T.x, T.y - n); break;
    case 'B': case 'e': go_in_region(T.x, T.y + n); break;
    case 'C': case 'a': go(T.x + n, T.y); break;
    case 'D': go(T.x - n, T.y); break;
    case 'E': go_in_region(0, T.y + n); break;
    case 'F': go_in_region(0, T.y - n); break;
    case 'G': case '`': go(n - 1, T.y); break;
    case 'H': case 'f': {
        int y = P(0, 1) - 1, x = P(1, 1) - 1;
        if (T.origin) { y += T.top; if (y > T.bot) y = T.bot; }
        go(x, y);
    } break;
    case 'I': for (int i = 0; i < n; i++) { int x = T.x + 1; while (x < T.cols - 1 && !T.tabs[x]) x++; go(x, T.y); } break;
    case 'Z': for (int i = 0; i < n; i++) { int x = T.x - 1; while (x > 0 && !T.tabs[x]) x--; go(x, T.y); } break;
    case 'J': erase_display(P0(0)); T.wrapnext = false; break;
    case 'K': erase_line(P0(0)); T.wrapnext = false; break;
    case 'L': if (T.y >= T.top && T.y <= T.bot) { int t = T.top; T.top = T.y; scroll_down(n); T.top = t; T.x = 0; T.wrapnext = false; } break;
    case 'M': if (T.y >= T.top && T.y <= T.bot) { int t = T.top; T.top = T.y; bool a = T.in_alt; T.in_alt = true; scroll_up(n); T.in_alt = a; T.top = t; T.x = 0; T.wrapnext = false; } break;
    case 'P': {                                   /* delete n letters */
        Cell *r = row(T.y); if (n > T.cols - T.x) n = T.cols - T.x;
        memmove(r + T.x, r + T.x + n, sizeof(Cell) * (T.cols - T.x - n)); clear_cells(r + T.cols - n, n); T.wrapnext = false;
    } break;
    case 'S': { bool a = T.in_alt; if (T.top != 0) T.in_alt = true; scroll_up(n); T.in_alt = a; } break;
    case 'T': if (!csi_mark) scroll_down(n); break;
    case 'X': { if (n > T.cols - T.x) n = T.cols - T.x; clear_cells(row(T.y) + T.x, n); T.wrapnext = false; } break;
    case 'b': {                                   /* repeat the letter before */
        uint32_t c = T.x > 0 ? row(T.y)[T.x - 1].ch : ' ';
        if (n > 65535) n = 65535;
        for (int i = 0; i < n; i++) put(c);
    } break;
    case 'c':                                     /* who are you? a VT220-ish terminal */
        if (csi_mark == '>') answer("\x1b[>1;10;0c", 10); else if (!csi_mark) answer("\x1b[?62;22c", 9);
        break;
    case 'd': go(T.x, (T.origin ? T.top : 0) + n - 1); break;
    case 'g': if (P0(0) == 0) T.tabs[T.x] = 0; else if (P0(0) == 3) memset(T.tabs, 0, T.cols); break;
    case 'h': set_mode(true); break;
    case 'l': set_mode(false); break;
    case 'm': if (!csi_mark) sgr(); break;
    case 'n':
        if (P0(0) == 5) answer("\x1b[0n", 4);
        else if (P0(0) == 6) {
            int k = snprintf(out, sizeof out, "\x1b[%s%d;%dR", csi_mark == '?' ? "?" : "",
                             T.y + 1 - (T.origin ? T.top : 0), T.x + 1);
            answer(out, k);
        }
        break;
    case 'r': if (!csi_mark) {
        int t = P(0, 1) - 1, b = P(1, T.rows) - 1;
        if (b >= T.rows) b = T.rows - 1;
        if (t < b) { T.top = t; T.bot = b; go(0, T.origin ? T.top : 0); }
    } break;
    case 's': if (!csi_mark) save_cursor(&T.saved); break;
    case 'u': if (!csi_mark) restore_cursor(&T.saved); break;
    }
}

// esc(): after "ESC ( " or "ESC ) " choose the plain or line-drawing letters; "ESC # 8" fills the screen with E.
// Plain ESC codes: 7/8 save/restore cursor, D/E/M line feed / new line / reverse line feed, H set a tab, c reset.
static void esc(char f) {
    if (state == ESC_INT) {
        if (esc_int == '(' || esc_int == ')') T.cs[esc_int == ')'] = f == '0' ? 1 : 0;
        else if (esc_int == '#' && f == '8') {    /* fill the screen with E (a test pattern) */
            for (int i = 0; i < T.cols * T.rows; i++) T.buf[i] = (Cell) { 'E', C_DEF, C_DEF, 0 };
        }
        return;
    }
    switch (f) {
    case '7': save_cursor(&T.saved); break;
    case '8': restore_cursor(&T.saved); break;
    case 'D': index_down(); break;
    case 'E': T.x = 0; index_down(); break;
    case 'M': index_up(); break;
    case 'H': T.tabs[T.x] = 1; break;
    case 'c': screen_reset(); erase_display(2); break;
    }
}

// control(): the control bytes under 32: backspace, tab (to the next tab stop), line feed (10, 11, 12),
// carriage return (start of the row), and 14/15 switch letter sets.
static void control(uint8_t c) {           /* the C0 letters: they act wherever they come */
    switch (c) {
    case 8: if (T.x > 0) go(T.x - 1, T.y); else T.wrapnext = false; break;   /* backspace */
    case 9: { int x = T.x + 1; while (x < T.cols - 1 && !T.tabs[x]) x++; T.x = x < T.cols ? x : T.cols - 1; T.wrapnext = false; } break;
    case 10: case 11: case 12: index_down(); break;
    case 13: T.x = 0; T.wrapnext = false; break;
    case 14: T.gl = 1; break;
    case 15: T.gl = 0; break;
    }
}

/* everything the shell writes comes through here */
// HOW feed() WORKS, byte by byte: inside a title text -> skip until its end (BEL, or ESC \) -> finishing a UTF-8
// letter -> put it (a broken one becomes U+FFFD) -> ESC starts an escape -> 0x18/0x1A cancel one -> control
// bytes act at once, even in the middle of an escape -> then by state: GROUND puts letters (starting UTF-8
// ones), ESC picks what comes next, CSI collects digits/";"/marks until the final letter, then runs csi().
// Numbers are capped at 99999 and at 32 numbers, so garbage can't overflow anything.
static void feed(const uint8_t *s, size_t len) {
    for (size_t i = 0; i < len; i++) {
        uint8_t b = s[i];
        if (state == OSC || state == STR) {       /* a title or other string: read to its end, then dropped */
            if (state == OSC && b == 7) state = GROUND;
            else if (b == 0x1b) str_esc = true;
            else { if (str_esc && b == '\\') state = GROUND; str_esc = false; }
            continue;
        }
        if (u8_need) {                            /* the rest of a UTF-8 letter */
            if ((b & 0xc0) == 0x80) {
                u8 = u8 << 6 | (b & 63);
                if (--u8_need == 0 && state == GROUND) put(u8 < 0x110000 ? u8 : 0xfffd);
                continue;
            }
            u8_need = 0; if (state == GROUND) put(0xfffd);
        }
        if (b == 0x1b) { state = ESC; esc_int = 0; continue; }
        if (b == 0x18 || b == 0x1a) { state = GROUND; continue; }   /* cancel */
        if (b < 0x20 || b == 0x7f) { if (b != 0x7f) control(b); continue; }
        switch (state) {
        case GROUND:
            if (b < 0x80) put(b);
            else if ((b & 0xe0) == 0xc0) { u8 = b & 31; u8_need = 1; }
            else if ((b & 0xf0) == 0xe0) { u8 = b & 15; u8_need = 2; }
            else if ((b & 0xf8) == 0xf0) { u8 = b & 7; u8_need = 3; }
            else put(0xfffd);
            break;
        case ESC:
            if (b == '[') { state = CSI; npar = 0; par_some = false; csi_mark = csi_int = 0; memset(par, 0, sizeof par); }
            else if (b == ']') { state = OSC; str_esc = false; }
            else if (b == 'P' || b == 'X' || b == '^' || b == '_') { state = STR; str_esc = false; }
            else if (b >= 0x20 && b <= 0x2f) { state = ESC_INT; esc_int = b; }
            else { esc(b); state = GROUND; }
            break;
        case ESC_INT:
            if (b >= 0x30) { esc(b); state = GROUND; }
            break;
        case CSI:
            if (b >= '0' && b <= '9') {
                if (npar == 0) npar = 1;
                if (npar <= 32) { par[npar - 1] = par[npar - 1] * 10 + (b - '0'); if (par[npar - 1] > 99999) par[npar - 1] = 99999; }
                par_some = true;
            } else if (b == ';' || b == ':') { if (npar == 0) npar = 1; if (npar < 32) npar++; }
            else if (b >= 0x3c && b <= 0x3f) csi_mark = b;
            else if (b >= 0x20 && b <= 0x2f) csi_int = b;
            else if (b >= 0x40 && b <= 0x7e) { if (npar > 32) npar = 32; csi(b); state = GROUND; }
            break;
        default: break;
        }
    }
}

/* ================================================================== DRAWING */
// The 16 named colours as RGB. colour(): a cell's colour as "#rrggbb": default -> the setting; named -> the
// palette (bold letters get the bright version); exact -> as is.
static const uint32_t PALETTE[16] = {      /* the 16 named colours */
    0x1c1c1c, 0xd75f5f, 0x87af5f, 0xd7af5f, 0x5f87d7, 0xaf87d7, 0x5fafaf, 0xc8c8c8,
    0x6c6c6c, 0xff8787, 0xafd787, 0xffd787, 0x87afff, 0xd7afff, 0x87d7d7, 0xffffff };

/* a colour as "#rrggbb" (into out, 8 bytes); bold letters in a named colour get its bright one */
static void colour(uint32_t c, const char *dflt, bool bold, char *out) {
    if (c == C_DEF) { snprintf(out, 8, "%s", dflt); return; }
    uint32_t rgb;
    if ((c & 0xff000000u) == C_IDX) { int i = c & 15; if (bold && i < 8) i += 8; rgb = PALETTE[i]; }
    else rgb = c & 0xffffff;
    snprintf(out, 8, "#%06x", rgb);
}

// S = the program's own state: the shell (fd = its pty, pid), measured letter size, the panel size, how far scrolled
// back, when the next picture is due, the mouse selection (rows counted over scrollback + screen), and where it's
// shown (the panel, the full view, or nowhere). soon(): asks for a picture in 1/60 s (at most one pending).
static struct {
    int fd; pid_t pid;
    int cw, lh;                          /* a letter's width and a line's height, in pixels (measured) */
    int w, h;                            /* the panel's size */
    int scrolled;                        /* lines scrolled back (0 = at the bottom) */
    double draw_at;                      /* a frame is due then (0 = none) */
    bool picking; int pick[4];           /* a mouse drag: row, col, row, col (rows over the whole history) */
    bool picked;
    const char *where;                   /* PANEL, FULL, or NULL: where it's shown now */
} S = { -1, 0, 8, 16, 0, 0, 0, 0, false, { 0 }, false, NULL };

static void soon(void) { if (!S.draw_at && S.where) S.draw_at = now() + 1.0 / 60; }

/* row r of everything (the scrollback, then the screen): its cells and how many */
// abs_row(r): row r counting the scrollback first, then the screen. first_shown(): which of those rows is at the
// top of the panel, given how far you scrolled back.
static Cell *abs_row(int r, int *cols) {
    if (r < T.hist_len) { Row *h = hist_at(r); *cols = h->cols; return h->c; }
    *cols = T.cols; return row(r - T.hist_len);
}
static int first_shown(void) { if (S.scrolled > T.hist_len) S.scrolled = T.hist_len; return T.hist_len - S.scrolled; }

// picked_span(): the mouse selection, start first (a drag can go backwards); nothing if start == end.
// in_span(): is a cell inside it (end not included)?
static bool picked_span(int a[2], int b[2]) {
    if (!S.picked) return false;
    int *p = S.pick, *q = S.pick + 2;
    if (q[0] < p[0] || (q[0] == p[0] && q[1] < p[1])) { int *t = p; p = q; q = t; }
    if (p[0] == q[0] && p[1] == q[1]) return false;
    a[0] = p[0]; a[1] = p[1]; b[0] = q[0]; b[1] = q[1];
    return true;
}
static bool in_span(int a[2], int b[2], int r, int c) {
    return (r > a[0] || (r == a[0] && c >= a[1])) && (r < b[0] || (r == b[0] && c < b[1]));
}

// HOW draw() WORKS: build ONE "draw" line for the bridge: clear with the background, then for each row on screen:
// group neighbouring cells with the same colours into a "run", and for each run send a rect (only if its background
// isn't the default) and a text (trailing spaces dropped when they'd be invisible). Selected cells swap colours,
// reversed cells swap colours, the second half of a wide letter is skipped, and a non-ASCII letter ends its run
// (so wide letters are placed by column, not by the font's width). Then the cursor (see-through block, only when
// not scrolled back) and, when scrolled back, the "N lines back" note in the top-right corner.
static void draw(void) {
    S.draw_at = 0;
    if (!S.where) return;
    static Buf b; b.n = 0;
    const char *fg0 = setting("foreground"), *bg0 = setting("background");
    buf_str(&b, "draw\t"); word_add(&b, S.where);
    buf_str(&b, "\tclear "); word_add(&b, bg0);
    int first = T.in_alt ? T.hist_len : first_shown(), pa[2], pb[2];
    bool picked = picked_span(pa, pb);
    static Buf run;
    for (int r = 0; r < T.rows; r++) {
        int cols, y = PAD + r * S.lh;
        Cell *line = abs_row(first + r, &cols);
        char rfg[8] = "", rbg[8] = ""; int run_x = 0, run_len = 0; run.n = 0;
        #define FLUSH() do { if (run_len) { \
                size_t tn = run.n; \
                if (!strcmp(rbg, bg0)) while (tn && run.s[tn - 1] == ' ') tn--; \
                if (strcmp(rbg, bg0)) buf_fmt(&b, "\trect %d %d %d %d %s", PAD + run_x * S.cw, y, run_len * S.cw, S.lh, rbg); \
                bool any = false; for (size_t k = 0; k < tn; k++) if (run.s[k] != ' ') { any = true; break; } \
                if (any) { buf_fmt(&b, "\ttext %d %d %s ", PAD + run_x * S.cw, y, rfg); \
                    for (size_t k = 0; k < tn; k++) { if (run.s[k] == '\\') buf_add(&b, "\\\\", 2); else buf_add(&b, run.s + k, 1); } } \
            } run.n = 0; run_len = 0; } while (0)
        bool last_wide = false;
        for (int x = 0; x < T.cols; x++) {
            Cell c = x < cols ? line[x] : (Cell) { ' ', C_DEF, C_DEF, 0 };
            if (c.at & AT_WIDE2) { FLUSH(); run_x = x + 1; continue; }
            char fg[8], bg[8];
            colour(c.fg, fg0, c.at & AT_BOLD, fg); colour(c.bg, bg0, false, bg);
            if (c.at & AT_REV) { char t[8]; memcpy(t, fg, 8); memcpy(fg, bg, 8); memcpy(bg, t, 8); }
            if (picked && in_span(pa, pb, first + r, x)) { snprintf(fg, 8, "%s", bg0); snprintf(bg, 8, "%s", fg0); }
            if (strcmp(fg, rfg) || strcmp(bg, rbg) || last_wide) {     /* (a letter outside ASCII ends its run) */
                FLUSH(); run_x = x; memcpy(rfg, fg, 8); memcpy(rbg, bg, 8);
            }
            uint32_t ch = c.ch < 0x20 || (c.ch >= 0x7f && c.ch < 0xa0) ? ' ' : c.ch;
            char u[4]; buf_add(&run, u, utf8(ch, u)); run_len++;
            last_wide = ch >= 0x80;
        }
        FLUSH();
        #undef FLUSH
    }
    if (!S.scrolled && T.cursor_on) {
        int cx = PAD + T.x * S.cw, cy = PAD + T.y * S.lh;
        buf_fmt(&b, "\trect %d %d %d %d ", cx, cy, S.cw, S.lh); word_add(&b, setting("cursor")); buf_str(&b, "99");
    }
    if (S.scrolled) {
        char note[96]; snprintf(note, sizeof note, "\xe2\x86\x91 %d lines back (type to go down)", S.scrolled);
        int len = 0; for (char *p = note; *p; p++) if ((*p & 0xc0) != 0x80) len++;
        int nx = S.w - PAD - len * S.cw; if (nx < PAD) nx = PAD;
        buf_fmt(&b, "\trect %d %d %d %d #303038", nx - PAD, 0, len * S.cw + 2 * PAD, S.lh + PAD);
        buf_fmt(&b, "\ttext %d %d #c0c0c0 %s", nx, PAD / 2, note);
    }
    out_line(&b);
}

// picked_text(): the selected cells as text: rows joined by line breaks, second halves of wide letters skipped,
// trailing spaces of each row removed.
static void picked_text(Buf *out) {
    int a[2], b[2];
    if (!picked_span(a, b)) return;
    for (int r = a[0]; r <= b[0] && r < T.hist_len + T.rows; r++) {
        int cols; Cell *line = abs_row(r, &cols);
        int c1 = r == a[0] ? a[1] : 0, c2 = r == b[0] ? b[1] : T.cols;
        if (c2 > cols) c2 = cols;
        size_t start = out->n;
        if (r > a[0]) buf_add(out, "\n", 1), start = out->n;
        for (int c = c1; c < c2; c++) {
            if (line[c].at & AT_WIDE2) continue;
            char u[4]; buf_add(out, u, utf8(line[c].ch, u));
        }
        while (out->n > start && out->s[out->n - 1] == ' ') out->s[--out->n] = 0;
    }
}

/* ================================================================== KEYS */
static void shell_write(const char *data, size_t n);

/* keys as Needle names them ("ctrl+shift+up", "return", "keypad-5") → the bytes a terminal sends */
// HOW key_bytes() WORKS (a key name -> what a real terminal would send): split off ctrl/alt/shift (xterm numbers
// them 1 + shift + 2*alt + 4*ctrl) -> keypad keys -> Return, Backspace, Tab (Shift+Tab = ESC [ Z), Escape ->
// arrows/Home/End (with modifiers: ESC [ 1 ; m X; "application keys" mode: ESC O X) -> Insert/Delete/PageUp/Down,
// F5-F12 (ESC [ n ~) -> F1-F4 (ESC O P..S) -> Ctrl+letter = the letter's control byte, Ctrl+some signs ->
// Alt+letter = ESC then the letter. Returns how many bytes, 0 = nothing to send (plain typing comes as text).
static int key_bytes(const char *keys, char *out) {
    char k[64]; snprintf(k, sizeof k, "%s", keys);
    bool ctrl = false, alt = false, shift = false;
    char *base = k;
    for (char *p; (p = strchr(base, '+')) && p[1];) {   /* "ctrl++" is the + key */
        *p = 0;
        if (!strcmp(base, "ctrl")) ctrl = true; else if (!strcmp(base, "alt")) alt = true; else if (!strcmp(base, "shift")) shift = true;
        base = p + 1;
    }
    int m = 1 + shift + 2 * alt + 4 * ctrl;     /* xterm's number for the modifiers */
    if (!strncmp(base, "keypad-", 7)) {
        char *rest = base + 7;
        if (!strcmp(rest, "enter")) base = "return";
        else if (strlen(rest) == 1) return sprintf(out, "%s%s", alt ? "\x1b" : "", rest);
        else if (!strcmp(rest, "period")) return sprintf(out, ".");
    }
    if (!strcmp(base, "return") || !strcmp(base, "enter")) return sprintf(out, alt ? "\x1b\r" : "\r");
    if (!strcmp(base, "backspace")) return sprintf(out, "%s", alt ? "\x1b\x7f" : ctrl ? "\x08" : "\x7f");
    if (!strcmp(base, "tab")) return sprintf(out, "%s", shift ? "\x1b[Z" : "\t");
    if (!strcmp(base, "escape")) return sprintf(out, "\x1b");
    static const char *letter[][2] = { { "up", "A" }, { "down", "B" }, { "right", "C" }, { "left", "D" }, { "home", "H" }, { "end", "F" } };
    for (int i = 0; i < 6; i++) if (!strcmp(base, letter[i][0])) {
        if (m > 1) return sprintf(out, "\x1b[1;%d%s", m, letter[i][1]);
        return sprintf(out, "%s%s", T.app_keys ? "\x1bO" : "\x1b[", letter[i][1]);   /* "application keys": less, menus */
    }
    static const struct { const char *k; int n; } tilde[] = {
        { "insert", 2 }, { "delete", 3 }, { "pageup", 5 }, { "pagedown", 6 }, { "f5", 15 }, { "f6", 17 }, { "f7", 18 },
        { "f8", 19 }, { "f9", 20 }, { "f10", 21 }, { "f11", 23 }, { "f12", 24 } };
    for (int i = 0; i < 12; i++) if (!strcmp(base, tilde[i].k)) {
        if (m > 1) return sprintf(out, "\x1b[%d;%d~", tilde[i].n, m);
        return sprintf(out, "\x1b[%d~", tilde[i].n);
    }
    static const char *ss3[][2] = { { "f1", "P" }, { "f2", "Q" }, { "f3", "R" }, { "f4", "S" } };
    for (int i = 0; i < 4; i++) if (!strcmp(base, ss3[i][0])) {
        if (m > 1) return sprintf(out, "\x1b[1;%d%s", m, ss3[i][1]);
        return sprintf(out, "\x1bO%s", ss3[i][1]);
    }
    if (ctrl) {
        int c = -1;
        if (strlen(base) == 1 && ((base[0] >= 'a' && base[0] <= 'z') || (base[0] >= 'A' && base[0] <= 'Z'))) c = (base[0] | 32) & 31;
        else {
            static const struct { const char *k; int c; } signs[] = {
                { "space", 0 }, { "2", 0 }, { "@", 0 }, { "[", 27 }, { "3", 27 }, { "\\", 28 }, { "4", 28 }, { "]", 29 },
                { "5", 29 }, { "6", 30 }, { "^", 30 }, { "/", 31 }, { "-", 31 }, { "7", 31 }, { "8", 127 } };
            for (int i = 0; i < 15; i++) if (!strcmp(base, signs[i].k)) c = signs[i].c;
        }
        if (c < 0) return 0;
        int n = 0; if (alt) out[n++] = 0x1b; out[n++] = c; return n;
    }
    if (alt) {
        const char *l = !strcmp(base, "space") ? " " : base;
        if (strlen(l) == 1) return sprintf(out, "\x1b%c", shift && l[0] >= 'a' && l[0] <= 'z' ? l[0] - 32 : l[0]);
    }
    return 0;
}

/* ================================================================== THE SHELL */
static void resize(void);
static void hide(void);

static bool alive(void) { return S.fd >= 0; }

// shell_write(): write everything to the shell's pty, waiting a little whenever it's full.
// measure(): asks Needle how wide "M" is and how tall a line is (the terminal uses one width for every column).
static void shell_write(const char *data, size_t n) {
    while (S.fd >= 0 && n) {
        ssize_t k = write(S.fd, data, n);
        if (k < 0) {
            if (errno == EAGAIN || errno == EINTR) { struct pollfd p = { S.fd, POLLOUT, 0 }; poll(&p, 1, 5); continue; }
            return;
        }
        data += k; n -= k;
    }
}
static void answer_shell(const char *bytes, size_t n) { shell_write(bytes, n); }

static void measure(void) {
    int n; char **r = call(&n, "measure", "M", NULL);
    if (r && n >= 2 && atoi(r[0]) > 0 && atoi(r[1]) > 0) { S.cw = atoi(r[0]); S.lh = atoi(r[1]); }
}

// HOW start() WORKS: measure -> which shell (the setting, trimmed; else $SHELL; else /bin/sh) -> which folder
// (the open file's folder, if it can be entered; else home) -> forkpty: makes the pretend terminal and a copy of
// this program attached to it -> the copy removes Needle's own variables, sets TERM, goes to the folder, and becomes
// the shell -> this side makes the pty non-blocking, resets the screen and sets its size.
static void start(void) {
    measure();
    char shell[512]; snprintf(shell, sizeof shell, "%s", setting("shell"));
    char *sh = shell; while (*sh == ' ') sh++;
    for (char *e = sh + strlen(sh); e > sh && e[-1] == ' ';) *--e = 0;
    if (!*sh) sh = getenv("SHELL") && *getenv("SHELL") ? getenv("SHELL") : "/bin/sh";
    char folder[4096] = "";
    int n; char **r = call(&n, "path", NULL);
    if (r && n > 0 && r[0][0]) { snprintf(folder, sizeof folder, "%s", r[0]); char *s = strrchr(folder, '/'); if (s) *s = 0; }
    if (!*folder || access(folder, X_OK)) snprintf(folder, sizeof folder, "%s", getenv("HOME") ? getenv("HOME") : "/");
    struct winsize ws = { T.rows, T.cols, 0, 0 };
    pid_t pid = forkpty(&S.fd, NULL, NULL, &ws);
    if (pid < 0) { S.fd = -1; say("The terminal couldn't make a pty."); return; }
    if (pid == 0) {                       /* the child: becomes the shell */
        extern char **environ;
        for (char **e = environ; *e;) {   /* Needle's own variables stay with Needle */
            if (!strncmp(*e, "NEEDLE", 6) || !strncmp(*e, "PYTHONPATH=", 11) || !strncmp(*e, "LUA_PATH=", 9)) {
                char name[256]; snprintf(name, sizeof name, "%.*s", (int) (strchr(*e, '=') - *e), *e);
                unsetenv(name);
            } else e++;
        }
        setenv("TERM", "xterm-256color", 1); setenv("COLORTERM", "truecolor", 1);
        if (chdir(folder)) { if (chdir("/")) {} }
        signal(SIGPIPE, SIG_DFL);
        execlp(sh, sh, (char *) NULL);
        dprintf(2, "couldn't start %s: %s\n", sh, strerror(errno));
        _exit(127);
    }
    S.pid = pid;
    fcntl(S.fd, F_SETFL, fcntl(S.fd, F_GETFL) | O_NONBLOCK);
    screen_reset(); hist_clear(); state = GROUND; u8_need = 0;
    S.scrolled = 0; S.picked = S.picking = false;
    resize();
}

// ended(): the shell is gone: close the pty, collect the shell, hide the panel, say so.
// heard(): read what the shell wrote (nothing yet: return; closed: ended) and feed it to the screen.
static void ended(void) {
    if (S.fd >= 0) close(S.fd);
    if (S.pid > 0) waitpid(S.pid, NULL, 0);
    S.fd = -1; S.pid = 0;
    hide();
    say("The shell ended. Ctrl+` starts a new one.");
}

static void heard(void) {
    uint8_t tmp[65536];
    ssize_t k = read(S.fd, tmp, sizeof tmp);
    if (k < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (k <= 0) { ended(); return; }
    feed(tmp, k);
    soon();
}

// resize(): how many columns/rows fit in the panel (at least 2x1); if changed, resize the screen and tell the
// shell's pty the new size (programs like vim then redraw to fit).
static void resize(void) {
    if (S.w <= 0 || S.h <= 0) return;
    int cols = (S.w - 2 * PAD) / (S.cw > 0 ? S.cw : 1), rows = (S.h - 2 * PAD) / (S.lh > 0 ? S.lh : 1);
    if (cols < 2) cols = 2;
    if (rows < 1) rows = 1;
    if (cols == T.cols && rows == T.rows) return;
    screen_resize(cols, rows);
    if (S.fd >= 0) { struct winsize ws = { rows, cols, S.w, S.h }; ioctl(S.fd, TIOCSWINSZ, &ws); }
}

/* ---------------------------------------------------------------- where it's shown */
// focus_it(): ask Needle to give this panel the keyboard. focused(): does one of its panels have it?
static void focus_it(void) { call(NULL, "focus", S.where, NULL); }
/* does one of its panels have the keyboard? (Needle answers with that panel's name, or nothing) */
static bool focused(void) { int n; char **r = call(&n, "focused", NULL); return r && n > 0 && r[0][0]; }

// show(): hide whatever is shown, then open the bottom panel (at the height setting) or the full-window overlay,
// say which keys it wants (all non-typing keys except Ctrl+Shift+... and Ctrl+, which stay Needle's, but with
// copy/paste and Shift+PageUp/Down), remember where, take the keyboard, and draw soon.
// hide(): close the panel or overlay and give the keyboard back to the page.
static void show(const char *where) {
    if (S.where == where) return;
    hide();
    if (where == PANEL) send("panel", PANEL, "bottom", setting("height"), NULL);
    else send("overlay", FULL, NULL);
    /* every key that isn't typing (its own commands' keys excepted), but Ctrl+Shift+… stays Needle's (the manager,
     * settings …) except copy and paste and the page keys */
    send("panel-keys", where, "*", "-ctrl+shift+*", "-ctrl+,", "ctrl+shift+c", "ctrl+shift+v", "shift+pageup", "shift+pagedown", NULL);
    S.where = where;
    focus_it();
    soon();
}

static void hide(void) {
    if (S.where) {
        send(S.where == FULL ? "overlay-close" : "panel-close", S.where, NULL);
        S.where = NULL; S.draw_at = 0;
        call(NULL, "focus", NULL);
    }
}

/* ---------------------------------------------------------------- input */
// typed(): anything typed jumps back to the bottom and drops the selection, then goes to the shell.
// scroll(): move the view back (positive) or forward, kept between 0 and the scrollback's length.
static void typed(const char *data, size_t n) {
    if (S.scrolled) { S.scrolled = 0; soon(); }
    S.picked = false;
    shell_write(data, n);
}

static void scroll(int n) {
    int before = S.scrolled;
    S.scrolled += n;
    if (S.scrolled > T.hist_len) S.scrolled = T.hist_len;
    if (S.scrolled < 0) S.scrolled = 0;
    if (S.scrolled != before) soon();
}

// paste(): get the clipboard; Windows line breaks become one; "\n" becomes "\r" (what Enter sends). With bracketed
// paste on, it's wrapped in ESC [200~ ... ESC [201~ and any ESC inside is dropped (so pasted text can't end it early).
static void paste(void) {
    int n; char **r = call(&n, "clipboard", NULL);
    if (!r) return;
    Buf b = { 0 };
    if (T.paste) buf_str(&b, "\x1b[200~");          /* bracketed paste: the shell knows it's pasted, not typed */
    for (const char *p = n > 0 ? r[0] : ""; *p; p++) {
        if (p[0] == '\r' && p[1] == '\n') continue;
        if (*p == '\n') buf_add(&b, "\r", 1);
        else if (*p == 0x1b && T.paste) continue;
        else buf_add(&b, p, 1);
    }
    if (T.paste) buf_str(&b, "\x1b[201~");
    if (b.n) typed(b.s, b.n);
    free(b.s);
}

// copy(): put the selection on the clipboard and say how many letters (UTF-8 aware); nothing selected -> a hint.
// key(): copy/paste/scroll keys are handled here; any other key becomes terminal bytes for the shell.
static void copy(void) {
    Buf b = { 0 };
    picked_text(&b);
    if (b.n) {
        call(NULL, "clipboard", b.s, NULL);
        char msg[64]; int letters = 0;
        for (size_t i = 0; i < b.n; i++) if ((b.s[i] & 0xc0) != 0x80) letters++;
        snprintf(msg, sizeof msg, "Copied %d letters.", letters); say(msg);
    } else say("Drag across the terminal to pick what to copy.");
    free(b.s);
}

static void key(const char *keys) {
    if (!strcmp(keys, "ctrl+shift+c")) { copy(); return; }
    if (!strcmp(keys, "ctrl+shift+v") || !strcmp(keys, "shift+insert")) { paste(); return; }
    if (!strcmp(keys, "shift+pageup")) { scroll(T.rows > 1 ? T.rows - 1 : 1); return; }
    if (!strcmp(keys, "shift+pagedown")) { scroll(-(T.rows > 1 ? T.rows - 1 : 1)); return; }
    char out[32]; int n = key_bytes(keys, out);
    if (n > 0) typed(out, n);
}

// wheel(): 3 rows per notch. In a full-screen program it sends arrow keys instead (that's what less/vim expect);
// otherwise it scrolls back through the history.
static void wheel(double dy) {
    int steps = (int) lround(dy * 3);
    if (!steps) steps = dy > 0 ? 3 : dy < 0 ? -3 : 0;
    if (T.in_alt) {                       /* a full-screen program: the wheel is arrow keys */
        const char *k = steps > 0 ? (T.app_keys ? "\x1bOA" : "\x1b[A") : (T.app_keys ? "\x1bOB" : "\x1b[B");
        for (int i = 0; i < abs(steps); i++) shell_write(k, 3);
    } else scroll(steps);
}

// cell_at(): which row (over scrollback + screen) and column a mouse position is on.
// mouse(): press starts a selection (and takes the keyboard), dragging extends it, a click without a drag clears it.
static void cell_at(double x, double y, int *r, int *c) {
    int rr = (int) floor((y - PAD) / S.lh); if (rr < 0) rr = 0; if (rr > T.rows - 1) rr = T.rows - 1;
    int cc = (int) lround((x - PAD) / S.cw); if (cc < 0) cc = 0; if (cc > T.cols) cc = T.cols;
    *r = (T.in_alt ? T.hist_len : first_shown()) + rr; *c = cc;
}

static void mouse(const char *kind, double x, double y) {
    if (!strcmp(kind, "down")) {
        if (!focused()) focus_it();
        cell_at(x, y, &S.pick[0], &S.pick[1]); S.pick[2] = S.pick[0]; S.pick[3] = S.pick[1];
        S.picking = true; S.picked = false; soon();
    } else if (!strcmp(kind, "move") && S.picking) {
        cell_at(x, y, &S.pick[2], &S.pick[3]); S.picked = true; soon();
    } else if (!strcmp(kind, "up")) {
        if (S.picking && S.picked && S.pick[0] == S.pick[2] && S.pick[1] == S.pick[3]) S.picked = false;
        S.picking = false;
    }
}

/* ================================================================== COMMANDS */
// THE COMMANDS (Ctrl+` etc.): toggle: no shell -> start one in the panel; hidden -> show the panel; full -> back to
// the panel and the page; in the panel: the keyboard goes back and forth between it and the page.
// full: switch between full window and panel. hide: hide (the shell keeps running). new: end the shell, start another.
static void cmd_toggle(void) {
    if (!alive()) { start(); show(PANEL); }
    else if (!S.where) show(PANEL);
    else if (S.where == FULL) { show(PANEL); call(NULL, "focus", NULL); }   /* over the whole window: back to the panel, and the page */
    else if (focused()) call(NULL, "focus", NULL);
    else focus_it();
}
static void cmd_full(void) {
    if (!alive()) start();
    show(S.where == FULL ? PANEL : FULL);
}
static void cmd_hide(void) { hide(); }
static void cmd_new(void) {
    if (alive()) { kill(S.pid, SIGHUP); ended(); }
    start(); show(PANEL);
}

static const struct { const char *name, *about, *key; void (*fn)(void); } COMMANDS[] = {
    { "toggle", "The terminal: opens it at the bottom (starting your shell); from the page, goes to it; from it, back to the page.", "ctrl+`", cmd_toggle },
    { "full", "The terminal over the whole window, or back to the panel at the bottom.", "ctrl+shift+`", cmd_full },
    { "hide", "Hides the terminal (your shell keeps running: Ctrl+` brings it back).", NULL, cmd_hide },
    { "new", "Ends the shell and starts a new one.", NULL, cmd_new },
};

// setting_changed(): forget the kept value; a new height resizes the panel; a new scrollback length resizes the history.
static void setting_changed(const char *name, const char *value) {
    forget_setting(name);
    const char *base = strrchr(name, '.'); base = base ? base + 1 : name;
    if (!strcmp(base, "height") && S.where == PANEL) send("panel", PANEL, "bottom", setting("height"), NULL);
    else if (!strcmp(base, "scrollback")) { hist_resize(atoi(value)); if (S.scrolled > T.hist_len) S.scrolled = T.hist_len; }
    soon();
}

/* one line from Needle */
// HOW handle() WORKS (one line from Needle): "run terminal:x" -> that command; "setting" -> setting_changed;
// "panel-..." for the place it's shown -> size/key/text/wheel/mouse; an "ask" it never asked for -> answer at once
// with "go/original/done" so Needle never waits; "bye" -> end the shell and exit.
static void handle(Line *l) {
    if (l->n < 1) return;
    const char *k = l->w[0];
    if (!strcmp(k, "run") && l->n > 1) {
        const char *colon = strchr(l->w[1], ':');
        if (colon && !strncmp(l->w[1], NAME, colon - l->w[1]) && strlen(NAME) == (size_t) (colon - l->w[1]))
            for (size_t i = 0; i < sizeof COMMANDS / sizeof *COMMANDS; i++)
                if (!strcmp(colon + 1, COMMANDS[i].name)) COMMANDS[i].fn();
    } else if (!strcmp(k, "setting") && l->n > 1) setting_changed(l->w[1], l->n > 2 ? l->w[2] : "");
    else if (!strncmp(k, "panel-", 6) && l->n > 1 && S.where && !strcmp(l->w[1], S.where)) {
        const char *what = k + 6;
        if (!strcmp(what, "size") && l->n > 3) { S.w = atoi(l->w[2]); S.h = atoi(l->w[3]); measure(); resize(); soon(); }
        else if (!strcmp(what, "key") && l->n > 2) key(l->w[2]);
        else if (!strcmp(what, "text") && l->n > 2) typed(l->w[2], strlen(l->w[2]));
        else if (!strcmp(what, "wheel") && l->n > 3) wheel(atof(l->w[3]));
        else if (!strcmp(what, "mouse") && l->n > 4) mouse(l->w[2], atof(l->w[3]), atof(l->w[4]));
    } else if (!strcmp(k, "ask") && l->n > 2) {   /* not asked for, but never leave Needle waiting */
        send("answer", l->w[1], !strcmp(l->w[2], "before") ? "go" : !strcmp(l->w[2], "replace") ? "original" : "done", NULL);
    } else if (!strcmp(k, "bye")) {
        if (S.pid > 0) kill(S.pid, SIGHUP);
        exit(0);
    }
}

/* ================================================================== THE LOOP */
// on_term(): when asked to stop (SIGTERM), only a flag is set; the loop sees it and ends cleanly.
static volatile sig_atomic_t stopping;
static void on_term(int s) { (void) s; stopping = 1; }

/* --feed COLS ROWS: what comes in on stdin goes through the screen; the screen is printed (for tests) */
// --feed mode (for tests): read bytes from stdin through the screen, then print each row and the cursor.
static void feed_answer(const char *b, size_t n) { (void) b; (void) n; }
static int feed_mode(int cols, int rows) {
    feeding = true; answer = feed_answer;
    screen_init(cols, rows, atoi(setting("scrollback")));
    uint8_t tmp[65536]; ssize_t k;
    while ((k = read(0, tmp, sizeof tmp)) > 0) feed(tmp, k);
    for (int y = 0; y < T.rows; y++) {
        Buf b = { 0 };
        for (int x = 0; x < T.cols; x++) {
            Cell c = row(y)[x];
            if (c.at & AT_WIDE2) continue;
            char u[4]; buf_add(&b, u, utf8(c.ch, u));
        }
        while (b.n && b.s[b.n - 1] == ' ') b.s[--b.n] = 0;
        printf("%s\n", b.s ? b.s : "");
        free(b.s);
    }
    printf("cursor %d %d\n", T.y, T.x);
    return 0;
}

// HOW main() WORKS: UTF-8 locale (needed for letter widths) -> --feed? run that and stop -> its extension name ->
// ignore broken pipes, catch SIGTERM, make stdin non-blocking -> an 80x24 screen to start -> tell Needle its four
// commands and keys -> THE LOOP: handle queued lines first, then new lines (if a handler queued more, start over);
// draw if a picture is due; wait (poll) for Needle, the shell, or the next picture; read whichever spoke.
// If Needle goes away, hang up the shell and exit.
int main(int argc, char **argv) {
    if (!setlocale(LC_CTYPE, "C.UTF-8")) setlocale(LC_CTYPE, "");    /* (wcwidth: how wide a letter is) */
    if (argc == 4 && !strcmp(argv[1], "--feed")) return feed_mode(atoi(argv[2]), atoi(argv[3]));
    if (getenv("NEEDLE_EXTENSION")) snprintf(NAME, sizeof NAME, "%s", getenv("NEEDLE_EXTENSION"));
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, on_term);
    fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK);
    answer = answer_shell;
    screen_init(80, 24, atoi(setting("scrollback")));
    for (size_t i = 0; i < sizeof COMMANDS / sizeof *COMMANDS; i++) {
        char full[96]; snprintf(full, sizeof full, "%s:%s", NAME, COMMANDS[i].name);
        send("command", full, COMMANDS[i].about, NULL);
        if (COMMANDS[i].key) send("key", COMMANDS[i].key, full, NULL);
    }
    for (;;) {
        if (stopping) { if (S.pid > 0) kill(S.pid, SIGHUP); return 0; }
        while (nqueue) {                          /* lines heard while waiting for a reply */
            Line l = queue[0];
            memmove(queue, queue + 1, sizeof *queue * --nqueue);
            handle(&l); line_free(&l);
        }
        Line l;
        while (next_line(&l)) { handle(&l); line_free(&l); if (nqueue) break; }
        if (nqueue) continue;
        if (S.draw_at && now() >= S.draw_at) draw();
        struct pollfd p[2] = { { 0, POLLIN, 0 }, { S.fd, POLLIN, 0 } };
        int wait = S.draw_at ? (int) ((S.draw_at - now()) * 1000) + 1 : 1000;
        if (wait < 0) wait = 0;
        if (poll(p, S.fd >= 0 ? 2 : 1, wait) < 0) continue;
        if (p[0].revents & (POLLIN | POLLHUP | POLLERR)) { if (!read_needle(false)) { if (S.pid > 0) kill(S.pid, SIGHUP); return 0; } }
        if (S.fd >= 0 && p[1].revents & (POLLIN | POLLHUP | POLLERR)) heard();
    }
}
