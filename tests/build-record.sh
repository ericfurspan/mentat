#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat build-record`, run through bin/mentat with a stub gh that
# answers its reads from files and records each comment it posts, which mentat status then
# reads back. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin" "$root/work dir"
failures=0
check() { if eval "$2"; then printf 'PASS: build-record %s\n' "$1"; else printf 'FAIL: build-record %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh: the pull request's head comes from $STUB/head (from $STUB/moved_head after the first
# read, when it exists), its commits from $STUB/commits and its comments from
# $STUB/comments; a read fails when a file named for it (no_commits, no_comments) exists.
# pr comment adds the body to $STUB/comments as this account's, fails when post_fails
# exists, and keeps the body in $STUB/posted. mentat status's other reads answer as empty.
# Every call is recorded; git is never needed.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$*" in
  "repo view --json nameWithOwner --jq .nameWithOwner") echo owner/repo ;;
  "api user --jq .login") echo mentat-bot ;;
  "pr view 7 --json headRefOid"*)
    n=$(($(cat "$STUB/head_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/head_reads"
    h=$(cat "$STUB/head"); [ "$n" -gt 1 ] && [ -f "$STUB/moved_head" ] && h=$(cat "$STUB/moved_head")
    case "$*" in
      *--jq*) echo "$h" ;;
      *) jq -n --arg h "$h" '{headRefOid: $h, baseRefName: "main"}' ;;
    esac ;;
  "api --paginate repos/owner/repo/pulls/7/commits") [ -f "$STUB/no_commits" ] && exit 1; cat "$STUB/commits" ;;
  "api --paginate repos/owner/repo/issues/7/comments") [ -f "$STUB/no_comments" ] && exit 1; cat "$STUB/comments" ;;
  "pr comment 7 --body-file "*)
    [ -f "$STUB/post_fails" ] && exit 1
    cp "$5" "$STUB/posted"
    jq --arg b "$(cat "$5")" '. + [{user: {login: "mentat-bot"}, body: $b}]' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"
    echo "https://github.com/owner/repo/pull/7#issuecomment-$(jq length "$STUB/comments")" ;;
  "api --paginate repos/owner/repo/commits/"*"/check-runs") echo '{"check_runs": []}' ;;
  "api repos/owner/repo --jq .owner.type") echo User ;;
  "pr view 7 --json author,reviews") echo '{"author": {"login": "mentat-bot"}, "reviews": []}' ;;
  "pr view 7 --json reviewRequests") echo '{"reviewRequests": []}' ;;
  "pr view 7 --json body --jq .body") echo '## Decisions and Risks' ;;
  *) exit 99 ;;
esac
STUBEOF
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
echo "git $*" >>"$STUB/calls"; exit 99
STUBEOF
chmod +x "$root/bin/gh" "$root/bin/git"
export PATH="$root/bin:$PATH"

BASE=0000000000000000000000000000000000000000
A=1111111111111111111111111111111111111111
B=2222222222222222222222222222222222222222
C=3333333333333333333333333333333333333333
D=4444444444444444444444444444444444444444
S=5555555555555555555555555555555555555555
M=6666666666666666666666666666666666666666

