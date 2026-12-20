/* watch.c: telling Lua when files change on disk (Linux's inotify), so a folder tree, a live preview or a
 * "file changed outside Needle" check never has to keep looking.
 *   watch_add(path) → a number for it (a file, or a folder: then every name in it), or -1 + errno
 *   watch_remove(number)
 *   watch_poll(fn)   called by the loop: fn(path, kind) for each change; kind: "changed", "made", "gone", "moved"
 * Nothing here waits: the inotify line is non-blocking.
 */
// HOW THIS FILE FITS: door.c gives Lua nc.watch / nc.unwatch, which call watch_add / watch_remove.
// The main loop (through door.c) calls watch_poll often, and each change becomes an event for Lua.
#include "needle.h"
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

// fd = the one inotify "line" from Linux (-1 until the first watch). watches[] remembers which number
// (wd) belongs to which path, so a change can be reported with its path. At most 256 at once.
#define MAX_WATCHES 256
static int fd = -1;
static struct { int wd; char path[1024]; } watches[MAX_WATCHES];
static int nwatches;

// HOW watch_add() WORKS: open inotify the first time -> refuse paths too long for the list (ENAMETOOLONG)
// -> refuse when the list is full (ENOSPC) -> ask Linux to watch for writes, new/removed/moved names and
// attribute changes -> if Linux gives a number we already have (same file twice), return it without adding
// a second entry -> otherwise remember (number, path) and return the number.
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

// Finds the entry, tells Linux to stop, and fills its hole with the last entry (order doesn't matter).
void watch_remove(int wd) {
    for (int i = 0; i < nwatches; i++)
        if (watches[i].wd == wd) {
            inotify_rm_watch(fd, wd);
            watches[i] = watches[--nwatches];
            return;
        }
}

// HOW watch_poll() WORKS: nothing to do if no watches. Read the news in up to 8 rounds of 8 KB (so a flood
// of changes can't hold up one frame). Each news item names a watch number (wd) and maybe a name inside a
// folder. Find the path for that number (unknown number: skip it), build "folder/name", then decide the kind:
// created or moved here = "made"; deleted = "gone"; moved away = "moved"; anything else = "changed".
// The order of those checks matters: an item with several flags gets the first that matches.
// `buf` must be aligned like inotify_event, because the items are read straight out of it.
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
