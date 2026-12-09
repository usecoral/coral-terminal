/*
 * Coral's own file, not libgit2's (terminal/vendor/LIBGIT2.md).
 *
 * libgit2 makes line-by-line diffs and merges with xdiff (deps/xdiff), which is not under libgit2's license: it is
 * LGPL 2.1 or later, with no linking exception. Coral builds none of it. The two functions the rest of the library
 * calls are defined here instead and always fail, so a patch, a blame or a merge of file contents, which Coral never
 * asks for, ends with "Coral's libgit2 has no line diff or merge". Comparing trees and listing changed paths needs
 * none of it.
 *
 * Their declarations and the types they take come from xdiff's own header, deps/xdiff/xdiff.h, the one xdiff file
 * kept: a changed signature in a new release stops the build here.
 */

#include "git2_util.h"

#include "xdiff.h"

static int no_xdiff(void)
{
	git_error_set(GIT_ERROR_INVALID, "Coral's libgit2 has no line diff or merge");
	return -1;
}

int xdl_diff(mmfile_t *mf1, mmfile_t *mf2, xpparam_t const *xpp, xdemitconf_t const *xecfg, xdemitcb_t *ecb)
{
	GIT_UNUSED(mf1);
	GIT_UNUSED(mf2);
	GIT_UNUSED(xpp);
	GIT_UNUSED(xecfg);
	GIT_UNUSED(ecb);

	return no_xdiff();
}

int xdl_merge(mmfile_t *orig, mmfile_t *mf1, mmfile_t *mf2, xmparam_t const *xmp, mmbuffer_t *result)
{
	GIT_UNUSED(orig);
	GIT_UNUSED(mf1);
	GIT_UNUSED(mf2);
	GIT_UNUSED(xmp);
	GIT_UNUSED(result);

	return no_xdiff();
}
