#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat review`, the Claude review,
# using a real git origin, a stub gh and a stub claude. Prints PASS/FAIL per case;
# exits 1 on any FAIL. tests/review-codex.sh covers the Codex adapter through `mentat review --outside`.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
# A temporary home: the publish check reads the home path and the word list from it.
export HOME="$root/home"
# Kept logs and held comments, and the folders the start sweep reads, are the test's own.
export TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
CFG="$HOME/.config/mentat/config.json"
mkdir -p "$STUB" "$root/tools/bin" "$(dirname "$CFG")" "$TMPDIR"
# The stub gh stands for one signed in, as gh records a sign-in, so a failure names no
# mentat-git step (lib/gate-hint.sh).
export GH_CONFIG_DIR="$root/gh"
mkdir -p "$GH_CONFIG_DIR" && printf 'github.com:\n    user: invented-agent\n' >"$GH_CONFIG_DIR/hosts.yml"
failures=0
check() { if eval "$2"; then printf 'PASS: review-local %s\n' "$1"; else printf 'FAIL: review-local %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset MENTAT_REVIEW_MODEL MENTAT_REVIEW_TIMEOUT_SECONDS

# An origin with main and pull request 7, whose head changes README.
git init -q --bare -b main "$root/origin.git"
git init -q -b main "$root/seed"
(cd "$root/seed" && echo base >README && git add README && git commit -qm base && git push -q "$root/origin.git" main &&
  git checkout -qb feature && echo change >README && git commit -qam change && git push -q "$root/origin.git" HEAD:refs/pull/7/head)
H=$(git -C "$root/seed" rev-parse feature)
BASE=$(git -C "$root/seed" rev-parse main)
git clone -q "$root/origin.git" "$root/work"
# A dirty working tree that must not be what gets reviewed.
echo dirty >"$root/work/README"

# gh: pr view serves $STUB/head (moved_head replaces it after the first read);
# its merge state, not a head read, comes from $STUB/mergeable (MERGEABLE when absent,
# mergeable_later from the second read on; fail fails the read);
# check runs come from $STUB/check_runs.json (check_runs_later.json from the second
# read on), and a file named push_on_ci holds a head to switch to when CI is read;
# pr comment records the body, or fails when comment_fails exists, and adds it to
# the comments mentat status reads, as this account's; reading them fails when comments_fail exists.
# The pull request's commits are $STUB/commits.json, else its head alone, after $STUB/base_commit.
cat >"$root/tools/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "pr view")
    case "$*" in
      *mergeable*)
        n=$(($(cat "$STUB/merge_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/merge_reads"
        m=MERGEABLE; [ -f "$STUB/mergeable" ] && m=$(cat "$STUB/mergeable")
        [ "$n" -gt 1 ] && [ -f "$STUB/mergeable_later" ] && m=$(cat "$STUB/mergeable_later")
        [ "$m" != fail ] || exit 1
        echo "$m"; exit 0 ;;
    esac
    n=$(($(cat "$STUB/head_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/head_reads"
    h=$(cat "$STUB/head"); [ "$n" -gt 1 ] && [ -f "$STUB/moved_head" ] && h=$(cat "$STUB/moved_head")
    case "$*" in
      *--jq*) echo "$h" ;;
      *) jq -n --arg h "$h" --argjson c "$(cat "$STUB/closes" 2>/dev/null || echo '[]')" --arg b "$(cat "$STUB/body" 2>/dev/null || echo "Requirement: README says change.")" '{headRefOid: $h, baseRefName: "main", title: "Change README", body: $b, closingIssuesReferences: $c}' ;;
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
        [ -f "$STUB/ci_read_fails" ] && exit 1
        n=$(($(cat "$STUB/ci_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/ci_reads"
        [ -f "$STUB/push_on_ci" ] && cp "$STUB/push_on_ci" "$STUB/head"
        if [ "$n" -ge 2 ] && [ -f "$STUB/check_runs_later.json" ]; then cat "$STUB/check_runs_later.json"; else cat "$STUB/check_runs.json"; fi ;;
      */comments) [ -f "$STUB/comments_fail" ] && exit 1; cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]' ;;
      # The head's commit statuses, none (mentat status reads them).
      */status) echo '{"state": "pending", "statuses": []}' ;;
      */pulls/*/commits) cat "$STUB/commits.json" 2>/dev/null || jq -n --arg h "$(cat "$STUB/head")" --arg b "$(cat "$STUB/base_commit")" '[{sha: $h, parents: [{sha: $b}]}]' ;;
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
# claude: records its arguments, where it ran, whether two variables reached it, what it
# read on stdin and in the folder after --add-dir, and its run in the calls gh records. Then prints Claude's JSON result
# with $STUB/reply as the reply, $STUB/model_ran as the models that ran (comma-separated,
# default claude-opus-4-9), $STUB/subtype and $STUB/denials; or $STUB/raw as it is.
# Exits with $STUB/exit (default 0). Each run adds the model asked for to $STUB/models; a
# model listed in $STUB/nostart does not run: the result reports no model usage, exit 1.
cat >"$root/tools/bin/claude" <<'STUBEOF'
#!/usr/bin/env bash
[ "$*" = --version ] && { echo "2.1.322 (Claude Code)"; exit 0; }
echo claude >>"$STUB/calls"
[ -f "$STUB/push_on_model" ] && cp "$STUB/push_on_model" "$STUB/head"
printf '%s\n' "$@" >"$STUB/args"
cat >"$STUB/prompt"
git rev-parse HEAD >"$STUB/model_head"; cat README >"$STUB/model_readme"
# @TREE@, @TREEP@ and @DATA@ in the reply become the checkout's path as created and
# resolved (macOS: /var and /private/var) and the data folder's.
pwd >"$STUB/tree"; pwd -P >"$STUB/treep"
# With $STUB/block_rewrite, a folder where the path rewrite writes its copy of the reply
# (beside the checkout), so the rewrite fails.
[ -f "$STUB/block_rewrite" ] && mkdir ../review.md.localized
echo "CLAUDE_CODE_PLUGIN_DIRS ${CLAUDE_CODE_PLUGIN_DIRS+set}" >"$STUB/env"
echo "ANTHROPIC_API_KEY ${ANTHROPIC_API_KEY+set}" >>"$STUB/env"
prev=""
for a in "$@"; do
  if [ "$prev" = --add-dir ]; then printf '%s\n' "$a" >"$STUB/data"; cp "$a/diff" "$STUB/seen_diff"; cp "$a/log" "$STUB/seen_log"; fi
  prev=$a
done
model=$(sed -n '/^--model$/{n;p;q;}' "$STUB/args")
printf '%s\n' "$model" >>"$STUB/models"
if grep -qxF -- "$model" "$STUB/nostart" 2>/dev/null; then
  printf '{"type":"result","subtype":"success","is_error":true,"result":"There is an issue with the selected model (%s).","permission_denials":[],"modelUsage":{}}\n' "$model"
  exit 1
fi
[ -f "$STUB/hang" ] && { echo $$ >"$STUB/model_pid"; exec sleep 30; }
rc=$(cat "$STUB/exit" 2>/dev/null || echo 0)
[ -f "$STUB/raw" ] && { cat "$STUB/raw"; exit "$rc"; }
reply=$(sed -e "s|@TREE@|$(pwd)|g" -e "s|@TREEP@|$(pwd -P)|g" -e "s|@DATA@|$(cat "$STUB/data")|g" "$STUB/reply")
jq -n --arg r "$reply" --arg m "$(cat "$STUB/model_ran" 2>/dev/null || echo claude-opus-4-9)" --arg s "$(cat "$STUB/subtype" 2>/dev/null || echo success)" \
  --argjson d "$(cat "$STUB/denials" 2>/dev/null || echo '[]')" \
  '{type: "result", subtype: $s, is_error: false, result: $r, permission_denials: $d, modelUsage: ($m | split(",") | map({key: ., value: {}}) | from_entries)}'
exit "$rc"
STUBEOF
chmod +x "$root/tools/bin/gh" "$root/tools/bin/claude"
# CI waits are short, as in tests/review.sh; a passed check with no finish time returns at once.
export PATH="$root/tools/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1
# nomod: this PATH without any folder holding the reviewers module's mentat-review-outside entry,
# such as a session's own installed module, for the settings file's checks below.
nomod=""
while IFS= read -r -d : d; do [ -x "$d/mentat-review-outside" ] || nomod="$nomod${nomod:+:}$d"; done <<<"$PATH:"

# stub_reset clears the stubs' state; reset also clears the record of failures in a row.
stub_reset() {
  rm -f "$STUB"/*
  echo "$H" >"$STUB/head"; echo "$BASE" >"$STUB/base_commit"
  printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/reply"
  echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"success"}]}' >"$STUB/check_runs.json"
}
reset() { stub_reset; rm -f "$XDG_CACHE_HOME"/mentat/reviewer-failures-*; }
run() { (cd "$root/work" && "$mentat" review "${1:-7}" >"$STUB/out" 2>&1); echo $?; }
# with_settings <JSON object> <command>...: runs <command> with the object's keys added to the
# settings file (made when there is none), then puts the file back as it was.
with_settings() {
  local obj=$1 had="" rc=0
  shift
  [ ! -f "$CFG" ] || had=$(cat "$CFG")
  jq -n --argjson a "${had:-null}" --argjson b "$obj" '($a // {}) + $b' >"$CFG"
  "$@" || rc=$?
  if [ -n "$had" ]; then printf '%s\n' "$had" >"$CFG"; else rm -f "$CFG"; fi
  return "$rc"
}
posted() { [ -f "$STUB/comment" ]; }
# The posted review: a heading line, then the bullets and the reply folded; the reply's own
# result line is the last line inside the fold, and nothing follows the fold.
heading() { [ "$(head -n 1 "$STUB/comment")" = "## Local Claude review of $H: $1, spec fingerprint ${2:-none}" ]; }
folded() { sed -n '/^<details><summary>Full review<\/summary>$/,/^<\/details>$/p' "$STUB/comment"; }
# The last non-blank line before the fold closes, in file $1.
last_in_fold() { grep -v '^[[:space:]]*$' "$1" | tail -n 2 | head -n 1; }
fold_shape() { # $1 the final REVIEW RESULT line
  [ "$(sed -n '/^<details><summary>Full review<\/summary>$/{n;s/^$/blank/;p;}' "$STUB/comment")" = blank ] && [ "$(tail -n 1 "$STUB/comment")" = "</details>" ] &&
    [ "$(grep -c '^</details>$' "$STUB/comment")" = 1 ] && [ "$(last_in_fold "$STUB/comment")" = "$1" ] && [ "$(grep -cxF -- "$1" "$STUB/comment")" = 1 ]
}
# The argument after $1 in the stub's arguments, and whether $1 is one of them.
arg() { sed -n "/^$1\$/{n;p;q;}" "$STUB/args"; }
has_arg() { grep -qx -- "$1" "$STUB/args"; }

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

# CI runs first; Claude runs only once CI passes on an unmoved head, and the post only while the head has not moved.
runs() { printf '{"check_runs":[{"name":"test","status":"%s","conclusion":%s}]}\n' "$1" "$2"; }
# The CI reads, the model run and the post, in the order gh and claude saw them.
order() { sed -n -e 's/^claude$/model/p' -e 's#.*/check-runs$#ci#p' -e 's/^pr comment .*/post/p' "$STUB/calls" | uniq | tr '\n' ' '; }
status() { (cd "$root/work" && "$mentat" status 7 2>&1); }
reset; runs in_progress null >"$STUB/check_runs.json"; runs completed '"success"' >"$STUB/check_runs_later.json"; rc=$(run)
check "CI waits to pass before Claude runs, then posts (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(order)" = "ci model post " ] && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "is clean on $H" "$STUB/out" && ! grep -q "not posted" "$STUB/out"'
check "a posted review counts as a reviewed head" 'status | grep "reviewed heads 1 of 3," >/dev/null'
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; runs in_progress null >"$STUB/check_runs.json"; runs completed '"failure"' >"$STUB/check_runs_later.json"; rc=$(run)
check "failing CI exits 4 before launching Claude, posts nothing, prints no unposted review and names the failing check" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && ! grep -q "pr comment" "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- test" "$STUB/out" && ! grep -q "not posted\|not a round\|wrong text" "$STUB/out"'
check "failing CI counts no reviewed head" 'status | grep "reviewed heads 0 of 3," >/dev/null'
reset; printf -- '- (non-blocking) README:1 still running\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; runs queued null >"$STUB/check_runs.json"; rc=$(run)
check "CI still running at the timeout exits 4 before launching Claude and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "CI did not finish on $H within 2 seconds" "$STUB/out" && ! grep -q "not posted\|not a round\|still running" "$STUB/out"'
reset; touch "$STUB/ci_read_fails"; rc=$(run)
check "unreadable CI through timeout exits 1 before launching Claude and posts nothing" '[ "$rc" = 1 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -q "not reviewed: could not read CI on $H" "$STUB/out"'
reset; touch "$STUB/ci_read_fails"; echo 3333333333333333333333333333333333333333 >"$STUB/moved_head"; rc=$(run)
check "a head that moves while CI is unreadable through timeout exits 3, not 1, before launching Claude" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "could not read CI" "$STUB/out"'
reset; runs in_progress null >"$STUB/check_runs.json"; runs completed '"success"' >"$STUB/check_runs_later.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves during the wait for CI exits 3 before launching Claude and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "the head moved from $H" "$STUB/out"'
reset; runs completed '"failure"' >"$STUB/check_runs.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves while CI fails exits 3, not 4, before launching Claude and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "CI did not pass\|not posted" "$STUB/out"'
reset; runs queued null >"$STUB/check_runs.json"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(run)
check "a head that moves while CI never finishes exits 3, not 4, before launching Claude and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
reset; echo 3333333333333333333333333333333333333333 >"$STUB/moved_head"; rc=$(run)
check "a head that moves right after CI passes exits 3 before launching Claude and posts nothing" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls" && [ "$(order)" = "ci " ] && grep -q "the head moved from $H" "$STUB/out"'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(run)
check "no CI check on the head: waits grace, says so, then reviews and posts (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(order)" = "ci model post " ] && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; rc=$(run)
check "CLEAN exits 0 and posts the review" '[ "$rc" = 0 ] && grep -q "is clean on $H: https://example.test/comment" "$STUB/out" && grep -q "^## Local Claude review of $H" "$STUB/comment"'
check "the comment opens with one heading line: the head, clean and the fingerprint" 'heading "clean" none && [ "$(sed -n 2p "$STUB/comment")" = "" ] && [ "$(sed -n 3p "$STUB/comment")" = "<details><summary>Full review</summary>" ]'
check "the bullets and the whole reply are folded, a blank line follows the summary, the reply's result line is last inside the fold, and nothing follows the fold" 'fold_shape "REVIEW RESULT: CLEAN" && folded | grep -qx -- "- Agreed request fingerprint: none" && folded | grep -qx -- "- Claude Code: 2.1.322" && folded | grep -qx -- "---" && [ "$(folded | sed -n "/^---\$/,\$p" | sed "1,2d;\$d")" = "$(cat "$STUB/reply")" ]'
check "the record names the model that ran, from Claude's own report" 'folded | grep -qx -- "- Model: claude-opus-4-9"'
check "Claude runs with --effort high, and the record names high as the effort asked for" '[ "$(arg --effort)" = high ] && [ "$(grep -cx -- "--effort" "$STUB/args")" = 1 ] && folded | grep -qx -- "- Effort asked for: high"'
check "reviews the pull request head, not the dirty checkout" '[ "$(cat "$STUB/model_head")" = "$H" ] && [ "$(cat "$STUB/model_readme")" = change ]'
check "reviews the change from the merge base" 'grep -q "Review the change from $BASE to $H" "$STUB/prompt" && grep -q "Change reviewed: $BASE..$H" "$STUB/comment"'
check "gives Claude the pull request description as data" 'grep -q "Requirement: README says change." "$STUB/prompt" && grep -q "BEGIN PULL REQUEST DATA" "$STUB/prompt"'
check "the prompt takes the intent from the Summary opening sentence, or the template equivalent" 'grep -q "its intent is the opening sentence of its Summary (or of the equivalent section of the repository.s own template)" "$STUB/prompt"'
check "the prompt says the Summary second sentence gives why the change is needed" 'grep -q "the second sentence of that Summary says why the change is needed, not what it does" "$STUB/prompt"'
check "the prompt asks for no summary or account of the review, and with no findings only the asked-for lines, one per limitation, then the result line" 'grep -qF "Give no summary of the change beyond the intent sentence, and no account of how the review was done. " "$STUB/prompt" && grep -qF "With no findings, the reply holds only the lines asked for above (the intent sentence, the line on the request items, and the line on instruction text where it applies), one line per limitation, then the result line." "$STUB/prompt"'
check "the prompt finds the finding lines in the Review details" 'grep -q "description.s Review details hold one line for each finding already fixed or answered" "$STUB/prompt"'
check "the prompt raises an answered finding again only with new evidence or a named error in the answer, and a settled one only after its text changed or with new evidence" 'grep -qF "one listed as answered, only with new evidence the answer did not address or by naming the specific error in the answer (what it got wrong, and where)" "$STUB/prompt" && grep -qF "one listed as settled by the maintainer, only when the text it was about changed since or with new evidence the settlement did not have" "$STUB/prompt"'
check "the prompt finds the hand-check report in the Review details" 'grep -q "description.s Review details report who checked it and what they saw" "$STUB/prompt"'
check "the prompt sets the tighter blocking bar for instruction text" 'grep -qF "directly contradicts another rule or stated requirement, omits a required guardrail or step, or is likely to mislead a normal agent on the common path" "$STUB/prompt" && grep -qF "hypothetical edge-case misreadings and phrasing tweaks are (non-blocking) or skipped" "$STUB/prompt" && ! grep -qF "can be read in a way that makes an agent act wrongly" "$STUB/prompt"'
check "the prompt removes missing-situation-list discovery while keeping listed situations and realistic implementation defects" 'grep -qF "judge behavior in those situations against that list: a listed situation the change handles otherwise is an unmet requirement" "$STUB/prompt" && grep -qF "realistic implementation defects (wrong results, crashes, data loss, security holes)" "$STUB/prompt" && ! grep -qF "a situation with a realistic trigger that the list misses" "$STUB/prompt"'

# How Claude runs: headless, in safe and restricted mode, with read tools only, on the
# review model, in the head's temporary worktree, with the prompt on stdin.
check "runs claude -p in safe mode and restricted mode, with no prompt for permissions and JSON output" 'has_arg -p && has_arg --safe-mode && has_arg --restricted && [ "$(arg --permission-mode)" = dontAsk ] && [ "$(arg --output-format)" = json ]'
check "gives Claude the read tools only, and allows only them" '[ "$(arg --tools)" = "Read,Grep,Glob" ] && [ "$(arg --allowedTools)" = "Read,Grep,Glob" ] && ! grep -qi bash "$STUB/args"'
check "runs on the default review model" '[ "$(arg --model)" = opus ]'
check "runs in the head's temporary worktree, not the caller's checkout" 'tree=$(cat "$STUB/tree") && [ "$tree" != "$root/work" ] && case "$tree" in "$root/work"/*) false ;; *) true ;; esac && [ "$(git -C "$tree" rev-parse HEAD 2>/dev/null || cat "$STUB/model_head")" = "$H" ] && [ ! -e "$tree" ]'
check "takes the prompt on stdin" 'grep -q "^Review pull request #7. " "$STUB/prompt" && ! grep -qF "Review pull request" "$STUB/args"'
check "the diff and the commit log are files in the folder Claude may also read, outside the worktree, and the prompt names them" 'data=$(cat "$STUB/data") && [ "$(dirname "$data")" = "$(dirname "$(cat "$STUB/tree")")" ] && [ "$data" != "$(cat "$STUB/tree")" ] && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H")" ] && grep -qx "    change" "$STUB/seen_log" && grep -qF "the diff is in $data/diff and its commits are in $data/log" "$STUB/prompt" && ! grep -q "run: git diff" "$STUB/prompt"'
check "the prompt opening says only the checkout and the diff folder can be read, a read elsewhere is refused and fails the review, and a gap there is no reason for INCOMPLETE, which stays for an unreadable material file in the checkout or the diff" 'opening=$(grep "^Review pull request #7. " "$STUB/prompt") && grep -qF "Your file tools can read only this checkout and the folder holding the diff and the commit log" <<<"$opening" && grep -qF "a read anywhere else is refused and fails the whole review, so attempt none" <<<"$opening" && grep -qF "not as a reason for INCOMPLETE, which stays for a material file in this checkout, or the diff, that cannot be read, and not as a guessed finding" <<<"$opening"'
reset; rc=$(CLAUDE_CODE_PLUGIN_DIRS="$root/plugins" ANTHROPIC_API_KEY=stub-key run)
check "an inherited plugin folder does not reach Claude, and the sign-in variable does" '[ "$rc" = 0 ] && grep -qx "CLAUDE_CODE_PLUGIN_DIRS " "$STUB/env" && grep -qx "ANTHROPIC_API_KEY set" "$STUB/env"'
reset; echo claude-sonnet-4-5 >"$STUB/model_ran"; rc=$(with_settings '{"MENTAT_REVIEW_MODEL": "sonnet"}' run)
check "MENTAT_REVIEW_MODEL in the settings file sets the review model" '[ "$rc" = 0 ] && [ "$(arg --model)" = sonnet ] && folded | grep -qx -- "- Model: claude-sonnet-4-5"'
# The review settings are the file's alone: set only in this environment, none has an effect
# (a time limit of 0 there would be refused if it were read).
reset; rc=$(MENTAT_REVIEW_MODEL=sonnet MENTAT_REVIEW_TIMEOUT_SECONDS=0 run)
check "MENTAT_REVIEW_MODEL and MENTAT_REVIEW_TIMEOUT_SECONDS set only in the environment have no effect" '[ "$rc" = 0 ] && posted && [ "$(arg --model)" = opus ]'
reset; rc=$(MENTAT_REVIEW_MODEL=haiku with_settings '{"MENTAT_REVIEW_MODEL": "sonnet"}' run)
check "with MENTAT_REVIEW_MODEL in both, the settings file's sets the review model" '[ "$rc" = 0 ] && [ "$(arg --model)" = sonnet ]'
reset; rc=$(with_settings '{"MENTAT_REVIEW_MODEL": "sonnet"}' run)
check "a model that ran other than the one asked for is recorded with the one asked for" '[ "$rc" = 0 ] && folded | grep -qx -- "- Model: claude-opus-4-9 (asked for sonnet)"'
reset; echo "claude-opus-4-9,claude-haiku-4-5" >"$STUB/model_ran"; rc=$(run)
check "every model that ran is named" '[ "$rc" = 0 ] && folded | grep -qx -- "- Model: claude-haiku-4-5, claude-opus-4-9"'

# Fail closed: none of these is a review. Each is not reviewed (exit 1), says why and posts
# nothing.
closed() { # $1 the reason's fragment
  [ "$rc" = 1 ] && ! posted && grep -qF -- "mentat: not reviewed: $1" "$STUB/out"
}
reset; echo 1 >"$STUB/exit"; printf '{"type":"result","subtype":"success","is_error":true,"result":"There is an issue with the selected model (nosuch).\\nmore","permission_denials":[],"modelUsage":{}}\n' >"$STUB/raw"; rc=$(run)
check "a claude that exits non-zero is not reviewed, with its error line and how to set the model" 'closed "claude exited with status 1: There is an issue with the selected model (nosuch).; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" && ! grep -q more "$STUB/out"'
reset; echo 3 >"$STUB/exit"; rc=$(run)
check "a non-zero exit with a full reply is still not reviewed" 'closed "claude exited with status 3: Nothing to flag."'
reset; : >"$STUB/raw"; rc=$(run)
check "empty output is not reviewed" 'closed "Claude returned no output"'
reset; printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/raw"; rc=$(run)
check "output that is not JSON is not reviewed, even with a result line" 'closed "Claude'"'"'s output is not the JSON result it gives with --output-format json"'
reset; printf '{"type":"result","subtype":"success","is_error":false,"result":"REVIEW RESULT: CLEAN"}\n' >"$STUB/raw"; rc=$(run)
check "JSON without the denials and the models that ran is not reviewed" 'closed "Claude'"'"'s output is not the JSON result it gives with --output-format json"'
reset; echo error_max_turns >"$STUB/subtype"; rc=$(run)
check "a run that did not end in success is not reviewed, and says how to set the model" 'closed "Claude'"'"'s run ended with error_max_turns, not success; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)"'
# Such a run, as Claude Code prints it: no result text, and exit 1.
ENDED='{"type":"result","subtype":"error_max_turns","is_error":true,"permission_denials":[],"modelUsage":{"claude-opus-4-9":{}}}'
reset; printf '%s\n' "$ENDED" >"$STUB/raw"; echo 1 >"$STUB/exit"; rc=$(run)
check "a run that ended without success and exited 1 says how it ended" 'closed "claude exited with status 1: the run ended with error_max_turns; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)"'
reset; printf '%s\n' "$ENDED" >"$STUB/raw"; rc=$(run)
check "a run that ended without success and with no result text, exiting 0, says how it ended" 'closed "Claude'"'"'s run ended with error_max_turns, not success"'
reset; printf '{"type":"result","subtype":"success","is_error":true,"result":"Prompt is too long","permission_denials":[],"modelUsage":{"claude-opus-4-9":{}}}\n' >"$STUB/raw"; rc=$(run)
check "a result marked as an error is not reviewed" 'closed "Claude reported an error: Prompt is too long; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)"'
reset; echo '[{"tool_name":"Read","tool_use_id":"t1","tool_input":{"file_path":"/outside/secret"}},{"tool_name":"Read","tool_use_id":"t2","tool_input":{}}]' >"$STUB/denials"; rc=$(run)
check "a denied tool call is not reviewed, naming the tool and not the path" 'closed "Claude was denied 2 tool call(s) (Read), so the review may not have read what it needed" && ! grep -q /outside/secret "$STUB/out"'
reset; printf '{"type":"result","subtype":"success","is_error":false,"result":"REVIEW RESULT: CLEAN","permission_denials":[],"modelUsage":{}}\n' >"$STUB/raw"; rc=$(run)
check "a result that does not say which model ran is not reviewed" 'closed "Claude'"'"'s output does not say which model ran"'
reset; touch "$STUB/hang"; took=$SECONDS; rc=$(with_settings '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 1}' run); took=$((SECONDS - took))
check "a run past the time limit in the settings file is not reviewed" 'closed "Claude did not finish within 1 seconds"'
check "a run past the time limit has its model stopped" '! kill -0 "$(cat "$STUB/model_pid")" 2>/dev/null'
# 25 stays under the stub's 30-second hang (exec sleep 30), so a limit that never fires still fails it.
check "a run past the time limit ends in under 25 seconds" '[ "$took" -lt 25 ]'

# Retired MENTAT_FIRST_REVIEW_MODEL and MENTAT_REVIEW_ROUNDS are ignored silently.
reset; rc=$(MENTAT_FIRST_REVIEW_MODEL=fable MENTAT_REVIEW_ROUNDS=abc run)
check "retired MENTAT_FIRST_REVIEW_MODEL and MENTAT_REVIEW_ROUNDS are ignored silently" '[ "$rc" = 0 ] && [ "$(arg --model)" = opus ] && folded | grep -qx -- "- Model: claude-opus-4-9"'

# Fixed 3-head review budget and same-head duplicate cap: refused (exit 7) once the
# repository is known: no model runs, no CI is read, nothing is posted.
mine() { jq --arg b "$1" '. + [{user: {login: "agent-bot"}, body: $b}]' <<<"$(cat "$STUB/issue_comments.json" 2>/dev/null || echo '[]')" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"; }
SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
SHA3=3333333333333333333333333333333333333333
SHA4=4444444444444444444444444444444444444444
refused_budget() { # $1 the whole output
  [ "$rc" = 7 ] && ! posted && ! grep -q '^pr comment' "$STUB/calls" && ! grep -qx claude "$STUB/calls" && ! grep -q check-runs "$STUB/calls" &&
    [ "$(cat "$STUB/out")" = "$1" ]
}
budget_line() { folded | sed -n '/^- Agreed request fingerprint: /{n;p;q;}'; }
reset; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"; rc=$(run)
check "budget: with 2 prior distinct reviewed heads, a third head runs and posts, and its record names the 3-head budget" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls" && [ "$(budget_line)" = "- Review budget: 3 reviewed heads" ] && heading "clean" none'
check "status then prints 3 of 3 reviewed heads" 'status | grep "reviewed heads 3 of 3," >/dev/null'
reset; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA3: blocking, spec fingerprint none"; rc=$(run)
check "budget: with 3 prior distinct reviewed heads, a fourth head is refused (exit 7): no model, no CI read, nothing posted" 'refused_budget "mentat: #7 has used its 3 of 3 reviewed heads"'
# An open pull request from the old round limit may already have more than 3 reviewed heads, in the older headings.
reset; mine "## Local Claude review of $SHA1: findings, spec fingerprint none"; mine "## Local Claude review of $SHA2: no findings, spec fingerprint none"; mine "## Local Claude review of $SHA3: findings, spec fingerprint none"; mine "## Local Claude review of $SHA4: no findings, spec fingerprint none"; rc=$(run)
check "budget: with 4 prior distinct reviewed heads in older headings, the next head is refused (exit 7)" 'refused_budget "mentat: #7 has used its 4 of 3 reviewed heads"'
check "status then prints 4 of 3 reviewed heads" 'status | grep "reviewed heads 4 of 3," >/dev/null'
reset; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"; mine "## Outside review of $SHA3: spec fingerprint none, reviewers alpha

- alpha: blocking"; rc=$(run)
check "budget: an outside review with a finished reviewer counts toward the 3 distinct heads (exit 7)" 'refused_budget "mentat: #7 has used its 3 of 3 reviewed heads"'
reset; mine "## Local Claude review of $H: clean, spec fingerprint none"; rc=$(run)
check "same-head duplicate cap: a second local review of the same head with the same spec fingerprint is refused (exit 7)" 'refused_budget "mentat: #7 already has a completed local review of $H for spec fingerprint none"'
reset; mine "## Local Claude review of $H: clean, spec fingerprint 000000000000"; rc=$(run)
check "same-head spec change: a second local review of the same head with a different spec fingerprint runs" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
rm -f "$STUB/comment" "$STUB/calls"; rc=$(cd "$root/work" && printf 'Spec 3\n' >"$root/s3.md" && "$mentat" review --request "$root/s3.md" 7 >"$STUB/out" 2>&1; echo $?)
check "same-head cap: a third local review of the same head is refused (exit 7) even with a new spec" 'refused_budget "mentat: #7 already has 2 completed local reviews of $H"'
reset; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"; mine "## Local Claude review of $H: clean, spec fingerprint 000000000000"
rc=$(cd "$root/work" && printf 'Spec 4\n' >"$root/s4.md" && "$mentat" review --request "$root/s4.md" 7 >"$STUB/out" 2>&1; echo $?)
check "budget: 2 other reviewed heads and a completed review of the current head: a review with a new spec on that head runs and posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
# An incomplete Local Claude review, an outside review with no finished reviewer, another reviewer's local review and another account's review do not count.
reset; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"
mine "## Local Claude review of $SHA3: incomplete, spec fingerprint none"
mine "## Local Codex review of $SHA4: blocking, spec fingerprint none"
mine "## Outside review of $SHA3: spec fingerprint none, reviewers alpha

- alpha: did not finish (timed out)"
jq --arg b "## Local Claude review of $SHA3: blocking, spec fingerprint none" '. + [{user: {login: "someone-else"}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
rc=$(run)
check "incomplete local review, unfinished outside review, another reviewer's local review, and another account's review do not count toward the 3-head budget" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
reset; touch "$STUB/comments_fail"; rc=$(run)
check "the comments unreadable: not reviewed, naming the review budget; Claude does not run, no CI is read and nothing is posted" 'closed "could not read this account'"'"'s comments on #7, which the review budget needs" && ! grep -qx claude "$STUB/calls" && ! grep -q check-runs "$STUB/calls" && ! grep -q "^pr comment" "$STUB/calls"'
reset; rc=$(run)
check "the comments are read once before the review, and once more to add it to the Mentat comment" '[ "$rc" = 0 ] && [ "$(grep -c "/comments\$" "$STUB/calls")" = 2 ]'

# Without codex installed, the review runs and posts as usual. path_without prints the
# PATH with each folder that holds $1 replaced by a folder of links to all else in it.
path_without() {
  local d f out="" n=0 IFS=:
  for d in $PATH; do
    if [ -e "$d/$1" ]; then
      n=$((n + 1))
      mkdir -p "$root/without-$1/$n"
      for f in "$d"/*; do [ "${f##*/}" = "$1" ] || ln -s "$f" "$root/without-$1/$n/"; done
      d="$root/without-$1/$n"
    fi
    out="${out:+$out:}$d"
  done
  printf '%s' "$out"
}
NOCODEX=$(path_without codex)
reset; rc=$(PATH="$NOCODEX" run)
check "with no codex on the PATH, the review completes and posts its record (exit 0)" '(PATH="$NOCODEX"; ! command -v codex >/dev/null 2>&1) && [ "$rc" = 0 ] && posted && heading "clean" none && grep -q "is clean on $H" "$STUB/out"'
# No claude anywhere on the PATH, the real one included, so the case never runs it.
NOCLAUDE=$(path_without claude)
if (PATH="$NOCLAUDE"; ! command -v claude >/dev/null 2>&1); then
  reset; rc=$(PATH="$NOCLAUDE" run)
  check "with no claude, the review is not reviewed and says claude is not installed" '[ "$rc" = 1 ] && grep -q "not reviewed: claude is not installed" "$STUB/out" && ! posted'
else
  check "with no claude, the review is not reviewed and says claude is not installed (no PATH without claude could be made)" false
fi

# The issues the pull request closes reach Claude as labeled data, ahead of the description.
ref() { printf '{"number":%s,"repository":{"name":"%s","owner":{"login":"%s"}}}' "$3" "$2" "$1"; }
reset; echo "[$(ref owner repo 3)]" >"$STUB/closes"; printf 'Make the README say change\nThe README must say change, nothing else.\n' >"$STUB/issue_owner_repo_3"; rc=$(run)
check "gives Claude the linked issue's request as data" '[ "$rc" = 0 ] && grep -q "BEGIN LINKED ISSUE DATA" "$STUB/prompt" && grep -q "Issue owner/repo#3: Make the README say change" "$STUB/prompt" && grep -q "The README must say change, nothing else." "$STUB/prompt"'
reset; echo "[$(ref other proj 9)]" >"$STUB/closes"; printf 'Fix the other thing\nIn the other repository.\n' >"$STUB/issue_other_proj_9"; printf 'Wrong issue\nSame number, wrong repository.\n' >"$STUB/issue_owner_repo_9"; rc=$(run)
check "reads a linked issue from its own repository" '[ "$rc" = 0 ] && grep -q "Issue other/proj#9: Fix the other thing" "$STUB/prompt" && ! grep -q "Wrong issue" "$STUB/prompt"'
reset; echo "[$(ref owner repo 4)]" >"$STUB/closes"; rc=$(run)
check "a linked issue that cannot be read is not reviewed" '[ "$rc" = 1 ] && grep -q "could not read issue owner/repo#4" "$STUB/out" && [ ! -f "$STUB/prompt" ]'
reset; rc=$(run)
check "no linked issue: no issue block" '[ "$rc" = 0 ] && ! grep -q "BEGIN LINKED ISSUE DATA" "$STUB/prompt"'
check "removes its worktree" '[ "$(git -C "$root/work" worktree list | wc -l | tr -d " ")" = 1 ]'

# A later round's head: with no prior review, Discovery reviews from the merge base;
# with a prior completed Local Claude review on an ancestor with the same merge base and spec,
# Scoped Verification reviews $prev_head..$head with prior blocking review data.
(cd "$root/seed" && echo fix >>README && git commit -qam fix && git push -q "$root/origin.git" HEAD:refs/pull/8/head)
H2=$(git -C "$root/seed" rev-parse HEAD)
reset; echo "$H2" >"$STUB/head"; rc=$(run 8)
check "with no prior review, a later commit is reviewed from the merge base (Discovery)" '[ "$rc" = 0 ] && grep -q "Review the change from $BASE to $H2" "$STUB/prompt" && ! grep -q "from $H " "$STUB/prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ] && grep -q "Change reviewed: $BASE..$H2" "$STUB/comment"'

# Head 2 Scoped Verification (situations l, q, t, o, u, n):
(cd "$root/seed" && git checkout -q "$BASE" && git checkout -qb rebased && printf 'change\nfix\n' >README && git commit -qam rebased && git push -q "$root/origin.git" HEAD:refs/pull/9/head)
H_REBASE=$(git -C "$root/seed" rev-parse rebased)
(cd "$root/seed" && git checkout -q main && echo main2 >MAIN2 && git add MAIN2 && git commit -qm main2 && git push -q "$root/origin.git" main)
MAIN2=$(git -C "$root/seed" rev-parse main)
(cd "$root/seed" && git checkout -q feature && git merge -q --no-edit main && git push -q "$root/origin.git" HEAD:refs/pull/10/head)
H_MERGE=$(git -C "$root/seed" rev-parse feature)

# Situation l + t + q: Head 2 with prior Local Claude blocking + legacy findings + outside blocking on H;
# also includes an earlier clean comment, another account's comment, and a same-head comment (all excluded from prior data).
reset; echo "$H2" >"$STUB/head"
mine "## Local Claude review of $SHA1: clean, spec fingerprint none

should not be in prior blocking data"
mine "## Local Claude review of $H: blocking, spec fingerprint none

- (blocking) README:1 local head1 blocker
REVIEW RESULT: BLOCKING"
mine "## Outside review of $H: spec fingerprint none, reviewers alpha

- alpha: findings

- (blocking) README:1 outside legacy blocker
- (non-blocking) README:1 outside legacy nit"
jq --arg b "## Local Claude review of $H: blocking, spec fingerprint none

- (blocking) README:1 spoofed by other user" '. + [{user: {login: "someone-else"}, body: $b}]' "$STUB/issue_comments.json" >"$STUB/ic.tmp" && mv "$STUB/ic.tmp" "$STUB/issue_comments.json"
mine "## Outside review of $H2: spec fingerprint none, reviewers alpha

- alpha: blocking

- (blocking) README:1 same-head outside blocker"
rc=$(run 8)
check "Head 2 Scoped Verification (situations l, t, q): diffs $H..$H2, includes prior blocking and legacy findings from this account, excludes clean/other-account/same-head, even when main advanced without merging" '[ "$rc" = 0 ] && posted && grep -q "Review the fix diff from $H to $H2" "$STUB/prompt" && grep -q "Do not open new findings on unchanged lines" "$STUB/prompt" && grep -q "only items tied to an unresolved prior blocking finding or broken by the fix diff" "$STUB/prompt" && ! grep -q "only the items in it (what to build, what to leave alone, how it is checked) that the change does not meet" "$STUB/prompt" && grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt" && grep -q "local head1 blocker" "$STUB/prompt" && grep -q "outside legacy blocker" "$STUB/prompt" && ! grep -q "should not be in prior blocking data" "$STUB/prompt" && ! grep -q "spoofed by other user" "$STUB/prompt" && ! grep -q "same-head outside blocker" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$H" "$H2")" ] && grep -q "Change reviewed: $H..$H2" "$STUB/comment"'
check "Scoped Verification drops the Summary-disagreement instruction and flags only prior blocking findings and new blocking defects from the fix diff" '! grep -q "your sentence and the description.s disagree" "$STUB/prompt" && ! grep -q "only a different claim about what the change does is a disagreement" "$STUB/prompt" && grep -q "open no new finding on the description" "$STUB/prompt"'

# Situation c: Outside posted on H, Local Claude did not -> on H2, Local Claude runs Discovery ($BASE..$H2).
reset; echo "$H2" >"$STUB/head"
mine "## Outside review of $H: spec fingerprint none, reviewers alpha

- alpha: blocking

- (blocking) README:1 outside only"
rc=$(run 8)
check "situation c: when only outside reviewed H, Local Claude runs Discovery ($BASE..$H2) on H2" '[ "$rc" = 0 ] && grep -q "Review the change from $BASE to $H2" "$STUB/prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ]'
check "Discovery keeps the Summary-disagreement instruction" 'grep -q "your sentence and the description.s disagree" "$STUB/prompt" && grep -q "only a different claim about what the change does is a disagreement" "$STUB/prompt"'

# Situation u: Head 1 Local Claude was clean (no prior blocking comments) -> Head 2 still runs Scoped Verification without prior blocking block.
reset; echo "$H2" >"$STUB/head"
mine "## Local Claude review of $H: clean, spec fingerprint none

Nothing to flag.
REVIEW RESULT: CLEAN"
rc=$(run 8)
check "situation u: Head 2 after clean Head 1 runs Scoped Verification ($H..$H2) with no prior blocking block" '[ "$rc" = 0 ] && grep -q "Review the fix diff from $H to $H2" "$STUB/prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$H" "$H2")" ]'

# Situation o: Spec fingerprint changed on Head 2 -> Discovery ($BASE..$H2) with no old-spec prior blocking data.
printf 'Spec one\n' >"$root/spec1.md"; FP1=$("$mentat" fingerprint "$root/spec1.md")
printf 'Spec two\n' >"$root/spec2.md"
reset; echo "$H2" >"$STUB/head"
mine "## Local Claude review of $H: blocking, spec fingerprint $FP1

- (blocking) README:1 old spec finding"
rc=$(cd "$root/work" && "$mentat" review --request "$root/spec2.md" 8 >"$STUB/out" 2>&1; echo $?)
check "situation o: spec fingerprint change runs Discovery ($BASE..$H2) with no old-spec prior blocking data" '[ "$rc" = 0 ] && grep -q "Review the change from $BASE to $H2" "$STUB/prompt" && ! grep -q "old spec finding" "$STUB/prompt" && ! grep -q "BEGIN PRIOR BLOCKING REVIEW DATA" "$STUB/prompt"'

# Situation n: Fallbacks (missing prev_head, not an ancestor, merge base moved).
reset; echo "$H2" >"$STUB/head"
mine "## Local Claude review of $SHA1: blocking, spec fingerprint none

- (blocking) README:1 missing commit blocker"
rc=$(run 8)
check "situation n (missing prev_head): falls back to full diff ($BASE..$H2) with prior blocking data and note" '[ "$rc" = 0 ] && grep -q "scoped verification, full-diff fallback" "$STUB/prompt" && grep -q "missing from this checkout" "$STUB/prompt" && grep -q "holds any blocking defect tied to those fixes or introduced by the rebase, squash, or merge from base" "$STUB/prompt" && grep -q "missing commit blocker" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ] && grep -q "Change reviewed: $BASE..$H2" "$STUB/comment"'
check "the full-diff fallback keeps the Summary-disagreement instruction" 'grep -q "your sentence and the description.s disagree" "$STUB/prompt"'

reset; echo "$H_REBASE" >"$STUB/head"
mine "## Local Claude review of $H: blocking, spec fingerprint none

- (blocking) README:1 rebased commit blocker"
rc=$(run 9)
check "situation n (non-ancestor / rebased): falls back to full diff ($BASE..$H_REBASE) with prior blocking data and note" '[ "$rc" = 0 ] && grep -q "scoped verification, full-diff fallback" "$STUB/prompt" && grep -q "not an ancestor" "$STUB/prompt" && grep -q "rebased commit blocker" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H_REBASE")" ]'

reset; echo "$H_MERGE" >"$STUB/head"
mine "## Local Claude review of $H: blocking, spec fingerprint none

- (blocking) README:1 merged base blocker"
rc=$(run 10)
check "situation n (merge base moved): falls back to full diff ($MAIN2..$H_MERGE) with prior blocking data and note" '[ "$rc" = 0 ] && grep -q "scoped verification, full-diff fallback" "$STUB/prompt" && grep -q "merge base with main moved" "$STUB/prompt" && grep -q "merged base blocker" "$STUB/prompt" && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$MAIN2" "$H_MERGE")" ]'

reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; rc=$(run)
check "BLOCKING exits 2 and is posted" '[ "$rc" = 2 ] && grep -q "posted blocking findings on $H" "$STUB/out" && grep -q "(blocking) README:1" "$STUB/comment"'
check "a BLOCKING reply's heading says blocking, and its findings are inside the fold" 'heading blocking none && fold_shape "REVIEW RESULT: BLOCKING" && folded | grep -qx -- "- (blocking) README:1 wrong text"'
reset; printf -- '- (non-blocking) README:1 minor wording\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "NON-BLOCKING ONLY exits 0 and posts with heading non-blocking only" '[ "$rc" = 0 ] && grep -q "found only non-blocking items on $H" "$STUB/out" && heading "non-blocking only" none && fold_shape "REVIEW RESULT: NON-BLOCKING ONLY"'
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "fail-closed promotion: NON-BLOCKING ONLY with a (blocking) line promotes to blocking (exit 2) and notes it" '[ "$rc" = 2 ] && heading blocking none && folded | grep -qx -- "- Note: promoted to blocking because the reply marked a (blocking) finding"'
reset; printf -- '1. **(blocking)** README:1 wrong text\n\nREVIEW RESULT: CLEAN\n' >"$STUB/reply"; rc=$(run)
check "fail-closed promotion: CLEAN with a numbered bold (blocking) line promotes to blocking (exit 2)" '[ "$rc" = 2 ] && heading blocking none && folded | grep -qx -- "- Note: promoted to blocking because the reply marked a (blocking) finding"'
reset; printf 'No (blocking) findings in this diff.\n\nREVIEW RESULT: CLEAN\n' >"$STUB/reply"; rc=$(run)
check "prose mentioning (blocking) does not falsely promote CLEAN" '[ "$rc" = 0 ] && heading clean none && ! grep -q "promoted to blocking" "$STUB/comment"'
reset; printf 'REVIEW RESULT: BLOCKING\n\n- (non-blocking) README:1 minor wording\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "the heading's result comes from the reply's final line only" '[ "$rc" = 0 ] && heading "non-blocking only" none && fold_shape "REVIEW RESULT: NON-BLOCKING ONLY"'

# Claude runs in a temporary checkout and may cite files by its absolute path, as created or
# resolved, or the data folder's. The posted comment holds none, and links the file at the reviewed commit.
REPO_URL="https://github.com/owner/repo/blob/$H"
leaked() { grep -qF "$(cat "$STUB/tree")" "$STUB/comment" || grep -qF "$(cat "$STUB/treep")" "$STUB/comment" || grep -qF "$(dirname "$(cat "$STUB/treep")")" "$STUB/comment" || grep -qF "$(cat "$STUB/data")" "$STUB/comment"; }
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
reset; printf -- '- (non-blocking) the diff at @DATA@/diff:3 adds it\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a mention of the data folder holds no temporary path" '[ "$rc" = 0 ] && ! leaked && grep -qxF -- "- (non-blocking) the diff at diff:3 adds it" "$STUB/comment"'
reset; printf -- '- (non-blocking) see @TREE@-other/z and /Users/other/tree/w\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a path that only starts with the checkout's name, and other absolute paths, are left alone" '[ "$rc" = 0 ] && grep -qxF -- "- (non-blocking) see $(cat "$STUB/tree")-other/z and /Users/other/tree/w" "$STUB/comment"'
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - could not read @TREE@/lib/z.sh\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reason that names the temporary checkout is posted and printed as a repository path" '[ "$rc" = 1 ] && ! leaked && grep -qx "REVIEW RESULT: INCOMPLETE - could not read lib/z.sh" "$STUB/comment" && heading incomplete none && fold_shape "REVIEW RESULT: INCOMPLETE - could not read lib/z.sh" && grep -q "incomplete: could not read lib/z.sh" "$STUB/out" && ! grep -qF "$(cat "$STUB/tree")" "$STUB/out"'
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

# The publish check, on the final comment, right before the post.
held_file() { sed -n 's/.*the maintainer can read it at //p' "$STUB/out"; }
held() { # $1 category, $2 the match: not posted, not reviewed, kept whole, and no message repeats it
  [ "$rc" = 1 ] && ! posted && grep -q "not reviewed: the comment holds $1, so it was not posted" "$STUB/out" &&
    grep -qiF -- "$2" "$(held_file)" && grep -q "^## Local Claude review of $H" "$(held_file)" && [ "$(last_in_fold "$(held_file)")" = "$(tail -n 1 "$STUB/reply")" ] && ! grep -qiF -- "$2" "$STUB/out"
}
printf '{"MENTAT_PRIVATE_WORDS": ["# a comment", "", "StubCodename"]}\n' >"$CFG"
reset; printf -- '- (non-blocking) %s/notes.md\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "a comment with the home path is not posted, exits as not reviewed, is kept, and no message repeats it" 'held "a local path" "$HOME"'
check "a hit looks up the reviewed repository" 'grep -qF "repo view owner/repo --json isPrivate" "$STUB/calls"'
rm -f "$(held_file)"
reset; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a comment with a word from the list, in another case, is the same" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; printf 'Stopped at stubcodename.\n\nREVIEW RESULT: INCOMPLETE - could not read stubcodename\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reason is checked before it is posted or printed" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; touch "$STUB/lookup_fails"; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a failed visibility lookup counts as public" 'held "a configured private name" stubcodename'
rm -f "$(held_file)"
reset; touch "$STUB/private"; printf -- '- (non-blocking) about stubcodename at %s/x\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "a private repository's comment is posted unchanged" '[ "$rc" = 0 ] && grep -qF "about stubcodename at $HOME/x" "$STUB/comment"'
reset; rc=$(run)
check "no hit: posts, with no visibility lookup" '[ "$rc" = 0 ] && posted && ! grep -q isPrivate "$STUB/calls"'
rm "$CFG"
reset; printf -- '- (non-blocking) about stubcodename\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; rc=$(run)
check "a missing word list never blocks" '[ "$rc" = 0 ] && grep -q "about stubcodename" "$STUB/comment"'
reset; printf -- '- (non-blocking) %s/notes.md\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' "$HOME" >"$STUB/reply"; rc=$(run)
check "with a missing word list the home path is still found" 'held "a local path" "$HOME"'
rm -f "$(held_file)"

reset; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run)
check "a reply without a result line is not reviewed and not posted" '[ "$rc" = 1 ] && grep -q "no final REVIEW RESULT line" "$STUB/out" && ! posted'

# A reply that could not read a material file or the diff ends INCOMPLETE: it is posted,
# so the reason is on the pull request, and it is not reviewed.
reset; printf 'I could not read the linked issue.\n\nREVIEW RESULT: INCOMPLETE - the linked issue could not be read\n' >"$STUB/reply"; rc=$(run)
check "an INCOMPLETE reply with a reason is posted and not reviewed (exit 1), with the reason" '[ "$rc" = 1 ] && posted && heading incomplete none && fold_shape "REVIEW RESULT: INCOMPLETE - the linked issue could not be read" && folded | grep -qx "I could not read the linked issue." && grep -q "not reviewed: Claude says the review is incomplete: the linked issue could not be read" "$STUB/out" && ! grep -q "posted blocking findings\|is clean\|found only non-blocking" "$STUB/out"'
for bare in 'REVIEW RESULT: INCOMPLETE' 'REVIEW RESULT: INCOMPLETE -' 'REVIEW RESULT: INCOMPLETE -   '; do
  reset; printf 'Could not finish.\n\n%s\n' "$bare" >"$STUB/reply"; rc=$(run)
  check "an INCOMPLETE line without a reason ('$bare') is no final result line and is not posted" '[ "$rc" = 1 ] && grep -q "no final REVIEW RESULT line" "$STUB/out" && ! posted'
done
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - the diff could not be read\n' >"$STUB/reply"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run)
check "an INCOMPLETE reply whose head moved during review is exit 3 and not posted" '[ "$rc" = 3 ] && [ "$(order)" = "ci model " ] && ! posted'
reset; printf 'Could not finish.\n\nREVIEW RESULT: INCOMPLETE - the diff could not be read\n' >"$STUB/reply"; touch "$STUB/comment_fails"; rc=$(run)
check "an INCOMPLETE reply that cannot be posted is not reviewed" '[ "$rc" = 1 ] && grep -q "could not post the review" "$STUB/out" && ! grep -q "Claude says the review is incomplete" "$STUB/out"'
reset; rc=$(run)
check "the prompt offers the four final lines and defines line-leading severity marks" '[ "$rc" = 0 ] && grep -qx "REVIEW RESULT: CLEAN" "$STUB/prompt" && grep -qx "REVIEW RESULT: NON-BLOCKING ONLY" "$STUB/prompt" && grep -qx "REVIEW RESULT: BLOCKING" "$STUB/prompt" && grep -qx "REVIEW RESULT: INCOMPLETE - <what could not be read>" "$STUB/prompt" && grep -qF "Start each finding line with \"- (blocking)\" or \"- (non-blocking)\"" "$STUB/prompt" && grep -qF "Use CLEAN when there are no findings" "$STUB/prompt"'

reset; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run)
check "a head that moves during the review is not posted (exit 3)" '[ "$rc" = 3 ] && [ "$(order)" = "ci model " ] && ! posted'

