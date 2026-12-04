#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat worktree merge`, run through bin/mentat on a real git
# repository at a path with spaces. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/home"
failures=0
check() { if eval "$2"; then printf 'PASS: worktree merge %s\n' "$1"; else printf 'FAIL: worktree merge %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$root/home"
export GIT_CEILING_DIRECTORIES="$root"

# A repository at a path with spaces. P is the root commit; the base changes line 3 of
# f.txt. Heads from the base: one changes line 1, two adds a file, three changes line 1
# another way (so it conflicts only with one). Four, from P, changes line 3 another way,
# so it conflicts with the base alone.
R="$root/the repo"
git init -q -b main "$R" || exit 1
commit() { git -C "$R" add -A && git -C "$R" commit -q -m "$1" && git -C "$R" rev-parse HEAD; }
printf 'a\nb\nc\n' >"$R/f.txt"
P=$(commit root) || exit 1
printf 'a\nb\nC\n' >"$R/f.txt"
B=$(commit base) || exit 1
git -C "$R" switch -q -c one "$B" && printf 'one\nb\nC\n' >"$R/f.txt" && H1=$(commit one) || exit 1
git -C "$R" switch -q -c two "$B" && printf 'new\n' >"$R/two file.txt" && H2=$(commit two) || exit 1
git -C "$R" switch -q -c three "$B" && printf 'uno\nb\nC\n' >"$R/f.txt" && H3=$(commit three) || exit 1
git -C "$R" switch -q -c four "$P" && printf 'a\nb\nsee\n' >"$R/f.txt" && H4=$(commit four) || exit 1
# Five, from the base, makes line 3 what four makes it, so four merges cleanly onto five
# though it conflicts with the base alone.
git -C "$R" switch -q -c five "$B" && printf 'a\nb\nsee\n' >"$R/f.txt" && H5=$(commit five) || exit 1
git -C "$R" switch -q main || exit 1

# What must not change: every ref, HEAD, the status and the worktree list.
state() { git -C "$R" for-each-ref && git -C "$R" rev-parse HEAD && git -C "$R" status --porcelain && git -C "$R" worktree list --porcelain; }
before=$(state) || exit 1

run() { (cd "$R" && "$mentat" worktree merge "$@" >"$root/out" 2>"$root/err"); echo $?; }
combined() { sed -n 's/^combined \([0-9a-f]*\)$/\1/p' "$root/out"; }
shows() { git -C "$R" show "$(combined):$1" 2>/dev/null; }
# Exactly "not an ancestor" (exit 1), not any failure such as a missing commit.
not_in() { git -C "$R" merge-base --is-ancestor "$1" "$2"; [ $? = 1 ]; }

# All clean: both heads merged in order, the combined commit holds both changes.
rc=$(run "$B" "$H1" "$H2")
c=$(combined)
check "all clean: exit 0, each head merged, combined commit printed" '[ "$rc" = 0 ] && grep -qx "merged $H1" "$root/out" && grep -qx "merged $H2" "$root/out" && [ -n "$c" ]'
check "all clean: the combined commit holds the base and both heads" '[ "$(shows f.txt)" = "$(printf "one\nb\nC")" ] && [ "$(shows "two file.txt")" = new ] &&
  git -C "$R" merge-base --is-ancestor "$H1" "$c" && git -C "$R" merge-base --is-ancestor "$H2" "$c" && git -C "$R" merge-base --is-ancestor "$B" "$c"'
check "all clean: no ref, HEAD, status or worktree changed" '[ "$(state)" = "$before" ]'

# A head conflicting only with an earlier head: left out, said so, the rest merged.
rc=$(run "$B" "$H1" "$H3" "$H2")
check "conflict with an earlier head only: exit 1, left out as conflicting only with heads before it" '[ "$rc" = 1 ] &&
  grep -qx "left out $H3: conflicts only with heads before it" "$root/out" && grep -qx "merged $H1" "$root/out" && grep -qx "merged $H2" "$root/out"'
check "conflict with an earlier head only: the combined commit leaves that head out" '[ "$(shows f.txt)" = "$(printf "one\nb\nC")" ] && [ "$(shows "two file.txt")" = new ] &&
  [ -n "$(combined)" ] && git -C "$R" merge-base --is-ancestor "$H1" "$(combined)" && not_in "$H3" "$(combined)"'
check "conflict with an earlier head only: no ref, HEAD, status or worktree changed" '[ "$(state)" = "$before" ]'

# A head conflicting with the base alone, first or after another head.
rc=$(run "$B" "$H4" "$H1")
check "conflict with the base alone, first: exit 1, said so, the next head merged" '[ "$rc" = 1 ] &&
  grep -qx "left out $H4: conflicts with the base alone" "$root/out" && grep -qx "merged $H1" "$root/out" && [ "$(shows f.txt)" = "$(printf "one\nb\nC")" ]'
rc=$(run "$B" "$H1" "$H4")
check "conflict with the base alone, after a merged head: still said to conflict with the base alone" '[ "$rc" = 1 ] &&
  grep -qx "left out $H4: conflicts with the base alone" "$root/out" && not_in "$H4" "$(combined)"'
rc=$(run "$B" "$H5" "$H4")
check "conflict with the base alone, masked by an earlier head that makes the same change: still left out as conflicting with the base alone" '[ "$rc" = 1 ] &&
  grep -qx "merged $H5" "$root/out" && grep -qx "left out $H4: conflicts with the base alone" "$root/out" &&
  not_in "$H4" "$(combined)" && [ "$(shows f.txt)" = "$(printf "a\nb\nsee")" ]'
check "conflict with the base alone: no ref, HEAD, status or worktree changed" '[ "$(state)" = "$before" ]'

# Every head left out: the combined commit is the base.
rc=$(run "$B" "$H4")
check "every head left out: exit 1, the combined commit is the base" '[ "$rc" = 1 ] && [ "$(combined)" = "$B" ]'

# No head: the base itself is the combined commit, and nothing is written.
objects() { git -C "$R" count-objects -v | grep -E '^(count|in-pack):'; }
objects_before=$(objects) || exit 1
rc=$(run "$B")
check "no head: exit 0, prints only the base as the combined commit" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "combined $B" ]'
check "no head: no object, ref, HEAD, status or worktree changed" '[ "$(objects)" = "$objects_before" ] && [ "$(state)" = "$before" ]'

