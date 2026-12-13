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
# $STUB/comments; a read fails when a file named for it (no_commits, no_comments) exists,
# and a read of the comments waits a second when slow exists. pr comment adds the body to
# $STUB/comments as this account's, with the next id; api --method PATCH of a comment
# replaces its body. Either fails when post_fails exists, and keeps the body in
# $STUB/posted. mentat status's other reads answer as empty. Every call is recorded.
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
  "api --paginate repos/owner/repo/issues/7/comments") [ -f "$STUB/no_comments" ] && exit 1; [ -f "$STUB/slow" ] && sleep 1; cat "$STUB/comments" ;;
  "pr comment 7 --body-file "*)
    [ -f "$STUB/post_fails" ] && exit 1
    cp "$5" "$STUB/posted"
    jq --rawfile b "$5" '. + [{id: (length + 1), user: {login: "mentat-bot"}, body: $b, html_url: "https://github.com/owner/repo/pull/7#issuecomment-\(length + 1)"}]' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"
    echo "https://github.com/owner/repo/pull/7#issuecomment-$(jq length "$STUB/comments")" ;;
  "api --method PATCH repos/owner/repo/issues/comments/"*" -F body=@"*" --jq .html_url")
    [ -f "$STUB/post_fails" ] && exit 1
    id=${4##*/} f=${6#body=@}
    cp "$f" "$STUB/posted"
    jq --rawfile b "$f" --argjson id "$id" 'map(if .id == $id then .body = $b else . end)' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"
    echo "https://github.com/owner/repo/pull/7#issuecomment-$id" ;;
  "api --paginate repos/owner/repo/commits/"*"/check-runs") echo '{"check_runs": []}' ;;
  "api --paginate repos/owner/repo/commits/"*"/status") echo '{"state": "pending", "statuses": []}' ;;
  "api repos/owner/repo --jq .owner.type") echo User ;;
  "pr view 7 --json author,reviews") echo '{"author": {"login": "mentat-bot"}, "reviews": []}' ;;
  "pr view 7 --json reviewRequests") echo '{"reviewRequests": []}' ;;
  "pr view 7 --json body --jq .body") echo '## Decisions and Risks' ;;
  *) exit 99 ;;
esac
STUBEOF
# git answers only where the git folder is, $GITDIR, which the lock on the comment is made in.
export GITDIR="$root/git dir"
mkdir -p "$GITDIR"
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
[ "$*" = "rev-parse --git-common-dir" ] && { printf '%s\n' "$GITDIR"; exit 0; }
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
# posted <record>: the comment written holds the record whole, as an entry after its marker.
posted() { [[ $(cat "$STUB/posted") == *"-->"$'\n'"$1"$'\n\n'* ]]; }
posted_none() { [ ! -f "$STUB/posted" ] && ! grep -q '^pr comment\|^api --method PATCH' "$STUB/calls"; }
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

for args in "" "7" "7 --head $D" "7 claude" "x --head $D claude" "7 --head ${D:0:7} claude" "7 --head $(printf '%s' "$D" | tr 4 A) claude" "7 --head $D Claude" "7 --head $D alpha_2" "7 --head $D ''" "7 --head $D --head $D claude" "7 --other $D claude" "7 --head" \
  "7 --head $D --model claude" "7 --head $D --model '' claude" "7 --head $D --model 'a b' claude" "7 --head $D --model 'a;b' claude" "7 --head $D --model a --model b claude" \
  "7 --head $D --model 'a|b' claude" "7 --head $D --model \"\$(printf 'a\\tb')\" claude" "7 --head $D --model 'a\$b' claude" \
  "7 --head $D --effort claude" "7 --head $D --effort Huge claude" "7 --head $D --effort '' claude" "7 --head $D --effort HIGH claude" "7 --head $D --effort low --effort low claude" \
  "7 --head $D --effort abcdefghijklmnopq claude" "7 --head $D --effort 'lo w' claude" "7 --head $D --effort low-2 claude"; do
  reset
  # shellcheck disable=SC2086 # split on purpose
  eval "rc=\$(run $args)"
  check "usage error (exit 64), nothing read: mentat build-record $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat build-record <pull request number> --head <commit> [--model <id>] [--effort <level>] <name>..." "$STUB/err" && [ ! -f "$STUB/calls" ]'
done

