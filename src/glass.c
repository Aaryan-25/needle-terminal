/* glass.c: showing the canvas on the screen, the only file that talks to the GPU.
 *
 * Two ways, chosen once at start:
 *   GPU    OpenGL ES 3: the canvas becomes a texture and goes through "the glass" on its way to the screen.
 *          The glass is made of layers: each is a fragment shader with a name (in Lua, the extension's own name)
 *          and an order. The canvas goes through the layers from the lowest order to the highest; each layer
 *          sees what the one before made. With no layers, the canvas is shown as it is.
 *   PLAIN  SDL's own 2D drawing (works with no graphics driver at all). nc.glass() then answers "no GPU".
 *
 * A layer's shader gets these, already declared:
 *   uniform sampler2D u_screen;    what's under it (the canvas, or the layer before)
 *   uniform sampler2D u_previous;  what this same layer made last frame (for burn-in, trails, phosphor glow)
 *   uniform vec2 u_size;           the canvas in pixels       uniform float u_time;   seconds since start
 *   in vec2 v_uv;                  where on the screen (0..1, top-left 0,0)   out vec4 color;   what to show there
 * and every value set with nc.glass_value(NAME, a [, b, c, d]) is there once declared: `uniform float NAME;` for
 * one number, vec2 / vec3 / vec4 for two to four (values are shared by all layers).
 */
// HOW THIS FILE FITS: main.c calls glass_open once, then glass_show after each drawing. door.c gives Lua
// nc.glass / nc.glass_value / the layer list, which call glass_layer, glass_value and glass_layers.
// It only reads the canvas (CV, from canvas.c); it never draws on it.
#include "needle.h"
#include <GLES3/gl3.h>
#include <stdio.h>
#include <string.h>

// Only one of `gl` (GPU way) or `ren` (plain way) is ever set; everything below checks which.
// canvas_tex = the canvas copied to the GPU; vao/vbo = one rectangle covering the screen;
// tex_w/tex_h = the size the screen texture was last made at; started = when the glass began (for u_time).
static SDL_Window *win;
static SDL_GLContext gl;              /* GPU way */
static SDL_Renderer *ren;             /* PLAIN way */
static SDL_Texture *tex_plain;
static GLuint prog_plain, canvas_tex, vbo, vao;
static int tex_w, tex_h;
static double started;

// The values extensions set with nc.glass_value: a name and 1 to 4 numbers, sent to every layer's shader.
#define MAX_VALUES 64
static struct { char name[48]; float v[4]; int n; } values[MAX_VALUES];
static int nvalues;

/* a layer: its program, and two textures it draws into in turn (this frame / last frame) */
#define MAX_LAYERS 16
typedef struct {
    char name[48];
    double order;
    GLuint prog, tex[2], fbo[2];
    int now, w, h;
} Layer;
static Layer layers[MAX_LAYERS];
static int nlayers;

/* u_flip: drawing into a layer's texture keeps the canvas's way up (top row first), like the canvas itself */
// VERTEX: the tiny GPU program that places the full-screen rectangle and tells each pixel where it is (v_uv).
// HEADER: put in front of every layer's shader, so extension writers don't have to declare these themselves.
// PLAIN_GLASS: the "do nothing" shader: shows the picture as it is (also used for the final step to the screen).
static const char *VERTEX =
    "#version 300 es\n"
    "in vec2 pos; out vec2 v_uv; uniform float u_flip;\n"
    "void main() { v_uv = vec2(pos.x * 0.5 + 0.5, 0.5 - pos.y * 0.5); gl_Position = vec4(pos.x, pos.y * u_flip, 0.0, 1.0); }\n";

static const char *HEADER =
    "#version 300 es\n"
    "precision mediump float;\n"
    "uniform sampler2D u_screen; uniform sampler2D u_previous; uniform vec2 u_size; uniform float u_time;\n"
    "in vec2 v_uv; out vec4 color;\n"
    "#line 1\n";                                    /* so errors count lines from the top of the extension's shader */

static const char *PLAIN_GLASS = "void main() { color = texture(u_screen, v_uv); }\n";

