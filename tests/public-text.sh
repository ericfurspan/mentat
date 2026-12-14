#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for the mentat-public-text module's PreToolUse hook, with a temporary
# home, a stub word list in its settings file, a stub gh the hook must never call, and
# Mentat's own bin/mentat on PATH. Prints PASS/FAIL per case; exits 1 on any FAIL.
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
mkdir -p "$STUB" "$root/bin" "$TMPDIR" "$HOME/.config/mentat" "$root/work/sub" "$root/old"
# gh: records each call, keeps the text of a --body-file it is given, and answers false.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gh_calls"
prev=""
for a in "$@"; do [ "$prev" != --body-file ] || cat -- "$a" >"$STUB/sent"; prev=$a; done
echo false
STUBEOF
chmod +x "$root/bin/gh"
ln -s "$root_dir/bin/mentat" "$root/bin/mentat"
# A mentat older than the run-time check: no line saying it checks.
printf '#!/bin/sh\nexit 0\n' >"$root/old/mentat"
chmod +x "$root/old/mentat"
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
mcp_reason() { mcp "$@" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }
# body <text>: a GitHub MCP comment's input with that body.
body() { jq -n --arg b "$1" '{owner: "o", repo: "r", body: $b}'; }
word_hit="Mentat: this text for a public repository holds a configured private name, so it was not published. Take it out of the text, or of the file the text comes from."
path_hit="Mentat: this text for a public repository holds a local path, so it was not published. Take it out of the text, or of the file the text comes from."
raw="Mentat: raw gh writes are not checked for private words or home paths while mentat-public-text is on"
steer="$raw, so this one was not run. Run it as "
plain="$raw, and no mentat command takes this one, so it was not run."
unsure="Mentat: this gh command's name, group, command or method comes from a variable or a command, so the check cannot tell whether it writes to GitHub, and it was not run. Write it out literally."
q_missing="Mentat: the query file this graphql call reads could not be read when the check ran, so the check cannot tell whether it is a mutation, and it was not run. Write the query file in an earlier call, then run this call in one of its own."
skew="Mentat: the mentat this command runs does not check the text it publishes (it is older than this module, or could not be found), so this write was not run. Update Mentat, then retry."

reset
printf 'query { viewer { login } }\n' >"$root/work/query.graphql"
printf 'mutation { addComment(input: {body: "x"}) { clientMutationId } }\n' >"$root/work/mutation.graphql"
printf 'Clean text.\n' >"$root/work/x.md"
# Raw gh writes are denied whatever their text, naming the mentat command that takes the
# same write and checks its text when it runs.
while IFS='|' read -r form cmd; do
  check "denies $cmd, naming $form" '[ "$(reason "$cmd")" = "$steer\`$form\` with the same arguments instead, which checks its text when it runs." ]'
done <<'EOF'
mentat pr create|gh pr create --title t --body ok
mentat pr create|gh pr new --title t --body ok
mentat pr edit|gh pr edit 7 --body ok
mentat pr comment|gh pr comment 7 --body ok
mentat pr comment|gh pr comment 7 --body "about stubcodename"
mentat pr close|gh pr close 7 --comment ok
mentat issue create|gh issue create --title t --body ok
mentat issue create|gh issue new --title t --body ok
mentat issue edit|gh issue edit 7 --body ok
mentat issue comment|gh issue comment 7 --body ok
mentat issue close|gh issue close 7 -c ok
mentat pr comment|gh -R owner/repo pr comment 7 --body ok
mentat pr comment|gh pr --repo owner/repo comment 7 --body ok
mentat api|gh api -X PATCH repos/o/r/issues/comments/9 -f body=ok
mentat api|gh api --method=patch /repos/o/r/issues/comments/9 -F body=@x.md
mentat api|gh api --method PATCH repos/o/r/issues/comments/9 --field=body=@x.md --jq .id
EOF
# A gh api write is steered to mentat api only when mentat api takes the same arguments: a
# PATCH of repos/<owner>/<repo>/issues/comments/<id> with one body field and no flag it
# does not take. Run through mentat (with the stub gh), the steered ones pass its parser and
# the others are usage errors.
steered_api="gh api -X PATCH repos/o/r/issues/comments/9 -f body=ok
gh api --method=patch /repos/o/r/issues/comments/9 -F body=@x.md
gh api --method PATCH repos/o/r/issues/comments/9 --field=body=@x.md --jq .id"
plain_api="gh api -XPATCH repos/o/r/issues/comments/9 -f body=ok
gh api -X PATCH repos/o/r/issues/comments/9 -Fbody=ok
gh api -X PATCH repos/o/r/issues/comments/9 -f body=ok -f note=ok
gh api -X PATCH repos/o/r/issues/comments/9 -f note=ok
gh api -X PATCH repos/o/r/issues/comments/9
gh api -X PATCH repos/o/r/issues/comments/9 -H Accept:x -f body=ok
gh api -X PATCH repos/o/r/issues/comments/9 --input body.json
gh api -X PATCH repos/o/r/issues/comments/9 extra -f body=ok
gh api -X PATCH repos/o/r/issues/comments/x9 -f body=ok
gh api -X PATCH repos/o/r/issues/9 -f body=ok"
while IFS= read -r cmd; do
  check "denies $cmd plainly, as mentat api does not take it" '[ "$(reason "$cmd")" = "$plain" ]'
  check "mentat api refuses as a usage error what the hook refuses plainly: ${cmd#gh }" '(cd "$root/work" && mentat ${cmd#gh }) >/dev/null 2>&1; [ $? = 64 ]'
