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
      *pullRequest\(*) reply='{"data":{"repository":{"pullRequest":{"state":"MERGED","headRefOid":"abc123","reviews":{"nodes":[{"id":"R_1","author":{"login":"owner-example"},"state":"APPROVED","commit":{"oid":"abc123"}}]},"author":{"__typename":"User","login":"author-example","id":"U_1","name":"A"},"mergedBy":{"__typename":"Bot","login":"merger-example","id":"B_1"},"reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"User","login":"owner-example"}}]},"closingIssuesReferences":{"nodes":[{"number":3,"repository":{"name":"example-repo","owner":{"login":"example-org"}}}]}}}}}' ;;
      *issue\(*) reply='{"data":{"repository":{"issue":{"title":"Example","state":"CLOSED","stateReason":"DUPLICATE","blockedBy":{"nodes":[{"number":7,"url":"https://github.com/example-org/example-repo/issues/7"}],"totalCount":1}}}}}' ;;
      *) code=400 reply='{"message":"unexpected query"}' ;;
    esac ;;
  *) code=404 reply='{"message":"Not Found"}' ;;
esac
# Requests the table has none for may be answered from $STUB/more-replies, which a block below
# writes: "<method> <url>", a tab, then "<status> <reply>" on each line.
if [ "$code" = 404 ] && [ -f "$STUB/more-replies" ] &&
  more=$(awk -F '\t' -v k="$method $url" '$1 == k { print $2; exit }' "$STUB/more-replies") && [ -n "$more" ]; then
  code=${more%% *} reply=${more#* }
fi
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

# --- The token backend's scope: each form Mentat sends it, kept in step with the code and text ---
# Each complete `mentat pr|issue|api` command the rules, agents and skills (modules' included)
# name, and each transport call in the code mentat-git runs, goes through the real token
# dispatch, offline, with the repository pinned as mentat-git pins it, and must succeed: a form
# the token backend refuses fails here. Calls assembled in shell, and prose that names a
# command without its arguments, get concrete forms in the fixture tables below; a call with no
# fixture fails. Planted forms show each scan fails on a refused or unlisted one.
scope_slug=example-org/example-repo
scope_api=https://api.github.com/repos/$scope_slug
printf 'Body text.\n' >"$root/repo/body.md"
# Replies for the reads, the rerun and the issue create the fixture and prose forms below send.
printf '%s\t%s\n' \
  "GET $scope_api/pulls/5/commits" '200 []' \
  "GET $scope_api/pulls/5/reviews?per_page=100" '200 []' \
  "GET $scope_api/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=1" '200 []' \
  "GET $scope_api/pulls?state=open&head=example-org%3Afeat%2Fexample&per_page=100" '200 []' \
  "GET $scope_api/commits/abc123/check-runs" '200 {"check_runs":[]}' \
  "GET $scope_api/commits/abc123/status" '200 {"statuses":[]}' \
  "GET $scope_api/actions/jobs/5" '200 {"id":5,"run_id":5}' \
  "GET $scope_api/actions/runs/5" '200 {"status":"completed"}' \
  "GET $scope_api/actions/runs/5/jobs?filter=all" '200 {"jobs":[]}' \
  "GET $scope_api/check-runs/5/annotations" '200 []' \
  "GET $scope_api/git/ref/heads/main" '200 {"object":{"sha":"abc123"}}' \
  "GET $scope_api/contents/.claude/settings.json?ref=main" '200 {}' \
  "POST $scope_api/actions/jobs/5/rerun" '201 {}' \
  "POST $scope_api/issues" '201 {"html_url":"https://github.com/example-org/example-repo/issues/9"}' >"$STUB/more-replies"

# The code whose calls always run gh, which the scan leaves out: lib/github.sh is the transport
# itself; mentat check's account reads (lib/check.sh), mentat worktree cleanup (lib/worktree.sh),
# the local backlog's mentat item sync (lib/item.sh) and the host's held_comment
# (lib/publish-check.sh) are the host's alone, which mentat-git never loads (checked below),
# replacing held_comment with its write path's own check.
scope_gh_only='lib/(github|check|worktree|publish-check|item)\.sh'
loaded=$(cd "$top" && grep -nE '(lib|\})/(check|worktree|publish-check|item)\.sh"' lib/mentat-git.sh lib/shared.sh)
check "mentat-git loads none of the code whose calls always run gh" '[ -z "$loaded" ] || { printf "%s\n" "$loaded"; false; }'

# Each transport call in that code: the text from the call to where it ends (a closing
# parenthesis, a pipe, a redirection, && or ||, or the line's end), " => ", then a form it sends,
# as shell words; a call with several forms has a line for each. "-" marks a call whose forms
# are run another way: mg_gh's own call, which sends the forms of mg_gh's callers, and
# mentat-git pr edit's, whose arguments are built in shell and run below through the real
# mg_pr_write.
scope_fixtures=$(
  cat <<'EOF'
gh_call "$@" => -
gh_login => api user --jq .login
gh_call repo view --json nameWithOwner --jq .nameWithOwner => repo view --json nameWithOwner --jq .nameWithOwner
gh_call pr view "$pr" --json headRefOid --jq .headRefOid => pr view 5 --json headRefOid --jq .headRefOid
gh_call pr view "$2" --json headRefOid --jq .headRefOid => pr view 5 --json headRefOid --jq .headRefOid
gh_call pr view "$pr" --json headRefOid,baseRefName => pr view 5 --json headRefOid,baseRefName
gh_call pr view "$pr" --json headRefOid,baseRefName,title,body,closingIssuesReferences => pr view 5 --json headRefOid,baseRefName,title,body,closingIssuesReferences
gh_call pr view "$1" --json state,headRefOid => pr view 5 --json state,headRefOid
gh_call pr view "$2" --json mergeable --jq .mergeable => pr view 5 --json mergeable --jq .mergeable
gh_call pr view "$1" --json mergeable,mergeStateStatus => pr view 5 --json mergeable,mergeStateStatus
gh_call pr view "$2" --json author,reviews => pr view 5 --json author,reviews
gh_call pr view "$2" --json reviewRequests => pr view 5 --json reviewRequests
gh_call pr view "$1" --json body --jq .body => pr view 5 --json body --jq .body
gh_call pr view "$pr" --json body --jq .body => pr view 5 --json body --jq .body
gh_call pr view "$n" --json state,mergedBy => pr view 5 --json state,mergedBy
gh_call pr view "$n" -R "$mg_slug" --json state,headRefName,headRefOid => pr view 5 -R example-org/example-repo --json state,headRefName,headRefOid
gh_call "$kind" view "$n" -R "$mg_slug" --json "$5" => pr view 5 -R example-org/example-repo --json state,headRefOid
gh_call "$kind" view "$n" -R "$mg_slug" --json "$5" => issue view 5 -R example-org/example-repo --json title,body
gh_call pr diff "$n" -R "$mg_slug" => pr diff 5 -R example-org/example-repo
gh_call issue view "$n" --repo "$irepo" --json title,body --jq '"Issue '"$irepo"'#'"$n"': \(.title)\n\n\(.body)"' => issue view 5 --repo example-org/example-repo --json title,body --jq '"Issue example-org/example-repo#5: \(.title)\n\n\(.body)"'
gh_call pr edit "$n" -R "$mg_slug" --add-reviewer "$owner" => pr edit 5 -R example-org/example-repo --add-reviewer owner-example
gh_own_post pr comment "$2" --body-file "$out" => pr comment 5 --body-file body.md
gh_own_post api --method PATCH "repos/$1/issues/comments/$id" -F "body=@$out" --jq .html_url => api --method PATCH repos/example-org/example-repo/issues/comments/9 -F body=@body.md --jq .html_url
gh_call api --paginate "repos/$1/issues/$2/comments" => api --paginate repos/example-org/example-repo/issues/5/comments
gh_call api --paginate "repos/$1/pulls/$2/commits" => api --paginate repos/example-org/example-repo/pulls/5/commits
gh_call api "repos/$1" --jq .owner.type => api repos/example-org/example-repo --jq .owner.type
gh_call api "repos/$1" --jq .default_branch => api repos/example-org/example-repo --jq .default_branch
gh_call api "repos/$mg_slug" --jq .default_branch => api repos/example-org/example-repo --jq .default_branch
gh_call api "repos/$mg_slug" --jq '.owner.type // ""' => api repos/example-org/example-repo --jq '.owner.type // ""'
gh_call api "repos/$repo" => api repos/example-org/example-repo
gh_call api "repos/$1/contents/.claude/settings.json?ref=$ref" => api 'repos/example-org/example-repo/contents/.claude/settings.json?ref=main'
gh_call api "repos/$1/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=$page" => api 'repos/example-org/example-repo/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=1'
gh_call api --paginate "repos/$mg_slug/pulls/$n/reviews?per_page=100" => api --paginate 'repos/example-org/example-repo/pulls/5/reviews?per_page=100'
gh_call api --paginate "repos/$repo/commits/$head/status" => api --paginate repos/example-org/example-repo/commits/abc123/status
gh_call api --paginate "repos/$1/commits/$2/check-runs" => api --paginate repos/example-org/example-repo/commits/abc123/check-runs
gh_call api "repos/$1/actions/jobs/${ns#replaced:}" => api repos/example-org/example-repo/actions/jobs/5
gh_call api "repos/$1/actions/jobs/$2" => api repos/example-org/example-repo/actions/jobs/5
gh_call api "repos/$1/actions/jobs/$job" => api repos/example-org/example-repo/actions/jobs/5
gh_call api "repos/$repo/actions/jobs/$job" => api repos/example-org/example-repo/actions/jobs/5
gh_call api "repos/$1/check-runs/$2/annotations" => api repos/example-org/example-repo/check-runs/5/annotations
gh_call api "repos/$1/check-runs/$cr/annotations" => api repos/example-org/example-repo/check-runs/5/annotations
gh_call api --paginate "repos/$1/actions/runs/$run_id/jobs?filter=all" => api --paginate 'repos/example-org/example-repo/actions/runs/5/jobs?filter=all'
gh_call api --paginate "repos/$repo/actions/runs/$run/jobs?filter=all" => api --paginate 'repos/example-org/example-repo/actions/runs/5/jobs?filter=all'
gh_call api "repos/$repo/actions/runs/$run" => api repos/example-org/example-repo/actions/runs/5
gh_call api "repos/$repo/git/ref/heads/$base" => api repos/example-org/example-repo/git/ref/heads/main
gh_call api -X POST "repos/$repo/actions/jobs/$job/rerun" => api -X POST repos/example-org/example-repo/actions/jobs/5/rerun
mg_gh "read $mg_slug" repo view "$mg_slug" --json isPrivate,defaultBranchRef => repo view example-org/example-repo --json isPrivate,defaultBranchRef
mg_gh "read pull request #$n of $mg_slug" api "repos/$mg_slug/pulls/$n" => api repos/example-org/example-repo/pulls/5
mg_gh "read the token's scopes" api -i user => api -i user
mg_gh "list the open pull requests of $mg_slug" api "repos/$mg_slug/pulls?state=open&head=$head_q&per_page=100" => api 'repos/example-org/example-repo/pulls?state=open&head=example-org%3Afeat%2Fexample&per_page=100'
mg_gh "open a pull request from $mg_branch in $mg_slug" pr create -R "$mg_slug" ${draft:+--draft} --title "$title" --body-file "$mg_tmp/body" --base "$base" --head "$mg_branch" => pr create -R example-org/example-repo --title "Example title" --body-file body.md --base main --head feat/example
mg_gh "open a pull request from $mg_branch in $mg_slug" pr create -R "$mg_slug" ${draft:+--draft} --title "$title" --body-file "$mg_tmp/body" --base "$base" --head "$mg_branch" => pr create -R example-org/example-repo --draft --title "Example title" --body-file body.md --base main --head feat/example
mg_gh "edit pull request #$n of $mg_slug" "${args[@]}" => -
mg_gh "comment on pull request #$n of $mg_slug" pr comment "$n" -R "$mg_slug" --body-file "$mg_tmp/body" => pr comment 5 -R example-org/example-repo --body-file body.md
mg_gh "reply in the review thread of comment $cid on pull request #$n of $mg_slug" api --method POST "repos/$mg_slug/pulls/$n/comments/$cid/replies" -F "body=@$mg_tmp/body" --jq '.html_url // ""' => api --method POST repos/example-org/example-repo/pulls/5/comments/77/replies -F body=@body.md --jq '.html_url // ""'
mg_gh "close pull request #$n of $mg_slug" pr close "$n" -R "$mg_slug" => pr close 5 -R example-org/example-repo
mg_gh "mark pull request #$n of $mg_slug ready" pr ready "$n" -R "$mg_slug" => pr ready 5 -R example-org/example-repo
EOF
)
# Prose that names a command without its arguments, and forms that stand for it.
scope_prose=$(
  cat <<'EOF'
pr create => pr create --title "Example title" --body-file body.md --head feat/example
pr edit => pr edit 5 --body-file body.md
issue create => issue create --title "Example title" --body-file body.md
EOF
)

scope_n=0
# scope_try <form>: the form's words through the pinned token dispatch; names the form when it
# fails, with the transport's line saying why.
scope_try() {
  local form=$1 rc
  scope_n=$((scope_n + 1))
  eval "set -- $form"
  rc=$(pinned "$@" </dev/null)
  [ "$rc" = 0 ] || printf 'refused (exit %s): %s: %s\n' "$rc" "$form" "$(head -n 1 "$root/err")"
}
# scope_sites <file>...: each transport call in the files, as "<file>:<line>: <text>", the text
# from the call's name to the line's end, continuation lines joined, each run of blanks one; a
# line with several calls gives one for each, and comment lines none, left out before the file
# name is attached, as it may hold anything.
scope_sites() {
  local f
  for f in "$@"; do
    F=$f awk '{ if (cont == "") { if ($0 ~ /^[[:space:]]*#/) next; start = NR }
      line = (cont != "" ? cont " " : "") $0
      if (line ~ /\\$/) { sub(/\\$/, "", line); cont = line; next }
      cont = ""; gsub(/[[:space:]]+/, " ", line); rest = " " line
      while (match(rest, /[^A-Za-z_]((gh_call|gh_own_post|mg_gh) |gh_login\))/)) {
        rest = substr(rest, RSTART + 1); print ENVIRON["F"] ":" start ": " rest; rest = substr(rest, 2) } }' "$f"
  done
}
# scope_ends <text> <call>: the text, from a call's name on, is the call, which ends where the
# text ends or at a closing parenthesis, ;, a pipe (|| included), a redirection or &&.
scope_ends() {
  local rest
  case "$1" in "$2"*) ;; *) return 1 ;; esac
  rest=${1#"$2"}
  case "$rest" in "" | ")"* | ";"* | " |"* | " >"* | " 2>"* | " &&"*) return 0 ;; esac
  return 1
}
# scope_code <fixtures> <file>...: names each transport call in the files no fixture matches and
# each fixture that matches no call, and runs each fixture's forms, naming any refused.
scope_code() {
  local fixtures=$1 sites site fx found lit
  shift
  sites=$(scope_sites "$@")
  while IFS= read -r site; do
    found=no
    while IFS= read -r fx; do
      if scope_ends "${site#*: }" "${fx%% => *}"; then found=yes; break; fi
    done <<<"$fixtures"
    [ "$found" = yes ] || printf 'no fixture for %s\n' "$site"
  done <<<"$sites"
  while IFS= read -r fx; do
    lit=${fx%% => *} found=no
    while IFS= read -r site; do
      if scope_ends "${site#*: }" "$lit"; then found=yes; break; fi
    done <<<"$sites"
    [ "$found" = yes ] || printf 'a fixture matches no call: %s\n' "$lit"
    [ "${fx#* => }" = - ] || scope_try "${fx#* => }"
  done <<<"$fixtures"
}
# scope_spans <file>...: each `mentat pr|issue|api ...` span in the files, as
# "<file>:<line>:<span>", and each such command in a fenced block (``` or ~~~), from mentat to
# the line's end, continuation lines joined and each run of blanks one, as a span of its own.
scope_spans() {
  local f
  for f in "$@"; do
    F=$f awk '/^[[:space:]]*(```|~~~)/ { fenced = !fenced; cont = ""; next }
      !fenced { rest = $0
        while (match(rest, /`mentat (pr|issue|api)( [^`]*)?`/)) {
          print ENVIRON["F"] ":" NR ":" substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH) }
        next }
      { if (cont == "") start = NR; line = (cont != "" ? cont " " : "") $0
        if (line ~ /\\$/) { sub(/\\$/, "", line); cont = line; next }
        cont = ""; gsub(/[[:space:]]+/, " ", line)
        if (match(line, /(^|[^A-Za-z0-9_.\/-])mentat (pr|issue|api)( |$)/)) {
          line = substr(line, RSTART); if (line !~ /^mentat/) line = substr(line, 2)
          sub(/[[:space:]]+$/, "", line); print ENVIRON["F"] ":" start ":`" line "`" } }' "$f"
  done
}
# scope_text <file>...: runs each span scope_spans finds in the files, its placeholders given
# invented values, or for prose its scope_prose forms, naming each the token backend refuses
# and each that is not a plain command.
scope_text() {
  local span words url found fx
  while IFS= read -r span; do
    words=${span#*\`mentat } words=${words%\`}
    found=no
    while IFS= read -r fx; do
      [ "${fx%% => *}" = "$words" ] || continue
      found=yes
      scope_try "${fx#* => }"
    done <<<"$scope_prose"
    [ "$found" = no ] || continue
    url=https://github.com/$scope_slug/pull/5
    case "$words" in issue\ *) url=https://github.com/$scope_slug/issues/5 ;; esac
    words=$(printf '%s' "$words" | sed -e "s#<owner>/<repo>#$scope_slug#g" -e "s#<[Uu][Rr][Ll]>#$url#g" \
      -e 's#<N>#5#g; s#<pr>#5#g; s#<issue>#5#g; s#<M>#7#g; s#<id>#9#g; s#<branch>#feat/example#g; s#<owner>#owner-example#g; s#<file>#body.md#g')
    case "$words" in
      *[\<\>\;\|\&\$\`\(\)\\]*) printf 'not a plain command: %s\n' "$span" ;;
      *) scope_try "$words" ;;
    esac
  done < <(scope_spans "$@")
}

scope_files=()
while IFS= read -r f; do scope_files+=("$top/$f"); done < <(cd "$top" && git ls-files -- 'lib/*' 'bin/*' 'plugins/*/lib/*' 'plugins/*/bin/*' | grep -vxE "$scope_gh_only")
scope_code "$scope_fixtures" "${scope_files[@]}" >"$root/scope-code"
code_n=$scope_n
check "each of the $code_n forms of the transport calls mentat-git runs is one the token backend takes, and each call has a fixture" \
  '[ "$code_n" -gt 50 ] && [ ! -s "$root/scope-code" ] || { cat "$root/scope-code"; false; }'
# mentat-git pr edit builds its arguments in shell (mg_pr_write in lib/mentat-git/publish.sh),
# so the real function builds them here, sending them through the pinned token dispatch, with
# a title, a body and both; a change to what it builds that the token backend refuses fails.
# scope_edit <title given> <body given>: prints the exit status; the output in $root/out.
scope_edit() {
  reset
  (cd "$root/repo" && /bin/bash -c '. "$1/lib/github.sh" && . "$1/lib/mentat-git/core.sh" && . "$1/lib/mentat-git/publish.sh" || exit 70
    github_use_tokens "$2" "$3" "$4" || exit 71
    gh_repo=$5 mg_slug=$5 mg_home=$4 mg_item=example-item mg_body="Body text." mg_tmp=$(mktemp -d) || exit 72
    printf "%s\n" "$mg_body" >"$mg_tmp/body" || exit 72
    mg_pr_write 5 "" "$6" "Example title" "$7" edit' _ \
    "$top" "$root/helpers/read" "$root/helpers/publish" "$acct" "$scope_slug" "$1" "$2") >"$root/out" 2>"$root/err"
  echo $?
}
for e in "yes::a title" ":yes:a body" "yes:yes:a title and a body"; do
  IFS=: read -r titled bodied given <<<"$e"
  rc=$(scope_edit "$titled" "$bodied")
  check "mentat-git pr edit's own arguments with $given are a form the token backend takes" \
    '[ "$rc" = 0 ] && grep -qx "PATCH $scope_api/pulls/5 publish" "$STUB/requests" && grep -q "^mentat-git: edited pull request #5: " "$root/out" || { cat "$root/err"; false; }'
done
scope_files=("$top/rules.md")
while IFS= read -r f; do scope_files+=("$top/$f"); done < <(cd "$top" && git ls-files -- 'skills/*.md' 'agents/*.md' 'plugins/*/skills/*.md' 'plugins/*/agents/*.md')
scope_n=0
scope_text "${scope_files[@]}" >"$root/scope-text"
text_n=$scope_n
check "each of the $text_n mentat pr, issue and api forms the rules, agents and skills name is one the token backend takes" \
  '[ "$text_n" -gt 15 ] && [ ! -s "$root/scope-text" ] || { cat "$root/scope-text"; false; }'

# Planted forms: a refused one in text, a call with no fixture and a fixture form refused each
# fail the scan that reads them.
printf 'Read it with `mentat pr view <N> --json projectItems` first.\n' >"$root/planted.md"
scope_text "$root/planted.md" >"$root/scope-planted"
check "a planted text form the token backend refuses fails the scan" \
  'grep -q "^refused (exit 1): pr view 5 --json projectItems: mentat: the tokens do not read the field projectItems" "$root/scope-planted"'
printf 'x=$(gh_call pr view "$pr" --json projectItems) || exit 1\n' >"$root/planted.sh"
scope_code 'gh_login => api user --jq .login' "$root/planted.sh" >"$root/scope-planted"
check "a planted transport call with no fixture fails the scan" \
  'grep -qF "no fixture for $root/planted.sh:1: gh_call pr view \"\$pr\" --json projectItems) || exit 1" "$root/scope-planted"'
scope_code 'gh_call pr view "$pr" --json projectItems => pr view 5 --json projectItems' "$root/planted.sh" >"$root/scope-planted"
check "a planted fixture form the token backend refuses fails the scan" \
  '[ "$(cat "$root/scope-planted")" = "refused (exit 1): pr view 5 --json projectItems: mentat: the tokens do not read the field projectItems of pr view" ]'
# In a folder whose path holds a space, as a checkout's may: a second call on a line whose
# first has a fixture, and comment lines naming a call, which are no calls.
mkdir -p "$root/planted dir"
printf '%s\n' '# x=$(gh_call pr view "$pr" --json projectItems)' '  # gh_login)' \
  'h=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) && x=$(gh_call pr view "$pr" --json projectItems)' >"$root/planted dir/two.sh"
scope_code 'gh_call pr view "$pr" --json headRefOid --jq .headRefOid => pr view 5 --json headRefOid --jq .headRefOid' "$root/planted dir/two.sh" >"$root/scope-planted"
check "a planted second call with no fixture on a line whose first has one fails the scan, and comment lines are no calls" \
  '[ "$(cat "$root/scope-planted")" = "no fixture for $root/planted dir/two.sh:3: gh_call pr view \"\$pr\" --json projectItems)" ] || { cat "$root/scope-planted"; false; }'
# A fenced example: its plain form is run, and its refused one fails.
printf '%s\n' 'Run:' '' '```bash' 'mentat pr view <N> --json state' '  mentat pr view <N> --json projectItems' '```' >"$root/planted dir/fenced.md"
scope_n=0
scope_text "$root/planted dir/fenced.md" >"$root/scope-planted"
check "a planted refused form in a fenced example fails the scan, and the plain one beside it is run" \
  '[ "$scope_n" = 2 ] && [ "$(cat "$root/scope-planted")" = "refused (exit 1): pr view 5 --json projectItems: mentat: the tokens do not read the field projectItems of pr view" ] || { echo "$scope_n run"; cat "$root/scope-planted"; false; }'
# A fenced example continued after mentat onto an indented line, with a tab between later words:
# any shell whitespace between command words, once lines are joined, still makes a command.
printf '```bash\nmentat \\\n    pr view <N>\t--json projectItems\n```\n' >"$root/planted dir/continued.md"
scope_n=0
scope_text "$root/planted dir/continued.md" >"$root/scope-planted"
check "a planted refused form in a fenced example continued after mentat fails the scan" \
  '[ "$scope_n" = 1 ] && [ "$(cat "$root/scope-planted")" = "refused (exit 1): pr view 5 --json projectItems: mentat: the tokens do not read the field projectItems of pr view" ] || { echo "$scope_n run"; cat "$root/scope-planted"; false; }'

[ "$failures" -eq 0 ] || exit 1
