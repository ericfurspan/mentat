#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat publish` (push, pr, edit, ready, comment), with a temporary
# home, stub word list, stub security/curl/gitleaks, a failing gh stub (must never be
# called), and a local bare git remote reached through a git wrapper that turns the
# checked repository's GitHub URL into the bare repository's path for push and
# ls-remote (mentat publish refuses git's own url rewrites).
# Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

root_dir="$(cd "$(dirname "$0")/.." && pwd)"
mentat="$root_dir/bin/mentat"
failures=0
check() { if eval "$2"; then printf 'PASS: publish-cmd %s\n' "$1"; else printf 'FAIL: publish-cmd %s\n' "$1"; failures=$((failures + 1)); fi; }

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export HOME="$root/stub home" STUB="$root/stub" TMPDIR="$root/tmp"
export GIT_CONFIG_GLOBAL="$root/gitconfig" GIT_CONFIG_NOSYSTEM=1
: >"$GIT_CONFIG_GLOBAL"
LIST="$HOME/.config/mentat/private-words"
TOKEN="stub-publish-secret-token-9876543210"
mkdir -p "$STUB" "$root/bin" "$TMPDIR" "$HOME/.config/mentat" "$root/bare/example-org" "$root/files with spaces"

# Stub gh: must NEVER be called by mentat publish.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gh_calls"
exit 99
STUBEOF
chmod +x "$root/bin/gh"

# Stub gitleaks: records calls and what it scans, fails when $STUB/gitleaks_fail exists,
# and, while $STUB/flag_marker exists (so the test's own commits pass any git hooks in
# use), reports a finding (exit 3, as gitleaks does) on a line holding STUB-FLAGGED-MARKER.
cat >"$root/bin/gitleaks" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gitleaks_calls"
in=$(cat)
printf '%s\n' "$in" >>"$STUB/gitleaks_input"
if [ -f "$STUB/gitleaks_fail" ]; then
  printf 'stub-gitleaks: secret finding\n'
  exit 1
fi
report="" prev=""
for a in "$@"; do
  [ "$prev" != --report-path ] || report=$a
  prev=$a
done
line=$(printf '%s\n' "$in" | grep -n 'STUB-FLAGGED-MARKER' | head -n 1 | cut -d: -f1)
if [ -f "$STUB/flag_marker" ] && [ -n "$line" ] && [ -n "$report" ]; then
  printf '[{"StartLine":%s,"RuleID":"stub-flagged-rule"}]\n' "$line" >"$report"
  exit 3
fi
exit 0
STUBEOF
chmod +x "$root/bin/gitleaks"

# Stub security: records service requested and returns $TOKEN unless $STUB/security_fail
# exists, or a token GitHub rejects when $STUB/wrong_token exists.
cat >"$root/bin/security" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/security_calls"
if [ -f "$STUB/security_fail" ]; then exit 44; fi
svc=""
while [ $# -gt 0 ]; do
  case "$1" in
    -s) svc=$2; shift 2 ;;
    *) shift ;;
  esac
done
printf '%s\n' "$svc" >>"$STUB/security_services"
if [ -f "$STUB/expected_service" ] && [ "$svc" != "$(cat "$STUB/expected_service")" ]; then
  exit 44
fi
if [ -f "$STUB/wrong_token" ]; then printf 'stub-rejected-token-0000\n'; exit 0; fi
printf '%s\n' "$STUB_TOKEN"
STUBEOF
chmod +x "$root/bin/security"

# Stub curl: logs argv (so we can assert token NEVER appears in argv), reads -K config,
# records method/url/body/auth, and serves responses driven by files under $STUB. A call
# without the stub token gets 401, as GitHub answers a missing or rejected token.
cat >"$root/bin/curl" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/curl_argv"
method="GET" url="" out_file="" write_fmt="" data_file="" cfg_file=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift 2 ;;
    -K) cfg_file=$2; shift 2 ;;
    -o) out_file=$2; shift 2 ;;
    -w) write_fmt=$2; shift 2 ;;
    --data | --data-binary | -d)
      case "$2" in
        @*) data_file=${2#@} ;;
        *) data_file="$STUB/inline_data"; printf '%s' "$2" >"$data_file" ;;
      esac
      shift 2 ;;
    -H) shift 2 ;;
    -s | -S | -sS | --fail-with-body | -L) shift ;;
    http://*|https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
auth_ok=no
if [ -n "$cfg_file" ] && [ -r "$cfg_file" ]; then
  if grep -qF "Authorization: Bearer $STUB_TOKEN" "$cfg_file"; then auth_ok=yes; fi
  # Config file must be mode 600.
  printf '%s\n' "$(stat -f '%Lp' "$cfg_file" 2>/dev/null || stat -c '%a' "$cfg_file" 2>/dev/null)" >>"$STUB/curl_cfg_modes"
fi
body=""
[ -z "$data_file" ] || [ ! -r "$data_file" ] || body=$(cat "$data_file")
printf '%s\t%s\t%s\n' "$method" "$url" "$auth_ok" >>"$STUB/curl_calls"
[ -z "$body" ] || printf '%s\n---\n' "$body" >>"$STUB/curl_bodies"

code=200
resp='{}'
[ "$auth_ok" = yes ] || method=UNAUTHORIZED
case "$method:$url" in
  UNAUTHORIZED:*)
    code=401 resp='{"message":"Bad credentials"}'
    ;;
  GET:https://api.github.com/repos/example-org/example-repo)
    if [ -f "$STUB/repo_fail" ]; then
      code=500 resp='{"message":"internal error"}'
    else
      # The token can push to it, unless $STUB/no_push exists.
      push=true; [ ! -f "$STUB/no_push" ] || push=false
      private=false; [ ! -f "$STUB/repo_private" ] || private=true
      resp='{"private":'$private',"default_branch":"main","owner":{"login":"example-owner","type":"User"},"permissions":{"pull":true,"push":'$push'}}'
      # While $STUB/revoke_after_repo_read exists, the token loses push after this read.
      [ ! -f "$STUB/revoke_after_repo_read" ] || touch "$STUB/no_push"
    fi
    ;;
  GET:https://api.github.com/repos/example-org/example-repo/pulls\?state=open*)
    # While $STUB/revoke_on_list_read exists, the token loses push when open pull requests are listed.
    [ ! -f "$STUB/revoke_on_list_read" ] || touch "$STUB/no_push"
    if [ -f "$STUB/race_pr" ]; then
      if [ -f "$STUB/race_seen" ]; then
        resp=$(cat "$STUB/race_pr")
      else
        touch "$STUB/race_seen"
        resp='[]'
      fi
    elif [ -f "$STUB/existing_pr" ]; then
      resp=$(cat "$STUB/existing_pr")
    else
      resp='[]'
    fi
    ;;
  POST:https://api.github.com/repos/example-org/example-repo/pulls)
    # While $STUB/revoke_on_create exists, the token loses push when a pull request is created.
    [ ! -f "$STUB/revoke_on_create" ] || touch "$STUB/no_push"
    if [ -f "$STUB/race_pr" ]; then
      code=422
      resp='{"message":"Validation Failed","errors":[{"message":"A pull request already exists"}]}'
    else
      code=201
      resp='{"number":42,"html_url":"https://github.com/example-org/example-repo/pull/42"}'
    fi
    ;;
  PATCH:https://api.github.com/repos/example-org/example-repo/pulls/*)
    n=${url##*/}
    resp="{\"number\":$n,\"html_url\":\"https://github.com/example-org/example-repo/pull/$n\"}"
    ;;
  GET:https://api.github.com/repos/example-org/example-repo/pulls/*/reviews*)
    if [ -f "$STUB/reviews_fail" ]; then
      code=500 resp='{"message":"reviews error"}'
    elif [ -f "$STUB/reviews_json" ]; then
      resp=$(cat "$STUB/reviews_json")
    else
      resp='[]'
    fi
    ;;
  GET:https://api.github.com/repos/example-org/example-repo/pulls/*)
    # While $STUB/revoke_on_pull_read exists, the token loses push when a pull request is read.
    [ ! -f "$STUB/revoke_on_pull_read" ] || touch "$STUB/no_push"
    if [ -f "$STUB/pr_404" ]; then
      code=404 resp='{"message":"Not Found"}'
    elif [ -f "$STUB/pr_json" ]; then
      resp=$(cat "$STUB/pr_json")
    else
      resp='{"number":42,"state":"open","draft":true,"node_id":"PR_stubnode42","head":{"sha":"1111111111111111111111111111111111111111"},"user":{"login":"example-bot"},"base":{"repo":{"owner":{"login":"example-owner","type":"User"}}},"html_url":"https://github.com/example-org/example-repo/pull/42"}'
    fi
    ;;
  POST:https://api.github.com/graphql)
    # While $STUB/revoke_on_ready exists, the token loses push when a pull request is marked ready.
    [ ! -f "$STUB/revoke_on_ready" ] || touch "$STUB/no_push"
    if [ -f "$STUB/graphql_fail" ]; then
      resp='{"errors":[{"message":"failed to mark ready"}]}'
    else
      resp='{"data":{"markPullRequestReadyForReview":{"pullRequest":{"isDraft":false}}}}'
    fi
    ;;
  POST:https://api.github.com/repos/example-org/example-repo/pulls/*/requested_reviewers)
    code=201
    resp='{"requested_reviewers":[{"login":"example-owner"}]}'
    ;;
  POST:https://api.github.com/repos/example-org/example-repo/issues/*/comments)
    code=201
    resp='{"id":99,"html_url":"https://github.com/example-org/example-repo/pull/42#issuecomment-99"}'
    ;;
  *)
    code=404 resp="{\"message\":\"unhandled stub endpoint $method $url\"}"
    ;;
