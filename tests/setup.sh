#!/usr/bin/env bash
# shellcheck disable=SC2016
# (File-wide: backticks in single quotes are the page's own text, not expansions.)
# docs/setup.md, the setup guide: it stays under 400 words, keeps its sections, gives the
# commands below exactly, and agrees with the code on what turns the git hooks on (the
# tools hooks/lib/git-env.sh needs, and the MENTAT_GIT_HOOKS values it reads) and with the
# README's install command. Links to its sections from the other docs resolve.
# Prints PASS/FAIL per check; exits 1 on any FAIL.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
doc=docs/setup.md
failures=0
pass() { printf 'PASS: setup %s\n' "$1"; }
fail() { printf 'FAIL: setup %s\n' "$1"; failures=$((failures + 1)); }
[ -f "$doc" ] || { fail "$doc must exist"; exit 1; }

words=$(wc -w <"$doc" | tr -d ' ')
if [ "$words" -lt 400 ]; then pass "$doc is under 400 words ($words)"; else fail "$doc is $words words, not under 400"; fi

want="## Project scope install
## Approving reviews
## Updates and removal
## Outside reviews
## Git hooks"
got=$(grep '^## ' "$doc")
if [ "$got" = "$want" ]; then pass "$doc has its sections, in order"; else fail "$doc's sections are: $(printf '%s' "$got" | tr '\n' ' ')"; fi

# section <heading>: the lines of one section, heading excluded.
section() { awk -v h="## $1" '$0 == h { on = 1; next } on && /^## / { exit } on' "$doc"; }
# blocks <heading>: the lines of the section's fenced bash blocks.
blocks() { section "$1" | awk '/^```bash$/ { on = 1; next } /^```$/ { on = 0; next } on'; }
expect_blocks() { # $1 heading, $2 the block lines
  local b
  b=$(blocks "$1")
  if [ "$b" = "$2" ]; then pass "\"$1\" gives exactly its commands"; else fail "\"$1\" gives these commands instead: $(printf '%s' "$b" | tr '\n' ';')"; fi
}
expect_blocks "Project scope install" "claude plugin install mentat --marketplace ericfurspan/mentat --scope project"
expect_blocks "Updates and removal" "claude plugin marketplace update mentat
claude plugin update mentat@mentat --scope <scope>"
expect_blocks "Outside reviews" "claude plugin install mentat-reviewers@mentat --scope project"
expect_blocks "Git hooks" "brew install gitleaks"

# says <heading> <text> <what>: the section holds the text.
says() {
  if section "$1" | tr '\n' ' ' | grep -qF -- "$2"; then pass "\"$1\" $3"; else fail "\"$1\" must say: $2"; fi
}
says "Project scope install" 'commit the `.claude/settings.json` it writes' "says to commit the settings file"
says "Project scope install" "each runs the same command once" "says each collaborator installs once"
says "Updates and removal" "auto-update" "names auto-update"
says "Updates and removal" "Update marketplace action" "names the Update marketplace action"
says "Updates and removal" 'claude plugin uninstall mentat@mentat --scope <scope>' "gives the removal command"
says "Outside reviews" '`~/.config/mentat/config.json`, as `"MENTAT_REVIEWERS": [...]`' "names the reviewer list and where it is set"
says "Outside reviews" '`"env": {"MENTAT_REVIEWERS": "off"}` in its `.claude/settings.json` on the default branch' "says a repository may commit off on the default branch"
says "Outside reviews" '`mentat reviewers` says whether each listed reviewer is available' "points to mentat reviewers"
says "Outside reviews" '[Outside reviewers](reviewers.md)' "points to the reviewers page"
says "Git hooks" "agents' \`git\` only" "says they apply to agents' git only"
says "Git hooks" "run \`mentat check\` in a Claude Code session" "says where to run mentat check"
says "Git hooks" 'in place of a global or system `core.hooksPath`' "says on replaces a global or system hooks path"
says "Git hooks" 'A hooks path in a `GIT_CONFIG_*` entry, such as from managed settings, applies either way' "says a hooks path in GIT_CONFIG_* applies either way"
says "Git hooks" '`gitleaks`, which they use to find likely secrets' "says what gitleaks is"
says "Git hooks" '`jq`, a JSON tool in macOS 15 and later' "says the hooks also need jq, which macOS includes from macOS 15"
if [ "$(section "Approving reviews" | grep -v '^$' | tr -cd '.' | wc -c | tr -d ' ')" = 1 ]; then
  pass "\"Approving reviews\" is one sentence"
else
  fail "\"Approving reviews\" must be one sentence"
fi

# The README's quick start installs the same way, at local scope.
readme=$(grep -m 1 '^claude plugin install mentat --marketplace' README.md)
if [ "$readme" = "claude plugin install mentat --marketplace ericfurspan/mentat --scope local" ]; then
  pass "README.md's install command is the guide's at local scope"
else
  fail "README.md's install command differs from the guide's at local scope: $readme"
fi

# The tools hooks/lib/git-env.sh needs are the guide's install plus jq, which macOS
# includes, and the values of MENTAT_GIT_HOOKS it names are the ones the script reads.
env_script=hooks/lib/git-env.sh
need=$(grep -oE 'command -v [a-z]+' "$env_script" | awk '{ print $3 }' | sort -u | tr '\n' ' ')
give=$( { blocks "Git hooks" | sed 's/^brew install //' | tr ' ' '\n'; echo jq; } | sort -u | tr '\n' ' ')
if [ -n "$need" ] && [ "$need" = "$give" ]; then pass "the guide's install plus jq are the tools $env_script needs ($need)"; else fail "the guide installs \"$give\" with jq, but $env_script needs \"$need\""; fi
for v in off on; do
  if section "Git hooks" | grep -qF "to \`$v\`" && grep -qF "\"\$mode\" != $v" "$env_script"; then
    pass "MENTAT_GIT_HOOKS=$v is named by the guide and read by $env_script"
  else
    fail "MENTAT_GIT_HOOKS=$v must be named by the guide and read by $env_script"
  fi
done

# Every link to a section of the guide from the README or docs names a heading it has.
anchors=$(grep '^## ' "$doc" | sed 's/^## //' | tr '[:upper:]' '[:lower:]' | sed 's/ /-/g')
links=$(grep -ohE 'setup\.md#[a-z0-9-]+' README.md docs/*.md | sed 's/.*#//' | sort -u)
bad=""
for a in $links; do grep -qxF "$a" <<<"$anchors" || bad="$bad $a"; done
if [ -z "$bad" ]; then pass "every link to a section of the guide resolves"; else fail "links to sections the guide does not have:$bad"; fi

[ "$failures" -eq 0 ]
