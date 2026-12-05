# shellcheck shell=bash
# The publish check (used by reviews) and `mentat publish` (push, pr, edit, ready,
# comment). Reports a public-text hit by category only, never the match. Sourced by
# bin/mentat.

# shellcheck source=lib/public-text-match.sh
. "${BASH_SOURCE[0]%/*}/public-text-match.sh" || return 1
# publish_hit reads the repository's visibility through the GitHub transport.
# shellcheck source=lib/github.sh
. "${BASH_SOURCE[0]%/*}/github.sh" || return 1

PRIVATE_WORDS="$HOME/.config/mentat/private-words"
PUBLISH_REPOS="$HOME/.config/mentat/publish-repos"
PUBLISH_KEYCHAIN_SERVICE="mentat-publish-github"

# Prints the category of the first hit in text $1, or returns 1 with none. Each line
# of the word list is a fixed string, ignoring case. A line starting with exact:
# matches the rest only in that case and as a whole word, bounded by a character
# that is not a letter, digit or underscore or by the text's edge, so one whose
# first or last character is not a letter, digit or underscore can miss. Blank
# lines, lines starting with # and a line that is only exact: are skipped. A missing
# or unreadable list counts as empty. Here-strings, not pipes: under pipefail,
# grep -q stopping early on long text would read as no hit.
# For local paths it matches only this machine's home, ignoring case, as a substring
# anywhere in the text. It differs from the mentat-public-text hook's matcher in two
# ways, on purpose: it does not take the hook's rule for other users' home folders,
# accepting that gap so a review reply is not held where it cannot be reworded and
# retried, and its home match is unanchored where the hook's is a bounded path.
# tests/private-match.sh runs both over the same text.
private_text() {
  local words exact
  if grep -aiqF -e "$HOME" <<<"$1"; then printf 'a local path'; return 0; fi
  words=$(grep -v -e '^[[:space:]]*$' -e '^#' -e '^exact:' "$PRIVATE_WORDS" 2>/dev/null)
  exact=$(sed -n 's/^exact:\(..*\)$/\1/p' "$PRIVATE_WORDS" 2>/dev/null)
  if { [ -n "$words" ] && grep -aiqF -e "$words" <<<"$1"; } ||
    { [ -n "$exact" ] && grep -aqFw -e "$exact" <<<"$1"; }; then
    printf 'a configured private name'; return 0
  fi
  return 1
}

# Prints the category when text $1 must not go to repository $2 (owner/name, or empty
# for this checkout's) without a look, or returns 1. A private repository's own names
# are expected in its text. A failed lookup counts as public, and only a hit looks.
publish_hit() {
  local hit
  hit=$(private_text "$1") || return 1
  [ "$(gh_call repo view ${2:+"$2"} --json isPrivate --jq .isPrivate 2>/dev/null)" != true ] || return 1
  printf '%s' "$hit"
}

# For a review about to post comment text $1 on repository $2: on a hit, keeps the
# comment in a private file and prints the sentence that names the file and the
# category. Returns 1 with no hit.
held_comment() {
  local hit kept
  hit=$(publish_hit "$1" "$2") || return 1
  if kept=$(mktemp "${TMPDIR:-/tmp}/mentat-held-comment.XXXXXX") && printf '%s\n' "$1" >"$kept"; then
    printf 'the comment holds %s, so it was not posted; the maintainer can read it at %s' "$hit" "$kept"
  else
    printf 'the comment holds %s, so it was not posted, and it could not be kept' "$hit"
  fi
}

# --- mentat publish ---

PUBLISH_USAGE="usage: mentat publish push <branch> --worktree <path> [--dry-run] | mentat publish pr --head <branch> --title-file <file> --body-file <file> [--draft] [--base <base>] [--worktree <path>] [--dry-run] | mentat publish edit <pull request number> [--title-file <file>] [--body-file <file>] [--worktree <path>] [--dry-run] | mentat publish ready <pull request number> [--worktree <path>] [--dry-run] | mentat publish comment <pull request number> --body-file <file> [--worktree <path>] [--dry-run]"

pub_tmp=""
pub_token_loaded=no
pub_http_code=""
pub_resp_file=""
pub_api_err=""
pub_wt=""
pub_repo=""
pub_owner=""
pub_hooks_dir=""
pub_dry_run=no
pub_repo_read=no
pub_private=""
pub_default_branch=""

publish_cleanup() {
  if [ -n "${pub_tmp:-}" ]; then
    rm -rf "$pub_tmp"
    pub_tmp=""
  fi
}

publish_init_tmp() {
  [ -z "$pub_tmp" ] || return 0
  pub_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mentat-publish.XXXXXX") || die "could not create temporary folder for mentat publish" 1
  chmod 700 "$pub_tmp" || { publish_cleanup; die "could not secure temporary folder for mentat publish" 1; }
  trap publish_cleanup EXIT
  trap 'publish_cleanup; exit 130' INT
  trap 'publish_cleanup; exit 143' TERM
  trap 'publish_cleanup; exit 129' HUP
}

