# shellcheck shell=bash
# Strict public-text matcher: checks text for local home paths (the given home folder as
# a bounded path, or any /Users/<name>/ or /home/<name>/ other than shared folders, CI
# runners and placeholders) and configured private words from that home's private word list
# (private_words).
# Shared by lib/github.sh, lib/mentat-git.sh and plugins/mentat-public-text/hooks/public-text
# (which keeps an identical copy at plugins/mentat-public-text/hooks/lib/match.sh so the
# module plugin works standalone; tests/private-match.sh checks the two stay identical).
# Also holds the one reader of a single key of the settings file (mentat_config_value), which
# the module needs standalone too; lib/checkouts-folder.sh and lib/check.sh use it.

# mentat_config_value <home> <key> <kind>: reads one key of the settings file
# <home>/.config/mentat/config.json as data with jq. <kind> is string, strings (an array of
# strings), repos (an array of GitHub repositories, each owner/name: an owner of 1 to 39 letters,
# digits and single hyphens, not starting or ending with a hyphen, and a name of 1 to 100
# letters, digits and ._-, not . or .. and not ending in .git) or boolean. Returns 0 with mc_value set to the value (each string of an array on a
# line of its own) when the file sets the key; 3 when there is no file or it does not set the
# key; 2, with mc_subject (the file, or the key in it) and mc_why (what is wrong with it), when
# the file is a symlink, in a folder that resolves anywhere but <home>'s own .config/mentat,
# unreadable, over 65536 bytes, holds a NUL byte, jq is missing, it is not one JSON object, it
# sets any key twice (counted in jq's stream and named, as lib/review.sh's review_config does), or the
# key's value is not of that kind or holds a control character (a tab is allowed in a string of
# an array, so each string still prints as one line): a file it cannot read may set the key, so
# the caller fails closed. mc_why never holds a value.
mc_value="" mc_subject="" mc_why=""
mentat_config_value() {
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  local f=$1/.config/mentat/config.json label='~/.config/mentat/config.json' h d size out
  mc_value="" mc_subject=$label mc_why=""
  { [ -e "$f" ] || [ -L "$f" ]; } || return 3
  if [ -L "$f" ]; then mc_why="is a symlink"; return 2; fi
  if ! h=$(unset CDPATH; cd -P -- "$1" 2>/dev/null && pwd -P) || ! d=$(unset CDPATH; cd -P -- "$1/.config/mentat" 2>/dev/null && pwd -P) ||
    [ "$d" != "${h%/}/.config/mentat" ]; then
    mc_why="is not in the home's own .config/mentat folder: a symlink is on its path or it cannot be entered"
    return 2
  fi
  if ! { [ -f "$f" ] && [ -r "$f" ]; }; then mc_why="is unreadable"; return 2; fi
  if ! size=$(wc -c <"$f") || [ "$size" -gt 65536 ] || [ "$(LC_ALL=C tr -d '\000' <"$f" | wc -c)" != "$size" ]; then
    mc_why="is unreadable, longer than 65536 bytes or holds a NUL byte"
    return 2
  fi
  command -v jq >/dev/null 2>&1 || { mc_why="cannot be read, as jq is not installed"; return 2; }
  if ! out=$(jq -nr --stream --arg k "$2" --arg kind "$3" '
    def plain: type == "string" and (test("[[:cntrl:]]") | not);
    # An entry of a list: a tab is allowed, as a line of the list may hold one.
    def entry: type == "string" and (gsub("\t"; "") | test("[[:cntrl:]]") | not);
    # A key as written when it is safe to print, else its place among the keys ($i from 0), as
    # lib/review.sh'"'"'s review_config names it.
    def named($i):
      if test("\\A[A-Za-z0-9_.-]{1,64}\\z") then .
      else ($i + 1) as $n
        | "the \($n)\(if ($n % 100) >= 11 and ($n % 100) <= 13 then "th" else (["th", "st", "nd", "rd"][$n % 10] // "th") end) key"
      end;
    [inputs] as $e
    | [fromstream($e[])] as $o
    | if ($o | length) != 1 or ($o[0] | type) != "object" then "object"
      else
        # One event per key as written: a value with no parts, or the end of one with parts.
        [$e[] | select((length == 2 and (.[0] | length) == 1) or (length == 1 and (.[0] | length) == 2)) | .[0][0]] as $keys
        | ([$keys | group_by(.)[] | select(length > 1) | .[0]] | first) as $twice
        | if $twice != null then "twice", ($twice | named([$keys | to_entries[] | select(.value == $twice) | .key] | first))
          elif ($o[0] | has($k)) | not then "absent"
          else $o[0][$k] as $v
            | if $kind == "boolean" then (if ($v | type) == "boolean" then "set", $v else "kind" end)
              elif $kind == "string" then (if $v | plain then "set", $v else "kind" end)
              elif $kind == "repos" then
                (if ($v | type) == "array" and all($v[]; type == "string" and test("\\A(?=[A-Za-z0-9-]{1,39}/)[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/(?!\\.\\.?\\z)[A-Za-z0-9._-]{1,100}\\z") and (test("\\.git\\z"; "i") | not))
                 then "set", $v[] else "kind" end)
              elif ($v | type) == "array" and all($v[]; entry) then "set", $v[]
              else "kind" end
          end
      end' <"$f" 2>&1); then
    # jq's line and column, as lib/review.sh's review_config names them, never the text.
    mc_why="is not valid JSON$(printf '%s\n' "$out" | sed -n 's/^.* at line \([0-9][0-9]*\), column \([0-9][0-9]*\).*$/ (at line \1, column \2)/p' | head -n 1)"
    return 2
  fi
  case "${out%%$'\n'*}" in
    set) mc_value=${out#set} mc_value=${mc_value#$'\n'}; return 0 ;;
    absent) return 3 ;;
    object) mc_why="is not one JSON object"; return 2 ;;
    twice) mc_why="sets ${out#twice$'\n'} twice"; return 2 ;;
  esac
  mc_subject="$2 in $label"
  case "$3" in
    boolean) mc_why="is not true or false" ;;
    string) mc_why="is not a string (without a control character)" ;;
    repos) mc_why="is not an array of GitHub repositories, each owner/name (a name not ending in .git)" ;;
    *) mc_why="is not an array of strings (none holding a control character but a tab)" ;;
  esac
  return 2
}