reset; echo 4444444444444444444444444444444444444444 >"$STUB/head"; rc=$(run)
check "a head GitHub reports that the fetch does not match is exit 3" '[ "$rc" = 3 ] && [ ! -f "$STUB/prompt" ]'

# A second review fetching main into the same checkout while this one fetches the pull
# request must not change what this one reads: it is not a moved head.
reset; rc=$(race)
check "a fetch of main by another process between this review's fetch and its read is not a moved head (exit 0)" '[ "$rc" = 0 ] && grep -q "is clean on $H" "$STUB/out" && posted && [ -z "$(git -C "$root/work" for-each-ref refs/mentat)" ]'

# The review must not write the checkout's origin/main either: another review may be using it.
stale=$(git -C "$root/work" commit-tree -m stale "$(git -C "$root/work" rev-parse 'HEAD^{tree}')")
git -C "$root/work" update-ref refs/remotes/origin/main "$stale"
reset; rc=$(run)
check "a review leaves the checkout's origin/main alone" '[ "$rc" = 0 ] && [ "$(git -C "$root/work" rev-parse refs/remotes/origin/main)" = "$stale" ]'
git -C "$root/work" update-ref refs/remotes/origin/main "$BASE"

reset; touch "$STUB/comment_fails"; rc=$(run)
check "a failed post is not reviewed" '[ "$rc" = 1 ] && grep -q "could not post the review" "$STUB/out"'

