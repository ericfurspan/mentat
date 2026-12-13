#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat status`, using a stub gh and a stub git. Prints PASS/FAIL
# per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
# A home of the test's own, whose ~/.config/mentat/config.json lists the outside reviewers.
export HOME="$root/home"
mkdir -p "$STUB" "$root/bin" "$root/work dir" "$HOME/.config/mentat"
failures=0
check() { if eval "$2"; then printf 'PASS: status %s\n' "$1"; else printf 'FAIL: status %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh answers the reads mentat status makes from files in $STUB; any other call is
# recorded in $STUB/writes and fails. git answers only the reads that find the outside
# reviewers here (lib/shared/reviewers.sh reviewers_state): outside any repository, so they are
# unknown, unless $STUB/settings holds main's .claude/settings.json on origin, read through
# a ref of the run's own that is then deleted. Any other git call is a write.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$*" in
  "repo view --json nameWithOwner --jq .nameWithOwner") echo owner/repo ;;
  "api user --jq .login") echo mentat-bot ;;
  "pr view 7 --json headRefOid --jq .headRefOid") cat "$STUB/head" ;;
  "api --paginate repos/owner/repo/issues/7/comments") [ -f "$STUB/no_comments" ] && exit 1; cat "$STUB/comments" ;;
  "api --paginate repos/owner/repo/pulls/7/commits") [ -f "$STUB/no_commits" ] && exit 1; cat "$STUB/commits" ;;
  "api --paginate repos/owner/repo/commits/$(cat "$STUB/head")/check-runs") cat "$STUB/checks" ;;
  "api --paginate repos/owner/repo/commits/$(cat "$STUB/head")/status")
    if [ -f "$STUB/statuses" ]; then cat "$STUB/statuses"; else echo '{"state": "pending", "statuses": []}'; fi ;;
  "api repos/owner/repo --jq .owner.type") [ -f "$STUB/no_owner" ] && exit 1; cat "$STUB/owner_type" ;;
  "pr view 7 --json author,reviews") [ -f "$STUB/no_reviews" ] && exit 1; jq '{author, reviews}' "$STUB/pr" ;;
  "pr view 7 --json reviewRequests") [ -f "$STUB/no_requests" ] && exit 1; jq '{reviewRequests}' "$STUB/pr" ;;
  "pr view 7 --json body --jq .body") [ -f "$STUB/no_body" ] && exit 1; cat "$STUB/body" ;;
  *) echo "$*" >>"$STUB/writes"; exit 99 ;;
esac
STUBEOF
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
[ "$1" = -C ] && shift 2
if [ -f "$STUB/settings" ]; then
  case "$*" in
    "rev-parse --show-toplevel") pwd; exit 0 ;;
    "remote get-url origin") echo https://example.test/owner/repo.git; exit 0 ;;
    "ls-remote --symref origin HEAD") printf 'ref: refs/heads/main\tHEAD\n'; exit 0 ;;
    "fetch -q --no-tags --no-write-fetch-head --refmap= origin +refs/heads/main:refs/mentat/reviewers-"*) exit 0 ;;
    "ls-tree refs/mentat/reviewers-"*" -- .claude/settings.json") printf '100644 blob 0123456789012345678901234567890123456789\t.claude/settings.json\n'; exit 0 ;;
    "cat-file blob refs/mentat/reviewers-"*":.claude/settings.json") cat "$STUB/settings"; exit 0 ;;
    "update-ref -d refs/mentat/reviewers-"*) exit 0 ;;
  esac
elif [ "$*" = "rev-parse --show-toplevel" ]; then
  exit 128
fi
echo "git $*" >>"$STUB/writes"; exit 99
STUBEOF
chmod +x "$root/bin/gh" "$root/bin/git"
export PATH="$root/bin:$PATH"

OLD=1111111111111111111111111111111111111111
H=2222222222222222222222222222222222222222
# The request text and fingerprint tests/review-local.sh checks `mentat review --request` posts.
REQ_TEXT=$'Make the README say change.\nLeave every other file alone.\nChecked by reading README.'
REQ_FP=71fca9a263e9
printf '%s\n' "$REQ_TEXT" >"$root/work dir/agreed request.md"
printf 'Something else.\n' >"$root/work dir/other request.md"

