/* Coral's own file, not libgit2's (terminal/vendor/LIBGIT2.md). See coral_git2.h. */

#include "coral_git2.h"

int coral_git_set_search_path(int level, const char *path)
{
	return git_libgit2_opts(GIT_OPT_SET_SEARCH_PATH, level, path);
}

int coral_git_get_search_path(int level, git_buf *out)
{
	return git_libgit2_opts(GIT_OPT_GET_SEARCH_PATH, level, out);
}
