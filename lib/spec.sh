# shellcheck shell=bash
# mentat spec check <draft> [<approved fingerprint>]: the local mistake net before a planning
# draft (skills/plan) is published as an item's spec. It writes nothing and reads no tracker.
# mentat spec dir: prints the drafts folder, created when missing, after the same folder
# checks, so a draft is written only there: 1 a folder inside a git work tree, 2 when the
# settings file cannot be read or the folder cannot be made, 64 usage.
#
# The drafts folder is drafts_dir in ~/.config/mentat/config.json (lib/review.sh review_config),
# else $XDG_DATA_HOME/mentat/drafts, else ~/.local/share/mentat/drafts. The publishable text is
# the draft without its title line (a first line starting "# ") and the blank lines right after
# it, and without its "## Clarifications" section, from that heading to the next "## " heading
# or the end. A line inside a fenced code block (``` or ~~~, at any indent) is never a marker or a heading.
#
# Refuses (1) when the drafts folder is missing or inside a git work tree, the draft is not in
# it, a [NEEDS CLARIFICATION marker is left outside a fence, the publishable text holds a # or
# ## heading outside a fence (it would end the tracker's ## Spec section), is blank, or
# its fingerprint (mentat fingerprint's) differs from the approved one. With no approved
# fingerprint it prints that fingerprint; with one, on a pass, the publishable text. 2 when the
# draft or the settings file cannot be read, 64 usage.

spec_usage="usage: mentat spec check <draft> [<approved fingerprint>] | mentat spec dir"

spec_command() {
  local spec_folder spec_real
  case "${1:-}" in
    check) shift; spec_check "$@" ;;
    dir) [ $# -eq 1 ] || die "$spec_usage" 64; spec_dir create; printf '%s\n' "$spec_folder" ;;
    *) die "$spec_usage" 64 ;;
  esac
}

# spec_dir [create]: sets spec_folder to the drafts folder as configured and spec_real to its
# real path, refusing one inside a git work tree. A missing folder is refused, or with create
# made, private to the user, once its nearest existing parent passes the same check.
# shellcheck disable=SC2154 # config_why and config_drafts_dir are set by review_config_try
spec_dir() {
  local dir probe where
  command -v git >/dev/null 2>&1 || die "git is not installed, which the check needs" 2
  review_config_try || die "$config_why; nothing checked" 2
  dir=$config_drafts_dir
  if [ -z "$dir" ]; then
    case "${XDG_DATA_HOME:-}" in
      /*) dir=$XDG_DATA_HOME/mentat/drafts ;;
      *) [ -n "${HOME:-}" ] || die "HOME is not set, so the drafts folder is unknown" 2
        dir=$HOME/.local/share/mentat/drafts ;;
    esac
  fi
  probe=$dir
  if [ "${1:-}" = create ]; then
    while [ ! -d "$probe" ]; do probe=$(dirname -- "$probe"); done
  fi
  spec_real=$(unset CDPATH; cd -P -- "$probe" 2>/dev/null && pwd -P) || die "the drafts folder does not exist: $dir" 1
  # Only the folder's own place decides, never a repository this environment points git at.
  where=$(unset GIT_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES; GIT_DISCOVERY_ACROSS_FILESYSTEM=1 git -C "$spec_real" rev-parse --is-inside-work-tree --is-inside-git-dir 2>/dev/null)
  # Two lines, true or false each: a work tree, or a git folder.
  case "$where" in
    *true*) die "the drafts folder is inside a git work tree, where a draft could be committed: $dir (set drafts_dir in ~/.config/mentat/config.json)" 1 ;;
  esac
  if [ "$probe" != "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || die "could not create the drafts folder: $dir" 2
    spec_real=$(unset CDPATH; cd -P -- "$dir" 2>/dev/null && pwd -P) || die "could not read the drafts folder: $dir" 2
  fi
  spec_folder=$dir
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
      if (inlog) next
      if (mode == "headings") { if (!inside && /^ ? ? ?##?([ \t]|$)/) print NR; next }
      print
    }' "$2"
}

spec_check() {
  local draft approved draft_dir lines text fp
  [ $# -eq 1 ] || [ $# -eq 2 ] || die "$spec_usage" 64
  draft=$1 approved=${2:-}
  [ $# -eq 1 ] || [[ $approved =~ ^[0-9a-f]{12}$ ]] || die "$spec_usage" 64
  [ -f "$draft" ] && [ -r "$draft" ] || die "could not read the draft: $draft" 2
  spec_dir
  draft_dir=$(unset CDPATH; cd -P -- "$(dirname -- "$draft")" 2>/dev/null && pwd -P) || die "could not read the draft: $draft" 2
  [ "$draft_dir" = "$spec_real" ] || die "the draft is not in the drafts folder $spec_folder: $draft" 1
  lines=$(spec_parse markers "$draft") || die "could not read the draft: $draft" 2
  [ -z "$lines" ] || die "the draft still holds a [NEEDS CLARIFICATION] marker, on line $(printf '%s' "$lines" | tr '\n' ',' | sed 's/,/, /g'): settle each before the check" 1
  lines=$(spec_parse headings "$draft") || die "could not read the draft: $draft" 2
  [ -z "$lines" ] || die "the spec holds a # or ## heading, on line $(printf '%s' "$lines" | tr '\n' ',' | sed 's/,/, /g'), which would end the tracker's ## Spec section: use ### and below" 1
  text=$(spec_parse text "$draft") || die "could not read the draft: $draft" 2
  case "$text" in *[![:space:]]*) ;; *) die "the draft holds no spec outside its title and Clarifications" 1 ;; esac
  if ! fp=$(request_fingerprint "$text") || [ -z "$fp" ]; then die "could not fingerprint the draft: $draft" 2; fi
  if [ -z "$approved" ]; then printf '%s\n' "$fp"; return 0; fi
  [ "$fp" = "$approved" ] || die "fingerprint $fp, approved $approved: differs, so the draft changed after the approval" 1
  printf '%s\n' "$text"
}
