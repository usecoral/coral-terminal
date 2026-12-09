#!/usr/bin/env bash
# Makes one commit in a clone of the public repo (usecoral/coral-terminal) whose tree is exactly what
# export-public.sh makes from this repo's HEAD, and pushes it only with --push.
#
#   terminal/tools/sync-public.sh <public clone> "<commit subject>" [--push]
#
# The tree is taken whole from the export's index (git objects, not copied files), so the Ghostty submodule link,
# file modes and deletions always match the export, and nothing in the clone's folder can slip in. Committed files
# only, as export-public.sh: nothing untracked or uncommitted here leaks out.
# The commit is authored with the GitHub no-reply address, never a personal email.
set -euo pipefail

fail() { echo "sync-public: $*" >&2; exit 1; }

[[ $# -ge 2 ]] || fail "usage: sync-public.sh <public clone> \"<commit subject>\" [--push]"
dest=$1
subject=$2
push=${3:-}
[[ -z $push || $push == --push ]] || fail "unknown option $push"
[[ -n $subject ]] || fail "the commit subject is empty"

name="Lior Pesoa"
email="206184440+lior-pesoa@users.noreply.github.com"
remote_url="https://github.com/usecoral/coral-terminal.git"
here=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# The clone: the public repo's main, clean, and not behind GitHub.
git -C "$dest" rev-parse --git-dir >/dev/null 2>&1 || fail "$dest is not a git repo"
[[ $(git -C "$dest" remote get-url origin) == "$remote_url" ]] || fail "$dest's origin is not $remote_url"
[[ $(git -C "$dest" branch --show-current) == main ]] || fail "$dest is not on main"
[[ -z $(git -C "$dest" status --porcelain --ignore-submodules=all) ]] || fail "$dest has changes of its own"
git -C "$dest" fetch -q origin main
[[ $(git -C "$dest" rev-parse HEAD) == $(git -C "$dest" rev-parse origin/main) ]] ||
  fail "$dest's main differs from GitHub's; pull or look first"

# Export HEAD into a scratch folder and freeze its index as a commit there.
work=$(mktemp -d "${TMPDIR:-/tmp}/coral-sync.XXXXXX")
trap 'rm -rf "$work"' EXIT
"$here/terminal/tools/export-public.sh" "$work/export" >/dev/null
git -C "$work/export" -c user.name="$name" -c user.email="$email" commit -q -m export
from=$(git -C "$here" rev-parse --short HEAD)

# The same tree, on top of the clone's main.
git -C "$dest" fetch -q "$work/export" HEAD
tree=$(git -C "$dest" rev-parse 'FETCH_HEAD^{tree}')
[[ $tree != $(git -C "$dest" rev-parse 'HEAD^{tree}') ]] || { echo "sync-public: nothing changed since the last sync"; exit 0; }
ghostty=$(git -C "$dest" ls-tree FETCH_HEAD terminal/vendor/ghostty)
[[ $ghostty == "160000 commit "* ]] || fail "the export has no Ghostty submodule link; not syncing"

commit=$(GIT_AUTHOR_NAME="$name" GIT_AUTHOR_EMAIL="$email" GIT_COMMITTER_NAME="$name" GIT_COMMITTER_EMAIL="$email" \
  git -C "$dest" commit-tree "$tree" -p HEAD -m "$subject" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>")
git -C "$dest" merge -q --ff-only "$commit"
git -C "$dest" config coral.syncedFrom "$(git -C "$here" rev-parse HEAD)"

echo "sync-public: $(git -C "$dest" log -1 --format='%h %s') (from this repo's $from)"
git -C "$dest" diff --stat HEAD~1 HEAD | tail -1
if [[ $push == --push ]]; then
  git -C "$dest" push -q origin main
  echo "sync-public: pushed"
else
  echo "sync-public: not pushed; check it, then: git -C \"$dest\" push origin main"
fi
