#!/usr/bin/env bash
# Makes one commit in a clone of the public repo (usecoral/coral-terminal) whose tree is exactly what
# export-public.sh makes from this repo's HEAD, and pushes it only with --push.
#
#   terminal/tools/sync-public.sh <public clone> "<commit subject>" [--push]
#   terminal/tools/sync-public.sh <public clone> --bring-in
#
# --bring-in: brings what was merged on GitHub (outside pull requests, edits made on github.com) back into this
# repo, so the next sync doesn't undo it. Every commit on GitHub's main since the last sync that the sync didn't
# make (its committer isn't the no-reply address below) becomes one commit on this repo's current branch, with
# its author, date and message kept, and paths mapped back (README.md is terminal/public-root/README.md here).
# It builds each commit in a scratch index and touches only that commit's files in the working tree, so other
# work in progress here is left alone; it stops if one of those files has uncommitted changes. Then sync as usual.
#
# The tree is taken whole from the export's index (git objects, not copied files), so the Ghostty submodule link,
# file modes and deletions always match the export, and nothing in the clone's folder can slip in. Committed files
# only, as export-public.sh: nothing untracked or uncommitted here leaks out.
# The commit is authored with the GitHub no-reply address, never a personal email.
set -euo pipefail

fail() { echo "sync-public: $*" >&2; exit 1; }

[[ $# -ge 2 ]] || fail "usage: sync-public.sh <public clone> \"<commit subject>\" [--push] | --bring-in"
dest=$1
subject=$2
push=${3:-}
[[ -z $push || $push == --push ]] || fail "unknown option $push"
[[ -n $subject ]] || fail "the commit subject is empty"

name="Lior Pesoa"
email="206184440+lior-pesoa@users.noreply.github.com"
remote_url=${CORAL_PUBLIC_URL_FOR_TESTS:-"https://github.com/usecoral/coral-terminal.git"}
here=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# The clone: the public repo's main, clean, and not behind GitHub.
git -C "$dest" rev-parse --git-dir >/dev/null 2>&1 || fail "$dest is not a git repo"
[[ $(git -C "$dest" remote get-url origin) == "$remote_url" ]] || fail "$dest's origin is not $remote_url"
[[ $(git -C "$dest" branch --show-current) == main ]] || fail "$dest is not on main"
[[ -z $(git -C "$dest" status --porcelain --ignore-submodules=all) ]] || fail "$dest has changes of its own"
git -C "$dest" fetch -q origin main

# A path in the public repo, as it is here: the export moves terminal/public-root/* to the top.
here_path() {
  local first=${1%%/*}
  if [[ -e "$here/terminal/public-root/$first" ]] || [[ ! -e "$here/$first" && $1 != */* ]]; then
    echo "terminal/public-root/$1"
  else
    echo "$1"
  fi
}

bring_in() {
  local base outside c paths mapped p tree new old branch idx diff
  # The last sync: the newest commit the sync itself made (its committer is the no-reply address).
  base=$(git -C "$dest" log -1 --format=%H --committer="$email" origin/main)
  [[ -n $base ]] || fail "no synced commit on GitHub's main to start from"
  outside=$(git -C "$dest" rev-list --reverse --no-merges "$base..origin/main")
  [[ -n $outside ]] || { echo "sync-public: nothing to bring in"; git -C "$dest" merge -q --ff-only origin/main; return; }
  branch=$(git -C "$here" symbolic-ref -q HEAD) || fail "this repo is on a detached HEAD"
  idx=$(mktemp "${TMPDIR:-/tmp}/coral-bring-in.XXXXXX")
  for c in $outside; do
    if [[ -n $(git -C "$here" log -1 --format=%h --fixed-strings --grep="From usecoral/coral-terminal@$c") ]]; then
      echo "sync-public: already here: $(git -C "$dest" log -1 --format='%h %s' "$c")"; continue
    fi
    paths=() mapped=()
    while IFS= read -r p; do paths+=("$p"); mapped+=("$(here_path "$p")"); done \
      < <(git -C "$dest" diff-tree --no-commit-id --name-only -r "$c")
    [[ -z $(git -C "$here" status --porcelain -- "${mapped[@]}") ]] ||
      { rm -f "$idx"; fail "$(git -C "$dest" log -1 --format='%h %s' "$c"): uncommitted changes here in its files; commit or set them aside first"; }
    diff=$(git -C "$dest" diff --binary "$c^" "$c")
    for i in "${!paths[@]}"; do
      [[ ${paths[$i]} == "${mapped[$i]}" ]] && continue
      diff=$(printf '%s\n' "$diff" | sed -e "s#^diff --git a/${paths[$i]} b/${paths[$i]}\$#diff --git a/${mapped[$i]} b/${mapped[$i]}#" \
        -e "s#^--- a/${paths[$i]}\$#--- a/${mapped[$i]}#" -e "s#^+++ b/${paths[$i]}\$#+++ b/${mapped[$i]}#")
    done
    old=$(git -C "$here" rev-parse HEAD)
    GIT_INDEX_FILE=$idx git -C "$here" read-tree "$old"
    printf '%s\n' "$diff" | GIT_INDEX_FILE=$idx git -C "$here" apply --cached --whitespace=nowarn ||
      { rm -f "$idx"; fail "$(git -C "$dest" log -1 --format='%h %s' "$c") doesn't apply here; bring it in by hand"; }
    tree=$(GIT_INDEX_FILE=$idx git -C "$here" write-tree)
    new=$(GIT_AUTHOR_NAME=$(git -C "$dest" log -1 --format=%an "$c") GIT_AUTHOR_EMAIL=$(git -C "$dest" log -1 --format=%ae "$c") \
      GIT_AUTHOR_DATE=$(git -C "$dest" log -1 --format=%aI "$c") \
      git -C "$here" commit-tree "$tree" -p "$old" -m "$(git -C "$dest" log -1 --format=%B "$c")" -m "From usecoral/coral-terminal@$c")
    git -C "$here" update-ref -m "sync-public --bring-in" "$branch" "$new" "$old"
    # Only this commit's files, in the index and the working tree.
    for p in "${mapped[@]}"; do
      if git -C "$here" cat-file -e "HEAD:$p" 2>/dev/null; then git -C "$here" checkout -q HEAD -- "$p"
      else git -C "$here" rm -q --cached --ignore-unmatch -- "$p"; rm -f "$here/$p"; fi
    done
    echo "sync-public: brought in $(git -C "$here" log -1 --format='%h %an: %s')"
  done
  rm -f "$idx"
  git -C "$dest" merge -q --ff-only origin/main
  echo "sync-public: done; check it, then sync as usual"
}

if [[ $subject == --bring-in ]]; then
  [[ -z $push ]] || fail "--bring-in takes no other option"
  bring_in
  exit 0
fi

if [[ $(git -C "$dest" rev-parse HEAD) != $(git -C "$dest" rev-parse origin/main) ]]; then
  git -C "$dest" log --format=%ce HEAD..origin/main | grep -qvxF "$email" &&
    fail "GitHub's main has commits the sync didn't make (a merged pull request?): run with --bring-in first"
  fail "$dest's main differs from GitHub's; pull or look first"
fi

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
