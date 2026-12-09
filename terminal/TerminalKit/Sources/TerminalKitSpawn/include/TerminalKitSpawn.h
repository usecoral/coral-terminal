#include <sys/types.h>
/// Spawns `path` on a new PTY as a session leader with the PTY as its controlling terminal.
/// Returns the child pid and stores the master fd (close-on-exec) in *master_fd, or returns -1 with errno set.
/// argv and envp must be NULL-terminated and fully built before the call (the child only calls async-signal-safe functions).
pid_t tk_spawn_pty(const char *path, char *const argv[], char *const envp[], const char *cwd,
                   unsigned short cols, unsigned short rows, int *master_fd);

/// The same for a mod's command tab (P2.4): every descriptor from 3 up is closed, read from the kernel's list rather
/// than a loop up to a cap, and a cwd that can't be entered ends the child (126) instead of running it in /.
pid_t tk_spawn_pty_command(const char *path, char *const argv[], char *const envp[], const char *cwd,
                           unsigned short cols, unsigned short rows, int *master_fd);
