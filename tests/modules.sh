#!/usr/bin/env bash
# shellcheck disable=SC2016
# (File-wide: each check is a string evaluated after its case runs.)
# Checks the marketplace and its module plugins: each manifest parses and matches its
# marketplace entry, the marketplace lists the core plugin and the four modules,
# this repository's committed settings turn on the core plugin and
# the modules it uses and list its outside reviewers, and bin/mentat hands the reviewers
# module's commands to its entries, which name a core of another version, and reads the
# removed orchestrator state command as a usage error. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
failures=0
check() { if eval "$2"; then printf 'PASS: modules %s\n' "$1"; else printf 'FAIL: modules %s\n' "$1"; failures=$((failures + 1)); fi; }

market=.claude-plugin/marketplace.json
settings=.claude/settings.json
modules="mentat-reviewers mentat-linear mentat-lead mentat-public-text"

check "$market parses" 'jq -e . "$market" >/dev/null'
mname=$(jq -r '.name // empty' "$market" 2>/dev/null)
check "the marketplace lists exactly the core plugin and the four modules" \
  '[ "$(jq -r "[.plugins[].name] | sort | join(\" \")" "$market")" = "mentat mentat-lead mentat-linear mentat-public-text mentat-reviewers" ]'
check "the core plugin is served from the repository root" \
  '[ "$(jq -r ".plugins[] | select(.name == \"mentat\") | .source" "$market")" = ./ ]'
check ".claude-plugin/plugin.json parses" 'jq -e "type == \"object\"" .claude-plugin/plugin.json >/dev/null'
check ".claude-plugin/plugin.json sets license to MIT" '[ "$(jq -r ".license // empty" .claude-plugin/plugin.json)" = MIT ]'

for m in $modules; do
  manifest=plugins/$m/.claude-plugin/plugin.json
  check "$manifest parses" 'jq -e "type == \"object\"" "$manifest" >/dev/null'
  check "$manifest is named $m" '[ "$(jq -r ".name" "$manifest")" = "$m" ]'
  check "$manifest sets license to MIT" '[ "$(jq -r ".license // empty" "$manifest")" = MIT ]'
  check "the marketplace serves $m from ./plugins/$m" \
    '[ "$(jq -r --arg m "$m" ".plugins[] | select(.name == \$m) | .source" "$market")" = "./plugins/$m" ]'
  check "the marketplace entry for $m has the manifest's description" \
    '[ -n "$(jq -r ".description // empty" "$manifest")" ] && [ "$(jq -r --arg m "$m" ".plugins[] | select(.name == \$m) | .description" "$market")" = "$(jq -r ".description" "$manifest")" ]'
done

check "$settings parses" 'jq -e . "$settings" >/dev/null'
for m in mentat mentat-lead mentat-reviewers mentat-public-text; do
  check "$settings turns on $m@$mname" '[ -n "$mname" ] && jq -e --arg k "$m@$mname" ".enabledPlugins[\$k] == true" "$settings" >/dev/null'
done
check "$settings lists no outside reviewers, which each user's settings file lists" '! jq -e ".env // {} | has(\"MENTAT_REVIEWERS\")" "$settings" >/dev/null'
check "$settings leaves mentat-linear@$mname to each user" '! jq -e --arg k "mentat-linear@$mname" ".enabledPlugins | has(\$k)" "$settings" >/dev/null'

# bin/mentat hands review --outside, with its other options in the order --request <file>,
# --require-ci, the number, and second-opinion, with the arguments after its mode, to the
# reviewers module's entries with MENTAT_ROOT set to its own folder: the copy in its
# plugins/mentat-reviewers/bin, else the entry on PATH, else it exits 64. Each stub entry
# prints its name and MENTAT_ROOT, then each argument in brackets, and exits 7. PATH holds
# only the system folders besides, so no copy a session with the module on has there runs.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
sys=/usr/bin:/bin
mkdir "$tmp/stubs" || exit 1
for e in mentat-review-outside mentat-second-opinion; do
  cat >"$tmp/stubs/$e" <<'EOF'
