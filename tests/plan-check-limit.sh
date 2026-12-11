#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for hooks/plan-check-limit, the PreToolUse and PostToolUse hook on
# the Agent tool that allows one plan check per item in a session. Each case feeds the
# hook the JSON Claude Code sends. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
hook="$root/hooks/plan-check-limit"
failures=0
check() { if eval "$2"; then printf 'PASS: plan-check-limit %s\n' "$1"; else printf 'FAIL: plan-check-limit %s\n' "$1"; failures=$((failures + 1)); fi; }

tmp=$(mktemp -d)
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export HOME="$tmp/home with space"
mkdir -p "$HOME"
unset XDG_STATE_HOME
state="$HOME/.local/state/mentat/plan-check"
# rec <state folder> <session> <sanitized key> <key>: a key's record folder, named by
# its sanitized form and the first 12 hex digits of the key's SHA-256.
rec() { printf '%s/%s/%s-%s' "$1" "$2" "$3" "$(printf '%s' "$4" | shasum -a 256 | cut -c1-12)"; }
k1=$(rec "$state" s1 WRK-1 WRK-1)

# pre_json <session> <subagent type> <prompt> [background]: a PreToolUse input for an Agent call.
pre_json() {
  jq -n --arg s "$1" --arg a "$2" --arg p "$3" --arg b "${4:-}" \
    '{session_id: $s, hook_event_name: "PreToolUse", tool_name: "Agent",
      tool_input: ({subagent_type: $a, prompt: $p, description: "Check the plan"}
        + (if $b == "" then {} else {run_in_background: ($b == "true")} end))}'
}
# pre <session> <subagent type> <prompt> [background]: what the hook prints.
pre() { pre_json "$@" | "$hook" 2>"$tmp/err"; }
decision() { jq -r '.hookSpecificOutput.permissionDecision // "none"' <<<"$1"; }
reason() { jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$1"; }
allowed() { [ "$1" = "{}" ]; }
denied() { [ "$(decision "$1")" = deny ]; }

# post <session> <prompt> <tool_response JSON>: runs the PostToolUse hook; prints its stdout.
post() {
  jq -n --arg s "$1" --arg p "$2" --argjson r "$3" \
    '{session_id: $s, hook_event_name: "PostToolUse", tool_name: "Agent",
      tool_input: {subagent_type: "mentat:plan-checker", prompt: $p, description: "Check the plan"},
      tool_response: $r}' | "$hook" post 2>"$tmp/err"
}
# Reply shapes: a foreground reply in content, a handed-back report, a background launch, an error string.
content_reply() { jq -n --arg t "$1" '{status: "completed", content: [{type: "text", text: $t}]}'; }
handback_reply() {
  jq -n --arg t "$1" '{status: "completed", handbackReport: {text: $t}, content: [{type: "text", text: "Report handed back."}]}'
}
launched='{"status": "async_launched", "agentId": "a1"}'
error_string='"Agent failed: the model returned an error"'
verdict_text=$'Points.\n- One.\n\nPLAN CHECK VERDICT: DO IT DIFFERENTLY - drop the flag\n\n'
no_verdict_text=$'Points.\n- One.\nI ran out of room.'
three_forms='`Plan check: <key>`, `Reversal check: <key>` or `Take-over check: <key>`'

# 4b: the first plan check for a key is allowed and reserved before the call.
out=$(pre s1 mentat:plan-checker $'Plan check: WRK-1\nCommit abc. Idea file: work/wrk-1.md')
check "allows the first plan check for a key with exactly {}" 'allowed "$out" && [ ! -s "$tmp/err" ]'
check "reserves the first attempt before the call" '[ -d "$k1/attempt-1" ]'

# 4c: one more attempt after a reply whose last line is no verdict line.
post s1 'Plan check: WRK-1' "$(content_reply "$no_verdict_text")" >"$tmp/post.out"; rc=$?
check "PostToolUse with no verdict line exits 0 with empty stdout" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ]'
check "PostToolUse with no verdict line marks nothing finished" '[ ! -e "$k1/finished" ]'
out=$(pre s1 mentat:plan-checker 'Plan check: WRK-1')
check "allows a retry after a reply with no verdict line" 'allowed "$out"'
# 4d: a third attempt is refused.
out=$(pre s1 mentat:plan-checker 'Plan check: WRK-1')
check "refuses a third attempt" 'denied "$out" && reason "$out" | grep -q "two attempts"'

