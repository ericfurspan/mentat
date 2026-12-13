# shellcheck shell=bash
# mentat-git ci, build-record, wait-merge, status, ready and the pr and issue views. Sourced
# by lib/mentat-git.sh.

# --- CI, build records, merge waits and the planning reads ---
# They run Mentat's own commands (lib/shared/ci.sh's ci, lib/build-record.sh and lib/wait-merge.sh)
# and the transport's pr and issue views on the repository worktree finds, through the
# transport alone, its reads with the agent's read-only token and its one write (a job's rerun
# or a build record) with the publisher token, to a repository the publisher token can push to.

# held_comment, which mentat build-record runs before posting (lib/publish-check.sh's, for gh): here
# the transport's write path makes the strict public-text check on the record, refusing a hit.
held_comment() { return 1; }
# build_record_tmp, the file mentat build-record writes the record to before posting it: here in
# the gate's own temporary folder in the git directory (mktemp with no template ignores TMPDIR
# on macOS, and would make it in a folder a sandbox may write).
build_record_tmp() { mktemp "$mg_tmp/build-record.XXXXXX"; }
# pr_comment_lock_root, where a write to a pull request's Mentat comment takes its lock: the
# repository's own git folder, as mentat on the host takes it, never one the caller names.
pr_comment_lock_root() { printf '%s\n' "$mg_common"; }

# ci_before_rerun, which mentat ci runs right before it sends a job's rerun: the pull request read
# and tied again as before the wait (open, its head a branch of the repository that no other
# agent owns), so one closed while the rerun waited for CI is refused then, nothing rerun. In a
# subshell whose refusal keeps the temporary folder, which the token helpers live in.
mg_tie_agent=""
ci_before_rerun() { (mg_cleanup() { :; }; mg_pr_tie "$1" "$mg_tie_agent"); }

# The longest merge wait, in seconds: six hours, after which it exits 3 to be run again.
mg_wait_max=21600

# reviewers_here, which mentat status reads the outside reviewers with (lib/shared/reviewers.sh's fetches
# origin's default branch with the caller's git): here lib/shared/reviewers.sh's reviewers_github, through
# the transport with the read-only token, so a setting changed since the last fetch counts,
# narrowing the list of the settings file in the account's own home (mg_reviewer_settings).
reviewers_here() { reviewers_github "$mg_slug" "$mg_tmp/reviewers.err"; }

# mg_gh_steps <account home> <agent> [write | login]: in the repository worktree finds, checked
# as cleanup checks it, selects the transport's tokens: for reads, the agent's read-only token as
# cleanup reads with it; with write, after the word list is read first as pr create reads it,
# the publisher token for writes, once github.com reports it can push to the repository
# (mg_can_push; the transport checks each write's repository again), else none; with login, the publisher token for the transport's api user alone
# (status writes nothing). The transport's requests name that repository.
mg_gh_steps() {
  local home=$1 agent=$2 write=${3:-} here read t
  mg_nothing="nothing changed"
  if [ "$write" = write ]; then
    mg_nothing="nothing sent"
    mg_publish_lists "$home"
  fi
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); $mg_nothing"
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; $mg_nothing"
  mg_checkout_holding "$home" "$here"
  mg_repo "$home" "$mg_found"
  mg_common=$mg_found/.git mg_gitdir=$mg_found/.git
  mg_env
  mg_check_repo
  mg_origin
  for t in curl security; do
    command -v "$t" >/dev/null 2>&1 || mg_die "$t is not on mentat-git's fixed PATH ($PATH); $mg_nothing"
  done
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_read_helpers "$agent"
  read=$mg_helper mg_helper=$mg_tmp/no-writes
  if [ -n "$write" ]; then
    mg_publish_helper
    "$mg_helper" check ||
      mg_die "no token could be read from the Keychain item of service $mg_publish_service (it is missing, holds anything but a token, or the Keychain would not give it to mentat-git); $mg_nothing"
  fi
  github_use_tokens "$read" "$mg_helper" "$home" || mg_die "could not select the tokens for Mentat's GitHub transport; $mg_nothing"
  # Checked first, so a step that runs a reviewer runs none for a repository it cannot post to.
  [ "$write" != write ] || mg_can_push
  gh_repo=$mg_slug mg_home=$home
}

