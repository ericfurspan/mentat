#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for which outside reviewers run here (reviewers_state in lib/shared/reviewers.sh) and
# `mentat reviewers`: the list in ~/.config/mentat/config.json, which a repository's committed
# .claude/settings.json only narrows, using real git origins and a stub gh that records any call.
# Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin" "$root/home/.claude" "$root/home/.config/mentat"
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

# The settings file in the home: config <json> writes it, no_config removes it. It starts
# with an empty list.
config() { printf '%s\n' "$1" >"$HOME/.config/mentat/config.json"; }
no_config() { rm -f "$HOME/.config/mentat/config.json"; }
config '{"MENTAT_REVIEWERS": []}'
# A repository's committed settings: ON keeps the file's list whole, OFF commits off.
ON='{"model":"opus"}'
OFF='{"env":{"MENTAT_REVIEWERS":"off"}}'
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

# Situation c: with an empty list, or no file or no list at all, none is listed; off only
# where the repository commits off.
state "no committed list, the file's list empty" "$ON" "reviewers: on, none listed"
state "committed off" "$OFF" "reviewers: off"
state "committed off among other settings, the module switched on" '{"model":"opus","enabledPlugins":{"mentat-reviewers@mentat":true},"env":{"OTHER":"x","MENTAT_REVIEWERS":" off "}}' "reviewers: off"
state "the module switched off and no committed list: the switch is not read" '{"enabledPlugins":{"mentat-reviewers@mentat":false}}' "reviewers: on, none listed"
state "no settings file in the repository" @absent "reviewers: on, none listed"
no_config
state "c: no settings file in the home either" @absent "reviewers: on, none listed"
config '{"MENTAT_REVIEW_MODEL": "opus"}'
state "c: a settings file with no MENTAT_REVIEWERS" "$ON" "reviewers: on, none listed"
config '{"MENTAT_REVIEWERS": []}'
state "invalid JSON" '{"env":' "reviewers: unknown - $F could not be read as JSON"
state "an empty file" '' "reviewers: unknown - $F is not one JSON object"
state "two JSON values" "$ON$ON" "reviewers: unknown - $F is not one JSON object"
state "a JSON list" "[$ON]" "reviewers: unknown - $F is not one JSON object"
state "a JSON string" '"on"' "reviewers: unknown - $F is not one JSON object"
state "a folder named settings.json" @dir "reviewers: unknown - $F is not a regular file"
state "a symbolic link to a file" @link "reviewers: unknown - $F is not a regular file"
# A fault in the home's settings file makes the state unknown, naming the key, never a value.
config '{"MENTAT_REVIEWERS": ["codex", "Invented-Secret"]}'
state "the home's list holding a name with an uppercase letter" "$ON" "reviewers: unknown - MENTAT_REVIEWERS in ~/.config/mentat/config.json is not an array of names (each lowercase letters, digits and hyphens)"
config '{"MENTAT_REVIEWERS": "codex"}'
state "the home's list a string" "$ON" "reviewers: unknown - MENTAT_REVIEWERS in ~/.config/mentat/config.json is not an array of names (each lowercase letters, digits and hyphens)"
config '{"MENTAT_REVIEWER_CODEX_COMMAND": "invented-secret"}'
state "a command that is not an absolute path" "$ON" "reviewers: unknown - MENTAT_REVIEWER_CODEX_COMMAND in ~/.config/mentat/config.json is not an absolute path (a string; ~ is not expanded)"
config '{"MENTAT_REVIEWER_codex_COMMAND": "/invented"}'
state "a command key not upper-cased" "$ON" "reviewers: unknown - ~/.config/mentat/config.json holds MENTAT_REVIEWER_codex_COMMAND, which is not a Mentat setting"
config '{"MENTAT_REVIEWERS": []}'

