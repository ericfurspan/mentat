# shellcheck shell=bash
# The mentat-git step for a mentat command that failed where it cannot reach GitHub or write
# the git directory, as in a sandbox (docs/adr/0027). Sourced by bin/mentat and by the
# reviewers module's entries it hands commands to with exec, each setting gate_args to the
# mentat command's own arguments; the exit below then calls gate_hint with them after an exit
# with neither 0 nor 64. mentat-git sources Mentat's libraries but never this one, so nothing
# here runs inside the gate.

# Each exit of the shell itself, not of a subshell (BASH_SUBSHELL, which bash 3.2 has), with a
# status but 0 and 64 first runs gate_hint with gate_args; with none set, it prints nothing.
gate_args=()
# shellcheck disable=SC2329 # Every exit after this file is sourced runs it.
exit() {
  local rc=$?
  [ $# -eq 0 ] || rc=$1
  if [ "$BASH_SUBSHELL" = 0 ] && [ "$rc" != 0 ] && [ "$rc" != 64 ]; then
    gate_hint ${gate_args[@]+"${gate_args[@]}"}
  fi
  builtin exit "$rc"
}

# gate_quote <word>: the word as a shell reads it back, quoted only when it needs it.
gate_quote() {
  case "$1" in
    '' | *[!A-Za-z0-9_./:@,=+%-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf '%s' "$1" ;;
  esac
}
# gate_words <word>...: the words, each quoted as it needs, separated by spaces.
gate_words() {
  local w out=""
  for w in "$@"; do out="$out${out:+ }$(gate_quote "$w")"; done
  printf '%s' "$out"
}

# gate_step <mentat arguments>...: sets gate_kind (git: the command writes the git directory
# and reaches no GitHub; github: it reaches GitHub, and may write the git directory; empty:
# neither, so no step is named), and gate_cmd (the mentat-git step with the same arguments and
# --agent, empty when mentat-git has none yet) and gate_what (the command, for the message).
gate_step() {
  local agent='--agent <your name>' group=${1:-} verb=${2:-} title="" head="" file="" draft="" ci="" n="" outside="" lead=claude
  gate_kind=github gate_cmd="" gate_what="mentat $(gate_words "${@:1:2}")"
  case "$group" in
    ci | build-record | wait-merge)
      shift
      gate_what="mentat $group"
      gate_cmd="mentat-git $group $(gate_words "$@") $agent" ;;
    status)
      gate_what="mentat status with these options"
      shift
      if [ $# -eq 1 ]; then gate_cmd="mentat-git status $(gate_words "$1") $agent"
      elif [ $# -eq 3 ] && [ "$2" = --request ]; then gate_cmd="mentat-git status $(gate_words "$1") $agent --request < $(gate_quote "$3")"; fi ;;
    review)
      # mentat review's arguments, which review_args checked.
      gate_what="mentat review"
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --outside) gate_what="mentat review --outside" outside="--outside "; shift ;;
          --request) file=$2; shift 2 ;;
          --require-ci) ci=" --require-ci"; shift ;;
          *) n=$1; shift ;;
        esac
      done
      gate_cmd="mentat-git review $outside$(gate_words "$n") $agent$ci"
      [ -z "$file" ] || gate_cmd="$gate_cmd --request < $(gate_quote "$file")" ;;
    takeover | publish) gate_what="mentat $group" ;;
    # It reads no GitHub through gh, but checks a commit out in a worktree of its own. Its
    # arguments, which second_opinion checked: [--lead <name>] <idea file>, the lead claude
    # when not given.
    second-opinion)
      gate_kind=git gate_what="mentat second-opinion"
      shift
      if [ "${1:-}" = --lead ]; then lead=$2; shift 2; fi
      gate_cmd="mentat-git second-opinion --lead $(gate_quote "$lead") $agent < $(gate_quote "${1:-}")" ;;
    worktree)
      gate_what="this form of mentat worktree $(gate_quote "$verb")"
      shift 2
      case "$verb" in
        branch) gate_kind=git; [ $# -ne 1 ] || gate_cmd="mentat-git worktree $(gate_words "$1") $agent" ;;
        merge) gate_kind=git; [ $# -lt 1 ] || gate_cmd="mentat-git combine $agent $(gate_words "$@")" ;;
        cleanup) [ $# -ne 2 ] || gate_cmd="mentat-git cleanup $(gate_words "$1" "$2") $agent" ;;
        *) gate_kind="" ;;
      esac ;;
    issue)
      shift 2
      [ "$verb" != view ] || gate_cmd="mentat-git issue view $(gate_words "$@") $agent" ;;
    pr)
      case "$verb" in ready | close | comment | edit | create) gate_what="this form of mentat pr $verb" ;; esac
      shift 2
      case "$verb" in
        view | diff) gate_cmd="mentat-git pr $verb $(gate_words "$@") $agent" ;;
        ready) [ $# -ne 1 ] || gate_cmd="mentat-git pr ready $(gate_words "$1") $agent" ;;
        close) [ $# -ne 1 ] || gate_cmd="mentat-git pr close $(gate_words "$1") $agent" ;;
        comment | edit | create)
          # gh's own options as the skills pass them; any other leaves no step to name.
          [ "$verb" = create ] || { n=${1:-}; [ $# -eq 0 ] || shift; }
          while [ $# -gt 0 ]; do
            case "$1" in
              --title | -t) [ $# -ge 2 ] || return 0; title=$2; shift 2 ;;
              --head | -H) [ $# -ge 2 ] || return 0; head=$2; shift 2 ;;
              --body-file | -F) [ $# -ge 2 ] || return 0; file=$2; shift 2 ;;
              --draft | -d) draft=" --draft"; shift ;;
              *) return 0 ;;
            esac
          done
          case "$verb" in
            comment) [ -n "$n" ] && [ -n "$file" ] && [ -z "$title$head$draft" ] || return 0
              gate_cmd="mentat-git pr comment $(gate_words "$n") $agent < $(gate_quote "$file")" ;;
            edit) [ -n "$n" ] && [ -n "$title$file" ] && [ -z "$head$draft" ] || return 0
              gate_cmd="mentat-git pr edit $(gate_words "$n") $agent"
              [ -z "$title" ] || gate_cmd="$gate_cmd --title $(gate_quote "$title")"
              [ -z "$file" ] || gate_cmd="$gate_cmd --body < $(gate_quote "$file")" ;;
            create) [ -n "$head" ] && [ -n "$title" ] && [ -n "$file" ] || return 0
              gate_cmd="mentat-git pr create $(gate_words "$head") $agent --title $(gate_quote "$title")$draft < $(gate_quote "$file")" ;;
          esac ;;
      esac ;;
    api) gate_what="mentat api" ;;
    *) gate_kind="" ;;
  esac
  return 0
}

