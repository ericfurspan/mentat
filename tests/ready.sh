#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat ready` and `mentat stats`, run through bin/mentat with a stub gh
# that answers their reads from files and records each comment it posts or edits, and a stub
# git that gives the git folder (where the lock on the comment is made) and the outside
# reviewers' switch on origin's default branch. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
# A home of the test's own, whose ~/.config/mentat/config.json lists the outside reviewers.
export HOME="$root/home"
export GITDIR="$root/git dir"
mkdir -p "$STUB" "$root/bin" "$root/work dir" "$HOME/.config/mentat" "$GITDIR"
failures=0
check() { if eval "$2"; then printf 'PASS: ready %s\n' "$1"; else printf 'FAIL: ready %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh: pull request 7's head is $STUB/head; its state and head read (pr view --json
# state,headRefOid) gives $STUB/state (OPEN when missing), and from the second such read on
# $STUB/moved_head when it exists, which the second read of pull request 7's comments makes from
# $STUB/move_on_comments_read when that exists. main's .claude/settings.json on github.com is
# $STUB/settings. Pull request N's comments are $STUB/comments-N and commits
# $STUB/commits-N; the head's check runs $STUB/checks and commit statuses $STUB/statuses (none
# when missing); the owner's reads $STUB/pr; the
# description $STUB/body; page N of the closed pull requests by last update $STUB/pulls-N (none
# when missing). pr comment adds the body to
# pull request 7's comments as this account's, with the next id; api --method PATCH of a
# comment replaces its body; each keeps the body in $STUB/posted. Every call is recorded in
# $STUB/calls; any other fails.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
c7=$STUB/comments-7
case "$*" in
  "repo view --json nameWithOwner --jq .nameWithOwner") echo owner/repo ;;
  "api user --jq .login") echo mentat-bot ;;
  "pr view 7 --json state,headRefOid")
    n=$(($(cat "$STUB/state_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/state_reads"
    h=$(cat "$STUB/head"); [ "$n" -gt 1 ] && [ -f "$STUB/moved_head" ] && h=$(cat "$STUB/moved_head")
    jq -n --arg s "$(cat "$STUB/state" 2>/dev/null || echo OPEN)" --arg h "$h" '{state: $s, headRefOid: $h}' ;;
  "pr view 7 --json headRefOid --jq .headRefOid") cat "$STUB/head" ;;
  # The merge state: line N of $STUB/merge, "<mergeable> <mergeStateStatus>", at the Nth read
  # (its last line from then on); a line "fail" fails the read.
  "pr view 7 --json mergeable,mergeStateStatus")
    n=$(($(cat "$STUB/merge_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/merge_reads"
    l=$(sed -n "${n}p" "$STUB/merge"); [ -n "$l" ] || l=$(tail -n 1 "$STUB/merge")
    [ "$l" != fail ] || exit 1
    jq -n --arg m "${l% *}" --arg s "${l#* }" '{mergeable: $m, mergeStateStatus: $s}' ;;
  "pr view 7 --json headRefOid,baseRefName") jq -n --arg h "$(cat "$STUB/head")" '{headRefOid: $h, baseRefName: "main"}' ;;
  "api --paginate repos/owner/repo/issues/"*"/comments")
    n=${3#repos/owner/repo/issues/}; n=${n%/comments}
    if [ "$n" = 7 ] && [ -f "$STUB/move_on_comments_read" ]; then
      k=$(($(cat "$STUB/comment_reads" 2>/dev/null || echo 0) + 1)); echo "$k" >"$STUB/comment_reads"
      [ "$k" -lt 2 ] || cp "$STUB/move_on_comments_read" "$STUB/moved_head"
    fi
    # $STUB/run_on_comments_read, a script, runs at the second read of pull request 7's comments.
    if [ "$n" = 7 ] && [ -f "$STUB/run_on_comments_read" ]; then
      k=$(($(cat "$STUB/run_reads" 2>/dev/null || echo 0) + 1)); echo "$k" >"$STUB/run_reads"
      [ "$k" -lt 2 ] || bash "$STUB/run_on_comments_read"
    fi
    cat "$STUB/comments-$n" ;;
  "api --paginate repos/owner/repo/pulls/"*"/commits") n=${3#repos/owner/repo/pulls/}; cat "$STUB/commits-${n%/commits}" ;;
  "api --paginate repos/owner/repo/commits/$(cat "$STUB/head")/check-runs") cat "$STUB/checks" ;;
  "api --paginate repos/owner/repo/commits/$(cat "$STUB/head")/status")
    if [ -f "$STUB/statuses" ]; then cat "$STUB/statuses"; else echo '{"state": "pending", "statuses": []}'; fi ;;
  "api repos/owner/repo --jq .owner.type") echo User ;;
  "api repos/owner/repo --jq .default_branch") echo main ;;
  "api repos/owner/repo/contents/.claude/settings.json?ref=main") jq -n --rawfile c "$STUB/settings" '{type: "file", encoding: "base64", content: ($c | @base64)}' ;;
  "pr view 7 --json author,reviews") jq '{author, reviews}' "$STUB/pr" ;;
  "pr view 7 --json reviewRequests") jq '{reviewRequests}' "$STUB/pr" ;;
  "pr view 7 --json body --jq .body") cat "$STUB/body" ;;
  "api repos/owner/repo/pulls?state=closed&sort=updated&direction=desc&per_page=100&page="*)
    p=${2##*page=}; if [ -f "$STUB/pulls-$p" ]; then cat "$STUB/pulls-$p"; else echo '[]'; fi ;;
  "pr comment 7 --body-file "*)
    cp "$5" "$STUB/posted"
    jq --rawfile b "$5" '. + [{id: (length + 1), user: {login: "mentat-bot"}, created_at: "2026-02-01T00:00:00Z", body: $b}]' "$c7" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$c7"
    echo "https://github.com/owner/repo/pull/7#issuecomment-$(jq length "$c7")" ;;
  "api --method PATCH repos/owner/repo/issues/comments/"*" -F body=@"*" --jq .html_url")
    id=${4##*/} f=${6#body=@}
    cp "$f" "$STUB/posted"
    jq --rawfile b "$f" --argjson id "$id" 'map(if .id == $id then .body = $b else . end)' "$c7" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$c7"
    echo "https://github.com/owner/repo/pull/7#issuecomment-$id" ;;
  *) echo "$*" >>"$STUB/unknown"; exit 99 ;;