esac

if [ -n "$out_file" ]; then printf '%s' "$resp" >"$out_file"; else printf '%s' "$resp"; fi
if [ "$write_fmt" = '%{http_code}' ]; then printf '%s' "$code"; fi
exit 0
STUBEOF
chmod +x "$root/bin/curl"

# Wrapper git: for push and ls-remote, turns the checked repository's GitHub URL
# into the local bare repository's path, and refuses any other github.com URL so no
# check reaches the network. Like a private repository, the routed URL answers only a
# caller whose git config (its -c options and GIT_CONFIG_PARAMETERS) gives the stub
# token through a credential helper; others fail as git does (exit 128) and are logged
# in $STUB/remote_denied. $STUB/remote_down makes the routed URL unreachable. While
# $STUB/lookups_ok exists, it holds how many more reads of the stub remote's refs
# succeed (stub-lookup); each later one fails as an outage does and is logged in
# $STUB/lookup_down. A pre-push hook git runs finds git's own folder first on its PATH,
# not this wrapper, so while that file exists a routed push goes through the ext
# transport (stub-ext), whose reads of refs pass the same count. Everything else goes
# to the real git.
REAL_GIT=$(command -v git)
export REAL_GIT GIT_NETWORK_LOG="$root/git-network" GIT_ROUTE_FROM="https://github.com/example-org/example-repo.git" GIT_ROUTE_TO="$root/bare/example-org/example-repo.git"
cat >"$root/bin/stub-lookup" <<'STUBEOF'
#!/usr/bin/env bash
[ -f "$STUB/lookups_ok" ] || exit 0
left=$(cat "$STUB/lookups_ok")
if [ "${left:-0}" -le 0 ]; then
  printf 'lookup down\n' >>"$STUB/lookup_down"
  printf 'fatal: unable to access the stub remote\n' >&2
  exit 128
