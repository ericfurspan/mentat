#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat check`, using a stub gh and a real git origin. Prints
# PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin"
failures=0
check() { if eval "$2"; then printf 'PASS: check %s\n' "$1"; else printf 'FAIL: check %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh: files in $STUB switch behavior. Any call that is not a GET or a read is
# recorded in $STUB/writes and fails.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "auth status") [ -f "$STUB/signed_out" ] && { echo "token: gho_secret_signed_out" >&2; exit 1; }; echo "token: gho_secret"; exit 0 ;;
  "repo view") [ -f "$STUB/no_repo" ] && exit 1; echo owner/repo ;;
  "api -X")
    [ "$3" = GET ] || { echo "$*" >>"$STUB/writes"; exit 98; }
    case "$4" in
      repos/owner/repo) [ -f "$STUB/unreadable" ] && exit 1
        case "$*" in
          *delete_branch_on_merge*)
            if [ -f "$STUB/keeps_branches" ]; then echo false
            elif [ -f "$STUB/setting_unreadable" ]; then echo unknown
            else echo true; fi ;;
          *) echo owner/repo ;;
        esac ;;
      # The account's private repository names: $STUB/repos, by default one on the list,
      # and those reached only as a collaborator, $STUB/repos_collaborator. Any other
      # affiliation fails. A failed lookup also prints a name, which must never reach the output.
      'user/repos?affiliation=owner,organization_member,collaborator&visibility=private&per_page=100')
        if [ -f "$STUB/repos_fail" ]; then echo stubleakedrepo; echo stubleakedrepo >&2; exit 1; fi
        # The list was readable a moment ago, so the comparison itself fails.
        if [ -f "$STUB/list_unreadable_after_lookup" ]; then chmod 000 "$HOME/.config/mentat/config.json"; fi
        if [ -f "$STUB/repos" ]; then cat "$STUB/repos"; else echo stubword; fi
        if [ -f "$STUB/repos_collaborator" ]; then cat "$STUB/repos_collaborator"; fi ;;
      *) exit 1 ;;
    esac ;;
  *) echo "$*" >>"$STUB/writes"; exit 99 ;;
esac
STUBEOF
# claude: --version prints $STUB/claude_version, by default 2.1.295; otherwise prints
# $STUB/plugins, by default one Mentat copy; exits 1 too if $STUB/claude_fail exists. Any call
# but these is recorded in $STUB/writes and fails. Stands in for a real claude, whose version
# and copies would change these results. Stderr carries a path that must not print.
cat >"$root/bin/claude" <<'STUBEOF'
#!/usr/bin/env bash
if [ "$*" = --version ]; then
  echo "/stubleakedpath/stubprojectname" >&2
  if [ -f "$STUB/claude_version" ]; then cat "$STUB/claude_version"; else echo "2.1.295 (Claude Code)"; fi
  exit 0
fi
printf 'claude %s traffic=%s\n' "$*" "${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:-}" >>"$STUB/calls"
[ "$*" = "plugin list --json" ] || { echo "$*" >>"$STUB/writes"; exit 99; }
echo "/stubleakedpath/stubprojectname" >&2
if [ -f "$STUB/plugins" ]; then cat "$STUB/plugins"
else echo '[{"enabled":true,"id":"mentat@mentat","installPath":"/stubleakedpath/stubprojectname","scope":"user","version":"1.0.0"}]'; fi
[ ! -f "$STUB/claude_fail" ]
STUBEOF
# gitleaks: prints a version.
cat >"$root/bin/gitleaks" <<'STUBEOF'
#!/usr/bin/env bash
[ "$1" = version ] && echo "8.99.9"
exit 0
STUBEOF
chmod +x "$root/bin/gh" "$root/bin/claude" "$root/bin/gitleaks"
export PATH="$root/bin:$PATH"