# gate_gh_why: why gh cannot reach the repository's GitHub host here (it is not installed, or
# it has no sign-in for that host: no entry for it in its hosts.yml and none of the token
# variables gh reads for it), else nothing. The host is origin's, as git reads its URL, in
# lowercase; github.com where origin has none (no origin, a local path or file://). An ssh
# URL's host may be an ssh config alias gh maps to another host, so there any entry counts.
gate_gh_why() {
  local cfg=${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml url host="" ssh=no token
  if ! command -v gh >/dev/null 2>&1; then
    printf 'gh is not installed here'
    return 0
  fi
  url=$(git remote get-url origin 2>/dev/null) || url=""
  case "$url" in
    file://*) ;;
    *://*)
      host=${url#*://} host=${host%%/*} host=${host##*@} host=${host%%:*}
      case "$url" in ssh://* | git+ssh://* | ssh+git://*) ssh=yes ;; esac ;;
    # git's scp-like form, [user@]host:path, has no slash before its first colon.
    *:*) case "${url%%:*}" in */*) ;; *) host=${url%%:*} host=${host##*@} ssh=yes ;; esac ;;
  esac
  host=$(printf '%s' "${host:-github.com}" | tr '[:upper:]' '[:lower:]')
  # gh's token variables: GH_TOKEN and GITHUB_TOKEN for github.com, a ghe.com subdomain or
  # github.localhost; GH_ENTERPRISE_TOKEN and GITHUB_ENTERPRISE_TOKEN for any other host.
  case "$host" in
    github.com | *.ghe.com | github.localhost) token=${GH_TOKEN:-}${GITHUB_TOKEN:-} ;;
    *) token=${GH_ENTERPRISE_TOKEN:-}${GITHUB_ENTERPRISE_TOKEN:-} ;;
  esac
  [ -z "$token" ] || return 0
  ! grep -qixF "$host:" "$cfg" 2>/dev/null || return 0
  [ "$ssh" = no ] || ! grep -q '^[^[:space:]#][^:]*:' "$cfg" 2>/dev/null || return 0
  printf 'gh has no %s sign-in here' "$host"
}

# gate_why <git|github>: why a command of that kind cannot run here as in a sandbox: this
# process cannot write the repository's git directory, or, for github, gate_gh_why's reason.
# Prints nothing otherwise.
gate_why() {
  local common probe
  if common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$common" ]; then
    if probe=$(mktemp "$common/mentat-probe.XXXXXX" 2>/dev/null); then
      rm -f "$probe"
    else
      printf 'this process cannot write the git directory %s' "$common"
      return 0
    fi
  fi
  [ "$1" != github ] || gate_gh_why
}

# gate_hint <mentat arguments>...: after the command failed, when gate_why gives a reason for
# its kind, prints the mentat-git step to run instead, or that mentat-git has none yet.
# Prints nothing otherwise.
gate_hint() {
  local why
  gate_step "$@"
  [ -n "$gate_kind" ] || return 0
  why=$(gate_why "$gate_kind")
  [ -n "$why" ] || return 0
  if [ -n "$gate_cmd" ]; then
    # shellcheck disable=SC2016 # The backticks are printed.
    printf 'mentat: %s; run `%s` instead\n' "$why" "$gate_cmd" >&2
  else
    printf 'mentat: %s, and mentat-git has no step for %s yet\n' "$why" "$gate_what" >&2
  fi
}