/* ------------------------------------------------------------------ shaders */
// Compiles one GPU program part from two pieces of text (header + body). On failure: copy the GPU's error
// message into `err` and return 0.
static GLuint compile(GLenum kind, const char *a, const char *b, char *err, int errlen) {
    GLuint s = glCreateShader(kind);
    const char *parts[2] = { a, b ? b : "" };
    glShaderSource(s, 2, parts, NULL);
    glCompileShader(s);
    GLint ok; glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) { glGetShaderInfoLog(s, errlen, NULL, err); glDeleteShader(s); return 0; }
    return s;
}

// Makes a full GPU program: compile the vertex part and the fragment part (HEADER + the extension's text),
// join them (link), and return it. Any failure returns 0 with the reason in `err`, and cleans up.
static GLuint link_glass(const char *fragment, char *err, int errlen) {
    GLuint v = compile(GL_VERTEX_SHADER, VERTEX, NULL, err, errlen);
    if (!v) return 0;
    GLuint f = compile(GL_FRAGMENT_SHADER, HEADER, fragment, err, errlen);
    if (!f) { glDeleteShader(v); return 0; }
    GLuint p = glCreateProgram();
    glAttachShader(p, v); glAttachShader(p, f);
    glBindAttribLocation(p, 0, "pos");
    glLinkProgram(p);
    glDeleteShader(v); glDeleteShader(f);
    GLint ok; glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) { glGetProgramInfoLog(p, errlen, NULL, err); glDeleteProgram(p); return 0; }
    return p;
}

// Smooth scaling, and no wrapping at the edges (a pixel past the edge repeats the edge, not the other side).
static void texture_settings(void) {
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
}

/* ------------------------------------------------------------------ opening the window */
// HOW start_gpu() WORKS: ask for OpenGL ES 3.0 -> make the context (no: fail) -> wait for the screen's refresh
// (SwapInterval 1, so no tearing) -> build the plain glass (it must compile, or the GPU way is given up) ->
// upload the full-screen rectangle -> make the canvas texture.
static bool start_gpu(void) {
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
    gl = SDL_GL_CreateContext(win);
    if (!gl) return false;
    SDL_GL_SetSwapInterval(1);
    char err[512];
    prog_plain = link_glass(PLAIN_GLASS, err, sizeof err);
    if (!prog_plain) { fprintf(stderr, "needle: the plain glass didn't compile: %s\n", err); SDL_GL_DestroyContext(gl); gl = NULL; return false; }
    static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
    glGenVertexArrays(1, &vao); glBindVertexArray(vao);
    glGenBuffers(1, &vbo); glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, 0);
    glGenTextures(1, &canvas_tex);
    glBindTexture(GL_TEXTURE_2D, canvas_tex);
    texture_settings();
    return true;
}

// HOW glass_open() WORKS: if the GPU is wanted, try a GPU window first; if anything fails, close it and say so.
// Then (or if the GPU wasn't wanted) make a normal window with SDL's own 2D drawing. NULL if even that fails.
SDL_Window *glass_open(const char *title, int w, int h, bool want_gpu) {
    started = now_seconds();
    SDL_WindowFlags flags = SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (want_gpu) {
        win = SDL_CreateWindow(title, w, h, flags | SDL_WINDOW_OPENGL);
        if (win && start_gpu()) return win;
        if (win) SDL_DestroyWindow(win);
        fprintf(stderr, "needle: no OpenGL ES 3 here, drawing plain (%s)\n", SDL_GetError());
    }
    win = SDL_CreateWindow(title, w, h, flags);
    if (!win) return NULL;
    ren = SDL_CreateRenderer(win, NULL);
    if (!ren) { SDL_DestroyWindow(win); win = NULL; return NULL; }
    return win;
}

bool glass_gpu(void) { return gl != NULL; }

/* ------------------------------------------------------------------ layers */
// Gives back a layer's GPU program, and its two textures if they were made (w != 0 means they were).
static void free_layer(Layer *l) {
    glDeleteProgram(l->prog);
    if (l->w) { glDeleteFramebuffers(2, l->fbo); glDeleteTextures(2, l->tex); }
}

