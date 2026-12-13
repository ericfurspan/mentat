# shellcheck shell=bash
# mentat-git push and the pull request writes. Sourced by lib/mentat-git.sh.

# --- push and pull request writes ---
# It pushes an agent's branch with the publisher token, so it crosses the
# same boundary as the rest (docs/adr/0021-mentat-git-publish-crosses-the-same-boundary.md):
# its word list comes from the account's own home, its worktree, agent and branch from the git
# directory, its target is a repository github.com reports the publisher token can push to,
# and its token reaches git and curl only through a pipe. The public-text check and the
# pre-push hook's secret scan stay nets for mistakes.

mg_publish_service=mentat-publish-github
mg_home="" mg_branch="" mg_helper="" mg_dry=""
mg_repo_read="" mg_private="" mg_default_branch=""
mg_body_max=65536 mg_title_max=256 mg_body=""

# mg_publish_lists <account home>: checks the private word list in the account's own home
# (never $HOME; lib/public-text-match.sh's private_words), before anything else: no git runs, no
# other list is read and no temporary file is made. Refuses (exits) when it is not set or the
# settings file cannot be read, as it may set the list; an empty one is allowed.
mg_publish_lists() {
  local rc=0
  private_words "$1" || rc=$?
  # shellcheck disable=SC2154,SC2088 # pw_why is set by private_words; the paths as the user writes them.
  case "$rc" in
    0) ;;
    3) mg_die "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json in the account's home, so the public-text check cannot run (an empty list is enough); nothing sent" ;;
    *) mg_die "$pw_why; nothing sent" ;;
  esac
}

# mg_can_push: refuses unless github.com, read through the transport with the publisher token
# (selected first by github_use_tokens), reports that token can push to origin's repository
# (mg_slug): .permissions.push of GET repos/<owner>/<name>. So mentat-git writes only to a
# repository the publishing account may push to, never a clone or fork of another's.
mg_can_push() {
  gh_can_push "$mg_slug" ||
    mg_die "github.com does not report that the publisher token in the Keychain item of service $mg_publish_service can push to $mg_slug (the line above says why), so mentat-git writes nothing there; nothing sent"
}

# mg_agent_tie <agent> [detached]: refuses unless the worktree's own record in the git directory
# names the agent (mentat-git worktree --agent wrote it) and the branch the worktree is on now,
# or, given detached, the commit a combined-test worktree (combine) is still detached at. Sets
# mg_branch to that branch, empty for a detached one. Its refusals end with mg_nothing.
mg_agent_tie() {
  local rec=$mg_gitdir/$mg_agent_file a="" b="" cur
  [ -f "$rec" ] && [ ! -L "$rec" ] ||
    mg_die "$mg_wt has no record of the agent it was made for (mentat-git worktree <branch> --agent <name> makes one); $mg_nothing"
  { IFS= read -r a; IFS= read -r b; } <"$rec" 2>/dev/null || :
  [ "$a" = "agent $1" ] || mg_die "$mg_wt was not made for the agent $1; $mg_nothing"
  mg_branch=""
  if [ -n "${2:-}" ] && [ "${b%% *}" = detached ]; then
    ! mg_git symbolic-ref -q HEAD >/dev/null && [ "$(mg_git rev-parse -q --verify HEAD)" = "${b#detached }" ] ||
      mg_die "$mg_wt is not detached at the commit recorded for it; $mg_nothing"
    return 0
  fi
  cur=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; $mg_nothing"
  [ "$b" = "branch $cur" ] || mg_die "$mg_wt is on ${cur#refs/heads/}, not the branch recorded for it; $mg_nothing"
  mg_branch=${cur#refs/heads/}
}

# mg_publish_helper: writes the token helper into the temporary folder. At each request it
# reads the token from the Keychain item itself, with no HOME so security finds the
# account's own keychains, and prints it to its pipe alone: with "get", git's credential
# protocol for https github.com only; with "header", curl's Authorization header; with
# "check", nothing. So the token is in no file, argument or environment variable. It exits 1
# when the item is missing, unreadable or holds anything but a token.
mg_publish_helper() {
  mg_helper=$mg_tmp/token-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf 'case $1 in\n'
    printf '  get)\n'
    printf '    protocol="" host=""\n'
    printf '    while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '      case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf '    done\n'
    printf '    [ "$protocol" = https ] && [ "$host" = github.com ] || exit 0 ;;\n'
    printf '  header | check) ;;\n'
    printf '  *) exit 0 ;;\n'
    printf 'esac\n'
    printf 'token=$(unset HOME; security find-generic-password -s %s -w 2>/dev/null) || exit 1\n' "$(mg_sq "$mg_publish_service")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 1 ;; esac\n'
    printf 'case $1 in\n'
    printf '  get) printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token" ;;\n'
    printf '  header) printf '"'"'Authorization: Bearer %%s\\n'"'"' "$token" ;;\n'
    printf 'esac\n'
  } >"$mg_helper" || mg_die "could not write the token helper in $mg_tmp; nothing sent"
  chmod 700 "$mg_helper" || mg_die "could not make the token helper in $mg_tmp runnable; nothing sent"
}

