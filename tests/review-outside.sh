#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for outside reviewers as adapters, through the commands people run:
# mentat reviewers, mentat review --outside, mentat status and mentat second-opinion. They
# run a copy of Mentat whose reviewers module ships stub adapters instead of the real
# ones (core is copied unchanged): alpha, which finds something; beta, which finds
# nothing; slow, which never finishes within the time limit; and delta, whose tool is the
# command delta-cli, not its name. A real git origin, a stub gh and stub tools.
# Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

src="$(cd "$(dirname "$0")/.." && pwd)"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
export HOME="$root/home" TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
mkdir -p "$STUB" "$root/tools/bin" "$HOME" "$TMPDIR"
failures=0
check() { if eval "$2"; then printf 'PASS: review-outside %s\n' "$1"; else printf 'FAIL: review-outside %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset MENTAT_REVIEWERS MENTAT_REVIEW_TIMEOUT_SECONDS

# The copy: core as it is, the module's code as it is, and only the stub adapters.
copy="$root/mentat"
mkdir -p "$copy/plugins/mentat-reviewers/adapters"
cp -R "$src/bin" "$src/lib" "$copy/" && cp -R "$src/plugins/mentat-reviewers/bin" "$src/plugins/mentat-reviewers/lib" "$copy/plugins/mentat-reviewers/" || exit 1
mentat="$copy/bin/mentat"
# stub_adapter <name> <display> <tool>: an adapter whose tool is the command <tool>.
stub_adapter() {
  sed -e "s/@DISPLAY@/$2/g" -e "s/@TOOL@/$3/g" >"$copy/plugins/mentat-reviewers/adapters/$1.sh" <<'EOF'
# shellcheck shell=bash
adapter_display=@DISPLAY@
adapter_available() { command -v @TOOL@ >/dev/null 2>&1 && return 0; adapter_why="@TOOL@ is not installed"; return 1; }
adapter_run() {
  { printf 'mode %s, head %s, scope %s, from %s\n' "$1" "$head" "${review_mode:-}" "${review_from:-}"; if [ "$1" = review ]; then review_body; else cat "$res/body"; fi; } >"$work/prompt" || adapter_fail "could not write the prompt" "" none
  if [ "$1" = review ] && [ -d "${data:-}" ]; then
    cp "$data/diff" "$STUB/$name.diff" 2>/dev/null
    cp "$data/log" "$STUB/$name.log" 2>/dev/null
  fi
  (cd "$tree" && exec @TOOL@ "$1" "$work/prompt") >"$reply" 2>"$work/err" </dev/null &
  adapter_wait "$!" "the log is kept at $work/err"
  [ "$adapter_rc" -ne 75 ] || adapter_quota "@TOOL@ is out of usage"
  [ "$adapter_rc" -eq 0 ] || adapter_fail "@TOOL@ exited with status $adapter_rc" "its log may hold credentials; the maintainer can read it at $work/err"
}
adapter_meta() { printf -- '- Model: @TOOL@-model-1\n'; }
EOF
}
stub_adapter alpha Alpha alpha-tool
stub_adapter beta Beta beta-tool
stub_adapter slow Slow slow-tool
stub_adapter delta Delta delta-cli

# The tools: each records its run (name, mode, folder, head and hooks marker) and, on a
# line of its own in $STUB/<name>.dir, the folder it ran in, then replies
# as $STUB/<name>.<mode> says, else its default. alpha and beta each wait, briefly, for the
# other to start, and record whether it did, so a run one after the other is told apart.
for t in alpha-tool:alpha beta-tool:beta slow-tool:slow delta-cli:delta; do
  tool=${t%%:*} n=${t#*:}
  cat >"$root/tools/bin/$tool" <<EOF
#!/usr/bin/env bash
n=$n
EOF
  cat >>"$root/tools/bin/$tool" <<'EOF'
printf '%s %s %s %s\n' "$n" "$1" "$(pwd -P)" "$(git rev-parse HEAD 2>/dev/null)" >>"$STUB/tool_calls"
[ -f "$STUB/push_on_tool" ] && cp "$STUB/push_on_tool" "$STUB/head"
pwd -P >"$STUB/$n.dir"
cp "$2" "$STUB/$n.prompt"
touch "$STUB/$n.started"
case "$n" in alpha) other=beta ;; beta) other=alpha ;; *) other="" ;; esac
if [ -n "$other" ] && [ -f "$STUB/expect_$other" ]; then
  i=0; while [ ! -f "$STUB/$other.started" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  [ -f "$STUB/$other.started" ] && touch "$STUB/$n.together"
fi
# Held, slow runs until the test releases it, for at most 10 seconds, then finds nothing.
if [ "$n" = slow ] && [ -f "$STUB/slow.hold" ]; then
  i=0; while [ ! -f "$STUB/slow.release" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n'; exit 0
fi
[ "$n" = slow ] && { echo $$ >"$STUB/slow.pid"; exec sleep 30; }
# Hung, any tool records its process and never finishes on its own.
[ -f "$STUB/$n.hang" ] && { echo $$ >"$STUB/$n.pid"; exec sleep 30; }
[ -f "$STUB/$n.fails" ] && { echo "fake-token-in-log" >&2; exit 3; }
# Out of usage, any tool exits 75, which its stub adapter gives as its usage quota.
[ -f "$STUB/$n.out_of_usage" ] && exit 75
# A folder where the path rewrite writes its copy of the reply, so the rewrite fails.
[ -f "$STUB/$n.block_rewrite" ] && mkdir "$(dirname "$2")/reply.localized"
if [ -f "$STUB/$n.$1" ]; then cat "$STUB/$n.$1"; exit 0; fi
[ -f "$STUB/$n.no_result" ] && { printf -- '- (blocking) %s/README:1 says change\n' "$(pwd -P)"; exit 0; }
[ -f "$STUB/$n.no_result_nonblocking" ] && { printf -- '- (non-blocking) %s/README:1 minor note\n' "$(pwd -P)"; exit 0; }
[ -f "$STUB/$n.no_result_plain" ] && { printf 'Some notes on %s/README, cut short.\n' "$(pwd -P)"; exit 0; }
if [ "$1" = opinion ]; then printf 'Fine.\n\nSECOND OPINION VERDICT: DO IT\n'; exit 0; fi
case "$n" in
  alpha) printf -- '- (blocking) %s/README:1 says change\n\nREVIEW RESULT: BLOCKING\n' "$(pwd -P)" ;;
  *) printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' ;;
esac
EOF
  chmod +x "$root/tools/bin/$tool"
done

# An origin with main and pull request 7, whose head changes README and carries a hooks
# folder whose post-checkout hook leaves a marker. A relative hooks path is read from the
# checkout git runs in, which is on main, so the clone's hooks path is an absolute folder
# with the same hook: a checkout that ran any hook would leave the marker.
git init -q --bare -b main "$root/origin.git"
git init -q -b main "$root/seed"
(cd "$root/seed" && echo base >README && mkdir .claude && echo '{}' >.claude/settings.json &&
  git add README .claude/settings.json && git commit -qm base && git push -q "$root/origin.git" main &&
  git checkout -qb feature && echo change >README && mkdir .hooks &&
  printf '#!/bin/sh\ntouch "$STUB/hook_ran"\n' >.hooks/post-checkout && chmod +x .hooks/post-checkout &&
  git add -A && git commit -qm change && git push -q "$root/origin.git" HEAD:refs/pull/7/head && git checkout -q main)
H=$(git -C "$root/seed" rev-parse feature)
OLD=1111111111111111111111111111111111111111
git clone -q "$root/origin.git" "$root/work"
mkdir -p "$root/clone-hooks" && printf '#!/bin/sh\ntouch "$STUB/hook_ran"\n' >"$root/clone-hooks/post-checkout" && chmod +x "$root/clone-hooks/post-checkout"
git -C "$root/work" config core.hooksPath "$root/clone-hooks"
# settings <json>: main's .claude/settings.json on origin.
settings() {
  printf '%s\n' "$1" >"$root/seed/.claude/settings.json"
  { git -C "$root/seed" diff --quiet || git -C "$root/seed" commit -qam settings; } && git -C "$root/seed" push -q "$root/origin.git" main
}
# listing <names, comma-separated>: the list in the home's ~/.config/mentat/config.json; main
# commits no list.
mkdir -p "$HOME/.config/mentat"
listing() {
  jq -n --arg l "$1" '{MENTAT_REVIEWERS: ($l | split(",") | map(select(length > 0)))}' >"$HOME/.config/mentat/config.json"
  settings '{}'
}

# gh, as in tests/review-codex.sh: the pull request, CI and comments from $STUB; pr comment
# records the body and adds it to the comments, as this account's.
cat >"$root/tools/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "pr view")
    case "$*" in *mergeable*) echo MERGEABLE; exit 0 ;; esac
    n=$(($(cat "$STUB/head_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/head_reads"
    h=$(cat "$STUB/head"); [ "$n" -gt 1 ] && [ -f "$STUB/moved_head" ] && h=$(cat "$STUB/moved_head")
    [ "$n" -gt 2 ] && [ -f "$STUB/head_read_fails" ] && { echo "gh: could not reach the fake host" >&2; exit 1; }
    case "$*" in
      *--jq*) echo "$h" ;;
      *) jq -n --arg h "$h" '{headRefOid: $h, baseRefName: "main", title: "Change README", body: "Requirement: README says change.", closingIssuesReferences: []}' ;;
    esac ;;
  "repo view")
    case "$*" in
      *isPrivate*) if [ -f "$STUB/private" ]; then echo true; else echo false; fi ;;
      *) echo owner/repo ;;
    esac ;;
  "api --paginate")
    case "$3" in
      */check-runs) [ -f "$STUB/ci_read_fails" ] && exit 1; cat "$STUB/check_runs.json" ;;
      # This account's build record naming the maintainer for the head comes first, unless
      # no_record exists, so a listed reviewer may review it.
      */comments)
        c=$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')
        if [ -f "$STUB/no_record" ]; then printf '%s\n' "$c"
        else jq --arg h "$(cat "$STUB/head")" '[{user: {login: "agent-bot"}, body: "## Build record of \($h)\n\n- Built by: maintainer\n- Range: main..\($h) (from the base of the pull request)\n- Commits (1):\n  - \($h)"}] + .' <<<"$c"; fi ;;
      # The pull request's commits: $STUB/commits.json, else its head alone.
      # The head's commit statuses, none (mentat status reads them).
      */status) echo '{"state": "pending", "statuses": []}' ;;
      */pulls/*/commits) cat "$STUB/commits.json" 2>/dev/null || jq -n --arg h "$(cat "$STUB/head")" '[{sha: $h, parents: [{sha: "0000000000000000000000000000000000000000"}]}]' ;;
      *) exit 99 ;;
    esac ;;
  "api user") echo agent-bot ;;
  "api repos/owner/repo") echo User ;;
  "pr comment" | "api --method")
    id=""; while [ $# -gt 0 ]; do case "$1" in --body-file) f=$2 ;; body=@*) f=${1#body=@} ;; repos/*/comments/*) id=${1##*/} ;; esac; shift; done
    # $STUB/comment: the review, the entry the Mentat comment shows first, its sections folded again.
    awk '/^<!-- mentat entry [0-9]+( [0-9T:-]+Z)? -->$/ && !s { s = 1; next } s && /^<details><summary>History \(/ { exit } s { sub(/^<details open>/, "<details>"); a[n++] = $0 } END { while (n > 0 && a[n - 1] == "") n--; for (i = 0; i < n; i++) print a[i] }' "$f" >"$STUB/comment"
    jq --rawfile b "$f" --arg id "$id" 'if $id == "" then . + [{id: (length + 1), user: {login: "agent-bot"}, body: $b}] else map(if .id == ($id | tonumber) then .body = $b else . end) end' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
    echo https://example.test/comment ;;
  *) exit 99 ;;
