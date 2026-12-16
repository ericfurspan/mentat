#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for mentat-git's GitHub steps, push, pr, ci, build-record, wait-merge, the
# pr and issue views and review (bin/mentat-git, lib/mentat-git.sh and lib/mentat-git/), on real git
# repositories at paths with spaces, under bash 3.2 (/bin/bash, the entry's own shell).
# Neither the real Keychain nor the network is used: a security stub gives an invented token
# for the item of service mentat-publish-github while $ps/item holds one, and an invented
# read-only token for the agent codex's item of service mentat-read-github while $ps/read-item
# holds one; a git put first on
# PATH stands in for github.com, running the real git on a local bare repository in place of
# https://github.com/invented-owner/invented-repo.git and accepting only the token in
# $ps/accepted (for a fetch, the read-only one in $ps/read-accepted); a curl stub stands in for
# api.github.com, and a claude stub for Claude Code. The caller's environment is tested
# through the entry file, which reads the real account's lists and so refuses every invented
# repository; one success runs through a copy of the entry file that differs from it only in
# its PATH (the stand-ins first) and in the account home it passes (an invented one). The
# other cases run lib/mentat-git.sh's mentat_git with an invented account home, under env -i
# and the entry's own fixed PATH, as tests/mentat-git.sh does. Prints PASS/FAIL per case;
# exits 1 on any FAIL.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
entry=$root/bin/mentat-git
failures=0
check() { if eval "$2"; then printf 'PASS: mentat-git publish %s\n' "$1"; else printf 'FAIL: mentat-git publish %s\n' "$1"; failures=$((failures + 1)); fi; }

base=$(mktemp -d) || exit 1
base=$(cd -P "$base" && pwd -P) || exit 1
trap 'rm -rf "$base"' EXIT
tmp="$base/with space"
# The stand-ins' folder has no space: the entry copy's first line names it in its PATH.
ps=$base/pubstub
mkdir -p "$tmp" "$ps/bin" "$tmp/testhome" || exit 1
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE MENTAT_OWN_HOOK MENTAT_GIT_HOOKS_DIR XDG_CONFIG_HOME MENTAT_PUBLISH_PUSH
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$tmp/testhome"
export GIT_AUTHOR_NAME=Setup GIT_AUTHOR_EMAIL=setup@example.test GIT_COMMITTER_NAME=Setup GIT_COMMITTER_EMAIL=setup@example.test
fixed=$(sed -n '1s/^.* PATH=\([^ ]*\) .*$/\1/p' "$entry")
real_git=$(env -i PATH="$fixed" /bin/bash --noprofile --norc -c 'command -v git') || exit 1
marker="$tmp/marker"
run_path=$ps/bin:$fixed

# Invented tokens, built in pieces so this file holds no whole one.
tok_ok="Inv"; tok_ok="${tok_ok}ented_pub_"; for _p in 5Wq8 Hc3n T7mJ; do tok_ok="${tok_ok}${_p}"; done
tok_bad="Inv"; tok_bad="${tok_bad}ented_old_"; for _p in 2Kd9 Rv4s M8pX; do tok_bad="${tok_bad}${_p}"; done
tok_read="Inv"; tok_read="${tok_read}ented_read_"; for _p in 9Ld2 Qx7v N3bH; do tok_read="${tok_read}${_p}"; done
url=https://github.com/invented-owner/invented-repo.git
qps=$(printf '%q' "$ps")

# gitleaks: records each run's TMPDIR and finds stubmatchedtext in its stdin, as the real
# one finds a secret.
cat >"$ps/bin/gitleaks" <<EOF
#!/bin/bash
printf '%s\n' "\$TMPDIR" >>$qps/gitleaks.log
report="" code=1
while [ \$# -gt 0 ]; do
  case "\$1" in --report-path) report=\$2; shift ;; --exit-code) code=\$2; shift ;; esac
  shift
done
line=\$(grep -n stubmatchedtext | head -n 1 | cut -d: -f1)
if [ -z "\$line" ]; then echo '[]' >"\$report"; exit 0; fi
printf '[{"RuleID":"stub-rule","StartLine":%s}]\n' "\$line" >"\$report"
exit "\$code"
EOF
# security: the item of service mentat-publish-github while $ps/item exists, logging each call.
cat >"$ps/bin/security" <<EOF
#!/bin/bash
ps=$qps
printf '%s|%s\n' "\${HOME-unset}" "\$*" >>"\$ps/security.log"
cmd=\$1 s="" a="" w=""
while [ \$# -gt 0 ]; do case "\$1" in -s) s=\$2; shift ;; -a) a=\$2; shift ;; -w) w=yes ;; esac; shift; done
if [ "\$cmd" = find-generic-password ] && [ "\$s" = mentat-publish-github ] && [ "\$w" = yes ] && [ -f "\$ps/item" ]; then
  cat "\$ps/item"; exit 0
fi
# The read-only token of the agent codex, in the item of service mentat-read-github, while
# \$ps/read-item exists.
if [ "\$cmd" = find-generic-password ] && [ "\$s" = mentat-read-github ] && [ "\$a" = codex ] && [ "\$w" = yes ] && [ -f "\$ps/read-item" ]; then
  cat "\$ps/read-item"; exit 0
fi
echo 'security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.' >&2
exit 44
EOF
# git: the real git, but for ls-remote, push and fetch of the github.com URL, which it logs (its
# arguments and environment), asks the real git credential fill, with the same config, what
# git would offer other hosts and github.com, accepts only the token in $ps/accepted (for a
# fetch, $ps/read-accepted), and
# runs on $ps/remote.git in the URL's place. While $ps/kill-push exists, a push kills
# mentat-git (KILL, so nothing of its own cleans up) instead.
cat >"$ps/bin/git" <<EOF
#!/bin/bash
ps=$qps real=$(printf '%q' "$real_git")
printf '%s\n' "\$*" >>"\$ps/argv"
sub=""
for a; do case "\$a" in ls-remote | push | fetch) sub=\$a; break ;; esac; done
case " \$* " in *" $url "*) ;; *) sub="" ;; esac
[ -n "\$sub" ] || exec "\$real" "\$@"
env >>"\$ps/env"
cfg=() args=() prev=""
for a; do
  [ "\$prev" != -c ] || cfg+=(-c "\$a")
  prev=\$a
  case "\$a" in $url) args+=("\$ps/remote.git") ;; *) args+=("\$a") ;; esac
done
offered() { printf 'protocol=%s\nhost=%s\n\n' "\$1" "\$2" | "\$real" "\${cfg[@]}" credential fill 2>/dev/null; }
for h in https:gist.github.com http:github.com https:github.com.example.test; do
  ! offered "\${h%%:*}" "\${h#*:}" | grep -q '^password=' || printf '%s\n' "\$h" >>"\$ps/offered-elsewhere"
done
got=\$(printf 'protocol=https\nhost=github.com\n\n' | "\$real" "\${cfg[@]}" credential fill 2>/dev/null) || got=""
# A fetch takes the read-only token of \$ps/read-accepted; ls-remote and push the publisher token.
want=\$(cat "\$ps/accepted")
[ "\$sub" != fetch ] || want=\$(cat "\$ps/read-accepted" 2>/dev/null)
case "\$got" in *"password=\$want"*) ;; *) want="" ;; esac
case "\$want" in ?*) echo token >>"\$ps/github-offer" ;; *)
  echo none >>"\$ps/github-offer"
  printf "remote: Invalid username or token.\nfatal: Authentication failed for '%s'\n" "$url" >&2; exit 128 ;;
esac
if [ "\$sub" = push ] && [ -f "\$ps/kill-push" ]; then kill -KILL "\$(cat "\$ps/pid")"; sleep 1; exit 1; fi
# While \$ps/reject-workflow exists, a push is refused as github.com refuses a workflow
# change from a token without the workflow scope.
if [ "\$sub" = push ] && [ -f "\$ps/reject-workflow" ]; then
  printf 'To %s\n ! [remote rejected] feat/x -> feat/x (refusing to allow a Personal Access Token to create or update workflow \`.github/workflows/ci.yml\` without \`workflow\` scope)\nerror: failed to push some refs to '"'"'%s'"'"'\n' "$url" "$url" >&2
  exit 1
fi
exec "\$real" "\${args[@]}"
EOF
# curl: api.github.com for invented-owner/invented-repo. Logs its arguments, environment and
# each request; takes the token only as the Authorization header on its standard input.
# GET of the repository: private while $ps/private exists, its default branch $ps/default, the
# publisher token able to push to it unless $ps/no-push exists;
# GET of its pulls: $ps/open-pulls; POST of a pull request: number 7, the request kept in
# $ps/posted.json, or, while $ps/kill exists, mentat-git killed (KILL) first.
cat >"$ps/bin/curl" <<EOF
#!/bin/bash
ps=$qps
printf '%s\n' "\$*" >>"\$ps/curl.args"
env >>"\$ps/env"
[ "\$1" = -q ] || echo "-q is not first" >>"\$ps/curl-auth"
hdr=\$(cat)
m=GET out="" data="" u="" dump="" mt="" acc=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -X) m=\$2; shift ;;
    -o) out=\$2; shift ;;
    -D) dump=\$2; shift ;;
    --data-binary) data=\${2#@}; shift ;;
    -H) case "\$2" in Accept:*) acc=\$2 ;; esac; shift ;;
    -w | --proto | --connect-timeout) shift ;;
    --max-time) mt=\$2; shift ;;
    https://*) u=\$1 ;;
  esac
  shift
done
# While \$ps/stall exists, a request stalls: curl gives up at its --max-time, as curl does, or
# with none the reply comes 30 seconds late.
if [ -f "\$ps/stall" ]; then
  if [ -n "\$mt" ]; then sleep "\$mt"; echo "curl: (28) Operation timed out after \$mt seconds" >&2; exit 28; fi
  sleep 30
fi
printf '%s %s\n' "\$m" "\$u" >>"\$ps/requests"
[ -z "\$data" ] || { printf -- '--- %s %s\n' "\$m" "\$u"; cat "\$data"; printf '\n'; } >>"\$ps/writes"
code=200 body='{}'
# Which token each request carried: the publisher token, the read-only token of
# \$ps/read-accepted (which writes nothing; GraphQL reads are POSTs), or none.
kind=none
if [ "\$hdr" = "Authorization: Bearer \$(cat "\$ps/accepted")" ]; then kind=publish
elif [ -f "\$ps/read-accepted" ] && [ "\$hdr" = "Authorization: Bearer \$(cat "\$ps/read-accepted")" ]; then kind=read; fi
printf '%s %s %s\n' "\$kind" "\$m" "\$u" >>"\$ps/auth-by"
if [ "\$kind" = none ]; then
  echo no >>"\$ps/curl-auth"; code=401 body='{"message":"Bad credentials"}'
elif [ "\$kind" = read ] && [ "\$m" != GET ] && { [ "\$m \$u" != "POST https://api.github.com/graphql" ] || grep -q mutation "\$data"; }; then
  echo read-write >>"\$ps/curl-auth"; code=403 body='{"message":"Resource not accessible by integration"}'
else
  if [ "\$kind" = read ]; then echo read >>"\$ps/curl-auth"; else echo yes >>"\$ps/curl-auth"; fi
  # GitHub takes an owner and repository name in any case.
  case "\$m \$(printf '%s' "\$u" | tr '[:upper:]' '[:lower:]')" in
    "GET https://api.github.com/repos/invented-owner/invented-repo")
      p=false; [ ! -f "\$ps/private" ] || p=true
      # Owned by a user, or by an organization while \$ps/org exists.
      o=User; [ ! -f "\$ps/org" ] || o=Organization
      # The token can push: the publisher token, unless \$ps/no-push exists; never the read-only one.
      w=true; { [ "\$kind" = publish ] && [ ! -f "\$ps/no-push" ]; } || w=false
      # While \$ps/revoke-push exists, the publisher token loses push after this first read.
      [ "\$kind" != publish ] || [ ! -f "\$ps/revoke-push" ] || : >"\$ps/no-push"
      body=\$(printf '{"full_name": "invented-owner/invented-repo", "private": %s, "default_branch": "%s", "owner": {"login": "invented-owner", "type": "%s"}, "permissions": {"pull": true, "push": %s}}' "\$p" "\$(cat "\$ps/default")" "\$o" "\$w") ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/pulls?"*) body=\$(cat "\$ps/open-pulls") ;;
    "POST https://api.github.com/repos/invented-owner/invented-repo/pulls")
      if [ -f "\$ps/kill" ]; then kill -KILL "\$(cat "\$ps/pid")"; sleep 1; exit 1; fi
      cp "\$data" "\$ps/posted.json"
      code=201 body='{"number": 7, "html_url": "https://github.com/invented-owner/invented-repo/pull/7"}' ;;
    "GET https://api.github.com/user") body='{"login": "invented-publisher"}' ;;
    # Pull request 5: $ps/pull5, its reviews $ps/reviews; its writes answered as GitHub does.
    # Pull request 5's diff, \$ps/diff5, when asked for as a diff. While \$ps/pull5-later exists,
    # every read of pull request 5 after the first is it.
    "GET https://api.github.com/repos/invented-owner/invented-repo/pulls/5")
      case "\$acc" in
        *diff*) body=\$(cat "\$ps/diff5") ;;
        *) if [ -f "\$ps/pull5-later" ] && [ -f "\$ps/pull5-read" ]; then body=\$(cat "\$ps/pull5-later"); else body=\$(cat "\$ps/pull5"); : >"\$ps/pull5-read"; fi ;;
      esac ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/pulls/5/reviews?per_page=100") body=\$(cat "\$ps/reviews") ;;
    "PATCH https://api.github.com/repos/invented-owner/invented-repo/pulls/5") body='{"html_url": "https://github.com/invented-owner/invented-repo/pull/5"}' ;;
    "POST https://api.github.com/repos/invented-owner/invented-repo/pulls/5/requested_reviewers") code=201 ;;
    "POST https://api.github.com/repos/invented-owner/invented-repo/issues/5/comments")
      code=201 body='{"html_url": "https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11"}' ;;
    "PATCH https://api.github.com/repos/invented-owner/invented-repo/issues/comments/"*)
      body=\$(printf '{"html_url": "https://github.com/invented-owner/invented-repo/pull/5#issuecomment-%s"}' "\${u##*/}") ;;
    "POST https://api.github.com/repos/invented-owner/invented-repo/pulls/5/comments/77/replies")
      code=201 body='{"html_url": "https://github.com/invented-owner/invented-repo/pull/5#discussion_r78"}' ;;
    # GraphQL: the ready mutation, or a read of pull request 5 ($ps/gql-pr) or issue 9
    # ($ps/gql-issue), each GitHub's whole reply.
    "POST https://api.github.com/graphql")
      if grep -q markPullRequestReadyForReview "\$data"; then body='{"data": {"markPullRequestReadyForReview": {"pullRequest": {"isDraft": false}}}}'
      elif grep -q 'pullRequest(number' "\$data" && grep -q '"n":5' "\$data" && [ -f "\$ps/gql-pr" ]; then body=\$(cat "\$ps/gql-pr")
      elif grep -q 'issue(number' "\$data" && grep -q '"n":9' "\$data" && [ -f "\$ps/gql-issue" ]; then body=\$(cat "\$ps/gql-issue")
      else body='{"data": {"repository": {"pullRequest": null, "issue": null}}}'; fi ;;
    # CI: the check runs of a commit, \$ps/checks-<commit>, and its commit statuses, none; an Actions job, \$ps/job-<id>; the
    # jobs of every attempt of a run, \$ps/run-jobs; a run, completed; the default branch's
    # tip, \$ps/tip. A job's rerun is taken, and then the head's check runs are \$ps/checks-after.
    "GET https://api.github.com/repos/invented-owner/invented-repo/commits/"*"/check-runs")
      f=\${u%/check-runs}; f=\$ps/checks-\${f##*/}
      if [ -f "\$f" ]; then body=\$(cat "\$f"); else body='{"total_count": 0, "check_runs": []}'; fi ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/commits/"*"/status") body='{"state": "pending", "statuses": []}' ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/actions/jobs/"*)
      f=\$ps/job-\${u##*/}
      if [ -f "\$f" ]; then body=\$(cat "\$f"); else code=404 body='{"message":"Not Found"}'; fi ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/actions/runs/"*"/jobs?"*) body=\$(cat "\$ps/run-jobs") ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/actions/runs/"*) body='{"status": "completed"}' ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/git/ref/heads/trunk") body=\$(printf '{"object": {"sha": "%s"}}' "\$(cat "\$ps/tip")") ;;
    "POST https://api.github.com/repos/invented-owner/invented-repo/actions/jobs/"*"/rerun")
      code=201
      [ ! -f "\$ps/checks-after" ] || cp "\$ps/checks-after" "\$ps/checks-\$(cat "\$ps/head-sha")" ;;
    # The default branch's .claude/settings.json on github.com, \$ps/settings, as the contents API
    # gives a file; with none, 404.
    "GET https://api.github.com/repos/invented-owner/invented-repo/contents/.claude/settings.json?ref=trunk")
      if [ -f "\$ps/settings" ]; then body=\$(jq -n --rawfile c "\$ps/settings" '{type: "file", encoding: "base64", content: (\$c | @base64)}')
      else code=404 body='{"message":"Not Found"}'; fi ;;
    # Build records: pull request 5's commits, \$ps/commits5, and its comments, \$ps/comments5.
    "GET https://api.github.com/repos/invented-owner/invented-repo/pulls/5/commits") body=\$(cat "\$ps/commits5") ;;
    "GET https://api.github.com/repos/invented-owner/invented-repo/issues/5/comments") body=\$(cat "\$ps/comments5") ;;
    *) code=404 body='{"message":"Not Found"}' ;;
  esac
fi
# A classic token's scopes, in X-OAuth-Scopes, while \$ps/scopes exists; a fine-grained
# token's replies have no such header.
[ -z "\$dump" ] || { printf 'HTTP/2 %s\r\n' "\$code"; [ ! -f "\$ps/scopes" ] || printf 'x-oauth-scopes: %s\r\n' "\$(cat "\$ps/scopes")"; printf '\r\n'; } >"\$dump"
printf '%s' "\$body" >"\$out"
printf '%s' "\$code"
EOF
# mktemp: the real one, each call's arguments logged in $ps/mktemp.log while $ps/log-mktemp exists.
cat >"$ps/bin/mktemp" <<EOF
#!/bin/bash
[ ! -f $qps/log-mktemp ] || printf '%s\n' "\$*" >>$qps/mktemp.log
exec /usr/bin/mktemp "\$@"
EOF
chmod +x "$ps/bin/gitleaks" "$ps/bin/security" "$ps/bin/git" "$ps/bin/curl" "$ps/bin/mktemp"
# A program that only makes the marker, for config and hooks that would run one.
printf '#!/bin/sh\n: >%s\n' "$(printf '%q' "$marker")" >"$base/mark"
chmod +x "$base/mark"
prog=$base/mark

# pfresh: a repository at $repo whose origin is the github.com URL, its stand-in $ps/remote.git
# with the default branch trunk at main's commit; an invented account home $home whose
# checkouts folder file names $tmp/r, the folder the repository is in, and whose word list
# names a private word; a worktree $wt on
# feat/x made by mentat-git worktree feat/x --agent codex, with one commit; the item holding
# the accepted token; a private repository with no open pull request.
pfresh() {
  rm -rf "$tmp/r" "$marker" "$ps/remote.git"
  rm -f "$ps/argv" "$ps/env" "$ps/security.log" "$ps/offered-elsewhere" "$ps/github-offer" "$ps/curl.args" \
    "$ps/curl-auth" "$ps/requests" "$ps/posted.json" "$ps/kill" "$ps/kill-push" "$ps/gitleaks.log" "$ps/pid" "$ps/no-push" "$ps/revoke-push" \
    "$ps/scopes" "$ps/reject-workflow" "$ps/writes" "$ps/org" "$ps/read-item" "$ps/read-accepted" "$ps/auth-by" \
    "$ps/gql-pr" "$ps/gql-issue" "$ps/checks-"* "$ps/job-"* "$ps/run-jobs" "$ps/tip" "$ps/head-sha" "$ps/commits5" "$ps/comments5" "$ps/stall" "$ps/diff5" "$ps/pull5-later" "$ps/pull5-read" "$ps/settings"
  repo="$tmp/r/main repo" home="$tmp/r/account home"
  common=$repo/.git
  mkdir -p "$home/.config/mentat" || exit 1
  git init -q -b main "$repo" || exit 1
  printf 'kept\n' >"$repo/kept.txt"
  git -C "$repo" add -A && git -C "$repo" commit -q -m first || exit 1
  git -C "$repo" config remote.origin.url "$url" || exit 1
  git -C "$repo" update-ref refs/remotes/origin/main HEAD && git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main || exit 1
  git init -q --bare -b trunk "$ps/remote.git" && git -C "$repo" push -q "$ps/remote.git" main:refs/heads/trunk || exit 1
  jq -n --arg f "$tmp/r" '{MENTAT_CHECKOUTS_FOLDER: $f, MENTAT_PRIVATE_WORDS: ["StubPrivateWord"]}' >"$home/.config/mentat/config.json" || exit 1
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n' >"$home/.gitconfig"
  (cd "$repo" && env -i PATH="$fixed" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && mentat_git "$2" worktree feat/x --agent codex' _ "$root" "$home") >/dev/null 2>&1 || exit 1
  wt=$repo/.claude/worktrees/feat-x
  printf 'change\n' >"$wt/change.txt"
  git -C "$wt" add change.txt && git -C "$wt" commit -q -m "add a change" || exit 1
  printf '%s\n' "$tok_ok" >"$ps/item"
  printf '%s\n' "$tok_ok" >"$ps/accepted"
  : >"$ps/private"
  printf 'trunk\n' >"$ps/default"
  printf '[]\n' >"$ps/open-pulls"
  pull5 open true feat/x Invented-Owner/Invented-Repo invented-agent
  printf '[]\n' >"$ps/reviews"
  rm -f "$ps/argv"
}
# pull5 <state> <draft> <head branch> <head repository> <author>: pull request 5 as GitHub
# reports it, its head the worktree's commit.
pull5() {
  jq -n --arg s "$1" --argjson d "$2" --arg h "$3" --arg r "$4" --arg a "$5" --arg sha "$(git -C "$wt" rev-parse HEAD)" \
    '{number: 5, node_id: "PR_invented5", state: $s, draft: $d, head: {ref: $h, sha: $sha, repo: {full_name: $r}}, user: {login: $a}, html_url: "https://github.com/invented-owner/invented-repo/pull/5"}' >"$ps/pull5"
}
# prun <standard input> <mentat-git arguments>...: mentat_git with the invented account home,
# under env -i and the stand-ins first on the entry's fixed PATH, from $from (a folder outside
# the repository unless a case sets it). A push given --agent and no --head is given the
# worktree's commit as its expected head (else an invented one). The shell that runs it writes
# its process id to $ps/pid. With $prun_locale set, it runs with LC_ALL set to it too.
from="" prun_locale=""
prun() {
  local a h=""
  printf '%s' "$1" >"$tmp/stdin"
  shift
  if [ "$1" = push ]; then
    for a; do case "$a" in --head) h=given ;; --agent) [ -n "$h" ] || h=add ;; esac; done
    if [ "$h" = add ]; then
      h=$(git -C "$2" rev-parse -q --verify HEAD 2>/dev/null) || h=1111111111111111111111111111111111111111
      set -- "$@" --head "$h"
    fi
  fi
  # pr create runs from inside the repository unless a case sets $from.
  local where=${from:-$tmp}
  [ -n "$from" ] || [ "$1 ${2:-}" != "pr create" ] || where=$repo
  (cd "$where" && exec env -i PATH="$run_path" ${prun_locale:+"LC_ALL=$prun_locale"} /bin/bash --noprofile --norc -c \
    'printf "%s\n" "$$" >"$1"; . "$2/lib/mentat-git.sh" && h=$3 && shift 3 && mentat_git "$h" "$@"' _ "$ps/pid" "$root" "$home" "$@") \
    <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# pstate: what a refused run must leave as it was: the repository's refs, its git directory's
