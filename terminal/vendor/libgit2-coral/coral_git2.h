/*
 * Coral's own file, not libgit2's (terminal/vendor/LIBGIT2.md). What Swift imports as CGit2: libgit2's public
 * headers, the one that lets a repository be given a config and an object store of the caller's making, and two
 * plain functions over git_libgit2_opts, which takes its arguments C's variadic way and so can't be called from
 * Swift.
 */

#ifndef INCLUDE_coral_git2_h__
#define INCLUDE_coral_git2_h__

#include "git2.h"
#include "git2/sys/repository.h"

/*
 * Where libgit2 looks for a config file of one level (GIT_CONFIG_LEVEL_SYSTEM, _XDG, _GLOBAL or _PROGRAMDATA):
 * a list of folders with ":" between them. An empty string is nowhere. For the whole process.
 */
int coral_git_set_search_path(int level, const char *path);

/* The list as it is now, into `out` (free it with git_buf_dispose). */
int coral_git_get_search_path(int level, git_buf *out);

#endif