/* glass_layer(name, fragment, order): add or change the layer called name; "" removes it. NULL = it worked. */
// HOW glass_layer() WORKS: no GPU -> refuse. Name too long -> refuse. Find a layer with that name.
// Empty shader -> remove that layer (slide the others down) and stop.
// Otherwise compile the new shader; if it fails, return the error and keep the old layer as it was.
// Existing layer -> swap in the new program and order. New layer -> add it (max 16).
// Last, sort the layers by order (insertion sort: equal orders keep the order they were added in).
const char *glass_layer(const char *name, const char *fragment, double order) {
    static char err[1024];
    if (!gl) return "no GPU here (Needle is drawing plain), so there is no glass";
    if (strlen(name) >= sizeof layers[0].name) return "the layer's name is too long (47 letters at most)";
    int at = -1;
    for (int i = 0; i < nlayers; i++) if (!strcmp(layers[i].name, name)) at = i;
    if (!fragment || !*fragment) {                            /* remove it */
        if (at >= 0) { free_layer(&layers[at]); memmove(&layers[at], &layers[at + 1], (nlayers - at - 1) * sizeof(Layer)); nlayers--; }
        return NULL;
    }
    GLuint p = link_glass(fragment, err, sizeof err);
    if (!p) return err;                                       /* the old layer stays: a broken shader never blanks the screen */
    if (at >= 0) {                                            /* a new shader for the same layer: its textures stay */
        glDeleteProgram(layers[at].prog);
        layers[at].prog = p;
        layers[at].order = order;
    } else {
        if (nlayers == MAX_LAYERS) { glDeleteProgram(p); return "too many glass layers (16 at most)"; }
        Layer *l = &layers[nlayers++];
        memset(l, 0, sizeof *l);
        snprintf(l->name, sizeof l->name, "%s", name);
        l->prog = p; l->order = order;
    }
    for (int i = 1; i < nlayers; i++)                         /* keep them in order (stable: same order keeps who came first) */
        for (int j = i; j > 0 && layers[j - 1].order > layers[j].order; j--) {
            Layer t = layers[j]; layers[j] = layers[j - 1]; layers[j - 1] = t;
        }
    return NULL;
}

// Sets a named value: if the name exists, replace its numbers; else add it (max 64 names).
// Note: it trusts n to be 1..4 (door.c checks this); more would write past the 4 places.
const char *glass_value(const char *name, const float *v, int n) {
    if (strlen(name) >= sizeof values[0].name) return "the name is too long (47 letters at most)";
    for (int i = 0; i < nvalues; i++)
        if (!strcmp(values[i].name, name)) { memcpy(values[i].v, v, sizeof(float) * n); values[i].n = n; return NULL; }
    if (nvalues == MAX_VALUES) return "too many different values (64 at most)";
    snprintf(values[nvalues].name, sizeof values[nvalues].name, "%s", name);
    memcpy(values[nvalues].v, v, sizeof(float) * n);
    values[nvalues++].n = n;
    return NULL;
}

/* (re)make a layer's two textures when the canvas size changed; they start black */
// If the canvas is the same size as the layer's textures, nothing to do. Otherwise throw the old textures away
// and make two new ones the canvas's size, each cleared to black, each attached to its own "framebuffer"
// (a target the GPU can draw into). now = 0 starts the this-frame/last-frame swap again.
static void size_layer(Layer *l) {
    if (l->w == CV.w && l->h == CV.h) return;
    if (l->w) { glDeleteFramebuffers(2, l->fbo); glDeleteTextures(2, l->tex); }
    glGenTextures(2, l->tex);
    glGenFramebuffers(2, l->fbo);
    for (int i = 0; i < 2; i++) {
        glBindTexture(GL_TEXTURE_2D, l->tex[i]);
        texture_settings();
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, CV.w, CV.h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
        glBindFramebuffer(GL_FRAMEBUFFER, l->fbo[i]);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, l->tex[i], 0);
        glClearColor(0, 0, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT);
    }
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    l->w = CV.w; l->h = CV.h; l->now = 0;
}

