/* programs.c: starting other programs and talking to them through pipes.
 * A pipe is a one-way line between two programs. Each program gets three: one to hear Needle (its input),
 * one to answer (its output) and one for complaints (its errors). Nothing here ever waits: reading gives what
 * has arrived so far, and writing takes only what fits right now (the rest is the caller's to try again), so a
 * slow or stuck program can never freeze Needle.
 * The bridge (lua/bridge.lua) and any extension that runs a program use this, through nc.run().
 */
// HOW THIS FILE FITS: door.c's nc.run() calls program_start, then Lua reads/writes through the other
// functions every tick. main.c asks programs_running() so it ticks faster while any program is running.
#define _GNU_SOURCE                                           /* for execvpe */
#include "needle.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

struct Program {
    pid_t pid;
    int in, out, err;           /* our ends of its three pipes; -1 once closed */
    bool done;
    int code;                   /* its exit code once done (128+N when killed by signal N) */
};

// How many started programs haven't ended yet (counted up in program_start, down when one is collected).
static int running;

// nonblocking(): reads and writes on this pipe return at once instead of waiting; FD_CLOEXEC = the pipe is
// not passed on to other programs Needle starts later. close_pair(): closes both ends of a pipe if open.
static void nonblocking(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); fcntl(fd, F_SETFD, FD_CLOEXEC); }
static void close_pair(int p[2]) { if (p[0] >= 0) close(p[0]); if (p[1] >= 0) close(p[1]); }

/* after fork only "async-signal-safe" calls are allowed (Needle has threads): no printf, no malloc */
// Prints a complaint from inside the new program (before it really starts), using only write(), which is safe there.
static void child_says(const char *a, const char *b) {
    if (write(2, a, strlen(a)) < 0 || write(2, b, strlen(b)) < 0 || write(2, "\n", 1) < 0) {}
}

// HOW program_start() WORKS, in order:
// 1. make three pipes (input, output, errors). If any fails: close them all and report why.
// 2. build the environment: every variable Needle has, except those `env` replaces, then the `env` ones.
// 3. block all signals, fork (make a copy of Needle), then unblock in the parent.
// 4. in the copy (pid == 0): connect the pipes to 0/1/2, give it its own process group, put signals back to
//    normal, go into `cwd`, then become the program (execvpe). If it can't: exit 126 (folder) or 127 (program).
// 5. in Needle: keep our ends of the pipes, make them non-blocking, count it as running, return it.
Program *program_start(const char *const argv[], const char *cwd, const char *const env[], char *err, int errlen) {
    int pin[2] = { -1, -1 }, pout[2] = { -1, -1 }, perr[2] = { -1, -1 };
    if (pipe(pin) || pipe(pout) || pipe(perr)) {
        snprintf(err, errlen, "no pipes: %s", strerror(errno));
        close_pair(pin); close_pair(pout); close_pair(perr);
        return NULL;
    }
    /* the environment is made before fork: the parent's, plus the extra "KEY=VALUE"s (which win) */
    int n = 0, extra = 0;
    while (environ[n]) n++;
    while (env && env[extra]) extra++;
    char **envp = calloc(n + extra + 1, sizeof *envp);
    int k = 0;
    // For each existing variable: if an extra one has the same name (compared up to and including "="),
    // leave the old one out, because the extra one wins.
    for (int i = 0; i < n; i++) {
        bool replaced = false;
        for (int j = 0; j < extra; j++) {
            const char *eq = strchr(env[j], '=');
            size_t len = eq ? (size_t) (eq - env[j]) + 1 : strlen(env[j]);
            if (!strncmp(environ[i], env[j], len)) replaced = true;
        }
        if (!replaced) envp[k++] = environ[i];
    }
    for (int j = 0; j < extra; j++) envp[k++] = (char *) env[j];

    /* signals are held back across fork, so one sent the instant after start reaches the program, not our handler */
    sigset_t all, before;
    sigfillset(&all);
    sigprocmask(SIG_BLOCK, &all, &before);
    pid_t pid = fork();
    if (pid != 0) sigprocmask(SIG_SETMASK, &before, NULL);
    if (pid < 0) {
        snprintf(err, errlen, "couldn't start: %s", strerror(errno));
        free(envp); close_pair(pin); close_pair(pout); close_pair(perr);
        return NULL;
    }
    if (pid == 0) {                                           /* the new program's side */
        dup2(pin[0], 0); dup2(pout[1], 1); dup2(perr[1], 2);
        close_pair(pin); close_pair(pout); close_pair(perr);
        setpgid(0, 0);                                        /* its own group: killing it kills its children too */
        signal(SIGPIPE, SIG_DFL);                             /* Needle's own signal handling isn't the program's */
        signal(SIGTERM, SIG_DFL); signal(SIGINT, SIG_DFL);
        sigprocmask(SIG_SETMASK, &before, NULL);              /* (a kill that came early arrives now, and works) */
        if (cwd && *cwd && chdir(cwd)) { child_says("can't go into the folder ", cwd); _exit(126); }
        execvpe(argv[0], (char *const *) argv, envp);
        child_says("can't run ", argv[0]);
        _exit(127);
    }
    setpgid(pid, pid);                                        /* the parent too: a kill right away can't miss */
    free(envp);
    close(pin[0]); close(pout[1]); close(perr[1]);
    Program *p = calloc(1, sizeof *p);
    p->pid = pid; p->in = pin[1]; p->out = pout[0]; p->err = perr[0];
    nonblocking(p->in); nonblocking(p->out); nonblocking(p->err);
    running++;
    return p;
}

