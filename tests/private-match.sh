#!/usr/bin/env bash
# The publish check's matcher (private_text in lib/publish-check.sh) and the mentat-public-text
# module's hook, run over the same text with a temporary home and a stub word list. Each
# row gives the outcome expected from each side: a local path, a private name or none.
# Rows where the two differ name the deliberate difference; any other drift fails. The
# hook is run through its MCP route, which passes the text straight to its matcher.
# Prints PASS/FAIL per row; exits 1 on any FAIL.
set -uo pipefail

root_dir="$(cd "$(dirname "$0")/.." && pwd)"
hook="$root_dir/plugins/mentat-public-text/hooks/public-text"
failures=0

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export HOME="$root/stub home"
mkdir -p "$HOME/.config/mentat"
printf '# stubcommentword\n\nStubPlainWord\nexact:StubExactWord\n' >"$HOME/.config/mentat/private-words"

# shellcheck source=/dev/null
. "$root_dir/lib/publish-check.sh"

# Shared strict matcher: core's copy and the mentat-public-text plugin's copy stay identical.
if [ -f "$root_dir/lib/public-text-match.sh" ] && [ -f "$root_dir/plugins/mentat-public-text/hooks/lib/match.sh" ] &&
  cmp -s "$root_dir/lib/public-text-match.sh" "$root_dir/plugins/mentat-public-text/hooks/lib/match.sh"; then
  printf 'PASS: private-match shared matcher copies are identical\n'
else
  printf 'FAIL: private-match shared matcher copies must exist and match\n'
  failures=$((failures + 1))
fi

# outcome <category>: path, name or none, from a matcher's category text.
outcome() {
  case "$1" in
    "") echo none ;;
    *"a local path"*) echo path ;;
    *"a configured private name"*) echo name ;;
    *) echo "unexpected: $1" ;;
  esac
}
# The publish check acts on private_text's status as well as its text (publish_hit), so
# a hit is status 0 with a category and none is a failure with no text; any other pair
# is inconsistent and fails the row.
publish_side() {
  local out status kind
  out=$(private_text "$1")
  status=$?
  kind=$(outcome "$out")
  case "$status:$kind" in
    0:path | 0:name | [1-9]*:none) echo "$kind" ;;
    *) echo "inconsistent: status $status, text '$out'" ;;
  esac
}
# The hook scored as Claude Code acts on it: no output or {} is none, and a deny whose
# reason names a category is that category. What it wrote on stderr when it let the call
# through unchecked, a failing exit or any other output is not either and fails the row.
hook_side() {
  local out err status reason
  out=$(jq -n --arg b "$1" '{hook_event_name: "PreToolUse", tool_name: "mcp__github__add_issue_comment",
    tool_input: {owner: "stubowner", repo: "stubrepo", issue_number: 1, body: $b}}' | "$hook" 2>"$root/hook.err")
  status=$?
  err=$(cat "$root/hook.err")
  if [ -n "$err" ]; then
    echo "unchecked: $err"
    return
  fi
  if [ "$status" != 0 ]; then
    echo "inconsistent: exit $status, output '$out'"
    return
  fi
  [ -n "$out" ] || { echo none; return; }
  reason=$(printf '%s' "$out" | jq -rs 'if length == 1 and .[0] == {} then "pass"
    elif length == 1 and (.[0] | type) == "object" and .[0].hookSpecificOutput.permissionDecision == "deny"
      and (.[0].hookSpecificOutput.permissionDecisionReason | type) == "string"
    then "deny " + .[0].hookSpecificOutput.permissionDecisionReason else empty end' 2>/dev/null)
  case "$reason" in
    pass) echo none ;;
    "deny "*)
      case "$(outcome "${reason#deny }")" in
        path) echo path ;;
        name) echo name ;;
        *) echo "inconsistent: deny without a known category, output '$out'" ;;
      esac
      ;;
    *) echo "inconsistent: output '$out'" ;;
  esac
}
strict_side() {
  local out status kind
  out=$(public_text_match "$HOME" "$1")
  status=$?
  kind=$(outcome "$out")
  case "$status:$kind" in
    0:path | 0:name | [1-9]*:none) echo "$kind" ;;
    *) echo "inconsistent: status $status, text '$out'" ;;
  esac
}
# row <label> <publish expects> <hook expects> <text>
row() {
  local p s h
  p=$(publish_side "$4") s=$(strict_side "$4") h=$(hook_side "$4")
  if [ "$p" = "$2" ] && [ "$s" = "$3" ] && [ "$h" = "$3" ]; then
    printf 'PASS: private-match %s\n' "$1"
  else
    printf 'FAIL: private-match %s: publish %s (expected %s), strict %s (expected %s), hook %s (expected %s)\n' "$1" "$p" "$2" "$s" "$3" "$h" "$3"
    failures=$((failures + 1))
  fi
}

