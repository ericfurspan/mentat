# shellcheck shell=bash
# shellcheck disable=SC2016 # (File-wide: jq programs and GraphQL queries, whose $ names are their own.)
# Mentat's GitHub transport: every GitHub read and write Mentat's commands make, and the
# mentat pr, issue and api commands skills use, go through gh_call, which takes gh's own
# arguments. Sourced by lib/shared.sh.
#
# By default gh_call runs gh, with the sign-in the session holds. github_use_tokens
# <read helper> <publish helper> <account home> switches it, for the rest of the process, to
# Mentat's own requests with curl: reads take the read token and writes the publish token,
# each helper printing curl's Authorization header on its pipe when run with "header", as
# mentat-git's token helper does, so no token is in an argument, a file or a log. The switch
# is set below each time this file is sourced, so the environment cannot preset it; only a
# caller's github_use_tokens selects the tokens.
#
# The token write path takes mentat-git's publish checks: each write goes only to a repository
# GitHub, read with the publish token first, reports that token can push to (gt_can_push);
# a title or body sent passes the strict public-text check with that
# home's private word list, a hit passing only when GitHub reports the repository private;
# and a comment or comment edit whose first non-blank line starts with a heading Mentat's
# reviews and build records reserve is refused, unless Mentat's own command posts it
# through gh_own_post. Each refusal sends nothing.
#
# The token backend takes the forms Mentat uses, and refuses any other (exit 1, nothing
# sent): api (GET, --paginate following rel="next" only on https://api.github.com/, --jq,
# -i for the reply's headers, -f/-F fields; writes only a PATCH of an issue comment, a POST of an Actions job's
# rerun and a POST of a reply in a pull request's review thread; api user, the account that posts, with the publish token), repo view, pr view, pr
# list and issue view (GraphQL, only the --json fields asked for, shaped as gh gives them),
# pr diff, pr create, pr edit, pr ready, pr close, pr comment, issue create, issue edit,
# issue close and issue comment. A pull request or issue is a number, or its github.com
# URL; the repository is -R/--repo, else the one origin's github.com URL names. A caller that
# sets gh_repo (mentat-git, to the one it checked) makes it the only repository the tokens
# reach: another, named anywhere, is refused, nothing sent; api takes only user and its repos/.

# shellcheck source=lib/public-text-match.sh
. "${BASH_SOURCE[0]%/*}/public-text-match.sh" || return 1

gh_backend=gh
gh_read_helper=""
gh_publish_helper=""
gh_home=""
gh_repo=""
# The longest one request with the tokens may take, in seconds, so a stalled reply ends.
gh_max_time=120
gt_own_post=""
# A function pr_comment_write sets for its write, run by gt_write_check after the push
# permission read, as the last read before the write (mentat ready's head read).
gt_write_last=""