# 4d: any attempt after a reply ending in a verdict line is refused (content reply shape).
pre s1 mentat:plan-checker 'Plan check: WRK-2' >/dev/null
post s1 'Plan check: WRK-2' "$(content_reply "$verdict_text")" >"$tmp/post.out"; rc=$?
check "PostToolUse with a verdict in content exits 0 with empty stdout" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ]'
check "PostToolUse with a verdict in content marks the key finished" '[ -e "$(rec "$state" s1 WRK-2 WRK-2)/finished" ]'
out=$(pre s1 mentat:plan-checker 'Plan check: WRK-2')
check "refuses a plan check after a reply ending in a verdict line" 'denied "$out" && reason "$out" | grep -q "PLAN CHECK VERDICT"'

# Handed-back report shape: the report text, not the short note in content, is read.
pre s1 mentat:plan-checker 'Plan check: WRK-3' >/dev/null
post s1 'Plan check: WRK-3' "$(handback_reply "$verdict_text")" >/dev/null
check "reads a verdict from a handed-back report" '[ -e "$(rec "$state" s1 WRK-3 WRK-3)/finished" ]'
check "refuses a plan check after a handed-back verdict" 'denied "$(pre s1 mentat:plan-checker "Plan check: WRK-3")"'

# An error string and a background launch are no verdict.
pre s1 mentat:plan-checker 'Plan check: WRK-4' >/dev/null
post s1 'Plan check: WRK-4' "$error_string" >"$tmp/post.out"; rc=$?
check "PostToolUse on an error string exits 0, empty, marking nothing" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ] && [ ! -e "$(rec "$state" s1 WRK-4 WRK-4)/finished" ]'
post s1 'Plan check: WRK-4' "$launched" >"$tmp/post.out"; rc=$?
check "PostToolUse on a background launch exits 0, empty, marking nothing" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ] && [ ! -e "$(rec "$state" s1 WRK-4 WRK-4)/finished" ]'
check "allows the retry after an error string" 'allowed "$(pre s1 mentat:plan-checker "Plan check: WRK-4")"'
# A verdict line that is not the last non-empty line does not count.
pre s1 mentat:plan-checker 'Plan check: WRK-5' >/dev/null
post s1 'Plan check: WRK-5' "$(content_reply $'PLAN CHECK VERDICT: DO IT\nMore text after it.')" >/dev/null
check "a verdict line before other text is no verdict" '[ ! -e "$(rec "$state" s1 WRK-5 WRK-5)/finished" ]'
# Only the three verdict lines agents/plan-checker.md lists count.
for v in 'PLAN CHECK VERDICT: REVISE' 'PLAN CHECK VERDICT:' 'PLAN CHECK VERDICT: DO IT DIFFERENTLY' 'PLAN CHECK VERDICT: DO IT NOW'; do
  pre s1 mentat:plan-checker 'Plan check: WRK-10' >/dev/null
  post s1 'Plan check: WRK-10' "$(content_reply "Points."$'\n'"$v")" >/dev/null
  check "a last line '$v' is no verdict" '[ ! -e "$(rec "$state" s1 WRK-10 WRK-10)/finished" ]'
  rm -rf "$(rec "$state" s1 WRK-10 WRK-10)"
done
for v in 'PLAN CHECK VERDICT: DO IT' "PLAN CHECK VERDICT: DON'T - it adds a cost" 'PLAN CHECK VERDICT: DO IT DIFFERENTLY - drop it'; do
  pre s1 mentat:plan-checker 'Plan check: WRK-11' >/dev/null
  post s1 'Plan check: WRK-11' "$(content_reply "Points."$'\n'"$v")" >/dev/null
  check "a last line '$v' is a verdict" '[ -e "$(rec "$state" s1 WRK-11 WRK-11)/finished" ]'
  rm -rf "$(rec "$state" s1 WRK-11 WRK-11)"
done

# Keys and sessions are separate: another key, and the same key in another session, start fresh.
check "another key in the session is allowed" 'allowed "$(pre s1 mentat:plan-checker "Plan check: WRK-6")"'
check "the same key in another session is allowed" 'allowed "$(pre s2 mentat:plan-checker "Plan check: WRK-2")"'