# main changed after the clone's last fetch, both ways: the remote's main counts, never the
# stale origin/main, and the read leaves origin/main and git's record of the last fetch alone.
tracking() { git -C "$W" rev-parse refs/remotes/origin/main; }
tracked_settings() { git -C "$W" cat-file blob refs/remotes/origin/main:.claude/settings.json; }
last_fetch() { cksum "$W/.git/FETCH_HEAD" 2>/dev/null || echo none; }
main_has "$OFF"; git -C "$W" fetch -q origin; main_has "$ON"
before=$(tracking) before_fetch=$(last_fetch); rc=$(run)
check "main stopped committing off after the last fetch, origin/main still off: on" 'said "reviewers: on, none listed" && [ "$(tracked_settings)" = "$OFF" ]'
check "the read leaves origin/main and the last-fetch record as they were" '[ "$(tracking)" = "$before" ] && [ "$(last_fetch)" = "$before_fetch" ] && [ "$before_fetch" != none ]'
git -C "$W" fetch -q origin; main_has "$OFF"
before=$(tracking) before_fetch=$(last_fetch); rc=$(run)
check "main committed off after the last fetch, origin/main still on: off" 'said "reviewers: off" && [ "$(tracked_settings)" = "$ON" ] && [ "$(tracking)" = "$before" ] && [ "$(last_fetch)" = "$before_fetch" ]'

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
check "a repository with no origin remote: unknown" 'said "reviewers: unknown - the checkout has no origin remote"'
mkdir "$root/plain"
rc=$(run "$root/plain")
check "outside a git repository: unknown" 'said "reviewers: unknown - not inside a git repository"'
# Without jq, nothing can be read: the tools mentat reviewers needs, but jq.
mkdir "$root/nojq"
for t in bash env dirname readlink git sed head cat; do ln -s "$(command -v "$t")" "$root/nojq/$t"; done
rc=$(cd "$W" && PATH="$root/nojq" "$mentat" reviewers >"$STUB/out" 2>"$STUB/err"; echo $?)
check "without jq: unknown" 'said "reviewers: unknown - jq is not installed"'