# github_use_tokens <read helper> <publish helper> <account home>: selects the token
# backend, its writes checked with the private word list in the account home. 1 when either helper is
# not a runnable file, or the home is not an absolute path to a folder.
github_use_tokens() {
  local h
  for h in "$1" "$2"; do
    case "$h" in /*) ;; *) printf 'mentat: a token helper must be named by its full path\n' >&2; return 1 ;; esac
    [ -f "$h" ] && [ -x "$h" ] || { printf 'mentat: the token helper %s is not a runnable file\n' "$h" >&2; return 1; }
  done
  case "${3:-}" in /*) [ -d "$3" ] ;; *) false ;; esac ||
    { printf 'mentat: the tokens need the account home folder, by its full path, for its private word list\n' >&2; return 1; }
  gh_read_helper=$1 gh_publish_helper=$2 gh_home=$3 gh_backend=tokens
}

# gh_own_post <gh arguments>...: gh_call for a comment Mentat's own command writes (a review,
# a build record or a Ready check), which may start with a reserved heading.
gh_own_post() {
  local gt_own_post=yes
  gh_call "$@"
}

# gh_call <gh arguments>...: one gh command, through gh or the tokens. gh's exit 4 is its
# "authentication required" (gh help exit-codes): with gate_mark set (lib/gate-hint.sh), a folder
# there records it for this process, its subshells included, so a failure names the mentat-git step.
gh_call() {
  local rc
  if [ "$gh_backend" != tokens ]; then
    gh "$@"
    rc=$?
    [ "$rc" != 4 ] || [ -z "${gate_mark:-}" ] || mkdir -- "$gate_mark" 2>/dev/null
    return "$rc"
  fi
  (gt_main "$@")
}

# gh_login: the login of the account that posts Mentat's comments.
gh_login() { gh_call api user --jq .login; }

# --- mentat pr | issue | api ---

GITHUB_USAGE="usage: mentat pr view|list|diff|create|edit|ready|close|comment ... | mentat issue view|create|edit|close|comment ... | mentat api [--method GET] [--paginate] [-i] [--jq <filter>] <path> | mentat api --method PATCH repos/<owner>/<repo>/issues/comments/<id> -F body=@<file>, each as gh takes it; never a merge"

# github_command <pr|issue|api> <arguments>...: checks the form against gt_parse's allowlist,
# then runs it with gh_call; on the gh backend a write first passes gh_publish. 64 for any
# other form, a merge included, running nothing.
github_command() {
  gt_bad_code=64
  gt_parse "$@"
  case "$1:$p_verb" in
    pr:view | pr:list | pr:diff | pr:create | pr:edit | pr:ready | pr:close | pr:comment) ;;
    issue:view | issue:create | issue:edit | issue:close | issue:comment) ;;
    api:)
      # Reads, and the one write the records need: a PATCH of an issue comment's body.
      case "$p_method" in
        GET) ;;
        PATCH)
          if ! [[ $p_endpoint =~ ^/?repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/issues/comments/[0-9]+$ ]] ||
            [ "${#p_fields[@]}" != 1 ] || [[ ${p_fields[0]} != [Ff]body=* ]]; then
            gt_usage "mentat api writes only a comment's body, with --method PATCH repos/<owner>/<repo>/issues/comments/<id> -F body=@<file>"
          fi
          ;;
        *) gt_usage "mentat api reads only, and writes only a comment's body with --method PATCH" ;;
      esac
      [ "${p_endpoint#/}" != graphql ] || gt_usage "mentat api takes no graphql"
      ;;
    *) gt_usage "$GITHUB_USAGE" ;;
  esac
  [ "$p_web" = no ] || gt_usage "mentat opens no browser"
  case "$1:$p_verb:$p_method" in
    pr:create:* | pr:edit:* | pr:close:* | pr:comment:* | issue:create:* | issue:edit:* | issue:close:* | issue:comment:* | api::PATCH)
      [ "$gh_backend" = tokens ] || gh_publish "$@" ;;
  esac
  gh_call "$@"
  exit
}

gt_usage() { printf 'mentat: %s\n' "$1" >&2; exit 64; }

# gh_publish <pr|issue|api> <arguments>...: a write of mentat pr, issue or api on the gh
# backend (the token backend checks its requests in gt_write_text), run here and never
# returning. Each value it publishes (title, body, close comment, head (gp_head), base,
# labels, and an api comment edit's body field) passes gh_public_check with HOME's private
# word list, a hit passing only when GitHub confirms the target private (gp_private). A body
# from a file or standard input is read once into a temporary copy, which is what is checked
# and what gh gets. A create without --title and --body-file, or a comment without --body or
# --body-file, is a usage error, so gh never asks for text. Refuses (1) with nothing sent.
gh_publish() {
  local args=("$@") rc=0 label v
  case "$1:$p_verb" in
    pr:create | issue:create) [ -n "$p_title" ] && [ -n "$p_body_file" ] || gt_usage "$1 create needs --title and --body-file, so gh asks for no text" ;;
    *:comment) [ -n "$p_body$p_body_file" ] || gt_usage "$1 comment needs --body or --body-file, so gh asks for no text" ;;
  esac
  gp_vis="" gp_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mentat-publish.XXXXXX") || gt_fail "could not make a temporary folder; nothing sent"
  # Expanded when it runs: the folder's path, in TMPDIR, can hold a checkout's name.
  trap 'rm -rf "$gp_tmp"' EXIT
  if [ -n "$p_body_file" ]; then
    gp_copy "$p_body_file"
    args[p_body_file_at - 1]=$p_body_file_pre$gp_tmp/body
    gp_check "the body" "$gp_text"
  fi
  [ -z "$p_body" ] || gp_check "the body" "$p_body"
  [ -z "$p_title" ] || gp_check "the title" "$p_title"
  [ -z "$p_comment" ] || gp_check "the comment" "$p_comment"
  [ "$1:$p_verb" != pr:create ] || { gp_head; [ -z "$p_base" ] || gp_check "the base branch" "$p_base"; }
  for label in ${p_labels[@]+"${p_labels[@]}"}; do gp_check "a label" "$label"; done
  if [ "$1" = api ]; then
    v=${p_fields[0]#?body=}
    if [ "${p_fields[0]:0:1}" = F ] && [ "${v:0:1}" = @ ]; then
      gp_copy "${v#@}"
    else
      printf '%s' "$v" >"$gp_tmp/body" || gt_fail "could not copy the body; nothing sent"
      gp_text=$v
    fi
    # gh fills {owner}, {repo} and {branch} in a typed -F value but not in a file's text, so
    # gh gets the checked copy as -F body=@<copy>, however the body was given.
    if [ -n "$p_field_pre" ]; then
      args[p_field_at - 1]=--field=body=@$gp_tmp/body
    else
      args[p_field_at - 2]=-F
      args[p_field_at - 1]=body=@$gp_tmp/body
    fi
    gp_check "the body" "$gp_text"
  fi
  gh_call "${args[@]}" || rc=$?
  exit "$rc"
}

# gp_copy <file, or - for standard input>: reads it once into $gp_tmp/body and gp_text.
gp_copy() {
  if [ "$1" = - ]; then
    cat >"$gp_tmp/body" || gt_fail "could not read standard input; nothing sent"
  else
    { [ -r "$1" ] && [ ! -d "$1" ] && cat -- "$1" >"$gp_tmp/body"; } || gt_fail "could not read $1; nothing sent"
  fi
  gp_text=$(cat "$gp_tmp/body" && printf x) || gt_fail "could not read $1; nothing sent"
  gp_text=${gp_text%x}
}

# gp_head: checks the head branch pr create publishes: --head, else the one gh takes, the
# checkout's current branch, and its upstream's name when one is set. With no current
# branch it refuses, nothing sent.
gp_head() {
  local b up
  if [ -n "$p_head" ]; then gp_check "the head branch" "$p_head"; return; fi
  b=$(git symbolic-ref --quiet --short HEAD 2>/dev/null) && [ -n "$b" ] ||
    gt_fail "could not tell which branch gh would name as the head, as the checkout is on none; name it with --head; nothing sent"
  gp_check "the head branch" "$b"
  up=$(git config --get "branch.$b.merge" 2>/dev/null) || return 0
  gp_check "the head branch" "${up#refs/heads/}"
}

# gp_check <what> <text>: gh_public_check of a value gh_publish sends, with HOME's word list.
gp_check() { gh_public_check "${HOME:-}" "$1" "$2" gp_private || gt_fail "$gh_why"; }

# gp_private: whether GitHub confirms private, read once, every repository the write goes to:
# the api endpoint's; else a URL's and -R's, each that is given; else GH_REPO, else gh's own
# default. A read that fails or says anything but true is not private.
gp_private() {
  local t=$p_target
  if [ -z "$gp_vis" ]; then
    gp_vis=no
    if [ "$p_group" = api ]; then
      [[ ${p_endpoint#/} =~ ^repos/([^/]+/[^/]+)/ ]] && gp_is_private api "repos/${BASH_REMATCH[1]}" --jq .private && gp_vis=yes
    else
      case "$t" in
        http://* | https://*)
          t=${t%/} t=${t%/*} t=${t%/*}
          gp_is_private repo view "$t" --json isPrivate --jq .isPrivate || return 1
          [ -n "$p_repo" ] || { gp_vis=yes; return 0; }
          ;;
      esac
      t=${p_repo:-${GH_REPO:-}}
      if [ -n "$t" ]; then
        gp_is_private repo view "$t" --json isPrivate --jq .isPrivate && gp_vis=yes
      else
        gp_is_private repo view --json isPrivate --jq .isPrivate && gp_vis=yes
      fi
    fi
  fi
  [ "$gp_vis" = yes ]
}
# gp_is_private <gh arguments>...: the read prints true.
gp_is_private() {
  local out
  out=$(gh_call "$@" 2>/dev/null) && [ "$out" = true ] && return 0
  [ "$out" = false ] || printf 'mentat: could not read whether the repository is private\n' >&2
  return 1
}

# gh_public_check <home> <what> <text> <private command>...: the strict public-text check of
# one value a write publishes, for both backends: 0 when the text holds no local path and no
# word of <home>'s private word list, or holds one and <private command>, run only then,
# succeeds, GitHub confirming the target repository private. Else 1 with gh_why saying why,
# never the match; a word list that cannot be read fails every text.
gh_why=""
gh_public_check() {
  local home=$1 what=$2 text=$3 hit rc=0
  shift 3
  # The list is read first: a local path matches before it, and must not pass as private then.
  private_words "$home" || rc=$?
  [ "$rc" != 2 ] || { gh_why="$what could not be checked, as $pw_why; nothing sent"; return 1; }
  rc=0
  hit=$(public_text_match "$home" "$text") || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    2) private_words "$home" || :; gh_why="$what could not be checked, as ${pw_why:-the private word list is unreadable}; nothing sent"; return 1 ;;
    *) gh_why="$what could not be checked (the public-text check failed); nothing sent"; return 1 ;;
  esac
  ! "$@" || return 0
  gh_why="$what for a public repository holds $hit; nothing sent"
  return 1
}

# gt_parse <group> <arguments>...: reads a gh command of the forms the transport takes into
# the p_ variables. Exits gt_bad_code, saying why, for any flag or form it does not take.
gt_parse() {
  local group=$1 f v n0=$# at v_at pre
  shift
  p_group=$group p_verb="" p_target="" p_repo="" p_json="" p_jq="" p_title="" p_body_file="" p_body=""
  # Where the body file's and the last field's values are among the arguments (from 1, the
  # group first) and what precedes each in its word, for github_command's checked copy.
  p_body_file_at="" p_body_file_pre="" p_field_at="" p_field_pre=""
  p_base="" p_head="" p_draft=no p_state="" p_limit="" p_reason="" p_comment="" p_paginate=no p_method=""
  p_endpoint="" p_web=no p_include=no
  p_reviewers=() p_labels=() p_rm_labels=() p_blocked=() p_fields=()
  case "$group" in
    pr | issue | repo)
      [ $# -gt 0 ] || gt_bad "$group needs a command"
      p_verb=$1
      shift
      ;;
    api) ;;
    *) gt_bad "the transport takes pr, issue, repo and api, not $group" ;;
  esac
  [ "$group:$p_verb" != pr:merge ] || gt_bad "Mentat never merges a pull request"
  while [ $# -gt 0 ]; do
    f=$1 v="" has_v=no at=$((n0 - $# + 1))
    v_at=$at pre=""
    case "$f" in --*=*) v=${f#*=} f=${f%%=*} has_v=yes pre="${f%%=*}=" ;; esac
    shift
    # A flag that takes a value takes the next word, unless it came after =.
    case "$f" in
      -R | --repo | --json | -q | --jq | -t | --title | -F | --body-file | -b | --body | -B | --base | -H | --head | \
        -s | --state | -L | --limit | -r | --reason | -c | --comment | --add-reviewer | -l | --label | --add-label | \
        --remove-label | --add-blocked-by | -X | --method | -f | --raw-field | --field)
        if [ "$has_v" = no ]; then
          [ $# -gt 0 ] || gt_bad "$f needs a value"
          v=$1 v_at=$((at + 1))
          shift
        fi
        ;;
      --web | -w) p_web=yes; continue ;;
      *) [ "$has_v" = no ] || gt_bad "$f takes no value" ;;
    esac
    case "$group:$p_verb:$f" in
      pr:*:-R | pr:*:--repo | issue:*:-R | issue:*:--repo) p_repo=$v ;;
      pr:view:--json | pr:list:--json | issue:view:--json | repo:view:--json) p_json=$v ;;
      pr:view:-q | pr:view:--jq | pr:list:-q | pr:list:--jq | issue:view:-q | issue:view:--jq | repo:view:-q | repo:view:--jq | api::-q | api::--jq) p_jq=$v ;;
      pr:create:-t | pr:create:--title | pr:edit:-t | pr:edit:--title | issue:create:-t | issue:create:--title | issue:edit:-t | issue:edit:--title) p_title=$v ;;
      pr:create:-F | pr:create:--body-file | pr:edit:-F | pr:edit:--body-file | pr:comment:-F | pr:comment:--body-file | \
        issue:create:-F | issue:create:--body-file | issue:edit:-F | issue:edit:--body-file | issue:comment:-F | issue:comment:--body-file)
        p_body_file=$v p_body_file_at=$v_at p_body_file_pre=$pre ;;
      pr:comment:-b | pr:comment:--body | issue:comment:-b | issue:comment:--body) p_body=$v ;;
      pr:create:-B | pr:create:--base | pr:list:-B | pr:list:--base) p_base=$v ;;
      pr:create:-H | pr:create:--head | pr:list:-H | pr:list:--head) p_head=$v ;;
      pr:create:-d | pr:create:--draft) p_draft=yes ;;
      pr:list:-s | pr:list:--state) p_state=$v ;;
      pr:list:-L | pr:list:--limit) p_limit=$v ;;
      issue:close:-r | issue:close:--reason) p_reason=$v ;;
      pr:close:-c | pr:close:--comment | issue:close:-c | issue:close:--comment) p_comment=$v ;;
      pr:edit:--add-reviewer) gt_list p_reviewers "$v" ;;
      issue:create:-l | issue:create:--label | issue:edit:--add-label) gt_list p_labels "$v" ;;
      issue:edit:--remove-label) gt_list p_rm_labels "$v" ;;
      issue:edit:--add-blocked-by) gt_list p_blocked "$v" ;;
      api::-X | api::--method) p_method=$(printf '%s' "$v" | tr '[:lower:]' '[:upper:]') ;;
      api::--paginate) p_paginate=yes ;;
      api::-i | api::--include) p_include=yes ;;
      api::-F | api::--field) p_fields+=("F$v") p_field_at=$v_at p_field_pre=$pre ;;
      api::-f | api::--raw-field) p_fields+=("f$v") p_field_at=$v_at p_field_pre=$pre ;;
      *:-*) gt_bad "$group ${p_verb:+$p_verb }does not take $f here" ;;
      *)
        if [ "$group" = api ]; then
          [ -z "$p_endpoint" ] || gt_bad "api takes one path"
          p_endpoint=$f
        else
          [ -z "$p_target" ] || gt_bad "$group $p_verb takes one number or URL"
          p_target=$f
        fi
        ;;
    esac
  done
  if [ "$group" = api ]; then
    [ -n "$p_endpoint" ] || gt_bad "api needs a path"
    case "$p_endpoint" in *://* | *..* | //*) gt_bad "api takes a path on api.github.com, not $p_endpoint" ;; esac
    if [ -z "$p_method" ]; then
      if [ "${#p_fields[@]}" -gt 0 ]; then p_method=POST; else p_method=GET; fi
    fi
  fi
  case "$group:$p_verb" in
    pr:view | pr:diff | pr:edit | pr:ready | pr:close | pr:comment | issue:view | issue:edit | issue:close | issue:comment)
      [ -n "$p_target" ] || gt_bad "$group $p_verb needs a number or URL" ;;
    pr:list | pr:create | issue:create) [ -z "$p_target" ] || gt_bad "$group $p_verb takes no number" ;;
  esac
  return 0
}
# gt_bad <why>: ends a parse that failed, with gt_bad_code (64 for the mentat commands).
gt_bad_code=1
gt_bad() { printf 'mentat: %s\n' "$1" >&2; exit "$gt_bad_code"; }
# gt_list <array name> <value>: adds each comma-separated value.
gt_list() {
  local item rest=$2
  while [ -n "$rest" ]; do
    item=${rest%%,*}
    case "$rest" in *,*) rest=${rest#*,} ;; *) rest="" ;; esac
    [ -z "$item" ] || eval "$1+=(\"\$item\")"
  done
}

# --- the token backend: each call runs in its own subshell (gh_call) ---

# gt_begin: in the subshell of one call, pipefail and a temporary folder removed on exit.
gt_begin() {
  set -o pipefail
  gt_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mentat-github.XXXXXX") || { printf 'mentat: could not make a temporary folder\n' >&2; exit 1; }
  # Expanded when it runs: the folder's path, in TMPDIR, can hold a checkout's name.
  trap 'rm -rf "$gt_tmp"' EXIT
}

gt_main() {
  local group=${1:-}
  gt_begin
  [ $# -gt 0 ] || gt_fail "no gh command given"
  shift
  gt_parse "$group" "$@"
  [ "$p_web" = no ] || gt_fail "the tokens open no browser"
  case "$group:$p_verb" in
    api:) gt_api ;;
    repo:view) gt_repo_view ;;
    pr:view | pr:list | issue:view) gt_view ;;
    pr:diff) gt_target pulls && gt_req read GET "$gt_url/pulls/$gt_n" "" application/vnd.github.diff && cat "$gt_tmp/reply" ;;
    pr:create) gt_pr_create ;;
    pr:edit) gt_pr_edit ;;
    pr:ready) gt_pr_ready ;;
    pr:close | issue:close) gt_close ;;
    pr:comment | issue:comment) gt_target "$(gt_kind)" && gt_text_body && gt_is_pr && gt_post_comment ;;
    issue:create) gt_issue_create ;;
    issue:edit) gt_issue_edit ;;
    *) gt_fail "$group $p_verb is not supported with Mentat's tokens; nothing sent" ;;
  esac
}

gt_fail() { printf 'mentat: %s\n' "$1" >&2; exit 1; }

# gt_only <owner/name or endpoint>: fails unless gh_repo is unset or names it, in any case.
gt_only() {
  [ -z "$gh_repo" ] || [ "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$gh_repo" | tr '[:upper:]' '[:lower:]')" ] ||
    gt_fail "$1 is not $gh_repo, the one repository mentat-git reaches here; nothing sent"
}

# gt_repo [owner/name]: sets gt_owner, gt_name and gt_url (its REST URL) from the value
# given, else gh_repo, else origin's github.com URL.
gt_repo() {
  local r=${1:-$gh_repo}
  if [ -z "$r" ]; then
    r=$(git remote get-url origin 2>/dev/null) || gt_fail "could not read origin's URL; name the repository with -R"
    case "$r" in
      https://github.com/*) r=${r#https://github.com/} ;;
      git@github.com:*) r=${r#git@github.com:} ;;
      ssh://git@github.com/*) r=${r#ssh://git@github.com/} ;;
      *) gt_fail "origin is not a github.com repository; name the repository with -R" ;;
    esac
    r=${r%/}
    r=${r%.git}
  fi
  r=${r#github.com/}
  gt_only "$r"
  # Names GitHub allows, as mentat-git checks origin's: never . or .., which a request path
  # would resolve to another endpoint.
  case "$r" in */*/* | */ | /*) gt_fail "not a repository: $r" ;; */*) ;; *) gt_fail "not a repository: $r" ;; esac
  gt_owner=${r%%/*} gt_name=${r#*/}
  case "$gt_owner" in '' | -* | *- | *[!A-Za-z0-9-]*) gt_fail "not a repository: $r" ;; esac
  case "$gt_name" in '' | . | .. | *[!A-Za-z0-9._-]*) gt_fail "not a repository: $r" ;; esac
  gt_url=https://api.github.com/repos/$r
}