# Loads the dedicated publisher token from macOS Keychain into chmod-600 temp files
# (never passed in argv, exported in env, printed, or exposed to bash xtrace).
publish_load_token() {
  local tok="" token_q bs=\\ xtrace_on=no fail_msg=""
  [ "$pub_token_loaded" != yes ] || return 0
  command -v security >/dev/null 2>&1 || die "security is not installed to read Keychain service $PUBLISH_KEYCHAIN_SERVICE; nothing published" 1
  publish_init_tmp
  case $- in *x*) xtrace_on=yes; set +x ;; esac
  if ! tok=$(security find-generic-password -s "$PUBLISH_KEYCHAIN_SERVICE" -w 2>/dev/null); then
    fail_msg="could not read the publisher token from Keychain service $PUBLISH_KEYCHAIN_SERVICE; nothing published"
  else
    case "$tok" in
      '' | *$'\n'* | *$'\r'* | *'"'* | *"$bs"*)
        fail_msg="the publisher token from Keychain service $PUBLISH_KEYCHAIN_SERVICE is empty or invalid; nothing published" ;;
      *)
        (
          umask 077
          printf '%s\n' "$tok" >"$pub_tmp/token" &&
          {
            printf 'header = "Authorization: Bearer %s"\n' "$tok"
            printf 'header = "Accept: application/vnd.github+json"\n'
            printf 'header = "X-GitHub-Api-Version: 2022-11-28"\n'
            printf 'header = "User-Agent: mentat-publish"\n'
          } >"$pub_tmp/curl.cfg"
        ) || fail_msg="could not prepare the publisher credentials; nothing published"
        ;;
    esac
  fi
  unset tok
  [ "$xtrace_on" = no ] || set -x
  [ -z "$fail_msg" ] || die "$fail_msg" 1
  token_q=$(printf %q "$pub_tmp/token")
  (
    umask 077
    cat >"$pub_tmp/cred-helper" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = get ] || exit 0
host=""
while IFS='=' read -r k v; do
  [ -n "\$k" ] || break
  [ "\$k" != host ] || host=\$v
done
[ "\$host" = github.com ] || exit 0
printf 'username=x-access-token\n'
printf 'password=%s\n' "\$(cat $token_q)"
EOF
  ) || die "could not prepare the git credential helper; nothing published" 1
  chmod 700 "$pub_tmp/cred-helper" || die "could not secure the git credential helper; nothing published" 1
  pub_token_loaded=yes
}

# Calls GitHub API ($1 method, $2 url, optional $3 JSON body). Sets pub_http_code,
# pub_resp_file, and pub_api_err on failure. Never passes the token in argv. A dry run
# that reaches anything but a read stops here.
publish_api() {
  local method=$1 url=$2 body=${3:-} has_body=${3+yes} rc=0 msg=""
  [ "$pub_dry_run" != yes ] || [ "$method" = GET ] || die "dry run reached a $method request; nothing sent" 1
  command -v curl >/dev/null 2>&1 || die "curl is not installed; nothing published" 1
  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing published" 1
  publish_load_token
  pub_resp_file="$pub_tmp/resp.json"
  pub_api_err=""
  if [ "$has_body" = yes ]; then
    (umask 077; printf '%s' "$body" >"$pub_tmp/req.json") || die "could not write API request payload" 1
    pub_http_code=$(curl -sS -K "$pub_tmp/curl.cfg" -X "$method" \
      -H "Content-Type: application/json" \
      --data-binary "@$pub_tmp/req.json" \
      -o "$pub_resp_file" -w '%{http_code}' "$url" 2>"$pub_tmp/curl.err") || rc=$?
  else
    pub_http_code=$(curl -sS -K "$pub_tmp/curl.cfg" -X "$method" \
      -o "$pub_resp_file" -w '%{http_code}' "$url" 2>"$pub_tmp/curl.err") || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    pub_api_err="curl failed (exit $rc)"
    return 1
  fi
  case "$pub_http_code" in
    2[0-9][0-9]) return 0 ;;
  esac
  msg=$(jq -r 'if type == "object" and (.message | type) == "string" then .message else empty end' "$pub_resp_file" 2>/dev/null)
  pub_api_err="HTTP ${pub_http_code:-unknown}${msg:+: $msg}"
  return 1
}

# Validates a GitHub owner login (alphanumeric and internal hyphens, no dots or underscores).
publish_valid_owner() {
  case "$1" in
    '' | -* | *- | *[!A-Za-z0-9-]*) return 1 ;;
  esac
  return 0
}

# Validates a GitHub repository name segment.
publish_valid_repo_name() {
  case "$1" in
    '' | . | .. | *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# Resolves worktree path $1 to pub_wt, pub_repo (owner/name), pub_owner.
# Reads the raw remote.origin.url config value (ignoring local insteadOf rewrites)
# and accepts only github.com HTTPS or SSH URLs.
publish_resolve_repo() {
  local dir=$1 url rest owner name
  [ -d "$dir" ] || die "worktree folder does not exist: $dir" 1
  if ! pub_wt=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || [ -z "$pub_wt" ]; then
    die "not inside a git worktree: $dir" 1
  fi
  if ! url=$(git -C "$pub_wt" config --get remote.origin.url 2>/dev/null) || [ -z "$url" ]; then
    die "could not read origin remote URL in $pub_wt" 1
  fi
  case "$url" in
    https://github.com/*) rest=${url#https://github.com/} ;;
    ssh://git@github.com/*) rest=${url#ssh://git@github.com/} ;;
    git@github.com:*) rest=${url#git@github.com:} ;;
    *) die "origin remote is not a github.com repository; nothing published" 1 ;;
  esac
  rest=${rest%/}
  rest=${rest%.git}
  case "$rest" in
    */*/* | */ | /*) die "could not parse owner/repo from origin remote; nothing published" 1 ;;
    */*) owner=${rest%%/*} name=${rest#*/} ;;
    *) die "could not parse owner/repo from origin remote; nothing published" 1 ;;
  esac
  if ! publish_valid_owner "$owner" || ! publish_valid_repo_name "$name"; then
    die "could not parse owner/repo from origin remote; nothing published" 1
  fi
  pub_owner=$owner pub_repo="$owner/$name"
}