done <<<"$plain_api"
while IFS= read -r cmd; do
  check "mentat api takes what the hook steers to it: ${cmd#gh }" '(cd "$root/work" && mentat ${cmd#gh }) >/dev/null 2>&1; [ $? = 0 ]'
done <<<"$steered_api"
# Raw gh writes no mentat command takes are refused plainly.
while IFS= read -r cmd; do
  check "denies $cmd plainly" '[ "$(reason "$cmd")" = "$plain" ]'
done <<'EOF'
gh pr review 7 --approve
gh release create v1 --notes ok
gh release edit v1 --notes-file n.md
gh api -X PATCH repos/o/r/issues/7 -f title=x
gh api -X POST repos/o/r/issues/7/comments -f body=ok
gh api repos/o/r/issues/7/comments -f body=ok
gh api repos/o/r/issues/7/comments --input body.json
gh api -X DELETE repos/o/r/issues/comments/9
gh api -X PUT repos/o/r/pulls/5/merge
gh api graphql -f query='mutation { addComment(input: {body: "x"}) { clientMutationId } }'
gh api graphql -F query=@mutation.graphql
gh api graphql -F query=@- < query.graphql
gh api graphql --input query.json
gh api graphql -f query="$Q"
gh api graphql -f query='query { viewer { login } }' --input more.json
gh api repos/o/r/issues/7/comments -F"$FIELD"
gh api repos/o/r/issues/7/comments -f"$FIELD"
gh api graphql -f"$FIELD"
EOF
# A write whose name, group, command or method is not written out may be one.
while IFS= read -r cmd; do
  check "denies as it cannot tell: $cmd" '[ "$(reason "$cmd")" = "$unsure" ]'
done <<'EOF'
V=comment; gh pr $V 7 --body ok
M=POST; gh api -X $M repos/o/r/issues/7/comments
gh api -X"$M" repos/o/r/issues/7/comments
G=gh; $G pr comment 7 --body ok
gh "$GROUP" comment 7
EOF

# The shell is read as it runs: commands after separators, in subshells, $( ) and <( ),
# after wrappers, assignments and keywords, quoted or split however the shell joins them.
while IFS= read -r cmd; do
  check "denies a gh write the shell runs: ${cmd//$'\n'/ \\n }" '[ "$(decision "$(printf "$cmd")")" = deny ]'