# mg_gh <what it was doing> <gh arguments>...: one request through Mentat's GitHub transport
# with the token, its output in $mg_tmp/reply. Refuses when it fails, naming the item, after
# the transport's own line saying why (GitHub's message and HTTP status).
mg_gh() {
  local what=$1
  shift
  gh_call "$@" >"$mg_tmp/reply" ||
    mg_die "github.com could not $what with the token in $mg_item (the line above says why: a 401 is a token rejected or expired); nothing sent"
}

# mg_read_repo: reads the repository once, into mg_private ("true" only when GitHub says
# so) and mg_default_branch.
mg_read_repo() {
  [ -z "$mg_repo_read" ] || return 0
  mg_gh "read $mg_slug" repo view "$mg_slug" --json isPrivate,defaultBranchRef
  mg_private=$(jq -r 'if type == "object" and .isPrivate == true then "true" else "false" end' "$mg_tmp/reply" 2>/dev/null) || mg_private=""
  mg_default_branch=$(jq -r 'if type == "object" and (.defaultBranchRef.name | type) == "string" then .defaultBranchRef.name else empty end' "$mg_tmp/reply" 2>/dev/null) ||
    mg_default_branch=""
  mg_repo_read=yes
}

# mg_public <what> <text>: the strict public-text check, with the account's own home: a
# hit passes only when GitHub reports the repository private.
mg_public() {
  local hit rc=0
  hit=$(public_text_match "$mg_home" "$2") || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    2) private_words "$mg_home" || :; mg_die "$1 could not be checked, as ${pw_why:-the private word list is unreadable}; nothing sent" ;;
    *) mg_die "$1 could not be checked (the public-text check failed); nothing sent" ;;
  esac
  mg_read_repo
  [ "$mg_private" != true ] || return 0
  mg_die "$1 for a public repository holds $hit; nothing sent"
}

# mg_not_default <origin's default branch>: refuses when the worktree's branch is it, main or
# master, in any case.
mg_not_default() {
  local lower def
  lower=$(printf '%s' "$mg_branch" | mg_lower) def=$(printf '%s' "$1" | mg_lower)
  case "$lower" in main | master | "$def")
    mg_die "$mg_branch is origin's default branch $1 (or main or master), which mentat-git never publishes; nothing sent" ;;
  esac
}

# mg_workflow_refused <a workflow file the push changes>: refuses the push for the token's
# missing workflow scope.
mg_workflow_refused() {
  mg_die "$mg_branch changes a workflow file (${1:-under .github/workflows}), and the token in $mg_item lacks the workflow scope github.com needs to take it; give that token the workflow scope, or leave the change to the maintainer; nothing pushed"
}

# mg_workflow_scope <a workflow file the push changes>: reads the token's scopes, which
# github.com names in X-OAuth-Scopes for a classic token, through the transport, and refuses
# when they lack workflow. A reply with no such header (a fine-grained token's) refuses
# nothing here: github.com's own refusal of the push says so (mg_publish_push).
mg_workflow_scope() {
  local scopes
  mg_gh "read the token's scopes" api -i user
  # The headers end at the first blank line; "has:" marks a header present, even empty.
  scopes=$(tr -d '\r' <"$mg_tmp/reply" | awk '/^$/ { exit } tolower($0) ~ /^x-oauth-scopes:/ { sub(/^[^:]*:[ \t]*/, ""); print "has:" $0; exit }')
  [ -n "$scopes" ] || return 0
  printf '%s\n' "${scopes#has:}" | tr ',' '\n' | tr -d ' \t' | grep -qx workflow || mg_workflow_refused "$1"
}