esac
STUBEOF
# git: the git folder, and main's .claude/settings.json on origin ($STUB/settings), read through
# a ref of the run's own, as tests/status.sh's stub gives it; the fetch and the ref's removal,
# git's writes here, are recorded in $STUB/git-writes.
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
[ "$1" = -C ] && shift 2
case "$*" in
  "rev-parse --git-common-dir") printf '%s\n' "$GITDIR"; exit 0 ;;
  "rev-parse --show-toplevel") pwd; exit 0 ;;
  "remote get-url origin") echo https://example.test/owner/repo.git; exit 0 ;;
  "ls-remote --symref origin HEAD") printf 'ref: refs/heads/main\tHEAD\n'; exit 0 ;;
  "fetch -q --no-tags --no-write-fetch-head --refmap= origin +refs/heads/main:refs/mentat/reviewers-"*) echo "$*" >>"$STUB/git-writes"; exit 0 ;;
  "ls-tree refs/mentat/reviewers-"*" -- .claude/settings.json") printf '100644 blob 0123456789012345678901234567890123456789\t.claude/settings.json\n'; exit 0 ;;
  "cat-file blob refs/mentat/reviewers-"*":.claude/settings.json") cat "$STUB/settings"; exit 0 ;;
  "update-ref -d refs/mentat/reviewers-"*) echo "$*" >>"$STUB/git-writes"; exit 0 ;;
  # Pull request 7's head and main fetched into refs of the run's own, whose merge base is
  # $STUB/merge_base (the fetch fails when it is missing); each removed after.
  "fetch -q --no-write-fetch-head --refmap= origin +pull/7/head:refs/mentat/"*" +refs/heads/main:refs/mentat/"*) [ -f "$STUB/merge_base" ]; exit ;;
  "rev-parse --verify -q refs/mentat/"*"/head") cat "$STUB/head"; exit 0 ;;
  "merge-base "*" refs/mentat/"*"/base") cat "$STUB/merge_base"; exit 0 ;;
  "update-ref -d refs/mentat/"*) exit 0 ;;
esac
echo "git $*" >>"$STUB/unknown"; exit 99
STUBEOF
chmod +x "$root/bin/gh" "$root/bin/git"
# sleep, on the PATH only of the runs that wait on a merge state: records each wait.
mkdir -p "$root/sleep"
printf '#!/usr/bin/env bash\necho "$*" >>"$STUB/sleeps"\n' >"$root/sleep/sleep"
chmod +x "$root/sleep/sleep"
# The PATH without the stubs, for mentat item and mentat spec in a real repository (section 5),
# but for the gh stub, which names the repository the pull requests target.
mkdir -p "$root/gh only"
ln -s "$root/bin/gh" "$root/gh only/gh"
PATH_REAL="$root/gh only:$PATH"
export PATH="$root/bin:$PATH"

OLD=1111111111111111111111111111111111111111
# The merge base of pull request 7's head with main, as git gives it from the fetched refs.
MB=4444444444444444444444444444444444444444
H=2222222222222222222222222222222222222222
N=3333333333333333333333333333333333333333
# The request text and fingerprint tests/status.sh checks.
REQ_TEXT=$'Make the README say change.\nLeave every other file alone.\nChecked by reading README.'
REQ_FP=71fca9a263e9
printf '%s\n' "$REQ_TEXT" >"$root/work dir/agreed request.md"
printf 'Something else.\n' >"$root/work dir/other request.md"