rc=$("$mentat" review 7x >/dev/null 2>&1; echo $?)
check "bad pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'
# The retired second name of the plain review is refused like any unknown option, and runs nothing.
reset; rc=$(cd "$root/work" && "$mentat" review --local 7 >"$STUB/out" 2>&1; echo $?)
check "--local is a usage error (exit 64) that prints the usage line, and Claude does not run, nothing is read or posted" '[ "$rc" = 64 ] && [ "$(cat "$STUB/out")" = "mentat: usage: mentat review [--outside [--all]] [--request <file>] [--require-ci] <pull request number>" ] && [ ! -f "$STUB/prompt" ] && [ ! -f "$STUB/calls" ] && ! posted'

# With no mode flag, mentat review is the Claude review.
reset; rc=$(cd "$root/work" && "$mentat" review 7 >"$STUB/out" 2>&1; echo $?)
check "no mode flag runs the Claude review and posts it (exit 0)" '[ "$rc" = 0 ] && grep -q "is clean on $H: https://example.test/comment" "$STUB/out" && heading clean none && fold_shape "REVIEW RESULT: CLEAN" && [ "$(arg --model)" = opus ]'

# --request <file>: the agreed request, kept apart from the description. Read before CI;
# its text reaches Claude in its own block; the posted comment records its fingerprint.
REQ_TEXT=$'Make the README say change.\nLeave every other file alone.\nChecked by reading README.'
REQ_FP=71fca9a263e9  # shasum -a 256 of REQ_TEXT, first 12 hex characters, computed independently
mkdir -p "$root/req dir"
printf '%s\n' "$REQ_TEXT" >"$root/req dir/agreed request.md"
runq() { (cd "$root/work" && "$mentat" review --request "$1" "${2:-7}" >"$STUB/out" 2>&1); echo $?; }
reset; rc=$(runq "$root/req dir/agreed request.md")
check "--request: the request reaches Claude in its own labeled block, a path with spaces works" '[ "$rc" = 0 ] && sed -n "/^--- BEGIN AGREED REQUEST DATA ---\$/,/^--- END AGREED REQUEST DATA ---\$/p" "$STUB/prompt" | grep -qxF "Leave every other file alone." && grep -qx -- "--- END AGREED REQUEST DATA ---" "$STUB/prompt" && grep -q "BEGIN PULL REQUEST DATA" "$STUB/prompt"'
check "--request: the posted comment records the request fingerprint (first 12 hex of its SHA-256), in the heading and in the fold" 'grep -qx -- "- Agreed request fingerprint: $REQ_FP" "$STUB/comment" && [ "${#REQ_FP}" = 12 ] && heading clean "$REQ_FP" && folded | grep -qx -- "- Agreed request fingerprint: $REQ_FP"'
reset; rc=$(run)
check "no --request: no agreed request block, and the comment says the fingerprint is none" '[ "$rc" = 0 ] && ! grep -q "AGREED REQUEST DATA" "$STUB/prompt" && grep -qx -- "- Agreed request fingerprint: none" "$STUB/comment" && heading clean none && folded | grep -qx -- "- Agreed request fingerprint: none"'
reset; echo "[$(ref owner repo 3)]" >"$STUB/closes"; printf 'Make the README say change\nThe README must say change, nothing else.\n' >"$STUB/issue_owner_repo_3"; rc=$(runq "$root/req dir/agreed request.md")
check "--request with a linked issue: both blocks reach Claude" '[ "$rc" = 0 ] && grep -qx -- "--- BEGIN AGREED REQUEST DATA ---" "$STUB/prompt" && grep -qx -- "--- BEGIN LINKED ISSUE DATA ---" "$STUB/prompt" && grep -q "Issue owner/repo#3: Make the README say change" "$STUB/prompt"'
printf ' \n\t\n\n' >"$root/blank.md"
printf 'x\n' >"$root/locked.md"; chmod 000 "$root/locked.md"
unread() { # $1 description, $2 file, $3 expected fragment of the reason
  rc=$(runq "$2"); frag=$3
  check "--request $1: not reviewed (exit 1) before CI, Claude does not run, nothing is posted" '[ "$rc" = 1 ] && grep -q "not reviewed: .*$frag" "$STUB/out" && [ ! -f "$STUB/prompt" ] && ! posted && ! grep -q "check-runs\|pr view" "$STUB/calls" 2>/dev/null'
}
reset; unread "with a whitespace-only file" "$root/blank.md" "is empty"
reset; unread "with a missing file" "$root/no such file.md" "could not read the agreed request file"
reset; unread "with an unreadable file" "$root/locked.md" "could not read the agreed request file"
reset; unread "with a directory" "$root" "could not read the agreed request file"
reset; unread "with an empty file name (an empty variable)" "" "request file name for #7 is empty"
chmod 600 "$root/locked.md"
# A long request, past a pipe buffer, whose first line is short, is not called empty.
printf 'Long request marker line.\n' >"$root/req dir/long.md"
i=0
while [ "$i" -lt 2000 ]; do
  printf 'filler line number %s for a long agreed request, well past a pipe buffer.\n' "$i"
  i=$((i + 1))