# Enforces ~/.config/mentat/publish-repos (fails closed when missing, unreadable, empty,
# invalid or unlisted).
publish_check_allowlist() {
  local repo=$1 want_lc raw raw_bytes clean_bytes entry entry_lc o r count=0 matched=no cr=$'\r'
  # shellcheck disable=SC2088 # Display path in user-facing error messages, not expanded
  local allow_label='~/.config/mentat/publish-repos'
  [ -n "${HOME:-}" ] || die "$allow_label cannot be read because HOME is unset; mentat publish refuses every repository" 1
  { [ -e "$PUBLISH_REPOS" ] || [ -L "$PUBLISH_REPOS" ]; } ||
    die "$allow_label is missing; mentat publish refuses every repository until an allowlist is configured" 1
  [ -f "$PUBLISH_REPOS" ] && [ -r "$PUBLISH_REPOS" ] ||
    die "$allow_label is unreadable; mentat publish refuses every repository" 1
  raw_bytes=$(wc -c <"$PUBLISH_REPOS" 2>/dev/null) ||
    die "$allow_label is unreadable; mentat publish refuses every repository" 1
  clean_bytes=$(LC_ALL=C tr -d '\0' <"$PUBLISH_REPOS" 2>/dev/null | wc -c) ||
    die "$allow_label is unreadable; mentat publish refuses every repository" 1
  [ "${raw_bytes//[[:space:]]/}" = "${clean_bytes//[[:space:]]/}" ] ||
    die "$allow_label contains NUL bytes; use exact owner/repo names" 1
  raw=$(cat "$PUBLISH_REPOS" 2>/dev/null && printf x) ||
    die "$allow_label is unreadable; mentat publish refuses every repository" 1
  raw=${raw%x}
  want_lc=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r entry || [ -n "$entry" ]; do
    entry=${entry%"$cr"}
    case "$entry" in
      *[![:space:]]*) ;;
      *) continue ;;
    esac
    case "$entry" in
      '#'*) continue ;;
    esac
    count=$((count + 1))
    case "$entry" in
      */*/* | */ | /*) die "$allow_label contains an invalid entry ($entry); use exact owner/repo names" 1 ;;
      */*) o=${entry%%/*} r=${entry#*/} ;;
      *) die "$allow_label contains an invalid entry ($entry); use exact owner/repo names" 1 ;;
    esac
    if ! publish_valid_owner "$o" || ! publish_valid_repo_name "$r"; then
      die "$allow_label contains an invalid entry ($entry); use exact owner/repo names" 1
    fi
    entry_lc=$(printf '%s' "$entry" | tr '[:upper:]' '[:lower:]')
    if [ "$entry_lc" = "$want_lc" ]; then matched=yes; fi
  done <<<"$raw"
  [ "$count" -gt 0 ] || die "$allow_label is empty; mentat publish refuses every repository until an allowlist is configured" 1
  [ "$matched" = yes ] || die "repository $repo is not in $allow_label; nothing published" 1
}

# Reads repository $pub_repo with the publisher token, once, into pub_private ("true"
# only when GitHub says so) and pub_default_branch. A real run and its dry run both
# make this read, so a missing or rejected token or an unreadable repository fails
# both alike.
publish_read_repo() {
  [ "$pub_repo_read" != yes ] || return 0
  if ! publish_api GET "https://api.github.com/repos/$pub_repo"; then
    [ "$pub_http_code" != 401 ] ||
      die "GitHub rejected the publisher token from Keychain service $PUBLISH_KEYCHAIN_SERVICE ($pub_api_err); nothing published" 1
    die "could not read repository $pub_repo ($pub_api_err); nothing published" 1
  fi
  pub_private=$(jq -r 'if type == "object" and .private == true then "true" else "false" end' "$pub_resp_file" 2>/dev/null) || pub_private=""
  pub_default_branch=$(jq -r 'if type == "object" and (.default_branch | type) == "string" then .default_branch else empty end' "$pub_resp_file" 2>/dev/null) || pub_default_branch=""
  pub_repo_read=yes
}

# Runs the strict public-text matcher on $2 (described by $1) for repository $pub_repo.
# An unreadable ~/.config/mentat/private-words always fails closed. A hit passes only
# when publish_read_repo found the repository private. Never prints the matched text.
publish_check_text() {
  local label=$1 text=$2 hit rc=0
  hit=$(public_text_match "${HOME:-}" "$text" strict) || rc=$?
  [ "$rc" -ne 1 ] || return 0
  if [ "$rc" -eq 2 ]; then
    die "$label could not be checked because ~/.config/mentat/private-words is unreadable; nothing published" 1
  fi
  publish_read_repo
  [ "$pub_private" != true ] || return 0
  die "$label for a public repository holds $hit; nothing published" 1
}

# Prints $1 single-quoted for GIT_CONFIG_PARAMETERS, as git -c passes it to hooks.
publish_sq() {
  local s=$1 out=""
  while :; do
    case "$s" in
      *\'*) out="$out${s%%\'*}'\\''"; s=${s#*\'} ;;
      *) out="$out$s"; break ;;
    esac
  done
  printf "'%s'" "$out"
}

# Reads a single-line non-blank title from file $1 into caller's pub_title.
publish_read_title() {
  local f=$1 raw cr=$'\r'
  [ -f "$f" ] && [ -r "$f" ] || die "could not read title file: $f" 1
  raw=$(cat "$f" && printf x) || die "could not read title file: $f" 1
  raw=${raw%x}
  while :; do
    case "$raw" in
      *$'\n') raw=${raw%$'\n'} ;;
      *"$cr") raw=${raw%"$cr"} ;;
      *) break ;;
    esac
  done
  # A pattern, not a pipe into grep -q, which under pipefail can stop early and fail.
  case "$raw" in *[![:space:]]*) ;; *) die "title file is empty: $f" 1 ;; esac
  case "$raw" in
    *$'\n'* | *"$cr"*) die "title file must hold a single line: $f" 1 ;;
  esac
  pub_title=$raw
}