esac
STUBEOF
chmod +x "$root/tools/bin/gh"
export PATH="$root/tools/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1

# claude_said <sha> <result>: a Local Claude review comment by this account.
claude_said() {
  jq --arg b "## Local Claude review of $1: $2, spec fingerprint ${3:-none}

REVIEW RESULT: X" '. + [{user: {login: "agent-bot"}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
}
reset() {
  rm -f "$STUB"/* "$XDG_CACHE_HOME"/mentat/reviewer-failures-*
  echo "$H" >"$STUB/head"
  echo '[]' >"$STUB/issue_comments.json"
  echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' >"$STUB/check_runs.json"
  claude_said "$H" clean
}
clear_comments() {
  rm -f "$STUB/comment"
  echo '[]' >"$STUB/issue_comments.json"
  claude_said "$H" clean
}
run() { (cd "$root/work" && "$mentat" review --outside "$@" >"$STUB/out" 2>"$STUB/err"); echo $?; }
# with_timeout <JSON value> <command>...: runs <command> with MENTAT_REVIEW_TIMEOUT_SECONDS set
# to the value in the home's settings file, then puts the file back as it was.
with_timeout() {
  local f="$HOME/.config/mentat/config.json" had rc=0
  had=$(cat "$f") || return 1
  jq --argjson t "$1" '. + {MENTAT_REVIEW_TIMEOUT_SECONDS: $t}' "$f" >"$root/timeout.json" && mv "$root/timeout.json" "$f" || return 1
  shift
  "$@" || rc=$?
  printf '%s\n' "$had" >"$f"
  return "$rc"
}
posted() { [ -f "$STUB/comment" ]; }
heading() { [ "$(head -n 1 "$STUB/comment")" = "## Outside review of $H: spec fingerprint ${2:-none}, reviewers $1" ]; }
row() { grep -qxF -- "- $1" "$STUB/comment"; }
said() { grep -qxF -- "$1" "$STUB/out"; }
ran() { grep -c "^$1 " "$STUB/tool_calls" 2>/dev/null | tr -d ' '; }
no_tool_ran() { [ ! -f "$STUB/tool_calls" ]; }

# mentat reviewers lists each name from the module's offline check, running no tool.
listing "alpha,delta,nope"
rc=$(cd "$root/work" && PATH="$root/tools/bin:/usr/bin:/bin:$(dirname "$(command -v jq)")" "$mentat" reviewers >"$STUB/out" 2>&1; echo $?)
check "listing: each listed name and whether it is available, a name with no adapter of its own naming its missing command" '[ "$rc" = 0 ] && [ "$(cat "$STUB/out")" = "reviewers: on
alpha: available
delta: available
nope: not available (MENTAT_REVIEWER_NOPE_COMMAND is not set in ~/.config/mentat/config.json)" ] && no_tool_ran'
mv "$root/tools/bin/delta-cli" "$root/delta-cli.off"
rc=$(cd "$root/work" && "$mentat" reviewers >"$STUB/out" 2>&1; echo $?)
check "listing: a reviewer whose tool command is missing is not available, naming that command" 'grep -qxF "delta: not available (delta-cli is not installed)" "$STUB/out"'
mv "$root/delta-cli.off" "$root/tools/bin/delta-cli"

# Fan-out, with --all: every listed, available reviewer runs at once on the head, one comment records
# the run, and one summary line per reviewer is printed.
listing "alpha,beta"
reset; touch "$STUB/expect_alpha" "$STUB/expect_beta"; rc=$(run --all 7)
check "fan-out: blocking findings from one reviewer exit 2, after one post" '[ "$rc" = 2 ] && posted && [ "$(grep -c "^pr comment" "$STUB/calls")" = 1 ]'
check "fan-out: each reviewer ran once, in review mode, on the head" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && [ "$(grep -c " review .* $H\$" "$STUB/tool_calls")" = 2 ]'
check "fan-out: the reviewers ran in parallel" '[ -f "$STUB/alpha.together" ] && [ -f "$STUB/beta.together" ]'
check "fan-out: each got the review prompt, with the request and the result line" 'grep -q "Requirement: README says change." "$STUB/alpha.prompt" && grep -q "^REVIEW RESULT: CLEAN$" "$STUB/beta.prompt" && grep -q "^mode review, head $H, scope discovery, from " "$STUB/alpha.prompt"'
check "fan-out: review prompt carries the tighter instruction-text bar and drops missing-situation discovery" 'grep -qF "directly contradicts another rule or stated requirement, omits a required guardrail or step, or is likely to mislead a normal agent on the common path" "$STUB/alpha.prompt" && grep -qF "hypothetical edge-case misreadings and phrasing tweaks are (non-blocking) or skipped" "$STUB/alpha.prompt" && grep -qF "judge behavior in those situations against that list: a listed situation the change handles otherwise is an unmet requirement" "$STUB/alpha.prompt" && ! grep -qF "a situation with a realistic trigger that the list misses" "$STUB/alpha.prompt"'
check "the comment names the head, the spec fingerprint and the list, then one result line each" 'heading "alpha, beta" && row "alpha: blocking" && row "beta: clean"'
check "the comment folds each reply with the model that ran, and the reply holds no local path" 'grep -qxF "<details><summary>Alpha</summary>" "$STUB/comment" && grep -qxF -- "- Model: alpha-tool-model-1" "$STUB/comment" && grep -qF -- "- (blocking) README:1 says change" "$STUB/comment" && ! grep -qF "$root" "$STUB/comment" && ! grep -qF "/private/var" "$STUB/comment"'
check "one summary line per reviewer, and each reply printed before them" 'said "alpha: blocking" && said "beta: clean" && grep -qxF "## alpha" "$STUB/out" && said "The outside review posted blocking findings on $H: https://example.test/comment"'
check "the checkouts run no hook, the clone's or the pull request head's" '[ ! -f "$STUB/hook_ran" ]'
check "nothing is left behind: no worktree and no private ref" '[ "$(git -C "$root/work" worktree list | wc -l | tr -d " ")" = 1 ] && [ -z "$(git -C "$root/work" for-each-ref refs/mentat)" ]'
rc=$(cd "$root/work" && "$mentat" status 7 2>&1)
check "status: each listed reviewer's state on the last head Claude reviewed, from the comment" 'grep -qF "outside: posted on ${H:0:7} (alpha: blocking, beta: clean; spec fingerprint none; reviewers alpha, beta)" <<<"$rc"'
listing "beta"
reset; rc=$(run 7)
check "every reviewer finishing clean exits 0" '[ "$rc" = 0 ] && posted && heading beta && row "beta: clean" && said "The outside review found no blocking findings on $H: https://example.test/comment"'
reset; printf -- '- (non-blocking) README:1 minor wording\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/beta.review"; rc=$(run 7)
check "a reviewer finishing NON-BLOCKING ONLY exits 0 and posts its reply" '[ "$rc" = 0 ] && posted && heading beta && row "beta: non-blocking only" && said "beta: non-blocking only" && said "The outside review found no blocking findings on $H: https://example.test/comment"'
reset; printf -- '- (blocking) README:1 real bug\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/beta.review"; rc=$(run 7)
check "fail-closed: a NON-BLOCKING ONLY reply marking a (blocking) finding is promoted to blocking (exit 2) with a note" '[ "$rc" = 2 ] && posted && row "beta: blocking" && said "beta: blocking" && said "The outside review posted blocking findings on $H: https://example.test/comment" && grep -qxF -- "- Note: promoted to blocking because the reply marked a (blocking) finding" "$STUB/comment"'
reset; printf -- '- (blocking) README:1 real bug\n\nREVIEW RESULT: CLEAN\n' >"$STUB/beta.review"; rc=$(run 7)
check "fail-closed: a CLEAN reply marking a (blocking) finding is promoted to blocking (exit 2) with a note" '[ "$rc" = 2 ] && posted && row "beta: blocking" && grep -qxF -- "- Note: promoted to blocking because the reply marked a (blocking) finding" "$STUB/comment"'

# Did not finish: a reviewer that times out, whose tool is missing or fails, never blocks.
listing "beta,slow,delta"
mv "$root/tools/bin/delta-cli" "$root/delta-cli.off"
reset; rc=$(with_timeout 1 run --all 7)
mv "$root/delta-cli.off" "$root/tools/bin/delta-cli"
check "did not finish: the others' results stand, nothing blocks (exit 0), and the run says not every reviewer finished" '[ "$rc" = 0 ] && posted && heading "beta, slow, delta" && row "beta: clean" && said "The outside review found no blocking findings on $H, but not every reviewer finished: https://example.test/comment" && ! said "The outside review found no blocking findings on $H: https://example.test/comment"'
check "did not finish: a timeout is said in public-safe words, under the one time limit" 'row "slow: did not finish (Slow did not finish within 1 seconds)" && said "slow: did not finish (Slow did not finish within 1 seconds)"'
check "did not finish: a missing tool is said, naming its command" 'row "delta: did not finish (delta-cli is not installed)" && [ "$(ran delta)" = 0 ]'
check "did not finish: the timed-out tool was stopped" 'p=$(cat "$STUB/slow.pid"); ! kill -0 "$p" 2>/dev/null'
listing "alpha,beta"
reset; touch "$STUB/beta.fails"; rc=$(run --all 7)
check "a failing tool did not finish; its log is named only on stderr, never posted" '[ "$rc" = 2 ] && row "beta: did not finish (beta-tool exited with status 3)" && grep -q "^mentat: beta: its log may hold credentials; the maintainer can read it at " "$STUB/err" && ! grep -q "fake-token" "$STUB/comment" "$STUB/out" "$STUB/err"'
reset; printf 'Could not read it.\n\nREVIEW RESULT: INCOMPLETE - README could not be read\n' >"$STUB/beta.review"; rc=$(run --all 7)
check "an INCOMPLETE reply did not finish, and its reply is still printed and folded" 'row "beta: did not finish (Beta says the review is incomplete)" && grep -qxF "REVIEW RESULT: INCOMPLETE - README could not be read" "$STUB/out" && grep -qxF "<details><summary>Beta</summary>" "$STUB/comment"'
# Blocking findings in a reply that did not finish still need sorting: the run exits 2;
# non-blocking items alone do not.
listing "beta"
reset; printf -- '- (blocking) README:1 says change\nCould not read the rest.\n\nREVIEW RESULT: INCOMPLETE - lib could not be read\n' >"$STUB/beta.review"; rc=$(run 7)
check "an INCOMPLETE reply holding a blocking finding did not finish, and the run exits 2" '[ "$rc" = 2 ] && posted && row "beta: did not finish (Beta says the review is incomplete)" && grep -qxF -- "- (blocking) README:1 says change" "$STUB/out" && said "The outside review posted blocking findings on $H: https://example.test/comment"'
reset; printf -- '- (non-blocking) README:1 minor note\nCould not read the rest.\n\nREVIEW RESULT: INCOMPLETE - lib could not be read\n' >"$STUB/beta.review"; rc=$(run 7)
check "an INCOMPLETE reply holding only non-blocking items exits 0" '[ "$rc" = 0 ] && posted && row "beta: did not finish (Beta says the review is incomplete)" && ! grep -q "posted blocking findings" "$STUB/out"'
# A reply with no result line that marks a blocking finding is posted in its own block, so a
# session that resumes after the post can still sort it; one with only non-blocking or no mark is not posted.
PARTIAL_SUMMARY="<details><summary>Beta: the reply has no final REVIEW RESULT line; its findings still need sorting</summary>"
reset; touch "$STUB/beta.no_result"; rc=$(run 7)
check "a reply holding a blocking finding with no result line did not finish, is printed with its paths rewritten, posted in its own block, and the run exits 2" '[ "$rc" = 2 ] && posted && row "beta: did not finish (Beta'"'"'s reply has no final REVIEW RESULT line)" && grep -qxF -- "- (blocking) README:1 says change" "$STUB/out" && grep -qxF "$PARTIAL_SUMMARY" "$STUB/comment" && [ "$(grep -c "<details>" "$STUB/comment")" = 1 ]'
check "the posted comment holds the marked reply with no result line, its paths rewritten" 'sed -n "/^<details><summary>Beta: the reply has no final/,/^<\/details>/p" "$STUB/comment" | grep -qxF -- "- (blocking) README:1 says change" && ! grep -qF "$root" "$STUB/comment" && ! grep -qF "/private/var" "$STUB/comment"'
rc=$(cd "$root/work" && "$mentat" status 7 2>&1)
check "status reads a reviewer whose marked reply with no result line was posted as did not finish" 'grep -qF "outside: posted on ${H:0:7} (beta: did not finish; spec fingerprint none; reviewers beta)" <<<"$rc"'
reset; touch "$STUB/beta.no_result_nonblocking"; rc=$(run 7)
check "a reply with no result line and only a non-blocking finding did not finish, is printed, not posted, and exits 0" '[ "$rc" = 0 ] && posted && row "beta: did not finish (Beta'"'"'s reply has no final REVIEW RESULT line)" && grep -qxF -- "- (non-blocking) README:1 minor note" "$STUB/out" && ! grep -q "<details>" "$STUB/comment"'
reset; touch "$STUB/beta.no_result_plain"; rc=$(run 7)
check "a reply with no result line and no marked finding did not finish, is printed, not posted, and the run exits 0" '[ "$rc" = 0 ] && posted && row "beta: did not finish (Beta'"'"'s reply has no final REVIEW RESULT line)" && grep -qxF "Some notes on README, cut short." "$STUB/out" && ! grep -q "<details>" "$STUB/comment"'
listing "alpha,beta"
# Failures in a row, keyed by the adapter's name: the second in a row tells the maintainer now.
reset; touch "$STUB/beta.fails"; run --all 7 >/dev/null; clear_comments; rc=$(run --all 7)
check "the second failure in a row tells the maintainer now, keyed by the adapter's name" 'grep -q "^mentat: tell the maintainer now: Beta has failed 2 times in a row (owner/repo#7): beta-tool exited with status 3" "$STUB/err" && [ -f "$XDG_CACHE_HOME/mentat/reviewer-failures-beta" ]'
rm -f "$STUB/beta.fails"; clear_comments; rc=$(run --all 7)
check "a checked reply ends the row" '[ "$(tail -n 1 "$XDG_CACHE_HOME/mentat/reviewer-failures-beta" | cut -d" " -f2)" = ok ] && ! grep -q "tell the maintainer" "$STUB/err"'
# A cancel while two reviewers run: mentat in its own process group with default INT
# handling (a job this script starts in the background ignores INT), signalled once both
# hung tools have started. Within seconds every tool is stopped and nothing is left: no
# process in its group, no worktree, no private ref, no checkout, no temporary folder.
listing "alpha,beta"
cancel() { # $1 signal, $2 group or pid
  local i
  (
    cd "$root/work" || exit 1
    exec perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV or die' -- "$mentat" review --outside --all 7 >"$STUB/out" 2>"$STUB/err"
  ) &
  ip=$! ready=no
  for i in $(seq 100); do
    if [ -s "$STUB/alpha.pid" ] && [ -s "$STUB/beta.pid" ]; then ready=yes; break; fi
    sleep 0.1
  done
  before=$(git -C "$root/work" worktree list | wc -l | tr -d ' ') took=$SECONDS
  if [ "$2" = group ]; then kill -"$1" -- "-$ip"; else kill -"$1" "$ip"; fi
  wait "$ip"; crc=$?
  for i in $(seq 50); do kill -0 -- "-$ip" 2>/dev/null || break; sleep 0.1; done
  took=$((SECONDS - took))
}
# Stopped by the signal: an exit status above 128. mktemp -d may ignore TMPDIR (macOS's
# does), so the run folder is checked by its path: the folder holding the checkout, tree.
stopped() {
  [ "$ready" = yes ] && [ "$before" -ge 2 ] && [ "$crc" -gt 128 ] && [ "$took" -lt 10 ] && ! kill -0 -- "-$ip" 2>/dev/null &&
    ! kill -0 "$(cat "$STUB/alpha.pid")" 2>/dev/null && ! kill -0 "$(cat "$STUB/beta.pid")" 2>/dev/null &&
    [ "$(git -C "$root/work" worktree list | wc -l | tr -d " ")" = 1 ] && [ -z "$(git -C "$root/work" for-each-ref refs/mentat)" ] &&
    a=$(cat "$STUB/alpha.dir") && b=$(cat "$STUB/beta.dir") && [ -n "$a" ] && [ -n "$b" ] && [ ! -e "$a" ] && [ ! -e "$b" ] &&
    [ "${a##*/}" = tree ] && [ "${b##*/}" = tree ] && [ ! -e "${a%/tree}" ] && [ ! -e "${b%/tree}" ] && [ -z "$(ls -A "$TMPDIR")" ] && ! posted
}
reset; touch "$STUB/alpha.hang" "$STUB/beta.hang"; cancel INT group
check "INT to its process group while two reviewers run stops both, posts nothing and leaves nothing behind" 'stopped'
kill -9 -- "-$ip" 2>/dev/null
reset; touch "$STUB/alpha.hang" "$STUB/beta.hang"; cancel TERM pid
check "TERM to mentat alone while two reviewers run stops both, posts nothing and leaves nothing behind" 'stopped'
kill -9 -- "-$ip" 2>/dev/null
# A raise is told as soon as its reviewer ends, not after the slowest one: slow is held
# until the raise is on stderr, waiting at most 5 seconds for it, and runs 10 at most.
listing "slow,beta"
reset; touch "$STUB/beta.fails"; run --all 7 >/dev/null; clear_comments; rm -f "$STUB/slow.release"; touch "$STUB/slow.hold"
with_timeout 30 run --all 7 >"$STUB/rc.txt" &
i=0; while ! grep -q "^mentat: tell the maintainer now: Beta" "$STUB/err" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
grep -q "^mentat: tell the maintainer now: Beta" "$STUB/err" 2>/dev/null && touch "$STUB/raised_while_slow_ran"
touch "$STUB/slow.release"
wait "$!"
check "a reviewer's raise is told while a slower reviewer still runs, once" '[ -f "$STUB/raised_while_slow_ran" ] && [ "$(grep -c "^mentat: tell the maintainer now: Beta has failed 2 times in a row" "$STUB/err")" = 1 ] && grep -qxF "slow: clean" "$STUB/out"'
rm -f "$STUB/beta.fails"
listing "alpha,beta"
# A checked reply whose paths cannot be rewritten: recorded ok, then did not finish, not
# counted as a failure in a row; so a tool failure after it is the first in a row again.
reset; touch "$STUB/beta.fails"; run --all 7 >/dev/null
rm -f "$STUB/beta.fails"; clear_comments; touch "$STUB/beta.block_rewrite"; rc=$(run --all 7)
check "a checked reply whose paths cannot be rewritten is recorded ok, then did not finish, not counted in a row" '[ "$rc" = 2 ] && row "beta: did not finish (could not rewrite the paths in Beta'"'"'s reply)" && [ "$(tail -n 1 "$XDG_CACHE_HOME/mentat/reviewer-failures-beta" | cut -d" " -f2)" = ok ] && ! grep -q "tell the maintainer" "$STUB/err"'
rm -f "$STUB/beta.block_rewrite"; clear_comments; touch "$STUB/beta.fails"; rc=$(run --all 7)
check "a tool failure after a reply whose paths could not be rewritten is the first in a row again, not raised" '[ "$(tail -n 1 "$XDG_CACHE_HOME/mentat/reviewer-failures-beta" | cut -d" " -f2)" = fail ] && ! grep -q "tell the maintainer" "$STUB/err"'
rm -f "$STUB/beta.fails"
listing "slow,delta"
mv "$root/tools/bin/delta-cli" "$root/delta-cli.off"
reset; rc=$(with_timeout 1 run --all 7)
mv "$root/delta-cli.off" "$root/tools/bin/delta-cli"
check "no reviewer finishes: still posted, one line each, exit 0, and the run says no reviewer finished, not that it found no blocking findings" '[ "$rc" = 0 ] && posted && row "slow: did not finish (Slow did not finish within 1 seconds)" && row "delta: did not finish (delta-cli is not installed)" && said "The outside review posted on $H, but no reviewer finished: https://example.test/comment" && ! grep -q "found no blocking findings" "$STUB/out"'

