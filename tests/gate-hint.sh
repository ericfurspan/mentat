#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for the line bin/mentat prints after a command fails where it cannot reach
# GitHub or write the git directory, as in a sandbox: the mentat-git step to run instead, with
# the same arguments and --agent, or that mentat-git has none yet. Run through bin/mentat under
# /bin/bash (macOS's bash 3.2) in an invented repository, with a stub gh whose every call fails
# as a blocked network does. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
repo="$root/invented repo"
trap 'chmod -R u+w "$root" 2>/dev/null; rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/home" "$root/signed-in/gh" "$repo"
printf 'github.com:\n    user: invented-agent\n' >"$root/signed-in/gh/hosts.yml"
export HOME="$root/home" XDG_CONFIG_HOME="$root/home/.config"
unset GH_TOKEN GITHUB_TOKEN GH_CONFIG_DIR
failures=0
check() { if eval "$2"; then printf 'PASS: gate-hint %s\n' "$1"; else printf 'FAIL: gate-hint %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh: every call fails. Signed in (a hosts.yml in its config folder), as with no network, exit
# 1; else as gh does when it has no sign-in, exit 4, gh's own "authentication required" status
# (gh help exit-codes). GH_STUB_EXIT, when set, is the exit of every call.
cat >"$root/bin/gh" <<'STUBEOF'
#!/bin/bash
code=${GH_STUB_EXIT:-}
if [ -z "$code" ]; then if [ -f "$GH_CONFIG_DIR/hosts.yml" ]; then code=1; else code=4; fi; fi
if [ "$code" = 4 ]; then echo "To get started with GitHub CLI, please run:  gh auth login" >&2
else echo "error connecting to api.github.com" >&2; fi
exit "$code"
STUBEOF
# A gh signed in through itself alone, as a wrapper that supplies its own token: no hosts.yml
# entry and no token variable, yet pull request 5 reads as merged, and any other call fails as
# with no network.
mkdir -p "$root/self"
cat >"$root/self/gh" <<'STUBEOF'
#!/bin/bash
if [ "$1 $2 $3" = "pr view 5" ]; then printf '{"state":"MERGED","mergedBy":{"login":"invented-maintainer"}}\n'; exit 0; fi
echo "error connecting to api.github.com" >&2
exit 1
STUBEOF
# A gh that reads pull request 5 as merged and refuses any other call with exit 4, gh's
# "authentication required".
mkdir -p "$root/half"
cat >"$root/half/gh" <<'STUBEOF'
#!/bin/bash
if [ "$1 $2 $3" = "pr view 5" ]; then printf '{"state":"MERGED","mergedBy":{"login":"invented-maintainer"}}\n'; exit 0; fi
echo "To get started with GitHub CLI, please run:  gh auth login" >&2
exit 4
STUBEOF
chmod +x "$root/bin/gh" "$root/self/gh" "$root/half/gh"
# A PATH without gh, for the case where it is not installed.
mkdir -p "$root/nogh"
for t in git jq sed awk grep mktemp rm dirname basename cat tr head tail sort wc date sleep printf perl shasum cut env mkdir; do
  p=$(command -v "$t") && ln -s "$p" "$root/nogh/$t"
done
withgh="$root/bin:$PATH"

git -C "$repo" init -q -b main && git -C "$repo" -c user.name=Invented -c user.email=invented@example.invalid commit -q --allow-empty -m init || exit 1
git -C "$repo" remote add origin https://github.com/invented-owner/invented-repo.git || exit 1
base=$(git -C "$repo" rev-parse HEAD)
body="$root/invented body.md"
printf 'Invented body.\n' >"$body"

# run <args>...: bin/mentat in the repository (R, when set, another), stopped after 20 seconds;
# stderr in $root/err, the exit in rc. GHCFG, when set, is gh's config folder; P the PATH.
run() {
  (cd "${R:-$repo}" && GH_STUB_EXIT=${GHEXIT:-} GH_CONFIG_DIR=${GHCFG:-$root/home/.config/gh} PATH=${P:-$withgh} MENTAT_WAIT_MERGE_INTERVAL_SECONDS=${WINTERVAL:-0.1} MENTAT_WAIT_MERGE_LIMIT_SECONDS=${WLIMIT:-1} \
    perl -e 'alarm 20; exec @ARGV' /bin/bash "$mentat" "$@" </dev/null >"$root/out" 2>"$root/err")
  rc=$?
}
last() { tail -n 1 "$root/err"; }
# step <expected mentat-git step> <args>...: with gh saying it has no sign-in (exit 4), the
# command fails as before and its last line names that step.
step() {
  local want=$1
  shift
  run "$@"
  check "mentat $* with no gh sign-in names \`$want\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: gh is not signed in here; run \`$want\` instead" ]'
}
# none <what> <args>...: with no gh sign-in, it says mentat-git has no step for it yet.
none() {
  local what=$1
  shift
  run "$@"
  check "mentat $* with no gh sign-in says mentat-git has no step for it yet" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: gh is not signed in here, and mentat-git has no step for $what yet" ]'
}

