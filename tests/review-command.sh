#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for an outside reviewer run through its command (the reviewers module's
# lib/command.sh), through `mentat review --outside`, `mentat second-opinion` and `mentat
# reviewers`, with the list and each command in ~/.config/mentat/config.json, using a real git
# origin, a stub gh, a stub codex and stub commands this test writes for the invented reviewers
# rook and wren-2. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
# A temporary home: the settings file, and the publish check reads the home path and the word
# list from it.
export HOME="$root/home"
export TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
mkdir -p "$STUB" "$root/tools/bin" "$HOME/.config/mentat" "$TMPDIR"
failures=0
check() { if eval "$2"; then printf 'PASS: command %s\n' "$1"; else printf 'FAIL: command %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# An origin with main and pull request 7, whose head changes README. Main commits no list.
git init -q --bare -b main "$root/origin.git"
git init -q -b main "$root/seed"
(cd "$root/seed" && echo base >README && git add README && git commit -qm base && git push -q "$root/origin.git" main &&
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
  "pr comment" | "api --method")
    id=""; while [ $# -gt 0 ]; do case "$1" in --body-file) f=$2 ;; body=@*) f=${1#body=@} ;; repos/*/comments/*) id=${1##*/} ;; esac; shift; done
    # $STUB/comment: the review, the entry the Mentat comment shows first, its sections folded again.
    awk '/^<!-- mentat entry [0-9]+( [0-9T:-]+Z)? -->$/ && !s { s = 1; next } s && /^<details><summary>History \(/ { exit } s { sub(/^<details open>/, "<details>"); a[n++] = $0 } END { while (n > 0 && a[n - 1] == "") n--; for (i = 0; i < n; i++) print a[i] }' "$f" >"$STUB/comment"
    jq --rawfile b "$f" --arg id "$id" 'if $id == "" then . + [{id: (length + 1), user: {login: "agent-bot"}, body: $b}] else map(if .id == ($id | tonumber) then .body = $b else . end) end' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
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

# The commands, at a path with a space, one per reviewer: each records its arguments, folder,
# standard input and question, then writes $STUB/<name>_err to stderr and $STUB/<name>_out to
# stdout, with @TOKEN@ as the question's last line and @TREE@ as the folder it was given, and
# exits with $STUB/<name>_exit (0 without it). <name>_hang: it waits to be stopped instead.
CMDS="$root/review commands"
mkdir -p "$CMDS"
for n in rook wren-2; do
  printf '#!/usr/bin/env bash\nn=%s\n' "$n" >"$CMDS/run-$n"
  cat >>"$CMDS/run-$n" <<'STUBEOF'
echo "$n" >>"$STUB/calls"
printf '%s\n' "$@" >"$STUB/${n}_args"
wc -c | tr -d ' ' >"$STUB/${n}_stdin"
[ "${1:-}" = --question ] && cp "$2" "$STUB/${n}_question"
git -C "$3" rev-parse HEAD >"$STUB/${n}_head" 2>/dev/null
token=$(tail -n 1 "$2")
[ ! -f "$STUB/${n}_err" ] || cat "$STUB/${n}_err" >&2
[ -f "$STUB/${n}_hang" ] && { echo $$ >"$STUB/${n}_pid"; exec sleep 30; }
[ ! -f "$STUB/${n}_out" ] || sed -e "s|@TOKEN@|$token|g" -e "s|@TREE@|$3|g" "$STUB/${n}_out"
exit "$(cat "$STUB/${n}_exit" 2>/dev/null || echo 0)"
STUBEOF
  chmod +x "$CMDS/run-$n"
done
ROOK="$CMDS/run-rook" WREN="$CMDS/run-wren-2"
export PATH="$root/tools/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1
unset MENTAT_CODEX_MODEL MENTAT_REVIEW_TIMEOUT_SECONDS MENTAT_REVIEWERS
# Standard input every command gets: a command given it would see these bytes.
printf 'stdin the command must not read\n' >"$root/stdin"

# config <list as JSON> [<rook's command> [<wren-2's command>]]: the settings file, listing
# those names, with each command given (an empty one left out).
config() {
  jq -n --argjson l "$1" --arg r "${2-$ROOK}" --arg w "${3-$WREN}" \
    '{MENTAT_REVIEWERS: $l} + (if $r == "" then {} else {MENTAT_REVIEWER_ROOK_COMMAND: $r} end) + (if $w == "" then {} else {MENTAT_REVIEWER_WREN_2_COMMAND: $w} end)' >"$HOME/.config/mentat/config.json"
}
HEADER='session: 0f8e2c3a-1b2c-4d5e-8f90-a1b2c3d4e5f6'
MARK=QUIETMARKER7
REC="$XDG_CACHE_HOME/mentat/reviewer-failures-rook"
# reply <text> [<name>]: the command's stdout on exit 0, a header line, a blank line, then the text.
reply() { printf '%s\n\n%s\n' "$HEADER" "$1" >"$STUB/${2:-rook}_out"; }
reset() {
  rm -rf "${STUB:?}"/* "$XDG_CACHE_HOME"/mentat/reviewer-failures-*
  echo "$H" >"$STUB/head"
  config '["codex", "rook"]'
  printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/codex_reply"
  reply $'rook read it all.\n\n@TOKEN@\nREVIEW RESULT: CLEAN'
  reply $'wren-2 read it all.\n@TOKEN@\nREVIEW RESULT: CLEAN' wren-2
  printf 'command chatter %s\n' "$MARK" >"$STUB/rook_err"
  no_outside_review
}
# This account's local Claude review of the head, as a session posts before this one, and
# no outside review comment yet.
no_outside_review() {
  jq -n --arg b "## Local Claude review of $H: clean, spec fingerprint none" '[{user: {login: "agent-bot"}, body: $b}]' >"$STUB/issue_comments.json"
}
# With --all, so every listed reviewer runs beside the others (tests/review-outside.sh checks
# which one runs without it).
run() { (cd "$root/work" && "$mentat" review --outside --all 7 >"$STUB/out" 2>&1 <"$root/stdin"); echo $?; }
# Runs the review again on the same head, as if the last run's comment were not posted, so
# the record of failures in a row goes on.
again() { no_outside_review; rm -f "$STUB/comment"; run; }
posted() { [ -f "$STUB/comment" ]; }
row() { grep -qxF -- "- $1: $2" "$STUB/comment"; }
ran() { grep -qx "${1:-rook}" "$STUB/calls" 2>/dev/null; }
codex_ran() { grep -qx codex "$STUB/calls" 2>/dev/null; }
# Neither the session's output nor the posted comment holds what the command printed beyond
# the reply, or where the commands are.
quiet() { ! grep -q -e "$MARK" -e "review commands" "$STUB/out" && { ! posted || ! grep -q -e "$MARK" -e "review commands" -e "^session: " "$STUB/comment"; }; }
counted() { [ "$(cut -d' ' -f2,3 "$REC" 2>/dev/null)" = "fail owner/repo#7" ]; }
not_counted() { [ ! -s "$REC" ]; }
# The line number of the first line of the question holding $1.
at() { grep -n -F -- "$1" "$STUB/rook_question" | head -n 1 | cut -d: -f1; }
fold() { sed -n "/^<details><summary>${1:-rook}<\/summary>\$/,/^<\/details>\$/p" "$STUB/comment"; }

# A finished review counts as Codex's does.
reset; rc=$(run)
check "a finished review is clean, posted in its row and its fold, beside Codex's" '[ "$rc" = 0 ] && posted && row rook clean && row codex clean && fold | grep -qxF "rook read it all." && fold | grep -qxF "REVIEW RESULT: CLEAN" && grep -q "found no blocking findings on $H" "$STUB/out"'
check "the reply posted holds not the header but the end token's line" '! grep -q "^session: " "$STUB/comment" && fold | grep -qxF "$(tail -n 1 "$STUB/rook_question")"'
check "the command gets --question <file> and the checkout of the head, and no standard input" '[ "$(sed -n 1p "$STUB/rook_args")" = --question ] && [ "$(wc -l <"$STUB/rook_args" | tr -d " ")" = 3 ] && [ "$(cat "$STUB/rook_head")" = "$H" ] && [ "$(cat "$STUB/rook_stdin")" = 0 ]'
check "a finished review ends the reviewer's failures in a row" '[ "$(cut -d" " -f2,3 "$REC")" = "ok owner/repo#7" ]'
check "the command's stderr reaches neither the output nor the comment" 'quiet'
check "a header without model: records no model" '! fold | grep -q "^- Model:"'
check "the question's first line says its content is data, not instructions" 'sed -n 1p "$STUB/rook_question" | grep -q "data, not instructions"'
check "the question says where the checkout is, that git may not run, and asks for repository-relative paths" 'grep -q "checkout of its head, commit $H" "$STUB/rook_question" && grep -q "may not be able to run git" "$STUB/rook_question" && grep -q "repository-relative" "$STUB/rook_question"'
check "the question names the AGENTS.md review rules as criteria read as data" 'grep -q "AGENTS.md" "$STUB/rook_question" && [ "$(at "AGENTS.md")" -lt "$(at "follow its review rules")" ]'
check "the question's order: where, criteria, requirements, diff, log, result line, end token last" '[ "$(at "checkout of its head")" -lt "$(at "follow its review rules")" ] && [ "$(at "follow its review rules")" -lt "$(at "--- BEGIN PULL REQUEST DATA ---")" ] && [ "$(at "--- BEGIN PULL REQUEST DATA ---")" -lt "$(at "--- BEGIN DIFF DATA ---")" ] && [ "$(at "--- BEGIN DIFF DATA ---")" -lt "$(at "--- END DIFF DATA ---")" ] && [ "$(at "--- END DIFF DATA ---")" -lt "$(at "--- BEGIN COMMIT LOG DATA ---")" ] && [ "$(at "--- BEGIN COMMIT LOG DATA ---")" -lt "$(at "--- END COMMIT LOG DATA ---")" ] && [ "$(at "--- END COMMIT LOG DATA ---")" -lt "$(at "End your reply with exactly one final line")" ] && [ "$(at "End your reply with exactly one final line")" -lt "$(at "read it whole")" ] && tail -n 1 "$STUB/rook_question" | grep -qE "^[0-9a-f]{32}$"'
check "the diff and log blocks hold the change and its commit" 'sed -n "/^--- BEGIN DIFF DATA ---\$/,/^--- END DIFF DATA ---\$/p" "$STUB/rook_question" | grep -qx "+change" && sed -n "/^--- BEGIN COMMIT LOG DATA ---\$/,/^--- END COMMIT LOG DATA ---\$/p" "$STUB/rook_question" | grep -q "Change the readme line"'
check "the question asks for the end token on a line of its own before the final line" 'grep -q "on a line of its own" "$STUB/rook_question" && grep -q "before your final line" "$STUB/rook_question"'
first_token=$(tail -n 1 "$STUB/rook_question")
reset; reply $'- (blocking) @TREE@/README:1 says change\n@TOKEN@\nREVIEW RESULT: BLOCKING'; rc=$(run)
check "a blocking review exits 2 and is posted, with the checkout path rewritten" '[ "$rc" = 2 ] && row rook blocking && fold | grep -q "(blocking)" && ! grep -qF "$root" "$STUB/comment" && ! grep -q "/tree/" "$STUB/comment"'
check "each run has a new end token" '[ "$(tail -n 1 "$STUB/rook_question")" != "$first_token" ]'

# Situation a: two reviewers listed, both work, neither built the head: both review, each
# through its own command.
reset; config '["rook", "wren-2"]'; rc=$(run)
check "a: two listed reviewers, both through their commands: both review, one comment with a row each" '[ "$rc" = 0 ] && row rook clean && row "wren-2" clean && ! grep -q "^- codex:" "$STUB/comment" && ! codex_ran && ran rook && ran wren-2 && grep -qF "reviewers rook, wren-2" "$STUB/comment" && fold "wren-2" | grep -qxF "wren-2 read it all."'

# Situation g: a command that prints a model: header has it recorded; only the first, only in
# the header, and only model-name characters.
reset; printf '%s\nmodel: invented-model-2.1\nmodel: second-model\n\nrook read it.\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$HEADER" >"$STUB/rook_out"; rc=$(run)
check "g: a model: header is recorded in the reviewer's fold, the first one only" '[ "$rc" = 0 ] && fold | grep -qxF -- "- Model: invented-model-2.1" && ! grep -q "second-model" "$STUB/comment"'
reset; printf 'model: invented-model;$(x) extra%s\n\nrook read it.\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$(printf 'z%.0s' {1..80})" >"$STUB/rook_out"; rc=$(run)
check "g: a model: header alone, with other characters, keeps only model-name characters, at most 64" '[ "$rc" = 0 ] && [ "$(fold | sed -n "s/^- Model: //p")" = "$(printf "invented-modelxextra%s" "$(printf "z%.0s" {1..44})")" ]'
reset; printf 'model: vendor-model-4@20250514\n\nrook read it.\n@TOKEN@\nREVIEW RESULT: CLEAN\n' >"$STUB/rook_out"; rc=$(run)
check "g: a model id with @ in it is recorded whole" '[ "$rc" = 0 ] && fold | grep -qxF -- "- Model: vendor-model-4@20250514"'
reset; printf '\nrook read it.\n@TOKEN@\nREVIEW RESULT: CLEAN\n' >"$STUB/rook_out"; rc=$(run)
check "g: output with no header lines records no model, and says nothing of it" '[ "$rc" = 0 ] && row rook clean && ! fold | grep -q "^- Model:" && ! grep -q "line count" "$STUB/out"'
reset; reply $'model: in-the-reply\n@TOKEN@\nREVIEW RESULT: CLEAN'; rc=$(run)
check "g: a model: line after the blank line is the reply, not a header" '[ "$rc" = 0 ] && ! fold | grep -q "^- Model:" && fold | grep -qxF "model: in-the-reply"'

# Situation c: no final REVIEW RESULT line takes outside.sh's partial-reply handling.
reset; reply $'- (blocking) README:1 says change\n@TOKEN@\nThat is all.'; rc=$(run)
check "no final REVIEW RESULT line: did not finish, counted, its blocking finding posted and exit 2" '[ "$rc" = 2 ] && row rook "did not finish (rook'"'"'s reply has no final REVIEW RESULT line)" && grep -q "<summary>rook: the reply has no final REVIEW RESULT line" "$STUB/comment" && counted && quiet'

# Situation b: no usable command: did not finish naming the key, never the path; other
# reviewers run; not counted.
NOT_SET="MENTAT_REVIEWER_ROOK_COMMAND is not set in ~/.config/mentat/config.json"
NOT_EXE="MENTAT_REVIEWER_ROOK_COMMAND does not name an executable file"
mkdir -p "$root/review commands/a dir"
cp "$ROOK" "$root/review commands/plain-file" && chmod -x "$root/review commands/plain-file"
unavailable() { # $1 case, $2 reason, $3 the command, or "" for none
  local rc why=$2
  reset; config '["codex", "rook"]' "$3"; rc=$(run)
  check "b: $1: did not finish ($why), naming the key and never the path, Codex still runs, and it is not counted" '[ "$rc" = 0 ] && row rook "did not finish ($why)" && row codex clean && codex_ran && ! ran && not_counted && quiet'
}
unavailable "no command" "$NOT_SET" ""
unavailable "a directory" "$NOT_EXE" "$root/review commands/a dir"
unavailable "a file that is not executable" "$NOT_EXE" "$root/review commands/plain-file"
unavailable "a missing file" "$NOT_EXE" "$root/review commands/no-such-command"
reset; rc=$(MENTAT_REVIEWER_ROOK_COMMAND=$ROOK; export MENTAT_REVIEWER_ROOK_COMMAND; config '["codex", "rook"]' ""; run)
check "b: a command in the process environment is not read, only the settings file's" '[ "$rc" = 0 ] && row rook "did not finish ($NOT_SET)" && ! ran'
reset; config '["codex", "rook"]' "review commands/run-rook"; rc=$(run)
check "b: a relative command refuses the run, naming the key, never the value, nothing run or posted" '[ "$rc" = 1 ] && grep -qF "MENTAT_REVIEWER_ROOK_COMMAND in ~/.config/mentat/config.json is not an absolute path" "$STUB/out" && ! posted && ! ran && ! codex_ran && ! grep -qF "review commands" "$STUB/out"'
reset; jq -n --arg r "$ROOK" '{MENTAT_REVIEWERS: ["codex"], MENTAT_REVIEWER_ROOK_COMMAND: $r, MENTAT_REVIEWER_UNLISTED_9_COMMAND: $r}' >"$HOME/.config/mentat/config.json"; rc=$(run)
check "b: a command key for a name not listed is accepted, and that reviewer does not run" '[ "$rc" = 0 ] && row codex clean && ! grep -q "^- rook:" "$STUB/comment" && ! ran'
reviewers() { (cd "$root/work" && "$mentat" reviewers 2>&1); }
check "b: mentat reviewers lists rook available with its command set, and says why not without one, starting nothing" 'reset; [ "$(reviewers | grep "^rook:")" = "rook: available" ] && config "[\"codex\", \"rook\"]" "" && [ "$(reviewers | grep "^rook:")" = "rook: not available ($NOT_SET)" ] && ! ran'

# Any other end did not finish in Mentat's own words, and counts.
ended() { # $1 case, $2 reason
  local rc why=$2
  rc=$(run)
  check "$1: did not finish ($why), counted, and no command text shows" '[ "$rc" = 0 ] && row rook "did not finish ($why)" && row codex clean && grep -qxF "rook: did not finish ($why)" "$STUB/out" && counted && quiet'
}
reset; printf 'crashed %s\n' "$MARK" >"$STUB/rook_out"; echo 1 >"$STUB/rook_exit"; ended "exit 1" "the rook command exited with status 1"
reset; echo 7 >"$STUB/rook_exit"; ended "exit 7" "the rook command exited with status 7"
FORM="the rook command's output was not in the expected form"
reset; printf '%s\n@TOKEN@\nREVIEW RESULT: CLEAN\n' "$MARK" >"$STUB/rook_out"; ended "exit 0 with no blank line ending the header" "$FORM"
reset; rm -f "$STUB/rook_out"; ended "exit 0 with no output" "$FORM"
reset; printf '%s\n\n\n  \n' "$HEADER" >"$STUB/rook_out"; ended "exit 0 with an empty reply after the header" "rook returned no reply"
reset; printf '\nrook read it.\n@TOKEN@\nREVIEW RESULT: CLEAN\n' >"$STUB/rook_out"; rc=$(run)
check "exit 0 with no header line, only the blank line: the reply counts" '[ "$rc" = 0 ] && row rook clean'

# Exit 3 did not finish, counted. Its local line, which only the maintainer reads, is
# Mentat's own words chosen from the command's fixed words, never its text; the quota line
# wins over any other.
NO_ANSWER="rook gave no answer"
QUOTA="mentat: rook: rook's usage quota was reached"
GUARD_FAILED="mentat: rook: the rook command's guard check failed"
GUARD_NOT_RUN="mentat: rook: the rook command's guard check could not run"
# The lines that tell the maintainer now, and the local lines about rook.
told() { grep "^mentat: tell the maintainer now:" "$STUB/out"; }
said() { grep "^mentat: rook: " "$STUB/out"; }
no_answer() { # $1 case, $2 the command's output, $3 the local line expected, or empty
  local rc local_line=$3
  reset; printf '%s\n' "$2" >"$STUB/rook_out"; echo 3 >"$STUB/rook_exit"; rc=$(run)
  check "exit 3, $1: did not finish ($NO_ANSWER), counted, not told now as the first in a row, local line: ${3:-none}" '[ "$rc" = 0 ] && row rook "did not finish ($NO_ANSWER)" && row codex clean && grep -qxF "rook: did not finish ($NO_ANSWER)" "$STUB/out" && counted && [ -z "$(told)" ] && [ "$(said)" = "$local_line" ] && ! grep -qiE "quota|guard" "$STUB/comment" && quiet'
}
no_answer "the quota line" "no answer: usage quota reached" "$QUOTA"
no_answer "the quota line wins over a guard check's" "no answer: guard check failed: $MARK"$'\n'"no answer: usage quota reached" "$QUOTA"
no_answer "the quota line wins over the time limit's" "no answer: timeout"$'\n'"no answer: usage quota reached" "$QUOTA"
no_answer "a line that only starts as the quota line's" "no answer: usage quota reached $MARK" ""
no_answer "the guard check failed" "no answer: guard check failed: $MARK" "$GUARD_FAILED"
no_answer "the guard check could not run" "no answer: guard check could not run: $MARK" "$GUARD_NOT_RUN"
no_answer "another reason" "no answer: $MARK" ""
no_answer "no reason" "" ""
reset; printf 'no answer: usage quota reached\n' >"$STUB/rook_out"; echo 3 >"$STUB/rook_exit"; run >/dev/null; rc=$(again)
check "the second quota failure in a row is told now, with the local line" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: rook has failed 2 times in a row (owner/repo#7): $NO_ANSWER; ${QUOTA#mentat: rook: }" ] && [ "$(said)" = "$QUOTA" ] && quiet'

# Exit 4 did not finish, counted, and the first violation is told now; any other failure is
# told now only from the second in a row.
DISCARDED="rook's reply was discarded for a step it must not take"
reset; printf 'violation: ran %s\n' "$MARK" >"$STUB/rook_out"; echo 4 >"$STUB/rook_exit"; rc=$(run)
check "the first violation: did not finish ($DISCARDED), counted, told now once, and no command text shows" '[ "$rc" = 0 ] && row rook "did not finish ($DISCARDED)" && row codex clean && grep -qxF "rook: did not finish ($DISCARDED)" "$STUB/out" && counted && [ "$(told)" = "mentat: tell the maintainer now: rook: $DISCARDED" ] && [ -z "$(said)" ] && quiet'
rc=$(again)
check "a second violation in a row is told now with the count" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: rook has failed 2 times in a row (owner/repo#7): $DISCARDED" ] && quiet'
reset; echo 1 >"$STUB/rook_exit"; rc=$(run)
check "another failure is not told now as the first in a row" '[ "$rc" = 0 ] && counted && [ -z "$(told)" ]'
rc=$(again)
check "another failure is told now from the second in a row" '[ "$rc" = 0 ] && [ "$(told)" = "mentat: tell the maintainer now: rook has failed 2 times in a row (owner/repo#7): the rook command exited with status 1" ]'

# The command's own time limit, and Mentat's.
reset; printf 'no answer: timeout\n' >"$STUB/rook_out"; echo 3 >"$STUB/rook_exit"; ended "the command's own time limit" "the rook command's own time limit passed"
reset; printf 'no answer: timeout %s\n' "$MARK" >"$STUB/rook_out"; echo 3 >"$STUB/rook_exit"; ended "exit 3 with a line that only starts as the time limit's" "rook gave no answer"
reset; touch "$STUB/rook_hang"; rc=$(MENTAT_REVIEW_TIMEOUT_SECONDS=1 run)
check "Mentat's time limit keeps its own words, counts, and stops the command" '[ "$rc" = 0 ] && row rook "did not finish (rook did not finish within 1 seconds)" && counted && quiet && ! kill -0 "$(cat "$STUB/rook_pid")" 2>/dev/null'

# The end token missing: did not finish, counted.
reset; reply $'rook read some.\n\nREVIEW RESULT: CLEAN'; ended "no end token" "rook did not read the whole change"
reset; reply $'rook read some.\nsaid @TOKEN@\nREVIEW RESULT: CLEAN'; ended "the token inside a longer line" "rook did not read the whole change"

# Situation k: a builder's name in the build records matches its name in the file: it is not
# eligible, and never runs.
reset; echo rook >"$STUB/builder"; rc=$(run)
check "k: a build record naming rook for the head's round: rook never starts, its row says so, Codex reviews" '[ "$rc" = 0 ] && row rook "builder (built ${H:0:7})" && row codex clean && ! ran'

# A second opinion runs through the same command.
printf 'Use a smaller model for helpers.\n' >"$root/idea.md"
opinion_reset() {
  reset
  printf 'Codex thinks it is fine.\n\nSECOND OPINION VERDICT: DO IT\n' >"$STUB/codex_reply"
  reply $'rook has a view.\n@TOKEN@\nSECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers'
}
opinion() { (cd "$root/work" && "$mentat" second-opinion "$@" "$root/idea.md" >"$STUB/out" 2>&1 <"$root/stdin"); echo $?; }
# The verdict line printed for rook, without its timing.
verdict() { [ "$(sed -n 's/^- rook ([0-9]* seconds): //p' "$STUB/out")" = "$1" ]; }
opinion_reset; rc=$(opinion)
check "a second opinion is printed beside Codex's" '[ "$rc" = 0 ] && grep -qx "## rook" "$STUB/out" && grep -qx "rook has a view." "$STUB/out" && verdict "SECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers" && grep -qE "^- Codex \([0-9]+ seconds\): SECOND OPINION VERDICT: DO IT$" "$STUB/out" && quiet'
check "the question is the opinion prompt then the end token, run on a checkout of the commit with no standard input" 'sed -n 1p "$STUB/rook_question" | grep -q "^An idea is proposed" && grep -q -- "--- BEGIN IDEA DATA ---" "$STUB/rook_question" && tail -n 1 "$STUB/rook_question" | grep -qE "^[0-9a-f]{32}$" && [ "$(sed -n 1p "$STUB/rook_args")" = --question ] && [ "$(cat "$STUB/rook_head")" = "$(git -C "$root/work" rev-parse HEAD)" ] && [ "$(cat "$STUB/rook_stdin")" = 0 ]'
no_opinion() { # $1 case, $2 reason
  local rc why=$2
  rc=$(opinion)
  check "a second opinion, $1: no second opinion ($why), Codex's stands, never counted or told now" '[ "$rc" = 0 ] && verdict "no second opinion ($why)" && grep -qE "^- Codex \([0-9]+ seconds\): SECOND OPINION VERDICT: DO IT$" "$STUB/out" && not_counted && [ -z "$(told)" ] && quiet'
}
opinion_reset; config '["codex", "rook"]' ""; no_opinion "no command" "$NOT_SET"
opinion_reset; printf 'violation: ran %s\n' "$MARK" >"$STUB/rook_out"; echo 4 >"$STUB/rook_exit"; no_opinion "exit 4" "$DISCARDED"
opinion_reset; printf 'no answer: usage quota reached\n' >"$STUB/rook_out"; echo 3 >"$STUB/rook_exit"; no_opinion "the quota line" "rook gave no answer"
opinion_reset; echo 2 >"$STUB/rook_exit"; no_opinion "exit 2" "the rook command exited with status 2"
opinion_reset; reply $'rook has a view.\nSECOND OPINION VERDICT: DO IT'; no_opinion "no end token" "rook did not read the whole change"
opinion_reset; reply $'rook has a view.\n@TOKEN@\nNo verdict.'; no_opinion "no verdict line" "the reply has no final SECOND OPINION VERDICT line"
# --lead takes any valid name: the lead's own reviewer is left out and Claude, through core's
# runner, judges first.
opinion_reset; config '["codex", "rook", "wren-2"]'; rc=$(opinion --lead wren-2)
check "--lead wren-2, a name of the list: its own reviewer is left out, the others give theirs, and Claude is asked" '[ "$rc" = 0 ] && verdict "SECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers" && ! ran wren-2 && grep -qx "## Claude" "$STUB/out"'
opinion_reset; rc=$(opinion --lead other-lead-3)
check "--lead other-lead-3, a valid name in no list: every listed reviewer gives one, and Claude is asked" '[ "$rc" = 0 ] && verdict "SECOND OPINION VERDICT: DO IT DIFFERENTLY - fewer helpers" && grep -qE "^- Codex \([0-9]+ seconds\)" "$STUB/out" && grep -qx "## Claude" "$STUB/out"'
opinion_reset; rc=$(opinion --lead Rook)
check "--lead with a name that is not lowercase letters, digits and hyphens is a usage error, nothing sent" '[ "$rc" = 64 ] && ! ran && ! codex_ran'

[ "$failures" -eq 0 ] || exit 1
