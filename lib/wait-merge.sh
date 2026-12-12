# shellcheck shell=bash
# mentat wait-merge: waits, read-only, until one of the given pull requests is no longer
# open. Sourced by bin/mentat.

WAIT_MERGE_INTERVAL_SECONDS="${MENTAT_WAIT_MERGE_INTERVAL_SECONDS:-60}"
WAIT_MERGE_LIMIT_SECONDS="${MENTAT_WAIT_MERGE_LIMIT_SECONDS:-1800}"
wait_merge_usage="usage: mentat wait-merge <pull request number>..."
# The longest wait in seconds, or empty for none: set by mentat-git, never the environment.
wait_merge_bound=""

# wait_merge_args <N>...: exits 64 with the usage line unless there is at least one argument
# and each is a positive whole number without leading zeros.
wait_merge_args() {
  local a
  [ $# -ge 1 ] || die "$wait_merge_usage" 64
  for a in "$@"; do
    case "$a" in '' | 0* | *[!0-9]*) die "$wait_merge_usage" 64 ;; esac
  done
}

# mentat wait-merge <N>...: each round reads every listed pull request once with
# gh pr view <N> --json state,mergedBy, and calls nothing else. After a round where any is
# no longer open, prints "#N merged by <login>" or "#N closed" for each such, in the order
# given, and exits 0; that holds even when another's failures reached the limit in the same
# round. Else gh's exit 4 (authentication required) in the round exits 5. A read fails when gh exits non-zero or its output is not OPEN, CLOSED or MERGED
# with a merger's login; a usable read ends that pull request's failure streak. When one
# pull request's streak has lasted WAIT_MERGE_LIMIT_SECONDS since its first failure, prints
# its last error and exits 2 at once. Rounds are WAIT_MERGE_INTERVAL_SECONDS apart. With
# wait_merge_bound set, a round that ends that many seconds after the first began with every
# pull request still open, or unread, exits 3.
# 64 on usage errors: no number, or an argument that is not a positive whole number without
# leading zeros. A repeated number is read once a round.
wait_merge_command() {
  local a prs=() seen=" " i n now json rc auth state login done_lines worst="" worst_err="" start
  local fail_since=() last_err=()
  wait_merge_args "$@"
  for a in "$@"; do
    case "$seen" in *" $a "*) continue ;; esac
    seen="$seen$a " prs+=("$a")
  done
  # A global, as the trap expands it when it runs, after this function's locals are gone; its
  # path, in TMPDIR, can hold a checkout's name.
  wait_merge_reply=$(mktemp) || die "could not make a temporary file" 1
  trap 'rm -f "$wait_merge_reply"' EXIT
  for i in "${!prs[@]}"; do fail_since[i]="" last_err[i]=""; done
  start=$(date -u +%s)

  while :; do
    done_lines="" worst="" auth=""
    for i in "${!prs[@]}"; do
      n=${prs[i]} state="" login=""
      json=$(gh_call pr view "$n" --json state,mergedBy 2>"$wait_merge_reply")
      rc=$?
      # gh's exit 4, "authentication required" (gh help exit-codes): no retry signs it in.
      if [ "$rc" = 4 ]; then auth=yes; continue; fi
      if [ "$rc" = 0 ]; then
        state=$(printf '%s' "$json" | jq -r '.state | strings' 2>/dev/null)
        login=$(printf '%s' "$json" | jq -r '.mergedBy.login? // empty | strings' 2>/dev/null)
        case "$state" in
          OPEN | CLOSED) ;;
          MERGED) [ -n "$login" ] || state="" ;;
          *) state="" ;;
        esac
        [ -n "$state" ] || printf 'gh gave no usable state: %s\n' "$(printf '%s' "$json" | head -c 200)" >"$wait_merge_reply"
      fi
      if [ -z "$state" ]; then
        now=$(date -u +%s)
        [ -n "${fail_since[i]}" ] || fail_since[i]=$now
        last_err[i]=$(tr '\n' ' ' <"$wait_merge_reply" | sed 's/ *$//')
        [ -n "${last_err[i]}" ] || last_err[i]="gh exited non-zero with no message"
        if [ -z "$worst" ] && [ $((now - fail_since[i])) -ge "$WAIT_MERGE_LIMIT_SECONDS" ]; then
          worst=$n worst_err=${last_err[i]}
        fi
        continue
      fi
      fail_since[i]=""
      case "$state" in
        MERGED) done_lines="$done_lines#$n merged by $login"$'\n' ;;
        CLOSED) done_lines="$done_lines#$n closed"$'\n' ;;
      esac
    done
    if [ -n "$done_lines" ]; then
      printf '%s' "$done_lines"
      exit 0
    fi
    [ -z "$auth" ] || die "gh is not signed in here, so no merge is watched from here" 5
    [ -z "$worst" ] || die "could not read pull request #$worst for $WAIT_MERGE_LIMIT_SECONDS seconds; last error: $worst_err" 2
    if [ -n "$wait_merge_bound" ] && [ $(($(date -u +%s) - start)) -ge "$wait_merge_bound" ]; then
      die "no pull request merged or closed within $wait_merge_bound seconds; still open: $(printf '#%s ' "${prs[@]}" | sed 's/ $//'); run it again to keep waiting" 3
    fi
    sleep "$WAIT_MERGE_INTERVAL_SECONDS"
  done
}