a='--agent <your name>'
step "mentat-git ci 5 $a" ci 5
step "mentat-git ci --rerun 9 --require-ci 5 $a" ci --rerun 9 --require-ci 5
step "mentat-git status 5 $a" status 5
step "mentat-git status 5 $a --request < '$body'" status 5 --request "$body"
step "mentat-git build-record 5 --head $base claude $a" build-record 5 --head "$base" claude
step "mentat-git ready 5 $a --head $base" ready 5 --head "$base"
step "mentat-git ready 5 $a --head $base --request < '$body'" ready --request "$body" 5 --head "$base"
step "mentat-git wait-merge 5 6 $a" wait-merge 5 6
step "mentat-git cleanup 5 feat/invented $a" worktree cleanup 5 feat/invented
step "mentat-git pr view 5 --json state,headRefOid $a" pr view 5 --json state,headRefOid
step "mentat-git pr view https://github.com/invented-owner/invented-repo/pull/5 --json state $a" pr view https://github.com/invented-owner/invented-repo/pull/5 --json state
step "mentat-git pr diff 5 $a" pr diff 5
step "mentat-git issue view 9 --json title,body $a" issue view 9 --json title,body
step "mentat-git pr create feat/invented $a --title 'Invented title' --draft < '$body'" pr create --head feat/invented --title "Invented title" --body-file "$body" --draft
step "mentat-git pr edit 5 $a --body < '$body'" pr edit 5 --body-file "$body"
step "mentat-git pr edit 5 $a --title 'Invented title'" pr edit 5 --title "Invented title"
step "mentat-git pr ready 5 $a" pr ready 5
step "mentat-git pr close 5 $a" pr close 5
step "mentat-git pr comment 5 $a < '$body'" pr comment 5 --body-file "$body"
step "mentat-git review 5 $a" review 5
step "mentat-git review 5 $a --require-ci --request < '$body'" review --request "$body" --require-ci 5

none "mentat api" api repos/invented-owner/invented-repo
none "mentat pr list" pr list
none "mentat issue comment" issue comment 9 --body-file "$body"
none "this form of mentat pr edit" pr edit 5 --add-reviewer invented-owner

# Review and the reviewers module's commands, which bin/mentat hands to its entries with exec,
# print the line too. Their origin is a local path that does not exist, so reading the reviewer
# setting reaches no network and fails, and nothing is sent to any reviewer.
lrepo="$root/local repo"
mkdir -p "$lrepo"
git -C "$lrepo" init -q -b main && git -C "$lrepo" -c user.name=Invented -c user.email=invented@example.invalid commit -q --allow-empty -m init || exit 1
git -C "$lrepo" remote add origin "$root/no such origin.git" || exit 1
# The outside review fails on the reviewer setting before it runs gh, so gh never says it has no
# sign-in, and no step is named; the git directory read-only (below) names it.
R="$lrepo" run review --outside 5
check "mentat review --outside failing before any gh call names no step, gh's sign-in unknown" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && ! grep -q mentat-git "$root/err"'
R="$lrepo" run review 5
check "mentat review with no gh sign-in names \`mentat-git review\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: gh is not signed in here; run \`mentat-git review 5 $a\` instead" ]'
for what in "mentat review" "mentat review --outside"; do
  eval "set -- ${what#mentat } 5"
  R="$lrepo" GHCFG="$root/signed-in/gh" run "$@"
  check "$what signed in, failing, prints no mentat-git line" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && ! grep -q mentat-git "$root/err"'
done
# mentat second-opinion reads no GitHub through gh, so only a git directory it cannot write
# (below) names its step; failing with no gh sign-in, it prints no line.
R="$lrepo" run second-opinion "$body"
check "mentat second-opinion with no gh sign-in, failing, prints no mentat-git line" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && ! grep -q mentat-git "$root/err"'