# The pull request the owner reads use, as gh prints its fields: opened by mentat-bot in a
# repository the user "owner" owns, with no reviews and no review requested. Its
# description, as gh prints it with --jq .body, has no "Decisions and Risks" section.
# Outside reviewers are off on main, so every finished review by a reviewer no build
# record names counts.
reset() {
  rm -f "$STUB"/* "$HOME/.config/mentat/config.json"; printf '%s\n' "$H" >"$STUB/head"; echo '[]' >"$STUB/comments"; echo '{"check_runs": []}' >"$STUB/checks"
  echo '{"env":{"MENTAT_REVIEWERS":"off"}}' >"$STUB/settings"
  commits "$OLD" "$H"
  echo User >"$STUB/owner_type"; echo '{"author": {"login": "mentat-bot"}, "reviews": [], "reviewRequests": []}' >"$STUB/pr"
  printf '**Status:** In review\n\n## Summary\n\nA change.\n\n## Decisions\n\n- A choice (agreed)\n' >"$STUB/body"
}
pr_set() { jq "$@" "$STUB/pr" >"$STUB/p.tmp" && mv "$STUB/p.tmp" "$STUB/pr"; }
# review <login> <state> <commit>: adds a submitted review, each later than the one before.
review() { pr_set --arg u "$1" --arg s "$2" --arg c "$3" '.reviews += [{author: {login: $u}, state: $s, submittedAt: "2026-01-01T00:\(.reviews | length + 10):00Z", commit: {oid: $c}}]'; }
# request <login>: adds a requested reviewer; request_team <slug> a requested team.
request() { pr_set --arg u "$1" '.reviewRequests += [{__typename: "User", login: $u}]'; }
request_team() { pr_set --arg t "$1" '.reviewRequests += [{__typename: "Team", name: $t, slug: $t}]'; }
# commits <sha>...: the pull request's commits, each the parent of the next, as GitHub lists them.
commits() {
  local all="[]" c p=0000000000000000000000000000000000000000
  for c in "$@"; do all=$(jq --arg s "$c" --arg p "$p" '. + [{sha: $s, parents: [{sha: $p}]}]' <<<"$all"); p=$c; done
  printf '%s\n' "$all" >"$STUB/commits"
}
# built_by <login> <head> <names> <commit>...: a build record, as lib/build-record.sh writes it.
built_by() {
  local by=$1 head=$2 names=$3 body c
  shift 3
  body="## Build record of $head

- Built by: $names
- Range: main..$head (from the base of the pull request)
- Commits ($#):"
  for c in "$@"; do body="$body
  - $c"; done
  comment "$by" "$body"
}
# comment <login> <body>: adds a comment, oldest first.
comment() { jq --arg u "$1" --arg b "$2" '. + [{user: {login: $u}, body: $b}]' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"; }
# checks <status> <conclusion> ...: the head's check runs, one pair each.
checks() {
  local runs="[]"
  while [ $# -ge 2 ]; do
    runs=$(jq --arg s "$1" --arg c "$2" '. + [{name: "tests", status: $s, conclusion: (if $c == "-" then null else $c end), completed_at: "2026-01-01T00:00:00Z"}]' <<<"$runs")
    shift 2
  done
  jq -n --argjson r "$runs" '{check_runs: $r}' >"$STUB/checks"
}
# The headings exactly as lib/review.sh and the reviewers module's lib/outside.sh write them.
local_review() { comment "${4:-mentat-bot}" "## Local $5 review of $1: $2, spec fingerprint ${3:-none}

<details><summary>Full review</summary>

- Agreed request fingerprint: ${3:-none}
</details>

REVIEW RESULT: X"; }
claude_local() { local_review "$1" "$2" "${3:-none}" "${4:-mentat-bot}" Claude; }
# outside <sha> <fingerprint> <names, comma-separated> <result lines...>: an outside review comment.
outside() {
  local sha=$1 fp=$2 names=$3 body
  shift 3
  body="## Outside review of $sha: spec fingerprint $fp, reviewers $names
"
  for l in "$@"; do body="$body
- $l"; done
  body="$body

- Change reviewed: $OLD..$sha
- Time limit: 1800 seconds

<details><summary>alpha</summary>

- alpha-9: findings
REVIEW RESULT: FINDINGS
</details>"
  comment "${OUTSIDE_BY:-mentat-bot}" "$body"
}
run() { (cd "$root/work dir" && "$mentat" status "$@" >"$STUB/out" 2>"$STUB/err"); echo $?; }
# line <text>: the first line is <text>, and the one other line is the built line.
line() { [ "$(sed -n 1p "$STUB/out")" = "$1" ] && [ "$(wc -l <"$STUB/out" | tr -d ' ')" = 2 ] && [ "$(sed -n '2s/^\(built: \).*/\1/p' "$STUB/out")" = "built: " ]; }
# built <text>: the second and last line is "built: <text>".
built() { [ "$(sed -n 2p "$STUB/out")" = "built: $1" ] && [ "$(wc -l <"$STUB/out" | tr -d ' ')" = 2 ]; }
read_only() { [ ! -f "$STUB/writes" ] && [ -z "$(find "$root/work dir" -newer "$STUB/head" -print -quit)" ]; }

reset; rc=$(run 7)
check "with no reviews prints one line: 0 of 3 reviewed heads, no review yet, no outside review, no CI" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: none, ci: none, owner review: not requested, calls section: missing"'
check "with no build records the built line says so and names every commit as not covered" 'built "no build records; not covered: 1111111, 2222222"'
check "reads only: posts, edits and pushes nothing" 'read_only && ! grep -qv -e "^repo view " -e "^api user " -e "^pr view 7 " -e "^api --paginate repos/owner/repo/" -e "^api repos/owner/repo --jq " "$STUB/calls"'

# The outside field: the outside reviews on the last head Claude reviewed, each listed
# reviewer's result, its spec fingerprint and the list it ran for.
reset; claude_local "$H" "clean"; outside "$H" none "alpha, beta-2, slow" "alpha: blocking" "beta-2: non-blocking only" "slow: did not finish (Slow did not finish within 1 seconds)"; checks completed success; rc=$(run 7)
check "a reviewed head with an outside review: each reviewer's result, the fingerprint and the list" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking, beta-2: non-blocking only, slow: did not finish; spec fingerprint none; reviewers alpha, beta-2, slow), ci: passed, owner review: not requested, calls section: missing"'
reset; claude_local "$H" "non-blocking only"; outside "$H" none "alpha, other-9" "alpha: clean" "other-9: skipped (the mentat-reviewers module has no such reviewer)"; rc=$(run 7)
check "a skipped name is reported as skipped" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: clean, other-9: skipped; spec fingerprint none; reviewers alpha, other-9), ci: none, owner review: not requested, calls section: missing"'

# Legacy headings on already-open pull requests are still parsed.
reset; claude_local "$H" "no findings"; outside "$H" none "alpha, beta-2" "alpha: findings" "beta-2: no findings"; rc=$(run 7)
check "legacy no findings and findings headings are still parsed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: findings, beta-2: no findings; spec fingerprint none; reviewers alpha, beta-2), ci: none, owner review: not requested, calls section: missing"'