# gh_needs: the command the selected backend runs, for a caller to require: gh, or curl
# with the tokens.
gh_needs() { if [ "$gh_backend" = tokens ]; then echo curl; else echo gh; fi; }

# gt_target <pulls|issues>: sets gt_n and the repository from p_target, a number or the
# github.com URL of a pull request or issue.
gt_target() {
  local t=$p_target kind
  case "$t" in
    https://github.com/*)
      t=${t#https://github.com/}
      [[ $t =~ ^([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/(pull|issues)/([0-9]+)/?$ ]] || gt_fail "not a pull request or issue URL: $p_target"
      kind=${BASH_REMATCH[2]} gt_n=${BASH_REMATCH[3]}
      [ "$1" = issues ] || [ "$kind" = pull ] || gt_fail "not a pull request URL: $p_target"
      gt_repo "${BASH_REMATCH[1]}"
      ;;
    *)
      [[ $t =~ ^[1-9][0-9]*$ ]] || gt_fail "not a number or URL: $p_target"
      gt_n=$t
      gt_repo "$p_repo"
      ;;
  esac
}

# gt_req <read|publish> <method> <URL> [body file] [Accept]: one request, the reply in
# $gt_tmp/reply and its headers in $gt_tmp/headers, gt_code its status. curl runs with its
# default config off (-q, first), HTTPS alone, no redirect and gh_max_time, the header from the token's
# helper on its standard input. Fails, saying why, on anything but a 2xx reply.
gt_req() {
  local helper=$gh_read_helper extra=() msg
  [ "$1" = read ] || helper=$gh_publish_helper
  case "$3" in https://api.github.com/*) ;; *) gt_fail "refusing a request outside https://api.github.com/" ;; esac
  [ "$1:$2" = publish:GET ] || [ "$1" = read ] || gt_write_check "$3" "${4:-}"
  [ -z "${4:-}" ] || extra=(-H 'Content-Type: application/json' --data-binary "@$4")
  rm -f "$gt_tmp/reply" "$gt_tmp/headers"
  if ! gt_code=$("$helper" header | curl -q -sS --proto =https --max-redirs 0 --connect-timeout 30 --max-time "$gh_max_time" -X "$2" -H @- \
    -H "Accept: ${5:-application/vnd.github+json}" -H 'X-GitHub-Api-Version: 2022-11-28' -H 'User-Agent: mentat' \
    ${extra[@]+"${extra[@]}"} -D "$gt_tmp/headers" -o "$gt_tmp/reply" -w '%{http_code}' "$3"); then
    gt_fail "the request to GitHub failed (curl, or the $1 token's helper); $2 ${3#https://api.github.com}"
  fi
  case "$gt_code" in
    2??) ;;
    *)
      msg=$(jq -r '.message // empty' "$gt_tmp/reply" 2>/dev/null) || msg=""
      gt_fail "${msg:-GitHub refused the request} (HTTP $gt_code)"
      ;;
  esac
}