mg_publish_push() {
  local url=https://github.com/$mg_slug.git lsha advert def rsha have msgs params wf zero=0000000000000000000000000000000000000000
  lsha=$(mg_git rev-parse -q --verify "refs/heads/$mg_branch^{commit}") || mg_die "$mg_branch has no commit; nothing sent"
  # The commit pushed is the one checked here, so a branch that moves later changes nothing sent.
  [ "$lsha" = "$mg_expect" ] || mg_die "$mg_branch is at $lsha, not the head $mg_expect (it moved; read it again); nothing sent"
  mg_public "the branch name" "$mg_branch"

  # Origin's branches and default branch, read live from github.com with the token.
  advert=$(mg_git ls-remote --symref "$url") ||
    mg_die "git could not read the branches of $mg_slug on github.com with the token in $mg_item (git's error above); nothing sent"
  def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -z "$def" ] || ! mg_git check-ref-format "refs/heads/$def" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug (it may have no branches, so this push would make one); nothing sent"
  fi
  mg_not_default "$def"
  # Fast-forward only: the branch on github.com, when there is one, must be in this one.
  rsha=$(printf '%s\n' "$advert" | awk -v r="refs/heads/$mg_branch" '$2 == r { print $1; exit }')
  if [ -n "$rsha" ]; then
    if ! mg_git cat-file -e "$rsha^{commit}" 2>/dev/null || ! mg_git merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null; then
      mg_die "pushing $mg_branch is not a fast-forward of the branch on github.com (at $rsha); nothing sent"
    fi
  fi
  have=$(printf '%s\n' "$advert" | awk '$1 ~ /^[0-9a-f]+$/ && length($1) >= 40 { print $1 }' | sort -u |
    mg_git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null |
    awk '$2 == "commit" || $2 == "tag" { print "^" $1 }') || have=""
  # shellcheck disable=SC2086 # $have is a list of ^<object> exclusions.
  msgs=$(printf '%s\n' "$lsha" $have | mg_git log --format=%B --stdin --) ||
    mg_die "git could not list the outgoing commit messages of $mg_branch; nothing sent"
  mg_public "the outgoing commit messages" "$msgs"
  # A workflow file an outgoing commit changes (a merge against each parent, as github.com
  # counts it) needs the token's workflow scope. The commits github.com has are bounded by
  # its advertised tips known here and by origin's refs as last fetched from it. With no
  # advertised tip known here, the outgoing commits are unknown, so github.com's own refusal
  # tells it (below).
  wf=""
  if [ -n "$have" ]; then
    # shellcheck disable=SC2086 # $have is a list of ^<object> exclusions.
    wf=$({ printf '%s\n' "$lsha" $have; mg_git for-each-ref --format='^%(objectname)' refs/remotes/origin/; } |
      mg_git log -m --format= --name-only --no-renames --stdin -- .github/workflows) ||
      mg_die "git could not list the workflow files the outgoing commits of $mg_branch change; nothing sent"
    wf=$(printf '%s\n' "$wf" | sed -n '/./{p;q;}')
  fi
  [ -z "$wf" ] || mg_workflow_scope "$wf"

  # Mentat's pre-push hook refuses a push it cannot check against github.com's refs.
  export MENTAT_PUBLISH_PUSH=1
  if [ -n "$mg_dry" ]; then
    # The hook as git push runs it: the credential through GIT_CONFIG_PARAMETERS, so it reads
    # github.com's refs and scans only what the push would send, and the ref line git sends.
    params="$(mg_sq credential.helper=) $(mg_sq "credential.helper=!$(mg_sq "$mg_helper")")"
    GIT_CONFIG_PARAMETERS=$params "$mg_hooks/pre-push" origin "$url" \
      <<<"refs/heads/$mg_branch $lsha refs/heads/$mg_branch ${rsha:-$zero}" ||
      mg_die "the push was refused by Mentat's pre-push hook; nothing sent"
    mg_cleanup
    printf 'mentat-git: dry run: would push %s (%s) to %s; nothing sent\n' "$mg_branch" "${lsha:0:7}" "$mg_slug"
    return 0
  fi
  # The pinned commit, to the explicit URL (no remote's pushurl), with no tags or submodules;
  # no + on the refspec, so github.com takes a fast-forward alone. git's output to standard error.
  # git's errors are kept to tell github.com's workflow refusal, which a token whose replies
  # name no scopes (a fine-grained token's) meets only here. Push permission is read again
  # first, right before the push, so access lost since the first read counts.
  mg_can_push
  if ! mg_git push --no-follow-tags --recurse-submodules=no "$url" "$lsha:refs/heads/$mg_branch" >&2 2>"$mg_tmp/push-errors"; then
    cat "$mg_tmp/push-errors" >&2
    ! grep -q 'to create or update workflow' "$mg_tmp/push-errors" || mg_workflow_refused "$wf"
    mg_die "the push was refused or failed (git's error, or Mentat's pre-push hook's, above); nothing pushed"
  fi
  cat "$mg_tmp/push-errors" >&2
  mg_cleanup
  printf 'mentat-git: pushed %s (%s) to %s\n' "$mg_branch" "${lsha:0:7}" "$mg_slug"
}