# Situation b: a listed name with no adapter of its own and no command does not finish,
# naming its command's key, and the rest run.
listing "beta,nope"
reset; rc=$(run --all 7)
check "b: a listed name with no command does not finish, naming the key; the rest run" '[ "$rc" = 0 ] && heading "beta, nope" && row "nope: did not finish (MENTAT_REVIEWER_NOPE_COMMAND is not set in ~/.config/mentat/config.json)" && said "nope: did not finish (MENTAT_REVIEWER_NOPE_COMMAND is not set in ~/.config/mentat/config.json)" && [ "$(ran beta)" = 1 ]'

# CI runs before any outside reviewer; failing or unreadable CI or a head moving after CI starts nothing.
listing "alpha"
reset; echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(run 7)
check "CI fails on the head: exits 4 before launching any reviewer, posts nothing" '[ "$rc" = 4 ] && ! posted && no_tool_ran && grep -q "CI did not pass on $H" "$STUB/out" && ! grep -qF "README:1" "$STUB/out"'
reset; touch "$STUB/ci_read_fails"; rc=$(run 7)
check "unreadable CI through timeout: exits 1 before launching any reviewer, posts nothing" '[ "$rc" = 1 ] && ! posted && no_tool_ran && grep -q "could not read CI on $H" "$STUB/err"'
reset; touch "$STUB/ci_read_fails"; echo "$OLD" >"$STUB/moved_head"; rc=$(run 7)
check "a head that moves while CI is unreadable through timeout: exits 3, not 1, before launching any reviewer" '[ "$rc" = 3 ] && ! posted && no_tool_ran && grep -q "the head moved from $H" "$STUB/err" && ! grep -q "could not read CI" "$STUB/err"'
reset; echo "$OLD" >"$STUB/moved_head"; rc=$(run 7)
check "the head moves right after CI passes: exits 3 before launching any reviewer, posts nothing" '[ "$rc" = 3 ] && ! posted && no_tool_ran && grep -q "the head moved from $H" "$STUB/err"'
reset; echo "$OLD" >"$STUB/push_on_tool"; rc=$(run 7)
check "the head moves during the run: nothing posted (exit 3)" '[ "$rc" = 3 ] && ! posted && [ "$(ran alpha)" = 1 ] && grep -q "the head moved from $H" "$STUB/err"'
reset; touch "$STUB/head_read_fails"; rc=$(run 7)
check "a blocking finding and a failing final read of the head: nothing posted (exit 2), the read error on stderr" '[ "$rc" = 2 ] && ! posted && grep -qF -- "- (blocking) README:1 says change" "$STUB/out" && grep -qxF "gh: could not reach the fake host" "$STUB/err" && grep -qxF "mentat: could not read pull request #7; its blocking findings are printed above" "$STUB/err"'
# The publish check holds the comment: kept in a local file, the findings already printed.
reset; cfg=$HOME/.config/mentat/config.json
jq '. + {MENTAT_PRIVATE_WORDS: ["README:1"]}' "$cfg" >"$cfg.new" && mv "$cfg.new" "$cfg" && rc=$(run 7)
jq 'del(.MENTAT_PRIVATE_WORDS)' "$cfg" >"$cfg.new" && mv "$cfg.new" "$cfg"
check "a held comment is not posted (exit 9), says where it is kept, and the findings are printed" '[ "$rc" = 9 ] && ! posted && grep -q "^mentat: not posted: the comment holds .*; the maintainer can read it at " "$STUB/err" && grep -qF -- "- (blocking) README:1 says change" "$STUB/out"'

