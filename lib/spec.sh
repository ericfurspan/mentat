# shellcheck shell=bash
# mentat spec check <draft> [<approved fingerprint>]: the local mistake net before a planning
# draft (skills/plan) is published as an item's spec. It writes nothing and reads no tracker
# (only, on a public-text hit, the repository's visibility).
# mentat spec dir [--local]: prints the drafts folder, created when missing, after the same folder
# checks, so a draft is written only there; with --local, the subfolder <owner>/<repo> of it that
# holds the drafts of this repository's local backlog items (skills/backlog/local.md), the
# repository the pull requests target, as gh names it (repo_slug): 1 a folder inside a git work
# tree, or with --local a repository gh cannot name, 2 when the settings file cannot be read or
# the folder cannot be made, 64 usage.
#
# The drafts folder is drafts_dir in ~/.config/mentat/config.json (lib/review.sh review_config),
# else $XDG_DATA_HOME/mentat/drafts, else ~/.local/share/mentat/drafts. The publishable text is
# the draft without its title line (a first line starting "# ") and the blank lines right after
# it, and without its "## Clarifications" section, from that heading to the next "## " heading
# or the end. A line inside a fenced code block (``` or ~~~, at any indent) is never a marker or a heading.
#
# Refuses (1) when the drafts folder is missing or inside a git work tree, the draft is neither
# in it nor in a folder two levels below it (<owner>/<repo>, a local item's), a [NEEDS
# CLARIFICATION marker is left outside a fence, the publishable text is blank, or
# its fingerprint (mentat fingerprint's) differs from the approved one. With no approved
# fingerprint it prints that fingerprint, after, for a draft in the drafts folder itself (not a
# local item's), the public-text check mentat issue create runs (lib/github.sh gh_public_check,
# with HOME's private word list): a local path or a private word is refused (1), naming its
# category and never the match, unless GitHub confirms private the repository an issue create
# with no -R goes to (gp_private), a read that fails counting as public. With one, on a pass, it
# prints the publishable text. 2 when the draft or the settings file cannot be read, 64 usage.

spec_usage="usage: mentat spec check <draft> [<approved fingerprint>] | mentat spec dir [--local]"

spec_command() {
  local spec_folder spec_real slug
  case "${1:-}" in
    check) shift; spec_check "$@" ;;
    dir)
      case "$#:${2:-}" in
        1:) spec_dir create; printf '%s\n' "$spec_folder" ;;
        2:--local)
          slug=$(repo_slug) || die "could not read the repository with gh, which names the local drafts' folder" 1
          spec_dir create
          (umask 077 && mkdir -p -- "$spec_folder/$slug") || die "could not create the drafts folder: $spec_folder/$slug" 2
          printf '%s\n' "$spec_folder/$slug" ;;
        *) die "$spec_usage" 64 ;;
      esac ;;
    *) die "$spec_usage" 64 ;;
  esac
}

