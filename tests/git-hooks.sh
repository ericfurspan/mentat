#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for git-hooks/ (the pre-commit and pre-push hooks, the
# chain-only hooks, the scanner and own-hook.sh) and the session-start check of the
# installed copy. An agent's git names Mentat's hooks folder in core.hooksPath through
# GIT_CONFIG_* entries; the maintainer's git has no such entries. A stub gitleaks and
# local bare repositories stand in for the real ones; pushes reach them through git's
# ext transport, which the pre-push hook treats as a remote, unless a case names a
# local path. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
failures=0
check() { if eval "$2"; then printf 'PASS: git-hooks %s\n' "$1"; else printf 'FAIL: git-hooks %s\n' "$1"; failures=$((failures + 1)); fi; }

base=$(mktemp -d)
trap 'rm -rf "$base"' EXIT
tmp="$base/with space"
export STUB="$tmp/stub"
export HOME="$tmp/home"
unset XDG_CONFIG_HOME GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS MENTAT_OWN_HOOK MENTAT_GIT_HOOKS_DIR MENTAT_PUBLISH_PUSH CLAUDE_ENV_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tmp/gitconfig"
mkdir -p "$STUB" "$tmp/bin" "$HOME" "$tmp/tmpdir"
export TMPDIR="$tmp/tmpdir"
printf '[user]\n\tname = t\n\temail = t@t\n[init]\n\tdefaultBranch = main\n[protocol "ext"]\n\tallow = always\n' >"$GIT_CONFIG_GLOBAL"
# ext <path>: a URL for the repository at <path> through git's ext transport.
ext() { printf 'ext::git %%s %s' "$(printf '%s' "$1" | sed -e 's/%/%%/g' -e 's/ /% /g')"; }

# gitleaks: records its arguments in $STUB/calls and each run's stdin in its own file,
# $STUB/run.<n>.diff for a diff (its first line "diff --git ..." or "commit <id>"), else
# $STUB/run.<n>.text (a scan --text run, such as commit messages). It prints text that
# must never reach the output, and writes a JSON report to --report-path. Each stdin
# line holding stubmatchedtext is a finding of stub-rule. Exits with --exit-code on a
# finding, else 0. $STUB/error: fails with no report. $STUB/text_error: a text run
# fails with no report. $STUB/bad_report: a finding with a report that is not JSON.
cat >"$tmp/bin/gitleaks" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
n=$(wc -l <"$STUB/calls" | tr -d ' ')
cat >"$STUB/run.$n"
kind=text
head -n 1 "$STUB/run.$n" | grep -qE '^(diff --git |commit [0-9a-f]{40}$)' && kind=diff
in=$STUB/run.$n.$kind
mv "$STUB/run.$n" "$in"
echo "stubgitleaksoutput stubmatchedtext"
echo "stubgitleaksoutput stubmatchedtext" >&2
report="" code=1
while [ $# -gt 0 ]; do
  case "$1" in
    --report-path) report=$2; shift ;;
    --exit-code) code=$2; shift ;;
  esac
  shift
done
[ ! -f "$STUB/error" ] || exit 1
[ ! -f "$STUB/text_error" ] || [ "$kind" != text ] || exit 1
if [ -f "$STUB/bad_report" ]; then echo "stubmatchedtext" >"$report"; exit "$code"; fi
lines=$(grep -an stubmatchedtext "$in" | cut -d: -f1)
if [ -z "$lines" ]; then echo '[]' >"$report"; exit 0; fi
printf '%s\n' "$lines" | jq -R 'tonumber | {RuleID: "stub-rule", StartLine: ., File: "", Secret: "stubmatchedtext", Match: "token = stubmatchedtext"}' | jq -s . >"$report"
exit "$code"
STUBEOF
chmod +x "$tmp/bin/gitleaks"
live_path=$PATH
export PATH="$tmp/bin:$PATH"
mentat_hooks="$root/git-hooks/hooks"

# A bare origin whose HEAD is main, and a clone on a feature branch.
git init -q --bare "$tmp/origin.git"
# The remote itself would let its HEAD branch be deleted, so only the hook refuses it.
git --git-dir="$tmp/origin.git" config receive.denyDeleteCurrent ignore
git init -q "$tmp/seed"
printf 'one\ntoken = stubmatchedtext\n' >"$tmp/seed/kept.txt"
git -C "$tmp/seed" add -A
git -C "$tmp/seed" commit -q -m first
git -C "$tmp/seed" push -q "$tmp/origin.git" main
git clone -q "$tmp/origin.git" "$tmp/repo"
repo="$tmp/repo"
git -C "$repo" remote set-url origin "$(ext "$tmp/origin.git")"
git -C "$repo" checkout -q -b feat/x