fi
printf '%s\n' $((left - 1)) >"$STUB/lookups_ok"
STUBEOF
chmod +x "$root/bin/stub-lookup"
# stub-ext <service> <repository>, the command of an ext:: URL.
cat >"$root/bin/stub-ext" <<'STUBEOF'
#!/usr/bin/env bash
if [ "$1" = upload-pack ]; then "${0%/*}/stub-lookup" || exit 128; fi
exec "$REAL_GIT" "$1" "$2"
STUBEOF
chmod +x "$root/bin/stub-ext"
# stub-ext-url <repository>: the ext:: URL that reaches <repository> through stub-ext,
# each path escaped as git's ext:: syntax needs (a literal % as %%, a space as "% ").
cat >"$root/bin/stub-ext-url" <<'STUBEOF'
#!/usr/bin/env bash
esc() { local p=$1 pc=% sp=' '; p=${p//"$pc"/%%}; printf '%s' "${p//"$sp"/% }"; }
printf 'ext::%s %%s %s\n' "$(esc "${0%/*}/stub-ext")" "$(esc "$1")"
STUBEOF
chmod +x "$root/bin/stub-ext-url"
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
route=no
for a in "$@"; do
  case "$a" in push | ls-remote) route=yes ;; esac
done
args=() pre=() sub="" routed=no
for a in "$@"; do
  if [ "$route" = yes ]; then
    case "$a" in
      "$GIT_ROUTE_FROM")
        a=$GIT_ROUTE_TO routed=yes
        if [ -f "$STUB/lookups_ok" ] && [ "$sub" = push ]; then a=$("${0%/*}/stub-ext-url" "$GIT_ROUTE_TO"); fi
        ;;
      *github.com*) printf '%s\n' "$a" >>"$GIT_NETWORK_LOG"; exit 97 ;;
    esac
    case "$sub$a" in push | ls-remote) sub=$a ;; esac
    [ -n "$sub" ] || pre+=("$a")
  fi
  args+=("$a")
done
if [ "$sub" = ls-remote ] && [ "$routed" = yes ]; then "${0%/*}/stub-lookup" || exit 128; fi
[ ! -f "$STUB/lookups_ok" ] || args=(-c protocol.ext.allow=always "${args[@]}")
if [ "$routed" = yes ]; then
  if [ -f "$STUB/remote_down" ]; then
    printf '%s down\n' "$sub" >>"$STUB/remote_denied"
    printf 'fatal: unable to access the stub remote\n' >&2
    exit 128
  fi
  pass=$(printf 'protocol=https\nhost=github.com\npath=example-org/example-repo.git\n\n' |
    env -u GIT_ASKPASS -u SSH_ASKPASS GIT_TERMINAL_PROMPT=0 "$REAL_GIT" ${pre[@]+"${pre[@]}"} credential fill 2>/dev/null |
    sed -n 's/^password=//p')
  if [ "$pass" != "$STUB_TOKEN" ]; then
    printf '%s denied\n' "$sub" >>"$STUB/remote_denied"
    printf 'remote: Repository not found.\nfatal: Authentication failed\n' >&2
    exit 128
  fi
fi
exec "$REAL_GIT" "${args[@]+"${args[@]}"}"
STUBEOF
chmod +x "$root/bin/git"

export PATH="$root/bin:$PATH"
export STUB_TOKEN="$TOKEN"

# Set up local bare repository and a working copy with spaces in its path.
bare="$root/bare/example-org/example-repo.git"
wt="$root/work tree"
git init -q --bare -b main "$bare"
git init -q -b main "$wt"
git -C "$wt" config user.name "Stub User"
git -C "$wt" config user.email "stub@example.invalid"
git -C "$wt" remote add origin "https://github.com/example-org/example-repo.git"
printf 'hello\n' >"$wt/README.md"
git -C "$wt" add README.md
git -C "$wt" commit -q -m "initial commit"
"$REAL_GIT" -C "$wt" push -q "$bare" main
git -C "$wt" update-ref refs/remotes/origin/main HEAD
git -C "$wt" remote set-head origin main
git -C "$wt" checkout -q -b feat/test-branch
printf 'change\n' >"$wt/change.txt"
git -C "$wt" add change.txt
git -C "$wt" commit -q -m "add clean change"

reset_stubs() {
  rm -f "$STUB"/*
  printf '# comment\n\nStubSecretName\nexact:StubExactName\n' >"$LIST"
  chmod 600 "$LIST"
}
reset_stubs

# Test files (some with spaces in path).
title_ok="$root/files with spaces/title.txt"
body_ok="$root/files with spaces/body.md"
title_priv="$root/title-priv.txt"
body_path="$root/body-path.md"
body_exact="$root/body-exact.md"
body_blank="$root/body-blank.md"
printf 'Clean pull request title\n' >"$title_ok"
printf 'Clean pull request body.\n\n## Decisions and Risks\n- None.\n' >"$body_ok"
printf 'Update StubSecretName config\n' >"$title_priv"
printf 'See /Users/stubperson/notes.md for details.\n' >"$body_path"
printf 'Mention StubExactName here.\n' >"$body_exact"
printf '   \n\n' >"$body_blank"

# --- Usage errors (exit 64) ---
for args in "" "bogus" "push" "push feat/test-branch" "push --worktree x" "pr --head feat/test-branch" "edit abc --body-file x" "edit 42" "ready" "ready abc" "comment 42"; do
  # shellcheck disable=SC2086
  out=$("$mentat" publish $args 2>&1); rc=$?
  check "usage error exits 64: mentat publish ${args:-<none>}" '[ "$rc" = 64 ]'
done

# --- The push permission (fails closed): GitHub, read with the publisher token, must report
# that token can push to the repository origin names. ---
# no_write: no request but a read reached GitHub, and nothing was pushed.
no_write() { ! grep -qv '^GET	' "$STUB/curl_calls" 2>/dev/null && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/test-branch; }
cannot_push() { [ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && grep -qE "^GET	https://api.github.com/repos/example-org/example-repo	yes$" "$STUB/curl_calls" && no_write; }
reset_stubs; touch "$STUB/no_push"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" 2>&1); rc=$?
check "push refuses a repository the publisher token cannot push to, pushing nothing" 'cannot_push'
reset_stubs; touch "$STUB/no_push"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
check "push --dry-run refuses a repository the publisher token cannot push to" 'cannot_push'
reset_stubs; touch "$STUB/no_push"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr refuses a repository the publisher token cannot push to, sending nothing" 'cannot_push'
reset_stubs; touch "$STUB/no_push"
out=$("$mentat" publish edit 42 --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "edit refuses a repository the publisher token cannot push to, sending nothing" 'cannot_push'
reset_stubs; touch "$STUB/no_push"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready refuses a repository the publisher token cannot push to, sending nothing" 'cannot_push'
reset_stubs; touch "$STUB/no_push"
out=$(MENTAT_PUBLISH_REPOS="example-org/example-repo" "$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "comment refuses a repository the publisher token cannot push to, MENTAT_PUBLISH_REPOS ignored" 'cannot_push && ! grep -q "MENTAT_PUBLISH_REPOS" <<<"$out"'
reset_stubs; touch "$STUB/repo_fail"
out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "comment refuses when the repository's permissions cannot be read" '[ "$rc" = 1 ] && grep -qF "could not read repository example-org/example-repo" <<<"$out" && no_write'

# --- mentat publish push ---
reset_stubs
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
check "push --dry-run succeeds on clean branch, loads the token from the fixed Keychain service, says nothing was sent and pushes nothing" \
  '[ "$rc" = 0 ] && grep -qxF "mentat-publish-github" "$STUB/security_services" && grep -q "nothing sent" <<<"$out" && [ ! -f "$STUB/remote_denied" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/test-branch'

# Dirty worktree: untracked, unstaged, staged.
printf 'untracked\n' >"$wt/untracked.txt"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
rm -f "$wt/untracked.txt"
check "push refuses dirty worktree (untracked file)" '[ "$rc" = 1 ] && grep -qi "dirty" <<<"$out"'

printf 'edit\n' >>"$wt/change.txt"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
git -C "$wt" checkout -q -- change.txt
check "push refuses dirty worktree (unstaged modification)" '[ "$rc" = 1 ] && grep -qi "dirty" <<<"$out"'

printf 'staged\n' >>"$wt/change.txt"
git -C "$wt" add change.txt
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
git -C "$wt" reset -q --hard HEAD
check "push refuses dirty worktree (staged modification)" '[ "$rc" = 1 ] && grep -qi "dirty" <<<"$out"'

# Wrong branch checked out.
out=$("$mentat" publish push main --worktree "$wt" --dry-run 2>&1); rc=$?
check "push refuses branch not checked out / default branch main" '[ "$rc" = 1 ] && grep -qi "default branch\|not main" <<<"$out"'

# Default branch checked out (main).
wt_main="$root/wt-main"
git clone -q "$bare" "$wt_main"
git -C "$wt_main" remote set-url origin "https://github.com/example-org/example-repo.git"
git -C "$wt_main" remote set-head origin main
out=$("$mentat" publish push main --worktree "$wt_main" --dry-run 2>&1); rc=$?
check "push refuses default branch main when checked out" '[ "$rc" = 1 ] && grep -qi "default branch" <<<"$out"'

# Custom default branch (trunk).
git -C "$wt_main" checkout -q -b trunk
git -C "$wt_main" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
out=$("$mentat" publish push trunk --worktree "$wt_main" --dry-run 2>&1); rc=$?
check "push refuses custom default branch from origin/HEAD" '[ "$rc" = 1 ] && grep -qi "default branch" <<<"$out"'

# Pre-push hook failure (gitleaks flags secret).
reset_stubs
touch "$STUB/gitleaks_fail"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
check "push refuses when Mentat pre-push hook (gitleaks) fails" '[ "$rc" = 1 ] && grep -qi "gitleaks\|pre-push\|refused" <<<"$out"'

# Missing or non-executable Mentat pre-push hook fails closed (--dry-run).
reset_stubs
mentat_copy="$root/mentat-copy"
mkdir -p "$mentat_copy"
cp -R "$root_dir/bin" "$root_dir/lib" "$root_dir/git-hooks" "$mentat_copy/"
mv "$mentat_copy/git-hooks/hooks/pre-push" "$root/pre-push.orig"
out=$("$mentat_copy/bin/mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
check "push --dry-run fails closed when Mentat pre-push hook is missing" '[ "$rc" = 1 ] && grep -qi "hook" <<<"$out"'
mv "$root/pre-push.orig" "$mentat_copy/git-hooks/hooks/pre-push"
chmod -x "$mentat_copy/git-hooks/hooks/pre-push"
out=$("$mentat_copy/bin/mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
chmod +x "$mentat_copy/git-hooks/hooks/pre-push"
check "push --dry-run fails closed when Mentat pre-push hook is not executable" '[ "$rc" = 1 ] && grep -qi "hook" <<<"$out"'

# Public-text check on outgoing commit messages.
wt_priv="$root/wt-priv"
git clone -q "$bare" "$wt_priv"
git -C "$wt_priv" config user.name "Stub User"
git -C "$wt_priv" config user.email "stub@example.invalid"
git -C "$wt_priv" remote set-url origin "https://github.com/example-org/example-repo.git"
git -C "$wt_priv" remote set-head origin main
git -C "$wt_priv" checkout -q -b feat/priv-msg
printf 'x\n' >"$wt_priv/x.txt"
git -C "$wt_priv" add x.txt
git -C "$wt_priv" commit -q -m "fix issue in StubSecretName"

reset_stubs
out=$("$mentat" publish push feat/priv-msg --worktree "$wt_priv" --dry-run 2>&1); rc=$?
check "push --dry-run refuses private word in outgoing commit message without printing match" '[ "$rc" = 1 ] && grep -qi "private name" <<<"$out" && ! grep -qi "StubSecretName" <<<"$out"'

reset_stubs
touch "$STUB/repo_fail"
out=$("$mentat" publish push feat/priv-msg --worktree "$wt_priv" 2>&1); rc=$?
check "push fails closed, naming the cause, when the visibility lookup fails" '[ "$rc" = 1 ] && grep -qi "could not read repository" <<<"$out" && [ -f "$STUB/curl_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/priv-msg'

reset_stubs
touch "$STUB/repo_private"
out=$("$mentat" publish push feat/priv-msg --worktree "$wt_priv" 2>&1); rc=$?
check "push allows private word in commit message when repo is confirmed private" '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/priv-msg'

# Unreadable private-words list fails closed on clean commit.
reset_stubs
chmod 000 "$LIST"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
chmod 600 "$LIST"
check "push fails closed when private-words list exists and is unreadable" '[ "$rc" = 1 ] && grep -qi "unreadable" <<<"$out"'

# Real push succeeds, uses dedicated Keychain service, never leaks token.
reset_stubs
out=$("$mentat" publish push feat/test-branch --worktree "$wt" 2>&1); rc=$?
check "real push succeeds, updates remote branch, uses default Keychain service, and never leaks token" \
  '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/test-branch && grep -qxF "mentat-publish-github" "$STUB/security_services" && ! grep -qF "$TOKEN" <<<"$out"'

# Fixed Keychain service ignores MENTAT_PUBLISH_KEYCHAIN_SERVICE override.
reset_stubs
printf 'mentat-publish-github\n' >"$STUB/expected_service"
printf 'second\n' >>"$wt/change.txt"
git -C "$wt" add change.txt
git -C "$wt" commit -q -m "second clean commit"
out=$(MENTAT_PUBLISH_KEYCHAIN_SERVICE="custom-publish-svc" "$mentat" publish push feat/test-branch --worktree "$wt" 2>&1); rc=$?
check "push ignores MENTAT_PUBLISH_KEYCHAIN_SERVICE and uses fixed Keychain service" \
  '[ "$rc" = 0 ] && grep -qxF "mentat-publish-github" "$STUB/security_services" && ! grep -qxF "custom-publish-svc" "$STUB/security_services"'

# Non-fast-forward refusal (both dry-run and real push).
reset_stubs
git -C "$wt" reset -q --hard HEAD~1
printf 'diverged\n' >"$wt/diverged.txt"
git -C "$wt" add diverged.txt
git -C "$wt" commit -q -m "diverged commit"
out=$("$mentat" publish push feat/test-branch --worktree "$wt" --dry-run 2>&1); rc=$?
check "push --dry-run refuses non-fast-forward update" '[ "$rc" = 1 ] && grep -qi "fast-forward" <<<"$out"'
out=$("$mentat" publish push feat/test-branch --worktree "$wt" 2>&1); rc=$?
check "real push refuses non-fast-forward update" '[ "$rc" = 1 ] && grep -qi "fast-forward" <<<"$out"'

# --- mentat publish pr ---
reset_stubs
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_priv" --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "pr refuses private word in title without printing match" '[ "$rc" = 1 ] && grep -qi "private name" <<<"$out" && ! grep -qi "StubSecretName" <<<"$out"'

out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_path" --worktree "$wt" --dry-run 2>&1); rc=$?
check "pr refuses local home path in body without printing match" '[ "$rc" = 1 ] && grep -qi "local path" <<<"$out" && ! grep -qi "stubperson" <<<"$out"'

out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_exact" --worktree "$wt" --dry-run 2>&1); rc=$?
check "pr refuses exact: private word in body" '[ "$rc" = 1 ] && grep -qi "private name" <<<"$out" && ! grep -qi "StubExactName" <<<"$out"'

chmod 000 "$LIST"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
chmod 600 "$LIST"
check "pr fails closed when private-words list is unreadable" '[ "$rc" = 1 ] && grep -qi "unreadable" <<<"$out"'

reset_stubs
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --draft --worktree "$wt" --dry-run 2>&1); rc=$?
check "pr --dry-run succeeds with reads only and says nothing was sent" '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && grep -qE "^GET	https://api.github.com/repos/example-org/example-repo	yes$" "$STUB/curl_calls" && ! grep -qvE "^GET	" "$STUB/curl_calls"'

reset_stubs
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --draft --worktree "$wt" 2>&1); rc=$?
check "pr creates draft PR via REST API, sends auth in chmod-600 config, and never leaks token" \
  '[ "$rc" = 0 ] && grep -q "created pull request #42" <<<"$out" && grep -qE "^POST	https://api.github.com/repos/example-org/example-repo/pulls	yes$" "$STUB/curl_calls" && grep -q "\"draft\":true\|\"draft\": true" "$STUB/curl_bodies" && grep -qxF "600" "$STUB/curl_cfg_modes" && ! grep -qF "$TOKEN" "$STUB/curl_argv" && ! grep -qF "$TOKEN" <<<"$out"'

# Idempotent PR update when open PR already exists.
reset_stubs
printf '[{"number":77,"head":{"ref":"feat/test-branch"},"base":{"ref":"main"},"html_url":"https://github.com/example-org/example-repo/pull/77"}]\n' >"$STUB/existing_pr"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr reconciles idempotently by updating existing open PR instead of failing" \
  '[ "$rc" = 0 ] && grep -q "updated pull request #77" <<<"$out" && grep -qE "^PATCH	https://api.github.com/repos/example-org/example-repo/pulls/77	yes$" "$STUB/curl_calls" && ! grep -qE "^POST	" "$STUB/curl_calls"'

# Failed visibility lookup fails closed on hit in pr.
reset_stubs
touch "$STUB/repo_fail"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_priv" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr fails closed, naming the cause, when the visibility lookup fails" '[ "$rc" = 1 ] && grep -qi "could not read repository" <<<"$out" && [ -f "$STUB/curl_calls" ] && ! grep -qE "^(POST|PATCH)	" "$STUB/curl_calls"'

# --- mentat publish edit ---
reset_stubs
out=$("$mentat" publish edit 42 --title-file "$title_priv" --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "edit refuses private word in title" '[ "$rc" = 1 ] && grep -qi "private name" <<<"$out"'

out=$("$mentat" publish edit 42 --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "edit --dry-run succeeds with reads only and says nothing was sent" '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && grep -qE "^GET	https://api.github.com/repos/example-org/example-repo	yes$" "$STUB/curl_calls" && ! grep -qvE "^GET	" "$STUB/curl_calls"'

reset_stubs
out=$("$mentat" publish edit 42 --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "edit sends PATCH and never leaks token" \
  '[ "$rc" = 0 ] && grep -q "updated pull request #42" <<<"$out" && grep -qE "^PATCH	https://api.github.com/repos/example-org/example-repo/pulls/42	yes$" "$STUB/curl_calls" && ! grep -qF "$TOKEN" "$STUB/curl_argv" && ! grep -qF "$TOKEN" <<<"$out"'

# --- mentat publish ready ---
reset_stubs
out=$("$mentat" publish ready 42 --worktree "$wt" --dry-run 2>&1); rc=$?
check "ready --dry-run reads the pull request and its reviews, writes nothing and says nothing was sent" '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && grep -qE "^GET	https://api.github.com/repos/example-org/example-repo/pulls/42	yes$" "$STUB/curl_calls" && grep -q "/pulls/42/reviews" "$STUB/curl_calls" && ! grep -qvE "^GET	" "$STUB/curl_calls"'
reset_stubs
printf '{"number":42,"state":"closed","draft":true,"node_id":"PR_stub42","head":{"sha":"1111111111111111111111111111111111111111"},"user":{"login":"example-bot"},"base":{"repo":{"owner":{"login":"example-owner","type":"User"}}}}\n' >"$STUB/pr_json"
out=$("$mentat" publish ready 42 --worktree "$wt" --dry-run 2>&1); rc=$?
check "ready --dry-run refuses a closed pull request as the real run does" '[ "$rc" = 1 ] && grep -q "is not open" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls"'

reset_stubs
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready marks draft PR ready via GraphQL and requests owner review" \
  '[ "$rc" = 0 ] && grep -qE "^POST	https://api.github.com/graphql	yes$" "$STUB/curl_calls" && grep -q "markPullRequestReadyForReview" "$STUB/curl_bodies" && grep -qE "^POST	https://api.github.com/repos/example-org/example-repo/pulls/42/requested_reviewers	yes$" "$STUB/curl_calls" && grep -q "example-owner" "$STUB/curl_bodies"'

# Ready skips requesting review when owner already APPROVED on current head.
reset_stubs
printf '[{"user":{"login":"example-owner"},"state":"APPROVED","commit_id":"1111111111111111111111111111111111111111","submitted_at":"2026-12-01T00:00:00Z"}]\n' >"$STUB/reviews_json"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready skips requesting review when owner already approved on head" \
  '[ "$rc" = 0 ] && ! grep -q "requested_reviewers" "$STUB/curl_calls"'

# Ready requests review when owner approved only an older commit, or reviews lookup fails.
reset_stubs
printf '[{"user":{"login":"example-owner"},"state":"APPROVED","commit_id":"2222222222222222222222222222222222222222","submitted_at":"2026-12-01T00:00:00Z"}]\n' >"$STUB/reviews_json"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready requests owner review when approval is on an older commit" \
  '[ "$rc" = 0 ] && grep -q "requested_reviewers" "$STUB/curl_calls"'

reset_stubs
touch "$STUB/reviews_fail"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready requests owner review when reading reviews fails" \
  '[ "$rc" = 0 ] && grep -q "requested_reviewers" "$STUB/curl_calls"'

# Ready skips requesting review for Organization owner or owner-as-author.
reset_stubs
printf '{"number":42,"state":"open","draft":false,"node_id":"PR_stub42","head":{"sha":"1111111111111111111111111111111111111111"},"user":{"login":"example-bot"},"base":{"repo":{"owner":{"login":"example-org","type":"Organization"}}},"html_url":"https://github.com/example-org/example-repo/pull/42"}\n' >"$STUB/pr_json"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready skips GraphQL when non-draft and skips owner request for Organization" \
  '[ "$rc" = 0 ] && ! grep -q "graphql" "$STUB/curl_calls" && ! grep -q "requested_reviewers" "$STUB/curl_calls"'

# Push permission is read again right before each write ready sends: lost while the pull
# request is read, nothing is sent; lost when it is marked ready, the review is not requested.
reset_stubs; touch "$STUB/revoke_on_pull_read"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready refuses to mark ready when push permission is lost while the pull request is read, sending nothing" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && ! grep -q "^POST" "$STUB/curl_calls"'
reset_stubs; touch "$STUB/revoke_on_ready"
out=$("$mentat" publish ready 42 --worktree "$wt" 2>&1); rc=$?
check "ready refuses the review request when push permission is lost after marking ready, requesting no review" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && grep -qE "^POST	https://api.github.com/graphql	yes$" "$STUB/curl_calls" && ! grep -q "requested_reviewers" "$STUB/curl_calls"'

# --- mentat publish comment ---
for heading in "## Local Claude review of abc: clean" "## Outside review of abc: spec fingerprint none" "## Mentat review of abc" $'\n\n## Local Claude review' $'  \r\n  ## Outside review' $'\n## Mentat review'; do
  reset_stubs
  f="$root/heading.md"
  printf '%s\n\nBody text.\n' "$heading" >"$f"
  out=$("$mentat" publish comment 42 --body-file "$f" --worktree "$wt" --dry-run 2>&1); rc=$?
  label=${heading//$'\n'/\\n}
  label=${label//$'\r'/\\r}
  check "comment refuses reserved review heading: $label" '[ "$rc" = 1 ] && grep -qi "review heading" <<<"$out"'
done
# A build record is posted only by mentat build-record, which mentat status reads.
for heading in "## Build record of 4444444444444444444444444444444444444444" $'\n  ## Build record of abc'; do
  reset_stubs
  f="$root/heading.md"
  printf '%s\n\n- Built by: claude\n' "$heading" >"$f"
  out=$("$mentat" publish comment 42 --body-file "$f" --worktree "$wt" --dry-run 2>&1); rc=$?
  label=${heading//$'\n'/\\n}
  check "comment refuses the build record heading: $label" '[ "$rc" = 1 ] && grep -qi "build record heading" <<<"$out"'
done

reset_stubs
out=$("$mentat" publish comment 42 --body-file "$body_blank" --worktree "$wt" --dry-run 2>&1); rc=$?
check "comment refuses blank body" '[ "$rc" = 1 ] && grep -qi "empty\|blank" <<<"$out"'

out=$("$mentat" publish comment 42 --body-file "$body_path" --worktree "$wt" --dry-run 2>&1); rc=$?
check "comment refuses local home path in body" '[ "$rc" = 1 ] && grep -qi "local path" <<<"$out"'

out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "comment --dry-run confirms the pull request with reads only and says nothing was sent" '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && grep -qE "^GET	https://api.github.com/repos/example-org/example-repo/pulls/42	yes$" "$STUB/curl_calls" && ! grep -qvE "^GET	" "$STUB/curl_calls"'
reset_stubs
touch "$STUB/pr_404"
out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "comment --dry-run refuses a number that is not a pull request as the real run does" '[ "$rc" = 1 ] && grep -qi "not found" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls"'

reset_stubs
out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "comment posts via REST API and never leaks token" \
  '[ "$rc" = 0 ] && grep -q "commented on pull request #42" <<<"$out" && grep -qE "^POST	https://api.github.com/repos/example-org/example-repo/issues/42/comments	yes$" "$STUB/curl_calls" && ! grep -qF "$TOKEN" "$STUB/curl_argv" && ! grep -qF "$TOKEN" <<<"$out"'

# Push permission is read again right before the comment is posted, never taken from an earlier
# read: lost after the repository was read for the public-text check, or while the pull request
# was read, the comment is refused, nothing posted.
reset_stubs; touch "$STUB/repo_private" "$STUB/revoke_after_repo_read"
out=$("$mentat" publish comment 42 --body-file "$body_exact" --worktree "$wt" 2>&1); rc=$?
check "comment refuses when push permission is lost after an earlier read of the repository, posting nothing" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && [ "$(grep -c "^GET	https://api.github.com/repos/example-org/example-repo	yes$" "$STUB/curl_calls")" = 2 ] && ! grep -q "^POST" "$STUB/curl_calls"'
reset_stubs; touch "$STUB/revoke_on_pull_read"
out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "comment refuses when push permission is lost while the pull request is read, posting nothing" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && ! grep -q "^POST" "$STUB/curl_calls"'

# --- Regression checks for Codex review findings ---
reset_stubs
# 1. Missing or non-executable Mentat pre-push hook fails closed on REAL push (not only --dry-run).
wt_nohook="$root/wt-nohook"
git clone -q "$bare" "$wt_nohook"
git -C "$wt_nohook" config user.name "Stub User"
git -C "$wt_nohook" config user.email "stub@example.invalid"
git -C "$wt_nohook" remote set-url origin "https://github.com/example-org/example-repo.git"
git -C "$wt_nohook" remote set-head origin main
git -C "$wt_nohook" checkout -q -b feat/nohook-real
printf 'nh\n' >"$wt_nohook/nh.txt"
git -C "$wt_nohook" add nh.txt
git -C "$wt_nohook" commit -q -m "clean commit"
mv "$mentat_copy/git-hooks/hooks/pre-push" "$root/pre-push.orig"
out=$("$mentat_copy/bin/mentat" publish push feat/nohook-real --worktree "$wt_nohook" 2>&1); rc=$?
check "real push fails closed when Mentat pre-push hook is missing" '[ "$rc" = 1 ] && grep -qi "hook" <<<"$out" && [ ! -f "$STUB/security_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/nohook-real'
mv "$root/pre-push.orig" "$mentat_copy/git-hooks/hooks/pre-push"
chmod -x "$mentat_copy/git-hooks/hooks/pre-push"
out=$("$mentat_copy/bin/mentat" publish push feat/nohook-real --worktree "$wt_nohook" 2>&1); rc=$?
chmod +x "$mentat_copy/git-hooks/hooks/pre-push"
check "real push fails closed when Mentat pre-push hook is not executable" '[ "$rc" = 1 ] && grep -qi "hook" <<<"$out" && [ ! -f "$STUB/security_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/nohook-real'

# 2. Extra remote.origin.pushurl does not receive pushes.
extra_bare="$root/bare-extra.git"
git init -q --bare -b main "$extra_bare"
git -C "$wt_nohook" remote set-url --add --push origin "$extra_bare"
out=$("$mentat" publish push feat/nohook-real --worktree "$wt_nohook" 2>&1); rc=$?
check "real push ignores extra remote.origin.pushurl and pushes only to the checked repo" \
  '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/nohook-real && ! git --git-dir="$extra_bare" show-ref --verify --quiet refs/heads/feat/nohook-real'

# 3. bash -x never leaks the Keychain token to stdout or stderr.
reset_stubs
out=$(bash -x "$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "bash -x never leaks the publisher token" '[ "$rc" = 0 ] && ! grep -qF "$TOKEN" <<<"$out"'

# 4. --dry-run does not execute repo-local pre-push hook side effects.
reset_stubs
cat >"$wt_nohook/.git/hooks/pre-push" <<'HOOKEOF'
#!/usr/bin/env bash
touch "$STUB/local_hook_ran"
exit 0
HOOKEOF
chmod +x "$wt_nohook/.git/hooks/pre-push"
out=$("$mentat" publish push feat/nohook-real --worktree "$wt_nohook" --dry-run 2>&1); rc=$?
check "push --dry-run skips repository-local pre-push hook side effects" '[ "$rc" = 0 ] && [ ! -f "$STUB/local_hook_ran" ]'

# 5. status.showUntrackedFiles=no does not hide untracked files from dirty check.
git -C "$wt_nohook" config status.showUntrackedFiles no
printf 'hidden\n' >"$wt_nohook/hidden-untracked.txt"
out=$("$mentat" publish push feat/nohook-real --worktree "$wt_nohook" --dry-run 2>&1); rc=$?
rm -f "$wt_nohook/hidden-untracked.txt"
git -C "$wt_nohook" config --unset status.showUntrackedFiles
check "push refuses untracked file even when status.showUntrackedFiles=no" '[ "$rc" = 1 ] && grep -qi "dirty" <<<"$out"'

# 6. Unreadable private-words fails closed even for a confirmed private repository.
reset_stubs
touch "$STUB/repo_private"
chmod 000 "$LIST"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
chmod 600 "$LIST"
check "pr fails closed on unreadable private-words even when repo is private" '[ "$rc" = 1 ] && grep -qi "unreadable" <<<"$out" && [ ! -f "$STUB/curl_calls" ]'

# 8. pr reconciles race condition when POST returns 422 after concurrent creation.
reset_stubs
printf '[{"number":88,"head":{"ref":"feat/test-branch"},"base":{"ref":"main"},"html_url":"https://github.com/example-org/example-repo/pull/88"}]\n' >"$STUB/race_pr"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr reconciles 422 race by updating concurrently created open PR" \
  '[ "$rc" = 0 ] && grep -q "updated pull request #88" <<<"$out" && grep -qE "^PATCH	https://api.github.com/repos/example-org/example-repo/pulls/88	yes$" "$STUB/curl_calls"'

# Push permission is read again right before each write pr sends, never taken from an earlier
# read: lost while open pull requests are listed, the create or the update is refused; lost
# when the create is answered 422, the update that follows is refused.
reset_stubs; touch "$STUB/revoke_on_list_read"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr refuses the create when push permission is lost while open pull requests are listed, sending nothing" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && ! grep -qE "^(POST|PATCH)	" "$STUB/curl_calls"'
reset_stubs; touch "$STUB/revoke_on_list_read"
printf '[{"number":77,"head":{"ref":"feat/test-branch"},"base":{"ref":"main"},"html_url":"https://github.com/example-org/example-repo/pull/77"}]\n' >"$STUB/existing_pr"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr refuses the update when push permission is lost while open pull requests are listed, sending nothing" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && ! grep -qE "^(POST|PATCH)	" "$STUB/curl_calls"'
reset_stubs; touch "$STUB/revoke_on_create"
printf '[{"number":88,"head":{"ref":"feat/test-branch"},"base":{"ref":"main"},"html_url":"https://github.com/example-org/example-repo/pull/88"}]\n' >"$STUB/race_pr"
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "pr refuses the update after a 422 when push permission is lost meanwhile, sending no update" \
  '[ "$rc" = 1 ] && grep -qF "cannot push to example-org/example-repo" <<<"$out" && ! grep -qE "^PATCH	" "$STUB/curl_calls"'

# 9. comment refuses regular issue numbers (GET /pulls/<N> returns 404).
reset_stubs
touch "$STUB/pr_404"
out=$("$mentat" publish comment 42 --body-file "$body_ok" --worktree "$wt" 2>&1); rc=$?
check "comment refuses non-PR issue number when GET /pulls/<N> returns 404" \
  '[ "$rc" = 1 ] && grep -qi "not found" <<<"$out" && ! grep -q "/issues/42/comments" "$STUB/curl_calls"'

# --- Regression checks for outside review findings ---
wt_fix="$root/wt-fix"
git clone -q "$bare" "$wt_fix"
git -C "$wt_fix" config user.name "Stub User"
git -C "$wt_fix" config user.email "stub@example.invalid"
git -C "$wt_fix" remote set-url origin "https://github.com/example-org/example-repo.git"
git -C "$wt_fix" remote set-head origin main
# new_branch <name>: checks out a new branch from main in $wt_fix with one clean commit.
new_branch() {
  git -C "$wt_fix" checkout -q main
  git -C "$wt_fix" checkout -q -b "$1"
  printf '%s\n' "$1" >"$wt_fix/branch.txt"
  git -C "$wt_fix" add branch.txt
  git -C "$wt_fix" commit -q -m "clean commit"
}
other_bare="$root/bare-other.git"
git init -q --bare -b main "$other_bare"

# 1. A git url rewrite of the push URL is refused, in any config scope.
reset_stubs
new_branch feat/rewrite-global
git config --global "url.git@github.com:.insteadOf" "https://github.com/"
out=$("$mentat" publish push feat/rewrite-global --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run refuses a global HTTPS-to-SSH insteadOf rewrite of the push URL" '[ "$rc" = 1 ] && grep -qi "rewrite" <<<"$out"'
out=$("$mentat" publish push feat/rewrite-global --worktree "$wt_fix" 2>&1); rc=$?
git config --global --remove-section "url.git@github.com:"
check "real push refuses a global HTTPS-to-SSH insteadOf rewrite of the push URL" \
  '[ "$rc" = 1 ] && grep -qi "rewrite" <<<"$out" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/rewrite-global'

reset_stubs
new_branch feat/rewrite-push
git -C "$wt_fix" config "url.$other_bare.pushInsteadOf" "https://github.com/example-org/example-repo.git"
out=$("$mentat" publish push feat/rewrite-push --worktree "$wt_fix" 2>&1); rc=$?
git -C "$wt_fix" config --remove-section "url.$other_bare"
check "real push refuses a repository-specific pushInsteadOf rewrite and pushes nowhere" \
  '[ "$rc" = 1 ] && grep -qi "rewrite" <<<"$out" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/rewrite-push && ! git --git-dir="$other_bare" show-ref --verify --quiet refs/heads/feat/rewrite-push'

reset_stubs
new_branch feat/rewrite-other
git -C "$wt_fix" config "url.https://github.com/.insteadOf" "git@github.com:"
git -C "$wt_fix" config "url.ssh://git@git.example.invalid/.pushInsteadOf" "https://git.example.invalid/"
out=$("$mentat" publish push feat/rewrite-other --worktree "$wt_fix" 2>&1); rc=$?
git -C "$wt_fix" config --remove-section "url.https://github.com/"
git -C "$wt_fix" config --remove-section "url.ssh://git@git.example.invalid/"
check "real push still pushes when configured rewrites do not match the push URL" \
  '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/rewrite-other'

# 2. push.followTags does not publish reachable annotated tags with the branch.
reset_stubs
new_branch feat/follow-tags
git -C "$wt_fix" tag -a stub-tag-1 -m "stub annotated tag"
git -C "$wt_fix" config push.followTags true
out=$("$mentat" publish push feat/follow-tags --worktree "$wt_fix" 2>&1); rc=$?
git -C "$wt_fix" config --unset push.followTags
check "real push with push.followTags publishes the branch but no tag" \
  '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/follow-tags && ! git --git-dir="$bare" show-ref --verify --quiet refs/tags/stub-tag-1'

# push.recurseSubmodules=only does not replace the branch push with a submodule push.
reset_stubs
new_branch feat/recurse-only
git -C "$wt_fix" config push.recurseSubmodules only
out=$("$mentat" publish push feat/recurse-only --worktree "$wt_fix" 2>&1); rc=$?
git -C "$wt_fix" config --unset push.recurseSubmodules
check "real push with push.recurseSubmodules=only still publishes the branch" \
  '[ "$rc" = 0 ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/recurse-only'

# --dry-run leaves the index alone when a tracked file's timestamp changed but its content did not.
reset_stubs
new_branch feat/dry-run-index
touch -t 202001010000 "$wt_fix/branch.txt"
index_before=$(cksum <"$wt_fix/.git/index")
out=$("$mentat" publish push feat/dry-run-index --worktree "$wt_fix" --dry-run 2>&1); rc=$?
index_after=$(cksum <"$wt_fix/.git/index")
check "push --dry-run does not rewrite the index after a tracked file is touched" \
  '[ "$rc" = 0 ] && grep -q "dry-run: would push" <<<"$out" && [ "$index_before" = "$index_after" ]'

# 3. The branch name gets the same public-text check as commit messages.
reset_stubs
new_branch feat/StubSecretName-fix
out=$("$mentat" publish push feat/StubSecretName-fix --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run refuses a private word in the branch name without printing it" \
  '[ "$rc" = 1 ] && grep -qi "branch name" <<<"$out" && grep -qi "private name" <<<"$out" && ! grep -qi "StubSecretName" <<<"$out"'
out=$("$mentat" publish push feat/StubSecretName-fix --worktree "$wt_fix" 2>&1); rc=$?
check "real push refuses a private word in the branch name for a public repository" \
  '[ "$rc" = 1 ] && grep -qi "branch name" <<<"$out" && ! grep -qi "StubSecretName" <<<"$out" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/StubSecretName-fix'

# 4. A long title or body is not read as empty (no pipe into grep -q under pipefail).
reset_stubs
body_long="$root/body-long.md"
title_long="$root/title-long.txt"
printf 'Long clean body.\n' >"$body_long"
i=0
while [ "$i" -lt 2000 ]; do
  printf 'clean filler line number %s for a long comment body, well past a pipe buffer.\n' "$i"
  i=$((i + 1))
done >>"$body_long"
cp "$body_long" "$title_long"
out=$("$mentat" publish comment 42 --body-file "$body_long" --worktree "$wt" --dry-run 2>&1); rc=$?
check "comment accepts a long body" '[ "$rc" = 0 ] && ! grep -qi "empty" <<<"$out"'
out=$("$mentat" publish pr --head feat/test-branch --title-file "$title_long" --body-file "$body_ok" --worktree "$wt" --dry-run 2>&1); rc=$?
check "pr refuses a long multi-line title as more than one line, not as empty" '[ "$rc" = 1 ] && grep -qi "single line" <<<"$out"'

# 5. mentat publish push ignores MENTAT_GIT_HOOKS_DIR and core.hooksPath overrides
# (GIT_CONFIG_* and global git config) and always runs Mentat's own pre-push hook.
fake_hooks="$root/fake-hooks"
mkdir -p "$fake_hooks/hooks"
cat >"$fake_hooks/hooks/pre-push" <<'HOOKEOF'
#!/usr/bin/env bash
touch "$STUB/fake_hook_ran"
exit 0
HOOKEOF
chmod +x "$fake_hooks/hooks/pre-push"
: >"$fake_hooks/own-hook.sh"

new_branch feat/ignore-hooks-dir
reset_stubs
out=$(MENTAT_GIT_HOOKS_DIR="$fake_hooks" "$mentat" publish push feat/ignore-hooks-dir --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run ignores MENTAT_GIT_HOOKS_DIR fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ]'
reset_stubs
touch "$STUB/gitleaks_fail"
out=$(MENTAT_GIT_HOOKS_DIR="$fake_hooks" "$mentat" publish push feat/ignore-hooks-dir --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run still fails via Mentat's pre-push hook when MENTAT_GIT_HOOKS_DIR points at passing fake hook" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && grep -qi "gitleaks\|pre-push\|refused" <<<"$out"'
reset_stubs
touch "$STUB/gitleaks_fail"
out=$(MENTAT_GIT_HOOKS_DIR="$fake_hooks" "$mentat" publish push feat/ignore-hooks-dir --worktree "$wt_fix" 2>&1); rc=$?
check "real push still fails via Mentat's pre-push hook when MENTAT_GIT_HOOKS_DIR points at passing fake hook" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ignore-hooks-dir'
reset_stubs
out=$(MENTAT_GIT_HOOKS_DIR="$fake_hooks" "$mentat" publish push feat/ignore-hooks-dir --worktree "$wt_fix" 2>&1); rc=$?
check "real push ignores MENTAT_GIT_HOOKS_DIR fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ignore-hooks-dir'

new_branch feat/ignore-git-config
reset_stubs
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$fake_hooks/hooks" "$mentat" publish push feat/ignore-git-config --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run ignores GIT_CONFIG_* core.hooksPath fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ]'
reset_stubs
touch "$STUB/gitleaks_fail"
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$fake_hooks/hooks" "$mentat" publish push feat/ignore-git-config --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run still fails via Mentat's pre-push hook when GIT_CONFIG_* core.hooksPath points at passing fake hook" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && grep -qi "gitleaks\|pre-push\|refused" <<<"$out"'
reset_stubs
touch "$STUB/gitleaks_fail"
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$fake_hooks/hooks" "$mentat" publish push feat/ignore-git-config --worktree "$wt_fix" 2>&1); rc=$?
check "real push still fails via Mentat's pre-push hook when GIT_CONFIG_* core.hooksPath points at passing fake hook" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ignore-git-config'
reset_stubs
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$fake_hooks/hooks" "$mentat" publish push feat/ignore-git-config --worktree "$wt_fix" 2>&1); rc=$?
check "real push ignores GIT_CONFIG_* core.hooksPath fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ignore-git-config'

new_branch feat/ignore-global-hooks
git config --global core.hooksPath "$fake_hooks/hooks"
check "global core.hooksPath test fixture is configured in isolated GIT_CONFIG_GLOBAL" \
  '[ "$(git config --global --get core.hooksPath 2>/dev/null)" = "$fake_hooks/hooks" ]'
reset_stubs
out=$("$mentat" publish push feat/ignore-global-hooks --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run ignores global core.hooksPath fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ]'
reset_stubs
out=$("$mentat" publish push feat/ignore-global-hooks --worktree "$wt_fix" 2>&1); rc=$?
git config --global --unset core.hooksPath
check "real push ignores global core.hooksPath fake hook and runs Mentat's pre-push hook" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ignore-global-hooks'

# 6. Config-defined pre-push hooks (hook.<name>.event = pre-push) are refused.
new_branch feat/reject-config-hook
reset_stubs
out=$(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=hook.fake.event GIT_CONFIG_VALUE_0=pre-push GIT_CONFIG_KEY_1=hook.fake.command GIT_CONFIG_VALUE_1="$fake_hooks/hooks/pre-push" "$mentat" publish push feat/reject-config-hook --worktree "$wt_fix" --dry-run 2>&1); rc=$?
check "push --dry-run refuses config-defined pre-push hook (hook.<name>.event)" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && grep -qi "pre-push hook" <<<"$out"'
reset_stubs
out=$(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=hook.fake.event GIT_CONFIG_VALUE_0=pre-push GIT_CONFIG_KEY_1=hook.fake.command GIT_CONFIG_VALUE_1="$fake_hooks/hooks/pre-push" "$mentat" publish push feat/reject-config-hook --worktree "$wt_fix" 2>&1); rc=$?
check "real push refuses config-defined pre-push hook without loading token or pushing" \
  '[ "$rc" = 1 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ ! -f "$STUB/security_calls" ] && grep -qi "pre-push hook" <<<"$out" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/reject-config-hook'
reset_stubs
out=$(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=hook.other.event GIT_CONFIG_VALUE_0=pre-commit GIT_CONFIG_KEY_1=hook.other.command GIT_CONFIG_VALUE_1="$fake_hooks/hooks/pre-push" "$mentat" publish push feat/reject-config-hook --worktree "$wt_fix" 2>&1); rc=$?
check "real push allows unrelated config-defined hook event (pre-commit)" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/fake_hook_ran" ] && [ -f "$STUB/gitleaks_calls" ] && git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/reject-config-hook'

# --- A dry run checks what its real run checks, with the token, against the remote ---
# new_clone <dir>: clones the bare repository into <dir> with origin set to its GitHub URL.
new_clone() {
  git clone -q "$bare" "$1"
  git -C "$1" config user.name "Stub User"
  git -C "$1" config user.email "stub@example.invalid"
  git -C "$1" remote set-url origin "https://github.com/example-org/example-repo.git"
}

# a. A new branch on a private repository whose history holds a flagged commit that is
# already on the remote: only the outgoing commits are scanned.
wt_hist="$root/wt-hist"
new_clone "$wt_hist"
git -C "$wt_hist" remote set-head origin main
git -C "$wt_hist" checkout -q -b feat/old-flagged
printf 'STUB-FLAGGED-MARKER\n' >"$wt_hist/flagged.txt"
git -C "$wt_hist" add flagged.txt
git -C "$wt_hist" commit -q -m "commit already on the remote"
"$REAL_GIT" -C "$wt_hist" push -q "$bare" feat/old-flagged
git -C "$wt_hist" checkout -q -b feat/after-flagged
printf 'clean\n' >"$wt_hist/after.txt"
git -C "$wt_hist" add after.txt
git -C "$wt_hist" commit -q -m "clean outgoing commit"
reset_stubs
touch "$STUB/repo_private" "$STUB/flag_marker"
out=$("$mentat" publish push feat/after-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
check "push --dry-run of a new branch scans only the commits the remote lacks, read with the token" \
  '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && [ ! -f "$STUB/remote_denied" ] && grep -q "after.txt" "$STUB/gitleaks_input" && ! grep -q "STUB-FLAGGED-MARKER" "$STUB/gitleaks_input" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/after-flagged'
reset_stubs
git -C "$wt_hist" checkout -q -b feat/new-flagged
printf 'STUB-FLAGGED-MARKER again\n' >"$wt_hist/new-flagged.txt"
git -C "$wt_hist" add new-flagged.txt
git -C "$wt_hist" commit -q -m "flagged outgoing commit"
reset_stubs
touch "$STUB/repo_private" "$STUB/flag_marker"
out=$("$mentat" publish push feat/new-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
check "push --dry-run still refuses a flagged outgoing commit" \
  '[ "$rc" = 1 ] && grep -q "stub-flagged-rule" <<<"$out" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/new-flagged'
git -C "$wt_hist" checkout -q feat/after-flagged
# The credential reaches the hook from a temporary folder whose path has a space and a quote.
reset_stubs
touch "$STUB/repo_private"
odd_tmp="$root/tmp dir's copy"
mkdir -p "$odd_tmp"
out=$(TMPDIR="$odd_tmp" "$mentat" publish push feat/after-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
check "push --dry-run gives the hook the credential from a temporary path with a space and a quote" \
  '[ "$rc" = 0 ] && [ ! -f "$STUB/remote_denied" ] && ! grep -q "STUB-FLAGGED-MARKER" "$STUB/gitleaks_input"'

# b. Stale local tracking refs: the remote's refs decide, as in the real push.
wt_stale="$root/wt-stale"
new_clone "$wt_stale"
git -C "$wt_stale" remote set-head origin main
git -C "$wt_stale" checkout -q -b feat/stale
printf 'a\n' >"$wt_stale/stale.txt"
git -C "$wt_stale" add stale.txt
git -C "$wt_stale" commit -q -m "first stale commit"
stale_a=$(git -C "$wt_stale" rev-parse HEAD)
printf 'b\n' >>"$wt_stale/stale.txt"
git -C "$wt_stale" commit -q -am "commit pushed by someone else"
"$REAL_GIT" -C "$wt_stale" push -q "$bare" feat/stale
git -C "$wt_stale" reset -q --hard "$stale_a"
git -C "$wt_stale" update-ref refs/remotes/origin/feat/stale "$stale_a"
printf 'c\n' >>"$wt_stale/stale.txt"
git -C "$wt_stale" commit -q -am "local commit on the stale ref"
reset_stubs
out=$("$mentat" publish push feat/stale --worktree "$wt_stale" --dry-run 2>&1); rc=$?
check "push --dry-run with a stale tracking ref refuses a push that is not a fast-forward on the remote" \
  '[ "$rc" = 1 ] && grep -qi "fast-forward" <<<"$out" && [ "$(git -C "$wt_stale" rev-parse refs/remotes/origin/feat/stale)" = "$stale_a" ]'
out=$("$mentat" publish push feat/stale --worktree "$wt_stale" 2>&1); rc=$?
check "real push with a stale tracking ref refuses the same push" '[ "$rc" = 1 ] && grep -qi "fast-forward" <<<"$out"'

# c. An empty remote, and a default branch only the remote names.
empty_bare="$root/bare-empty.git"
git init -q --bare -b main "$empty_bare"
reset_stubs
out=$(GIT_ROUTE_TO="$empty_bare" "$mentat" publish push feat/after-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
check "push --dry-run to an empty remote is refused as the real push is" \
  '[ "$rc" = 1 ] && grep -q "no branches yet" <<<"$out" && [ -z "$(git --git-dir="$empty_bare" for-each-ref)" ]'
out=$(GIT_ROUTE_TO="$empty_bare" "$mentat" publish push feat/after-flagged --worktree "$wt_hist" 2>&1); rc=$?
check "real push to an empty remote is refused" '[ "$rc" = 1 ] && grep -q "no branches yet" <<<"$out"'
trunk_bare="$root/bare-trunk.git"
"$REAL_GIT" clone -q --bare "$bare" "$trunk_bare"
"$REAL_GIT" --git-dir="$trunk_bare" branch -q trunk main
"$REAL_GIT" --git-dir="$trunk_bare" symbolic-ref HEAD refs/heads/trunk
wt_trunk="$root/wt-trunk"
new_clone "$wt_trunk"
git -C "$wt_trunk" remote set-head origin -d
git -C "$wt_trunk" checkout -q -b trunk
printf 't\n' >"$wt_trunk/t.txt"
git -C "$wt_trunk" add t.txt
git -C "$wt_trunk" commit -q -m "trunk commit"
reset_stubs
out=$(GIT_ROUTE_TO="$trunk_bare" "$mentat" publish push trunk --worktree "$wt_trunk" --dry-run 2>&1); rc=$?
check "push --dry-run refuses the remote's default branch when no local origin/HEAD names it" \
  '[ "$rc" = 1 ] && grep -qi "default branch" <<<"$out" && [ "$(git --git-dir="$trunk_bare" rev-parse trunk)" = "$(git --git-dir="$trunk_bare" rev-parse main)" ]'

# d. A private word passes on a private repository and is refused on a public one.
for cmd in pr edit comment; do
  case $cmd in
    pr) set -- pr --head feat/test-branch --title-file "$title_priv" --body-file "$body_ok" ;;
    edit) set -- edit 42 --title-file "$title_priv" ;;
    comment) set -- comment 42 --body-file "$body_exact" ;;
  esac
  reset_stubs
  touch "$STUB/repo_private"
  out=$("$mentat" publish "$@" --worktree "$wt" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run with a private word passes on a private repository" \
    '[ "$rc" = 0 ] && grep -q "nothing sent" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls"'
  reset_stubs
  out=$("$mentat" publish "$@" --worktree "$wt" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run with a private word is refused on a public repository" \
    '[ "$rc" = 1 ] && grep -qi "private name" <<<"$out" && ! grep -qi "StubSecretName\|StubExactName" <<<"$out"'
done
set --

# e. pr with no base and no local origin/HEAD takes the repository's default branch.
reset_stubs
out=$("$mentat" publish pr --head trunk --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt_trunk" --dry-run 2>&1); rc=$?
check "pr --dry-run with no base and no local origin/HEAD takes the default branch the real run takes" \
  '[ "$rc" = 0 ] && grep -q "trunk -> main" <<<"$out"'

# f. No token, a rejected token, an unreadable remote: each fails naming the cause.
for cmd in push pr edit ready comment; do
  case $cmd in
    push) set -- push feat/after-flagged --worktree "$wt_hist" ;;
    pr) set -- pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" ;;
    edit) set -- edit 42 --body-file "$body_ok" --worktree "$wt" ;;
    ready) set -- ready 42 --worktree "$wt" ;;
    comment) set -- comment 42 --body-file "$body_ok" --worktree "$wt" ;;
  esac
  reset_stubs
  touch "$STUB/security_fail"
  out=$("$mentat" publish "$@" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run with no token fails naming the Keychain item" \
    '[ "$rc" = 1 ] && grep -q "Keychain service mentat-publish-github" <<<"$out" && [ ! -f "$STUB/curl_calls" ] && [ ! -f "$STUB/gitleaks_calls" ]'
  reset_stubs
  touch "$STUB/wrong_token"
  out=$("$mentat" publish "$@" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run with a rejected token fails naming the Keychain item" \
    '[ "$rc" = 1 ] && grep -q "Keychain service mentat-publish-github" <<<"$out" && grep -qi "rejected" <<<"$out" && ! grep -qvE "^UNAUTHORIZED|^GET	" "$STUB/curl_calls" && [ ! -f "$STUB/gitleaks_calls" ]'
  reset_stubs
  touch "$STUB/repo_fail"
  out=$("$mentat" publish "$@" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run with an unreadable repository fails naming it" \
    '[ "$rc" = 1 ] && grep -q "could not read repository example-org/example-repo" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls" && [ ! -f "$STUB/gitleaks_calls" ]'
done
set --
reset_stubs
touch "$STUB/remote_down"
out=$("$mentat" publish push feat/after-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
check "push --dry-run with an unreachable remote fails naming it and never scans the whole history" \
  '[ "$rc" = 1 ] && grep -q "could not read remote refs for example-org/example-repo" <<<"$out" && [ ! -f "$STUB/gitleaks_calls" ]'
# Publish's own read succeeds and the hook's lookup then fails: the push dry run and the
# real push each refuse naming the remote read, and never scan the whole history (which
# holds a flagged commit already on the remote).
for mode in dry-run real; do
  reset_stubs
  touch "$STUB/repo_private" "$STUB/flag_marker"
  printf '1\n' >"$STUB/lookups_ok"
  if [ "$mode" = dry-run ]; then
    out=$("$mentat" publish push feat/after-flagged --worktree "$wt_hist" --dry-run 2>&1); rc=$?
  else
    out=$("$mentat" publish push feat/after-flagged --worktree "$wt_hist" 2>&1); rc=$?
  fi
  check "push ($mode) whose hook cannot read the remote's refs after publish's read fails naming the read and never scans" \
    '[ "$rc" = 1 ] && [ -f "$STUB/lookup_down" ] && grep -q "could not read the refs of the repository pushed to" <<<"$out" && [ ! -f "$STUB/gitleaks_calls" ] && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/after-flagged'
done
# An ordinary git push through the hooks, outside mentat publish, whose lookup fails
# still scans every commit reachable from the push, as before.
reset_stubs
touch "$STUB/flag_marker"
printf '0\n' >"$STUB/lookups_ok"
out=$(cd "$wt_hist" && env -u MENTAT_PUBLISH_PUSH git -c "core.hooksPath=$root_dir/git-hooks/hooks" push -q "$(stub-ext-url "$bare")" feat/after-flagged:refs/heads/feat/ordinary 2>&1); rc=$?
check "an ordinary git push through the hooks whose lookup fails still scans the whole history" \
  '[ "$rc" != 0 ] && [ -f "$STUB/lookup_down" ] && grep -q "stub-flagged-rule" <<<"$out" && grep -q "STUB-FLAGGED-MARKER" "$STUB/gitleaks_input" && ! git --git-dir="$bare" show-ref --verify --quiet refs/heads/feat/ordinary'

# g. No dry run changes a remote ref, a pull request, a comment or a local tracking ref.
remote_before=$(git --git-dir="$bare" for-each-ref)
tracking_before=$(git -C "$wt_hist" for-each-ref refs/remotes; git -C "$wt" for-each-ref refs/remotes)
for cmd in push pr edit ready comment; do
  case $cmd in
    push) set -- push feat/after-flagged --worktree "$wt_hist" ;;
    pr) set -- pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" ;;
    edit) set -- edit 42 --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" ;;
    ready) set -- ready 42 --worktree "$wt" ;;
    comment) set -- comment 42 --body-file "$body_ok" --worktree "$wt" ;;
  esac
  reset_stubs
  touch "$STUB/repo_private"
  out=$("$mentat" publish "$@" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run passes, says nothing was sent and sends nothing" \
    '[ "$rc" = 0 ] && grep -q "^dry-run: .*nothing sent" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls"'
done
set --
remote_after=$(git --git-dir="$bare" for-each-ref)
tracking_after=$(git -C "$wt_hist" for-each-ref refs/remotes; git -C "$wt" for-each-ref refs/remotes)
check "no dry run moved a remote ref or a local tracking ref" \
  '[ "$remote_before" = "$remote_after" ] && [ "$tracking_before" = "$tracking_after" ] && ! git -C "$wt_hist" show-ref --verify --quiet refs/remotes/origin/feat/after-flagged'

# h. Each dry run builds the request bodies its real run builds, so a body that cannot be
# built fails the dry run too. A jq that fails every jq -n, the form publish builds its
# request bodies with, stands in for such a failure.
mkdir -p "$root/jq-fails"
REAL_JQ=$(command -v jq)
cat >"$root/jq-fails/jq" <<STUBEOF
#!/usr/bin/env bash
if [ "\$1" = -n ]; then printf 'jq: stub build failure\n' >&2; exit 5; fi
exec "$REAL_JQ" "\$@"
STUBEOF
chmod +x "$root/jq-fails/jq"
for cmd in pr edit ready comment; do
  case $cmd in
    pr) set -- pr --head feat/test-branch --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" ;;
    edit) set -- edit 42 --title-file "$title_ok" --body-file "$body_ok" --worktree "$wt" ;;
    ready) set -- ready 42 --worktree "$wt" ;;
    comment) set -- comment 42 --body-file "$body_ok" --worktree "$wt" ;;
  esac
  reset_stubs
  out=$(PATH="$root/jq-fails:$PATH" "$mentat" publish "$@" --dry-run 2>&1); rc=$?
  check "$cmd --dry-run fails when the real run's request body cannot be built, and sends nothing" \
    '[ "$rc" = 1 ] && grep -q "could not build" <<<"$out" && ! grep -q "nothing sent" <<<"$out" && ! grep -qvE "^GET	" "$STUB/curl_calls"'
done
set --

# Confirm no push or ls-remote went to a GitHub URL the wrapper does not route.
check "no check reached an unrouted GitHub URL" '[ ! -f "$GIT_NETWORK_LOG" ]'

# Confirm gh was NEVER invoked by any mentat publish command.
check "mentat publish never invoked gh" '[ ! -f "$STUB/gh_calls" ]'

[ "$failures" -eq 0 ]