# gt_write_check <URL> [body file]: the token write path's checks, before a write with the
# publish token is sent: the title and body in the JSON body pass the strict public-text
# check, a comment does not start with a reserved heading, and last, after every other read
# and right before the write, GitHub reports the publish token can push to the repository it
# writes (from the URL, or for GraphQL the one the command named).
gt_write_check() {
  local repo
  if [[ $1 =~ ^https://api\.github\.com/repos/([^/?]+/[^/?]+)([/?]|$) ]]; then
    repo=${BASH_REMATCH[1]}
  elif [ "$1" = https://api.github.com/graphql ] && [ -n "${gt_owner:-}" ]; then
    repo=$gt_owner/$gt_name
  else
    gt_fail "the tokens write only to a repository's own endpoints; nothing sent"
  fi
  [ -z "${2:-}" ] || gt_write_text "$1" "$repo" "$2"
  gt_can_push "$repo"
  [ -z "$gt_write_last" ] || "$gt_write_last" || exit
}

# gt_write_text <URL> <owner/name> <body file>: the checks of the request body for
# gt_write_check: the strict public-text check of its title and body, and a comment's
# reserved headings (Mentat's reviews, build records and Ready checks, which mentat status and
# mentat stats read).
gt_write_text() {
  local text first k
  for k in title body; do
    text=$(jq -r --arg k "$k" 'if type == "object" and (.[$k] | type) == "string" then .[$k] + "x" else empty end' "$3") ||
      gt_fail "could not read the request to check it; nothing sent"
    [ -n "$text" ] || continue
    gt_public "$2" "the $k" "${text%x}"
  done
  [ -z "$gt_own_post" ] || return 0
  case "$1" in */issues/[0-9]*/comments | */issues/comments/[0-9]* | */pulls/[0-9]*/comments/[0-9]*/replies) ;; *) return 0 ;; esac
  first=$(jq -r '.body // ""' "$3" | awk '{ sub(/\r$/, ""); sub(/^[ \t]+/, "") } /[^[:space:]]/ { print; exit }')
  case "$first" in
    "## Local "* | "## Outside "* | "## Mentat review"* | "## Build record "* | "## Ready check "*)
      gt_fail "the comment starts with a heading reserved for Mentat's reviews, build records and Ready checks; nothing sent" ;;
  esac
}