# 4a: a chat request's key is the idea file's name; odd characters are sanitized for file names.
out=$(pre s1 mentat:plan-checker $'Plan check: dark mode idea.md\nIdea file: work/dark mode idea.md')
check "allows a chat request keyed by its idea file's name" 'allowed "$out" && [ -d "$(rec "$state" s1 dark_mode_idea_md "dark mode idea.md")/attempt-1" ]'
# Distinct keys with one sanitized form keep separate records.
pre s1 mentat:plan-checker 'Plan check: lint rules.md' >/dev/null
post s1 'Plan check: lint rules.md' "$(content_reply "$verdict_text")" >/dev/null
out=$(pre s1 mentat:plan-checker 'Plan check: lint_rules.md')
check "keeps distinct keys with one sanitized form apart" \
  'allowed "$out" && [ -e "$(rec "$state" s1 lint_rules_md "lint rules.md")/finished" ] && [ -d "$(rec "$state" s1 lint_rules_md lint_rules.md)/attempt-1" ] && [ ! -e "$(rec "$state" s1 lint_rules_md lint_rules.md)/finished" ]'
out=$(pre '../../escape' mentat:plan-checker 'Plan check: ../../../x')
check "sanitizes the session id and key before they name files" \
  'allowed "$out" && [ -d "$(rec "$state" ______escape _________x ../../../x)/attempt-1" ] && [ ! -e "$HOME/.local/state/x" ]'

# 4e: a background plan check is refused, and reserves nothing.
out=$(pre s1 mentat:plan-checker 'Plan check: WRK-7' true)
check "refuses a plan check run in the background" 'denied "$out" && reason "$out" | grep -q run_in_background'
check "a refused background plan check reserves nothing" '[ ! -e "$(rec "$state" s1 WRK-7 WRK-7)" ]'
check "allows a plan check with run_in_background false" 'allowed "$(pre s1 mentat:plan-checker "Plan check: WRK-7" false)"'

# 4a: a missing or wrong first line is refused, naming the three forms.
for p in '' 'Check the plan for WRK-1' 'plan check: WRK-1' 'Plan check:' 'Plan check:   ' $'\nPlan check: WRK-1' 'Proposal check: WRK-1'; do
  out=$(pre s1 mentat:plan-checker "$p")
  check "refuses a task whose first line is '${p%%$'\n'*}', naming the three forms" \
    'denied "$out" && reason "$out" | grep -qF -- "$three_forms"'
done
out=$(jq -n '{session_id: "s1", hook_event_name: "PreToolUse", tool_name: "Agent", tool_input: {subagent_type: "mentat:plan-checker"}}' | "$hook")
check "refuses a plan checker call with no prompt, naming the three forms" 'denied "$out" && reason "$out" | grep -qF -- "$three_forms"'

# 4f: reversal and take-over checks run with no count, also after a finished plan check.
ok=1
for i in 1 2 3 4; do
  allowed "$(pre s1 mentat:plan-checker "Reversal check: WRK-2")" || ok=0
  allowed "$(pre s1 mentat:plan-checker "Take-over check: WRK-2")" || ok=0
done
check "allows reversal and take-over checks repeatedly" '[ "$ok" = 1 ]'
check "allows a reversal check in the background" 'allowed "$(pre s1 mentat:plan-checker "Reversal check: WRK-2" true)"'

# 4g: other agents and other tools are untouched.
check "passes another subagent type with any prompt" 'allowed "$(pre s1 mentat:builder "Build it")"'
check "passes a general-purpose agent in the background" 'allowed "$(pre s1 general-purpose "x" true)"'
out=$(jq -n '{session_id: "s1", hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: "ls"}}' | "$hook")
check "passes another tool" 'allowed "$out"'
post s1 'Plan check: WRK-8' "$(content_reply "$verdict_text")" >/dev/null
jq -n --arg r "$verdict_text" '{session_id: "s1", hook_event_name: "PostToolUse", tool_name: "Agent",
  tool_input: {subagent_type: "mentat:builder", prompt: "Plan check: WRK-9"}, tool_response: {status: "completed", content: [{type: "text", text: $r}]}}' |
  "$hook" post >"$tmp/post.out"; rc=$?
check "PostToolUse ignores another subagent type" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ] && [ ! -e "$(rec "$state" s1 WRK-9 WRK-9)" ]'
printf 'not json' | "$hook" post >"$tmp/post.out" 2>/dev/null; rc=$?
check "PostToolUse on unreadable input exits 0 with empty stdout" '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ]'