# No Claude-first gate: outside reviewers run standalone and in parallel with Local Claude,
# regardless of whether Claude has posted a review on the head (or posted incomplete).
listing "alpha"
reset; echo '[]' >"$STUB/issue_comments.json"; rc=$(run 7)
check "standalone: no Claude review of the head still runs outside reviewers and posts (exit 2)" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'
reset; echo '[]' >"$STUB/issue_comments.json"; claude_said "$H" blocking; rc=$(run 7)
check "Claude's latest review of the head has blocking findings: outside reviewers run and post" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'
reset; echo '[]' >"$STUB/issue_comments.json"; claude_said "$H" "non-blocking only"; rc=$(run 7)
check "Claude's latest review of the head has non-blocking only: outside reviewers run and post" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'
reset; echo '[]' >"$STUB/issue_comments.json"; claude_said "$H" findings; rc=$(run 7)
check "Claude's legacy findings review of the head still lets outside reviewers run" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'
reset; echo '[]' >"$STUB/issue_comments.json"; claude_said "$H" incomplete; rc=$(run 7)
check "Claude's latest review of the head is incomplete: outside reviewers still run and post" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'
reset; echo '[]' >"$STUB/issue_comments.json"; claude_said "$OLD" clean; rc=$(run 7)
check "Claude reviewed only an older head: outside reviewers still run on the current head" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && heading alpha && row "alpha: blocking"'

# Per-reviewer Discovery vs Scoped Verification (and Fallback) on Heads 2-3.
BASE=$(git -C "$root/seed" merge-base feature main)
(cd "$root/seed" && git checkout -q feature && echo fix2 >>README && git commit -qam "fix2" && git push -q "$root/origin.git" HEAD:refs/pull/8/head)
H2=$(git -C "$root/seed" rev-parse feature)
(cd "$root/seed" && git checkout -q "$BASE" && git checkout -qb rebased && printf 'change\nfix2\n' >README && git commit -qam "rebased" && git push -q "$root/origin.git" HEAD:refs/pull/9/head)
H_REBASE=$(git -C "$root/seed" rev-parse rebased)
(cd "$root/seed" && git checkout -q main && echo main2 >MAIN2 && git add MAIN2 && git commit -qm "main2" && git push -q "$root/origin.git" main)
MAIN2=$(git -C "$root/seed" rev-parse main)
(cd "$root/seed" && git checkout -q feature && git merge -q --no-edit main && git push -q "$root/origin.git" HEAD:refs/pull/10/head)
H_MERGE=$(git -C "$root/seed" rev-parse feature)
(cd "$root/seed" && git checkout -q main)

# Helper to add an outside review comment with optional body details and login.
outside_said() { # $1 sha, $2 fp, $3 reviewers_csv, $4 body_lines, $5 login (optional)
  local body="## Outside review of $1: spec fingerprint $2, reviewers $3

$4"
  jq --arg u "${5:-agent-bot}" --arg b "$body" '. + [{user: {login: $u}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
}

# Mixed outside reviewers (situation m): alpha completed on H, beta failed on H ->
# on H2, alpha runs Scoped Verification ($H..$H2) with prior blocking data, beta runs Discovery ($BASE..$H2).
listing "alpha,beta"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$H" none "alpha, beta" "- alpha: blocking
- beta: did not finish (timed out)

<details><summary>Alpha</summary>

- (blocking) README:1 prior alpha bug
REVIEW RESULT: BLOCKING
</details>"
rc=$(run --all 8)
check "mixed outside (situation m): alpha runs scoped verification ($H..$H2) with prior blocking data while beta (which failed on H) runs discovery ($BASE..$H2)" '[ "$rc" = 2 ] && posted && grep -q "^mode review, head $H2, scope scoped, from $H\$" "$STUB/alpha.prompt" && grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/alpha.prompt" && grep -q "prior alpha bug" "$STUB/alpha.prompt" && grep -q "Do not open new findings on unchanged lines" "$STUB/alpha.prompt" && [ "$(cat "$STUB/alpha.diff")" = "$(git -C "$root/seed" diff "$H" "$H2")" ] && grep -q "^mode review, head $H2, scope discovery, from $BASE\$" "$STUB/beta.prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/beta.prompt" && [ "$(cat "$STUB/beta.diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ]'
check "outside: the Scoped prompt lacks the Summary-disagreement instruction and the Discovery prompt keeps it" '! grep -q "your sentence and the description.s disagree" "$STUB/alpha.prompt" && grep -q "open no new finding on the description" "$STUB/alpha.prompt" && grep -q "your sentence and the description.s disagree" "$STUB/beta.prompt"'

# Newly added outside reviewer (situation m): H had only alpha; H2 adds beta.
listing "alpha,beta"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$H" none "alpha" "- alpha: blocking

<details><summary>Alpha</summary>

- (blocking) README:1 prior solo alpha bug
REVIEW RESULT: BLOCKING
</details>"
rc=$(run --all 8)
check "newly added outside reviewer (situation m): alpha runs scoped verification while newly added beta runs discovery" '[ "$rc" = 2 ] && grep -q "^mode review, head $H2, scope scoped, from $H\$" "$STUB/alpha.prompt" && grep -q "^mode review, head $H2, scope discovery, from $BASE\$" "$STUB/beta.prompt"'

# Spec fingerprint change (situation o): prior review on H has different spec fp -> Discovery; none matches none -> Scoped.
listing "alpha"
printf 'Spec A\n' >"$root/spec_a.md"; FP_A=$("$mentat" fingerprint "$root/spec_a.md")
printf 'Spec B\n' >"$root/spec_b.md"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$H" "$FP_A" "alpha" "- alpha: blocking

