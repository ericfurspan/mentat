#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for whether outside reviewers are on (reviewers_state in lib/shared.sh)
# and `mentat reviewers`, using real git origins and a stub gh that records any call.
# Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin" "$root/home/.claude"
failures=0
check() { if eval "$2"; then printf 'PASS: reviewers %s\n' "$1"; else printf 'FAIL: reviewers %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$root/home"
# No run looks above the test's folder for a repository.
export GIT_CEILING_DIRECTORIES="$root"

# gh: mentat reviewers never calls it; a call is recorded.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gh_calls"
exit 99
STUBEOF
chmod +x "$root/bin/gh"
# The shipped reviewer's tool: a codex that is installed outside the home folder, so the
# list reads the same on any machine. Its offline check may read its help, which lists
# --ignore-rules unless $STUB/no_ignore_rules exists; nothing else may run.
mkdir -p "$root/tools/bin"
cat >"$root/tools/bin/codex" <<'STUBEOF'
#!/bin/sh
if [ "$*" = "exec --help" ]; then
  printf '%s\n' "Usage: codex exec [OPTIONS] [PROMPT]" "" "Options:"
  [ -f "$STUB/no_ignore_rules" ] || printf '%s\n' "      --ignore-rules" "          Do not load user or project execpolicy .rules files"
  printf '%s\n' "      --ignore-rules-files" "          Not the option the check looks for"
  exit 0
fi
echo "codex $*" >>"$STUB/tool_calls"
exit 99
STUBEOF
chmod +x "$root/tools/bin/codex"
unset MENTAT_REVIEWERS
export PATH="$root/bin:$root/tools/bin:$PATH"

ON='{"enabledPlugins":{"mentat-reviewers@mentat":true}}'
OFF='{"enabledPlugins":{"mentat-reviewers@mentat":false}}'
F=".claude/settings.json on main"

# An origin at a path with a space, whose main main_has sets, and a clone of it at
# another such path. The clone fetches only when a case says so, so its origin/main is
# usually behind.
O="$root/the origin.git" SEED="$root/seed" W="$root/work tree"
git init -q --bare -b main "$O"
git init -q -b main "$SEED"
git -C "$SEED" remote add origin "$O"
main_has() { # $1 the settings file's whole content, or @absent, @dir or @link
  (cd "$SEED" && rm -rf .claude && mkdir .claude &&
    case "$1" in
      @absent) printf '{}\n' >.claude/other.json ;;
      @dir) mkdir .claude/settings.json && printf '%s\n' "$ON" >.claude/settings.json/x ;;
      @link) printf '%s\n' "$ON" >.claude/on.json && ln -s on.json .claude/settings.json ;;
      *) printf '%s' "$1" >.claude/settings.json ;;
    esac &&
    git add -A && git commit -q --allow-empty -m settings && git push -q -f origin HEAD:main)
}
main_has "$OFF"
git clone -q "$O" "$W"

run() { (cd "${1:-$W}" && "$mentat" reviewers >"$STUB/out" 2>"$STUB/err"); echo $?; }
# Exit 0, exactly the one line $1 on stdout, nothing on stderr, no gh call, and no
# private ref left in the clone.
said() {
  [ "$rc" = 0 ] && [ "$(cat "$STUB/out")" = "$1" ] && [ "$(wc -l <"$STUB/out" | tr -d ' ')" = 1 ] && [ ! -s "$STUB/err" ] &&
    [ ! -f "$STUB/gh_calls" ] && [ -z "$(git -C "$W" for-each-ref refs/mentat)" ]
}
state() { # $1 what main's settings hold, $2 the settings (main_has), $3 the line printed
  want=$3
  main_has "$2"; rc=$(run)
  check "$1: $want" 'said "$want"'
}

