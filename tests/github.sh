#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for Mentat's GitHub transport (lib/github.sh) and the mentat pr, issue and
# api commands, under /bin/bash (macOS's bash 3.2). The gh backend runs a stub gh that
# records its arguments; the token backend runs a stub curl that records its arguments, the
# header it reads on standard input and each request body, and answers from a fixed table,
# with fake token helpers. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

top="$(cd "$(dirname "$0")/.." && pwd)"
mentat="$top/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub dir"
mkdir -p "$STUB" "$root/bin" "$root/home" "$root/repo" "$root/helpers"
export HOME="$root/home" GIT_CONFIG_GLOBAL="$root/gitconfig" GIT_CONFIG_NOSYSTEM=1
: >"$GIT_CONFIG_GLOBAL"
failures=0
check() { if eval "$2"; then printf 'PASS: github %s\n' "$1"; else printf 'FAIL: github %s\n' "$1"; failures=$((failures + 1)); fi; }

READ_TOKEN=stub-read-token-1111
PUB_TOKEN=stub-publish-token-2222
# The token helpers give curl its header on their pipe, as the ones mentat-git writes do.
printf '#!/bin/sh\n[ "$1" = header ] || exit 1\nprintf '"'"'Authorization: Bearer %%s\\n'"'"' %s\n' "$READ_TOKEN" >"$root/helpers/read"
printf '#!/bin/sh\n[ "$1" = header ] || exit 1\nprintf '"'"'Authorization: Bearer %%s\\n'"'"' %s\n' "$PUB_TOKEN" >"$root/helpers/publish"
chmod +x "$root/helpers/read" "$root/helpers/publish"