# repo_slug: prints the repository the pull requests target, as gh repo view names it, the
# source mentat review, status and ready read, as <owner>/<repo>, lowercased, as GitHub's names
# are case-insensitive, so a fork or a renamed repository names the same folder there and here;
# 1 when gh cannot read it or names no repository.
repo_slug() {
  local name
  name=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || return 1
  slug_check "$name"
}
# slug_check <owner/repo>: prints it lowercased when it is one GitHub repository's name, each
# part letters, digits, ., _ and -, the owner not starting with . or - and the repository not
# . or .. (such as .github, as GitHub allows); else 1.
slug_check() {
  local o=${1%%/*} r=${1#*/}
  case "$1" in */*/* | *[!A-Za-z0-9._/-]*) return 1 ;; esac
  [ "$o" != "$1" ] && [ -n "$o" ] && [ -n "$r" ] || return 1
  case "$o" in .* | -*) return 1 ;; esac
  case "$r" in . | ..) return 1 ;; esac
  printf '%s\n' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# spec_dir [create]: sets spec_folder to the drafts folder as configured and spec_real to its
# real path, after private_dir's checks.
# shellcheck disable=SC2154 # config_why and config_drafts_dir are set by review_config_try
spec_dir() {
  review_config_try || die "$config_why; nothing checked" 2
  private_dir "drafts folder" drafts_dir "$config_drafts_dir" drafts draft "${1:-}"
  spec_folder=$private_folder spec_real=$private_real
}

# private_dir <name> <key> <configured folder> <leaf> <what it holds> [create|check]: sets
# private_folder to the folder <key> configures, else $XDG_DATA_HOME/mentat/<leaf>, else
# ~/.local/share/mentat/<leaf>, and private_real to its real path, refusing one inside a git
# work tree, where <what it holds> could be committed. A missing folder is refused, or with
# create made, private to the user, once its nearest existing parent passes the same check;
# with check, that parent is checked and private_real left empty.
# The drafts folder (spec_dir) and the local backlog (lib/item.sh) are checked alike.
private_dir() {
  local name=$1 key=$2 dir=$3 leaf=$4 what=$5 probe where
  command -v git >/dev/null 2>&1 || die "git is not installed, which the check needs" 2
  if [ -z "$dir" ]; then
    case "${XDG_DATA_HOME:-}" in
      /*) dir=$XDG_DATA_HOME/mentat/$leaf ;;
      *) [ -n "${HOME:-}" ] || die "HOME is not set, so the $name is unknown" 2
        dir=$HOME/.local/share/mentat/$leaf ;;
    esac
  fi
  probe=$dir
  if [ -n "${6:-}" ]; then
    while [ ! -d "$probe" ]; do probe=$(dirname -- "$probe"); done
  fi
  private_real=$(unset CDPATH; cd -P -- "$probe" 2>/dev/null && pwd -P) || die "the $name does not exist: $dir" 1
  # Only the folder's own place decides, never a repository this environment points git at.
  where=$(unset GIT_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES; GIT_DISCOVERY_ACROSS_FILESYSTEM=1 git -C "$private_real" rev-parse --is-inside-work-tree --is-inside-git-dir 2>/dev/null)
  # Two lines, true or false each: a work tree, or a git folder.
  case "$where" in
    *true*) die "the $name is inside a git work tree, where a $what could be committed: $dir (set $key in ~/.config/mentat/config.json)" 1 ;;
  esac
  if [ "$probe" != "$dir" ] && [ "${6:-}" = check ]; then
    private_real=""
  elif [ "$probe" != "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || die "could not create the $name: $dir" 2
    private_real=$(unset CDPATH; cd -P -- "$dir" 2>/dev/null && pwd -P) || die "could not read the $name: $dir" 2
  fi
  private_folder=$dir
}

# spec_parse <mode> <file>: one pass over the draft, tracking fenced code blocks. Mode markers
# prints the number of each line outside a fence holding a marker; mode text prints the
# publishable text.
spec_parse() {
  awk -v mode="$1" '
    # The fence a line opens or closes, as "<char><count>|<rest>", else empty. Any indent
    # counts, so a fence nested under a list item is one too.
    function fence(s,   n, c) {
      while (substr(s, 1, 1) == " ") s = substr(s, 2)
      c = substr(s, 1, 1)
      if (c != "`" && c != "~") return ""
      n = 0
      while (substr(s, 1, 1) == c) { s = substr(s, 2); n++ }
      if (n < 3 || (c == "`" && index(s, "`"))) return ""
      return c n "|" s
    }
    {
      f = fence($0)
      if (open != "") {
        inside = 1
        if (f != "" && substr(f, 1, 1) == substr(open, 1, 1) && substr(f, 2, index(f, "|") - 2) + 0 >= substr(open, 2) + 0 && substr(f, index(f, "|") + 1) ~ /^[ \t]*$/) open = ""
      } else if (f != "") {
        inside = 1
        open = substr(f, 1, index(f, "|") - 1)
      } else inside = 0
      if (mode == "markers") {
        if (!inside && index($0, "[NEEDS CLARIFICATION")) print NR
        next
      }
      if (NR == 1 && /^# /) { after_title = 1; next }
      if (after_title && $0 ~ /^[ \t]*$/) next
      after_title = 0
      if (!inside && $0 ~ /^## Clarifications[ \t]*$/) { inlog = 1; next }
      if (inlog && !inside && /^## /) inlog = 0
      if (!inlog) print
    }' "$2"
}

spec_check() {
  local draft approved draft_dir lines text fp h=0123456789abcdef
  [ $# -eq 1 ] || [ $# -eq 2 ] || die "$spec_usage" 64
  draft=$1 approved=${2:-}
  # Twelve lowercase hex digits, listed rather than a range, which some locales widen.
  [ $# -eq 1 ] || case "$approved" in
    [$h][$h][$h][$h][$h][$h][$h][$h][$h][$h][$h][$h]) ;;
    *) die "$spec_usage" 64 ;;
  esac
  [ -f "$draft" ] && [ -r "$draft" ] || die "could not read the draft: $draft" 2
  spec_dir
  draft_dir=$(unset CDPATH; cd -P -- "$(dirname -- "$draft")" 2>/dev/null && pwd -P) || die "could not read the draft: $draft" 2
  # The drafts folder itself, or a local item's <owner>/<repo> folder two levels below it.
  [ "$draft_dir" = "$spec_real" ] || [ "$(dirname -- "$(dirname -- "$draft_dir")")" = "$spec_real" ] ||
    die "the draft is not in the drafts folder $spec_folder: $draft" 1
  lines=$(spec_parse markers "$draft") || die "could not read the draft: $draft" 2
  [ -z "$lines" ] || die "the draft still holds a [NEEDS CLARIFICATION] marker, on line $(printf '%s' "$lines" | tr '\n' ',' | sed 's/,/, /g'): settle each before the check" 1
  text=$(spec_parse text "$draft") || die "could not read the draft: $draft" 2
  case "$text" in *[![:space:]]*) ;; *) die "the draft holds no spec outside its title and Clarifications" 1 ;; esac
  if ! fp=$(request_fingerprint "$text") || [ -z "$fp" ]; then die "could not fingerprint the draft: $draft" 2; fi
  if [ -z "$approved" ]; then
    # Before the yes, a draft that may become a public issue gets mentat issue create's check,
    # its repository's visibility read as gp_private reads it for an issue create with no -R.
    if [ "$draft_dir" = "$spec_real" ]; then
      # shellcheck disable=SC2034 # gp_private reads them.
      p_group=issue p_target="" p_repo="" gp_vis=""
      # shellcheck disable=SC2154 # gh_why is set by gh_public_check.
      gh_public_check "${HOME:-}" "the spec" "$text" gp_private || die "${gh_why%; nothing sent}: fix the draft before the yes" 1
    fi
    printf '%s\n' "$fp"
    return 0
  fi
  [ "$fp" = "$approved" ] || die "fingerprint $fp, approved $approved: differs, so the draft changed after the approval" 1
  printf '%s\n' "$text"
}
