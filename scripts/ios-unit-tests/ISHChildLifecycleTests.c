// Link with the patched iSH host libraries and pass an empty temporary
// directory as argv[1]. No guest program, disk image or booted app is needed.
// Run as its own process since iSH's init and mount table are process globals.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "kernel/calls.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/signal.h"
#include "kernel/fs.h"
#include "fs/fd.h"
#include "fs/real.h"
#include "fs/devices.h"
#include "fs/tty.h"
#include "ISHShellLaunch.h"

#ifdef NDEBUG
#error "Build this test with assertions enabled"
#endif

extern int do_wait(int idtype, pid_t_ id, struct siginfo_ *info, struct rusage_ *usage, int options);
extern void (*exit_hook)(struct task *task, int code);
static int notifications;

static void on_exit_notice(struct task *task, int code) {
    assert(task->parent != NULL && code == (17 << 8));
    notifications++;
}

static void *normal_exit(void *context) {
    current = context;
    current->thread = pthread_self();
    do_exit(17 << 8);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    char args[7] = {0};
    size_t pos = 0;
    assert(ISHAppendArgument(args, sizeof(args), &pos, "node"));
    assert(!ISHAppendArgument(args, sizeof(args), &pos, "x"));
    assert(!ISHAppendArgument(args, sizeof(args), &pos, NULL));
    assert(ISHAppendArgument(args, sizeof(args), &pos, ""));
    assert(pos == 6 && memcmp(args, "node\0\0", sizeof(args)) == 0);

    assert(mount_root(&realfs, argv[1]) == 0);
    assert(become_first_process() == 0);
    current->thread = pthread_self();
    struct task *init = current;
    exit_hook = on_exit_notice;
    int64_t baseline = atomic_load(&ish_live_guest_procs);

    for (int i = 0; i < 1000; i++) {
        assert(become_new_init_child() == 0);
        pid_t_ pid = current->pid;
        int fds[2];
        assert(pipe(fds) == 0);
        int transferred = fds[1];
        assert(ISHTransferStdio(current, 1, &fds[1]) && fds[1] == -1);
        assert(!ISHTransferStdio(current, 1, &fds[0]) && fds[0] >= 0);
        assert(!ISHTransferStdio(current, 2, &fds[1]));
        assert(write(current->files->files[1]->real_fd, "x", 1) == 1);
        if (i % 2 == 0)
            assert(do_execve("/not-found", 1, "/not-found\0", "\0") < 0);
        ISHRollbackChild(init);
        assert(current == init);
        assert(fcntl(transferred, F_GETFD) == -1 && errno == EBADF);
        char byte;
        assert(read(fds[0], &byte, 1) == 1 && byte == 'x');
        assert(read(fds[0], &byte, 1) == 0);
        close(fds[0]);
        assert(notifications == 0);
        assert(atomic_load(&ish_live_guest_procs) == baseline);
        lock(&pids_lock);
        assert(pid_get_task_zombie(pid) == NULL);
        assert(list_empty(&init->children));
        unlock(&pids_lock);
    }

    // A failed interactive launch also owns one host reference from
    // pty_open_fake, independently of the slave stdio and controlling tty.
    struct tty_driver_ops ops = {0};
    struct tty_driver driver = {.ops = &ops};
    for (int i = 0; i < 100; i++) {
        assert(become_new_init_child() == 0);
        struct tty *tty = pty_open_fake(&driver);
        assert(!IS_ERR(tty));
        int slot = tty->num;
        assert(create_stdio("/missing-pts", TTY_PSEUDO_SLAVE_MAJOR, slot) == 0);
        assert(do_execve("/not-found", 1, "/not-found\0", "\0") < 0);
        ISHRollbackChild(init);
        assert(tty->refcount == 1);
        ISHReleaseConsoleTTY(tty);
        assert(driver.ttys[slot] == NULL);
        assert(current == init && atomic_load(&ish_live_guest_procs) == baseline);
    }

    // The normal path still posts one notification and allows init to wait.
    assert(become_new_init_child() == 0);
    struct task *child = current;
    pid_t_ pid = child->pid;
    current = init;
    pthread_t thread;
    assert(pthread_create(&thread, NULL, normal_exit, child) == 0);
    assert(pthread_join(thread, NULL) == 0);
    assert(notifications == 1);
    struct siginfo_ info = {0};
    assert(do_wait(1 /* P_PID_ */, pid, &info, NULL, 5 /* WEXITED_ | WNOHANG_ */) == 0);
    assert(info.child.pid == pid && info.child.status == (17 << 8));
    assert(atomic_load(&ish_live_guest_procs) == baseline);
    puts("iSH child lifecycle passed");
    return 0;
}