# gt_can_push <owner/name>: refuses unless GitHub, read with the publish token, reports that
# token can push to the repository (.permissions.push of GET repos/<owner>/<name>), so the
# tokens write only where the publishing account may, never to another's repository. Read
# again right before each write, never kept: a command may wait long (for CI, or a reviewer)
# between its first check and its write.
gt_can_push() {
  gt_req publish GET "https://api.github.com/repos/$1"
  [ "$(jq -r 'if type == "object" and .permissions.push == true then "yes" else "no" end' "$gt_tmp/reply" 2>/dev/null)" = yes ] ||
    gt_fail "GitHub reports the publish token cannot push to $1, so the tokens write nothing there; nothing sent"
}

# gh_can_push <owner/name>: with the tokens selected, whether GitHub reports the publish token
# can push to the repository, as the token write path checks again right before each write.
# 1, saying why, when it cannot or the read fails; sends nothing.
gh_can_push() {
  [ "$gh_backend" = tokens ] || { printf 'mentat: the push check needs the tokens\n' >&2; return 1; }
  (gt_begin && gt_repo "$1" && gt_can_push "$gt_owner/$gt_name")
}

# gt_public <owner/name> <what> <text>: gh_public_check with the account home's private word
# list, as mentat-git push runs it: a hit passes only when GitHub, read with the read token,
# reports the repository private (gt_private).
gt_public() { gh_public_check "$gh_home" "$2" "$3" gt_private "$1" || gt_fail "$gh_why"; }
gt_private() {
  gt_req read GET "https://api.github.com/repos/$1"
  [ "$(jq -r '.private == true' "$gt_tmp/reply" 2>/dev/null)" = true ]
}

# gt_next: the next page's URL from the last reply's Link header, if any.
gt_next() {
  tr -d '\r' <"$gt_tmp/headers" | sed -n 's/^[Ll][Ii][Nn][Kk]: *//p' | tail -n 1 | tr ',' '\n' |
    sed -n 's/^ *<\([^>]*\)>; *rel="next".*$/\1/p' | head -n 1
}

# gt_print: the reply, through --jq when given.
gt_print() {
  if [ -n "$p_jq" ]; then
    jq -r "$p_jq" "$gt_tmp/reply" || gt_fail "could not apply --jq to the reply"
  else
    cat "$gt_tmp/reply"
    printf '\n'
  fi
}