# private_words <home>: the private word list, the strings of MENTAT_PRIVATE_WORDS in <home>'s
# settings file (mentat_config_value), one a line. Each line is a fixed string; one starting with
# exact: is matched in its case as a whole word; blank lines and lines starting with # are
# skipped. Sets pw_list to the lines; returns 0 when read, 3 when the file does not set the key
# (or there is no file), and 2, with pw_why naming the file or the key and never a word, when
# mentat_config_value refuses the file, which may set the list.
pw_list="" pw_why=""
# shellcheck disable=SC2034 # pw_why is for its callers.
private_words() {
  local rc=0
  pw_list="" pw_why=""
  mentat_config_value "$1" MENTAT_PRIVATE_WORDS strings || rc=$?
  case "$rc" in
    0) pw_list=$mc_value; return 0 ;;
    2) pw_why="$mc_subject $mc_why"; return 2 ;;
  esac
  return 3
}

# public_text_match <home> <text>
# Prints the category of the first hit ("a local path" or "a configured private name")
# and returns 0, or returns 1 with no hit. <home> is the home folder whose path counts as
# local and whose word list is read (private_words): the caller's HOME, or for mentat-git the
# account's own home. HOME itself is never read here.
# When the word list's source is there but cannot be read (private_words returns 2), prints "an
# unreadable private word list" and returns 2, before any word is matched.
# Here-strings for the text, not pipes: under pipefail, grep -q stopping early on long text
# would read as no hit. Pipes for the list, which grep and sed read whole. Matches in the
# caller's locale.
public_text_match() {
  local home=$1 text=$2 words exact this_home rc=0
  local home_re='(^|[^[:alnum:]_.-])(/Users|/home)/[[:alnum:]_.-]+/'
  local placeholder_re='(/Users|/home)/(you|me|user|username|name|runner)/|/Users/Shared/|/home/(linuxbrew|ubuntu|node|vscode|ec2-user)/'

  # This machine's home folder, as a whole path.
  this_home='(^|[^[:alnum:]_./~-])'$(printf '%s' "$home" | sed 's/[][\.*^$+?(){}|]/\\&/g')'([^[:alnum:]_]|$)'
  if { [ -n "$home" ] && [ "$home" != / ] && grep -aiqE -e "$this_home" <<<"$text"; } ||
    grep -aqE -e "$home_re" <<<"$(sed -E "s#$placeholder_re#_#g" <<<"$text")"; then
    printf 'a local path'; return 0
  fi
  private_words "$home" || rc=$?
  if [ "$rc" = 2 ]; then
    printf 'an unreadable private word list'; return 2
  fi
  words=$(printf '%s\n' "$pw_list" | grep -v -e '^[[:space:]]*$' -e '^#' -e '^exact:')
  exact=$(printf '%s\n' "$pw_list" | sed -n 's/^exact:\(..*\)$/\1/p')
  if { [ -n "$words" ] && grep -aiqF -e "$words" <<<"$text"; } ||
    { [ -n "$exact" ] && grep -aqFw -e "$exact" <<<"$text"; }; then
    printf 'a configured private name'; return 0
  fi
  return 1
}