# The head moved after the last reviews: the reviews posted stay the old head's record.
reset; claude_local "$OLD" "clean"; outside "$OLD" none alpha "alpha: blocking"; checks completed success in_progress -; rc=$(run 7)
check "the head moved after the last review: names the last reviewed commit, the outside review is still reported on it; CI running" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: no (last reviewed 1111111), outside: posted on 1111111 (alpha: blocking; spec fingerprint none; reviewers alpha), ci: running, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" "clean"; outside "$OLD" none alpha "alpha: clean"; claude_local "$H" blocking; checks completed success completed failure; rc=$(run 7)
check "an outside review of an older head than Claude's last review is not reported; CI failed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: failed, owner review: not requested, calls section: missing"'
reset; claude_local "$H" clean; jq -n '{state: "failure", statuses: [{context: "ci/build", state: "failure"}]}' >"$STUB/statuses"; rc=$(run 7)
check "a failed commit status on the head with no check run: CI failed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: failed, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" blocking; claude_local "$H" incomplete; outside "$H" none alpha "alpha: did not finish (timed out)"; rc=$(run 7)
check "an incomplete Local Claude review and an outside review with no finished reviewer do not count as a reviewed head, while outside on head still shows" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: no (last reviewed 1111111), outside: posted on 2222222 (alpha: did not finish; spec fingerprint none; reviewers alpha), ci: none, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" blocking; claude_local "$H" incomplete; outside "$H" none alpha "alpha: clean"; rc=$(run 7)
check "an incomplete Local Claude review and a finished outside review on the head: the head is reviewed through the outside review and outside on head shows" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: clean; spec fingerprint none; reviewers alpha), ci: none, owner review: not requested, calls section: missing"'

# Which finished review makes the head reviewed: Claude's local review or an outside review
# with a finished reviewer. Claude failing and Codex finishing is reviewed (the skill reads it
# as a weaker review); both failing is not.
reset; claude_local "$H" "clean"; outside "$H" none codex "codex: did not finish (timed out)"; rc=$(run 7)
check "Claude finished, the outside reviewer did not: the head is reviewed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (codex: did not finish; spec fingerprint none; reviewers codex), ci: none, owner review: not requested, calls section: missing"'
reset; claude_local "$H" incomplete "$REQ_FP"; outside "$H" "$REQ_FP" codex "codex: non-blocking only"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "Claude did not finish and Codex finished: the head is reviewed through Codex, spec from Codex" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (codex: non-blocking only; spec fingerprint $REQ_FP, spec matches; reviewers codex), ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$H" incomplete "$REQ_FP"; outside "$H" "$REQ_FP" codex "codex: did not finish (timed out)"; claude_local "$H" incomplete "$REQ_FP"; outside "$H" "$REQ_FP" codex "codex: did not finish (signed out)"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "Claude and Codex both did not finish, after a rerun each: not reviewed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: posted on 2222222 (codex: did not finish; spec fingerprint $REQ_FP, spec matches; reviewers codex), ci: none, spec: no review yet, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" "clean" "$REQ_FP"; claude_local "$H" incomplete "$REQ_FP"; outside "$H" "$REQ_FP" codex "codex: did not finish (timed out)"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "no finished review on the head: spec: is not taken from an older head's review" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: no (last reviewed 1111111), outside: posted on 2222222 (codex: did not finish; spec fingerprint $REQ_FP, spec matches; reviewers codex), ci: none, spec: no review yet, owner review: not requested, calls section: missing"'
reset; outside "$H" "$REQ_FP" "codex, other-9" "codex: did not finish (timed out)" "other-9: skipped (the mentat-reviewers module has no such reviewer)"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "an outside review whose reviewers only did not finish or were skipped does not make the head reviewed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: posted on 2222222 (codex: did not finish, other-9: skipped; spec fingerprint $REQ_FP, spec matches; reviewers codex, other-9), ci: none, spec: no review yet, owner review: not requested, calls section: missing"'

# A rerun that fills a reviewer missing from an earlier outside comment on the head: the outside
# field combines every outside comment on the head and spec, each reviewer's finished result
# outranking a did not finish, and the head counts once; a head with only did not finish
# results counts as none.
reset; outside "$OLD" none "alpha, beta-2" "alpha: did not finish (timed out)" "beta-2: did not finish (out of quota)"; outside "$OLD" none beta-2 "beta-2: did not finish (out of quota)"
outside "$H" none "alpha, beta-2" "alpha: clean" "beta-2: did not finish (out of quota)"; outside "$H" none beta-2 "beta-2: non-blocking only"; rc=$(run 7)
check "a filled reviewer: the head counts once, a head with only did not finish results none" '[ "$rc" = 0 ] && grep -qF "reviewed heads 1 of 3, head reviewed: yes," "$STUB/out"'
check "a filled reviewer: status shows the combined coverage of every outside comment on the head and spec" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: clean, beta-2: non-blocking only; spec fingerprint none; reviewers alpha, beta-2), ci: none, owner review: not requested, calls section: missing"'
# A reviewer that did not finish but marked a (blocking) finding, then finished clean on a
# retry of the same head and spec, shows blocking: the retry does not hide the finding.
reset; comment mentat-bot "## Outside review of $H: spec fingerprint none, reviewers alpha, beta-2