export HOME="$root/home"
# The test's own global and system git config, empty but where a case sets a hooks path.
export GIT_CONFIG_GLOBAL="$root/gitconfig" GIT_CONFIG_SYSTEM="$root/gitconfig-system"
: >"$GIT_CONFIG_GLOBAL"; : >"$GIT_CONFIG_SYSTEM"
unset GIT_CONFIG_NOSYSTEM MENTAT_GIT_HOOKS
# The review settings, which check warns about while only this environment sets them.
unset MENTAT_REVIEW_MODEL MENTAT_FALLBACK_REVIEW_MODEL MENTAT_REVIEW_TIMEOUT_SECONDS
# An installed and current copy of the git hooks, in use for every case but those that change it.
unset GIT_CONFIG_COUNT
export MENTAT_GIT_HOOKS_DIR="$root/installed"
cp -Rp "$(dirname "$mentat")/../git-hooks" "$MENTAT_GIT_HOOKS_DIR"
# The old files, never read, which no case has but those that make them.
LIST="$HOME/.config/mentat/private-words"
KEPT="$HOME/.config/mentat/warn-kept-branches"
mkdir -p "$(dirname "$LIST")"
# Check runs in a clone of an origin whose main commits outside reviewers off, so the codex
# line is OK whether or not it is installed. origin_has sets main's settings. The home's
# settings file holds the reviewer list (listed sets it; it starts as codex), the private word
# list (words sets it from lines; it starts as stubword; null leaves it out) and the
# kept-branches switch, on for every case but those that turn it off (null leaves it out).
REVIEWERS_OFF='{"env":{"MENTAT_REVIEWERS":"off"}}'
REVIEWERS_ON='{}'
REV='["codex"]' WORDS='["stubword"]' KEPT_ON=true
settings() {
  jq -n --argjson r "$REV" --argjson w "$WORDS" --argjson k "$KEPT_ON" \
    '{MENTAT_REVIEWERS: $r, MENTAT_PRIVATE_WORDS: $w, MENTAT_WARN_KEPT_BRANCHES: $k} | with_entries(select(.value != null))' >"$HOME/.config/mentat/config.json"
}
listed() { REV=$1; settings; }
words() { WORDS=$(printf '%b' "$1" | jq -R . | jq -cs .); settings; }
settings
git init -q --bare -b main "$root/origin.git" && git init -q -b main "$root/seed" || exit 1
origin_has() { # $1 main's .claude/settings.json
  mkdir -p "$root/seed/.claude" && printf '%s\n' "$1" >"$root/seed/.claude/settings.json" &&
    git -C "$root/seed" add -A && git -C "$root/seed" -c user.name=t -c user.email=t@example.test commit -q --allow-empty -m settings &&
    git -C "$root/seed" push -q "$root/origin.git" HEAD:main
}
origin_has "$REVIEWERS_OFF" && git clone -q "$root/origin.git" "$root/cwd" || exit 1
reset() { rm -f "$STUB"/*; }
run() { (cd "$root/cwd" && "$mentat" check >"$STUB/out" 2>&1); echo $?; }
last() { tail -n 1 "$STUB/out"; }
# The checkout's refs, working tree and top-level git files: what check leaves as it was.
local_state() { git -C "$root/cwd" for-each-ref --format='%(refname) %(objectname)'; git -C "$root/cwd" status --porcelain --ignored; ls -A "$root/cwd/.git"; }
REVIEWERS_OFF_LINE="OK: outside reviewers are off here (MENTAT_REVIEWERS in .claude/settings.json on main is off)"

before_local=$(local_state)
reset; rc=$(run)
check "a ready setup is Check OK (exit 0)" '[ "$rc" = 0 ] && [ "$(last)" = "Check OK (0 warning(s))" ] && grep -q "OK: owner/repo is readable" "$STUB/out"'
check "finds the repository from the checkout" 'grep -qx "repo view --json nameWithOwner --jq .nameWithOwner" "$STUB/calls"'
check "writes nothing on GitHub, and leaves the checkout's refs, working tree and last-fetch record as they were" '[ ! -f "$STUB/writes" ] && [ -n "$before_local" ] && [ "$(local_state)" = "$before_local" ] && [ ! -e "$root/cwd/.git/FETCH_HEAD" ]'
check "says outside reviewers are off here, from main on origin" 'grep -qxF "$REVIEWERS_OFF_LINE" "$STUB/out"'
check "never prints what gh auth status prints" '! grep -q gho_secret "$STUB/out"'
check "prints the installed gitleaks version" 'grep -qx "OK: gitleaks is installed (8.99.9)" "$STUB/out"'
# Without gitleaks and with no hooks path, nothing Mentat runs needs it: the one warning says
# agents' git does not use Mentat's git hooks because it is missing, and check still passes.
OFF="WARN: agents' git does not use Mentat's git hooks:"
NOT_SET="$OFF it is not set in this shell; run mentat check in a Claude Code session started with Mentat on"
mkdir "$root/nogitleaks"; for t in git jq; do ln -s "$(command -v $t)" "$root/nogitleaks/$t"; done; ln -s "$root/bin/gh" "$root/bin/claude" "$root/nogitleaks/"
reset; rc=$(cd "$root/cwd" && env -u MENTAT_GIT_HOOKS_DIR PATH="$root/nogitleaks:/usr/bin:/bin" "$mentat" check >"$STUB/out" 2>&1; echo $?)
check "with no hooks path and no gitleaks, one warning says the hooks are off because gitleaks is not installed, exit 0" '[ "$rc" = 0 ] && grep -qxF "$OFF not installed: gitleaks, which Mentat'"'"'s git hooks need (brew install gitleaks)" "$STUB/out" && [ "$(grep -c gitleaks "$STUB/out")" = 1 ] && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; rc=$(cd "$root/cwd" && PATH="$root/nogitleaks:/usr/bin:/bin" "$mentat" check >"$STUB/out" 2>&1; echo $?)
check "with the git hooks in use, a missing gitleaks is a problem (exit 1), not a warning" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: gitleaks is not installed, so the git hooks in $MENTAT_GIT_HOOKS_DIR refuse every agent commit and push" "$STUB/out" && ! grep -q "^WARN: gitleaks" "$STUB/out" && [ "$(last)" = "Check failed: 1 problem(s)" ]'

# Whether agents' git uses the git hooks: the override, else the last core.hooksPath entry in
# GIT_CONFIG_*; with neither, why: MENTAT_GIT_HOOKS off, a tool missing (above), a global or
# system hooks path, or none set in this shell.
INSTALLED=$MENTAT_GIT_HOOKS_DIR
nohooks() { (cd "$root/cwd" && env -u MENTAT_GIT_HOOKS_DIR "$@" "$mentat" check >"$STUB/out" 2>&1; echo $?); }
reset; rc=$(nohooks)
check "with neither the override nor a core.hooksPath entry, one warning says no hooks path is set in this shell" '[ "$rc" = 0 ] && grep -qxF "$NOT_SET" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -q "git hooks in" "$STUB/out"'
reset; rc=$(nohooks GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=x)
check "GIT_CONFIG_* entries with no core.hooksPath leave the git hooks not in use" '[ "$rc" = 0 ] && grep -qxF "$NOT_SET" "$STUB/out"'
reset; rc=$(nohooks MENTAT_GIT_HOOKS=off)
check "MENTAT_GIT_HOOKS=off is the reason given" '[ "$rc" = 0 ] && grep -qxF "$OFF MENTAT_GIT_HOOKS is off" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
for scope in global system; do
  f=$GIT_CONFIG_GLOBAL; [ "$scope" = global ] || f=$GIT_CONFIG_SYSTEM
  printf '[core]\n\thooksPath = %s\n' "$root/$scope hooks" >"$f"
  reset; rc=$(nohooks)
  check "a $scope core.hooksPath is named as set by something else" '[ "$rc" = 0 ] && grep -qxF "$OFF the hooks path $root/$scope hooks is set by something else ($scope git config); MENTAT_GIT_HOOKS=on uses Mentat'"'"'s in its place" "$STUB/out"'
  reset; rc=$(nohooks MENTAT_GIT_HOOKS=on)
  check "a $scope core.hooksPath with MENTAT_GIT_HOOKS=on: the reason is that none is set in this shell" '[ "$rc" = 0 ] && grep -qxF "$NOT_SET" "$STUB/out"'
  printf '[core]\n\thooksPath =\n' >"$f"
  reset; rc=$(nohooks)
  check "an empty $scope core.hooksPath is named as set by something else" '[ "$rc" = 0 ] && grep -qxF "$OFF an empty hooks path is set by something else ($scope git config); MENTAT_GIT_HOOKS=on uses Mentat'"'"'s in its place" "$STUB/out"'
  : >"$f"
done
# GIT_CONFIG_NOSYSTEM, a boolean as git reads one, makes git ignore the system config.
printf '[core]\n\thooksPath = %s\n' "$root/system hooks" >"$GIT_CONFIG_SYSTEM"
reset; rc=$(nohooks GIT_CONFIG_NOSYSTEM=true)
check "a system core.hooksPath git ignores (GIT_CONFIG_NOSYSTEM=true) is not the reason given" '[ "$rc" = 0 ] && grep -qxF "$NOT_SET" "$STUB/out" && ! grep -q "system git config" "$STUB/out"'
reset; rc=$(nohooks GIT_CONFIG_NOSYSTEM=false)
check "a system core.hooksPath git reads (GIT_CONFIG_NOSYSTEM=false) is named as set by something else" '[ "$rc" = 0 ] && grep -qxF "$OFF the hooks path $root/system hooks is set by something else (system git config); MENTAT_GIT_HOOKS=on uses Mentat'"'"'s in its place" "$STUB/out"'
: >"$GIT_CONFIG_SYSTEM"
mkdir -p "$root/other tool/hooks"
reset; rc=$(nohooks GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$root/other tool/hooks")
check "a core.hooksPath entry naming a folder without own-hook.sh is named as set by something else, and not compared" '[ "$rc" = 0 ] && grep -qxF "$OFF the hooks path $root/other tool/hooks is set by something else" "$STUB/out" && ! grep -q "^PROBLEM" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
mine=$(cd "$(dirname "$mentat")/../git-hooks/hooks" && pwd)
reset; rc=$(nohooks GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$mine/")
check "Mentat's own entry says agents' git uses Mentat's git hooks" '[ "$rc" = 0 ] && grep -qxF "OK: agents'"'"' git uses Mentat'"'"'s git hooks ($mine)" "$STUB/out" && ! grep -q "something else" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
reset; rc=$(nohooks GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$root/none/hooks" \
  GIT_CONFIG_KEY_1=user.name GIT_CONFIG_VALUE_1=x GIT_CONFIG_KEY_2=Core.HooksPath GIT_CONFIG_VALUE_2="$INSTALLED/hooks")
check "the last core.hooksPath entry in GIT_CONFIG_*, matched ignoring case, names a copy set by something else, which is compared" '[ "$rc" = 0 ] && grep -qxF "OK: agents'"'"' git uses the hooks path $INSTALLED/hooks, set by something else, which holds a copy of Mentat'"'"'s git hooks" "$STUB/out" && grep -qxF "OK: the git hooks in $INSTALLED are installed and current" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
reset; rc=$(nohooks GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$root/none/hooks")
check "a core.hooksPath entry naming a missing folder is named as set by something else, not compared" '[ "$rc" = 0 ] && grep -qxF "$OFF the hooks path $root/none/hooks is set by something else" "$STUB/out" && ! grep -q "^PROBLEM" "$STUB/out"'
# An installed folder still named git-templates is found the same way, and a line says it keeps its older name.
mkdir "$root/older" && cp -Rp "$INSTALLED" "$root/older/git-templates"
reset; rc=$(cd "$root/cwd" && env -u MENTAT_GIT_HOOKS_DIR GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$root/older/git-templates/hooks" "$mentat" check >"$STUB/out" 2>&1; echo $?)
check "an installed folder named git-templates is current, with a line saying it keeps its older name" '[ "$rc" = 0 ] && grep -qxF "OK: the installed git hooks folder keeps its older name, git-templates" "$STUB/out" && grep -qxF "OK: the git hooks in $root/older/git-templates are installed and current" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'

# The installed git hooks: current is OK; a missing, changed or not executable file is a problem.
reset; rc=$(run)
check "installed and current git hooks are OK" '[ "$rc" = 0 ] && grep -qxF "OK: the git hooks in $INSTALLED are installed and current" "$STUB/out"'
check "an installed folder with another name gets no line about an older name" '! grep -q "older name" "$STUB/out"'
mv "$INSTALLED/scan" "$root/scan.away"; reset; rc=$(run); mv "$root/scan.away" "$INSTALLED/scan"
check "a missing installed scanner is a problem (exit 1)" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: the git hooks in $INSTALLED are missing or not executable (scan), so agents'"'"' git may skip checks or the repository'"'"'s own hooks" "$STUB/out" && [ "$(last)" = "Check failed: 1 problem(s)" ]'
mv "$INSTALLED/hooks/post-checkout" "$root/stub.away"; reset; rc=$(run); mv "$root/stub.away" "$INSTALLED/hooks/post-checkout"
check "a missing installed chain-only hook is a problem (exit 1)" '[ "$rc" = 1 ] && grep -qF "are missing or not executable (hooks/post-checkout)" "$STUB/out"'
cp -p "$INSTALLED/hooks/pre-push" "$root/pre-push.keep"; printf '# changed\n' >>"$INSTALLED/hooks/pre-push"; reset; rc=$(run); mv "$root/pre-push.keep" "$INSTALLED/hooks/pre-push"
check "a changed installed hook is a problem (exit 1)" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: the git hooks in $INSTALLED differ from this copy of Mentat (hooks/pre-push), so agents'"'"' git runs other checks" "$STUB/out"'
chmod -x "$INSTALLED/hooks/pre-commit"; reset; rc=$(run); chmod +x "$INSTALLED/hooks/pre-commit"
check "an installed hook that is not executable is a problem (exit 1)" '[ "$rc" = 1 ] && grep -qF "are missing or not executable (hooks/pre-commit)" "$STUB/out"'
mv "$INSTALLED/scan" "$root/scan.away"; printf '# changed\n' >>"$INSTALLED/hooks/commit-msg"; reset; rc=$(cd "$root/cwd" && PATH="$root/nogitleaks:/usr/bin:/bin" "$mentat" check >"$STUB/out" 2>&1; echo $?)
mv "$root/scan.away" "$INSTALLED/scan"; cp -p "$(dirname "$mentat")/../git-hooks/hooks/commit-msg" "$INSTALLED/hooks/commit-msg"
check "each problem with the git hooks is its own problem line" '[ "$rc" = 1 ] && [ "$(last)" = "Check failed: 3 problem(s)" ] && grep -qF "differ from this copy of Mentat (hooks/commit-msg)" "$STUB/out"'
reset; touch "$STUB/signed_out"; rc=$(run)
check "gh signed out fails (exit 1), naming both ways to sign it in" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: gh is not signed in here: run gh auth login, or give gh a token another way, such as GH_TOKEN" "$STUB/out" && [ "$(last)" = "Check failed: 1 problem(s)" ] && ! grep -q gho_secret "$STUB/out"'
reset; touch "$STUB/unreadable"; rc=$(run)
check "an unreadable repository fails" '[ "$rc" = 1 ] && grep -q "PROBLEM: could not read owner/repo" "$STUB/out"'
reset; rc=$(run)
check "deleted merged head branches are reported OK" '[ "$rc" = 0 ] && grep -qx "OK: merged head branches are deleted" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
reset; touch "$STUB/keeps_branches"; rc=$(run)
check "kept merged head branches warn, still exit 0, and write nothing" '[ "$rc" = 0 ] && grep -q "^WARN: merged head branches are kept after merge" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && [ ! -f "$STUB/writes" ]'
reset; touch "$STUB/setting_unreadable"; rc=$(run)
check "an unreadable branch setting warns, still exit 0" '[ "$rc" = 0 ] && grep -q "^WARN: could not read whether merged head branches are deleted" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
# With the setting off (MENTAT_WARN_KEPT_BRANCHES false, or neither it nor the old file there),
# check neither reads nor reports whether head branches are kept.
for off in false null; do for stub in keeps_branches setting_unreadable; do
  reset; KEPT_ON=$off; settings; touch "$STUB/$stub"; rc=$(run); KEPT_ON=true; settings
  check "with the kept-branches setting off ($off), $stub reads no branch setting and adds no line or warning" '[ "$rc" = 0 ] && grep -qx "OK: owner/repo is readable" "$STUB/out" && ! grep -q delete_branch_on_merge "$STUB/calls" && ! grep -q "head branches" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
done; done
reset; touch "$STUB/no_repo"; rc=$(run)
check "no repository to find fails and says it could not tell which repository this is" '[ "$rc" = 1 ] && grep -q "could not tell which GitHub repository this is" "$STUB/out"'

reset; rc=$(run)
check "a readable private word list is OK, and its words are not printed" '[ "$rc" = 0 ] && grep -qx "OK: the private word list is readable" "$STUB/out" && ! grep -q stubword "$STUB/out"'
reset; WORDS=null; settings; rc=$(run)
check "no private word list prints nothing about it and warns of nothing" '[ "$rc" = 0 ] && ! grep -q "private word list" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ] && ! grep -qF "$HOME" "$STUB/out"'
check "no private word list skips the private repository lookup" '[ -f "$STUB/calls" ] && ! grep -q "user/repos" "$STUB/calls"'
ALL_MATCH="OK: the private word list has every private repository this account can reach"
no_name() { ! grep -qi -e stubword -e stubkept -e stubmissing -e stubleakedrepo -e stubother -e stubreponame -e stubexact -e stubplain "$STUB/out"; }
# The old word list file is never read: while it is there, one warning says so, naming the key
# to set while that is not set, and nothing once it is set, never what the file holds. A
# MENTAT_PRIVATE_WORDS set badly is a list that cannot be read: no comparison.
W_GONE="WARN: ~/.config/mentat/private-words is no longer read: set MENTAT_PRIVATE_WORDS in ~/.config/mentat/config.json, then delete it (docs/settings.md)"
reset; WORDS=null; settings; echo stubword >"$LIST"; rc=$(run)
check "only the old word list file: not read, so no list line and no comparison, with one warning naming the key to set" '[ "$rc" = 0 ] && ! grep -q "OK: the private word list" "$STUB/out" && ! grep -q "user/repos" "$STUB/calls" && grep -qxF "$W_GONE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && no_name'
chmod 000 "$LIST"; reset; rc=$(run); chmod 600 "$LIST"
check "an unreadable old word list file alone: the same one warning, as its text is never read" '[ "$rc" = 0 ] && grep -qxF "$W_GONE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
WORDS='["stubword"]'; settings; printf '# a comment\nstubother\n' >"$LIST"
reset; rc=$(run)
check "the old word list file beside MENTAT_PRIVATE_WORDS: the key is read and compared, and no warning about the file" '[ "$rc" = 0 ] && grep -qx "OK: the private word list is readable" "$STUB/out" && grep -qxF "$ALL_MATCH" "$STUB/out" && ! grep -q "private-words" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ] && no_name'
WORDS='[]'; settings
reset; rc=$(run)
check "the old word list file beside an empty MENTAT_PRIVATE_WORDS: the key is set, so no warning about the file" '[ "$rc" = 0 ] && grep -qx "OK: the private word list is readable" "$STUB/out" && ! grep -q "private-words" "$STUB/out" && no_name'
WORDS='"stubword"'; settings
reset; rc=$(run)
check "a MENTAT_PRIVATE_WORDS that is a string, beside the old file: one warning that the list cannot be read, naming the key, never the old file's name or a word, and one to set the key; no comparison" '[ "$rc" = 0 ] && grep -qxF "WARN: the private word list MENTAT_PRIVATE_WORDS in ~/.config/mentat/config.json is not an array of strings (none holding a control character but a tab): until it is fixed, the public-text checks refuse or hold text for a public repository" "$STUB/out" && grep -qxF "$W_GONE" "$STUB/out" && [ "$(last)" = "Check OK (2 warning(s))" ] && ! grep -q "user/repos" "$STUB/calls" && no_name'
rm -f "$LIST"; reset; rc=$(run); WORDS='["stubword"]'; settings
check "a MENTAT_PRIVATE_WORDS that is a string: one warning, no comparison, and prints no home path" '[ "$rc" = 0 ] && grep -q "^WARN: the private word list MENTAT_PRIVATE_WORDS" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -q "user/repos" "$STUB/calls" && ! grep -qF "$HOME" "$STUB/out"'

# The kept-branches switch: MENTAT_WARN_KEPT_BRANCHES alone. The old file is never read: while it
# is there, one warning says so, naming the key to set while that is not set, and none once it is.
K_GONE="WARN: ~/.config/mentat/warn-kept-branches is no longer read: set MENTAT_WARN_KEPT_BRANCHES to true in ~/.config/mentat/config.json, then delete it (docs/settings.md)"
reset; KEPT_ON=null; settings; touch "$KEPT" "$STUB/keeps_branches"; rc=$(run)
check "only the old kept-branches file: the check stays off, no branch setting read, one warning naming the key to set" '[ "$rc" = 0 ] && ! grep -q delete_branch_on_merge "$STUB/calls" && ! grep -q "head branches" "$STUB/out" && grep -qxF "$K_GONE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; KEPT_ON=true; settings; touch "$STUB/keeps_branches"; rc=$(run)
check "the old kept-branches file beside MENTAT_WARN_KEPT_BRANCHES true: the setting is read, and no warning about the file" '[ "$rc" = 0 ] && grep -q "^WARN: merged head branches are kept after merge" "$STUB/out" && ! grep -q "warn-kept-branches" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; KEPT_ON=false; settings; touch "$STUB/keeps_branches"; rc=$(run)
check "the old kept-branches file beside MENTAT_WARN_KEPT_BRANCHES false: no branch setting read, and no warning about the file" '[ "$rc" = 0 ] && ! grep -q delete_branch_on_merge "$STUB/calls" && ! grep -q "warn-kept-branches" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
reset; KEPT_ON='"yes"'; settings; touch "$STUB/keeps_branches"; rc=$(run)
check "a MENTAT_WARN_KEPT_BRANCHES that is not true or false: no branch setting read, one warning naming the key" '[ "$rc" = 0 ] && ! grep -q delete_branch_on_merge "$STUB/calls" && grep -qxF "WARN: MENTAT_WARN_KEPT_BRANCHES in ~/.config/mentat/config.json is not true or false, so check does not read whether merged head branches are deleted (docs/settings.md)" "$STUB/out"'
rm -f "$KEPT"; KEPT_ON=true; settings

# The word list against the account's private repositories. Every case but the failed
# lookup's has names on the stub, and none may be printed.
reset; rc=$(run)
check "none missing is OK with no warning" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ] && no_name'
check "asks once for private repositories as owner, organization member or collaborator" '[ "$(grep -cxF "api -X GET user/repos?affiliation=owner,organization_member,collaborator&visibility=private&per_page=100 --paginate --jq .[].name" "$STUB/calls")" = 1 ]'

reset; echo stubmissing-collaborator >"$STUB/repos_collaborator"; rc=$(run)
check "a repository reached only as a collaborator counts as missing when it is not on the list" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && no_name'

reset; printf 'stubword\nstubmissing-one\nstubmissing-two\n' >"$STUB/repos"
before=$(cd "$root" && find home cwd -type f -exec cksum {} + && find home cwd | sort); rc=$(run)
after=$(cd "$root" && find home cwd -type f -exec cksum {} + && find home cwd | sort)
check "some missing warns with the count, still exit 0" '[ "$rc" = 0 ] && grep -q "^WARN: 2 private repository name(s) are not whole lines of the private word list" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -qxF "$ALL_MATCH" "$STUB/out"'
check "some missing prints no name" 'no_name'
check "some missing writes nothing, there or locally" '[ ! -f "$STUB/writes" ] && [ "$before" = "$after" ]'

reset; echo STUBWORD >"$STUB/repos"; rc=$(run)
check "a differently cased repository name is on the list" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ] && no_name'
reset; echo stubword >"$STUB/repos"; words STUBWORD; rc=$(run); words stubword
check "a differently cased list line covers the repository" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && no_name'

reset; touch "$STUB/repos"; rc=$(run)
check "no private repositories is OK with no warning" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'

reset; touch "$STUB/repos_fail"; rc=$(run)
check "a failed lookup warns it could not compare, still exit 0" '[ "$rc" = 0 ] && grep -q "^WARN: could not compare the private word list" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -qxF "$ALL_MATCH" "$STUB/out"'
check "a failed lookup prints no name" 'no_name'

# The settings file, read again for the comparison, made unreadable after the lookup.
reset; touch "$STUB/list_unreadable_after_lookup"; rc=$(run); chmod 600 "$HOME/.config/mentat/config.json"
check "a failing comparison warns it could not compare, prints no OK line, no name and no path, still exit 0" '[ "$rc" = 0 ] && grep -qx "OK: the private word list is readable" "$STUB/out" && grep -q "^WARN: could not compare the private word list" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -qxF "$ALL_MATCH" "$STUB/out" && no_name && ! grep -qF "$HOME" "$STUB/out"'
# Bash 3.2 writes a here-string to a temporary file, and check changes nothing locally.
check "lib/check.sh uses no here-string" '! grep -qF "<<<" "$(dirname "$mentat")/../lib/check.sh"'
# Check reads GitHub through Mentat's transport (lib/github.sh), so it reads the same way
# with the tokens; only the sign-in check asks gh itself.
direct_gh=$(grep -nE '(\$\(|^[[:space:]]*|if |&& |\|\| )gh [a-z]' "$(dirname "$mentat")/../lib/check.sh" | grep -v 'gh auth status')
check "lib/check.sh reads GitHub only through gh_call, but for gh auth status" '[ -z "$direct_gh" ] || { printf "%s\n" "$direct_gh"; false; }'

reset; echo stubkept-whole >"$STUB/repos"; words stubkept; rc=$(run); words stubword
check "a list line that is only part of a repository name does not cover it" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && no_name'

reset; printf 'stubother\nstubkept\n' >"$STUB/repos"; words '\n#stubother\n  \n# a comment\nstubkept\n'; rc=$(run); words stubword
check "blank and # list lines cover nothing" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && no_name'
reset; echo stubother >"$STUB/repos"; words ''; rc=$(run); words stubword
check "an empty list misses every repository" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && no_name'
reset; printf 'stubword\nSTUBWORD\n' >"$STUB/repos"; words exact:stubword; rc=$(run); words stubword
check "a marked list line covers its repository only in its own case" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && no_name'
reset; echo StubRepoName >"$STUB/repos"; words exact:stubreponame; rc=$(run); words stubword
check "a marked list line in another case does not cover the repository" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && no_name'
reset; echo StubRepoName >"$STUB/repos"; words exact:StubRepoName; rc=$(run); words stubword
check "a marked list line in the same case covers the repository" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && no_name'
reset; echo StubRepoName >"$STUB/repos"; words stubreponame; rc=$(run); words stubword
check "a plain list line in another case covers the repository" '[ "$rc" = 0 ] && grep -qxF "$ALL_MATCH" "$STUB/out" && no_name'
reset; printf 'stubother\nexact\n' >"$STUB/repos"; words 'exact:\n'; rc=$(run); words stubword
check "a list line that is only exact: covers nothing" '[ "$rc" = 0 ] && grep -q "^WARN: 2 private repository name(s)" "$STUB/out" && no_name'

reset; touch "$STUB/signed_out"; rc=$(run)
check "signed out, the comparison does not run" '[ "$rc" = 1 ] && ! grep -q "user/repos" "$STUB/calls"'

# The command the warning prints lists the missing names, by the same lookup.
reset; printf 'stubword\nSTUBWORD\nstubmissing-one\n' >"$STUB/repos"; rc=$(run)
warn_command=$(sed -n 's/^WARN: .* private word list; to list them, run: //p' "$STUB/out")
warn_out=$(bash -c "$warn_command" 2>&1)
check "the warning's command lists only the missing names, reading MENTAT_PRIVATE_WORDS" '[ -n "$warn_command" ] && [ "$warn_out" = stubmissing-one ] && printf "%s" "$warn_command" | grep -qF "MENTAT_PRIVATE_WORDS" && ! printf "%s" "$warn_command" | grep -qF private-words'
reset; printf 'stubword\nstubmissing-one\n' >"$STUB/repos"; words exact:stubword; rc=$(run)
warn_command=$(sed -n 's/^WARN: .* private word list; to list them, run: //p' "$STUB/out")
warn_out=$(bash -c "$warn_command" 2>&1); words stubword
check "the warning's command, with a marked line, lists only the missing names" '[ -n "$warn_command" ] && [ "$warn_out" = stubmissing-one ]'
# warned <list> <repos>: runs check with that list and those repositories, and sets
# warn_out to what the warning's command prints.
warned() {
  reset; printf '%b' "$2" >"$STUB/repos"; words "$1"; rc=$(run)
  warn_command=$(sed -n 's/^WARN: .* private word list; to list them, run: //p' "$STUB/out")
  warn_out=$(bash -c "$warn_command" 2>&1); words stubword
}
warned 'stubword\n\n# stubmissing-one\nstubplain\nexact:stubexact\n' 'stubword\nSTUBPLAIN\nstubexact\nSTUBEXACT\nstubmissing-one\n'
check "plain and marked lines together give the count and the command the names missing" '[ "$rc" = 0 ] && grep -q "^WARN: 2 private repository name(s)" "$STUB/out" && [ "$warn_out" = "STUBEXACT
stubmissing-one" ] && no_name'
check "the warning's command matches plain lines ignoring case and marked lines by case" '[ "$(printf "%s\n" "$warn_command" | grep -o "| grep -vixF " | wc -l | tr -d " ")" = 1 ] && [ "$(printf "%s\n" "$warn_command" | grep -o "| grep -vxF " | wc -l | tr -d " ")" = 1 ]'
warned '' 'stubother\nstubmissing-one\n'
check "with an empty list, the count and the command name every repository" '[ "$rc" = 0 ] && grep -q "^WARN: 2 private repository name(s)" "$STUB/out" && [ "$warn_out" = "stubother
stubmissing-one" ] && no_name'
warned '\n#stubother\n  \n# a comment\nstubkept\n' 'stubother\nstubkept\n'
check "blank and # list lines cover nothing, in the count and the command" '[ "$rc" = 0 ] && grep -q "^WARN: 1 private repository name(s)" "$STUB/out" && [ "$warn_out" = stubother ] && no_name'
warned 'exact:stubkept\n' 'StubKept\n'
check "the warning's command names a repository a marked line has in another case" '[ "$rc" = 0 ] && [ "$warn_out" = StubKept ] && no_name'

# The Mentat plugin's copies, from the stub claude. Every entry names a path and a project,
# and none may be printed.
SAME_COPIES="OK: no Mentat plugin copies at different versions"
NO_COMPARE="WARN: could not compare the installed Mentat plugin copies"
entry() { printf '{"enabled":true,"id":"%s","installPath":"/stubleakedpath/stubprojectname/%s","installedAt":"2026-01-01T00:00:00.000Z","lastUpdated":"2026-01-01T00:00:00.000Z","projectEnabled":false,"projectPath":"/stubleakedpath/stubprojectname","scope":"%s","version":"%s"}' "$1" "$3" "$2" "$3"; }
no_leak() { ! grep -qi -e stubleakedpath -e stubprojectname -e 'installPath' "$STUB/out" && ! grep -qF "$HOME" "$STUB/out"; }
ready_no_warning() { [ "$rc" = 0 ] && grep -qxF "$SAME_COPIES" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ] && no_leak; }
cannot_compare() { [ "$rc" = 0 ] && grep -qxF "$NO_COMPARE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -qxF "$SAME_COPIES" "$STUB/out" && no_leak; }

reset; rc=$(run)
check "one copy gives no warning and prints no path or project name" 'ready_no_warning'
check "asks claude once for the list, with its nonessential traffic off" '[ "$(grep -c "^claude " "$STUB/calls")" = 1 ] && grep -qxF "claude plugin list --json traffic=1" "$STUB/calls"'

reset; printf '[%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat@mentat project 1.0.0)" >"$STUB/plugins"; rc=$(run)
check "two copies at the same version give no warning" 'ready_no_warning'

reset; printf '[%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat@mentat project 1.1.0)" >"$STUB/plugins"
before=$(cd "$root" && find home cwd -type f -exec cksum {} + && find home cwd | sort); rc=$(run)
after=$(cd "$root" && find home cwd -type f -exec cksum {} + && find home cwd | sort)
check "two copies at different versions warn with each scope and version, still exit 0" '[ "$rc" = 0 ] && grep -qxF "WARN: the Mentat plugin is installed at different versions: user 1.0.0, project 1.1.0" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ] && ! grep -qxF "$SAME_COPIES" "$STUB/out"'
check "two copies at different versions print no path or project name" 'no_leak'
check "two copies at different versions write nothing, there or locally" '[ ! -f "$STUB/writes" ] && [ "$before" = "$after" ]'

reset; printf '[%s,%s,%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat@other user 7.7.1)" "$(entry mentat-extra@mentat user 7.7.2)" "$(entry Mentat@mentat user 7.7.3)" >"$STUB/plugins"; rc=$(run)
check "plugins with similar ids do not count" 'ready_no_warning && ! grep -q "7\.7\." "$STUB/out"'

reset; printf '[%s]\n' "$(entry other@other user 1.0.0)" >"$STUB/plugins"; rc=$(run)
check "no Mentat copy gives no warning" 'ready_no_warning'

reset; printf '[%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat@mentat project 1.1.0)" >"$STUB/plugins"; touch "$STUB/signed_out"; rc=$(run)
check "signed out of gh, the copies are still compared" '[ "$rc" = 1 ] && grep -q "^WARN: the Mentat plugin is installed at different versions" "$STUB/out"'

# The Mentat modules installed, by name only, from the same list.
NO_MODULES="OK: no Mentat modules installed (optional: mentat-reviewers, mentat-linear, mentat-lead, mentat-public-text)"
reset; rc=$(run)
check "no module installed names the optional modules, with no warning" '[ "$rc" = 0 ] && grep -qxF "$NO_MODULES" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
reset; printf '[%s,%s,%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat-reviewers@mentat project 1.0.0)" "$(entry mentat-public-text@mentat user 1.0.0)" "$(entry mentat-public-text@mentat project 1.0.0)" >"$STUB/plugins"; rc=$(run)
check "installed modules are named once each, with no path, project or warning" '[ "$rc" = 0 ] && grep -qxF "OK: Mentat modules installed: mentat-public-text, mentat-reviewers" "$STUB/out" && ! grep -qxF "$NO_MODULES" "$STUB/out" && ready_no_warning'
reset; printf '[%s,%s,%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat-linear@other user 1.0.0)" "$(entry mentat-lea@mentat user 1.0.0)" "$(entry Mentat-lead@mentat user 1.0.0)" >"$STUB/plugins"; rc=$(run)
check "plugins with ids like a module's are not modules" 'grep -qxF "$NO_MODULES" "$STUB/out"'
reset; printf '[%s]\n' "$(entry mentat-lead@mentat user 1.0.0)" >"$STUB/plugins"; touch "$STUB/claude_fail"; rc=$(run)
check "a failed list names no modules" '! grep -qi "modules" "$STUB/out"'

mkdir "$root/noclaude"; for t in git jq; do ln -s "$(command -v $t)" "$root/noclaude/$t"; done; ln -s "$root/bin/gh" "$root/bin/gitleaks" "$root/noclaude/"
reset; rc=$(cd "$root/cwd" && PATH="$root/noclaude:/usr/bin:/bin" "$mentat" check >"$STUB/out" 2>&1; echo $?)
check "no claude command is a problem (exit 1), and the one line about claude, besides the one naming .claude/settings.json, says mentat review needs it" '(PATH="$root/noclaude:/usr/bin:/bin"; ! command -v claude >/dev/null) && [ "$rc" = 1 ] && grep -qx "PROBLEM: claude is not installed: mentat review needs Claude Code" "$STUB/out" && grep -qxF "$REVIEWERS_OFF_LINE" "$STUB/out" && [ "$(grep -vxF "$REVIEWERS_OFF_LINE" "$STUB/out" | grep -ci -e claude -e plugin)" = 1 ] && [ "$(last)" = "Check failed: 1 problem(s)" ]'
check "no claude command says nothing about copies, modules or the version, and adds no warning" '! grep -qi -e modules -e "plugin" -e "Claude Code [0-9]" -e "^WARN" "$STUB/out"'

# The Claude Code version: the merge hook's onFailure block, and the review's --tools and
# --restricted with --safe-mode, need 2.1.295 or later.
reset; rc=$(run)
check "Claude Code 2.1.295 is OK" '[ "$rc" = 0 ] && grep -qxF "OK: Claude Code 2.1.295 is installed (2.1.295 or later, which the merge hook and the locked-down mentat review need)" "$STUB/out" && no_leak'
for v in 2.1.1000 2.2.0 3.0.0; do
  reset; printf '%s (Claude Code)\n' "$v" >"$STUB/claude_version"; rc=$(run)
  check "Claude Code $v is OK" '[ "$rc" = 0 ] && grep -qxF "OK: Claude Code $v is installed (2.1.295 or later, which the merge hook and the locked-down mentat review need)" "$STUB/out"'
done
for v in 2.1.294 2.0.999 1.9.400; do
  reset; printf '%s (Claude Code)\n' "$v" >"$STUB/claude_version"; rc=$(run)
  check "Claude Code $v is a problem (exit 1)" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: Claude Code $v is older than 2.1.295, so the merge hook does not block a call when it fails and the tool limits of mentat review may not hold: update Claude Code" "$STUB/out" && [ "$(last)" = "Check failed: 1 problem(s)" ]'
done
reset; printf '2.1.300/stubleakedpath/stubprojectname\n' >"$STUB/claude_version"; rc=$(run)
check "a version followed by a path prints only the version" '[ "$rc" = 0 ] && grep -qxF "OK: Claude Code 2.1.300 is installed (2.1.295 or later, which the merge hook and the locked-down mentat review need)" "$STUB/out" && no_leak'
for v in "" "/stubleakedpath/stubprojectname 2.1.300" "2.1" "2.1.300.4"; do
  reset; printf '%s\n' "$v" >"$STUB/claude_version"; rc=$(run)
  check "an unreadable Claude Code version ($v) is a problem that prints none of it" '[ "$rc" = 1 ] && grep -qxF "PROBLEM: could not read the Claude Code version: the merge hook and the locked-down mentat review need Claude Code 2.1.295 or later" "$STUB/out" && ! grep -q "OK: Claude Code" "$STUB/out" && no_leak'
done

# A list that fails is not read, even when what it printed would compare.
reset; printf '[%s,%s]\n' "$(entry mentat@mentat user 1.0.0)" "$(entry mentat@mentat project 1.1.0)" >"$STUB/plugins"; touch "$STUB/claude_fail"; rc=$(run)
check "a failed list warns it could not compare, still exit 0" 'cannot_compare && ! grep -q "different versions" "$STUB/out"'

unreadable() {
  reset; printf '%s\n' "$2" >"$STUB/plugins"; rc=$(run)
  check "$1 warns it could not compare, still exit 0" 'cannot_compare'
}
unreadable "output that is not JSON" "/stubleakedpath/stubprojectname is not JSON"
unreadable "empty output" ""
unreadable "JSON that is not a list" '{"id":"mentat@mentat","scope":"user","version":"1.0.0"}'
unreadable "a list of something else" '["mentat@mentat"]'
unreadable "a copy with no version" '[{"id":"mentat@mentat","scope":"user"}]'
unreadable "a copy with no scope" '[{"id":"mentat@mentat","version":"1.0.0"}]'
unreadable "a version that holds a path" "[$(entry mentat@mentat user 1.0.0),$(entry mentat@mentat project /stubleakedpath/stubprojectname)]"
unreadable "a scope that holds a project name" "[$(entry mentat@mentat user 1.0.0),$(entry mentat@mentat "project stubprojectname" 1.1.0)]"

# Outside reviewers: the switch, then each listed reviewer from the module's offline check.
# A closed PATH holds the tools check needs, with no codex, or with a stub one. Origin's
# main changes while the clone's origin/main stays as cloned (off), so each read is fresh.
# The stub codex's exec help, which the offline check reads, lists --ignore-rules; any
# other call is a tool run.
mkdir "$root/noreviewers" "$root/reviewers"
for t in git jq; do ln -s "$(command -v $t)" "$root/noreviewers/$t" && ln -s "$(command -v $t)" "$root/reviewers/$t"; done
ln -s "$root/bin/gh" "$root/bin/claude" "$root/bin/gitleaks" "$root/noreviewers/" && ln -s "$root/bin/gh" "$root/bin/claude" "$root/bin/gitleaks" "$root/reviewers/"
printf '#!/bin/sh\nif [ "$*" = "exec --help" ]; then [ -f "$STUB/no_ignore_rules" ] || echo "      --ignore-rules"; exit 0; fi\necho "$0 $*" >>"$STUB/tool_calls"\nexit 0\n' >"$root/reviewers/codex" && chmod +x "$root/reviewers/codex"
unset MENTAT_REVIEWERS
tools_run() { (cd "$root/cwd" && PATH="$1:/usr/bin:/bin" "$mentat" check >"$STUB/out" 2>&1); echo $?; }
no_tools() { (PATH="$root/noreviewers:/usr/bin:/bin"; ! command -v codex >/dev/null); }
no_reviewer_lines() { ! grep -q 'outside reviewer [a-z0-9-]* is listed' "$STUB/out" && [ ! -f "$STUB/tool_calls" ]; }
REVIEWERS_ON_LINE="OK: outside reviewers are on here: codex"
LISTED=$REVIEWERS_ON
reset; rc=$(tools_run "$root/noreviewers")
check "off, with codex not installed: no reviewer line and no warning" 'no_tools && [ "$rc" = 0 ] && grep -qxF "$REVIEWERS_OFF_LINE" "$STUB/out" && no_reviewer_lines && [ "$(last)" = "Check OK (0 warning(s))" ]'
origin_has "$LISTED" || exit 1
reset; rc=$(tools_run "$root/reviewers")
check "on in main on origin, though the clone's origin/main says off, listing codex, available: an OK line, no warning, no tool run" '[ "$rc" = 0 ] && grep -qxF "$REVIEWERS_ON_LINE" "$STUB/out" && grep -qx "OK: outside reviewer codex is listed and available" "$STUB/out" && [ ! -f "$STUB/tool_calls" ] && [ "$(last)" = "Check OK (0 warning(s))" ] && [ "$(git -C "$root/cwd" cat-file blob refs/remotes/origin/main:.claude/settings.json)" = "$REVIEWERS_OFF" ]'
reset; touch "$STUB/no_ignore_rules"; rc=$(tools_run "$root/reviewers")
check "on, listing a codex whose codex exec lacks --ignore-rules: one warning, naming why, and no tool run" '[ "$rc" = 0 ] && grep -qx "WARN: outside reviewer codex is listed but not available: codex exec does not accept --ignore-rules, which every Codex run passes: upgrade Codex; it will not finish here" "$STUB/out" && [ ! -f "$STUB/tool_calls" ] && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; rc=$(tools_run "$root/noreviewers")
check "on, listing codex, not installed: one warning, naming why, still exit 0" '[ "$rc" = 0 ] && grep -qxF "$REVIEWERS_ON_LINE" "$STUB/out" && grep -qx "WARN: outside reviewer codex is listed but not available: codex is not installed; it will not finish here" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; touch "$STUB/signed_out"; rc=$(run)
check "the outside reviewers line prints though check stops at the gh sign-in" '[ "$rc" = 1 ] && grep -qxF "$REVIEWERS_ON_LINE" "$STUB/out" && grep -q "^PROBLEM: gh is not signed in" "$STUB/out"'
listed '["codex", "other-9"]'
OTHER_NOT_SET="WARN: outside reviewer other-9 is listed but not available: MENTAT_REVIEWER_OTHER_9_COMMAND is not set in ~/.config/mentat/config.json; it will not finish here"
reset; rc=$(tools_run "$root/reviewers")
check "on, listing a name with no command: one warning names its command's key and why; the rest are checked" '[ "$rc" = 0 ] && grep -qx "OK: outside reviewer codex is listed and available" "$STUB/out" && grep -qxF "$OTHER_NOT_SET" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
reset; rc=$(tools_run "$root/noreviewers")
check "on, listing codex not installed and a name with no command: one warning each, both counted, still exit 0" '[ "$rc" = 0 ] && grep -qx "WARN: outside reviewer codex is listed but not available: codex is not installed; it will not finish here" "$STUB/out" && grep -qxF "$OTHER_NOT_SET" "$STUB/out" && [ "$(last)" = "Check OK (2 warning(s))" ]'
# Requirement 9: each listed reviewer whose command is missing or not executable is named,
# with its key, never the path.
printf '#!/bin/sh\nexit 0\n' >"$root/other-9-runner" && chmod -x "$root/other-9-runner"
jq -n --arg c "$root/other-9-runner" --arg x "$root/no-codex-here" '{MENTAT_REVIEWERS: ["codex", "other-9"], MENTAT_REVIEWER_CODEX_COMMAND: $x, MENTAT_REVIEWER_OTHER_9_COMMAND: $c}' >"$HOME/.config/mentat/config.json"
reset; rc=$(tools_run "$root/reviewers")
check "commands missing or not executable: one warning for each listed reviewer, naming its key, never the path" '[ "$rc" = 0 ] && grep -qxF "WARN: outside reviewer codex is listed but not available: MENTAT_REVIEWER_CODEX_COMMAND does not name an executable file; it will not finish here" "$STUB/out" && grep -qxF "WARN: outside reviewer other-9 is listed but not available: MENTAT_REVIEWER_OTHER_9_COMMAND does not name an executable file; it will not finish here" "$STUB/out" && ! grep -qF "$root/other-9-runner" "$STUB/out" && ! grep -qF "no-codex-here" "$STUB/out" && [ "$(last)" = "Check OK (2 warning(s))" ]'
chmod +x "$root/other-9-runner"
reset; rc=$(tools_run "$root/reviewers")
check "a listed reviewer whose command is executable is listed and available" 'grep -qx "OK: outside reviewer other-9 is listed and available" "$STUB/out"'
# A reviewer listed only in MENTAT_SECURITY_REVIEWERS is checked too, once though listed in both.
jq -n '{MENTAT_REVIEWERS: ["codex"], MENTAT_SECURITY_REVIEWERS: ["other-9", "codex"]}' >"$HOME/.config/mentat/config.json"
reset; rc=$(tools_run "$root/reviewers")
check "a reviewer only the security list names, with no command: one warning names its key; a name in both lists is checked once" '[ "$rc" = 0 ] && grep -qxF "$OTHER_NOT_SET" "$STUB/out" && [ "$(grep -c "outside reviewer codex is listed" "$STUB/out")" = 1 ] && [ "$(last)" = "Check OK (1 warning(s))" ]'
listed '[]'
reset; rc=$(tools_run "$root/reviewers")
check "none listed in the settings file: one warning says so, that none will run and the review is weaker" '[ "$rc" = 0 ] && grep -qxF "WARN: no outside reviewer is listed here: MENTAT_REVIEWERS in ~/.config/mentat/config.json lists none, so none will run and the review is weaker" "$STUB/out" && no_reviewer_lines && [ "$(last)" = "Check OK (1 warning(s))" ]'
rm -f "$HOME/.config/mentat/config.json"
reset; rc=$(tools_run "$root/reviewers")
check "no settings file: the same warning" '[ "$rc" = 0 ] && grep -qxF "WARN: no outside reviewer is listed here: MENTAT_REVIEWERS in ~/.config/mentat/config.json lists none, so none will run and the review is weaker" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
listed '["codex"]'; origin_has '{"env":{"MENTAT_REVIEWERS":"other-9"}}' || exit 1
reset; rc=$(tools_run "$root/reviewers")
check "a committed list keeping none of the file's names: one warning says so" '[ "$rc" = 0 ] && grep -qxF "WARN: no outside reviewer is listed here: MENTAT_REVIEWERS in .claude/settings.json on main keeps none of the names ~/.config/mentat/config.json lists, so none will run and the review is weaker" "$STUB/out" && no_reviewer_lines'
origin_has '{"env":' || exit 1
reset; rc=$(tools_run "$root/noreviewers")
check "unknown: one warning says why and that none will run" '[ "$rc" = 0 ] && grep -qxF "WARN: outside reviewers are unknown here: .claude/settings.json on main could not be read as JSON; none will run" "$STUB/out" && no_reviewer_lines && [ "$(last)" = "Check OK (1 warning(s))" ]'
origin_has "$REVIEWERS_OFF" || exit 1

# The review settings: jq, which reading ~/.config/mentat/config.json needs, looked up on
# mentat-git's own fixed PATH, from its entry's first line. A copy of Mentat whose entry's fixed PATH is one folder without jq stands in
# for a Mac with none there (a fixed PATH holds no space: env -S splits it there).
GATE_JQ_LINE="OK: jq is on mentat-git's fixed PATH, which reviews through mentat-git need"
reset; rc=$(run)
check "jq on mentat-git's fixed PATH: one OK line, exit 0" '[ "$rc" = 0 ] && [ "$(grep -cxF "$GATE_JQ_LINE" "$STUB/out")" = 1 ] && [ "$(last)" = "Check OK (0 warning(s))" ]'
mkdir -p "$root/gate" "$root/nojq" && cp -R "$(dirname "$mentat")/../bin" "$(dirname "$mentat")/../lib" "$(dirname "$mentat")/../git-hooks" "$root/gate/" || exit 1
sed "1s|PATH=[^ ]*|PATH=$root/nojq:/invented|" "$(dirname "$mentat")/mentat-git" >"$root/gate/bin/mentat-git" || exit 1
reset; rc=$(cd "$root/cwd" && "$root/gate/bin/mentat" check >"$STUB/out" 2>&1; echo $?)
check "jq not on mentat-git's fixed PATH, though on this PATH: one warning naming it and that path, exit 0" '[ "$rc" = 0 ] && grep -qxF "WARN: jq is not on mentat-git'"'"'s fixed PATH ($root/nojq:/invented): mentat-git refuses every step, its reviews included" "$STUB/out" && ! grep -qF "$GATE_JQ_LINE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'

# mentat-git's checkouts folder, MENTAT_CHECKOUTS_FOLDER: nothing said when it is not set (only
# a sandboxed agent needs it), one OK line when usable, never printing its folder, a warning when
# mentat-git would refuse every repository. The old ~/.config/mentat/checkouts-folder is never
# read: while it is there, one warning says so, naming the key to set while that is not set, and
# none once it is.
CF="$HOME/.config/mentat/checkouts-folder"
CF_KEY_OK="OK: MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names one folder, whose checkouts mentat-git works in"
CF_GONE="WARN: ~/.config/mentat/checkouts-folder is no longer read: set MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json, then delete it (docs/settings.md)"
mkdir -p "$root/checkouts with space" && cf_dir=$(cd -P "$root/checkouts with space" && pwd -P) || exit 1
keyed() { jq --arg f "$1" '. + {MENTAT_CHECKOUTS_FOLDER: $f}' "$HOME/.config/mentat/config.json" >"$root/keyed.json" && mv "$root/keyed.json" "$HOME/.config/mentat/config.json"; }
reset; rc=$(run)
check "no MENTAT_CHECKOUTS_FOLDER and no old file: no line about it and no warning" '[ "$rc" = 0 ] && ! grep -q -e "checkouts-folder" -e MENTAT_CHECKOUTS_FOLDER "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
keyed "$cf_dir/"
reset; rc=$(run)
check "MENTAT_CHECKOUTS_FOLDER alone: one OK line naming the key, not the folder, no warning" '[ "$rc" = 0 ] && grep -qxF "$CF_KEY_OK" "$STUB/out" && ! grep -qF "checkouts with space" "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
# The old file, naming a usable folder, is not read; the warning reads only that it is there.
settings; printf '# invented\n\n%s/\n' "$cf_dir" >"$CF"
reset; rc=$(run)
check "the old checkouts folder file alone: not read, so no OK line, and one warning naming the key to set" '[ "$rc" = 0 ] && grep -qxF "$CF_GONE" "$STUB/out" && ! grep -q "^OK: .*checkouts mentat-git works in" "$STUB/out" && ! grep -qF "checkouts with space" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
keyed ""
reset; rc=$(run)
check "the old checkouts folder file beside an empty MENTAT_CHECKOUTS_FOLDER: not read, one warning naming the key to set" '[ "$rc" = 0 ] && grep -qxF "$CF_GONE" "$STUB/out" && ! grep -q "^OK: .*checkouts mentat-git works in" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
chmod 000 "$CF"
reset; rc=$(run); chmod 600 "$CF"
check "an unreadable old checkouts folder file: the same one warning, as its text is never read" '[ "$rc" = 0 ] && grep -qxF "$CF_GONE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
rm -f "$CF" && ln -s "$root/elsewhere" "$CF"
reset; rc=$(run)
check "an old checkouts folder file that is a dangling symlink: the same one warning" '[ "$rc" = 0 ] && grep -qxF "$CF_GONE" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
rm -f "$CF"; printf '%s\n' "$root/stubotherfolder" >"$CF"; keyed "$cf_dir"
reset; rc=$(run)
check "the old checkouts folder file beside MENTAT_CHECKOUTS_FOLDER: the key is used, and no warning about the file or what it holds" '[ "$rc" = 0 ] && grep -qxF "$CF_KEY_OK" "$STUB/out" && ! grep -q "checkouts-folder" "$STUB/out" && ! grep -q stubotherfolder "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
rm -f "$CF"; keyed "relative/folder"
reset; rc=$(run)
check "a MENTAT_CHECKOUTS_FOLDER that is not an absolute path: one warning that mentat-git refuses every repository" '[ "$rc" = 0 ] && grep -qxF "WARN: MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json cannot be used (it is not a plain absolute path), so mentat-git refuses every repository (docs/settings.md)" "$STUB/out" && ! grep -q "relative/folder" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
# A key mentat-git cannot use: a warning that it refuses every repository.
cfwarn() { # <folder> <why>
  local why=$2
  settings; keyed "$1"
  reset; rc=$(run)
  check "a MENTAT_CHECKOUTS_FOLDER where $why: one warning that mentat-git refuses every repository, exit 0" '[ "$rc" = 0 ] && grep -qxF "WARN: MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json cannot be used ($why), so mentat-git refuses every repository (docs/settings.md)" "$STUB/out" && ! grep -qF "$CF_KEY_OK" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
}
cfwarn "$root/no such folder" "the folder it names is not a folder"
# A folder named through a symlink, itself or one above it, which mentat-git refuses too.
ln -s "$cf_dir" "$cf_dir.link" && ln -s "${cf_dir%/*}" "$root/parent link" || exit 1
cfwarn "$cf_dir.link" "the folder it names has a symlink on its path"
cfwarn "$root/parent link/checkouts with space" "the folder it names has a symlink on its path"
# A settings file setting the key, reached through a symlinked ~/.config or ~/.config/mentat:
# mentat-git refuses it, and check says so as mentat-git does.
CF_PARENT="WARN: ~/.config/mentat/config.json cannot be used (it is not in the home's own .config/mentat folder: a symlink is on its path or it cannot be entered), so mentat-git refuses every repository (docs/settings.md)"
for linked in .config .config/mentat; do
  settings; keyed "$cf_dir"
  mv "$HOME/$linked" "$root/linked aside" && ln -s "$root/linked aside" "$HOME/$linked" || exit 1
  reset; rc=$(run)
  check "a settings file setting MENTAT_CHECKOUTS_FOLDER under a symlinked ~/$linked: a warning that mentat-git refuses every repository, exit 0" '[ "$rc" = 0 ] && grep -qxF "$CF_PARENT" "$STUB/out" && ! grep -qF "$CF_KEY_OK" "$STUB/out"'
  rm "$HOME/$linked" && mv "$root/linked aside" "$HOME/$linked" || exit 1
done
settings

# The direct-push list, MENTAT_DIRECT_PUSH_REPOS: a count when it can be used, never a name; a
# warning naming the key when it cannot, as the git pre-push hook then lists no repository.
direct() { settings; jq --argjson d "$1" '. + {MENTAT_DIRECT_PUSH_REPOS: $d}' "$HOME/.config/mentat/config.json" >"$root/direct.json" && mv "$root/direct.json" "$HOME/.config/mentat/config.json"; }
DP_BAD="WARN: MENTAT_DIRECT_PUSH_REPOS in ~/.config/mentat/config.json is not an array of GitHub repositories, each owner/name (a name not ending in .git), so the git hooks let agents push to no repository's default branch (docs/settings.md)"
reset; rc=$(run)
check "no MENTAT_DIRECT_PUSH_REPOS: no line about it" '[ "$rc" = 0 ] && ! grep -q MENTAT_DIRECT_PUSH_REPOS "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
direct '["octo/notes", "Octo-2/notes.archive"]'; reset; rc=$(run)
check "a MENTAT_DIRECT_PUSH_REPOS of two repositories: one OK line with the count, no name" '[ "$rc" = 0 ] && grep -qxF "OK: MENTAT_DIRECT_PUSH_REPOS in ~/.config/mentat/config.json lists 2 repositories whose default branch agents may fast-forward directly" "$STUB/out" && ! grep -q octo "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
for bad in '"octo/notes"' '{"octo": "notes"}' '["octo/notes", "octo"]' '["octo/notes", "octo/no tes"]' '["-octo/notes"]' '["octo/notes.git"]' '[""]' '["octo/notes/extra"]' \
  '["octo/notes", "octo-/notes"]' '["octo/notes", "octo--x/notes"]' '["octo/notes", "octo/.."]' '["octo/notes", "octo/."]' \
  '["octo/notes", "abcdefghij-abcdefghij-abcdefghij-abcdefg/notes"]'; do
  direct "$bad"; reset; rc=$(run)
  check "a MENTAT_DIRECT_PUSH_REPOS of $bad: one warning naming the key, no name" '[ "$rc" = 0 ] && grep -qxF "$DP_BAD" "$STUB/out" && ! grep -q "notes" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
done
settings

# The review settings, read from ~/.config/mentat/config.json alone: one set (not empty) only in
# this environment warns, naming the key and never its value; none when the file sets it too.
env_gone() { printf 'WARN: %s is set in this environment, which mentat no longer reads: move it to ~/.config/mentat/config.json (docs/settings.md)' "$1"; }
settings
reset; rc=$(MENTAT_REVIEW_MODEL=invented-model MENTAT_FALLBACK_REVIEW_MODEL=invented-fallback MENTAT_REVIEW_TIMEOUT_SECONDS=918273 run)
check "the three review settings set only in this environment: one warning each, naming the key and no value, exit 0" '[ "$rc" = 0 ] && grep -qxF "$(env_gone MENTAT_REVIEW_MODEL)" "$STUB/out" && grep -qxF "$(env_gone MENTAT_FALLBACK_REVIEW_MODEL)" "$STUB/out" && grep -qxF "$(env_gone MENTAT_REVIEW_TIMEOUT_SECONDS)" "$STUB/out" && ! grep -q -e invented-model -e invented-fallback -e 918273 "$STUB/out" && [ "$(last)" = "Check OK (3 warning(s))" ]'
reset; rc=$(MENTAT_REVIEW_MODEL="" run)
check "a review setting set empty in this environment: no warning" '[ "$rc" = 0 ] && ! grep -q MENTAT_REVIEW_MODEL "$STUB/out" && [ "$(last)" = "Check OK (0 warning(s))" ]'
jq '. + {MENTAT_REVIEW_MODEL: "opus", MENTAT_REVIEW_TIMEOUT_SECONDS: 600}' "$HOME/.config/mentat/config.json" >"$root/review.json" && mv "$root/review.json" "$HOME/.config/mentat/config.json"
reset; rc=$(MENTAT_REVIEW_MODEL=invented-model MENTAT_FALLBACK_REVIEW_MODEL=invented-fallback MENTAT_REVIEW_TIMEOUT_SECONDS=918273 run)
check "review settings the file sets too: no warning for them, one for the key only this environment sets" '[ "$rc" = 0 ] && ! grep -qF "$(env_gone MENTAT_REVIEW_MODEL)" "$STUB/out" && ! grep -qF "$(env_gone MENTAT_REVIEW_TIMEOUT_SECONDS)" "$STUB/out" && grep -qxF "$(env_gone MENTAT_FALLBACK_REVIEW_MODEL)" "$STUB/out" && [ "$(last)" = "Check OK (1 warning(s))" ]'
settings

rc=$("$mentat" check owner/repo >/dev/null 2>&1; echo $?)
check "an argument is a usage error (exit 64)" '[ "$rc" = 64 ]'

[ "$failures" -eq 0 ]