# entries (no temporary folder left), the worktree's record folder and the stand-in's refs.
pstate() {
  { git -C "$repo" for-each-ref
    (cd "$common" && find . -path ./objects -prune -o -print | LC_ALL=C sort)
    git -C "$ps/remote.git" for-each-ref
  } 2>&1
}
remote_head() { git -C "$ps/remote.git" rev-parse -q --verify "refs/heads/$1" 2>/dev/null; }
# no_token: neither invented token is in any argument, environment, output or log, or
# anywhere in the git directory.
no_token() { ! grep -rqF -e "$tok_ok" -e "$tok_bad" -e "$tok_read" "$tmp/out" "$tmp/stdout" "$ps/argv" "$ps/env" "$ps/security.log" "$ps/curl.args" "$common" 2>/dev/null; }
# nothing_sent: no push reached the stand-in and no write reached api.github.com.
nothing_sent() { [ "$(git -C "$ps/remote.git" for-each-ref)" = "$remote_before" ] && [ ! -e "$ps/posted.json" ] && ! grep -qv '^GET ' "$ps/requests" 2>/dev/null; }
# untouched: neither the Keychain nor github.com was reached.
untouched() { [ ! -e "$ps/security.log" ] && [ ! -e "$ps/requests" ] && ! grep -qE '(^| )(ls-remote|push)( |$)' "$ps/argv" 2>/dev/null; }
no_marker() { [ ! -e "$marker" ]; }
# prefused <what>: refused (exit 1, mentat-git's message, nothing on standard output), the
# repository as it was and nothing sent.
prefused() { [ "$rc" = 1 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(pstate)" = "$before" ] && nothing_sent && no_token; }
# temps_inside: every temporary folder the hook's scan used was in the repository's git
# directory, and nothing is left there.
temps_inside() {
  local p
  [ -s "$ps/gitleaks.log" ] && ! grep -qv "^$common/mentat-git\.[^/]*\$" "$ps/gitleaks.log" || return 1
  for p in "$common"/*mentat-git*; do [ ! -e "$p" ] || return 1; done
}
# cf_keep: mentat-git refuses every repository unless the account's settings file names the
# checkouts folder, and push, pr and review refuse unless it sets the private word list, so after
# each case's setup it names $tmp/r and the list StubPrivateWord: each key added as text at the
# start of a settings file the setup wrote without it (so a key set twice stays twice, and the
# line and column of a fault on a later line stay), or written alone where the setup left no
# settings file. A case that sets nocf=1 in its setup, and a settings file that is a symlink, a
# folder or no JSON object, are left as they are. cfset <value> sets the folder; cfdel removes it.
nocf=""
cf_keep() {
  local f=$home/.config/mentat/config.json key text rest add=""
  if [ -n "$nocf" ]; then nocf=""; return 0; fi
  key=$(jq -n --arg f "$tmp/r" '$f') || exit 1
  if [ -L "$f" ] || [ -d "$f" ]; then return 0; fi
  [ -e "$f" ] || printf '{}\n' >"$f"
  grep -q MENTAT_CHECKOUTS_FOLDER "$f" || add="\"MENTAT_CHECKOUTS_FOLDER\": $key"
  grep -q MENTAT_PRIVATE_WORDS "$f" || add="$add${add:+, }\"MENTAT_PRIVATE_WORDS\": [\"StubPrivateWord\"]"
  [ -n "$add" ] || return 0
  text=$(cat "$f")
  case "$text" in '{'*) ;; *) return 0 ;; esac
  rest=${text#\{}
  case "${rest#"${rest%%[![:space:]]*}"}" in
    '}'*) printf '{%s%s\n' "$add" "$rest" >"$f" ;;
    *) printf '{%s, %s\n' "$add" "$rest" >"$f" ;;
  esac
}
# wdel: removes MENTAT_PRIVATE_WORDS from a settings file that is one JSON object.
wdel() {
  jq 'del(.MENTAT_PRIVATE_WORDS)' "$home/.config/mentat/config.json" >"$tmp/cfset.json" &&
    mv "$tmp/cfset.json" "$home/.config/mentat/config.json"
}
cfset() {
  jq --arg f "$1" '.MENTAT_CHECKOUTS_FOLDER = $f' "$home/.config/mentat/config.json" >"$tmp/cfset.json" &&
    mv "$tmp/cfset.json" "$home/.config/mentat/config.json"
}
cfdel() {
  if jq -e 'type == "object"' "$home/.config/mentat/config.json" >/dev/null 2>&1; then
    jq 'del(.MENTAT_CHECKOUTS_FOLDER)' "$home/.config/mentat/config.json" >"$tmp/cfset.json" &&
      mv "$tmp/cfset.json" "$home/.config/mentat/config.json"
  fi
}
# start <setup>: pfresh, the setup, and the state a refusal must leave.
start() {
  pfresh
  eval "$1"
  cf_keep
  before=$(pstate)
  remote_before=$(git -C "$ps/remote.git" for-each-ref)
}

# 11a. A clean agent branch, in the checkouts folder, one the publisher token can push to, and recorded for the calling agent: pushed.
start :
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "11a push: pushes the worktree's branch to origin, exit 0, its line printed" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ] && [ "$(cat "$tmp/stdout")" = "mentat-git: pushed feat/x (${lsha:0:7}) to invented-owner/invented-repo" ]'
check "11a push: pushes nothing else (no tags, no other branch)" '[ "$(git -C "$ps/remote.git" for-each-ref --format="%(refname)" | LC_ALL=C sort | tr "\n" " ")" = "refs/heads/feat/x refs/heads/trunk " ]'
check "11a push: the token is read from the item, with no HOME, and offered to https github.com alone" '[ "$(sort -u "$ps/github-offer")" = token ] && [ ! -e "$ps/offered-elsewhere" ] && [ -s "$ps/security.log" ] && [ "$(sort -u "$ps/security.log")" = "unset|find-generic-password -s mentat-publish-github -w" ]'
check "11a push (7): the token is in no argument, environment, output, log or file in the git directory" 'no_token'
check "11a push (7): git runs with no system or global config, and the push through Mentat's hooks" 'grep -qx "GIT_CONFIG_GLOBAL=/dev/null" "$ps/env" && grep -qx "GIT_CONFIG_NOSYSTEM=1" "$ps/env" && grep -F " push " "$ps/argv" | grep -qF -- "-c core.hooksPath=$root/git-hooks/hooks"'
check "11a push (7, 8): Mentat's pre-push hook scanned the push, its temporary files in the git directory, none left" 'temps_inside'
check "11a push (3): a fast-forward push of the branch's commit, never forced" 'grep -F " push " "$ps/argv" | grep -qF -- "push --no-follow-tags --recurse-submodules=no $url $lsha:refs/heads/feat/x" && ! grep -F " push " "$ps/argv" | grep -qE -- "(--force|-f |\+)"'
# Again after one more commit: a fast-forward of the branch on github.com.
printf 'more\n' >"$wt/more.txt" && git -C "$wt" add more.txt && git -C "$wt" commit -q -m more || exit 1
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "11a push (3): a later commit is pushed as a fast-forward" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ]'

# 3. Not a fast-forward: the branch on github.com has a commit the worktree's lacks.
start 'git -C "$repo" push -q "$ps/remote.git" "$(git -C "$repo" commit-tree -p main -m other "main^{tree}"):refs/heads/feat/x"'
prun "" push "$wt" --agent codex
check "3 push: a push that is not a fast-forward is refused, nothing sent" 'prefused "not a fast-forward"'

# 11d. The worktree's branch is origin's default branch, read live: refused.
start 'git -C "$ps/remote.git" update-ref refs/heads/feat/x trunk && git -C "$ps/remote.git" symbolic-ref HEAD refs/heads/feat/x && printf "feat/x\n" >"$ps/default"'
prun "" push "$wt" --agent codex
check "11d push: the branch origin reports as its default is refused, nothing sent" 'prefused "feat/x is origin.s default branch"'
start 'git -C "$ps/remote.git" symbolic-ref HEAD refs/heads/none && git -C "$ps/remote.git" update-ref -d refs/heads/trunk'
prun "" push "$wt" --agent codex
check "11d push: a repository with no branches (its first push would make the default) is refused, nothing sent" 'prefused "reports no default branch"'

# 11c. Not an agent worktree of a checkout in the checkouts folder, not a repository the
# publisher token can push to, not recorded for the agent.
start 'cfset "$tmp/other"'
prun "" push "$wt" --agent codex
check "11c push (3c): a repository outside the checkouts folder is refused, nothing sent" 'prefused "is not a checkout directly in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
# no_git_write: git neither asked github.com for its refs nor pushed.
no_git_write() { ! grep -qE '(^| )(ls-remote|push)( |$)' "$ps/argv" 2>/dev/null; }
start ': >"$ps/no-push"'
prun "" push "$wt" --agent codex
check "11c push: a repository github.com reports the publisher token cannot push to is refused, read with that token, nothing sent" 'prefused "can push to invented-owner/invented-repo" && grep -q "can push to invented-owner/invented-repo" "$tmp/out" && grep -qx "publish GET https://api.github.com/repos/invented-owner/invented-repo" "$ps/auth-by" && no_git_write'
start ': >"$ps/no-push"'
prun "" push "$wt" --agent codex --dry-run
check "11c push: a dry run refuses it the same way" 'prefused "can push to invented-owner/invented-repo" && no_git_write'
# Push permission is read again right before git pushes: lost after the first read, the push is
# refused, nothing pushed.
start ': >"$ps/revoke-push"'
prun "" push "$wt" --agent codex
check "11c push: push permission lost after the first read is read again right before the push, which is refused, nothing pushed" 'prefused "can push to invented-owner/invented-repo" && [ "$(grep -c "^publish GET https://api.github.com/repos/invented-owner/invented-repo\$" "$ps/auth-by")" = 2 ] && ! grep -qE "(^| )push( |$)" "$ps/argv"'
start 'git -C "$repo" worktree add -q -b feat/plain "$repo/.claude/worktrees/plain"'
prun "" push "$repo/.claude/worktrees/plain" --agent codex
check "11c push: a worktree with no agent record is refused, nothing sent" 'prefused "has no record of the agent it was made for" && untouched'
start :
prun "" push "$wt" --agent antigravity
check "11c push: a worktree recorded for another agent is refused, nothing sent" 'prefused "was not made for the agent antigravity" && untouched'
start 'git -C "$wt" switch -q -c feat/other'
prun "" push "$wt" --agent codex
check "11c push: a worktree on another branch than the one recorded is refused, nothing sent" 'prefused "is on feat/other, not the branch recorded for it" && untouched'
start 'mkdir -p "$tmp/r/elsewhere"'
prun "" push "$tmp/r/elsewhere" --agent codex
check "11c push: a folder that is not an agent worktree is refused, nothing sent" 'prefused "is not in a repository.s .claude/worktrees folder" && untouched'
start :
prun "" push "$repo" --agent codex
check "11c push: the main checkout is refused, nothing sent" 'prefused "is not in a repository.s .claude/worktrees folder" && untouched'

# 11g. The word list missing from the account home: refused before anything else (no git, no
# temporary folder, not even the checkouts folder).
gcase() { # <setup> <what> <message>
  local why=$3
  start "$1"
  cfdel
  prun "" push "$wt" --agent codex
  check "11g push: $2 is refused before any other operation" 'prefused "$why" && untouched && [ ! -e "$ps/argv" ]'
}
gcase 'wdel; nocf=1' "a settings file without MENTAT_PRIVATE_WORDS" "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json"
gcase 'rm "$home/.config/mentat/config.json"; nocf=1' "no settings file" "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json"
# The old word list file is never read: alone, it is no list.
gcase 'wdel; printf "StubPrivateWord\n" >"$home/.config/mentat/private-words"; nocf=1' "an old word list file with MENTAT_PRIVATE_WORDS not set" "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json"
# shellcheck disable=SC2088 # The path as mentat-git names it.
gcase 'chmod 000 "$home/.config/mentat/config.json"' "an unreadable settings file" "~/.config/mentat/config.json is unreadable"
start 'jq ".MENTAT_PRIVATE_WORDS = []" "$home/.config/mentat/config.json" >"$tmp/cfset.json" && mv "$tmp/cfset.json" "$home/.config/mentat/config.json"'
prun "" push "$wt" --agent codex
check "11g push: an empty MENTAT_PRIVATE_WORDS is allowed" '[ "$rc" = 0 ] && [ -n "$(remote_head feat/x)" ]'
# MENTAT_PRIVATE_WORDS in the account home's settings file: read alone, never the old file beside
# it; set badly, or in a settings file that cannot be read, it is refused before anything else,
# whatever the old file holds.
wcfg='$home/.config/mentat/config.json'
start "rm \"\$ps/private\" && printf '{\"MENTAT_PRIVATE_WORDS\": [\"StubKeyWord\"]}\n' >\"$wcfg\" && git -C \"\$wt\" commit -q --allow-empty -m 'about stubkeyword'"
prun "" push "$wt" --agent codex
check "11f push: a word of MENTAT_PRIVATE_WORDS in an outgoing commit message, for a public repository, is refused, nothing sent" 'prefused "the outgoing commit messages for a public repository holds a configured private name"'
start "rm \"\$ps/private\" && printf 'StubOldWord\n' >\"\$home/.config/mentat/private-words\" && printf '{\"MENTAT_PRIVATE_WORDS\": [\"StubKeyWord\"]}\n' >\"$wcfg\" && git -C \"\$wt\" commit -q --allow-empty -m 'about StubOldWord'"
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "11f push: with MENTAT_PRIVATE_WORDS set, the old file's word is not read" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ]'
gcase "printf 'StubPrivateWord\n' >\"\$home/.config/mentat/private-words\" && printf '{\"MENTAT_PRIVATE_WORDS\": \"StubPrivateWord\"}\n' >\"$wcfg\"" "a MENTAT_PRIVATE_WORDS that is a string, beside an intact old file," "MENTAT_PRIVATE_WORDS in ~/.config/mentat/config.json is not an array of strings"
# shellcheck disable=SC2088 # The path as mentat-git names it.
gcase "printf 'StubPrivateWord\n' >\"\$home/.config/mentat/private-words\" && printf '{\"MENTAT_PRIVATE_WORDS\": [\n' >\"$wcfg\"" "a settings file that is not JSON, beside an intact old file," "~/.config/mentat/config.json is not valid JSON"

# 11h. No Keychain item, or one holding no token: fails naming the item, nothing sent.
start 'rm "$ps/item"'
prun "" push "$wt" --agent codex
check "11h push: no Keychain item fails naming it, nothing sent, github.com never reached" 'prefused "the Keychain item of service mentat-publish-github" && [ ! -e "$ps/requests" ] && ! grep -qE "(^| )(ls-remote|push)( |$)" "$ps/argv"'
start 'printf "%s\npassword=%s\n" "$tok_ok" "$tok_bad" >"$ps/item"'
prun "" push "$wt" --agent codex
check "11h push: an item holding more than a token fails naming it, nothing sent" 'prefused "the Keychain item of service mentat-publish-github" && [ ! -e "$ps/requests" ]'
start 'printf "%s\n" "$tok_bad" >"$ps/item"'
prun "" push "$wt" --agent codex
check "11h push: a token github.com rejects fails naming the item, nothing sent" 'prefused "the Keychain item of service mentat-publish-github"'

# 11i. A run killed (KILL) while git pushes: no token left on disk.
start ': >"$ps/kill-push"'
# The shell's own note of the kill goes nowhere.
prun "" push "$wt" --agent codex 2>/dev/null
check "11i push: killed while git pushes, no token is on disk (its temporary folder left in the git directory holds none)" '[ "$rc" = 137 ] && [ -n "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ] && no_token && [ -z "$(remote_head feat/x)" ]'

# 11j. A repository with hooks of its own or program-running config: refused.
start 'cp "$prog" "$common/hooks/pre-push"'
prun "" push "$wt" --agent codex
check "11j push: a repository with a pre-push hook of its own is refused, nothing sent" 'prefused "git hooks of its own" && untouched && no_marker'
start 'git -C "$repo" config credential.helper "!$prog"'
prun "" push "$wt" --agent codex
check "11j push: a credential helper in the repository's config is refused, nothing sent" 'prefused "can run a program (credential.helper)" && untouched && no_marker'
start 'git -C "$repo" config core.sshCommand "$prog"'
prun "" push "$wt" --agent codex
check "11j push: program-running config is refused, nothing sent" 'prefused "can run a program (core.sshcommand)" && untouched && no_marker'

# 13. A workflow file change: pushed only with a token that has the workflow scope. A
# classic token's scopes come in X-OAuth-Scopes, read through the transport; a token whose
# replies send no such header is tried, and github.com's workflow refusal is reported so.
wf='mkdir -p "$wt/.github/workflows" && printf "on: push\n" >"$wt/.github/workflows/ci.yml" && git -C "$wt" add .github && git -C "$wt" commit -q -m "add ci"'
start "$wf"' && printf "repo\n" >"$ps/scopes"'
prun "" push "$wt" --agent codex
check "13 push (i): a workflow change with a token whose scopes lack workflow is refused, nothing sent" 'prefused "changes a workflow file .* lacks the workflow scope" && [ -z "$(remote_head feat/x)" ]'
start "$wf"' && printf "repo\n" >"$ps/scopes"'
prun "" push "$wt" --agent codex --dry-run
check "13 push (i): a dry run refuses it the same way" 'prefused "lacks the workflow scope"'
start "$wf"' && printf "repo, workflow\n" >"$ps/scopes"'
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "13 push (i): a workflow change with the workflow scope is pushed" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ]'
start 'printf "repo\n" >"$ps/scopes"'
prun "" push "$wt" --agent codex
check "13 push: a push changing no workflow file needs no workflow scope" '[ "$rc" = 0 ] && [ -n "$(remote_head feat/x)" ]'
# No tip github.com advertises is known here (its default branch moved past the last
# fetch), so the commits it lacks are unknown: an old workflow change in the branch's
# history decides nothing, and github.com's own refusal is left to tell a missing scope.
start "$wf"' && git -C "$repo" push -q "$ps/remote.git" feat/x:refs/heads/trunk &&
  moved=$(git -C "$ps/remote.git" commit-tree -p trunk -m "moved on github.com" "trunk^{tree}") &&
  git -C "$ps/remote.git" update-ref refs/heads/trunk "$moved" &&
  git -C "$wt" commit -q --allow-empty -m "no workflow change" && printf "repo\n" >"$ps/scopes"'
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "13 push (i): with no advertised tip known here, a push changing no workflow file is pushed though the scopes lack workflow" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ]'
# Only an unrelated tip github.com advertises is known here, and its default branch moved
# past the last fetch: the old workflow change is in origin's last-fetched default branch,
# which bounds the outgoing commits too.
start "$wf"' && git -C "$repo" push -q "$ps/remote.git" feat/x:refs/heads/trunk && git -C "$repo" update-ref refs/remotes/origin/main feat/x &&
  moved=$(git -C "$ps/remote.git" commit-tree -p trunk -m "moved on github.com" "trunk^{tree}") &&
  git -C "$ps/remote.git" update-ref refs/heads/trunk "$moved" &&
  side=$(git -C "$repo" commit-tree -m "an unrelated branch" "$(git -C "$repo" mktree </dev/null)") &&
  git -C "$repo" push -q "$ps/remote.git" "$side:refs/heads/side" &&
  git -C "$wt" commit -q --allow-empty -m "no workflow change" && printf "repo\n" >"$ps/scopes"'
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex
check "13 push (i): with only an unrelated tip known, origin's last-fetched refs bound the scan, so an old workflow change refuses nothing" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ]'
start "$wf"' && : >"$ps/reject-workflow"'
prun "" push "$wt" --agent codex
check "13 push (i): with no scopes header, github.com's workflow refusal is reported as the missing workflow scope" '[ "$rc" = 1 ] && grep -q "^mentat-git: .*changes a workflow file .* lacks the workflow scope" "$tmp/out" && [ -z "$(remote_head feat/x)" ] && no_token'
start "$wf"' && printf "repo\n" >"$ps/scopes" && : >"$ps/no-push"'
prun "" push "$wt" --agent codex
check "13 push (j): a repository the publisher token cannot push to is refused before the scopes are read" 'prefused "can push to invented-owner/invented-repo" && [ "$(cat "$ps/requests")" = "GET https://api.github.com/repos/invented-owner/invented-repo" ] && no_git_write'

# 8. Today's checks stay: no URL rewrites, no HTTP header, the public-text check and the
# pre-push hook's secret scan.
start 'git -C "$repo" config "url.$ps/remote.git.pushInsteadOf" https://github.com/'
prun "" push "$wt" --agent codex
check "8 push: a url rewrite of github.com is refused, nothing sent" 'prefused "config rewrites https://github.com/invented-owner/invented-repo.git" && untouched'
start 'git -C "$repo" config http.extraHeader "X-Invented: 1"'
prun "" push "$wt" --agent codex
check "8 push: an HTTP header in the repository's config is refused, nothing sent" 'prefused "sets an HTTP header (http.extraHeader)" && untouched'
start 'printf "token = stubmatchedtext\n" >"$wt/leak.txt" && git -C "$wt" add leak.txt && git -C "$wt" commit -q -m leak'
prun "" push "$wt" --agent codex
check "8 push: Mentat's pre-push hook refuses a likely secret, nothing sent" 'prefused "push was refused" && grep -q "push refused: gitleaks flags a likely secret" "$tmp/out"'
start 'rm "$ps/private" && git -C "$wt" commit -q --allow-empty -m "about StubPrivateWord"'
prun "" push "$wt" --agent codex
check "8 push (11f): a private word in an outgoing commit message, for a public repository, is refused, nothing sent" 'prefused "the outgoing commit messages for a public repository holds a configured private name"'
start 'rm "$ps/private" && git -C "$wt" commit -q --allow-empty -m "see $home/notes"'
prun "" push "$wt" --agent codex
check "8 push (5, 11f): the account home's path in a commit message, for a public repository, is a local path, nothing sent" 'prefused "holds a local path"'
start 'git -C "$wt" commit -q --allow-empty -m "about StubPrivateWord"'
prun "" push "$wt" --agent codex
check "8 push: a private word for a private repository passes" '[ "$rc" = 0 ] && [ -n "$(remote_head feat/x)" ]'

# 11k. --dry-run: the same reads and checks, nothing sent.
start :
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex --dry-run
check "11k push: a dry run reads the token and github.com, runs the pre-push hook, and sends nothing" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: dry run: would push feat/x (${lsha:0:7}) to invented-owner/invented-repo; nothing sent" ] && [ -s "$ps/security.log" ] && grep -q "ls-remote" "$ps/argv" && temps_inside && nothing_sent && no_token && [ "$(pstate)" = "$before" ]'
start 'printf "token = stubmatchedtext\n" >"$wt/leak.txt" && git -C "$wt" add leak.txt && git -C "$wt" commit -q -m leak'
prun "" push "$wt" --agent codex --dry-run
check "11k push: a dry run refuses what the push would, through the same pre-push hook" 'prefused "push was refused" && grep -q "push refused: gitleaks flags a likely secret" "$tmp/out"'
start 'rm "$ps/item"'
prun "" push "$wt" --agent codex --dry-run
check "11k push: a dry run with no Keychain item fails as the push would" 'prefused "the Keychain item of service mentat-publish-github"'

# pr create: a pull request from the worktree's branch into origin's default branch.
# pstart <setup>: start, with the branch already on github.com.
pstart() {
  start "git -C \"\$repo\" push -q \"\$ps/remote.git\" feat/x:refs/heads/feat/x && $1"
}
# posted <title> <body> <base> [true]: the request sent was exactly that pull request, a draft
# only when the fourth argument is true.
posted() {
  [ "$(jq -Sc . "$ps/posted.json" 2>/dev/null)" = "$(jq -nSc --arg t "$1" --arg b "$2" --arg base "$3" --argjson d "${4:-false}" '{title: $t, body: $b, head: "feat/x", base: $base, draft: $d}')" ]
}
# opened [draft]: exit 0, the pull request's number and link printed.
opened() { [ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: opened ${1:+$1 }pull request #7: https://github.com/invented-owner/invented-repo/pull/7" ]; }
# curl_clean: every curl run had -q first, no config file, the token as a header alone, and
# HOME in mentat-git's own temporary folder in the git directory.
curl_clean() {
  [ -s "$ps/curl-auth" ] && [ "$(sort -u "$ps/curl-auth")" = yes ] && ! grep -qE -- '(^| )(-K|--config)( |$)' "$ps/curl.args" &&
    grep '^HOME=' "$ps/env" | grep -q . && ! grep '^HOME=' "$ps/env" | grep -qv "^HOME=$common/mentat-git\.[^/]*\$"
}

# 11a. Opened.
pstart :
prun $'What it does.\n\nWhy.\n' pr create feat/x --agent codex --title "Add a change"
check "11a pr: opens a pull request, exit 0, its number and link printed" 'opened'
check "11a pr (4): the request is a pull request, not a draft, from the worktree's branch into origin's default branch, with the title and body given" 'posted "Add a change" $'"'"'What it does.\n\nWhy.\n'"'"' trunk'
check "11a pr (4): it first looked for an open pull request with that head" 'grep -qxF "GET https://api.github.com/repos/invented-owner/invented-repo/pulls?state=open&head=invented-owner%3Afeat%2Fx&per_page=100" "$ps/requests"'
check "11a pr (7): curl ran with -q first and no config file, the token only on its standard input, HOME in the git directory" 'curl_clean'
check "11a pr: every request went through Mentat's GitHub transport (lib/github.sh)" '[ "$(grep -c -- "-H User-Agent: mentat " "$ps/curl.args")" = "$(wc -l <"$ps/curl.args" | tr -d " ")" ]'
check "11a pr (7): the token is in no argument, environment, output, log or file in the git directory, and nothing is left there" 'no_token && [ -z "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ]'
pstart 'git -C "$repo" config remote.origin.url https://github.com/Invented-Owner/Invented-Repo.git'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11a pr: an origin URL in another letter case than GitHub's link opens the pull request and prints that link" 'opened'
pstart :
prun "Body." pr create feat/x --agent codex --title "Add a change" --draft
check "pr create: with --draft, the pull request is opened as a draft" 'opened draft && posted "Add a change" "Body." trunk true'
pstart 'printf "develop\n" >"$ps/default"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11a pr (4): the base is origin's default branch as github.com reports it" 'opened && posted "Add a change" "Body." develop'
pstart ':'
prun "" pr create feat/x --agent codex --title "Add a change" --empty-body
check "11a pr (6): with --empty-body, an empty body is sent" 'opened && posted "Add a change" "" trunk'
pstart 'printf "%s\n" "[{\"number\": 3, \"head\": {\"ref\": \"feat/x\", \"repo\": {\"full_name\": \"someone-else/invented-repo\"}}}]" >"$ps/open-pulls"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11a pr (4): an open pull request from a fork's branch of the same name does not count" 'opened'
pstart 'rm "$ps/private"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11a pr: a public repository with a clean title and body is opened" 'opened'

# 11e. An open pull request already has the worktree's branch as head: refused.
pstart 'printf "%s\n" "[{\"number\": 3, \"head\": {\"ref\": \"feat/x\", \"repo\": {\"full_name\": \"Invented-Owner/Invented-Repo\"}}}]" >"$ps/open-pulls"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11e pr: an open pull request with the same head repository and branch refuses, nothing sent" 'prefused "pull request #3 is already open from feat/x"'
pstart 'printf "%s\n" "{\"message\": \"invented\"}" >"$ps/open-pulls"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11e pr: a reply that is not a list of pull requests refuses, nothing sent" 'prefused "could not read the open pull requests"'

# 11f. The body over the cap, empty without the flag, or a title or body failing the check.
fcase() { # <setup> <what> <message> <standard input> <arguments after the worktree>...
  local why=$3 input=$4 what=$2
  pstart "$1"
  shift 4
  prun "$input" pr create feat/x --agent codex "$@"
  check "11f pr: $what refuses, nothing sent" 'prefused "$why"'
}
fcase : "a body over 65536 bytes" "body on standard input is longer than 65536 bytes" "$(head -c 65537 /dev/zero | tr '\0' a)" --title "Add a change"
fcase : "an empty body without --empty-body" "body on standard input is missing or blank" "" --title "Add a change"
fcase : "a blank body without --empty-body" "body on standard input is missing or blank" $' \n\t\n' --title "Add a change"
fcase : "a body with --empty-body" "--empty-body was given with a body" "Body." --title "Add a change" --empty-body
fcase : "an empty title" "the title is empty" "Body." --title ""
fcase : "a title of more than one line" "the title must be one line" "Body." --title $'Add\na change'
fcase : "a title over 256 bytes" "the title is longer than 256 bytes" "Body." --title "$(head -c 257 /dev/zero | tr '\0' a)"
fcase 'rm "$ps/private"' "a private word in the title, for a public repository" "the pull request title for a public repository holds a configured private name" "Body." --title "Add StubPrivateWord"
fcase 'rm "$ps/private"' "a private word in the body, for a public repository" "the pull request body for a public repository holds a configured private name" "About stubprivateword." --title "Add a change"
fcase 'rm "$ps/private"' "the account home's path in the body, for a public repository" "the pull request body for a public repository holds a local path" "See $home/notes." --title "Add a change"
pstart :
prun "About StubPrivateWord." pr create feat/x --agent codex --title "Add a change"
check "11f pr: a private word for a private repository passes" 'opened'
pstart :
prun "$(head -c 65536 /dev/zero | tr '\0' a)" pr create feat/x --agent codex --title "Add a change"
check "11f pr: a body of 65536 bytes is sent" 'opened'

# 11c, 11d, 11g, 11h and 11i for pr.
pstart :
prun "Body." pr create feat/x --agent antigravity --title "Add a change"
check "11c pr: a branch another agent owns is refused, nothing sent" 'prefused "feat/x belongs to the agent codex" && untouched'
# pr create takes the branch from inside the repository, so it works once the worktree is gone.
pstart '(cd "$repo" && env -i PATH="$fixed" /bin/bash --noprofile --norc -c ". \"\$1/lib/mentat-git.sh\" && mentat_git \"\$2\" remove \"\$3\" --agent codex" _ "$root" "$home" "$wt") >/dev/null 2>&1 && [ ! -e "$wt" ]'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "pr create: after the worktree is removed, the branch's pull request is opened" 'opened && posted "Add a change" "Body." trunk'
pstart 'git -C "$repo" branch -q feat/free main && git -C "$repo" push -q "$ps/remote.git" feat/free:refs/heads/feat/free'
prun "Body." pr create feat/free --agent antigravity --title "Add a change"
check "pr create: a branch with no owner record is opened for any agent" '[ "$rc" = 0 ] && jq -e ".head == \"feat/free\"" "$ps/posted.json" >/dev/null'
pstart :
prun "Body." pr create main --agent codex --title "Add a change"
check "pr create: main is refused, nothing sent" 'prefused "main is origin.s default branch"'
pstart 'git -C "$repo" branch -q trunk main'
prun "Body." pr create trunk --agent codex --title "Add a change"
check "pr create: origin's default branch as github.com reports it is refused, nothing sent" 'prefused "trunk is origin.s default branch"'
pstart :
prun "Body." pr create feat/none --agent codex --title "Add a change"
check "pr create: a branch the repository does not have is refused, nothing sent" 'prefused "the repository has no branch feat/none" && untouched'
pstart :
prun "Body." pr create --agent --agent codex --title "Add a change"
check "pr create: a branch name that is an option is usage, nothing sent" '[ "$rc" = 64 ] && untouched'
pstart :
from=$tmp
prun "Body." pr create feat/x --agent codex --title "Add a change"
from=""
check "pr create: run from outside the checkouts folder (3c), it is refused, nothing sent" 'prefused "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
pstart ': >"$ps/no-push"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11c pr: a repository github.com reports the publisher token cannot push to is refused, nothing sent" 'prefused "can push to invented-owner/invented-repo" && nothing_sent && [ ! -e "$ps/posted.json" ]'
pstart 'printf "feat/x\n" >"$ps/default"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11d pr: the branch github.com reports as the default is refused, nothing sent" 'prefused "feat/x is origin.s default branch"'
pstart 'wdel; cfdel; nocf=1'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11g pr: a missing word list is refused before any other operation" 'prefused "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json" && untouched && [ ! -e "$ps/argv" ]'
pstart 'rm "$ps/item"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11h pr: no Keychain item fails naming it, nothing sent, api.github.com never reached" 'prefused "the Keychain item of service mentat-publish-github" && [ ! -e "$ps/requests" ]'
pstart 'printf "%s\n" "$tok_bad" >"$ps/item"'
prun "Body." pr create feat/x --agent codex --title "Add a change"
check "11h pr: a token github.com rejects fails, at the push permission check, naming the item and the 401, nothing sent" 'prefused "the publisher token in the Keychain item of service mentat-publish-github can push to invented-owner/invented-repo" && grep -q "^mentat: Bad credentials (HTTP 401)" "$tmp/out"'
pstart ': >"$ps/kill"'
# The shell's own note of the kill goes nowhere.
prun "Body." pr create feat/x --agent codex --title "Add a change" 2>/dev/null
check "11i pr: killed while the request is sent, no token is on disk" '[ "$rc" = 137 ] && [ -n "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ] && no_token && [ ! -e "$ps/posted.json" ]'

# 11k. --dry-run: the same reads and checks, nothing sent.
pstart :
prun "Body." pr create feat/x --agent codex --title "Add a change" --dry-run
check "11k pr: a dry run reads the push permission, the repository and its open pull requests, and sends nothing" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: dry run: would open a pull request from feat/x into trunk in invented-owner/invented-repo; nothing sent" ] && [ "$(cut -d" " -f1 "$ps/requests" | sort -u)" = GET ] && [ "$(wc -l <"$ps/requests")" -eq 3 ] && nothing_sent && no_token'
pstart 'printf "%s\n" "[{\"number\": 3, \"head\": {\"ref\": \"feat/x\", \"repo\": {\"full_name\": \"invented-owner/invented-repo\"}}}]" >"$ps/open-pulls"'
prun "Body." pr create feat/x --agent codex --title "Add a change" --dry-run
check "11k pr: a dry run refuses what the real run would" 'prefused "pull request #3 is already open"'

# Usage.
start :
for a in "--agent codex" "--title t" "--agent codex --title t --title t" "--agent codex --title t --empty-body --empty-body" "--agent codex --title"; do
  # shellcheck disable=SC2086 # Each case is its words.
  prun "" pr create feat/x $a
  check "usage: pr create $a prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git pr create <branch> --agent <name> --title <title> \[--draft\] \[--empty-body\] \[--dry-run\] (from inside the repository, the body on standard input)" "$tmp/out" && untouched'
done
start :
for a in "" "--agent" "--agent codex --agent codex" "--agent codex --dry-run --dry-run" "--agent codex extra" "--title t --agent codex" \
  "--agent codex --head" "--agent codex --head 1111111111111111111111111111111111111111 --head 1111111111111111111111111111111111111111"; do
  # shellcheck disable=SC2086 # Each case is its words.
  prun "" push "$wt" $a
  check "usage: push ${a:-with no --agent} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git push <worktree> --agent <name> --head <commit> \[--dry-run\]" "$tmp/out" && untouched'
done
# Pushed only with an expected head: none given is usage, and the old publish forms are gone.
start :
(cd "$tmp" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c '. "$1/lib/mentat-git.sh" && mentat_git "$2" push "$3" --agent codex' _ "$root" "$home" "$wt") </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "usage: push with no --head prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: " "$tmp/out" && untouched'
for a in "publish push $wt --agent codex" "publish pr $wt --agent codex --title t --empty-body"; do
  # shellcheck disable=SC2086 # Each case is its words.
  prun "" $a
  check "usage: the removed form ${a%% "$wt"*} prints the usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: " "$tmp/out" && untouched'
done

# push: the worktree's tie to the caller, its branch's owner and the expected head.
start :
lsha=$(git -C "$wt" rev-parse HEAD)
prun "" push "$wt" --agent codex --head "$(git -C "$wt" rev-parse HEAD~1)"
check "push: a branch that moved from the expected head is refused, nothing sent" 'prefused "feat/x is at $lsha, not the head $(git -C "$wt" rev-parse HEAD~1) (it moved" && [ -z "$(remote_head feat/x)" ]'
start :
prun "" push "$wt" --agent codex --head HEAD
check "push: an expected head that is not a full object id is refused, nothing sent" 'prefused "the head must be a full object id" && untouched'
start 'mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
prun "" push "$wt" --agent codex
check "push: a branch whose owner record names another agent is refused, nothing sent" 'prefused "feat/x belongs to the agent antigravity" && untouched'
start 'mkdir -p "$common/mentat-owners/feat" && printf "agent codex\n" >"$common/mentat-owners/feat/x"'
prun "" push "$wt" --agent codex
check "push: a branch the calling agent owns, at the expected head, is pushed" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$(git -C "$wt" rev-parse HEAD)" ]'

# The pull request writes by number: from inside the repository, on its open pull request 5,
# whose head is the agent's branch feat/x.
# nrun <standard input> <mentat-git arguments>...: prun from the worktree.
nrun() { from=$wt; prun "$@"; from=""; }
# wrote <method> <url> <jq filter>: a write of that method to that URL was sent, its body
# passing the filter.
wrote() {
  awk -v h="--- $1 https://api.github.com/repos/invented-owner/invented-repo/$2" '$0 == h { on = 1; next } /^--- / { on = 0 } on' "$ps/writes" 2>/dev/null | jq -e "$3" >/dev/null 2>&1
}
writes_are() { [ "$(grep -v '^GET ' "$ps/requests" 2>/dev/null)" = "$1" ]; }
api=https://api.github.com/repos/invented-owner/invented-repo

start :
nrun $'Thanks, fixed in the next push.\n' pr comment 5 --agent codex
check "pr comment: posts the body on standard input on pull request 5 with the token, its link printed" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: commented on pull request #5: https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11" ] && writes_are "POST $api/issues/5/comments" && wrote POST issues/5/comments ".body == \"Thanks, fixed in the next push.\n\""'
check "pr comment: curl clean, the token in no argument, environment, output or file in the git directory, nothing left there" 'curl_clean && no_token && [ -z "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ]'
start :
nrun $'Answered in the thread.\n' pr reply 5 77 --agent codex
check "pr reply: replies in the review thread of comment 77 on pull request 5, its link printed" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: replied in the review thread on pull request #5: https://github.com/invented-owner/invented-repo/pull/5#discussion_r78" ] && writes_are "POST $api/pulls/5/comments/77/replies" && wrote POST pulls/5/comments/77/replies ".body == \"Answered in the thread.\n\""'
check "pr reply: the token is in no argument, environment or output" 'no_token'
start :
nrun $'New body.\n' pr edit 5 --agent codex --title "fix: a new title" --body
check "pr edit: sends the title and the body on standard input" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: edited pull request #5: https://github.com/invented-owner/invented-repo/pull/5" ] && writes_are "PATCH $api/pulls/5" && wrote PATCH pulls/5 ". == {title: \"fix: a new title\", body: \"New body.\n\"}"'
start :
nrun "" pr edit 5 --agent codex --title "fix: a new title"
check "pr edit: with --title alone, sends the title alone and reads no body" '[ "$rc" = 0 ] && wrote PATCH pulls/5 ". == {title: \"fix: a new title\"}"'
start :
nrun $'New body.\n' pr edit 5 --agent codex --body
check "pr edit: with --body alone, sends the body alone" '[ "$rc" = 0 ] && wrote PATCH pulls/5 ". == {body: \"New body.\n\"}"'
start :
nrun "" pr close 5 --agent codex
check "pr close: closes pull request 5 without merging" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: closed pull request #5 without merging" ] && writes_are "PATCH $api/pulls/5" && wrote PATCH pulls/5 ". == {state: \"closed\"}"'

# pr ready: marks a draft ready, then asks the repository owner's review unless the owner wrote
# it or approved its head.
start :
nrun "" pr ready 5 --agent codex
check "pr ready: marks the draft ready and requests the owner's review" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: marked pull request #5 ready; requested the review of invented-owner" ] && writes_are "POST https://api.github.com/graphql
POST $api/pulls/5/requested_reviewers" && wrote POST pulls/5/requested_reviewers ". == {reviewers: [\"invented-owner\"]}" && no_token'
start 'pull5 open false feat/x invented-owner/invented-repo invented-agent'
nrun "" pr ready 5 --agent codex
check "pr ready: a pull request already ready is not marked again, and the owner's review is requested" '[ "$rc" = 0 ] && writes_are "POST $api/pulls/5/requested_reviewers"'
start 'pull5 open true feat/x invented-owner/invented-repo Invented-Owner'
nrun "" pr ready 5 --agent codex
check "pr ready: the owner's own pull request is marked ready with no review requested" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: marked pull request #5 ready; its author is the owner, so no review is requested" ] && writes_are "POST https://api.github.com/graphql"'
start 'jq -n --arg sha "$(git -C "$wt" rev-parse HEAD)" "[{user: {login: \"invented-owner\"}, state: \"APPROVED\", commit_id: \$sha}]" >"$ps/reviews"'
nrun "" pr ready 5 --agent codex
check "pr ready: an owner who approved the head is not asked again" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: marked pull request #5 ready; invented-owner approved its head already" ] && writes_are "POST https://api.github.com/graphql"'
start 'jq -n --arg sha "$(git -C "$wt" rev-parse HEAD)" "[{user: {login: \"invented-owner\"}, state: \"APPROVED\", commit_id: \"0000000000000000000000000000000000000000\"}, {user: {login: \"invented-owner\"}, state: \"COMMENTED\", commit_id: \$sha}]" >"$ps/reviews"'
nrun "" pr ready 5 --agent codex
check "pr ready: an owner whose latest review is not an approval of the head is asked" '[ "$rc" = 0 ] && writes_are "POST https://api.github.com/graphql
POST $api/pulls/5/requested_reviewers"'
start ': >"$ps/org"'
nrun "" pr ready 5 --agent codex
check "pr ready: a repository an organization owns is marked ready with no review requested, as mentat status reads no single owner" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: marked pull request #5 ready; an organization owns invented-owner/invented-repo, so it has no single owner whose review to request" ] && writes_are "POST https://api.github.com/graphql"'

# The number writes' refusals: the push permission, the public-text check, the size cap, an empty
# body, a reserved heading, and a pull request that is not the agent's.
start ': >"$ps/no-push"'
nrun "Body." pr comment 5 --agent codex
check "pr comment: a repository github.com reports the publisher token cannot push to is refused, nothing sent" 'prefused "can push to invented-owner/invented-repo" && nothing_sent'
start 'rm "$ps/private"'
nrun "About StubPrivateWord." pr comment 5 --agent codex
check "pr comment: a private word in a comment, for a public repository, is refused, nothing sent" 'prefused "the comment for a public repository holds a configured private name"'
start 'rm "$ps/private"'
nrun "About StubPrivateWord." pr reply 5 77 --agent codex
check "pr reply: a private word in a reply, for a public repository, is refused, nothing sent" 'prefused "the reply for a public repository holds a configured private name"'
start 'rm "$ps/private"'
nrun "" pr edit 5 --agent codex --title "Add StubPrivateWord"
check "pr edit: a private word in a title, for a public repository, is refused, nothing sent" 'prefused "the pull request title for a public repository holds a configured private name"'
start 'rm "$ps/private"'
nrun "See $home/notes." pr edit 5 --agent codex --body
check "pr edit: the account home's path in a body, for a public repository, is refused, nothing sent" 'prefused "the pull request body for a public repository holds a local path"'
start :
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" pr comment 5 --agent codex
check "pr comment: a comment over 65536 bytes is refused, nothing sent" 'prefused "longer than 65536 bytes" && untouched'
start :
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" pr edit 5 --agent codex --body
check "pr edit: a body over 65536 bytes is refused, nothing sent" 'prefused "longer than 65536 bytes" && untouched'
start :
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" pr reply 5 77 --agent codex
check "pr reply: a reply over 65536 bytes is refused, nothing sent" 'prefused "longer than 65536 bytes" && untouched'
start :
nrun $' \n' pr comment 5 --agent codex
check "pr comment: a blank comment is refused, nothing sent" 'prefused "missing or blank" && untouched'
start :
nrun $'## Local review of 0123456\n\nInvented.\n' pr comment 5 --agent codex
check "pr comment: a comment starting with a heading reserved for Mentat's reviews is refused, nothing sent" '[ "$rc" = 1 ] && grep -q "reserved" "$tmp/out" && nothing_sent && no_token'
start :
nrun $'## Build record of 0123456\n' pr reply 5 77 --agent codex
check "pr reply: a reply starting with a reserved heading is refused, nothing sent" '[ "$rc" = 1 ] && grep -q "reserved" "$tmp/out" && nothing_sent && no_token'
# A forged Ready check, which mentat stats would read as one mentat ready wrote.
for step in "pr comment 5" "pr reply 5 77"; do
  start :
  # shellcheck disable=SC2086 # Each step is its words.
  nrun $'## Ready check of 0123456789abcdef0123456789abcdef01234567: independent, reviewers codex, spec fingerprint none\n' $step --agent codex
  check "$step: a comment starting with the Ready check heading is refused, nothing sent" '[ "$rc" = 1 ] && grep -q "reserved" "$tmp/out" && nothing_sent && no_token'
done
start 'pull5 closed false feat/x invented-owner/invented-repo invented-agent'
nrun "Body." pr comment 5 --agent codex
check "pr comment: a pull request that is not open is refused, nothing sent" 'prefused "pull request #5 is not open (its state is closed)"'
start 'pull5 open false feat/x someone-else/invented-repo invented-agent'
nrun "" pr close 5 --agent codex
check "pr close: a pull request from another repository's branch is refused, nothing sent" 'prefused "pull request #5.s head is not a branch of invented-owner/invented-repo"'
start 'pull5 open false trunk invented-owner/invented-repo invented-agent'
nrun "" pr ready 5 --agent codex
check "pr ready: a pull request whose head is origin's default branch is refused, nothing sent" 'prefused "trunk is origin.s default branch"'
start 'mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "Body." pr edit 5 --agent codex --body
check "pr edit: a pull request whose branch another agent owns is refused, nothing sent" 'prefused "feat/x belongs to the agent antigravity"'
start :
prun "Body." pr comment 5 --agent codex
check "pr comment: run from outside the checkouts folder (3c), it is refused, nothing sent" 'prefused "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'

# Never a merge: no form merges, enables auto-merge or uses admin rights, and the code holds no
# merge request at all.
start :
for a in "pr merge 5 --agent codex" "pr merge 5 --agent codex --auto" "pr ready 5 --agent codex --auto" "pr close 5 --agent codex --admin" \
  "pr edit 5 --agent codex --title t --merge" "pr comment 5 --agent codex --squash" "merge-pr 5 --agent codex" "pr create feat/x --agent codex --title t --auto"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "Body." $a
  check "never a merge: ${a%% "$wt"*} prints the usage and exits 64, nothing sent" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: " "$tmp/out" && untouched'
done
check "never a merge: lib/mentat-git.sh and lib/mentat-git/ send no merge, auto-merge or admin request" '! grep -hvE "^[[:space:]]*#" "$root/lib/mentat-git.sh" "$root"/lib/mentat-git/*.sh | grep -Ei "pr merge|pulls/[^ ]*/merge|automerge|auto-merge|--admin|mergePullRequest"'
for a in "pr ready" "pr close five" "pr comment 05" "pr reply 5" "pr reply 5 x" "pr edit 5" "pr edit 5 --body --body" "pr comment 5 --title t" \
  "pr close 5 --dry-run" "pr reply 5 77 --body"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "Body." $a --agent codex
  check "usage: $a prints the usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: " "$tmp/out" && untouched'
done
prun "" push "$wt" --agent "../codex"
check "usage: push with an invalid agent name refuses, nothing sent" 'prefused "../codex is not a valid agent name" && untouched'

# 11b. A hostile caller's environment, through the entry file. The real account's checkouts
# folder never holds this invented repository, so each run must end in a refusal by the word
# list or the checkouts folder file, with no marker, nothing sent and nothing changed, though
# the caller's HOME names files that would let it through.
start :
mkdir -p "$tmp/hostile bin" "$tmp/hostile tmp"
for c in git gitleaks jq security curl bash env sh dirname readlink cat head tr cmp mktemp find id grep sed wc; do
  printf '#!/bin/sh\n: >%s\nexit 0\n' "$(printf '%q' "$marker")" >"$tmp/hostile bin/$c"
  chmod +x "$tmp/hostile bin/$c"
done
printf ': >%s\n' "$(printf '%q' "$marker")" >"$tmp/benv"
printf '[core]\n\tfsmonitor = %s\n' "$prog" >"$tmp/hostile.gitconfig"
cat >"$tmp/launch" <<'EOF'
#!/bin/bash
kind=$1 entry=$2 marker=$3 home=$4 bin=$5 benv=$6 tmpdir=$7 gitconfig=$8
shift 8
q=$(printf '%q' "$marker")
case "$kind" in home | all) export HOME="$home" ;; esac
case "$kind" in bash_env | all) export BASH_ENV="$benv" ENV="$benv" ;; esac
case "$kind" in all)
  export TMPDIR="$tmpdir" CDPATH="${tmpdir%/*}" GIT_DIR="$tmpdir" GIT_WORK_TREE="$tmpdir" GIT_INDEX_FILE="$tmpdir/idx" \
    GIT_CONFIG_PARAMETERS="'core.fsmonitor=$bin/git'" GIT_CONFIG_GLOBAL="$gitconfig" GIT_CONFIG_SYSTEM="$gitconfig" \
    GIT_CONFIG_NOSYSTEM='' GIT_EXEC_PATH="$bin" GIT_ASKPASS="$bin/git" SSH_ASKPASS="$bin/git" \
    CURL_HOME="$tmpdir" SSL_CERT_FILE="$tmpdir/ca" https_proxy="http://127.0.0.1:9" ;;