# commits <file> <sha>...: commits, each the parent of the next, as GitHub lists them.
commits() {
  local f=$1 all="[]" c p=0000000000000000000000000000000000000000
  shift
  for c in "$@"; do all=$(jq --arg s "$c" --arg p "$p" '. + [{sha: $s, parents: [{sha: $p}]}]' <<<"$all"); p=$c; done
  printf '%s\n' "$all" >"$f"
}
# Pull request 7 at head $H after $OLD, open, CI passed, the repository owner "owner" asked to
# review and the description holding its Decisions and Risks section; outside reviewers off
# on main, so Claude reviews its own build too.
reset() {
  rm -f "$STUB"/* "$HOME/.config/mentat/config.json"; rm -rf "${GITDIR:?}"/*
  printf '%s\n' "$H" >"$STUB/head"; echo '[]' >"$STUB/comments-7"; commits "$STUB/commits-7" "$OLD" "$H"
  printf '%s\n' "$MB" >"$STUB/merge_base"
  echo "MERGEABLE CLEAN" >"$STUB/merge"
  checks completed success
  echo '{"env":{"MENTAT_REVIEWERS":"off"}}' >"$STUB/settings"
  echo '{"author": {"login": "mentat-bot"}, "reviews": [], "reviewRequests": [{"__typename": "User", "login": "owner"}]}' >"$STUB/pr"
  printf '**Status:** In review\n\n## Summary\n\nA change.\n\n## Decisions and Risks\n\n- None.\n' >"$STUB/body"
}
# listed <names>: the home's settings file lists them, main committing no list.
listed() { jq -n --arg l "$1" '{MENTAT_REVIEWERS: ($l | split(", ?"; null))}' >"$HOME/.config/mentat/config.json"; echo '{}' >"$STUB/settings"; }
# checks <status> <conclusion> ...: the head's check runs, one pair each; none with no pairs.
checks() {
  local runs="[]"
  while [ $# -ge 2 ]; do
    runs=$(jq --arg s "$1" --arg c "$2" '. + [{name: "tests", status: $s, conclusion: (if $c == "-" then null else $c end), completed_at: "2026-01-01T00:00:00Z"}]' <<<"$runs")
    shift 2
  done
  jq -n --argjson r "$runs" '{check_runs: $r}' >"$STUB/checks"
}
# statuses <state>...: the head's commit statuses, as GitHub's combined status lists them.
statuses() { jq -n '[$ARGS.positional[] | {context: "ci/\(.)", state: .}] | {state: "pending", statuses: .}' --args "$@" >"$STUB/statuses"; }
# comment <login> <body>: adds a comment to pull request 7, oldest first.
comment() { jq --arg u "$1" --arg b "$2" '. + [{id: (length + 1), user: {login: $u}, created_at: "2026-01-01T00:00:00Z", body: $b}]' "$STUB/comments-7" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments-7"; }
# built_by <head> <names> <commit>...: a build record, as lib/build-record.sh writes it.
built_by() {
  local head=$1 names=$2 body c
  shift 2
  body="## Build record of $head

- Built by: $names${MODEL:+
- Model: $MODEL}
- Range: main..$head (from the base of the pull request)
- Commits ($#):"
  for c in "$@"; do body="$body
  - $c"; done
  comment mentat-bot "$body"
}
# The review headings as lib/review.sh and the reviewers module's lib/outside.sh write them.
claude_local() { comment mentat-bot "## Local Claude review of $1: $2, spec fingerprint ${3:-none}

REVIEW RESULT: X"; }
outside() { comment mentat-bot "## Outside review of $1: spec fingerprint $2, reviewers $3

- $4"; }
run() { (cd "$root/work dir" && "$mentat" ready "$@" >"$STUB/out" 2>"$STUB/err"); echo $?; }
out() { cat "$STUB/out"; }
nothing_written() { [ ! -f "$STUB/posted" ] && ! grep -q '^pr comment\|^api --method PATCH' "$STUB/calls" && [ -z "$(ls -A "$GITDIR")" ]; }
# entry <line>: the comment written holds the Ready check entry <line> after its marker.
entry() { grep -qx -- "$1" "$STUB/posted" && [ "$(grep -B1 -x -- "$1" "$STUB/posted" | head -n 1 | sed -E 's/ [0-9T:-]+Z -->$/ -->/')" = "<!-- mentat entry $(grep -c '^<!-- mentat entry ' "$STUB/posted") -->" ]; }
# shown <line>: the comment's second paragraph, right under its heading, is <line> alone.
shown() { [ "$(sed -n 1p "$STUB/posted")" = "## Mentat review" ] && [ "$(sed -n 3p "$STUB/posted")" = "$1" ] && [ -z "$(sed -n 4p "$STUB/posted")" ] && [ "$(grep -c '^Ready at ' "$STUB/posted")" = 1 ]; }

# 1. Passing: a reviewed head with CI passed, and one with no CI.
reset; listed codex; built_by "$H" claude "$OLD" "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7 --head "$H")
check "an outside review of the head, CI passed: records an independent Ready check naming the reviewer (exit 0)" '[ "$rc" = 0 ] &&
  entry "## Ready check of $H: independent, reviewers codex, spec fingerprint none" && shown "Ready at 2222222: independent review (codex)" &&
  [ "$(out)" = "Ready at 2222222: independent review (codex): https://github.com/owner/repo/pull/7#issuecomment-3" ] && [ -z "$(ls -A "$GITDIR")" ] && [ ! -f "$STUB/unknown" ]'
check "the head is read at the start and again under the comment's lock, after the comments are read and right before the write" '[ "$(cat "$STUB/state_reads")" = 2 ] &&
  [ "$(tail -n 3 "$STUB/calls" | sed "s/ --body-file .*//")" = "$(printf "api --paginate repos/owner/repo/issues/7/comments\npr view 7 --json state,headRefOid\npr comment 7")" ]'
reset; listed codex; built_by "$H" claude "$OLD" "$H"; outside "$H" none codex "codex: clean"; checks; rc=$(run 7 --head "$H")
check "a head on which no CI ran: passes, recording nothing more (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers codex, spec fingerprint none"'
reset; claude_local "$H" clean "$REQ_FP"; built_by "$H" other-agent "$OLD" "$H"; rc=$(run 7 --head "$H" --request "$root/work dir/agreed request.md")
check "--request with the head's review of that fingerprint: the fingerprint is recorded (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers claude, spec fingerprint $REQ_FP"'

# 2. Failing, each condition named, nothing written.
reset; rc=$(run 7 --head "$H")
check "an unreviewed head: not ready (exit 2), saying so, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: no finished review by an eligible reviewer covers 2222222 (head reviewed: no (no review yet))" ] && nothing_written'
reset; listed codex; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7 --head "$H")
check "a review by a reviewer not eligible on the head (Claude, which built it, with Codex listed) does not count" '[ "$rc" = 2 ] && grep -qx "not ready: no finished review by an eligible reviewer covers 2222222 (head reviewed: no (no review yet))" "$STUB/out" && nothing_written'
reset; claude_local "$H" clean; rc=$(run 7 --head "$OLD")
check "a head moved before the check: not ready (exit 2), naming both commits, nothing else read or written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the head of #7 is $H, not $OLD" ] && nothing_written && ! grep -q "comments" "$STUB/calls"'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; printf '%s\n' "$N" >"$STUB/moved_head"; rc=$(run 7 --head "$H")
check "a head moved during the check: not ready (exit 2) at the read right before the write, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the head of #7 moved from $H to $N during the check, or it was closed" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; printf '%s\n' "$N" >"$STUB/move_on_comments_read"; rc=$(run 7 --head "$H")
check "a head moved while the comment is prepared under its lock: not ready (exit 2), nothing written, the lock released" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the head of #7 moved from $H to $N during the check, or it was closed" ] && [ "$(cat "$STUB/comment_reads")" = 2 ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo CLOSED >"$STUB/state"; rc=$(run 7 --head "$H")
check "a pull request that is not open: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: pull request #7 is not open" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; checks completed success completed failure; rc=$(run 7 --head "$H")
check "failed CI on the head: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: CI failed on 2222222" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; checks completed success in_progress -; rc=$(run 7 --head "$H")
check "CI still running on the head: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: CI is still running on 2222222" ] && nothing_written'
for s in failure error; do
  reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; checks; statuses success "$s"; rc=$(run 7 --head "$H")
  check "a commit status of $s on the head, with no check run: not ready (exit 2), CI failed, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: CI failed on 2222222" ] && nothing_written'