/* one pass: `input` through `prog`, into the bound framebuffer */
// HOW pass() WORKS: use the program -> the input picture goes on texture slot 0 (u_screen) -> if the shader uses
// u_previous, last frame's picture goes on slot 1 (or the input, when there is none) -> set flip, size, time,
// and every named value the shader declared (a value it didn't declare is skipped) -> draw the rectangle.
static void pass(GLuint prog, GLuint input, GLuint previous, float flip) {
    glUseProgram(prog);
    glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, input);
    glUniform1i(glGetUniformLocation(prog, "u_screen"), 0);
    GLint prev_at = glGetUniformLocation(prog, "u_previous");
    if (prev_at >= 0) {
        glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, previous ? previous : input);
        glUniform1i(prev_at, 1);
        glActiveTexture(GL_TEXTURE0);
    }
    glUniform1f(glGetUniformLocation(prog, "u_flip"), flip);
    glUniform2f(glGetUniformLocation(prog, "u_size"), CV.w, CV.h);
    glUniform1f(glGetUniformLocation(prog, "u_time"), (float) (now_seconds() - started));
    for (int i = 0; i < nvalues; i++) {
        GLint at = glGetUniformLocation(prog, values[i].name);
        const float *v = values[i].v;
        if (at < 0) continue;
        if (values[i].n == 1) glUniform1f(at, v[0]);
        else if (values[i].n == 2) glUniform2f(at, v[0], v[1]);
        else if (values[i].n == 3) glUniform3f(at, v[0], v[1], v[2]);
        else glUniform4f(at, v[0], v[1], v[2], v[3]);
    }
    glBindVertexArray(vao);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

/* ------------------------------------------------------------------ showing */
// HOW glass_show() WORKS, GPU way: copy the canvas into canvas_tex (remake it if the size changed) -> for each
// layer in order: make sure its textures fit, draw (input -> this frame's texture, with last frame's as
// u_previous), the result becomes the next layer's input, and swap this/last frame -> finally draw the last
// result to the screen with the plain glass and swap the window's picture.
// Plain way (no GPU): (re)make an SDL texture if needed, copy the canvas in, draw it stretched to the window.
void glass_show(void) {
    if (gl) {
        glBindTexture(GL_TEXTURE_2D, canvas_tex);
        if (tex_w != CV.w || tex_h != CV.h) {
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, CV.w, CV.h, 0, GL_RGBA, GL_UNSIGNED_BYTE, CV.px);
            tex_w = CV.w; tex_h = CV.h;
        } else glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, CV.w, CV.h, GL_RGBA, GL_UNSIGNED_BYTE, CV.px);
        glViewport(0, 0, CV.w, CV.h);
        GLuint input = canvas_tex;
        for (int i = 0; i < nlayers; i++) {                   /* the canvas through each layer, in order */
            Layer *l = &layers[i];
            size_layer(l);
            glBindFramebuffer(GL_FRAMEBUFFER, l->fbo[l->now]);
            pass(l->prog, input, l->tex[1 - l->now], -1.0f);  /* (its texture from last frame is u_previous) */
            input = l->tex[l->now];
            l->now = 1 - l->now;
        }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        pass(prog_plain, input, 0, 1.0f);
        SDL_GL_SwapWindow(win);
        return;
    }
    if (!tex_plain || tex_w != CV.w || tex_h != CV.h) {
        if (tex_plain) SDL_DestroyTexture(tex_plain);
        tex_plain = SDL_CreateTexture(ren, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STREAMING, CV.w, CV.h);
        tex_w = CV.w; tex_h = CV.h;
    }
    SDL_UpdateTexture(tex_plain, NULL, CV.px, CV.w * 4);
    SDL_RenderTexture(ren, tex_plain, NULL, NULL);
    SDL_RenderPresent(ren);
}

/* the glass's layers, in the order the canvas goes through them (for the menu) */
// Fills in the layers' names and orders (at most `max`) for the menu, and returns how many.
int glass_layers(const char **names, double *orders, int max) {
    int n = nlayers < max ? nlayers : max;
    for (int i = 0; i < n; i++) { names[i] = layers[i].name; orders[i] = layers[i].order; }
    return n;
}

// At the end: free the layers and the GPU context, or the plain texture and renderer.
void glass_end(void) {
    if (gl) { for (int i = 0; i < nlayers; i++) free_layer(&layers[i]); SDL_GL_DestroyContext(gl); }
    if (tex_plain) SDL_DestroyTexture(tex_plain);
    if (ren) SDL_DestroyRenderer(ren);
}
