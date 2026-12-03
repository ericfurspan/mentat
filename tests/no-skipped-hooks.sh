#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for hooks/no-skipped-hooks, the PreToolUse hook. Prints
# PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
hook="$root/hooks/no-skipped-hooks"
failures=0
check() { if eval "$2"; then printf 'PASS: no-skipped-hooks %s\n' "$1"; else printf 'FAIL: no-skipped-hooks %s\n' "$1"; failures=$((failures + 1)); fi; }

# The hook decides from its input alone: a git that records every call and fails
# proves it never invokes git or inspects repo config.
root_tmp=$(mktemp -d)
trap 'rm -rf "$root_tmp"' EXIT
export STUB="$root_tmp/stub"
mkdir -p "$STUB" "$root_tmp/bin"
cat >"$root_tmp/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
exit 99
STUBEOF
chmod +x "$root_tmp/bin/git"
export PATH="$root_tmp/bin:$PATH"

output() {
  jq -n --arg t "$1" --arg c "$2" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: {command: $c}}' | "$hook"
}
decision() { output "$@" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
reason() { output "$@" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }

while IFS= read -r cmd; do
  check "denies: $cmd" '[ "$(decision Bash "$cmd")" = deny ]'
done <<'DENY'
git commit --no-verify -m "msg"
git push --no-verify origin feat
git merge --no-verify feat
git pull --no-verify
git rebase --no-verify main
git am --no-verify patch.mbox
git -C repo commit --no-verify -m "msg"
git -C my\ repo commit --no-verify -m "msg"
git -C my\ repo commit -m "mention --no-verify"
git --attr-source HEAD commit --no-verify -m "msg"
git --attr-source HEAD commit -m "mention --no-verify"
git -c user.name="A B" --no-pager push --no-verify
git --git-dir=/tmp/r am --no-verify
git --git-dir /tmp/r commit --no-verify -m "x"
/usr/bin/git commit --no-verify -m "x"
git status && git push --no-verify
git commit -m "avoid --no-verify"
git push && gh pr create --body "mention --no-verify"
git -c core.hooksPath=/dev/null commit -m "x"
git -c core.hooksPath=/dev/null status
git -c CORE.HOOKSPATH=/tmp/empty log -n 1
git -c Core.HooksPath= status
git -c "core.hooksPath=/dev/null" status
git -c 'core.hooksPath=/dev/null' status
git -c "core.hooksPath"=/dev/null status
git -c 'core.hooksPath'='' status
git -ccore.hooksPath=/dev/null status
git -c"core.hooksPath"=/dev/null status
git --config-env=core.hooksPath=HOOKS status
git --config-env=CORE.HOOKSPATH=HOOKS commit -m "x"
git --config-env="core.hooksPath=HOOKS" status
git --config-env='core.hooksPath=HOOKS' status
git --config-env core.hooksPath=HOOKS status
GIT_CONFIG_COUNT=0 git push
GIT_CONFIG_COUNT=1 git status
GIT_CONFIG_PARAMETERS="'core.hooksPath=/dev/null'" git commit -m "x"
export GIT_CONFIG_COUNT=0; git status
export GIT_CONFIG_PARAMETERS=; git status
env GIT_CONFIG_COUNT=0 git push
env "GIT_CONFIG_COUNT=0" git status
env -u GIT_CONFIG_COUNT git push
env -u GIT_CONFIG_PARAMETERS git status
env -u core.hooksPath git status
env -uGIT_CONFIG_COUNT git status
env --unset=GIT_CONFIG_COUNT git status
env --unset GIT_CONFIG_COUNT git status
env -iu GIT_CONFIG_COUNT git status
unset GIT_CONFIG_COUNT; git status
unset -v GIT_CONFIG_PARAMETERS; git status
env core.hooksPath=/dev/null git status
env FOO="a b" -u GIT_CONFIG_COUNT git status
GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git status
git commit -n -m "msg"
git commit -an -m "msg"
git commit -na -m "msg"
git commit -a -n -m "msg"
git commit -m "msg" -n
git commit --amend -n
git -C repo commit -n
git commit -F - -n
git commit file.txt -n
git commit -mnew
git commit -amnew
git commit -m"new"
git commit -m'new'
git commit -m=new
git am -n patch.mbox
git am -3n patch.mbox
git am --3way -n patch.mbox
git -C repo am -n patch.mbox
git config core.hooksPath /dev/null
git config core.hooksPath "/dev/null"
git config core.hooksPath '/dev/null'
git config --local core.hooksPath /dev/null
git config --global core.hooksPath ""
git config core.hooksPath ""
git config core.hooksPath ''
git config CORE.HOOKSPATH /dev/null
git config CORE.HOOKSPATH /DEV/NULL
git config "core.hooksPath" ""
git config set core.hooksPath /dev/null
git -C repo config core.hooksPath ""
git config --unset core.hooksPath /dev/null && git config core.hooksPath ""
git config --file /tmp/get core.hooksPath /dev/null
DENY

# Multi-line commands and backslash-newline continuations.
cmd=$(printf 'git push\ngh pr create --body "mention --no-verify"')
check "denies git push followed on next line by --no-verify text" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git commit -m "line 1\nline 2" -n')
check "denies git commit -n after multiline double-quoted -m" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf "git commit -m 'line 1\nline 2' -n")
check "denies git commit -n after multiline single-quoted -m" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git commit -m "she said \\"hi\\"\nline 2" -n')
check "denies git commit -n after multiline -m with escaped quotes" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git -C repo \\\ncommit --no-verify -m "x"')
check "denies git commit --no-verify split by backslash-newline" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git co\\\nmmit -n')
check "denies git commit -n with continuation inside commit" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git commit --no-\\\nverify -m "x"')
check "denies git commit --no-verify with continuation inside flag" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git -c \\\ncore.hooksPath=/dev/null status')
check "denies -c core.hooksPath split by backslash-newline" '[ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git config core.hooksPath \\\n/dev/null')
check "denies git config core.hooksPath /dev/null split by backslash-newline" '[ "$(decision Bash "$cmd")" = deny ]'