done
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; statuses pending; rc=$(run 7 --head "$H")
check "a pending commit status on the head, its check runs passed: not ready (exit 2), CI still running, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: CI is still running on 2222222" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; checks; statuses success; rc=$(run 7 --head "$H")
check "a passed commit status alone on the head: passes (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: same-model, reviewers claude, spec fingerprint none"'
reset; claude_local "$H" clean "$REQ_FP"; rc=$(run 7 --head "$H" --request "$root/work dir/other request.md")
check "a review of another spec than --request: not ready (exit 2), with both fingerprints, nothing written" '[ "$rc" = 2 ] && grep -qx "not ready: the review of 2222222 is not of the agreed request (spec: differs (last review $REQ_FP, file [0-9a-f]*))" "$STUB/out" && [ "$(wc -l <"$STUB/out" | tr -d " ")" = 1 ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo '{"author": {"login": "mentat-bot"}, "reviews": [], "reviewRequests": []}' >"$STUB/pr"; rc=$(run 7 --head "$H")
check "the owner review not requested: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: owner review: not requested" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; printf '**Status:** In review\n\n## Summary\n\nA change.\n' >"$STUB/body"; rc=$(run 7 --head "$H")
check "no Decisions and Risks section: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the Decisions and Risks section is missing" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; printf '**Status:** In review\n\n## Summary\n\nA change.\n\n## Calls made without the maintainer\n\n- None.\n' >"$STUB/body"; rc=$(run 7 --head "$H")
check "the older Calls made without the maintainer heading alone, which mentat status still accepts: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the Decisions and Risks section is missing" ] && nothing_written'
reset; checks completed failure; printf 'No sections.\n' >"$STUB/body"; rc=$(run 7 --head "$H")
check "several failed conditions: each printed on its own line" '[ "$rc" = 2 ] && [ "$(grep -c "^not ready: " "$STUB/out")" = 3 ] && grep -q "^not ready: CI failed" "$STUB/out" && grep -q "^not ready: the Decisions and Risks section is missing" "$STUB/out" && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo "CONFLICTING DIRTY" >"$STUB/merge"; rc=$(run 7 --head "$H")
check "a pull request GitHub reports as conflicting: not ready (exit 2), saying so, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: #7 has a merge conflict with its base; update the branch first" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo "MERGEABLE DIRTY" >"$STUB/merge"; rc=$(run 7 --head "$H")
check "a merge state of DIRTY: not ready (exit 2) as a conflict, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: #7 has a merge conflict with its base; update the branch first" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo "MERGEABLE BEHIND" >"$STUB/merge"; rc=$(run 7 --head "$H")
check "a pull request behind a base that requires up-to-date branches: not ready (exit 2), saying so, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: #7 is behind its base, which requires branches to be up to date; update the branch first" ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo "UNKNOWN UNKNOWN" >"$STUB/merge"; rc=$(PATH="$root/sleep:$PATH" run 7 --head "$H")
check "a merge state that stays unknown: read 5 times 2 seconds apart, then not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: GitHub has not yet computed whether #7 can merge; run mentat ready again" ] && [ "$(cat "$STUB/merge_reads")" = 5 ] && [ "$(tr "\n" " " <"$STUB/sleeps")" = "2 2 2 2 " ] && nothing_written'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; printf 'UNKNOWN UNKNOWN\nMERGEABLE BLOCKED\n' >"$STUB/merge"; rc=$(PATH="$root/sleep:$PATH" run 7 --head "$H")
check "a merge state unknown at first, then computed as BLOCKED: read again, passes (exit 0)" '[ "$rc" = 0 ] && [ "$(cat "$STUB/merge_reads")" = 2 ] && entry "## Ready check of $H: same-model, reviewers claude, spec fingerprint none"'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; echo fail >"$STUB/merge"; rc=$(run 7 --head "$H")
check "a failed read of the merge state: not ready (exit 2), saying so, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: could not read whether #7 can merge" ] && nothing_written'
for args in "" "7" "7 --head" "7 --head ${H:0:7}" "x --head $H" "07 --head $H" "7 8 --head $H" "7 --head $H --head $H" "7 --head $(printf '%s' "$H" | tr 2 A)" "7 --head $H --request" "7 --head $H --other x"; do
  reset
  # shellcheck disable=SC2086 # split on purpose
  rc=$(run $args)
  check "usage error (exit 64), nothing read: mentat ready $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat ready <pull request number> --head <commit> [--request <file>]" "$STUB/err" && [ ! -f "$STUB/calls" ]'
done

# 3. The Ready line under the comment's heading: independent for an outside review and for
# Claude on a round it did not build, same-model for Claude's own-build fallback.
reset; listed codex; built_by "$H" other-agent "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7 --head "$H")
check "Claude's review of a round another agent built: independent" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers claude, spec fingerprint none" && shown "Ready at 2222222: independent review (claude)"'
reset; built_by "$H" claude "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7 --head "$H")
check "Claude's review of its own build, outside reviewers off: same-model" '[ "$rc" = 0 ] && entry "## Ready check of $H: same-model, reviewers claude, spec fingerprint none" && shown "Ready at 2222222: same-model review (Claude reviewed its own build)" &&
  [ "$(out)" = "Ready at 2222222: same-model review (Claude reviewed its own build): https://github.com/owner/repo/pull/7#issuecomment-3" ]'