row "this home as a whole path" path path "notes at $HOME/notes.md"
row "this home as the whole text" path path "$HOME"
row "this home in another case" path path "notes at $(printf '%s' "$HOME" | tr '[:lower:]' '[:upper:]')/notes.md"
row "this home followed by a dash" path path "notes at $HOME-old/notes.md"
row "this home with more name after it (deliberate: publish matches this home as an unanchored substring, the hook as a bounded path)" path none "notes at ${HOME}x/notes.md"
row "this home inside a longer path (deliberate: publish matches this home as an unanchored substring, the hook as a bounded path)" path none "notes at /backup$HOME/notes.md"
row "another user's home (deliberate: publish matches only this machine's home)" none path "notes at /Users/stubperson/notes.md"
row "another user's Linux home (deliberate: publish matches only this machine's home)" none path "notes at /home/stubperson/notes.md"
row "a placeholder home" none none "see /Users/you/notes.md and /home/runner/work"
row "a shared folder" none none "see /Users/Shared/notes.md"
row "an exact: word in its case" name name "about StubExactWord here"
row "an exact: word in another case" none none "about stubexactword here"
row "an exact: word inside a longer word" none none "about StubExactWordy here"
row "a plain word in its case" name name "about StubPlainWord here"
row "a plain word in another case" name name "about STUBPLAINWORD here"
row "a plain word inside a longer word" name name "about xstubplainwordx here"
row "a word only on a # line" none none "about stubcommentword here"
row "text with no hit" none none "about nothing here"

# The shared matcher takes the home as its parameter and never reads HOME: with HOME naming
# another folder whose word list holds another word, it still finds the parameter home's
# path and words, and neither HOME's path nor its words. mentat-git push and pr pass the
# account's own home this way.
param_home=$HOME
other_home="$root/other home"
mkdir -p "$other_home/.config/mentat"
printf 'StubOtherWord\n' >"$other_home/.config/mentat/private-words"
# param <label> <expected outcome> <text>
param() {
  local out status kind
  out=$(HOME=$other_home public_text_match "$param_home" "$3" strict)
  status=$?
  kind=$(outcome "$out")
  case "$status:$kind" in 0:path | 0:name | [1-9]*:none) ;; *) kind="inconsistent: status $status, text '$out'" ;; esac
  if [ "$kind" = "$2" ]; then
    printf 'PASS: private-match with HOME elsewhere, the home parameter: %s\n' "$1"
  else
    printf 'FAIL: private-match with HOME elsewhere, the home parameter: %s: %s (expected %s)\n' "$1" "$kind" "$2"
    failures=$((failures + 1))
  fi
}
param "its home as a path is a local path" path "notes at $param_home/notes.md"
param "its word list's word is a private name" name "about StubPlainWord here"
param "HOME's word list is not read" none "about StubOtherWord here"
param "HOME's folder is not this home" none "notes at $other_home-x/notes.md"
mkdir -p "$root/unreadable home/.config/mentat/private-words"
out=$(HOME=$other_home public_text_match "$root/unreadable home" "about nothing here" strict)
status=$?
if [ "$status" = 2 ] && [ "$out" = "an unreadable private word list" ]; then
  printf 'PASS: private-match with HOME elsewhere, an unreadable list under the home parameter returns 2\n'
else
  printf 'FAIL: private-match with HOME elsewhere, an unreadable list under the home parameter returns 2: status %s, %s\n' "$status" "$out"
  failures=$((failures + 1))
fi

# The list from MENTAT_PRIVATE_WORDS in the settings file: each string is one line of the old
# file, # entries and exact: as there, read by all three in the file's place, which is then not
# read. A settings file without the key leaves the old file read.
cfg="$HOME/.config/mentat/config.json"
printf '{"MENTAT_PRIVATE_WORDS": ["# stubcommentkeyword", "", "StubKeyWord", "exact:StubKeyExact"]}\n' >"$cfg"
row "from the settings file: a plain word in another case" name name "about stubkeyword here"
row "from the settings file: an exact: word in its case" name name "about StubKeyExact here"
row "from the settings file: an exact: word in another case" none none "about stubkeyexact here"
row "from the settings file: a word only on a # entry" none none "about stubcommentkeyword here"
row "from the settings file: the old file's word is not read" none none "about StubPlainWord here"
printf '{"MENTAT_REVIEW_MODEL": "opus"}\n' >"$cfg"
row "a settings file without the key: the old file's word" name name "about StubPlainWord here"
# A settings file that sets the key badly, or cannot be read as one JSON object, may hold the
# list: the strict check refuses (2), whatever the old file holds; the others read no words, as
# for an unreadable old file.
bad_key() { # <label> <settings file text>
  local out status
  printf '%s' "$2" >"$cfg"
  out=$(public_text_match "$HOME" "about nothing here" strict)
  status=$?
  if [ "$status" = 2 ] && [ "$out" = "an unreadable private word list" ]; then
    printf 'PASS: private-match %s: the strict check returns 2\n' "$1"
  else
    printf 'FAIL: private-match %s: the strict check returns 2: status %s, %s\n' "$1" "$status" "$out"
    failures=$((failures + 1))
  fi
  row "$1: the old file's word is not read" none none "about StubPlainWord here"
}
bad_key "MENTAT_PRIVATE_WORDS a string" '{"MENTAT_PRIVATE_WORDS": "StubPlainWord"}'
bad_key "MENTAT_PRIVATE_WORDS holding a number" '{"MENTAT_PRIVATE_WORDS": ["StubPlainWord", 1]}'
bad_key "MENTAT_PRIVATE_WORDS holding a control character" '{"MENTAT_PRIVATE_WORDS": ["Stub\nPlainWord"]}'
bad_key "a settings file that is not JSON" '{"MENTAT_PRIVATE_WORDS": ['
bad_key "a settings file that is not one object" '["StubPlainWord"]'
rm -f "$cfg"

[ "$failures" = 0 ]