# Unreadable command input fails closed (situation 1.h).
out=$(printf '{"tool_name": "Bash", "tool_input": {}}' | "$hook")
check "denies missing tool_input.command" '[ "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" = deny ]'
out=$(printf '{"tool_name": "Bash", "tool_input": {"command": 123}}' | "$hook")
check "denies non-string tool_input.command" '[ "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" = deny ]'
out=$(printf '{"tool_name": "Bash"}' | "$hook")
check "denies missing tool_input" '[ "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" = deny ]'

# Mentat's git hooks off: the same refusals apply (situation 1.g).
out=$(MENTAT_GIT_HOOKS=off decision Bash "git commit -n")
check "denies git commit -n when MENTAT_GIT_HOOKS=off" '[ "$out" = deny ]'
out=$(MENTAT_GIT_HOOKS=off decision Bash "git push --no-verify")
check "denies git push --no-verify when MENTAT_GIT_HOOKS=off" '[ "$out" = deny ]'

# Over 100 KB inputs (denied and allowed) complete cleanly without pipe errors or stalls.
long=$(i=0; while [ "$i" -lt 8000 ]; do printf 'echo line %d\n' "$i"; i=$((i + 1)); done)
cmd=$(printf 'git commit --no-verify -m "x"\n%s' "$long")
check "denies git commit --no-verify followed by over 100 KB script" '[ "${#cmd}" -gt 100000 ] && [ "$(decision Bash "$cmd")" = deny ]'
flags=$(i=0; while [ "$i" -lt 11000 ]; do printf -- '--signoff '; i=$((i + 1)); done)
cmd=$(printf 'git commit %s -n' "$flags")
check "denies git commit -n after over 100 KB of flags" '[ "${#cmd}" -gt 100000 ] && [ "$(decision Bash "$cmd")" = deny ]'
cmd=$(printf 'git commit %s -m "ok"' "$flags")
check "passes git commit with over 100 KB of flags and no skip" '[ "${#cmd}" -gt 100000 ] && [ "$(output Bash "$cmd")" = "{}" ]'

while IFS= read -r cmd; do
  check "passes with {}: $cmd" '[ "$(output Bash "$cmd")" = "{}" ]'
