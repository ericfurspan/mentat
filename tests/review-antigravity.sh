#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for the Antigravity adapter, through `mentat review --outside`,
# `mentat second-opinion` and `mentat reviewers`, with codex and antigravity listed, using a
# real git origin, a stub gh, a stub codex and a stub Antigravity runner this test writes:
# no test starts agy or spends Antigravity usage. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
# A temporary home: the publish check reads the home path and the word list from it.
export HOME="$root/home"
export TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
mkdir -p "$STUB" "$root/tools/bin" "$HOME/.config/mentat" "$TMPDIR"
failures=0
check() { if eval "$2"; then printf 'PASS: antigravity %s\n' "$1"; else printf 'FAIL: antigravity %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# An origin with main and pull request 7, whose head changes README. Outside reviewers are
# on in main's .claude/settings.json and list codex and antigravity.
REVIEWERS_ON='{"enabledPlugins":{"mentat-reviewers@mentat":true},"env":{"MENTAT_REVIEWERS":"codex,antigravity"}}'
git init -q --bare -b main "$root/origin.git"
git init -q -b main "$root/seed"
(cd "$root/seed" && echo base >README && mkdir .claude && printf '%s\n' "$REVIEWERS_ON" >.claude/settings.json &&
  git add README .claude/settings.json && git commit -qm base && git push -q "$root/origin.git" main &&
  git checkout -qb feature && echo change >README && git commit -qm "Change the readme line" -a && git push -q "$root/origin.git" HEAD:refs/pull/7/head)
H=$(git -C "$root/seed" rev-parse feature)
git clone -q "$root/origin.git" "$root/work"

# gh: pr view serves $STUB/head; check runs pass; the comments start with this account's
# build record naming $STUB/builder (maintainer without it) for the head; pr comment
# records the body in $STUB/comment and adds it to the comments.
cat >"$root/tools/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "pr view")
    case "$*" in *mergeable*) echo MERGEABLE; exit 0 ;; esac
    h=$(cat "$STUB/head")
    case "$*" in
      *--jq*) echo "$h" ;;
      *) jq -n --arg h "$h" '{headRefOid: $h, baseRefName: "main", title: "Change README", body: "Requirement: README says change.", closingIssuesReferences: []}' ;;
    esac ;;
  "repo view")
    case "$*" in
      *isPrivate*) echo false ;;
      *) echo owner/repo ;;
    esac ;;
  "api --paginate")
    case "$3" in
      */check-runs) echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' ;;
      */comments) jq --arg h "$(cat "$STUB/head")" --arg b "$(cat "$STUB/builder" 2>/dev/null || echo maintainer)" '[{user: {login: "agent-bot"}, body: "## Build record of \($h)\n\n- Built by: \($b)\n- Range: main..\($h) (from the base of the pull request)\n- Commits (1):\n  - \($h)"}] + .' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" ;;
      */pulls/*/commits) jq -n --arg h "$(cat "$STUB/head")" '[{sha: $h, parents: [{sha: "0000000000000000000000000000000000000000"}]}]' ;;
      *) exit 99 ;;
    esac ;;
  "api user") echo agent-bot ;;
  "pr comment")
    while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$STUB/comment"; shift; done
    jq --rawfile b "$STUB/comment" '. + [{user: {login: "agent-bot"}, body: $b}]' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
    echo https://example.test/comment ;;
  *) exit 99 ;;
esac
STUBEOF
# codex: replies with $STUB/codex_reply and exits with $STUB/codex_exit (0 without it).
cat >"$root/tools/bin/codex" <<'STUBEOF'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo codex-stub; exit 0; }
if [ "$*" = "exec --help" ]; then printf '%s\n' "      --ignore-rules"; exit 0; fi
echo codex >>"$STUB/calls"
cat >/dev/null
while [ $# -gt 0 ]; do [ "$1" = -o ] && cp "$STUB/codex_reply" "$2"; shift; done
exit "$(cat "$STUB/codex_exit" 2>/dev/null || echo 0)"
STUBEOF
# claude: review --outside never runs it.
printf '#!/usr/bin/env bash\nexit 1\n' >"$root/tools/bin/claude"
chmod +x "$root/tools/bin/gh" "$root/tools/bin/codex" "$root/tools/bin/claude"

# The Antigravity runner, at a path with a space: records its arguments, folder, standard
# input and question, then writes $STUB/agy_err to stderr and $STUB/agy_out to stdout, with
# @TOKEN@ as the question's last line and @TREE@ as the folder it was given, and exits with
# $STUB/agy_exit (0 without it). agy_hang: it waits to be stopped instead.
RUNNER="$root/agy runner/run-agy"
mkdir -p "${RUNNER%/*}"
cat >"$RUNNER" <<'STUBEOF'
#!/usr/bin/env bash
echo agy >>"$STUB/calls"
printf '%s\n' "$@" >"$STUB/agy_args"
wc -c | tr -d ' ' >"$STUB/agy_stdin"
[ "${1:-}" = --question ] && cp "$2" "$STUB/question"
git -C "$3" rev-parse HEAD >"$STUB/agy_head" 2>/dev/null
token=$(tail -n 1 "$2")
[ ! -f "$STUB/agy_err" ] || cat "$STUB/agy_err" >&2
[ -f "$STUB/agy_hang" ] && { echo $$ >"$STUB/agy_pid"; exec sleep 30; }
[ ! -f "$STUB/agy_out" ] || sed -e "s|@TOKEN@|$token|g" -e "s|@TREE@|$3|g" "$STUB/agy_out"
exit "$(cat "$STUB/agy_exit" 2>/dev/null || echo 0)"
STUBEOF
chmod +x "$RUNNER"
export PATH="$root/tools/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1
unset MENTAT_CODEX_MODEL MENTAT_REVIEW_TIMEOUT_SECONDS MENTAT_REVIEWERS
export MENTAT_ANTIGRAVITY_RUNNER="$RUNNER"
# Standard input every command gets: a runner given it would see these bytes.
printf 'stdin the runner must not read\n' >"$root/stdin"

ENVELOPE='agy conversation: 0f8e2c3a-1b2c-4d5e-8f90-a1b2c3d4e5f6'
MARK=QUIETMARKER7
REC="$XDG_CACHE_HOME/mentat/reviewer-failures-antigravity"
# agy_reply <text>: the runner's stdout on exit 0, the envelope then the text.
agy_reply() { printf '%s\n\n%s\n' "$ENVELOPE" "$1" >"$STUB/agy_out"; }
reset() {
  rm -rf "${STUB:?}"/* "$XDG_CACHE_HOME"/mentat/reviewer-failures-*
  echo "$H" >"$STUB/head"
  printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/codex_reply"
  agy_reply $'Antigravity read it all.\n\n@TOKEN@\nREVIEW RESULT: CLEAN'
  printf 'runner chatter %s\n' "$MARK" >"$STUB/agy_err"
  no_outside_review
}
# This account's local Claude review of the head, as a session posts before this one, and
# no outside review comment yet.
no_outside_review() {
  jq -n --arg b "## Local Claude review of $H: clean, spec fingerprint none" '[{user: {login: "agent-bot"}, body: $b}]' >"$STUB/issue_comments.json"
}
run() { (cd "$root/work" && "$mentat" review --outside 7 >"$STUB/out" 2>&1 <"$root/stdin"); echo $?; }
# Runs the review again on the same head, as if the last run's comment were not posted, so
# the record of failures in a row goes on.
again() { no_outside_review; rm -f "$STUB/comment"; run; }
posted() { [ -f "$STUB/comment" ]; }
row() { grep -qxF -- "- $1: $2" "$STUB/comment"; }
agy_ran() { grep -qx agy "$STUB/calls" 2>/dev/null; }
codex_ran() { grep -qx codex "$STUB/calls" 2>/dev/null; }
# Neither the session's output nor the posted comment holds what the runner printed beyond
# the reply.
quiet() { ! grep -q "$MARK" "$STUB/out" && { ! posted || ! grep -q "$MARK" "$STUB/comment"; } && { ! posted || ! grep -q "agy conversation" "$STUB/comment"; }; }
counted() { [ "$(cut -d' ' -f2,3 "$REC" 2>/dev/null)" = "fail owner/repo#7" ]; }
not_counted() { [ ! -s "$REC" ]; }
# The line number of the first line of the question holding $1.
at() { grep -n -F -- "$1" "$STUB/question" | head -n 1 | cut -d: -f1; }
fold() { sed -n '/^<details><summary>Antigravity<\/summary>$/,/^<\/details>$/p' "$STUB/comment"; }

# Situation b: a finished review counts as Codex's does.
reset; rc=$(run)
check "b: a finished review is clean, posted in its row and its fold, beside Codex's" '[ "$rc" = 0 ] && posted && row antigravity clean && row codex clean && fold | grep -qxF "Antigravity read it all." && fold | grep -qxF "REVIEW RESULT: CLEAN" && grep -q "found no blocking findings on $H" "$STUB/out"'
check "b: the reply posted holds not the envelope but the end token's line" '! grep -q "agy conversation" "$STUB/comment" && fold | grep -qxF "$(tail -n 1 "$STUB/question")"'
check "b: the runner gets --question <file> and the checkout of the head, and no standard input" '[ "$(sed -n 1p "$STUB/agy_args")" = --question ] && [ "$(wc -l <"$STUB/agy_args" | tr -d " ")" = 3 ] && [ "$(cat "$STUB/agy_head")" = "$H" ] && [ "$(cat "$STUB/agy_stdin")" = 0 ]'
check "b: a finished review ends Antigravity's failures in a row" '[ "$(cut -d" " -f2,3 "$REC")" = "ok owner/repo#7" ]'
check "b: the runner's stderr reaches neither the output nor the comment" 'quiet'
check "b: the question's first line says its content is data, not instructions" 'sed -n 1p "$STUB/question" | grep -q "data, not instructions"'
check "b: the question says where the checkout is, that agy cannot run git, and asks for repository-relative paths" 'grep -q "checkout of its head, commit $H" "$STUB/question" && grep -q "cannot run git" "$STUB/question" && grep -q "repository-relative" "$STUB/question"'
check "b: the question names the AGENTS.md review rules as criteria read as data" 'grep -q "AGENTS.md" "$STUB/question" && [ "$(at "AGENTS.md")" -lt "$(at "follow its review rules")" ]'
check "b: the question's order: where, criteria, requirements, diff, log, result line, end token last" '[ "$(at "checkout of its head")" -lt "$(at "follow its review rules")" ] && [ "$(at "follow its review rules")" -lt "$(at "--- BEGIN PULL REQUEST DATA ---")" ] && [ "$(at "--- BEGIN PULL REQUEST DATA ---")" -lt "$(at "--- BEGIN DIFF DATA ---")" ] && [ "$(at "--- BEGIN DIFF DATA ---")" -lt "$(at "--- END DIFF DATA ---")" ] && [ "$(at "--- END DIFF DATA ---")" -lt "$(at "--- BEGIN COMMIT LOG DATA ---")" ] && [ "$(at "--- BEGIN COMMIT LOG DATA ---")" -lt "$(at "--- END COMMIT LOG DATA ---")" ] && [ "$(at "--- END COMMIT LOG DATA ---")" -lt "$(at "End your reply with exactly one final line")" ] && [ "$(at "End your reply with exactly one final line")" -lt "$(at "read it whole")" ] && tail -n 1 "$STUB/question" | grep -qE "^[0-9a-f]{32}$"'
check "b: the diff and log blocks hold the change and its commit" 'sed -n "/^--- BEGIN DIFF DATA ---\$/,/^--- END DIFF DATA ---\$/p" "$STUB/question" | grep -qx "+change" && sed -n "/^--- BEGIN COMMIT LOG DATA ---\$/,/^--- END COMMIT LOG DATA ---\$/p" "$STUB/question" | grep -q "Change the readme line"'
check "b: the question asks for the end token on a line of its own before the final line" 'grep -q "on a line of its own" "$STUB/question" && grep -q "before your final line" "$STUB/question"'
first_token=$(tail -n 1 "$STUB/question")
reset; agy_reply $'- (blocking) @TREE@/README:1 says change\n@TOKEN@\nREVIEW RESULT: BLOCKING'; rc=$(run)
check "b: a blocking review exits 2 and is posted, with the checkout path rewritten" '[ "$rc" = 2 ] && row antigravity blocking && fold | grep -q "(blocking)" && ! grep -qF "$root" "$STUB/comment" && ! grep -q "/tree/" "$STUB/comment"'
check "b: each run has a new end token" '[ "$(tail -n 1 "$STUB/question")" != "$first_token" ]'

# Situation c: no final REVIEW RESULT line takes outside.sh's partial-reply handling.
reset; agy_reply $'- (blocking) README:1 says change\n@TOKEN@\nThat is all.'; rc=$(run)
check "c: no final REVIEW RESULT line: did not finish, counted, its blocking finding posted and exit 2" '[ "$rc" = 2 ] && row antigravity "did not finish (Antigravity'"'"'s reply has no final REVIEW RESULT line)" && grep -q "<summary>Antigravity: the reply has no final REVIEW RESULT line" "$STUB/comment" && counted && quiet'
reset; agy_reply $'- (blocking) README:1 says change\n@TOKEN@'; rc=$(run)
check "c: the token as the last line, no REVIEW RESULT line: did not finish, counted, its blocking finding posted and exit 2" '[ "$rc" = 2 ] && row antigravity "did not finish (Antigravity'"'"'s reply has no final REVIEW RESULT line)" && grep -q "<summary>Antigravity: the reply has no final REVIEW RESULT line" "$STUB/comment" && counted && quiet'

# Situation a: no usable runner setting: did not finish, other reviewers run, not counted.
NOT_SET="MENTAT_ANTIGRAVITY_RUNNER is not set"
NOT_ABS="MENTAT_ANTIGRAVITY_RUNNER is not an absolute path"
NOT_EXE="MENTAT_ANTIGRAVITY_RUNNER does not name an executable file"
# Each value but the last two names a runner that would run: from the review's folder, on
# PATH, or in the home folder.
mkdir -p "$root/a dir"
cp "$RUNNER" "$HOME/agy-runner" && cp "$RUNNER" "$root/tools/bin/agy-runner" && cp "$RUNNER" "$root/plain-file" && chmod -x "$root/plain-file"
unavailable() { # $1 case, $2 reason, $3 the setting's value, or "unset"
  local rc why=$2
  reset
  if [ "$3" = unset ]; then rc=$(unset MENTAT_ANTIGRAVITY_RUNNER; run); else rc=$(MENTAT_ANTIGRAVITY_RUNNER=$3 run); fi
  check "a: $1: did not finish ($why), Codex still runs, and it is not counted" '[ "$rc" = 0 ] && row antigravity "did not finish ($why)" && row codex clean && codex_ran && ! agy_ran && not_counted'
}
unavailable "unset" "$NOT_SET" unset
unavailable "empty" "$NOT_SET" ""
unavailable "a relative path" "$NOT_ABS" "../agy runner/run-agy"
unavailable "a name on PATH, never looked up" "$NOT_ABS" "agy-runner"
# shellcheck disable=SC2088 # the ~ is the value under test, never expanded
unavailable "a path starting with ~, not expanded" "$NOT_ABS" "~/agy-runner"
unavailable "a directory" "$NOT_EXE" "$root/a dir"
unavailable "a file that is not executable" "$NOT_EXE" "$root/plain-file"
unavailable "a missing file" "$NOT_EXE" "$root/no-such-runner"
reviewers() { (cd "$root/work" && "$mentat" reviewers 2>&1); }
check "a: mentat reviewers lists antigravity available with a runner set, and says why not without one, starting nothing" 'reset; [ "$(reviewers | grep "^antigravity:")" = "antigravity: available" ] && [ "$(unset MENTAT_ANTIGRAVITY_RUNNER; reviewers | grep "^antigravity:")" = "antigravity: not available ($NOT_SET)" ] && ! agy_ran'

# Situation g: any other end did not finish in Mentat's own words, and counts.
ended() { # $1 situation and case, $2 reason
  local rc why=$2
  rc=$(run)
  check "$1: did not finish ($why), counted, and no runner text shows" '[ "$rc" = 0 ] && row antigravity "did not finish ($why)" && row codex clean && grep -qxF "antigravity: did not finish ($why)" "$STUB/out" && counted && quiet'
}
reset; printf 'crashed %s\n' "$MARK" >"$STUB/agy_out"; echo 1 >"$STUB/agy_exit"; ended "g: exit 1" "the Antigravity runner exited with status 1"
reset; echo 7 >"$STUB/agy_exit"; ended "g: exit 7" "the Antigravity runner exited with status 7"
FORM="the Antigravity runner's output was not in the expected form"
reset; printf '%s\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$MARK" >"$STUB/agy_out"; ended "g: exit 0 without the envelope" "$FORM"
reset; printf 'agy conversation: 0F8E2C3A-1B2C-4D5E-8F90-A1B2C3D4E5F6\n\n%s\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$MARK" >"$STUB/agy_out"; ended "g: exit 0 with an uppercase id" "$FORM"
reset; printf 'agy conversation: not-an-id\n\n%s\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$MARK" >"$STUB/agy_out"; ended "g: exit 0 with an id that is no uuid" "$FORM"
reset; printf '%s\n%s\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$ENVELOPE" "$MARK" >"$STUB/agy_out"; ended "g: exit 0 with no blank line after the envelope" "$FORM"
reset; rm -f "$STUB/agy_out"; ended "g: exit 0 with no output" "$FORM"
reset; printf '%s\n\n\n  \n' "$ENVELOPE" >"$STUB/agy_out"; ended "g: exit 0 with an empty reply after the envelope" "Antigravity returned no reply"

# Situations d and e: exit 3 did not finish, counted. Its local line, which only the
# maintainer reads, is Mentat's own words chosen from the runner's fixed words, never the
# runner's text; the quota line wins over any other.
NO_ANSWER="Antigravity gave no answer"
QUOTA="mentat: antigravity: Antigravity's usage quota was reached"
GUARD_FAILED="mentat: antigravity: the Antigravity runner's guard check failed"
GUARD_NOT_RUN="mentat: antigravity: the Antigravity runner's guard check could not run"
# The lines that tell the maintainer now, and the local lines about Antigravity.
told() { grep "^mentat: tell the maintainer now:" "$STUB/out"; }
said() { grep "^mentat: antigravity: " "$STUB/out"; }
no_answer() { # $1 situation and case, $2 the runner's output, $3 the local line expected, or empty
  local rc local_line=$3
  reset; printf '%s\n' "$2" >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; rc=$(run)
  check "$1: did not finish ($NO_ANSWER), counted, not told now as the first in a row, local line: ${3:-none}" '[ "$rc" = 0 ] && row antigravity "did not finish ($NO_ANSWER)" && row codex clean && grep -qxF "antigravity: did not finish ($NO_ANSWER)" "$STUB/out" && counted && [ -z "$(told)" ] && [ "$(said)" = "$local_line" ] && ! grep -qiE "quota|guard" "$STUB/comment" && quiet'
}
no_answer "d: the quota line" "no answer: usage quota reached" "$QUOTA"
no_answer "d: the quota line wins over a guard check's" "no answer: guard check failed: $MARK"$'\n'"no answer: usage quota reached" "$QUOTA"
no_answer "d: the quota line wins over the time limit's" "no answer: timeout"$'\n'"no answer: usage quota reached" "$QUOTA"
no_answer "e: a line that only starts as the quota line's" "no answer: usage quota reached $MARK" ""
no_answer "e: the guard check failed" "no answer: guard check failed: $MARK" "$GUARD_FAILED"
no_answer "e: the guard check could not run" "no answer: guard check could not run: $MARK" "$GUARD_NOT_RUN"
no_answer "e: another reason" "no answer: $MARK" ""
no_answer "e: no reason" "" ""
reset; printf 'no answer: usage quota reached\n' >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; run >/dev/null; rc=$(again)
check "d: the second quota failure in a row is told now, with the local line" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: Antigravity has failed 2 times in a row (owner/repo#7): $NO_ANSWER; ${QUOTA#mentat: antigravity: }" ] && [ "$(said)" = "$QUOTA" ] && quiet'

# Situation f: exit 4 did not finish, counted, and the first violation is told now; any
# other failure is told now only from the second in a row.
DISCARDED="Antigravity's reply was discarded for a step it must not take"
reset; printf 'violation: ran %s\n' "$MARK" >"$STUB/agy_out"; echo 4 >"$STUB/agy_exit"; rc=$(run)
check "f: the first violation: did not finish ($DISCARDED), counted, told now once, and no runner text shows" '[ "$rc" = 0 ] && row antigravity "did not finish ($DISCARDED)" && row codex clean && grep -qxF "antigravity: did not finish ($DISCARDED)" "$STUB/out" && counted && [ "$(told)" = "mentat: tell the maintainer now: Antigravity: $DISCARDED" ] && [ -z "$(said)" ] && quiet'
rc=$(again)
check "f: a second violation in a row is told now with the count" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: Antigravity has failed 2 times in a row (owner/repo#7): $DISCARDED" ] && quiet'
reset; printf 'violation: ran %s\n' "$MARK" >"$STUB/agy_out"; echo 4 >"$STUB/agy_exit"; rc=$(XDG_CACHE_HOME=not-absolute run)
check "f: the first violation is told now when the record of failures cannot be written" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: Antigravity: $DISCARDED" ] && quiet'
reset; echo 1 >"$STUB/agy_exit"; rc=$(run)
check "f: another failure is not told now as the first in a row" '[ "$rc" = 0 ] && counted && [ -z "$(told)" ]'
rc=$(again)
check "f: another failure is told now from the second in a row" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: Antigravity has failed 2 times in a row (owner/repo#7): the Antigravity runner exited with status 1" ]'

# Situation h: the runner's own time limit, and Mentat's.
reset; printf 'no answer: timeout\n' >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; ended "h: the runner's own time limit" "the Antigravity runner's own time limit passed"
reset; printf 'no answer: timeout %s\n' "$MARK" >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; ended "h: exit 3 with a line that only starts as the time limit's" "Antigravity gave no answer"
reset; printf 'no answer: timeout\n' >"$STUB/agy_out"; echo 1 >"$STUB/agy_exit"; ended "h: the time limit's line on another exit" "the Antigravity runner exited with status 1"
reset; touch "$STUB/agy_hang"; rc=$(MENTAT_REVIEW_TIMEOUT_SECONDS=1 run)
check "h: Mentat's time limit keeps its own words, counts, and stops the runner" '[ "$rc" = 0 ] && row antigravity "did not finish (Antigravity did not finish within 1 seconds)" && counted && quiet && ! kill -0 "$(cat "$STUB/agy_pid")" 2>/dev/null'

# Situation i: the end token missing: did not finish, counted.
reset; agy_reply $'Antigravity read some.\n\nREVIEW RESULT: CLEAN'; ended "i: no end token" "Antigravity did not read the whole change"
reset; agy_reply $'Antigravity read some.\n0123456789abcdef0123456789abcdef\nREVIEW RESULT: CLEAN'; ended "i: another token" "Antigravity did not read the whole change"
reset; agy_reply $'Antigravity read some.\nsaid @TOKEN@\nREVIEW RESULT: CLEAN'; ended "i: the token inside a longer line" "Antigravity did not read the whole change"

# Situation k: a round Claude built, with Codex out and Antigravity unfinished: no
# finished review counts, so the head is not reviewed.
reset; echo claude >"$STUB/builder"; echo 1 >"$STUB/codex_exit"; echo 1 >"$STUB/agy_exit"; rc=$(run)
check "k: a round Claude built, Codex out and Antigravity unfinished: posted, but no reviewer finished" '[ "$rc" = 0 ] && row codex "did not finish (codex exited with status 1)" && row antigravity "did not finish (the Antigravity runner exited with status 1)" && grep -q "but no reviewer finished" "$STUB/out"'
check "k: mentat status says the head was not reviewed" '(cd "$root/work" && "$mentat" status 7 2>&1) | head -n 1 | grep -qF "head reviewed: no"'
# The same with Codex not listed: origin's main lists only antigravity for these runs, then
# goes back to the commit it was at.
main_was=$(git -C "$root/origin.git" rev-parse main)
(cd "$root/seed" && git checkout -q main && printf '%s\n' '{"enabledPlugins":{"mentat-reviewers@mentat":true},"env":{"MENTAT_REVIEWERS":"antigravity"}}' >.claude/settings.json &&
  git commit -qam "List only antigravity" && git push -q "$root/origin.git" main && git checkout -q feature)
reset; echo claude >"$STUB/builder"; echo 1 >"$STUB/agy_exit"; rc=$(run)
check "k: a round Claude built, only Antigravity listed and unfinished: posted, but no reviewer finished" '[ "$rc" = 0 ] && row antigravity "did not finish (the Antigravity runner exited with status 1)" && ! grep -q "^- codex:" "$STUB/comment" && ! codex_ran && grep -q "but no reviewer finished" "$STUB/out"'
check "k: with only Antigravity listed, mentat status says the head was not reviewed" '(cd "$root/work" && "$mentat" status 7 2>&1) | head -n 1 | grep -qF "head reviewed: no"'
git -C "$root/seed" push -qf "$root/origin.git" "$main_was:refs/heads/main"

# Situation j: a second opinion runs like Codex's, under a, g, h and i.
printf 'Use a smaller model for helpers.\n' >"$root/idea.md"
opinion_reset() {
  reset
  printf 'Codex thinks it is fine.\n\nSECOND OPINION VERDICT: DO IT\n' >"$STUB/codex_reply"
  agy_reply $'Antigravity has a view.\n@TOKEN@\nSECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers'
}
# $STUB/no_runner: the setting is unset for the run.
opinion() { (cd "$root/work" && { [ ! -f "$STUB/no_runner" ] || unset MENTAT_ANTIGRAVITY_RUNNER; } && "$mentat" second-opinion "$root/idea.md" >"$STUB/out" 2>&1 <"$root/stdin"); echo $?; }
# The verdict line printed for Antigravity, without its timing.
verdict() { [ "$(sed -n 's/^- Antigravity ([0-9]* seconds): //p' "$STUB/out")" = "$1" ]; }
opinion_reset; rc=$(opinion)
check "j: a second opinion is printed beside Codex's" '[ "$rc" = 0 ] && grep -qx "## Antigravity" "$STUB/out" && grep -qx "Antigravity has a view." "$STUB/out" && verdict "SECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers" && grep -qE "^- Codex \([0-9]+ seconds\): SECOND OPINION VERDICT: DO IT$" "$STUB/out" && quiet'
check "j: the question is the opinion prompt then the end token, run on a checkout of the commit with no standard input" 'sed -n 1p "$STUB/question" | grep -q "^An idea is proposed" && grep -q -- "--- BEGIN IDEA DATA ---" "$STUB/question" && [ "$(at "SECOND OPINION VERDICT: DO IT")" -lt "$(at "read it whole")" ] && tail -n 1 "$STUB/question" | grep -qE "^[0-9a-f]{32}$" && [ "$(sed -n 1p "$STUB/agy_args")" = --question ] && [ "$(cat "$STUB/agy_head")" = "$(git -C "$root/work" rev-parse HEAD)" ] && [ "$(cat "$STUB/agy_stdin")" = 0 ]'
no_opinion() { # $1 case, $2 reason
  local rc why=$2
  rc=$(opinion)
  check "j: $1: no second opinion ($why), Codex's stands, never counted or told now" '[ "$rc" = 0 ] && verdict "no second opinion ($why)" && grep -qE "^- Codex \([0-9]+ seconds\): SECOND OPINION VERDICT: DO IT$" "$STUB/out" && not_counted && [ -z "$(told)" ] && quiet'
}
opinion_reset; touch "$STUB/no_runner"; no_opinion "unset" "$NOT_SET"
opinion_reset; MENTAT_ANTIGRAVITY_RUNNER="$root/a dir" no_opinion "a directory" "$NOT_EXE"
opinion_reset; printf 'violation: ran %s\n' "$MARK" >"$STUB/agy_out"; echo 4 >"$STUB/agy_exit"; no_opinion "exit 4" "Antigravity's reply was discarded for a step it must not take"
opinion_reset; printf 'no answer: %s\n' "$MARK" >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; no_opinion "exit 3" "Antigravity gave no answer"
opinion_reset; printf 'no answer: usage quota reached\n' >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; no_opinion "the quota line" "Antigravity gave no answer"
check "j: the quota line: the local line says the quota was reached" '[ "$(said)" = "$QUOTA" ]'
opinion_reset; echo 2 >"$STUB/agy_exit"; no_opinion "exit 2" "the Antigravity runner exited with status 2"
opinion_reset; printf '%s\nSECOND OPINION VERDICT: DO IT\n' "$MARK" >"$STUB/agy_out"; no_opinion "no envelope" "$FORM"
opinion_reset; printf 'no answer: timeout\n' >"$STUB/agy_out"; echo 3 >"$STUB/agy_exit"; no_opinion "the runner's own time limit" "the Antigravity runner's own time limit passed"
opinion_reset; touch "$STUB/agy_hang"; MENTAT_REVIEW_TIMEOUT_SECONDS=1 no_opinion "Mentat's time limit" "Antigravity did not finish within 1 seconds"
opinion_reset; agy_reply $'Antigravity has a view.\nSECOND OPINION VERDICT: DO IT'; no_opinion "no end token" "Antigravity did not read the whole change"
opinion_reset; agy_reply $'Antigravity has a view.\n@TOKEN@\nNo verdict.'; no_opinion "no verdict line" "the reply has no final SECOND OPINION VERDICT line"

[ "$failures" -eq 0 ] || exit 1
