# shellcheck shell=bash
# Strict public-text matcher: checks text for local home paths (the given home folder as
# a bounded path, or any /Users/<name>/ or /home/<name>/ other than shared folders, CI
# runners and placeholders) and configured private words from that home's
# .config/mentat/private-words.
# Shared by lib/publish.sh, lib/mentat-git.sh and plugins/mentat-public-text/hooks/public-text
# (which keeps an identical copy at plugins/mentat-public-text/hooks/lib/match.sh so the
# module plugin works standalone; tests/private-match.sh checks the two stay identical).

# public_text_match <home> <text> [strict]
# Prints the category of the first hit ("a local path" or "a configured private name")
# and returns 0, or returns 1 with no hit. <home> is the home folder whose path counts as
# local and whose word list is read: the caller's HOME, or for mentat-git the account's
# own home. HOME itself is never read here.
# When $3 is "strict" and <home>/.config/mentat/private-words exists (or is a symlink) but
# is not a readable regular file, prints "an unreadable private word list" and returns 2.
# Here-strings, not pipes: under pipefail, grep -q stopping early on long text would
# read as no hit. Matches in the caller's locale.
public_text_match() {
  local home=$1 text=$2 mode=${3:-} list words exact this_home
  local home_re='(^|[^[:alnum:]_.-])(/Users|/home)/[[:alnum:]_.-]+/'
  local placeholder_re='(/Users|/home)/(you|me|user|username|name|runner)/|/Users/Shared/|/home/(linuxbrew|ubuntu|node|vscode|ec2-user)/'
  list="$home/.config/mentat/private-words"

  # This machine's home folder, as a whole path.
  this_home='(^|[^[:alnum:]_./~-])'$(printf '%s' "$home" | sed 's/[][\.*^$+?(){}|]/\\&/g')'([^[:alnum:]_]|$)'
  if { [ -n "$home" ] && [ "$home" != / ] && grep -aiqE -e "$this_home" <<<"$text"; } ||
    grep -aqE -e "$home_re" <<<"$(sed -E "s#$placeholder_re#_#g" <<<"$text")"; then
    printf 'a local path'; return 0
  fi
  if [ "$mode" = strict ] && { [ -e "$list" ] || [ -L "$list" ]; } && { [ ! -f "$list" ] || [ ! -r "$list" ]; }; then
    printf 'an unreadable private word list'; return 2
  fi
  words=$(grep -v -e '^[[:space:]]*$' -e '^#' -e '^exact:' "$list" 2>/dev/null)
  exact=$(sed -n 's/^exact:\(..*\)$/\1/p' "$list" 2>/dev/null)
  if { [ -n "$words" ] && grep -aiqF -e "$words" <<<"$text"; } ||
    { [ -n "$exact" ] && grep -aqFw -e "$exact" <<<"$text"; }; then
    printf 'a configured private name'; return 0
  fi
  return 1
}