done >>"$root/req dir/long.md"
LONG_FP=$(printf '%s' "$(cat "$root/req dir/long.md")" | shasum -a 256 | cut -c1-12)
reset; rc=$(runq "$root/req dir/long.md")
check "--request with a long file is reviewed, not refused as empty, and records its fingerprint" '[ "$rc" = 0 ] && grep -qF -- "Long request marker line." "$STUB/prompt" && grep -qx -- "- Agreed request fingerprint: $LONG_FP" "$STUB/comment" && heading clean "$LONG_FP"'
# With no mode flag, --request runs the Claude review.
reset; rc=$(cd "$root/work" && "$mentat" review --request "$root/req dir/agreed request.md" 7 >"$STUB/out" 2>&1; echo $?)
check "--request with no mode flag reviews with Claude and records the fingerprint" '[ "$rc" = 0 ] && grep -q "is clean on $H" "$STUB/out" && grep -qx -- "--- BEGIN AGREED REQUEST DATA ---" "$STUB/prompt" && grep -qx -- "- Agreed request fingerprint: $REQ_FP" "$STUB/comment" && heading clean "$REQ_FP"'
rc=$("$mentat" review --request >"$STUB/out" 2>&1; echo $?)
check "--request without a file and a pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'

# --require-ci: a head where no CI check ran is not a pass (exits 4 before launching Claude).
runrc() { (cd "$root/work" && "$mentat" review "$@" >"$STUB/out" 2>&1); echo $?; }
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(runrc --require-ci 7)
check "--require-ci with no CI check on the head exits 4 before launching Claude, says so and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qx "No CI checks ran on $H" "$STUB/out" && ! grep -q "not posted\|not a round\|wrong text" "$STUB/out" && [ "$(order)" = "ci " ]'
check "--require-ci: no CI check on the head counts no reviewed head" 'status | grep "reviewed heads 0 of 3," >/dev/null'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(runrc --require-ci --request "$root/req dir/agreed request.md" 7)
check "--require-ci before --request with no CI exits 4 before launching Claude" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; rc=$(runrc --require-ci --request "$root/req dir/agreed request.md" 7)
check "--require-ci before --request with CI passed posts with fingerprint (exit 0)" '[ "$rc" = 0 ] && posted && grep -q "BEGIN AGREED REQUEST DATA" "$STUB/prompt" && grep -qx -- "- Agreed request fingerprint: $REQ_FP" "$STUB/comment"'
reset; rc=$(runrc --request "$root/req dir/agreed request.md" --require-ci 7)
check "--require-ci after --request, with CI passed, posts as usual (exit 0)" '[ "$rc" = 0 ] && posted && grep -qx -- "- Agreed request fingerprint: $REQ_FP" "$STUB/comment"'
# The options after the number, or on both sides of it, review as they do before it.
reset; rc=$(runrc 7 --request "$root/req dir/agreed request.md" --require-ci)
check "--request and --require-ci after the number review with Claude and post the request's fingerprint, as before it (exit 0)" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls" && heading clean "$REQ_FP" && [ -s "$STUB/merge_reads" ]'
reset; rc=$(runrc --require-ci 7 --request "$root/req dir/agreed request.md")
check "--require-ci before the number and --request after it review with Claude and post the request's fingerprint (exit 0)" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls" && heading clean "$REQ_FP" && [ -s "$STUB/merge_reads" ]'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; rc=$(runrc 7 --require-ci)
check "--require-ci after the number with no CI check on the head exits 4 before launching Claude, as before it" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; rc=$(runrc 7 --request "")
check "--request \"\" after the number is not reviewed (exit 1), as before it, and Claude does not run" '[ "$rc" = 1 ] && grep -q "not reviewed: .*request file name for #7 is empty" "$STUB/out" && [ ! -f "$STUB/prompt" ] && ! posted'
# --require-ci: GitHub runs no pull_request workflow while a pull request conflicts with
# its base branch, so only a mergeable one passes.
conflict="Pull request #7 conflicts with its base branch, so its tests did not run on $H. Resolve the conflict and push."
merge_reads() { cat "$STUB/merge_reads" 2>/dev/null || echo 0; }
reset; printf -- '- (blocking) README:1 wrong text\n\nREVIEW RESULT: BLOCKING\n' >"$STUB/reply"; echo CONFLICTING >"$STUB/mergeable"; rc=$(runrc --require-ci 7)
check "--require-ci with every check passed on a conflicting pull request exits 4 before launching Claude, says it conflicts and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qxF "$conflict" "$STUB/out" && ! grep -q "not posted\|not a round\|wrong text" "$STUB/out" && [ "$(order)" = "ci " ]'
check "--require-ci: a conflicting pull request counts no reviewed head" 'status | grep "reviewed heads 0 of 3," >/dev/null'
reset; echo '{"check_runs":[]}' >"$STUB/check_runs.json"; echo CONFLICTING >"$STUB/mergeable"; rc=$(runrc --require-ci 7)
check "--require-ci with no CI check on a conflicting pull request exits 4 before launching Claude with the conflict as the reason" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qxF "$conflict" "$STUB/out" && ! grep -q "No CI checks ran" "$STUB/out"'
reset; echo UNKNOWN >"$STUB/mergeable"; echo MERGEABLE >"$STUB/mergeable_later"; rc=$(runrc --require-ci 7)
check "--require-ci waits while the merge state is unknown, then reviews and posts once it is mergeable (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(merge_reads)" -ge 2 ] && [ "$(order)" = "ci model post " ]'
reset; printf -- '- (non-blocking) README:1 merge state\n\nREVIEW RESULT: NON-BLOCKING ONLY\n' >"$STUB/reply"; echo UNKNOWN >"$STUB/mergeable"; rc=$(runrc --require-ci 7)
check "--require-ci with the merge state unknown until the timeout exits 4 before launching Claude, says it could not be read and posts nothing" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qxF "The merge state of pull request #7 could not be read within 2 seconds (last read: UNKNOWN)." "$STUB/out" && ! grep -q "CI did not finish\|not posted\|README:1" "$STUB/out"'
reset; echo fail >"$STUB/mergeable"; rc=$(runrc --require-ci 7)
check "--require-ci with a merge state read that fails until the timeout exits 4 before launching Claude the same way" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -qxF "The merge state of pull request #7 could not be read within 2 seconds (last read: failed)." "$STUB/out"'
reset; rc=$(runrc --require-ci 7)
check "--require-ci with every check passed on a mergeable pull request reads its merge state and posts (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(merge_reads)" -ge 1 ]'
reset; echo CONFLICTING >"$STUB/mergeable"; rc=$(run)
check "without --require-ci a conflicting pull request with every check passed posts as before, its merge state not read (exit 0)" '[ "$rc" = 0 ] && posted && [ "$(merge_reads)" = 0 ]'
reset; echo CONFLICTING >"$STUB/mergeable"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(runrc --require-ci 7)
check "--require-ci on a conflicting pull request whose head moved exits 3, not 4, and posts nothing" '[ "$rc" = 3 ] && ! posted && [ "$(merge_reads)" -ge 1 ] && grep -q "the head moved from $H; run mentat review again" "$STUB/out" && ! grep -q "conflicts with its base branch\|not posted" "$STUB/out"'
reset; echo UNKNOWN >"$STUB/mergeable"; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_ci"; rc=$(runrc --require-ci 7)
check "--require-ci with the merge state unknown until the timeout and a head that moved exits 3, not 4, and posts nothing" '[ "$rc" = 3 ] && ! posted && [ "$(merge_reads)" -ge 1 ] && grep -q "the head moved from $H; run mentat review again" "$STUB/out" && ! grep -q "could not be read\|not posted" "$STUB/out"'
for args in "--require-ci --require-ci 7" "--require-ci" "--require-ci 7 8"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$("$mentat" review $args >/dev/null 2>&1; echo $?)
  check "usage error (exit 64) for: review $args" '[ "$rc" = 64 ]'