reset; claude_local "$H" clean; rc=$(run 7 --head "$H")
check "Claude's review where no build record says who built the round: not ready (exit 2), saying to record the build, nothing written" '[ "$rc" = 2 ] &&
  [ "$(out)" = "not ready: no build record says who built the round of 2222222, so the review'"'"'s strength is not known; run mentat build-record first" ] && nothing_written'
reset; built_by "$OLD" other-agent "$OLD"; claude_local "$H" clean; rc=$(run 7 --head "$H")
check "Claude's review of a round the records cover only in part, none naming Claude: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && grep -q "^not ready: no build record says who built the round of 2222222" "$STUB/out" && nothing_written'
reset; built_by "$H" other-agent "$OLD" "$H"; claude_local "$H" clean; rm "$STUB/commits-7"; rc=$(run 7 --head "$H")
check "Claude's review with the commits unread: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && grep -q "^not ready: no build record says who built the round of 2222222" "$STUB/out" && nothing_written'
reset; listed codex; built_by "$H" other-agent "$OLD" "$H"; claude_local "$H" clean; outside "$H" none codex "codex: blocking"; rc=$(run 7 --head "$H")
check "Claude's and an outside review of the head: both named, independent" '[ "$rc" = 0 ] && shown "Ready at 2222222: independent review (claude, codex)"'

# 3a. The fallback review: on a head whose outside review ran and every reviewer it ran stopped
# at its usage quota, Claude's review on a model no
# build record of the round names counts, labeled; a finished outside review of the head, a
# matching model, a claude record with no model or another failure leaves it uncounted.
# outside_run <head> <chosen by> <row>...: the outside review's whole comment, as lib/outside.sh writes it,
# judged from merge base $OUT_MB ($MB when unset; none when empty).
outside_run() {
  local h=$1 by=$2 rows="" r m=${OUT_MB-$MB}
  shift 2
  for r in "$@"; do rows="$rows- $r"$'\n'; done
  comment mentat-bot "## Outside review of $h: spec fingerprint none, reviewers $(printf '%s\n' "$@" | sed 's/:.*//' | paste -sd, - | sed 's/,/, /g')

$rows
- Change reviewed: $OLD..$h
- Reviewers chosen by: $by${m:+
- Merge base: $m}
- Time limit: 1800 seconds
- Time: 2026-01-01T00:00:00Z"
}
# claude_on <head> <models> [<fallback model> [<merge base>]]: Claude's review of the head, its
# record naming the models that ran and, with a fallback model, that it ran as the fallback
# review on it, from the merge base given ($MB when not given).
claude_on() { comment mentat-bot "## Local Claude review of $1: clean, spec fingerprint none

<details><summary>Full review</summary>

- Change reviewed: $OLD..$1
- Agreed request fingerprint: none
- Review budget: 3 reviewed heads
- Claude Code: 2.1.322
- Model: $2
- Effort asked for: high
- Review mode: discovery${3:+
- Fallback review: on $3, merge base ${4:-$MB}}
- Time: 2026-01-01T00:00:00Z

---

REVIEW RESULT: CLEAN

</details>"; }
QUOTA_ROW="codex: quota (codex exited with status 1)"
fallback_case() { # $1 the build record's model, or empty; then the rule that chose and the rows
  local m=$1
  shift
  reset; listed codex; MODEL=$m built_by "$H" claude "$OLD" "$H"; outside_run "$H" "$@"; claude_on "$H" claude-fable-5-2 fable; rc=$(run 7 --head "$H")
}
fallback_case opus "rotation for #7" "$QUOTA_ROW"
check "fallback: the only outside reviewer at its quota, a record naming another model, Claude's review on the fallback model: Ready, labeled fallback (exit 0)" '[ "$rc" = 0 ] &&
  entry "## Ready check of $H: fallback, reviewers claude, spec fingerprint none" && shown "Ready at 2222222: fallback review (Claude on claude-fable-5-2; codex out of usage)" &&
  [ "$(out)" = "Ready at 2222222: fallback review (Claude on claude-fable-5-2; codex out of usage): https://github.com/owner/repo/pull/7#issuecomment-4" ]'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "fallback: mentat status shows the head reviewed by the fallback review and the outside reviewer at its quota" 'grep -q "^head 2222222, reviewed heads 1 of 3, head reviewed: yes (fallback review: Claude on claude-fable-5-2; codex out of usage), outside: posted on 2222222 (codex: quota; " "$STUB/out"'
fallback_case opus "the guardrail path lib/ready.sh" "$QUOTA_ROW"
check "fallback: a security-sensitive head (the guardrail rule chose) at its quota: Ready, labeled fallback (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: fallback, reviewers claude, spec fingerprint none"'
fallback_case opus "--all" "$QUOTA_ROW"
check "fallback: a head the outside review ran on with --all at its quota: Ready, labeled fallback (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: fallback, reviewers claude, spec fingerprint none"'
# The next listed reviewer takes the first's place at its usage quota, in the same comment: with
# both at their quota the head is quota-blocked, and with the next one finished it is reviewed.
reset; listed "codex, wren"; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "list order, then wren after codex's usage quota" "$QUOTA_ROW" "wren: quota (wren gave no answer)"; claude_on "$H" claude-fable-5-2 fable; rc=$(run 7 --head "$H")
check "fallback: the first and the next listed reviewer both at their quota, in one comment: Ready, labeled fallback naming both (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: fallback, reviewers claude, spec fingerprint none" && shown "Ready at 2222222: fallback review (Claude on claude-fable-5-2; codex, wren out of usage)"'
reset; listed "codex, wren"; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "list order, then wren after codex's usage quota" "$QUOTA_ROW" "wren: clean"; rc=$(run 7 --head "$H")
check "the next listed reviewer finished in the place of the first at its quota: Ready, an independent review by it, not a fallback (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers wren, spec fingerprint none"'
fallback_case claude-fable-5-2 "rotation for #7" "$QUOTA_ROW"
check "fallback: a build record naming the review's model is not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
fallback_case fable "rotation for #7" "$QUOTA_ROW"
check "fallback: a build record whose model the review's contains (fable in claude-fable-5-2) is not ready" '[ "$rc" = 2 ] && nothing_written'
fallback_case "" "rotation for #7" "$QUOTA_ROW"
check "fallback: a claude build record with no model is not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
for why in "did not finish (Codex did not finish within 1 seconds)" "did not finish (MENTAT_REVIEWER_CODEX_COMMAND does not name an executable file)"; do
  fallback_case opus "rotation for #7" "codex: $why"
  check "fallback: an outside reviewer that $why is not at its quota: not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
done
reset; listed codex; MODEL=opus built_by "$H" "claude, kestrel" "$OLD" "$H"; outside_run "$H" "--all" "$QUOTA_ROW" "kestrel: clean"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2 fable; rc=$(run 7 --head "$H")
check "fallback: an earlier outside review of the head where a chosen reviewer finished (kestrel, which built the round) makes it not quota-blocked: not ready" '[ "$rc" = 2 ] && nothing_written'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-opus-5-5 opus; rc=$(run 7 --head "$H")
check "fallback: Claude's review on the builder's model (opus in claude-opus-5-5) is not ready" '[ "$rc" = 2 ] && nothing_written'
reset; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2; rc=$(run 7 --head "$H")
check "fallback: with outside reviewers off, Claude's review of its own build stays same-model" '[ "$rc" = 0 ] && entry "## Ready check of $H: same-model, reviewers claude, spec fingerprint none"'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2; rc=$(run 7 --head "$H")
check "fallback: an ordinary Claude review with no fallback record, on a model no record names, is not counted: not ready" '[ "$rc" = 2 ] && nothing_written'
reset; listed codex; built_by "$H" codex "$OLD" "$H"; claude_on "$H" claude-fable-5-2 fable; rc=$(run 7 --head "$H")
check "fallback: a review that records it ran as the fallback counts only as one, never as an ordinary review of a round Claude did not build: not ready" '[ "$rc" = 2 ] && nothing_written'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; claude_on "$H" claude-fable-5-2 fable; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; rc=$(run 7 --head "$H")
check "fallback: a fallback review posted before the outside review's quota result is not counted: not ready" '[ "$rc" = 2 ] && nothing_written'
# The quota result holds for the change it judged: the head's merge base with the base branch,
# which a retargeted base changes without moving the head; git gives it now, from the head and
# the base branch fetched.
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2 fable
printf '%s\n' "$N" >"$STUB/merge_base"; rc=$(run 7 --head "$H")
check "fallback: the merge base moved since the outside review (a retargeted base): not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2 fable
rm -f "$STUB/merge_base"; rc=$(run 7 --head "$H")
check "fallback: the head and base branch cannot be fetched, so the merge base now is unknown: not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2 fable
jq -n --arg o "$OLD" --arg h "$H" --arg n "$N" '[{sha: $o, parents: [{sha: "0000000000000000000000000000000000000000"}]}, {sha: $h, parents: [{sha: $o}, {sha: $n}]}]' >"$STUB/commits-7"; rc=$(run 7 --head "$H")
check "fallback: a pull request that merged its base branch in (two parents outside its commits): Ready, labeled fallback (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: fallback, reviewers claude, spec fingerprint none"'
reset; listed codex; MODEL=opus built_by "$H" claude "$OLD" "$H"; outside_run "$H" "rotation for #7" "$QUOTA_ROW"; claude_on "$H" claude-fable-5-2 fable "$N"; rc=$(run 7 --head "$H")
check "fallback: a fallback review of another merge base than the quota result's and the current one: not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'
# A fallback review of an earlier head from another merge base than the head's now (a retarget,
# then a push) ends no round: Claude's later review of a round it built in part does not count.
reset; listed codex; MODEL=opus built_by "$OLD" claude "$OLD"; outside_run "$OLD" "rotation for #7" "$QUOTA_ROW"; claude_on "$OLD" claude-fable-5-2 fable
built_by "$H" codex "$H"; claude_local "$H" clean; printf '%s\n' "$N" >"$STUB/merge_base"; rc=$(run 7 --head "$H")
check "fallback: an earlier head's fallback review from another merge base than the head's now starts no round: Claude's review of the head is not counted, not ready" '[ "$rc" = 2 ] && nothing_written'
OUT_MB="" fallback_case opus "rotation for #7" "$QUOTA_ROW"
check "fallback: an outside review that records no merge base: not ready, nothing written" '[ "$rc" = 2 ] && nothing_written'

# A second Ready check on a new head: the newest one is shown, both kept under History with
# the times they were written, the first time unchanged.
reset; printf '%s\n' "$OLD" >"$STUB/head"; commits "$STUB/commits-7" "$OLD"; built_by "$OLD" claude "$OLD"; claude_local "$OLD" clean; rc=$(run 7 --head "$OLD")
first=$(grep -B1 -x "## Ready check of $OLD: same-model, reviewers claude, spec fingerprint none" "$STUB/posted" | head -n 1)
printf '%s\n' "$H" >"$STUB/head"; commits "$STUB/commits-7" "$OLD" "$H"; built_by "$H" claude "$H"; claude_local "$H" clean; rm -f "$STUB/state_reads"; rc2=$(run 7 --head "$H")
check "a second Ready check on a new head: shown in place of the first, both under History, the first's marker and time kept" '[ "$rc" = 0 ] && [ "$rc2" = 0 ] &&
  shown "Ready at 2222222: same-model review (Claude reviewed its own build)" && [ "$(grep -c "^## Mentat review$" "$STUB/posted")" = 1 ] &&
  [ "$(sed -n "/^<details><summary>History/,\$p" "$STUB/posted" | grep -c "^## Ready check of ")" = 2 ] && grep -qxF "$first" "$STUB/posted" &&
  [[ $first =~ ^\<!--\ mentat\ entry\ 1\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\ --\>$ ]] && [ "$(jq length "$STUB/comments-7")" = 5 ]'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "mentat status reads the comment with its Ready checks as before" 'grep -q "^head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: passed, owner review: requested, calls section: present$" "$STUB/out"'
jq -n --arg h "$H" '[{number: 7, created_at: "2026-01-01T00:00:00Z", updated_at: "2026-01-02T00:00:00Z", merged_at: "2026-01-02T00:00:00Z", head: {sha: $h}}]' >"$STUB/pulls-1"
(cd "$root/work dir" && "$mentat" stats >"$STUB/out" 2>"$STUB/err"); rc=$?
check "mentat stats reads the Ready checks mentat ready wrote as the pull request's timing data" '[ "$rc" = 0 ] && grep -q "^total: 1 pull requests, timing data for 1 of 1, mean hours to first Ready [0-9.]*, reviewed heads 2," "$STUB/out"'

# 4. mentat stats: merged pull requests 12, 11 merged after it, and 9, opened long before both
# and merged last; the closed pull requests by last update list the three, then 97 closed
# unmerged, filling the first page. 9 has no review; 11 has a blocking review of an earlier
# head, then a new head reviewed, and two Ready checks, the first 3.5 hours after it opened; 12
# has no Ready check, and a blocking review of the head it merged with, which no new head
# followed.
reset
jq -n --arg h "$H" --arg n "$N" '[{number: 9, created_at: "2025-06-01T00:00:00Z", updated_at: "2026-01-04T00:00:00Z", merged_at: "2026-01-04T00:00:00Z", head: {sha: $n}},
  {number: 11, created_at: "2026-01-01T00:00:00Z", updated_at: "2026-01-03T00:00:00Z", merged_at: "2026-01-03T00:00:00Z", head: {sha: $h}},
  {number: 12, created_at: "2026-01-02T00:00:00Z", updated_at: "2026-01-02T12:00:00Z", merged_at: "2026-01-02T12:00:00Z", head: {sha: $n}}]
  + [range(97) | {number: (100 + .), created_at: "2025-12-01T00:00:00Z", updated_at: "2026-01-01T00:00:00Z", merged_at: null, head: {sha: $n}}]' >"$STUB/pulls-1"
commits "$STUB/commits-11" "$OLD" "$H"; commits "$STUB/commits-12" "$N"; commits "$STUB/commits-9" "$N"; echo '[]' >"$STUB/comments-9"
jq -n --arg o "$OLD" --arg h "$H" '[{id: 1, user: {login: "mentat-bot"}, created_at: "2026-01-01T00:30:00Z", body: ("## Mentat review\n\n<details><summary>History (4 entries)</summary>\n"
  + "\n<!-- mentat entry 1 2026-01-01T01:00:00Z -->\n## Local Claude review of \($o): blocking, spec fingerprint none\n"
  + "\n<!-- mentat entry 2 2026-01-01T02:00:00Z -->\n## Local Claude review of \($h): clean, spec fingerprint none\n"
  + "\n<!-- mentat entry 3 2026-01-01T03:30:00Z -->\n## Ready check of \($h): same-model, reviewers claude, spec fingerprint none\n"
  + "\n<!-- mentat entry 4 2026-01-02T05:00:00Z -->\n## Ready check of \($h): same-model, reviewers claude, spec fingerprint none\n\n</details>\n")},
  {id: 2, user: {login: "someone-else"}, created_at: "2026-01-01T00:10:00Z", body: ("## Ready check of \($h): independent, reviewers codex, spec fingerprint none")}]' >"$STUB/comments-11"
