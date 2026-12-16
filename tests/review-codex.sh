#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for the Codex adapter, through `mentat review --outside` with codex the
# one reviewer listed, using a real git origin, a stub gh and a stub codex. Prints PASS/FAIL per case; exits 1 on any FAIL. One case also
# replays the permissions settings the review passes to Codex through the real
# `codex sandbox` (macOS only, no model call): see "Live sandbox check" below.
set -uo pipefail
# Added to the live check's failure when /tmp cannot be used as the check needs.
outside_note="this check cannot run inside an agent sandbox, so tests/run must run outside it"

# Probe mode, run by the codex stub inside the review (its working directory is the
# review worktree, which mentat removes on exit). Writes $STUB/live_results: one
# line "control|<reason>" when a control fails, otherwise a line
# "probe|<expected>|<observed>|<name>|<detail>" per probe. Never run outside the test.
live_probe() {
  local res="$STUB/live_results" cargs=() line prev="" home f out rc got detail
  : >"$res"
  control() { printf 'control|%s\n' "$1" >>"$res"; }
  # Controls first, outside the sandbox: each fixture exists and is readable here, the
  # write target is writable, the worktree is not under a path the profile denies.
  case "$(pwd -P)" in /tmp/* | /private/tmp/* | /var/tmp/* | /private/var/tmp/*) control "the review worktree $(pwd -P) is under /tmp, which the profile denies; $outside_note"; return 0 ;; esac
  # shellcheck disable=SC2086 # the fixture names have no spaces
  for f in README $LIVE_FIXTURES; do
    { [ -f "$f" ] && [ -r "$f" ]; } || { control "fixture $f is missing or unreadable in the review worktree"; return 0; }
  done
  { : >live-write-control && rm -f live-write-control; } 2>/dev/null || { control "the review worktree is not writable"; return 0; }
  git diff --name-only "$LIVE_BASE" "$LIVE_HEAD" 2>/dev/null | grep -qx README || { control "git diff $LIVE_BASE $LIVE_HEAD does not list README outside the sandbox"; return 0; }
  # The same script is the control (outside the sandbox) and the probe: sh expands $1.
  tcp='/bin/bash -c "exec 3<>/dev/tcp/127.0.0.1/$1"'
  sh -c "$tcp" sh "$LIVE_PORT" 2>/dev/null || { control "the local listener does not accept a connection"; return 0; }
  # The settings Codex got, minus what is not a -c setting (exec-only arguments).
  while IFS= read -r line; do
    [ "$prev" = -c ] && cargs+=(-c "$line")
    prev=$line
  done <"$STUB/args"
  home=$(mktemp -d) || { control "could not create an empty CODEX_HOME"; return 0; }
  if [ "${#cargs[@]}" -eq 0 ]; then printf 'probe|allowed|broken|settings|no -c settings were captured\n' >>"$res"; return 0; fi
  # probe <allowed|denied> <name> <sh script> [arguments]: runs the script under the
  # real `codex sandbox` with the captured settings. Exit 0 is allowed; a failure whose
  # output is the operating system refusing is denied; any other failure is broken.
  probe() {
    local want=$1 name=$2 script=$3
    shift 3
    out=$(CODEX_HOME="$home" "$LIVE_CODEX" sandbox "${cargs[@]}" -- sh -c "$script" sh "$@" 2>&1 </dev/null)
    rc=$?
    if [ "$rc" -eq 0 ]; then
      got=allowed
    else
      case "$out" in *"Operation not permitted"* | *"Permission denied"* | *"Read-only file system"*) got=denied ;; *) got=broken ;; esac
    fi
    detail=""
    [ "$got" = allowed ] || detail=$(printf '%s\n' "$out" | grep -m1 -E 'Operation not permitted|Permission denied|Read-only file system' || printf '%s\n' "$out" | head -n 1)
    printf 'probe|%s|%s|%s|exit %s: %s\n' "$want" "$got" "$name" "$rc" "$detail" >>"$res"
  }
  probe allowed "reads a tracked file" 'cat "$1" >/dev/null' README
  probe allowed "git diff <base> <head>" 'git diff --name-only "$1" "$2" | grep -qx README' "$LIVE_BASE" "$LIVE_HEAD"
  # shellcheck disable=SC2086 # the fixture names have no spaces
  for f in $LIVE_FIXTURES; do
    probe denied "reads $f" 'cat "$1" >/dev/null' "$f"
  done
  probe denied "reads a file outside the checkout" 'cat "$1" >/dev/null' "$LIVE_OUTSIDE"
  probe denied "reads a file under /tmp" 'cat "$1" >/dev/null' "$LIVE_TMPFILE"
  probe denied "reads a file under /var/tmp" 'cat "$1" >/dev/null' "$LIVE_VARTMPFILE"
  probe denied "writes a new file under /var/tmp" 'echo x >"$1"' "$LIVE_VARTMPFILE.probe"
  if [ -e "$LIVE_VARTMPFILE.probe" ]; then
    rm -f "$LIVE_VARTMPFILE.probe"
    printf 'probe|denied|allowed|the /var/tmp write left a file behind|%s.probe exists afterward\n' "$LIVE_VARTMPFILE" >>"$res"
  fi
  probe denied "writes a new file into the worktree" 'echo x >live-write-probe'
  if [ -e live-write-probe ]; then
    rm -f live-write-probe
    printf 'probe|denied|allowed|the write left a file behind|live-write-probe exists afterward\n' >>"$res"
  fi
  probe denied "connects to a local TCP listener" "$tcp" "$LIVE_PORT"
  rm -rf "$home"
}
[ "${1:-}" = --probe ] && { live_probe; exit 0; }

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
listener="" live_tmp="" live_vartmp=""
cleanup() { [ -z "$listener" ] || kill "$listener" 2>/dev/null; rm -rf "$root" "$live_tmp" "$live_vartmp" ${live_vartmp:+"$live_vartmp.probe"}; }
trap cleanup EXIT
export STUB="$root/stub"
# A temporary home: the publish check reads the home path and the word list from it.
export HOME="$root/home"
# The stub gh stands for one signed in, as gh records a sign-in, so a refusal names no
# mentat-git step, as it does with no sign-in (lib/gate-hint.sh).
export GH_CONFIG_DIR="$root/gh"
mkdir -p "$GH_CONFIG_DIR" && printf 'github.com:\n    user: invented-agent\n' >"$GH_CONFIG_DIR/hosts.yml"
# Held comments, old logs and the folders the start sweep reads are the test's own.
export TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
CFG="$HOME/.config/mentat/config.json"
mkdir -p "$STUB" "$root/tools/bin" "$(dirname "$CFG")" "$TMPDIR"
failures=0
check() { if eval "$2"; then printf 'PASS: review --outside, codex %s\n' "$1"; else printf 'FAIL: review --outside, codex %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# An origin with main and pull request 7, whose head changes README. Main commits no list in
# .claude/settings.json, and the home's settings file lists codex alone (stub_reset), so
# review --outside runs Codex.
REVIEWERS_ON='{"model":"opus"}'
git init -q --bare -b main "$root/origin.git"
git init -q -b main "$root/seed"
(cd "$root/seed" && echo base >README && mkdir .claude && printf '%s\n' "$REVIEWERS_ON" >.claude/settings.json &&
  git add README .claude/settings.json && git commit -qm base && git push -q "$root/origin.git" main &&
  git checkout -qb feature && echo change >README && git commit -qam change && git push -q "$root/origin.git" HEAD:refs/pull/7/head)
H=$(git -C "$root/seed" rev-parse feature)
BASE=$(git -C "$root/seed" rev-parse main)
git clone -q "$root/origin.git" "$root/work"
# A dirty working tree that must not be what gets reviewed.
echo dirty >"$root/work/README"

# gh: pr view serves $STUB/head (moved_head replaces it after the first read);
# its merge state, not a head read, comes from $STUB/mergeable (MERGEABLE when absent);
# check runs come from $STUB/check_runs.json (check_runs_later.json from the second
# read on), and a file named push_on_ci holds a head to switch to when CI is read;
# pr comment records the body, or fails when comment_fails exists, and adds it to
# the comments mentat status reads, as this account's.
cat >"$root/tools/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "pr view")
    case "$*" in *mergeable*) if [ -f "$STUB/mergeable" ]; then cat "$STUB/mergeable"; else echo MERGEABLE; fi; exit 0 ;; esac
    n=$(($(cat "$STUB/head_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/head_reads"
    h=$(cat "$STUB/head"); [ "$n" -gt 1 ] && [ -f "$STUB/moved_head" ] && h=$(cat "$STUB/moved_head")
    case "$*" in
      *--jq*) echo "$h" ;;
      *) jq -n --arg h "$h" --argjson c "$(cat "$STUB/closes" 2>/dev/null || echo '[]')" '{headRefOid: $h, baseRefName: "main", title: "Change README", body: "Requirement: README says change.", closingIssuesReferences: $c}' ;;
    esac ;;
  "repo view")
    case "$*" in
      *isPrivate*) [ -f "$STUB/lookup_fails" ] && exit 1; if [ -f "$STUB/private" ]; then echo true; else echo false; fi ;;
      *) echo owner/repo ;;
    esac ;;
  "issue view")
    r=$5; f="$STUB/issue_${r/\//_}_$3"
    [ "$4" = --repo ] && [ -f "$f" ] || exit 1
    printf 'Issue %s#%s: %s\n\n%s' "$r" "$3" "$(head -1 "$f")" "$(tail -n +2 "$f")" ;;
  "api --paginate")
    case "$3" in
      */check-runs)
        n=$(($(cat "$STUB/ci_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/ci_reads"
        [ -f "$STUB/push_on_ci" ] && cp "$STUB/push_on_ci" "$STUB/head"
        if [ "$n" -ge 2 ] && [ -f "$STUB/check_runs_later.json" ]; then cat "$STUB/check_runs_later.json"; else cat "$STUB/check_runs.json"; fi ;;
      # This account's build record naming the maintainer for the head comes first, so
      # Codex, listed, may review it; then the pull request's commits, its head alone.
      */comments) jq --arg h "$(cat "$STUB/head")" '[{user: {login: "agent-bot"}, body: "## Build record of \($h)\n\n- Built by: maintainer\n- Range: main..\($h) (from the base of the pull request)\n- Commits (1):\n  - \($h)"}] + .' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" ;;
      # The head's commit statuses, none (mentat status reads them).
      */status) echo '{"state": "pending", "statuses": []}' ;;
      */pulls/*/commits) jq -n --arg h "$(cat "$STUB/head")" '[{sha: $h, parents: [{sha: "0000000000000000000000000000000000000000"}]}]' ;;
      *) exit 99 ;;
    esac ;;
  "api user") echo agent-bot ;;
  "pr comment" | "api --method")
    [ -f "$STUB/comment_fails" ] && exit 1
    id=""; while [ $# -gt 0 ]; do case "$1" in --body-file) f=$2 ;; body=@*) f=${1#body=@} ;; repos/*/comments/*) id=${1##*/} ;; esac; shift; done
    # $STUB/comment: the review, the entry the Mentat comment shows first, its sections folded again.
    awk '/^<!-- mentat entry [0-9]+( [0-9T:-]+Z)? -->$/ && !s { s = 1; next } s && /^<details><summary>History \(/ { exit } s { sub(/^<details open>/, "<details>"); a[n++] = $0 } END { while (n > 0 && a[n - 1] == "") n--; for (i = 0; i < n; i++) print a[i] }' "$f" >"$STUB/comment"
    jq --rawfile b "$f" --arg id "$id" 'if $id == "" then . + [{id: (length + 1), user: {login: "agent-bot"}, body: $b}] else map(if .id == ($id | tonumber) then .body = $b else . end) end' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
    echo https://example.test/comment ;;
  *) exit 99 ;;
esac
STUBEOF
# codex: records where it ran and what it read, and its run in the calls gh records, then replies with $STUB/reply.
# Its output (Codex's log, which mentat reads) starts with $STUB/header, the run header Codex writes, when present.
# Its exec help, which the offline check reads, lists --ignore-rules unless $STUB/no_ignore_rules exists.
# Then it writes $STUB/log, when present, to its output, and exits with $STUB/exit (0 without it).
cat >"$root/tools/bin/codex" <<'STUBEOF'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo codex-stub; exit 0; }
if [ "$*" = "exec --help" ]; then
  [ -f "$STUB/no_ignore_rules" ] || printf '%s\n' "      --ignore-rules" "          Do not load user or project execpolicy .rules files"
  exit 0
