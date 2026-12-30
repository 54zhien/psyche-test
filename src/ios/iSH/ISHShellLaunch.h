// Ownership helpers for a newly created, not-yet-running iSH child.
#pragma once

#include <stdatomic.h>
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

// Caller holds pids_lock. A pinned zombie is still a valid group anchor.
// A removed leader or a different task reusing the slot never qualifies.
static inline bool ISHShellLeaderMatches(pid_t_ pid, pid_t_ pgid, const struct task *original) {
    if (pid <= 1 || pid > MAX_PID || pgid <= 1) return false;
    struct task *leader = pid_get_task_zombie(pid);
    return leader && leader == original && leader->group && leader->group->pgid == pgid;
}

static inline bool ISHShellGroupContains(const struct task *leader, pid_t_ pgid, const struct task *task) {
    if (!task || !task->group || task->zombie || task->exiting) return false;
    return (pgid == leader->pid && task->group->pgid == pgid)
        || (leader->group->sid == leader->pid && task->group->sid == leader->pid);
}

// libish.a exports do_wait, but its declaration and guest constants are
// private to kernel/exit.c. Never use Darwin waitpid or Darwin wait flags.
extern int do_wait(int idtype, pid_t_ id, struct siginfo_ *info, struct rusage_ *usage, int options);

// Only the init reaper calls this. Snapshot under pids_lock, then drop the
// lock before do_wait takes it again. Live guest parents own their own waits.
// A shell can orphan a child that was already a zombie before reparenting.
static inline int ISHReapInitChildren(struct task *init, const _Atomic unsigned *pins) {
    struct task *saved = current;
    current = init;
    int reaped = 0;
    for (;;) {
        pid_t_ pids[64];
        size_t count = 0;
        lock(&pids_lock);
        struct task *child;
        list_for_each_entry(&init->children, child, siblings) {
            if (!child->zombie || !child->group || !task_is_leader(child)) continue;
            if (atomic_load(&pins[child->pid])) continue;
            pids[count++] = child->pid;
            if (count == sizeof(pids) / sizeof(pids[0])) break;
        }
        unlock(&pids_lock);
        int before = reaped;
        for (size_t i = 0; i < count; i++) {
            struct siginfo_ info = {0};
            if (do_wait(1 /* P_PID_ */, pids[i], &info, NULL, 5 /* WEXITED_ | WNOHANG_ */) == 0
                    && info.child.pid == pids[i]) reaped++;
        }
        if (count < sizeof(pids) / sizeof(pids[0]) || before == reaped) break;
    }
    current = saved;
    return reaped;
}

// A pin delays init's wait, keeping the root PID (also the new session's
// PGID) allocated until notification delivery and signal escalation finish.
void ISHPinInitChild(pid_t_ pid);
void ISHUnpinInitChild(pid_t_ pid);