done <<'EOF'
command gh pr comment 7 --body ok
env GH_PAGER= gh pr comment 7 --body ok
env -i PATH=/bin gh pr comment 7 --body ok
X=1 gh pr comment 7 --body ok
nohup gh pr comment 7 --body ok
time gh pr comment 7 --body ok
exec gh pr comment 7 --body ok
/usr/local/bin/gh pr comment 7 --body ok
echo x && gh pr comment 7 --body ok
false || gh pr comment 7 --body ok
echo x; gh pr comment 7 --body ok
echo x & gh pr comment 7 --body ok
echo x | gh pr comment 7 -F -
echo x |& gh pr comment 7 -F -
(cd sub && gh pr comment 7 -F x.md)
x=$(gh pr comment 7 --body ok)
echo "$(gh pr comment 7 --body ok)"
echo "a $(echo "$(gh pr comment 7 --body ok)")"
diff <(gh pr comment 7 --body ok) x.md
f() { gh pr comment 7 --body ok; }; f
if true; then gh pr comment 7 --body ok; fi
while false; do gh pr comment 7 --body ok; done
! gh pr comment 7 --body ok
{ gh pr comment 7 --body ok; }
gh "pr" comment 7 --body ok
gh p''r comment 7 --body ok
gh $'pr' comment 7 --body ok
gh pr comment 7 --body about\\ stub\\codename
gh pr\\\n comment 7 --body ok
gh pr comment 7 \\\n  --body ok
> out.txt gh pr comment 7 --body ok
gh pr comment 7 --body ok 2>&1 >/dev/null
gh api -XPOST repos/o/r/issues/7/comments
gh api --method post repos/o/r/issues/7/comments
gh api repos/o/r/x -f body=ok -X GET; gh api repos/o/r/issues/7/comments -f body=x
n=$((1<<4))\ngh pr comment 7 --body ok
(( x = 1 << 4 ))\ngh pr comment 7 --body ok
echo "ends with $' here"; gh pr comment 7 --body "it's ok"
cat > x.md <<'END'\nclean\nEND\ngh pr create -t t -F x.md
cat <<'END' | gh pr comment 7 -F -\nclean\nEND
gh pr create --title t --body "$(cat <<'END'\nit's "quoted" and `ticked`\nEND\n)"
EOF
# Reads, mentat's own commands, and gh named only in data are allowed with no output.
while IFS= read -r cmd; do
  check "allows: ${cmd//$'\n'/ \\n }" '[ -z "$(output "$(printf "$cmd")" 2>&1)" ]'
done <<'EOF'
gh pr view 7
gh pr view 7 --json title --jq stubcodename
gh pr list --search stubcodename
gh pr diff 7
gh pr ready 7
gh pr checks 7
gh issue view 7
gh release view v1 --json body -q stubcodename
gh api user
gh api repos/o/r/issues --jq stubcodename
gh api -X GET search/issues -f q=stubcodename
gh api repos/o/r/x -f q=stubcodename -X GET
gh api repos/o/r/x -f q=stubcodename -XGET
gh api --method=get repos/o/r/x -F per_page=5
gh api graphql -f query='query { viewer { login } }'
gh api graphql -f query='{ viewer { login } }' -f note=stubcodename -f o="$OWNER"
gh api graphql -F query='query { repository(owner: "o", name: "r") { id } }'
gh api graphql -X POST -f query='query { viewer { login } }'
gh api graphql -F query=@query.graphql
gh api graphql --field=query=@query.graphql -F owner=o
gh api graphql -f query=@query.graphql
gh run "$CMD" 7
G=gh; $G pr view 7
gh pr view 7 > /Users/stubperson/out.txt
echo "gh pr create --title x"
echo gh pr create --title x
git commit -m "fix: handle gh pr comment in the hook"
grep -rn "gh pr create --title" /Users/stubperson/x
rg -n 'gh issue comment ' /Users/stubperson/x
echo "gh pr edit 7 --body x" >> /Users/stubperson/notes.txt
# don't run gh pr comment 7 --body x\ngh pr view 7
cat > notes.md <<'END'\ngh pr create --title x --body stubcodename\nEND
cat > notes.md <<-END\n\tgh issue comment 7 --body x\n\tEND\ngh pr view 7
[[ -f x.md && -s x.md ]] && gh pr view 7
mentat pr create --title t --body-file x.md
mentat pr comment 7 --body "about stubcodename"
mentat issue close 7 --comment x
mentat api --method PATCH repos/o/r/issues/comments/9 -F body=@x.md
mentat pr view 7 --json title
mentat review 7
EOF
# A graphql query in a file is read when the hook runs, from the working folder; one it cannot
# read then, as one the same call writes, is denied, saying to write it in an earlier call.
check "allows a graphql query file named by its full path" '[ -z "$(output "gh api graphql -F query=@$root/work/query.graphql" "$root" 2>&1)" ]'
check "denies a graphql mutation file named by its full path" '[ "$(reason "gh api graphql -F query=@$root/work/mutation.graphql" "$root")" = "$plain" ]'
check "denies a graphql query file that is missing, saying to write it in an earlier call" '[ "$(reason "gh api graphql -F query=@missing.graphql")" = "$q_missing" ]'
check "denies a graphql query file written in the same call, as it is missing when the hook runs" \
  '[ "$(reason "$(printf "cat > new.graphql <<END\nquery { viewer { login } }\nEND\ngh api graphql -F query=@new.graphql")")" = "$q_missing" ]'
