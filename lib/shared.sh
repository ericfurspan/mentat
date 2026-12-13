# shellcheck shell=bash
# Shared by every mentat command: errors, the review's stops and each reviewer's runs, and
# origin's default branch here; in lib/shared/, which outside reviewers run, the wait for CI,
# and reading the pull request and its issues and the review criteria. Sourced by bin/mentat.

# shellcheck source=lib/github.sh
. "${BASH_SOURCE[0]%/*}/github.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1

REVIEW_INTERVAL_SECONDS="${MENTAT_REVIEW_INTERVAL_SECONDS:-15}"
CI_TIMEOUT_SECONDS="${MENTAT_CI_TIMEOUT_SECONDS:-1800}"
CI_GRACE_SECONDS="${MENTAT_CI_GRACE_SECONDS:-60}"
# shellcheck disable=SC2034 # read by lib/review.sh, lib/status.sh and plugins/mentat-reviewers/lib/outside.sh
REVIEW_HEAD_LIMIT=3

die() { printf 'mentat: %s\n' "$1" >&2; exit "${2:-1}"; }
# With review_raise set (reviewer_failed), the not-reviewed line is followed by one line
# that tells the maintainer now, with the reason $2, the reason without the reviewer's own
# text, when given, else $1.
review_raise=""
not_reviewed() {
  local raise_why=${2:-$1}
  printf 'mentat: not reviewed: %s\n' "$1" >&2
  [ -z "$review_raise" ] || printf 'mentat: tell the maintainer now: %s: %s\n' "$review_raise" "${raise_why//$'\n'/ }" >&2
  exit 1
}