esac
if [ "$kind" = functions ] || [ "$kind" = all ]; then
  for f in cd printf command unset readlink dirname; do
    eval "$f() { : >$q; builtin $f \"\$@\" 2>/dev/null; }"
    export -f "$f"
  done
fi
case "$kind" in path | all) PATH="$bin:$PATH" ;; esac
exec "$entry" "$@" </dev/null
EOF
chmod +x "$tmp/launch"
# hostile <entry's arguments>...: the entry file with each payload, from the repository.
hostile() {
  local kind sub=$1
  [ "$1" != pr ] || sub="$1 $2"
  for kind in bash_env functions path home all; do
    rm -f "$marker"; rm -rf "$tmp/hostile tmp"; mkdir -p "$tmp/hostile tmp"
    (cd "$repo" && exec "$tmp/launch" "$kind" "$entry" "$marker" "$home" "$tmp/hostile bin" "$tmp/benv" "$tmp/hostile tmp" "$tmp/hostile.gitconfig" "$@") >"$tmp/out" 2>&1
    rc=$?
    check "11b $sub: with a hostile $kind, the entry file ends in the word list's or checkouts folder's refusal, not a missing tool" '[ "$rc" = 1 ] && grep -Eq "^mentat-git: (MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json|((MENTAT_CHECKOUTS_FOLDER|MENTAT_PRIVATE_WORDS) in )?~/.config/mentat/config.json (is|cannot)|repository .* is not a checkout directly in the folder|the current folder .* (is in no checkout in the folder|is the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names))" "$tmp/out" && ! grep -q "fixed PATH" "$tmp/out"'
    check "11b $sub: with a hostile $kind, no effect: no marker, no temporary file, nothing sent or changed" 'no_marker && [ -z "$(ls -A "$tmp/hostile tmp")" ] && [ "$(pstate)" = "$before" ] && nothing_sent && untouched'
  done
}
hostile push "$wt" --agent codex --head "$(git -C "$wt" rev-parse HEAD)"
hostile pr create feat/x --agent codex --title "Invented title" --empty-body
hostile pr comment 5 --agent codex
hostile pr close 5 --agent codex