jq -n --arg n "$N" '[{id: 3, user: {login: "mentat-bot"}, created_at: "2026-01-02T01:00:00Z", body: "## Local Claude review of \($n): blocking, spec fingerprint none\n"},
  {id: 4, user: {login: "mentat-bot"}, created_at: "2026-01-02T02:00:00Z", body: "## Local Claude review of \($n): clean, spec fingerprint none\n"}]' >"$STUB/comments-12"
(cd "$root/work dir" && "$mentat" stats >"$STUB/out" 2>"$STUB/err"); rc=$?
check "stats: one row per pull request by merge time, newest first, an old one merged last included, hours to the first Ready check, reviewed heads and blocking reviews followed by a new head, and the total (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "pull request   hours to first Ready    reviewed heads  blocking reviews followed by a new head
#9                                     0               0
#11            3.5                     2               1
#12                                    1               0
total: 3 pull requests, timing data for 1 of 3, mean hours to first Ready 3.5, reviewed heads 3, blocking reviews followed by a new head 1" ]'
check "stats: reads the second page, the first being full with fewer merged than the limit" 'grep -q "&page=2\$" "$STUB/calls"'
# 12 shifted onto the second page between the reads, so it is on both.
jq '[.[] | select(.number == 12)]' "$STUB/pulls-1" >"$STUB/pulls-2"
(cd "$root/work dir" && "$mentat" stats >"$STUB/out" 2>"$STUB/err"); rc=$?
check "stats: a pull request on two pages counts once" '[ "$rc" = 0 ] && [ "$(grep -c "^#12 " "$STUB/out")" = 1 ] && grep -q "^total: 3 pull requests," "$STUB/out"'
rm -f "$STUB/pulls-2"
check "stats: reads only, posting and editing nothing, and runs no git fetch or ref update" '! grep -q "^pr comment\|^api --method" "$STUB/calls" && [ ! -f "$STUB/unknown" ] && [ -z "$(ls -A "$GITDIR")" ] && [ ! -f "$STUB/git-writes" ]'
rm -f "$STUB/calls"; (cd "$root/work dir" && "$mentat" stats --limit 2 >"$STUB/out" 2>"$STUB/err"); rc=$?
check "stats --limit 2: the last two merged alone, read from the first page, whose last update is older than the second merge" '[ "$rc" = 0 ] && [ "$(sed -n 2p "$STUB/out")" = "#9                                     0               0" ] &&
  [ "$(sed -n 3p "$STUB/out")" = "#11            3.5                     2               1" ] && [ "$(wc -l <"$STUB/out" | tr -d " ")" = 4 ] && grep -q "^total: 2 pull requests, timing data for 1 of 2," "$STUB/out" && ! grep -q "&page=2\$" "$STUB/calls"'
