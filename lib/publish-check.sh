# shellcheck shell=bash
# The publish check a review or a build record runs before it posts a comment (held_comment).
# Reports a public-text hit by category only, never the match. Sourced by bin/mentat and the
# reviewers module's entries.

# publish_hit reads the repository's visibility through the GitHub transport.
# shellcheck source=lib/github.sh
. "${BASH_SOURCE[0]%/*}/github.sh" || return 1

# Prints the category of the first hit in text $1, or returns 1 with none. Each line
# of the word list (private_words in lib/public-text-match.sh, read from $HOME) is a fixed
# string, ignoring case. A line starting with exact:
# matches the rest only in that case and as a whole word, bounded by a character
# that is not a letter, digit or underscore or by the text's edge, so one whose
# first or last character is not a letter, digit or underscore can miss. Blank
# lines, lines starting with # and a line that is only exact: are skipped. A missing
# list counts as empty. When no list can be read (private_words returns 2 with no old file read
# in its place), any text without a hit prints "an unreadable private word list", so it is held.
# Here-strings for the text, not pipes: under pipefail, grep -q stopping early on long text would
# read as no hit.
# For local paths it matches only this machine's home, ignoring case, as a substring
# anywhere in the text. It differs from the mentat-public-text hook's matcher in two
# ways, on purpose: it does not take the hook's rule for other users' home folders,
# accepting that gap so a review reply is not held where it cannot be reworded and
# retried, and its home match is unanchored where the hook's is a bounded path.
# tests/private-match.sh runs both over the same text.
private_text() {
  local words exact rc=0
  if grep -aiqF -e "$HOME" <<<"$1"; then printf 'a local path'; return 0; fi
  private_words "$HOME" || rc=$?
  # shellcheck disable=SC2154 # pw_list is set by private_words.
  words=$(printf '%s\n' "$pw_list" | grep -v -e '^[[:space:]]*$' -e '^#' -e '^exact:')
  exact=$(printf '%s\n' "$pw_list" | sed -n 's/^exact:\(..*\)$/\1/p')
  if { [ -n "$words" ] && grep -aiqF -e "$words" <<<"$1"; } ||
    { [ -n "$exact" ] && grep -aqFw -e "$exact" <<<"$1"; }; then
    printf 'a configured private name'; return 0
  fi
  # shellcheck disable=SC2154 # pw_old is set by private_words.
  if [ "$rc" = 2 ] && [ -z "$pw_old" ]; then printf 'an unreadable private word list'; return 0; fi
  return 1
}

# Prints the category when text $1 must not go to repository $2 (owner/name, or empty
# for this checkout's) without a look, or returns 1. A private repository's own names
# are expected in its text. A failed lookup counts as public, and only a hit looks.
publish_hit() {
  local hit
  hit=$(private_text "$1") || return 1
  [ "$(gh_call repo view ${2:+"$2"} --json isPrivate --jq .isPrivate 2>/dev/null)" != true ] || return 1
  printf '%s' "$hit"
}

# For a review about to post comment text $1 on repository $2: on a hit, or when the word
# list cannot be read, keeps the comment in a private file and prints the sentence that names
# the file and the category. Returns 1 with no hit.
held_comment() {
  local hit kept why
  hit=$(publish_hit "$1" "$2") || return 1
  case "$hit" in
    'an unreadable private word list') why='the private word list could not be read, so the comment was not checked or posted' ;;
    *) why="the comment holds $hit, so it was not posted" ;;
  esac
  if kept=$(mktemp "${TMPDIR:-/tmp}/mentat-held-comment.XXXXXX") && printf '%s\n' "$1" >"$kept"; then
    printf '%s; the maintainer can read it at %s' "$why" "$kept"
  else
    printf '%s, and it could not be kept' "$why"
  fi
}