- alpha: did not finish (Alpha's reply has no final REVIEW RESULT line)
- beta-2: clean

<details><summary>Alpha: the reply has no final REVIEW RESULT line; its findings still need sorting</summary>

- (blocking) README:1 says change
</details>"
outside "$H" none alpha "alpha: clean"; rc=$(run 7)
check "a retry that finishes clean after a did not finish with a blocking finding shows blocking for that reviewer" '[ "$rc" = 0 ] && grep -qF "outside: posted on 2222222 (alpha: blocking, beta-2: clean; spec fingerprint none; reviewers alpha, beta-2)," "$STUB/out"'
# The blocking finding is the reviewer's own, from the <details> block its summary names: one
# reviewer's finding never marks another's later clean retry.
reset; comment mentat-bot "## Outside review of $H: spec fingerprint none, reviewers alpha, beta-2

- alpha: blocking
- beta-2: did not finish (Beta-2 is out of quota)

<details><summary>Alpha</summary>

- (blocking) README:1 says change
REVIEW RESULT: BLOCKING
</details>"
outside "$H" none beta-2 "beta-2: clean"; rc=$(run 7)
check "a finished reviewer's blocking finding does not mark a silent reviewer's clean retry" '[ "$rc" = 0 ] && grep -qF "outside: posted on 2222222 (alpha: blocking, beta-2: clean; spec fingerprint none; reviewers alpha, beta-2)," "$STUB/out"'
reset; comment mentat-bot "## Outside review of $H: spec fingerprint none, reviewers alpha, beta-2

- alpha: did not finish (Alpha says the review is incomplete)
- beta-2: did not finish (beta-2's reply has no final REVIEW RESULT line)

<details><summary>Alpha</summary>

Could not read it.
REVIEW RESULT: INCOMPLETE - README could not be read
</details>

<details><summary>beta-2: the reply has no final REVIEW RESULT line; its findings still need sorting</summary>

- (blocking) README:1 says change
</details>"
outside "$H" none "alpha, beta-2" "alpha: clean" "beta-2: clean"; rc=$(run 7)
check "of two that did not finish, only the one whose own block marks a blocking finding shows blocking after clean retries" '[ "$rc" = 0 ] && grep -qF "outside: posted on 2222222 (alpha: clean, beta-2: blocking; spec fingerprint none; reviewers alpha, beta-2)," "$STUB/out"'
# With --request, the requested spec's outside comments on the head are combined even when a
# later outside comment there is for another spec.
reset; outside "$H" "$REQ_FP" "alpha, beta-2" "alpha: clean" "beta-2: did not finish (out of quota)"; outside "$H" "$REQ_FP" beta-2 "beta-2: clean"
outside "$H" 000000000000 alpha "alpha: did not finish (timed out)"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "with --request, outside: combines the requested spec's comments on the head, not a later comment's other spec" '[ "$rc" = 0 ] && grep -qF "outside: posted on 2222222 (alpha: clean, beta-2: clean; spec fingerprint $REQ_FP, spec matches; reviewers alpha, beta-2)," "$STUB/out"'

# spec: comes from the latest finished review on the head, whichever reviewer posted it.
SPEC_OTHER=000000000000
reset; claude_local "$H" "clean" "$REQ_FP"; outside "$H" "$SPEC_OTHER" codex "codex: clean"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "spec: from a finished outside review posted after Claude's" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (codex: clean; spec fingerprint $SPEC_OTHER, spec differs; reviewers codex), ci: none, spec: differs (last review $SPEC_OTHER, file $REQ_FP), owner review: not requested, calls section: missing"'
reset; outside "$H" "$REQ_FP" codex "codex: clean"; claude_local "$H" "clean" "$SPEC_OTHER"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "spec: from Claude's review posted after a finished outside review" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (codex: clean; spec fingerprint $REQ_FP, spec matches; reviewers codex), ci: none, spec: differs (last review $SPEC_OTHER, file $REQ_FP), owner review: not requested, calls section: missing"'
reset; claude_local "$H" "clean" "$REQ_FP"; outside "$H" "$SPEC_OTHER" codex "codex: did not finish (timed out)"; claude_local "$H" incomplete "$SPEC_OTHER"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "spec: a later review that did not finish does not replace the latest finished one" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (codex: did not finish; spec fingerprint $SPEC_OTHER, spec differs; reviewers codex), ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$H" "clean" "$REQ_FP"; claude_local "$OLD" "clean" "$SPEC_OTHER"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "a review of an older head posted later leaves the head reviewed, spec from the head's own review" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: none, spec: matches, owner review: not requested, calls section: missing"'

# Only this account's comments count, and an outside review with a finished reviewer counts as a reviewed head.
reset; claude_local "$OLD" blocking; claude_local "$H" "clean"; outside "$H" none alpha "alpha: blocking"
OUTSIDE_BY=someone-else outside "$H" none alpha "alpha: clean"
comment someone-else "## Local Claude review of $OLD: blocking, spec fingerprint none"; rc=$(run 7)
check "counts only comments by the account gh is signed in as" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking; spec fingerprint none; reviewers alpha), ci: none, owner review: not requested, calls section: missing"'
reset; outside "$H" "$REQ_FP" alpha "alpha: blocking"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "an outside review with a finished reviewer on head makes the head reviewed, with its spec, and shows on outside even before Claude posts" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking; spec fingerprint $REQ_FP, spec matches; reviewers alpha), ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" blocking "$REQ_FP"; outside "$OLD" "$REQ_FP" alpha "alpha: blocking"; outside "$H" "$REQ_FP" alpha "alpha: clean"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "on Head 2 when outside already posted on current head before Claude: status reports current head's outside review and the head reviewed" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: clean; spec fingerprint $REQ_FP, spec matches; reviewers alpha), ci: none, spec: matches, owner review: not requested, calls section: missing"'

# Local Claude reviews count distinct reviewed heads, with the last one's head and fingerprint.
reset; claude_local "$OLD" blocking; claude_local "$H" "clean" "$REQ_FP"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "Local Claude reviews on distinct heads count each head once, with the last one's head and spec fingerprint" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$OLD" blocking; claude_local "$H" blocking none someone-else; rc=$(run 7)
check "a Local Claude review by another account does not count" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: no (last reviewed 1111111), outside: none, ci: none, owner review: not requested, calls section: missing"'