# gh: records each call's arguments, one call per line, and answers api user and a pr view.
# A repository's visibility read answers true for one under private-org, or any while
# $STUB/private exists, and fails while $STUB/no-visibility exists. A --body-file or a
# body=@ field's text is kept in $STUB/sent, as gh reads it.
cat >"$root/bin/gh" <<'STUBEOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB/gh"
prev=""
for a in "$@"; do
  case "$prev:$a" in --body-file:* | -F:/* | *:body=@* | *:--field=body=@*) f=${a#--field=}; f=${f#body=@}; cat -- "$f" >"$STUB/sent" 2>/dev/null ;; esac
  prev=$a
done
case "$*" in
  "api user --jq .login") echo gh-account-example ;;
  "repo view"*"--json isPrivate --jq .isPrivate" | "api repos/"*" --jq .private")
    [ ! -f "$STUB/no-visibility" ] || exit 1
    case "$*" in *private-org/*) echo true ;; *) if [ -f "$STUB/private" ]; then echo true; else echo false; fi ;; esac ;;
  *) echo gh-stub-output ;;
esac
STUBEOF

# curl: records its arguments and the request as "<method> <url> <token>" (read, publish
# or none, from the header on standard input), each body after "--- <url>", and answers
# from the table below; any other request is a 404.
cat >"$root/bin/curl" <<'STUBEOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB/curl-argv"
method=GET out="" hdr="" data="" url="" accept="" auth=none
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift 2 ;;
    -o) out=$2; shift 2 ;;
    -D) hdr=$2; shift 2 ;;
    -w | --proto | --max-redirs | --connect-timeout) shift 2 ;;
    --data-binary) data=${2#@}; shift 2 ;;
    -H)
      case "$2" in
        @-) in=$(cat); case "$in" in *stub-read-token-1111*) auth=read ;; *stub-publish-token-2222*) auth=publish ;; esac ;;
        Accept:*) accept=${2#Accept: } ;;
      esac
      shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
printf '%s %s %s\n' "$method" "$url" "$auth" >>"$STUB/requests"
body=""
[ -z "$data" ] || { body=$(cat "$data"); printf -- '--- %s\n%s\n' "$url" "$body" >>"$STUB/bodies"; }
api=https://api.github.com repo=$api/repos/example-org/example-repo
code=200 link="" extra="" reply='{}'
# The publish token can push to the repositories below that report it; the read token cannot.
push=false; [ "$auth" != publish ] || [ -f "$STUB/no-push" ] || push=true
# While $STUB/revoke-on-read exists, the publish token loses push when the read token reads a
# repository (as the public-text check does).
[ ! -f "$STUB/revoke-on-read" ] || [ "$auth $method" != "read GET" ] || case "$url" in "$api"/repos/*/*/*) ;; "$api"/repos/*) : >"$STUB/no-push" ;; esac
case "$method $url" in
  "GET $api/user") extra='X-OAuth-Scopes: repo, workflow' reply='{"login":"publisher-example"}' ;;
  "GET $repo") reply='{"full_name":"example-org/example-repo","name":"example-repo","private":false,"default_branch":"main","html_url":"https://github.com/example-org/example-repo","owner":{"login":"example-org","node_id":"O_1"},"permissions":{"push":'"$push"'}}' ;;
  "GET $repo/issues/5/comments") link="<$repo/issues/5/comments?page=2>; rel=\"next\", <$repo/issues/5/comments?page=2>; rel=\"last\""; reply='[{"id":1}]' ;;
  "GET $repo/issues/5/comments?page=2") reply='[{"id":2}]' ;;
  "GET $repo/issues/6/comments") link='<https://elsewhere.example/repos/x/y/issues/6/comments?page=2>; rel="next"'; reply='[{"id":3}]' ;;
  "GET $repo/issues/7") reply='{"id":7007,"number":7}' ;;
  "GET $api/repos/third-org/third-repo/issues/9") reply='{"id":9009,"number":9}' ;;
  "GET $repo/pulls/5")
    if [ "$accept" = application/vnd.github.diff ]; then reply='diff --git a/x b/x'; else reply='{"node_id":"PR_example5","html_url":"https://github.com/example-org/example-repo/pull/5"}'; fi ;;
  "POST $repo/issues/5/comments") code=201 reply='{"html_url":"https://github.com/example-org/example-repo/pull/5#issuecomment-11"}' ;;
  "GET $api/repos/private-org/private-repo") reply='{"full_name":"private-org/private-repo","private":true,"default_branch":"main","permissions":{"push":'"$push"'}}' ;;
  # Another's repository, which the publish token cannot push to.
  "GET $api/repos/other-org/other-repo") reply='{"full_name":"other-org/other-repo","private":false,"default_branch":"main","permissions":{"push":false}}' ;;
  "POST $api/repos/private-org/private-repo/issues/5/comments") code=201 reply='{"html_url":"https://github.com/private-org/private-repo/issues/5#issuecomment-12"}' ;;
  "POST $repo/pulls") code=201 reply='{"html_url":"https://github.com/example-org/example-repo/pull/8"}' ;;
  "PATCH $repo/pulls/5" | "PATCH $repo/issues/5") reply='{"html_url":"https://github.com/example-org/example-repo/issues/5"}' ;;
  "PATCH $repo/issues/comments/9") reply='{"id":9}' ;;
  "POST $repo/pulls/5/comments/77/replies") code=201 reply='{"id":78,"html_url":"https://github.com/example-org/example-repo/pull/5#discussion_r78"}' ;;
  "POST $repo/pulls/5/requested_reviewers" | "POST $repo/issues/5/labels" | "POST $repo/issues/5/dependencies/blocked_by") code=201 ;;
  "POST $api/graphql")
    case "$body" in
      *markPullRequestReadyForReview*) reply='{"data":{"markPullRequestReadyForReview":{"pullRequest":{"isDraft":false}}}}' ;;
      *pullRequests\(*) reply='{"data":{"repository":{"pullRequests":{"nodes":[{"number":5,"state":"OPEN","headRefOid":"abc123"}]}}}}' ;;
      *pullRequest\(*) reply='{"data":{"repository":{"pullRequest":{"state":"MERGED","headRefOid":"abc123","author":{"__typename":"User","login":"author-example","id":"U_1","name":"A"},"mergedBy":{"__typename":"Bot","login":"merger-example","id":"B_1"},"reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"User","login":"owner-example"}}]},"closingIssuesReferences":{"nodes":[{"number":3,"repository":{"name":"example-repo","owner":{"login":"example-org"}}}]}}}}}' ;;
      *issue\(*) reply='{"data":{"repository":{"issue":{"title":"Example","state":"CLOSED","stateReason":"DUPLICATE","blockedBy":{"nodes":[{"number":7,"url":"https://github.com/example-org/example-repo/issues/7"}],"totalCount":1}}}}}' ;;
      *) code=400 reply='{"message":"unexpected query"}' ;;
    esac ;;
  *) code=404 reply='{"message":"Not Found"}' ;;
esac
[ -z "$hdr" ] || { printf 'HTTP/2 %s\r\n' "$code"; [ -z "$link" ] || printf 'link: %s\r\n' "$link"; [ -z "$extra" ] || printf '%s\r\n' "$extra"; printf '\r\n'; } >"$hdr"
if [ -n "$out" ]; then printf '%s' "$reply" >"$out"; else printf '%s' "$reply"; fi
printf '%s' "$code"
STUBEOF
chmod +x "$root/bin/gh" "$root/bin/curl"
export PATH="$root/bin:$PATH"

git -C "$root/repo" init -q && git -C "$root/repo" remote add origin https://github.com/example-org/example-repo.git
printf 'Body text.\n' >"$root/body file"
# The account home the tokens' writes read their private word list from, as mentat-git's is.
acct="$root/account home"
mkdir -p "$acct/.config/mentat"
printf '{"MENTAT_PRIVATE_WORDS": ["StubPrivateWord"]}\n' >"$acct/.config/mentat/config.json"

reset() { rm -f "$STUB/gh" "$STUB/curl-argv" "$STUB/requests" "$STUB/bodies" "$STUB/sent"; }
# tok <gh arguments>...: the transport with the token backend selected, in the stub
# repository; stdout in $root/out, stderr in $root/err; prints the exit status.
tok() {
  reset
  (cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" || exit 70; github_use_tokens "$2" "$3" "$4" || exit 71; shift 4; gh_call "$@"' _ \
    "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "$@") >"$root/out" 2>"$root/err"
  echo $?
}
# own <gh arguments>...: as tok, through gh_own_post, as Mentat's own review and build-record
# posts go.
own() {
  reset
  (cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" || exit 70; github_use_tokens "$2" "$3" "$4" || exit 71; shift 4; gh_own_post "$@"' _ \
    "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "$@") >"$root/out" 2>"$root/err"
  echo $?
}
no_write() { ! grep -qv '^GET ' "$STUB/requests" 2>/dev/null; }
# cmd <mentat arguments>...: bin/mentat under bash 3.2 in the stub repository.
cmd() {
  reset
  (cd "$root/repo" && /bin/bash "$mentat" "$@") >"$root/out" 2>"$root/err"
  echo $?
}
requests_are() { [ "$(cat "$STUB/requests" 2>/dev/null)" = "$1" ]; }
# The read of the repository with the publish token that comes right before each write, as
# GitHub must report that token can push to it then.
pg="GET https://api.github.com/repos/example-org/example-repo publish"
no_token_in_args() { ! grep -qF -e "$READ_TOKEN" -e "$PUB_TOKEN" "$STUB/curl-argv" "$root/out" "$root/err" 2>/dev/null; }

# Identity: the gh backend asks gh; the token backend asks GitHub with the publish token,
# the account that posts the comments it matches.
rc=$(reset; cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && gh_login' _ "$top" 2>"$root/err" >"$root/out"; echo $?)
check "gh_login asks gh by default" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = gh-account-example ] && [ "$(cat "$STUB/gh")" = "api user --jq .login" ] && [ ! -f "$STUB/requests" ]'
rc=$(reset; cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && github_use_tokens "$2" "$3" "$4" && gh_login' _ "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" 2>"$root/err" >"$root/out"; echo $?)
check "gh_login with tokens reads the publishing account's login with the publish token" \
  '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = publisher-example ] && requests_are "GET https://api.github.com/user publish" && [ ! -f "$STUB/gh" ] && no_token_in_args'

# The environment cannot select the token backend: the switch is set when the file is sourced.
reset
(cd "$root/repo" && env gh_backend=tokens gh_read_helper="$root/helpers/read" gh_publish_helper="$root/helpers/publish" \
  github_backend=tokens /bin/bash "$mentat" pr view 5 --json state) >"$root/out" 2>"$root/err"
check "the environment cannot select the token backend" '[ "$(cat "$STUB/gh")" = "pr view 5 --json state" ] && [ ! -f "$STUB/requests" ]'
rc=$(cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && github_use_tokens "$2/missing" "$3" "$4"' _ "$top" "$root/helpers" "$root/helpers/publish" "$acct" 2>/dev/null; echo $?)
check "github_use_tokens refuses a helper that is not a runnable file" '[ "$rc" != 0 ]'
rc=$(cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && github_use_tokens "$2" "$3"' _ "$top" "$root/helpers/read" "$root/helpers/publish" 2>/dev/null; echo $?)
check "github_use_tokens refuses with no account home for the write path's lists" '[ "$rc" != 0 ]'

# Reads take the read token, writes the publish token, and no token is in any argument.
rc=$(tok api --paginate repos/example-org/example-repo/issues/5/comments)
check "api --paginate follows rel=next on api.github.com with the read token" \
  '[ "$rc" = 0 ] && [ "$(jq -cs "add" "$root/out")" = "[{\"id\":1},{\"id\":2}]" ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/issues/5/comments read
GET https://api.github.com/repos/example-org/example-repo/issues/5/comments?page=2 read" && no_token_in_args'
rc=$(tok api --paginate repos/example-org/example-repo/issues/6/comments)
check "api --paginate refuses a next page off api.github.com" \
  '[ "$rc" != 0 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/issues/6/comments read" && grep -q "api.github.com" "$root/err"'
rc=$(tok api repos/example-org/example-repo --jq .default_branch)
check "api --jq filters the reply" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = main ]'
rc=$(tok api -i user)
check "api -i prints the reply's headers, then a blank line and its body, as gh does" \
  '[ "$rc" = 0 ] && grep -q "^X-OAuth-Scopes: repo, workflow" "$root/out" && [ "$(tail -n 1 "$root/out")" = "{\"login\":\"publisher-example\"}" ] && requests_are "GET https://api.github.com/user publish"'
rc=$(tok api repos/example-org/example-repo/missing)
check "api fails on an HTTP error, saying so" '[ "$rc" = 1 ] && grep -q "Not Found (HTTP 404)" "$root/err"'
rc=$(tok api --method PATCH repos/example-org/example-repo/issues/comments/9 -F "body=@$root/body file")
check "api PATCH of a comment sends the file's text with the publish token" \
  '[ "$rc" = 0 ] && requests_are "$pg
PATCH https://api.github.com/repos/example-org/example-repo/issues/comments/9 publish" && [ "$(sed -n 2p "$STUB/bodies" | jq -r .body)" = "Body text." ] && no_token_in_args'
rc=$(tok api --method POST repos/example-org/example-repo/pulls/5/comments/77/replies -F "body=@$root/body file")
check "api POST of a review-thread reply sends the file's text with the publish token" \
  '[ "$rc" = 0 ] && requests_are "$pg
POST https://api.github.com/repos/example-org/example-repo/pulls/5/comments/77/replies publish" && [ "$(sed -n 2p "$STUB/bodies" | jq -r .body)" = "Body text." ] && no_token_in_args'
rc=$(tok pr view 5 --json state,headRefOid,author,mergedBy,reviewRequests,closingIssuesReferences)
check "pr view reads through GraphQL with the read token, shaped like gh's --json" \
  '[ "$rc" = 0 ] && requests_are "POST https://api.github.com/graphql read" &&
   [ "$(jq -c "[.state, .headRefOid, .author.login, .author.is_bot, .mergedBy.login, .mergedBy.is_bot, .reviewRequests[0].login, (.closingIssuesReferences[0] | \"\(.repository.owner.login)/\(.repository.name)#\(.number)\")]" "$root/out")" = "[\"MERGED\",\"abc123\",\"author-example\",false,\"merger-example\",true,\"owner-example\",\"example-org/example-repo#3\"]" ] &&
   grep -q "\"owner\":\"example-org\"" "$STUB/bodies" && ! grep -q "title" "$STUB/bodies" && no_token_in_args'
rc=$(tok pr view 5 --json headRefOid --jq .headRefOid)
check "pr view --jq prints the field" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = abc123 ]'
rc=$(tok pr list --head feat/example --state all --json number,state,headRefOid)
check "pr list reads through GraphQL with the read token" \
  '[ "$rc" = 0 ] && [ "$(jq -c ".[0].number" "$root/out")" = 5 ] && requests_are "POST https://api.github.com/graphql read" && grep -q "feat/example" "$STUB/bodies" && grep -q "MERGED" "$STUB/bodies"'
rc=$(tok issue view https://github.com/example-org/example-repo/issues/4 --json blockedBy,stateReason,title)
check "issue view by URL reads blockedBy and the duplicate state reason" \
  '[ "$rc" = 0 ] && [ "$(jq -c "[.title, .stateReason, .blockedBy.nodes[0].number, .blockedBy.totalCount]" "$root/out")" = "[\"Example\",\"DUPLICATE\",7,1]" ] && requests_are "POST https://api.github.com/graphql read" && grep -q "enableDuplicate" "$STUB/bodies"'
rc=$(tok repo view --json nameWithOwner --jq .nameWithOwner)
check "repo view reads the repository of origin" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = example-org/example-repo ] && requests_are "GET https://api.github.com/repos/example-org/example-repo read"'
rc=$(tok pr diff 5)
check "pr diff reads the diff with the read token" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "diff --git a/x b/x" ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/5 read"'
rc=$(tok pr comment 5 --body-file "$root/body file")
check "pr comment posts the file with the publish token and prints the comment's URL" \
  '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "https://github.com/example-org/example-repo/pull/5#issuecomment-11" ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/5 read
$pg
POST https://api.github.com/repos/example-org/example-repo/issues/5/comments publish" && [ "$(sed -n 2p "$STUB/bodies" | jq -r .body)" = "Body text." ] && no_token_in_args'
# Comments and closes go to the endpoint issues share, so a pr command first reads that the
# number is a pull request, as gh does, and writes nothing on an issue.
rc=$(tok pr comment 7 --body-file "$root/body file")
check "pr comment on an issue's number sends no write" '[ "$rc" = 1 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/7 read"'
rc=$(tok pr close 7 --comment "Closing.")
check "pr close --comment on an issue's number sends no write" '[ "$rc" = 1 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/7 read"'
rc=$(tok pr comment https://github.com/example-org/example-repo/issues/7 --body-file "$root/body file")
check "pr comment on an issue's URL sends nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/requests" ]'
rc=$(tok pr create --title "Example title" --body-file "$root/body file" --head feat/example)
check "pr create takes the default branch as base and posts with the publish token" \
  '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "https://github.com/example-org/example-repo/pull/8" ] && requests_are "GET https://api.github.com/repos/example-org/example-repo read
$pg
POST https://api.github.com/repos/example-org/example-repo/pulls publish" && [ "$(sed -n 2p "$STUB/bodies" | jq -c "[.title, .head, .base, .body, .draft]")" = "[\"Example title\",\"feat/example\",\"main\",\"Body text.\\n\",false]" ]'
rc=$(tok pr edit 5 --body-file "$root/body file" --add-reviewer owner-example)
check "pr edit updates the body and requests a review with the publish token" \
  '[ "$rc" = 0 ] && requests_are "$pg
PATCH https://api.github.com/repos/example-org/example-repo/pulls/5 publish
$pg
POST https://api.github.com/repos/example-org/example-repo/pulls/5/requested_reviewers publish" && grep -q "\"reviewers\":\[\"owner-example\"\]" "$STUB/bodies"'
rc=$(tok pr ready 5)
check "pr ready marks the pull request ready through GraphQL with the publish token" \
  '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/5 read
$pg
POST https://api.github.com/graphql publish" && grep -q "markPullRequestReadyForReview" "$STUB/bodies" && grep -q "PR_example5" "$STUB/bodies"'
rc=$(tok issue close 5 --reason duplicate)
check "issue close --reason duplicate sends state_reason duplicate with the publish token" \
  '[ "$rc" = 0 ] && requests_are "$pg
PATCH https://api.github.com/repos/example-org/example-repo/issues/5 publish" && [ "$(sed -n 2p "$STUB/bodies" | jq -c .)" = "{\"state\":\"closed\",\"state_reason\":\"duplicate\"}" ]'
rc=$(tok issue close 5 --reason "not planned")
check "issue close --reason \"not planned\" sends not_planned" '[ "$rc" = 0 ] && grep -q "\"state_reason\":\"not_planned\"" "$STUB/bodies"'
rc=$(tok issue edit 5 --add-blocked-by 7 --add-label ready)
check "issue edit adds a label and a blocked-by link by the blocker's id" \
  '[ "$rc" = 0 ] && requests_are "$pg
POST https://api.github.com/repos/example-org/example-repo/issues/5/labels publish
GET https://api.github.com/repos/example-org/example-repo/issues/7 read
$pg
POST https://api.github.com/repos/example-org/example-repo/issues/5/dependencies/blocked_by publish" && grep -q "\"issue_id\":7007" "$STUB/bodies"'
# A blocker given by number is in the edited issue's repository, and one given by URL in its own.
git -C "$root/repo" remote set-url origin https://github.com/other-org/other-repo.git
rc=$(tok issue edit https://github.com/example-org/example-repo/issues/5 --add-blocked-by 7)
check "a blocker's number is read in the edited issue's repository, not the checkout's" \
  '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/issues/7 read
$pg
POST https://api.github.com/repos/example-org/example-repo/issues/5/dependencies/blocked_by publish" && grep -q "\"issue_id\":7007" "$STUB/bodies"'
git -C "$root/repo" remote set-url origin https://github.com/example-org/example-repo.git
rc=$(tok issue edit 5 --add-blocked-by https://github.com/third-org/third-repo/issues/9)
check "a blocker's URL is read in its own repository" \
  '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/repos/third-org/third-repo/issues/9 read
$pg
POST https://api.github.com/repos/example-org/example-repo/issues/5/dependencies/blocked_by publish" && grep -q "\"issue_id\":9009" "$STUB/bodies"'
# A body file read only in part, or not at all, fails the write and sends nothing.
mkdir -p "$root/badcat"
printf '#!/bin/sh\nprintf partial\nexit 1\n' >"$root/badcat/cat"
chmod +x "$root/badcat/cat"
rc=$(PATH="$root/badcat:$PATH"; tok pr comment 5 --body-file "$root/body file")
check "a body file that fails part-way through its read fails the write and sends nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/requests" ]'
printf 'Hidden.\n' >"$root/unreadable body"
chmod 000 "$root/unreadable body"
rc=$(tok pr edit 5 --body-file "$root/unreadable body")
check "an unreadable body file fails the write and sends nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/requests" ]'
# Owner and repository names are ones GitHub allows: never . or .., which a request path
# would resolve to another endpoint.
for r in ../x a/.. ./b -x/b x/b/c; do
  rc=$(tok pr diff 5 -R "$r")
  check "-R $r is refused and sends nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/requests" ] && grep -q "not a repository" "$root/err"'
done
rc=$(tok pr diff 5 -R example-org/example-repo)
check "-R with a valid name reads that repository" '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/pulls/5 read"'
# With gh_repo set, as mentat-git sets the repository it checked, that repository, in any
# case, is the only one the tokens reach: another one, however named, is refused and nothing
# is sent; with it unset, another is read as above.
pinned() {
  reset
  (cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" || exit 70; github_use_tokens "$2" "$3" "$4" || exit 71; gh_repo=$5; shift 5; gh_call "$@"' _ \
    "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "${pin:-example-org/example-repo}" "$@") >"$root/out" 2>"$root/err"
  echo $?
}
for a in "issue view 9 --repo third-org/third-repo --json title" "pr diff https://github.com/third-org/third-repo/pull/9" \
  "api repos/third-org/third-repo/issues/9" "api repos/example-org/example-repo/%2e%2e/%2e%2e/third-org/third-repo/issues/9" \
  "api repos/example-org/example-repo-x/issues/9" "api search/issues?q=x" \
  "issue edit 5 --add-blocked-by https://github.com/third-org/third-repo/issues/9"; do
  # shellcheck disable=SC2086 # Each case is its words.
  rc=$(pinned $a)
  check "with gh_repo set, $a is refused and sends nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/requests" ] && grep -q "is not example-org/example-repo, the one repository mentat-git reaches here; nothing sent" "$root/err"'
done
rc=$(pin=Example-Org/Example-Repo pinned api repos/example-org/example-repo/issues/7)
check "with gh_repo set, its own repository named in another case is read" '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/repos/example-org/example-repo/issues/7 read"'
rc=$(pinned issue edit 5 --add-blocked-by 7)
check "with gh_repo set, a blocker in its own repository is read" '[ "$rc" = 0 ] && grep -qx "GET https://api.github.com/repos/example-org/example-repo/issues/7 read" "$STUB/requests"'
rc=$(pinned api -i user)
check "with gh_repo set, api user is read" '[ "$rc" = 0 ] && requests_are "GET https://api.github.com/user publish"'
git -C "$root/repo" remote set-url origin https://github.com/example-org/example-repo.git/
rc=$(tok repo view --json nameWithOwner --jq .nameWithOwner)
check "an origin URL ending .git/ names the repository without .git" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = example-org/example-repo ] && requests_are "GET https://api.github.com/repos/example-org/example-repo read"'
git -C "$root/repo" remote set-url origin https://github.com/example-org/example-repo.git
# The tool the outside review requires is the one the transport runs: gh, or curl with the tokens.
rc=$(cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && gh_needs && github_use_tokens "$2" "$3" "$4" && gh_needs' _ "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" 2>"$root/err" >"$root/out"; echo $?)
check "gh_needs names gh by default and curl with the tokens" '[ "$rc" = 0 ] && [ "$(cat "$root/out")" = "gh
curl" ]'
check "the outside review requires the tool gh_needs names, not gh itself" 'grep -qF "for n in git \"\$(gh_needs)\" jq; do" "$top/plugins/mentat-reviewers/lib/outside.sh" && ! grep -qE "for n in [^;]* gh[ ;]" "$top/plugins/mentat-reviewers/lib/outside.sh"'

# The token write path: every write goes to a repository GitHub, read with the publish token,
# reports that token can push to; its title and body pass the strict public-text check (a hit
# passes only when GitHub reports the repository private), and a comment Mentat's commands did
# not post themselves cannot start with a heading Mentat's reviews and build records reserve.
rc=$(tok issue comment 5 -R other-org/other-repo --body-file "$root/body file")
check "the token write path refuses a repository the publish token cannot push to, read with that token, and sends nothing" \
  '[ "$rc" = 1 ] && no_write && requests_are "GET https://api.github.com/repos/other-org/other-repo publish" && grep -q "GitHub reports the publish token cannot push to other-org/other-repo" "$root/err"'
rc=$(tok api --method PATCH repos/other-org/other-repo/issues/comments/9 -F "body=@$root/body file")
check "the token write path refuses an api comment edit in a repository the publish token cannot push to" '[ "$rc" = 1 ] && no_write && grep -q "cannot push to other-org/other-repo" "$root/err"'
rc=$(tok issue comment 5 -R third-org/third-repo --body-file "$root/body file")
check "the token write path refuses a repository whose permissions cannot be read" '[ "$rc" = 1 ] && no_write && grep -q "Not Found (HTTP 404)" "$root/err"'
rc=$(tok api repos/other-org/other-repo/issues/5/comments)
check "reads need no push permission" '[ "$rc" = 1 ] && requests_are "GET https://api.github.com/repos/other-org/other-repo/issues/5/comments read"'
printf 'Mentions StubPrivateWord here.\n' >"$root/private body"
rc=$(tok issue comment 5 --body-file "$root/private body")
check "the token write path refuses a private word in a body for a public repository before it reads push permission, sends nothing" \
  '[ "$rc" = 1 ] && no_write && requests_are "GET https://api.github.com/repos/example-org/example-repo read" && grep -q "the body for a public repository holds a configured private name" "$root/err"'
rc=$(tok pr create --title "Fix in $acct/x" --body-file "$root/body file" --head feat/example)
check "the token write path refuses the account home's path in a title, sends nothing" '[ "$rc" = 1 ] && no_write && grep -q "the title for a public repository holds a local path" "$root/err"'
rc=$(tok issue comment 5 -R private-org/private-repo --body-file "$root/private body")
check "a private word passes for a private repository" '[ "$rc" = 0 ] && grep -q "^POST https://api.github.com/repos/private-org/private-repo/issues/5/comments publish" "$STUB/requests"'
# Push permission is read after every other read, right before the write: lost while the
# public-text check reads the repository, the write is refused, nothing sent.
: >"$STUB/revoke-on-read"
rc=$(tok issue comment 5 -R private-org/private-repo --body-file "$root/private body")
rm -f "$STUB/revoke-on-read" "$STUB/no-push"
check "push permission lost while the public-text check reads the repository refuses the write, nothing sent" \
  '[ "$rc" = 1 ] && no_write && requests_are "GET https://api.github.com/repos/private-org/private-repo read
GET https://api.github.com/repos/private-org/private-repo publish" && grep -q "GitHub reports the publish token cannot push to private-org/private-repo" "$root/err"'
chmod 000 "$acct/.config/mentat/config.json"
rc=$(tok issue comment 5 --body-file "$root/body file")
chmod 644 "$acct/.config/mentat/config.json"
check "the token write path refuses every write while the private word list is unreadable" '[ "$rc" = 1 ] && no_write && grep -q "config.json is unreadable" "$root/err"'
printf 'Notes in %s/x.\n' "$acct" >"$root/path body"
chmod 000 "$acct/.config/mentat/config.json"
rc=$(tok issue comment 5 -R private-org/private-repo --body-file "$root/path body")
chmod 644 "$acct/.config/mentat/config.json"
check "the token write path refuses a local path for a private repository while the private word list is unreadable" '[ "$rc" = 1 ] && no_write && grep -q "config.json is unreadable" "$root/err"'
printf '\n  ## Build record of 0123456\n\nInvented.\n' >"$root/record body"
rc=$(tok pr comment 5 --body-file "$root/record body")
check "the token write path refuses a comment starting with the build record heading" '[ "$rc" = 1 ] && no_write && grep -q "reserved" "$root/err"'
printf '## Local review\n\nInvented.\n' >"$root/review body"
rc=$(tok api --method PATCH repos/example-org/example-repo/issues/comments/9 -F "body=@$root/review body")
check "the token write path refuses a comment edit to a reserved review heading" '[ "$rc" = 1 ] && no_write && grep -q "reserved" "$root/err"'
printf '## Mentat review\n\n<!-- mentat entry 1 -->\nInvented.\n' >"$root/mentat body"
rc=$(tok api --method PATCH repos/example-org/example-repo/issues/comments/9 -F "body=@$root/mentat body")
check "the token write path refuses a comment edit to the Mentat comment's heading" '[ "$rc" = 1 ] && no_write && grep -q "reserved" "$root/err"'
rc=$(tok pr comment 5 --body-file "$root/mentat body")
check "the token write path refuses a comment starting with the Mentat comment's heading" '[ "$rc" = 1 ] && no_write && grep -q "reserved" "$root/err"'
rc=$(own api --method PATCH repos/example-org/example-repo/issues/comments/9 -F "body=@$root/mentat body" --jq .html_url)
check "Mentat's own edit (gh_own_post) may start with the Mentat comment's heading" '[ "$rc" = 0 ] && grep -q "^PATCH .*/issues/comments/9 publish" "$STUB/requests"'
rc=$(tok api --method POST repos/example-org/example-repo/pulls/5/comments/77/replies -F "body=@$root/review body")
check "the token write path refuses a review-thread reply starting with a reserved heading" '[ "$rc" = 1 ] && no_write && grep -q "reserved" "$root/err"'
rc=$(tok api --method POST repos/example-org/example-repo/pulls/5/comments/77/replies -F "body=@$root/private body")
check "the token write path refuses a private word in a review-thread reply for a public repository" '[ "$rc" = 1 ] && no_write && grep -q "the body for a public repository holds a configured private name" "$root/err"'
rc=$(tok api --method POST repos/other-org/other-repo/pulls/5/comments/77/replies -F "body=@$root/body file")
check "the token write path refuses a review-thread reply in a repository the publish token cannot push to" '[ "$rc" = 1 ] && no_write && grep -q "cannot push to other-org/other-repo" "$root/err"'
rc=$(tok pr close 5 --comment "## Outside review of something")
check "the token write path refuses a closing comment with a reserved heading" '[ "$rc" = 1 ] && no_write'
rc=$(own pr comment 5 --body-file "$root/review body")
check "Mentat's own post (gh_own_post) may start with a reserved heading" '[ "$rc" = 0 ] && grep -q "^POST .*/issues/5/comments publish" "$STUB/requests"'
rc=$(cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && github_use_tokens "$2" "$3" "$4" && gh_own_post pr comment 5 --body-file "$5" >/dev/null && gh_call pr comment 5 --body-file "$5"' _ \
  "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "$root/review body" 2>"$root/err" >/dev/null; echo $?)
check "an own post leaves later posts checked for reserved headings" '[ "$rc" = 1 ] && grep -q "reserved" "$root/err"'
reset
(cd "$root/repo" && env gt_own_post=yes /bin/bash -c '. "$1/lib/github.sh" && github_use_tokens "$2" "$3" "$4" && gh_call pr comment 5 --body-file "$5"' _ \
  "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "$root/review body") >/dev/null 2>"$root/err"
check "the environment cannot mark a post as Mentat's own" 'no_write && grep -q "reserved" "$root/err"'

rc=$(tok pr merge 5)
check "the token backend refuses a merge and sends nothing" '[ "$rc" != 0 ] && [ ! -f "$STUB/requests" ]'
rc=$(tok api -X PUT repos/example-org/example-repo/pulls/5/merge)
check "the token backend sends no api write but a comment edit, a review-thread reply and a CI rerun" '[ "$rc" != 0 ] && [ ! -f "$STUB/requests" ]'

# The mentat commands: each form a skill names passes through to gh as given.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  eval "set -- $line"
  rc=$(cmd "$@") want="$*"
  check "mentat $line passes through to gh" '[ "$rc" = 0 ] && [ "$(cat "$STUB/gh")" = "$want" ]'
done <<'EOF'
pr view 5 --json reviews,headRefOid
pr view https://github.com/example-org/example-repo/pull/5 --json headRefOid,state
pr list --head feat/example --state all --json number,state,headRefOid,body
pr diff 5
pr edit 5 --add-reviewer owner-example
pr ready 5
issue view 5
issue view 5 --json blockedBy
issue view https://github.com/example-org/example-repo/issues/7 --json state,stateReason
issue edit 5 --add-blocked-by 7
issue close 5 --reason "not planned"
issue close 5 --reason duplicate
api user
api -i user
api --paginate repos/example-org/example-repo/issues/5/comments
EOF

# Writes on the gh backend check, when they run, every value they publish with the private
# word list in HOME's settings: a hit is refused, nothing written, unless GitHub confirms
# the exact target repository private, and refused when that cannot be read. Text from a
# file or standard input is read once, and that checked copy is what gh gets.
mkdir -p "$HOME/.config/mentat"
words_cfg="$HOME/.config/mentat/config.json"
printf '{"MENTAT_PRIVATE_WORDS": ["StubSecretWord"]}\n' >"$words_cfg"
printf 'Clean body.\n' >"$root/repo/body.md"
printf 'About stubsecretword.\n' >"$root/repo/secret.md"
# gh_wrote: gh got a call other than a visibility read.
gh_wrote() { grep -qv -e '^repo view.*--json isPrivate --jq .isPrivate$' -e '^api repos/[^ ]* --jq .private$' "$STUB/gh" 2>/dev/null; }
# cmd_in <file> <mentat arguments>...: as cmd, with the file on standard input.
cmd_in() {
  local f=$1
  shift
  reset
  (cd "$root/repo" && /bin/bash "$mentat" "$@" <"$f") >"$root/out" 2>"$root/err"
  echo $?
}
while IFS= read -r line; do
  [ -n "$line" ] || continue
  eval "set -- $line"
  rm -f "$STUB/private" "$STUB/no-visibility"
  rc=$(cmd "$@")
  check "mentat $line refuses a hit for a public repository, writing nothing" \
    '[ "$rc" = 1 ] && ! gh_wrote && grep -q "^repo view\|^api repos/" "$STUB/gh" && grep -q "for a public repository holds" "$root/err" && ! grep -qi stubsecretword "$root/err"'
  : >"$STUB/private"
  rc=$(cmd "$@")
  check "mentat $line passes a hit for a repository GitHub confirms private" '[ "$rc" = 0 ] && gh_wrote'
  rm -f "$STUB/private"; : >"$STUB/no-visibility"
  rc=$(cmd "$@")
  check "mentat $line refuses a hit when the repository's visibility cannot be read" '[ "$rc" = 1 ] && ! gh_wrote'
  rm -f "$STUB/no-visibility"
done <<'EOF'
pr create --title "About StubSecretWord" --body-file body.md
pr create --title Example --body-file secret.md
pr create --title Example --body-file body.md --head stubsecretword-branch
pr create --title Example --body-file body.md --base stubsecretword
pr edit 5 --title "About StubSecretWord"
pr edit 5 --body-file=secret.md
pr comment 5 --body "about stubsecretword"
pr comment 5 --body "see /Users/stubperson/notes"
pr close 5 --comment "about stubsecretword"
issue create --title Example --body-file body.md --label ok,stubsecretword
issue edit 5 --add-label stubsecretword
issue comment 5 -F secret.md
issue close 5 -c "about stubsecretword"
api --method PATCH repos/example-org/example-repo/issues/comments/9 -F body=@secret.md
api --method PATCH repos/example-org/example-repo/issues/comments/9 --field=body=@secret.md
api --method PATCH repos/example-org/example-repo/issues/comments/9 -F "body=about stubsecretword"
api --method PATCH repos/example-org/example-repo/issues/comments/9 -f "body=about stubsecretword"
EOF
rc=$(cmd_in "$root/repo/secret.md" issue comment 5 --body-file -)
check "a hit on standard input is refused for a public repository, writing nothing" '[ "$rc" = 1 ] && ! gh_wrote'
rc=$(cmd_in "$root/repo/secret.md" api --method PATCH repos/example-org/example-repo/issues/comments/9 -F body=@-)
check "a hit in an api body field read from standard input is refused, writing nothing" '[ "$rc" = 1 ] && ! gh_wrote'

# The visibility read names the exact target: a URL's repository, -R, GH_REPO, else gh's own
# default; with a URL and -R both, each must be private.
hit_body=(--body "about stubsecretword")
rc=$(cmd pr comment https://github.com/private-org/private-repo/pull/5 "${hit_body[@]}")
check "a hit passes for a pull request URL in a private repository, read by that URL's repository" \
  '[ "$rc" = 0 ] && grep -qx "repo view https://github.com/private-org/private-repo --json isPrivate --jq .isPrivate" "$STUB/gh" && gh_wrote'
rc=$(cmd pr comment 5 -R private-org/private-repo "${hit_body[@]}")
check "a hit passes for -R naming a private repository" '[ "$rc" = 0 ] && grep -qx "repo view private-org/private-repo --json isPrivate --jq .isPrivate" "$STUB/gh" && gh_wrote'
rc=$(GH_REPO=private-org/private-repo cmd pr comment 5 "${hit_body[@]}")
check "a hit passes for GH_REPO naming a private repository" '[ "$rc" = 0 ] && grep -qx "repo view private-org/private-repo --json isPrivate --jq .isPrivate" "$STUB/gh" && gh_wrote'
rc=$(GH_REPO=private-org/private-repo cmd pr comment 5 -R example-org/example-repo "${hit_body[@]}")
check "-R, not GH_REPO, is the target a hit is read for" '[ "$rc" = 1 ] && grep -qx "repo view example-org/example-repo --json isPrivate --jq .isPrivate" "$STUB/gh" && ! gh_wrote'
rc=$(cmd pr comment https://github.com/private-org/private-repo/pull/5 -R example-org/example-repo "${hit_body[@]}")
check "with a URL and -R, a hit needs both private" '[ "$rc" = 1 ] && ! gh_wrote'
rc=$(cmd pr comment 5 "${hit_body[@]}")
check "with no repository named, a hit is read for gh's own default repository" '[ "$rc" = 1 ] && grep -qx "repo view --json isPrivate --jq .isPrivate" "$STUB/gh" && ! gh_wrote'
rc=$(cmd api --method PATCH repos/private-org/private-repo/issues/comments/9 -F body=@secret.md)
check "an api comment edit's hit is read for the endpoint's repository" '[ "$rc" = 0 ] && grep -qx "api repos/private-org/private-repo --jq .private" "$STUB/gh" && gh_wrote'

# Clean text reads no visibility, and gh gets the checked copy, not the file named.
sent_is() { [ "$(cat "$STUB/sent" 2>/dev/null)" = "Clean body." ]; }
rc=$(cmd pr create --title Example --body-file body.md)
copy=$(sed -n 's/^pr create --title Example --body-file //p' "$STUB/gh" 2>/dev/null)
check "pr create's clean body file reaches gh as the checked copy, removed after, with no visibility read" \
  '[ "$rc" = 0 ] && [ "$(wc -l <"$STUB/gh")" -eq 1 ] && [ -n "$copy" ] && [ "$copy" != body.md ] && [ ! -e "$copy" ] && sent_is'
rc=$(cmd_in "$root/repo/body.md" issue comment 5 --body-file -)
check "clean text on standard input reaches gh as the checked copy" '[ "$rc" = 0 ] && ! grep -q -- "--body-file -" "$STUB/gh" && sent_is'
rc=$(cmd api --method PATCH repos/example-org/example-repo/issues/comments/9 -F body=@body.md)
check "an api comment edit's clean body file reaches gh as the checked copy" '[ "$rc" = 0 ] && ! grep -q "body=@body.md" "$STUB/gh" && sent_is'
rc=$(cmd pr comment 5 --body ok)
check "a clean --body reaches gh as given" '[ "$rc" = 0 ] && [ "$(cat "$STUB/gh")" = "pr comment 5 --body ok" ]'
# gh fills {owner}, {repo} and {branch} in a typed -F value, not in a file's text, so an api
# comment edit's body always reaches gh as -F (or --field=) body=@ the checked copy, holding the
# text as given.
while IFS= read -r line; do
  eval "set -- $line"
  rc=$(cmd api --method PATCH repos/example-org/example-repo/issues/comments/9 "$@")
  check "an api comment edit given $1 reaches gh as a -F body=@ field of its checked copy, placeholders unfilled" \
    '[ "$rc" = 0 ] && grep -qE "^api --method PATCH repos/example-org/example-repo/issues/comments/9 (-F |--field=)body=@/" "$STUB/gh" && [ "$(cat "$STUB/sent")" = "about {owner} {repo} {branch}" ]'
done <<'EOF'
-F "body=about {owner} {repo} {branch}"
-f "body=about {owner} {repo} {branch}"
--field "body=about {owner} {repo} {branch}"
--raw-field=body="about {owner} {repo} {branch}"
--field=body="about {owner} {repo} {branch}"
EOF

# pr create without --head names the checkout's current branch, and its upstream's name when
# set, which are checked too; with no current branch it is refused, nothing sent.
git -C "$root/repo" symbolic-ref HEAD refs/heads/stubsecretword-local
rc=$(cmd pr create --title Example --body-file body.md)
check "pr create without --head refuses a hit in the current branch's name, writing nothing" '[ "$rc" = 1 ] && ! gh_wrote && grep -q "the head branch for a public repository holds" "$root/err"'
git -C "$root/repo" symbolic-ref HEAD refs/heads/example-local
git -C "$root/repo" config branch.example-local.merge refs/heads/stubsecretword-up
rc=$(cmd pr create --title Example --body-file body.md)
check "pr create without --head refuses a hit in the current branch's upstream name, writing nothing" '[ "$rc" = 1 ] && ! gh_wrote && grep -q "the head branch for a public repository holds" "$root/err"'
git -C "$root/repo" config --unset branch.example-local.merge
mkdir "$root/detached"
git -C "$root/detached" init -q
git -C "$root/detached" -c user.name=Example -c user.email=example@example.com commit -q --allow-empty -m example
git -C "$root/detached" checkout -q --detach
rc=$(reset; cd "$root/detached" && /bin/bash "$mentat" pr create --title Example --body-file "$root/repo/body.md" >"$root/out" 2>"$root/err"; echo $?)
check "pr create without --head and with no current branch is refused, nothing sent" '[ "$rc" = 1 ] && [ ! -f "$STUB/gh" ] && grep -q -- "--head" "$root/err"'

# A create or comment without its text is refused, so gh never asks for unchecked text.
while IFS= read -r line; do
  eval "set -- $line"
  rc=$(cmd "$@")
  check "mentat $line exits 64 and runs no gh" '[ "$rc" = 64 ] && [ ! -f "$STUB/gh" ]'
done <<'EOF'
pr create --title Example
pr create --body-file body.md
issue create --title Example
pr comment 5
issue comment 5
EOF
rc=$(cmd pr comment 5 --body-file missing.md)
check "an unreadable body file is refused, writing nothing" '[ "$rc" = 1 ] && [ ! -f "$STUB/gh" ]'
# An absent word list is empty; one that cannot be read refuses every write with text.
chmod 000 "$words_cfg"
rc=$(cmd pr comment 5 --body ok)
check "an unreadable word list refuses a write, naming the settings file" '[ "$rc" = 1 ] && [ ! -f "$STUB/gh" ] && grep -q "config.json is unreadable" "$root/err"'
rc=$(cmd pr comment 5 -R private-org/private-repo --body "see /Users/stubperson/notes")
check "an unreadable word list refuses a local path for a private repository too" '[ "$rc" = 1 ] && [ ! -f "$STUB/gh" ] && grep -q "config.json is unreadable" "$root/err"'
chmod 600 "$words_cfg"; rm -f "$words_cfg"
rc=$(cmd pr comment 5 --body "about stubsecretword")
check "with no word list, a word passes" '[ "$rc" = 0 ] && gh_wrote'
rc=$(cmd pr comment 5 --body "see /Users/stubperson/notes")
check "with no word list, a home path is still refused for a public repository" '[ "$rc" = 1 ] && ! gh_wrote'

# Forms outside the allowlist are usage errors, and gh never runs.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  eval "set -- $line"
  rc=$(cmd "$@")
  check "mentat $line exits 64 and runs no gh" '[ "$rc" = 64 ] && [ ! -f "$STUB/gh" ]'
done <<'EOF'
pr merge 5
pr merge 5 --auto
pr checkout 5
pr view 5 --web
issue delete 5
api -X POST repos/example-org/example-repo/pulls/5/merge
api --method PUT repos/example-org/example-repo/pulls/5/merge
api -f body=x repos/example-org/example-repo/issues/5/comments
api graphql -f query=x
api -X GET /graphql
api --method PATCH repos/example-org/example-repo/pulls/5 -F body=@body.md
api --method PATCH repos/example-org/example-repo/issues/comments/9 -F title=x
api --hostname example.com user
api https://example.com/user
EOF

# Skills name Mentat's commands, not gh's, for GitHub reads and writes.
left=$(cd "$top" && { printf '%s\0' rules.md; git ls-files -z -- 'skills/*.md' 'agents/*.md' 'plugins/*/skills/*.md' 'plugins/*/agents/*.md'; } | xargs -0 grep -nE '(^|[^a-z-])gh (pr|issue|api) ')
check "no skill, agent or rules text names gh pr, gh issue or gh api" '[ -z "$left" ] || { printf "%s\n" "$left"; false; }'
# The token backend reads pr view, pr list and issue view only with --json, so each one the
# text prescribes names its fields.
bare=$(cd "$top" && { printf '%s\0' rules.md; git ls-files -z -- 'skills/*.md' 'agents/*.md' 'plugins/*/skills/*.md' 'plugins/*/agents/*.md'; } |
  xargs -0 grep -noE '`mentat (pr (view|list)|issue view)[^`]*`' | grep -v -e '--json ')
check "every mentat pr view, pr list and issue view in skill, agent or rules text names its --json fields" '[ -z "$bare" ] || { printf "%s\n" "$bare"; false; }'

[ "$failures" -eq 0 ] || exit 1
