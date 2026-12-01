#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for how Mentat turns its git hooks on for agents' git: the line
# hooks/session-start appends to CLAUDE_ENV_FILE, and hooks/lib/git-env.sh, which that line
# sources before each Bash tool command. Session start runs on a copy of the plugin at a
# path with a space and a quote. Each case then sources the env file, as Claude Code does,
# in a new shell (macOS's bash 3.2, and zsh where installed: Claude Code runs commands in
# the user's shell) started with only the variables the case gives, temporary global and
# system git config, and a PATH of git and stub gitleaks and jq. Prints PASS/FAIL per case;
# exits 1 on any FAIL.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
failures=0
check() { if eval "$2"; then printf 'PASS: git-env %s\n' "$1"; else printf 'FAIL: git-env %s\n' "$1"; failures=$((failures + 1)); fi; }

base=$(mktemp -d)
trap 'rm -rf "$base"' EXIT
tmp="$(cd "$base" && pwd -P)/it's here"
plugin="$tmp/the plugin"
mkdir -p "$plugin" "$tmp/home"
cp -Rp "$root/hooks" "$root/lib" "$root/git-hooks" "$root/rules.md" "$plugin/"
hooks="$plugin/git-hooks/hooks"
global="$tmp/global" system="$tmp/system"
: >"$global"; : >"$system"
# Session start, too, runs with the test's own home and git config, and none inherited.
unset CLAUDE_ENV_FILE MENTAT_GIT_HOOKS_DIR MENTAT_GIT_HOOKS GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG GIT_CONFIG_NOSYSTEM XDG_CONFIG_HOME
export HOME="$tmp/home" GIT_CONFIG_GLOBAL="$global" GIT_CONFIG_SYSTEM="$system"
# Outside any repository, so no repository's own config is read.
cd "$tmp/home" || exit 1

# PATH folders: all (git, gitleaks and jq), nogitleaks and nojq.
for d in all nogitleaks nojq; do
  mkdir "$tmp/$d" && ln -s "$(command -v git)" "$tmp/$d/git"
  for t in gitleaks jq; do
    [ "$d" = "no$t" ] || { printf '#!/bin/sh\nexit 0\n' >"$tmp/$d/$t" && chmod +x "$tmp/$d/$t"; }
  done
done

# Session start writes the env file.
env_file="$tmp/env"
CLAUDE_ENV_FILE=$env_file "$plugin/hooks/session-start" >"$tmp/start" 2>"$tmp/start.err"; rc=$?
check "session start prints rules.md alone with an env file, exit 0, nothing on stderr" '[ "$rc" = 0 ] && cmp -s "$tmp/start" "$root/rules.md" && [ ! -s "$tmp/start.err" ]'
check "session start appends one line to the env file, holding no git setting's value" '[ "$(wc -l <"$env_file" | tr -d " ")" = 1 ] && ! grep -q GIT_CONFIG "$env_file" && grep -qF "/hooks/lib/git-env.sh" "$env_file"'
CLAUDE_ENV_FILE="$tmp/no folder/env" "$plugin/hooks/session-start" >"$tmp/start" 2>"$tmp/start.err"; rc=$?
check "session start with an env file it cannot write prints rules.md alone, exit 0, nothing on stderr" '[ "$rc" = 0 ] && cmp -s "$tmp/start" "$root/rules.md" && [ ! -s "$tmp/start.err" ]'
"$plugin/hooks/session-start" >"$tmp/start" 2>"$tmp/start.err"; rc=$?
check "session start with no env file prints rules.md alone, exit 0, nothing on stderr" '[ "$rc" = 0 ] && cmp -s "$tmp/start" "$root/rules.md" && [ ! -s "$tmp/start.err" ]'
# The same line twice, as after a resume.
twice="$tmp/env twice"
cat "$env_file" "$env_file" >"$twice"
# An env file another hook wrote first, its last line with no final newline.
unended="$tmp/env unended"
printf 'export EXTRA=example' >"$unended"
CLAUDE_ENV_FILE=$unended "$plugin/hooks/session-start" >/dev/null 2>&1
check "session start puts its line on a line of its own after a last line with no final newline" '[ "$(head -n 1 "$unended")" = "export EXTRA=example" ] && [ "$(wc -l <"$unended" | tr -d " ")" = 2 ] && [ "$(sed -n 2p "$unended")" = "$(cat "$env_file")" ]'
# A plugin copy removed after its session started.
gone="$tmp/gone plugin"
mkdir -p "$gone" && cp -Rp "$root/hooks" "$root/lib" "$root/git-hooks" "$root/rules.md" "$gone/"
CLAUDE_ENV_FILE="$tmp/env gone" "$gone/hooks/session-start" >/dev/null 2>&1
rm -rf "$gone"
# A session resumed after a plugin update, with the old version still on disk: the old
# version's line, then the new one's.
newer="$tmp/newer plugin"
mkdir -p "$newer" && cp -Rp "$root/hooks" "$root/lib" "$root/git-hooks" "$root/rules.md" "$newer/"
cp "$env_file" "$tmp/env updated"
CLAUDE_ENV_FILE="$tmp/env updated" "$newer/hooks/session-start" >/dev/null 2>&1
newer_hooks="$newer/git-hooks/hooks"