# wait-merge with its own interval and failure limit (60 seconds, 30 minutes): with gh saying it
# has no sign-in it ends at once, exit 5, not the 2 of reads failing for half an hour, naming its
# step; signed in, it waits through failed reads as before.
WINTERVAL=60 WLIMIT=1800 run wait-merge 5
check "wait-merge with no gh sign-in ends at gh's first read with exit 5, naming \`mentat-git wait-merge\`" '[ "$rc" = 5 ] && [ "$(last)" = "mentat: gh is not signed in here; run \`mentat-git wait-merge 5 $a\` instead" ] && ! grep -q "error connecting" "$root/err"'
# gh's own result decides, not its config files: signed in by hosts.yml, a gh exiting 4 (gh's
# "authentication required") ends the wait at once, with no half hour of retries; a gh signed in
# through itself alone (no hosts.yml entry, no token variable) is waited on, and a failure there
# names no sign-in.
GHEXIT=4 GHCFG="$root/signed-in/gh" WINTERVAL=60 WLIMIT=1800 run wait-merge 5
check "wait-merge with a gh exiting 4 ends at once with exit 5, naming its step" '[ "$rc" = 5 ] && [ "$(last)" = "mentat: gh is not signed in here; run \`mentat-git wait-merge 5 $a\` instead" ]'
P="$root/self:$PATH" WINTERVAL=60 WLIMIT=1800 run wait-merge 5
check "wait-merge with a gh signed in through itself alone is not refused, and reads the merge" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "#5 merged by invented-maintainer" ] && ! grep -q mentat-git "$root/err"'
# A merge read in the same round as a later exit 4 is kept: the round's result wins.
P="$root/half:$PATH" WINTERVAL=60 WLIMIT=1800 run wait-merge 5 6
check "wait-merge keeps a merge read in the round in which a later read exits 4" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "#5 merged by invented-maintainer" ] && ! grep -q mentat-git "$root/err"'
P="$root/half:$PATH" WINTERVAL=60 WLIMIT=1800 run wait-merge 6 5
check "wait-merge keeps a merge read in the round after an earlier read exits 4" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "#5 merged by invented-maintainer" ]'
P="$root/self:$PATH" run pr view 6 --json state
check "a failure with a gh signed in through itself alone names no sign-in and no step" '[ "$rc" = 1 ] && grep -q "error connecting" "$root/err" && ! grep -q "sign-in\|signed in" "$root/err" && ! grep -q mentat-git "$root/err"'
P="$root/nogh" WINTERVAL=60 WLIMIT=1800 run wait-merge 5 6
check "wait-merge with gh not installed ends at once with exit 5, naming its step" '[ "$rc" = 5 ] && [ "$(last)" = "mentat: gh is not installed here; run \`mentat-git wait-merge 5 6 $a\` instead" ]'
GHCFG="$root/signed-in/gh" run wait-merge 5
check "wait-merge signed in still reads through its failure limit, then exits 2 with no mentat-git line" '[ "$rc" = 2 ] && grep -q "error connecting" "$root/err" && ! grep -q mentat-git "$root/err"'
# It checks its arguments first: a usage error exits 64 with no step, with no sign-in too.
for args in "" "05" "5 x"; do
  eval "set -- $args"
  WINTERVAL=60 WLIMIT=1800 run wait-merge "$@"
  check "wait-merge usage ($args) with no gh sign-in exits 64 with its usage line, naming no step" '[ "$rc" = 64 ] && grep -qF "usage: mentat wait-merge <pull request number>..." "$root/err" && ! grep -q mentat-git "$root/err"'
done

# gh not installed.
P="$root/nogh" run pr view 5 --json state
check "with gh not installed, the line says so and names the step" '[ "$rc" != 0 ] && [ "$(last)" = "mentat: gh is not installed here; run \`mentat-git pr view 5 --json state $a\` instead" ]'

# Signed in, the git directory writable: no line, the exit as before.
GHCFG="$root/signed-in/gh" run pr view 5 --json state
check "signed in, a failure prints no mentat-git line and keeps gh's exit" '[ "$rc" = 1 ] && ! grep -q mentat-git "$root/err"'
GHCFG="$root/signed-in/gh" run ci 5
check "signed in, a failed ci prints no mentat-git line" '[ "$rc" != 0 ] && ! grep -q mentat-git "$root/err"'
# A usage error names no step.
run status
check "a usage error (64) names no step" '[ "$rc" = 64 ] && ! grep -q mentat-git "$root/err"'
run stats
check "stats with no gh sign-in says mentat-git has no step for it yet" '[ "$rc" = 1 ] && [ "$(last)" = "mentat: gh is not signed in here, and mentat-git has no step for mentat stats yet" ]'
# A command that writes the git directory alone names no step for a missing gh sign-in.
run worktree branch feat/writable
check "worktree branch where the git directory is writable names no step" '! grep -q mentat-git "$root/err"'
git -C "$repo" worktree remove --force "$repo/.claude/worktrees/feat-writable" >/dev/null 2>&1
git -C "$repo" branch -D feat/writable >/dev/null 2>&1