state "true" "$ON" "reviewers: on, none listed"
state "true among other settings" '{"model":"opus","enabledPlugins":{"other@mentat":false,"mentat-reviewers@mentat":true}}' "reviewers: on, none listed"
state "false" "$OFF" "reviewers: off"
state "the key absent" '{"enabledPlugins":{"other@mentat":true}}' "reviewers: off"
state "enabledPlugins empty" '{"enabledPlugins":{}}' "reviewers: off"
state "enabledPlugins absent" '{"model":"opus"}' "reviewers: off"
state "no settings file" @absent "reviewers: off"
state "invalid JSON" '{"enabledPlugins":' "reviewers: unknown - $F could not be read as JSON"
state "an empty file" '' "reviewers: unknown - $F is not one JSON object"
state "two JSON values" "$ON$ON" "reviewers: unknown - $F is not one JSON object"
state "a JSON list" "[$ON]" "reviewers: unknown - $F is not one JSON object"
state "a JSON string" '"on"' "reviewers: unknown - $F is not one JSON object"
state "enabledPlugins a list" '{"enabledPlugins":["mentat-reviewers@mentat"]}' "reviewers: unknown - enabledPlugins in $F is not an object"
state "enabledPlugins null" '{"enabledPlugins":null}' "reviewers: unknown - enabledPlugins in $F is not an object"
state "null" '{"enabledPlugins":{"mentat-reviewers@mentat":null}}' "reviewers: unknown - mentat-reviewers@mentat in $F is neither true nor false"
state "the string true" '{"enabledPlugins":{"mentat-reviewers@mentat":"true"}}' "reviewers: unknown - mentat-reviewers@mentat in $F is neither true nor false"
state "a number" '{"enabledPlugins":{"mentat-reviewers@mentat":1}}' "reviewers: unknown - mentat-reviewers@mentat in $F is neither true nor false"
state "a folder named settings.json" @dir "reviewers: unknown - $F is not a regular file"
state "a symbolic link to a file that says true" @link "reviewers: unknown - $F is not a regular file"

# main changed after the clone's last fetch, both ways: the remote's main counts, never the
# stale origin/main, and the read leaves origin/main and git's record of the last fetch alone.
tracking() { git -C "$W" rev-parse refs/remotes/origin/main; }
tracked_settings() { git -C "$W" cat-file blob refs/remotes/origin/main:.claude/settings.json; }
last_fetch() { cksum "$W/.git/FETCH_HEAD" 2>/dev/null || echo none; }
main_has "$OFF"; git -C "$W" fetch -q origin; main_has "$ON"
before=$(tracking) before_fetch=$(last_fetch); rc=$(run)
check "main turned on after the last fetch, origin/main still off: on" 'said "reviewers: on, none listed" && [ "$(tracked_settings)" = "$OFF" ]'
check "the read leaves origin/main and the last-fetch record as they were" '[ "$(tracking)" = "$before" ] && [ "$(last_fetch)" = "$before_fetch" ] && [ "$before_fetch" != none ]'
git -C "$W" fetch -q origin; main_has "$OFF"
before=$(tracking) before_fetch=$(last_fetch); rc=$(run)
check "main turned off after the last fetch, origin/main still on: off" 'said "reviewers: off" && [ "$(tracked_settings)" = "$ON" ] && [ "$(tracking)" = "$before" ] && [ "$(last_fetch)" = "$before_fetch" ]'

