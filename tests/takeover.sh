#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat takeover`, run through bin/mentat under /bin/bash (macOS's bash
# 3.2) on real git origins and worktrees at paths with spaces. Prints PASS/FAIL per case;
# exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/home"
failures=0
check() { if eval "$2"; then printf 'PASS: takeover %s\n' "$1"; else printf 'FAIL: takeover %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$root/home"
export GIT_CEILING_DIRECTORIES="$root"

# An origin with main and feat/handed, a clone of it, all at paths with spaces.
O="$root/the origin.git" SEED="$root/seed" W="$root/work tree"
B=feat/handed
git init -q --bare -b main "$O"
git init -q -b main "$SEED"
git -C "$SEED" remote add origin "$O"
git -C "$SEED" commit -q --allow-empty -m one && git -C "$SEED" push -q origin HEAD:main || exit 1
printf 'a\n' >"$SEED/file.txt" && git -C "$SEED" add file.txt && git -C "$SEED" commit -q -m two &&
  git -C "$SEED" push -q origin "HEAD:$B" || exit 1
H1=$(git -C "$SEED" rev-parse HEAD)
git clone -q "$O" "$W" || exit 1

run() { (cd "$W" && /bin/bash "$mentat" takeover "$@" >"$root/out" 2>"$root/err"); echo $?; }
says() { grep -qF -- "$1" "$root/out"; }
lines() { wc -l <"$root/out" | tr -d ' '; }
refs_mark() { git -C "$W" for-each-ref --format='%(refname) %(objectname)' | cksum; }
fetch_mark() { cksum "$W/.git/FETCH_HEAD" 2>/dev/null || echo none; }

# Only origin's branch, at the head: no local branch, no worktree. Origin is unreachable, so a
# fetch would fail; nothing is fetched and no ref changes.
git -C "$W" remote set-url origin "$root/gone.git"
refs=$(refs_mark) mark=$(fetch_mark)
rc=$(run "$B" "$H1")
git -C "$W" remote set-url origin "$O"
check "origin's branch at the head, no local branch: exit 0, read-only (origin unreachable, no ref changed)" \
  '[ "$rc" = 0 ] && [ "$(refs_mark)" = "$refs" ] && [ "$(fetch_mark)" = "$mark" ] && [ ! -s "$root/err" ]'

# A clean, pushed worktree on the branch, at a path with spaces: exit 0.
T="$root/the tree"
git -C "$W" worktree add -q "$T" "$B" || exit 1
rc=$(run "$B" "$H1")
check "clean, pushed worktree on the branch: exit 0" '[ "$rc" = 0 ] && [ ! -s "$root/err" ]'

# The head moved after the record: exit 1, both commits named.
H0=$(git -C "$SEED" rev-parse HEAD~1)
rc=$(run "$B" "$H0")
check "origin's branch is not at the recorded head: exit 1, names both commits" \
  '[ "$rc" = 1 ] && says "$H1" && says "$H0" && [ "$(lines)" = 1 ]'

# An uncommitted change in the worktree: exit 1, the worktree and the path named; the change kept.
printf 'b\n' >"$T/file.txt"
rc=$(run "$B" "$H1")
check "uncommitted change in a worktree on the branch: exit 1, names the worktree and path, change kept" \
  '[ "$rc" = 1 ] && says "$T" && says "file.txt" && says "uncommitted" && [ "$(cat "$T/file.txt")" = b ]'

# Two differences in one run: the moved head and the uncommitted change, each printed.
rc=$(run "$B" "$H0")
check "two differences in one run: exit 1, both printed" \
  '[ "$rc" = 1 ] && says "$H0" && says "uncommitted"'

# A commit in the worktree not on origin's branch: exit 1, the worktree named.
git -C "$T" commit -q -am three || exit 1
rc=$(run "$B" "$H1")
check "unpushed commit in a worktree on the branch: exit 1, names the worktree and the count" \
  '[ "$rc" = 1 ] && says "$T" && says "1 commit" && ! says "uncommitted"'

# Pushed: clean again.
git -C "$T" push -q origin "HEAD:$B" || exit 1
git -C "$W" fetch -q origin || exit 1
H2=$(git -C "$T" rev-parse HEAD)
rc=$(run "$B" "$H2")
check "pushed and fetched: exit 0 at the new head" '[ "$rc" = 0 ]'

# The worktree's folder is gone: exit 1, its path named.
mv "$T" "$root/moved away" || exit 1
rc=$(run "$B" "$H2")
check "a worktree on the branch whose folder is gone: exit 1, names the path" \
  '[ "$rc" = 1 ] && says "$T"'

# The same with the local branch ahead of origin's branch: the branch and the count named once.
git -C "$W" commit-tree -p "$H2" -m gone-ahead "$(git -C "$W" rev-parse "$H2^{tree}")" >"$root/c" || exit 1
git -C "$W" update-ref "refs/heads/$B" "$(cat "$root/c")" || exit 1
rc=$(run "$B" "$H2")
check "worktree folder gone, local branch ahead of origin's branch: exit 1, names the path, the branch and the count once" \
  '[ "$rc" = 1 ] && says "$T" && says "missing its folder" && says "local branch $B" && says "1 commit" && ! says "on no worktree" && [ "$(grep -c "commit(s) not on" "$root/out")" = 1 ]'
git -C "$W" update-ref "refs/heads/$B" "$H2" || exit 1
mv "$root/moved away" "$T" || exit 1

# A local branch ahead of origin's branch with no worktree on it: exit 1, the branch named.
git -C "$W" worktree remove "$T" || exit 1
git -C "$W" commit-tree -p "$H2" -m four "$(git -C "$W" rev-parse "$H2^{tree}")" >"$root/c" || exit 1
git -C "$W" update-ref "refs/heads/$B" "$(cat "$root/c")" || exit 1
rc=$(run "$B" "$H2")
check "local branch ahead of origin's branch, no worktree: exit 1, names the local branch" \
  '[ "$rc" = 1 ] && says "local branch $B" && says "1 commit"'
git -C "$W" update-ref "refs/heads/$B" "$H2" || exit 1
rc=$(run "$B" "$H2")
check "local branch at origin's branch, no worktree: exit 0" '[ "$rc" = 0 ]'

# Origin's branch missing after the fetch: exit 1, said so.
rc=$(run feat/never-pushed "$H2")
check "origin's branch missing: exit 1, said so" '[ "$rc" = 1 ] && says "origin/feat/never-pushed" && says "missing"'

# A new file in a worktree on the branch, with status.showUntrackedFiles=no set: exit 1, named.
git -C "$W" worktree add -q "$T" "$B" || exit 1
git -C "$W" config status.showUntrackedFiles no || exit 1
printf 'new\n' >"$T/new file.txt"
rc=$(run "$B" "$H2")
check "untracked file in a worktree on the branch, showUntrackedFiles=no: exit 1, names the file" \
  '[ "$rc" = 1 ] && says "$T" && says "new file.txt" && says "uncommitted"'
rm "$T/new file.txt"
git -C "$W" config --unset status.showUntrackedFiles || exit 1
git -C "$W" worktree remove "$T" || exit 1

# Origin's branch missing, a worktree on the branch with a commit beyond the recorded head:
# exit 1, the worktree and the count named.
U=feat/unpushed UT="$root/unpushed tree"
git -C "$W" worktree add -q -b "$U" "$UT" "$H2" || exit 1
git -C "$UT" commit -q --allow-empty -m five || exit 1
rc=$(run "$U" "$H2")
check "origin's branch missing, worktree beyond the recorded head: exit 1, names the worktree and the count" \
  '[ "$rc" = 1 ] && says "missing" && says "$UT" && says "1 commit"'

# The same with the worktree's folder gone: the branch and the count named once.
mv "$UT" "$root/unpushed away" || exit 1
rc=$(run "$U" "$H2")
check "origin's branch missing, worktree folder gone, local branch beyond the recorded head: exit 1, names the path, the branch and the count once" \
  '[ "$rc" = 1 ] && says "is missing (fetch" && says "$UT" && says "missing its folder" && says "local branch $U" && says "1 commit" && ! says "on no worktree" && [ "$(grep -c "commit(s) not on" "$root/out")" = 1 ]'

# And with the recorded head not in this repository: one line says they could not be compared.
rc=$(run "$U" 0123456789abcdef0123456789abcdef01234567)
check "origin's branch missing, worktree folder gone, recorded head unknown here: exit 1, says unpushed commits could not be compared" \
  '[ "$rc" = 1 ] && says "missing its folder" && [ "$(grep -c "could not be compared" "$root/out")" = 1 ]'
mv "$root/unpushed away" "$UT" || exit 1

# The same with no worktree: the local branch and the count named.
git -C "$W" worktree remove "$UT" || exit 1
rc=$(run "$U" "$H2")
check "origin's branch missing, local branch beyond the recorded head, no worktree: exit 1, names the branch and the count" \
  '[ "$rc" = 1 ] && says "missing" && says "local branch $U" && says "1 commit"'

# Origin's branch missing and the recorded head not in this repository: one line says the
# commits could not be compared.
rc=$(run "$U" 0123456789abcdef0123456789abcdef01234567)
check "origin's branch missing, recorded head unknown here: exit 1, says unpushed commits could not be compared" \
  '[ "$rc" = 1 ] && says "missing" && [ "$(grep -c "could not be compared" "$root/out")" = 1 ]'

# Outside a git repository: exit 2.
mkdir "$root/plain"
rc=$( (cd "$root/plain" && /bin/bash "$mentat" takeover "$B" "$H2" >"$root/out" 2>"$root/err"); echo $?)
check "outside a git repository: exit 2" '[ "$rc" = 2 ] && [ ! -s "$root/out" ]'

# --idle: a branch whose newest commit on origin was committed inside the idle period is a
# difference; one committed before it passes. Without --idle, neither is.
git -C "$SEED" checkout -q -b feat/idle-old "$H1" || exit 1
GIT_COMMITTER_DATE="$(($(date +%s) - 3 * 3600)) +0000" git -C "$SEED" commit -q --allow-empty -m old || exit 1
git -C "$SEED" push -q origin HEAD:feat/idle-old || exit 1
HOLD=$(git -C "$SEED" rev-parse HEAD)
git -C "$SEED" checkout -q -b feat/idle-new "$H1" || exit 1
git -C "$SEED" commit -q --allow-empty -m new || exit 1
git -C "$SEED" push -q origin HEAD:feat/idle-new || exit 1
HNEW=$(git -C "$SEED" rev-parse HEAD)
git -C "$W" fetch -q --prune origin || exit 1
rc=$(run --idle 120 feat/idle-new "$HNEW")
check "--idle 120, origin's branch committed just now: exit 1, one line naming the branch and the idle period" \
  '[ "$rc" = 1 ] && says "origin/feat/idle-new" && says "within the idle period of 120 minute(s)" && [ "$(lines)" = 1 ] && [ ! -s "$root/err" ]'
rc=$(run --idle 120 feat/idle-old "$HOLD")
check "--idle 120, origin's branch committed 3 hours ago: exit 0" '[ "$rc" = 0 ] && [ ! -s "$root/err" ]'
rc=$(run --idle 240 feat/idle-old "$HOLD")
check "--idle 240, origin's branch committed 3 hours ago: exit 1" '[ "$rc" = 1 ] && says "within the idle period of 240 minute(s)"'
rc=$(run feat/idle-new "$HNEW")
check "no --idle, origin's branch committed just now: exit 0" '[ "$rc" = 0 ]'

# Usage: 64 with takeover's own usage line, bad --idle values included.
for args in "" "$B" "$B $H2 extra" "$B nothex" "bad..name $H2" "--idle" "--idle $B $H2" "--idle 0 $B $H2" \
  "--idle abc $B $H2" "--idle -5 $B $H2" "--idle 12x $B $H2" "--idle 12345678 $B $H2" "--idle 120" "$B $H2 --idle 120"; do
  # shellcheck disable=SC2086 # split on purpose: each string is one argument list
  rc=$(run $args)
  check "usage ($args): exit 64 with the takeover usage line" \
    '[ "$rc" = 64 ] && grep -qF "usage: mentat takeover [--idle <minutes>] <branch> <head>" "$root/err"'
done

[ "$failures" -eq 0 ]