# Reads body text from file $1 into caller's pub_body. When $2 is "nonblank", refuses
# empty or whitespace-only content.
publish_read_body() {
  local f=$1 req=${2:-} raw
  [ -f "$f" ] && [ -r "$f" ] || die "could not read body file: $f" 1
  raw=$(cat "$f" && printf x) || die "could not read body file: $f" 1
  raw=${raw%x}
  if [ "$req" = nonblank ]; then
    case "$raw" in *[![:space:]]*) ;; *) die "body file is empty: $f" 1 ;; esac
  fi
  pub_body=$raw
}

# Resolves the running Mentat's own git hooks folder (from bin/mentat's root) into
# pub_hooks_dir, ignoring MENTAT_GIT_HOOKS_DIR and any configured core.hooksPath
# (GIT_CONFIG_* included), and fails closed if missing or not a Mentat copy. Called
# directly (not in a subshell) so die exits immediately.
publish_resolve_hooks_dir() {
  local h=""
  pub_hooks_dir=""
  # shellcheck disable=SC2154 # root, Mentat's folder, is set by bin/mentat.
  if [ -n "${root:-}" ]; then
    h="${root%/}/git-hooks/hooks"
  fi
  if [ -z "$h" ] || [ ! -f "$h/pre-push" ] || [ ! -x "$h/pre-push" ] || ! git_hooks_copy "${h%/*}"; then
    die "Mentat's git pre-push hook is missing or not executable (${h:-unset}); nothing pushed" 1
  fi
  pub_hooks_dir=$h
}

# Refuses when a url.<base>.insteadOf or url.<base>.pushInsteadOf value in any git
# config scope of $pub_wt is a prefix of URL $1: git applies both even to an explicit
# URL, which would send the push with other credentials or to another repository.
publish_check_no_rewrite() {
  local url=$1 entry value
  while IFS= read -r -d '' entry; do
    value=${entry#*$'\n'}
    case "$url" in
      "$value"*) die "git config has a url rewrite (insteadOf or pushInsteadOf) that changes $url; remove it to use mentat publish push; nothing pushed" 1 ;;
    esac
  done < <(git -C "$pub_wt" config -z --get-regexp '^url\..*\.(insteadof|pushinsteadof)$' 2>/dev/null)
}