# Only main on origin counts: an unmerged branch, a local commit, the working tree, local
# settings and user settings never do, either way.
main_has "$OFF"
(cd "$SEED" && git checkout -q -b feature && printf '%s' "$ON" >.claude/settings.json && git commit -qam on && git push -q origin feature && git checkout -q main) || exit 1
git -C "$W" fetch -q origin && git -C "$W" checkout -q -b feature origin/feature || exit 1
rc=$(run)
check "on only in an unmerged branch, checked out here: off" 'said "reviewers: off" && [ "$(cat "$W/.claude/settings.json")" = "$ON" ]'
git -C "$W" checkout -q main && git -C "$W" reset -q --hard origin/main || exit 1
printf '%s' "$ON" >"$W/.claude/settings.json" && git -C "$W" commit -qam "local on" || exit 1
rc=$(run)
check "on only in a local commit on main, not pushed: off" 'said "reviewers: off"'
git -C "$W" reset -q --hard origin/main || exit 1
printf '%s' "$ON" >"$W/.claude/settings.json"; rc=$(run); git -C "$W" checkout -q -- .claude/settings.json
check "on only in an uncommitted edit: off" 'said "reviewers: off"'
printf '%s' "$ON" >"$W/.claude/settings.local.json"; rc=$(run); rm "$W/.claude/settings.local.json"
check "on only in .claude/settings.local.json: off" 'said "reviewers: off"'
printf '%s' "$ON" >"$HOME/.claude/settings.json"; rc=$(run); rm "$HOME/.claude/settings.json"
check "on only in ~/.claude/settings.json: off" 'said "reviewers: off"'
main_has "$ON"
printf '%s' "$OFF" >"$W/.claude/settings.json"; printf '%s' "$OFF" >"$W/.claude/settings.local.json"; printf '%s' "$OFF" >"$HOME/.claude/settings.json"
rc=$(run)
git -C "$W" checkout -q -- .claude/settings.json; rm "$W/.claude/settings.local.json" "$HOME/.claude/settings.json"
check "on in main, off in the working tree, local and user settings: on" 'said "reviewers: on, none listed"'

# From a subdirectory, the top level's repository is read.
mkdir -p "$W/sub dir/deeper"
rc=$(run "$W/sub dir/deeper")
check "from a subdirectory: on, as at the top level" 'said "reviewers: on, none listed"'

# The default branch is the one origin's HEAD names, not main, and not the clone's own
# record of it (origin/HEAD, still main).
main_has "$ON"; git -C "$SEED" push -q origin HEAD:trunk || exit 1
main_has "$OFF"; git -C "$O" symbolic-ref HEAD refs/heads/trunk
rc=$(run)
check "origin's HEAD names trunk, on, while main is off: on" 'said "reviewers: on, none listed" && [ "$(git -C "$W" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ]'
main_has '{'; git -C "$SEED" push -q -f origin HEAD:trunk || exit 1; main_has "$ON"
rc=$(run)
check "trunk invalid while main is on: unknown, naming trunk" 'said "reviewers: unknown - .claude/settings.json on trunk could not be read as JSON"'
git -C "$O" symbolic-ref HEAD refs/heads/main
rc=$(run)
check "origin's HEAD back on main: on" 'said "reviewers: on, none listed"'

# Where no default branch can be found or read: unknown.
main_has "$ON"; git -C "$W" fetch -q origin
git -C "$W" remote set-url origin "$root/gone.git"; rc=$(run); git -C "$W" remote set-url origin "$O"
check "an unreachable origin, while the local origin/main says on: unknown" 'said "reviewers: unknown - origin'"'"'s default branch main could not be fetched" && [ "$(tracked_settings)" = "$ON" ]'
git -C "$O" update-ref --no-deref HEAD "$(git -C "$O" rev-parse main)" && git -C "$W" remote set-head origin -d || exit 1
rc=$(run)
check "origin's HEAD names no branch and the clone has no origin/HEAD: unknown" 'said "reviewers: unknown - origin'"'"'s default branch could not be found"'
git -C "$O" symbolic-ref HEAD refs/heads/main && git -C "$W" remote set-head origin main >/dev/null || exit 1
rc=$(run)
check "with origin/HEAD back, on again" 'said "reviewers: on, none listed"'
git init -q -b main "$root/no remote" && (cd "$root/no remote" && mkdir .claude && printf '%s' "$ON" >.claude/settings.json && git add -A && git commit -qm on) || exit 1
rc=$(run "$root/no remote")
check "a repository with no origin remote, its own file on: unknown" 'said "reviewers: unknown - the checkout has no origin remote"'
mkdir "$root/plain"
rc=$(run "$root/plain")
check "outside a git repository: unknown" 'said "reviewers: unknown - not inside a git repository"'
# Without jq, nothing can be read: the tools mentat reviewers needs, but jq.
mkdir "$root/nojq"
for t in bash env dirname readlink git sed head cat; do ln -s "$(command -v "$t")" "$root/nojq/$t"; done
rc=$(cd "$W" && PATH="$root/nojq" "$mentat" reviewers >"$STUB/out" 2>"$STUB/err"; echo $?)
check "without jq: unknown" 'said "reviewers: unknown - jq is not installed"'