# A commit that cannot be read: exit 2, nothing printed as combined.
rc=$(run "$B" 0123456789abcdef0123456789abcdef01234567)
check "a head that is no commit here: exit 2, no combined commit" '[ "$rc" = 2 ] && [ -z "$(combined)" ] && [ -s "$root/err" ]'
mkdir "$root/plain"
rc=$( (cd "$root/plain" && "$mentat" worktree merge "$B" "$H1" >"$root/out" 2>"$root/err"); echo $?)
check "outside a git repository: exit 2" '[ "$rc" = 2 ]'
rc=$( (cd "$root/plain" && "$mentat" worktree merge "$B" >"$root/out" 2>"$root/err"); echo $?)
check "no head, outside a git repository: exit 2" '[ "$rc" = 2 ]'
rc=$(run 0123456789abcdef0123456789abcdef01234567)
check "no head, a base that is no commit here: exit 2, no combined commit" '[ "$rc" = 2 ] && [ -z "$(combined)" ] && [ -s "$root/err" ]'

# Usage: no arguments, a name or short form instead of a full commit, an option.
for args in "" "${B:0:7}" "main $H1" "$B ${H1:0:7}" "-x $B $H1" "$B $H1 --"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$(run $args)
  check "usage error (exit 64) for: mentat worktree merge $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat worktree merge <base commit> [<head commit>...]" "$root/err"'
done
check "usage errors changed nothing" '[ "$(state)" = "$before" ]'
rc=$("$mentat" nonsense >/dev/null 2>"$root/err"; echo $?)
check "mentat's usage names mentat worktree merge" '[ "$rc" = 64 ] && grep -qF "| mentat worktree merge <base commit> [<head commit>...]" "$root/err"'

[ "$failures" -eq 0 ]
