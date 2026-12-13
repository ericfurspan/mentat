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