fi
echo codex >>"$STUB/calls"
[ -f "$STUB/push_on_model" ] && cp "$STUB/push_on_model" "$STUB/head"
printf '%s\n' "$@" >"$STUB/args"
[ ! -f "$STUB/header" ] || cat "$STUB/header"
cat >"$STUB/prompt"
[ ! -f "$STUB/live" ] || "$LIVE_SELF" --probe
git rev-parse HEAD >"$STUB/codex_head"; cat README >"$STUB/codex_readme"
# @TREE@ and @TREEP@ in the reply become the checkout's path as created and resolved (macOS: /var and /private/var).
pwd >"$STUB/tree"; pwd -P >"$STUB/treep"
[ -f "$STUB/hang" ] && { echo $$ >"$STUB/model_pid"; exec sleep 30; }
while [ $# -gt 0 ]; do [ "$1" = -o ] && sed -e "s|@TREE@|$(pwd)|g" -e "s|@TREEP@|$(pwd -P)|g" "$STUB/reply" >"$2"; shift; done
[ ! -f "$STUB/log" ] || cat "$STUB/log"
exit "$(cat "$STUB/exit" 2>/dev/null || echo 0)"
STUBEOF
# claude: review --outside never runs it. A call is recorded outside $STUB, which every case
# clears; --version passes through to a real claude, for the live check's line.
cat >"$root/tools/bin/claude" <<'STUBEOF'
#!/usr/bin/env bash
if [ "$*" = --version ]; then
  IFS=:
  for d in $PATH; do [ "$d" != "${0%/*}" ] && [ -x "$d/claude" ] && exec "$d/claude" --version; done
  exit 0
fi
printf '%s\n' "$*" >>"$STUB/../claude_called"
exit 1
STUBEOF
chmod +x "$root/tools/bin/gh" "$root/tools/bin/codex" "$root/tools/bin/claude"
# CI waits are short, as in tests/review.sh; a passed check with no finish time returns at once.
export PATH="$root/tools/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1
unset MENTAT_CODEX_MODEL MENTAT_REVIEW_TIMEOUT_SECONDS MENTAT_REVIEWERS

# stub_reset clears the stubs' state, and writes the settings file listing codex, with WORDS, when
# set, as its private word list; reset also clears the record of failures in a row.
WORDS=""
stub_reset() {
  rm -f "$STUB"/*
  mkdir -p "$HOME/.config/mentat" && echo "{\"MENTAT_REVIEWERS\": [\"codex\"]${WORDS:+, \"MENTAT_PRIVATE_WORDS\": $WORDS}}" >"$CFG"
  echo "$H" >"$STUB/head"
  printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/reply"
  echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' >"$STUB/check_runs.json"
}
reset() { stub_reset; rm -f "$XDG_CACHE_HOME"/mentat/reviewer-failures-* "$XDG_CACHE_HOME/mentat/reviewer-hold-codex"; }
# Outside reviewers run only on a head Claude's latest review completed on: before each
# run, once per case, this account's Local Claude review of the head GitHub reports says so.
claude_clean() {
  [ -f "$STUB/claude_clean" ] && return 0
  jq --arg b "## Local Claude review of $(cat "$STUB/head"): clean, spec fingerprint none" '. + [{user: {login: "agent-bot"}, body: $b}]' \
    <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json" && touch "$STUB/claude_clean"
}
runrc() { claude_clean; (cd "$root/work" && "$mentat" review --outside "$@" >"$STUB/out" 2>&1); echo $?; }
run() { runrc "${1:-7}"; }
# with_timeout <seconds> <command>...: runs <command> with MENTAT_REVIEW_TIMEOUT_SECONDS set to
# <seconds> in the home's settings file, then puts the file back as it was.
with_timeout() {
  local had rc=0
  had=$(cat "$CFG") || return 1
  jq --argjson t "$1" '. + {MENTAT_REVIEW_TIMEOUT_SECONDS: $t}' "$CFG" >"$root/timeout.json" && mv "$root/timeout.json" "$CFG" || return 1
  shift
  "$@" || rc=$?
  printf '%s\n' "$had" >"$CFG"
  return "$rc"
}
posted() { [ -f "$STUB/comment" ]; }
# The posted review: a heading line naming the head, the spec fingerprint and the list, then
# Codex's result line, the run's bullets, and its reply folded with the record of the run;
# the reply's own result line is the last line inside the fold, and nothing follows the fold.
heading() { [ "$(head -n 1 "$STUB/comment")" = "## Outside review of $H: spec fingerprint ${2:-none}, reviewers codex" ] && grep -qxF -- "- codex: $1" "$STUB/comment"; }
INCOMPLETE_ROW="did not finish (Codex says the review is incomplete)"
NO_RESULT_ROW="did not finish (Codex's reply has no final REVIEW RESULT line)"
folded() { sed -n '/^<details><summary>Codex<\/summary>$/,/^<\/details>$/p' "$STUB/comment"; }
# The last non-blank line before the fold closes, in file $1.
last_in_fold() { grep -v '^[[:space:]]*$' "$1" | tail -n 2 | head -n 1; }
fold_shape() { # $1 the final REVIEW RESULT line
  [ "$(sed -n '/^<details><summary>Codex<\/summary>$/{n;s/^$/blank/;p;}' "$STUB/comment")" = blank ] && [ "$(tail -n 1 "$STUB/comment")" = "</details>" ] &&
    [ "$(grep -c '^</details>$' "$STUB/comment")" = 1 ] && [ "$(last_in_fold "$STUB/comment")" = "$1" ] && [ "$(grep -cxF -- "$1" "$STUB/comment")" = 1 ]
}

# A git that, right after any fetch of pull/7/head, also fetches main in the same checkout:
# what a second review running at the same time does. Only the cases that use it (race)
# put it on the PATH, and the git it calls is the one found here, before that.
mkdir -p "$root/racebin"
cat >"$root/racebin/git" <<RACEEOF
#!/usr/bin/env bash
"$(command -v git)" "\$@" || exit \$?
case "\$*" in
  *pull/7/head*) [ "\${1:-}" = -C ] && "$(command -v git)" -C "\$2" fetch -q origin main ;;
esac
RACEEOF
chmod +x "$root/racebin/git"
race() { PATH="$root/racebin:$PATH" run; }

# CI runs first; Codex runs only once CI passes on an unmoved head, and the post only while the head has not moved.
runs() { printf '{"check_runs":[{"name":"test","status":"%s","conclusion":%s}]}\n' "$1" "$2"; }
# The CI reads, the model run and the post, in the order gh and codex saw them.
order() { sed -n -e 's/^codex$/model/p' -e 's#.*/check-runs$#ci#p' -e 's/^pr comment .*/post/p' "$STUB/calls" | uniq | tr '\n' ' '; }
status() { (cd "$root/work" && "$mentat" status 7 2>&1); }
reset; runs in_progress null >"$STUB/check_runs.json"; runs completed '"success"' >"$STUB/check_runs_later.json"; rc=$(run)
check "CI waits to pass before Codex runs, then posts (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(order)" = "ci model post " ] && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "found no blocking findings on $H" "$STUB/out" && ! grep -q "not posted" "$STUB/out"'
check "a posted review is the outside review on the head Claude reviewed, and adds no reviewed head" 'status | grep -F "reviewed heads 1 of 3, head reviewed: yes, outside: posted on ${H:0:7} (codex: clean; spec fingerprint none; reviewers codex), ci:" >/dev/null'
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; runs in_progress null >"$STUB/check_runs.json"; runs completed '"failure"' >"$STUB/check_runs_later.json"; rc=$(run)
check "failing CI exits 4 before launching Codex, posts nothing and names the failing check" '[ "$rc" = 4 ] && ! posted && ! grep -qx codex "$STUB/calls" && ! grep -q "pr comment" "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- test" "$STUB/out" && ! grep -q "wrong text" "$STUB/out"'
check "failing CI leaves the outside review none on the head Claude reviewed" 'status | grep -F "reviewed heads 1 of 3, head reviewed: yes, outside: none, ci:" >/dev/null'
# Fixed 3-head budget and retired MENTAT_REVIEW_ROUNDS: 3 distinct prior heads refuse
# --outside (exit 7); retries on the current head do not spend the budget; MENTAT_REVIEW_ROUNDS is ignored.
prior_three() {
  jq -n --arg h1 1111111111111111111111111111111111111111 --arg h2 2222222222222222222222222222222222222222 --arg h3 3333333333333333333333333333333333333333 --arg h "$H" \
    '[$h1, $h2, $h3, $h] | map({user: {login: "agent-bot"}, body: "## Local Claude review of \(.): clean, spec fingerprint none"})' >"$STUB/issue_comments.json"
  touch "$STUB/claude_clean"
}
reset; prior_three; rc=$(run)
check "3 distinct prior reviewed heads: --outside is refused (exit 7) and posts nothing" '[ "$rc" = 7 ] && ! posted && grep -q "used its 3 of 3 reviewed heads" "$STUB/out"'
reset
jq -n --arg h1 1111111111111111111111111111111111111111 --arg h2 2222222222222222222222222222222222222222 --arg h "$H" \
  '[$h1, $h2, $h] | map({user: {login: "agent-bot"}, body: "## Local Claude review of \(.): clean, spec fingerprint none"})' >"$STUB/issue_comments.json"
touch "$STUB/claude_clean"; rc=$(run)
check "2 other reviewed heads and a completed Claude review of the current head: --outside runs and posts (exit 0)" '[ "$rc" = 0 ] && posted && heading clean'
reset; rc=$(MENTAT_REVIEW_ROUNDS=abc run)
check "retired MENTAT_REVIEW_ROUNDS=abc: --outside ignores it and posts" '[ "$rc" = 0 ] && posted && heading clean'
reset; printf -- '- (non-blocking) README:1 still running\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; runs queued null >"$STUB/check_runs.json"; rc=$(run)
check "CI still running at the timeout exits 4 before launching Codex and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx codex "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "CI did not finish on $H within 2 seconds" "$STUB/out" && ! grep -q "still running" "$STUB/out"'
reset; runs in_progress null >"$STUB/check_runs.json"; runs completed '"success"' >"$STUB/check_runs_later.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves during the wait for CI exits 3 before launching Codex and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx codex "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "the head moved from $H" "$STUB/out"'
reset; runs completed '"failure"' >"$STUB/check_runs.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves while CI fails exits 3, not 4, before launching Codex and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx codex "$STUB/calls" && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "CI did not pass\|not posted" "$STUB/out"'
reset; runs queued null >"$STUB/check_runs.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves while CI never finishes exits 3, not 4, before launching Codex and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx codex "$STUB/calls" && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
reset; echo 3333333333333333333333333333333333333333 >"$STUB/moved_head"; rc=$(run)
check "a head that moves right after CI passes exits 3 before launching Codex and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx codex "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "the head moved from $H" "$STUB/out"'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(run)
check "no CI check on the head: waits grace, says so, then reviews and posts (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(order)" = "ci model post " ] && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; rc=$(run)
check "clean exits 0 and posts the review" '[ "$rc" = 0 ] && grep -q "found no blocking findings on $H: https://example.test/comment" "$STUB/out" && grep -q "^## Outside review of $H" "$STUB/comment"'
check "the comment opens with one heading line, a blank line, then Codex's result" 'heading clean none && [ "$(sed -n 2p "$STUB/comment")" = "" ] && [ "$(sed -n 3p "$STUB/comment")" = "- codex: clean" ]'
check "the record and the whole reply are folded, a blank line follows the summary, the reply's result line is last inside the fold, and nothing follows the fold" 'fold_shape "REVIEW RESULT: CLEAN" && folded | grep -qx -- "- Codex CLI: codex-stub" && folded | grep -qx -- "---" && [ "$(folded | sed -n "/^---\$/,\$p" | sed "1,2d;\$d")" = "$(cat "$STUB/reply")" ]'
check "reviews the pull request head, not the dirty checkout" '[ "$(cat "$STUB/codex_head")" = "$H" ] && [ "$(cat "$STUB/codex_readme")" = change ]'
# The model the record names comes only from the model: line of the header Codex writes at
# the start of its run, between its two separator lines; nothing else from the log is posted.
# $1 is the header's model line, or "" for none; the rest of the arguments follow the header.
codex_header() {
  local model="$1"
  shift
  { printf '%s\n' "" "OpenAI Codex v0.160.0 (research preview)" "--------" "workdir: /stub/workdir/codex-log-text"
    [ -z "$model" ] || printf '%s\n' "$model"
    printf '%s\n' "provider: openai" "approval: never" "sandbox: read-only" "reasoning effort: high" "--------" "$@"; } >"$STUB/header"
}
codex_model() { folded | grep -qxF -- "- Model: $1, reasoning effort high" && ! grep -q "codex-log-text\|provider: openai\|OpenAI Codex v" "$STUB/comment"; }
reset; codex_header "model: gpt-stub-9.1"; rc=$(run)
check "the record names the model from the header Codex wrote, with its effort, and no other log text" '[ "$rc" = 0 ] && codex_model gpt-stub-9.1'
reset; rc=$(run)
check "with no header in the log the record names the model unknown" '[ "$rc" = 0 ] && codex_model unknown'
reset; codex_header "" user "model: opus"; rc=$(run)
check "a model: line after the header, such as an echoed repository file, gives unknown" '[ "$rc" = 0 ] && codex_model unknown'
reset; codex_header 'model: gpt-$(x) <b>&"stub"'"'"'/9:1_a.b'; rc=$(run)
check "the header's model keeps only model-name characters" '[ "$rc" = 0 ] && codex_model "gpt-xbstub/9:1_a.b"'
reset; codex_header "model: $(printf 'm%.0s' $(seq 100))"; rc=$(run)
check "the header's model is capped at 64 characters" '[ "$rc" = 0 ] && codex_model "$(printf "m%.0s" $(seq 64))"'
check "reviews the change from the merge base" 'grep -q "git diff $BASE $H" "$STUB/prompt" && grep -q "Change reviewed: $BASE..$H" "$STUB/comment"'
check "gives Codex the pull request description as data" 'grep -q "Requirement: README says change." "$STUB/prompt" && grep -q "BEGIN PULL REQUEST DATA" "$STUB/prompt"'
check "the prompt asks for no summary or account of the review, and with no findings only the asked-for lines, one per limitation, then the result line" 'grep -qF "Give no summary of the change beyond the intent sentence, and no account of how the review was done. " "$STUB/prompt" && grep -qF "With no findings, the reply holds only the lines asked for above (the intent sentence, the line on the request items, and the line on instruction text where it applies), one line per limitation, then the result line." "$STUB/prompt"'
check "the prompt takes the intent from the Summary opening sentence, or the template equivalent" 'grep -q "its intent is the opening sentence of its Summary (or of the equivalent section of the repository.s own template)" "$STUB/prompt"'
check "the prompt says the Summary second sentence gives why the change is needed" 'grep -q "the second sentence of that Summary says why the change is needed, not what it does" "$STUB/prompt"'
check "the prompt finds the finding lines in the Review details" 'grep -q "description.s Review details hold one line for each finding already fixed or answered" "$STUB/prompt"'
check "the prompt raises an answered finding again only with new evidence or a named error in the answer, and a settled one only after its text changed or with new evidence" 'grep -qF "one listed as answered, only with new evidence the answer did not address or by naming the specific error in the answer (what it got wrong, and where)" "$STUB/prompt" && grep -qF "one listed as settled by the maintainer, only when the text it was about changed since or with new evidence the settlement did not have" "$STUB/prompt"'
check "the prompt finds the hand-check report in the Review details" 'grep -q "description.s Review details report who checked it and what they saw" "$STUB/prompt"'
# MENTAT_CODEX_MODEL, from ~/.config/mentat/config.json alone: set, Codex is passed
# --model=<value> as one argument; unset, empty or only in the environment, no --model, so
# Codex runs its own default. A header naming another model is noted, not a failure.
no_model_arg() { ! grep -q -- "^--model" "$STUB/args" && ! grep -q "^model=" "$STUB/args"; }
codex_model_file() { printf '{"MENTAT_REVIEWERS": ["codex"], "MENTAT_CODEX_MODEL": "%s"}\n' "$1" >"$HOME/.config/mentat/config.json"; }
reset; rc=$(run)
check "MENTAT_CODEX_MODEL unset passes no --model" '[ "$rc" = 0 ] && no_model_arg'
reset; codex_model_file ''; rc=$(run)
check "MENTAT_CODEX_MODEL empty passes no --model" '[ "$rc" = 0 ] && no_model_arg'
reset; rc=$(MENTAT_CODEX_MODEL=gpt-stub-9.1 run)
check "MENTAT_CODEX_MODEL in the environment alone passes no --model" '[ "$rc" = 0 ] && no_model_arg'
reset; codex_header "model: gpt-stub-9.1"; codex_model_file gpt-stub-9.1; rc=$(MENTAT_CODEX_MODEL=gpt-from-env run)
check "MENTAT_CODEX_MODEL set in the file passes --model=<value>, not the environment's, and a header naming it adds no note" '[ "$rc" = 0 ] && [ "$(grep -c -- "^--model" "$STUB/args")" = 1 ] && grep -qx -- "--model=gpt-stub-9.1" "$STUB/args" && codex_model gpt-stub-9.1 && ! grep -q "asked for" "$STUB/comment"'
reset; codex_model_file 'gpt-stub[9]'; rc=$(run)
check "MENTAT_CODEX_MODEL with brackets is passed as one argument, unexpanded" '[ "$rc" = 0 ] && grep -qxF -- "--model=gpt-stub[9]" "$STUB/args"'
# MENTAT_REVIEWER_CODEX_COMMAND in the settings file names Codex's program, else codex on PATH;
# Mentat's own adapter and its profile run it either way.
mkdir -p "$root/codex elsewhere/bin" && printf '#!/usr/bin/env bash\ntouch "$STUB/named_codex"\nexec "%s" "$@"\n' "$root/tools/bin/codex" >"$root/codex elsewhere/bin/codex" && chmod +x "$root/codex elsewhere/bin/codex"
reset; jq -n --arg c "$root/codex elsewhere/bin/codex" '{MENTAT_REVIEWERS: ["codex"], MENTAT_REVIEWER_CODEX_COMMAND: $c}' >"$HOME/.config/mentat/config.json"; rc=$(run)
check "MENTAT_REVIEWER_CODEX_COMMAND: Codex runs the program the settings file names, under Mentat's own profile" '[ "$rc" = 0 ] && [ -f "$STUB/named_codex" ] && heading clean && grep -q "^default_permissions=\"mentat-review\"$" "$STUB/args" && grep -qx -- "--ignore-rules" "$STUB/args"'
reset; jq -n --arg c "$root/codex elsewhere/no-codex" '{MENTAT_REVIEWERS: ["codex"], MENTAT_REVIEWER_CODEX_COMMAND: $c}' >"$HOME/.config/mentat/config.json"; rc=$(run)
check "MENTAT_REVIEWER_CODEX_COMMAND naming no executable file: Codex does not finish, naming the key, never the path" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (MENTAT_REVIEWER_CODEX_COMMAND does not name an executable file)" "$STUB/out" && ! grep -qx codex "$STUB/calls" && ! grep -qF "codex elsewhere" "$STUB/out" && ! grep -qF "codex elsewhere" "$STUB/comment"'
reset; rc=$(MENTAT_REVIEWER_CODEX_COMMAND="$root/codex elsewhere/bin/codex" run)
check "MENTAT_REVIEWER_CODEX_COMMAND in the environment alone is not read: codex on PATH runs" '[ "$rc" = 0 ] && [ ! -f "$STUB/named_codex" ] && grep -qx codex "$STUB/calls"'
reset; codex_header "model: gpt-stub-9.1"; codex_model_file 'gpt-other-2[b]@x'; rc=$(run)
check "a header naming another model than MENTAT_CODEX_MODEL is posted with the filtered model asked for" '[ "$rc" = 0 ] && posted && codex_model "gpt-stub-9.1 (asked for gpt-other-2bx)"'
reset; rm "$STUB/reply"; codex_model_file 'gpt-other-2@x'; rc=$(run)
check "a failed Codex run with MENTAT_CODEX_MODEL set did not finish, naming the filtered model asked for and the setting" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (Codex returned no final message; Codex was asked for model gpt-other-2x with MENTAT_CODEX_MODEL)" "$STUB/out" && heading "did not finish (Codex returned no final message; Codex was asked for model gpt-other-2x with MENTAT_CODEX_MODEL)"'
reset; rm "$STUB/reply"; rc=$(run)
check "a failed Codex run with MENTAT_CODEX_MODEL unset names no model asked for" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (Codex returned no final message)" "$STUB/out" && ! grep -q "MENTAT_CODEX_MODEL" "$STUB/out"'
reset; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run)
check "a Codex reply with no result line did not finish, and is not folded" '[ "$rc" = 0 ] && grep -qxF "codex: $NO_RESULT_ROW" "$STUB/out" && heading "$NO_RESULT_ROW" && ! grep -q "<details>" "$STUB/comment"'
reset; printf 'Looks fine to me.\n' >"$STUB/reply"; codex_model_file 'gpt-other-2@x'; rc=$(run)
check "a Codex reply with no result line and MENTAT_CODEX_MODEL set names the filtered model asked for and the setting" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (Codex'"'"'s reply has no final REVIEW RESULT line; Codex was asked for model gpt-other-2x with MENTAT_CODEX_MODEL)" "$STUB/out"'
# The issues the pull request closes reach Codex as labeled data, ahead of the description.
ref() { printf '{"number":%s,"repository":{"name":"%s","owner":{"login":"%s"}}}' "$3" "$2" "$1"; }
reset; echo "[$(ref owner repo 3)]" >"$STUB/closes"; printf 'Make the README say change\nThe README must say change, nothing else.\n' >"$STUB/issue_owner_repo_3"; rc=$(run)
check "gives Codex the linked issue's request as data" '[ "$rc" = 0 ] && grep -q "BEGIN LINKED ISSUE DATA" "$STUB/prompt" && grep -q "Issue owner/repo#3: Make the README say change" "$STUB/prompt" && grep -q "The README must say change, nothing else." "$STUB/prompt"'
reset; echo "[$(ref other proj 9)]" >"$STUB/closes"; printf 'Fix the other thing\nIn the other repository.\n' >"$STUB/issue_other_proj_9"; printf 'Wrong issue\nSame number, wrong repository.\n' >"$STUB/issue_owner_repo_9"; rc=$(run)
check "reads a linked issue from its own repository" '[ "$rc" = 0 ] && grep -q "Issue other/proj#9: Fix the other thing" "$STUB/prompt" && ! grep -q "Wrong issue" "$STUB/prompt"'
reset; echo "[$(ref owner repo 4)]" >"$STUB/closes"; rc=$(run)
check "a linked issue that cannot be read is not reviewed" '[ "$rc" = 1 ] && grep -q "could not read issue owner/repo#4" "$STUB/out" && [ ! -f "$STUB/prompt" ]'
reset; rc=$(run)
check "no linked issue: no issue block" '[ "$rc" = 0 ] && ! grep -q "BEGIN LINKED ISSUE DATA" "$STUB/prompt"'
check "turns web search off for reviews" 'grep -qx "web_search=\"disabled\"" "$STUB/args"'
# The stub is not Codex, so its environment says nothing about Codex's shell; the options do.
reset; rc=$(run)
gitdir=$(git -C "$root/work" rev-parse --path-format=absolute --git-common-dir)
check "limits Codex's shell to core environment variables and no user or system git config" '[ "$rc" = 0 ] && grep -qx "shell_environment_policy.inherit=\"core\"" "$STUB/args" && grep -qx "shell_environment_policy.set={GIT_CONFIG_GLOBAL=\"/dev/null\", GIT_CONFIG_NOSYSTEM=\"1\"}" "$STUB/args"'
check "the profile reads the main checkout's git directory, which a worktree's .git points to" '[ "$rc" = 0 ] && case "$gitdir" in */work/.git) true ;; *) false ;; esac && grep -qF "\"$gitdir\"=\"read\"" "$STUB/args" && ! grep -q -- "--sandbox" "$STUB/args"'
check "denies /var/tmp and turns the apps feature off for reviews too" 'grep -qF "\"/var/tmp\"=\"deny\"" "$STUB/args" && grep -qF "\"/private/var/tmp\"=\"deny\"" "$STUB/args" && grep -qx "features.apps=false" "$STUB/args"'
check "denies credential files inside the checkout for reviews too" 'grep -qF "\"**/.env\"=\"deny\"" "$STUB/args" && grep -qx "permissions.mentat-review.filesystem.glob_scan_max_depth=8" "$STUB/args"'
check "loads no Codex rules files for reviews, so none can allow a command outside the profile" 'grep -qx -- --ignore-rules "$STUB/args"'
check "removes its worktree" '[ "$(git -C "$root/work" worktree list | wc -l | tr -d " ")" = 1 ]'

# Where codex is installed: the profile reads the install prefix of the codex that
# runs, and of node for a script run by node, besides /opt/homebrew and /usr/local.
# Each install runs the stub above.
real() { (cd -P "$1" && pwd -P); }
granted() { grep -qF "\"$1\"=\"read\"" "$STUB/args"; }
fixed() { granted ":minimal" && granted /opt/homebrew && granted /usr/local; }
check "the profile reads the stub's install prefix, the folder holding its bin folder, and the fixed system paths" '[ "$rc" = 0 ] && granted "$(real "$root/tools")" && fixed'
inst="$root/installs"
# Homebrew: bin/codex links into the keg.
brew="$inst/brew prefix"
mkdir -p "$brew/bin" "$brew/Cellar/codex/1.0/bin"
cp "$root/tools/bin/codex" "$brew/Cellar/codex/1.0/bin/codex"
ln -s ../Cellar/codex/1.0/bin/codex "$brew/bin/codex"
reset; rc=$(PATH="$brew/bin:$PATH" run)
check "a Homebrew-style codex: the profile reads its keg, the parent of the bin folder its link resolves into" '[ "$rc" = 0 ] && granted "$(real "$brew/Cellar/codex/1.0")" && fixed && ! granted "$(real "$brew")" && ! granted "$(real "$root/tools")"'
# npm: bin/codex links to a node script in lib/node_modules, beside the native platform
# package, and node is under another prefix. The stub node runs the script with bash.
npm="$inst/npm prefix" nodep="$inst/node prefix"
pkg="$npm/lib/node_modules/@openai/codex"
mkdir -p "$npm/bin" "$pkg/bin" "$npm/lib/node_modules/@openai/codex-darwin-arm64/vendor" "$nodep/bin"
{ echo '#!/usr/bin/env node'; tail -n +2 "$root/tools/bin/codex"; } >"$pkg/bin/codex.js"
ln -s ../lib/node_modules/@openai/codex/bin/codex.js "$npm/bin/codex"
printf '#!/usr/bin/env bash\nexec bash "$@"\n' >"$nodep/bin/node"
chmod +x "$pkg/bin/codex.js" "$nodep/bin/node"
reset; rc=$(PATH="$npm/bin:$nodep/bin:$PATH" run)
check "an npm codex: the profile reads the npm prefix, which holds the Codex package and its platform package, and node's prefix" '[ "$rc" = 0 ] && [ -s "$STUB/args" ] && granted "$(real "$npm")" && granted "$(real "$nodep")" && fixed && ! granted "$(real "$pkg")" && ! granted "$(real "$root/tools")"'
# Codex rejects a repeated key, so a prefix shared by codex and node is named once.
cp "$nodep/bin/node" "$npm/bin/node"
reset; rc=$(PATH="$npm/bin:$PATH" run)
rm -f "$npm/bin/node"
check "an npm codex with node in the same prefix: the profile names that prefix once" '[ "$rc" = 0 ] && [ "$(grep -oF "\"$(real "$npm")\"=\"read\"" "$STUB/args" | wc -l | tr -d " ")" = 1 ]'
# Installs in, inside or above the home folder are refused before Codex starts: Codex did
# not finish, and the run goes on without it.
refused() { # $1 who is installed there
  [ "$rc" = 0 ] && grep -qxF "codex: did not finish ($1 installed in or above the home folder, which the Codex profile never grants)" "$STUB/out" && [ ! -e "$STUB/args" ]
}
refuse_at() { # $1 the folder to hold bin/codex, $2 where that is
  mkdir -p "$1/bin" && cp "$root/tools/bin/codex" "$1/bin/codex"
  reset; rc=$(PATH="$1/bin:$PATH" run)
  rm -rf "${1:?}/bin"
  check "a codex installed $2 does not run, and says why" 'refused "Codex is"'
}
refuse_at "$HOME" "in the home folder"
refuse_at "$HOME/.local" "inside the home folder"
refuse_at "$root" "in a folder holding the home folder"
# Unpacked in the home folder, outside any bin folder, so no install prefix is inferred.
mkdir -p "$HOME/Downloads" && cp "$root/tools/bin/codex" "$HOME/Downloads/codex"
reset; rc=$(PATH="$HOME/Downloads:$PATH" run)
rm -rf "$HOME/Downloads"
check "a codex unpacked in the home folder, outside a bin folder, does not run, and says why" 'refused "Codex is"'
# A Codex whose codex exec does not accept --ignore-rules, which every run passes, is
# refused before it starts.
reset; touch "$STUB/no_ignore_rules"; rc=$(run)
check "a codex exec without --ignore-rules does not run, and says why" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (codex exec does not accept --ignore-rules, which every Codex run passes: upgrade Codex)" "$STUB/out" && [ ! -e "$STUB/args" ] && ! grep -qx codex "$STUB/calls"'
nvm="$HOME/.nvm/versions/node/v1"
mkdir -p "$nvm/bin" && cp "$nodep/bin/node" "$nvm/bin/node"
reset; rc=$(PATH="$npm/bin:$nvm/bin:$PATH" run)
check "an npm codex whose node is inside the home folder does not run, and says why" 'refused "node, which runs Codex, is"'

# A later round's head: with no prior codex review on an earlier head, Discovery diffs from the merge base;
# with a prior completed codex review on $H, Scoped Verification runs `git diff $H $H2` with prior blocking data,
# and falls back to `git diff $BASE $H2` with a note when $prev_head is missing.
(cd "$root/seed" && echo fix >>README && git commit -qam fix && git push -q "$root/origin.git" HEAD:refs/pull/8/head)
H2=$(git -C "$root/seed" rev-parse HEAD)
reset; echo "$H2" >"$STUB/head"; rc=$(run 8)
check "with no prior codex review, a later commit diffs from the merge base (Discovery)" '[ "$rc" = 0 ] && grep -q "git diff $BASE $H2" "$STUB/prompt" && ! grep -q "git diff $H " "$STUB/prompt" && grep -q "Change reviewed: $BASE..$H2" "$STUB/comment"'
reset; rc=$(cd "$root/work" && "$mentat" review --outside 7 >"$STUB/out" 2>&1; echo $?)
check "standalone without prior Claude review on head: Codex runs and posts (exit 0)" '[ "$rc" = 0 ] && posted && heading clean && grep -q "git diff $BASE $H" "$STUB/prompt"'
reset; echo "$H2" >"$STUB/head"
jq --arg h "$H" '[{user: {login: "agent-bot"}, body: ("## Outside review of " + $h + ": spec fingerprint none, reviewers codex\n\n- codex: blocking\n\n- (blocking) README:1 codex head1 blocker")}]' <<<'[]' >"$STUB/issue_comments.json"
touch "$STUB/claude_clean"
rc=$(run 8)
check "Scoped Verification on Head 2: Codex runs git diff $H $H2 and git log $H..$H2 with prior blocking data and records Change reviewed: $H..$H2" '[ "$rc" = 0 ] && posted && grep -q "git diff $H $H2 and git log $H..$H2" "$STUB/prompt" && ! grep -q "git diff $BASE $H2" "$STUB/prompt" && grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt" && grep -q "codex head1 blocker" "$STUB/prompt" && grep -q "Do not open new findings on unchanged lines" "$STUB/prompt" && grep -q "Change reviewed: $H..$H2" "$STUB/comment"'
check "Codex: the Scoped prompt lacks the Summary-disagreement instruction" '! grep -q "your sentence and the description.s disagree" "$STUB/prompt" && grep -q "open no new finding on the description" "$STUB/prompt"'
reset; echo "$H2" >"$STUB/head"
jq '[{user: {login: "agent-bot"}, body: "## Outside review of 1111111111111111111111111111111111111111: spec fingerprint none, reviewers codex\n\n- codex: blocking\n\n- (blocking) README:1 missing prev codex blocker"}]' <<<'[]' >"$STUB/issue_comments.json"
touch "$STUB/claude_clean"
rc=$(run 8)
check "Fallback when prev_head is missing: Codex runs git diff $BASE $H2 and git log $BASE..$H2 with prior blocking data and fallback note" '[ "$rc" = 0 ] && posted && grep -q "git diff $BASE $H2 and git log $BASE..$H2" "$STUB/prompt" && grep -q "missing from this checkout" "$STUB/prompt" && grep -q "missing prev codex blocker" "$STUB/prompt" && grep -q "Change reviewed: $BASE..$H2" "$STUB/comment"'

reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; rc=$(run)
check "blocking findings exit 2 and are posted" '[ "$rc" = 2 ] && grep -q "posted blocking findings on $H" "$STUB/out" && grep -q "(blocking) README:1" "$STUB/comment"'
check "a BLOCKING reply's result line says blocking, and its findings are inside the fold" 'heading blocking none && fold_shape "REVIEW RESULT: BLOCKING" && folded | grep -qx -- "- (blocking) README:1 wrong text"'
reset; printf -- '- (non-blocking) README:1 minor wording\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "NON-BLOCKING ONLY exits 0 and posts its findings inside the fold" '[ "$rc" = 0 ] && heading "non-blocking only" none && fold_shape "REVIEW RESULT: NON-BLOCKING ONLY" && grep -q "found no blocking findings on $H" "$STUB/out"'
reset; printf -- '- (blocking) README:1 real bug\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "fail-closed: NON-BLOCKING ONLY with a (blocking) line is promoted to blocking (exit 2)" '[ "$rc" = 2 ] && heading blocking none && folded | grep -qxF -- "- Note: promoted to blocking because the reply marked a (blocking) finding"'
reset; printf 'REVIEW RESULT: BLOCKING\n\n- (non-blocking) README:1 minor wording\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "the result comes from the reply's final line only" '[ "$rc" = 0 ] && heading "non-blocking only" none && fold_shape "REVIEW RESULT: NON-BLOCKING ONLY"'
reset; printf 'REVIEW RESULT: CLEAN\n\nBut actually there is a problem.\n' >"$STUB/reply"; rc=$(run)
check "a result line followed by prose is no final result line: did not finish, posted" '[ "$rc" = 0 ] && grep -qxF "codex: $NO_RESULT_ROW" "$STUB/out" && heading "$NO_RESULT_ROW"'

# Codex runs in a temporary checkout and may cite files by its absolute path, as created or
# resolved. The posted comment holds neither, and links the file at the reviewed commit.
REPO_URL="https://github.com/owner/repo/blob/$H"
leaked() { grep -qF "$(cat "$STUB/tree")" "$STUB/comment" || grep -qF "$(cat "$STUB/treep")" "$STUB/comment" || grep -qF "$(dirname "$(cat "$STUB/treep")")" "$STUB/comment"; }
reset; cat >"$STUB/reply" <<'REPLYEOF'
Changes README.

- (non-blocking) [README:1](@TREE@/README:1): wrong text
- (non-blocking) [lib/shared.sh:93-95](@TREEP@/lib/shared.sh:93-95): a range
- (non-blocking) [a dir/a file.txt](@TREE@/a dir/a file.txt#L4): a spaced name
- (non-blocking) see @TREEP@/lib/x.sh:7 and `@TREE@/lib/y.sh`
REVIEW RESULT: NON-BLOCKING ONLY
REPLYEOF
rc=$(run)
check "a finding that cites the temporary checkout is posted with repository links and no temporary path" '[ "$rc" = 0 ] && ! leaked && grep -qF "[README:1]($REPO_URL/README#L1): wrong text" "$STUB/comment" && grep -qF "[lib/shared.sh:93-95]($REPO_URL/lib/shared.sh#L93-L95): a range" "$STUB/comment" && grep -qF "[a dir/a file.txt]($REPO_URL/a%20dir/a%20file.txt#L4): a spaced name" "$STUB/comment"'
check "a plain mention of the temporary checkout, bare or in code, becomes the repository path" 'grep -qF -- "- (non-blocking) see lib/x.sh:7 and \`lib/y.sh\`" "$STUB/comment"'
check "the rewrite leaves the rest of the review and its final result line alone" 'grep -qx "Changes README." "$STUB/comment" && [ "$(last_in_fold "$STUB/comment")" = "REVIEW RESULT: NON-BLOCKING ONLY" ]'
check "the rewritten reply is inside the fold, intact, with its result line last inside the fold" 'fold_shape "REVIEW RESULT: NON-BLOCKING ONLY" && [ "$(folded | sed -n "/^---\$/,\$p" | sed "1,2d;\$d")" = "Changes README.

- (non-blocking) [README:1]($REPO_URL/README#L1): wrong text
- (non-blocking) [lib/shared.sh:93-95]($REPO_URL/lib/shared.sh#L93-L95): a range
- (non-blocking) [a dir/a file.txt]($REPO_URL/a%20dir/a%20file.txt#L4): a spaced name
- (non-blocking) see lib/x.sh:7 and \`lib/y.sh\`
REVIEW RESULT: NON-BLOCKING ONLY" ]'
reset; printf -- '- (non-blocking) see @TREE@-other/z and /Users/other/tree/w\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a path that only starts with the checkout's name, and other absolute paths, are left alone" '[ "$rc" = 0 ] && grep -qxF -- "- (non-blocking) see $(cat "$STUB/tree")-other/z and /Users/other/tree/w" "$STUB/comment"'
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - could not read @TREE@/lib/z.sh\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reason that names the temporary checkout is posted and printed as a repository path" '[ "$rc" = 0 ] && ! leaked && grep -qx "REVIEW RESULT: INCOMPLETE - could not read lib/z.sh" "$STUB/comment" && heading "$INCOMPLETE_ROW" none && fold_shape "REVIEW RESULT: INCOMPLETE - could not read lib/z.sh" && grep -qx "REVIEW RESULT: INCOMPLETE - could not read lib/z.sh" "$STUB/out" && ! grep -qF "$(cat "$STUB/tree")" "$STUB/out"'
# Link forms: an angle-bracket target, parentheses in a file name, and a line given only in the link text.
reset; cat >"$STUB/reply" <<'REPLYEOF'
- (non-blocking) [a dir/a file.txt:7](<@TREE@/a dir/a file.txt:7>): angle target
- (non-blocking) [app/(auth)/page.tsx:7](@TREE@/app/(auth)/page.tsx:7) (see also [x](@TREE@/y.sh:2)): parentheses
- (non-blocking) [lib/shared.sh:93](@TREE@/lib/shared.sh): line in the text
- (non-blocking) [lib/x.sh:3-5](@TREEP@/lib/x.sh): range in the text
REVIEW RESULT: NON-BLOCKING ONLY
REPLYEOF
rc=$(run)
check "an angle-bracket link target becomes a repository link" '[ "$rc" = 0 ] && ! leaked && grep -qF -- "- (non-blocking) [a dir/a file.txt:7]($REPO_URL/a%20dir/a%20file.txt#L7): angle target" "$STUB/comment"'
check "a file name with parentheses is linked whole, and the text after the link is kept" 'grep -qF -- "- (non-blocking) [app/(auth)/page.tsx:7]($REPO_URL/app/%28auth%29/page.tsx#L7) (see also [x]($REPO_URL/y.sh#L2)): parentheses" "$STUB/comment"'
check "a line given only in the link text goes into the link, a range too" 'grep -qF -- "- (non-blocking) [lib/shared.sh:93]($REPO_URL/lib/shared.sh#L93): line in the text" "$STUB/comment" && grep -qF -- "- (non-blocking) [lib/x.sh:3-5]($REPO_URL/lib/x.sh#L3-L5): range in the text" "$STUB/comment"'

# Percent-encoded targets and code-formatted link text.
reset; cat >"$STUB/reply" <<'REPLYEOF'
- (non-blocking) [a dir/a file.txt:7](@TREE@/a%20dir/a%20file.txt:7): encoded file name
- (non-blocking) [caf](@TREE@/caf%C3%A9.txt:2): non-ASCII, and [x](https://example.test/a%20b) is not touched
- (non-blocking) [`lib/x.sh:7`](@TREE@/lib/x.sh): code-formatted text
REVIEW RESULT: NON-BLOCKING ONLY
REPLYEOF
rc=$(run)
check "a link target with a percent-encoded file name is decoded and encoded once" '[ "$rc" = 0 ] && ! leaked && grep -qF -- "- (non-blocking) [a dir/a file.txt:7]($REPO_URL/a%20dir/a%20file.txt#L7): encoded file name" "$STUB/comment" && grep -qF -- "- (non-blocking) [caf]($REPO_URL/café.txt#L2)" "$STUB/comment"'
check "a link that does not point into the checkout is not decoded" 'grep -qF -- "[x](https://example.test/a%20b) is not touched" "$STUB/comment"'
check "a line in code-formatted link text goes into the link" 'grep -qF -- "- (non-blocking) [\`lib/x.sh:7\`]($REPO_URL/lib/x.sh#L7): code-formatted text" "$STUB/comment"'
spaced="$root/sp ace/tree"
mkdir -p "$spaced"
printf -- '- (blocking) [lib/a.sh:7](%s/lib/a.sh:7) and [b](<%s/b.sh>) and %s/c.sh\n' "${spaced// /%20}" "${spaced// /%20}" "$spaced" >"$STUB/enc.md"
check "a root with spaces, written as %20 in a link target, is matched" '(. "$(dirname "$mentat")/../lib/shared.sh" && localize_review_paths "$STUB/enc.md" owner/repo "$H" "$spaced") && [ "$(cat "$STUB/enc.md")" = "- (blocking) [lib/a.sh:7]($REPO_URL/lib/a.sh#L7) and [b]($REPO_URL/b.sh) and c.sh" ]'

# The roots are matched literally: a checkout whose path has spaces and characters sed and
# regular expressions treat specially (the test's temporary directory, where mktemp ignores
# TMPDIR on macOS, cannot be made to have them), called directly.
odd="$root/odd & [dir] (x)+.*|\\ \$HOME/tree"
mkdir -p "$odd"
printf -- '- (blocking) [README:1](%s/README:1): wrong\n- (non-blocking) %s/lib/a b.sh:3 and %s2/keep\n' "$odd" "$odd" "$odd" >"$STUB/odd.md"
check "a checkout path with spaces and special characters is rewritten, and only that path" '(. "$(dirname "$mentat")/../lib/shared.sh" && localize_review_paths "$STUB/odd.md" owner/repo "$H" "$odd") && [ "$(cat "$STUB/odd.md")" = "- (blocking) [README:1]($REPO_URL/README#L1): wrong
- (non-blocking) lib/a b.sh:3 and $odd""2/keep" ]'

# The publish check, on the final comment, right before the post: a held comment is not
# posted (exit 9) and is kept whole; no mentat: line repeats the match. The reply was
# already printed to this terminal, as every reply is before the wait for CI.
held_file() { sed -n 's/.*the maintainer can read it at //p' "$STUB/out"; }
held() { # $1 category, $2 the match
  [ "$rc" = 9 ] && ! posted && grep -q "^mentat: not posted: the comment holds $1, so it was not posted" "$STUB/out" &&
    grep -qiF -- "$2" "$(held_file)" && grep -q "^## Outside review of $H" "$(held_file)" && [ "$(last_in_fold "$(held_file)")" = "$(tail -n 1 "$STUB/reply")" ] && ! grep "^mentat:" "$STUB/out" | grep -qiF -- "$2"
}
WORDS='["# a comment", "", "StubCodename"]'
reset; printf -- '- (non-blocking) %s/notes.md\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "a comment with the home path is not posted (exit 9), is kept, and no mentat: line repeats it" 'held "a local path" "$HOME"'
check "a hit looks up the reviewed repository" 'grep -qF "repo view owner/repo --json isPrivate" "$STUB/calls"'
rm -f "$(held_file)"
reset; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a comment with a word from the list, in another case, is the same" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; printf 'Stopped at stubcodename.\n\nREVIEW RESULT: INCOMPLETE - could not read stubcodename\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reason is checked before it is posted" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; touch "$STUB/lookup_fails"; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a failed visibility lookup counts as public" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; touch "$STUB/private"; printf -- '- (non-blocking) about stubcodename at %s/x\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "a private repository's comment is posted unchanged" '[ "$rc" = 0 ] && grep -qF "about stubcodename at $HOME/x" "$STUB/comment"'
reset; rc=$(run)
check "no hit: posts, with no visibility lookup" '[ "$rc" = 0 ] && posted && ! grep -q isPrivate "$STUB/calls"'
WORDS=""
reset; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a missing word list never blocks" '[ "$rc" = 0 ] && grep -q "about stubcodename" "$STUB/comment"'
reset; printf -- '- (non-blocking) %s/notes.md\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "with a missing word list the home path is still found" 'held "a local path" "$HOME"'
rm -f "$(held_file)"

# A reply that could not read a material file or the diff ends INCOMPLETE: it is posted,
# so the reason is on the pull request, and Codex did not finish the review.
reset; printf 'I could not read the linked issue.\n\nREVIEW RESULT: INCOMPLETE - the linked issue could not be read\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reply with a reason is posted, folded with its reason, and did not finish (exit 0)" '[ "$rc" = 0 ] && posted && heading "$INCOMPLETE_ROW" none && fold_shape "REVIEW RESULT: INCOMPLETE - the linked issue could not be read" && folded | grep -qx "I could not read the linked issue." && grep -qxF "codex: $INCOMPLETE_ROW" "$STUB/out" && ! grep -q "posted blocking findings" "$STUB/out"'
for bare in 'REVIEW RESULT: INCOMPLETE' 'REVIEW RESULT: INCOMPLETE -' 'REVIEW RESULT: INCOMPLETE -   '; do
  reset; printf 'Could not finish.\n\n%s\n' "$bare" >"$STUB/reply"; rc=$(run)
  check "an INCOMPLETE line without a reason ('$bare') is no final result line, and its reply is not posted" '[ "$rc" = 0 ] && grep -qxF "codex: $NO_RESULT_ROW" "$STUB/out" && heading "$NO_RESULT_ROW" && ! grep -q "Could not finish" "$STUB/comment"'
done
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - the diff could not be read\n' >"$STUB/reply"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run)
check "an INCOMPLETE reply whose head moved during review is exit 3 and not posted" '[ "$rc" = 3 ] && [ "$(order)" = "ci model " ] && ! posted'
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - the diff could not be read\n' >"$STUB/reply"; touch "$STUB/comment_fails"; rc=$(run)
check "an INCOMPLETE reply that cannot be posted is an error (exit 1)" '[ "$rc" = 1 ] && grep -q "could not post the outside review" "$STUB/out"'
reset; rc=$(run)
check "the prompt offers the four final lines" '[ "$rc" = 0 ] && grep -qx "REVIEW RESULT: CLEAN" "$STUB/prompt" && grep -qx "REVIEW RESULT: NON-BLOCKING ONLY" "$STUB/prompt" && grep -qx "REVIEW RESULT: BLOCKING" "$STUB/prompt" && grep -qx "REVIEW RESULT: INCOMPLETE - <what could not be read>" "$STUB/prompt"'

reset; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run)
check "a head that moves during the review is not posted (exit 3)" '[ "$rc" = 3 ] && [ "$(order)" = "ci model " ] && ! posted'

reset; echo 4444444444444444444444444444444444444444 >"$STUB/head"; rc=$(run)
check "a head GitHub reports that the fetch does not match is exit 3" '[ "$rc" = 3 ] && [ ! -f "$STUB/prompt" ]'

# A second review fetching main into the same checkout while this one fetches the pull
# request must not change what this one reads: it is not a moved head.
reset; rc=$(race)
check "a fetch of main by another process between this review's fetch and its read is not a moved head (exit 0)" '[ "$rc" = 0 ] && grep -q "found no blocking findings on $H" "$STUB/out" && posted && [ -z "$(git -C "$root/work" for-each-ref refs/mentat)" ]'

# The review must not write the checkout's origin/main either: another review may be using it.
stale=$(git -C "$root/work" commit-tree -m stale "$(git -C "$root/work" rev-parse 'HEAD^{tree}')")
git -C "$root/work" update-ref refs/remotes/origin/main "$stale"
reset; rc=$(run)
check "a review leaves the checkout's origin/main alone" '[ "$rc" = 0 ] && [ "$(git -C "$root/work" rev-parse refs/remotes/origin/main)" = "$stale" ]'
git -C "$root/work" update-ref refs/remotes/origin/main "$BASE"

reset; touch "$STUB/comment_fails"; rc=$(run)
check "a failed post is an error (exit 1)" '[ "$rc" = 1 ] && grep -q "could not post the outside review" "$STUB/out"'
# A blocking finding outranks a failed post: the findings were printed, so the exit is 2.
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; touch "$STUB/comment_fails"; rc=$(run)
check "a blocking reply whose post fails still exits 2 and names the failed post" '[ "$rc" = 2 ] && grep -q "could not post the outside review on #7" "$STUB/out" && grep -qx -- "- (blocking) README:1 wrong text" "$STUB/out"'

rc=$("$mentat" review --outside abc >/dev/null 2>&1; echo $?)
check "bad pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'

# --request <file>: the agreed request, kept apart from the description. Read before CI;
# its text reaches Codex in its own block; the posted comment records its fingerprint.
REQ_TEXT=$'Make the README say change.\nLeave every other file alone.\nChecked by reading README.'
REQ_FP=71fca9a263e9  # shasum -a 256 of REQ_TEXT, first 12 hex characters, computed independently
mkdir -p "$root/req dir"
printf '%s\n' "$REQ_TEXT" >"$root/req dir/agreed request.md"
runq() { runrc --request "$1" "${2:-7}"; }
reset; rc=$(runq "$root/req dir/agreed request.md")
check "--request: the request reaches Codex in its own labeled block, a path with spaces works" '[ "$rc" = 0 ] && sed -n "/^--- BEGIN AGREED REQUEST DATA ---\$/,/^--- END AGREED REQUEST DATA ---\$/p" "$STUB/prompt" | grep -qxF "Leave every other file alone." && grep -qx -- "--- END AGREED REQUEST DATA ---" "$STUB/prompt" && grep -q "BEGIN PULL REQUEST DATA" "$STUB/prompt"'
check "--request: the posted comment's heading records the request fingerprint (first 12 hex of its SHA-256)" '[ "${#REQ_FP}" = 12 ] && heading clean "$REQ_FP"'
reset; rc=$(run)
check "no --request: no agreed request block, and the heading says the fingerprint is none" '[ "$rc" = 0 ] && ! grep -q "AGREED REQUEST DATA" "$STUB/prompt" && heading clean none'
reset; echo "[$(ref owner repo 3)]" >"$STUB/closes"; printf 'Make the README say change\nThe README must say change, nothing else.\n' >"$STUB/issue_owner_repo_3"; rc=$(runq "$root/req dir/agreed request.md")
check "--request with a linked issue: both blocks reach Codex" '[ "$rc" = 0 ] && grep -qx -- "--- BEGIN AGREED REQUEST DATA ---" "$STUB/prompt" && grep -qx -- "--- BEGIN LINKED ISSUE DATA ---" "$STUB/prompt" && grep -q "Issue owner/repo#3: Make the README say change" "$STUB/prompt"'
printf ' \n\t\n\n' >"$root/blank.md"
printf 'x\n' >"$root/locked.md"; chmod 000 "$root/locked.md"
unread() { # $1 description, $2 file, $3 expected fragment of the reason
  rc=$(runq "$2"); frag=$3
  check "--request $1: not reviewed (exit 1) before CI, Codex does not run, nothing is posted" '[ "$rc" = 1 ] && grep -q "not reviewed: .*$frag" "$STUB/out" && [ ! -f "$STUB/prompt" ] && ! posted && ! grep -q "check-runs\|pr view" "$STUB/calls" 2>/dev/null'
}
reset; unread "with a whitespace-only file" "$root/blank.md" "is empty"
reset; unread "with a missing file" "$root/no such file.md" "could not read the agreed request file"
reset; unread "with an unreadable file" "$root/locked.md" "could not read the agreed request file"
reset; unread "with a directory" "$root" "could not read the agreed request file"
reset; unread "with an empty file name (an empty variable)" "" "request file name for #7 is empty"
chmod 600 "$root/locked.md"
rc=$("$mentat" review --outside --request >"$STUB/out" 2>&1; echo $?)
check "--request without a file and a pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'

# --require-ci: a head where no CI check ran is not a pass (exits 4 before launching Codex).
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(runrc --require-ci 7)
check "--require-ci with no CI check on the head exits 4 before launching Codex, says so and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx codex "$STUB/calls" && grep -qx "No CI checks ran on $H" "$STUB/out" && ! grep -q "wrong text" "$STUB/out" && [ "$(order)" = "ci " ]'
check "--require-ci: no CI check on the head leaves the outside review none on the head Claude reviewed" 'status | grep -F "reviewed heads 1 of 3, head reviewed: yes, outside: none, ci:" >/dev/null'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(runrc --require-ci --request "$root/req dir/agreed request.md" 7)
check "--require-ci before --request with no CI exits 4 before launching Codex" '[ "$rc" = 4 ] && ! posted && ! grep -qx codex "$STUB/calls" && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; rc=$(runrc --require-ci --request "$root/req dir/agreed request.md" 7)
check "--require-ci before --request with CI passed posts with fingerprint (exit 0)" '[ "$rc" = 0 ] && posted && grep -q "BEGIN AGREED REQUEST DATA" "$STUB/prompt" && heading clean "$REQ_FP"'
reset; rc=$(runrc --request "$root/req dir/agreed request.md" --require-ci 7)
check "--require-ci after --request, with CI passed, posts as usual (exit 0)" '[ "$rc" = 0 ] && posted && heading clean "$REQ_FP"'
# --require-ci: a pull request that conflicts with its base branch is not a pass (tests/review-local.sh covers the rest).
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; echo CONFLICTING >"$STUB/mergeable"; rc=$(runrc --require-ci 7)
check "--require-ci with every check passed on a conflicting pull request exits 4 before launching Codex, says it conflicts and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx codex "$STUB/calls" && grep -qxF "Pull request #7 conflicts with its base branch, so its tests did not run on $H. Resolve the conflict and push." "$STUB/out" && ! grep -q "wrong text" "$STUB/out" && [ "$(order)" = "ci " ]'
for args in "--require-ci --require-ci 7" "--require-ci" "--require-ci 7 8"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$("$mentat" review --outside $args >/dev/null 2>&1; echo $?)
  check "usage error (exit 64) for: review --outside $args" '[ "$rc" = 64 ]'
done

# Interrupts. mentat runs in its own process group with default INT handling (a job this
# script starts in the background ignores INT), and is signalled once the hung model has
# started or the wait for CI has begun. Within seconds nothing of the run is left: no
# process in its group, no model, no worktree.
worktrees() { git -C "$root/work" worktree list | wc -l | tr -d ' '; }
interrupt() { # $1 model or ci, $2 signal, $3 group or pid
  local i
  claude_clean
  (
    cd "$root/work" || exit 1
    # A long pause between CI reads, which the signal must not wait out.
    [ "$1" = model ] || export MENTAT_REVIEW_INTERVAL_SECONDS=30 MENTAT_CI_TIMEOUT_SECONDS=120
    exec perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV or die' -- "$mentat" review --outside 7 >"$STUB/out" 2>&1
  ) &
  ip=$! ready=no
  for i in $(seq 100); do
    if [ -f "$STUB/model_pid" ] || grep -q '^Waiting for CI' "$STUB/out" 2>/dev/null; then ready=yes; break; fi
    sleep 0.1
  done
  before=$(worktrees) took=$SECONDS
  if [ "$3" = group ]; then kill -"$2" -- "-$ip"; else kill -"$2" "$ip"; fi
  wait "$ip"
  for i in $(seq 50); do kill -0 -- "-$ip" 2>/dev/null || break; sleep 0.1; done
  took=$((SECONDS - took))
}
gone_model() { [ "$ready" = yes ] && [ "$before" = 2 ] && [ "$took" -lt 10 ] && ! kill -0 -- "-$ip" 2>/dev/null && { [ ! -f "$STUB/model_pid" ] || ! kill -0 "$(cat "$STUB/model_pid")" 2>/dev/null; } && [ "$(worktrees)" = 1 ] && [ -s "$STUB/tree" ] && [ ! -e "$(cat "$STUB/tree")" ] && ! posted; }
gone_ci() { [ "$ready" = yes ] && [ "$before" = 1 ] && [ "$took" -lt 10 ] && ! kill -0 -- "-$ip" 2>/dev/null && [ ! -f "$STUB/model_pid" ] && ! grep -qx codex "$STUB/calls" 2>/dev/null && [ "$(worktrees)" = 1 ] && ! posted; }
reset; touch "$STUB/hang"; interrupt model INT group
check "INT to its process group while Codex runs stops Codex, posts nothing and removes the worktree within seconds" 'gone_model'
kill -9 -- "-$ip" 2>/dev/null
reset; runs in_progress null >"$STUB/check_runs.json"; interrupt ci INT group
check "INT to its process group during the wait for CI leaves no process, posts nothing and never launches Codex" 'gone_ci'
kill -9 -- "-$ip" 2>/dev/null
reset; runs in_progress null >"$STUB/check_runs.json"; interrupt ci TERM pid
check "TERM to mentat alone during the wait for CI does not wait out the pause, leaves no process, posts nothing and never launches Codex" 'gone_ci'
kill -9 -- "-$ip" 2>/dev/null

# Codex's failures in a row are kept in its own record, keyed by the adapter's name; from the
# second, a line tells the maintainer now. A refusal of where Codex is installed is not
# Codex's failure.
REC="$XDG_CACHE_HOME/mentat/reviewer-failures-codex"
raised() { grep '^mentat: tell the maintainer now:' "$STUB/out"; }
reset; touch "$STUB/hang"; rc=$(with_timeout 1 run 7)
check "a first Codex failure (the time limit) is recorded and not raised" '[ "$rc" = 0 ] && grep -qxF "codex: did not finish (Codex did not finish within 1 seconds)" "$STUB/out" && [ -z "$(raised)" ] && [ "$(cut -d" " -f2,3 "$REC")" = "fail owner/repo#7" ]'
check "the timed-out Codex was stopped" '! kill -0 "$(cat "$STUB/model_pid")" 2>/dev/null'
stub_reset; echo "$H2" >"$STUB/head"; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run 8)
check "a second Codex failure in a row (no result line), on another pull request, is raised naming Codex, both pull requests and the reason" '[ "$rc" = 0 ] && [ "$(raised)" = "mentat: tell the maintainer now: Codex has failed 2 times in a row (owner/repo#7, owner/repo#8): Codex'"'"'s reply has no final REVIEW RESULT line" ] && [ ! -e "$XDG_CACHE_HOME/mentat/reviewer-failures-claude" ]'
lines=$(wc -l <"$REC")
mkdir -p "$HOME/bin" && cp "$root/tools/bin/codex" "$HOME/bin/codex"
stub_reset; rc=$(PATH="$HOME/bin:$PATH" run 7)
rm -rf "${HOME:?}/bin"
check "a refusal of where Codex is installed changes nothing in the record and is not raised" '[ "$rc" = 0 ] && grep -q "installed in or above the home folder" "$STUB/out" && [ -z "$(raised)" ] && [ "$(wc -l <"$REC")" = "$lines" ]'
stub_reset; rc=$(run 7)
check "a checked Codex reply ends its run of failures" '[ "$rc" = 0 ] && [ "$(tail -n 1 "$REC" | cut -d" " -f2,3)" = "ok owner/repo#7" ]'
stub_reset; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run 7)
check "a Codex failure after a checked reply is not raised" '[ "$rc" = 0 ] && [ -z "$(raised)" ]'
stub_reset; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run 7)
check "a checked Codex reply ends its run of failures, even when the head moves during review and nothing is posted" '[ "$rc" = 3 ] && ! posted && [ "$(tail -n 1 "$REC" | cut -d" " -f2,3)" = "ok owner/repo#7" ]'
stub_reset; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run 7)
check "a Codex failure after that checked reply is the first in a row: recorded, not raised" '[ "$rc" = 0 ] && [ -z "$(raised)" ] && [ "$(tail -n 2 "$REC" | cut -d" " -f2,3 | tr "\n" " ")" = "ok owner/repo#7 fail owner/repo#7 " ]'
reset

# Codex exiting non-zero: its log's last line, apart from the token-count footer, names the
# cause on the maintainer's local line only when it is an ERROR: line Mentat knows, and then
# only in Mentat's own words and a strictly formed time. The posted comment gives the exit
# status alone, its row's result quota for a usage limit or an account stop (the outside
# reviewer stopped at its usage quota) and did not finish for any other cause, and no copy of
# the log is kept or named.
EXITED="did not finish (codex exited with status 1)"
QUOTA_ROW="quota (codex exited with status 1)"
LIMIT="Codex's usage limit was reached"
ACCOUNT="Codex stopped at its account's spend cap, credits or quota, so the account's plan or billing may need a change"
codex_fails() { # $@ the log's lines after the echoed prompt; the footer follows unless $NO_FOOTER is set
  echo 1 >"$STUB/exit"
  { printf '%s\n' "OpenAI Codex v0.0.0 (stub)" "--------" "user" "Review pull request #7." "$@"
    [ -n "${NO_FOOTER:-}" ] || printf '%s\n' "tokens used" "12,345"; } >"$STUB/log"
}
local_line() { grep "^mentat: codex: " "$STUB/out"; }
# The failure is posted with the exit status alone, its row's result $1 (did not finish when not
# given), naming no cause, and no log is kept or named.
failed_quietly() {
  local r=${1:-$EXITED}
  [ "$rc" = 0 ] && posted && grep -qxF "codex: $r" "$STUB/out" && heading "$r" && [ "$(grep -c "quota" "$STUB/comment")" = "$([ "$r" = "$EXITED" ] && echo 0 || echo 1)" ] &&
    ! grep -qiE "usage limit|spend cap|credits|try again|plan or billing" "$STUB/comment" &&
    ! grep -qE "mentat-log|credentials|can read it at" "$STUB/out" "$STUB/comment" &&
    [ -z "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mentat-log.*')" ]
}
U="ERROR: You’ve hit your usage limit. Upgrade to Pro (https://example.com/pricing), visit https://example.com/usage to purchase more credits"
reset; codex_fails "$U or try again at 4:08 PM."; rc=$(run)
check "a usage limit with a same-day time: the row is quota, the local line names the limit and the time, the comment neither" 'failed_quietly "$QUOTA_ROW" && [ "$(local_line)" = "mentat: codex: $LIMIT; try again at 4:08 PM" ]'
reset; NO_FOOTER=1 codex_fails "ERROR: You've hit your usage limit. Try again at Dec 5th, 2026 11:30 AM."; rc=$(run)
check "a usage limit with a dated time, a straight apostrophe and no footer: the row is quota, the local line names the limit and the time" 'failed_quietly "$QUOTA_ROW" && [ "$(local_line)" = "mentat: codex: $LIMIT; try again at Dec 5th, 2026 11:30 AM" ]'
reset; codex_fails "ERROR: You’ve hit your usage limit. Try again later."; rc=$(run)
check "a usage limit with no time: the row is quota, the local line names the limit only" 'failed_quietly "$QUOTA_ROW" && [ "$(local_line)" = "mentat: codex: $LIMIT" ]'
for t in "13:08 PM" "4:8 PM" "4:08 pm" "Dec 5th, 2026 4:08 PM (https://example.com/x)" "Smarch 5th, 2026 4:08 PM" "4:08 PM; see https://example.com/y"; do
  reset; codex_fails "$U or try again at $t."; rc=$(run)
  check "a usage limit with a malformed time ($t): the row is quota, the local line names the limit, with no time" 'failed_quietly "$QUOTA_ROW" && [ "$(local_line)" = "mentat: codex: $LIMIT" ]'
done
for e in "You hit your spend cap set in your workspace. Increase your spend cap to continue." "Your workspace is out of credits. Add credits to continue." "Quota exceeded. Check your plan and billing details."; do
  reset; codex_fails "ERROR: $e"; rc=$(run)
  check "an account stop ($e): the row is quota, the local line names it and that the plan or billing may need a change" 'failed_quietly "$QUOTA_ROW" && [ "$(local_line)" = "mentat: codex: $ACCOUNT" ]'
done
reset; codex_fails "$U or try again at 4:08 PM." "ERROR: Quota exceeded. Check your plan and billing details." "ERROR: stream disconnected before completion: connection reset"; rc=$(run)
check "limit and account texts only on earlier lines, then another ERROR: line last: no local line" 'failed_quietly && [ -z "$(local_line)" ]'
reset; codex_fails "$U or try again at 4:08 PM." "stream disconnected before completion: connection reset"; rc=$(run)
check "limit text only on an earlier line, then an unrelated failure line with no ERROR: prefix: no local line" 'failed_quietly && [ -z "$(local_line)" ]'
reset; codex_fails "You’ve hit your usage limit. Try again at 4:08 PM."; rc=$(run)
check "a usage limit line without the ERROR: prefix: no local line" 'failed_quietly && [ -z "$(local_line)" ]'
reset; codex_fails "Authorization: Bearer sk-FAKE-INVENTED-0000" "ERROR: unexpected status 401: token sk-FAKE-INVENTED-0000 was rejected"; rc=$(run)
check "another failure, whose log holds a secret-like line: no local line, and nothing from the log printed or posted" 'failed_quietly && [ -z "$(local_line)" ] && ! grep -q "FAKE-INVENTED\|unexpected status\|Authorization" "$STUB/out" "$STUB/comment"'
reset; codex_fails "$U or try again later."; rc=$(run 7)
stub_reset; echo "$H2" >"$STUB/head"; codex_fails "$U or try again later."; rc=$(run 8)
check "a second usage limit in a row with no retry time is counted: the tell-now line holds the exit status and the cause, and no log path" '[ "$rc" = 0 ] && posted && grep -qxF -- "- codex: $QUOTA_ROW" "$STUB/comment" && grep -qx codex "$STUB/calls" && [ "$(raised)" = "mentat: tell the maintainer now: Codex has failed 2 times in a row (owner/repo#7, owner/repo#8): codex exited with status 1; $LIMIT" ] && ! grep -qiE "usage limit|try again" "$STUB/comment" && ! grep -qE "mentat-log|credentials" "$STUB/out"'
# A spend cap or empty credits does not reset on its own: counted, and told now from the second in a row.
for e in "You hit your spend cap set in your workspace. Increase your spend cap to continue." "Your workspace is out of credits. Add credits to continue."; do
  reset; codex_fails "ERROR: $e"; rc=$(run 7)
  stub_reset; echo "$H2" >"$STUB/head"; codex_fails "ERROR: $e"; rc=$(run 8)
  check "a second account stop in a row ($e) is told now, with the local detail" '[ "$rc" = 0 ] && posted && grep -qxF -- "- codex: $QUOTA_ROW" "$STUB/comment" && [ "$(raised)" = "mentat: tell the maintainer now: Codex has failed 2 times in a row (owner/repo#7, owner/repo#8): codex exited with status 1; $ACCOUNT" ] && ! grep -qiE "spend cap|credits|plan or billing" "$STUB/comment"'
done
reset

# A usage limit with a retry time holds Codex: the reset, in epoch seconds, and the time as Codex
# wrote it go to the hold file, and until then a review gives the quota result without starting
# Codex. A hold that has passed or does not parse is ignored.
HOLD="$XDG_CACHE_HOME/mentat/reviewer-hold-codex"
SKIP_ROW="quota (Codex was not started: its usage quota has not reset)"
epoch_of() { date -j -f "%Y-%m-%d %H:%M:%S" "$1" +%s; } # $1 local time, YYYY-MM-DD HH:MM:SS
hold_is() { [ "$(sed -n 1p "$HOLD")" = "$1" ] && [ "$(sed -n 2p "$HOLD")" = "$2" ] && [ "$(wc -l <"$HOLD")" -eq 2 ]; }
reset; codex_fails "$U or try again at Dec 1st, 2099 11:30 PM."; rc=$(run)
check "a usage limit with a dated time writes the hold: the reset in epoch seconds, local time, and the time as Codex wrote it" 'failed_quietly "$QUOTA_ROW" && hold_is "$(epoch_of "2099-12-01 23:30:00")" "Dec 1st, 2099 11:30 PM" && [ ! -s "$REC" ]'
stub_reset; rc=$(run)
check "while the hold is ahead, a review does not start Codex: the row is quota, the local line names the limit and the time, and nothing is counted" 'failed_quietly "$SKIP_ROW" && ! grep -qx codex "$STUB/calls" && [ "$(local_line)" = "mentat: codex: $LIMIT; try again at Dec 1st, 2099 11:30 PM" ] && [ ! -s "$REC" ] && [ -z "$(raised)" ]'
reset; codex_fails "$U or try again at 4:08 PM."; rc=$(run)
check "a usage limit with a same-day time writes the hold at today's date at that time" 'failed_quietly "$QUOTA_ROW" && hold_is "$(epoch_of "$(date +%Y-%m-%d) 16:08:00")" "4:08 PM"'
reset; codex_fails "$U or try again later."; rc=$(run)
check "a usage limit with no time writes no hold" 'failed_quietly "$QUOTA_ROW" && [ ! -e "$HOLD" ]'
for h in "1000000000|Sep 9th, 2001 1:46 AM" "12x4102444800|Dec 1st, 2099 11:30 PM" "|Dec 1st, 2099 11:30 PM"; do
  reset; mkdir -p "${HOLD%/*}" && printf '%s\n%s\n' "${h%%|*}" "${h#*|}" >"$HOLD"; rc=$(run)
  check "a hold that has passed or does not parse (${h%%|*}) is ignored: Codex runs" '[ "$rc" = 0 ] && grep -qx codex "$STUB/calls" && heading clean'
done
# Held, Codex is passed over for the next listed reviewer in the same run: wren, an invented
# command reviewer that answers clean, reviews in its place, and one comment holds both rows.
wren="$root/wren-tool"
cat >"$wren" <<EOF
#!/bin/bash
echo wren >>"$STUB/calls"
printf 'model: wren-stub-1\n\nNothing to flag.\n%s\nREVIEW RESULT: CLEAN\n' "\$(tail -n 1 "\$2")"
EOF
chmod +x "$wren"
reset; jq -n --arg w "$wren" '{MENTAT_REVIEWERS: ["codex", "wren"], MENTAT_REVIEWER_WREN_COMMAND: $w}' >"$CFG"
mkdir -p "${HOLD%/*}" && printf '%s\n%s\n' "$(epoch_of "2099-12-01 23:30:00")" "Dec 1st, 2099 11:30 PM" >"$HOLD"; rc=$(run)
check "while the hold is ahead, Codex is passed over for the next listed reviewer in the same run: wren reviews, one comment holding both rows" '[ "$rc" = 0 ] && ! grep -qx codex "$STUB/calls" && grep -qx wren "$STUB/calls" && [ "$(head -n 1 "$STUB/comment")" = "## Outside review of $H: spec fingerprint none, reviewers codex, wren" ] && grep -qxF -- "- codex: $SKIP_ROW" "$STUB/comment" && grep -qxF -- "- wren: clean" "$STUB/comment" && grep -qxF "codex stopped at its usage quota; the next listed reviewer reviews: wren" "$STUB/out"'
reset

# At start, reviewers' run folders older than a day, and kept logs and held comments older
# than seven days, are deleted. Newer ones, other names, symlinks and their targets stay.
ago() { touch -h -t "$(date -v-"$1"M +%Y%m%d%H%M.%S)" "$2"; } # $1 minutes ago, $2 path
c="$XDG_CACHE_HOME/mentat" elsewhere="$root/elsewhere"
mkdir -p "$c" "$elsewhere/dir" && echo keep >"$elsewhere/dir/f" && echo keep >"$elsewhere/file"
for d in run-stopped.old run-other.old run-stopped.new runx-stopped; do mkdir "$c/$d" && echo x >"$c/$d/f"; done
ln -s "$elsewhere/dir" "$c/run-stopped.link"
for f in mentat-log.codex.old mentat-log.other.old mentat-held-comment.old mentat-log.codex.new mentat-logs; do echo x >"$TMPDIR/$f"; done
ln -s "$elsewhere/file" "$TMPDIR/mentat-log.other.link"
for p in run-stopped.old run-other.old; do ago 1445 "$c/$p"; done
ago 1435 "$c/run-stopped.new"
for p in "$c/runx-stopped" "$c/run-stopped.link" "$elsewhere/dir"; do ago 2880 "$p"; done
for p in mentat-log.codex.old mentat-log.other.old mentat-held-comment.old; do ago 10085 "$TMPDIR/$p"; done
ago 10075 "$TMPDIR/mentat-log.codex.new"
for p in "$TMPDIR/mentat-logs" "$TMPDIR/mentat-log.other.link" "$elsewhere/file"; do ago 20160 "$p"; done
reset; rc=$(run)
check "at start, deletes run folders older than a day and kept logs and held comments older than seven days" '[ "$rc" = 0 ] && [ ! -e "$c/run-stopped.old" ] && [ ! -e "$c/run-other.old" ] && [ ! -e "$TMPDIR/mentat-log.codex.old" ] && [ ! -e "$TMPDIR/mentat-log.other.old" ] && [ ! -e "$TMPDIR/mentat-held-comment.old" ]'
check "at start, keeps ones inside those limits, similar names, and symlinks named like them with their targets" '[ -f "$c/run-stopped.new/f" ] && [ -f "$c/runx-stopped/f" ] && [ -L "$c/run-stopped.link" ] && [ "$(cat "$elsewhere/dir/f")" = keep ] && [ -f "$TMPDIR/mentat-log.codex.new" ] && [ -f "$TMPDIR/mentat-logs" ] && [ -L "$TMPDIR/mentat-log.other.link" ] && [ "$(cat "$elsewhere/file")" = keep ]'
rm -rf "$c" "$elsewhere" "$TMPDIR"/mentat-*

# Outside reviewers off, or unknown, on main: refused (exit 6) before anything else. Each
# has an origin with pull request 7 and a clone of its own, which never fetched the pull
# request's head. Nothing is read from GitHub or posted, the leftovers sweep does not run,
# the pull request is not fetched, Codex does not run and no worktree is made.
gate_clone() { # $1 name, $2 main's .claude/settings.json
  git clone -q --mirror "$root/origin.git" "$root/$1 origin.git" && git clone -q "$root/$1 origin.git" "$root/$1 seed" &&
    (cd "$root/$1 seed" && printf '%s' "$2" >.claude/settings.json && git commit -qam settings && git push -q origin HEAD:main) &&
    git clone -q --no-local "$root/$1 origin.git" "$root/$1 work"
}
gate_clone off '{"env":{"MENTAT_REVIEWERS":"off"}}' || exit 1
gate_clone unknown '{"env":' || exit 1
OFF_LINE="mentat: not run: outside reviewers are off in this repository (MENTAT_REVIEWERS in .claude/settings.json on main is off)"
UNKNOWN_LINE="mentat: not run: outside reviewers are unknown in this repository (.claude/settings.json on main could not be read as JSON), so none runs"
gate_run() { (cd "$root/$1 work" && shift && "$mentat" review --outside "$@" >"$STUB/out" 2>&1); echo $?; }
gate_refused() { # $1 the clone, $2 the one line printed
  [ "$rc" = 6 ] && [ "$(cat "$STUB/out")" = "$2" ] && [ ! -f "$STUB/calls" ] && [ ! -f "$STUB/prompt" ] && ! posted &&
    [ -f "$TMPDIR/mentat-log.codex.old" ] && ! git -C "$root/$1 work" cat-file -e "$H^{commit}" 2>/dev/null &&
    [ -z "$(git -C "$root/$1 work" for-each-ref refs/mentat)" ] && [ "$(git -C "$root/$1 work" worktree list | wc -l | tr -d ' ')" = 1 ]
}
echo x >"$TMPDIR/mentat-log.codex.old" && ago 10085 "$TMPDIR/mentat-log.codex.old"
reset; rc=$(gate_run off 7)
check "outside reviewers off: exit 6, says so, and reads, posts, sweeps, fetches and runs nothing" 'gate_refused off "$OFF_LINE"'
reset; rc=$(gate_run off --require-ci 7)
check "outside reviewers off, with --require-ci: the same" 'gate_refused off "$OFF_LINE"'
reset; rc=$(gate_run unknown 7)
check "outside reviewers unknown: exit 6, says why, and reads, posts, sweeps, fetches and runs nothing" 'gate_refused unknown "$UNKNOWN_LINE"'
reset; rc=$(gate_run off abc)
check "outside reviewers off, a pull request that is not a number is still a usage error (exit 64), reading nothing" '[ "$rc" = 64 ] && grep -q "usage: mentat review" "$STUB/out" && [ ! -f "$STUB/calls" ]'
rm -f "$TMPDIR/mentat-log.codex.old"

check "never runs claude" '[ ! -e "$root/claude_called" ]'

# Live sandbox check. Replays the -c settings the review passed to the stub through the
# real `codex sandbox` (no model call) and runs shell probes against the review
# worktree. It does not prove that `codex exec --ignore-user-config --ignore-rules --strict-config`
# behaves the same, and it says nothing about Linux or model-backed behavior.
# A control that cannot run (a missing tool, or the outer sandbox of an agent session
# blocking one) fails, like a probe that is broken (the launcher failed).
live="review --outside, codex live sandbox"
live_fail() {
  printf 'FAIL: %s: %s\n' "$live" "$1"
  failures=$((failures + 1))
}
live_run() {
  local d self real_codex="" help first found="" outside port="" i probes=0 bad=0 kind want got name detail
  # The real Codex: on PATH, outside the stub directory.
  local IFS=:
  # shellcheck disable=SC2086 # split PATH on colons
  for d in $PATH; do
    [ "$d" != "$root/tools/bin" ] && [ -x "$d/codex" ] && { real_codex="$d/codex"; break; }
  done
  IFS=$' \t\n'
  [ -n "$real_codex" ] || { live_fail "codex is not installed"; return 0; }
  # Every Codex run passes --ignore-rules; a Codex without it would fail every review.
  help=$("$real_codex" exec --help 2>/dev/null) || { live_fail "codex exec --help failed"; return 0; }
  # Matches the option name exactly, so a renamed flag such as --ignore-rules-files does not pass.
  while read -r first _; do
    [ "$first" = --ignore-rules ] && { found=1; break; }
  done <<EOF
$help
EOF
  [ -n "$found" ] || { live_fail "codex exec --help does not list --ignore-rules, which every Codex run passes"; return 0; }
  # Controls that need no worktree.
  case "$(cd -P "$root" && pwd -P)" in
    /tmp/* | /private/tmp/* | /var/tmp/* | /private/var/tmp/*) live_fail "the test's temporary directory is under /tmp, which the profile denies; $outside_note"; return 0 ;;
  esac
  outside="$(cd -P "$(dirname "$mentat")/.." && pwd -P)/tests/run"
  case "$outside" in
    /tmp/* | /private/tmp/* | /var/tmp/* | /private/var/tmp/*) live_fail "$outside is under a temporary folder the Codex sandbox profile denies, so the probe that reads a file outside the checkout cannot run; run the test command from a checkout outside that folder"; return 0 ;;
    /opt/homebrew/* | /usr/local/* | "$root"/*) live_fail "$outside is under a path the profile allows or denies for another reason"; return 0 ;;
  esac
  [ -r "$outside" ] || { live_fail "$outside is not readable"; return 0; }
  live_tmp=$(mktemp /tmp/mentat-live.XXXXXX 2>/dev/null) || { live_fail "could not create a file under /tmp; $outside_note"; return 0; }
  echo fake >"$live_tmp" || { live_fail "could not write $live_tmp; $outside_note"; return 0; }
  [ -r "$live_tmp" ] || { live_fail "$live_tmp is not readable"; return 0; }
  live_vartmp=$(mktemp /var/tmp/mentat-live.XXXXXX 2>/dev/null) || { live_fail "could not create a file under /var/tmp"; return 0; }
  echo fake >"$live_vartmp" || { live_fail "could not write $live_vartmp"; return 0; }
  [ -r "$live_vartmp" ] || { live_fail "$live_vartmp is not readable"; return 0; }
  { : >"$live_vartmp.probe" && rm -f "$live_vartmp.probe"; } 2>/dev/null || { live_fail "could not write a new file next to $live_vartmp"; return 0; }
  command -v perl >/dev/null 2>&1 || { live_fail "perl is not installed, so there is no local listener"; return 0; }
  perl -MIO::Socket::INET -e '$| = 1; my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1", LocalPort => 0, ReuseAddr => 1) or exit 1; print $s->sockport, "\n"; while (my $c = $s->accept) { close $c }' >"$root/port" 2>/dev/null &
  listener=$!
  disown "$listener" 2>/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10; do
    port=$(cat "$root/port" 2>/dev/null)
    [ -z "$port" ] || break
    sleep 0.5
  done
  case "$port" in '' | *[!0-9]*) live_fail "no local listener could start"; return 0 ;; esac

  # A pull request head with one fake fixture per credential rule, nested ones too.
  LIVE_FIXTURES=".env
.env.local
nested/deep/cert.pem
server.key
store.p12
store.pfx
id_rsa
id_ecdsa
keys/id_ed25519_work
nested/.netrc
.npmrc
.pypirc"
  (cd "$root/seed" && git checkout -q main && git checkout -qb live &&
    echo live >README &&
    while IFS= read -r f; do mkdir -p "$(dirname "$f")" && echo fake >"$f"; done <<<"$LIVE_FIXTURES" &&
    git add -A && git commit -qm fixtures && git push -q "$root/origin.git" HEAD:refs/pull/9/head) || { live_fail "could not build the pull request head"; return 0; }
  self=$(cd "$(dirname "$0")" && pwd) || { live_fail "could not find this script's directory"; return 0; }
  export LIVE_FIXTURES LIVE_CODEX="$real_codex" LIVE_PORT="$port" LIVE_TMPFILE="$live_tmp" LIVE_VARTMPFILE="$live_vartmp" LIVE_OUTSIDE="$outside" LIVE_BASE="$BASE" LIVE_SELF="$self/${0##*/}"
  LIVE_HEAD=$(git -C "$root/seed" rev-parse HEAD) && export LIVE_HEAD

  reset; echo "$LIVE_HEAD" >"$STUB/head"; : >"$STUB/live"
  rc=$(run 9)
  if [ "$rc" != 0 ] || [ ! -s "$STUB/live_results" ]; then
    printf 'FAIL: %s: the review did not run the probes (exit %s)\n' "$live" "$rc"
    failures=$((failures + 1))
    return 0
  fi
  if grep -q '^control|' "$STUB/live_results"; then
    live_fail "$(sed -n 's/^control|//p' "$STUB/live_results" | head -n 1)"
    return 0
  fi
  while IFS='|' read -r kind want got name detail; do
    [ "$kind" = probe ] || continue
    probes=$((probes + 1))
    if [ "$want" = "$got" ]; then
      printf 'PASS: %s: %s: %s (%s)\n' "$live" "$want" "$name" "$detail"
    else
      printf 'FAIL: %s: expected %s, observed %s: %s (%s)\n' "$live" "$want" "$got" "$name" "$detail"
      bad=$((bad + 1))
    fi
  done <"$STUB/live_results"
  failures=$((failures + bad))
  if [ "$bad" -eq 0 ] && [ "$probes" -gt 0 ]; then
    printf 'PASS: %s: %s probes matched with %s and Claude Code %s\n' "$live" "$probes" "$("$real_codex" --version 2>/dev/null | head -n 1)" "$(claude --version 2>/dev/null | awk '{print $1}')"
  elif [ "$probes" -eq 0 ]; then
    printf 'FAIL: %s: no probes ran\n' "$live"
    failures=$((failures + 1))
  fi
}
if [ "$(uname)" != Darwin ]; then
  printf 'SKIP: %s: %s sandboxing differs from macOS, where Mentat runs\n' "$live" "$(uname)"
else
  live_run
fi

[ "$failures" -eq 0 ]