# commits <sha>:<parent>[,<parent>] ...: the pull request's commits, as GitHub lists them,
# in two pages as gh api --paginate prints them.
commits() {
  local all="[]" c
  for c in "$@"; do
    all=$(jq --arg s "${c%%:*}" --arg p "${c#*:}" '. + [{sha: $s, commit: {message: "x"}, parents: [$p | split(",")[] | {sha: .}]}]' <<<"$all")
  done
  { jq '.[:1]' <<<"$all"; jq '.[1:]' <<<"$all"; } >"$STUB/commits"
}
# comment <login> <body>: adds a comment, oldest first.
comment() { jq --arg u "$1" --arg b "$2" '. + [{user: {login: $u}, body: $b}]' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"; }
reset() { rm -f "$STUB"/*; printf '%s\n' "$D" >"$STUB/head"; echo '[]' >"$STUB/comments"; commits "$A:$BASE" "$B:$A" "$C:$B" "$D:$C"; }
run() { (cd "$root/work dir" && "$mentat" build-record "$@" >"$STUB/out" 2>"$STUB/err"); echo $?; }
posted() { [ "$(cat "$STUB/posted")" = "$1" ]; }
posted_none() { [ ! -f "$STUB/posted" ] && ! grep -q '^pr comment' "$STUB/calls"; }
# The record of head $1 by names $2 over range line $3 and commits $4..., its body folded
# under the heading as mentat build-record writes it.
record() {
  local head=$1 names=$2 range=$3 c
  shift 3
  printf '## Build record of %s\n\n<details><summary>Built by %s (%s commits)</summary>\n\n' "$head" "$names" "$#"
  printf -- '- Built by: %s\n- Range: %s\n- Commits (%s):\n' "$names" "$range" "$#"
  for c in "$@"; do printf '  - %s\n' "$c"; done
  printf '\n</details>\n'
}
# The same record in the older flat form, with no toggle.
flat_record() {
  local head=$1 names=$2 range=$3 c
  shift 3
  printf '## Build record of %s\n\n- Built by: %s\n- Range: %s\n- Commits (%s):\n' "$head" "$names" "$range" "$#"
  for c in "$@"; do printf '  - %s\n' "$c"; done
}

reset; rc=$(run 7 --head "$D" claude)
check "one name: posts the record of the head, from the pull request's base, covering every commit (exit 0)" '[ "$rc" = 0 ] && posted "$(record "$D" claude "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")" && grep -q "issuecomment-1" "$STUB/out"'
reset; rc=$(run 7 alpha-2 --head "$D" claude maintainer alpha-2)
check "several names, in the order given, each once" '[ "$rc" = 0 ] && posted "$(record "$D" "alpha-2, claude, maintainer" "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")"'

# The range starts after the previous record still in the pull request's history.
reset; comment mentat-bot "$(record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")"; rc=$(run 7 --head "$D" maintainer)
check "after an earlier record: covers only the commits since its head" '[ "$rc" = 0 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"'
reset; comment mentat-bot "$(flat_record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")"; rc=$(run 7 --head "$D" maintainer)
check "after an earlier record in the older flat form: covers only the commits since its head" '[ "$rc" = 0 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"'
reset; comment mentat-bot "$(record "$A" claude "main..$A (from the base of the pull request)" "$A")"; comment mentat-bot "$(record "$B" claude "$A..$B (from the previous build record)" "$B")"; rc=$(run 7 --head "$D" alpha)
check "after two earlier records: from the latest one" '[ "$rc" = 0 ] && posted "$(record "$D" alpha "$B..$D (from the previous build record)" "$C" "$D")"'
reset; comment mentat-bot "$(record 9999999999999999999999999999999999999999 claude "main..9999999999999999999999999999999999999999 (from the base of the pull request)" 9999999999999999999999999999999999999999)"; rc=$(run 7 --head "$D" claude)
check "an earlier record whose head was rewritten away: from the base again" '[ "$rc" = 0 ] && posted "$(record "$D" claude "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")"'
reset; comment someone-else "$(record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")"; rc=$(run 7 --head "$D" claude)
check "an earlier record posted by another account is not read" '[ "$rc" = 0 ] && posted "$(record "$D" claude "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")"'
reset; comment mentat-bot "$(record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(record "$D" claude "$B..$D (from the previous build record)" "$C" "$D")"; rc=$(run 7 --head "$D" maintainer)
check "a second record of the same head: from the record before it, so it covers the same commits" '[ "$rc" = 0 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"'
# A merge commit is a commit like any other, and a commit merged in is in the range unless the
# earlier record's head reaches it.
reset; printf '%s\n' "$M" >"$STUB/head"; commits "$A:$BASE" "$S:$BASE" "$B:$A" "$M:$B,$S"
comment mentat-bot "$(record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")"; rc=$(run 7 --head "$M" maintainer)
check "a merge: the merge commit and the commit it brings in, not the earlier record's" '[ "$rc" = 0 ] && posted "$(record "$M" maintainer "$B..$M (from the previous build record)" "$S" "$M")"'

# The head must be the one the caller pushed, when read and again before posting.
reset; rc=$(run 7 --head "$C" claude)
check "a head on GitHub other than --head: posts nothing (exit 3)" '[ "$rc" = 3 ] && posted_none && grep -q "nothing posted" "$STUB/err"'
reset; printf '%s\n' "$C" >"$STUB/moved_head"; rc=$(run 7 --head "$D" claude)
check "a head that moves before posting: posts nothing (exit 3)" '[ "$rc" = 3 ] && posted_none'
reset; printf '%s\n' "$D" >"$STUB/head"; commits "$A:$BASE" "$B:$A" "$C:$B"; rc=$(run 7 --head "$D" claude)
check "commits that do not yet include the head: a failed read (exit 1), nothing posted" '[ "$rc" = 1 ] && posted_none'
reset; touch "$STUB/no_commits"; rc=$(run 7 --head "$D" claude)
check "commits that cannot be read: exit 1, nothing posted" '[ "$rc" = 1 ] && posted_none'
reset; touch "$STUB/no_comments"; rc=$(run 7 --head "$D" claude)
check "comments that cannot be read: exit 1, nothing posted" '[ "$rc" = 1 ] && posted_none'
reset; touch "$STUB/post_fails"; rc=$(run 7 --head "$D" claude)
check "a post that fails: exit 1" '[ "$rc" = 1 ] && grep -q "could not post" "$STUB/err"'

for args in "" "7" "7 --head $D" "7 claude" "x --head $D claude" "7 --head ${D:0:7} claude" "7 --head $(printf '%s' "$D" | tr 4 A) claude" "7 --head $D Claude" "7 --head $D alpha_2" "7 --head $D ''" "7 --head $D --head $D claude" "7 --other $D claude" "7 --head"; do
  reset
  # shellcheck disable=SC2086 # split on purpose
  eval "rc=\$(run $args)"
  check "usage error (exit 64), nothing read: mentat build-record $args" '[ "$rc" = 64 ] && grep -q "usage: mentat build-record <pull request number> --head <commit> <name>\.\.\." "$STUB/err" && [ ! -f "$STUB/calls" ]'
done

# mentat status reads back what was posted.
reset; printf '%s\n' "$B" >"$STUB/head"; rc=$(run 7 --head "$B" claude); printf '%s\n' "$D" >"$STUB/head"; rm -f "$STUB/head_reads"; rc2=$(run 7 --head "$D" alpha maintainer)
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "mentat status counts the posted records, each folded under its heading" '[ "$rc" = 0 ] && [ "$rc2" = 0 ] && [ "$(sed -n 2p "$STUB/out")" = "built: claude: 2, alpha: 2, maintainer: 2" ] && [ "$(sed -n 3p "$STUB/posted")" = "<details><summary>Built by alpha, maintainer (2 commits)</summary>" ]'
# A flat record and the same record folded give mentat status the same heads, builders and commits.
reset; comment mentat-bot "$(flat_record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(flat_record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); flat=$(sed -n 2p "$STUB/out")
reset; comment mentat-bot "$(record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); folded=$(sed -n 2p "$STUB/out")
check "mentat status reads a flat record and a folded one alike" '[ "$flat" = "built: alpha: 2, claude: 2, maintainer: 2" ] && [ "$folded" = "$flat" ]'

if [ "$failures" -gt 0 ]; then
  exit 1
fi