# The list: MENTAT_REVIEWERS in the env object of the same file on the default branch, read
# only while the module is on. Each listed name gets a line: available, not available with
# why (the shipped reviewer's own offline check), or skipped when the module has no such
# reviewer. No tool runs and gh is never called.
said_lines() { # $1 the whole output
  [ "$rc" = 0 ] && [ "$(cat "$STUB/out")" = "$1" ] && [ ! -s "$STUB/err" ] && [ ! -f "$STUB/gh_calls" ] &&
    [ ! -f "$STUB/tool_calls" ] && [ -z "$(git -C "$W" for-each-ref refs/mentat)" ]
}
listing() { # $1 what main's settings hold, $2 the settings, $3 the whole output
  want=$3
  main_has "$2"; rc=$(run)
  check "$1" 'said_lines "$want"'
}
on_with() { printf '{"enabledPlugins":{"mentat-reviewers@mentat":true},"env":%s}' "$1"; }
listing "list codex: the listed reviewer and whether it is available" "$(on_with '{"MENTAT_REVIEWERS":"codex"}')" "reviewers: on
codex: available"
listing "list separated by spaces, tabs and a newline, in another order: the order given" "$(on_with '{"MENTAT_REVIEWERS":" other-9\t codex\n"}')" "reviewers: on
other-9: skipped (the mentat-reviewers module has no such reviewer)
codex: available"
listing "a name listed twice is counted once" "$(on_with '{"MENTAT_REVIEWERS":"codex, codex other-9,codex"}')" "reviewers: on
codex: available
other-9: skipped (the mentat-reviewers module has no such reviewer)"
listing "a name the module does not ship is skipped and named; the rest are listed" "$(on_with '{"MENTAT_REVIEWERS":"codex,other-9"}')" "reviewers: on
codex: available
other-9: skipped (the mentat-reviewers module has no such reviewer)"
# A core that ships without the module folder hands the command to the module's entry on
# PATH, so the module may run with an earlier core: here one whose lib/review.sh predates
# review_env, the command the module's adapters start their tool under. The module's real
# entries still find codex available.
older="$root/older core"
mkdir -p "$older" && cp -R "$(dirname "$mentat")" "$(dirname "$mentat")/../lib" "$older/" &&
  grep -v '^review_env=' "$(dirname "$mentat")/../lib/review.sh" >"$older/lib/review.sh" || exit 1
