#include "TerminalKitSpawn.h"
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/proc_info.h>
#include <unistd.h>
#include <util.h>

/// In the child: closes every descriptor from 3 up that the process really has, read from the kernel (not a loop up
/// to a cap, which misses descriptors above it). `room` holds `slots` entries, allocated before the fork. Repeats
/// until the kernel lists none from 3 up; gives up (returns -1) when it can't read the list.
static int close_from_three(struct proc_fdinfo *room, int slots) {
    for (int round = 0; round < 16; round++) {
        int bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, room, slots * (int)sizeof(struct proc_fdinfo));
        if (bytes <= 0) return -1;
        int count = bytes / (int)sizeof(struct proc_fdinfo);
        int left = 0;
        for (int i = 0; i < count; i++) {
            if (room[i].proc_fd >= 3) { close(room[i].proc_fd); left++; }
        }
        // A full buffer may have missed some: read again.
        if (left == 0 && count < slots) return 0;
    }
    return -1;
}

static pid_t spawn_pty(const char *path, char *const argv[], char *const envp[], const char *cwd,
                       unsigned short cols, unsigned short rows, int *master_fd, int strict) {
    int master, slave;
    struct winsize ws = { .ws_row = rows, .ws_col = cols, .ws_xpixel = 0, .ws_ypixel = 0 };
    if (openpty(&master, &slave, NULL, NULL, &ws) < 0) return -1;
    if (fcntl(master, F_SETFD, FD_CLOEXEC) < 0 || fcntl(slave, F_SETFD, FD_CLOEXEC) < 0) {
        int e = errno; close(master); close(slave); errno = e; return -1;
    }
    int max_fd = getdtablesize();
    if (max_fd > 4096 || max_fd < 0) max_fd = 4096;
    // Strict: room for the kernel's list of open descriptors, made before the fork (the child may not allocate).
    struct proc_fdinfo *room = NULL;
    int slots = 0;
    if (strict) {
        int bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, NULL, 0);
        slots = (bytes > 0 ? bytes / (int)sizeof(struct proc_fdinfo) : 0) + 256;
        room = calloc((size_t)slots, sizeof(struct proc_fdinfo));
        if (room == NULL) { close(master); close(slave); errno = ENOMEM; return -1; }
    }
    pid_t pid = fork();
    if (pid < 0) { int e = errno; close(master); close(slave); free(room); errno = e; return -1; }
    if (pid == 0) {
        struct sigaction dfl = { .sa_handler = SIG_DFL };
        for (int s = 1; s < NSIG; s++) sigaction(s, &dfl, NULL);
        sigset_t none; sigemptyset(&none); sigprocmask(SIG_SETMASK, &none, NULL);
        if (setsid() < 0) _exit(126);
        if (ioctl(slave, TIOCSCTTY, 0) < 0) _exit(126);
        if (dup2(slave, 0) < 0 || dup2(slave, 1) < 0 || dup2(slave, 2) < 0) _exit(126);
        if (strict) {
            // Nothing of the host's reaches the program, whatever its number, and it never runs anywhere but its folder.
            if (close_from_three(room, slots) < 0) _exit(126);
            if (cwd == NULL || cwd[0] == '\0' || chdir(cwd) < 0) _exit(126);
        } else {
            for (int fd = 3; fd < max_fd; fd++) close(fd);
            if (cwd != NULL && cwd[0] != '\0') (void)chdir(cwd);
        }
        execve(path, argv, envp);
        _exit(127);
    }
    free(room);
    close(slave);
    *master_fd = master;
    return pid;
}

pid_t tk_spawn_pty(const char *path, char *const argv[], char *const envp[], const char *cwd,
                   unsigned short cols, unsigned short rows, int *master_fd) {
    return spawn_pty(path, argv, envp, cwd, cols, rows, master_fd, 0);
}

pid_t tk_spawn_pty_command(const char *path, char *const argv[], char *const envp[], const char *cwd,
                           unsigned short cols, unsigned short rows, int *master_fd) {
    return spawn_pty(path, argv, envp, cwd, cols, rows, master_fd, 1);
}
