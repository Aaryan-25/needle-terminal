/* watch.c: telling Lua when files change on disk (Linux's inotify), so a folder tree, a live preview or a
 * "file changed outside Needle" check never has to keep looking.
 *   watch_add(path) → a number for it (a file, or a folder: then every name in it), or -1 + errno
 *   watch_remove(number)
 *   watch_poll(fn)   called by the loop: fn(path, kind) for each change; kind: "changed", "made", "gone", "moved"
 * Nothing here waits: the inotify line is non-blocking.
 */
#include "needle.h"
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

#define MAX_WATCHES 256
static int fd = -1;
static struct { int wd; char path[1024]; } watches[MAX_WATCHES];
static int nwatches;

int watch_add(const char *path) {
    if (fd < 0) {
        fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        if (fd < 0) return -1;
    }
    if (strlen(path) >= sizeof watches[0].path) { errno = ENAMETOOLONG; return -1; }
    if (nwatches == MAX_WATCHES) { errno = ENOSPC; return -1; }
    int wd = inotify_add_watch(fd, path, IN_CLOSE_WRITE | IN_MODIFY | IN_CREATE | IN_DELETE | IN_DELETE_SELF |
                                         IN_MOVED_FROM | IN_MOVED_TO | IN_MOVE_SELF | IN_ATTRIB);
    if (wd < 0) return -1;
    for (int i = 0; i < nwatches; i++) if (watches[i].wd == wd) return wd;   /* already watched: same number */
    watches[nwatches].wd = wd;
    snprintf(watches[nwatches].path, sizeof watches[nwatches].path, "%s", path);
    nwatches++;
    return wd;
}

void watch_remove(int wd) {
    for (int i = 0; i < nwatches; i++)
        if (watches[i].wd == wd) {
            inotify_rm_watch(fd, wd);
            watches[i] = watches[--nwatches];
            return;
        }
}

void watch_poll(void (*fn)(const char *path, const char *kind)) {
    if (fd < 0 || nwatches == 0) return;
    char buf[8192] __attribute__((aligned(__alignof__(struct inotify_event))));
    for (int rounds = 0; rounds < 8; rounds++) {               /* at most 64 KB of news per frame */
        ssize_t n = read(fd, buf, sizeof buf);
        if (n <= 0) return;
        for (char *p = buf; p < buf + n;) {
            struct inotify_event *e = (struct inotify_event *) p;
            p += sizeof *e + e->len;
            const char *base = NULL;
            for (int i = 0; i < nwatches; i++) if (watches[i].wd == e->wd) base = watches[i].path;
            if (!base) continue;
            char path[2048];
            if (e->len && e->name[0]) snprintf(path, sizeof path, "%s/%s", base, e->name);
            else snprintf(path, sizeof path, "%s", base);
            const char *kind = (e->mask & (IN_CREATE | IN_MOVED_TO)) ? "made"
                             : (e->mask & (IN_DELETE | IN_DELETE_SELF)) ? "gone"
                             : (e->mask & (IN_MOVED_FROM | IN_MOVE_SELF)) ? "moved" : "changed";
            fn(path, kind);
        }
    }
}