#!/bin/sh
printf '%s %s\n' "${0##*/}" "$MENTAT_ROOT"
for a; do printf '[%s]\n' "$a"; done
exit 7
EOF
  chmod +x "$tmp/stubs/$e" || exit 1
done
handed() { # $1 entry, $2 MENTAT_ROOT it must get, $3... the arguments it must get
  local want="$1 $2" a
  shift 2
  for a; do want="$want
[$a]"; done
  [ "$rc" = 7 ] && [ "$out" = "$want" ]
}
# A core that ships without the module folder: a copy of core without it.
mkdir "$tmp/bare" && cp -R bin lib "$tmp/bare/" || exit 1
bare=$(cd -P "$tmp/bare" && pwd) || exit 1
out=$(MENTAT_ROOT=/elsewhere PATH="$tmp/stubs:$sys" "$bare/bin/mentat" second-opinion "a b" "" 2>&1); rc=$?
check "without the module folder, second-opinion goes to mentat-second-opinion on PATH, with its arguments, MENTAT_ROOT set to core's folder and its exit status" 'handed mentat-second-opinion "$bare" "a b" ""'
out=$(PATH="$tmp/stubs:$sys" "$bare/bin/mentat" review --outside --request "a b" 7 2>&1); rc=$?
check "without the module folder, review --outside goes to mentat-review-outside on PATH, with its options without --outside" 'handed mentat-review-outside "$bare" --request "a b" 7'
# A module of another version gets the options in the order --request <file>, --require-ci,
# the number, which every version reads, wherever they were given.
out=$(PATH="$tmp/stubs:$sys" "$bare/bin/mentat" review 7 --require-ci --outside --request "a b" 2>&1); rc=$?
check "without the module folder, review with --outside and its options after the number hands mentat-review-outside on PATH the options before the number" 'handed mentat-review-outside "$bare" --request "a b" --require-ci 7'

# A copy of core whose module folder holds the stubs.
mkdir -p "$tmp/core/plugins/mentat-reviewers" && cp -R bin lib "$tmp/core/" && cp -R "$tmp/stubs" "$tmp/core/plugins/mentat-reviewers/bin" || exit 1
core=$(cd -P "$tmp/core" && pwd) || exit 1
out=$(PATH="$sys" "$core/bin/mentat" second-opinion "a b" 2>&1); rc=$?
check "with none on PATH, second-opinion goes to the module's copy in the checkout" 'handed mentat-second-opinion "$core" "a b"'
out=$(PATH="$sys" "$core/bin/mentat" review --outside 7 2>&1); rc=$?
check "with none on PATH, review --outside goes to the module's copy in the checkout" 'handed mentat-review-outside "$core" 7'
# With both, the copy that ships with core runs: an entry on PATH that prints something else
# (an installed module at another version) is not used.
mkdir "$tmp/installed" && printf '#!/bin/sh\necho installed\nexit 7\n' >"$tmp/installed/mentat-second-opinion" && chmod +x "$tmp/installed/mentat-second-opinion" || exit 1
out=$(PATH="$tmp/installed:$sys" "$core/bin/mentat" second-opinion "a b" 2>&1); rc=$?
check "with an entry on PATH too, second-opinion goes to the module's copy in the checkout" 'handed mentat-second-opinion "$core" "a b"'
# This checkout's own entries: each reads its arguments (a usage error).
out=$(PATH="$sys" bin/mentat second-opinion 2>&1); rc=$?
check "with none on PATH, this checkout's mentat-second-opinion runs" '[ "$rc" = 64 ] && [ "$out" = "mentat: usage: mentat second-opinion [--first] <file>" ]'
# A time limit of 0 in the settings file passes bin/mentat, which hands --outside over before it
# reads the file, and is refused inside the entry, before any read. Its first line is the
# refusal; with gh not on this PATH, the next names the mentat-git step (lib/gate-hint.sh).
mkdir -p "$tmp/home/.config/mentat" && printf '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 0}\n' >"$tmp/home/.config/mentat/config.json" || exit 1
out=$(HOME="$tmp/home" PATH="$sys" bin/mentat review 7 --outside 2>&1); rc=$?
check "with none on PATH, this checkout's mentat-review-outside runs for review 7 --outside and refuses a time limit of 0 in the settings file" '[ "$rc" = 1 ] && [ "$(head -n 1 <<<"$out")" = "mentat: MENTAT_REVIEW_TIMEOUT_SECONDS in ~/.config/mentat/config.json must be a whole number of 1 or more; no reviewer ran" ]'
# The mode one outside reviewer ran by is gone: it is a usage error that starts nothing.
out=$(PATH="$tmp/stubs:$sys" "$core/bin/mentat" review --codex 7 2>&1); rc=$?
check "review --codex 7 exits 64 with the usage line, which names --outside, and hands nothing over" '[ "$rc" = 64 ] && [ "$out" = "mentat: usage: mentat review [--outside [--all]] [--request <file>] [--require-ci] <pull request number>" ]'