main_has "$(on_with '{"MENTAT_REVIEWERS":"codex"}')"
rc=$(cd "$W" && PATH="$(dirname "$mentat")/../plugins/mentat-reviewers/bin:$PATH" "$older/bin/mentat" reviewers >"$STUB/out" 2>"$STUB/err"; echo $?)
check "the module's entry on PATH, run by an earlier core with no review_env, finds codex available" 'said_lines "reviewers: on
codex: available"'
# Codex's offline check reports, with the reason, a Codex whose codex exec lacks
# --ignore-rules, and a Codex or the node running it installed in or above the home folder.
touch "$STUB/no_ignore_rules"
listing "a codex exec without --ignore-rules: codex is not available, saying why" "$(on_with '{"MENTAT_REVIEWERS":"codex"}')" "reviewers: on
codex: not available (codex exec does not accept --ignore-rules, which every Codex run passes: upgrade Codex)"
rm -f "$STUB/no_ignore_rules"
# It records any run: the location check comes before anything runs it.
mkdir -p "$HOME/.local/bin" && { printf '#!/bin/sh\n: >"$STUB/home_codex_ran"\n'; tail -n +2 "$root/tools/bin/codex"; } >"$HOME/.local/bin/codex" && chmod +x "$HOME/.local/bin/codex"
rm -f "$STUB/home_codex_ran"
main_has "$(on_with '{"MENTAT_REVIEWERS":"codex"}')"; rc=$(PATH="$HOME/.local/bin:$PATH" run)
rm -rf "$HOME/.local"
check "a codex installed inside the home folder is not available, saying why, and is never run" 'said_lines "reviewers: on
codex: not available (Codex is installed in or above the home folder, which the Codex profile never grants)" && [ ! -e "$STUB/home_codex_ran" ]'
mkdir -p "$root/node home/bin" "$HOME/.nvm/bin"
{ echo '#!/usr/bin/env node'; tail -n +2 "$root/tools/bin/codex"; } >"$root/node home/bin/codex"
printf '#!/bin/sh\nexec sh "$@"\n' >"$HOME/.nvm/bin/node"
chmod +x "$root/node home/bin/codex" "$HOME/.nvm/bin/node"
rc=$(PATH="$root/node home/bin:$HOME/.nvm/bin:$PATH" run)
rm -rf "$root/node home" "$HOME/.nvm"
check "a codex run by a node installed inside the home folder is not available, saying why" 'said_lines "reviewers: on
codex: not available (node, which runs Codex, is installed in or above the home folder, which the Codex profile never grants)"'
# Unpacked in the home folder, outside any bin folder, so no install prefix is inferred.
mkdir -p "$HOME/Downloads" && cp -p "$root/tools/bin/codex" "$HOME/Downloads/codex"
rc=$(PATH="$HOME/Downloads:$PATH" run)
rm -rf "$HOME/Downloads"
check "a codex unpacked in the home folder, outside a bin folder, is not available, saying why" 'said_lines "reviewers: on
codex: not available (Codex is installed in or above the home folder, which the Codex profile never grants)"'
mkdir -p "$root/node home/bin" "$HOME/Downloads"
{ echo '#!/usr/bin/env node'; tail -n +2 "$root/tools/bin/codex"; } >"$root/node home/bin/codex"
printf '#!/bin/sh\nexec sh "$@"\n' >"$HOME/Downloads/node"
chmod +x "$root/node home/bin/codex" "$HOME/Downloads/node"
rc=$(PATH="$root/node home/bin:$HOME/Downloads:$PATH" run)
rm -rf "$root/node home" "$HOME/Downloads"
check "a codex run by a node unpacked in the home folder, outside a bin folder, is not available, saying why" 'said_lines "reviewers: on
codex: not available (node, which runs Codex, is installed in or above the home folder, which the Codex profile never grants)"'
listing "the env object with no MENTAT_REVIEWERS: on, none listed" "$(on_with '{"OTHER":"codex"}')" "reviewers: on, none listed"
listing "an empty list: on, none listed" "$(on_with '{"MENTAT_REVIEWERS":""}')" "reviewers: on, none listed"
listing "a list of only commas and whitespace: on, none listed" "$(on_with '{"MENTAT_REVIEWERS":" ,, \t,"}')" "reviewers: on, none listed"
listing "a name with an uppercase letter: unknown, naming the problem" "$(on_with '{"MENTAT_REVIEWERS":"codex,Other"}')" "reviewers: unknown - MENTAT_REVIEWERS in $F holds a name with characters other than lowercase letters, digits and hyphens"
listing "a name with an underscore: unknown" "$(on_with '{"MENTAT_REVIEWERS":"co_dex"}')" "reviewers: unknown - MENTAT_REVIEWERS in $F holds a name with characters other than lowercase letters, digits and hyphens"
listing "a list that is not a string: unknown" "$(on_with '{"MENTAT_REVIEWERS":["codex"]}')" "reviewers: unknown - MENTAT_REVIEWERS in $F is not a string"
listing "a null list: unknown" "$(on_with '{"MENTAT_REVIEWERS":null}')" "reviewers: unknown - MENTAT_REVIEWERS in $F is not a string"
listing "env that is not an object: unknown" "$(on_with '"MENTAT_REVIEWERS=codex"')" "reviewers: unknown - env in $F is not an object"
listing "the module off with a malformed list: off" '{"enabledPlugins":{"mentat-reviewers@mentat":false},"env":{"MENTAT_REVIEWERS":"Codex"}}' "reviewers: off"
listing "the module off with a list: off" '{"enabledPlugins":{"mentat-reviewers@mentat":false},"env":{"MENTAT_REVIEWERS":"codex"}}' "reviewers: off"
# Only the default branch's committed list counts: never the process environment, local or
# user settings, the working tree or a checked-out branch.
main_has "$ON"
rc=$(MENTAT_REVIEWERS=codex run)
check "MENTAT_REVIEWERS in the process environment is not read" 'said_lines "reviewers: on, none listed"'
printf '%s' "$(on_with '{"MENTAT_REVIEWERS":"codex"}')" >"$W/.claude/settings.local.json"
printf '%s' "$(on_with '{"MENTAT_REVIEWERS":"codex"}')" >"$HOME/.claude/settings.json"
printf '%s' "$(on_with '{"MENTAT_REVIEWERS":"codex"}')" >"$W/.claude/settings.json"
rc=$(run)
git -C "$W" checkout -q -- .claude/settings.json; rm "$W/.claude/settings.local.json" "$HOME/.claude/settings.json"
check "a list in local settings, user settings and the working tree is not read" 'said_lines "reviewers: on, none listed"'
main_has "$(on_with '{"MENTAT_REVIEWERS":"codex"}')"
(cd "$SEED" && git checkout -q -b listing && printf '%s' "$(on_with '{"MENTAT_REVIEWERS":"other-9"}')" >.claude/settings.json && git commit -qam other && git push -q origin listing && git checkout -q main) || exit 1
git -C "$W" fetch -q origin && git -C "$W" checkout -q -b listing origin/listing || exit 1
rc=$(run)
git -C "$W" checkout -q main || exit 1
check "a checked-out branch that lists another reviewer: the default branch's list counts" 'said_lines "reviewers: on
codex: available"'
# A core with no module folder and no entry on PATH: each listed name is not available.
mkdir "$root/bare" && cp -R "$(dirname "$mentat")/../bin" "$(dirname "$mentat")/../lib" "$root/bare/" || exit 1
rc=$(cd "$W" && PATH="$root/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin" "$root/bare/bin/mentat" reviewers >"$STUB/out" 2>"$STUB/err"; echo $?)
check "without the reviewers module, each listed name is not available, saying why" 'said_lines "reviewers: on
codex: not available (the mentat-reviewers module was not found)"'

# Usage: no arguments.
rc=$(cd "$W" && "$mentat" reviewers on >"$STUB/out" 2>"$STUB/err"; echo $?)
check "an argument is a usage error (exit 64), with nothing on stdout" '[ "$rc" = 64 ] && [ "$(cat "$STUB/err")" = "mentat: usage: mentat reviewers" ] && [ ! -s "$STUB/out" ]'
rc=$("$mentat" nonsense >/dev/null 2>"$STUB/err"; echo $?)
check "mentat's usage names mentat reviewers" '[ "$rc" = 64 ] && grep -qF "| mentat reviewers |" "$STUB/err"'

[ "$failures" -eq 0 ]