# A model id may hold :, / and @, as cloud providers name models; an effort is any short lowercase word.
reset; rc=$(run 7 --head "$D" --model us.anthropic.claude-sonnet-4-6:0 --effort minimal claude)
check "a model id with : and an effort outside Claude Code's own levels are recorded as given" '[ "$rc" = 0 ] && grep -qxF -- "- Model: us.anthropic.claude-sonnet-4-6:0" "$STUB/posted" && grep -qxF -- "- Effort: minimal" "$STUB/posted"'
reset; rc=$(run 7 --head "$D" --model publishers/anthropic/models/claude-opus@20261201 --effort abcdefghijklmnop claude)
check "a model id with / and @, and an effort of 16 letters, are recorded as given" '[ "$rc" = 0 ] && grep -qxF -- "- Model: publishers/anthropic/models/claude-opus@20261201" "$STUB/posted" && grep -qxF -- "- Effort: abcdefghijklmnop" "$STUB/posted"'

# mentat status reads back what was posted.
reset; printf '%s\n' "$B" >"$STUB/head"; rc=$(run 7 --head "$B" claude); printf '%s\n' "$D" >"$STUB/head"; rm -f "$STUB/head_reads"; rc2=$(run 7 --head "$D" alpha maintainer)
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "mentat status counts the posted records, each folded under its heading" '[ "$rc" = 0 ] && [ "$rc2" = 0 ] && [ "$(sed -n 2p "$STUB/out")" = "built: claude: 2, alpha: 2, maintainer: 2" ] && grep -qxF "<details><summary>Built by alpha, maintainer (2 commits)</summary>" "$STUB/posted"'
# A flat record and the same record folded give mentat status the same heads, builders and commits.
reset; comment mentat-bot "$(flat_record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(flat_record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); flat=$(sed -n 2p "$STUB/out")
reset; comment mentat-bot "$(record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); folded=$(sed -n 2p "$STUB/out")
check "mentat status reads a flat record and a folded one alike" '[ "$flat" = "built: alpha: 2, claude: 2, maintainer: 2" ] && [ "$folded" = "$flat" ]'

# Mentat keeps one comment per pull request, "## Mentat review", edited in place: a table of
# the builders, then each record after its marker, the records under History.
# mentat_comment <first number> <entry>...: adds this account's Mentat comment holding the
# entries, numbered from <first number>, the last shown first and the others under History.
mentat_comment() {
  local n=$1 body last hist="" k=0
  shift
  for e in "$@"; do
    k=$((k + 1))
    if [ "$k" = $# ]; then last=$'<!-- mentat entry '"$((n + k - 1))"$' -->\n'"$e"$'\n'
    else hist="$hist"$'\n<!-- mentat entry '"$((n + k - 1))"$' -->\n'"$e"$'\n'; fi
  done
  body=$'## Mentat review\n\n'"$last"
  [ -z "$hist" ] || body="$body"$'\n<details><summary>History ('"$(($# - 1))"$' entries)</summary>\n'"$hist"$'\n</details>\n'
  jq --rawfile b /dev/stdin '. + [{id: (length + 1), user: {login: "mentat-bot"}, body: $b, html_url: "https://github.com/owner/repo/pull/7#issuecomment-\(length + 1)"}]' "$STUB/comments" <<<"$body" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"
}
writes() { printf '%s %s' "$(grep -c '^pr comment' "$STUB/calls")" "$(grep -c '^api --method PATCH' "$STUB/calls")"; }
mentat_comments() { jq '[.[] | select(.body | startswith("## Mentat review\n"))] | length' "$STUB/comments"; }
TICK='`' NL=$'\n'
# untimed: the comment written, each entry's marker without the time it gives.
untimed() { sed -E 's/^(<!-- mentat entry [0-9]+) [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z -->$/\1 -->/' "$STUB/posted"; }
reset; rc=$(run 7 --head "$D" claude)
check "the first record makes one Mentat comment: the builders table, model and effort not given, and the record under History" '[ "$rc" = 0 ] && [ "$(writes)" = "1 0" ] && [ "$(untimed)" = "## Mentat review

| Commits | Built by | Model | Effort |
| --- | --- | --- | --- |
| ${TICK}main..4444444${TICK} (4) | claude | not given | not given |

<details><summary>History (1 entry)</summary>

<!-- mentat entry 1 -->
$(record "$D" claude "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")

</details>" ] && grep -q "posted the build record of $D on #7 (4 commits, built by claude): https://github.com/owner/repo/pull/7#issuecomment-1" "$STUB/out"'
rm -f "$STUB/head_reads"; rc=$(run 7 --head "$D" --model claude-opus-5-5 --effort high maintainer)
withmodel=$(record "$D" maintainer "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D"); withmodel=${withmodel/$'\n- Range:'/$'\n- Model: claude-opus-5-5\n- Effort: high\n- Range:'}
check "a later record edits that comment, posting none: a second table row with its model and effort, the record numbered 2" '[ "$rc" = 0 ] && [ "$(writes)" = "1 1" ] && [ "$(mentat_comments)" = 1 ] && [ "$(jq length "$STUB/comments")" = 1 ] &&
  grep -qxF "| ${TICK}main..4444444${TICK} (4) | maintainer | claude-opus-5-5 | high |" "$STUB/posted" && [ "$(grep -c "^| ${TICK}main" "$STUB/posted")" = 2 ] &&
  grep -qxF "<details><summary>History (2 entries)</summary>" "$STUB/posted" && [[ $(untimed) == *"<!-- mentat entry 2 -->$NL$withmodel$NL$NL</details>" ]] &&
  grep -q "issuecomment-1$" "$STUB/out"'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "mentat status reads both records in the one comment" '[ "$(sed -n 2p "$STUB/out")" = "built: claude: 4, maintainer: 4" ]'

# Records in one comment give mentat status the same built line as the same records apart.
reset; comment mentat-bot "$(record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")"; comment mentat-bot "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); apart=$(cat "$STUB/out")
reset; mentat_comment 1 "$(record "$B" "alpha, claude" "main..$B (from the base of the pull request)" "$A" "$B")" "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err"); together=$(cat "$STUB/out")
check "mentat status reads records in one Mentat comment as it reads them apart" '[ "$(sed -n 2p <<<"$apart")" = "built: alpha: 2, claude: 2, maintainer: 2" ] && [ "$together" = "$apart" ]'