done <<'PASS'
echo --no-verify
gh pr create --body "mention --no-verify"
GIT_CONFIG_COUNT=0 echo hi
env -u GIT_CONFIG_COUNT true
echo -c core.hooksPath=/dev/null
git grep -e --no-verify
git grep -- --no-verify
git status && echo --no-verify
git log --grep=--no-verify
git diff && gh pr create --body "--no-verify"
git commit-tree HEAD -m "--no-verify"
git merge-base main HEAD && echo --no-verify
git push -n
git log -n 1
git commit -m x && git log -n 1
git commit -a && git log -n 1
git commit -a|grep -n x
git commit -a; echo -n hi
git commit -m "no"
git commit -am "new feature"
git commit --amend -m "new"
git commit --no-edit --signoff --only
git commit --dry-run
git commit -m "-n"
git commit -m '-n'
git commit -- -n
git commit -m "$(echo -n)"
git --no-pager grep commit -n
git -p log -n 1
git --no-replace-objects status
git am -3 --signoff
git config core.hooksPath /valid/dir
git config --local core.hooksPath .githooks
git config core.hooksPath
git config --get core.hooksPath
git config --get core.hooksPath /dev/null
git config --get-all core.hooksPath /dev/null
git config --get-all CORE.HOOKSPATH /DEV/NULL
git config --unset core.hooksPath
git config --unset core.hooksPath /dev/null
git config --unset-all core.hooksPath /dev/null
git config get core.hooksPath /dev/null
git config unset core.hooksPath
git config unset core.hooksPath /dev/null
git -c user.name="Alice" commit -m "ok"
git grep core.hooksPath
git grep GIT_CONFIG_COUNT
git log -S GIT_CONFIG_PARAMETERS
PASS

# macOS grep used to crash intermittently while extracting this allowed config command.
concurrent_config_reads_pass() {
  local input_file="$root_tmp/config-read.json" i pid blocked=0
  local pids=()
  jq -n '{tool_name: "Bash", tool_input: {command: "git config --get-all core.hooksPath /dev/null"}}' >"$input_file" || return 1
  for ((i = 0; i < 120; i++)); do
    "$hook" <"$input_file" >"$root_tmp/config-read-$i" &
    pids+=("$!")
  done
  for i in "${!pids[@]}"; do
    pid=${pids[$i]}
    if ! wait "$pid" || [ "$(<"$root_tmp/config-read-$i")" != "{}" ]; then
      blocked=$((blocked + 1))
    fi
  done
  if [ "$blocked" -gt 0 ]; then
    printf '%s of %s concurrent config reads failed\n' "$blocked" "${#pids[@]}"
    return 1
  fi
}
check "passes all 120 concurrent config reads" 'concurrent_config_reads_pass'

cmd=$(printf 'git\ncommit --no-verify')
check "passes git and commit on separate lines" '[ "$(output Bash "$cmd")" = "{}" ]'
cmd=$(printf 'git commit -a\ngrep -n foo bar')
check "passes git commit -a followed on next line by grep -n" '[ "$(output Bash "$cmd")" = "{}" ]'
cmd=$(printf "# don't\ngit commit -a\ngrep -n foo bar")
check "passes comment apostrophe before git commit -a and grep -n" '[ "$(output Bash "$cmd")" = "{}" ]'

# Deny reasons give both exits, plus -F/--body-file for --no-verify and separate -m/-F for -mnew.
r_nv=$(reason Bash 'git commit -m "mention --no-verify"')
check "no-verify reason gives both exits and -F/--body-file" \
  'case "$r_nv" in *"fix what the hook found"*"ask the maintainer to run the command themselves"*"-F"*"--body-file"*) true ;; *) false ;; esac'
r_attached=$(reason Bash 'git commit -mnew')
check "attached -mnew reason gives both exits and separate -m or -F" \
  'case "$r_attached" in *"fix what the hook found"*"ask the maintainer to run the command themselves"*"apart"*"-F"*) true ;; *) false ;; esac'
r_short=$(reason Bash 'git commit -n')
check "short -n reason gives both exits" \
  'case "$r_short" in *"fix what the hook found"*"ask the maintainer to run the command themselves"*) true ;; *) false ;; esac'
r_cfg=$(reason Bash 'git config core.hooksPath /dev/null')
check "config /dev/null reason gives both exits" \
  'case "$r_cfg" in *"fix what the hook found"*"ask the maintainer to run the command themselves"*) true ;; *) false ;; esac'

# hooks.json runs no-skipped-hooks on Bash only.
matches() { jq -e --arg t "$1" '[.hooks.PreToolUse[] | select(.hooks | map(.command | endswith("/hooks/no-skipped-hooks")) | any) | .matcher as $m | $t | test($m)] | any' "$root/hooks/hooks.json" >/dev/null; }
check "hooks.json runs it for Bash" 'matches Bash'
check "hooks.json does not run it for BashOutput or Read or MCP tools" \
  '! matches BashOutput && ! matches Read && ! matches mcp__github__merge_pull_request'

check "never invokes git" '[ ! -f "$STUB/calls" ]'

[ "$failures" -eq 0 ]