done

# Interrupts. mentat runs in its own process group with default INT handling (a job this
# script starts in the background ignores INT), and is signalled once the hung model has
# started or the wait for CI has begun. Within seconds nothing of the run is left: no
# process in its group, no model, no worktree.
worktrees() { git -C "$root/work" worktree list | wc -l | tr -d ' '; }
interrupt() { # $1 model or ci, $2 signal, $3 group or pid
  local i
  (
    cd "$root/work" || exit 1
    # A long pause between CI reads, which the signal must not wait out.
    [ "$1" = model ] || export MENTAT_REVIEW_INTERVAL_SECONDS=30 MENTAT_CI_TIMEOUT_SECONDS=120
    exec perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV or die' -- "$mentat" review 7 >"$STUB/out" 2>&1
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
gone_model() { [ "$ready" = yes ] && [ "$before" = 2 ] && [ "$took" -lt 10 ] && ! kill -0 -- "-$ip" 2>/dev/null && { [ ! -f "$STUB/model_pid" ] || ! kill -0 "$(cat "$STUB/model_pid")" 2>/dev/null; } && [ "$(worktrees)" = 1 ] && [ -s "$STUB/tree" ] && [ ! -e "$(cat "$STUB/tree")" ]; }
gone_ci() { [ "$ready" = yes ] && [ "$before" = 1 ] && [ "$took" -lt 10 ] && ! kill -0 -- "-$ip" 2>/dev/null && [ ! -f "$STUB/model_pid" ] && ! grep -qx claude "$STUB/calls" 2>/dev/null && [ "$(worktrees)" = 1 ] && ! posted; }
reset; touch "$STUB/hang"; interrupt model INT group
check "INT to its process group while Claude runs stops Claude and removes the worktree within seconds" 'gone_model'
kill -9 -- "-$ip" 2>/dev/null
reset; runs in_progress null >"$STUB/check_runs.json"; interrupt ci INT group
check "INT to its process group during the wait for CI leaves no process and never launches Claude" 'gone_ci'
kill -9 -- "-$ip" 2>/dev/null
reset; runs in_progress null >"$STUB/check_runs.json"; interrupt ci TERM pid
check "TERM to mentat alone during the wait for CI does not wait out the pause, leaves no process and never launches Claude" 'gone_ci'
kill -9 -- "-$ip" 2>/dev/null

# At start, outside reviewers' run folders older than a day, and kept logs and held
# comments older than seven days, are deleted. Newer ones, other names, symlinks and their
# targets stay.
ago() { touch -h -t "$(date -v-"$1"M +%Y%m%d%H%M.%S)" "$2"; } # $1 minutes ago, $2 path
c="$XDG_CACHE_HOME/mentat" elsewhere="$root/elsewhere"
mkdir -p "$c" "$elsewhere/dir" && echo keep >"$elsewhere/dir/f" && echo keep >"$elsewhere/file"
for d in run-old1 run-old2 run-new runx-old; do mkdir "$c/$d" && echo x >"$c/$d/f"; done
ln -s "$elsewhere/dir" "$c/run-link"
for f in mentat-log.alpha.old mentat-log.beta.old mentat-held-comment.old mentat-log.alpha.new mentat-logs; do echo x >"$TMPDIR/$f"; done
ln -s "$elsewhere/file" "$TMPDIR/mentat-log.link"
for p in run-old1 run-old2; do ago 1445 "$c/$p"; done
ago 1435 "$c/run-new"
for p in "$c/runx-old" "$c/run-link" "$elsewhere/dir"; do ago 2880 "$p"; done
for p in mentat-log.alpha.old mentat-log.beta.old mentat-held-comment.old; do ago 10085 "$TMPDIR/$p"; done
ago 10075 "$TMPDIR/mentat-log.alpha.new"
for p in "$TMPDIR/mentat-logs" "$TMPDIR/mentat-log.link" "$elsewhere/file"; do ago 20160 "$p"; done
reset; rc=$(run)
check "at start, deletes run folders older than a day and kept logs and held comments older than seven days" '[ "$rc" = 0 ] && [ ! -e "$c/run-old1" ] && [ ! -e "$c/run-old2" ] && [ ! -e "$TMPDIR/mentat-log.alpha.old" ] && [ ! -e "$TMPDIR/mentat-log.beta.old" ] && [ ! -e "$TMPDIR/mentat-held-comment.old" ]'
check "at start, keeps ones inside those limits, similar names, and symlinks named like them with their targets" '[ -f "$c/run-new/f" ] && [ -f "$c/runx-old/f" ] && [ -L "$c/run-link" ] && [ "$(cat "$elsewhere/dir/f")" = keep ] && [ -f "$TMPDIR/mentat-log.alpha.new" ] && [ -f "$TMPDIR/mentat-logs" ] && [ -L "$TMPDIR/mentat-log.link" ] && [ "$(cat "$elsewhere/file")" = keep ]'
rm -rf "$c" "$elsewhere" "$TMPDIR"/mentat-*

# Each reviewer keeps its failures in a row on this machine, one line per run that counts,
# in Mentat's cache folder; from the second failure in a row a line tells the maintainer now.
REC="$XDG_CACHE_HOME/mentat/reviewer-failures-claude"
raised() { grep '^mentat: tell the maintainer now:' "$STUB/out"; }
# The record's lines without their timestamps and run tokens, on one line; every line has a timestamp.
recorded() { ! grep -qv '^[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z ' "$REC" && [ "$(cut -d" " -f2,3 "$REC" | tr '\n' ' ')" = "$1" ]; }
fail_run() { stub_reset; echo "${2:-$H}" >"$STUB/head"; echo 3 >"$STUB/exit"; rc=$(run "${1:-7}"); }
NOT_REVIEWED_3="mentat: not reviewed: claude exited with status 3: Nothing to flag.; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)"
reset; fail_run 7
check "a first tool failure is recorded and not raised: exit 1 and the not-reviewed line alone, as before" '[ "$rc" = 1 ] && [ "$(cat "$STUB/out")" = "$NOT_REVIEWED_3" ] && recorded "fail owner/repo#7 "'
fail_run 8 "$H2"
check "a second tool failure in a row, on another pull request, adds one line telling the maintainer now: Claude, the count, both pull requests and the reason without Claude's own text (exit 1)" '[ "$rc" = 1 ] && [ "$(raised | wc -l | tr -d " ")" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7, owner/repo#8): claude exited with status 3; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" ] && grep -qxF "$NOT_REVIEWED_3" "$STUB/out" && recorded "fail owner/repo#7 fail owner/repo#8 "'
fail_run 7
check "a third in a row names each pull request once" '[ "$rc" = 1 ] && raised | grep -qF "Claude has failed 3 times in a row (owner/repo#7, owner/repo#8): "'
stub_reset; rc=$(run 7)
check "a checked reply ends the run of failures" '[ "$rc" = 0 ] && [ -z "$(raised)" ] && [ "$(tail -n 1 "$REC" | cut -d" " -f2,3)" = "ok owner/repo#7" ]'
fail_run 7
check "a tool failure after a checked reply is the first in a row again, and is not raised" '[ "$rc" = 1 ] && [ -z "$(raised)" ]'
stub_reset; printf 'I could not read the diff.\n\nREVIEW RESULT: INCOMPLETE - the diff could not be read\n' >"$STUB/reply"; rc=$(run 7)
check "an INCOMPLETE reply ends the run of failures too (exit 1, not raised)" '[ "$rc" = 1 ] && [ -z "$(raised)" ] && [ "$(tail -n 1 "$REC" | cut -d" " -f2,3)" = "ok owner/repo#7" ]'
fail_run 7
check "a tool failure after an INCOMPLETE reply is not raised" '[ "$rc" = 1 ] && [ -z "$(raised)" ]'
reset; fail_run 7
stub_reset; echo "$H2" >"$STUB/head"; touch "$STUB/block_rewrite"; rc=$(run 8)
check "a checked reply whose paths cannot be rewritten is recorded as ok, then not reviewed (exit 1, not raised)" '[ "$rc" = 1 ] && grep -qx "mentat: not reviewed: could not rewrite the paths in Claude'"'"'s reply" "$STUB/out" && [ -z "$(raised)" ] && recorded "fail owner/repo#7 ok owner/repo#8 "'
fail_run 7
check "a tool failure after a checked reply whose paths could not be rewritten is the first in a row again, and is not raised" '[ "$rc" = 1 ] && [ -z "$(raised)" ] && recorded "fail owner/repo#7 ok owner/repo#8 fail owner/repo#7 "'
lines=$(wc -l <"$REC")
stub_reset; rc=$(cd "$root/work" && "$mentat" review --request "$root/no such request" 7 >"$STUB/out" 2>&1; echo $?)
check "a failure that is not the reviewer's (a request file that cannot be read) changes nothing in the record" '[ "$rc" = 1 ] && [ "$(wc -l <"$REC")" = "$lines" ] && [ -z "$(raised)" ]'
stub_reset; echo 3333333333333333333333333333333333333333 >"$STUB/push_on_model"; rc=$(run 7)
check "a checked reply ends the run even when the head then moves and nothing is posted" '[ "$rc" = 3 ] && [ "$(tail -n 1 "$REC" | cut -d" " -f2,3)" = "ok owner/repo#7" ]'
fail_run 7
stub_reset; printf 'Looks fine to me.\n' >"$STUB/reply"; rc=$(run 7)
check "a reply with no result line is a tool failure, raised as the second in a row" '[ "$rc" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7): Claude'"'"'s reply has no final REVIEW RESULT line" ]'
# The raise line holds no text from Claude's reply; the not-reviewed line keeps it.
CANARY="CANARY-REVIEWER-TEXT-4821"
canary_run() { # $1: exit; $2: raw JSON or empty; the rest: env for the run
  local e=$1 raw=$2; shift 2
  stub_reset; echo "$e" >"$STUB/exit"; printf '%s\n\nREVIEW RESULT: CLEAN\n' "$CANARY" >"$STUB/reply"
  [ -z "$raw" ] || printf '%s\n' "$raw" >"$STUB/raw"
  rc=$(for a in "$@"; do export "${a?}"; done; run 7)
}
reset; canary_run 3 ""; canary_run 3 ""
check "Claude exiting non-zero twice in a row: the raise line leaves out Claude's text, which the not-reviewed line keeps" '[ "$rc" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7): claude exited with status 3; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" ] && grep -qxF "mentat: not reviewed: claude exited with status 3: $CANARY; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" "$STUB/out"'
ERR_JSON='{"type":"result","subtype":"success","is_error":true,"result":"'$CANARY'\nmore","permission_denials":[],"modelUsage":{"claude-opus-4-9":{}}}'
reset; canary_run 0 "$ERR_JSON"; canary_run 0 "$ERR_JSON"
check "Claude reporting an error twice in a row: the raise line leaves out Claude's text, which the not-reviewed line keeps" '[ "$rc" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7): Claude reported an error; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" ] && grep -qxF "mentat: not reviewed: Claude reported an error: $CANARY; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" "$STUB/out"'
SUBTYPE_JSON='{"type":"result","subtype":"'$CANARY'","is_error":false,"result":"REVIEW RESULT: CLEAN","permission_denials":[],"modelUsage":{"claude-opus-4-9":{}}}'
reset; canary_run 0 "$SUBTYPE_JSON"; canary_run 0 "$SUBTYPE_JSON"
check "a run not ending in success twice in a row: the raise line leaves out how Claude says it ended, which the not-reviewed line keeps" '[ "$rc" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7): Claude'"'"'s run did not end in success; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" ] && grep -qxF "mentat: not reviewed: Claude'"'"'s run ended with $CANARY, not success; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now opus)" "$STUB/out"'
DENIED_JSON='{"type":"result","subtype":"success","is_error":false,"result":"REVIEW RESULT: CLEAN","permission_denials":[{"tool_name":"'$CANARY'","tool_use_id":"t1","tool_input":{}}],"modelUsage":{"claude-opus-4-9":{}}}'
reset; canary_run 0 "$DENIED_JSON"; canary_run 0 "$DENIED_JSON"
check "a denied tool call twice in a row: the raise line gives the count without the tool names, which the not-reviewed line keeps" '[ "$rc" = 1 ] && [ "$(raised)" = "mentat: tell the maintainer now: Claude has failed 2 times in a row (owner/repo#7): Claude was denied 1 tool call(s), so the review may not have read what it needed" ] && grep -qxF "mentat: not reviewed: Claude was denied 1 tool call(s) ($CANARY), so the review may not have read what it needed" "$STUB/out"'
# A record that cannot be written changes neither the exit status nor the message.
mkdir -p "$root/badcache" && : >"$root/badcache/mentat"
reset; fail_run 7; rc=$(XDG_CACHE_HOME="$root/badcache" run 7)
check "with a cache folder that cannot be written, a failure exits 1 with the not-reviewed line alone" '[ "$rc" = 1 ] && [ "$(cat "$STUB/out")" = "$NOT_REVIEWED_3" ] && [ -f "$root/badcache/mentat" ] && recorded "fail owner/repo#7 "'
reset; echo 3 >"$STUB/exit"; rc=$(XDG_CACHE_HOME=relative-cache run 7)
check "a cache folder that is not an absolute path is not written, and the failure is reported as before" '[ "$rc" = 1 ] && [ "$(cat "$STUB/out")" = "$NOT_REVIEWED_3" ] && [ ! -e "$root/work/relative-cache" ] && [ ! -e "$REC" ]'
# Runs at the same time each add their own line: one small append each.
reset; (
  # shellcheck source=/dev/null
  . "$(dirname "$mentat")/../lib/shared.sh" || exit 1
  repo=owner/repo
  for i in $(seq 30); do pr=$i reviewer_record claude fail & done
  wait
)
check "30 records written at the same time are all kept, one line each" '[ "$(wc -l <"$REC" | tr -d " ")" = 30 ] && [ "$(cut -d" " -f3 "$REC" | sort -u | wc -l | tr -d " ")" = 30 ]'
# A failure is counted at its own line: another run's line written between this run's
# append and its read does not change this run's count. $1 is that other run's line.
raced() {
  (
    # shellcheck source=/dev/null
    . "$(dirname "$mentat")/../lib/shared.sh" || exit 1
    eval "own_$(declare -f reviewer_record)"
    # shellcheck disable=SC2329 # reviewer_failed calls it
    reviewer_record() { own_reviewer_record "$@" && printf '%s\n' "$other" >>"$REC"; }
    other=$1 repo=owner/repo pr=7
    reviewer_failed claude Claude
    # shellcheck disable=SC2154 # set by reviewer_failed in lib/shared.sh
    printf '%s\n' "$review_raise"
  )
}
reset; mkdir -p "${REC%/*}" && echo "2026-01-01T00:00:00Z fail owner/repo#5 earlier-run" >"$REC"
check "another run's ok line after this run's failure still leaves this run the second in a row" '[ "$(raced "2026-01-01T00:00:02Z ok owner/repo#9 other-run")" = "Claude has failed 2 times in a row (owner/repo#5, owner/repo#7)" ]'
reset; mkdir -p "${REC%/*}" && echo "2026-01-01T00:00:00Z fail owner/repo#5 earlier-run" >"$REC"
check "another run's failure after this run's failure is not counted in this run's raise" '[ "$(raced "2026-01-01T00:00:02Z fail owner/repo#9 other-run")" = "Claude has failed 2 times in a row (owner/repo#5, owner/repo#7)" ]'
reset

# Only agents that did not build the newest changes review them. Claude may review a head
# only when no build record names claude for its round; with outside reviewers listed, a
# commit no record covers leaves it no review. Otherwise it exits 8 after the CI wait and
# the moved-head check, and a spent budget then waits for CI too and exits 8, not 7;
# either runs and posts nothing. listed <list as JSON> sets the home's settings file to
# that list; main_settings <json> sets main's .claude/settings.json on origin; record
# <names> adds this account's build record naming <names> for the head.
listed() { mkdir -p "$HOME/.config/mentat" && printf '{"MENTAT_REVIEWERS": %s}\n' "$1" >"$HOME/.config/mentat/config.json"; }
main_settings() {
  (cd "$root/seed" && git checkout -q main && mkdir -p .claude && printf '%s\n' "$1" >.claude/settings.json &&
    git add .claude/settings.json && git commit -qm settings && git push -q "$root/origin.git" main && git checkout -q -) || exit 1
}
record() { mine "## Build record of $H

- Built by: $1
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H"; }
not_run() { # $1 the reason after "not run: "
  [ "$rc" = 8 ] && ! posted && ! grep -qx claude "$STUB/calls" && grep -q check-runs "$STUB/calls" &&
    [ "$(cat "$STUB/out")" = "mentat: not run: $1; nothing was posted" ]
}
listed '["codex"]'; main_settings '{}'
reset; record claude; rc=$(run)
check "situation a: Claude built the round with Codex listed: not run (exit 8) after the CI wait, naming the commit it built" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; mine "## Mentat review

<details><summary>History (1 entry)</summary>

<!-- mentat entry 1 -->
## Build record of $H

- Built by: claude
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H

</details>
"; rc=$(run)
check "situation a, its record in the Mentat comment: not run (exit 8), as with the record apart" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; jq -n --arg b "## Mentat review

<details><summary>History (1 entry)</summary>

<!-- mentat entry 1 -->
## Build record of $H

- Built by: codex
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H

</details>
" '[{id: 1, user: {login: "agent-bot"}, body: $b}]' >"$STUB/issue_comments.json"; rc=$(run)
check "situation b, its record in the Mentat comment: Claude reviews, and the review edits that comment, shown first, the record under History" '[ "$rc" = 0 ] && heading clean && grep -qx "api --method PATCH repos/owner/repo/issues/comments/1 -F body=@.* --jq .html_url" "$STUB/calls" && ! grep -q "^pr comment" "$STUB/calls" &&
  [ "$(jq -r ".[0].body" "$STUB/issue_comments.json" | sed -n "1p;3,5p")" = "## Mentat review
| Commits | Built by | Model | Effort |
| --- | --- | --- | --- |
| \`${BASE:0:7}..${H:0:7}\` (1) | codex | not given | not given |" ] && jq -r ".[0].body" "$STUB/issue_comments.json" | grep -qxE "<!-- mentat entry 2 [0-9T:-]+Z -->" && jq -r ".[0].body" "$STUB/issue_comments.json" | grep -qx "<details><summary>History (1 entry)</summary>"'
reset; record codex; rc=$(run)
check "situation b: Codex built the round: Claude reviews and posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
check "situation b: a review Claude may give anyway records no fallback review" '! grep -q "Fallback review" "$STUB/comment"'
reset; record "claude, codex"; rc=$(run)
check "situation e: Claude and Codex both built the round: Claude does not run (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; rc=$(run)
check "situation h: Codex listed and a commit no record covers: Claude does not run (exit 8), and the commit is named" 'not_run "no build record covers ${H:0:7}, in the whole pull request"'
reset; record claude; mine "## Outside review of $H: spec fingerprint none, reviewers codex

- codex: did not finish (timed out)"; rc=$(run)
check "outside reviewers on and none finishing: Claude still does not review the round it built (exit 8), so the head stays not reviewed" 'not_run "claude built ${H:0:7}, in the whole pull request"'
# The fallback review: on a head where every reviewer its outside review chose, by rotation,
# a guardrail path or --all, stopped at its usage quota, MENTAT_FALLBACK_REVIEW_MODEL runs Claude there, on that
# model, when no build record of the round names a model matching it and no claude record
# gives none; with it unset, or on any other head, Claude still may not review its own build.
# record_model <model> adds claude's build record with that Model line, or none when empty;
# quota_run <chosen by> <row> adds the outside review's comment.
record_model() { mine "## Build record of $H

- Built by: claude${1:+
- Model: $1}
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H"; }
quota_run() { mine "## Outside review of $H: spec fingerprint none, reviewers codex

- codex: $2

- Change reviewed: $BASE..$H
- Reviewers chosen by: $1
- Merge base: ${QUOTA_MB:-$BASE}
- Time limit: 1800 seconds"; }
QUOTA_ROW="quota (codex exited with status 1)"
fallback_run() { echo claude-fable-5-2 >"$STUB/model_ran"; with_settings "$(jq -n --arg m "${1-fable}" '{MENTAT_FALLBACK_REVIEW_MODEL: $m}')" run; }
reset; record_model opus; quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(fallback_run)
check "fallback: the outside reviewer at its quota and MENTAT_FALLBACK_REVIEW_MODEL set: Claude reviews its own build on that model and posts, recording that it ran as the fallback review" '[ "$rc" = 0 ] && posted && [ "$(arg --model)" = fable ] && folded | grep -qx -- "- Model: claude-fable-5-2" && folded | grep -qx -- "- Fallback review: on fable, merge base $BASE"'
check "fallback: mentat status counts the head reviewed by the fallback review" 'status | grep -q "head reviewed: yes (fallback review: Claude on claude-fable-5-2; codex out of usage), outside: posted on ${H:0:7} (codex: quota; "'
rm -f "$STUB/calls" "$STUB/comment"; rc=$(fallback_run)
check "fallback: a second fallback review of the head and spec is refused by the budget (exit 7)" '[ "$rc" = 7 ] && ! posted && ! grep -qx claude "$STUB/calls"'
reset; record_model opus; quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(fallback_run "")
check "fallback: with MENTAT_FALLBACK_REVIEW_MODEL empty in the settings file, Claude does not review its own build (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; record_model opus; quota_run "rotation for #7" "did not finish (Codex did not finish within 1 seconds)"; rc=$(fallback_run)
check "fallback: an outside reviewer that timed out is not at its quota: Claude does not run (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; record_model opus; quota_run "the guardrail path lib/review.sh" "$QUOTA_ROW"; rc=$(fallback_run)
check "fallback: a security-sensitive head (the guardrail rule chose): Claude reviews on the fallback model and posts" '[ "$rc" = 0 ] && posted && [ "$(arg --model)" = fable ] && folded | grep -qx -- "- Fallback review: on fable, merge base $BASE"'
reset; record_model ""; quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(fallback_run)
check "fallback: a claude record with no model: Claude does not run (exit 8), saying why the fallback may not count" 'not_run "claude built ${H:0:7}, in the whole pull request; a fallback review on fable may not count: a claude build record of the round gives no model"'
reset; record_model claude-fable-5-2; quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(fallback_run)
check "fallback: a record naming a model the fallback model matches: Claude does not run (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request; a fallback review on fable may not count: a build record of the round names a model it matches"'
reset; record_model opus; quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(MENTAT_FALLBACK_REVIEW_MODEL=fable fallback_run "")
check "fallback: MENTAT_FALLBACK_REVIEW_MODEL set only in the environment has no effect: Claude does not review its own build (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
# The quota result holds for the change it judged, from the merge base its comment records.
reset; record_model opus; QUOTA_MB=$SHA1 quota_run "rotation for #7" "$QUOTA_ROW"; rc=$(fallback_run)
check "fallback: the merge base moved since the outside review (a retargeted base): Claude does not run (exit 8), saying why" 'not_run "claude built ${H:0:7}, in the whole pull request; a fallback review on fable may not count: the merge base moved from ${SHA1:0:7} to ${BASE:0:7} since the outside review"'
reset; record_model opus; quota_run "rotation for #7" "$QUOTA_ROW"; jq -n --arg h "$H" --arg b "$BASE" --arg o "$SHA2" '[{sha: $h, parents: [{sha: $b}, {sha: $o}]}]' >"$STUB/commits.json"; rc=$(fallback_run)
check "fallback: a pull request that merged its base branch in (two parents outside its commits): git gives the merge base, and Claude reviews on the fallback model" '[ "$rc" = 0 ] && posted && [ "$(arg --model)" = fable ] && folded | grep -qx -- "- Fallback review: on fable, merge base $BASE"'
# The fallback always reviews the whole pull request. Pull request 8, whose two commits Claude
# built, has an earlier Claude review of its first commit that does not count with outside
# reviewers on: the fallback on its head reviews from the merge base, not from that review.
reset; echo "$H2" >"$STUB/head"
jq -n --arg b "$BASE" --arg h "$H" --arg h2 "$H2" '[{sha: $h, parents: [{sha: $b}]}, {sha: $h2, parents: [{sha: $h}]}]' >"$STUB/commits.json"
mine "## Local Claude review of $H: clean, spec fingerprint none"
mine "## Build record of $H2

- Built by: claude
- Model: opus
- Range: $BASE..$H2 (from the base of the pull request)
- Commits (2):
  - $H
  - $H2"
mine "## Outside review of $H2: spec fingerprint none, reviewers codex

- codex: $QUOTA_ROW

- Change reviewed: $BASE..$H2
- Reviewers chosen by: rotation for #8
- Merge base: $BASE
- Time limit: 1800 seconds"
echo claude-fable-5-2 >"$STUB/model_ran"; rc=$(with_settings '{"MENTAT_FALLBACK_REVIEW_MODEL": "fable"}' run 8)
check "fallback: an earlier Claude review that does not count leaves the fallback reviewing the whole pull request ($BASE..$H2)" '[ "$rc" = 0 ] && posted && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ] && grep -qx -- "- Review mode: discovery" "$STUB/comment"'
# The same pull request with a finished outside review of its first commit, for an earlier spec,
# which starts the round of its head: the fallback still reviews from the merge base.
reset; echo "$H2" >"$STUB/head"
jq -n --arg b "$BASE" --arg h "$H" --arg h2 "$H2" '[{sha: $h, parents: [{sha: $b}]}, {sha: $h2, parents: [{sha: $h}]}]' >"$STUB/commits.json"
mine "## Build record of $H

- Built by: claude
- Model: opus
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H"
mine "## Outside review of $H: spec fingerprint aaaaaaaaaaaa, reviewers codex

- codex: clean

- Change reviewed: $BASE..$H
- Reviewers chosen by: rotation for #8"
mine "## Build record of $H2

- Built by: claude
- Model: opus
- Range: $H..$H2 (from the last reviewed head)
- Commits (1):
  - $H2"
mine "## Outside review of $H2: spec fingerprint none, reviewers codex

- codex: $QUOTA_ROW

- Change reviewed: $BASE..$H2
- Reviewers chosen by: rotation for #8
- Merge base: $BASE
- Time limit: 1800 seconds"
echo claude-fable-5-2 >"$STUB/model_ran"; rc=$(with_settings '{"MENTAT_FALLBACK_REVIEW_MODEL": "fable"}' run 8)
check "fallback: a finished review of an earlier head, for another spec, still leaves the fallback reviewing the whole pull request ($BASE..$H2)" '[ "$rc" = 0 ] && posted && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ] && grep -q "Change reviewed: $BASE..$H2" "$STUB/comment" && grep -qx -- "- Review mode: discovery" "$STUB/comment"'
# An ordinary review never starts from a fallback review: pull request 8's first commit, Claude's,
# had a fallback review, and Codex built its head, so Claude's review of the head reviews the
# whole pull request, not the change since that fallback review.
reset; echo "$H2" >"$STUB/head"
jq -n --arg b "$BASE" --arg h "$H" --arg h2 "$H2" '[{sha: $h, parents: [{sha: $b}]}, {sha: $h2, parents: [{sha: $h}]}]' >"$STUB/commits.json"
mine "## Build record of $H

- Built by: claude
- Model: opus
- Range: $BASE..$H (from the base of the pull request)
- Commits (1):
  - $H"
mine "## Outside review of $H: spec fingerprint none, reviewers codex

- codex: $QUOTA_ROW

- Change reviewed: $BASE..$H
- Reviewers chosen by: rotation for #8
- Merge base: $BASE
- Time limit: 1800 seconds"
mine "## Local Claude review of $H: clean, spec fingerprint none

<details><summary>Full review</summary>

- Model: claude-fable-5-2
- Fallback review: on fable, merge base $BASE

---

REVIEW RESULT: CLEAN

</details>"
mine "## Build record of $H2

- Built by: codex
- Range: $H..$H2 (from the last reviewed head)
- Commits (1):
  - $H2"
rc=$(run 8)
check "an ordinary review after a fallback review of an earlier head reviews the whole pull request ($BASE..$H2), not from that head" '[ "$rc" = 0 ] && posted && [ "$(cat "$STUB/seen_diff")" = "$(git -C "$root/seed" diff "$BASE" "$H2")" ] && grep -qx -- "- Review mode: discovery" "$STUB/comment"'
reset; record claude; runs completed '"failure"' >"$STUB/check_runs.json"; rc=$(run)
check "failed CI (exit 4) outranks Claude's builder skip" '[ "$rc" = 4 ] && ! posted && ! grep -qx claude "$STUB/calls"'
reset; record claude; echo "$SHA1" >"$STUB/moved_head"; rc=$(run)
check "a moved head (exit 3) outranks Claude's builder skip" '[ "$rc" = 3 ] && ! posted && ! grep -qx claude "$STUB/calls"'
reset; record claude; mine "## Local Claude review of $SHA1: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA2: blocking, spec fingerprint none"; mine "## Local Claude review of $SHA3: blocking, spec fingerprint none"; rc=$(run)
check "Claude's builder skip (exit 8) outranks a spent budget (exit 7)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
main_settings '{"env":{"MENTAT_REVIEWERS":"off"}}'
reset; record claude; rc=$(run)
check "situation f: outside reviewers committed off: Claude reviews its own build and posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
main_settings '{}'; listed '[]'
reset; rc=$(run)
check "situation c: none listed in the settings file: Claude reviews with no build record and posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
reset; record claude; rc=$(run)
check "situation c: none listed: Claude reviews its own build too and posts, the weaker review" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
rm -f "$HOME/.config/mentat/config.json"
reset; record claude; rc=$(run)
check "situation c: no settings file: Claude reviews its own build too and posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
listed '["codex"]'; main_settings 'not json'
reset; record claude; rc=$(run)
check "situation g: outside reviewers unknown: Claude does not run on a round a record says it built (exit 8)" 'not_run "claude built ${H:0:7}, in the whole pull request"'
reset; rc=$(run)
check "situation g: outside reviewers unknown: Claude runs when no record names it" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
reset; jq -n --arg a "$SHA1" --arg b "$SHA2" --arg c "$SHA3" --arg h "$H" '[{sha: $a, parents: [{sha: "0000000000000000000000000000000000000000"}]}, {sha: $b, parents: [{sha: $a}]}, {sha: $c, parents: [{sha: $b}]}, {sha: $h, parents: [{sha: $c}]}]' >"$STUB/commits.json"
record maintainer
for s in "$SHA1" "$SHA2" "$SHA3"; do mine "## Outside review of $s: spec fingerprint none, reviewers codex

- codex: blocking"; done
rc=$(run)
check "situation g: outside reviewers unknown: finished outside reviews do not count toward the budget, so Claude runs" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
main_settings '{}'; rm -f "$HOME/.config/mentat/config.json"
reset

# The settings file, ~/.config/mentat/config.json in $HOME, read with jq by the loader mentat-git
# shares (lib/review.sh). mentat checks the whole file and takes the review model, the fallback
# review's and the time limit from it alone (above); MENTAT_CLAUDE_PATH is mentat-git's alone.
# No file leaves today's defaults (above).
config=$HOME/.config/mentat/config.json
cfg() { printf '%s' "$1" >"$config"; }
reset; cfg '{"MENTAT_REVIEW_MODEL": "sonnet", "MENTAT_REVIEW_TIMEOUT_SECONDS": 600, "MENTAT_CLAUDE_PATH": "/invented/claude", "MENTAT_CODEX_MODEL": "invented-model"}'; rc=$(run)
check "settings file: a valid file is read, and the local review runs on its model with the claude on PATH" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls" && [ "$(arg --model)" = sonnet ]'
reset; cfg '{"MENTAT_PRIVATE_WORDS": ["#\tan invented comment", "invented\tword"]}'; rc=$(run)
check "settings file: a word list moved from the old file with tabs in its lines is read and the review posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
reset; cfg '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "Octo-2/notes.archive"]}'; rc=$(run)
check "settings file: a direct-push list is read and the review posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
# An old ~/.config/mentat/reviewer-settings is not read: one that the old loader refused changes nothing.
reset; rm -f "$config"; printf 'MENTAT_REVIEW_MODEL=--invented\nnot a setting\n' >"$HOME/.config/mentat/reviewer-settings"; rc=$(run)
check "settings file: an old reviewer-settings file is not read" '[ "$rc" = 0 ] && posted && [ "$(arg --model)" = opus ]'
rm -f "$HOME/.config/mentat/reviewer-settings"
# A copy of mentat with no module beside it finds the module as bin/mentat's handover does: the
# folder of the mentat-review-outside entry on PATH, where the module puts it when it is on.
# Without one, a key only the module declares (adapter_settings) is unknown (nomod, above).
mkdir -p "$root/core-alone" && cp -R "$(dirname "$mentat")" "$(dirname "$mentat")/../lib" "$root/core-alone/"
reset; cfg '{"MENTAT_CODEX_MODEL": "invented-model"}'; rc=$( (cd "$root/work" && PATH="$nomod" "$root/core-alone/bin/mentat" review 7 >"$STUB/out" 2>&1); echo $?)
check "settings file: with no reviewers module beside it or on PATH, a key only the module declares is refused as unknown (exit 1) before anything is read" '[ "$rc" = 1 ] && grep -qxF "mentat: ~/.config/mentat/config.json holds MENTAT_CODEX_MODEL, which is not a Mentat setting; no reviewer ran" "$STUB/out" && [ ! -f "$STUB/calls" ] && ! posted'
mkdir -p "$root/module on path" && cp -R "$(dirname "$mentat")/../plugins/mentat-reviewers" "$root/module on path/"
reset; cfg '{"MENTAT_CODEX_MODEL": "invented-model"}'; rc=$( (cd "$root/work" && PATH="$root/module on path/mentat-reviewers/bin:$nomod" "$root/core-alone/bin/mentat" review 7 >"$STUB/out" 2>&1); echo $?)
check "settings file: with the reviewers module's entry on PATH and none beside it, a key the module declares is read and the review posts" '[ "$rc" = 0 ] && posted && grep -qx claude "$STUB/calls"'
# Refusals: before anything is read from GitHub, Claude never runs, nothing is posted, and the
# message names the key or jq's line and column, never a value (each invented value holds
# invented-secret).
cfg_refused() { # <what> <message>
  local want=$2
  check "settings file: $1 refuses the review (exit 1) before anything is read, naming no value" '[ "$rc" = 1 ] && grep -qxF "mentat: $want; no reviewer ran" "$STUB/out" && [ ! -f "$STUB/calls" ] && ! posted && ! grep -q "invented-secret" "$STUB/out"'
}
cfg_case() { # <file text> <what> <message>
  reset; cfg "$1"; rc=$(run); cfg_refused "$2" "$3"
}
# shellcheck disable=SC2088 # The path as messages write it.
f='~/.config/mentat/config.json'
cfg_case $'{"MENTAT_REVIEW_MODEL": "invented-secret",\n "MENTAT_CODEX_MODEL": tru}' "text that is not JSON" "$f is not valid JSON (at line 2, column 27)"
cfg_case '' "an empty file" "$f is not one JSON object"
cfg_case '["invented-secret"]' "an array" "$f is not one JSON object"
cfg_case '{} {"MENTAT_CODEX_MODEL": "invented-secret"}' "two objects" "$f is not one JSON object"
cfg_case '{"MENTAT_CODEX_MODEL": "a", "MENTAT_CODEX_MODEL": "invented-secret"}' "a key set twice" "$f sets MENTAT_CODEX_MODEL twice"
cfg_case '{"MENTAT_CODEX_MODEL": ["a"], "MENTAT_CODEX_MODEL": "invented-secret"}' "a key set twice, once to a list" "$f sets MENTAT_CODEX_MODEL twice"
cfg_case '{"MENTAT_REVIEW_MODELS": "invented-secret"}' "an unknown key" "$f holds MENTAT_REVIEW_MODELS, which is not a Mentat setting"
# A key is named when it is safe to print (letters of either case, digits, _, . and -, 1 to 64 of
# them), else by its place among the keys as written, and never printed.
cfg_case '{"mentat_review_model": "sonnet"}' "an unknown key in lowercase" "$f holds mentat_review_model, which is not a Mentat setting"
long=$(printf '%064d' 0 | tr 0 k)
cfg_case "{\"$long\": 1}" "an unknown key of 64 characters" "$f holds $long, which is not a Mentat setting"
cfg_case '{"invented-secret key": 1}' "a key that is no setting's shape" "$f holds the 1st key, which is not a Mentat setting"
cfg_case '{"MENTAT_REVIEW_MODEL": "sonnet", "MENTAT_X\u0007invented-secret": 1}' "an unknown key holding a control character" "$f holds the 2nd key, which is not a Mentat setting"
cfg_case '{"MENTAT_X\n": 1}' "an unknown key ending in a newline" "$f holds the 1st key, which is not a Mentat setting"
cfg_case "{\"MENTAT_REVIEW_MODEL\": \"sonnet\", \"MENTAT_CLAUDE_PATH\": \"/a\", \"invented-secret$long\": 1}" "an unknown key over 64 characters" "$f holds the 3rd key, which is not a Mentat setting"
cfg_case '{"MENTAT_REVIEW_MODEL": "sonnet", "invented-secret key": 1, "invented-secret key": 2}' "a key set twice that is not safe to print" "$f sets the 2nd key twice"
cfg_case '{"MENTAT_REVIEW_TIMEOUT_SECONDS": "30"}' "a time limit that is a string" "MENTAT_REVIEW_TIMEOUT_SECONDS in $f must be a whole number of 1 or more"
cfg_case '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 0}' "a time limit of 0" "MENTAT_REVIEW_TIMEOUT_SECONDS in $f must be a whole number of 1 or more"
cfg_case '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 1.5}' "a time limit that is not whole" "MENTAT_REVIEW_TIMEOUT_SECONDS in $f must be a whole number of 1 or more"
cfg_case '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 1000000000}' "a time limit of ten digits" "MENTAT_REVIEW_TIMEOUT_SECONDS in $f must be a whole number of 1 or more"
cfg_case '{"MENTAT_CODEX_MODEL": 5}' "a model that is a number" "MENTAT_CODEX_MODEL in $f is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)"
cfg_case '{"MENTAT_REVIEW_MODEL": "--invented-secret"}' "a model that is an option" "MENTAT_REVIEW_MODEL in $f is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)"
cfg_case '{"MENTAT_FALLBACK_REVIEW_MODEL": "--invented-secret"}' "a fallback model that is an option" "MENTAT_FALLBACK_REVIEW_MODEL in $f is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)"
cfg_case '{"MENTAT_FALLBACK_REVIEW_MODEL": ["invented-secret"]}' "a fallback model that is a list" "MENTAT_FALLBACK_REVIEW_MODEL in $f is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)"
cfg_case '{"MENTAT_REVIEW_MODEL": "invented secret"}' "a model with a space" "MENTAT_REVIEW_MODEL in $f is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)"
cfg_case '{"MENTAT_CLAUDE_PATH": "invented-secret/claude"}' "a relative path" "MENTAT_CLAUDE_PATH in $f is not an absolute path (a string; ~ is not expanded)"
cfg_case '{"MENTAT_CLAUDE_PATH": null}' "a path that is null" "MENTAT_CLAUDE_PATH in $f is not an absolute path (a string; ~ is not expanded)"
cfg_case '{"MENTAT_CLAUDE_PATH": "/invented-secret\nclaude"}' "a path holding a newline" "MENTAT_CLAUDE_PATH in $f holds a control character"
cfg_case '{"MENTAT_CLAUDE_PATH": "/invented-secret\u0000claude"}' "a path holding an escaped NUL" "MENTAT_CLAUDE_PATH in $f holds a control character"
cfg_case '{"MENTAT_PRIVATE_WORDS": ["invented-secret\u001bword"]}' "a word list holding an escape character" "MENTAT_PRIVATE_WORDS in $f is not an array of strings (none holding a control character but a tab)"
cfg_case '{"MENTAT_PRIVATE_WORDS": ["invented-secret\nword"]}' "a word list holding a newline" "MENTAT_PRIVATE_WORDS in $f is not an array of strings (none holding a control character but a tab)"
cfg_case '{"MENTAT_DIRECT_PUSH_REPOS": "invented-secret/notes"}' "a direct-push list that is a string" "MENTAT_DIRECT_PUSH_REPOS in $f is not an array of GitHub repositories, each owner/name (a name not ending in .git)"
cfg_case '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "invented-secret notes"]}' "a direct-push list with one entry that is not owner/name" "MENTAT_DIRECT_PUSH_REPOS in $f is not an array of GitHub repositories, each owner/name (a name not ending in .git)"
reset; { printf '{"MENTAT_CODEX_MODEL": "'; head -c 65536 /dev/zero | tr '\0' a; printf '"}'; } >"$config"; rc=$(run)
cfg_refused "a file over 65536 bytes" "$f is unreadable, longer than 65536 bytes or holds a NUL byte"
reset; printf '{"MENTAT_CODEX_MODEL": "invented-secret\000"}' >"$config"; rc=$(run)
cfg_refused "a file holding a NUL byte" "$f is unreadable, longer than 65536 bytes or holds a NUL byte"
reset; rm -f "$config"; printf '{}' >"$root/elsewhere.json" && ln -s "$root/elsewhere.json" "$config"; rc=$(run)
cfg_refused "a file that is a symlink" "$f is a symlink"
reset; rm -f "$config"; mkdir "$config"; rc=$(run)
cfg_refused "a folder in its place" "$f is unreadable"
rmdir "$config"
# A regular file its reader may not read; root reads one with mode 000, so the check is skipped there.
if [ "$(id -u)" = 0 ]; then
  printf 'SKIP: review-local settings file: a file with mode 000 (running as root, which can read it)\n'
else
  reset; cfg '{"MENTAT_REVIEW_MODEL": "invented-secret"}'; chmod 000 "$config"; rc=$(run)
  cfg_refused "a file with mode 000" "$f is unreadable"
  chmod 600 "$config"
fi
# Its folder resolving anywhere but the home's own .config/mentat, through a symlink.
reset; mv "$HOME/.config/mentat" "$root/mentat-elsewhere" && ln -s "$root/mentat-elsewhere" "$HOME/.config/mentat" && printf '{}' >"$config"; rc=$(run)
cfg_refused "a file whose folder is a symlink" "$f is not in the home's own .config/mentat folder: a symlink is on its path or it cannot be entered"
rm -f "$root/mentat-elsewhere/config.json" "$HOME/.config/mentat" && mv "$root/mentat-elsewhere" "$HOME/.config/mentat"
# jq missing: the review is refused, naming it, before anything is read. The PATH holds bash and
# dirname alone, which mentat needs to start.
mkdir -p "$root/nojq" && ln -s "$(command -v bash)" "$(command -v dirname)" "$root/nojq/"
reset; rc=$( (cd "$root/work" && PATH="$root/nojq" "$mentat" review 7 >"$STUB/out" 2>&1); echo $?)
check "jq missing refuses the review (exit 1) before anything is read, naming it" '[ "$rc" = 1 ] && grep -qxF "mentat: jq is not installed, which reading ~/.config/mentat/config.json needs; no reviewer ran" "$STUB/out" && [ ! -f "$STUB/calls" ] && ! posted'
reset

# A pull request whose description carries the Local spec line names no item: with no
# --request, the review reads the approved spec from the local backlog item that links it
# (lib/item.sh), and is not reviewed when none does.
export XDG_DATA_HOME="$root/data"
LB="$XDG_DATA_HOME/mentat/backlog/owner/repo"
mkdir -p "$LB"
LSPEC=$'### Done checks\n\n1. The README says change.'
LFP=$(printf '%s' "$LSPEC" | shasum -a 256 | cut -c1-12)
local_item() { # $1 id, $2 its pull requests
  printf '# %s: Change the README\n\nStage: In Progress\nRank: 1\nBlocked by:\nBranch: feature\nPull requests: %s\n\n## Description\n\nThe README is old.\n\n## Decisions\n\n## Agent records\n\nSpec fingerprint: %s, agreed 2026-01-02\nApproved fingerprint: %s\n\n## Spec\n\n%s\n' "$1" "$2" "$LFP" "$LFP" "$LSPEC" >"$LB/$1.md"
}
reset; printf 'Local spec: the agreed spec is in the local backlog.\n' >"$STUB/body"; local_item L1 "#7"; rc=$(run)
check "Local spec: the local item's approved spec reaches Claude as the agreed request, its fingerprint recorded (exit 0)" '[ "$rc" = 0 ] && sed -n "/^--- BEGIN AGREED REQUEST DATA ---\$/,/^--- END AGREED REQUEST DATA ---\$/p" "$STUB/prompt" | grep -qxF "1. The README says change." && heading clean "$LFP" && grep -qx -- "- Agreed request fingerprint: $LFP" "$STUB/comment"'
reset; printf 'Local spec: the agreed spec is in the local backlog.\n' >"$STUB/body"; rc=$(runq "$root/req dir/agreed request.md")
check "Local spec with --request: the file is the agreed request, as before" '[ "$rc" = 0 ] && heading clean "$REQ_FP"'
reset; printf 'Local spec: the agreed spec is in the local backlog.\n' >"$STUB/body"; local_item L1 "#8"; rc=$(run)
check "Local spec with no item linking the pull request: not reviewed (exit 1), Claude does not run, nothing posted" '[ "$rc" = 1 ] && grep -qF "not reviewed: no item in the local backlog of owner/repo links #7" "$STUB/out" && ! grep -qx claude "$STUB/calls" && ! posted'
reset; printf 'Local spec: the agreed spec is in the local backlog.\n' >"$STUB/body"; local_item L1 "#7"; sed -i.bak 's/says change\./says something else./' "$LB/L1.md"; rm -f "$LB/L1.md.bak"; rc=$(run)
check "Local spec changed after its approval: not reviewed (exit 1), nothing posted" '[ "$rc" = 1 ] && grep -qF "it changed after the approval" "$STUB/out" && ! posted'
reset; rm -rf "$LB"; unset XDG_DATA_HOME

[ "$failures" -eq 0 ]