# 4i: XDG_STATE_HOME places the state.
out=$(pre_json s1 mentat:plan-checker 'Plan check: WRK-1' | XDG_STATE_HOME="$tmp/xdg state" "$hook")
check "keeps its state under XDG_STATE_HOME when set" 'allowed "$out" && [ -d "$(rec "$tmp/xdg state/mentat/plan-check" s1 WRK-1 WRK-1)/attempt-1" ]'

# 4h: unreadable or unwritable state allows the call, with a warning on standard error.
printf 'a file\n' >"$tmp/state-file"
out=$(pre_json s1 mentat:plan-checker 'Plan check: WRK-1' | XDG_STATE_HOME="$tmp/state-file" "$hook" 2>"$tmp/err"); rc=$?
check "allows with a warning when its state folder cannot be made" \
  '[ "$rc" = 0 ] && allowed "$out" && grep -q "could not read or write its state" "$tmp/err"'
ro_key=$(rec "$tmp/ro/mentat/plan-check" s1 WRK-1 WRK-1)
mkdir -p "$ro_key"
chmod 555 "$ro_key"
out=$(pre_json s1 mentat:plan-checker 'Plan check: WRK-1' | XDG_STATE_HOME="$tmp/ro" "$hook" 2>"$tmp/err"); rc=$?
check "allows with a warning when its key's record cannot be written" \
  '[ "$rc" = 0 ] && allowed "$out" && grep -q "could not read or write its state" "$tmp/err"'
post s1 'Plan check: WRK-1' "$(content_reply "$verdict_text")" >/dev/null
jq -n --arg r "$verdict_text" '{session_id: "s1", hook_event_name: "PostToolUse", tool_name: "Agent",
  tool_input: {subagent_type: "mentat:plan-checker", prompt: "Plan check: WRK-1"}, tool_response: {status: "completed", content: [{type: "text", text: $r}]}}' |
  XDG_STATE_HOME="$tmp/ro" "$hook" post >"$tmp/post.out" 2>"$tmp/err"; rc=$?
check "PostToolUse warns and exits 0 with empty stdout when it cannot write" \
  '[ "$rc" = 0 ] && [ ! -s "$tmp/post.out" ] && grep -q "could not read or write its state" "$tmp/err"'
chmod 755 "$ro_key"
out=$(jq -n '{hook_event_name: "PreToolUse", tool_name: "Agent", tool_input: {subagent_type: "mentat:plan-checker", prompt: "Plan check: WRK-1"}}' | "$hook" 2>"$tmp/err")
check "allows with a warning when the input has no session id" 'allowed "$out" && grep -q "could not read or write its state" "$tmp/err"'

# 4i: records older than 30 days are removed on each plan checker call, and only then; newer ones stay.
mkdir -p "$state/old-session/WRK-1/attempt-1" "$state/mixed/WRK-old/attempt-1" "$state/mixed/WRK-new/attempt-1"
touch -t 202001010000 "$state/old-session/WRK-1/attempt-1" "$state/old-session/WRK-1" "$state/old-session" \
  "$state/mixed/WRK-old/attempt-1" "$state/mixed/WRK-old"
pre s9 mentat:builder 'Build it' >/dev/null
jq -n --arg r "$verdict_text" '{session_id: "s9", hook_event_name: "PostToolUse", tool_name: "Agent",
  tool_input: {subagent_type: "mentat:builder", prompt: "Build it"}, tool_response: {status: "completed", content: [{type: "text", text: $r}]}}' |
  "$hook" post >/dev/null 2>&1
check "another agent type leaves expired records alone" '[ -d "$state/old-session/WRK-1" ] && [ -d "$state/mixed/WRK-old" ]'
pre s9 mentat:plan-checker 'Reversal check: WRK-1' >/dev/null
check "removes records older than 30 days" '[ ! -e "$state/old-session" ] && [ ! -e "$state/mixed/WRK-old" ]'
check "keeps records newer than 30 days" '[ -d "$state/mixed/WRK-new/attempt-1" ] && [ -d "$(rec "$state" s1 WRK-2 WRK-2)" ]'

# Contract: enforcing output is one JSON object, exit 0, for a refusal too.
out=$(pre s1 mentat:plan-checker 'Plan check: WRK-2'); rc=$?
check "a refusal is one JSON object with exit 0" '[ "$rc" = 0 ] && jq -se "length == 1" <<<"$out" >/dev/null'

[ "$failures" -eq 0 ]