for args in "x" "--limit" "--limit 0" "--limit 101" "--limit 05" "--limit 5 x"; do
  # shellcheck disable=SC2086 # split on purpose
  (cd "$root/work dir" && "$mentat" stats $args >"$STUB/out" 2>"$STUB/err"); rc=$?
  check "stats usage error (exit 64): mentat stats $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat stats [--limit <n>]" "$STUB/err"'
done

# 5. A local backlog item's lifecycle (skills/backlog/local.md): it is agreed, a pull request
# carrying the Local spec line and no item id is linked to it, a fresh session finds it again,
# and mentat ready reads the approved spec from the item itself. mentat item and mentat spec run
# in a real repository, the stub gh naming the pull requests' repository, owner/repo.
export XDG_DATA_HOME="$root/data"
LB="$XDG_DATA_HOME/mentat/backlog/owner/repo"
lrepo="$root/local repo"
PATH=$PATH_REAL git init -q "$lrepo"
PATH=$PATH_REAL git -C "$lrepo" remote add origin git@github.com:owner/repo.git
# item <arguments>...: mentat item in that repository, as a fresh session runs it.
item() { (cd "$lrepo" && PATH=$PATH_REAL "$mentat" item "$@"); }
# relink <id> <pull requests>: the item's pull requests, written through mentat item edit.
relink() { local v; v=$(item show "$1" --version); sed "s/^Pull requests:.*/Pull requests: $2/" "$LB/$1.md" | item edit "$1" --base "$v" >/dev/null; }
# lreset: section 1's pull request 7, its description carrying the Local spec line, Claude's
# review of a round another agent built, and the switch on.
lreset() {
  reset
  echo '{"MENTAT_LOCAL_BACKLOG": true}' >"$HOME/.config/mentat/config.json"
  printf '**Status:** In review\n\nLocal spec: the agreed spec is in the local backlog.\n\n## Summary\n\nA change.\n\n## Decisions and Risks\n\n- None.\n' >"$STUB/body"
  built_by "$H" other-agent "$OLD" "$H"
}
lreset
printf 'The greeting is fixed.\n' | item new --title "Make the greeting configurable" >/dev/null
DR=$(cd "$lrepo" && PATH=$PATH_REAL "$mentat" spec dir --local)
LSPEC=$'### Problem\n\nThe greeting is fixed.\n\n### Done checks\n\n1. The greeting comes from the settings file.'
printf '# L1: Make the greeting configurable\n\n%s\n\n## Clarifications\n\n- Q: Where? → A: The settings file.\n' "$LSPEC" >"$DR/L1.md"
LFP=$(cd "$lrepo" && PATH=$PATH_REAL "$mentat" spec check "$DR/L1.md")
item agree L1 --draft "$DR/L1.md" --approved "$LFP" >/dev/null
check "local: the item is agreed, its spec recorded with the approved fingerprint" '[ "$DR" = "$XDG_DATA_HOME/mentat/drafts/owner/repo" ] && grep -qx "Approved fingerprint: $LFP" "$LB/L1.md" && grep -qx "Stage: Todo" "$LB/L1.md"'
claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H")
check "local: a pull request no item links: not ready (exit 2), saying so, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: no item in the local backlog of owner/repo links #7" ] && nothing_written'
v=$(item show L1 --version)
sed 's/^Stage: Todo$/Stage: In Progress/; s/^Branch:$/Branch: feat\/greeting/; s/^Pull requests:$/Pull requests: #7/' "$LB/L1.md" | item edit L1 --base "$v" >/dev/null
check "local: a fresh session finds the item from its pull request and from its branch" '[ "$(item list --pr 7 | cut -f1)" = L1 ] && [ "$(item list --branch feat/greeting | cut -f1,2)" = "$(printf "L1\tIn Progress")" ]'
lreset; claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H")
check "local: the head reviewed against the approved spec: Ready recorded with its fingerprint (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers claude, spec fingerprint $LFP" && ! grep -q "^pr view 7 --json closingIssuesReferences\|issue view" "$STUB/calls"'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "local: mentat status reads the same spec, with no --request" 'grep -q ", spec: matches, owner review: " "$STUB/out"'
lreset; claude_local "$H" clean "$REQ_FP"; rc=$(run 7 --head "$H")
check "local: a review of a stale approval (another fingerprint): not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the review of 2222222 is not of the agreed request (spec: differs (last review $REQ_FP, file $LFP))" ] && nothing_written'
cp "$LB/L1.md" "$root/L1.kept"
sed 's/^The greeting is fixed\.$/The greeting is fixed in code./' "$root/L1.kept" >"$LB/L1.md"
lreset; claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H")
check "local: a spec changed after its approval: not ready (exit 2), naming both fingerprints, nothing written" '[ "$rc" = 2 ] && grep -qx "not ready: the spec of L1, which links #7, has fingerprint [0-9a-f]\{12\}, not the approved $LFP: it changed after the approval" "$STUB/out" && nothing_written'
(cd "$root/work dir" && "$mentat" status 7 >"$STUB/out" 2>"$STUB/err")
check "local: mentat status shows that spec as unknown, with why" 'grep -q ", spec: unknown (the spec of L1, which links #7, has fingerprint .* it changed after the approval)," "$STUB/out"'
cp "$root/L1.kept" "$LB/L1.md"
lreset; claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H" --request "$root/work dir/other request.md")
check "local: a --request file that is not the approved spec: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && grep -q "^not ready: the --request file (fingerprint [0-9a-f]*) is not the approved spec of #7 in the local backlog ($LFP)$" "$STUB/out" && nothing_written'
lreset
printf 'sed "s/comes from the settings/is read from the settings/" "%s" >"%s"\n' "$root/L1.kept" "$LB/L1.md" >"$STUB/run_on_comments_read"
claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H")
check "local: a spec changed while the check runs, read again right before the write: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the approved spec of #7 in the local backlog changed or could not be read during the check" ] && [ "$(cat "$STUB/run_reads")" = 2 ] && nothing_written'
cp "$root/L1.kept" "$LB/L1.md"
printf 'Another idea.\n' | item new --title "Another item" >/dev/null; relink L2 "#7"
lreset; claude_local "$H" clean "$LFP"; rc=$(run 7 --head "$H")
check "local: two items linking the pull request: not ready (exit 2), naming both, nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: more than one item in the local backlog of owner/repo links #7 (L1, L2)" ] && nothing_written'
relink L2 ""
# Where lib/item.sh is not loaded, as in mentat-git, which sources the rest of these libraries,
# the local backlog is not read, and local Ready stops there.
lreset; claude_local "$H" clean "$LFP"
rc=$( (cd "$root/work dir" && bash -c 'l=$1; shift; for f in shared build-record status review ready; do . "$l/$f.sh" || exit 1; done; ready_command "$@"' _ "$(dirname "$mentat")/../lib" 7 --head "$H" >"$STUB/out" 2>"$STUB/err"); echo $?)
check "local: without the local backlog's code, as mentat-git runs: not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(out)" = "not ready: the spec of #7 is in the local backlog, which is not read here: run this where the local backlog can be read" ] && nothing_written'

# A Local spec line inside a fenced code block, as in a pull request documenting the feature,
# carries nothing: the pull request is read as one with no local spec.
lreset
printf '**Status:** In review\n\n## Summary\n\nDocuments the line:\n\n```text\nLocal spec: the agreed spec is in the local backlog.\n```\n\n  ~~~\n  Local spec\n  ~~~\n\n## Decisions and Risks\n\n- None.\n' >"$STUB/body"
claude_local "$H" clean; rc=$(run 7 --head "$H")
check "local: a Local spec line only inside fenced code blocks: read as no local spec, Ready recorded (exit 0)" '[ "$rc" = 0 ] && entry "## Ready check of $H: independent, reviewers claude, spec fingerprint none"'
if [ "$failures" -gt 0 ]; then
  exit 1
fi