# Refuses when any git config scope of $pub_wt defines a config-based pre-push hook
# (hook.<name>.event = pre-push): Git 2.54+ runs those hooks during git push even when
# core.hooksPath is pinned to Mentat's own hooks folder.
publish_check_no_config_hooks() {
  local entry value
  while IFS= read -r -d '' entry; do
    value=${entry#*$'\n'}
    if [ "$value" = pre-push ]; then
      die "git config defines a config-based pre-push hook (hook.<name>.event); remove it to use mentat publish push; nothing pushed" 1
    fi
  done < <(git -C "$pub_wt" config -z --get-regexp '^hook\..*\.event$' 2>/dev/null)
}

publish_push() {
  local usage="usage: mentat publish push <branch> --worktree <path> [--dry-run]"
  local branch="" wt_arg="" dry_run=no st cur local_def lsha rsha advert remote_def have msgs common helper
  while [ $# -gt 0 ]; do
    case "$1" in
      --worktree)
        [ $# -ge 2 ] && [ -z "$wt_arg" ] || die "$usage" 64
        wt_arg=$2; shift 2 ;;
      --dry-run)
        [ "$dry_run" = no ] || die "$usage" 64
        dry_run=yes; shift ;;
      -*) die "$usage" 64 ;;
      *)
        [ -z "$branch" ] || die "$usage" 64
        branch=$1; shift ;;
    esac
  done
  [ -n "$branch" ] && [ -n "$wt_arg" ] || die "$usage" 64
  git check-ref-format "refs/heads/$branch" || die "$usage" 64
  pub_dry_run=$dry_run

  publish_resolve_repo "$wt_arg"
  publish_check_allowlist "$pub_repo"
  publish_resolve_hooks_dir

  # Refuse a dirty worktree (staged, unstaged, or untracked, ignoring showUntrackedFiles),
  # without the optional index refresh status would otherwise write back.
  if ! st=$(git --no-optional-locks -C "$pub_wt" status --porcelain --untracked-files=all 2>/dev/null); then
    die "could not read git status in $pub_wt; nothing pushed" 1
  fi
  [ -z "$st" ] || die "worktree $pub_wt is dirty; commit or clean changes before pushing" 1

  # Refuse pushing the default branch (main, master, or origin/HEAD).
  local_def=$(git -C "$pub_wt" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)
  local_def=${local_def#refs/remotes/origin/}
  case "$branch" in
    main | master) die "refused: $branch is a default branch; nothing pushed" 1 ;;
  esac
  if [ -n "$local_def" ] && [ "$branch" = "$local_def" ]; then
    die "refused: $branch is origin's default branch; nothing pushed" 1
  fi

  # Verify the branch exists and is checked out in the given worktree.
  git -C "$pub_wt" show-ref --verify --quiet "refs/heads/$branch" || die "local branch $branch does not exist in $pub_wt; nothing pushed" 1
  cur=$(git -C "$pub_wt" symbolic-ref -q --short HEAD 2>/dev/null)
  [ "$cur" = "$branch" ] || die "worktree $pub_wt is on ${cur:-detached HEAD}, not $branch; nothing pushed" 1
  lsha=$(git -C "$pub_wt" rev-parse --verify -q "refs/heads/$branch") || die "could not resolve $branch in $pub_wt; nothing pushed" 1

  publish_check_no_rewrite "https://github.com/$pub_repo.git"
  publish_check_no_config_hooks
  # The real push and its dry run share every read and check below, with the token.
  publish_read_repo
  publish_check_text "branch name" "$branch"

  helper="!$(printf %q "$pub_tmp/cred-helper")"
  if ! advert=$(GIT_TERMINAL_PROMPT=0 git -C "$pub_wt" \
    -c credential.helper= \
    -c "credential.helper=$helper" \
    ls-remote --symref "https://github.com/$pub_repo.git" 2>/dev/null); then
    die "could not read remote refs for $pub_repo; nothing pushed" 1
  fi
  remote_def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -n "$remote_def" ] && [ "$branch" = "$remote_def" ]; then
    die "refused: $branch is the default branch of $pub_repo; nothing pushed" 1
  fi
  if [ -z "$remote_def" ] && printf '%s\n' "$advert" | awk '$2 ~ /^refs\/heads\// { f = 1 } END { exit f }'; then
    die "refused: $pub_repo has no branches yet, so pushing $branch would create its default branch; nothing pushed" 1
  fi

  rsha=$(printf '%s\n' "$advert" | awk -v r="refs/heads/$branch" '$2 == r { print $1; exit }')
  if [ -n "$rsha" ]; then
    if ! git -C "$pub_wt" cat-file -e "$rsha^{commit}" 2>/dev/null ||
      ! git -C "$pub_wt" merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null; then
      die "push to $branch is not a fast-forward (remote is at $rsha); nothing pushed" 1
    fi
  fi

  have=$(printf '%s\n' "$advert" | awk '$1 ~ /^[0-9a-f]+$/ && length($1) >= 40 { print $1 }' | sort -u |
    git -C "$pub_wt" cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null |
    awk '$2 == "commit" || $2 == "tag" { print "^" $1 }') || have=""
  # shellcheck disable=SC2086 # $have is a list of ^<sha> exclusions
  msgs=$(printf '%s\n' "$lsha" $have | git -C "$pub_wt" log --format=%B --stdin --) ||
    die "could not list outgoing commit messages for $branch; nothing pushed" 1
  publish_check_text "outgoing commit message(s)" "$msgs"

  if [ "$dry_run" = yes ]; then
    common=$(git -C "$pub_wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    [ -z "$common" ] || common=$(unset CDPATH; cd "$common" 2>/dev/null && pwd -P) || :
    # Mentat's own pre-push checks run as git push runs them: with the credential the
    # push gives them through GIT_CONFIG_PARAMETERS, so the hook reads the remote's refs
    # and scans only what the remote lacks, and with the ref line git would send.
    # MENTAT_OWN_HOOK skips the repository's own hooks (such as Git LFS upload).
    # MENTAT_PUBLISH_PUSH, set for the real push too, makes the hook refuse when it
    # cannot read the remote's refs rather than scan the whole history.
    if ! (cd "$pub_wt" && GIT_TERMINAL_PROMPT=0 MENTAT_PUBLISH_PUSH=1 \
      GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS:+$GIT_CONFIG_PARAMETERS }'credential.helper=' $(publish_sq "credential.helper=$helper")" \
      MENTAT_OWN_HOOK="pre-push $common" \
      "$pub_hooks_dir/pre-push" origin "https://github.com/$pub_repo.git" \
      <<<"refs/heads/$branch $lsha refs/heads/$branch ${rsha:-0000000000000000000000000000000000000000}"); then
      die "Mentat's git pre-push hook refused $branch; nothing pushed" 1
    fi
    printf 'dry-run: would push branch %s (%s) to %s; nothing sent\n' "$branch" "${lsha:0:7}" "$pub_repo"
    return 0
  fi

  # Push the pinned commit $lsha directly to the allowlisted GitHub URL (never to
  # remote "origin", whose pushurl config may hold extra destinations), with no tags,
  # which push.followTags would otherwise add, and no submodules, which
  # push.recurseSubmodules would push to remotes the allowlist never checked (or, set
  # to "only", push instead of the branch).
  if ! GIT_TERMINAL_PROMPT=0 MENTAT_PUBLISH_PUSH=1 git -C "$pub_wt" \
    -c credential.helper= \
    -c "credential.helper=$helper" \
    -c "core.hooksPath=$pub_hooks_dir" \
    push --no-follow-tags --recurse-submodules=no "https://github.com/$pub_repo.git" "$lsha:refs/heads/$branch"; then
    die "git push of $branch to $pub_repo failed" 1
  fi
  git -C "$pub_wt" update-ref "refs/remotes/origin/$branch" "$lsha" >/dev/null 2>&1 || :
  printf 'pushed branch %s (%s) to %s\n' "$branch" "${lsha:0:7}" "$pub_repo"
}