# The list: MENTAT_REVIEWERS in the home's settings file, narrowed by the string
# env.MENTAT_REVIEWERS of .claude/settings.json on the default branch. Each name that runs gets
# a line: available, or not available with why (its adapter's offline check: Codex's own, or
# the command adapter's, which names the key of a missing command). No tool runs and gh is
# never called.
said_lines() { # $1 the whole output
  [ "$rc" = 0 ] && [ "$(cat "$STUB/out")" = "$1" ] && [ ! -s "$STUB/err" ] && [ ! -f "$STUB/gh_calls" ] &&
    [ ! -f "$STUB/tool_calls" ] && [ -z "$(git -C "$W" for-each-ref refs/mentat)" ]
}
listing() { # $1 the case, $2 the home's list as JSON, $3 main's settings, $4 the whole output
  want=$4
  config "{\"MENTAT_REVIEWERS\": $2}"; main_has "$3"; rc=$(run)
  check "$1" 'said_lines "$want"'
}
committed() { printf '{"env":{"MENTAT_REVIEWERS":%s}}' "$1"; }
OTHER_NOT_SET="other-9: not available (MENTAT_REVIEWER_OTHER_9_COMMAND is not set in ~/.config/mentat/config.json)"
listing "list codex: the listed reviewer and whether it is available" '["codex"]' "$ON" "reviewers: on
codex: available"
listing "a list in another order: the order given" '["other-9", "codex"]' "$ON" "reviewers: on
$OTHER_NOT_SET
codex: available"
listing "a name listed twice is counted once" '["codex", "codex", "other-9", "codex"]' "$ON" "reviewers: on
codex: available
$OTHER_NOT_SET"
config '{"MENTAT_REVIEWERS": ["codex"], "MENTAT_SECURITY_REVIEWERS": ["other-9", "codex"]}'; main_has "$ON"; rc=$(run)
want="reviewers: on
codex: available
$OTHER_NOT_SET"
check "a name only the security list names gets a line too, a name in both lists one" 'said_lines "$want"'
listing "a name with no adapter of its own and no command: not available, naming its command's key" '["codex", "other-9"]' "$ON" "reviewers: on
codex: available
$OTHER_NOT_SET"
listing "an empty committed list: off, as a committed off is" '["codex", "other-9"]' "$(committed '""')" "reviewers: off"
listing "a committed list of only commas and whitespace: off, as a committed off is" '["codex"]' "$(committed '" ,, \t,"')" "reviewers: off"
# Situation h: a repository commits off, or a list that keeps only its names.
listing "h: a committed off: off, whatever the home lists" '["codex", "other-9"]' "$OFF" "reviewers: off"
listing "h: a committed list keeps only those names, in the home's order" '["other-9", "codex", "third"]' "$(committed '"codex, other-9"')" "reviewers: on
$OTHER_NOT_SET
codex: available"
listing "h: a committed list names one the home does not list: it never runs" '["codex"]' "$(committed '"codex unlisted-2"')" "reviewers: on
codex: available"
listing "h: a committed list keeping none of the home's names: none listed" '["codex"]' "$(committed '"other-9"')" "reviewers: on, none listed"
listing "a committed list read whatever the module switch says" '["codex", "other-9"]' '{"enabledPlugins":{"mentat-reviewers@mentat":false},"env":{"MENTAT_REVIEWERS":"other-9"}}' "reviewers: on
$OTHER_NOT_SET"
listing "a committed name with an uppercase letter: unknown, naming the problem" '["codex"]' "$(committed '"codex,Other"')" "reviewers: unknown - MENTAT_REVIEWERS in $F holds a name with characters other than lowercase letters, digits and hyphens"
listing "a committed name with an underscore: unknown" '["codex"]' "$(committed '"co_dex"')" "reviewers: unknown - MENTAT_REVIEWERS in $F holds a name with characters other than lowercase letters, digits and hyphens"
listing "a committed list that is not a string: unknown" '["codex"]' "$(committed '["codex"]')" "reviewers: unknown - MENTAT_REVIEWERS in $F is not a string"
listing "a committed null list: unknown" '["codex"]' "$(committed null)" "reviewers: unknown - MENTAT_REVIEWERS in $F is not a string"
listing "a committed env that is not an object: unknown" '["codex"]' '{"env":"MENTAT_REVIEWERS=codex"}' "reviewers: unknown - env in $F is not an object"
# A reviewer's command: the one the home's file names, never the process environment's.
jq -n --arg c "$root/tools/bin/codex" '{MENTAT_REVIEWERS: ["codex", "other-9"], MENTAT_REVIEWER_CODEX_COMMAND: $c, MENTAT_REVIEWER_OTHER_9_COMMAND: $c}' >"$HOME/.config/mentat/config.json"
main_has "$ON"; rc=$(PATH="$root/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin" run)
check "commands the home's file names, codex off PATH: both available" 'said_lines "reviewers: on
codex: available
other-9: available"'
jq -n --arg c "$root/tools/no-such-codex" '{MENTAT_REVIEWERS: ["codex"], MENTAT_REVIEWER_CODEX_COMMAND: $c}' >"$HOME/.config/mentat/config.json"
rc=$(run)
check "a codex command that names no executable file: not available, naming the key, never the path" 'said_lines "reviewers: on
codex: not available (MENTAT_REVIEWER_CODEX_COMMAND does not name an executable file)"'
config '{"MENTAT_REVIEWERS": ["other-9"]}'
rc=$(MENTAT_REVIEWER_OTHER_9_COMMAND="$root/tools/bin/codex" run)
check "a command in the process environment is not read" 'said_lines "reviewers: on
$OTHER_NOT_SET"'
config '{"MENTAT_REVIEWERS": ["codex"]}'
# A core that ships without the module folder hands the command to the module's entry on
# PATH, so the module may run with an earlier core: here one whose lib/review.sh predates
# review_env, the command the module's adapters start their tool under. The module's real
# entries still find codex available.
older="$root/older core"
mkdir -p "$older" && cp -R "$(dirname "$mentat")" "$(dirname "$mentat")/../lib" "$older/" &&
  grep -v '^review_env=' "$(dirname "$mentat")/../lib/review.sh" >"$older/lib/review.sh" || exit 1
