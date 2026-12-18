#!/usr/bin/env bash
# Apply kernel/patches/*.patch to a Linux tree, one commit per patch.
# Usage: kernel/apply-patches.sh /path/to/linux
set -euo pipefail

TREE=${1:?usage: $0 /path/to/linux}
HERE=$(cd "$(dirname "$0")" && pwd)

cd "$TREE"
git config user.name  >/dev/null 2>&1 || git config user.name  "tw220 builder"
git config user.email >/dev/null 2>&1 || git config user.email "builder@localhost"

log=$(git log -n 1000 --format=%s)
for p in "$HERE"/patches/*.patch; do
	name=$(basename "$p" .patch)
	# Already applied if a recent commit carries "tw220: <name>" or the patch's own
	# subject (git-format-patch exports keep theirs). Log captured once: piping
	# git log into grep -q under pipefail fails at random with SIGPIPE.
	subj=$(git mailinfo /dev/null /dev/null <"$p" 2>/dev/null | sed -n 's/^Subject: //p')
	if grep -qxF "tw220: $name" <<<"$log" || { [ -n "$subj" ] && grep -qxF "$subj" <<<"$log"; }; then
		echo "skip  $name (already applied)"
		continue
	fi
	if git apply --check "$p" 2>/dev/null; then
		git apply "$p"
	elif git apply --check -C1 "$p" 2>/dev/null; then
		git apply -C1 "$p"
	else
		echo "FAIL  $name"
		git apply --check -v "$p" || true
		exit 1
	fi
	git add -A
	git commit -q -m "tw220: $name"
	echo "ok    $name"
done