publish_pr() {
  local usage="usage: mentat publish pr --head <branch> --title-file <file> --body-file <file> [--draft] [--base <base>] [--worktree <path>] [--dry-run]"
  local head="" title_file="" body_file="" draft=false base="" wt_arg="." dry_run=no
  local pub_title="" pub_body="" head_q existing_num payload pr_num pr_url
  while [ $# -gt 0 ]; do
    case "$1" in
      --head) [ $# -ge 2 ] && [ -z "$head" ] || die "$usage" 64; head=$2; shift 2 ;;
      --title-file) [ $# -ge 2 ] && [ -z "$title_file" ] || die "$usage" 64; title_file=$2; shift 2 ;;
      --body-file) [ $# -ge 2 ] && [ -z "$body_file" ] || die "$usage" 64; body_file=$2; shift 2 ;;
      --draft) [ "$draft" = false ] || die "$usage" 64; draft=true; shift ;;
      --base) [ $# -ge 2 ] && [ -z "$base" ] || die "$usage" 64; base=$2; shift 2 ;;
      --worktree) [ $# -ge 2 ] || die "$usage" 64; wt_arg=$2; shift 2 ;;
      --dry-run) [ "$dry_run" = no ] || die "$usage" 64; dry_run=yes; shift ;;
      *) die "$usage" 64 ;;
    esac
  done
  [ -n "$head" ] && [ -n "$title_file" ] && [ -n "$body_file" ] || die "$usage" 64
  git check-ref-format "refs/heads/$head" || die "$usage" 64
  [ -z "$base" ] || git check-ref-format "refs/heads/$base" || die "$usage" 64
  pub_dry_run=$dry_run

  publish_resolve_repo "$wt_arg"
  publish_check_allowlist "$pub_repo"
  publish_read_title "$title_file"
  publish_read_body "$body_file"

  if [ -z "$base" ]; then
    base=$(git -C "$pub_wt" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)
    base=${base#refs/remotes/origin/}
    if [ -z "$base" ]; then
      publish_read_repo
      base=$pub_default_branch
    fi
    [ -n "$base" ] || die "could not determine base branch (pass --base <branch>); nothing published" 1
  fi
  [ "$head" != "$base" ] || die "head branch and base branch are both $head; nothing published" 1

  publish_check_text "pull request title" "$pub_title"
  publish_check_text "pull request body" "$pub_body"
  publish_read_repo

  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing published" 1
  head_q=$(jq -rn --arg v "$pub_owner:$head" '$v | @uri') || die "could not encode head branch" 1
  if ! publish_api GET "https://api.github.com/repos/$pub_repo/pulls?state=open&head=$head_q&per_page=100"; then
    die "could not check open pull requests in $pub_repo ($pub_api_err); nothing published" 1
  fi
  existing_num=$(jq -r --arg h "$head" --arg b "$base" \
    '([.[] | select(.head.ref == $h and .base.ref == $b)] | first | .number) // empty' "$pub_resp_file" 2>/dev/null)

  # The request body is built before the dry run stops, so a dry run builds what its real run sends.
  if [ -n "$existing_num" ]; then
    payload=$(jq -n --arg t "$pub_title" --arg b "$pub_body" '{title: $t, body: $b}') || die "could not build update payload" 1
  else
    payload=$(jq -n --arg t "$pub_title" --arg b "$pub_body" --arg h "$head" --arg base "$base" --argjson d "$draft" \
      '{title: $t, body: $b, head: $h, base: $base, draft: $d}') || die "could not build pull request payload" 1
  fi

  if [ "$dry_run" = yes ]; then
    if [ -n "$existing_num" ]; then
      printf 'dry-run: would update pull request #%s for %s -> %s in %s; nothing sent\n' "$existing_num" "$head" "$base" "$pub_repo"
    elif [ "$draft" = true ]; then
      printf 'dry-run: would publish draft pull request for %s -> %s in %s; nothing sent\n' "$head" "$base" "$pub_repo"
    else
      printf 'dry-run: would publish pull request for %s -> %s in %s; nothing sent\n' "$head" "$base" "$pub_repo"
    fi
    return 0
  fi

  if [ -n "$existing_num" ]; then
    if ! publish_api PATCH "https://api.github.com/repos/$pub_repo/pulls/$existing_num" "$payload"; then
      die "could not update pull request #$existing_num in $pub_repo ($pub_api_err)" 1
    fi
    pr_url=$(jq -r '.html_url // empty' "$pub_resp_file" 2>/dev/null)
    printf 'updated pull request #%s: %s\n' "$existing_num" "$pr_url"
    return 0
  fi

  if ! publish_api POST "https://api.github.com/repos/$pub_repo/pulls" "$payload"; then
    if [ "$pub_http_code" = 422 ] &&
      publish_api GET "https://api.github.com/repos/$pub_repo/pulls?state=open&head=$head_q&per_page=100"; then
      existing_num=$(jq -r --arg h "$head" --arg b "$base" \
        '([.[] | select(.head.ref == $h and .base.ref == $b)] | first | .number) // empty' "$pub_resp_file" 2>/dev/null)
      if [ -n "$existing_num" ]; then
        payload=$(jq -n --arg t "$pub_title" --arg b "$pub_body" '{title: $t, body: $b}') || die "could not build update payload" 1
        if ! publish_api PATCH "https://api.github.com/repos/$pub_repo/pulls/$existing_num" "$payload"; then
          die "could not update pull request #$existing_num in $pub_repo ($pub_api_err)" 1
        fi
        pr_url=$(jq -r '.html_url // empty' "$pub_resp_file" 2>/dev/null)
        printf 'updated pull request #%s: %s\n' "$existing_num" "$pr_url"
        return 0
      fi
    fi
    die "could not create pull request in $pub_repo ($pub_api_err)" 1
  fi
  pr_num=$(jq -r '.number // empty' "$pub_resp_file" 2>/dev/null)
  pr_url=$(jq -r '.html_url // empty' "$pub_resp_file" 2>/dev/null)
  [ -n "$pr_num" ] || die "GitHub returned no pull request number after create" 1
  printf 'created pull request #%s: %s\n' "$pr_num" "$pr_url"
}