main_has "$ON"
rc=$(cd "$W" && PATH="$(dirname "$mentat")/../plugins/mentat-reviewers/bin:$PATH" "$older/bin/mentat" reviewers >"$STUB/out" 2>"$STUB/err"; echo $?)
check "the module's entry on PATH, run by an earlier core with no review_env, finds codex available" 'said_lines "reviewers: on
codex: available"'
# Codex's offline check reports, with the reason, a Codex whose codex exec lacks
# --ignore-rules, and a Codex or the node running it installed in or above the home folder.
touch "$STUB/no_ignore_rules"
listing "a codex exec without --ignore-rules: codex is not available, saying why" '["codex"]' "$ON" "reviewers: on
codex: not available (codex exec does not accept --ignore-rules, which every Codex run passes: upgrade Codex)"
rm -f "$STUB/no_ignore_rules"
# It records any run: the location check comes before anything runs it.
mkdir -p "$HOME/.local/bin" && { printf '#!/bin/sh\n: >"$STUB/home_codex_ran"\n'; tail -n +2 "$root/tools/bin/codex"; } >"$HOME/.local/bin/codex" && chmod +x "$HOME/.local/bin/codex"
rm -f "$STUB/home_codex_ran"
rc=$(PATH="$HOME/.local/bin:$PATH" run)
check "a codex installed inside the home folder is not available, saying why, and is never run" 'said_lines "reviewers: on
codex: not available (Codex is installed in or above the home folder, which the Codex profile never grants)" && [ ! -e "$STUB/home_codex_ran" ]'
jq -n --arg c "$HOME/.local/bin/codex" '{MENTAT_REVIEWERS: ["codex"], MENTAT_REVIEWER_CODEX_COMMAND: $c}' >"$HOME/.config/mentat/config.json"
rc=$(run)
check "a codex command the home's file names inside the home folder is not available, saying why, and is never run" 'said_lines "reviewers: on
codex: not available (Codex is installed in or above the home folder, which the Codex profile never grants)" && [ ! -e "$STUB/home_codex_ran" ]'
rm -rf "$HOME/.local"
config '{"MENTAT_REVIEWERS": ["codex"]}'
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
# Only the home's file lists and only the default branch's committed list narrows: never the
# process environment, local or user settings, the working tree or a checked-out branch.
config '{"MENTAT_REVIEWERS": []}'; main_has "$ON"
rc=$(MENTAT_REVIEWERS=codex run)
check "MENTAT_REVIEWERS in the process environment is not read" 'said_lines "reviewers: on, none listed"'
printf '%s' "$(committed '"codex"')" >"$W/.claude/settings.local.json"
printf '%s' "$(committed '"codex"')" >"$HOME/.claude/settings.json"
printf '%s' "$(committed '"codex"')" >"$W/.claude/settings.json"
rc=$(run)
git -C "$W" checkout -q -- .claude/settings.json; rm "$W/.claude/settings.local.json" "$HOME/.claude/settings.json"
check "a list in local settings, user settings and the working tree is not read" 'said_lines "reviewers: on, none listed"'
config '{"MENTAT_REVIEWERS": ["codex", "other-9"]}'; main_has "$(committed '"codex"')"
(cd "$SEED" && git checkout -q -b listing && printf '%s' "$(committed '"other-9"')" >.claude/settings.json && git commit -qam other && git push -q origin listing && git checkout -q main) || exit 1
git -C "$W" fetch -q origin && git -C "$W" checkout -q -b listing origin/listing || exit 1
rc=$(run)
git -C "$W" checkout -q main || exit 1
check "a checked-out branch that keeps another reviewer: the default branch's list counts" 'said_lines "reviewers: on
codex: available"'
# A core with no module folder and no entry on PATH: each listed name is not available.
config '{"MENTAT_REVIEWERS": ["codex"]}'; main_has "$ON"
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