# A changed spec or a changed list on one head: distinct head count stays 1, and the latest outside comment is read.
OTHER_FP=000000000000
BOTH="head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking; spec fingerprint $REQ_FP, spec matches; reviewers alpha), ci: none, spec: matches, owner review: not requested, calls section: missing"
reset; outside "$H" "$REQ_FP" alpha "alpha: blocking"; claude_local "$H" "clean" "$REQ_FP"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "the outside comment before Claude's on the same head: posted, spec matches, 1 reviewed head" '[ "$rc" = 0 ] && line "$BOTH"'
reset; claude_local "$H" "clean" "$REQ_FP"; outside "$H" "$REQ_FP" alpha "alpha: blocking"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "the outside comment after Claude's on the same head: the same line" '[ "$rc" = 0 ] && line "$BOTH"'
reset; claude_local "$H" "clean" "$OTHER_FP"; outside "$H" "$OTHER_FP" alpha "alpha: blocking"; claude_local "$H" "clean" "$REQ_FP"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "the spec changed on one head: distinct reviewed heads stays 1, Claude matches and outside differs" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking; spec fingerprint $OTHER_FP, spec differs; reviewers alpha), ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$H" "clean"; outside "$H" none alpha "alpha: clean"; outside "$H" none "alpha, beta-2" "alpha: clean" "beta-2: blocking"; rc=$(run 7)
check "the list changed on one head: the latest outside review, with its list" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: clean, beta-2: blocking; spec fingerprint none; reviewers alpha, beta-2), ci: none, owner review: not requested, calls section: missing"'

# Comments from before outside reviews ran together are not read: a pull request open
# across the change reports none.
reset; claude_local "$H" "clean"
comment mentat-bot "## Local Alpha review of $OLD: blocking, spec fingerprint none"
comment mentat-bot "Alpha review started on $H"
comment mentat-bot "## Outside review of $H: spec fingerprint none, reviewers Alpha"; rc=$(run 7)
check "an earlier reviewer's own comments and a malformed outside heading are not read" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: none, owner review: not requested, calls section: missing"'

reset; claude_local "$H" blocking "$REQ_FP"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "--request: the fingerprint matches as mentat review --request computes it (a path with spaces works)" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: none, spec: matches, owner review: not requested, calls section: missing"'
other=$(printf '%s' "$(cat "$root/work dir/other request.md")" | shasum -a 256 | cut -c1-12)
rc=$(run 7 --request "$root/work dir/other request.md")
check "--request: a different spec is told apart, with both fingerprints" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: none, spec: differs (last review $REQ_FP, file $other), owner review: not requested, calls section: missing"'
# A long request, past a pipe buffer, whose first line is short, is not called empty.
printf 'Long request.\n' >"$root/work dir/long request.md"
i=0
while [ "$i" -lt 2000 ]; do
  printf 'filler line number %s for a long agreed request, well past a pipe buffer.\n' "$i"
  i=$((i + 1))
done >>"$root/work dir/long request.md"
LONG_FP=$(printf '%s' "$(cat "$root/work dir/long request.md")" | shasum -a 256 | cut -c1-12)
reset; claude_local "$H" blocking "$LONG_FP"; rc=$(run 7 --request "$root/work dir/long request.md")
check "--request: a long file is not called empty, and its fingerprint matches" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: none, spec: matches, owner review: not requested, calls section: missing"'
reset; claude_local "$H" blocking; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "--request: a review without a fingerprint differs" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: none, spec: differs (last review none, file $REQ_FP), owner review: not requested, calls section: missing"'
reset; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "--request with no review yet says so" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: none, ci: none, spec: no review yet, owner review: not requested, calls section: missing"'
# The owner review field, next to last on the line: the review of the repository's owner ("owner"),
# the first that holds. A read it needs that fails makes it unknown, and only it.
NONE="head 2222222, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: none, ci: none"
reset; echo Organization >"$STUB/owner_type"; touch "$STUB/no_reviews" "$STUB/no_requests"; rc=$(run 7)
check "owner review: an organization's repository has no single owner, read before the reviews" '[ "$rc" = 0 ] && line "$NONE, owner review: no single owner, calls section: missing"'
reset; pr_set '.author.login = "owner"'; touch "$STUB/no_requests"; rc=$(run 7)
check "owner review: the owner opened the pull request, read before the requested reviewers" '[ "$rc" = 0 ] && line "$NONE, owner review: author, calls section: missing"'
reset; review owner COMMENTED "$OLD"; review owner APPROVED "$H"; review someone-else CHANGES_REQUESTED "$H"; request owner; rc=$(run 7)
check "owner review: the owner's latest review approves the head, though another account's came later and the owner is still requested" '[ "$rc" = 0 ] && line "$NONE, owner review: approved on head, calls section: missing"'
reset; review owner APPROVED "$OLD"; review someone-else APPROVED "$H"; request_team reviewers; request owner; rc=$(run 7)
check "owner review: requested, when the owner approved only an older head and another account approved this one" '[ "$rc" = 0 ] && line "$NONE, owner review: requested, calls section: missing"'
reset; review owner APPROVED "$H"; review owner COMMENTED "$H"; request someone-else; request_team owner; rc=$(run 7)
check "owner review: not requested, when a comment-only review on the head follows the owner's approval and only another account and a team are requested" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
FULL="head 2222222, reviewed heads 1 of 3, head reviewed: yes, outside: posted on 2222222 (alpha: blocking; spec fingerprint $REQ_FP, spec matches; reviewers alpha), ci: passed, spec: matches"
reset; claude_local "$H" "clean" "$REQ_FP"; outside "$H" "$REQ_FP" alpha "alpha: blocking"; checks completed success; touch "$STUB/no_reviews"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "owner review: reviews that cannot be read are unknown, and the rest of the line is as it was (exit 0)" '[ "$rc" = 0 ] && line "$FULL, owner review: unknown (could not read the reviews), calls section: missing"'
reset; claude_local "$H" "clean" "$REQ_FP"; outside "$H" "$REQ_FP" alpha "alpha: blocking"; checks completed success; review owner COMMENTED "$H"; touch "$STUB/no_requests"; rc=$(run 7 --request "$root/work dir/agreed request.md")
check "owner review: requested reviewers that cannot be read are unknown, and the rest of the line is as it was (exit 0)" '[ "$rc" = 0 ] && line "$FULL, owner review: unknown (could not read the requested reviewers), calls section: missing"'
reset; touch "$STUB/no_owner"; rc=$(run 7)
check "owner review: a repository owner that cannot be read is unknown, and the rest of the line is as it was (exit 0)" '[ "$rc" = 0 ] && line "$NONE, owner review: unknown (could not read the repository owner), calls section: missing"'

