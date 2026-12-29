// Ownership helpers for a newly created, not-yet-running iSH child.
#pragma once

#include <string.h>
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/fs.h"
#include "fs/fd.h"
#include "fs/real.h"
#include "fs/tty.h"

// iSH takes NUL-separated argv with an extra terminator. Never execute a
// truncated command, including when the executable alone exceeds the buffer.
static inline bool ISHAppendArgument(char *buffer, size_t size, size_t *pos, const char *arg) {
    if (!arg || *pos >= size || size - *pos < 2) return false;
    size_t max = size - *pos - 1;
    size_t len = strnlen(arg, max);
    if (len == max) return false;
    memcpy(buffer + *pos, arg, len + 1);
    *pos += len + 1;
    buffer[*pos] = '\0';
    return true;
}

// pty_open_fake grants the host a reference in addition to guest stdio.
static inline void ISHReleaseConsoleTTY(struct tty *tty) {
    if (!tty) return;
    lock(&ttys_lock);
    tty_release(tty);
    unlock(&ttys_lock);
}

// The host and guest are threads of the same process. Transfer the open
// descriptor itself and invalidate the host slot only after installation.
static inline bool ISHTransferStdio(struct task *child, int number, int *host) {
    if (*host < 0 || !child->files || number < 0 ||
        (unsigned)number >= child->files->size || child->files->files[number])
        return false;
    struct fd *file = adhoc_fd_create(&realfs_fdops);
    if (!file)
        return false;
    file->real_fd = *host;
    child->files->files[number] = file;
    *host = -1;
    return true;
}

static inline void ISHRollbackChild(struct task *previous) {
#ifdef ISH_HAS_DISCARD_UNSTARTED_INIT_CHILD
    ish_discard_unstarted_init_child();
#else
    // Previously built iSH archives lack the rollback entry point. At least
    // close transferred descriptors until deps/build_ish.sh is rerun.
    struct fdtable *files = current->files;
    current->files = NULL;
    if (files) fdtable_release(files);
#endif
    current = previous;
}