publish_edit() {
  local usage="usage: mentat publish edit <pull request number> [--title-file <file>] [--body-file <file>] [--worktree <path>] [--dry-run]"
  local pr="" title_file="" body_file="" wt_arg="." dry_run=no
  local pub_title="" pub_body="" payload pr_url
  while [ $# -gt 0 ]; do
    case "$1" in
      --title-file) [ $# -ge 2 ] && [ -z "$title_file" ] || die "$usage" 64; title_file=$2; shift 2 ;;
      --body-file) [ $# -ge 2 ] && [ -z "$body_file" ] || die "$usage" 64; body_file=$2; shift 2 ;;
      --worktree) [ $# -ge 2 ] || die "$usage" 64; wt_arg=$2; shift 2 ;;
      --dry-run) [ "$dry_run" = no ] || die "$usage" 64; dry_run=yes; shift ;;
      -*) die "$usage" 64 ;;
      *) [ -z "$pr" ] || die "$usage" 64; pr=$1; shift ;;
    esac
  done
  case "$pr" in '' | *[!0-9]*) die "$usage" 64 ;; esac
  [ -n "$title_file" ] || [ -n "$body_file" ] || die "$usage" 64
  pub_dry_run=$dry_run

  publish_resolve_repo "$wt_arg"
  publish_check_allowlist "$pub_repo"
  if [ -n "$title_file" ]; then
    publish_read_title "$title_file"
    publish_check_text "pull request title" "$pub_title"
  fi
  if [ -n "$body_file" ]; then
    publish_read_body "$body_file"
    publish_check_text "pull request body" "$pub_body"
  fi
  publish_read_repo

  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing published" 1
  if [ -n "$title_file" ] && [ -n "$body_file" ]; then
    payload=$(jq -n --arg t "$pub_title" --arg b "$pub_body" '{title: $t, body: $b}') || die "could not build edit payload" 1
  elif [ -n "$title_file" ]; then
    payload=$(jq -n --arg t "$pub_title" '{title: $t}') || die "could not build edit payload" 1
  else
    payload=$(jq -n --arg b "$pub_body" '{body: $b}') || die "could not build edit payload" 1
  fi

  if [ "$dry_run" = yes ]; then
    printf 'dry-run: would edit pull request #%s in %s; nothing sent\n' "$pr" "$pub_repo"
    return 0
  fi

  if ! publish_api PATCH "https://api.github.com/repos/$pub_repo/pulls/$pr" "$payload"; then
    die "could not update pull request #$pr in $pub_repo ($pub_api_err)" 1
  fi
  pr_url=$(jq -r '.html_url // empty' "$pub_resp_file" 2>/dev/null)
  printf 'updated pull request #%s: %s\n' "$pr" "$pr_url"
}