# The state a shell prints after sourcing: the count, each entry set at indexes 0 to 3,
# what git config core.hooksPath prints, and whether a function was left behind.
state_script='. "$1" || echo "source failed"; [ -z "${SOURCE_TWICE:-}" ] || . "$1"
{ printf "count=%s\n" "${GIT_CONFIG_COUNT-unset}"
  for i in 0 1 2 3; do
    eval "k=\${GIT_CONFIG_KEY_$i-} v=\${GIT_CONFIG_VALUE_$i-}"
    [ -z "$k$v" ] || printf "%s %s=%s\n" "$i" "$k" "$v"
  done
  printf "git=%s\n" "$(git config core.hooksPath 2>&1)"
  if type _mentat_git_env >/dev/null 2>&1; then echo "function left"; fi
} >&3'
# agent <shell> <PATH folder> <env file> [VAR=value ...]: sources the env file in a new
# shell; its state is in $tmp/state, anything else it printed in $tmp/out.
agent() {
  local sh=$1 path=$2 file=$3 flags=()
  shift 3
  case "$sh" in *zsh) flags=(-f) ;; esac
  env -i HOME="$tmp/home" PATH="$tmp/$path" GIT_CONFIG_GLOBAL="$global" GIT_CONFIG_SYSTEM="$system" "$@" \
    "$sh" ${flags[@]+"${flags[@]}"} -c "$state_script" sh "$file" 3>"$tmp/state" >"$tmp/out" 2>&1
  rc=$?
}
# Mentat's entry added at index $1 after the entries in $2, with git using it.
added() { # $1 index, $2 earlier entries (lines), or empty
  [ "$rc" = 0 ] && [ ! -s "$tmp/out" ] &&
    [ "$(cat "$tmp/state")" = "count=$(($1 + 1))
${2:+$2
}$1 core.hooksPath=$hooks
git=$hooks" ]
}
# Nothing added: the count and entries as given, and git's hooks path $2.
unchanged() { # $1 count and entry lines as given, $2 the hooks path git uses
  [ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ "$(cat "$tmp/state")" = "$1
git=$2" ]
}

shells=(/bin/bash)
if command -v zsh >/dev/null 2>&1; then shells+=("$(command -v zsh)"); fi
for sh in "${shells[@]}"; do
  n=${sh##*/}
  agent "$sh" all "$env_file"
  check "$n: with gitleaks and jq, no hooks path and MENTAT_GIT_HOOKS unset, Mentat's entry is added" 'added 0 ""'
  # git outside Claude Code, after that shell sourced the env file: a shell that never does.
  env -i HOME="$HOME" PATH="$tmp/all" GIT_CONFIG_GLOBAL="$global" GIT_CONFIG_SYSTEM="$system" git config core.hooksPath >"$tmp/out" 2>&1; rc=$?
  check "$n: after sourcing, git outside Claude Code is unchanged: no hooks path, and the git config files still empty" '[ "$rc" = 1 ] && [ ! -s "$tmp/out" ] && [ ! -s "$global" ] && [ ! -s "$system" ] && [ -z "$(ls -A "$HOME")" ]'
  agent "$sh" nogitleaks "$env_file"
  check "$n: without gitleaks nothing is added" 'unchanged count=unset ""'
  agent "$sh" nojq "$env_file"
  check "$n: without jq nothing is added" 'unchanged count=unset ""'
  for v in "" on off; do
    agent "$sh" all "$env_file" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=Core.HooksPath GIT_CONFIG_VALUE_0=/other/hooks MENTAT_GIT_HOOKS=$v
    check "$n: a core.hooksPath already in GIT_CONFIG_* is kept and nothing is added (MENTAT_GIT_HOOKS=$v)" 'unchanged "count=1
0 Core.HooksPath=/other/hooks" /other/hooks'
  done
  for scope in global system; do
    f=$global; [ "$scope" = global ] || f=$system
    printf '[core]\n\thooksPath = /%s/hooks\n' "$scope" >"$f"
    agent "$sh" all "$env_file"
    check "$n: a $scope core.hooksPath is left alone and nothing is added" 'unchanged count=unset "/$scope/hooks"'
    agent "$sh" all "$env_file" MENTAT_GIT_HOOKS=on
    check "$n: a $scope core.hooksPath with MENTAT_GIT_HOOKS=on gets Mentat's entry" 'added 0 ""'
    printf '[core]\n\thooksPath =\n' >"$f"
    agent "$sh" all "$env_file"
    check "$n: an empty $scope core.hooksPath is left alone and nothing is added" 'unchanged count=unset ""'
    agent "$sh" all "$env_file" MENTAT_GIT_HOOKS=on
    check "$n: an empty $scope core.hooksPath with MENTAT_GIT_HOOKS=on gets Mentat's entry" 'added 0 ""'
    : >"$f"
  done
  # GIT_CONFIG_NOSYSTEM, a boolean as git reads one, makes git ignore the system config.
  printf '[core]\n\thooksPath = /system/hooks\n' >"$system"
  for v in true 1 yes; do
    agent "$sh" all "$env_file" GIT_CONFIG_NOSYSTEM=$v
    check "$n: a system core.hooksPath git ignores (GIT_CONFIG_NOSYSTEM=$v) does not stop Mentat's entry" 'added 0 ""'
  done
  for v in false 0 ""; do
    agent "$sh" all "$env_file" GIT_CONFIG_NOSYSTEM=$v
    check "$n: a system core.hooksPath git reads (GIT_CONFIG_NOSYSTEM=$v) is left alone" 'unchanged count=unset /system/hooks'
  done
  : >"$system"
  printf '[include]\n\tpath = %s\n' "$tmp/included" >"$global"
  printf '[core]\n\thooksPath = /included/hooks\n' >"$tmp/included"
  agent "$sh" all "$env_file"
  check "$n: a global core.hooksPath from an included file is left alone" 'unchanged count=unset /included/hooks'
  : >"$global"
  agent "$sh" all "$env_file" MENTAT_GIT_HOOKS=off
  check "$n: MENTAT_GIT_HOOKS=off adds nothing" 'unchanged count=unset ""'
  agent "$sh" all "$env_file" MENTAT_GIT_HOOKS=
  check "$n: MENTAT_GIT_HOOKS set but empty counts as unset" 'added 0 ""'
  for c in abc -1 1x; do
    agent "$sh" all "$env_file" GIT_CONFIG_COUNT=$c
    check "$n: GIT_CONFIG_COUNT=$c, not a whole number, adds nothing" '[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ "$(head -n 1 "$tmp/state")" = "count=$c" ] && ! grep -q "^0 " "$tmp/state"'
  done
  agent "$sh" all "$env_file" SOURCE_TWICE=1
  check "$n: the line sourced twice in one shell adds one entry" 'added 0 ""'
  agent "$sh" all "$unended"
  check "$n: an env file whose last line had no final newline still sources, and Mentat's entry is added" 'added 0 ""'
  agent "$sh" all "$twice"
  check "$n: the line twice in the env file adds one entry" 'added 0 ""'
  agent "$sh" all "$env_file" GIT_CONFIG_COUNT=02 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=t GIT_CONFIG_KEY_1=core.editor GIT_CONFIG_VALUE_1=true
  check "$n: entries settings gained are kept, and Mentat's goes after them" 'added 2 "0 user.name=t
1 core.editor=true"'
  agent "$sh" all "$tmp/env updated"
  check "$n: lines naming two plugin copies give one entry, naming the later one" '[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ "$(cat "$tmp/state")" = "count=1
0 core.hooksPath=$newer_hooks
git=$newer_hooks" ]'
  agent "$sh" all "$tmp/env updated" SOURCE_TWICE=1
  check "$n: lines naming two plugin copies, sourced twice, still give one entry naming the later one" '[ "$rc" = 0 ] && [ ! -s "$tmp/out" ] && [ "$(cat "$tmp/state")" = "count=1
0 core.hooksPath=$newer_hooks
git=$newer_hooks" ]'
  agent "$sh" all "$tmp/env updated" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$hooks"
  check "$n: an entry set by something else that names a plugin copy is not taken for Mentat's own, and is kept" 'unchanged "count=1
0 core.hooksPath=$hooks" "$hooks"'
  agent "$sh" all "$tmp/env gone"
  check "$n: a line whose script is gone does nothing and prints nothing" 'unchanged count=unset ""'
done

[ "$failures" -eq 0 ]
