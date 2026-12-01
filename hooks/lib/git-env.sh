# shellcheck shell=bash
# Turns Mentat's git hooks on for agents' git. hooks/session-start appends a line to
# Claude Code's session env file that sources this file, with Mentat's git hooks folder
# as its one argument, before each Bash tool command, in the shell that runs it (bash or
# zsh), so it is written for both. It adds one core.hooksPath entry naming that folder at
# the next GIT_CONFIG_* index, keeping every entry already there, unless:
# MENTAT_GIT_HOOKS is off; gitleaks or jq is not installed; GIT_CONFIG_COUNT is set but
# not a whole number; a core.hooksPath entry is already in GIT_CONFIG_* (another tool's,
# or this file's, sourced before in the same shell); or, unless MENTAT_GIT_HOOKS is on,
# the global or system git config sets core.hooksPath. It writes nothing, prints
# nothing, and leaves no function or variable but the entry behind. lib/check.sh says
# why the entry is missing.
_mentat_git_env() {
  local hooks=$1 mode=${MENTAT_GIT_HOOKS:-auto} n=${GIT_CONFIG_COUNT:-0} i=0 k=""
  [ "$mode" != off ] && [ -n "$hooks" ] || return 0
  case "$n" in *[!0-9]*) return 0 ;; esac
  # A leading 0 would read as octal.
  while :; do case "$n" in 0?*) n=${n#0} ;; *) break ;; esac; done
  command -v gitleaks >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
  while [ "$i" -lt "$n" ]; do
    eval "k=\${GIT_CONFIG_KEY_$i:-}"
    case "$k" in [Cc][Oo][Rr][Ee].[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]) return 0 ;; esac
    i=$((i + 1))
  done
  if [ "$mode" != on ]; then
    [ -z "$(git config --global --includes --get core.hooksPath 2>/dev/null)" ] &&
      [ -z "$(git config --system --includes --get core.hooksPath 2>/dev/null)" ] || return 0
  fi
  eval "export GIT_CONFIG_KEY_$n=core.hooksPath GIT_CONFIG_VALUE_$n=\"\$hooks\""
  export GIT_CONFIG_COUNT=$((n + 1))
}
_mentat_git_env "${1:-}"
unset -f _mentat_git_env