# mg_run <command> [arguments]...: runs Mentat's own command in a subshell, so its exits end
# it alone, then removes the temporary folder and exits as it did.
mg_run() {
  local rc
  ("$@")
  rc=$?
  mg_cleanup
  exit "$rc"
}

# mg_spec <file> [idea]: the spec on standard input alone, for status --request, into <file> in
# the temporary folder, which mentat status then reads and fingerprints as it reads its own file;
# or, named so, second-opinion's idea: at most mg_body_max bytes, with no NUL byte and not blank.
mg_spec() {
  local size what=${2:-spec}
  head -c $((mg_body_max + 1)) >"$1" || mg_die "could not read the $what from standard input; nothing changed"
  size=$(wc -c <"$1") && [ "$(LC_ALL=C tr -d '\000' <"$1" | wc -c)" = "$size" ] ||
    mg_die "could not read the $what, or it holds a NUL byte; nothing changed"
  [ "$size" -le "$mg_body_max" ] || mg_die "the $what on standard input is longer than $mg_body_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$1" || mg_die "the $what on standard input is missing or blank; nothing changed"
}

# mg_view <account home> <agent> <pr | issue> <number or URL> <fields>: prints the fields of the
# repository's own pull request or issue, as mentat pr view and issue view print them; with no
# fields, the pull request's diff, as mentat pr diff prints it.
mg_view() {
  local kind=$3 n=$4 lower what mine verb=view
  mg_gh_steps "$1" "$2"
  case "$n" in
    https://*)
      lower=$(printf '%s' "$n" | mg_lower) mine=https://github.com/$(printf '%s' "$mg_slug" | mg_lower)
      if [[ $lower =~ ^https://github\.com/[^/]+/[^/]+/(pull|issues)/([1-9][0-9]*)/?$ ]] &&
        [ "${lower%/"${BASH_REMATCH[1]}"/*}" = "$mine" ] && { [ "$kind" = issue ] || [ "${BASH_REMATCH[1]}" = pull ]; }; then
        n=${BASH_REMATCH[2]}
      else
        what="an issue"
        [ "$kind" = issue ] || what="a pull request"
        mg_die "$n is not $what of $mg_slug; nothing changed"
      fi ;;
  esac
  if [ -n "$5" ]; then
    gh_call "$kind" view "$n" -R "$mg_slug" --json "$5" >"$mg_tmp/reply"
  else
    verb="diff"
    gh_call pr diff "$n" -R "$mg_slug" >"$mg_tmp/reply"
  fi ||
    mg_die "github.com could not read the $verb of $kind #$n of $mg_slug with the read-only token in $mg_item (the line above says why: a 401 is a token rejected or expired, a failed request may be a missing item); nothing changed"
  cat -- "$mg_tmp/reply"
  mg_cleanup
}

# mg_view_cmd <account home> <pr | issue | diff> <number or URL> --agent <name> --json <fields>:
# pr view or issue view, the options in either order, the fields names, comma-separated; or pr
# diff, with --agent alone.
mg_view_cmd() {
  local home=$1 kind=$2 n=${3:-} agent="" fields=""
  [ $# -ge 3 ] || mg_die "$mg_usage" 64
  shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
      --json) [ "$kind" != diff ] && [ $# -ge 2 ] && [ -z "$fields" ] && [[ $2 =~ ^[A-Za-z]+(,[A-Za-z]+)*$ ]] || mg_die "$mg_usage" 64; fields=$2; shift 2 ;;
      *) mg_die "$mg_usage" 64 ;;
    esac
  done
  case "$n" in https://github.com/*) ;; '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
  [ -n "$agent" ] || mg_die "$mg_usage" 64
  if [ "$kind" = diff ]; then
    mg_view "$home" "$agent" pr "$n" ""
  else
    [ -n "$fields" ] || mg_die "$mg_usage" 64
    mg_view "$home" "$agent" "$kind" "$n" "$fields"
  fi
}