# gt_fields_json: the JSON object of the -f and -F fields, as gh builds it (-F turns true,
# false, null and whole numbers into JSON and reads @file).
gt_fields_json() {
  local obj='{}' item k v
  for item in ${p_fields[@]+"${p_fields[@]}"}; do
    k=${item:1} v=${k#*=} k=${k%%=*}
    case "$item" in *=*) ;; *) gt_fail "a field needs key=value" ;; esac
    [[ $k =~ ^[A-Za-z0-9_]+$ ]] || gt_fail "the tokens take plain field names, not $k"
    if [ "${item:0:1}" = F ]; then
      case "$v" in
        @*) obj=$(jq -c --arg k "$k" --rawfile v "${v#@}" '. + {($k): $v}' <<<"$obj") || gt_fail "could not read ${v#@}" ;;
        true | false | null) obj=$(jq -c --arg k "$k" --argjson v "$v" '. + {($k): $v}' <<<"$obj") ;;
        *) if [[ $v =~ ^-?[0-9]+$ ]]; then obj=$(jq -c --arg k "$k" --argjson v "$v" '. + {($k): $v}' <<<"$obj")
           else obj=$(jq -c --arg k "$k" --arg v "$v" '. + {($k): $v}' <<<"$obj"); fi ;;
      esac
    else
      obj=$(jq -c --arg k "$k" --arg v "$v" '. + {($k): $v}' <<<"$obj")
    fi
  done
  printf '%s' "$obj"
}

gt_api() {
  local ep=${p_endpoint#/} url token=read body="" q next
  [ "$ep" != graphql ] || gt_fail "api graphql is not supported with Mentat's tokens; nothing sent"
  case "$ep" in *'{owner}'* | *'{repo}'*) gt_repo ""; ep=${ep//\{owner\}/$gt_owner}; ep=${ep//\{repo\}/$gt_name} ;; esac
  # With gh_repo set: user, or a path in repos/<gh_repo>, never escaped (.. is refused above).
  if [ -n "$gh_repo" ] && [ "$ep" != user ]; then
    case "${ep%%\?*}" in *%*) gt_only "$ep" ;; esac
    [[ $ep =~ ^repos/([^/?]+/[^/?]+)([/?].*)?$ ]] || gt_only "$ep"
    gt_only "${BASH_REMATCH[1]}"
  fi
  url=https://api.github.com/$ep
  case "$p_method" in
    GET)
      [ "$ep" != user ] || token=publish
      if [ "${#p_fields[@]}" -gt 0 ]; then
        q=$(gt_fields_json | jq -r 'to_entries | map("\(.key)=\(.value | tostring | @uri)") | join("&")') || exit 1
        case "$url" in *\?*) url=$url\&$q ;; *) url=$url\?$q ;; esac
      fi
      ;;
    PATCH) [[ $ep =~ ^repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/issues/comments/[0-9]+$ ]] || gt_fail "the tokens write only a comment's body with api; nothing sent" ;;
    POST)
      [[ $ep =~ ^repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/(actions/jobs/[0-9]+/rerun|pulls/[0-9]+/comments/[0-9]+/replies)$ ]] ||
        gt_fail "the tokens post only a job's rerun or a review-thread reply with api; nothing sent" ;;
    *) gt_fail "the tokens send no api $p_method; nothing sent" ;;
  esac
  if [ "$p_method" != GET ]; then
    token=publish
    gt_fields_json >"$gt_tmp/body" || exit 1
    body=$gt_tmp/body
  fi
  while :; do
    gt_req "$token" "$p_method" "$url" "$body"
    # -i: the status line and headers, then a blank line, before the body, as gh prints them.
    [ "$p_include" = no ] || tr -d '\r' <"$gt_tmp/headers" || gt_fail "could not read the reply's headers"
    gt_print
    [ "$p_paginate" = yes ] || break
    next=$(gt_next)
    [ -n "$next" ] || break
    case "$next" in https://api.github.com/*) ;; *) gt_fail "the next page is not on https://api.github.com/; stopped" ;; esac
    url=$next
  done
}

gt_repo_view() {
  local fields
  gt_repo "${p_target:-$p_repo}"
  gt_req read GET "$gt_url"
  fields=$(gt_json_list) || exit 1
  jq -c --argjson f "$fields" '{nameWithOwner: .full_name, name: .name, isPrivate: .private, url: .html_url,
      owner: {id: .owner.node_id, login: .owner.login}, defaultBranchRef: {name: .default_branch}}
    | with_entries(select(.key as $k | $f | index($k)))' "$gt_tmp/reply" >"$gt_tmp/out" || gt_fail "could not read the reply"
  jq -r --argjson f "$fields" '($f - (keys)) | .[]' "$gt_tmp/out" | grep -q . && gt_fail "unknown --json field for repo view"
  mv "$gt_tmp/out" "$gt_tmp/reply"
  gt_print
}

# gt_json_list: p_json as a JSON array of names.
gt_json_list() {
  [ -n "$p_json" ] || gt_fail "the tokens need --json for $p_group $p_verb"
  jq -cn --arg f "$p_json" '$f | split(",") | map(select(. != ""))'
}

# gt_field <pr|issue> <name>: sets gt_frag, the GraphQL selection, and gt_shape, the jq that
# gives gh's --json value from it. 1 for a field the tokens do not read.
gt_field() {
  local who='{__typename login ... on User {id name} ... on Bot {id}}'
  local user='if . == null then null else {id: (.id // ""), is_bot: (.__typename == "Bot"), login, name: (.name // "")} end'
  gt_frag=$2 gt_shape=".$2"
  case "$1:$2" in
    *:number | *:title | *:body | *:url | *:id | *:state | *:createdAt | *:updatedAt | *:closed | *:closedAt) ;;
    pr:isDraft | pr:headRefName | pr:headRefOid | pr:baseRefName | pr:baseRefOid | pr:mergeable | pr:mergeStateStatus | pr:mergedAt) ;;
    *:author | pr:mergedBy) gt_frag="$2 $who" gt_shape="(.$2 | $user)" ;;
    *:labels) gt_frag='labels(first: 100) {nodes {id name description color}}' gt_shape='[.labels.nodes[]]' ;;
    pr:reviews | pr:latestReviews)
      gt_frag="$2(first: 100) {nodes {id author {login} authorAssociation body submittedAt state commit {oid}}}"
      gt_shape="[.$2.nodes[] | .commit = (.commit // {oid: \"\"})]" ;;
    pr:reviewRequests)
      gt_frag='reviewRequests(first: 100) {nodes {requestedReviewer {__typename ... on User {login} ... on Bot {login} ... on Mannequin {login} ... on Team {name slug}}}}'
      gt_shape='[.reviewRequests.nodes[].requestedReviewer]' ;;
    pr:closingIssuesReferences)
      gt_frag='closingIssuesReferences(first: 100) {nodes {id number url repository {id name owner {id login}}}}'
      gt_shape='[.closingIssuesReferences.nodes[]]' ;;
    issue:stateReason) gt_frag='stateReason(enableDuplicate: true)' gt_shape='(.stateReason // "")' ;;
    issue:blockedBy | issue:blocking)
      gt_frag="$2(first: 50) {nodes {id number title url state repository {nameWithOwner}} totalCount}" ;;
    *) return 1 ;;
  esac
}

