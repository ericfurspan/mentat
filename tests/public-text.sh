#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for the mentat-public-text module's PreToolUse hook, with a temporary
# home, a stub word list in its settings file and a stub gh that must never be called. Prints PASS/FAIL per
# case; exits 1 on any FAIL.
set -uo pipefail

root_dir="$(cd "$(dirname "$0")/.." && pwd)"
module="$root_dir/plugins/mentat-public-text"
hook="$module/hooks/public-text"
failures=0
check() { if eval "$2"; then printf 'PASS: public-text %s\n' "$1"; else printf 'FAIL: public-text %s\n' "$1"; failures=$((failures + 1)); fi; }

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export HOME="$root/stub home" STUB="$root/stub" TMPDIR="$root/tmp"
CFG="$HOME/.config/mentat/config.json" OLD="$HOME/.config/mentat/private-words"
mkdir -p "$STUB" "$root/bin" "$TMPDIR" "$HOME/.config/mentat" "$root/work/sub"
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gh_calls"
echo false
STUBEOF
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH"

# words <lines>: MENTAT_PRIVATE_WORDS in the settings file, one string per line of the printf
# format given.
# shellcheck disable=SC2059 # The lines are a printf format.
words() { printf "$1" | jq -R . | jq -s '{MENTAT_PRIVATE_WORDS: .}' >"$CFG"; }
reset() {
  rm -f "$STUB"/*
  words '# a comment names commentword\n\n   \nStubCodename\n-dashword\ntwo words\nlastword'
}
# output <command> [cwd]: prints what the hook prints for a Bash command.
output() {
  jq -n --arg c "$1" --arg d "${2:-$root/work}" '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' | "$hook"
}
decision() { output "$@" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
reason() { output "$@" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }
# mcp <tool> <tool_input JSON>: prints what the hook prints for an MCP tool call.
mcp() { jq -n --arg t "$1" --argjson i "$2" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: $i}' | "$hook"; }
mcp_decision() { mcp "$@" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
word_hit="Mentat: this text for a public repository holds a configured private name, so it was not published. Take it out of the text, or of the file the text comes from."
path_hit="Mentat: this text for a public repository holds a local path, so it was not published. Take it out of the text, or of the file the text comes from."

reset
# Each listed form, with a hit in its command text.
while IFS= read -r form; do
  check "denies a word in the text: $form" '[ "$(decision "$form --body \"about stubcodename\"")" = deny ]'
  check "denies the home path in the text: $form" '[ "$(decision "$form --body \"at $HOME/x\"")" = deny ]'
  check "allows text with no hit: $form" '[ -z "$(output "$form --body \"about nothing\"")" ]'
done <<'FORMS'
gh pr create --title t
gh pr edit 7
gh pr comment 7
gh pr review 7 --comment
gh issue create --title t
gh issue edit 7
gh issue comment 7
gh -R owner/repo pr comment 7
gh api -X POST repos/o/r/issues/7/comments
gh api --method=PATCH repos/o/r/issues/7
gh api repos/o/r/issues/7/comments -f body=x
mentat pr create --title t
mentat pr edit 7
mentat pr comment 7
mentat issue create --title t
mentat issue edit 7
mentat issue comment 7
mentat issue close 7 --comment x
mentat api --method PATCH repos/o/r/issues/comments/9
FORMS
check "denies a word starting with a dash, one with a space, and a last line with no newline" '[ "$(decision "gh pr comment 7 --body \"a -DASHWORD b\"")" = deny ] && [ "$(decision "gh pr comment 7 --body \"Two Words\"")" = deny ] && [ "$(decision "gh pr comment 7 --body LASTWORD")" = deny ]'

# Home paths written out, by any name.
while IFS= read -r p; do
  check "denies a home path written out: $p" '[ "$(reason "gh pr comment 7 --body \"see $p\"")" = "$path_hit" ]'
done <<'PATHS'
/Users/stubperson/notes.md
/home/stubperson/notes.md
(/Users/stub.person/x)
/Users/username2/x
/home/runners/x
/Users/Shared2/x
see /Users/Shared/x and /Users/stubperson/x
PATHS
# ~/, a shared folder, a CI runner's home and a placeholder name name no person.
while IFS= read -r p; do
  check "allows text that only looks like a home path: $p" '[ -z "$(output "gh pr comment 7 --body \"see $p\"")" ]'
done <<'NOTPATHS'
/Users/<name>/
https://example.com/home/stubpage/
/Users
a~/b
~/notes.md
~/.config/mentat/private-words
/home/runner/work/repo
/Users/Shared/x
/Users/you/x
/home/me/x
/Users/user/x
/home/username/x
/Users/name/x
/Users/you/ and /home/runner/ and /Users/Shared/
/Users/runner/work/r/r
/home/linuxbrew/.linuxbrew/bin/jq
/home/ubuntu/app
/home/node/app
/home/vscode/x
/home/ec2-user/x
NOTPATHS
check "allows a home folder's name inside another path" '[ -z "$(HOME=/stubroot output "gh pr comment 7 --body \"see docs/stubroot.md and /stubroots/x\"")" ]'
check "denies a home folder at the end of the text or before a non-word character" '[ "$(HOME=/stubroot decision "gh pr comment 7 --body \"in /stubroot\"")" = deny ] && [ "$(HOME=/stubroot decision "gh pr comment 7 --body \"(/STUBROOT)\"")" = deny ]'
check "allows a git -C ~/ command before gh when nothing else hits" '[ -z "$(output "git -C ~/x push && gh pr create --body ok")" ]'

# Commands that publish nothing, or are not listed, and other tools.
while IFS= read -r cmd; do
  check "allows a hit outside the listed writes: $cmd" '[ -z "$(output "$cmd")" ]'
done <<'PASS'
gh pr view 7 --json title --jq stubcodename
gh pr list --search stubcodename
gh api repos/o/r/issues --jq stubcodename
gh api -X GET search/issues -f q=stubcodename
gh api repos/o/r/x -f q=stubcodename -X GET
echo stubcodename
grep stubcodename README
git commit -m stubcodename
PASS
check "a blank line and a comment in the list match nothing" '[ -z "$(decision "gh pr comment 7 --body \"about commentword\"")" ] && [ -z "$(decision "gh pr comment 7 --body \"# a b\"")" ]'
other_tool() { jq -n '{tool_name: "Read", tool_input: {command: "gh pr comment 7 --body stubcodename", file_path: "/Users/stubperson/x"}}' | "$hook" 2>&1; }
check "an unrelated tool is allowed with no output" '[ -z "$(other_tool)" ]'

# Files the command names: their text is published, their names are not.
printf 'about StubCodename\n' >"$root/work/word.md"
printf 'from /Users/stubperson/x\n' >"$root/work/path.md"
printf 'clean\n' >"$root/work/clean.md"
cp "$root/work/clean.md" "$HOME/clean.md"
cp "$root/work/word.md" "$root/work/sub/word.md"
while IFS= read -r cmd; do
  check "denies a hit in a file: $cmd" '[ "$(decision "$cmd")" = deny ]'
done <<'FILES'
gh pr create --body-file word.md
gh pr create --body-file=word.md
gh pr comment 7 -F word.md
gh pr create --body-file path.md
gh pr edit 7 --notes-file word.md
gh api repos/o/r/issues/7/comments -F body=@word.md
gh api repos/o/r/issues/7/comments --field=body=@word.md
cd sub && gh pr comment 7 --body-file word.md
mentat pr create --title t --body-file word.md
mentat pr comment 7 --body-file path.md
mentat api --method PATCH repos/o/r/issues/comments/9 -F body=@word.md
FILES
# Mentat's own commands that write no GitHub text are not checked, as gh's reads are not.
check "allows mentat reads and its other commands with a word in their arguments" '[ -z "$(output "mentat pr view 7 --json stubcodename")" ] && [ -z "$(output "mentat api repos/o/stubcodename")" ] && [ -z "$(output "mentat review --request word.md 7")" ]'
check "allows a clean file named under the home folder, as the path, ~/ or \$HOME/" '[ -z "$(output "gh pr comment 7 --body-file \"$HOME/clean.md\"")" ] && [ -z "$(output "gh pr comment 7 --body-file ~/clean.md")" ] && [ -z "$(output "gh pr comment 7 --body-file \$HOME/clean.md")" ]'
mkdir -p "$HOME/repo"; cp "$root/work/clean.md" "$HOME/repo/clean.md"
check "allows a leading cd under the home folder, and reads a relative file from there" '[ -z "$(output "cd \"$HOME/repo\" && gh pr comment 7 --body-file clean.md")" ] && [ -z "$(output "cd ~/repo && gh pr create --body ok")" ]'
check "denies a hit after a leading cd" '[ "$(decision "cd \"$HOME/repo\" && gh pr comment 7 --body \"at $HOME/x\"")" = deny ]'
tdir="$TMPDIR/StubCodename"
mkdir -p "$tdir"; cp "$root/work/clean.md" "$tdir/pr.md"
while IFS= read -r c; do
  check "allows a temp path holding a word that only locates a clean file: $c" '[ -z "$(output "$c" 2>/dev/null)" ]'
done <<EOF
gh pr edit 1 --body-file $tdir/pr.md
printf x > $tdir/out.md && gh pr edit 1 --body-file $tdir/pr.md
EOF

# Only a gh write is checked: its own words but the repository and the gh api endpoint,
# and the files it reads.
# unchecked <command> <note>: the hook allows the command with that note on stderr.
unchecked() { out=$(output "$1" 2>"$STUB/err"); rc=$?; [ "$rc" = 0 ] && [ -z "$out" ] && grep -q "^mentat-public-text: .*$2.*allowed unchecked" "$STUB/err"; }
# Text a gh write publishes that the hook cannot read from the command alone is denied
# with the retry for its kind.
text_unread="Mentat: this command builds text for a public repository from a variable or a command, which the check cannot read from the command alone, so it was not published. Write the text to a file in an earlier call, then pass that file by a path written out (--body-file, --notes-file, -F field=@file or --input)."
value_unread="Mentat: a value this command publishes to a public repository, or one that makes it a write, comes from a variable or a command, which the check cannot read from the command alone, so it was not published. Write the value out literally."
stdin_unread="Mentat: this command passes text for a public repository on standard input, which the check cannot read, so it was not published. Write the text to a file in an earlier call, then pass that file in place of -."
place_unread="Mentat: this command names a file for a public repository by a relative path after a cd the check cannot follow, so it cannot read it and it was not published. Name the file by its full path, or write out the folder the cd moves to."
changed_unread="Mentat: a file this command publishes to a public repository is written, or may be changed, earlier in the same command, so the check cannot read it and it was not published. Write the file in an earlier call, then publish it in a call of its own."
# expect <deny|allow|text|value|stdin|place|changed> <command>: checks the hook's decision
# for the command. allow means no output at all; text, value, stdin, place and changed mean
# a deny with that kind's reason.
expect() {
  local want=$1 cmd=$2 label=${2//$'\n'/ \\n } r
  case "$want" in
    text) r=$text_unread ;;
    value) r=$value_unread ;;
    stdin) r=$stdin_unread ;;
    place) r=$place_unread ;;
    changed) r=$changed_unread ;;
  esac
  case "$want" in
    deny) check "denies: $label" '[ "$(decision "$cmd")" = deny ]' ;;
    allow) check "allows: $label" '[ -z "$(output "$cmd" 2>&1)" ]' ;;
    *) check "denies as $want it cannot read: $label" '[ "$(reason "$cmd")" = "$r" ]' ;;
  esac
}
# A file a gh write names is read and checked, by each path form the hook resolves: a
# clean one is allowed, one with a hit denied.
cp "$root/work/clean.md" "$TMPDIR/clean.md"
cp "$root/work/word.md" "$TMPDIR/word.md"
cp "$root/work/word.md" "$HOME/word.md"
printf '{"body": "clean"}\n' >"$root/work/clean.json"
cp "$root/work/clean.json" "$HOME/clean.json"
printf '{"body": "about StubCodename"}\n' >"$HOME/word.json"
while IFS= read -r c; do
  expect allow "${c//FILE/clean}"
  expect deny "${c//FILE/word}"
done <<EOF
gh pr comment 7 --body-file FILE.md
gh pr comment 7 --body-file $root/work/FILE.md
gh pr comment 7 --body-file ~/FILE.md
gh pr comment 7 --body-file "\$HOME/FILE.md"
gh pr comment 7 --body-file "\${HOME}/FILE.md"
gh pr comment 7 --body-file "\$PWD/FILE.md"
gh pr comment 7 --body-file "\$(pwd)/FILE.md"
gh pr comment 7 --body-file "\$TMPDIR/FILE.md"
gh pr comment 7 -F "\$HOME/FILE.md"
gh release edit v1 --notes-file "\$TMPDIR/FILE.md"
gh api repos/o/r/issues/7/comments -F body=@"\$HOME/FILE.md"
gh api repos/o/r/issues/7/comments --input "\$HOME/FILE.json"
EOF
# A file is read by its path as written, as gh opens it, through a linked folder too.
mkdir -p "$root/work/real/dir"
ln -s real/dir "$root/work/link"
printf 'about StubCodename\n' >"$root/work/real/linked.md"
expect deny "gh pr comment 7 -F link/../linked.md"
# A file written by one name is changed under every name that leads to it: a linked
# file, a linked folder, and .. after a linked folder.
printf 'clean\n' >"$root/work/target.md"
ln -s target.md "$root/work/alias.md"
printf 'clean\n' >"$root/work/real/dir/inner.md"
printf 'clean\n' >"$root/work/real/plain.md"
while IFS= read -r c; do expect changed "$c"; done <<'EOF'
printf x > target.md; gh pr comment 7 -F alias.md
printf x > alias.md; gh pr comment 7 -F target.md
printf x > link/inner.md; gh pr comment 7 -F real/dir/inner.md
printf x > real/dir/inner.md; gh pr comment 7 -F link/inner.md
printf x > link/../plain.md; gh pr comment 7 -F real/plain.md
EOF
# A clean file only a reader names earlier in the line is read too.
while IFS= read -r c; do expect allow "$c"; done <<'EOF'
cat clean.md; gh pr comment 7 -F clean.md
grep -c x clean.md && gh pr comment 7 --body-file clean.md
[ -f clean.md ] && gh pr comment 7 -F clean.md
sed -n 1p clean.md; awk 'NR<2' clean.md; gh pr comment 7 -F clean.md
EOF
# A clean file a command earlier in the line writes, or may write, is not read.
while IFS= read -r c; do expect changed "$c"; done <<EOF
printf 'clean\n' > fresh.md && gh pr comment 7 -F fresh.md
printf 'more\n' >> clean.md; gh pr comment 7 -F clean.md
cp clean.md copy.md && gh pr comment 7 -F copy.md
echo ok | tee clean.md; gh pr comment 7 -F clean.md
sed -i '' 's/a/b/' $tdir/pr.md; gh pr edit 1 --body-file $tdir/pr.md
printf x > sub/../clean.md; gh pr comment 7 -F clean.md
printf x > clean.md; gh pr comment 7 -F sub/./../clean.md
printf x > ./sub//../clean.md; gh pr comment 7 -F "\$PWD/clean.md"
EOF
expect changed "cat > fresh.md <<'EOF'
clean
EOF
gh pr comment 7 -F fresh.md"
# A file written by a name the hook cannot read may be any file the line publishes later.
expect changed "F=new.md; cat > \$F <<'EOF'
about StubCodename
EOF
gh pr comment 7 -F new.md"
expect changed "F=clean.md; cat > \$F <<'EOF'
clean
EOF
gh pr comment 7 -F clean.md"
expect changed "cp word.md \"\$D\" && gh pr comment 7 -F clean.md"
# So may a file written by a relative name after a cd the hook cannot follow, even when
# the line publishes it by its full path.
expect changed "cd \"\$(git rev-parse --show-toplevel)\" && cat > unplaced.md <<'EOF'
about StubCodename
EOF
gh pr create --title t --body-file $root/work/unplaced.md"
expect changed "D=sub; cd \$D; printf 'clean\n' > clean.md; gh pr comment 7 -F $root/work/clean.md"
# Text, a file name or another published value that holds an expansion, and text gh
# reads from standard input, cannot be read from the command alone.
while IFS= read -r c; do expect text "$c"; done <<EOF
S=$tdir; gh pr edit 1 --body-file \$S/pr.md
S=$tdir; gh pr edit 1 --body "see \$S"
gh pr comment 7 --body "\$NOTES"
gh pr comment 7 --body="\$NOTES"
gh pr comment 7 -b"\$NOTES"
gh pr comment 7 --body "\$(git log -1 --format=%s)"
gh pr comment 7 --body \`date\`
gh pr comment 7 --body "costs \$ 5"
gh pr comment 7 --body-file "\$F"
gh pr comment 7 --body-file "\${PWD}/clean.md"
gh pr comment 7 --body-file "\${PWD}/word.md"
gh pr comment 7 --body-file "\${TMPDIR}/clean.md"
gh pr comment 7 --body-file "\${TMPDIR}/word.md"
gh pr comment 7 -F "\$F"
gh release create v1 --notes "\$N"
gh release edit v1 --notes-file "\$(git rev-parse --show-toplevel)/n.md"
gh api repos/o/r/issues/7/comments -f body="\$B"
gh api repos/o/r/issues/7/comments -F body=@"\$F"
gh api repos/o/r/issues/7/comments --input "\$F"
gh api graphql -f query="\$Q"
gh pr comment 7 -F"\$F"
gh pr comment 7 --body-file"\$F"
gh api repos/o/r/issues/7/comments -F"\$FIELD"
gh api repos/o/r/issues/7/comments -f"\$FIELD"
gh api graphql --input"\$F"
gh pr comment 7 -F <(cat clean.md)
gh pr comment 7 -F<(cat clean.md)
gh pr comment 7 -F >(cat)
gh pr comment 7 --body-file <(cat clean.md)
gh pr comment 7 --body-file=<(cat clean.md)
gh pr comment 7 --body <(cat clean.md)
gh release edit v1 --notes-file <(cat clean.md)
gh api repos/o/r/issues/7/comments -F body=@<(cat clean.md)
gh api repos/o/r/issues/7/comments -f body=<(cat clean.md)
gh api repos/o/r/issues/7/comments --input <(cat clean.json)
EOF
# Once the line assigns the home, working or temporary folder's variable, a path using it
# is unknown, however it is assigned.
printf 'about StubCodename\n' >"$root/work/sub/reassigned.md"
while IFS= read -r c; do expect text "$c"; done <<EOF
export TMPDIR="$root/work/sub"; gh pr comment 7 -F "\$TMPDIR/reassigned.md"
HOME="$root/work/sub"; gh pr comment 7 --body-file "\${HOME}/reassigned.md"
declare -x TMPDIR="$root/work/sub"; gh pr comment 7 -F "\$TMPDIR/reassigned.md"
HOME="$root/work/sub"; gh pr comment 7 -F "\$HOME/reassigned.md"
export HOME="$root/work/sub" && gh pr comment 7 -F ~/reassigned.md
export PWD="$root/work/sub"; gh pr comment 7 -F "\$PWD/reassigned.md"
EOF
expect text "cat <<'EOF' >/dev/null; export TMPDIR=\"$root/work/sub\"; gh pr comment 7 -F \"\$TMPDIR/reassigned.md\"
x
EOF"
# A relative file after a cd the hook cannot follow is not read either.
while IFS= read -r c; do expect place "$c"; done <<EOF
cd - && gh pr comment 7 -F clean.md
D=sub; cd \$D && gh pr comment 7 -F clean.md
cd "\$(git rev-parse --show-toplevel)" && gh pr create --title t --body-file clean.md
mkdir -p new && cd new && gh pr comment 7 -F clean.md
HOME="$root/work/sub"; cd && gh pr comment 7 -F reassigned.md
EOF
while IFS= read -r c; do expect value "$c"; done <<'EOF'
gh pr create --title "$T" --body ok
gh pr comment "$N" --body ok
gh pr create --title t --body ok --head "$BRANCH"
gh pr edit 7 --add-label "$L"
gh pr close 7 -c "$X"
gh release create "$TAG" --notes ok
gh release create v1 "$F" --notes ok
gh api -X POST repos/o/r/issues/7/comments -H "X-Note: $V"
V=comment; gh pr $V 7 --body ok
M=POST; gh api -X $M repos/o/r/issues/7/comments -H "X-Note: ok"
gh api -X"$M" repos/o/r/issues/7/comments
gh release create v1 -t"$T"
G=gh; $G pr comment 7 --body ok
EOF
while IFS= read -r c; do expect stdin "$c"; done <<'EOF'
gh pr comment 7 --body-file - < clean.md
gh pr comment 7 --body-file=- < clean.md
gh pr comment 7 -F- < clean.md
cat clean.md | gh pr comment 7 -F -
gh release edit v1 --notes-file - < clean.md
gh api repos/o/r/issues/7/comments --input - < clean.json
gh api repos/o/r/issues/7/comments -F body=@- < clean.md
jq -n '{body: "ok"}' | gh api repos/o/r/issues/7/comments --input -
gh pr comment 7 -F - < <(cat clean.md)
EOF
expect stdin "gh pr comment 7 -F - <<'EOF'
clean
EOF"
# What the hook can read, or need not, is allowed.
while IFS= read -r c; do expect allow "$c"; done <<'EOF'
gh pr comment 7 --body ok <<< "x"
gh pr create --fill
gh release create v1 --generate-notes
gh release create v1 --notes-from-tag
gh release create v1 "$TMPDIR/app.tgz" --notes ok
gh pr comment 7 --body $'two\nlines'
gh pr comment 7 --body "costs \$5"
gh pr view 7 -q "$Q"
gh api "repos/$O/$R/issues/7/comments" -f body=ok
gh api -X POST repos/o/r/issues/7/comments -f body=ok --jq "$Q"
gh pr create -R "$REPO" --title t --body ok --template "$T"
X=$(date) gh pr comment 7 --body ok
$EDITOR x.md; gh pr comment 7 --body ok
G=gh; $G pr view 7
gh run "$CMD" 7
gh pr comment 7 -R"$REPO" --body ok
gh pr comment 7 --body ok > "$OUT"
gh pr comment 7 -F "$HOME/missing.md"
gh pr comment 7 --body ok < <(cat clean.md)
diff <(cat clean.md) <(cat clean.md); gh pr comment 7 -F clean.md
comm <(cat clean.md) <(cat clean.md); gh pr comment 7 -F clean.md
echo x | tee >(cat); gh pr comment 7 -F clean.md
while read -r l; do :; done < <(cat clean.md); gh pr comment 7 -F clean.md
EOF
printf '{"body": "about StubCodename"}\n' >"$root/work/word.json"
printf 'about StubCodename\n' >"$root/work/sub/only-sub.md"
printf 'mutation { addComment(input: {body: "StubCodename"}) { clientMutationId } }\n' >"$root/work/mutation.graphql"
printf 'query { repository(owner: "o", name: "StubCodename") { id } }\n' >"$root/work/query.graphql"
while IFS= read -r c; do expect allow "$c"; done <<'NOPUBLISH'
git -C /Users/stubperson/repo commit -m "fix: handle gh pr comment in the hook"
git commit -m "docs: say gh issue create needs a title" && git -C /Users/stubperson/r push
grep -rn "gh pr create --title" /Users/stubperson/x
rg -n 'gh issue comment ' /Users/stubperson/x
echo "gh pr edit 7 --body x" >> /Users/stubperson/notes.txt
cat /Users/stubperson/notes.md; gh pr comment 7 --body "hello"
git -C /Users/stubperson/r push -u origin HEAD && gh pr create --title t --body ok
gh pr diff 7 > /Users/stubperson/d.patch; gh pr review 7 --approve
(cd sub && git status) && gh pr comment 7 -F only-sub.md
echo stubcodename && gh pr comment 7 --body ok
GH_DEBUG=stubcodename gh pr comment 7 --body ok
gh pr comment 7 --body ok > /Users/stubperson/out.txt
gh pr comment 7 -R o/stubcodename --body ok
gh pr comment 7 --repo=o/stubcodename --body ok
gh -R o/stubcodename pr comment 7 --body ok
gh api repos/o/stubcodename/issues/7/comments -f body=ok
gh api -H "Accept: x" repos/o/stubcodename/issues/7/comments -f body=ok
gh api -f body=ok repos/o/stubcodename/issues/7/comments
gh api repos/o/r/x -f q=stubcodename -XGET
gh pr create --title t --body-file /Users/stubperson/missing.md
gh pr comment 7 --body ok <<< "stubcodename"
gh pr comment 7 --body 'see $HOME/x'
gh api graphql -f query='query { repository(owner: "o", name: "stubcodename") { id } }'
gh api graphql -F query=@query.graphql
gh api graphql -f query='{ viewer { login } }' > /Users/stubperson/out.json
gh api graphql -f query='query { viewer { login } }' -f note=stubcodename -f o="$OWNER"
gh pr create --title t --body ok --template /Users/stubperson/t.md
gh pr create --title t --body ok -T /Users/stubperson/t.md
gh issue create --title t --body ok --template=/Users/stubperson/t.md
gh pr create --title t --body ok --recover /Users/stubperson/r.json
gh release create v1 /Users/stubperson/dist/app.tgz --notes ok
gh release view v1 --json body -q stubcodename
cp clean.md word.md; gh pr comment 7 --body ok
gh api -X POST repos/o/r/issues/7/comments -f body=ok --jq '.user.login | select(. != "stubcodename")'
gh api -X POST repos/o/r/issues/7/comments -f body=ok -q .stubcodename
gh api -X POST repos/o/r/issues/7/comments -f body=ok --jq=.stubcodename
gh api -X POST repos/o/r/issues/7/comments -f body=ok -q.stubcodename
gh api -X POST repos/o/r/issues/7/comments -f body=ok -t '{{.html_url}} stubcodename'
gh api -X POST repos/o/r/issues/7/comments -f body=ok --template='{{.html_url}} stubcodename'
gh api -X POST repos/o/r/issues/7/comments -f body=ok -t'{{.html_url}} stubcodename'
NOPUBLISH
# Text from a variable, a command or standard input, which the hook does not follow.
while IFS= read -r c; do expect text "$c"; done <<'EOF'
gh pr comment 7 --body "$(git log -1 --format=%s)"
gh pr comment 7 --body "$NOTES"
cp clean.md word.md; gh pr comment 7 --body "$(cat word.md)"
EOF
expect text "gh pr create --title t --body \"\$(cat <<EOF
Line one
about StubCodename
EOF
)\""
while IFS= read -r c; do expect stdin "$c"; done <<'EOF'
jq -n '{body: "stubcodename"}' | gh api repos/o/r/issues/7/comments --input -
while read -r l; do :; done < word.md | gh pr comment 7 -F -
cp clean.md word.md; cat word.md | gh pr comment 7 -F -
cp clean.md word.md; gh pr comment 7 -F - < word.md
EOF
# A command that can write a file makes its text unknown, so the gh write it feeds is
# denied.
while IFS= read -r c; do expect changed "$c"; done <<'CHANGED'
gh pr view 7 --json body -q .body > /Users/stubperson/b.md && gh pr edit 7 --body-file /Users/stubperson/b.md
gh pr view 7 --json body -q .body > word.md && gh pr edit 7 --body-file word.md
sed -i '' 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
sed -i '' 's/StubCodename/it/' ./word.md && gh pr comment 7 -F word.md
sed -i.bak 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
sed -Ei 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
sed -I '' 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
sed --in-place=.bak 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
awk -i inplace '{ print }' word.md && gh pr comment 7 -F word.md
perl -pi -e 's/StubCodename/it/' word.md && gh pr comment 7 -F word.md
cp clean.md word.md && gh pr comment 7 -F word.md
mv clean.md word.md && gh pr comment 7 -F word.md
echo clean | tee word.md && gh pr comment 7 -F word.md
dd if=clean.md of=word.md && gh pr comment 7 -F word.md
npx prettier --write word.md && gh pr comment 7 -F word.md
printf 'clean\n' > word.md && gh pr comment 7 -F word.md
cp clean.md word.md; cat word.md > copy.md; gh pr comment 7 -F copy.md
cp clean.md query.graphql; gh api graphql -F query=@query.graphql
CHANGED
while IFS= read -r c; do expect deny "$c"; done <<'PUBLISH'
gh pr new --title t --body "about stubcodename"
gh issue new --title t --body "about stubcodename"
gh pr close 7 --comment "about stubcodename"
gh issue close 7 -c "about stubcodename"
gh api repos/o/r/issues/7/comments --input word.json
gh api -X POST repos/o/r/issues/7/comments --input=word.json
gh pr create -t t -F - < word.md
gh pr comment 7 --body-file - < word.md
cat word.md | gh pr comment 7 -F -
gh api repos/o/r/issues/7/comments --input - < word.json
cat word.json | gh api repos/o/r/issues/7/comments --input -
gh api repos/o/r/issues/7/comments -F body=@- < word.md
gh pr create -t t -Fword.md
gh api repos/o/r/issues/7/comments -fbody="about stubcodename"
gh api repos/o/r/issues/7/comments -Fbody=@word.md
gh pr comment 7 --body "$(cat word.md)"
B=$(cat word.md); gh pr comment 7 --body "$B"
git add . && cd sub && gh pr create -t t -F only-sub.md
(cd sub && gh pr comment 7 -F only-sub.md)
gh pr comment 7 --body "see $HOME/x"
gh pr comment 7 --body "see ${HOME}/x"
gh pr comment 7 --body "in $PWD"
gh pr comment 7 --body "in $(pwd)"
gh api repos/o/r/issues/7/comments --input - <<< '{"body": "stubcodename"}'
gh "pr" comment 7 --body "about stubcodename"
gh p''r comment 7 --body "about stubcodename"
gh pr comment 7 --body about\ stub\codename
gh api --method post repos/o/r/issues/7/comments -f body="about stubcodename"
gh api -XPOST repos/o/r/issues/7/comments -H "X-Note: about stubcodename"
gh api repos/o/r/issues/7/comments -f body=ok -X GET; gh api repos/o/r/issues/7/comments -f body=stubcodename
command gh pr comment 7 -F word.md
env GH_PAGER= gh pr comment 7 -F word.md
gh pr create --title t --body x --head stubcodename-branch
gh api graphql -f query='mutation { addComment(input: {body: "stubcodename"}) { clientMutationId } }'
gh api graphql -F query=@mutation.graphql
f() { gh pr comment 7 --body "about stubcodename"; }; f
gh api graphql -f query="$MUT" -f body="about stubcodename"
gh api graphql -F query=@missing.graphql -F body=@word.md
gh release create v1 --notes "about stubcodename"
gh release edit v1 --notes-file word.md
gh pr comment 7 --body "$(< word.md)"
echo "ends with $' here"; gh pr comment 7 --body "it's about stubcodename"
[ -f word.md ] && gh pr comment 7 -F word.md
test -s word.md && gh pr comment 7 -F word.md
grep -c x word.md; gh pr comment 7 -F word.md
git add word.md && git commit -m x && gh pr create --title t --body-file word.md
git commit -F word.md && gh pr create --title t --body-file word.md
git diff --stat -- word.md; gh pr comment 7 -F word.md
jq . word.json && gh api repos/o/r/issues/7/comments --input word.json
sed -n 1,5p word.md; gh pr comment 7 -F word.md
diff word.md clean.md; gh pr comment 7 -F word.md
rg -n x word.md; gh pr comment 7 -F word.md
awk 'NR<3' word.md; gh pr comment 7 -F word.md
echo word.md; printf '%s\n' word.md; gh pr comment 7 -F word.md
chmod 644 word.md; chown "$USER" word.md; touch word.md; open word.md; gh pr comment 7 -F word.md
[[ -f word.md && -s word.md ]] && gh pr comment 7 -F word.md
if [[ -f word.md || -s word.md ]]; then gh pr comment 7 -F word.md; fi
[[ -f clean.md ]] && gh pr comment 7 --body "about stubcodename"
echo [[ && gh pr comment 7 --body "about stubcodename"
git add word.md; cat word.md | gh pr comment 7 -F -
git add word.md; gh pr comment 7 --body "$(cat word.md)"
git add word.md; gh pr comment 7 -F - < word.md
cp clean.md query.graphql; gh api graphql -F query=@query.graphql -f body="about stubcodename"
jq -n '{query: "query { x }"}' | gh api graphql --input - -f body="about stubcodename"
gh pr create -t stubcodename --body x
D=sub; cd $D && gh pr comment 7 -F only-sub.md
V=comment; gh pr $V 7 --body "about stubcodename"
M=POST; gh api -X $M repos/o/r/issues/7/comments -H "X-Note: about stubcodename"
G=gh; $G pr comment 7 --body "about stubcodename"
F=word.md; gh pr comment 7 -F"$F"
M=POST; gh api -X"$M" repos/o/r/issues/7/comments -H "X-Note: about stubcodename"
R=o/r; gh pr comment 7 -R"$R" --body-file word.md
cp clean.md copy.md; gh api graphql -f query='query { viewer { login } }' -F note=@copy.md -f body="about stubcodename"
PUBLISH
expect deny "cat > x.md <<'EOF'
about stubcodename
EOF
git add x.md && gh pr create -t t -F x.md"
expect deny "cat > x.md <<'EOF'
about stubcodename
EOF
chmod 644 x.md
gh pr comment 7 -F x.md"
expect deny 'n=$((1<<4))
gh pr comment 7 --body "about stubcodename"'
expect deny '(( x = 1 << 4 ))
gh pr comment 7 --body "about stubcodename"'
expect stdin 'gh pr comment 7 -F - <<EOF
see \$HOME/x and \${HOME} and \$(pwd)
EOF'
expect deny 'gh pr\
 comment 7 --body "about stubcodename"'
expect deny 'gh pr comment 7 \
  --body "about stubcodename"'
expect deny "gh pr create -t t -F - <<'EOF'
about stubcodename
EOF"
expect deny "cat <<'EOF' | gh pr comment 7 -F -
about stubcodename
EOF"
expect deny 'gh pr comment 7 -F - <<EOF
see $HOME/x
EOF'
expect stdin "gh pr comment 7 -F - <<'EOF'
see \$HOME/x
EOF"
expect deny "gh pr create --title t --body \"\$(cat <<'EOF'
it's \"quoted\" and \`ticked\`
about stubcodename
EOF
)\""
expect deny "cat > \"\$TMPDIR/new.md\" <<'EOF'
about stubcodename
EOF
gh pr create --title t --body-file \"\$TMPDIR/new.md\""
expect allow "cat > \"\$TMPDIR/notes.md\" <<'EOF'
run gh pr create from /Users/stubperson/repo, it's stubcodename
EOF
gh pr comment 7 --body ok"
expect allow "# don't publish /Users/stubperson/x or stubcodename
gh pr comment 7 --body ok"

# The word list: MENTAT_PRIVATE_WORDS alone. A missing list is an empty one.
reset; rm "$CFG"
check "no settings file: a word is allowed with no output, a home path is still denied" '[ -z "$(output "gh pr comment 7 --body stubcodename" 2>&1)" ] && [ "$(decision "gh pr comment 7 --body \"at /Users/stubperson/x\"")" = deny ]'
reset; printf '{}\n' >"$CFG"
check "a settings file without MENTAT_PRIVATE_WORDS: a word is allowed with no output" '[ -z "$(output "gh pr comment 7 --body stubcodename" 2>&1)" ]'
no_list="Mentat: the private word list could not be read ("
mcp_reason() { mcp "$@" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }
old_word_body='{"owner": "o", "repo": "r", "body": "about stubcodename"}'
no_hit_body='{"owner": "o", "repo": "r", "body": "about nothing"}'
# An empty list beside the old word list file holding that word: the old file is not read.
reset; words ''; printf 'StubCodename\n' >"$OLD"
check "an empty list beside the old word list file: its word is allowed through Bash and MCP, a home path is still denied" '[ -z "$(output "gh pr comment 7 --body stubcodename" 2>&1)" ] && [ -z "$(mcp mcp__github__add_issue_comment "$old_word_body" 2>&1)" ] && [ "$(decision "gh pr comment 7 --body \"at /home/stubperson/x\"")" = deny ]'
rm -f "$OLD"
# The old word list file is never read: alone, beside a settings file without the key, and beside
# one that cannot be read, where a listed write is refused, naming the list, through Bash and MCP.
reset; rm "$CFG"; printf 'StubCodename\n' >"$OLD"
check "the old word list file alone is not read: its word is allowed through Bash and MCP" '[ -z "$(output "gh pr comment 7 --body stubcodename" 2>&1)" ] && [ -z "$(mcp mcp__github__add_issue_comment "$old_word_body" 2>&1)" ]'
reset; printf '{}\n' >"$CFG"
check "the old word list file beside a settings file without the key is not read: its word is allowed" '[ -z "$(output "gh pr comment 7 --body stubcodename" 2>&1)" ]'
reset; printf '{"MENTAT_PRIVATE_WORDS": [' >"$CFG"
check "a settings file that is not JSON beside an intact old word list file: a listed Bash write is refused, naming the list, a read allowed" 'case "$(reason "gh pr comment 7 --body \"about nothing\"")" in "$no_list"*"config.json is not valid JSON"*) true ;; *) false ;; esac && [ -z "$(output "gh pr view 7" 2>&1)" ]'
check "a settings file that is not JSON beside an intact old word list file: an MCP write is refused, naming the list" 'case "$(mcp_reason mcp__github__add_issue_comment "$no_hit_body")" in "$no_list"*"config.json is not valid JSON"*) true ;; *) false ;; esac'
check "the refusal names MENTAT_PRIVATE_WORDS to fix, not the old file" 'r=$(reason "gh pr comment 7 --body \"about nothing\"") && case "$r" in "$no_list"*MENTAT_PRIVATE_WORDS*) true ;; *) false ;; esac && case "$r" in *private-words*) false ;; *) true ;; esac'
reset; printf '{"MENTAT_PRIVATE_WORDS": ["stubcodename"], "MENTAT_PRIVATE_WORDS": []}' >"$CFG"
check "MENTAT_PRIVATE_WORDS set twice beside the old file: a listed write is refused, naming the key set twice" 'case "$(reason "gh pr comment 7 --body \"about stubcodename\"")" in "$no_list"*"sets MENTAT_PRIVATE_WORDS twice"*) true ;; *) false ;; esac'
reset; chmod 000 "$CFG"
check "an unreadable settings file beside the old file: a listed write is refused" 'case "$(reason "gh pr comment 7 --body \"about nothing\"")" in "$no_list"*"config.json is unreadable"*) true ;; *) false ;; esac'
chmod 600 "$CFG"; rm -f "$OLD"
reset; words 'exact:StubExact\n'
check "a marked entry is denied only in its case and as a whole word" '[ "$(decision "gh pr comment 7 --body \"about StubExact\"")" = deny ] && [ -z "$(decision "gh pr comment 7 --body \"about stubexact\"")" ] && [ -z "$(decision "gh pr comment 7 --body \"about StubExacts\"")" ]'
reset
long=$(printf 'stubcodename\n%0100000d\n%0100000d' 0 0)
printf '%s\n' "$long" >"$root/work/long.md"
check "a hit early in a long file is denied under pipefail" '[ "$(decision "gh pr comment 7 -F long.md")" = deny ]'

# Limits: a file over 1 MB, a command over 50 KB outside heredocs, or deep nesting is
# allowed unchecked with a note, and a file whose text reaches no gh write is not read.
{ printf 'about StubCodename\n'; head -c 1100000 /dev/zero | tr '\0' x; } >"$root/work/big.md"
{ printf 'about StubCodename\n'; head -c 900000 /dev/zero | tr '\0' x; } >"$root/work/under.md"
check "allows a gh write fed a file over 1 MB, with a note" 'unchecked "gh pr comment 7 -F big.md" "over 1 MB"'
head -c 1100000 /dev/zero | tr '\0' x >"$root/work/big-clean.md"
check "denies a hit elsewhere in a gh write fed a file over 1 MB" '[ "$(decision "gh pr create --title \"stubcodename rollout\" --body-file big-clean.md")" = deny ]'
check "denies a hit in a later gh write after one fed a file over 1 MB" '[ "$(decision "gh pr comment 7 -F big-clean.md; gh pr comment 8 --body stubcodename")" = deny ]'
check "denies a hit in a graphql call whose query is a file over 1 MB" '[ "$(decision "gh api graphql -F query=@big-clean.md -f body=stubcodename")" = deny ]'
check "denies a hit in a file under 1 MB" '[ "$(decision "gh pr comment 7 -F under.md")" = deny ]'
wide=$(head -c 60000 /dev/zero | tr '\0' x)
check "allows a command over 50 KB outside heredocs, with a note" 'unchecked "gh pr comment 7 --body \"stubcodename $wide\"" "over 50 KB"'
many=$(printf 'a %.0s' $(seq 7000))
check "allows a command with too many steps to read, with a note" 'unchecked "echo $many; gh pr comment 7 --body stubcodename" "over 6000 steps"'
deep=$(printf '%03000d' 0 | sed 's/0/$(/g')
check "allows a command nested too deep, with a note" 'unchecked "gh pr comment 7 --body ok; echo $deep" "nested"'
# nested <levels>: a command with that many nested $( ) before a gh write with a hit.
nested() { printf 'x=%s1%s; gh pr comment 7 --body stubcodename' "$(printf '$(echo %.0s' $(seq "$1"))" "$(printf ')%.0s' $(seq "$1"))"; }
check "denies a hit after 100 nested levels" '[ "$(decision "$(nested 100)")" = deny ]'
check "allows a command nested 101 levels deep, with a note" 'unchecked "$(nested 101)" "nested over 100 levels"'
mkdir "$root/logbin"
for t in cat head; do
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$STUB/reads"\nexec %s "$@"\n' "$(command -v "$t")" >"$root/logbin/$t"
  chmod +x "$root/logbin/$t"
done
# read_word <command>: succeeds when the hook reads word.md for the command.
read_word() { rm -f "$STUB/reads"; PATH="$root/logbin:$PATH" output "$1" >/dev/null 2>&1; grep -qF word.md "$STUB/reads" 2>/dev/null; }
check "reads a file whose text reaches a gh write" 'read_word "gh pr comment 7 -F word.md"'
while IFS= read -r c; do
  check "does not read a file whose text reaches no gh write: $c" '! read_word "$c"'
done <<'NOREAD'
docker load < word.md # high
cat word.md | grep -c x; gh pr comment 7 --body ok
gh pr view 7 < word.md
NOREAD

# GitHub MCP writes: every text value but owner and repo.
reset
word_body='{"owner": "o", "repo": "r", "body": "about stubcodename"}'
clean_body='{"owner": "o", "repo": "r", "body": "about nothing"}'
nested_path='{"owner": "o", "repo": "r", "title": "t", "issue_fields": [{"value": "see /home/stubperson/x"}]}'
owner_repo='{"owner": "stubcodename", "repo": "stubcodename", "body": "ok"}'
mcp_tools="add_comment_to_pending_review add_issue_comment add_reply_to_pull_request_comment create_gist create_issue create_or_update_file create_pull_request create_pull_request_review create_pull_request_with_copilot create_repository discussion_comment_write issue_write merge_pull_request pull_request_review_write push_files sub_issue_write submit_pending_pull_request_review update_gist update_issue update_issue_comment update_pull_request"
for t in $mcp_tools; do
  check "denies a word in the MCP tool $t" '[ "$(mcp_decision "mcp__github__$t" "$word_body")" = deny ]'
  check "allows clean text in the MCP tool $t" '[ -z "$(mcp "mcp__github__$t" "$clean_body")" ]'
done
check "denies a home path in any MCP text value, nested ones too" '[ "$(mcp_decision mcp__plugin_x_github__issue_write "$nested_path")" = deny ]'
check "allows a listed word that is only the MCP owner or repo" '[ -z "$(mcp mcp__github__add_issue_comment "$owner_repo")" ]'
check "allows an MCP tool that publishes nothing" '[ -z "$(mcp mcp__github__issue_read "$word_body")" ]'
other_server='{"title": "t", "description": "see /Users/stubperson/x and stubcodename"}'
for t in mcp__linear__create_issue mcp__jira__update_issue mcp__gitlab__create_issue; do
  check "allows a same-named tool with no owner and repo: $t" '[ -z "$(mcp "$t" "$other_server")" ]'
done
gist='{"description": "d", "files": {"a.md": {"content": "about stubcodename"}}}'
gist_edit='{"gist_id": "1", "content": "about stubcodename"}'
new_repo='{"name": "stubcodename"}'
check "denies a word in a gist or a new repository, which have no owner and repo" '[ "$(mcp_decision mcp__github__create_gist "$gist")" = deny ] && [ "$(mcp_decision mcp__github__update_gist "$gist_edit")" = deny ] && [ "$(mcp_decision mcp__github__create_repository "$new_repo")" = deny ]'

# What it prints: a deny with the category, never an ask, never the match.
reset
check "the reason names the category, for a word" '[ "$(reason "gh pr comment 7 --body stubcodename")" = "$word_hit" ]'
check "the reason names the category, for a path" '[ "$(reason "gh pr comment 7 --body \"at $HOME/x\"")" = "$path_hit" ]'
check "the output is a PreToolUse deny" 'output "gh pr comment 7 --body stubcodename" | jq -e ".hookSpecificOutput.hookEventName == \"PreToolUse\" and .hookSpecificOutput.permissionDecision == \"deny\"" >/dev/null'
check "nothing printed repeats the match" '! output "gh pr comment 7 --body \"StubCodename at /Users/stubperson/x\"" | grep -qiF -e stubcodename -e stubperson && ! output "gh pr comment 7 --body-file word.md" | grep -qiF stubcodename'
check "never looks up the repository" '[ ! -f "$STUB/gh_calls" ]'
check "the hook never asks" '! grep -q "\"ask\"" "$hook"'

# Input it cannot read is allowed, with a note on stderr.
note() { printf '%s' "$1" | "$hook" 2>"$STUB/err"; }
while IFS= read -r bad; do
  check "allows malformed input with a note and no decision: $bad" 'out=$(note "$bad"); rc=$?; [ "$rc" = 0 ] && [ -z "$out" ] && grep -q "^mentat-public-text: .*allowed unchecked" "$STUB/err"'
done <<'BAD'
not json
{"tool_name": "Bash", "tool_input":
[1, 2]
"gh pr comment 7 --body stubcodename"
BAD
check "allows empty input with no output" 'out=$(printf "" | "$hook" 2>&1); [ $? = 0 ] && [ -z "$out" ]'
mkdir "$root/nojq"; ln -s "$root/bin/gh" "$root/nojq/gh"
json=$(jq -n '{tool_name: "Bash", tool_input: {command: "gh pr comment 7 --body stubcodename"}}')
check "allows without jq, with a note" 'out=$(PATH="$root/nojq:/bin" "$hook" <<<"$json" 2>"$STUB/err"); [ $? = 0 ] && [ -z "$out" ] && grep -q "jq is not installed" "$STUB/err"'

# The wiring: Bash and the listed MCP tool names, under any server name, run the hook,
# which then checks only the GitHub server's calls.
hooks="$module/hooks/hooks.json"
check "hooks.json runs it on PreToolUse for Bash" \
  'jq -e "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command | endswith(\"/hooks/public-text\")] | any" "$hooks" >/dev/null'
mcp_matches() { jq -e --arg t "$1" '[.hooks.PreToolUse[] | select(.matcher != "Bash") | select(.hooks | map(.command | endswith("/hooks/public-text")) | any) | .matcher as $m | $t | test($m)] | any' "$hooks" >/dev/null; }
for t in $mcp_tools; do
  check "hooks.json runs it for $t under any server name" 'mcp_matches "mcp__github__$t" && mcp_matches "mcp__plugin_x_github__$t"'
done
check "hooks.json gives each run a timeout of at most 15 seconds" 'jq -e "[.hooks.PreToolUse[].hooks[] | .timeout] | all(type == \"number\" and . <= 15)" "$hooks" >/dev/null'
check "hooks.json does not run it for MCP reads or lookalike names" '! mcp_matches mcp__github__issue_read && ! mcp_matches mcp__github__create_pull_request_x && ! mcp_matches create_pull_request'
check "hooks.json never blocks a call when the hook fails" '! jq -e "[.. | objects | select(has(\"onFailure\"))] | any" "$hooks" >/dev/null'

[ "$failures" -eq 0 ]