# With neither: the copy of core without the module folder, and nothing on PATH.
for args in "second-opinion a" "review --outside 7" "review 7 --outside" "review --request f 7 --outside --require-ci"; do
  # shellcheck disable=SC2086 # the words are the arguments
  out=$(PATH="$sys" "$tmp/bare/bin/mentat" $args 2>&1); rc=$?
  check "with no entry on PATH or in the checkout, $args exits 64 naming the module and no reviewer" '[ "$rc" = 64 ] && [ "$out" = "mentat: this command needs the mentat-reviewers module, which was not found: turn it on and run again" ]'
done

# An entry run alone, without MENTAT_ROOT, says what it needs.
for e in mentat-review-outside mentat-reviewer-list mentat-second-opinion; do
  out=$(env -u MENTAT_ROOT "plugins/mentat-reviewers/bin/$e" 7 2>&1); rc=$?
  check "$e without MENTAT_ROOT exits 64 and says it needs it" '[ "$rc" = 64 ] && grep -q "^$e: needs MENTAT_ROOT" <<<"$out"'
done

# An older core, one that ships without the module folder and without a library this module's
# entries name (publish-check, which its bin/mentat then does not load), hands review --outside
# to this checkout's mentat-review-outside on PATH, which exits 1 before any read, saying core
# and the module differ, how to update both and to start a new session.
mkdir "$tmp/older" && cp -R bin lib "$tmp/older/" && rm "$tmp/older/lib/publish-check.sh" \
  && sed 's/ publish-check / /' bin/mentat >"$tmp/older/bin/mentat" || exit 1
older=$(cd -P "$tmp/older" && pwd) || exit 1
check "the older core's bin/mentat loads no publish-check library" '! grep -q publish-check "$older/bin/mentat"'
out=$(PATH="$PWD/plugins/mentat-reviewers/bin:$sys" "$older/bin/mentat" review --outside 7 2>&1); rc=$?
check "review --outside with an older core that lacks a library the module names exits 1 naming it, the update of core and the module, and a new session" '[ "$rc" = 1 ] && [ "$out" = "mentat: missing $older/lib/publish-check.sh: Mentat core and the mentat-reviewers module are different versions. Update both: run claude plugin marketplace update mentat, then claude plugin update mentat@mentat and claude plugin update mentat-reviewers@mentat, each with --scope set to where it is installed, then start a new session: a running session keeps the version it loaded until it restarts." ]'

# The removed orchestrator state command is a usage error: bin/mentat prints its own usage line,
# which does not name it, and exits 64. The command word is held in a variable, so this file
# holds no removed name (tests/references.sh). Only reading forms run, so no store is written.
sub=state
# shellcheck disable=SC2034 # the checks' strings read it
usage=$(PATH="$sys" bin/mentat 2>&1)
check "bin/mentat's usage line does not name the removed $sub command" '[[ $usage == "mentat: usage: mentat review "* ]] && [[ $usage != *"mentat $sub"* ]]'
for args in "" show; do
  # shellcheck disable=SC2086 # the words are the arguments
  out=$(PATH="$sys" bin/mentat "$sub" $args 2>&1); rc=$?
  check "bin/mentat $sub${args:+ $args} exits 64 with bin/mentat's usage line" '[ "$rc" = 64 ] && [ "$out" = "$usage" ]'
done

[ "$failures" -eq 0 ]