- (blocking) README:1 old spec bug"
rc=$(run --request "$root/spec_b.md" 8)
check "spec fingerprint changed on Head 2 (situation o): runs Discovery ($BASE..$H2) with no prior blocking data from old spec" '[ "$rc" = 2 ] && grep -q "^mode review, head $H2, scope discovery, from $BASE\$" "$STUB/alpha.prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/alpha.prompt" && ! grep -q "old spec bug" "$STUB/alpha.prompt"'

# Legacy findings comment included (situation t); comments on $head and by other accounts excluded (situation q).
listing "alpha"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$H" none "alpha" "- alpha: findings

<details><summary>Alpha</summary>

- (blocking) README:1 legacy blocker
- (non-blocking) README:1 legacy nit
REVIEW RESULT: FINDINGS
</details>"
outside_said "$H" none "alpha" "- alpha: blocking

- (blocking) README:1 intruder spoof" "someone-else"
claude_said "$H2" blocking
rc=$(run 8)
check "legacy findings included (situation t), other account and same-head comments excluded (situation q)" '[ "$rc" = 2 ] && grep -q "^mode review, head $H2, scope scoped, from $H\$" "$STUB/alpha.prompt" && grep -q "legacy blocker" "$STUB/alpha.prompt" && ! grep -q "intruder spoof" "$STUB/alpha.prompt" && ! grep -q "Local Claude review of $H2" "$STUB/alpha.prompt"'

# Same-head blindness: a same-head comment with one reviewer finished blocking and another that
# did not finish stays out of a fill's prior blocking data, while the earlier head's is in it.
listing "alpha,beta"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$H" none "alpha, beta" "- alpha: clean
- beta: blocking

- (blocking) README:1 first head bug"
outside_said "$H2" none "alpha, beta" "- alpha: blocking
- beta: did not finish (Beta is out of quota)

<details><summary>Alpha</summary>

- (blocking) README:1 same-head alpha bug
REVIEW RESULT: BLOCKING
</details>"
rc=$(run --all 8)
check "a same-head comment with a finished blocking review and a reviewer that did not finish is not in the fill's prior blocking data" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && grep -q "^mode review, head $H2, scope scoped, from $H\$" "$STUB/beta.prompt" && grep -q "first head bug" "$STUB/beta.prompt" && ! grep -q "same-head alpha bug" "$STUB/beta.prompt"'

# Fallbacks (situation n): missing prev_head, not an ancestor (rebased), merge base moved (merged main).
listing "alpha"
reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H2" >"$STUB/head"
outside_said "$OLD" none "alpha" "- alpha: blocking

- (blocking) README:1 missing prev bug"
rc=$(run 8)
check "fallback (situation n): missing prev_head falls back to full diff ($BASE..$H2) with prior blocking data and note" '[ "$rc" = 2 ] && grep -q "^mode review, head $H2, scope scoped-fallback, from $BASE\$" "$STUB/alpha.prompt" && grep -q "missing prev bug" "$STUB/alpha.prompt" && grep -q "missing from this checkout" "$STUB/alpha.prompt" && [ "$(cat "$STUB/alpha.diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ]'

reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H_REBASE" >"$STUB/head"
outside_said "$H" none "alpha" "- alpha: blocking

- (blocking) README:1 rebased bug"
rc=$(run 9)
check "fallback (situation n): non-ancestor prev_head (rebased) falls back to full diff ($BASE..$H_REBASE) with prior blocking data and note" '[ "$rc" = 2 ] && grep -q "^mode review, head $H_REBASE, scope scoped-fallback, from $BASE\$" "$STUB/alpha.prompt" && grep -q "rebased bug" "$STUB/alpha.prompt" && grep -q "not an ancestor" "$STUB/alpha.prompt"'

reset; echo '[]' >"$STUB/issue_comments.json"; echo "$H_MERGE" >"$STUB/head"
outside_said "$H" none "alpha" "- alpha: blocking

- (blocking) README:1 merged-base bug"
rc=$(run 10)
check "fallback (situation n): merge base moved (merged main) falls back to full diff ($MAIN2..$H_MERGE) with prior blocking data and note" '[ "$rc" = 2 ] && grep -q "^mode review, head $H_MERGE, scope scoped-fallback, from $MAIN2\$" "$STUB/alpha.prompt" && grep -q "merged-base bug" "$STUB/alpha.prompt" && grep -q "merge base with main moved" "$STUB/alpha.prompt" && [ "$(cat "$STUB/alpha.diff")" = "$(git -C "$root/seed" diff "$MAIN2" "$H_MERGE")" ]'

# Fixed 3-head budget and same-head duplicate cap (exit 7).
OLD2=2222222222222222222222222222222222222222
OLD3=3333333333333333333333333333333333333333
listing "beta"
reset; claude_said "$OLD" blocking; claude_said "$OLD2" blocking; claude_said "$OLD3" blocking; rc=$(run 7)
check "3 distinct prior reviewed heads: refused (exit 7), nothing run or posted" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -q "used its 3 of 3 reviewed heads" "$STUB/err"'
# A spent budget still waits for CI and re-reads the head first: CI failed (4) and a moved
# head (3) outrank it.
reset; claude_said "$OLD" blocking; claude_said "$OLD2" blocking; claude_said "$OLD3" blocking
echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(run 7)
check "3 distinct prior reviewed heads and failing CI: CI failed (exit 4), no reviewer run, nothing posted" '[ "$rc" = 4 ] && ! posted && no_tool_ran && grep -q "CI did not pass on $H" "$STUB/out"'
reset; claude_said "$OLD" blocking; claude_said "$OLD2" blocking; claude_said "$OLD3" blocking; rc=$(run 7)
check "3 distinct prior reviewed heads and passing CI: refused (exit 7) with the budget message, no reviewer run" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -qxF "mentat: #7 has used its 3 of 3 reviewed heads" "$STUB/err"'
reset; rc=$(run 7); rm -f "$STUB/comment" "$STUB/tool_calls"; rc=$(run 7)
check "same head, same spec and same list after a completed outside review: refused (exit 7)" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -q "already has a completed outside review" "$STUB/err"'
# Up to 2 spec fingerprints with a completed outside review on one head; a third is refused
# (exit 7). A rerun that fills a reviewer missing for a spec already reviewed there takes no
# new slot, and runs and names only the missing reviewer.
listing "beta"
reset; printf 'Spec one.\n' >"$root/spec.md"; rc=$(run --request "$root/spec.md" 7)
fp1=$("$mentat" fingerprint "$root/spec.md")
printf 'Spec two.\n' >"$root/spec.md"; fp2=$("$mentat" fingerprint "$root/spec.md")
rm -f "$STUB/comment"; rc=$(run --request "$root/spec.md" 7)
check "a changed spec on one head: a new comment with the new fingerprint" '[ "$rc" = 0 ] && heading beta "$fp2" && [ "$fp1" != "$fp2" ]'
listing "alpha,beta"
rm -f "$STUB/comment" "$STUB/tool_calls"; rc=$(run --all --request "$root/spec.md" 7)
check "a changed list for a spec already reviewed on the head takes no new slot: only the missing reviewer runs and is named" '[ "$rc" = 2 ] && heading alpha "$fp2" && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && ! grep -q "^- beta:" "$STUB/comment"'
out=$(cd "$root/work" && "$mentat" status 7 --request "$root/spec.md" 2>&1)
check "status combines the outside comments on the head with the latest one's spec, reviewers in the order they first appear" 'grep -qF "outside: posted on ${H:0:7} (beta: clean, alpha: blocking; spec fingerprint $fp2, spec matches; reviewers beta, alpha)" <<<"$out"'
printf 'Spec three.\n' >"$root/spec.md"
rm -f "$STUB/comment" "$STUB/tool_calls"; rc=$(run --all --request "$root/spec.md" 7)
check "a third spec with a completed outside review on the same head is refused (exit 7)" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -qF "already has completed outside reviews of $H for 2 spec fingerprints" "$STUB/err"'
# A mixed result on the head, one reviewer finished and one not (out of quota, say): a rerun
# on the same head and spec runs and names only the missing reviewer, and the next identical
# run is refused (exit 7) with nothing run or posted.
listing "alpha,beta"
reset; outside_said "$H" none "alpha, beta" "- alpha: blocking
- beta: did not finish (Beta is out of quota)"; rc=$(run --all 7)
check "a mixed --all result on the head: the rerun runs and names only the missing reviewer" '[ "$rc" = 0 ] && posted && heading beta && row "beta: clean" && ! grep -q "^- alpha:" "$STUB/comment" && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && said "Outside reviewer chosen by --all, skipping alpha (finished on this head and spec): beta"'
rm -f "$STUB/comment" "$STUB/tool_calls" "$STUB/calls"; rc=$(run --all 7)
check "after the missing reviewer finished, the next identical run is refused (exit 7), running no reviewer and posting nothing" '[ "$rc" = 7 ] && ! posted && no_tool_ran && ! grep -q "^pr comment" "$STUB/calls" && grep -qF "already has a completed outside review of $H for spec fingerprint none and reviewers alpha,beta" "$STUB/err"'