# gt_graphql <read|publish> <query> <variables JSON>: the reply's data in $gt_tmp/reply.
gt_graphql() {
  jq -cn --arg q "$2" --argjson v "$3" '{query: $q, variables: $v}' >"$gt_tmp/query" || gt_fail "could not build the query"
  gt_req "$1" POST https://api.github.com/graphql "$gt_tmp/query"
  if jq -e '(.errors // []) | length > 0' "$gt_tmp/reply" >/dev/null 2>&1; then
    gt_fail "GitHub: $(jq -r '[.errors[].message] | join("; ")' "$gt_tmp/reply")"
  fi
}

# pr view, pr list and issue view: only the fields asked for.
gt_view() {
  local kind=pr names name frag="" shape="" q vars path
  [ "$p_group" = pr ] || kind=issue
  names=$(gt_json_list | jq -r '.[]') || exit 1
  for name in $names; do
    gt_field "$kind" "$name" || gt_fail "the tokens do not read the field $name of $p_group $p_verb"
    frag="$frag $gt_frag"
    shape="$shape${shape:+, }\"$name\": $gt_shape"
  done
  case "$p_group:$p_verb" in
    pr:view)
      gt_target pulls
      q="query(\$owner: String!, \$name: String!, \$n: Int!) {repository(owner: \$owner, name: \$name) {pullRequest(number: \$n) {$frag}}}"
      vars=$(jq -cn --arg o "$gt_owner" --arg r "$gt_name" --argjson n "$gt_n" '{owner: $o, name: $r, n: $n}')
      path='.data.repository.pullRequest | if . == null then error("no such pull request") else . end'
      ;;
    issue:view)
      gt_target issues
      q="query(\$owner: String!, \$name: String!, \$n: Int!) {repository(owner: \$owner, name: \$name) {issue(number: \$n) {$frag}}}"
      vars=$(jq -cn --arg o "$gt_owner" --arg r "$gt_name" --argjson n "$gt_n" '{owner: $o, name: $r, n: $n}')
      path='.data.repository.issue | if . == null then error("no such issue") else . end'
      ;;
    pr:list)
      gt_repo "$p_repo"
      [[ ${p_limit:-30} =~ ^[1-9][0-9]*$ ]] && [ "${p_limit:-30}" -le 100 ] || gt_fail "the tokens list 1 to 100 pull requests"
      q="query(\$owner: String!, \$name: String!, \$n: Int!, \$head: String, \$base: String, \$states: [PullRequestState!]) {repository(owner: \$owner, name: \$name) {pullRequests(first: \$n, headRefName: \$head, baseRefName: \$base, states: \$states, orderBy: {field: CREATED_AT, direction: DESC}) {nodes {$frag}}}}"
      case "${p_state:-open}" in
        open) states='["OPEN"]' ;;
        closed) states='["CLOSED","MERGED"]' ;;
        merged) states='["MERGED"]' ;;
        all) states='["OPEN","CLOSED","MERGED"]' ;;
        *) gt_fail "not a pull request state: $p_state" ;;
      esac
      vars=$(jq -cn --arg o "$gt_owner" --arg r "$gt_name" --argjson n "${p_limit:-30}" --arg h "$p_head" --arg b "$p_base" --argjson s "$states" \
        '{owner: $o, name: $r, n: $n, head: (if $h == "" then null else $h end), base: (if $b == "" then null else $b end), states: $s}')
      path='.data.repository.pullRequests.nodes[]'
      ;;
  esac
  gt_graphql read "$q" "$vars"
  if [ "$p_verb" = list ]; then
    jq -c "[$path | {$shape}]" "$gt_tmp/reply" >"$gt_tmp/out" || gt_fail "could not read the reply"
  else
    jq -c "$path | {$shape}" "$gt_tmp/reply" >"$gt_tmp/out" 2>"$gt_tmp/err" || gt_fail "could not read $p_group $p_target"
  fi
  mv "$gt_tmp/out" "$gt_tmp/reply"
  gt_print
}

# gt_text_body: the request body's text from --body-file or --body into gt_text.
gt_text_body() {
  if [ -n "$p_body_file" ]; then
    [ "$p_body_file" != - ] || gt_fail "the tokens read no body from standard input; name a file"
    [ -f "$p_body_file" ] && [ -r "$p_body_file" ] || gt_fail "could not read $p_body_file"
    gt_text=$(cat "$p_body_file" && printf x) || gt_fail "could not read $p_body_file"
    gt_text=${gt_text%x}
  elif [ -n "$p_body" ]; then
    gt_text=$p_body
  else
    gt_fail "$p_group $p_verb needs --body-file"
  fi
}

# gt_send <method> <URL> <jq program> [jq arguments]...: sends a JSON body the program
# builds, with the publish token.
gt_send() {
  local method=$1 url=$2 prog=$3
  shift 3
  jq -cn "$@" "$prog" >"$gt_tmp/body" || gt_fail "could not build the request"
  gt_req publish "$method" "$url" "$gt_tmp/body"
}

# gt_kind: pulls for a pr command, else issues, for gt_target.
gt_kind() { if [ "$p_group" = pr ]; then echo pulls; else echo issues; fi; }

# gt_is_pr: for a pr command, reads that gt_n is a pull request, as gh does, since its
# comments and close go through the endpoints issues share; fails on an issue's number.
gt_is_pr() {
  [ "$p_group" = pr ] || return 0
  gt_req read GET "$gt_url/pulls/$gt_n"
}