chmod 000 "$root/work/query.graphql"
check "denies a graphql query file it cannot read, saying to write it in an earlier call" '[ "$(reason "gh api graphql -F query=@query.graphql")" = "$q_missing" ]'
chmod 644 "$root/work/query.graphql"
{ printf 'query { viewer { login } }\n'; head -c 1000001 /dev/zero | tr '\0' ' '; } >"$root/work/big.graphql"
check "denies plainly a graphql query file over 1 MB" '[ "$(reason "gh api graphql -F query=@big.graphql")" = "$plain" ]'
other_tool() { jq -n '{tool_name: "Read", tool_input: {command: "gh pr comment 7 --body stubcodename", file_path: "/Users/stubperson/x"}}' | "$hook" 2>&1; }
check "an unrelated tool is allowed with no output" '[ -z "$(other_tool)" ]'
check "a raw gh write is denied whatever the word list holds, and the list is not read for Bash" \
  'rm -f "$CFG" && [ "$(decision "gh pr comment 7 --body ok")" = deny ] && printf "[" >"$CFG" && [ "$(decision "gh pr comment 7 --body ok")" = deny ] && [ -z "$(output "mentat pr comment 7 --body ok" 2>&1)" ] && [ -z "$(output "gh pr view 7" 2>&1)" ]'
reset

# Version skew: a mentat pr, issue or api write runs only with a mentat that checks its text
# when it runs: the one on PATH, or the path the command names.
mkdir "$root/jqonly"; ln -s "$(command -v jq)" "$root/jqonly/jq"
check "denies a mentat write when the mentat on PATH lacks the run-time check, saying to update" \
  '[ "$(PATH="$root/old:$PATH" reason "mentat pr create --title t --body-file x.md")" = "$skew" ] && [ "$(PATH="$root/old:$PATH" decision "mentat api --method PATCH repos/o/r/issues/comments/9 -F body=@x.md")" = deny ]'
check "allows a mentat read, and its other commands, with a mentat lacking the run-time check" \
  '[ -z "$(PATH="$root/old:$PATH" output "mentat pr view 7 --json title" 2>&1)" ] && [ -z "$(PATH="$root/old:$PATH" output "mentat review 7" 2>&1)" ]'
check "denies a mentat write when no mentat can be found" '[ "$(PATH="$root/jqonly:/usr/bin:/bin" reason "mentat pr comment 7 --body ok")" = "$skew" ]'
check "reads the mentat a written path names, from the working folder too" \
  '[ "$(reason "$root/old/mentat pr comment 7 --body ok")" = "$skew" ] && [ -z "$(output "$root_dir/bin/mentat pr comment 7 --body ok" 2>&1)" ] && [ -z "$(output "bin/mentat issue comment 7 --body ok" "$root_dir" 2>&1)" ] && [ "$(reason "old/mentat pr comment 7 --body ok" "$root")" = "$skew" ]'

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
check "denies a word starting with a dash, one with a space, and a last line with no newline" \
  '[ "$(mcp_decision mcp__github__add_issue_comment "$(body "a -DASHWORD b")")" = deny ] && [ "$(mcp_decision mcp__github__add_issue_comment "$(body "Two Words")")" = deny ] && [ "$(mcp_decision mcp__github__add_issue_comment "$(body LASTWORD)")" = deny ]'
check "a blank line and a comment in the list match nothing" '[ -z "$(mcp mcp__github__add_issue_comment "$(body "about commentword")")" ] && [ -z "$(mcp mcp__github__add_issue_comment "$(body "# a b")")" ]'

# Home paths written out, by any name.
while IFS= read -r p; do
  check "denies a home path written out: $p" '[ "$(mcp_reason mcp__github__add_issue_comment "$(body "see $p")")" = "$path_hit" ]'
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
  check "allows text that only looks like a home path: $p" '[ -z "$(mcp mcp__github__add_issue_comment "$(body "see $p")")" ]'