# Situation c: no list, no settings file, off, unknown: nothing runs or posts (exit 6).
listing ""
reset; rc=$(run 7)
check "c: an empty list: none runs, nothing posted (exit 6), saying none listed in the settings file" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -qF "none listed (MENTAT_REVIEWERS in ~/.config/mentat/config.json lists none)" "$STUB/err"'
rc=$(cd "$root/work" && "$mentat" reviewers 2>&1)
check "c: mentat reviewers says on, none listed" '[ "$rc" = "reviewers: on, none listed" ]'
rm -f "$HOME/.config/mentat/config.json"
reset; rc=$(run 7)
check "c: no settings file: none runs, nothing posted (exit 6), saying none listed" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -qF "none listed (MENTAT_REVIEWERS in ~/.config/mentat/config.json lists none)" "$STUB/err"'
echo '{"MENTAT_REVIEW_MODEL": "opus"}' >"$HOME/.config/mentat/config.json"
reset; rc=$(run 7)
check "c: a settings file with no MENTAT_REVIEWERS: none runs, nothing posted (exit 6)" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -qF "none listed" "$STUB/err"'
# Situation h: a repository commits off, or a list that keeps only its names.
listing "alpha,beta"; settings '{"env":{"MENTAT_REVIEWERS":"off"}}'
reset; rc=$(run --all 7)
check "h: a committed off: nothing runs or posts (exit 6), saying it is off" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -qF "outside reviewers are off in this repository (MENTAT_REVIEWERS in .claude/settings.json on main is off)" "$STUB/err"'
listing "alpha,beta"; settings '{"enabledPlugins":{"mentat-reviewers@mentat":false},"env":{"MENTAT_REVIEWERS":"beta"}}'
reset; rc=$(run --all 7)
check "h: a committed list keeps only its names, whatever the module switch says: beta reviews, alpha never runs" '[ "$rc" = 0 ] && heading "beta" && row "beta: clean" && ! grep -q "^- alpha:" "$STUB/comment" && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ]'
listing "alpha"; settings '{"env":{"MENTAT_REVIEWERS":"beta"}}'
reset; rc=$(run 7)
check "h: a committed list keeping none of the file's names: nothing runs or posts (exit 6)" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -qF "none listed (MENTAT_REVIEWERS in .claude/settings.json on main keeps none of the names ~/.config/mentat/config.json lists)" "$STUB/err"'
listing "alpha"; settings '{"env":{"MENTAT_REVIEWERS":"Alpha"}}'
reset; rc=$(run 7)
check "a malformed committed list: unknown, naming why; nothing runs or posts (exit 6)" '[ "$rc" = 6 ] && ! posted && no_tool_ran && grep -q "MENTAT_REVIEWERS in .claude/settings.json on main holds a name" "$STUB/err"'
listing "alpha"
reset; rc=$(MENTAT_REVIEWERS=beta run 7)
check "the process environment's MENTAT_REVIEWERS is not read" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ]'
reset; rc=$(with_timeout 0 run 7)
check "a time limit of 0 in the settings file refuses (exit 1); nothing runs" '[ "$rc" = 1 ] && no_tool_ran && grep -qxF "mentat: MENTAT_REVIEW_TIMEOUT_SECONDS in ~/.config/mentat/config.json must be a whole number of 1 or more; no reviewer ran" "$STUB/err"'
reset; rc=$(MENTAT_REVIEW_TIMEOUT_SECONDS=0 run 7)
check "the process environment's MENTAT_REVIEW_TIMEOUT_SECONDS is not read" '[ "$(ran alpha)" = 1 ]'
reset; rc=$(run x)
check "a bad pull request number is a usage error (exit 64)" '[ "$rc" = 64 ] && grep -qF "usage: mentat review --outside [--all] [--request <file>] [--require-ci] <pull request number>" "$STUB/err"'

