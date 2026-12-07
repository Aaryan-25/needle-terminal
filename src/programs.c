/* programs.c: starting other programs and talking to them through pipes.
 * A pipe is a one-way line between two programs. Each program gets three: one to hear Needle (its input),
 * one to answer (its output) and one for complaints (its errors). Nothing here ever waits: reading gives what
 * has arrived so far, so a slow or stuck program can never freeze Needle.
 * The bridge (lua/bridge.lua) and any extension that runs a program use this, through nc.run().
 */
#include "needle.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

struct Program {
    pid_t pid;
    int in, out, err;           /* our ends of its three pipes; -1 once closed */
    bool done;
    int code;                   /* its exit code once done (128+N when killed by signal N) */
};

static int running;

static void nonblocking(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); fcntl(fd, F_SETFD, FD_CLOEXEC); }

Program *program_start(const char *const argv[], const char *cwd, const char *const env[], char *err, int errlen) {
    int pin[2], pout[2], perr[2];
    if (pipe(pin) || pipe(pout) || pipe(perr)) { snprintf(err, errlen, "no pipes: %s", strerror(errno)); return NULL; }
    pid_t pid = fork();
    if (pid < 0) { snprintf(err, errlen, "couldn't start: %s", strerror(errno)); return NULL; }
    if (pid == 0) {                                           /* the new program's side */
        dup2(pin[0], 0); dup2(pout[1], 1); dup2(perr[1], 2);
        close(pin[0]); close(pin[1]); close(pout[0]); close(pout[1]); close(perr[0]); close(perr[1]);
        setpgid(0, 0);                                        /* its own group: killing it kills its children too */
        if (cwd && *cwd && chdir(cwd)) { fprintf(stderr, "can't go into %s: %s\n", cwd, strerror(errno)); _exit(126); }
        for (int i = 0; env && env[i]; i++) putenv((char *) env[i]);
        execvp(argv[0], (char *const *) argv);
        fprintf(stderr, "can't run %s: %s\n", argv[0], strerror(errno));
        _exit(127);
    }
    close(pin[0]); close(pout[1]); close(perr[1]);
    Program *p = calloc(1, sizeof *p);
    p->pid = pid; p->in = pin[1]; p->out = pout[0]; p->err = perr[0];
    nonblocking(p->in); nonblocking(p->out); nonblocking(p->err);
    running++;
    return p;
}

int program_write(Program *p, const char *data, int len) {
    if (p->in < 0) return -1;
    int n = (int) write(p->in, data, len);
    if (n < 0) return (errno == EAGAIN || errno == EWOULDBLOCK) ? 0 : -1;
    return n;
}

int program_read(Program *p, bool err_stream, char *buf, int len) {
    int *fd = err_stream ? &p->err : &p->out;
    if (*fd < 0) return -1;
    int n = (int) read(*fd, buf, len);
    if (n > 0) return n;
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
    close(*fd); *fd = -1;                                     /* it closed its end */
    return -1;
}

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

void program_close_input(Program *p) { if (p->in >= 0) { close(p->in); p->in = -1; } }

void program_kill(Program *p) { if (!p->done) kill(-p->pid, SIGTERM); }

void program_free(Program *p) {
    if (!p) return;
    if (!p->done) {                                           /* still going: stop it and collect it */
        kill(-p->pid, SIGKILL);
        waitpid(p->pid, NULL, 0);
        running--;
    }
    if (p->in >= 0) close(p->in);
    if (p->out >= 0) close(p->out);
    if (p->err >= 0) close(p->err);
    free(p);
}

int programs_running(void) { return running; }
