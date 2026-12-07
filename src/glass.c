/* glass.c: showing the canvas on the screen, the only file that talks to the GPU.
 *
 * Two ways, chosen once at start:
 *   GPU    OpenGL ES 3: the canvas becomes a texture and is drawn through a fragment shader, "the glass".
 *          The plain glass shows it as it is; an extension can put its own shader there (a CRT, a blur, a
 *          colour change …) with nc.glass(source), and feed it numbers with nc.glass_value(name, number).
 *   PLAIN  SDL's own 2D drawing (works with no graphics driver at all). nc.glass() then answers "no GPU".
 *
 * A glass shader gets these, already declared:
 *   uniform sampler2D u_screen;  the canvas          in vec2 v_uv;   where on the screen (0..1, top-left 0,0)
 *   uniform vec2 u_size;         the canvas in pixels  out vec4 color; what to show there
 *   uniform float u_time;        seconds since start
 *   uniform sampler2D u_previous;  what the glass showed last frame (for burn-in, trails, phosphor glow)
 * and every value set with nc.glass_value(NAME, a [, b, c, d]) is there once you declare it:
 * `uniform float NAME;` for one number, vec2 / vec3 / vec4 for two to four.
 */
#include "needle.h"
#include <GLES3/gl3.h>
#include <stdio.h>
#include <string.h>

static SDL_Window *win;
static SDL_GLContext gl;              /* GPU way */
static SDL_Renderer *ren;             /* PLAIN way */
static SDL_Texture *tex_plain;
static GLuint prog, prog_plain, tex, prev_tex, vbo, vao;
static int tex_w, tex_h, prev_w, prev_h;
static double started;

#define MAX_VALUES 64
static struct { char name[48]; float v[4]; int n; } values[MAX_VALUES];
static int nvalues;

static const char *VERTEX =
    "#version 300 es\n"
    "in vec2 pos; out vec2 v_uv;\n"
    "void main() { v_uv = vec2(pos.x * 0.5 + 0.5, 0.5 - pos.y * 0.5); gl_Position = vec4(pos, 0.0, 1.0); }\n";

static const char *HEADER =
    "#version 300 es\n"
    "precision mediump float;\n"
    "uniform sampler2D u_screen; uniform sampler2D u_previous; uniform vec2 u_size; uniform float u_time;\n"
    "in vec2 v_uv; out vec4 color;\n"
    "#line 1\n";                                    /* so errors count lines from the top of the extension's shader */

static const char *PLAIN_GLASS = "void main() { color = texture(u_screen, v_uv); }\n";

/* ------------------------------------------------------------------ shaders */
static GLuint compile(GLenum kind, const char *a, const char *b, char *err, int errlen) {
    GLuint s = glCreateShader(kind);
    const char *parts[2] = { a, b ? b : "" };
    glShaderSource(s, 2, parts, NULL);
    glCompileShader(s);
    GLint ok; glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) { glGetShaderInfoLog(s, errlen, NULL, err); glDeleteShader(s); return 0; }
    return s;
}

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

/* ------------------------------------------------------------------ opening the window */
static bool start_gpu(void) {
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
    gl = SDL_GL_CreateContext(win);
    if (!gl) return false;
    SDL_GL_SetSwapInterval(1);
    char err[512];
    prog_plain = prog = link_glass(PLAIN_GLASS, err, sizeof err);
    if (!prog) { fprintf(stderr, "needle: the plain glass didn't compile: %s\n", err); SDL_GL_DestroyContext(gl); gl = NULL; return false; }
    static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
    glGenVertexArrays(1, &vao); glBindVertexArray(vao);
    glGenBuffers(1, &vbo); glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, 0);
    GLuint both[2];
    glGenTextures(2, both);
    tex = both[0]; prev_tex = both[1];
    for (int i = 0; i < 2; i++) {
        glBindTexture(GL_TEXTURE_2D, both[i]);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    }
    glBindTexture(GL_TEXTURE_2D, prev_tex);                   /* black until the first frame is kept */
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB, 1, 1, 0, GL_RGB, GL_UNSIGNED_BYTE, (const unsigned char[3]){ 0, 0, 0 });
    glBindTexture(GL_TEXTURE_2D, tex);
    return true;
}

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

/* ------------------------------------------------------------------ the glass an extension asks for */
const char *glass_shader(const char *fragment) {
    static char err[1024];
    if (!gl) return "no GPU here (Needle is drawing plain), so there is no glass to change";
    if (!fragment || !*fragment) {
        if (prog != prog_plain) glDeleteProgram(prog);
        prog = prog_plain;
        return NULL;
    }
    GLuint p = link_glass(fragment, err, sizeof err);
    if (!p) return err;                       /* the old glass stays: a broken shader never blanks the screen */
    if (prog != prog_plain) glDeleteProgram(prog);
    prog = p;
    return NULL;
}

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

/* ------------------------------------------------------------------ showing */
void glass_show(void) {
    if (gl) {
        glBindTexture(GL_TEXTURE_2D, tex);
        if (tex_w != CV.w || tex_h != CV.h) {
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, CV.w, CV.h, 0, GL_RGBA, GL_UNSIGNED_BYTE, CV.px);
            tex_w = CV.w; tex_h = CV.h;
        } else glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, CV.w, CV.h, GL_RGBA, GL_UNSIGNED_BYTE, CV.px);
        glViewport(0, 0, CV.w, CV.h);
        glUseProgram(prog);
        glUniform1i(glGetUniformLocation(prog, "u_screen"), 0);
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
        GLint prev_at = glGetUniformLocation(prog, "u_previous");
        if (prev_at >= 0) {                                   /* only when the glass asks for last frame */
            glActiveTexture(GL_TEXTURE1);
            glBindTexture(GL_TEXTURE_2D, prev_tex);
            glUniform1i(prev_at, 1);
            glActiveTexture(GL_TEXTURE0);
        }
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        if (prev_at >= 0) {                                   /* keep this frame for the next one */
            glBindTexture(GL_TEXTURE_2D, prev_tex);
            if (prev_w != CV.w || prev_h != CV.h) {
                glCopyTexImage2D(GL_TEXTURE_2D, 0, GL_RGB, 0, 0, CV.w, CV.h, 0);
                prev_w = CV.w; prev_h = CV.h;
            } else glCopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, CV.w, CV.h);
            glBindTexture(GL_TEXTURE_2D, tex);
        }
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

void glass_end(void) {
    if (gl) SDL_GL_DestroyContext(gl);
    if (tex_plain) SDL_DestroyTexture(tex_plain);
    if (ren) SDL_DestroyRenderer(ren);
}