# mg_publish_body <empty-body flag>: reads the body from standard input alone, at most
# mg_body_max bytes, into a file in the temporary folder and mg_body. A body with no
# character but spaces is sent only with the flag, and then empty; the flag with a body
# refuses.
mg_publish_body() {
  local f=$mg_tmp/body size
  head -c $((mg_body_max + 1)) >"$f" || mg_die "could not read the body from standard input; nothing sent"
  size=$(wc -c <"$f") && [ "$(LC_ALL=C tr -d '\000' <"$f" | wc -c)" = "$size" ] ||
    mg_die "could not read the body, or it holds a NUL byte; nothing sent"
  [ "$size" -le "$mg_body_max" ] || mg_die "the body on standard input is longer than $mg_body_max bytes; nothing sent"
  if grep -q '[^[:space:]]' "$f"; then
    [ -z "$1" ] || mg_die "--empty-body was given with a body on standard input; nothing sent"
    mg_body=$(cat "$f" && printf x) || mg_die "could not read the body; nothing sent"
    mg_body=${mg_body%x}
  else
    [ -n "$1" ] || mg_die "the body on standard input is missing or blank (with --empty-body, an empty body is sent); nothing sent"
    : >"$f" || mg_die "could not empty the body; nothing sent"
    mg_body=""
  fi
}

mg_publish_pr() {
  local title=$1 draft=$2 base head_q n slug_lc reply=$mg_tmp/reply num link
  mg_public "the pull request title" "$title"
  [ -z "$mg_body" ] || mg_public "the pull request body" "$mg_body"
  # Origin's default branch, as github.com reports it, is the base.
  mg_read_repo
  base=$mg_default_branch
  if [ -z "$base" ] || ! mg_git check-ref-format "refs/heads/$base" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug; nothing sent"
  fi
  mg_not_default "$base"

  # Any open pull request whose head is this repository's branch of that name refuses.
  head_q=$(jq -rn --arg v "${mg_slug%%/*}:$mg_branch" '$v | @uri') || mg_die "could not encode the head branch; nothing sent"
  mg_gh "list the open pull requests of $mg_slug" api "repos/$mg_slug/pulls?state=open&head=$head_q&per_page=100"
  slug_lc=$(printf '%s' "$mg_slug" | mg_lower)
  n=$(jq -r --arg h "$mg_branch" --arg r "$slug_lc" \
    'if type == "array" then ([.[] | select(.head.ref == $h and ((.head.repo.full_name // "") | ascii_downcase) == $r) | .number] | first // "") else error("not a list") end' \
    "$reply" 2>/dev/null) || mg_die "could not read the open pull requests of $mg_slug; nothing sent"
  [ -z "$n" ] || mg_die "pull request #$n is already open from $mg_branch in $mg_slug; nothing sent"

  if [ -n "$mg_dry" ]; then
    mg_cleanup
    printf 'mentat-git: dry run: would open a %spull request from %s into %s in %s; nothing sent\n' "${draft:+draft }" "$mg_branch" "$base" "$mg_slug"
    return 0
  fi
  # The transport's write path checks the push permission and the title and body again.
  mg_gh "open a pull request from $mg_branch in $mg_slug" pr create -R "$mg_slug" ${draft:+--draft} \
    --title "$title" --body-file "$mg_tmp/body" --base "$base" --head "$mg_branch"
  IFS= read -r link <"$reply" || [ -n "$link" ] || link=""
  num=${link##*/pull/}
  # GitHub's link names the repository in its own letter case, which origin's URL may not.
  case "$(printf '%s' "$link" | mg_lower)" in "https://github.com/$slug_lc/pull/"?*) ;; *) num="" ;; esac
  case "$num" in '' | *[!0-9]*) mg_die "github.com answered with no pull request link; it may have opened one from $mg_branch" ;; esac
  mg_cleanup
  printf 'mentat-git: opened %spull request #%s: %s\n' "${draft:+draft }" "$num" "$link"
}