# Each reviewer's runs on this machine (the Claude review's and each outside reviewer's),
# one file per reviewer name in Mentat's cache folder, which the start sweep leaves alone:
# a line per run that counts, its time, fail or ok, the pull request as owner/name#N and a
# token for the run (its process id and two random numbers); nothing from a reply or a
# log. A failure is the reviewer tool's own (it exits non-zero, times out, or returns no
# usable reply or no final result line); a checked reply is ok, posted or not. Only the
# review paths record; second opinions never do. Each run appends one short line, so runs
# at the same time each keep theirs. A record that cannot be written is skipped quietly.
# Reads the caller's repo and pr. $1 the reviewer's name; $2 fail or ok; $3, optional, the
# run's token.
reviewer_record() {
  local cache=${XDG_CACHE_HOME:-$HOME/.cache}
  case "$cache" in /*) ;; *) return 1 ;; esac
  { mkdir -p "$cache/mentat" && printf '%s %s %s#%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "${repo:-unknown}" "${pr:-unknown}" "${3:-$$-$RANDOM-$RANDOM}" >>"$cache/mentat/reviewer-failures-$1"; } 2>/dev/null
}
# Records a failure of the reviewer named $1, shown as $2, and may set review_raise to the
# reviewer, how many failures in a row and their pull requests, so not_reviewed adds the
# line that tells the maintainer now. A row is this machine's record of the reviewer's
# fail lines after the last ok, not a service-wide outage. Raised from the second failure
# in a row. The run is counted at this run's own line, found by its token: the fail lines
# after the last ok before it, that line included, so a line another run adds before this
# one reads the record changes nothing. When the record cannot be written or read, or this
# run's line is not in it, there is no count and nothing is raised.
reviewer_failed() { # $1 reviewer name, $2 its display name
  local who=$1 shown=$2 n="" prs="" run token="$$-$RANDOM-$RANDOM"
  if reviewer_record "$who" fail "$token" && run=$(awk -v token="$token" '$2 == "ok" { n = 0; prs = ""; split("", seen) }
      $2 == "fail" { n++; if (!($3 in seen)) { seen[$3] = 1; prs = prs (prs == "" ? "" : ", ") $3 } }
      $2 == "fail" && $4 == token { own = n " " prs }
      END { if (own != "") print own }' "${XDG_CACHE_HOME:-$HOME/.cache}/mentat/reviewer-failures-$who" 2>/dev/null); then
    n=${run%% *} prs=${run#* }
  fi
  case "$n" in '' | *[!0-9]*) return 0 ;; esac
  [ "$n" -ge 2 ] || return 0
  review_raise="$shown has failed $n times in a row ($prs)"
}
last_line() { grep -v '^[[:space:]]*$' "$1" | tail -n 1; }
# Whether $1 is a final REVIEW RESULT line a review may end with.
result_line() {
  case "$1" in
    "REVIEW RESULT: CLEAN" | "REVIEW RESULT: NON-BLOCKING ONLY" | "REVIEW RESULT: BLOCKING" | "REVIEW RESULT: INCOMPLETE - "*[![:space:]]*) return 0 ;;
  esac
  return 1
}
# Whether reply file $1 contains a finding line starting with (blocking)
# (optional markdown bullet/number and bold markers).
has_blocking_finding() {
  grep -qE '^[[:space:]]*([-*+]|[0-9]+\.)?[[:space:]]*(\*\*)?\(blocking\)' "$1"
}

# The one background child a review command waits on (the model or the pause between
# CI reads), set when it starts and cleared once it is reaped.
review_child=""
# A background child ignores INT, so Ctrl-C would leave it running. The review commands
# set these traps before their first EXIT trap: the signal stops the child (TERM, then
# KILL after up to two seconds) and exits, and the EXIT trap then removes the run's files.
review_traps() {
  trap 'review_stop 130' INT
  trap 'review_stop 143' TERM
  trap 'review_stop 129' HUP
}
review_stop() { # $1 exit status
  local i=0
  if [ -n "$review_child" ]; then
    kill "$review_child" 2>/dev/null
    while kill -0 "$review_child" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
    kill -9 "$review_child" 2>/dev/null
  fi
  exit "$1"
}
# Deletes, at the start of a review or second opinion, what stopped runs left: an outside
# reviewer's run folders (run-* in Mentat's cache folder) older than a day, and kept logs
# (mentat-log.*) and held comments older than seven days. It follows no symlink in those
# folders, and a failure is ignored.
sweep_leftovers() {
  local cache=${XDG_CACHE_HOME:-$HOME/.cache}
  case "$cache" in /*) find "$cache/mentat/" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -mmin +1440 -exec rm -rf {} + 2>/dev/null ;; esac
  find "${TMPDIR:-/tmp}/" -mindepth 1 -maxdepth 1 -type f \( -name 'mentat-log.*' -o -name 'mentat-held-comment.*' \) -mmin +10080 -exec rm -f {} + 2>/dev/null
  return 0
}

# How many commits on origin's default branch $2 HEAD lacks, so a second opinion never
# judges a stale checkout. Its caller first read outside reviewers as on (reviewers_state),
# which found that branch and fetched it. Sets the caller's fresh_def ($2) and fresh_behind
# (the count), and returns 1, with fresh_behind empty, when the branch cannot be fetched
# or counted. It is fetched into a ref of this run's own, as the local review does, so
# origin/<default> and git's record of the last fetch stay as they are, and the ref is
# deleted once counted. Call it before setting an EXIT trap: it sets and clears its own.
fresh_check() { # $1 top level, $2 origin's default branch
  local top=$1 ref="refs/mentat/fresh-$$"
  fresh_def=$2 fresh_behind=""
  # shellcheck disable=SC2064 # expand now, so the paths are fixed when the trap is set
  trap "git -C $(printf %q "$top") update-ref -d $(printf %q "$ref") >/dev/null 2>&1" EXIT
  if GIT_TERMINAL_PROMPT=0 git -C "$top" fetch -q --no-tags --no-write-fetch-head --refmap= origin "+refs/heads/$fresh_def:$ref" >/dev/null 2>&1; then
    fresh_behind=$(git -C "$top" rev-list --count "HEAD..$ref" 2>/dev/null)
  fi
  git -C "$top" update-ref -d "$ref" >/dev/null 2>&1
  trap - EXIT
  [ -n "$fresh_behind" ]
}
# Exits 5 when fresh_check found HEAD behind; $1 is the command to run again.
fresh_stop() {
  local word=commits
  [ -n "$fresh_behind" ] && [ "$fresh_behind" -gt 0 ] || return 0
  [ "$fresh_behind" != 1 ] || word=commit
  die "the checkout is behind origin's default branch $fresh_def: HEAD lacks $fresh_behind $word on it. Update the checkout and run $1 again. This is not a tool failure: do not go on with the lead's own view alone." 5
}

# Prints origin's default branch for the repository at $1: the branch the remote's HEAD
# names (a network read), else the local refs/remotes/origin/HEAD; prints nothing when
# neither names one. Used by reviewers_state and mentat worktree branch.
default_branch() { # $1 top level
  local def
  def=$(GIT_TERMINAL_PROMPT=0 git -C "$1" ls-remote --symref origin HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]].*#\1#p' | head -n 1)
  if [ -z "$def" ]; then
    def=$(git -C "$1" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)
    def=${def#refs/remotes/origin/}
  fi
  printf '%s' "$def"
}

# The rest by concern, each file in lib/shared/ beside this one by a fixed name.
# shellcheck source=lib/shared/reviewers.sh
. "${BASH_SOURCE[0]%/*}/shared/reviewers.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/shared/ci.sh
. "${BASH_SOURCE[0]%/*}/shared/ci.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/shared/review.sh
. "${BASH_SOURCE[0]%/*}/shared/review.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