# Older separate records and the Mentat comment are all read, in the order they stand.
reset; comment mentat-bot "$(record "$A" claude "main..$A (from the base of the pull request)" "$A")"; mentat_comment 1 "$(record "$B" claude "$A..$B (from the previous build record)" "$B")"; old=$(jq -c '.[0]' "$STUB/comments"); rc=$(run 7 --head "$D" maintainer)
check "an older separate record, then the Mentat comment: the range is from the comment's record, which is edited, the older one left" '[ "$rc" = 0 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")" && [ "$(writes)" = "0 1" ] && grep -q "^api --method PATCH repos/owner/repo/issues/comments/2 " "$STUB/calls" && [ "$(jq -c ".[0]" "$STUB/comments")" = "$old" ] && untimed | grep -qxF "<!-- mentat entry 2 -->"'
reset; mentat_comment 1 "$(record "$A" claude "main..$A (from the base of the pull request)" "$A")"; comment mentat-bot "$(record "$B" claude "$A..$B (from the previous build record)" "$B")"; rc=$(run 7 --head "$D" maintainer)
check "the Mentat comment, then a later separate record: the range is from the later one" '[ "$rc" = 0 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")"'
# The builders table has a row for each separate record of the account's too, in order, its
# model and effort not given; another account's record has none, and the separate ones stay.
reset; comment mentat-bot "$(flat_record "$A" alpha "main..$A (from the base of the pull request)" "$A")"; comment someone-else "$(record "$A" beta "main..$A (from the base of the pull request)" "$A")"
mentat_comment 1 "$(record "$B" claude "$A..$B (from the previous build record)" "$B")"; old=$(jq -c '.[0:2]' "$STUB/comments"); rc=$(run 7 --head "$D" --model invented-model --effort low maintainer)
check "the builders table: a row for the separate record first, not given, then the comment's records, another account's left out" '[ "$rc" = 0 ] && [ "$(jq -c ".[0:2]" "$STUB/comments")" = "$old" ] &&
  [ "$(grep "^| ${TICK}" "$STUB/posted")" = "| ${TICK}main..1111111${TICK} (1) | alpha | not given | not given |
| ${TICK}1111111..2222222${TICK} (1) | claude | not given | not given |
| ${TICK}2222222..4444444${TICK} (2) | maintainer | invented-model | low |" ]'

# Two writes at once both land in the one comment.
reset; touch "$STUB/slow"
(cd "$root/work dir" && "$mentat" build-record 7 --head "$D" claude >"$root/race1" 2>&1; echo $? >>"$root/race1") &
(cd "$root/work dir" && "$mentat" build-record 7 --head "$D" maintainer >"$root/race2" 2>&1; echo $? >>"$root/race2") &
wait
check "two records written at once: both in the one comment, posted once and edited once" '[ "$(tail -n 1 "$root/race1")" = 0 ] && [ "$(tail -n 1 "$root/race2")" = 0 ] && [ "$(writes)" = "1 1" ] && [ "$(jq length "$STUB/comments")" = 1 ] &&
  jq -r ".[0].body" "$STUB/comments" | grep -qxF -- "- Built by: claude" && jq -r ".[0].body" "$STUB/comments" | grep -qxF -- "- Built by: maintainer" && [ -z "$(ls -A "$GITDIR")" ]'

# A comment the record would take past 60000 bytes is left; a new one holds the record.
reset; big="## Local Claude review of $B: clean, spec fingerprint none

<details><summary>Full review</summary>

$(head -c 59000 /dev/zero | tr '\0' x)
</details>"
mentat_comment 1 "$(record "$B" claude "main..$B (from the base of the pull request)" "$A" "$B")" "$big"; rc=$(run 7 --head "$D" maintainer)
check "a record past the size limit starts a second Mentat comment, numbered on" '[ "$rc" = 0 ] && [ "$(writes)" = "1 0" ] && [ "$(mentat_comments)" = 2 ] && posted "$(record "$D" maintainer "$B..$D (from the previous build record)" "$C" "$D")" && untimed | grep -qxF "<!-- mentat entry 3 -->" && ! grep -q "entry [12] " "$STUB/posted" && grep -q "issuecomment-2$" "$STUB/out"'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "both Mentat comments are read" '[ "$(sed -n 2p "$STUB/out")" = "built: claude: 2, maintainer: 2" ]'
rm -f "$STUB/head_reads"; rc=$(run 7 --head "$D" alpha)
check "the next record goes to the newer comment" '[ "$rc" = 0 ] && grep -q "^api --method PATCH repos/owner/repo/issues/comments/2 " "$STUB/calls" && untimed | grep -qxF "<!-- mentat entry 4 -->"'

# An entry's text comes back whole, even with lines the comment's own layout uses: the
# writer and reader reviews share (pr_comment_add, pr_comments_json), run as mentat runs them.
lib() { (cd "$root/work dir" && bash -c '. "$1/lib/github.sh" && . "$1/lib/build-record.sh" && eval "$2"' _ "$(dirname "$mentat")/.." "$1"); }
review="## Local Claude review of $D: clean, spec fingerprint none

<details><summary>Full review</summary>

The comment reads each entry after a line such as
<!-- mentat entry 1 -->
and older ones under
<details><summary>History (2 entries)</summary>

REVIEW RESULT: CLEAN
</details>"
printf '%s\n' "$review" >"$root/review"
reset; rc=$(run 7 --head "$D" claude)
lib 'pr_comment_add owner/repo 7 mentat-bot "$PWD/../review" >/dev/null && pr_comments_json owner/repo 7' >"$root/read1"
rm -f "$STUB/head_reads"; rc2=$(run 7 --head "$D" maintainer)
lib 'pr_comments_json owner/repo 7' >"$root/read2"
check "a review quoting an entry's marker line and the History line reads back whole, before and after a later record" '[ "$rc" = 0 ] && [ "$rc2" = 0 ] &&
  [ "$(jq -r "length, (.[1].body == \$r)" --arg r "$review$NL" "$root/read1")" = "2${NL}true" ] &&
  [ "$(jq -r "length, (.[1].body == \$r), (.[2].body | startswith(\"## Build record of \"))" --arg r "$review$NL" "$root/read2")" = "3${NL}true${NL}true" ] &&
  [ "$(jq -r ".[0].body" "$root/read2")" = "$(record "$D" claude "main..$D (from the base of the pull request)" "$A" "$B" "$C" "$D")" ]'
# The newest review is shown open; the records under History stay folded.
check "the newest review shows its own sections open, the records under History folded" '[ "$(grep -cxF "<details open><summary>Full review</summary>" "$STUB/posted")" = 1 ] &&
  [ "$(grep -c "^<details><summary>Built by " "$STUB/posted")" = 2 ] && ! grep -q "^<details open><summary>Built by" "$STUB/posted"'
sed "s/: clean,/: blocking,/" "$root/review" >"$root/review2"
lib 'pr_comment_add owner/repo 7 mentat-bot "$PWD/../review2" >/dev/null && pr_comments_json owner/repo 7' >"$root/read3"
check "a newer review is shown open in its place, the older one folded under History, both reading back whole" '[ "$(grep -cxF "<details open><summary>Full review</summary>" "$STUB/posted")" = 1 ] &&
  [ "$(grep -cxF "<details><summary>Full review</summary>" "$STUB/posted")" = 1 ] && [ "$(sed -n "/^<details open>/=" "$STUB/posted")" -lt "$(sed -n "/^<details><summary>History /=" "$STUB/posted")" ] &&
  [ "$(jq -r "length, (.[1].body == \$r), (.[3].body == \$r2)" --arg r "$review$NL" --arg r2 "$(cat "$root/review2")$NL" "$root/read3")" = "4${NL}true${NL}true" ]'

# Each entry is marked with the time it was written, and entries and separate comments are read
# in the order of their times, so a record an older Mentat posted apart, after the Mentat
# comment was made, stands between the entries written before and after it.
reset; jq -n --arg e1 "$(record "$A" claude "main..$A (from the base of the pull request)" "$A")" --arg e2 "$(record "$C" claude "$B..$C (from the previous build record)" "$C")" \
  --arg l "$(record "$B" alpha "$A..$B (from the previous build record)" "$B")" '[
  {id: 1, user: {login: "mentat-bot"}, created_at: "2026-01-01T00:00:00Z", body: ("## Mentat review\n\n<details><summary>History (2 entries)</summary>\n\n<!-- mentat entry 1 2026-01-01T00:00:00Z -->\n" + $e1 + "\n\n<!-- mentat entry 2 2026-01-03T00:00:00Z -->\n" + $e2 + "\n\n</details>\n")},
  {id: 2, user: {login: "mentat-bot"}, created_at: "2026-01-02T00:00:00Z", body: $l}]' >"$STUB/comments"
lib 'pr_comments_json owner/repo 7' >"$root/read4"
rc=$(run 7 --head "$D" maintainer)
check "a separate record posted between two entries of the Mentat comment is read between them, and the next record runs from the newest entry" '
  [ "$(jq -r ".[] | .body | split(\"\n\")[0]" "$root/read4")" = "## Build record of $A$NL## Build record of $B$NL## Build record of $C" ] &&
  [ "$rc" = 0 ] && posted "$(record "$D" maintainer "$C..$D (from the previous build record)" "$D")" &&
  grep -qE "^<!-- mentat entry 3 [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z -->$" "$STUB/posted" && grep -qxF "<!-- mentat entry 1 2026-01-01T00:00:00Z -->" "$STUB/posted"'

# The lock on the comment, held by another write, makes a record fail as a failed post would.
reset; mkdir "$GITDIR/mentat-comment-7.lock"; rc=$(MENTAT_COMMENT_WAIT_SECONDS=1 run 7 --head "$D" claude); rmdir "$GITDIR/mentat-comment-7.lock"
check "a lock held past the wait: exit 1, nothing posted" '[ "$rc" = 1 ] && posted_none && grep -q "could not post the build record" "$STUB/err"'
# A stale lock is taken over by one write at a time: while another write's takeover holds it,
# the stale lock is left to that takeover; a takeover left long ago is taken over too.
L="$GITDIR/mentat-comment-7.lock"
reset; mkdir "$L" "$L.take"; touch -t 202601010000 "$L"; rc=$(MENTAT_COMMENT_WAIT_SECONDS=1 run 7 --head "$D" claude)
check "a stale lock while another write takes it over: left to that write, exit 1, nothing posted" '[ "$rc" = 1 ] && posted_none && [ -d "$L" ] && [ -d "$L.take" ]'
rm -rf "$L" "$L.take"
reset; mkdir "$L" "$L.take"; touch -t 202601010000 "$L" "$L.take"; rc=$(MENTAT_COMMENT_WAIT_SECONDS=3 run 7 --head "$D" claude)
check "a stale lock and a takeover that ended long ago: both taken over, the record posted" '[ "$rc" = 0 ] && [ "$(writes)" = "1 0" ] && [ -z "$(ls -A "$GITDIR")" ]'

if [ "$failures" -gt 0 ]; then
  exit 1
fi