/* → bytes taken (0 when its pipe is full right now), -1 when it stopped listening */
// If its input is already closed: -1. Otherwise write what fits: bytes written; 0 if the pipe is full right
// now (try later); any other error means it stopped listening, so close our end and return -1.
int program_write(Program *p, const char *data, int len) {
    if (p->in < 0) return -1;
    int n = (int) write(p->in, data, len);
    if (n >= 0) return n;
    if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) return 0;
    close(p->in); p->in = -1;                                 /* EPIPE: it closed its input or ended */
    return -1;
}

// Reads from its output (or its errors if err_stream). Got bytes: return how many. Nothing yet: 0.
// End of file (0 bytes) or an error: the program closed its end, so close ours and return -1.
int program_read(Program *p, bool err_stream, char *buf, int len) {
    int *fd = err_stream ? &p->err : &p->out;
    if (*fd < 0) return -1;
    int n = (int) read(*fd, buf, len);
    if (n > 0) return n;
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) return 0;
    close(*fd); *fd = -1;                                     /* it closed its end */
    return -1;
}

// Asks Linux, without waiting (WNOHANG), whether it ended. If so: mark it done, count it out of `running`,
// and keep its exit code (128 + signal number if a signal ended it). Returns true while it still runs.
bool program_alive(Program *p, int *exit_code) {
    if (!p->done) {
        int status;
        if (waitpid(p->pid, &status, WNOHANG) == p->pid) {
            p->done = true; running--;
            p->code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        }
    }
    if (exit_code) *exit_code = p->code;
    return !p->done;
}

// Closes its input: the program then reads "end of file", which tells many programs to finish.
void program_close_input(Program *p) { if (p->in >= 0) { close(p->in); p->in = -1; } }

// Sends a signal to its whole group (-pid), so programs it started stop too; if that fails, just to it.
static void signal_it(Program *p, int sig) {
    if (kill(-p->pid, sig) != 0) kill(p->pid, sig);           /* its group, or (if that's gone) just it */
}

void program_kill(Program *p) { if (!p->done) signal_it(p, SIGTERM); }

/* stop it for good: politely, then (after 0.2 s) not; collects it so no zombie stays */
// HOW program_free() WORKS: if still running: close its input, ask it to stop (SIGTERM), wait up to
// 20 x 10 ms, and if it's still there, force it (SIGKILL) and collect it. Then close all pipes and free it.
// Note: this can pause Needle for up to 0.2 s.
void program_free(Program *p) {
    if (!p) return;
    if (!p->done) {
        program_close_input(p);
        signal_it(p, SIGTERM);
        for (int i = 0; i < 20 && program_alive(p, NULL); i++) SDL_Delay(10);
        if (!p->done) { signal_it(p, SIGKILL); waitpid(p->pid, NULL, 0); running--; p->done = true; }
    }
    if (p->in >= 0) close(p->in);
    if (p->out >= 0) close(p->out);
    if (p->err >= 0) close(p->err);
    free(p);
}

int programs_running(void) { return running; }