# The calls section field, last on the line: whether the description has a Markdown heading
# "Decisions and Risks", where the calls made without the maintainer are logged, or the older
# "Calls made without the maintainer" an open pull request may still have, at any level
# and wherever a template puts it.
reset; printf '**Status:** In review\n\n## Summary\n\nA change.\n\n## Decisions and Risks\n\n- none\n\n## Test plan\n\n- tests/run\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, where the template puts it, after Summary and before Test plan" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; printf '**Status:** In review\n\n## Summary\n\nA change.\n\n## Decisions\n\n- A choice (agreed)\n\n## Calls made without the maintainer\n\n- none\n\n## Risks\n\n- A risk.\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, when the description has the older separate Decisions, Calls made without the maintainer and Risks headings" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; printf '**Status:** In review\r\n\r\n## Summary\r\n\r\nA change.\r\n\r\n### Calls made without the maintainer ###\r\n\r\nnone\r\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, under the older heading alone, at another level with closing hashes, in a body with CRLF line ends" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; printf '**Status:** In review\n\nCalls made without the maintainer: none.\n\n## Calls made without the maintainer today\n\n```\n## Calls made without the maintainer\n```\n\n## Decisions\n\n## Risks\n\n- A risk.\n' >"$STUB/body"; rc=$(run 7)
check "calls section: missing, when the older words are only in prose, a longer heading or a fence, beside only Decisions and Risks headings" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; printf '**Status:** In review\r\n\r\n## Summary\r\n\r\nA change.\r\n\r\n## Test plan\r\n\r\n- tests/run\r\n\r\n#### Decisions and Risks ##  \r\n\r\nnone\r\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, under another heading level with closing hashes, after every other section, in a body with CRLF line ends" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; printf '**Status:** In review\n\nDecisions and Risks: none.\n\n## Decisions and Risks today\n\n####### Decisions and Risks\n\n##Decisions and Risks\n\n    ## Decisions and Risks\n' >"$STUB/body"; rc=$(run 7)
check "calls section: missing, when the words are only in prose, a longer heading, seven hashes, no space after the hashes or an indented code line" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; printf '**Status:** In review\n\n## Summary\n\nThe template now reads:\n\n```markdown\n## Decisions and Risks\n\nnone\n```\n\n## Risks\n\n- A risk.\n' >"$STUB/body"; rc=$(run 7)
check "calls section: missing, when the heading is only inside a fenced code block" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; printf '**Status:** In review\n\n## Summary\n\n  ````markdown\n## Decisions and Risks\n```\n````\n\n## Decisions and Risks\n\nnone\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, when a real heading follows a closed fence, closed only by a line with as many backticks" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; printf '**Status:** In review\n\n## Summary\n\n~~~\n## Decisions and Risks\n~~~\n' >"$STUB/body"; rc=$(run 7)
check "calls section: missing, when the heading is only inside a tilde fence" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; printf '**Status:** In review\n\n## Summary\n\nA change.\n\n  <!-- Template guidance:\n## Decisions and Risks\nList each call. -->\n\n## Risks\n\n- A risk.\n' >"$STUB/body"; rc=$(run 7)
check "calls section: missing, when the heading is only inside a multi-line HTML comment" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; printf '**Status:** In review\n\n## Summary\n\n<!--\n## Decisions and Risks\n-->\n<!-- A one-line note. -->\n\n## Decisions and Risks\n\nnone\n' >"$STUB/body"; rc=$(run 7)
check "calls section: present, when a real heading follows closed HTML comments" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: present"'
reset; : >"$STUB/body"; rc=$(run 7)
check "calls section: an empty description is missing" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing"'
reset; touch "$STUB/no_body"; rc=$(run 7)
check "calls section: a description that cannot be read is unknown, and the rest of the line is as it was (exit 0)" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: unknown (could not read the description)"'

# The built line: each name's count of the pull request's commits, from this account's build
# records, then the commits no record covers. A read of the commits that fails makes it unknown.
X1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
X2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
X3=cccccccccccccccccccccccccccccccccccccccc
reset; commits "$X1" "$X2" "$X3" "$H"; built_by mentat-bot "$X2" claude "$X1" "$X2"; built_by mentat-bot "$H" "alpha, maintainer" "$X3" "$H"; rc=$(run 7)
check "built: each name's commit count, several names on one record" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing" && built "claude: 2, alpha: 2, maintainer: 2"'
reset; commits "$X1" "$X2" "$X3" "$H"; built_by mentat-bot "$X2" claude "$X1" "$X2"; rc=$(run 7)
check "built: the commits no record covers, by short id" '[ "$rc" = 0 ] && built "claude: 2; not covered: ccccccc, 2222222"'
reset; commits "$X1" "$H"; built_by someone-else "$H" alpha "$X1" "$H"; built_by mentat-bot "$H" claude "$H"; rc=$(run 7)
check "built: a record by another account is not read" '[ "$rc" = 0 ] && built "claude: 1; not covered: aaaaaaa"'
reset; commits "$X1" "$H"; built_by mentat-bot "$H" claude "$X1" "$H"; built_by mentat-bot "$H" maintainer "$H"; rc=$(run 7)
check "built: a commit two records cover counts once for each name either gives" '[ "$rc" = 0 ] && built "claude: 2, maintainer: 1"'
reset; commits "$X1" "$H"; built_by mentat-bot "$X3" claude "$X3"; rc=$(run 7)
check "built: a record whose commits were rewritten away covers none of the commits now" '[ "$rc" = 0 ] && built "no recorded commits; not covered: aaaaaaa, 2222222"'
reset; commits; rc=$(run 7)
check "built: with no build records and no commits, only no build records" '[ "$rc" = 0 ] && built "no build records"'
reset; built_by mentat-bot "$H" claude "$H"; touch "$STUB/no_commits"; rc=$(run 7)
check "built: commits that cannot be read are unknown, and the first line is as it was (exit 0)" '[ "$rc" = 0 ] && line "$NONE, owner review: not requested, calls section: missing" && built "unknown (could not read the commits)"'

