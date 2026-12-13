# shellcheck shell=bash
# mentat-git fetch: origin's github.com repository and the fetch with the read-only token.
# Sourced by lib/mentat-git.sh.

# mg_origin: sets mg_slug to origin's github.com repository (owner/name), from origin's URL
# in the repository's config read as data, taking https://github.com/, ssh://git@github.com/
# and git@github.com: URLs. Refuses any other origin, and a
# url.<base>.insteadOf or pushInsteadOf in the repository's config whose base starts the
# https URL fetched, as git would rewrite even that explicit URL, or origin's URL as configured.
mg_slug=""
# How a refusal from here on ends: what was not done.
mg_nothing="nothing fetched"
mg_origin() {
  local url rest owner name f entries entry bad
  mg_slug=""
  if mg_config "$mg_gitdir/config.worktree" remote.origin.url || mg_config "$mg_common/config" remote.origin.url; then
    url=$mg_val
  else
    mg_die "the repository has no origin URL; $mg_nothing"
  fi
  # Neither origin's URL nor a rewrite's base is printed: either can hold a user name and token.
  bad="origin's URL is not a github.com repository as owner/name (https://github.com/, ssh://git@github.com/ or git@github.com:, then owner/name and nothing else); $mg_nothing"
  case "$url" in
    https://github.com/*) rest=${url#https://github.com/} ;;
    ssh://git@github.com/*) rest=${url#ssh://git@github.com/} ;;
    git@github.com:*) rest=${url#git@github.com:} ;;
    *) mg_die "$bad" ;;
  esac
  rest=${rest%/}
  rest=${rest%.git}
  case "$rest" in */*/* | */ | /*) mg_die "$bad" ;; */*) ;; *) mg_die "$bad" ;; esac
  owner=${rest%%/*} name=${rest#*/}
  case "$owner" in '' | -* | *- | *[!A-Za-z0-9-]*) mg_die "$bad" ;; esac
  case "$name" in '' | . | .. | *[!A-Za-z0-9._-]*) mg_die "$bad" ;; esac
  mg_slug=$owner/$name
  for f in "$mg_common/config" "$mg_gitdir/config.worktree"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^url\..*\.(insteadof|pushinsteadof)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      case "https://github.com/$mg_slug.git" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites https://github.com/$mg_slug.git with a url.<base>.insteadOf or pushInsteadOf in $f; $mg_nothing" ;;
      esac
      case "$url" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites origin's URL with a url.<base>.insteadOf or pushInsteadOf in $f; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_no_http_credential: refuses a repository whose config sets an HTTP header or cookie file,
# plain or for a URL, which git would send to github.com beside the token; refused rather
# than cleared, as a header for a URL may outrank one reset on the command line.
mg_no_http_credential() {
  local f entries entry
  for f in "$mg_common/config" "$mg_gitdir/config.worktree"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^http\.(.*\.)?(extraheader|cookiefile)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      case "${entry%%$'\t'*}" in
        *.extraheader) mg_die "the repository's config sets an HTTP header (http.extraHeader) in $f, which mentat-git refuses; $mg_nothing" ;;
        *.cookiefile) mg_die "the repository's config sets an HTTP cookie file (http.cookieFile) in $f, which mentat-git refuses; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_fetch_failed <what git was doing>: refuses after git could not read origin, with a line
# naming the agent's Keychain item, told by what github.com asked of the credential helper.
mg_item=""
mg_fetch_failed() {
  if [ -e "$mg_tmp/offered" ]; then
    mg_die "github.com refused the read-only token in $mg_item while git $1 (the token is rejected or expired, or cannot read $mg_slug); nothing fetched"
  elif [ -e "$mg_tmp/asked" ]; then
    mg_die "github.com asked for a credential for $mg_slug (a private repository) while git $1, and $mg_item is missing or holds no token; nothing fetched"
  fi
  mg_die "git could not reach $mg_slug on github.com while it $1, and github.com did not ask for the token in $mg_item (git's error above); nothing fetched"
}

mg_fetch() {
  local home=$1 agent=$2 here repo url advert def cur
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_origin
  mg_no_http_credential
  url=https://github.com/$mg_slug.git
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_fetch_helper "$agent"

  # Origin's default branch, as github.com reports it.
  advert=$(mg_git ls-remote --symref "$url" HEAD) || mg_fetch_failed "read origin's default branch"
  def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -z "$def" ] || ! mg_git check-ref-format "refs/heads/$def" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug (it may have no branches); nothing fetched"
  fi

  # Branches only, into origin's remote-tracking refs, all or none, pruning those of branches
  # github.com no longer has; git's output to standard error.
  mg_git fetch --atomic --prune --no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance \
    "$url" '+refs/heads/*:refs/remotes/origin/*' >&2 || mg_fetch_failed "fetched its branches"
  mg_git rev-parse -q --verify "refs/remotes/origin/$def^{commit}" >/dev/null ||
    mg_die "fetched $mg_slug, but not its default branch $def, so origin's default branch is not recorded"
  cur=$(mg_git symbolic-ref -q refs/remotes/origin/HEAD) || cur=""
  if [ "$cur" != "refs/remotes/origin/$def" ]; then
    mg_git symbolic-ref -m "mentat-git fetch: origin's default branch" refs/remotes/origin/HEAD "refs/remotes/origin/$def" ||
      mg_die "fetched $mg_slug, but could not record its default branch $def as origin/HEAD"
  fi
  mg_cleanup
  printf 'mentat-git: fetched %s into refs/remotes/origin/, its default branch %s\n' "$mg_slug" "$def"
}

# mg_fetch_helper <agent>: writes git's credential helper into the temporary folder and sets
# mg_args so mg_git fetches with it alone: for https github.com alone, it reads the agent's
# read-only token from the Keychain, with no HOME so security finds the account's own
# keychains, and gives it to git through git's pipe, so the token is in no file, argument or
# environment variable. It notes that it was asked, and that it gave a token, for
# mg_fetch_failed.
mg_fetch_helper() {
  local agent=$1 helper=$mg_tmp/credential-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf '[ "$1" = get ] || exit 0\n'
    printf 'protocol="" host=""\n'
    printf 'while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '  case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf 'done\n'
    printf '[ "$protocol" = https ] && [ "$host" = github.com ] || exit 0\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/asked")"
    printf 'token=$(unset HOME; security find-generic-password -s %s -a %s -w 2>/dev/null) || exit 0\n' \
      "$(mg_sq "$mg_keychain_service")" "$(mg_sq "$agent")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 0 ;; esac\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/offered")"
    printf 'printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token"\n'
  } >"$helper" || mg_die "could not write the credential helper in $mg_tmp; nothing fetched"
  chmod 700 "$helper" || mg_die "could not make the credential helper in $mg_tmp runnable; nothing fetched"
  # No other helper: none from the repository's config (mg_check_repo refuses one), and git
  # reads neither the user's nor the system's config here.
  mg_args=(-c credential.helper= -c "credential.helper=!$(mg_sq "$helper")"
    -c fetch.recurseSubmodules=false -c submodule.recurse=false -c fetch.writeCommitGraph=false)
}