# mg_owner_ok <agent> <branch>: refuses when the branch's owner record names another agent; a
# branch with no owner record passes, as cleanup lets it.
mg_owner_ok() {
  local own=$mg_common/$mg_owners/$2 line
  { [ -e "$own" ] || [ -L "$own" ]; } || return 0
  { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
    mg_die "the owner record of $2 in $mg_common/$mg_owners cannot be read; $mg_nothing"
  [ "$line" = "agent $1" ] || mg_die "$2 belongs to the agent ${line#agent }, so only that agent writes to it; $mg_nothing"
}

# mg_pr_tie <number> <agent>: reads pull request <number> once, and refuses unless it is open,
# its head a branch of the repository itself that is not origin's default branch (as github.com
# reports it), main or master, and that branch has no owner record naming another agent. Sets
# mg_branch, mg_pr_head (its head commit), mg_pr_author (its author's login) and mg_pr_draft.
mg_pr_head="" mg_pr_author="" mg_pr_draft=""
mg_pr_tie() {
  local n=$1 f=$mg_tmp/pull state repo
  mg_gh "read pull request #$n of $mg_slug" api "repos/$mg_slug/pulls/$n"
  mv -f -- "$mg_tmp/reply" "$f" || mg_die "could not keep the reply in $mg_tmp; nothing sent"
  state=$(jq -r 'if type == "object" and (.state | type) == "string" then .state else "" end' "$f" 2>/dev/null) || state=""
  [ -n "$state" ] || mg_die "github.com's reply for pull request #$n of $mg_slug is not a pull request; nothing sent"
  [ "$state" = open ] || mg_die "pull request #$n is not open (its state is $state); nothing sent"
  repo=$(jq -r '.head.repo.full_name // "" | strings' "$f" 2>/dev/null) || repo=""
  [ "$(printf '%s' "$repo" | mg_lower)" = "$(printf '%s' "$mg_slug" | mg_lower)" ] ||
    mg_die "pull request #$n's head is not a branch of $mg_slug; nothing sent"
  mg_branch=$(jq -r '.head.ref // "" | strings' "$f" 2>/dev/null) || mg_branch=""
  mg_pr_head=$(jq -r '.head.sha // "" | strings' "$f" 2>/dev/null) || mg_pr_head=""
  mg_pr_author=$(jq -r '.user.login // "" | strings' "$f" 2>/dev/null) || mg_pr_author=""
  mg_pr_draft=$(jq -r 'if .draft == true then "yes" else "" end' "$f" 2>/dev/null) || mg_pr_draft=""
  { mg_git check-ref-format "refs/heads/$mg_branch" >/dev/null 2>&1 && mg_oid "$mg_pr_head"; } ||
    mg_die "github.com's reply for pull request #$n of $mg_slug names no head branch and commit; nothing sent"
  mg_read_repo
  [ -n "$mg_default_branch" ] || mg_die "github.com reports no default branch for $mg_slug; nothing sent"
  mg_not_default "$mg_default_branch"
  mg_owner_ok "$2" "$mg_branch"
}

# mg_pr_write <number> <comment id> <title given> <title> <body given> <sub>: the write by
# number, after mg_pr_tie, each title and body through the strict public-text check first.
mg_pr_write() {
  local n=$1 cid=$2 titled=$3 title=$4 bodied=$5 sub=$6 owner request link args kind
  case "$sub" in
    edit)
      [ -z "$titled" ] || mg_public "the pull request title" "$title"
      [ -z "$bodied" ] || mg_public "the pull request body" "$mg_body"
      args=(pr edit "$n" -R "$mg_slug")
      [ -z "$titled" ] || args+=(--title "$title")
      [ -z "$bodied" ] || args+=(--body-file "$mg_tmp/body")
      mg_gh "edit pull request #$n of $mg_slug" "${args[@]}"
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: edited pull request #%s: %s\n' "$n" "$link" ;;
    comment)
      mg_public "the comment" "$mg_body"
      mg_gh "comment on pull request #$n of $mg_slug" pr comment "$n" -R "$mg_slug" --body-file "$mg_tmp/body"
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: commented on pull request #%s: %s\n' "$n" "$link" ;;
    reply)
      mg_public "the reply" "$mg_body"
      mg_gh "reply in the review thread of comment $cid on pull request #$n of $mg_slug" \
        api --method POST "repos/$mg_slug/pulls/$n/comments/$cid/replies" -F "body=@$mg_tmp/body" --jq '.html_url // ""'
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: replied in the review thread on pull request #%s: %s\n' "$n" "$link" ;;
    close)
      mg_gh "close pull request #$n of $mg_slug" pr close "$n" -R "$mg_slug"
      mg_cleanup
      printf 'mentat-git: closed pull request #%s without merging\n' "$n" ;;
    ready)
      # The owner's kind first, as mentat status reads it: an organization is no single owner,
      # whose review is never requested; a kind that cannot be read stops before any write.
      kind=$(gh_call api "repos/$mg_slug" --jq '.owner.type // ""' 2>/dev/null) || kind=""
      case "$kind" in User | Organization) ;; *)
        mg_die "could not read who owns $mg_slug (a user or an organization) with the token in $mg_item; nothing sent" ;;
      esac
      [ -z "$mg_pr_draft" ] || mg_gh "mark pull request #$n of $mg_slug ready" pr ready "$n" -R "$mg_slug"
      # The repository owner's review, unless the owner wrote it or their latest submitted
      # review approved its head; a failed read of the reviews requests it.
      owner=${mg_slug%%/*} request=yes
      if [ "$kind" = Organization ]; then
        request=organization
      elif [ "$(printf '%s' "$mg_pr_author" | mg_lower)" = "$(printf '%s' "$owner" | mg_lower)" ]; then
        request=author
      elif gh_call api --paginate "repos/$mg_slug/pulls/$n/reviews?per_page=100" >"$mg_tmp/reviews" 2>/dev/null &&
        [ "$(jq -rs --arg o "$(printf '%s' "$owner" | mg_lower)" \
          'add // [] | map(select((.user.login // "" | ascii_downcase) == $o and .state != "PENDING")) | last | if . == null then "" else "\(.state) \(.commit_id)" end' \
          "$mg_tmp/reviews" 2>/dev/null)" = "APPROVED $mg_pr_head" ]; then
        request=approved
      fi
      if [ "$request" = yes ]; then
        gh_call pr edit "$n" -R "$mg_slug" --add-reviewer "$owner" >/dev/null ||
          mg_die "pull request #$n is ready, but github.com would not request the review of $owner (the line above says why)"
      fi
      mg_cleanup
      case "$request" in
        yes) printf 'mentat-git: marked pull request #%s ready; requested the review of %s\n' "$n" "$owner" ;;
        author) printf 'mentat-git: marked pull request #%s ready; its author is the owner, so no review is requested\n' "$n" ;;
        approved) printf 'mentat-git: marked pull request #%s ready; %s approved its head already\n' "$n" "$owner" ;;
        organization) printf 'mentat-git: marked pull request #%s ready; an organization owns %s, so it has no single owner whose review to request\n' "$n" "$mg_slug" ;;
      esac ;;
  esac
}

# mg_publish <account home> <push | create | edit | ready | close | comment | reply> <worktree or
# number> [<comment id>] <options>...: push takes an agent's worktree, create a branch and the others a
# pull request's number in the repository the current folder is in. No form merges.
mg_publish() {
  local home=$1 sub=$2 target=$3 cid="" agent="" dry="" title="" titled="" empty="" draft="" bodied="" t here
  shift 3
  if [ "$sub" = reply ]; then
    [ $# -ge 1 ] || mg_die "$mg_usage" 64
    cid=$1
    shift
  fi
  mg_expect=""
  while [ $# -gt 0 ]; do
    case "$sub:$1" in
      *:--agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
      push:--dry-run | create:--dry-run) [ -z "$dry" ] || mg_die "$mg_usage" 64; dry=yes; shift ;;
      push:--head) [ $# -ge 2 ] && [ -z "$mg_expect" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; mg_expect=$2; shift 2 ;;
      create:--title | edit:--title) [ $# -ge 2 ] && [ -z "$titled" ] || mg_die "$mg_usage" 64; title=$2 titled=yes; shift 2 ;;
      create:--empty-body) [ -z "$empty" ] || mg_die "$mg_usage" 64; empty=yes; shift ;;
      create:--draft) [ -z "$draft" ] || mg_die "$mg_usage" 64; draft=yes; shift ;;
      edit:--body) [ -z "$bodied" ] || mg_die "$mg_usage" 64; bodied=yes; shift ;;
      *) mg_die "$mg_usage" 64 ;;
    esac
  done
  [ -n "$agent" ] || mg_die "$mg_usage" 64
  case "$sub" in
    push) [ -n "$mg_expect" ] || mg_die "$mg_usage" 64 ;;
    create) [ -n "$titled" ] || mg_die "$mg_usage" 64 ;;
    edit) [ -n "$titled$bodied" ] || mg_die "$mg_usage" 64 ;;
  esac
  case "$sub" in
    push) ;;
    create) case "$target" in -*) mg_die "$mg_usage" 64 ;; esac ;;
    *) case "$target:${cid:-1}" in [1-9]*:[1-9]*) ;; *) mg_die "$mg_usage" 64 ;; esac
       case "$target$cid" in *[!0-9]*) mg_die "$mg_usage" 64 ;; esac ;;
  esac
  mg_nothing="nothing sent"
  # The lists first, before anything else is read or run.
  mg_publish_lists "$home"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing sent"
  [ "$sub" != push ] || mg_oid "$mg_expect" ||
    mg_die "the head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing sent"
  if [ -n "$titled" ]; then
    case "$title" in *[![:space:]]*) ;; *) mg_die "the title is empty; nothing sent" ;; esac
    case "$title" in *[[:cntrl:]]*) mg_die "the title must be one line, with no control character; nothing sent" ;; esac
    [ "${#title}" -le "$mg_title_max" ] || mg_die "the title is longer than $mg_title_max bytes; nothing sent"
  fi
  for t in curl security; do
    command -v "$t" >/dev/null 2>&1 || mg_die "$t is not on mentat-git's fixed PATH ($PATH); nothing sent"
  done
  mg_home=$home mg_dry=$dry
  case "$sub" in
    push)
      mg_target "$home" "$target"
      mg_env
      mg_check_repo
      [ -f "$mg_hooks/pre-push" ] && [ -x "$mg_hooks/pre-push" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
        mg_die "Mentat's git hooks are missing from $mg_hooks; nothing sent"
      mg_agent_tie "$agent"
      mg_owner_ok "$agent" "$mg_branch" ;;
    *)
      here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing sent"
      mg_checkout_holding "$home" "$here"
      mg_repo "$home" "$mg_found"
      mg_common=$mg_found/.git mg_gitdir=$mg_found/.git
      mg_env
      mg_check_repo
      # pr create's branch: a local branch of the repository, whose owner record, when it has
      # one, names the calling agent; its worktree may be gone.
      if [ "$sub" = create ]; then
        mg_git check-ref-format "refs/heads/$target" >/dev/null 2>&1 || mg_die "$mg_usage" 64
        mg_git rev-parse -q --verify "refs/heads/$target^{commit}" >/dev/null ||
          mg_die "the repository has no branch $target; nothing sent"
        mg_branch=$target
        mg_owner_ok "$agent" "$mg_branch"
      fi ;;
  esac
  mg_origin
  mg_no_http_credential
  case "$sub" in
    create) mg_publish_body "$empty" ;;
    comment | reply) mg_publish_body "" ;;
    edit) [ -z "$bodied" ] || mg_publish_body "" ;;
  esac

  mg_item="the Keychain item of service $mg_publish_service"
  mg_publish_helper
  "$mg_helper" check ||
    mg_die "no token could be read from $mg_item (it is missing, holds anything but a token, or the Keychain would not give it to mentat-git); nothing sent"
  # The transport reads and writes with the publisher token alone, its write checks reading
  # the word list in the account's own home.
  github_use_tokens "$mg_helper" "$mg_helper" "$home" || mg_die "could not select the token for Mentat's GitHub transport; nothing sent"
  mg_can_push
  # No credential helper but the token helper: none from the repository's config
  # (mg_check_repo refuses one), and git reads neither the user's nor the system's config.
  mg_args=(-c credential.helper= -c "credential.helper=!$(mg_sq "$mg_helper")" -c push.recurseSubmodules=no -c submodule.recurse=false)
  case "$sub" in
    push) mg_publish_push ;;
    create) mg_publish_pr "$title" "$draft" ;;
    *) mg_pr_tie "$target" "$agent"
       mg_pr_write "$target" "$cid" "$titled" "$title" "$bodied" "$sub" ;;
  esac
}