# Only agents that did not build the newest changes review them: a finished review counts
# only by a reviewer no build record names for its head's round (the commits since the last
# head an eligible reviewer finished on, else the whole pull request). listed <names> lists
# them in the home's settings file, main on origin committing no list; off commits off on
# main; unknown leaves main with no settings to read, so they are unknown.
listed() {
  jq -n --arg l "$1" '{MENTAT_REVIEWERS: ($l | split(", ?"; null))}' >"$HOME/.config/mentat/config.json"
  echo '{}' >"$STUB/settings"
}
off() { echo '{"env":{"MENTAT_REVIEWERS":"off"}}' >"$STUB/settings"; }
unknown() { rm -f "$STUB/settings"; }
first() { sed -n 1p "$STUB/out"; }
says() { grep -qF -- "$1" <<<"$(first)"; }
reset; listed codex; built_by mentat-bot "$H" claude "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "situation a: Claude built the round with Codex listed: Claude's review does not count" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet)"'
outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation a: Codex's finished review makes the head reviewed" '[ "$rc" = 0 ] && says "head reviewed: yes, outside: posted on 2222222 (codex: clean;"'
reset; listed codex; built_by mentat-bot "$H" codex "$OLD" "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation b: Codex built the round: its review does not count, and the outside field says so" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet), outside: posted on 2222222 (codex: clean (not counted);"'
claude_local "$H" clean; rc=$(run 7)
check "situation b: Claude's finished review makes the head reviewed" '[ "$rc" = 0 ] && says "reviewed heads 1 of 3, head reviewed: yes"'
reset; listed codex; built_by mentat-bot "$H" other-agent "$OLD" "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation c: an unlisted agent built the round: Codex's finished review makes the head reviewed" '[ "$rc" = 0 ] && says "head reviewed: yes"'
reset; listed codex; built_by mentat-bot "$H" other-agent "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "situation c: so does Claude's" '[ "$rc" = 0 ] && says "head reviewed: yes"'
reset; listed codex; built_by mentat-bot "$OLD" codex "$OLD"; claude_local "$OLD" blocking; built_by mentat-bot "$H" claude "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation d: Codex built the first head, Claude reviewed it and Claude's builder fixed it: Codex's review of the fix head counts" '[ "$rc" = 0 ] && says "reviewed heads 2 of 3, head reviewed: yes" && built "codex: 1, claude: 1"'
reset; listed codex; built_by mentat-bot "$OLD" codex "$OLD"; claude_local "$OLD" blocking "" someone-else; built_by mentat-bot "$H" claude "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation d: with no eligible review of the first head, the round is the whole pull request and Codex's does not count" '[ "$rc" = 0 ] && says "head reviewed: no (no review yet)"'
reset; listed codex; built_by mentat-bot "$H" "claude, codex" "$OLD" "$H"; claude_local "$H" clean; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation e: Claude and Codex both built the round: neither review counts" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet)"'
reset; off; built_by mentat-bot "$H" claude "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "situation f: outside reviewers off: Claude's review of its own build counts" '[ "$rc" = 0 ] && says "reviewed heads 1 of 3, head reviewed: yes"'
reset; listed ""; claude_local "$H" clean; rc=$(run 7)
check "situation f: none listed: Claude's review counts with no build record" '[ "$rc" = 0 ] && says "reviewed heads 1 of 3, head reviewed: yes" && built "no build records; not covered: 1111111, 2222222"'
reset; unknown; built_by mentat-bot "$H" claude "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "situation g: outside reviewers unknown: Claude's review of a round a record says it built does not count" '[ "$rc" = 0 ] && says "head reviewed: no (no review yet)"'
reset; unknown; built_by mentat-bot "$H" maintainer "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "situation g: outside reviewers unknown: Claude's review counts when no record names it" '[ "$rc" = 0 ] && says "head reviewed: yes"'
reset; unknown; built_by mentat-bot "$H" claude "$OLD" "$H"; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation g: outside reviewers unknown and Claude built the round: Codex's finished review does not count" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet), outside: posted on 2222222 (codex: clean (not counted);"'
reset; listed codex; built_by mentat-bot "$OLD" maintainer "$OLD"; claude_local "$H" clean; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation h: Codex listed and a commit no record covers: no review counts, and the built line names the commit" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet)" && built "maintainer: 1; not covered: 2222222"'
reset; listed codex; commits "$X1" "$H"; built_by mentat-bot "$X1" codex "$X1"; built_by mentat-bot "$H" claude "$H"; claude_local "$X1" blocking; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation i: the last head an eligible reviewer finished on is still in the history: Codex's review of the fix counts" '[ "$rc" = 0 ] && says "head reviewed: yes"'
reset; listed codex; commits "$X1" "$H"; built_by mentat-bot "$X1" codex "$X1"; built_by mentat-bot "$H" claude "$H"; claude_local "$X1" blocking; claude_local "$OLD" blocking; outside "$H" none codex "codex: clean"; rc=$(run 7)
check "situation i: that head was rewritten away: the round is the whole pull request, which Codex helped build, so its review does not count" '[ "$rc" = 0 ] && says "head reviewed: no (last reviewed 1111111)"'
reset; listed "alpha, beta"; built_by mentat-bot "$H" alpha "$OLD" "$H"; outside "$H" none "alpha, beta" "alpha: clean" "beta: did not finish (timed out)"; rc=$(run 7)
check "situation j: a same-head comment whose only finished reviewer is ineligible is no coverage" '[ "$rc" = 0 ] && says "head reviewed: no (no review yet), outside: posted on 2222222 (alpha: clean (not counted), beta: did not finish;"'
reset; listed "codex, wren"; built_by mentat-bot "$H" claude "$OLD" "$H"; claude_local "$H" clean; outside "$H" none "codex, wren" "codex: did not finish (timed out)" "wren: did not finish (timed out)"; rc=$(run 7)
check "outside reviewers on and none finishing: a round Claude built stays not reviewed, its own review not counted" '[ "$rc" = 0 ] && says "reviewed heads 0 of 3, head reviewed: no (no review yet), outside: posted on 2222222 (codex: did not finish, wren: did not finish;"'
reset; listed codex; outside "$H" none "codex, other-9" "codex: builder (built 2222222)" "other-9: skipped (the mentat-reviewers module has no such reviewer)"; rc=$(run 7)
check "a builder row is its own state, not skipped, and is no finished review" '[ "$rc" = 0 ] && says "head reviewed: no (no review yet), outside: posted on 2222222 (codex: builder, other-9: skipped;"'
reset; listed codex; built_by mentat-bot "$H" codex "$OLD" "$H"; claude_local "$H" clean; rc=$(run 7)
check "with outside reviewers listed it reads them as mentat reviewers does and still writes nothing" '[ "$rc" = 0 ] && says "head reviewed: yes" && [ ! -f "$STUB/writes" ]'

reset; rc=$(run 7 --request "$root/no such file.md")
check "--request with a missing file cannot read (exit 1) and reads nothing from GitHub" '[ "$rc" = 1 ] && grep -q "could not read the agreed request file" "$STUB/err" && [ ! -f "$STUB/calls" ]'

reset; touch "$STUB/no_comments"; rc=$(run 7)
check "comments that cannot be read are an error (exit 1), not a status" '[ "$rc" = 1 ] && [ ! -s "$STUB/out" ] && grep -q "could not read the comments on #7" "$STUB/err"'

for args in "" "x" "7 8" "7 --request" "--request $root/x 7" "7 --other f"; do
  reset
  # shellcheck disable=SC2086 # split on purpose
  rc=$(run $args)
  check "usage error (exit 64) for: mentat status $args" '[ "$rc" = 64 ] && grep -q "usage: mentat status <pull request number> \[--request <file>\]" "$STUB/err" && [ ! -f "$STUB/calls" ]'
done

# Retired MENTAT_REVIEW_ROUNDS is ignored even when set to an invalid value; budget stays fixed at 3.
reset; claude_local "$OLD" blocking; claude_local "$H" blocking; rc=$(MENTAT_REVIEW_ROUNDS=10 run 7)
check "retired MENTAT_REVIEW_ROUNDS=10 is ignored: reviewed heads still printed against 3" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: none, owner review: not requested, calls section: missing"'
rc=$(MENTAT_REVIEW_ROUNDS=abc run 7)
check "retired MENTAT_REVIEW_ROUNDS=abc is ignored without error" '[ "$rc" = 0 ] && line "head 2222222, reviewed heads 2 of 3, head reviewed: yes, outside: none, ci: none, owner review: not requested, calls section: missing"'

# This account's records and reviews in one Mentat comment ("## Mentat review", each after its
# marker, the newest shown first and the rest under History) read as the same comments apart.
# fold: this account's comments made one such comment, after everyone else's.
fold() {
  jq '[.[] | select(.user.login == "mentat-bot")] as $m | [.[] | select(.user.login != "mentat-bot")] + [{user: {login: "mentat-bot"}, body: (
    "## Mentat review\n\n<!-- mentat entry \($m | length) -->\n\($m[-1].body)\n\n<details><summary>History (\($m | length - 1) entries)</summary>\n"
    + ([range($m | length - 1) as $i | "\n<!-- mentat entry \($i + 1) -->\n\($m[$i].body)\n"] | join("")) + "\n</details>\n")}]' "$STUB/comments" >"$STUB/c.tmp" && mv "$STUB/c.tmp" "$STUB/comments"
}
# same_folded <setup function>: mentat status prints the same before and after fold.
same_folded() {
  local apart
  reset; "$1"; run 7 >/dev/null; apart=$(cat "$STUB/out")
  fold; run 7 >/dev/null
  [ -n "$apart" ] && [ "$(cat "$STUB/out")" = "$apart" ] && [ "$(jq length "$STUB/comments")" = 1 ]
}
two_rounds() { commits "$X1" "$H"; built_by mentat-bot "$X1" claude "$X1"; claude_local "$X1" blocking; built_by mentat-bot "$H" "alpha, maintainer" "$H"; claude_local "$H" clean; }
own_build() { listed codex; built_by mentat-bot "$H" codex "$OLD" "$H"; outside "$H" none codex "codex: clean"; }
situation_d() { listed codex; built_by mentat-bot "$OLD" codex "$OLD"; claude_local "$OLD" blocking; built_by mentat-bot "$H" claude "$H"; outside "$H" none codex "codex: clean"; }
check "one Mentat comment: the built line and reviewed heads as apart, outside reviewers off" 'same_folded two_rounds && says "reviewed heads 2 of 3" && built "claude: 1, alpha: 1, maintainer: 1"'
check "one Mentat comment: a review its own builder posted is not counted, as apart" 'same_folded own_build && says "outside: posted on 2222222 (codex: clean (not counted);"'
check "one Mentat comment: situation d, the rounds and reviews as apart" 'same_folded situation_d && says "reviewed heads 2 of 3, head reviewed: yes" && built "codex: 1, claude: 1"'

if [ "$failures" -gt 0 ]; then
  exit 1
fi