# A <args>: git in an agent's shell, from $repo (or $in), with Mentat's hooks folder as
# core.hooksPath. M <args>: the maintainer's git, with no such entry.
in=$repo
A() { (cd "$in" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$mentat_hooks" git "$@") >"$STUB/out" 2>&1; }
M() { (cd "$in" && git "$@") >"$STUB/out" 2>&1; }
remote_head() { git --git-dir="$tmp/origin.git" rev-parse -q --verify "refs/heads/$1" 2>/dev/null; }
head_of() { git -C "$in" rev-parse HEAD; }
no_leak() { ! grep -q -e stubmatchedtext -e stubgitleaksoutput "$STUB/out"; }
reset() { rm -rf "${STUB:?}"/*; git -C "$repo" reset -q --hard; git -C "$repo" clean -q -fdx; }
stage_hit() { printf 'a\ntoken = stubmatchedtext\n' >"$in/file two.txt"; git -C "$in" add -A; }
stage_clean() { printf '%s\n' "$1" >"$in/$1.txt"; git -C "$in" add -A; }

# Commits.
reset; stage_hit; h=$(head_of)
A commit -q -m "add file"; rc=$?
check "a staged invented secret is refused by Mentat's pre-commit hook" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ]'
check "the refusal names the rule and the file" 'grep -qF "stub-rule in file two.txt" "$STUB/out" && grep -q "commit refused" "$STUB/out"'
check "the refusal never shows the match or gitleaks output" 'no_leak'
check "gitleaks runs on stdin with redaction and a JSON report" 'grep -q "^stdin --no-banner --redact --log-level fatal --exit-code 3 --report-format json --report-path " "$STUB/calls"'
check "leaves no temporary files" '[ -z "$(ls -A "$TMPDIR")" ]'
reset; stage_clean clean; h=$(head_of)
A commit -q -m "add clean"; rc=$?
check "a clean commit goes through" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -s "$STUB/calls" ]'
reset; printf 'more\ntoken = stubmatchedtext\n' >>"$repo/clean.txt"; h=$(head_of)
A commit -q -a -m "edit"; rc=$?
check "git commit -a with nothing staged before is scanned for what it commits" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -qF "stub-rule in clean.txt" "$STUB/out"'
reset; printf 'more\ntoken = stubmatchedtext\n' >>"$repo/clean.txt"; h=$(head_of)
A commit -q -m "edit" -- clean.txt; rc=$?
check "a commit naming a path with nothing staged before is scanned for what it commits" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -qF "stub-rule in clean.txt" "$STUB/out"'
reset; git -C "$repo" rm -q kept.txt; h=$(head_of)
A commit -q -m "remove kept"; rc=$?
check "a removed line with a finding passes" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -s "$STUB/calls" ]'
reset; stage_hit; touch "$STUB/error"; h=$(head_of)
A commit -q -m "add file"; rc=$?
check "a gitleaks error refuses as a failed scan" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -q "could not run" "$STUB/out" && ! grep -q stub-rule "$STUB/out" && no_leak'
reset; stage_hit; touch "$STUB/bad_report"; h=$(head_of)
A commit -q -m "add file"; rc=$?
check "an unreadable gitleaks report refuses as a failed scan" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -q "could not run" "$STUB/out" && ! grep -q stub-rule "$STUB/out" && no_leak'
git init -q "$tmp/fresh"
in=$tmp/fresh; reset; stage_hit
A commit -q -m first; rc=$?
check "with no commits yet, a staged secret is refused" '[ "$rc" != 0 ] && ! git -C "$in" rev-parse -q --verify HEAD >/dev/null && grep -qF "stub-rule in file two.txt" "$STUB/out"'
in=$repo
reset; stage_hit; h=$(head_of)
M commit -q -m "maintainer commit"; rc=$?
check "the maintainer's git runs none of Mentat's hooks: a commit with the invented secret goes through unscanned" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ ! -e "$STUB/calls" ]'
git -C "$repo" reset -q --hard "$h"

# A missing scanner refuses.
mkdir "$tmp/nogitleaks"
ln -s "$(command -v git)" "$tmp/nogitleaks/git"
ln -s "$(command -v jq)" "$tmp/nogitleaks/jq"
reset; stage_clean plain; h=$(head_of)
PATH="$tmp/nogitleaks:/usr/bin:/bin" A commit -q -m "add plain"; rc=$?
check "a missing scanner refuses a commit" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -q "could not run" "$STUB/out"'
reset
PATH="$tmp/nogitleaks:/usr/bin:/bin" A push -q origin feat/x; rc=$?
check "a missing scanner refuses a push" '[ "$rc" != 0 ] && [ -z "$(remote_head feat/x)" ]'

# Pushes.
reset; A push -q origin feat/x; rc=$?
check "a clean push of a feature branch goes through" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$(head_of)" ]'
main=$(remote_head main)
for spec in feat/x:main HEAD:main refs/heads/feat/x:refs/heads/main +feat/x:main; do
  reset; A push -q origin "$spec"; rc=$?
  check "a push to the default branch is refused: $spec" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "default branch (main)" "$STUB/out"'
done
reset; A push -q --force origin feat/x:main; rc=$?
check "a force push to the default branch is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "default branch (main)" "$STUB/out"'
rewrite=$(git -C "$repo" commit-tree "$(git -C "$repo" hash-object -t tree /dev/null)" -m rewrite)
reset; A push -q --force origin "$rewrite:refs/heads/main"; rc=$?
check "a force push that rewrites the default branch's history is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "default branch (main)" "$STUB/out"'
reset; A push -q origin --delete main; rc=$?
check "a deletion of the default branch is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "never delete the default branch" "$STUB/out"'
reset; A push -q origin :main; rc=$?
check "a deletion of the default branch by refspec is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "never delete the default branch" "$STUB/out"'
# Git sends existing remote branches first, in name order, then new ones.
reset; A push -q origin feat/x:feat/first feat/x:main; rc=$?
check "the default branch first among several destinations refuses the whole push" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && [ -z "$(remote_head feat/first)" ] && grep -q "default branch (main)" "$STUB/out"'
reset; A commit -q --allow-empty -m "for several"; pushed=$(remote_head feat/x)
A push -q origin feat/x feat/x:main; rc=$?
check "the default branch after another destination refuses the whole push" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && [ "$(remote_head feat/x)" = "$pushed" ] && grep -q "default branch (main)" "$STUB/out"'
reset; git -C "$repo" branch -q -f main feat/x; A push -q --all origin; rc=$?
check "push --all with a changed local main is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ]'
git -C "$repo" branch -q -f main "$main"
reset; A push -q "$(ext "$tmp/origin.git")" feat/x:main; rc=$?
check "a push to the default branch by URL is refused" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && grep -q "default branch (main)" "$STUB/out"'
reset; A push -q -n origin feat/x:main; rc=$?
check "push -n stays a dry run and is still refused for the default branch" '[ "$rc" != 0 ] && grep -q "default branch (main)" "$STUB/out"'
reset; A commit -q --amend -m "first, amended"; A push -q -f origin feat/x; rc=$?
check "a force push to another branch goes through" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$(head_of)" ]'
reset; A push -q origin feat/x:feat/rw; A push -q -f origin "$rewrite:refs/heads/feat/rw"; rc=$?
check "a force push that rewrites another branch's history goes through" '[ "$rc" = 0 ] && [ "$(remote_head feat/rw)" = "$rewrite" ]'
reset; A push -q origin +feat/x:feat/y; rc=$?
check "a +refspec to another branch goes through" '[ "$rc" = 0 ] && [ "$(remote_head feat/y)" = "$(head_of)" ]'
reset; A push -q origin --delete feat/y; rc=$?
check "a deletion of another branch goes through" '[ "$rc" = 0 ] && [ -z "$(remote_head feat/y)" ]'
reset; git -C "$repo" tag v1; A push -q origin --tags; rc=$?
check "--tags alone is not a branch change and goes through" '[ "$rc" = 0 ] && git --git-dir="$tmp/origin.git" rev-parse -q --verify refs/tags/v1 >/dev/null'
reset; touch "$repo/untracked.txt"; printf 'x\n' >>"$repo/clean.txt"; A push -q origin feat/x:feat/dirty; rc=$?
check "a push from a dirty tree goes through" '[ "$rc" = 0 ] && [ "$(remote_head feat/dirty)" = "$(head_of)" ]'
# Outgoing commits made without Mentat's hooks are scanned on push, added lines only.
reset; git -C "$repo" checkout -q -b feat/leak
printf 'token = stubmatchedtext\n' >"$repo/leak.txt"
git -C "$repo" add -A; git -C "$repo" commit -q -m leak
printf 'clean\n' >"$repo/leak.txt"; git -C "$repo" commit -q -am "clean it"
A push -q origin feat/leak; rc=$?
check "an outgoing commit that adds a secret is refused, naming the file, even if a later commit removes it" \
  '[ "$rc" != 0 ] && [ -z "$(remote_head feat/leak)" ] && grep -qF "stub-rule in leak.txt" "$STUB/out" && no_leak'
reset; git -C "$repo" checkout -q feat/x
A push -q origin feat/x:feat/clean; rc=$?
check "outgoing commits already on the remote are not scanned again" '[ "$rc" = 0 ] && ! cat "$STUB"/run.*.diff 2>/dev/null | grep -q "token = stubmatchedtext"'
# A merge commit is scanned on what its resolution changed. g: git for setup, with none of Mentat's hooks.
g() { git -C "$repo" "$@" >/dev/null 2>&1; }
# The messages of outgoing commits, merges included, and of pushed annotated tags are
# scanned once, as text, across all refs.
printf 'subject\n\ntoken = stubmatchedtext\n' >"$tmp/hit-msg"
runs() { set -- "$STUB"/run.*."$1"; if [ -e "$1" ]; then echo $#; else echo 0; fi; } # runs <diff|text>: how many
msg_refused() { # msg_refused <remote ref>: refused for the messages, nothing pushed, no match shown
  [ "$rc" != 0 ] && ! git --git-dir="$tmp/origin.git" rev-parse -q --verify "$1" >/dev/null &&
    grep -qF "stub-rule in commit messages" "$STUB/out" && grep -q "Reword the commit or tag" "$STUB/out" && no_leak
}
g checkout -q -b feat/msg1 feat/x; g commit -q --allow-empty -F "$tmp/hit-msg"
reset; A push -q origin feat/msg1; rc=$?
check "an outgoing commit whose message holds a secret is refused, naming the rule only" 'msg_refused refs/heads/feat/msg1'
g checkout -q -b feat/msg2a feat/x; g commit -q --allow-empty -m "clean a"
g checkout -q -b feat/msg2b feat/x; g commit -q --allow-empty -F "$tmp/hit-msg"
reset; A push -q origin feat/msg2a feat/msg2b; rc=$?
check "a secret in the message of a commit on the second ref of a push refuses the whole push, scanning the messages once" \
  'msg_refused refs/heads/feat/msg2b && [ -z "$(remote_head feat/msg2a)" ] && [ "$(runs text)" = 1 ]'
g checkout -q -b feat/msg3 feat/x; g commit -q --allow-empty -m "clean three"
g merge --no-ff -F "$tmp/hit-msg" feat/msg2a
reset; A push -q origin feat/msg3; rc=$?
check "a secret in the message of an outgoing merge commit is refused" \
  '[ "$(git -C "$repo" rev-list --parents -n 1 feat/msg3 | wc -w)" -eq 3 ] && msg_refused refs/heads/feat/msg3'
g checkout -q feat/x; g tag -a -F "$tmp/hit-msg" msg-tag feat/x
reset; A push -q origin msg-tag; rc=$?
check "a pushed annotated tag whose message holds a secret is refused" 'msg_refused refs/tags/msg-tag'
g tag -d msg-tag
g checkout -q -b feat/msg4 feat/x; g commit -q --allow-empty -m "clean four"
reset; touch "$STUB/text_error"; A push -q origin feat/msg4; rc=$?
check "a failing scan of the messages alone refuses the push" \
  '[ "$rc" != 0 ] && [ -z "$(remote_head feat/msg4)" ] && grep -q "could not run" "$STUB/out" && [ "$(runs diff)" = 1 ] && no_leak'
# A git that cannot list the messages: the hook run directly, so git's own exec path
# does not come before the shim on PATH.
mkdir "$tmp/nomsg"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != --format=%%B ] || exit 128; done\nexec "%s" "$@"\n' "$(command -v git)" >"$tmp/nomsg/git"
chmod +x "$tmp/nomsg/git"
reset; (cd "$repo" && printf 'refs/heads/feat/msg4 %s refs/heads/feat/msg4 %040d\n' "$(git rev-parse feat/msg4)" 0 |
  PATH="$tmp/nomsg:$PATH" "$mentat_hooks/pre-push" origin "$(ext "$tmp/origin.git")") >"$STUB/out" 2>&1; rc=$?
check "a failure to list the outgoing messages refuses the push" '[ "$rc" != 0 ] && grep -q "could not list the messages" "$STUB/out" && no_leak'
# A git that cannot read the type of a pushed object, so it cannot tell a tag apart.
mkdir "$tmp/notype"
printf '#!/usr/bin/env bash\n[ "$1 $2" != "cat-file -t" ] || exit 128\nexec "%s" "$@"\n' "$(command -v git)" >"$tmp/notype/git"
chmod +x "$tmp/notype/git"
g tag -a -m "clean tag" type-tag feat/msg4
reset; (cd "$repo" && printf 'refs/tags/type-tag %s refs/tags/type-tag %040d\n' "$(git rev-parse type-tag)" 0 |
  PATH="$tmp/notype:$PATH" "$mentat_hooks/pre-push" origin "$(ext "$tmp/origin.git")") >"$STUB/out" 2>&1; rc=$?
check "a failure to read the type of a pushed object refuses the push" \
  '[ "$rc" != 0 ] && grep -q "could not read the type of an object pushed to refs/tags/type-tag" "$STUB/out" && no_leak'
g tag -d type-tag
reset; A push -q origin feat/msg4; rc=$?
check "a push with clean messages goes through, its messages scanned" \
  '[ "$rc" = 0 ] && [ "$(remote_head feat/msg4)" = "$(git -C "$repo" rev-parse feat/msg4)" ] && [ "$(runs text)" = 1 ] && grep -q "clean four" "$STUB"/run.*.text'
g checkout -q feat/x
g checkout -q -b feat/m1 feat/x; printf 'x\n' >"$repo/m.txt"; g add m.txt; g commit -q -m "m base"
g checkout -q -b feat/m2; printf 'two\n' >"$repo/m.txt"; g commit -q -am two
g checkout -q feat/m1; printf 'one\n' >"$repo/m.txt"; g commit -q -am one
g merge feat/m2; printf 'token = stubmatchedtext\n' >"$repo/m.txt"; g add m.txt; g commit -q --no-edit
reset; A push -q origin feat/m1; rc=$?
check "a secret added only while resolving a merge is refused, naming the file" \
  '[ "$rc" != 0 ] && [ -z "$(remote_head feat/m1)" ] && grep -qF "stub-rule in m.txt" "$STUB/out" && no_leak'
g checkout -q -b feat/side feat/x; printf 'token = stubmatchedtext\n' >"$repo/side.txt"; g add side.txt; g commit -q -m side
M push -q origin feat/side
g checkout -q -b feat/m3 feat/x; g commit -q --allow-empty -m m3; g merge --no-ff -m "merge side" feat/side
reset; A push -q origin feat/m3; rc=$?
check "a clean merge of commits already on the remote is not refused for what they added" '[ "$rc" = 0 ] && [ "$(remote_head feat/m3)" = "$(head_of)" ]'
# A merge of three or more parents is scanned on its diff from git's own merge of its parents.
for b in o1 o2; do g checkout -q -b "feat/$b" feat/x; printf '%s\n' "$b" >"$repo/$b.txt"; g add "$b.txt"; g commit -q -m "$b"; done
g checkout -q -b feat/o0 feat/x; g merge --no-ff --no-commit feat/o1 feat/o2
printf 'token = stubmatchedtext\n' >"$repo/oct.txt"; g add oct.txt; g commit -q -m "octopus with a secret"
reset; A push -q origin feat/o0; rc=$?
check "a secret added while completing an octopus merge is refused, naming the file" \
  '[ "$(git -C "$repo" rev-list --parents -n 1 feat/o0 | wc -w)" -eq 4 ] && [ "$rc" != 0 ] && [ -z "$(remote_head feat/o0)" ] && grep -qF "stub-rule in oct.txt" "$STUB/out" && no_leak'
g checkout -q -b feat/o3 feat/x; g merge --no-ff -m "clean octopus" feat/o1 feat/o2
reset; A push -q origin feat/o3; rc=$?
check "a clean octopus merge is pushed" '[ "$rc" = 0 ] && [ "$(remote_head feat/o3)" = "$(head_of)" ] && [ "$(git -C "$repo" rev-list --parents -n 1 HEAD | wc -w)" -eq 4 ]'
g checkout -q -b feat/o4 feat/x; g commit -q --allow-empty -m o4; g merge --no-ff -m "octopus of a pushed side" feat/side feat/o1
reset; A push -q origin feat/o4; rc=$?
check "a clean octopus merge whose second parent is on the remote with a match is pushed" \
  '[ "$rc" = 0 ] && [ "$(remote_head feat/o4)" = "$(head_of)" ] && [ "$(git -C "$repo" rev-list --parents -n 1 HEAD | wc -w)" -eq 4 ]'
# One whose parents conflict, so git cannot merge them, is scanned on its diff from the first parent.
for b in c1 c2; do g checkout -q -b "feat/$b" feat/x; printf '%s\n' "$b" >"$repo/c.txt"; g add c.txt; g commit -q -m "$b"; done
printf 'token = stubmatchedtext\n' >"$repo/oct5.txt"; g add oct5.txt
g checkout -q -b feat/o5 "$(git -C "$repo" commit-tree "$(git -C "$repo" write-tree)" -p feat/x -p feat/c1 -p feat/c2 -m "conflicted octopus")"
reset; A push -q origin feat/o5; rc=$?
check "a secret in an octopus merge whose parents conflict is refused, naming the file" \
  '[ "$(git -C "$repo" rev-list --parents -n 1 feat/o5 | wc -w)" -eq 4 ] && [ "$rc" != 0 ] && [ -z "$(remote_head feat/o5)" ] && grep -qF "stub-rule in oct5.txt" "$STUB/out"'
g checkout -q feat/x
# Files git treats as binary (-diff, binary) are scanned as text; real binary content passes.
g checkout -q -b feat/bin feat/x
printf '*.lock -diff\n*.dat binary\n' >"$repo/.gitattributes"; g add .gitattributes; g commit -q -m attributes
for f in a.lock b.dat; do
  reset; printf 'one\ntoken = stubmatchedtext\n' >"$repo/$f"; git -C "$repo" add "$f"; h=$(head_of)
  A commit -q -m "add $f"; rc=$?
  check "a staged secret in $f, which .gitattributes marks as binary, is refused" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && grep -qF "stub-rule in $f" "$STUB/out"'
done
reset; head -c 4096 /dev/urandom >"$repo/random.bin"; printf 'x\0y\n' >>"$repo/random.bin"; git -C "$repo" add random.bin; h=$(head_of)
A commit -q -m "add random.bin"; rc=$?
check "a binary file with no secret commits" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ]'
reset; printf 'token = stubmatchedtext\n' >"$repo/c.lock"; g add c.lock; g commit -q -m "c.lock"
A push -q origin feat/bin; rc=$?
check "an outgoing secret in a file .gitattributes marks as binary is refused" '[ "$rc" != 0 ] && [ -z "$(remote_head feat/bin)" ] && grep -qF "stub-rule in c.lock" "$STUB/out"'
g reset -q --hard HEAD~1
reset; A push -q origin feat/bin; rc=$?
check "outgoing binary content with no secret is pushed" '[ "$rc" = 0 ] && [ "$(remote_head feat/bin)" = "$(head_of)" ]'
g checkout -q feat/x
# A root commit is scanned even with log.showRoot off.
g config log.showRoot false
g checkout -q --orphan feat/root; g rm -rq --cached .; g clean -fdxq
printf 'token = stubmatchedtext\n' >"$repo/root.txt"; g add root.txt; g commit -q -m root
reset; A push -q origin feat/root; rc=$?
check "with log.showRoot off, a secret in a root commit is refused" '[ "$rc" != 0 ] && [ -z "$(remote_head feat/root)" ] && grep -qF "stub-rule in root.txt" "$STUB/out"'
g config --unset log.showRoot
g checkout -q -f feat/x
# The remote's own HEAD names the default branch: here trunk, not main.
git init -q --bare "$tmp/trunk.git"
git -C "$repo" push -q "$tmp/trunk.git" feat/x:trunk feat/x:main
git --git-dir="$tmp/trunk.git" symbolic-ref HEAD refs/heads/trunk
git -C "$repo" remote add trunk "$(ext "$tmp/trunk.git")"
reset; A commit -q --allow-empty -m "another"
A push -q trunk feat/x:trunk; rc=$?
check "a push to the remote's HEAD branch (trunk) is refused" '[ "$rc" != 0 ] && grep -q "default branch (trunk)" "$STUB/out"'
A push -q trunk feat/x:main; rc=$?
check "a push to main where the remote's HEAD is trunk goes through" '[ "$rc" = 0 ]'
# A remote whose pushurl names another repository: the default branch of the repository
# pushed to counts, here trunk, while the fetch repository's is main.
git init -q --bare "$tmp/fetch.git"; git init -q --bare "$tmp/pushto.git"
git -C "$repo" push -q "$tmp/fetch.git" feat/x:main feat/x:trunk
git -C "$repo" push -q "$tmp/pushto.git" feat/x:main feat/x:trunk
git --git-dir="$tmp/pushto.git" symbolic-ref HEAD refs/heads/trunk
git -C "$repo" remote add split "$(ext "$tmp/fetch.git")"; git -C "$repo" remote set-url --push split "$(ext "$tmp/pushto.git")"
pushed_trunk=$(git --git-dir="$tmp/pushto.git" rev-parse refs/heads/trunk)
reset; A commit -q --allow-empty -m "split"
A push -q split feat/x:trunk; rc=$?
check "with a pushurl, the default branch of the repository pushed to is refused" '[ "$rc" != 0 ] && grep -q "default branch (trunk)" "$STUB/out" && [ "$(git --git-dir="$tmp/pushto.git" rev-parse refs/heads/trunk)" = "$pushed_trunk" ]'
A push -q split feat/x:main; rc=$?
check "with a pushurl, the fetch repository's default branch is not the one refused" '[ "$rc" = 0 ] && [ "$(git --git-dir="$tmp/pushto.git" rev-parse refs/heads/main)" = "$(head_of)" ]'
# A commit the fetch repository has, and so a remote-tracking ref here, but the one
# pushed to lacks, is scanned.
g checkout -q -b feat/fetched feat/x; printf 'token = stubmatchedtext\n' >"$repo/fetched.txt"; g add fetched.txt; g commit -q -m fetched
g push -q "$tmp/fetch.git" feat/fetched; g fetch -q split; g checkout -q feat/x
reset; A push -q split feat/fetched:refs/heads/feat/fetched-new; rc=$?
check "with a pushurl, a secret the fetch repository has but the one pushed to lacks is refused" \
  '[ "$rc" != 0 ] && ! git --git-dir="$tmp/pushto.git" rev-parse -q --verify refs/heads/feat/fetched-new >/dev/null && grep -qF "stub-rule in fetched.txt" "$STUB/out"'
# A remote whose HEAD names no branch: the tracking HEAD here counts only when the push
# goes to the URL the remote fetches from; else main and master.
git init -q --bare "$tmp/dangle.git"
git -C "$repo" push -q "$tmp/dangle.git" feat/x:main feat/x:trunk
git --git-dir="$tmp/dangle.git" symbolic-ref HEAD refs/heads/gone
git -C "$repo" remote add dangle "$(ext "$tmp/dangle.git")"; g fetch -q dangle; g remote set-head dangle trunk
reset; A commit -q --allow-empty -m "dangle"
A push -q dangle feat/x:trunk; rc=$?
check "with no HEAD branch on the remote, the branch its tracking HEAD names is refused" '[ "$rc" != 0 ] && grep -q "default branch (trunk)" "$STUB/out"'
git -C "$repo" remote add dangle-split "$(ext "$tmp/trunk.git")"; git -C "$repo" remote set-url --push dangle-split "$(ext "$tmp/dangle.git")"
g fetch -q dangle-split; g remote set-head -a dangle-split
pushed_main=$(git --git-dir="$tmp/dangle.git" rev-parse refs/heads/main)
reset; A push -q dangle-split feat/x:main; rc=$?
check "with a pushurl to a remote with no HEAD branch, main is refused, not the fetch repository's default branch" \
  '[ "$(git -C "$repo" symbolic-ref --short refs/remotes/dangle-split/HEAD)" = dangle-split/trunk ] && [ "$rc" != 0 ] && grep -q "default branch (main)" "$STUB/out" && [ "$(git --git-dir="$tmp/dangle.git" rev-parse refs/heads/main)" = "$pushed_main" ]'
reset; A push -q dangle-split feat/x:master; rc=$?
check "with a pushurl to a remote with no HEAD branch, master is refused too" \
  '[ "$rc" != 0 ] && grep -q "default branch (master)" "$STUB/out" && ! git --git-dir="$tmp/dangle.git" rev-parse -q --verify refs/heads/master >/dev/null'
# A remote with no branches yet: the first branch pushed would become its default, so a
# push that creates any branch is refused.
for spec in feat/x:trunk feat/x:feat/first; do
  rm -rf "$tmp/empty.git"; git init -q --bare -b trunk "$tmp/empty.git"
  reset; A push -q "$(ext "$tmp/empty.git")" "$spec"; rc=$?
  check "the first push to a remote with no branches is refused: $spec" '[ "$rc" != 0 ] && [ -z "$(git --git-dir="$tmp/empty.git" for-each-ref)" ] && grep -q "has no branches yet" "$STUB/out"'
done
# A local path or file:// URL, such as a test suite's scratch copy, may take any branch;
# the secret scan still runs.
git init -q "$tmp/scratch"; git -C "$tmp/scratch" commit -q --allow-empty -m scratch
git init -q --bare "$tmp/scratch.git"; git clone -q --bare "$tmp/origin.git" "$tmp/local.git"
in=$tmp/scratch; reset; A push -q "$tmp/scratch.git" main; rc=$?; in=$repo
check "a first push of main to an empty repository at a local path goes through" '[ "$rc" = 0 ] && [ "$(git --git-dir="$tmp/scratch.git" rev-parse main)" = "$(git -C "$tmp/scratch" rev-parse main)" ]'
reset; A push -q "file://$tmp/local.git" feat/x:main; rc=$?
check "a push to the default branch of a repository at a file:// URL goes through" '[ "$rc" = 0 ] && [ "$(git --git-dir="$tmp/local.git" rev-parse main)" = "$(head_of)" ]'
reset; A push -q "$tmp/local.git" feat/leak; rc=$?
check "a secret pushed to a repository at a local path is refused" \
  '[ "$rc" != 0 ] && ! git --git-dir="$tmp/local.git" rev-parse -q --verify refs/heads/feat/leak >/dev/null && grep -qF "stub-rule in leak.txt" "$STUB/out"'
# When the refs of the repository pushed to cannot be read, commits it may have are
# scanned too: here kept.txt's secret, which origin has.
reset; (cd "$repo" && printf 'refs/heads/feat/x %s refs/heads/feat/unread %040d\n' "$(head_of)" 0 | "$mentat_hooks/pre-push" origin "$tmp/unreadable.git") >"$STUB/out" 2>&1; rc=$?
check "when the refs of the repository pushed to cannot be read, every commit reachable from the push is scanned" '[ "$rc" != 0 ] && grep -qF "stub-rule in kept.txt" "$STUB/out"'
fetch_first="fetch the branches of the repository pushed to and push again"
check "when the refs of the repository pushed to cannot be read, the refusal keeps its advice" \
  'grep -qF "Remove it from the branch" "$STUB/out" && ! grep -qF "$fetch_first" "$STUB/out"'
# A remote that takes a push but whose refs the hook's ls-remote cannot read: its ext
# command refuses upload-pack (what ls-remote runs) and serves receive-pack.
cat >"$tmp/half-remote" <<'STUBEOF'
#!/usr/bin/env bash
[ "$1" != upload-pack ] || exit 1
exec git "$1" "$2"
STUBEOF
chmod +x "$tmp/half-remote"
half=$(printf 'ext::%s %%s %s' "$(printf '%s' "$tmp/half-remote" | sed -e 's/%/%%/g' -e 's/ /% /g')" "$(printf '%s' "$tmp/origin.git" | sed -e 's/%/%%/g' -e 's/ /% /g')")
reset; A push -q "$half" feat/x:refs/heads/feat/half; rc=$?
check "an ordinary git push whose ls-remote fails scans every commit reachable from the push" \
  '[ "$rc" != 0 ] && [ -z "$(remote_head feat/half)" ] && grep -qF "stub-rule in kept.txt" "$STUB/out" && no_leak'
reset; MENTAT_PUBLISH_PUSH=1 A push -q "$half" feat/x:refs/heads/feat/half; rc=$?
check "under mentat-git push, a push whose ls-remote fails is refused naming the read, without a scan" \
  '[ "$rc" != 0 ] && [ -z "$(remote_head feat/half)" ] && grep -qF "could not read the refs of the repository pushed to" "$STUB/out" &&
    grep -qF "mentat-git push does not scan the whole history instead" "$STUB/out" && [ ! -e "$STUB/calls" ]'
# A clone behind the repository pushed to, whose main moved on from history both share,
# holding a flagged diff or a flagged message: the hit may be in commits already there,
# so the refusal says to fetch first. behind <name> <diff|message>: $tmp/<name>.git, and
# its clone $tmp/<name> on feat/new, a clean commit on the old main.
behind() {
  local src=$tmp/$1-src
  git init -q "$src"
  if [ "$2" = diff ]; then
    printf 'token = stubmatchedtext\n' >"$src/old.txt"; git -C "$src" add -A; git -C "$src" commit -q -m old
  else
    git -C "$src" commit -q --allow-empty -F "$tmp/hit-msg"
  fi
  git init -q --bare "$tmp/$1.git"; git -C "$src" push -q "$tmp/$1.git" main
  git clone -q "$tmp/$1.git" "$tmp/$1"; git -C "$tmp/$1" remote set-url origin "$(ext "$tmp/$1.git")"
  git -C "$src" commit -q --allow-empty -m moved; git -C "$src" push -q "$tmp/$1.git" main
  git -C "$tmp/$1" checkout -q -b feat/new; printf 'new\n' >"$tmp/$1/new.txt"
  git -C "$tmp/$1" add -A; git -C "$tmp/$1" commit -q -m new
}
pushed() { git --git-dir="$tmp/$1.git" rev-parse -q --verify "refs/heads/$2" >/dev/null; } # pushed <name> <branch>
behind behind-diff diff; behind behind-msg message
in=$tmp/behind-diff; rm -rf "${STUB:?}"/*; A push -q origin feat/new; rc=$?
check "a clone behind the repository pushed to is refused for a diff hit in shared history, advising a fetch first" \
  '[ "$rc" != 0 ] && ! pushed behind-diff feat/new && grep -qF "stub-rule in old.txt" "$STUB/out" && grep -qF "$fetch_first" "$STUB/out" &&
    grep -qF "If the same hit is reported again, remove it from the branch" "$STUB/out" && ! grep -qF "Remove it from" "$STUB/out" && no_leak'
in=$tmp/behind-msg; rm -rf "${STUB:?}"/*; A push -q origin feat/new; rc=$?
check "a clone behind the repository pushed to is refused for a message hit in shared history, advising a fetch first" \
  '[ "$rc" != 0 ] && ! pushed behind-msg feat/new && grep -qF "stub-rule in commit messages" "$STUB/out" && grep -qF "$fetch_first" "$STUB/out" &&
    grep -qF "If the same hit is reported again, reword the commit or tag" "$STUB/out" && ! grep -qF "Reword the" "$STUB/out" && no_leak'
in=$tmp/behind-diff; git -C "$in" fetch -q origin; rm -rf "${STUB:?}"/*; A push -q origin feat/new; rc=$?
check "after a fetch from the repository pushed to, the same push goes through" '[ "$rc" = 0 ] && pushed behind-diff feat/new'
git -C "$in" checkout -q -b feat/hit; printf 'token = stubmatchedtext\n' >"$in/hit.txt"; git -C "$in" add -A; git -C "$in" commit -q -m hit
rm -rf "${STUB:?}"/*; A push -q origin feat/hit; rc=$?
check "a refusal with every advertised branch tip here keeps its advice" \
  '[ "$rc" != 0 ] && ! pushed behind-diff feat/hit && grep -qF "stub-rule in hit.txt" "$STUB/out" && grep -qF "Remove it from the branch" "$STUB/out" && ! grep -qF "$fetch_first" "$STUB/out"'
# A ref outside refs/heads, such as a pull request head, missing here does not count.
git -C "$tmp/behind-diff-src" commit -q --allow-empty -m pull
git -C "$tmp/behind-diff-src" push -q "$tmp/behind-diff.git" main:refs/pull/1/head
rm -rf "${STUB:?}"/*; A push -q origin feat/hit; rc=$?
check "a refusal with only a non-branch ref missing here keeps its advice" \
  '[ "$rc" != 0 ] && ! git -C "$in" cat-file -e "$(git --git-dir="$tmp/behind-diff.git" rev-parse refs/pull/1/head)" 2>/dev/null &&
    grep -qF "Remove it from the branch" "$STUB/out" && ! grep -qF "$fetch_first" "$STUB/out"'
in=$repo
reset; M push -q origin feat/x:main; rc=$?
check "the maintainer's git runs none of Mentat's hooks: a push to the default branch goes through" '[ "$rc" = 0 ] && [ "$(remote_head main)" = "$(head_of)" ]'
check "the pushes leave no temporary files" '[ -z "$(ls -A "$TMPDIR")" ]'
git --git-dir="$tmp/origin.git" update-ref refs/heads/main "$main"

# MENTAT_DIRECT_PUSH_REPOS: invented github.com repositories, served from $GH_FAKE/<owner>/<name>.git
# through a stand-in ssh (GIT_SSH) and a stand-in https helper (in a copy of git's exec path), so
# the hook sees real github.com push URLs. $GH_FAKE/no-upload makes both refuse upload-pack, what
# ls-remote runs, while still taking a push.
export GH_FAKE="$tmp/gh"
mkdir -p "$GH_FAKE/octo" "$tmp/exec"
cat >"$tmp/fake-ssh" <<'STUBEOF'
#!/usr/bin/env bash
args=("$@")
[ "${args[$# - 2]}" = git@github.com ] || exit 1
cmd=${args[$# - 1]}
verb=${cmd%% *} path=${cmd#* }
path=${path#\'} path=${path%\'} path=${path#/}
case $path in *.git) ;; *) path=$path.git ;; esac
[ "$verb" != git-upload-pack ] || [ ! -e "$GH_FAKE/no-upload" ] || exit 1
exec git "${verb#git-}" "$GH_FAKE/$path"
STUBEOF
for f in "$(git --exec-path)"/*; do ln -s "$f" "$tmp/exec/"; done
rm -f "$tmp/exec/git-remote-https"
cat >"$tmp/exec/git-remote-https" <<'STUBEOF'
#!/usr/bin/env bash
path=${2#https://github.com/}
case $path in *.git) ;; *) path=$path.git ;; esac
# GitHub matches owner and name ignoring case; the fixtures are lowercase, so look up the
# lowercased path, which also holds on a case-sensitive volume.
path=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
while IFS= read -r line; do
  case $line in
    capabilities) printf 'connect\n\n' ;;
    "connect "*)
      svc=${line#connect }
      [ "$svc" != git-upload-pack ] || [ ! -e "$GH_FAKE/no-upload" ] || exit 1
      printf '\n'
      exec git "${svc#git-}" "$GH_FAKE/$path" ;;
    *) exit 0 ;;
  esac
done
STUBEOF
chmod +x "$tmp/fake-ssh" "$tmp/exec/git-remote-https"
export GIT_SSH="$tmp/fake-ssh" GIT_SSH_VARIANT=simple
for r in notes other; do
  git init -q --bare -b main "$GH_FAKE/octo/$r.git"
  git -C "$repo" push -q "$GH_FAKE/octo/$r.git" "$main:refs/heads/main"
done
git init -q --bare -b main "$GH_FAKE/octo/empty.git"
git clone -q "$GH_FAKE/octo/notes.git" "$tmp/ghc"
git -C "$tmp/ghc" remote set-url origin git@github.com:octo/notes.git
git -C "$tmp/ghc" remote add sshurl ssh://git@github.com/octo/notes.git
git -C "$tmp/ghc" remote add other git@github.com:octo/other.git
git -C "$tmp/ghc" remote add empty git@github.com:octo/empty.git
git -C "$tmp/ghc" fetch -q other
printf '#!/bin/sh\ncat >/dev/null\n[ ! -e "$STUB/gh-own.exit" ]\n' >"$tmp/ghc/.git/hooks/pre-push"
chmod +x "$tmp/ghc/.git/hooks/pre-push"
in=$tmp/ghc
gh_head() { git --git-dir="$GH_FAKE/octo/$1.git" rev-parse -q --verify "refs/heads/${2:-main}" 2>/dev/null; } # gh_head <name> [<branch>]
gh_config() { mkdir -p "$HOME/.config/mentat" && printf '%s\n' "$1" >"$HOME/.config/mentat/config.json"; } # gh_config <JSON>
gh_commit() { git -C "$tmp/ghc" commit -q --allow-empty -m "$1"; } # gh_commit <message>: a clean commit on main here
gh_reset() { rm -rf "${STUB:?}"/* "$GH_FAKE/no-upload"; }
LISTED='{"MENTAT_DIRECT_PUSH_REPOS": ["Octo/Notes"]}'

gh_config "$LISTED"; gh_reset; gh_commit "listed scp"
A push -q origin main; rc=$?
check "direct push: a fast-forward of a listed repository's default branch (git@github.com:o/n.git, listed in another case) goes through" '[ "$rc" = 0 ] && [ "$(gh_head notes)" = "$(head_of)" ] && [ -s "$STUB/calls" ]'
gh_reset; gh_commit "listed ssh url"
A push -q sshurl main; rc=$?
check "direct push: a fast-forward to a listed repository through ssh://git@github.com/o/n.git goes through" '[ "$rc" = 0 ] && [ "$(gh_head notes)" = "$(head_of)" ]'
gh_reset; gh_commit "listed https"
GIT_EXEC_PATH="$tmp/exec" A push -q https://github.com/OCTO/notes HEAD:main; rc=$?
check "direct push: a fast-forward to a listed repository through https://github.com/o/n goes through" '[ "$rc" = 0 ] && [ "$(gh_head notes)" = "$(head_of)" ]'
# A list near the file's size limit, the listed repository first: matching it must still read the whole list.
gh_config "$(jq -cn '{MENTAT_DIRECT_PUSH_REPOS: (["octo/notes"] + [range(4400) | "octo/i\(.)"])}')"; gh_reset; gh_commit "early match in a long list"
A push -q origin main; rc=$?
check "direct push: a listed repository first in a list longer than a pipe buffer goes through" '[ "$rc" = 0 ] && [ "$(gh_head notes)" = "$(head_of)" ] && [ "$(wc -c <"$HOME/.config/mentat/config.json")" -gt 32768 ]'
gh_config "$LISTED"
gh_reset; git -C "$tmp/ghc" checkout -q -b other-main other/main; gh_commit "unlisted"; other_main=$(gh_head other)
A push -q other other-main:main; rc=$?
check "direct push: a push to the default branch of an unlisted repository is refused as before" '[ "$rc" != 0 ] && [ "$(gh_head other)" = "$other_main" ] && grep -q "default branch (main)" "$STUB/out"'
git -C "$tmp/ghc" checkout -q main
gh_reset; gh_commit "pending"; notes_main=$(gh_head notes)
for bad in '{"MENTAT_DIRECT_PUSH_REPOS": "octo/notes"}' '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "not a repo"]}' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"], "MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"]}' '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"]' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "octo-/notes"]}' '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "octo--x/notes"]}' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "octo/.."]}' '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "octo/."]}' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "abcdefghij-abcdefghij-abcdefghij-abcdefg/notes"]}' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"], "MENTAT_PRIVATE_WORDS": "invented"}' \
  '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"], "MENTAT_NOT_A_SETTING": true}'; do
  gh_config "$bad"; gh_reset
  A push -q origin main; rc=$?
  check "direct push: with a settings file that cannot be used ($bad), a push to a listed default branch is refused, naming the setting" \
    '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out" && grep -q "MENTAT_DIRECT_PUSH_REPOS could not be read" "$STUB/out"'
done
# Another key of the file that cannot be used makes the whole file unusable, as reviews and mentat check read it.
gh_config '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"], "MENTAT_PRIVATE_WORDS": "invented"}'; gh_reset
A push -q origin main; rc=$?
check "direct push: a listed repository with another key of the file invalid is refused, naming that key" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "MENTAT_DIRECT_PUSH_REPOS could not be read (MENTAT_PRIVATE_WORDS in ~/.config/mentat/config.json is not an array of strings" "$STUB/out"'
gh_config '{"MENTAT_DIRECT_PUSH_REPOS": []}'; gh_reset
A push -q origin main; rc=$?
check "direct push: with an empty list, a push to the default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out"'
rm -f "$HOME/.config/mentat/config.json"; gh_reset
A push -q origin main; rc=$?
check "direct push: with no settings file, a push to the default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out"'
# A jq that fails, first on PATH, stands in for a missing one: the list cannot be read.
gh_config "$LISTED"; gh_reset; mkdir -p "$tmp/brokenjq"; printf '#!/bin/sh\nexit 127\n' >"$tmp/brokenjq/jq"; chmod +x "$tmp/brokenjq/jq"
PATH="$tmp/brokenjq:$PATH" A push -q origin main; rc=$?
check "direct push: without a working jq, a push to a listed default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "MENTAT_DIRECT_PUSH_REPOS could not be read" "$STUB/out"'
gh_reset; MENTAT_PUBLISH_PUSH=1 A push -q origin main; rc=$?
check "direct push: under mentat-git push, a push to a listed default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out"'
# A likely secret, a deletion, a rewrite, a tip this clone lacks, an unconfirmed default branch,
# a first push and the repository's own hook still refuse.
git -C "$tmp/ghc" reset -q --hard "$notes_main"
gh_reset; printf 'token = stubmatchedtext\n' >"$tmp/ghc/notes leak.txt"; git -C "$tmp/ghc" add -A; git -C "$tmp/ghc" commit -q -m leak
A push -q origin main; rc=$?
check "direct push: a likely secret pushed to a listed default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -qF "stub-rule in notes leak.txt" "$STUB/out" && no_leak'
git -C "$tmp/ghc" reset -q --hard "$notes_main"
gh_reset; git -C "$tmp/ghc" commit -q --allow-empty -F "$tmp/hit-msg"
A push -q origin main; rc=$?
check "direct push: a likely secret in a message pushed to a listed default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -qF "stub-rule in commit messages" "$STUB/out"'
git -C "$tmp/ghc" reset -q --hard "$notes_main"
gh_reset; A push -q origin --delete main; rc=$?
check "direct push: deleting a listed repository's default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "never delete the default branch" "$STUB/out"'
gh_reset; rewrite_notes=$(git -C "$tmp/ghc" commit-tree "$(git -C "$tmp/ghc" hash-object -t tree /dev/null)" -m rewrite)
A push -q --force origin "$rewrite_notes:refs/heads/main"; rc=$?
check "direct push: a force push that rewrites a listed default branch is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out"'
# The repository moved on with a commit this clone lacks: even a forced push is refused.
git -C "$repo" fetch -q "$GH_FAKE/octo/notes.git" main
git -C "$repo" push -q "$GH_FAKE/octo/notes.git" "$(git -C "$repo" commit-tree "$(git -C "$repo" rev-parse "$notes_main^{tree}")" -p "$notes_main" -m elsewhere):refs/heads/main"
moved=$(gh_head notes); gh_reset; gh_commit "behind"
A push -q --force origin main; rc=$?
check "direct push: a push over a listed default branch tip this clone lacks is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$moved" ] && grep -q "default branch (main)" "$STUB/out"'
git --git-dir="$GH_FAKE/octo/notes.git" update-ref refs/heads/main "$notes_main"; git -C "$tmp/ghc" reset -q --hard "$notes_main"
gh_reset; gh_commit "unconfirmed"; touch "$GH_FAKE/no-upload"
A push -q origin main; rc=$?
check "direct push: when ls-remote cannot confirm the default branch, a push to a listed repository's main is refused" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && grep -q "default branch (main)" "$STUB/out"'
gh_reset; gh_config '{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes", "octo/empty"]}'
A push -q empty main; rc=$?
check "direct push: the first push to a listed repository with no branches is refused" '[ "$rc" != 0 ] && [ -z "$(git --git-dir="$GH_FAKE/octo/empty.git" for-each-ref)" ] && grep -q "has no branches yet" "$STUB/out"'
gh_reset; touch "$STUB/gh-own.exit"
A push -q origin main; rc=$?
check "direct push: the repository's own pre-push hook still refuses a listed push" '[ "$rc" != 0 ] && [ "$(gh_head notes)" = "$notes_main" ] && [ -s "$STUB/calls" ]'
gh_reset
A push -q origin main; rc=$?
check "direct push: after those refusals, the same fast-forward goes through" '[ "$rc" = 0 ] && [ "$(gh_head notes)" = "$(head_of)" ]'
rm -f "$HOME/.config/mentat/config.json"; unset GIT_SSH GIT_SSH_VARIANT GH_FAKE
in=$repo

# The repository's own hooks. Each records its arguments, its stdin and MENTAT_OWN_HOOK
# in $STUB/<label>.args, .stdin and .env, and exits with $STUB/<label>.exit, else 0.
own() { # own <file> <label>
  mkdir -p "$(dirname "$1")"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do printf "[%%s]" "$a"; done >"$STUB/%s.args"\ncat >"$STUB/%s.stdin"\nprintf "%%s" "${MENTAT_OWN_HOOK:-}" >"$STUB/%s.env"\nexit "$(cat "$STUB/%s.exit" 2>/dev/null || echo 0)"\n' "$2" "$2" "$2" "$2" >"$1"
  chmod +x "$1"
}
own "$repo/.git/hooks/pre-commit" gitdir-commit
own "$repo/.git/hooks/pre-push" gitdir-push

reset; stage_clean chained; h=$(head_of)
A commit -q -m "add chained"; rc=$?
check "after its checks pass, Mentat's pre-commit hook runs the repository's own hook in .git/hooks" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -e "$STUB/gitdir-commit.args" ] && [ -s "$STUB/calls" ]'
check "the repository's own hook runs with MENTAT_OWN_HOOK naming that hook and repository" '[ "$(cat "$STUB/gitdir-commit.env")" = "pre-commit $(cd "$repo/.git" && pwd -P)" ]'
reset; stage_clean refused; echo 1 >"$STUB/gitdir-commit.exit"; h=$(head_of)
A commit -q -m "add refused"; rc=$?
check "the own pre-commit hook's refusal refuses the commit" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ]'
reset; stage_hit; h=$(head_of)
A commit -q -m "add file"; rc=$?
check "the own pre-commit hook does not run when Mentat's hook refuses" '[ "$rc" != 0 ] && [ ! -e "$STUB/gitdir-commit.args" ]'
reset; stage_clean ownonly; h=$(head_of)
M commit -q -m "maintainer, own hook only"; rc=$?
check "the maintainer's git runs the repository's own pre-commit hook alone" '[ "$rc" = 0 ] && [ -e "$STUB/gitdir-commit.args" ] && [ ! -e "$STUB/calls" ] && [ -z "$(cat "$STUB/gitdir-commit.env")" ]'
# An exported CDPATH does not hide the repository's own hook, which still gets it.
cp -p "$repo/.git/hooks/pre-commit" "$tmp/pre-commit.keep"
printf '#!/bin/sh\nprintf "%%s" "${CDPATH-unset}" >"$STUB/own-cdpath"\n' >"$repo/.git/hooks/pre-commit"
reset; stage_clean cdpath; h=$(head_of)
(export CDPATH=.; A commit -q -m "with CDPATH"); rc=$?
check "with CDPATH=. exported, the repository's own pre-commit hook runs and still sees CDPATH" \
  '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ "$(cat "$STUB/own-cdpath" 2>/dev/null)" = . ]'
mv "$tmp/pre-commit.keep" "$repo/.git/hooks/pre-commit"

# What the own pre-push hook gets through Mentat's hook is what git hands it directly.
reset; A commit -q --allow-empty -m "to push"
M push -q --dry-run origin feat/x:feat/through feat/x:feat/through2; rc_direct=$?
direct_args=$(cat "$STUB/gitdir-push.args"); direct_stdin=$(cat "$STUB/gitdir-push.stdin")
reset; A push -q origin feat/x:feat/through feat/x:feat/through2; rc=$?
check "the own pre-push hook gets the same arguments through Mentat's hook" '[ "$rc_direct" = 0 ] && [ "$rc" = 0 ] && [ -n "$direct_args" ] && [ "$(cat "$STUB/gitdir-push.args")" = "$direct_args" ]'
check "the own pre-push hook gets the same ref lines through Mentat's hook" '[ -n "$direct_stdin" ] && [ "$(cat "$STUB/gitdir-push.stdin")" = "$direct_stdin" ] && [ "$(printf "%s\n" "$direct_stdin" | wc -l | tr -d " ")" = 2 ]'
check "Mentat's hook scanned before the own pre-push hook ran" '[ -s "$STUB/calls" ] && [ "$(remote_head feat/through)" = "$(head_of)" ]'
reset; echo 3 >"$STUB/gitdir-push.exit"; A commit -q --allow-empty -m "refused push"
A push -q origin feat/x:feat/refused; rc=$?
check "the own pre-push hook's refusal refuses the push" '[ "$rc" != 0 ] && [ -z "$(remote_head feat/refused)" ]'
reset; A push -q origin feat/x:main; rc=$?
check "the own pre-push hook does not run when Mentat's hook refuses" '[ "$rc" != 0 ] && [ ! -e "$STUB/gitdir-push.args" ]'
chmod -x "$repo/.git/hooks/pre-push"
reset; A push -q origin feat/x:feat/notexec; rc=$?
check "an own hook that is not executable is skipped, as git skips it" '[ "$rc" = 0 ] && [ ! -e "$STUB/gitdir-push.args" ] && [ "$(remote_head feat/notexec)" = "$(head_of)" ]'
chmod +x "$repo/.git/hooks/pre-push"

# A linked worktree uses the hooks in the main git directory.
git -C "$repo" worktree add -q -b feat/wt "$tmp/wt"
in="$tmp/wt"
reset; stage_clean worktree
A commit -q -m "in a worktree"; rc=$?
check "in a linked worktree, the own hook in the main .git/hooks runs" '[ "$rc" = 0 ] && [ -e "$STUB/gitdir-commit.args" ] && [ -s "$STUB/calls" ]'
reset; A push -q origin feat/wt; rc=$?
check "in a linked worktree, a push runs the own pre-push hook" '[ "$rc" = 0 ] && [ -e "$STUB/gitdir-push.args" ]'
in=$repo

# The chain-only hooks: one for every other client-side hook git runs from
# core.hooksPath, each running only the repository's own hook of its name.
chain="applypatch-msg pre-applypatch post-applypatch pre-merge-commit prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge post-rewrite pre-auto-gc sendemail-validate push-to-checkout"
# shellcheck disable=SC2086 # $chain is a list of words.
want_hooks=$(printf '%s\n' pre-commit pre-push $chain | sort | tr '\n' ' ')
check "Mentat's hooks folder holds pre-commit, pre-push and the chain-only hooks, nothing else" '[ "$(ls "$mentat_hooks" | sort | tr "\n" " ")" = "$want_hooks" ]'
printf 'line one\nline two\n' >"$tmp/chain-stdin"
for name in $chain; do
  own "$repo/.git/hooks/$name" "chain-$name"
  rm -rf "${STUB:?}"/*; echo 5 >"$STUB/chain-$name.exit"
  (cd "$repo" && "$mentat_hooks/$name" "first arg" second <"$tmp/chain-stdin") >"$STUB/out" 2>&1; rc=$?
  check "Mentat's $name hook runs the repository's own hook with its arguments, stdin and exit status" \
    '[ "$rc" = 5 ] && [ "$(cat "$STUB/chain-$name.args")" = "[first arg][second]" ] && cmp -s "$STUB/chain-$name.stdin" "$tmp/chain-stdin"'
  rm "$repo/.git/hooks/$name"
done
own "$repo/.git/hooks/commit-msg" own-commit-msg
own "$repo/.git/hooks/post-checkout" own-post-checkout
reset; stage_clean msg; echo 1 >"$STUB/own-commit-msg.exit"; h=$(head_of)
A commit -q -m "refused by commit-msg"; rc=$?
check "a repository commit-msg hook that refuses still refuses an agent's commit" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ] && [ "$(cat "$STUB/own-commit-msg.args")" = "[.git/COMMIT_EDITMSG]" ] && [ -s "$STUB/calls" ]'
reset; stage_clean msg2; h=$(head_of)
A commit -q -m "passed by commit-msg"; rc=$?
check "a repository commit-msg hook that passes lets an agent's commit through" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -e "$STUB/own-commit-msg.args" ]'
reset; A checkout -q -b feat/pc; rc=$?
check "a repository post-checkout hook still runs for an agent's checkout, with git's arguments" \
  '[ "$rc" = 0 ] && grep -qE "^\[[0-9a-f]{40}\]\[[0-9a-f]{40}\]\[1\]$" "$STUB/own-post-checkout.args"'
git -C "$repo" checkout -q feat/x
rm "$repo/.git/hooks/commit-msg" "$repo/.git/hooks/post-checkout"

# One hook may run another: a repository pre-merge-commit that runs git hook run
# pre-commit still gets the repository's own pre-commit, refusal included.
printf '#!/bin/sh\nexec git hook run pre-commit\n' >"$repo/.git/hooks/pre-merge-commit"
chmod +x "$repo/.git/hooks/pre-merge-commit"
g checkout -q -b feat/d2 feat/x; g commit -q --allow-empty -m d2
g checkout -q -b feat/d1 feat/x; g commit -q --allow-empty -m d1
reset; h=$(head_of)
A merge --no-ff -q -m "merge d2" feat/d2; rc=$?
check "a repository hook that runs another hook still gets the repository's own hook of that name" \
  '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -e "$STUB/gitdir-commit.args" ] && grep -q "^pre-merge-commit " "$STUB/gitdir-commit.env" && grep -q "^pre-commit " "$STUB/gitdir-commit.env"'
g reset -q --hard "$h"
reset; echo 1 >"$STUB/gitdir-commit.exit"
A merge --no-ff -q -m "merge d2" feat/d2; rc=$?
check "that delegated own hook's refusal refuses the merge" '[ "$rc" != 0 ] && [ "$(head_of)" = "$h" ]'
g merge --abort; g checkout -q feat/x
rm "$repo/.git/hooks/pre-merge-commit" "$STUB/gitdir-commit.exit"

# Hooks that run git: a repository pre-commit that runs git checkout -- . and a
# post-commit that pushes a branch still get the repository's own post-checkout and pre-push.
cp -p "$repo/.git/hooks/pre-commit" "$tmp/pre-commit.keep"
printf '#!/bin/sh\ngit checkout -- . || exit 1\nexec "%s" "$@"\n' "$tmp/pre-commit.keep" >"$repo/.git/hooks/pre-commit"
printf '#!/bin/sh\ngit push -q origin HEAD:refs/heads/feat/from-post-commit\n' >"$repo/.git/hooks/post-commit"
chmod +x "$repo/.git/hooks/pre-commit" "$repo/.git/hooks/post-commit"
own "$repo/.git/hooks/post-checkout" nested-post-checkout
reset; stage_clean nested; h=$(head_of)
A commit -q -m "hooks that run git"; rc=$?
check "a repository pre-commit that runs git checkout still gets the repository's own post-checkout" \
  '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ "$(cat "$STUB/nested-post-checkout.args" 2>/dev/null)" = "[$h][$h][0]" ]'
check "a repository post-commit that pushes still gets Mentat's checks and the repository's own pre-push" \
  '[ "$(remote_head feat/from-post-commit)" = "$(head_of)" ] && [ -e "$STUB/gitdir-push.args" ] && [ -s "$STUB/calls" ]'
mv "$tmp/pre-commit.keep" "$repo/.git/hooks/pre-commit"; rm "$repo/.git/hooks/post-commit" "$repo/.git/hooks/post-checkout"

# A repository with its own local core.hooksPath, relative and absolute. Its hooks run,
# and those in .git/hooks do not.
own "$repo/.githooks/pre-commit" local-commit
own "$repo/.githooks/pre-push" local-push
git -C "$repo" add .githooks; git -C "$repo" commit -q -m "own hooks"
n=0
for hp in .githooks "$repo/.githooks"; do
  n=$((n + 1))
  git -C "$repo" config core.hooksPath "$hp"
  reset; stage_clean "local$n"
  A commit -q -m "local hook path"; rc=$?
  check "with core.hooksPath $hp, its own pre-commit hook runs after Mentat's hook, not .git/hooks'" \
    '[ "$rc" = 0 ] && [ -e "$STUB/local-commit.args" ] && [ ! -e "$STUB/gitdir-commit.args" ] && [ -s "$STUB/calls" ]'
  reset; A push -q origin feat/x:feat/local; rc=$?
  check "with core.hooksPath $hp, its own pre-push hook runs after Mentat's hook" \
    '[ "$rc" = 0 ] && [ -e "$STUB/local-push.args" ] && [ ! -e "$STUB/gitdir-push.args" ] && [ -s "$STUB/calls" ]'
  reset; A push -q origin feat/x:main; rc=$?
  check "with core.hooksPath $hp, Mentat's hook still refuses the default branch" '[ "$rc" != 0 ] && [ "$(remote_head main)" = "$main" ] && [ ! -e "$STUB/local-push.args" ]'
  reset; stage_clean "maint$n"; M commit -q -m "maintainer, local hook path"; rc=$?
  check "with core.hooksPath $hp, the maintainer's git runs its own hook alone" '[ "$rc" = 0 ] && [ -e "$STUB/local-commit.args" ] && [ ! -e "$STUB/calls" ]'
done
git -C "$repo" config --unset core.hooksPath
# A local core.hooksPath set through an included file counts too.
printf '[core]\n\thooksPath = .githooks\n' >"$repo/.git/hooks.cfg"
git -C "$repo" config include.path hooks.cfg
reset; stage_clean included
A commit -q -m "included hook path"; rc=$?
check "a core.hooksPath from an included config file names the repository's own hooks" \
  '[ "$rc" = 0 ] && [ -e "$STUB/local-commit.args" ] && [ ! -e "$STUB/gitdir-commit.args" ]'
git -C "$repo" config --unset include.path
# With extensions.worktreeConfig on, a linked worktree's core.hooksPath in its
# config.worktree names its own hooks.
git -C "$repo" config extensions.worktreeConfig true
git -C "$repo" worktree add -q "$tmp/wt" -b feat/wt feat/x
git -C "$tmp/wt" config --worktree core.hooksPath "$tmp/wt-hooks"
own "$tmp/wt-hooks/pre-commit" wt-commit
reset; printf 'wt\n' >"$tmp/wt/wt.txt"; git -C "$tmp/wt" add wt.txt
in=$tmp/wt; A commit -q -m "worktree hook path"; rc=$?; in=$repo
check "a linked worktree's core.hooksPath in config.worktree names its own hooks" \
  '[ "$rc" = 0 ] && [ -e "$STUB/wt-commit.args" ] && [ ! -e "$STUB/gitdir-commit.args" ]'
git -C "$repo" worktree remove --force "$tmp/wt"; git -C "$repo" config --unset extensions.worktreeConfig

# No recursion: a local core.hooksPath naming Mentat's hooks, or an own hook that runs
# one of them, runs Mentat's checks and ends. A loop is stopped after 20 seconds.
bounded() { # bounded <command...>: runs it in its own process group, killing the group after 20 seconds; prints its exit status
  set -m
  "$@" &
  local pid=$! sleeper rc
  set +m
  (sleep 20; kill -TERM -- "-$pid" 2>/dev/null) >/dev/null 2>&1 &
  sleeper=$!
  wait "$pid"; rc=$?
  kill "$sleeper" 2>/dev/null
  echo "$rc"
}
git -C "$repo" config core.hooksPath "$mentat_hooks"
reset; stage_clean loop1; h=$(head_of)
rc=$(bounded A commit -q -m "Mentat's hooks as own hook path")
check "a local core.hooksPath naming Mentat's hooks commits once, scanned, with no loop" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -s "$STUB/calls" ]'
reset; rc=$(bounded A push -q origin feat/x:feat/loop)
check "a local core.hooksPath naming Mentat's hooks pushes, with no loop" '[ "$rc" = 0 ] && [ "$(remote_head feat/loop)" = "$(head_of)" ]'
reset; rc=$(bounded A push -q origin feat/x:main)
check "a local core.hooksPath naming Mentat's hooks still refuses the default branch" '[ "$rc" != 0 ] && [ "$rc" != 143 ] && [ "$(remote_head main)" = "$main" ] && grep -q "default branch (main)" "$STUB/out"'
git -C "$repo" config --unset core.hooksPath
printf '#!/bin/sh\nexec "%s/pre-commit" "$@"\n' "$mentat_hooks" >"$repo/.git/hooks/pre-commit"
reset; stage_clean loop2; h=$(head_of)
rc=$(bounded A commit -q -m "own hook runs Mentat's hook")
check "an own hook that runs Mentat's hook commits, with no loop" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -s "$STUB/calls" ]'
reset; stage_clean loop3; h=$(head_of)
rc=$(bounded M commit -q -m "maintainer, own hook runs Mentat's hook")
check "for the maintainer, an own hook that runs Mentat's hook commits, scanned, with no loop" '[ "$rc" = 0 ] && [ "$(head_of)" != "$h" ] && [ -s "$STUB/calls" ]'
reset; stage_hit; h=$(head_of)
rc=$(bounded M commit -q -m "maintainer, own hook runs Mentat's hook")
check "for the maintainer, an own hook that runs Mentat's hook still refuses a staged secret" '[ "$rc" != 0 ] && [ "$rc" != 143 ] && [ "$(head_of)" = "$h" ] && grep -qF "stub-rule in file two.txt" "$STUB/out"'

# Without own-hook.sh beside them, Mentat's hooks refuse after their checks.
cp -Rp "$root/git-hooks" "$tmp/partial"; rm "$tmp/partial/own-hook.sh"
reset; stage_clean partial; h=$(head_of)
(cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$tmp/partial/hooks" git commit -q -m partial) >"$STUB/out" 2>&1; rc=$?
check "a missing own-hook.sh refuses the commit and says so" '[ "$rc" = 1 ] && [ "$(head_of)" = "$h" ] && grep -q "own-hook.sh could not be loaded" "$STUB/out"'
reset; (cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$tmp/partial/hooks" git push -q origin feat/x:feat/partial) >"$STUB/out" 2>&1; rc=$?
check "a missing own-hook.sh refuses the push and says so" '[ "$rc" != 0 ] && [ -z "$(remote_head feat/partial)" ] && grep -q "own-hook.sh could not be loaded" "$STUB/out"'

# git init runs under Mentat's hooks: plain, bare and in place.
A init -q "$tmp/new-plain"; rc=$?
check "git init of a new repository works under Mentat's hooks" '[ "$rc" = 0 ] && git -C "$tmp/new-plain" rev-parse --git-dir >/dev/null 2>&1'
A init -q --bare "$tmp/new-bare.git"; rc=$?
check "git init --bare works under Mentat's hooks" '[ "$rc" = 0 ] && [ "$(git --git-dir="$tmp/new-bare.git" rev-parse --is-bare-repository)" = true ]'
mkdir "$tmp/new-inplace"
(cd "$tmp/new-inplace" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$mentat_hooks" git init -q) >"$STUB/out" 2>&1; rc=$?
check "git init in place works under Mentat's hooks" '[ "$rc" = 0 ] && [ -d "$tmp/new-inplace/.git" ]'
# Where git cannot tell the repository yet, as while git init creates it, GIT_DIR names it.
mkdir -p "$tmp/half/hooks" "$tmp/elsewhere"
own "$tmp/half/hooks/post-commit" half
rm -rf "${STUB:?}"/*; (cd "$tmp/elsewhere" && GIT_DIR="$tmp/half" "$mentat_hooks/post-commit" one) </dev/null >"$STUB/out" 2>&1; rc=$?
check "with no repository git can read, Mentat's hook runs the own hook in GIT_DIR/hooks" '[ "$rc" = 0 ] && [ "$(cat "$STUB/half.args" 2>/dev/null)" = "[one]" ]'

# The session-start check of the installed copy.
inst="$tmp/installed"
cp -Rp "$root/git-hooks" "$inst"
start() { MENTAT_GIT_HOOKS_DIR=$inst "$root/hooks/session-start" >"$STUB/start" 2>&1; }
# problem_is <counts>: the output is one problem line of counts, with no folder or file
# name, a blank line, then rules.md.
problem_is() {
  [ "$rc" = 0 ] && [ "$(head -n 1 "$STUB/start")" = "Mentat PROBLEM: the git hooks agents' git uses have problems ($1), so agents' commits and pushes may be refused or unchecked. Tell the maintainer before anything else, and run mentat check." ] &&
    tail -n +3 "$STUB/start" | cmp -s - "$root/rules.md"
}
rm -rf "${STUB:?}"/*; start; rc=$?
check "session start: an installed and current copy prints rules.md alone" '[ "$rc" = 0 ] && cmp -s "$STUB/start" "$root/rules.md"'
alone() { [ "$rc" = 0 ] && cmp -s "$STUB/start" "$root/rules.md"; }
"$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: with the git hooks not in use, it prints rules.md alone" 'alone'
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=x "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: GIT_CONFIG_* entries that name no core.hooksPath are not a use of the git hooks" 'alone'
PATH="$tmp/nogitleaks:/usr/bin:/bin" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: with the git hooks not in use, a missing gitleaks prints nothing extra" 'alone'
# Two entries naming two copies: the current one first, then one with a changed hook.
cp -Rp "$root/git-hooks" "$tmp/changed copy" && printf '# changed\n' >>"$tmp/changed copy/hooks/pre-push"
GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$inst/hooks" GIT_CONFIG_KEY_1=user.name GIT_CONFIG_VALUE_1=x \
  GIT_CONFIG_KEY_2=Core.HooksPath GIT_CONFIG_VALUE_2="$tmp/changed copy/hooks/" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
rm -rf "$tmp/changed copy"
check "session start: the last core.hooksPath entry in GIT_CONFIG_*, matched ignoring case, is the copy compared" 'problem_is "1 changed"'
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$tmp/nowhere/hooks" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: a core.hooksPath entry naming a missing folder is something else's, so rules.md prints alone" 'alone'
mkdir -p "$tmp/other tool/hooks" && printf '#!/bin/sh\nexit 1\n' >"$tmp/other tool/hooks/pre-commit" && chmod +x "$tmp/other tool/hooks/pre-commit"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$tmp/other tool/hooks" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: a core.hooksPath entry naming a folder without own-hook.sh is not compared, so rules.md prints alone" 'alone'
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$inst/hooks" PATH="$tmp/nogitleaks:/usr/bin:/bin" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: with the git hooks in use, a missing gitleaks prints a problem line, then rules.md" 'problem_is "not installed: gitleaks"'
for f in scan own-hook.sh hooks/pre-commit hooks/pre-push hooks/commit-msg hooks/post-checkout; do
  mv "$inst/$f" "$tmp/away"; start; rc=$?; mv "$tmp/away" "$inst/$f"
  if [ "$f" = own-hook.sh ]; then
    check "session start: a folder missing own-hook.sh is not a copy of the git hooks, so rules.md prints alone" 'alone'
  else
    check "session start: a missing $f prints a problem line counting it, then rules.md" 'problem_is "1 missing or not executable"'
  fi
  cp -p "$inst/$f" "$tmp/keep"; printf '# changed\n' >>"$inst/$f"; start; rc=$?; mv "$tmp/keep" "$inst/$f"
  check "session start: a changed $f prints a problem line counting it, then rules.md" 'problem_is "1 changed"'
done
chmod -x "$inst/hooks/pre-push"; start; rc=$?; chmod +x "$inst/hooks/pre-push"
check "session start: a hook that is not executable is a problem" 'problem_is "1 missing or not executable"'
mv "$inst/scan" "$tmp/away"; rm "$inst/hooks/commit-msg"; printf '# changed\n' >>"$inst/hooks/pre-push"
MENTAT_GIT_HOOKS_DIR=$inst PATH="$tmp/nogitleaks:/usr/bin:/bin" "$root/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: several problems print one line of counts" 'problem_is "2 missing or not executable, 1 changed, not installed: gitleaks"'
mv "$tmp/away" "$inst/scan"
rm -rf "$inst"; start; rc=$?
check "session start: a missing folder is not a copy of the git hooks, so rules.md prints alone" 'alone'
# A plugin copy without lib/git-hooks.sh still prints the rules, after a problem line.
mkdir -p "$tmp/plugin/hooks"
cp "$root/hooks/session-start" "$tmp/plugin/hooks/"; cp "$root/rules.md" "$tmp/plugin/"
"$tmp/plugin/hooks/session-start" >"$STUB/start" 2>&1; rc=$?
check "session start: a check that cannot run says so, then prints rules.md" \
  '[ "$rc" = 0 ] && [ "$(head -n 1 "$STUB/start")" = "Mentat PROBLEM: the installed git hooks could not be checked. Tell the maintainer before anything else, and run mentat check." ] && tail -n +3 "$STUB/start" | cmp -s - "$root/rules.md"'

# Use the original PATH and a fresh repository to exercise real default rules.
# Build an invented GitHub PAT at runtime so the source stays clean.
if ! live_gitleaks=$(PATH="$live_path" type -P gitleaks); then
  if [ "${CI+x}" = x ]; then
    printf 'FAIL: git-hooks live gitleaks check: real gitleaks is not on PATH\n'
    failures=$((failures + 1))
  else
    printf 'SKIP: git-hooks live gitleaks check: real gitleaks is not on PATH\n'
  fi
else
  unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
  case "$live_gitleaks" in
    /*) ;;
    *) live_dir=$(cd "$(dirname "$live_gitleaks")" && pwd -P) || exit 1
       live_path="$live_dir:$live_path" ;;
  esac
  live_tok="gh"
  live_tok="${live_tok}p_"
  for _p in 9kQ7 mX2v R4L8 nT5p W3zB 6yH9 jC2f D8M4 sV7q; do
    live_tok="${live_tok}${_p}"
  done
  live_repo="$tmp/live repo"
  git init -q "$live_repo" && git -C "$live_repo" commit -q --allow-empty -m "init" || exit 1
  in=$live_repo
  live_h=$(head_of) || exit 1

  rm -f "$STUB/calls" || exit 1
  printf 'line one\nval = %s\n' "$live_tok" >"$live_repo/live hit.txt" &&
    git -C "$live_repo" add "live hit.txt" || exit 1
  PATH="$live_path" A commit -q -m "add live secret"; rc=$?
  check "live gitleaks: pre-commit refuses a staged invented secret, naming the file and never printing the secret" \
    '[ "$rc" != 0 ] && [ ! -e "$STUB/calls" ] && [ "$(head_of)" = "$live_h" ] && grep -q "commit refused" "$STUB/out" && grep -Fxq "github-pat in live hit.txt" "$STUB/out" && ! grep -qF -- "$live_tok" "$STUB/out"'

  rm -f "$STUB/calls" || exit 1
  git -C "$live_repo" reset -q --hard "$live_h" &&
    printf 'plain non-empty content\n' >"$live_repo/live clean.txt" &&
    git -C "$live_repo" add "live clean.txt" || exit 1
  PATH="$live_path" A commit -q -m "add live clean"; rc=$?
  check "live gitleaks: pre-commit passes a non-empty clean staged file" \
    '[ "$rc" = 0 ] && [ ! -e "$STUB/calls" ] && [ "$(git -C "$live_repo" show "HEAD:live clean.txt")" = "plain non-empty content" ]'

  live_scan() (
    cd "$live_repo" || exit 2
    PATH="$live_path" "$root/git-hooks/scan" --text "commit messages"
  )
  # The repository's .gitleaksignore, committed first and holding the finding's stdin
  # fingerprint for every line of the staged diff, hides it from an ordinary scan.
  rm -f "$STUB/calls" || exit 1
  git -C "$live_repo" reset -q --hard "$live_h" || exit 1
  for ((i = 1; i <= 60; i++)); do printf ':github-pat:%s\n' "$i"; done >"$live_repo/.gitleaksignore" &&
    git -C "$live_repo" add .gitleaksignore && git -C "$live_repo" commit -q -m ignore &&
    printf 'line one\nval = %s\n' "$live_tok" >"$live_repo/live hit.txt" &&
    git -C "$live_repo" add "live hit.txt" || exit 1
  PATH="$live_path" A commit -q -m "add ignored live secret"; rc=$?
  check "live gitleaks: pre-commit honors the repository's .gitleaksignore" \
    '[ "$rc" = 0 ] && [ ! -e "$STUB/calls" ] && git -C "$live_repo" cat-file -e "HEAD:live hit.txt"'
  git -C "$live_repo" reset -q --hard "$live_h" || exit 1

  rm -f "$STUB/calls" || exit 1
  printf 'subject\n\nval = %s\n' "$live_tok" | live_scan >"$STUB/out" 2>&1; rc=$?
  check "live gitleaks: scan --text refuses an invented secret, naming the label and never printing the secret" \
    '[ "$rc" = 1 ] && [ ! -e "$STUB/calls" ] && grep -Fxq "github-pat in commit messages" "$STUB/out" && ! grep -qF -- "$live_tok" "$STUB/out"'

  rm -f "$STUB/calls" || exit 1
  printf 'subject\n\nplain clean message\n' | live_scan >"$STUB/out" 2>&1; rc=$?
  check "live gitleaks: scan --text passes clean text" \
    '[ "$rc" = 0 ] && [ ! -e "$STUB/calls" ] && [ ! -s "$STUB/out" ]'
fi

[ "$failures" -eq 0 ]