done <<'NOTPATHS'
/Users/<name>/
https://example.com/home/stubpage/
/Users
a~/b
~/notes.md
/home/runner/work/repo
/Users/Shared/x
/Users/you/x
/home/me/x
/Users/user/x
/home/username/x
/Users/name/x
/Users/runner/work/r/r
/home/linuxbrew/.linuxbrew/bin/jq
/home/ubuntu/app
/home/node/app
/home/vscode/x
/home/ec2-user/x
NOTPATHS
check "denies the home folder at the end of the text or before a non-word character" \
  '[ "$(HOME=/stubroot mcp_decision mcp__github__add_issue_comment "$(body "in /stubroot")")" = deny ] && [ "$(HOME=/stubroot mcp_decision mcp__github__add_issue_comment "$(body "(/STUBROOT)")")" = deny ] && [ -z "$(HOME=/stubroot mcp mcp__github__add_issue_comment "$(body "see docs/stubroot.md and /stubroots/x")")" ]'

# The word list: MENTAT_PRIVATE_WORDS alone. A missing list is an empty one.
no_list="Mentat: the private word list could not be read ("
reset; rm "$CFG"
check "no settings file: a word is allowed, a home path is still denied" '[ -z "$(mcp mcp__github__add_issue_comment "$word_body" 2>&1)" ] && [ "$(mcp_decision mcp__github__add_issue_comment "$nested_path")" = deny ]'
reset; printf '{}\n' >"$CFG"
check "a settings file without MENTAT_PRIVATE_WORDS: a word is allowed with no output" '[ -z "$(mcp mcp__github__add_issue_comment "$word_body" 2>&1)" ]'
# The old word list file is never read: beside an empty list, alone, and beside a settings file
# that cannot be read, where an MCP write is refused, naming the list.
reset; words ''; printf 'StubCodename\n' >"$OLD"
check "an empty list beside the old word list file: its word is allowed" '[ -z "$(mcp mcp__github__add_issue_comment "$word_body" 2>&1)" ]'
reset; rm "$CFG"; printf 'StubCodename\n' >"$OLD"
check "the old word list file alone is not read" '[ -z "$(mcp mcp__github__add_issue_comment "$word_body" 2>&1)" ]'
reset; printf '{"MENTAT_PRIVATE_WORDS": [' >"$CFG"
check "a settings file that is not JSON beside the old file: an MCP write is refused, naming the list and MENTAT_PRIVATE_WORDS, not the old file" \
  'r=$(mcp_reason mcp__github__add_issue_comment "$clean_body") && case "$r" in "$no_list"*"config.json is not valid JSON"*MENTAT_PRIVATE_WORDS*) true ;; *) false ;; esac && case "$r" in *private-words*) false ;; *) true ;; esac'
reset; printf '{"MENTAT_PRIVATE_WORDS": ["stubcodename"], "MENTAT_PRIVATE_WORDS": []}' >"$CFG"
check "MENTAT_PRIVATE_WORDS set twice: an MCP write is refused, naming the key set twice" 'case "$(mcp_reason mcp__github__add_issue_comment "$word_body")" in "$no_list"*"sets MENTAT_PRIVATE_WORDS twice"*) true ;; *) false ;; esac'
reset; chmod 000 "$CFG"
check "an unreadable settings file: an MCP write is refused" 'case "$(mcp_reason mcp__github__add_issue_comment "$clean_body")" in "$no_list"*"config.json is unreadable"*) true ;; *) false ;; esac'
chmod 600 "$CFG"; rm -f "$OLD"
reset; words 'exact:StubExact\n'
check "a marked entry is denied only in its case and as a whole word" '[ "$(mcp_decision mcp__github__add_issue_comment "$(body "about StubExact")")" = deny ] && [ -z "$(mcp mcp__github__add_issue_comment "$(body "about stubexact")")" ] && [ -z "$(mcp mcp__github__add_issue_comment "$(body "about StubExacts")")" ]'
reset
long=$(printf 'stubcodename\n%0100000d\n%0100000d' 0 0)
check "a hit early in a long text is denied under pipefail" '[ "$(mcp_decision mcp__github__add_issue_comment "$(body "$long")")" = deny ]'

