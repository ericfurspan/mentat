# shellcheck shell=bash
# The installed git hooks. Sourced by bin/mentat and hooks/session-start.

# git_hooks_path: prints the hooks path agents' git uses from its GIT_CONFIG_* entries:
# MENTAT_GIT_HOOKS_DIR/hooks, else the value of the last core.hooksPath entry among
# GIT_CONFIG_COUNT, GIT_CONFIG_KEY_<n> and GIT_CONFIG_VALUE_<n> (keys match ignoring
# case, as git's do), with no trailing slash. Returns 1, printing nothing, when neither
# names one.
git_hooks_path() {
  local i=0 n=${GIT_CONFIG_COUNT:-0} k v hooks=""
  if [ -n "${MENTAT_GIT_HOOKS_DIR:-}" ]; then printf '%s/hooks\n' "${MENTAT_GIT_HOOKS_DIR%/}"; return 0; fi
  case "$n" in '' | *[!0-9]*) return 1 ;; esac
  while [ "$i" -lt "$n" ]; do
    k=GIT_CONFIG_KEY_$i v=GIT_CONFIG_VALUE_$i
    if [ "$(printf '%s' "${!k:-}" | tr '[:upper:]' '[:lower:]')" = core.hookspath ]; then hooks=${!v:-}; fi
    i=$((i + 1))
  done
  hooks=${hooks%/}
  [ -n "$hooks" ] || return 1
  printf '%s\n' "$hooks"
}

# git_hooks_dir: prints the folder agents' git takes its git hooks from: the parent of
# the hooks folder git_hooks_path names. Returns 1, printing nothing, when it names none.
git_hooks_dir() {
  local hooks
  hooks=$(git_hooks_path) || return 1
  case "$hooks" in */*) printf '%s\n' "${hooks%/*}" ;; *) printf '.\n' ;; esac
}

# git_hooks_copy <folder>: whether <folder> holds Mentat's own-hook.sh, so it is a copy
# of Mentat's git hooks to compare with Mentat's files. A folder without it, or missing,
# is something else's.
git_hooks_copy() { [ -f "$1/own-hook.sh" ]; }

# git_hooks_scan <Mentat folder> <installed folder>: compares, read-only, the installed
# copy with <Mentat folder>/git-hooks and sets t_nofolder (1 when the folder is
# missing), t_missing and t_differs (the files missing or not executable where the
# source is, and those that differ, each with a leading space) and t_tools (gitleaks
# and jq, which the scan needs, when not installed). 0 no problem, 1 some.
git_hooks_scan() {
  local src=$1/git-hooks dir=$2 f p
  t_nofolder="" t_missing="" t_differs="" t_tools=""
  if [ ! -d "$dir" ]; then t_nofolder=1
  else
    for p in "$src/scan" "$src/own-hook.sh" "$src"/hooks/*; do
      f=${p#"$src"/}
      if [ ! -f "$dir/$f" ] || { [ -x "$p" ] && [ ! -x "$dir/$f" ]; }; then t_missing+=" $f"
      elif ! cmp -s "$p" "$dir/$f"; then t_differs+=" $f"; fi
    done
  fi
  for f in gitleaks jq; do command -v "$f" >/dev/null 2>&1 || t_tools+=" $f"; done
  [ -z "$t_nofolder$t_missing$t_differs$t_tools" ]
}

# git_hooks_problems <Mentat folder> <installed folder>: prints one line per problem,
# naming the folder and each file. 0 none, 1 some.
git_hooks_problems() {
  local dir=$2 f IFS=$' \t\n'
  git_hooks_scan "$1" "$dir" && return 0
  [ -z "$t_nofolder" ] || printf 'the git hooks folder %s is missing, so agents'"'"' git runs no hooks\n' "$dir"
  [ -z "$t_missing" ] || printf 'the git hooks in %s are missing or not executable (%s), so agents'"'"' git may skip checks or the repository'"'"'s own hooks\n' "$dir" "${t_missing# }"
  [ -z "$t_differs" ] || printf 'the git hooks in %s differ from this copy of Mentat (%s), so agents'"'"' git runs other checks\n' "$dir" "${t_differs# }"
  for f in $t_tools; do
    printf '%s is not installed, so the git hooks in %s refuse every agent commit and push\n' "$f" "$dir"
  done
  return 1
}

# git_hooks_summary <Mentat folder> <installed folder>: prints one line of counts, with
# no folder or file names, so its length has a fixed bound. 0 no problem (nothing
# printed), 1 some.
git_hooks_summary() {
  local parts="" n IFS=$' \t\n'
  git_hooks_scan "$1" "$2" && return 0
  [ -z "$t_nofolder" ] || parts+=", the folder is missing"
  # shellcheck disable=SC2086 # counts the words of each list.
  n=$(set -- $t_missing; echo $#); [ "$n" = 0 ] || parts+=", $n missing or not executable"
  # shellcheck disable=SC2086
  n=$(set -- $t_differs; echo $#); [ "$n" = 0 ] || parts+=", $n changed"
  [ -z "$t_tools" ] || parts+=", not installed:$t_tools"
  printf 'the git hooks agents'"'"' git uses have problems (%s), so agents'"'"' commits and pushes may be refused or unchecked\n' "${parts#, }"
  return 1
}