publish_ready() {
  local usage="usage: mentat publish ready <pull request number> [--worktree <path>] [--dry-run]"
  local pr="" wt_arg="." dry_run=no
  local state draft node_id head_sha author owner owner_type gql gql_payload="" req_payload="" is_draft
  local need_req=no page=1 all_reviews="[]" page_len approved owner_note
  while [ $# -gt 0 ]; do
    case "$1" in
      --worktree) [ $# -ge 2 ] || die "$usage" 64; wt_arg=$2; shift 2 ;;
      --dry-run) [ "$dry_run" = no ] || die "$usage" 64; dry_run=yes; shift ;;
      -*) die "$usage" 64 ;;
      *) [ -z "$pr" ] || die "$usage" 64; pr=$1; shift ;;
    esac
  done
  case "$pr" in '' | *[!0-9]*) die "$usage" 64 ;; esac
  pub_dry_run=$dry_run

  publish_resolve_repo "$wt_arg"
  publish_check_allowlist "$pub_repo"
  publish_read_repo

  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing published" 1
  if ! publish_api GET "https://api.github.com/repos/$pub_repo/pulls/$pr"; then
    die "could not read pull request #$pr in $pub_repo ($pub_api_err)" 1
  fi
  IFS=$'\t' read -r state draft node_id head_sha author owner owner_type < <(jq -r '[
    (.state // ""),
    (if .draft == true then "true" else "false" end),
    (.node_id // ""),
    (.head.sha // ""),
    (.user.login // ""),
    (.base.repo.owner.login // ""),
    (.base.repo.owner.type // "")
  ] | join("\t")' "$pub_resp_file" 2>/dev/null)
  [ -n "$state" ] && [ -n "$head_sha" ] || die "could not parse pull request #$pr metadata" 1
  [ "$state" = open ] || die "pull request #$pr is not open (state: $state); nothing changed" 1
  [ "$draft" != true ] || [ -n "$node_id" ] || die "pull request #$pr has no GraphQL node_id; cannot mark ready" 1

  # The reads that decide whether to request the owner's review come before any write.
  case "$owner_type" in
    Organization) owner_note="no single owner" ;;
    User)
      if [ "$author" = "$owner" ]; then
        owner_note="author"
      else
        need_req=yes
        while :; do
          if ! publish_api GET "https://api.github.com/repos/$pub_repo/pulls/$pr/reviews?per_page=100&page=$page"; then
            all_reviews=""
            break
          fi
          page_len=$(jq -r 'if type == "array" then length else -1 end' "$pub_resp_file" 2>/dev/null)
          if [ "${page_len:--1}" -lt 0 ]; then
            all_reviews=""
            break
          fi
          all_reviews=$(jq -s '.[0] + .[1]' <(printf '%s' "$all_reviews") "$pub_resp_file" 2>/dev/null) || { all_reviews=""; break; }
          [ "$page_len" -eq 100 ] || break
          page=$((page + 1))
        done
        if [ -n "$all_reviews" ]; then
          approved=$(jq -r --arg o "$owner" --arg h "$head_sha" '
            ([.[] | select(.user.login == $o and .state != "PENDING")] | sort_by(.submitted_at) | last) as $r
            | if $r != null and $r.state == "APPROVED" and $r.commit_id == $h then "yes" else "no" end' <<<"$all_reviews" 2>/dev/null)
          if [ "$approved" = yes ]; then need_req=no owner_note="already approved on head"; fi
        fi
      fi
      ;;
    *) die "could not determine repository owner type for $pub_repo" 1 ;;
  esac

  # The request bodies are built before the dry run stops, so a dry run builds what its real run sends.
  if [ "$draft" = true ]; then
    # shellcheck disable=SC2016 # $id is a GraphQL variable, not a shell expansion
    gql='mutation($id: ID!) { markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { isDraft } } }'
    gql_payload=$(jq -n --arg q "$gql" --arg id "$node_id" '{query: $q, variables: {id: $id}}') || die "could not build GraphQL payload" 1
  fi
  if [ "$need_req" = yes ]; then
    req_payload=$(jq -n --arg o "$owner" '{reviewers: [$o]}') || die "could not build reviewer request payload" 1
  fi

  if [ "$dry_run" = yes ]; then
    [ "$need_req" = no ] || owner_note="would request"
    printf 'dry-run: would mark pull request #%s ready for review in %s (owner review: %s); nothing sent\n' "$pr" "$pub_repo" "$owner_note"
    return 0
  fi

  if [ "$draft" = true ]; then
    if ! publish_api POST "https://api.github.com/graphql" "$gql_payload"; then
      die "could not mark pull request #$pr ready for review ($pub_api_err)" 1
    fi
    if jq -e '(.errors // []) | length > 0' "$pub_resp_file" >/dev/null 2>&1; then
      die "GraphQL refused to mark pull request #$pr ready for review" 1
    fi
    is_draft=$(jq -r '.data.markPullRequestReadyForReview.pullRequest.isDraft' "$pub_resp_file" 2>/dev/null)
    [ "$is_draft" = false ] || die "pull request #$pr is still draft after markPullRequestReadyForReview" 1
  fi
  if [ "$need_req" = yes ]; then
    if ! publish_api POST "https://api.github.com/repos/$pub_repo/pulls/$pr/requested_reviewers" "$req_payload"; then
      die "could not request review from $owner on pull request #$pr ($pub_api_err)" 1
    fi
    owner_note="requested"
  fi

  printf 'marked pull request #%s ready in %s (owner review: %s)\n' "$pr" "$pub_repo" "$owner_note"
}

publish_comment() {
  local usage="usage: mentat publish comment <pull request number> --body-file <file> [--worktree <path>] [--dry-run]"
  local pr="" body_file="" wt_arg="." dry_run=no
  local pub_body="" first_line payload comment_url
  while [ $# -gt 0 ]; do
    case "$1" in
      --body-file) [ $# -ge 2 ] && [ -z "$body_file" ] || die "$usage" 64; body_file=$2; shift 2 ;;
      --worktree) [ $# -ge 2 ] || die "$usage" 64; wt_arg=$2; shift 2 ;;
      --dry-run) [ "$dry_run" = no ] || die "$usage" 64; dry_run=yes; shift ;;
      -*) die "$usage" 64 ;;
      *) [ -z "$pr" ] || die "$usage" 64; pr=$1; shift ;;
    esac
  done
  case "$pr" in '' | *[!0-9]*) die "$usage" 64 ;; esac
  [ -n "$body_file" ] || die "$usage" 64
  pub_dry_run=$dry_run

  publish_resolve_repo "$wt_arg"
  publish_check_allowlist "$pub_repo"
  publish_read_body "$body_file" nonblank

  # Refuse any body whose first non-empty line starts with a reserved Mentat review or build
  # record heading.
  first_line=$(awk '{ sub(/\r$/, ""); sub(/^[ \t]+/, "") } /[^[:space:]]/ { print; exit }' <<<"$pub_body")
  case "$first_line" in
    "## Local "* | "## Outside "* | "## Mentat review"*)
      die "comment body starts with a reserved Mentat review heading; nothing published" 1 ;;
    "## Build record "*)
      die "comment body starts with the reserved Mentat build record heading (post it with mentat build-record); nothing published" 1 ;;
  esac

  publish_check_text "comment body" "$pub_body"
  publish_read_repo

  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing published" 1
  # Confirm $pr is an actual pull request (not a plain issue) before posting to the shared issues comments endpoint.
  if ! publish_api GET "https://api.github.com/repos/$pub_repo/pulls/$pr"; then
    die "pull request #$pr was not found in $pub_repo ($pub_api_err); nothing published" 1
  fi

  payload=$(jq -n --arg b "$pub_body" '{body: $b}') || die "could not build comment payload" 1

  if [ "$dry_run" = yes ]; then
    printf 'dry-run: would comment on pull request #%s in %s; nothing sent\n' "$pr" "$pub_repo"
    return 0
  fi

  if ! publish_api POST "https://api.github.com/repos/$pub_repo/issues/$pr/comments" "$payload"; then
    die "could not comment on pull request #$pr in $pub_repo ($pub_api_err)" 1
  fi
  comment_url=$(jq -r '.html_url // empty' "$pub_resp_file" 2>/dev/null)
  printf 'commented on pull request #%s: %s\n' "$pr" "$comment_url"
}

publish_command() {
  local sub=${1:-}
  [ $# -eq 0 ] || shift
  case "$sub" in
    push) publish_push "$@" ;;
    pr) publish_pr "$@" ;;
    edit) publish_edit "$@" ;;
    ready) publish_ready "$@" ;;
    comment) publish_comment "$@" ;;
    *) die "$PUBLISH_USAGE" 64 ;;
  esac
}
