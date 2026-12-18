#!/bin/bash
# Update this dist-git branch to the latest upstream grub2 plus the CIQ pv2
# patches in pv2/grub2.yml. Same flow as the kernel's run_srpmproc.sh:
#
#   1. Fetch the upstream named in automation/upstream.conf into a local
#      mirror branch upstream-<branch>.
#   2. Start a working branch at the chosen upstream commit, record the
#      current branch with "git merge -s ours" (history only, upstream content
#      wins), then bring over our non-package files (pv2/, automation/,
#      .gitignore).
#   3. Apply pv2/grub2.yml and commit "Apply pv2".
#
# Run from a clean checkout of the target branch (e.g. lts96-9):
#   automation/new_branch.sh [-u UPSTREAM] [-n VERSION] [-f] [-p]
#
#   -u UPSTREAM  upstream branch (default UPSTREAM_BRANCH from upstream.conf)
#   -n VERSION   import whose message matches VERSION (default: newest, or
#                UPSTREAM_COMMIT when upstream.conf pins one)
#   -f           re-apply even if that commit is already merged
#   -p           push the working branch and open an MR into the current branch
set -e

PACKAGE=grub2
PV2_GIT=https://github.com/peridotbuild/pv2
PV2_REV=785e896
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/ciq-pv2

cd "$(dirname "$0")/.."
# UPSTREAM_GIT, UPSTREAM_BRANCH and optionally UPSTREAM_COMMIT
. automation/upstream.conf

upstream=$UPSTREAM_BRANCH version="" force=0 push=0
while getopts ":u:n:fp" opt; do
	case $opt in
	u) upstream=$OPTARG ;;
	n) version=$OPTARG ;;
	f) force=1 ;;
	p) push=1 ;;
	*) sed -n '2,21p' "$0"; exit 1 ;;
	esac
done

if ! git diff --quiet || ! git diff --cached --quiet; then
	echo "Your git branch isn't clean.  Please commit or revert your changes"
	exit 1
fi
BRANCH="$(git rev-parse --abbrev-ref HEAD)"

if git remote get-url upstream > /dev/null 2>&1; then
	git remote set-url upstream "$UPSTREAM_GIT"
else
	git remote add --no-tags upstream "$UPSTREAM_GIT"
fi
git fetch -q upstream "$upstream"
git branch -f "upstream-$upstream" FETCH_HEAD

if [ -n "${UPSTREAM_COMMIT:-}" ] && [ -z "$version" ]; then
	commit=$(git rev-parse --verify -q "$UPSTREAM_COMMIT^{commit}") || true
	if [ -z "$commit" ] || ! git merge-base --is-ancestor "$commit" "upstream-$upstream"; then
		echo "UPSTREAM_COMMIT $UPSTREAM_COMMIT is not on upstream/$upstream"
		exit 1
	fi
else
	commit=$(git log --grep="^import .*${version}" --pretty=format:%H "upstream-$upstream" | head -n 1)
fi
if [ -z "$commit" ]; then
	echo "No import found on upstream/$upstream for '${version}'"
	exit 1
fi
NVR=$(git log -1 --pretty=%s "$commit" | sed -nE 's/^import ([^ ]+).*/\1/p')
if [ -z "$NVR" ]; then
	# Not a Rocky import (e.g. a pinned ctrliq/grub2 commit): read the spec.
	NVR=$PACKAGE-$(git show "$commit:SPECS/$PACKAGE.spec" | awk '
		/^Version:/ { v = $2 } /^Release:/ { r = $2 }
		END { sub(/%\{\?dist\}.*/, "", r); print v "-" r }')
fi
echo "Upstream: $NVR ($(git rev-parse --short "$commit"))"

if git merge-base --is-ancestor "$commit" "$BRANCH" && [ "$force" -eq 0 ]; then
	echo "$NVR is already merged into $BRANCH. Nothing to do (-f to redo)."
	exit 0
fi

if [ -z "${PV2_DIR:-}" ]; then
	PV2_DIR=$CACHE/pv2
	[ -d "$PV2_DIR/.git" ] || git clone -q "$PV2_GIT" "$PV2_DIR"
	git -C "$PV2_DIR" -c advice.detachedHead=false checkout -q "$PV2_REV"
fi

NEW_BRANCH="$BRANCH-${NVR#$PACKAGE-}"
git checkout -q -B "$NEW_BRANCH" "$commit"
trap 'git checkout -qf "$BRANCH"; git branch -qD "$NEW_BRANCH"; echo "Failed; back on $BRANCH"' ERR
# Unrelated the first time: our branches don't share history with upstream.
git merge -q -s ours --allow-unrelated-histories --no-edit "$BRANCH" \
	-m "Merge branch '$BRANCH' into upstream dist-git"
git checkout "$BRANCH" -- pv2 automation .gitignore
git commit -q --amend --no-edit

python3 - "$PV2_DIR" pv2/$PACKAGE.yml . <<'EOF'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from pv2.srpmproc.editor import Config
Config(config=Path(sys.argv[2]).resolve()).run(Path(sys.argv[3]).resolve())
EOF

git add -A SPECS SOURCES
MESSAGE=$(python3 -c 'import sys, yaml
for a in yaml.safe_load(open(sys.argv[1]))["patch"]:
    for c in a.get("spec_changelog", []):
        print("\n".join("* " + l for l in c["line"]))' pv2/$PACKAGE.yml)
git commit -q -m "Apply pv2" -m "$MESSAGE"
git log --oneline -3

if [ "$push" -eq 1 ]; then
	git push -o merge_request.create -o merge_request.target="$BRANCH" \
		-o merge_request.remove_source_branch \
		-o merge_request.title="Update $PACKAGE to ${NVR#$PACKAGE-} + CIQ pv2" \
		--set-upstream origin "$NEW_BRANCH"
else
	echo "Created $NEW_BRANCH. Review, then push it and open an MR into $BRANCH (or rerun with -p)."
fi