# Only agents that did not build the newest changes review them: a listed reviewer a build
# record names for the head's round never starts and its row says builder (built <commit>);
# with none eligible, or a commit no record covers, nothing runs or posts (exit 8), after
# the CI wait and the moved-head check and before the budget. built <head> <names>
# <commit>... adds this account's build record; the default one naming the maintainer is
# left out (no_record).
built() {
  local h=$1 n=$2 b c
  shift 2
  b="## Build record of $h

- Built by: $n
- Range: main..$h (from the base of the pull request)
- Commits ($#):"
  for c in "$@"; do b="$b
  - $c"; done
  jq --arg b "$b" '. + [{user: {login: "agent-bot"}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
}
listing "alpha,beta"
reset; touch "$STUB/no_record"; built "$H" claude "$H"; rc=$(run --all 7)
check "situation a: Claude built the round: the outside reviewers run and post" '[ "$rc" = 2 ] && posted && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ]'
reset; touch "$STUB/no_record"; built "$H" alpha "$H"; rc=$(run --all 7)
check "situation b: a listed reviewer that built the round never starts; its row and summary line say builder, and the rest run" '[ "$rc" = 0 ] && posted && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && heading "alpha, beta" && row "alpha: builder (built ${H:0:7})" && row "beta: clean" && said "alpha: builder (built ${H:0:7})" && said "The outside review found no blocking findings on $H: https://example.test/comment"'
out=$(cd "$root/work" && "$mentat" status 7 2>&1)
check "situation b: status shows the builder state, and the review by beta counts" 'grep -qF "head reviewed: yes, outside: posted on ${H:0:7} (alpha: builder, beta: clean;" <<<"$out"'
reset; touch "$STUB/no_record"; built "$H" other-agent "$H"; rc=$(run --all 7)
check "situation c: an unlisted agent built the round: both run" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && posted'
reset; touch "$STUB/no_record"; built "$H" "alpha, beta" "$H"; rc=$(run --all 7)
check "situation e: every listed reviewer built the round: none runs, nothing posted (exit 8), each named" '[ "$rc" = 8 ] && ! posted && no_tool_ran && grep -qxF "mentat: not run: alpha built ${H:0:7}, in the whole pull request" "$STUB/err" && grep -qxF "mentat: not run: beta built ${H:0:7}, in the whole pull request" "$STUB/err" && grep -qxF "mentat: no listed reviewer may review $H; nothing was posted" "$STUB/err" && grep -q check-runs "$STUB/calls"'
reset; touch "$STUB/no_record"; rc=$(run --all 7)
check "situation h: a commit no build record covers: none runs, nothing posted (exit 8), the commit named once" '[ "$rc" = 8 ] && ! posted && no_tool_ran && [ "$(grep -c "not run: no build record covers ${H:0:7}, in the whole pull request" "$STUB/err")" = 1 ]'
OLDH=$(git -C "$root/seed" rev-parse main)
reset; touch "$STUB/no_record"; jq -n --arg o "$OLDH" --arg h "$H" '[{sha: $o, parents: [{sha: "0000000000000000000000000000000000000000"}]}, {sha: $h, parents: [{sha: $o}]}]' >"$STUB/commits.json"
echo '[]' >"$STUB/issue_comments.json"; built "$OLDH" alpha "$OLDH"; claude_said "$OLDH" blocking; built "$H" claude "$H"; rc=$(run --all 7)
check "situation d: alpha built the first head, Claude reviewed it and Claude's builder fixed it: alpha reviews the fix head" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && posted && row "alpha: blocking"'
reset; touch "$STUB/no_record"; built "$H" alpha "$H"
jq --arg b "## Outside review of $H: spec fingerprint none, reviewers alpha, beta

- alpha: clean
- beta: did not finish (timed out)" '. + [{user: {login: "agent-bot"}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
rc=$(run --all 7)
check "situation j: a same-head comment whose only finished reviewer is now ineligible is no coverage: the rerun runs within the cap" '[ "$rc" = 0 ] && posted && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ]'
# A fill after an --all run with one finished reviewer, one that did not finish and one that
# built the round: only the missing eligible reviewer runs, and the fill names it alone, the
# builder's row already given on this head and spec not repeated.
listing "alpha,beta,delta"
reset; touch "$STUB/no_record"; built "$H" alpha "$H"
outside_said "$H" none "alpha, beta, delta" "- alpha: builder (built ${H:0:7})
- beta: clean
- delta: did not finish (Delta is out of quota)"
rc=$(run --all 7)
check "a fill after a builder's row names only the missing eligible reviewer" '[ "$rc" = 0 ] && posted && heading delta && row "delta: clean" && ! grep -q "^- alpha:" "$STUB/comment" && ! grep -q "^- beta:" "$STUB/comment" && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 0 ] && [ "$(ran delta)" = 1 ] && said "Outside reviewer chosen by --all, skipping beta (finished on this head and spec): delta"'
# A fill after a one-reviewer run that finished one review, with no builder row before it: the
# builder still gets no row; the fill names the missing eligible reviewer alone.
reset; touch "$STUB/no_record"; built "$H" alpha "$H"
outside_said "$H" none "beta" "- beta: clean"
rc=$(run --all 7)
check "a fill after a one-reviewer run gives a builder no row, naming only the missing eligible reviewer" '[ "$rc" = 0 ] && posted && heading delta && row "delta: clean" && ! grep -q "^- alpha:" "$STUB/comment" && ! grep -q "^- beta:" "$STUB/comment" && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 0 ] && [ "$(ran delta)" = 1 ] && said "Outside reviewer chosen by --all, skipping beta (finished on this head and spec): delta"'
listing "alpha,beta"
reset; touch "$STUB/no_record"; built "$H" "alpha, beta" "$H"; echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(run --all 7)
check "failed CI (exit 4) outranks no eligible reviewer" '[ "$rc" = 4 ] && ! posted && no_tool_ran'
reset; touch "$STUB/no_record"; built "$H" "alpha, beta" "$H"; for s in 1111111111111111111111111111111111111111 3333333333333333333333333333333333333333 4444444444444444444444444444444444444444; do claude_said "$s" blocking; done; rc=$(run --all 7)
check "no eligible reviewer (exit 8) outranks a spent budget (exit 7)" '[ "$rc" = 8 ] && ! posted && no_tool_ran'

# One outside reviewer per pull request: the first listed one that did not build the round and
# is available, whatever the pull request's number; when it stops at its usage quota, the next
# such one in list order, in the same run and comment. A change to a guardrail path gets the
# first such one alone, never the next; --all gets every eligible one. Each run prints the rule
# that chose, and the comment names it.
first_line() { head -n 1 "$STUB/comment"; }
# quota_blocked [<pull request>]: the quota-blocked heads, as mentat review and mentat ready read
# them (review_quota_json), from the comments posted so far; {} for none.
quota_blocked() { bash -c '. "$1/lib/shared.sh" && . "$1/lib/build-record.sh" && pr_comments_json owner/repo "$2" | review_quota_json agent-bot' _ "$copy" "${1:-7}"; }
MB7=$(git -C "$root/origin.git" merge-base "$H" main)
listing "alpha,beta"
reset; rc=$(run 7)
check "one reviewer: #7 with 2 listed gets the first, alpha, alone, the rule printed and posted" '[ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && heading alpha && said "Outside reviewer chosen by list order: alpha" && grep -qxF -- "- Reviewers chosen by: list order" "$STUB/comment"'
check "the comment records the merge base the change was judged from, which a fallback review checks" 'grep -qxF -- "- Merge base: $MB7" "$STUB/comment"'
reset; echo "$H2" >"$STUB/head"; rc=$(run 8)
check "one reviewer: the next pull request, #8, gets the first, alpha, alone too" '[ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && [ "$(first_line)" = "## Outside review of $H2: spec fingerprint none, reviewers alpha" ] && said "Outside reviewer chosen by list order: alpha"'
reset; rc=$(run 7); rm -f "$STUB/comment" "$STUB/tool_calls"; rc=$(run 7)
check "one reviewer: a rerun on the same head chooses the same reviewer, so its finished review refuses the rerun (exit 7)" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -q "already has a completed outside review of $H for spec fingerprint none and reviewers alpha" "$STUB/err"'
mv "$root/tools/bin/alpha-tool" "$root/alpha-tool.off"
reset; rc=$(run 7)
mv "$root/alpha-tool.off" "$root/tools/bin/alpha-tool"
check "the first not available: the next one in list order reviews alone, the rule saying why" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && heading beta && said "Outside reviewer chosen by list order, passing over alpha (not available): beta"'
reset; touch "$STUB/no_record"; built "$H" alpha "$H"; rc=$(run 7)
check "the first implemented the head: the next one in list order reviews alone, the rule saying why" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && heading beta && said "Outside reviewer chosen by list order, passing over alpha (built this round): beta"'
mv "$root/tools/bin/alpha-tool" "$root/alpha-tool.off"; mv "$root/tools/bin/beta-tool" "$root/beta-tool.off"
reset; rc=$(run 7)
mv "$root/alpha-tool.off" "$root/tools/bin/alpha-tool"; mv "$root/beta-tool.off" "$root/tools/bin/beta-tool"
check "none available: the first runs and does not finish, so no review counts" '[ "$rc" = 0 ] && heading alpha && row "alpha: did not finish (alpha-tool is not installed)" && said "The outside review posted on $H, but no reviewer finished: https://example.test/comment"'
# The next listed reviewer takes the place of one at its usage quota, in the same run and comment.
reset; touch "$STUB/alpha.out_of_usage"; rc=$(run 7)
check "quota: the first stops at its usage quota, so the same run gets a finished review from the next, one comment naming both" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && [ "$(grep -c "^pr comment" "$STUB/calls")" = 1 ] && heading "alpha, beta" && row "alpha: quota (alpha-tool is out of usage)" && row "beta: clean" && said "alpha stopped at its usage quota; the next listed reviewer reviews: beta" && grep -qxF -- "- Reviewers chosen by: list order, then beta after alpha'"'"'s usage quota" "$STUB/comment"'
out=$(cd "$root/work" && "$mentat" status 7 2>&1)
check "quota: the head is not quota-blocked, and status counts the next one's finished review" '[ "$(quota_blocked)" = "{}" ] && grep -qF "head reviewed: yes, outside: posted on ${H:0:7} (alpha: quota, beta: clean;" <<<"$out"'
rm -f "$STUB/comment" "$STUB/tool_calls"; rc=$(run 7)
check "quota: a rerun on the head is refused (exit 7) by the next one's finished review, running no reviewer" '[ "$rc" = 7 ] && ! posted && no_tool_ran && grep -q "already has a completed outside review of $H for spec fingerprint none and reviewers beta" "$STUB/err"'
reset; touch "$STUB/alpha.out_of_usage" "$STUB/beta.out_of_usage"; rc=$(run 7)
want=$(jq -cn --arg h "$H" --arg b "$MB7" '{($h): {names: "alpha, beta", base: $b}}')
check "quota: every listed reviewer stops at its usage quota, each run once, and the head is quota-blocked for the fallback review" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && heading "alpha, beta" && row "alpha: quota (alpha-tool is out of usage)" && row "beta: quota (beta-tool is out of usage)" && said "The outside review posted on $H, but no reviewer finished: https://example.test/comment" && [ "$(quota_blocked)" = "$want" ]'
listing "alpha,beta,delta"
reset; touch "$STUB/no_record" "$STUB/alpha.out_of_usage"; built "$H" beta "$H"; rc=$(run 7)
check "quota: the next one is the next that did not build the round, the builder never starting or getting a row" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && [ "$(ran delta)" = 1 ] && heading "alpha, delta" && row "alpha: quota (alpha-tool is out of usage)" && row "delta: clean" && ! grep -q "^- beta:" "$STUB/comment" && said "alpha stopped at its usage quota; the next listed reviewer reviews: delta"'
listing "alpha,beta"
reset; touch "$STUB/alpha.fails"; rc=$(run 7)
check "a first that did not finish for another reason is not replaced: the next never runs" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && heading alpha && row "alpha: did not finish (alpha-tool exited with status 3)"'
# A pull request whose change touches a guardrail path gets the first eligible, available
# reviewer alone: at its usage quota, no other listed reviewer runs, and the head is
# quota-blocked for the fallback review. Each case below has alpha out of usage, so only the
# guardrail rule keeps beta from running.
(cd "$root/seed" && git checkout -q -b guard main && mkdir -p hooks && echo deny >hooks/no-merge && git add hooks && git commit -qm guard &&
  git push -q "$root/origin.git" HEAD:refs/pull/11/head && git checkout -q main)
HG=$(git -C "$root/seed" rev-parse guard)
reset; echo "$HG" >"$STUB/head"; touch "$STUB/alpha.out_of_usage"; rc=$(run 11)
want=$(jq -cn --arg h "$HG" --arg b "$(git -C "$root/origin.git" merge-base "$HG" main)" '{($h): {names: "alpha", base: $b}}')
check "guardrail path: a change to hooks/no-merge gets the first reviewer alone; at its usage quota no other listed reviewer runs, and the head is quota-blocked for the fallback review" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && [ "$(first_line)" = "## Outside review of $HG: spec fingerprint none, reviewers alpha" ] && row "alpha: quota (alpha-tool is out of usage)" && said "Outside reviewer chosen by the guardrail path hooks/no-merge: alpha" && grep -qxF -- "- Reviewers chosen by: the guardrail path hooks/no-merge" "$STUB/comment" && [ "$(quota_blocked 11)" = "$want" ]'
reset; echo "$HG" >"$STUB/head"; rc=$(run 11)
check "guardrail path: the first reviewer finishing is the outside review" '[ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && row "alpha: blocking"'
# Only access, token and sandbox paths keep the next reviewer out: tests/run alone is not one, so
# #12's next reviewer takes the first's place. The reviewer sandbox adapters and a library
# mentat-git sources are.
guard_change() { # <branch> <pull request number> <file>
  (cd "$root/seed" && git checkout -q -b "$1" main && mkdir -p "$(dirname "$3")" && echo changed >"$3" && git add "$3" && git commit -qm "$1" &&
    git push -q "$root/origin.git" HEAD:refs/pull/"$2"/head && git checkout -q main)
}
# guard_case <head> <pull request number>: the run with alpha out of usage.
guard_case() { reset; echo "$1" >"$STUB/head"; touch "$STUB/alpha.out_of_usage"; rc=$(run "$2"); }
guard_change guard-tests 12 tests/run
HT=$(git -C "$root/seed" rev-parse guard-tests)
guard_case "$HT" 12
check "not a guardrail path: a change to tests/run alone gets the next reviewer when the first is at its usage quota" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && said "Outside reviewer chosen by list order: alpha"'
guard_change guard-adapter 13 plugins/mentat-reviewers/adapters/codex.sh
HA=$(git -C "$root/seed" rev-parse guard-adapter)
guard_case "$HA" 13
check "guardrail path: a change to plugins/mentat-reviewers/adapters/codex.sh alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path plugins/mentat-reviewers/adapters/codex.sh: alpha"'
guard_change guard-sourced 14 lib/wait-merge.sh
HS=$(git -C "$root/seed" rev-parse guard-sourced)
guard_case "$HS" 14
check "guardrail path: a change to lib/wait-merge.sh, which mentat-git sources, alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path lib/wait-merge.sh: alpha"'
# The command adapter, which the adapter library loads for every listed reviewer with no
# adapter of its own, so mentat-git runs it, and the public-text hook, which controls GitHub
# writes.
guard_change guard-command 15 plugins/mentat-reviewers/lib/command.sh
HC=$(git -C "$root/seed" rev-parse guard-command)
guard_case "$HC" 15
check "guardrail path: a change to plugins/mentat-reviewers/lib/command.sh alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path plugins/mentat-reviewers/lib/command.sh: alpha"'
guard_change guard-public-text 16 plugins/mentat-public-text/hooks/public-text
HP=$(git -C "$root/seed" rev-parse guard-public-text)
guard_case "$HP" 16
check "guardrail path: a change to the public-text hook alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path plugins/mentat-public-text/hooks/public-text: alpha"'
guard_change guard-ready 17 lib/ready.sh
HR=$(git -C "$root/seed" rev-parse guard-ready)
guard_case "$HR" 17
check "guardrail path: a change to lib/ready.sh, which mentat-git sources, alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path lib/ready.sh: alpha"'
# A file in the library folders mentat-git sources, lib/mentat-git/ and lib/shared/.
guard_change guard-mg-folder 18 lib/mentat-git/core.sh
HF=$(git -C "$root/seed" rev-parse guard-mg-folder)
guard_case "$HF" 18
check "guardrail path: a change to lib/mentat-git/core.sh alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path lib/mentat-git/core.sh: alpha"'
guard_change guard-shared-folder 19 lib/shared/ci.sh
HD=$(git -C "$root/seed" rev-parse guard-shared-folder)
guard_case "$HD" 19
check "guardrail path: a change to lib/shared/ci.sh alone never gets the next reviewer" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path lib/shared/ci.sh: alpha"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/no_record"; built "$HG" alpha "$HG"; rc=$(run 11)
check "guardrail path: a first reviewer that implemented the head never starts, and the first that did not reviews alone" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && [ "$(first_line)" = "## Outside review of $HG: spec fingerprint none, reviewers beta" ] && row "beta: clean" && said "Outside reviewer chosen by the guardrail path hooks/no-merge, passing over alpha (built this round): beta"'
# MENTAT_SECURITY_REVIEWERS, when the settings file sets it, chooses for a guardrail path change
# alone: its first eligible, available reviewer, then the next of it at a quota, as list order
# does for the rest; a change no guardrail path touches ignores it. security <names,
# comma-separated>: the list, added to the home's settings file.
security() {
  local f="$HOME/.config/mentat/config.json"
  jq --arg l "$1" '. + {MENTAT_SECURITY_REVIEWERS: ($l | split(",") | map(select(length > 0)))}' "$f" >"$f.new" && mv "$f.new" "$f"
}
listing "alpha,beta"; security "beta,delta"
reset; echo "$HG" >"$STUB/head"; rc=$(run 11)
check "security list: a guardrail path change gets the security list's first reviewer, not the first of MENTAT_REVIEWERS" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && [ "$(ran delta)" = 0 ] && [ "$(first_line)" = "## Outside review of $HG: spec fingerprint none, reviewers beta" ] && said "Outside reviewer chosen by the guardrail path hooks/no-merge, from MENTAT_SECURITY_REVIEWERS: beta"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/beta.out_of_usage"; rc=$(run 11)
check "security list: its first at its usage quota, the next of the security list reviews in its place, in the same comment" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && [ "$(ran delta)" = 1 ] && [ "$(first_line)" = "## Outside review of $HG: spec fingerprint none, reviewers beta, delta" ] && row "beta: quota (beta-tool is out of usage)" && row "delta: clean" && said "beta stopped at its usage quota; the next listed reviewer reviews: delta" && [ "$(quota_blocked 11)" = "{}" ]'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/beta.out_of_usage" "$STUB/delta.out_of_usage"; rc=$(run 11)
want=$(jq -cn --arg h "$HG" --arg b "$(git -C "$root/origin.git" merge-base "$HG" main)" '{($h): {names: "beta, delta", base: $b}}')
check "security list: every one of it at its usage quota, no reviewer of MENTAT_REVIEWERS alone runs, and the head is quota-blocked for the fallback review" '[ "$rc" = 0 ] && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && [ "$(ran delta)" = 1 ] && [ "$(quota_blocked 11)" = "$want" ]'
reset; rc=$(run 7)
check "security list: a change no guardrail path touches ignores it, the first of MENTAT_REVIEWERS reviewing" '[ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && [ "$(ran delta)" = 0 ] && said "Outside reviewer chosen by list order: alpha"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/expect_alpha" "$STUB/expect_beta"; rc=$(run --all 11)
check "security list: --all on a guardrail path change still runs every eligible reviewer of MENTAT_REVIEWERS" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && [ "$(ran delta)" = 0 ] && said "Outside reviewers chosen by --all: alpha, beta"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/no_record"; built "$HG" beta "$HG"; rc=$(run 11)
check "security list: its reviewer that built the round never starts, and the next of it reviews" '[ "$rc" = 0 ] && [ "$(ran beta)" = 0 ] && [ "$(ran delta)" = 1 ] && [ "$(ran alpha)" = 0 ] && said "Outside reviewer chosen by the guardrail path hooks/no-merge, from MENTAT_SECURITY_REVIEWERS, passing over beta (built this round): delta"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/no_record"; built "$HG" "beta, delta" "$HG"; rc=$(run 11)
check "security list: every one of it built the round: none runs, not even the first of MENTAT_REVIEWERS, nothing posted (exit 8), each named" '[ "$rc" = 8 ] && ! posted && no_tool_ran && grep -qxF "mentat: not run: beta built ${HG:0:7}, in the whole pull request" "$STUB/err" && grep -qxF "mentat: not run: delta built ${HG:0:7}, in the whole pull request" "$STUB/err" && grep -qxF "mentat: no listed reviewer may review $HG; nothing was posted" "$STUB/err"'
listing "alpha"; security "beta"
reset; echo "$HG" >"$STUB/head"; touch "$STUB/no_record"; built "$HG" alpha "$HG"; rc=$(run 11)
check "security list: with every reviewer of MENTAT_REVIEWERS the builder, a guardrail path change still gets the security list's reviewer (no exit 8)" '[ "$rc" = 0 ] && posted && [ "$(ran alpha)" = 0 ] && [ "$(ran beta)" = 1 ] && said "Outside reviewer chosen by the guardrail path hooks/no-merge, from MENTAT_SECURITY_REVIEWERS: beta"'
listing "alpha,beta"; security "beta,delta"; settings '{"env":{"MENTAT_REVIEWERS":"alpha beta"}}'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/beta.out_of_usage"; rc=$(run 11)
check "security list: a repository's committed list narrows it as it does MENTAT_REVIEWERS, so delta, which it leaves out, never runs" '[ "$(ran beta)" = 1 ] && [ "$(ran delta)" = 0 ] && [ "$(ran alpha)" = 0 ] && row "beta: quota (beta-tool is out of usage)"'
listing "alpha,beta"; security ""
reset; echo "$HG" >"$STUB/head"; rc=$(run 11)
check "security list: an empty one is as none, the first of MENTAT_REVIEWERS reviewing" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by the guardrail path hooks/no-merge: alpha"'
jq '. + {MENTAT_SECURITY_REVIEWERS: "beta"}' "$HOME/.config/mentat/config.json" >"$root/sec.json" && mv "$root/sec.json" "$HOME/.config/mentat/config.json"
reset; echo "$HG" >"$STUB/head"; rc=$(run 11)
check "security list: one that is not an array of names refuses (exit 1); nothing runs" '[ "$rc" = 1 ] && no_tool_ran && grep -qF "MENTAT_SECURITY_REVIEWERS in ~/.config/mentat/config.json is not an array of names" "$STUB/err"'
listing "alpha,beta"
reset; touch "$STUB/expect_alpha" "$STUB/expect_beta"; rc=$(run --all 7)
check "--all: every eligible reviewer on a change the guardrail paths miss, the rule printed and posted" '[ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && heading "alpha, beta" && said "Outside reviewers chosen by --all: alpha, beta" && grep -qxF -- "- Reviewers chosen by: --all" "$STUB/comment"'
reset; echo "$HG" >"$STUB/head"; touch "$STUB/expect_alpha" "$STUB/expect_beta" "$STUB/alpha.out_of_usage"; rc=$(run --all 11)
check "--all on a guardrail path: every eligible reviewer, in parallel, unchanged" '[ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 1 ] && [ -f "$STUB/beta.together" ] && [ "$(first_line)" = "## Outside review of $HG: spec fingerprint none, reviewers alpha, beta" ] && row "alpha: quota (alpha-tool is out of usage)" && said "Outside reviewers chosen by --all: alpha, beta"'
reset; rc=$(cd "$root/work" && "$mentat" review --all 7 >"$STUB/out" 2>"$STUB/err"; echo $?)
check "--all without --outside, or given twice, is a usage error (exit 64); nothing runs" '[ "$rc" = 64 ] && no_tool_ran && [ "$(run --all --all 7)" = 64 ] && no_tool_ran'
# An older core, whose review_args never sets all_given, handing over to this module: the module
# runs as without --all, choosing one reviewer, rather than stopping on the unset name.
older="$root/older"
mkdir -p "$older" && cp -R "$copy/bin" "$copy/lib" "$older/" &&
  sed 's/outside_given=no all_given=no /outside_given=no /' "$copy/lib/shared/review.sh" >"$older/lib/shared/review.sh" || exit 1
# The older copy, loaded as its core loads it, really leaves all_given unset.
older_all=$(bash -c '. "$1/lib/shared.sh" || exit 1; unset all_given; review_args "" 7; printf %s "${all_given-unset}"' _ "$older")
check "the older-core copy's review_args, loaded through lib/shared.sh, leaves all_given unset" '[ "$older_all" = unset ]'
reset; rc=$(cd "$root/work" && MENTAT_ROOT="$older" "$copy/plugins/mentat-reviewers/bin/mentat-review-outside" 7 >"$STUB/out" 2>"$STUB/err"; echo $?)
check "an older core that never sets all_given: the module reviews with one reviewer, the first, alpha" '! grep -q "all_given=no" "$older/lib/shared/review.sh" && [ "$rc" = 2 ] && [ "$(ran alpha)" = 1 ] && [ "$(ran beta)" = 0 ] && said "Outside reviewer chosen by list order: alpha"'

# Second opinion: every listed, available reviewer, in parallel; 0 with a verdict, 1 with
# none, 6 with none listed and nothing sent.
printf 'An idea.\n' >"$root/idea.md"
# The second opinion's checkout is of main, which has no hooks folder, so this clone's hooks
# path is an absolute folder whose post-checkout hook leaves a marker; the test's own
# checkout and pull run it, so the marker is cleared before the second opinion.
mkdir -p "$root/abs-hooks" && printf '#!/bin/sh\ntouch "$STUB/hook_ran"\n' >"$root/abs-hooks/post-checkout" && chmod +x "$root/abs-hooks/post-checkout"
opinion() {
  (cd "$root/work" && git config core.hooksPath "$root/abs-hooks" && git checkout -q main && git pull -q origin main && rm -f "$STUB/hook_ran" &&
    "$mentat" second-opinion "$root/idea.md" >"$STUB/out" 2>"$STUB/err"); echo $?
}
listing "alpha,beta,nope"
reset; touch "$STUB/expect_alpha" "$STUB/expect_beta"; rc=$(opinion)
check "second opinion: each listed reviewer gives a verdict, in parallel, in opinion mode (exit 0)" '[ "$rc" = 0 ] && grep -qF -- "- Alpha (" "$STUB/out" && grep -q "^- Beta (.*): SECOND OPINION VERDICT: DO IT$" "$STUB/out" && [ -f "$STUB/alpha.together" ] && [ "$(grep -c " opinion " "$STUB/tool_calls")" = 2 ] && grep -q "An idea." "$STUB/alpha.prompt"'
check "second opinion: a name with no command gives none, naming its key; nothing posted; no head hook ran" 'grep -q "^- nope (.*): no second opinion (MENTAT_REVIEWER_NOPE_COMMAND is not set in ~/.config/mentat/config.json)$" "$STUB/out" && ! grep -q "^pr comment" "$STUB/calls" 2>/dev/null && [ ! -f "$STUB/hook_ran" ]'
listing "slow"
reset; rc=$(with_timeout 1 opinion)
check "second opinion: none delivered (exit 1)" '[ "$rc" = 1 ] && grep -q "^- Slow (.*): no second opinion (Slow did not finish within 1 seconds)$" "$STUB/out"'
listing ""
reset; rc=$(opinion)
check "second opinion: none listed, nothing sent (exit 6)" '[ "$rc" = 6 ] && no_tool_ran && grep -q "none listed" "$STUB/err"'

[ "$failures" -eq 0 ]