# What it prints: a deny with the category, never an ask, never the match.
check "the reason names the category, for a word and a path" '[ "$(mcp_reason mcp__github__add_issue_comment "$word_body")" = "$word_hit" ] && [ "$(mcp_reason mcp__github__add_issue_comment "$nested_path")" = "$path_hit" ]'
check "the output is a PreToolUse deny" 'output "gh pr comment 7 --body ok" | jq -e ".hookSpecificOutput.hookEventName == \"PreToolUse\" and .hookSpecificOutput.permissionDecision == \"deny\"" >/dev/null'
check "nothing printed repeats the match" '! mcp mcp__github__add_issue_comment "$(body "StubCodename at /Users/stubperson/x")" | grep -qiF -e stubcodename -e stubperson && ! output "gh pr comment 7 --body \"StubCodename at /Users/stubperson/x\"" | grep -qiF -e stubcodename -e stubperson'
check "the hook never asks" '! grep -q "\"ask\"" "$hook"'

# Limits: a command over 50 KB or 6,000 steps outside heredocs, or nesting over 100 levels,
# is allowed unchecked with a note.
# unchecked <command> <note>: the hook allows the command with that note on stderr.
unchecked() { out=$(output "$1" 2>"$STUB/err"); rc=$?; [ "$rc" = 0 ] && [ -z "$out" ] && grep -q "^mentat-public-text: .*$2.*allowed unchecked" "$STUB/err"; }
wide=$(head -c 60000 /dev/zero | tr '\0' x)
check "allows a command over 50 KB outside heredocs, with a note" 'unchecked "gh pr comment 7 --body \"$wide\"" "over 50 KB"'
heredoc=$(printf 'cat > x.md <<END\n%s\nEND\ngh pr comment 7 --body ok' "$wide")
check "denies a gh write after a heredoc over 50 KB" '[ "$(decision "$heredoc")" = deny ]'
many=$(printf 'a %.0s' $(seq 7000))
check "allows a command with too many steps to read, with a note" 'unchecked "echo $many; gh pr comment 7 --body ok" "over 6000 steps"'
# nested <levels>: a command with that many nested $( ) before a gh write.
nested() { printf 'x=%s1%s; gh pr comment 7 --body ok' "$(printf '$(echo %.0s' $(seq "$1"))" "$(printf ')%.0s' $(seq "$1"))"; }
check "denies a gh write after 100 nested levels" '[ "$(decision "$(nested 100)")" = deny ]'
check "allows a command nested 101 levels deep, with a note" 'unchecked "$(nested 101)" "nested over 100 levels"'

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
check "never runs gh itself" '[ ! -f "$STUB/gh_calls" ]'

# End to end: a body file written and posted with mentat pr create in one call passes the
# hook; mentat then sends a clean body to gh and refuses one holding a listed word, writing
# nothing.
# The work folder is a checkout on a branch, which pr create without --head names.
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$root/work"
git -C "$root/work" symbolic-ref HEAD refs/heads/example-branch
# e2e <body line>: the hook's output for the call, then the call run in the work folder.
e2e() {
  local c
  c=$(printf "cat > body.md <<'EOF'\n%s\nEOF\nmentat pr create --title Example --body-file body.md" "$1")
  rm -f "$STUB/gh_calls" "$STUB/sent"
  e2e_out=$(output "$c" 2>&1)
  (cd "$root/work" && bash -c "$c") >/dev/null 2>"$STUB/e2e_err"
  e2e_rc=$?
}
e2e "Clean text."
check "a body file written and posted with mentat pr create in one call passes the hook, and its clean body reaches gh" \
  '[ -z "$e2e_out" ] && [ "$e2e_rc" = 0 ] && grep -q "^pr create --title Example --body-file " "$STUB/gh_calls" && [ "$(cat "$STUB/sent")" = "Clean text." ]'
e2e "About StubCodename."
check "a body file holding a listed word, written and posted in one call, passes the hook and is refused by mentat, writing nothing" \
  '[ -z "$e2e_out" ] && [ "$e2e_rc" = 1 ] && ! grep -q "^pr create" "$STUB/gh_calls" && [ ! -f "$STUB/sent" ] && grep -q "for a public repository holds a configured private name" "$STUB/e2e_err"'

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
