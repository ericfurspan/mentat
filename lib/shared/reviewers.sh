# shellcheck shell=bash
# Which outside reviewers run here, from the settings file and the repository's list, and
# mentat reviewers. Sourced by lib/shared.sh.

# Whether outside reviewers are on in the repository at top level $1, and which ones run there.
# The list is MENTAT_REVIEWERS in the settings file (lib/review.sh review_config), the same for
# every repository; no file or no list lists none. A repository only narrows it, with the
# string env.MENTAT_REVIEWERS of its .claude/settings.json on origin's default branch, read
# whether or not that file turns any module on: off alone is off (none runs); else names of
# lowercase letters, digits and hyphens separated by commas or whitespace keep only the file's
# names among them, in the file's order; no such file, no key, an empty value or one of only
# separators keeps the file's list whole. A committed list that cannot be read so (the file
# not one object, env not an object, a value that is not a string, a name with another
# character), or a settings file with a fault, makes the state unknown, so no outside reviewer
# runs. The working tree, local and user settings, the process environment and other branches
# never count. MENTAT_SECURITY_REVIEWERS in the settings file, the reviewers for a
# security-sensitive change, is narrowed the same way. Sets the caller's reviewers (on, off or
# unknown), reviewers_list (the names, separated by spaces; empty unless on),
# reviewers_security_list (the same for MENTAT_SECURITY_REVIEWERS), reviewers_why (why it is unknown, else empty) and
# reviewers_def (the default branch, or empty when none was found). The default branch is the one the remote
# names, else the local origin/HEAD. It is fetched into a ref of this run's own deleted once
# read, so origin/<default> and git's record of the last fetch stay as they are; a failed fetch is unknown, never a
# stale local origin/<default>. Call it before setting an EXIT trap: it sets and clears its own.
reviewers_state() { # $1 top level
  local top=$1 ref="refs/mentat/reviewers-$$"
  reviewers=unknown reviewers_list="" reviewers_security_list="" reviewers_why="" reviewers_def=""
  if ! command -v jq >/dev/null 2>&1; then reviewers_why="jq is not installed"; return 0; fi
  if ! git -C "$top" remote get-url origin >/dev/null 2>&1; then reviewers_why="the checkout has no origin remote"; return 0; fi
  reviewers_def=$(default_branch "$top")
  if [ -z "$reviewers_def" ]; then reviewers_why="origin's default branch could not be found"; return 0; fi
  # shellcheck disable=SC2064 # expand now, so the paths are fixed when the trap is set
  trap "git -C $(printf %q "$top") update-ref -d $(printf %q "$ref") >/dev/null 2>&1" EXIT
  if GIT_TERMINAL_PROMPT=0 git -C "$top" fetch -q --no-tags --no-write-fetch-head --refmap= origin "+refs/heads/$reviewers_def:$ref" >/dev/null 2>&1; then
    reviewers_read "$top" "$ref"
  else
    reviewers_why="origin's default branch $reviewers_def could not be fetched"
  fi
  git -C "$top" update-ref -d "$ref" >/dev/null 2>&1
  trap - EXIT
}
# Reads .claude/settings.json from ref $2 in the repository at $1, for reviewers_state:
# a regular file holding one JSON object. A pipe, not a here-string: mentat check calls it.
reviewers_read() { # $1 top level, $2 ref
  local entry got f=".claude/settings.json on $reviewers_def"
  if ! entry=$(git -C "$1" ls-tree "$2" -- .claude/settings.json 2>/dev/null); then
    reviewers_why="the files on $reviewers_def could not be listed"; return 0
  fi
  if [ -z "$entry" ]; then reviewers_settings all "$f"; return 0; fi
  case "$entry" in
    "100644 blob "* | "100755 blob "*) ;;
    *) reviewers_why="$f is not a regular file"; return 0 ;;
  esac
  # jq -s reads every JSON value in the file into one array, so an empty file or more
  # than one value is not one object. has() tells an absent key from a null value.
  if ! got=$(git -C "$1" cat-file blob "$2:.claude/settings.json" 2>/dev/null | reviewers_settings_jq); then
    reviewers_why="$f could not be read as JSON"; return 0
  fi
  reviewers_settings "$got" "$f"
}
# A repository's settings file on standard input as one word for reviewers_settings: all (the
# settings file's list whole), off (also for a committed list of no names), only (with " " and
# the names it keeps), or why it is unknown.
reviewers_settings_jq() {
  jq -rs '
    if length != 1 or (.[0] | type) != "object" then "not-object"
    else .[0] as $s
      | if ($s | has("env")) | not then "all"
        elif ($s.env | type) != "object" then "env-not-object"
        elif ($s.env | has("MENTAT_REVIEWERS")) | not then "all"
        elif ($s.env.MENTAT_REVIEWERS | type) != "string" then "list-not-string"
        else [$s.env.MENTAT_REVIEWERS | splits("[,\\s]+") | select(length > 0)] as $t
          | if $t == [] or $t == ["off"] then "off"
            elif any($t[]; test("^[a-z0-9-]+$") | not) then "list-bad-name"
            else "only " + ($t | join(" ")) end
        end
    end' 2>/dev/null
}
# reviewers_settings <reviewers_settings_jq word> <the file, as named in why>: sets reviewers,
# reviewers_list, reviewers_security_list and reviewers_why from it and the settings file's lists
# (reviewers_file).
reviewers_settings() {
  local n
  case "$1" in
    all) reviewers_file && reviewers=on reviewers_list=$config_reviewers reviewers_security_list=${config_security_reviewers:-} ;;
    "only "*)
      reviewers_file || return 0
      reviewers=on
      for n in $config_reviewers; do
        case " ${1#only } " in *" $n "*) reviewers_list="$reviewers_list${reviewers_list:+ }$n" ;; esac
      done
      for n in ${config_security_reviewers:-}; do
        case " ${1#only } " in *" $n "*) reviewers_security_list="$reviewers_security_list${reviewers_security_list:+ }$n" ;; esac
      done ;;
    off) reviewers=off ;;
    not-object) reviewers_why="$2 is not one JSON object" ;;
    env-not-object) reviewers_why="env in $2 is not an object" ;;
    list-not-string) reviewers_why="MENTAT_REVIEWERS in $2 is not a string" ;;
    list-bad-name) reviewers_why="MENTAT_REVIEWERS in $2 holds a name with characters other than lowercase letters, digits and hyphens" ;;
    *) reviewers_why="$2 could not be read as JSON" ;;
  esac
}
# reviewers_file: the settings file's list in config_reviewers, read now (lib/review.sh
# review_config_try) unless a review or mentat-git read it already; returns 1, with reviewers_why
# naming the fault, when the file has one.
reviewers_file() {
  [ -z "${review_config_read:-}" ] || return 0
  review_config_try && return 0
  # shellcheck disable=SC2154 # config_why is set by review_config_try
  reviewers_why=$config_why
  return 1
}
# reviewers_state for the top level of the current directory: unknown outside a git repository.
reviewers_here() {
  local top
  if ! top=$(git rev-parse --show-toplevel 2>/dev/null) || [ -z "$top" ]; then
    reviewers=unknown reviewers_list="" reviewers_security_list="" reviewers_why="not inside a git repository" reviewers_def=""
    return 0
  fi
  reviewers_state "$top"
}
# reviewers_github <owner/name> <error file>: as reviewers_state, from .claude/settings.json on
# the default branch github.com reports for the repository, read now with gh_call, writing
# nothing but the error file, which holds the read's errors: the settings file's list whole
# when github.com has no such file, unknown when a read fails or the file is not a regular file.
reviewers_github() {
  local def ref got f
  reviewers=unknown reviewers_list="" reviewers_security_list="" reviewers_why="" reviewers_def=""
  def=$(gh_call api "repos/$1" --jq .default_branch 2>/dev/null) && [ -n "$def" ] ||
    { reviewers_why="the default branch of $1 could not be read from github.com"; return 0; }
  reviewers_def=$def f=".claude/settings.json on $def"
  ref=$(jq -rn --arg b "$def" '$b | @uri') || { reviewers_why="$f could not be read from github.com"; return 0; }
  if ! got=$(gh_call api "repos/$1/contents/.claude/settings.json?ref=$ref" 2>"$2"); then
    if grep -q '(HTTP 404)' "$2"; then reviewers_settings all "$f"; else reviewers_why="$f could not be read from github.com"; fi
    return 0
  fi
  [ "$(jq -r 'if type == "object" then .type // "" else "" end' <<<"$got" 2>/dev/null)" = file ] ||
    { reviewers_why="$f is not a regular file"; return 0; }
  if ! got=$(jq -j 'if .encoding == "base64" then .content | gsub("[\\n\\r ]"; "") | @base64d else error("encoding") end' <<<"$got" 2>/dev/null | reviewers_settings_jq); then
    reviewers_why="$f could not be read as JSON"; return 0
  fi
  reviewers_settings "$got" "$f"
}
# The path of the reviewers module's entry mentat-$1: the copy that ships with this core
# while it exists, else the one on PATH; returns 1 with neither. Reads the caller's root
# (bin/mentat's folder) or MENTAT_ROOT.
module_entry() {
  local entry="mentat-$1" r=${root:-${MENTAT_ROOT:-}}
  if [ -n "$r" ] && [ -x "$r/plugins/mentat-reviewers/bin/$entry" ]; then printf '%s\n' "$r/plugins/mentat-reviewers/bin/$entry"; return 0; fi
  command -v "$entry" 2>/dev/null
}
# For outside reviewers on here with names listed (reviewers_here first), sets the caller's
# reviewers_lines: one "<available|unavailable|skipped> <name> <why>" line per name listed in
# reviewers_list, then in reviewers_security_list, each once, in the lists' order, from the
# module's offline checks (mentat-reviewer-list), which run no reviewer. Without the module
# every listed name is unavailable.
reviewers_listing() {
  local entry n all=" "
  reviewers_lines=""
  if [ "$reviewers" != on ] || [ -z "$reviewers_list" ]; then return 0; fi
  for n in $reviewers_list ${reviewers_security_list:-}; do
    case "$all" in *" $n "*) ;; *) all="$all$n " ;; esac
  done
  if entry=$(module_entry reviewer-list) && [ -n "$entry" ]; then
    # shellcheck disable=SC2086 # the list is plain names
    if reviewers_lines=$(MENTAT_ROOT=${root:-${MENTAT_ROOT:-}} "$entry" $all); then return 0; fi
    reviewers_lines="" n="the mentat-reviewers module could not check it"
  else
    n="the mentat-reviewers module was not found"
  fi
  for entry in $all; do reviewers_lines="$reviewers_lines${reviewers_lines:+$'\n'}unavailable $entry $n"; done
}
# Prints listing line $1 as mentat reviewers shows it: "<name>: available", "<name>: not
# available (<why>)" or "<name>: skipped (<why>)".
reviewers_line() {
  local state=${1%% *} rest=${1#* } name why
  name=${rest%% *} why=${rest#* }
  [ "$why" != "$rest" ] || why=""
  case "$state" in
    available) printf '%s: available\n' "$name" ;;
    unavailable) printf '%s: not available (%s)\n' "$name" "$why" ;;
    skipped) printf '%s: skipped (%s)\n' "$name" "$why" ;;
  esac
}
# mentat reviewers: the switch here and its list, exit 0 for each state. The first line is
# "reviewers: off", "reviewers: unknown - <why>", "reviewers: on, none listed" or
# "reviewers: on", the last followed by a line per listed name (reviewers_line).
reviewers_command() {
  local l
  [ $# -eq 0 ] || die "usage: mentat reviewers" 64
  reviewers_here
  case "$reviewers" in
    unknown) printf 'reviewers: unknown - %s\n' "$reviewers_why"; return 0 ;;
    off) printf 'reviewers: off\n'; return 0 ;;
  esac
  if [ -z "$reviewers_list" ]; then printf 'reviewers: on, none listed\n'; return 0; fi
  printf 'reviewers: on\n'
  reviewers_listing
  while IFS= read -r l; do [ -z "$l" ] || reviewers_line "$l"; done <<<"$reviewers_lines"
}
# Exits 6 with $1 (what did not happen) and why, before anything is sent or posted, unless
# outside reviewers are on here with at least one name listed. Sets what reviewers_here sets.
reviewers_gate() {
  reviewers_here
  case "$reviewers" in
    off) die "$1: outside reviewers are off in this repository (MENTAT_REVIEWERS in .claude/settings.json on $reviewers_def is off)" 6 ;;
    unknown) die "$1: outside reviewers are unknown in this repository ($reviewers_why), so none runs" 6 ;;
  esac
  [ -n "$reviewers_list" ] || die "$1: outside reviewers are on in this repository, none listed ($(reviewers_none_why))" 6
}
# Why none is listed here, for a message: the settings file lists none, or the repository's
# committed list keeps none of its names.
reviewers_none_why() {
  # shellcheck disable=SC2088 # The path as the user writes it.
  if [ -z "${config_reviewers:-}" ]; then printf '%s' "MENTAT_REVIEWERS in ~/.config/mentat/config.json lists none"
  else printf '%s' "MENTAT_REVIEWERS in .claude/settings.json on $reviewers_def keeps none of the names ~/.config/mentat/config.json lists"; fi
}
