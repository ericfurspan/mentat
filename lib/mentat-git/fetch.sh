# shellcheck shell=bash
# mentat-git fetch: the fetch with the read-only token.
# Sourced by lib/mentat-git.sh.

# mg_fetch_failed <what git was doing>: refuses after git could not read origin, with a line
# naming the agent's Keychain item, told by what github.com asked of the credential helper.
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