gt_post_comment() {
  gt_send POST "$gt_url/issues/$gt_n/comments" '{body: $b}' --arg b "$gt_text"
  jq -r '.html_url' "$gt_tmp/reply"
}

gt_pr_create() {
  local base=$p_base head=$p_head
  gt_repo "$p_repo"
  [ -n "$p_title" ] || gt_fail "pr create needs --title"
  gt_text_body
  if [ -z "$base" ]; then
    gt_req read GET "$gt_url"
    base=$(jq -r '.default_branch // empty' "$gt_tmp/reply")
    [ -n "$base" ] || gt_fail "could not read the default branch"
  fi
  [ -n "$head" ] || head=$(git symbolic-ref --quiet --short HEAD) || gt_fail "not on a branch; name the head with --head"
  gt_send POST "$gt_url/pulls" '{title: $t, head: $h, base: $b, body: $body, draft: ($d == "yes")}' \
    --arg t "$p_title" --arg h "$head" --arg b "$base" --arg body "$gt_text" --arg d "$p_draft"
  jq -r '.html_url' "$gt_tmp/reply"
}

gt_pr_edit() {
  local url="" reviewers
  gt_target pulls
  [ -z "$p_body_file" ] || gt_text_body
  if [ -n "$p_title$p_body_file" ]; then
    gt_send PATCH "$gt_url/pulls/$gt_n" '{} + (if $t == "" then {} else {title: $t} end) + (if $hb == "yes" then {body: $b} else {} end)' \
      --arg t "$p_title" --arg b "${gt_text:-}" --arg hb "$([ -n "$p_body_file" ] && echo yes)"
    url=$(jq -r '.html_url // empty' "$gt_tmp/reply")
  fi
  if [ "${#p_reviewers[@]}" -gt 0 ]; then
    reviewers=$(printf '%s\n' "${p_reviewers[@]}" | jq -R . | jq -cs .)
    gt_send POST "$gt_url/pulls/$gt_n/requested_reviewers" '{reviewers: $r}' --argjson r "$reviewers"
  fi
  [ -n "$p_title$p_body_file" ] || [ "${#p_reviewers[@]}" -gt 0 ] || gt_fail "pr edit needs --title, --body-file or --add-reviewer"
  printf '%s\n' "${url:-https://github.com/$gt_owner/$gt_name/pull/$gt_n}"
}

gt_pr_ready() {
  local id
  gt_target pulls
  gt_req read GET "$gt_url/pulls/$gt_n"
  id=$(jq -r '.node_id // empty' "$gt_tmp/reply")
  [ -n "$id" ] || gt_fail "could not read pull request #$gt_n"
  gt_graphql publish 'mutation($id: ID!) {markPullRequestReadyForReview(input: {pullRequestId: $id}) {pullRequest {isDraft}}}' \
    "$(jq -cn --arg id "$id" '{id: $id}')"
}

gt_close() {
  local reason=""
  gt_target "$(gt_kind)"
  gt_is_pr
  if [ "$p_group" = issue ]; then
    case "$p_reason" in
      "") ;;
      completed) reason=completed ;;
      "not planned") reason=not_planned ;;
      duplicate) reason=duplicate ;;
      *) gt_fail "not a reason to close: $p_reason" ;;
    esac
  fi
  if [ -n "$p_comment" ]; then
    gt_text=$p_comment
    gt_post_comment >/dev/null
  fi
  if [ "$p_group" = pr ]; then
    gt_send PATCH "$gt_url/pulls/$gt_n" '{state: "closed"}'
  else
    gt_send PATCH "$gt_url/issues/$gt_n" '{state: "closed"} + (if $r == "" then {} else {state_reason: $r} end)' --arg r "$reason"
  fi
}

gt_issue_create() {
  local labels
  gt_repo "$p_repo"
  [ -n "$p_title" ] || gt_fail "issue create needs --title"
  gt_text_body
  labels=$(printf '%s\n' ${p_labels[@]+"${p_labels[@]}"} | jq -R 'select(. != "")' | jq -cs .)
  gt_send POST "$gt_url/issues" '{title: $t, body: $b} + (if ($l | length) > 0 then {labels: $l} else {} end)' \
    --arg t "$p_title" --arg b "$gt_text" --argjson l "$labels"
  jq -r '.html_url' "$gt_tmp/reply"
}

gt_issue_edit() {
  local issue_url labels l b id own_url own_n
  gt_target issues
  own_url=$gt_url own_n=$gt_n
  issue_url=https://github.com/$gt_owner/$gt_name/issues/$gt_n
  [ -z "$p_body_file" ] || gt_text_body
  if [ -n "$p_title$p_body_file" ]; then
    gt_send PATCH "$own_url/issues/$own_n" '{} + (if $t == "" then {} else {title: $t} end) + (if $hb == "yes" then {body: $b} else {} end)' \
      --arg t "$p_title" --arg b "${gt_text:-}" --arg hb "$([ -n "$p_body_file" ] && echo yes)"
  fi
  if [ "${#p_labels[@]}" -gt 0 ]; then
    labels=$(printf '%s\n' "${p_labels[@]}" | jq -R . | jq -cs .)
    gt_send POST "$own_url/issues/$own_n/labels" '{labels: $l}' --argjson l "$labels"
  fi
  for l in ${p_rm_labels[@]+"${p_rm_labels[@]}"}; do
    gt_req publish DELETE "$own_url/issues/$own_n/labels/$(jq -rn --arg l "$l" '$l | @uri')"
  done
  # A blocked-by link takes the blocker's id, read from its own repository: a URL's, else
  # the edited issue's.
  p_repo=$gt_owner/$gt_name
  for b in ${p_blocked[@]+"${p_blocked[@]}"}; do
    p_target=$b
    gt_target issues
    gt_req read GET "$gt_url/issues/$gt_n"
    id=$(jq -r '.id // empty' "$gt_tmp/reply")
    [[ $id =~ ^[0-9]+$ ]] || gt_fail "could not read issue $b"
    gt_send POST "$own_url/issues/$own_n/dependencies/blocked_by" '{issue_id: $id}' --argjson id "$id"
  done
  [ -n "$p_title$p_body_file" ] || [ "${#p_labels[@]}${#p_rm_labels[@]}${#p_blocked[@]}" != 000 ] ||
    gt_fail "issue edit needs --title, --body-file, --add-label, --remove-label or --add-blocked-by"
  printf '%s\n' "$issue_url"
}