# 12. One success through the entry file: a copy of it that differs only in its first line's
# PATH (the stand-ins first) and in the account home it passes (the invented one, in place
# of ~), with the code beside it as the entry finds it.
start :
mkdir -p "$base/entry/bin" && ln -s "$root/lib" "$base/entry/lib" || exit 1
sed -e "1s#PATH=#PATH=$ps/bin:#" -e "s#^mentat_git ~ \"\\\$@\"\$#mentat_git '$home' \"\$@\"#" "$entry" >"$base/entry/bin/mentat-git" &&
  chmod +x "$base/entry/bin/mentat-git" || exit 1
changed=$(diff "$entry" "$base/entry/bin/mentat-git" | grep '^[<>]')
want="< $(sed -n 1p "$entry")
> $(sed -n "1s#PATH=#PATH=$ps/bin:#p" "$entry")
< mentat_git ~ \"\$@\"
> mentat_git '$home' \"\$@\""
lsha=$(git -C "$wt" rev-parse HEAD)
(cd "$tmp" && exec "$base/entry/bin/mentat-git" push "$wt" --agent codex --head "$lsha") </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12: the entry copy differs from the entry file in its PATH and account home lines alone" '[ "$changed" = "$want" ]'
check "12 (11a): through the entry, the agent's branch is pushed with the token, which is on no disk" '[ "$rc" = 0 ] && [ "$(remote_head feat/x)" = "$lsha" ] && [ "$(sort -u "$ps/github-offer")" = token ] && no_token && temps_inside'
printf 'What it does.\n' >"$tmp/stdin"
(cd "$repo" && exec "$base/entry/bin/mentat-git" pr create feat/x --agent codex --title "Add a change") <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12 (11a): through the entry, a pull request is opened from it, with curl clean and the token on no disk" 'opened && posted "Add a change" $'"'"'What it does.\n'"'"' trunk && curl_clean && no_token && [ -z "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ]'
rm -f "$ps/env" "$ps/curl-auth" "$ps/writes" "$ps/requests"
printf 'Invented comment.\n' >"$tmp/stdin"
(cd "$wt" && exec "$base/entry/bin/mentat-git" pr comment 5 --agent codex) <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12: through the entry, from inside the repository, a comment is posted with curl clean and the token on no disk" '[ "$rc" = 0 ] && wrote POST issues/5/comments ".body == \"Invented comment.\n\"" && curl_clean && no_token && [ -z "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ]'

# 3. Which checkouts count, through the entry copy: the account home's checkouts folder file
# names $tmp/r, and the repository is $tmp/r/main repo. fetch, with the read-only token, tells
# a refusal by that file (exit 4, its last line telling the lead to stop) from a failed fetch.
# estart <setup>: start, the read-only token in its item, then the setup.
estart() {
  start :
  printf '%s\n' "$tok_read" >"$ps/read-item"
  printf '%s\n' "$tok_read" >"$ps/read-accepted"
  # fetch reads the default branch with ls-remote, which the stub checks against $ps/accepted.
  printf '%s\n' "$tok_read" >"$ps/accepted"
  eval "$1"
  before=$(pstate)
}
# erun <folder> <arguments>...: the entry copy, run from the folder.
erun() {
  local d=$1
  shift
  (cd "$d" && exec "$base/entry/bin/mentat-git" "$@") </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# efetched <repository>: fetched, origin's default branch in its remote-tracking refs.
efetched() { [ "$rc" = 0 ] && [ "$(git -C "$1" rev-parse -q --verify refs/remotes/origin/trunk)" = "$(git -C "$ps/remote.git" rev-parse trunk)" ]; }
# eunlisted <message>: fetch refused by the checkouts folder file: exit 4, the message, the
# line telling the lead to stop last, nothing changed or fetched.
estop="mentat-git: fetch refused this repository, so its copy of origin is not to be used: stop the item and tell the maintainer"
eunlisted() { [ "$rc" = 4 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ "$(tail -n 1 "$tmp/out")" = "$estop" ] && [ "$(pstate)" = "$before" ] && ! grep -q ' fetch ' "$ps/argv" 2>/dev/null; }
estart :
erun "$repo" fetch --agent codex
check "3a: through the entry, a checkout directly in the folder is fetched" 'efetched "$repo"'
estart 'mkdir -p "$repo/sub dir/deeper"'
erun "$repo/sub dir/deeper" fetch --agent codex
check "3b: through the entry, a folder deep inside a checkout fetches that checkout" 'efetched "$repo"'
# A repository nested in a checkout, or in its agent worktree, is refused from anywhere in it,
# with exit 4, both repositories as they were; a plain folder in an agent worktree is not.
estart 'git init -q -b main "$repo/nested repo" && mkdir -p "$repo/nested repo/deeper"'
erun "$repo/nested repo" fetch --agent codex
check "3b: through the entry, a repository nested in a checkout is refused with exit 4, both repositories unchanged" 'eunlisted "the current folder $repo/nested repo is in a repository nested in the checkout $repo" && [ -z "$(git -C "$repo/nested repo" for-each-ref)" ]'
erun "$repo/nested repo/deeper" fetch --agent codex
check "3b: through the entry, a folder inside a repository nested in a checkout is refused with exit 4, both repositories unchanged" 'eunlisted "the current folder $repo/nested repo/deeper is in a repository nested in the checkout $repo" && [ -z "$(git -C "$repo/nested repo" for-each-ref)" ]'
erun "$repo/nested repo" worktree feat/nested --agent codex
check "3b: through the entry, worktree from a repository nested in a checkout is refused, both repositories unchanged" '[ "$rc" = 1 ] && grep -q "^mentat-git: the current folder $repo/nested repo is in a repository nested in the checkout" "$tmp/out" && [ "$(pstate)" = "$before" ] && [ -z "$(git -C "$repo/nested repo" for-each-ref)" ]'
estart 'mkdir "$repo/linked" && printf "gitdir: %s\n" "$common" >"$repo/linked/.git"'
erun "$repo/linked" fetch --agent codex
check "3b: through the entry, a folder in a checkout with a .git file of its own is refused with exit 4" 'eunlisted "the current folder $repo/linked is in a repository nested in the checkout $repo"'
estart 'git init -q -b main "$wt/inner repo"'
erun "$wt/inner repo" fetch --agent codex
check "3b: through the entry, a repository nested in an agent worktree is refused with exit 4, both repositories unchanged" 'eunlisted "the current folder $wt/inner repo is in a repository nested in the checkout $repo" && [ -z "$(git -C "$wt/inner repo" for-each-ref)" ]'
estart 'git init -q -b main "$repo/.claude/worktrees/a clone"'
erun "$repo/.claude/worktrees/a clone" fetch --agent codex
check "3b: through the entry, a repository with a .git folder in place of an agent worktree is refused with exit 4" 'eunlisted "the current folder $repo/.claude/worktrees/a clone is in a repository nested in the checkout $repo" && [ -z "$(git -C "$repo/.claude/worktrees/a clone" for-each-ref)" ]'
# A bare repository nested in a checkout (a local remote, say), which has no .git, is refused
# from inside it too, nothing fetched into either.
estart 'git init -q --bare "$repo/local remote.git" && mkdir -p "$repo/local remote.git/refs/deeper"'
erun "$repo/local remote.git" fetch --agent codex
check "3b: through the entry, a bare repository nested in a checkout is refused with exit 4, both repositories unchanged" 'eunlisted "the current folder $repo/local remote.git is in a repository nested in the checkout $repo" && [ -z "$(git --git-dir="$repo/local remote.git" for-each-ref)" ]'
erun "$repo/local remote.git/refs/deeper" fetch --agent codex
check "3b: through the entry, a folder inside a bare repository nested in a checkout is refused with exit 4" 'eunlisted "the current folder $repo/local remote.git/refs/deeper is in a repository nested in the checkout $repo"'
estart 'mkdir -p "$wt/sub dir"'
erun "$wt/sub dir" fetch --agent codex
check "3f: through the entry, from a folder inside an agent worktree, the checkout is fetched" 'efetched "$repo"'
estart 'git init -q -b main "$repo/nested repo" && git -C "$repo/nested repo" commit -q --allow-empty -m first && git -C "$repo/nested repo" worktree add -q -b feat/n "$repo/nested repo/.claude/worktrees/n"'
erun "$tmp" push "$repo/nested repo/.claude/worktrees/n" --agent codex --head "$(git -C "$repo/nested repo" rev-parse HEAD)"
check "3b: through the entry, a push from a repository nested in a checkout is refused, nothing sent" '[ "$rc" = 1 ] && grep -qF "mentat-git: repository $repo/nested repo is not a checkout directly in the folder" "$tmp/out" && [ "$(pstate)" = "$before" ] && nothing_sent && untouched'
estart 'mkdir -p "$tmp/away"'
erun "$tmp/away" fetch --agent codex
check "3c: through the entry, a folder outside the checkouts folder is refused with exit 4" 'eunlisted "the current folder $tmp/away is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"'
estart :
erun "$tmp/r" fetch --agent codex
check "3d: through the entry, the checkouts folder itself is refused with exit 4" 'eunlisted "the current folder $tmp/r is the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names, not a checkout in it"'
estart 'rm "$home/.config/mentat/config.json"'
erun "$repo" fetch --agent codex
check "3e: through the entry, no settings file refuses with exit 4" 'eunlisted "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not set"'
estart 'rm "$home/.config/mentat/config.json" && printf "%s\n" "$tmp/r" >"$home/.config/mentat/checkouts-folder"'
erun "$repo" fetch --agent codex
check "3e: through the entry, an old checkouts folder file naming the folder, with no settings file, refuses with exit 4" 'eunlisted "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not set"'
estart 'cfset "" && printf "%s\n" "$tmp/r" >"$home/.config/mentat/checkouts-folder"'
erun "$repo" fetch --agent codex
check "3e: through the entry, an old checkouts folder file naming the folder, beside an empty MENTAT_CHECKOUTS_FOLDER, refuses with exit 4" 'eunlisted "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not set"'
estart 'mv "$home/.config/mentat/config.json" "$tmp/r/cfg" && ln -s "$tmp/r/cfg" "$home/.config/mentat/config.json"'
erun "$repo" fetch --agent codex
check "3e: through the entry, a settings file that is a symlink refuses with exit 4" 'eunlisted "~/.config/mentat/config.json is a symlink"'
estart 'chmod 000 "$home/.config/mentat/config.json"'
if [ -r "$home/.config/mentat/config.json" ]; then rc=1; else erun "$repo" fetch --agent codex; fi
chmod 600 "$home/.config/mentat/config.json"
check "3e: through the entry, an unreadable settings file refuses with exit 4" 'eunlisted "~/.config/mentat/config.json is unreadable"'
estart 'cfset relative/folder'
erun "$repo" fetch --agent codex
check "3e: through the entry, a MENTAT_CHECKOUTS_FOLDER that is not an absolute path refuses with exit 4" 'eunlisted "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not a plain absolute path"'
estart :
erun "$wt" fetch --agent codex
check "3f: through the entry, from an agent worktree of a checkout, the checkout is fetched" 'efetched "$repo"'
# 3f counts only the checkout's own worktrees: a linked worktree of another repository at an
# agent worktree's path is refused with exit 4, neither repository fetched into.
estart 'rm -rf "$tmp/foreign" && git init -q -b main "$tmp/foreign" && git -C "$tmp/foreign" commit -q --allow-empty -m foreign &&
  git -C "$tmp/foreign" config remote.origin.url "$url" && git -C "$tmp/foreign" worktree add -q -b feat/f "$repo/.claude/worktrees/foreign"'
erun "$repo/.claude/worktrees/foreign" fetch --agent codex
check "3f: through the entry, a linked worktree of another repository at an agent worktree's path is refused with exit 4, neither repository fetched into" 'eunlisted "$repo/.claude/worktrees/foreign, which holds the current folder, is not an agent worktree of the checkout $repo" && [ -z "$(git -C "$tmp/foreign" for-each-ref refs/remotes)" ]'
# An agent worktree's .git is read only through one descriptor that is that file with one link,
# never by its name again: a .git that is a hard link to a file outside the worktree (as a swap
# while it was checked could leave it) is refused with exit 4, though it names the worktree's record.
estart 'rm -f "$tmp/outside dotgit" && cp "$wt/.git" "$tmp/outside dotgit" && rm "$wt/.git" && ln "$tmp/outside dotgit" "$wt/.git"'
erun "$wt" fetch --agent codex
check "3f: through the entry, an agent worktree whose .git is a hard link to a file outside it is refused with exit 4" 'eunlisted "$wt, which holds the current folder, is not an agent worktree of the checkout $repo"'
rm -f "$tmp/outside dotgit"

# A repository github.com reports the publisher token cannot push to, through the entry: the
# push and the pull request are refused, nothing sent.
estart ': >"$ps/no-push"'
erun "$tmp" push "$wt" --agent codex --head "$(git -C "$wt" rev-parse HEAD)"
check "1: through the entry, a push to a repository the publisher token cannot push to is refused, nothing sent" '[ "$rc" = 1 ] && grep -q "^mentat-git: .*can push to invented-owner/invented-repo" "$tmp/out" && [ "$(pstate)" = "$before" ] && nothing_sent && no_git_write && no_token'
estart ': >"$ps/no-push"'
printf 'What it does.\n' >"$tmp/stdin"
(cd "$repo" && exec "$base/entry/bin/mentat-git" pr create feat/x --agent codex --title "Add a change") <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "1: through the entry, a pull request in a repository the publisher token cannot push to is refused, nothing sent" '[ "$rc" = 1 ] && grep -q "^mentat-git: .*can push to invented-owner/invented-repo" "$tmp/out" && [ ! -e "$ps/posted.json" ] && nothing_sent && no_token'

# --- CI, build records, merge waits and the planning reads ---
# They read with the agent's read-only token, which the stand-in takes for reads alone, and
# write (a job's rerun, a build record) with the publisher token.
# gql_pr <state> [merger]: pull request 5 as GraphQL reads it, its head the worktree's commit,
# merging cleanly.
gql_pr() {
  jq -n --arg s "$1" --arg h "$head" --arg m "${2:-}" '{data: {repository: {pullRequest: {state: $s, headRefOid: $h, baseRefName: "trunk",
    mergedBy: (if $m == "" then null else {__typename: "User", login: $m, id: "U_invented", name: ""} end),
    author: {__typename: "User", login: "invented-agent", id: "U_agent", name: ""}, reviews: {nodes: []},
    reviewRequests: {nodes: [{requestedReviewer: {__typename: "User", login: "invented-owner"}}]},
    body: "Status: invented.\n\n## Decisions and Risks\n\nNone.\n", mergeable: "MERGEABLE", mergeStateStatus: "CLEAN"}}}}' >"$ps/gql-pr"
}
# checks <commit> <JSON list>: the check runs of the commit.
checks() { jq -n --argjson c "$2" '{total_count: ($c | length), check_runs: $c}' >"$ps/checks-$1"; }
passing='[{"id": 310, "name": "test", "status": "completed", "conclusion": "success", "completed_at": "2020-01-01T00:00:00Z", "details_url": "https://ci.example.test/310"}]'
# gstart <setup>: pfresh, then the read-only token in its item; pull request 5 open with the
# worktree's commit as head; one passing check on it; that one commit as its commits and no
# comments; issue 9; then the setup, and the state a refusal must leave.
gstart() {
  pfresh
  head=$(git -C "$wt" rev-parse HEAD) parent=$(git -C "$wt" rev-parse HEAD~1)
  printf '%s\n' "$tok_read" >"$ps/read-item"
  printf '%s\n' "$tok_read" >"$ps/read-accepted"
  printf '%s\n' "$head" >"$ps/head-sha"
  printf '%s\n' "$parent" >"$ps/tip"
  gql_pr OPEN
  checks "$head" "$passing"
  jq -n --arg h "$head" --arg p "$parent" '[{sha: $h, parents: [{sha: $p}]}]' >"$ps/commits5"
  printf '[]\n' >"$ps/comments5"
  printf '%s\n' '{"data": {"repository": {"issue": {"title": "Invented issue", "body": "Invented spec.", "state": "OPEN"}}}}' >"$ps/gql-issue"
  printf 'diff --git a/change.txt b/change.txt\n+change\n' >"$ps/diff5"
  eval "$1"
  cf_keep
  before=$(pstate)
  remote_before=$(git -C "$ps/remote.git" for-each-ref)
}
# reads_only: every request carried the read-only token, read from the agent's own item alone.
reads_only() {
  [ -s "$ps/auth-by" ] && ! grep -qv '^read ' "$ps/auth-by" &&
    [ "$(sort -u "$ps/security.log")" = "unset|find-generic-password -s mentat-read-github -a codex -w" ]
}
# wrote_only <lines>: the requests that did not carry the read-only token, exactly.
wrote_only() { [ "$(grep -v '^read ' "$ps/auth-by" 2>/dev/null)" = "$1" ]; }
# push_read_only: a step that writes read nothing from github.com but whether the publisher
# token can push to the repository, which it reads first.
push_read_only() { [ "$(cat "$ps/requests" 2>/dev/null)" = "GET $api" ] && [ "$(cat "$ps/auth-by")" = "publish GET $api" ]; }
no_temp() { [ -z "$(cd "$common" && find . -maxdepth 1 -name "mentat-git.*")" ]; }
# no_writes: nothing pushed and no request but a read (a GraphQL read is a POST).
no_writes() { [ "$(git -C "$ps/remote.git" for-each-ref)" = "$remote_before" ] && ! grep -v '^GET ' "$ps/requests" 2>/dev/null | grep -qvx 'POST https://api.github.com/graphql'; }
# grefused <code> <what>: refused with that exit and mentat-git's (or mentat's) message, nothing
# on standard output, the repository as it was, nothing written and no token anywhere.
grefused() { [ "$rc" = "$1" ] && grep -q "^mentat\(-git\)\{0,1\}: .*$2" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(pstate)" = "$before" ] && no_writes && no_token; }
# wrun <arguments>...: nrun with the merge wait's bound at 0 seconds, so it ends after one round.
wrun() {
  (cd "$wt" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && mg_wait_max=0 && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$root" "$home" "$@") </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}

# ci: mentat ci on pull request 5, from inside the repository, with the read-only token.
gstart :
nrun "" ci 5 --agent codex
check "ci: reads CI on pull request 5's head and prints that it passed, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "CI passed on $head" ]'
check "ci: every request carried the read-only token from the agent's item, curl run with -q first" 'reads_only && ! grep -q "^-q is not first" "$ps/curl-auth" && ! grep -qv "^[A-Z]* https://api.github.com/\(graphql\|repos/invented-owner/invented-repo\)" "$ps/requests"'
check "ci: the tokens are in no argument, environment, output or file in the git directory, nothing left there" 'no_token && no_temp && no_writes'
gstart 'checks "$head" "[{\"id\": 311, \"name\": \"lint\", \"status\": \"completed\", \"conclusion\": \"failure\", \"completed_at\": \"2020-01-01T00:00:00Z\", \"details_url\": \"https://ci.example.test/311\"}]"'
nrun "" ci 5 --agent codex
check "ci: a failing check exits 4 and names it, as mentat ci does" '[ "$rc" = 4 ] && grep -qxF "CI did not pass on $head. Failing checks:" "$tmp/stdout" && grep -qxF -- "- lint" "$tmp/stdout" && reads_only && no_token'
# A failed Actions job (job 200 of run 100, its check run 300) whose check passed on trunk's tip
# is rerun; its new attempt (job 201, check run 301) passes.
rerun_setup='
  checks "$head" "[{\"id\": 300, \"name\": \"test\", \"status\": \"completed\", \"conclusion\": \"failure\", \"completed_at\": \"2020-01-01T00:00:00Z\", \"details_url\": \"https://github.com/invented-owner/invented-repo/actions/runs/100/job/200\"}]"
  checks "$parent" "$passing"
  jq -n "{total_count: 1, check_runs: [{id: 301, name: \"test\", status: \"completed\", conclusion: \"success\", completed_at: \"2020-01-01T00:00:00Z\", details_url: \"https://github.com/invented-owner/invented-repo/actions/runs/100/job/201\"}]}" >"$ps/checks-after"
  jq -n --arg h "$head" "{run_id: 100, run_attempt: 1, name: \"test\", head_sha: \$h, check_run_url: \"https://api.github.com/repos/invented-owner/invented-repo/check-runs/300\"}" >"$ps/job-200"
  jq -n --arg h "$head" "{run_id: 100, run_attempt: 2, name: \"test\", head_sha: \$h, check_run_url: \"https://api.github.com/repos/invented-owner/invented-repo/check-runs/301\"}" >"$ps/job-201"
  printf "%s\n" "{\"jobs\": [{\"id\": 200, \"run_attempt\": 1, \"name\": \"test\", \"conclusion\": \"failure\"}]}" >"$ps/run-jobs"'
gstart "$rerun_setup"
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: reruns the failed job that passed on the default branch, then waits for it, exit 0" '[ "$rc" = 0 ] && grep -qxF "Rerunning job 200, which failed at attempt 1 and passed on trunk ($parent)" "$tmp/stdout" && [ "$(tail -n 1 "$tmp/stdout")" = "CI passed on $head" ]'
check "ci --rerun: the push permission checks (first, and again right before the rerun) and the rerun alone take the publisher token, every other read with the read-only token" 'wrote_only "publish GET $api
publish GET $api
publish POST $api/actions/jobs/200/rerun" && grep -q "^read GET $api/pulls/5\$" "$ps/auth-by" && grep -qxF "unset|find-generic-password -s mentat-publish-github -w" "$ps/security.log"'
check "ci --rerun: the tokens are in no argument, environment, output or file in the git directory, nothing left there" 'no_token && no_temp'
# mentat ci's own arguments, with --agent added: the number after the options.
gstart "$rerun_setup"
nrun "" ci --rerun 200 5 --agent codex
check "ci --rerun: takes mentat ci's own order, the number after the options" '[ "$rc" = 0 ] && wrote_only "publish GET $api
publish GET $api
publish POST $api/actions/jobs/200/rerun" && [ "$(tail -n 1 "$tmp/stdout")" = "CI passed on $head" ]'
# The rerun is a write on the agent's open pull request: its refusals exit 10, as mentat ci's do.
# Read again right before the rerun is sent: a pull request closed while the rerun waited for CI,
# its head unchanged, is refused then, nothing rerun.
gstart "$rerun_setup"'; pull5 closed false feat/x invented-owner/invented-repo invented-agent; mv "$ps/pull5" "$ps/pull5-later"; pull5 open false feat/x invented-owner/invented-repo invented-agent'
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: a pull request closed after the first read, its head unchanged, is refused with exit 10 right before the rerun, nothing rerun" 'grefused 10 "pull request #5 is not open (its state is closed)" && [ "$(grep -c "GET $api/pulls/5\$" "$ps/requests")" -ge 2 ]'
gstart "$rerun_setup; pull5 closed false feat/x invented-owner/invented-repo invented-agent"
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: a pull request that is not open is refused with exit 10, nothing rerun" 'grefused 10 "pull request #5 is not open (its state is closed)"'
gstart "$rerun_setup; pull5 open false feat/x someone-else/invented-repo invented-agent"
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: a pull request from another repository's branch is refused with exit 10, nothing rerun" 'grefused 10 "pull request #5.s head is not a branch of invented-owner/invented-repo"'
gstart "$rerun_setup"' && mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: a pull request whose branch another agent owns is refused with exit 10, nothing rerun" 'grefused 10 "feat/x belongs to the agent antigravity"'
gstart "$rerun_setup"' && : >"$ps/no-push"'
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: a repository github.com reports the publisher token cannot push to is refused with exit 10, nothing sent" 'grefused 10 "can push to invented-owner/invented-repo" && nothing_sent'
gstart "$rerun_setup"' && : >"$ps/revoke-push"'
nrun "" ci 5 --agent codex --rerun 200
check "ci --rerun: push permission lost after the first read is read again right before the rerun, which is refused, nothing sent" '[ "$rc" != 0 ] && grep -q "GitHub reports the publish token cannot push to invented-owner/invented-repo" "$tmp/out" && [ "$(grep -c "^publish GET $api\$" "$ps/auth-by")" = 2 ] && no_writes && no_token'
gstart :
prun "" ci 5 --agent codex
check "ci: run from outside the checkouts folder (3c), it is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
gstart :
nrun "" ci 5 --agent ../codex
check "ci: an invalid agent name is refused, nothing read" 'grefused 1 "../codex is not a valid agent name" && untouched'
for a in "" "five --agent codex" "05 --agent codex" "5" "5 --agent" "5 --agent codex --agent codex" "5 --agent codex --rerun" "5 --agent codex --rerun x" \
  "5 --agent codex --rerun 200 --rerun 200" "5 --agent codex --require-ci --require-ci" "5 --agent codex --dry-run" "5 6 --agent codex" \
  "--agent codex --rerun 200"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" ci $a
  check "usage: ci ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git ci <number> --agent <name> \[--rerun <job id>\] \[--require-ci\] (from inside the repository)" "$tmp/out" && untouched'
done

# build-record: mentat build-record on pull request 5, naming who built its commits.
record() { printf '## Build record of %s\n\n<details><summary>Built by %s (1 commits)</summary>\n\n- Built by: %s\n- Range: trunk..%s (from the base of the pull request)\n- Commits (1):\n  - %s\n\n</details>\n' "$head" "$1" "$1" "$head" "$head"; }
gstart 'rm -f "$ps/mktemp.log"; : >"$ps/log-mktemp"'
nrun "" build-record 5 --agent codex --head "$head" codex
rm -f "$ps/log-mktemp"
check "build-record: posts the record naming the agent that built the commits since the base, in a new Mentat comment, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "posted the build record of $head on #5 (1 commits, built by codex): https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11" ] && wrote POST issues/5/comments "(.body | startswith(\"## Mentat review\n\")) and (.body | test(\"\n<!-- mentat entry 1 [0-9T:-]+Z -->\n\")) and (.body | contains($(printf -- "-->\n%s" "$(record codex)" | jq -Rs .)))"'
check "build-record: every temporary file, the record's body included, is made in the gate's own folder in the git directory" '[ -s "$ps/mktemp.log" ] && ! grep -qvF " $common/" <(sed "s/^/ /" "$ps/mktemp.log")'
check "build-record: the push permission checks (first, and again right before the post), the account that posts and the post alone take the publisher token, every other read the read-only token" 'wrote_only "publish GET $api
publish GET https://api.github.com/user
publish GET $api
publish POST $api/issues/5/comments"'
check "build-record: the tokens are in no argument, environment, output or file in the git directory, nothing left there" 'no_token && no_temp && [ ! -e "$common/mentat-comment-5.lock" ]'
# A record with the model and effort, on a pull request with this account's Mentat comment:
# the comment is edited in place, with the publisher token, under the lock in the git directory.
mentat5='jq -n --arg b "## Mentat review

<!-- mentat entry 1 -->
## Local Claude review of $parent: clean, spec fingerprint none
" "[{id: 42, user: {login: \"invented-publisher\"}, body: \$b}]" >"$ps/comments5"'
# patched_only: the one write sent is the edit of comment 42 (GraphQL reads are POSTs).
patched_only() { [ "$(grep -v '^GET ' "$ps/requests" | grep -vx 'POST https://api.github.com/graphql')" = "PATCH $api/issues/comments/42" ]; }
gstart "$mentat5"
nrun "" build-record 5 --agent codex --head "$head" --model invented-model-1.5 --effort xhigh codex
check "build-record: with --model and --effort, edits this account's Mentat comment with the record numbered 2, its model and effort in the table and the record" '[ "$rc" = 0 ] && grep -q "issuecomment-42$" "$tmp/stdout" && patched_only &&
  wrote PATCH issues/comments/42 "(.body | contains(\"| codex | invented-model-1.5 | xhigh |\n\")) and (.body | test(\"\n<!-- mentat entry 2 [0-9T:-]+Z -->\n## Build record of $head\n\")) and (.body | contains(\"- Built by: codex\n- Model: invented-model-1.5\n- Effort: xhigh\n\"))" &&
  no_token && no_temp && [ ! -e "$common/mentat-comment-5.lock" ]'
gstart "$mentat5"
nrun "" build-record 5 --agent codex --head "$head" --model us.anthropic.claude-sonnet-4-6:0/v@1 --effort minimal codex
check "build-record: a model id with :, / and @ and an effort of any short lowercase word are passed on and recorded" '[ "$rc" = 0 ] && patched_only &&
  wrote PATCH issues/comments/42 "(.body | contains(\"- Model: us.anthropic.claude-sonnet-4-6:0/v@1\n- Effort: minimal\n\"))"'
gstart "$mentat5"' && mkdir "$common/mentat-comment-5.lock" && touch -t 202601010000 "$common/mentat-comment-5.lock"'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: a lock left in the git directory by a write that ended long ago is taken over" '[ "$rc" = 0 ] && patched_only && [ ! -e "$common/mentat-comment-5.lock" ]'
gstart 'rm "$ps/private"'
nrun "" build-record 5 --agent codex --head "$head" codex stubprivateword
check "build-record: a private word in the record, for a public repository, is refused by the public-text check, nothing posted" '[ "$rc" = 1 ] && grep -q "the body for a public repository holds a configured private name" "$tmp/out" && grep -q "^mentat: could not post the build record on #5" "$tmp/out" && no_writes && no_token'
gstart :
nrun "" build-record 5 --agent codex --head "$parent" codex
check "build-record: a head that is not pull request 5's exits 3, nothing posted" 'grefused 3 "the head of #5 is $head, not $parent"'
gstart 'pull5 closed false feat/x invented-owner/invented-repo invented-agent'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: a pull request that is not open is refused, nothing posted" 'grefused 1 "pull request #5 is not open (its state is closed)"'
gstart 'pull5 open false feat/x someone-else/invented-repo invented-agent'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: a pull request from another repository's branch is refused, nothing posted" 'grefused 1 "pull request #5.s head is not a branch of invented-owner/invented-repo"'
gstart 'mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: a pull request whose branch another agent owns is refused, nothing posted" 'grefused 1 "feat/x belongs to the agent antigravity"'
gstart ': >"$ps/no-push"'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: a repository github.com reports the publisher token cannot push to is refused, nothing posted" 'grefused 1 "can push to invented-owner/invented-repo" && nothing_sent'
# Push permission is read again right before the post: lost after the first read, the post is
# refused, nothing posted.
gstart ': >"$ps/revoke-push"'
nrun "" build-record 5 --agent codex --head "$head" codex
check "build-record: push permission lost after the first read is read again right before the post, which is refused, nothing posted" '[ "$rc" = 1 ] && grep -q "GitHub reports the publish token cannot push to invented-owner/invented-repo" "$tmp/out" && [ "$(grep -c "^publish GET $api\$" "$ps/auth-by")" = 2 ] && no_writes && no_token'
gstart :
prun "" build-record 5 --agent codex --head "$head" codex
check "build-record: run from outside the checkouts folder (3c), it is refused, nothing posted" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
gstart :
for a in "" "5 --agent codex codex" "5 --agent codex --head abc codex" "5 --agent codex --head $head" "5 --agent codex --head $head Codex" \
  "--agent codex --head $head codex" "5 --head $head codex" "5 --agent codex --head $head --head $head codex" "5 --agent codex --head $head codex --dry-run" \
  "5 --agent codex --head $head --model codex" "5 --agent codex --head $head --model a;b codex" "5 --agent codex --head $head --model ../x/\$y codex" \
  "5 --agent codex --head $head --model a --model a codex" "5 --agent codex --head $head --effort codex" "5 --agent codex --head $head --effort Huge codex" \
  "5 --agent codex --head $head --model a|b codex" "5 --agent codex --head $head --model a\`b codex" "5 --agent codex --head $head --model a&b codex" \
  "5 --agent codex --head $head --effort abcdefghijklmnopq codex" "5 --agent codex --head $head --effort low;x codex" \
  "5 --agent codex --head $head --effort low --effort low codex" "5 --agent codex --head $head codex --model"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" build-record $a
  check "usage: build-record ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -qF "mentat-git build-record <number> --agent <name> --head <commit> [--model <id>] [--effort <level>] <name>... (from inside the repository)" "$tmp/out" && grep -q "^mentat-git: usage: " "$tmp/out" && untouched'
done

# wait-merge: mentat wait-merge, reads only, ending at its bound.
gstart 'gql_pr MERGED invented-maintainer'
nrun "" wait-merge 5 --agent codex
check "wait-merge: a merged pull request ends the wait, naming who merged it, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "#5 merged by invented-maintainer" ] && reads_only && no_writes && no_token && no_temp'
gstart 'gql_pr CLOSED'
nrun "" wait-merge 5 --agent codex
check "wait-merge: a closed pull request ends the wait, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "#5 closed" ] && reads_only && no_token'
gstart :
wrun wait-merge 5 --agent codex
check "wait-merge: still open at its bound, it exits 3, saying so" '[ "$rc" = 3 ] && grep -q "^mentat: no pull request merged or closed within 0 seconds; still open: #5" "$tmp/out" && reads_only && no_writes && no_token && no_temp'
# A stalled read: each request through the gate's tokens gives up at the transport's time limit
# (here 2 seconds), so the wait still reaches its bound.
gstart ': >"$ps/stall"'
t0=$(date +%s)
(cd "$wt" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
  '. "$1/lib/mentat-git.sh" && mg_wait_max=0 && gh_max_time=2 && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$root" "$home" wait-merge 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$? t1=$(date +%s)
check "wait-merge: a stalled read gives up at the transport's time limit, and the wait reaches its bound" '[ "$rc" = 3 ] && [ $((t1 - t0)) -lt 15 ] && grep -q -- "--max-time 2 " "$ps/curl.args" && grep -q "^mentat: no pull request merged or closed within 0 seconds" "$tmp/out" && no_token && no_temp'
gstart :
prun "" wait-merge 5 --agent codex
check "wait-merge: run from outside the checkouts folder (3c), it is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
for a in "" "--agent codex" "05 --agent codex" "5" "5 --agent codex --agent codex" "5 x --agent codex" "5 --agent codex --rerun 1"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" wait-merge $a
  check "usage: wait-merge ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git wait-merge <number>\.\.\. --agent <name> (from inside the repository)" "$tmp/out" && untouched'
done
# A checkout's name can hold any character, and the paths of the temporary files are
# in it: a name that would end a quoted string in a trap runs nothing (wait-merge's reply, the
# token backend's folder), and the steps work there, through the entry.
qname="$tmp/r/a'\$(:>pwned)'b"
qmade='git init -q -b main "$qname" && git -C "$qname" config remote.origin.url "$url" && git -C "$qname" commit -q --allow-empty -m first'
gstart 'gql_pr MERGED invented-maintainer'
eval "$qmade" || exit 1
erun "$qname" wait-merge 5 --agent codex
check "through the entry, wait-merge in a checkout whose name holds a quote and a command works and runs nothing from the name" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "#5 merged by invented-maintainer" ] && [ -z "$(find "$base" -name pwned)" ] && [ -z "$(cd "$qname/.git" && find . -maxdepth 1 -name "mentat-git.*")" ]'
start :
eval "$qmade" || exit 1
printf 'Invented comment.\n' >"$tmp/stdin"
(cd "$qname" && exec "$base/entry/bin/mentat-git" pr comment 5 --agent codex) <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "through the entry, a comment from a checkout whose name holds a quote and a command is posted and runs nothing from the name" '[ "$rc" = 0 ] && wrote POST issues/5/comments ".body == \"Invented comment.\n\"" && [ -z "$(find "$base" -name pwned)" ] && [ -z "$(cd "$qname/.git" && find . -maxdepth 1 -name "mentat-git.*")" ]'

# pr view and issue view: the planning reads, before any worktree exists, so from the main
# checkout too.
gstart :
from=$repo
prun "" pr view 5 --agent codex --json state,headRefOid
from=""
check "pr view: from the main checkout, prints the fields asked for of pull request 5, exit 0" '[ "$rc" = 0 ] && [ "$(jq -c . "$tmp/stdout")" = "{\"state\":\"OPEN\",\"headRefOid\":\"$head\"}" ] && reads_only && no_writes && no_token && no_temp'
gstart :
nrun "" pr view https://github.com/Invented-Owner/Invented-Repo/pull/5 --agent codex --json state
check "pr view: by the repository's own pull request URL, in any case" '[ "$rc" = 0 ] && [ "$(jq -c . "$tmp/stdout")" = "{\"state\":\"OPEN\"}" ] && reads_only'
gstart :
nrun "" issue view 9 --agent codex --json title,body
check "issue view: prints the fields asked for of issue 9, exit 0" '[ "$rc" = 0 ] && [ "$(jq -c . "$tmp/stdout")" = "{\"title\":\"Invented issue\",\"body\":\"Invented spec.\"}" ] && reads_only && no_token && no_temp'
gstart :
nrun "" issue view https://github.com/invented-owner/invented-repo/issues/9 --agent codex --json state
check "issue view: by the repository's own issue URL" '[ "$rc" = 0 ] && [ "$(jq -c . "$tmp/stdout")" = "{\"state\":\"OPEN\"}" ]'
gstart :
nrun "" pr view https://github.com/invented-owner/other-repo/pull/5 --agent codex --json state
check "pr view: another repository's pull request is refused, nothing read" 'grefused 1 "https://github.com/invented-owner/other-repo/pull/5 is not a pull request of invented-owner/invented-repo" && untouched'
gstart :
nrun "" issue view https://github.com/someone-else/invented-repo/issues/9 --agent codex --json state
check "issue view: another repository's issue is refused, nothing read" 'grefused 1 "is not an issue of invented-owner/invented-repo" && untouched'
gstart :
nrun "" pr view https://github.com/invented-owner/invented-repo/issues/9 --agent codex --json state
check "pr view: an issue's URL is refused, nothing read" 'grefused 1 "is not a pull request of invented-owner/invented-repo" && untouched'
gstart :
prun "" issue view 9 --agent codex --json title
check "issue view: run from outside the checkouts folder (3c), it is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
gstart 'cfset "$tmp/other"'
nrun "" pr view 5 --agent codex --json state
check "pr view: a repository outside the checkouts folder (3c) is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
gstart :
for a in "pr view 5 --agent codex" "pr view 5 --json state" "pr view 5 --agent codex --json state --jq .state" "pr view 5 --agent codex --json state;x" \
  "pr view 05 --agent codex --json state" "pr view --agent codex --json state" "pr view 5 --agent codex --json state --json state" "issue view 9 --json title" \
  "issue create --agent codex --title t" "issue view 9 --agent codex --json"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" $a
  check "usage: $a prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git pr view|issue view <number or URL> --agent <name> --json <fields> (from inside the repository)" "$tmp/out" && untouched'
done

# status: mentat status, reading the posting account's login with the publisher token and all
# else with the read-only token; the reviewers' switch from origin's default branch as last
# fetched, with no fetch of its own.
gstart :
nrun "" status 5 --agent codex
check "status: prints pull request 5's review state and build line, as mentat status does, exit 0" '[ "$rc" = 0 ] && [ "$(sed -n 1p "$tmp/stdout")" = "head ${head:0:7}, reviewed heads 0 of 3, head reviewed: no (no review yet), outside: none, ci: passed, owner review: requested, calls section: present" ] && [ "$(sed -n 2p "$tmp/stdout")" = "built: no build records; not covered: ${head:0:7}" ]'
check "status: only the posting account's login takes the publisher token; nothing is written or fetched" 'wrote_only "publish GET https://api.github.com/user" && no_writes && ! grep -qE "(^| )(fetch|ls-remote)( |\$)" "$ps/argv" 2>/dev/null && no_token && no_temp'
gstart 'rm "$ps/item"'
nrun "" status 5 --agent codex
check "status: with no publisher token to tell the posting account, it is refused, nothing read" 'grefused 1 "no token could be read from the Keychain item of service mentat-publish-github" && [ ! -e "$ps/requests" ]'
gstart :
prun "" status 5 --agent codex
check "status: run from outside the checkouts folder (3c), it is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
for a in "" "5" "05 --agent codex" "5 6 --agent codex" "5 --agent codex --request $tmp/stdin" "5 --agent codex --request --request" "--agent codex"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" status $a
  check "usage: status ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git status <number> --agent <name> \[--request\] (from inside the repository, the spec on standard input with --request)" "$tmp/out" && untouched'
done
# status reads the account's settings file as review does: a fault in it refuses before
# github.com is read.
gstart 'printf "[\"invented\"]\n" >"$home/.config/mentat/config.json"'
nrun "" status 5 --agent codex
check "status: a settings file that is not one JSON object is refused before anything is read" 'grefused 1 "~/.config/mentat/config.json is not one JSON object" && [ ! -e "$ps/requests" ]'
# status: the outside reviewers the account's settings file lists, narrowed by the default
# branch's .claude/settings.json as github.com has it now, read with the read-only token, not
# from the last fetch (whose copy has no such file, so keeps the whole list): with Codex listed,
# Claude's own review of a head no build record covers does not count.
reviewers_on='printf "%s\n" "{\"MENTAT_REVIEWERS\": [\"codex\"]}" >"$home/.config/mentat/config.json"'
claude_review='jq -n --arg b "## Local Claude review of $head: clean, spec fingerprint none" "[{user: {login: \"invented-publisher\"}, body: \$b}]" >"$ps/comments5"'
gstart "$claude_review"
nrun "" status 5 --agent codex
check "status: situation c through mentat-git: with a settings file naming only the checkouts folder, none listed, Claude's own review of the head counts" '[ "$rc" = 0 ] && grep -q "^head ${head:0:7}, reviewed heads 1 of 3, head reviewed: yes," "$tmp/stdout" && grep -qx "read GET $api/contents/.claude/settings.json?ref=trunk" "$ps/auth-by"'
gstart "$claude_review; $reviewers_on"'; printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"off\"}}" >"$ps/settings"'
nrun "" status 5 --agent codex
check "status: situation h through mentat-git: off committed on github.com since the last fetch: Claude's own review of the head counts" '[ "$rc" = 0 ] && grep -q "^head ${head:0:7}, reviewed heads 1 of 3, head reviewed: yes," "$tmp/stdout"'
gstart "$claude_review; $reviewers_on"
nrun "" status 5 --agent codex
check "status: Codex listed in the account's settings file and no settings file on github.com: Claude's own review of the head does not count, read with the read-only token" '[ "$rc" = 0 ] && grep -q "^head ${head:0:7}, reviewed heads 0 of 3, head reviewed: no" "$tmp/stdout" && grep -qx "read GET $api/contents/.claude/settings.json?ref=trunk" "$ps/auth-by" && wrote_only "publish GET https://api.github.com/user" && no_writes'
# A build record says Claude built the head: with reviewers off Claude reviews its own build and
# counts; with the setting unknown (a file on github.com that is not JSON), it does not.
claude_built='jq -n --arg b "## Local Claude review of $head: clean, spec fingerprint none" --arg r "## Build record of $head

- Built by: claude
- Range: trunk..$head (from the base of the pull request)
- Commits (1):
  - $head" "[{user: {login: \"invented-publisher\"}, body: \$r}, {user: {login: \"invented-publisher\"}, body: \$b}]" >"$ps/comments5"'
gstart "$claude_built"
nrun "" status 5 --agent codex
check "status: none listed, Claude's review of a head it built counts" '[ "$rc" = 0 ] && grep -q "^head ${head:0:7}, reviewed heads 1 of 3, head reviewed: yes," "$tmp/stdout"'
gstart "$claude_built"'; printf "not json\n" >"$ps/settings"'
nrun "" status 5 --agent codex
check "status: a settings file on github.com that is not JSON reads unknown, so Claude's review of a head it built does not count" '[ "$rc" = 0 ] && grep -q "^head ${head:0:7}, reviewed heads 0 of 3, head reviewed: no" "$tmp/stdout"'
# status --request: the spec on standard input, as mentat status --request reads its file, against
# the head's Local Claude review of fingerprint $spec_fp (the spec "Invented spec.").
spec_fp=$(printf 'Invented spec.' | shasum -a 256 | cut -c1-12)
other_fp=$(printf 'Another spec.' | shasum -a 256 | cut -c1-12)
spec_review='jq -n --arg b "## Local Claude review of $head: clean, spec fingerprint $spec_fp" "[{user: {login: \"invented-publisher\"}, body: \$b}]" >"$ps/comments5"'
gstart "$spec_review"
nrun $'Invented spec.\n' status 5 --agent codex --request
check "status --request: the spec on standard input matching the head's review prints spec: matches, as mentat status --request does" '[ "$rc" = 0 ] && [ "$(sed -n 1p "$tmp/stdout")" = "head ${head:0:7}, reviewed heads 1 of 3, head reviewed: yes, outside: none, ci: passed, spec: matches, owner review: requested, calls section: present" ] && wrote_only "publish GET https://api.github.com/user" && no_writes && no_token && no_temp'
gstart "$spec_review"
nrun $'Another spec.\n' status --request 5 --agent codex
check "status --request: a spec that is not the reviewed one prints spec: differs with both fingerprints, the options in any order" '[ "$rc" = 0 ] && grep -qF ", spec: differs (last review $spec_fp, file $other_fp)," "$tmp/stdout"'
gstart "$spec_review"
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" status 5 --agent codex --request
check "status --request: a spec over 65536 bytes is refused before anything is read" 'grefused 1 "the spec on standard input is longer than 65536 bytes; nothing changed" && [ ! -e "$ps/requests" ]'
gstart "$spec_review"
nrun $' \n\n' status 5 --agent codex --request
check "status --request: a blank spec is refused before anything is read" 'grefused 1 "the spec on standard input is missing or blank; nothing changed" && [ ! -e "$ps/requests" ]'

# ready: mentat ready on pull request 5, read as status reads it and tied as build-record ties
# it, its one entry added to the Mentat comment with the publisher token. With none listed,
# Claude's review of the head counts, and with a build record naming Claude it is a same-model review.
gstart "$claude_built"
nrun "" ready 5 --agent codex --head "$head"
check "ready: records the Ready check of the head in a new Mentat comment, its line under the heading, exit 0" '[ "$rc" = 0 ] &&
  [ "$(cat "$tmp/stdout")" = "Ready at ${head:0:7}: same-model review (Claude reviewed its own build): https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11" ] &&
  wrote POST issues/5/comments "(.body | startswith(\"## Mentat review\n\nReady at ${head:0:7}: same-model review (Claude reviewed its own build)\n\")) and (.body | test(\"\n<!-- mentat entry 1 [0-9T:-]+Z -->\n## Ready check of $head: same-model, reviewers claude, spec fingerprint none\n\"))"'
check "ready: the push permission checks, the account that posts and the post alone take the publisher token; nothing left in the git directory" 'wrote_only "publish GET $api
publish GET https://api.github.com/user
publish GET $api
publish POST $api/issues/5/comments" && no_token && no_temp && [ ! -e "$common/mentat-comment-5.lock" ]'
check "ready: the head is the last read before the write, after the push permission read" '[ "$(tail -n 3 "$ps/auth-by")" = "publish GET $api
read POST https://api.github.com/graphql
publish POST $api/issues/5/comments" ]'
gstart "${claude_built/clean, spec fingerprint none/clean, spec fingerprint $spec_fp}"
nrun $'Invented spec.\n' ready 5 --request --agent codex --head "$head"
check "ready --request: the spec on standard input matching the head's review is recorded with its fingerprint" '[ "$rc" = 0 ] && wrote POST issues/5/comments "(.body | contains(\"\n## Ready check of $head: same-model, reviewers claude, spec fingerprint $spec_fp\n\"))"'
gstart "$spec_review"
nrun $'Another spec.\n' ready 5 --agent codex --head "$head" --request
check "ready --request: a spec that is not the reviewed one is not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(cat "$tmp/stdout")" = "not ready: the review of ${head:0:7} is not of the agreed request (spec: differs (last review $spec_fp, file $other_fp))" ] && no_writes && no_token && no_temp'
gstart :
nrun "" ready 5 --agent codex --head "$head"
check "ready: an unreviewed head is not ready (exit 2), saying why, nothing written" '[ "$rc" = 2 ] && [ "$(cat "$tmp/stdout")" = "not ready: no finished review by an eligible reviewer covers ${head:0:7} (head reviewed: no (no review yet))" ] && no_writes && no_token && no_temp'
gstart "$claude_built"'; jq ".data.repository.pullRequest.mergeStateStatus = \"DIRTY\"" "$ps/gql-pr" >"$ps/gql-pr.new" && mv "$ps/gql-pr.new" "$ps/gql-pr"'
nrun "" ready 5 --agent codex --head "$head"
check "ready: a pull request GitHub reports as conflicting is not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(cat "$tmp/stdout")" = "not ready: #5 has a merge conflict with its base; update the branch first" ] && no_writes && no_token && no_temp'
gstart "$claude_review"
nrun "" ready 5 --agent codex --head "$parent"
check "ready: a head that is not pull request 5's is not ready (exit 2), nothing written" '[ "$rc" = 2 ] && [ "$(cat "$tmp/stdout")" = "not ready: the head of #5 is $head, not $parent" ] && no_writes && no_token'
gstart "$claude_review; pull5 closed false feat/x invented-owner/invented-repo invented-agent"
nrun "" ready 5 --agent codex --head "$head"
check "ready: a pull request that is not open is refused, nothing written" 'grefused 1 "pull request #5 is not open (its state is closed)"'
gstart "$claude_review"' && mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "" ready 5 --agent codex --head "$head"
check "ready: a pull request whose branch another agent owns is refused, nothing written" 'grefused 1 "feat/x belongs to the agent antigravity"'
gstart "$claude_review"
prun "" ready 5 --agent codex --head "$head"
check "ready: run from outside the checkouts folder (3c), it is refused, nothing read" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched'
for a in "" "5" "5 --agent codex" "5 --head $head" "05 --agent codex --head $head" "5 6 --agent codex --head $head" "5 --agent codex --head ${head:0:7}" \
  "5 --agent codex --head $head --head $head" "5 --agent codex --head $head --request $tmp/stdin" "5 --agent codex --head $head --request --request" "--agent codex --head $head"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" ready $a
  check "usage: ready ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -qF "mentat-git ready <number> --agent <name> --head <commit> [--request] (from inside the repository, the spec on standard input with --request)" "$tmp/out" && untouched'
done


# pr diff: the diff the pr skill reads, with the read-only token.
gstart :
nrun "" pr diff 5 --agent codex
check "pr diff: prints pull request 5's diff, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(cat "$ps/diff5")" ] && reads_only && no_writes && no_token && no_temp'
gstart :
nrun "" pr diff https://github.com/invented-owner/invented-repo/pull/5 --agent codex
check "pr diff: by the repository's own pull request URL" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(cat "$ps/diff5")" ]'
gstart :
nrun "" pr diff https://github.com/invented-owner/other-repo/pull/5 --agent codex
check "pr diff: another repository's pull request is refused, nothing read" 'grefused 1 "is not a pull request of invented-owner/invented-repo" && untouched'
for a in "pr diff 5" "pr diff 5 --agent codex --json state" "pr diff --agent codex" "pr diff 05 --agent codex"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" $a
  check "usage: $a prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git pr diff <number or URL> --agent <name> (from inside the repository)" "$tmp/out" && untouched'
done

# --- review: Claude's local review of pull request 5, through the gate ---
# claude: a stub, put first on PATH as $ps/bin/claude, and another elsewhere for
# MENTAT_CLAUDE_PATH. --version prints a version; else it records which stub ran, its arguments
# (one per line), its environment, the folder it ran in, the symlinks there and the text of the
# committed link, reads the prompt, sleeps $ps/claude-sleep seconds while that file exists, and
# replies with a clean review as --output-format json gives it, naming invented-<the model asked for>.
mkclaude() { # <file> <name>
  cat >"$1" <<EOF
#!/bin/bash
ps=$qps
if [ "\${1:-}" = --version ]; then echo "9.9.9 (Claude Code)"; exit 0; fi
echo $2 >>"\$ps/claude.which"
printf '%s\n' "\$@" >"\$ps/claude.args"
env >"\$ps/claude.env"
pwd -P >"\$ps/claude.pwd"
find . -type l >"\$ps/claude.links"
ls -A >"\$ps/claude.files"
cat link >"\$ps/claude.link" 2>/dev/null
git rev-parse HEAD >"\$ps/claude.head" 2>&1
git rev-parse --is-inside-work-tree >"\$ps/claude.inwt" 2>&1
cat >"\$ps/claude.prompt"
[ ! -f "\$ps/claude-sleep" ] || sleep "\$(cat "\$ps/claude-sleep")"
m=\$(awk 'p { print; exit } \$0 == "--model" { p = 1 }' "\$ps/claude.args")
r=\$(printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN')
jq -n --arg m "invented-\$m" --arg r "\$r" '{type: "result", subtype: "success", is_error: false, result: \$r, permission_denials: [], modelUsage: {(\$m): {}}}'
EOF
  chmod +x "$1"
}
mkclaude "$ps/bin/claude" path
mkdir -p "$base/other tools" && mkclaude "$base/other tools/claude" other
# rstart <setup>: gstart, then one more commit on the worktree's branch, a symlink out of the
# checkout, as pull request 5's head, which github.com has as refs/pull/5/head; pull request 5 as
# the review reads it (open, title, description, no linked issue); a passing check on the new head;
# a settings file in the account home naming only the checkouts folder (cf_keep); then the setup, and the state a refusal must leave.
rstart() {
  gstart :
  rm -f "$ps/claude."* "$ps/claude-sleep"
  ln -s ../outside "$wt/link" && git -C "$wt" add link && git -C "$wt" commit -q -m "add a link" || exit 1
  parent=$head head=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" push -q "$ps/remote.git" "$head:refs/pull/5/head" || exit 1
  printf '%s\n' "$head" >"$ps/head-sha"
  pull5 open false feat/x invented-owner/invented-repo invented-agent
  jq -n --arg h "$head" '{data: {repository: {pullRequest: {state: "OPEN", headRefOid: $h, baseRefName: "trunk", title: "Invented title",
    body: "Invented description.", closingIssuesReferences: {nodes: []}, mergeable: "MERGEABLE"}}}}' >"$ps/gql-pr"
  checks "$head" "$passing"
  jq -n --arg h "$head" --arg p "$parent" --arg b "$(git -C "$repo" rev-parse main)" '[{sha: $p, parents: [{sha: $b}]}, {sha: $h, parents: [{sha: $p}]}]' >"$ps/commits5"
  eval "$1"
  cf_keep
  before=$(pstate)
  remote_before=$(git -C "$ps/remote.git" for-each-ref)
}
# arg <option>: the word after it in the stub's arguments; has_arg <word>: it is one of them.
arg() { awk -v o="$1" 'p { print; exit } $0 == o { p = 1 }' "$ps/claude.args"; }
has_arg() { grep -qxF -- "$1" "$ps/claude.args"; }
# review_posted <text>: the one write (a GraphQL read is a POST too) was a new Mentat comment on
# pull request 5, its first entry starting with the text.
review_posted() {
  [ "$(grep -v '^GET ' "$ps/requests" | grep -vx 'POST https://api.github.com/graphql')" = "POST $api/issues/5/comments" ] &&
    wrote POST issues/5/comments ".body | test(\"^## Mentat review\n\n<!-- mentat entry 1 [0-9T:-]+Z -->\n\") and (sub(\"^## Mentat review\n\n<!-- mentat entry 1 [0-9T:-]+Z -->\n\"; \"\") | startswith($(jq -n --arg t "$1" '$t')))"
}
cache=$common/mentat-git-cache/mentat
# crun <arguments>...: nrun with no grace or wait for CI, so a head with no check counts at once.
crun() {
  (cd "$wt" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && CI_GRACE_SECONDS=0 && CI_TIMEOUT_SECONDS=0 && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$root" "$home" "$@") </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}

rstart :
nrun "" review 5 --agent codex
check "review: posts Claude's clean review of pull request 5's head, exit 0, as mentat review does" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "The local Claude review is clean on $head: https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11" ] && review_posted "## Local Claude review of $head: clean, spec fingerprint none"'
check "review: Claude runs read-only and offline as mentat review runs it, on the default model, claude found on the fixed PATH" '[ "$(cat "$ps/claude.which")" = path ] && has_arg -p && has_arg --safe-mode && has_arg --restricted && [ "$(arg --tools)" = Read,Grep,Glob ] && [ "$(arg --allowedTools)" = Read,Grep,Glob ] && [ "$(arg --permission-mode)" = dontAsk ] && [ "$(arg --model)" = opus ]'
check "review: Claude reads a checkout of the head with no symlink, in a temporary folder in the git directory, the link a plain file" '[ ! -s "$ps/claude.links" ] && [ "$(cat "$ps/claude.link")" = ../outside ] && grep -q "^$common/mentat-git\.[^/]*/" "$ps/claude.pwd" && grep -qF "commit $head" "$ps/claude.prompt"'
check "review: in Claude's checkout, git reads the pull request's head as HEAD in a work tree, and no worktree record is left" '[ "$(cat "$ps/claude.head")" = "$head" ] && [ "$(cat "$ps/claude.inwt")" = true ] && [ "$(git -C "$repo" worktree list --porcelain | grep -c "^worktree ")" = 2 ]'
check "review: Claude runs with the account home for its sign-in and nothing else of the gate or the caller: its temporary folder in the git directory, no git or cache variable" 'grep -qxF "HOME=$home" "$ps/claude.env" && grep -q "^TMPDIR=$common/mentat-git\.[^/]*/" "$ps/claude.env" && ! grep -qE "^(GIT_|XDG_|GITLEAKS_|MENTAT_)" "$ps/claude.env"'
check "review: the head and base are fetched over https with the read-only token, into refs removed after" 'grep " fetch " "$ps/argv" | grep -qF "$url" && [ "$(sort -u "$ps/github-offer")" = token ] && [ -z "$(git -C "$repo" for-each-ref refs/mentat)" ]'
check "review: the push permission checks (first, and again right before the post), the account that posts and the post alone take the publisher token, every other read the read-only token" 'wrote_only "publish GET $api
publish GET https://api.github.com/user
publish GET $api
publish POST $api/issues/5/comments"'
check "review: its run is recorded in the gate's own cache folder in the git directory, not a home's" 'grep -q " ok invented-owner/invented-repo#5 " "$cache/reviewer-failures-claude" && [ ! -e "$home/.cache" ]'
check "review: the tokens are in no argument, environment, output or file in the git directory, nothing temporary left" 'no_token && no_temp && ! grep -rqF -e "$tok_ok" -e "$tok_read" "$ps/claude.env" "$ps/claude.args"'

# The exit-8 rule stays: with outside reviewers listed in the account's settings file, a build record naming
# claude for the head's round keeps Claude from reviewing it; nothing runs or is posted.
rstart 'printf "%s\n" "{\"MENTAT_REVIEWERS\": [\"codex\"]}" >"$home/.config/mentat/config.json"
  jq -n --arg r "## Build record of $head

- Built by: claude
- Range: trunk..$head (from the base of the pull request)
- Commits (2):
  - $parent
  - $head" "[{user: {login: \"invented-publisher\"}, body: \$r}]" >"$ps/comments5"'
nrun "" review 5 --agent codex
check "review: a head whose round Claude built exits 8, Claude never run and nothing posted" '[ "$rc" = 8 ] && grep -q "^mentat: not run: claude built" "$tmp/out" && [ ! -e "$ps/claude.args" ] && no_writes && no_token && no_temp'
# The fallback review: where the outside reviewer chosen stopped at its usage quota,
# MENTAT_FALLBACK_REVIEW_MODEL in the account's file alone runs Claude on that model; the caller's
# environment never does.
quota_blocked() { # $1 the settings file's keys after the list, or empty
  printf "%s\n" "{\"MENTAT_REVIEWERS\": [\"codex\"]$1}" >"$home/.config/mentat/config.json"
  jq -n --arg r "## Build record of $head

- Built by: claude
- Model: opus
- Range: trunk..$head (from the base of the pull request)
- Commits (2):
  - $parent
  - $head" --arg o "## Outside review of $head: spec fingerprint none, reviewers codex

- codex: quota (codex exited with status 1)

- Change reviewed: trunk..$head
- Reviewers chosen by: list order
- Merge base: $(git -C "$ps/remote.git" merge-base "$head" trunk)
- Time limit: 1800 seconds" '[{user: {login: "invented-publisher"}, body: $r}, {user: {login: "invented-publisher"}, body: $o}]' >"$ps/comments5"
}
rstart 'quota_blocked ", \"MENTAT_FALLBACK_REVIEW_MODEL\": \"fable\""'
nrun "" review 5 --agent codex
check "review: on a head whose outside reviewer stopped at its quota, the account's MENTAT_FALLBACK_REVIEW_MODEL runs Claude on that model and posts" '[ "$rc" = 0 ] && [ "$(arg --model)" = fable ] && wrote POST issues/5/comments ".body | contains(\"## Local Claude review of $head: clean, spec fingerprint none\n\")"'
rstart 'quota_blocked ""'
(cd "$wt" && exec env MENTAT_FALLBACK_REVIEW_MODEL=fable "$base/entry/bin/mentat-git" review 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "review: through the entry, the caller's MENTAT_FALLBACK_REVIEW_MODEL is ignored: Claude's own build stays not run (exit 8)" '[ "$rc" = 8 ] && grep -q "^mentat: not run: claude built" "$tmp/out" && [ ! -e "$ps/claude.args" ] && no_writes && no_token && no_temp'

# --request: the spec on standard input, fingerprinted as mentat review --request fingerprints its file.
rstart :
nrun $'Invented spec.\n' review 5 --agent codex --request
check "review --request: the spec on standard input is fingerprinted into the posted review and given to Claude" '[ "$rc" = 0 ] && review_posted "## Local Claude review of $head: clean, spec fingerprint $spec_fp" && grep -qF "Invented spec." "$ps/claude.prompt"'
rstart :
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" review 5 --agent codex --request
check "review --request: a spec over 65536 bytes is refused before anything but the push permission is read" 'grefused 1 "the spec on standard input is longer than 65536 bytes; nothing changed" && push_read_only && [ ! -e "$ps/claude.args" ]'
rstart :
nrun $' \n\n' review --request 5 --agent codex
check "review --request: a blank spec is refused before anything but the push permission is read" 'grefused 1 "the spec on standard input is missing or blank; nothing changed" && push_read_only'

# --require-ci: a head where no check ran is not a pass, as with mentat review --require-ci.
rstart 'rm -f "$ps/checks-$head"'
crun review 5 --agent codex
check "review: with no CI check on the head, Claude reviews it" '[ "$rc" = 0 ] && grep -qxF "No CI checks ran on $head" "$tmp/stdout" && [ -e "$ps/claude.args" ]'
rstart 'rm -f "$ps/checks-$head"'
crun review 5 --agent codex --require-ci
check "review --require-ci: with no CI check on the head, it exits 4, Claude never run and nothing posted" '[ "$rc" = 4 ] && [ ! -e "$ps/claude.args" ] && no_writes && no_token'

# The issues the pull request closes: one in the checked repository, named in any case, is
# read and given to Claude; one in another repository, which the description names, is not
# read, and the review is refused.
# closes <owner> <name>: pull request 5 closes issue 9 of that repository; issue 9 as GitHub has it.
closes() {
  jq --arg o "$1" --arg r "$2" '.data.repository.pullRequest.closingIssuesReferences.nodes = [{id: "I_9", number: 9,
    url: "https://github.com/\($o)/\($r)/issues/9", repository: {id: "R_9", name: $r, owner: {id: "O_9", login: $o}}}]' "$ps/gql-pr" >"$ps/gql-pr.new" &&
    mv "$ps/gql-pr.new" "$ps/gql-pr" &&
    printf '%s\n' '{"data": {"repository": {"issue": {"title": "Invented issue", "body": "Invented spec.", "state": "OPEN"}}}}' >"$ps/gql-issue"
}
rstart 'closes Invented-Owner invented-repo'
nrun "" review 5 --agent codex
check "review: an issue of the checked repository the pull request closes is read and given to Claude" '[ "$rc" = 0 ] && grep -qF "Issue Invented-Owner/invented-repo#9: Invented issue" "$ps/claude.prompt" && grep -qF "Invented spec." "$ps/claude.prompt"'
rstart 'closes someone-else other-repo'
nrun "" review 5 --agent codex
check "review: an issue of another repository the pull request closes is not read, the review refused, Claude never run and nothing posted" '[ "$rc" = 1 ] && grep -qxF "mentat: someone-else/other-repo is not invented-owner/invented-repo, the one repository mentat-git reaches here; nothing sent" "$tmp/out" && grep -qxF "mentat: not reviewed: could not read issue someone-else/other-repo#9, which #5 closes" "$tmp/out" && ! grep -qi someone-else "$ps/writes" "$ps/requests" && [ ! -e "$ps/claude.args" ] && no_writes && no_token && no_temp'

# Refusals: the repository one the publisher token cannot push to, the folder outside the checkouts folder, a
# pull request on a branch another agent owns, and usage errors.
rstart ': >"$ps/no-push"'
nrun "" review 5 --agent codex
check "review: a repository github.com reports the publisher token cannot push to is refused, nothing run or posted" 'grefused 1 "can push to invented-owner/invented-repo" && nothing_sent && [ ! -e "$ps/claude.args" ]'
rstart :
prun "" review 5 --agent codex
check "review: run from outside the checkouts folder (3c), it is refused, nothing read or run" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched && [ ! -e "$ps/claude.args" ]'
rstart 'mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "" review 5 --agent codex
check "review: a pull request whose branch another agent owns is refused, nothing fetched, run or posted" 'grefused 1 "feat/x belongs to the agent antigravity" && [ ! -e "$ps/claude.args" ] && ! grep -q " fetch " "$ps/argv"'
rstart :
for a in "" "5" "--agent codex" "05 --agent codex" "5 6 --agent codex" "5 --agent codex --agent codex" "5 --agent codex --outside --outside" \
  "--outside --agent codex" "--outside 5" "--outside 05 --agent codex" "5 --agent codex --outside --request $tmp/stdin" \
  "5 --agent codex --request $tmp/stdin" "5 --agent codex --request --request" "5 --agent codex --require-ci --require-ci" "5 --agent" \
  "5 --agent codex --all" "5 --agent codex --outside --all --all" "5 --agent codex --outside --all=yes" "5 --agent codex --outside --all codex" \
  "5 --agent codex --outside --invented-flag"; do
  # shellcheck disable=SC2086 # Each case is its words.
  nrun "" review $a
  check "usage: review ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git review \[--outside \[--all\]\] <number> --agent <name> \[--request\] \[--require-ci\] (from inside the repository, the spec on standard input with --request)" "$tmp/out" && untouched'
done

# The settings, from ~/.config/mentat/config.json in the account's own home alone, read as data
# by the loader mentat shares: the review model, the time limit and the claude to run.
settings=$home/.config/mentat/config.json
rstart 'jq -n --arg p "$base/other tools/claude" "{MENTAT_REVIEW_MODEL: \"sonnet\", MENTAT_CLAUDE_PATH: \$p}" >"$settings"'
nrun "" review 5 --agent codex
check "review settings: the model and the claude to run come from the account's settings file" '[ "$rc" = 0 ] && [ "$(cat "$ps/claude.which")" = other ] && [ "$(arg --model)" = sonnet ] && wrote POST issues/5/comments ".body | contains(\"- Model: invented-sonnet\n\")"'
rstart 'printf "{\"MENTAT_REVIEW_TIMEOUT_SECONDS\": 1}\n" >"$settings"; echo 4 >"$ps/claude-sleep"'
nrun "" review 5 --agent codex
check "review settings: the time limit comes from the file, a run past it not reviewed and recorded as a failure in the gate's cache" '[ "$rc" = 1 ] && grep -q "^mentat: not reviewed: Claude did not finish within 1 seconds" "$tmp/out" && grep -q " fail invented-owner/invented-repo#5 " "$cache/reviewer-failures-claude" && no_writes && no_token && no_temp'
# A failure names where the model is set.
rstart 'printf "#!/bin/sh\nexit 3\n" >"$base/other tools/failing"; chmod +x "$base/other tools/failing"; jq -n --arg p "$base/other tools/failing" "{MENTAT_REVIEW_MODEL: \"sonnet\", MENTAT_CLAUDE_PATH: \$p}" >"$settings"'
nrun "" review 5 --agent codex
check "review settings: a failed Claude run names the setting in the account's file" '[ "$rc" = 1 ] && grep -qF "claude exited with status 3; the review model is set with MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json (now sonnet)" "$tmp/out" && no_writes'
# An old ~/.config/mentat/reviewer-settings is not read: one the old loader refused, beside a
# settings file naming only the checkouts folder, leaves every default.
rstart 'printf "MENTAT_REVIEW_MODEL=--invented\nnot a setting\n" >"$home/.config/mentat/reviewer-settings"'
nrun "" review 5 --agent codex
check "review settings: an old reviewer-settings file is not read, and a settings file naming only the checkouts folder leaves every default" '[ "$rc" = 0 ] && [ "$(cat "$ps/claude.which")" = path ] && [ "$(arg --model)" = opus ]'
# Refusals: before anything but the push permission is read from github.com, nothing run.
# A fault in the whole file (scase_early set) is refused earlier still, before anything is read
# from github.com: the checkouts folder, read first, may be set there.
scase_early=""
scase() { # <file setup> <what> <message>
  local why=$3
  rstart "$1"
  nrun "" review 5 --agent codex
  if [ -n "$scase_early" ]; then
    check "review settings: $2 is refused before anything is read from github.com" 'grefused 1 "$why" && [ ! -e "$ps/requests" ] && [ ! -e "$ps/claude.args" ]'
  else
    check "review settings: $2 is refused before anything but the push permission is read" 'grefused 1 "$why" && push_read_only && [ ! -e "$ps/claude.args" ]'
  fi
}
# fcase <file text> <what> <message>: as scase, for a fault in the file, which mentat, reading the
# same file as its home's, refuses with the same reason; neither names a value (each invented
# value holds invented-secret).
fcase() {
  local gate_why mentat_why
  scase "printf '%s' $(printf '%q' "$1") >\"\$settings\"" "$2" "$3"
  (cd "$wt" && exec env -i PATH="$run_path" HOME="$home" "$root/bin/mentat" review 5) </dev/null >"$tmp/mentat.out" 2>&1
  gate_why=$(sed -n 's/^mentat-git: \(.*\); [^;]*$/\1/p' "$tmp/out") mentat_why=$(sed -n 's/^mentat: \(.*\); no reviewer ran$/\1/p' "$tmp/mentat.out")
  check "review settings: $2 is refused by mentat too, with the same reason, and neither names a value" '[ -n "$gate_why" ] && [ "$gate_why" = "$mentat_why" ] && ! grep -q invented-secret "$tmp/out" "$tmp/mentat.out"'
}
scase_early=yes
fcase $'{"MENTAT_REVIEW_MODEL": "invented-secret",\n "MENTAT_CODEX_MODEL": tru}' "text that is not JSON" "config.json is not valid JSON (at line 2, column 27)"
fcase '["invented-secret"]' "an array" "config.json is not one JSON object"
# A key set twice may set the private word list, which mentat-git reads first.
fcase '{"MENTAT_REVIEW_MODEL": "opus", "MENTAT_REVIEW_MODEL": "invented-secret"}' "a key set twice" "config.json sets MENTAT_REVIEW_MODEL twice"
fcase '{"MENTAT_CODEX_MODEL": "a", "MENTAT_CODEX_MODEL": "invented-secret"}' "an outside reviewer's key set twice" "config.json sets MENTAT_CODEX_MODEL twice"
scase_early=""
fcase '{"MENTAT_REVIEW_MODELS": "invented-secret"}' "an unknown key" "config.json holds MENTAT_REVIEW_MODELS, which is not a Mentat setting"
fcase '{"MENTAT_REVIEW_TIMEOUT_SECONDS": ""}' "an empty time limit" "MENTAT_REVIEW_TIMEOUT_SECONDS in ~/.config/mentat/config.json must be a whole number of 1 or more"
fcase '{"MENTAT_REVIEW_TIMEOUT_SECONDS": 0}' "a time limit of 0" "MENTAT_REVIEW_TIMEOUT_SECONDS in ~/.config/mentat/config.json must be a whole number of 1 or more"
fcase '{"MENTAT_REVIEW_MODEL": "--invented-secret"}' "a model that is an option" "MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json is not a model name"
fcase '{"MENTAT_FALLBACK_REVIEW_MODEL": "--invented-secret"}' "a fallback model that is an option" "MENTAT_FALLBACK_REVIEW_MODEL in ~/.config/mentat/config.json is not a model name"
fcase '{"MENTAT_CLAUDE_PATH": "invented-secret"}' "a relative claude path" "MENTAT_CLAUDE_PATH in ~/.config/mentat/config.json is not an absolute path"
fcase '{"MENTAT_CLAUDE_PATH": "/invented-secret\u001b"}' "a claude path holding a control character" "MENTAT_CLAUDE_PATH in ~/.config/mentat/config.json holds a control character"
fcase '{"MENTAT_CODEX_MODELS": "invented-secret"}' "a key no setting has" "config.json holds MENTAT_CODEX_MODELS, which is not a Mentat setting"
fcase '{"MENTAT_REVIEWERS": "invented-secret"}' "a reviewer list that is a string" "MENTAT_REVIEWERS in ~/.config/mentat/config.json is not an array of names (each lowercase letters, digits and hyphens)"
fcase '{"MENTAT_REVIEWERS": ["Invented-Secret"]}' "a reviewer list holding a name with a capital letter" "MENTAT_REVIEWERS in ~/.config/mentat/config.json is not an array of names (each lowercase letters, digits and hyphens)"
fcase '{"MENTAT_REVIEWER_WREN_COMMAND": "invented-secret"}' "a relative reviewer command" "MENTAT_REVIEWER_WREN_COMMAND in ~/.config/mentat/config.json is not an absolute path"
fcase '{"MENTAT_REVIEWER_wren_COMMAND": "/invented-secret"}' "a command key with lowercase letters" "config.json holds MENTAT_REVIEWER_wren_COMMAND, which is not a Mentat setting"
fcase '{"MENTAT_CODEX_MODEL": ["invented-secret"]}' "an outside reviewer's model that is a list" "MENTAT_CODEX_MODEL in ~/.config/mentat/config.json is not a model name"
fcase '{"MENTAT_ANTIGRAVITY_RUNNER": "/invented-secret"}' "an outside reviewer's key the reviewers module once named" "config.json holds MENTAT_ANTIGRAVITY_RUNNER, which is not a Mentat setting"
# The outside reviewers' key is taken beside the local review's in the one file; the local
# review uses its own.
rstart 'printf "{\"MENTAT_CODEX_MODEL\": \"invented-model\", \"MENTAT_REVIEW_MODEL\": \"sonnet\"}\n" >"$settings"'
nrun "" review 5 --agent codex
check "review settings: the outside reviewer's key is taken beside the local review's" '[ "$rc" = 0 ] && [ "$(arg --model)" = sonnet ]'
# The drafts folder planning uses (mentat spec check) shares the file, and the review takes it.
rstart 'printf "{\"drafts_dir\": \"/invented/drafts\", \"MENTAT_REVIEW_MODEL\": \"sonnet\"}\n" >"$settings"'
nrun "" review 5 --agent codex
check "review settings: a drafts_dir beside the review's settings is taken" '[ "$rc" = 0 ] && [ "$(arg --model)" = sonnet ]'
# The checkouts folder, the word list and the kept-branches switch share the file too: the
# review takes them, and refuses one with a value of the wrong type.
rstart 'jq -n --arg f "$tmp/r" "{MENTAT_CHECKOUTS_FOLDER: \$f, MENTAT_PRIVATE_WORDS: [\"StubPrivateWord\"], MENTAT_WARN_KEPT_BRANCHES: true, MENTAT_REVIEW_MODEL: \"sonnet\"}" >"$settings"'
nrun "" review 5 --agent codex
check "review settings: MENTAT_CHECKOUTS_FOLDER, MENTAT_PRIVATE_WORDS and MENTAT_WARN_KEPT_BRANCHES beside the review's settings are taken" '[ "$rc" = 0 ] && [ "$(arg --model)" = sonnet ]'
# The word list is read first, as review's own posting needs it.
scase_early=yes
fcase '{"MENTAT_PRIVATE_WORDS": "invented-secret"}' "a word list that is a string" "MENTAT_PRIVATE_WORDS in ~/.config/mentat/config.json is not an array of strings (none holding a control character but a tab)"
scase_early=""
fcase '{"MENTAT_WARN_KEPT_BRANCHES": "invented-secret"}' "a kept-branches switch that is a string" "MENTAT_WARN_KEPT_BRANCHES in ~/.config/mentat/config.json is not true or false"
scase 'jq -n --arg p "$base/other tools/none" "{MENTAT_CLAUDE_PATH: \$p}" >"$settings"' "a claude path that is no runnable file" "MENTAT_CLAUDE_PATH in ~/.config/mentat/config.json is not a runnable file"
check "review settings: a claude path that is no runnable file is named by its key, not its value" '! grep -q "other tools" "$tmp/out"'
scase_early=yes
scase 'printf "{}\n" >"$base/elsewhere" && rm "$settings" && ln -s "$base/elsewhere" "$settings"' "a file that is a symlink" "config.json is a symlink"
scase 'rm "$settings" && mkdir "$settings"' "a folder" "config.json is unreadable"
scase_early=""
rm -f "$base/elsewhere"
# The caller's environment and the repository's own files never set them: through the entry
# copy with each setting in its environment, a .claude/settings.json in the worktree and on
# github.com naming them, and the account's file setting the model alone.
rstart 'printf "{\"MENTAT_REVIEW_MODEL\": \"from-account\"}\n" >"$settings"
  mkdir -p "$wt/.claude" && printf "%s\n" "{\"env\": {\"MENTAT_REVIEW_MODEL\": \"from-worktree\", \"MENTAT_CLAUDE_PATH\": \"/invented/claude\"}}" >"$wt/.claude/settings.json"
  printf "%s\n" "{\"env\": {\"MENTAT_REVIEW_MODEL\": \"from-repository\", \"MENTAT_REVIEW_TIMEOUT_SECONDS\": \"1\"}}" >"$ps/settings"'
mkdir -p "$tmp/caller home" "$tmp/caller tmp"
(cd "$wt" && exec env MENTAT_REVIEW_MODEL=from-caller MENTAT_REVIEW_TIMEOUT_SECONDS=1 MENTAT_CLAUDE_PATH="$base/other tools/claude" \
  HOME="$tmp/caller home" TMPDIR="$tmp/caller tmp" XDG_CACHE_HOME="$tmp/caller home/.cache" "$base/entry/bin/mentat-git" review 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12 review: through the entry, the caller's environment and the worktree's and repository's settings are ignored, the account's file read" '[ "$rc" = 0 ] && [ "$(arg --model)" = from-account ] && [ "$(cat "$ps/claude.which")" = path ] && grep -qxF "HOME=$home" "$ps/claude.env" && [ -z "$(find "$tmp/caller home" "$tmp/caller tmp" -mindepth 1)" ] && no_token && no_temp'

# --- review --outside: the outside reviewers of pull request 5, through the gate ---
# codex: a stub put first on PATH as $ps/bin/codex, which the Codex adapter runs. --version and
# exec --help answer its offline checks; else it records its arguments (one per line), its
# environment and the folder it ran in, reads the prompt and writes a clean review to the file
# after -o.
cat >"$ps/bin/codex" <<EOF
#!/bin/bash
ps=$qps
[ "\${1:-}" = --version ] && { echo codex-stub; exit 0; }
if [ "\$*" = "exec --help" ]; then printf '%s\n' "      --ignore-rules"; exit 0; fi
printf '%s\n' "\$@" >"\$ps/codex.args"
env >"\$ps/codex.env"
pwd -P >"\$ps/codex.pwd"
find . -type l >"\$ps/codex.links"
cat link >"\$ps/codex.link" 2>/dev/null
git rev-parse HEAD >"\$ps/codex.head" 2>&1
git rev-parse --is-inside-work-tree >"\$ps/codex.inwt" 2>&1
ls -A >"\$ps/codex.files"
cat >"\$ps/codex.prompt"
out=""
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && out=\$2; shift; done
if grep -q "SECOND OPINION VERDICT" "\$ps/codex.prompt"; then printf "Codex's view.\n\nSECOND OPINION VERDICT: DO IT\n" >"\$out"; exit 0; fi
printf 'Nothing to flag.\n\nREVIEW RESULT: CLEAN\n' >"\$out"
EOF
chmod +x "$ps/bin/codex"
# wren, an invented reviewer run through the generic command adapter: its command, in a folder
# with a space, records its arguments and environment, then answers with a model header, or,
# with wren.quota, that its usage quota was reached.
wren_cmd="$tmp/wren tools/run-wren"
mkdir -p "$tmp/wren tools" || exit 1
cat >"$wren_cmd" <<EOF
#!/bin/bash
ps=$qps
printf '%s\n' "\$@" >"\$ps/wren.args"
env >"\$ps/wren.env"
token=\$(tail -n 1 "\$2")
[ ! -e "\$ps/wren.quota" ] || { echo "no answer: usage quota reached"; exit 3; }
if grep -q "SECOND OPINION VERDICT" "\$2"; then printf 'model: wren-stub-1\n\nWren'"'"'s view.\n%s\nSECOND OPINION VERDICT: DO IT\n' "\$token"; exit 0; fi
printf 'model: wren-stub-1\n\nNothing to flag.\n%s\nREVIEW RESULT: CLEAN\n' "\$token"
EOF
chmod +x "$wren_cmd"
# built <names>: pull request 5's comments hold a build record of its head naming them.
built() {
  jq -n --arg r "$(printf '## Build record of %s\n\n- Built by: %s\n- Range: trunk..%s (from the base of the pull request)\n- Commits (2):\n  - %s\n  - %s' "$head" "$1" "$head" "$parent" "$head")" \
    '[{user: {login: "invented-publisher"}, body: $r}]' >"$ps/comments5"
}
# oset: the account's settings file listing wren, then codex, naming wren's command and Codex's
# model, and no settings file on github.com; a build record naming claude, so both may review;
# no record of an earlier run of either.
oset() {
  rm -f "$ps/settings"
  built claude
  jq -n --arg w "$wren_cmd" '{MENTAT_REVIEWERS: ["wren", "codex"], MENTAT_REVIEWER_WREN_COMMAND: $w, MENTAT_CODEX_MODEL: "from-account"}' >"$settings"
  rm -f "$ps/codex."* "$ps/wren."*
}
# oset_codex: oset with codex listed first, so it reviews alone.
oset_codex() {
  oset
  jq '.MENTAT_REVIEWERS = ["codex", "wren"]' "$settings" >"$settings.new" && mv "$settings.new" "$settings"
}
# has_opt <word>: Codex got the word as one of its arguments.
has_opt() { grep -qxF -- "$1" "$ps/codex.args"; }
# tool_env_clean <file>: the tool ran with the account's home for its sign-in, a temporary folder
# in the git directory, and nothing of the gate or the caller: no git, cache, Mentat or token.
tool_env_clean() {
  grep -qxF "HOME=$home" "$1" && grep -q "^TMPDIR=$common/mentat-git\.[^/]*/" "$1" && ! grep -qE "^(GIT_|XDG_|GITLEAKS_|MENTAT_)" "$1" &&
    ! grep -qF -e "$tok_ok" -e "$tok_read" "$1"
}
# outside_posted <text>: the one write was a comment on pull request 5 holding the text.
outside_posted() {
  [ "$(grep -v '^GET ' "$ps/requests" | grep -vx 'POST https://api.github.com/graphql')" = "POST $api/issues/5/comments" ] &&
    wrote POST issues/5/comments ".body | contains($(jq -n --arg t "$1" '$t'))"
}

# One reviewer per pull request through mentat-git too: the first listed, wren, and with codex
# listed first, Codex.
rstart oset
nrun "" review --outside 5 --agent codex
check "11i review --outside: through mentat-git, the account's settings file's list chooses one: wren, a command reviewer, reviews pull request 5's head, and one comment records the run, exit 0, as mentat review --outside does" '[ "$rc" = 0 ] && [ "$(tail -n 1 "$tmp/stdout")" = "The outside review found no blocking findings on $head: https://github.com/invented-owner/invented-repo/pull/5#issuecomment-11" ] && grep -qxF "Outside reviewer chosen by list order: wren" "$tmp/stdout" && [ ! -e "$ps/codex.args" ] && outside_posted "## Outside review of $head: spec fingerprint none, reviewers wren

- wren: clean
"'
check "11i review --outside: wren's command ran on the question and a checkout in the git directory, with the account home and nothing of the gate or the caller, and its model header is recorded" '[ "$(sed -n 1p "$ps/wren.args")" = --question ] && sed -n 3p "$ps/wren.args" | grep -q "^$common/mentat-git\.[^/]*/" && tool_env_clean "$ps/wren.env" && outside_posted "- Model: wren-stub-1"'
check "11i review --outside: for wren too, the head and base are fetched over https with the read-only token, into refs removed after" 'grep " fetch " "$ps/argv" | grep -qF "$url" && [ "$(sort -u "$ps/github-offer")" = token ] && [ -z "$(git -C "$repo" for-each-ref refs/mentat)" ]'
check "11i review --outside: for wren too, the push permission checks, the account that posts and the post alone take the publisher token, every other read the read-only token" 'wrote_only "publish GET $api
publish GET https://api.github.com/user
publish GET $api
publish POST $api/issues/5/comments"'
check "11i review --outside: wren's run is recorded in the gate's own cache folder in the git directory, not a home's" 'grep -q " ok invented-owner/invented-repo#5 " "$cache/reviewer-failures-wren" && [ ! -e "$home/.cache" ]'
check "11i review --outside: for wren too, the tokens are in no argument, environment, output or file in the git directory, nothing temporary left" 'no_token && no_temp && ! grep -rqF -e "$tok_ok" -e "$tok_read" "$ps/wren.args"'
rstart oset_codex
nrun "" review --outside 5 --agent codex
check "11i review --outside: through mentat-git, with codex listed first, Codex reviews pull request 5's head alone" '[ "$rc" = 0 ] && [ ! -e "$ps/wren.args" ] && outside_posted "## Outside review of $head: spec fingerprint none, reviewers codex

- codex: clean
"'
check "review --outside: Codex runs read-only as mentat review --outside runs it, on the model the account's settings file names" 'has_opt --ignore-user-config && has_opt --ignore-rules && has_opt --strict-config && has_opt --model=from-account && has_opt "approval_policy=\"never\"" && grep -qF "commit $head" "$ps/codex.prompt"'
check "review --outside: Codex reads a checkout of the head in a temporary folder in the git directory, the link a plain file" 'grep -q "^$common/mentat-git\.[^/]*/" "$ps/codex.pwd" && [ ! -s "$ps/codex.links" ] && [ "$(cat "$ps/codex.link")" = ../outside ]'
check "review --outside: in Codex's checkout, git reads the pull request's head as HEAD in a work tree, and no worktree record is left" '[ "$(cat "$ps/codex.head")" = "$head" ] && [ "$(cat "$ps/codex.inwt")" = true ] && [ "$(git -C "$repo" worktree list --porcelain | grep -c "^worktree ")" = 2 ]'
check "review --outside: Codex runs with the account home for its sign-in and nothing else of the gate or the caller" 'tool_env_clean "$ps/codex.env"'
check "review --outside: the head and base are fetched over https with the read-only token, into refs removed after" 'grep " fetch " "$ps/argv" | grep -qF "$url" && [ "$(sort -u "$ps/github-offer")" = token ] && [ -z "$(git -C "$repo" for-each-ref refs/mentat)" ]'
check "review --outside: the push permission checks (first, and again right before the post), the account that posts and the post alone take the publisher token, every other read the read-only token" 'wrote_only "publish GET $api
publish GET https://api.github.com/user
publish GET $api
publish POST $api/issues/5/comments"'
check "review --outside: Codex's run is recorded in the gate's own cache folder in the git directory, not a home's" 'grep -q " ok invented-owner/invented-repo#5 " "$cache/reviewer-failures-codex" && [ ! -e "$home/.cache" ]'
check "review --outside: the tokens are in no argument, environment, output or file in the git directory, nothing temporary left" 'no_token && no_temp && ! grep -rqF -e "$tok_ok" -e "$tok_read" "$ps/codex.args"'

# The exit-8 rule stays: the chosen reviewer having built the head's round never starts and the
# next one reviews; with every listed reviewer the builder, nothing runs or is posted.
rstart 'oset; built wren'
nrun "" review --outside 5 --agent codex
check "11i review --outside: the chosen reviewer that built the head's round never starts, and the next one reviews alone" '[ "$rc" = 0 ] && [ -e "$ps/codex.args" ] && [ ! -e "$ps/wren.args" ] && grep -qxF "Outside reviewer chosen by list order, passing over wren (built this round): codex" "$tmp/stdout" && outside_posted "reviewers codex

- codex: clean"'
rstart 'oset; built "codex, wren"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: a head whose round every listed reviewer built exits 8, no reviewer run and nothing posted" '[ "$rc" = 8 ] && grep -q "^mentat: not run: codex built" "$tmp/out" && [ ! -e "$ps/codex.args" ] && [ ! -e "$ps/wren.args" ] && no_writes && no_token && no_temp'
rstart 'oset; jq -n --arg w "$base/no wren here" "{MENTAT_REVIEWERS: [\"wren\", \"codex\"], MENTAT_REVIEWER_WREN_COMMAND: \$w}" >"$settings"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: the chosen reviewer whose command is missing is passed over as not available, never naming the path, and the next one reviews" '[ "$rc" = 0 ] && grep -qxF "Outside reviewer chosen by list order, passing over wren (not available): codex" "$tmp/stdout" && outside_posted "reviewers codex

- codex: clean" && ! grep -qF "no wren here" "$tmp/stdout" "$tmp/out" "$ps/writes"'
# The first listed at its usage quota: the next one reviews in the same run, one comment holding
# both rows, so the head is not quota-blocked.
rstart 'oset; touch "$ps/wren.quota"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: through mentat-git, wren at its usage quota, Codex reviews in its place in the same run, one comment holding both rows" '[ "$rc" = 0 ] && [ -e "$ps/wren.args" ] && [ -e "$ps/codex.args" ] && grep -qxF "wren stopped at its usage quota; the next listed reviewer reviews: codex" "$tmp/stdout" && outside_posted "## Outside review of $head: spec fingerprint none, reviewers wren, codex

- wren: quota (wren gave no answer)
- codex: clean
" && outside_posted "- Reviewers chosen by: list order, then codex after wren'"'"'s usage quota" && no_token && no_temp'

# The reviewer list is the account's settings file's, narrowed only by the default branch on
# github.com: the worktree's own .claude/settings.json does not count, and github.com's off or
# list does.
rstart 'oset; printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"off\"}}" >"$ps/settings"; mkdir -p "$wt/.claude" && printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"codex\"}}" >"$wt/.claude/settings.json"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: off committed on github.com, a list in the worktree: off, exit 6, nothing run or posted" '[ "$rc" = 6 ] && grep -q "outside reviewers are off in this repository" "$tmp/out" && [ ! -e "$ps/codex.args" ] && [ ! -e "$ps/wren.args" ] && no_writes && no_token && no_temp'
rstart 'oset; printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"codex\"}}" >"$ps/settings"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: a list committed on github.com keeps only those of the file names: Codex reviews, wren, listed first in the file, never runs" '[ "$rc" = 0 ] && [ -e "$ps/codex.args" ] && [ ! -e "$ps/wren.args" ] && outside_posted "reviewers codex

- codex: clean"'
rstart 'oset; rm -f "$settings"; mkdir -p "$wt/.claude" && printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"codex\"}}" >"$wt/.claude/settings.json"'
nrun "" review --outside 5 --agent codex
check "11i review --outside: a settings file in the account home naming only the checkouts folder, a list in the worktree: none listed, exit 6, nothing run or posted" '[ "$rc" = 6 ] && grep -q "none listed" "$tmp/out" && [ ! -e "$ps/codex.args" ] && no_writes && no_token && no_temp'

# --request and --require-ci, as the local step takes them.
rstart oset_codex
nrun $'Invented spec.\n' review --outside 5 --agent codex --request
check "review --outside --request: the spec on standard input is fingerprinted into the posted review and given to the reviewer" '[ "$rc" = 0 ] && outside_posted "spec fingerprint $spec_fp, reviewers codex" && grep -qF "Invented spec." "$ps/codex.prompt"'
rstart oset
nrun "$(head -c 65537 /dev/zero | tr '\0' a)" review --outside 5 --agent codex --request
check "review --outside --request: a spec over 65536 bytes is refused before anything but the push permission is read" 'grefused 1 "the spec on standard input is longer than 65536 bytes; nothing changed" && push_read_only && [ ! -e "$ps/codex.args" ]'
rstart oset
nrun $' \n\n' review --outside --request 5 --agent codex
check "review --outside --request: a blank spec is refused before anything but the push permission is read" 'grefused 1 "the spec on standard input is missing or blank; nothing changed" && push_read_only'
rstart 'oset; rm -f "$ps/checks-$head"'
crun review --outside 5 --agent codex --require-ci
check "review --outside --require-ci: with no CI check on the head, it exits 4, no reviewer run and nothing posted" '[ "$rc" = 4 ] && [ ! -e "$ps/codex.args" ] && no_writes && no_token'
# --all, a flag with no value, passes on to the outside review: every eligible reviewer runs,
# not the first listed alone, and the comment names the rule.
rstart oset_codex
nrun "" review --outside --all 5 --agent codex
check "review --outside --all: through mentat-git, every eligible reviewer, Codex and wren, reviews pull request 5's head, chosen by --all, in one comment" '[ "$rc" = 0 ] && [ -e "$ps/codex.args" ] && [ -e "$ps/wren.args" ] && grep -qxF "Outside reviewers chosen by --all: codex, wren" "$tmp/stdout" && outside_posted "## Outside review of $head: spec fingerprint none, reviewers codex, wren

- codex: clean
- wren: clean
" && outside_posted "- Reviewers chosen by: --all" && no_token && no_temp'

# Refusals, before any reviewer runs: the repository one the publisher token cannot push to, the folder
# outside the checkouts folder, a closed pull request, one from a fork, one on a branch another agent
# owns, and a settings file with a key no reviewer reads.
rstart 'oset; : >"$ps/no-push"'
nrun "" review --outside 5 --agent codex
check "review --outside: a repository github.com reports the publisher token cannot push to is refused, nothing run or posted" 'grefused 1 "can push to invented-owner/invented-repo" && nothing_sent && [ ! -e "$ps/codex.args" ]'
rstart oset
prun "" review --outside 5 --agent codex
check "review --outside: run from outside the checkouts folder (3c), it is refused, nothing read or run" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched && [ ! -e "$ps/codex.args" ]'
rstart 'oset; pull5 closed false feat/x invented-owner/invented-repo invented-agent'
nrun "" review --outside 5 --agent codex
check "review --outside: a closed pull request is refused, nothing fetched, run or posted" 'grefused 1 "pull request #5 is not open" && [ ! -e "$ps/codex.args" ] && ! grep -q " fetch " "$ps/argv"'
rstart 'oset; pull5 open false feat/x someone-else/invented-repo invented-agent'
nrun "" review --outside 5 --agent codex
check "review --outside: a pull request from a fork is refused, nothing fetched, run or posted" 'grefused 1 "pull request #5.s head is not a branch of invented-owner/invented-repo" && [ ! -e "$ps/codex.args" ] && ! grep -q " fetch " "$ps/argv"'
rstart 'oset; mkdir -p "$common/mentat-owners/feat" && printf "agent antigravity\n" >"$common/mentat-owners/feat/x"'
nrun "" review --outside 5 --agent codex
check "review --outside: a pull request whose branch another agent owns is refused, nothing fetched, run or posted" 'grefused 1 "feat/x belongs to the agent antigravity" && [ ! -e "$ps/codex.args" ] && ! grep -q " fetch " "$ps/argv"'
rstart 'oset; printf "{\"MENTAT_CODEX_MODELS\": \"invented-model\"}\n" >"$settings"'
nrun "" review --outside 5 --agent codex
check "review --outside: a settings file with a key no setting has is refused before anything but the push permission is read" 'grefused 1 "config.json holds MENTAT_CODEX_MODELS, which is not a Mentat setting" && push_read_only && [ ! -e "$ps/codex.args" ]'
# A mentat-git with no reviewers module beside it (a copy of its code alone) refuses the step
# before reading github.com.
nomod="$base/no module"
mkdir -p "$nomod" && cp -R "$root/lib" "$root/git-hooks" "$nomod/" || exit 1
rstart 'oset; rm -f "$settings"'
(cd "$wt" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$nomod" "$home" review --outside 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "review --outside: with no reviewers module beside mentat-git, the step is refused before github.com is read but for the push permission, no reviewer run" 'grefused 1 "review --outside needs the mentat-reviewers module beside mentat-git" && push_read_only && [ ! -e "$ps/codex.args" ]'

# The caller's environment and the worktree's files never set the outside reviewers' settings:
# through the entry copy with each in its environment and in the worktree's .claude/settings.json,
# and the account's file listing wren and codex but setting neither's other keys, Codex runs on
# its own default model and wren, with no command, is passed over as not available.
rstart 'oset; printf "{\"MENTAT_REVIEWERS\": [\"wren\", \"codex\"]}\n" >"$settings"
  mkdir -p "$wt/.claude" && jq -n --arg w "$wren_cmd" "{env: {MENTAT_CODEX_MODEL: \"from-worktree\", MENTAT_REVIEWER_WREN_COMMAND: \$w, MENTAT_REVIEWER_CODEX_COMMAND: \"/invented/worktree-codex\"}}" >"$wt/.claude/settings.json"'
rm -rf "$tmp/caller home" "$tmp/caller tmp" && mkdir -p "$tmp/caller home" "$tmp/caller tmp"
(cd "$wt" && exec env MENTAT_CODEX_MODEL=from-caller MENTAT_REVIEWER_WREN_COMMAND="$wren_cmd" MENTAT_REVIEWER_CODEX_COMMAND=/invented/caller-codex MENTAT_REVIEWERS=codex \
  HOME="$tmp/caller home" TMPDIR="$tmp/caller tmp" XDG_CACHE_HOME="$tmp/caller home/.cache" CODEX_HOME="$tmp/caller home" "$base/entry/bin/mentat-git" review --outside 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12 review --outside: through the entry, the caller's environment and the worktree's settings are ignored, the account's file read" '[ "$rc" = 0 ] && ! grep -q "^--model" "$ps/codex.args" && grep -qxF "Outside reviewer chosen by list order, passing over wren (not available): codex" "$tmp/stdout" && outside_posted "reviewers codex" && [ ! -e "$ps/wren.args" ] && tool_env_clean "$ps/codex.env" && ! grep -q "^CODEX_HOME=" "$ps/codex.env" && [ -z "$(find "$tmp/caller home" "$tmp/caller tmp" -mindepth 1)" ] && no_token && no_temp'

# --- second-opinion: second opinions on an idea, through the gate ---
# ostart <setup> [settings]: gstart, then one more commit, a symlink out of the checkout and
# .claude/settings.json holding settings (by default none narrowing the list; none at all with
# -), as origin's default branch trunk on github.com alone ($tip; the main checkout stays on
# main, which lacks it), an uncommitted file in the main checkout, the contents API answering
# the default, the account home's settings file listing codex and wren with no command for wren
# (so wren gives no second opinion), no record of an earlier tool run; then the setup, the
# state a refusal must leave and the files of both checkouts.
o_on='{}'
o_list='"MENTAT_REVIEWERS": ["codex", "wren"]'
wren_unset="no second opinion \\(MENTAT_REVIEWER_WREN_COMMAND is not set in ~/.config/mentat/config.json\\)"
ostart() {
  gstart :
  rm -f "$ps/claude."* "$ps/codex."* "$ps/wren."* "$ps/claude-sleep"
  printf '{%s}\n' "$o_list" >"$settings"
  ln -s ../outside "$wt/link" && git -C "$wt" add link || exit 1
  if [ "${2:-$o_on}" != - ]; then
    mkdir -p "$wt/.claude" && printf '%s\n' "${2:-$o_on}" >"$wt/.claude/settings.json" &&
      git -C "$wt" add .claude/settings.json || exit 1
  fi
  git -C "$wt" commit -q -m "add a link" || exit 1
  tip=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" push -q "$ps/remote.git" "$tip:refs/heads/trunk" || exit 1
  printf 'not committed\n' >"$repo/caller only.txt"
  printf '%s\n' "$o_on" >"$ps/settings"
  eval "$1"
  cf_keep
  before=$(pstate)
  remote_before=$(git -C "$ps/remote.git" for-each-ref)
  files_before=$(files_now)
}
# files_now: every file of the main checkout and the worktree, outside the git directory.
files_now() { find "$repo" -path "$common" -prune -o -print | LC_ALL=C sort; }
# orun <standard input> <arguments after second-opinion>...: from the main checkout, as planning
# runs it before any worktree exists.
orun() { local in=$1; shift; from=$repo; prun "$in" second-opinion "$@"; from=""; }
idea=$'Invented idea: drop the helper.\n'
# o_clean: nothing changed in the git directory, the refs or either checkout's files, nothing
# written on github.com, every request with the read-only token, no token anywhere, nothing
# temporary left.
# (The empty refs/mentat folder git leaves when it deletes the run's ref is no ref.)
o_clean() {
  [ "$(pstate | grep -vx './refs/mentat')" = "$before" ] && [ -z "$(ls -A "$common/refs/mentat" 2>/dev/null)" ] && [ "$(files_now)" = "$files_before" ] &&
    no_writes && reads_only && no_token && no_temp
}
# verdict <shown name> <verdict>: the summary line of that reviewer.
verdict() { grep -qE "^- $1 \([0-9]+ seconds\): $2\$" "$tmp/stdout"; }
ran() { [ -e "$ps/$1.env" ]; }

ostart :
orun "$idea" --agent codex
check "second-opinion: Codex judges the idea and wren, with no command, gives none, Claude, the lead, never asked, exit 0" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && verdict wren "$wren_unset" && ! ran claude && ! grep -q "^## Claude" "$tmp/stdout"'
check "second-opinion: the replies are on standard output alone, headed as mentat second-opinion heads them, naming the idea on standard input and the commit read" '[ "$(sed -n 1p "$tmp/stdout")" = "## Second opinion on the idea on standard input" ] && grep -qxF -- "- Commit read: $tip" "$tmp/stdout" && grep -qx "## Codex" "$tmp/stdout" && ! grep -q "Uncommitted changes" "$tmp/stdout"'
check "second-opinion: the idea on standard input reaches the reviewer as data" 'grep -qxF "Invented idea: drop the helper." "$ps/codex.prompt" && grep -qx -- "--- BEGIN IDEA DATA ---" "$ps/codex.prompt"'
check "second-opinion: Codex runs read-only as mentat second-opinion runs it, with the account home alone" 'has_opt --ignore-user-config && has_opt --ignore-rules && has_opt --strict-config && has_opt "approval_policy=\"never\"" && has_opt "web_search=\"cached\"" && ! grep -q "^--model" "$ps/codex.args" && tool_env_clean "$ps/codex.env"'
check "second-opinion: Codex reads origin's default branch as github.com has it, checked out in the git directory with no symlink, never the caller's checkout" '[ "$(cat "$ps/codex.head")" = "$tip" ] && [ "$(cat "$ps/codex.inwt")" = true ] && grep -q "^$common/mentat-git\.[^/]*/" "$ps/codex.pwd" && [ ! -s "$ps/codex.links" ] && [ "$(cat "$ps/codex.link")" = ../outside ] && ! grep -q "caller only" "$ps/codex.files" && [ "$(git -C "$repo" worktree list --porcelain | grep -c "^worktree ")" = 2 ]'
check "second-opinion: origin's default branch is fetched over https with the read-only token, and nothing is changed, written or left: no ref, file or token" 'grep " fetch " "$ps/argv" | grep -qF "$url" && [ "$(sort -u "$ps/github-offer")" = token ] && o_clean'
# A claude in the account's list is the lead's own model: left out in both modes, never asked,
# though MENTAT_CLAUDE_PATH names a claude; with nothing else listed, the idea goes nowhere.
o_claude='jq -n --arg p "$base/other tools/claude" --argjson l "$o_names" "{MENTAT_CLAUDE_PATH: \$p, MENTAT_REVIEWERS: \$l}" >"$settings"'
o_names='["claude", "codex"]'
ostart "$o_claude"
orun "$idea" --agent codex
check "second-opinion: a list holding claude and codex: Codex judges the idea, the listed claude left out and Claude never asked" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && ! ran claude && ! grep -qi "^## claude" "$tmp/stdout" && ! grep -qi "^- claude " "$tmp/stdout" && o_clean'
o_names='["claude", "wren"]'
ostart "$o_claude"
orun "$idea" --first --agent codex
check "second-opinion --first: a list holding claude and wren: wren, the only reviewer tried, gives none, Claude never asked, exit 1" '[ "$rc" = 1 ] && verdict wren "$wren_unset" && ! ran claude && ! ran codex && tail -n 1 "$tmp/out" | grep -q "^mentat: no second opinion from any reviewer" && o_clean'
o_names='["claude"]'
for f in "" --first; do
  ostart "$o_claude"
  # shellcheck disable=SC2086 # f is one word or none.
  orun "$idea" $f --agent codex
  check "second-opinion${f:+ $f}: a list holding only claude: no reviewer is left, exit 6, nothing sent or run" '[ "$rc" = 6 ] && grep -qxF "mentat: no second opinion, nothing was sent: no reviewer is left once the lead'"'"'s own model is left out" "$tmp/out" && [ ! -s "$tmp/stdout" ] && ! ran claude && ! ran codex && o_clean'
done
# 11i: wren's command in the account's file: wren gives its opinion through mentat-git, as
# mentat second-opinion runs it.
ostart 'jq -n --arg w "$wren_cmd" "{MENTAT_REVIEWERS: [\"codex\", \"wren\"], MENTAT_REVIEWER_WREN_COMMAND: \$w}" >"$settings"'
orun "$idea" --agent codex
check "11i second-opinion: the account's file's list and command reach wren through mentat-git: Codex and wren judge the idea" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && verdict wren "SECOND OPINION VERDICT: DO IT" && [ "$(sed -n 1p "$ps/wren.args")" = --question ] && tool_env_clean "$ps/wren.env" && o_clean'
# The list is narrowed by the commit the reviewers judge alone: off there sends the idea
# nowhere (exit 6), though the main checkout's own settings narrow to codex.
ostart 'printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"off\"}}" >"$ps/settings"; mkdir -p "$repo/.claude" && printf "%s\n" "{\"env\": {\"MENTAT_REVIEWERS\": \"codex\"}}" >"$repo/.claude/settings.json"' '{"env": {"MENTAT_REVIEWERS": "off"}}'
orun "$idea" --agent codex
check "second-opinion: off in the commit fetched, a list in the checkout: off, exit 6, nothing run" '[ "$rc" = 6 ] && grep -q "^mentat: .*no second opinion, nothing was sent: outside reviewers are off in this repository" "$tmp/out" && [ ! -s "$tmp/stdout" ] && ! ran codex && ! ran claude && o_clean'
# No settings file in the account home: none listed, the idea sent nowhere (exit 6).
ostart 'rm -f "$settings"'
orun "$idea" --agent codex
check "second-opinion: situation c through mentat-git: a settings file in the account home naming only the checkouts folder, none listed, exit 6, nothing run" '[ "$rc" = 6 ] && grep -q "none listed" "$tmp/out" && ! ran codex && ! ran claude && o_clean'
# A merge that changes the list between github.com's read and the fetch: the commit judged wins,
# so a reviewer it no longer keeps gets nothing, and one the contents API no longer keeps runs.
ostart : '{"env": {"MENTAT_REVIEWERS": "codex"}}'
orun "$idea" --agent codex
check "second-opinion: a reviewer the contents API keeps but the commit judged does not is never sent the idea" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && ! grep -q "^- wren " "$tmp/stdout" && grep -qxF -- "- Commit read: $tip" "$tmp/stdout" && o_clean'
ostart 'rm -f "$ps/settings"'
orun "$idea" --agent codex
check "second-opinion: reviewers the commit judged keeps run when the contents API finds no settings file" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && verdict wren "$wren_unset" && o_clean'
# Refusals of the idea, before anything is read: over the cap, blank, or holding a NUL byte.
ostart :
orun "$(head -c 65537 /dev/zero | tr '\0' a)" --agent codex
check "second-opinion: an idea over 65536 bytes is refused before anything is read" 'grefused 1 "the idea on standard input is longer than 65536 bytes; nothing changed" && untouched && ! ran codex'
ostart :
orun $' \n\n' --agent codex
check "second-opinion: a blank idea is refused before anything is read" 'grefused 1 "the idea on standard input is missing or blank; nothing changed" && untouched && ! ran codex'
ostart :
printf 'an idea\000with a NUL\n' >"$tmp/nul idea"
(cd "$repo" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$root" "$home" second-opinion --agent codex) <"$tmp/nul idea" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "second-opinion: an idea holding a NUL byte is refused before anything is read" 'grefused 1 "could not read the idea, or it holds a NUL byte; nothing changed" && untouched'
# The checkouts folder: from outside it, or in a repository outside it.
ostart :
prun "$idea" second-opinion --agent codex
check "second-opinion: run from outside the checkouts folder (3c), it is refused, nothing read or run" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched && ! ran codex'
ostart 'cfset "$tmp/other"'
orun "$idea" --agent codex
check "second-opinion: a repository outside the checkouts folder (3c) is refused, nothing read or run" 'grefused 1 "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names" && untouched && ! ran codex'
ostart 'printf "{\"MENTAT_CODEX_MODELS\": \"invented-model\"}\n" >"$settings"'
orun "$idea" --agent codex
check "second-opinion: a settings file with a key no setting has is refused before anything is read" 'grefused 1 "config.json holds MENTAT_CODEX_MODELS, which is not a Mentat setting" && untouched && ! ran codex'
# Usage errors, before anything is read. --lead, in any form, is refused: Claude leads, and no
# other lead is taken.
ostart :
for a in "" "--first" "--agent codex $tmp/stdin" "--agent codex --agent codex" "--agent" \
  "--first --first --agent codex" "--first=yes --agent codex" "--first yes --agent codex" \
  "--lead codex --agent codex" "--lead claude --agent codex" "--agent codex --lead codex" "--first --lead codex --agent codex" \
  "--lead=codex --agent codex" "--lead=claude --agent codex" "--lead= --agent codex" "--lead --agent codex" "--agent codex --lead"; do
  # shellcheck disable=SC2086 # Each case is its words.
  orun "$idea" $a
  check "usage: second-opinion ${a:-with no arguments} prints its usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git second-opinion \\[--first\\] --agent <name> (from inside the repository, the idea on standard input)" "$tmp/out" && untouched && [ "$(pstate)" = "$before" ] && ! ran codex && ! ran claude'
done
# --first, planning's one review: the listed reviewers in order, the first to deliver alone.
ostart :
orun "$idea" --first --agent codex
check "second-opinion --first: Codex, first listed, alone is asked, for clarification markers, and printed; Claude never asked" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && ! grep -q "^- wren " "$tmp/stdout" && ! ran claude && grep -qF "[NEEDS CLARIFICATION: <question> → <proposed answer>]" "$ps/codex.prompt" && o_clean'
# With no reviewers module beside mentat-git, the step is refused before anything is read.
ostart :
(cd "$repo" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" "$@"' _ "$nomod" "$home" second-opinion --agent codex) <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "second-opinion: with no reviewers module beside mentat-git, it is refused before anything is read, no reviewer run" 'grefused 1 "second-opinion needs the mentat-reviewers module beside mentat-git" && untouched && ! ran claude && ! ran codex'
# The caller's environment and the repository's files never set the reviewer settings: through
# the entry copy with each setting in its environment and the main checkout's
# .claude/settings.json naming them, and the account's file setting neither Codex's model nor
# wren's command, Codex runs on its own default, wren gives none and Claude is never asked.
ostart 'printf "{%s}\n" "$o_list" >"$settings"
  mkdir -p "$repo/.claude" && jq -n --arg w "$wren_cmd" "{env: {MENTAT_CODEX_MODEL: \"from-checkout\", MENTAT_REVIEWER_WREN_COMMAND: \$w}}" >"$repo/.claude/settings.json"'
rm -rf "$tmp/caller home" "$tmp/caller tmp" && mkdir -p "$tmp/caller home" "$tmp/caller tmp"
printf '%s' "$idea" >"$tmp/stdin"
(cd "$repo" && exec env MENTAT_CODEX_MODEL=from-caller MENTAT_REVIEW_TIMEOUT_SECONDS=1 MENTAT_CLAUDE_PATH="$base/other tools/claude" MENTAT_REVIEWER_WREN_COMMAND="$wren_cmd" \
  HOME="$tmp/caller home" TMPDIR="$tmp/caller tmp" XDG_CACHE_HOME="$tmp/caller home/.cache" CODEX_HOME="$tmp/caller home" \
  "$base/entry/bin/mentat-git" second-opinion --agent codex) <"$tmp/stdin" >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12 second-opinion: through the entry, the caller's environment and the checkout's settings are ignored, the account's file read" '[ "$rc" = 0 ] && verdict Codex "SECOND OPINION VERDICT: DO IT" && verdict wren "$wren_unset" && ! ran wren && ! ran claude && ! grep -q "^--model" "$ps/codex.args" && tool_env_clean "$ps/codex.env" && ! grep -q "^CODEX_HOME=" "$ps/codex.env" && [ -z "$(find "$tmp/caller home" "$tmp/caller tmp" -mindepth 1)" ] && o_clean'

# Through the entry file, and with a hostile caller's environment.
gstart :
(cd "$wt" && exec "$base/entry/bin/mentat-git" ci 5 --agent codex) </dev/null >"$tmp/stdout" 2>"$tmp/out"
rc=$?
check "12: through the entry, CI is read with the read-only token, which is on no disk" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "CI passed on $head" ] && reads_only && no_token && no_temp'
gstart :
hostile ci 5 --agent codex
hostile build-record 5 --agent codex --head "$head" codex
hostile wait-merge 5 --agent codex
hostile pr view 5 --agent codex --json state
hostile status 5 --agent codex
hostile pr diff 5 --agent codex
hostile review 5 --agent codex
hostile review --outside 5 --agent codex
hostile second-opinion --agent codex

[ "$failures" -eq 0 ] || exit 1