# The git directory read-only, as a sandbox keeps it, signed in to gh.
gitdir=$(cd "$repo/.git" && pwd -P)
chmod -R a-w "$repo/.git"
GHCFG="$root/signed-in/gh" run worktree branch feat/invented
check "worktree branch where the git directory is read-only names \`mentat-git worktree\`" '[ "$rc" != 0 ] && [ "$(last)" = "mentat: this process cannot write the git directory $gitdir; run \`mentat-git worktree feat/invented $a\` instead" ]'
GHCFG="$root/signed-in/gh" run worktree merge "$base" "$base"
check "worktree merge where the git directory is read-only names \`mentat-git combine\`" '[ "$rc" != 0 ] && [ "$(last)" = "mentat: this process cannot write the git directory $gitdir; run \`mentat-git combine $a $base $base\` instead" ]'
GHCFG="$root/signed-in/gh" run pr view 5 --json state
check "a GitHub read where the git directory is read-only names its step, signed in or not" '[ "$rc" != 0 ] && [ "$(last)" = "mentat: this process cannot write the git directory $gitdir; run \`mentat-git pr view 5 --json state $a\` instead" ]'
GHCFG="$root/signed-in/gh" run takeover feat/invented "$base"
check "takeover where the git directory is read-only says mentat-git has no step for it yet" '[ "$rc" != 0 ] && [ "$(last)" = "mentat: this process cannot write the git directory $gitdir, and mentat-git has no step for mentat takeover yet" ]'
# wait-merge, signed in, with its own interval and failure limit: it ends at once, before any
# read, naming its step, rather than after half an hour of failed reads; a usage error stays 64.
GHCFG="$root/signed-in/gh" WINTERVAL=60 WLIMIT=1800 run wait-merge 5
check "wait-merge where the git directory is read-only, signed in, ends at once with exit 5, before any read, naming its step" '[ "$rc" = 5 ] && [ "$(last)" = "mentat: this process cannot write the git directory $gitdir; run \`mentat-git wait-merge 5 $a\` instead" ] && ! grep -q "error connecting" "$root/err"'
GHCFG="$root/signed-in/gh" WINTERVAL=60 WLIMIT=1800 run wait-merge 0
check "wait-merge usage where the git directory is read-only exits 64, naming no step" '[ "$rc" = 64 ] && ! grep -q mentat-git "$root/err"'
chmod -R u+w "$repo/.git"
# The reviewers module's commands where the git directory is read-only, signed in to gh.
lgitdir=$(cd "$lrepo/.git" && pwd -P)
chmod -R a-w "$lrepo/.git"
R="$lrepo" GHCFG="$root/signed-in/gh" run second-opinion "$body"
check "mentat second-opinion where the git directory is read-only names \`mentat-git second-opinion\`, the lead claude, the idea on standard input" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git second-opinion --lead claude $a < '"'"'$body'"'"'\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run second-opinion --lead codex "$body"
check "mentat second-opinion --lead codex where the git directory is read-only names \`mentat-git second-opinion --lead codex\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git second-opinion --lead codex $a < '"'"'$body'"'"'\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run second-opinion --first --lead codex "$body"
check "mentat second-opinion --first --lead codex where the git directory is read-only names \`mentat-git second-opinion --first --lead codex\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git second-opinion --first --lead codex $a < '"'"'$body'"'"'\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run review --outside 5
check "mentat review --outside where the git directory is read-only names \`mentat-git review --outside\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git review --outside 5 $a\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run review --request "$body" 5 --outside --require-ci
check "mentat review --outside with its options where the git directory is read-only names \`mentat-git review --outside\` with them" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git review --outside 5 $a --require-ci --request < '"'"'$body'"'"'\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run review 5 --all --outside
check "mentat review --outside --all where the git directory is read-only names \`mentat-git review --outside --all\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git review --outside --all 5 $a\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run review 5 --require-ci
check "mentat review where the git directory is read-only names \`mentat-git review\`" '[ "$rc" != 0 ] && [ "$rc" != 64 ] && [ "$(last)" = "mentat: this process cannot write the git directory $lgitdir; run \`mentat-git review 5 $a --require-ci\` instead" ]'
R="$lrepo" GHCFG="$root/signed-in/gh" run second-opinion
check "a mentat second-opinion usage error where the git directory is read-only names no step" '[ "$rc" = 64 ] && ! grep -q mentat-git "$root/err"'
chmod -R u+w "$lrepo/.git"

[ "$failures" -eq 0 ] || exit 1
