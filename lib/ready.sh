# shellcheck shell=bash
# mentat ready and mentat stats. Sourced by bin/mentat; mentat-git sources it for its ready step.

READY_USAGE="usage: mentat ready <pull request number> --head <commit> [--request <file>]"
STATS_USAGE="usage: mentat stats [--limit <n>]"

# ready_at <pull request>: prints the pull request's state and head commit, "<STATE> <commit>".
ready_at() { gh_call pr view "$1" --json state,headRefOid | jq -r '"\(.state // "") \(.headRefOid // "")"'; }

# ready_unmoved, pr_comment_write's check for ready_command: pull request $pr still open at $want,
# read now, else 2, saying so on file descriptor 3 (ready_command's standard output).
ready_unmoved() {
  local at
  at=$(ready_at "$pr") || { printf 'mentat: could not read pull request #%s; nothing written\n' "$pr" >&2; return 1; }
  if [ "$at" != "OPEN $want" ]; then
    printf 'not ready: the head of #%s moved from %s to %s during the check, or it was closed\n' "$pr" "$want" "${at#* }" >&3
    return 2
  fi
  # A local item's spec read again, in a subshell, as a failure there exits: still the one the
  # check passed on.
  [ -n "$ready_local" ] || return 0
  [ "$(local_spec_resolve "$ready_local" "$pr" 2>/dev/null && printf '%s' "$local_spec_fp")" != "$fp" ] || return 0
  printf 'not ready: the approved spec of #%s in the local backlog changed or could not be read during the check\n' "$pr" >&3
  return 2
}

# ready_merge <pull request>: prints why GitHub's merge state of it keeps it from Ready, or
# nothing: a conflict (CONFLICTING or DIRTY), BEHIND (reported only where the base requires
# up-to-date branches), or a state still UNKNOWN after 5 reads 2 seconds apart or unread.
ready_merge() {
  local m i=1
  while :; do
    if ! m=$(gh_call pr view "$1" --json mergeable,mergeStateStatus) || ! m=$(jq -r '"\(.mergeable) \(.mergeStateStatus)"' <<<"$m") || [ -z "$m" ]; then
      printf 'could not read whether #%s can merge\n' "$1"
      return
    fi
    case "$m" in *UNKNOWN* | *null*) [ "$i" -lt 5 ] || break ;; *) break ;; esac
    i=$((i + 1))
    sleep 2
  done
  case "$m" in
    CONFLICTING\ * | *\ DIRTY) printf '#%s has a merge conflict with its base; update the branch first\n' "$1" ;;
    *\ BEHIND) printf '#%s is behind its base, which requires branches to be up to date; update the branch first\n' "$1" ;;
    *UNKNOWN* | *null*) printf 'GitHub has not yet computed whether #%s can merge; run mentat ready again\n' "$1" ;;
  esac
}

# ready_local_spec <pull request>: when its description carries the Local spec line
# (lib/review.sh local_spec_marked), sets the caller's fp to the fingerprint of the approved spec
# of the local item that links it and ready_local to the repository, after checking that a
# --request file, when given, is that spec; else not ready (2), saying why.
ready_local_spec() {
  local body slug file_fp=$fp
  body=$(gh_call pr view "$1" --json body --jq .body) || die "could not read pull request #$1; nothing written"
  local_spec_marked "$body" || return 0
  if ! slug=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$slug" ]; then
    die "could not read the repository with gh; nothing written"
  fi
  local_spec_resolve "$slug" "$1" || { printf 'not ready: %s\n' "$local_spec_why"; exit 2; }
  if [ -n "$file_fp" ] && [ "$file_fp" != "$local_spec_fp" ]; then
    printf 'not ready: the --request file (fingerprint %s) is not the approved spec of #%s in the local backlog (%s)\n' "$file_fp" "$1" "$local_spec_fp"
    exit 2
  fi
  fp=$local_spec_fp ready_local=$slug
}

# mentat ready <PR> --head <commit> [--request <file>]: the mechanical part of the Ready check
# (skills/review/ready-gate.md). It reads the pull request as mentat status does (status_state)
# and passes only when it is open with head <commit> at the start and right before the write
# (ready_unmoved), a finished review by a reviewer eligible on that head covers it (and, with
# --request, matches the file's fingerprint, as mentat status --request's "spec: matches"; for a
# pull request carrying the Local spec line, the fingerprint of the approved spec of the local
# item linking it, read again right before the write, as ready_local_spec says), CI
# (status_state's ci) passed on it or none ran, the owner review is neither "not requested" nor
# "unknown", the Decisions and Risks heading is present and GitHub can merge it cleanly
# (ready_merge). On a pass it adds a Ready check entry to the pull request's Mentat comment:
#   "## Ready check of <commit>: <independent|same-model|fallback>, reviewers <names>, spec fingerprint <fp|none>"
# independent when a counted reviewer did not build the head's round (an outside reviewer, or
# Claude when the build records cover the round and none names it), same-model when a record
# names Claude (reviewing its own build, which counts only with outside reviewers off or none
# listed), fallback when Claude's fallback review alone counts (lib/build-record.sh
# REVIEW_ROUND_JQ: the outside reviewers stopped at their usage quota on the head, and the
# review ran on a model no build record of the round names), its
# entry then adding the line "- Fallback: Claude on <models>; <reviewers> out of usage", and
# not ready when the records cannot tell.
# 0 recorded, 1 a read or the write failed, 2 not ready (each failed condition printed on
# standard output as "not ready: <why>", nothing written), 64 usage.
ready_command() {
  local pr="" want="" request_file="" given=no fp="" at why="" merge names="" strength kind sha a b c n r body url held pr_comment_check ready_local=""
  # shellcheck disable=SC2034 # set by local_spec_resolve
  local local_spec_text local_spec_fp local_spec_why
  # shellcheck disable=SC2034 # set and read by status_state
  local repo me head comments commits lines round_lines round_own round_need round_head outside reviewed head_done head_fp fallback ci spec owner calls built
  # shellcheck disable=SC2034 # set by status_heads
  local reviewed_heads prior_heads last last_fp local_on_head local_same_fp outside_on_head outside_same_match
  while [ $# -gt 0 ]; do
    case "$1" in
      --head) [ $# -ge 2 ] && [ -z "$want" ] || die "$READY_USAGE" 64; want=$2; shift 2 ;;
      --request) [ $# -ge 2 ] && [ "$given" = no ] || die "$READY_USAGE" 64; given=yes request_file=$2; shift 2 ;;
      *) [ -z "$pr" ] || die "$READY_USAGE" 64; pr=$1; shift ;;
    esac
  done
  case "$pr" in '' | 0* | *[!0-9]*) die "$READY_USAGE" 64 ;; esac
  case "$want" in *[!0123456789abcdef]*) die "$READY_USAGE" 64 ;; esac
  [ ${#want} -eq 40 ] || die "$READY_USAGE" 64
  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing written"
  [ "$given" = no ] || status_request "$request_file"
  at=$(ready_at "$pr") || die "could not read pull request #$pr; nothing written"
  if [ "$at" != "OPEN $want" ]; then
    if [ "${at%% *}" != OPEN ]; then printf 'not ready: pull request #%s is not open\n' "$pr"
    else printf 'not ready: the head of #%s is %s, not %s\n' "$pr" "${at#* }" "$want"; fi
    exit 2
  fi
  ready_local_spec "$pr"
  status_state "$pr" "$fp" current
  # The counted reviews of the head: each finished one by a reviewer eligible there (review_rounds
  # left out the others, or marked them -ineligible), with --request only those of its fingerprint.
  while read -r kind sha a b c; do
    [ "$sha" = "$head" ] || continue
    if [ "$kind" = local ]; then
      [ "$a" != incomplete ] || continue
      [ -z "$fp" ] || [ "$b" = "$fp" ] || continue
      n=claude
    elif [ "$kind" = outside ]; then
      [ -z "$fp" ] || [ "$a" = "$fp" ] || continue
      n=""
      for r in ${c//;/ }; do
        case "${r#*=}" in clean | non-blocking-only | blocking | no-findings | findings) n="$n ${r%%=*}" ;; esac
      done
    else continue
    fi
    for r in $n; do case " $names " in *" $r "*) ;; *) names="$names $r" ;; esac; done
  done <<<"$lines"
  names=${names# }
  [ "$head" = "$want" ] || why="${why}the head of #$pr moved from $want to $head during the check"$'\n'
  [ "$head_done" = yes ] || why="${why}no finished review by an eligible reviewer covers ${head:0:7} (head reviewed: $reviewed)"$'\n'
  [ -z "$fp" ] || [ "$head_done" = no ] || [ "$spec" = matches ] || why="${why}the review of ${head:0:7} is not of the agreed request (spec: $spec)"$'\n'
  case "$ci" in
    failed) why="${why}CI failed on ${head:0:7}"$'\n' ;;
    running) why="${why}CI is still running on ${head:0:7}"$'\n' ;;
  esac
  case "$owner" in "not requested" | unknown*) why="${why}owner review: $owner"$'\n' ;; esac
  [ "$calls" = present ] || why="${why}the Decisions and Risks section is $calls"$'\n'
  merge=$(ready_merge "$pr")
  [ -z "$merge" ] || why="$why$merge"$'\n'
  # Independent when an outside reviewer is counted, or Claude alone on a round the build records
  # cover with none naming it; fallback when Claude's fallback review alone counts; same-model
  # when a record names Claude (its own-build fallback); with none known, not ready rather than
  # a guess.
  strength=independent
  if [ "$names" = claude ]; then
    if [ -n "$fallback" ]; then strength=fallback
    elif jq -e '.built.claude != null' <<<"$round_head" >/dev/null; then strength=same-model
    elif ! jq -e '(.unread | not) and (.uncovered | length) == 0' <<<"$round_head" >/dev/null; then
      why="${why}no build record says who built the round of ${head:0:7}, so the review's strength is not known; run mentat build-record first"$'\n'
    fi
  fi
  if [ -n "$why" ]; then
    printf '%s' "$why" | sed 's/^/not ready: /'
    exit 2
  fi
  body=$(build_record_tmp) || die "could not write the Ready check; nothing written"
  # shellcheck disable=SC2064 # expand now, so the path is fixed when the trap is set
  trap "rm -f $(printf %q "$body")" EXIT
  {
    printf '## Ready check of %s: %s, reviewers %s, spec fingerprint %s\n' "$head" "$strength" "${names// /, }" "${fp:-none}"
    [ "$strength" != fallback ] || printf '\n- Fallback: %s\n' "$fallback"
  } >"$body" || die "could not write the Ready check; nothing written"
  if held=$(held_comment "$(cat "$body")" "$repo"); then die "$held"; fi
  # The head read again under the comment's lock, right before the write (ready_unmoved), so a
  # push during the check, or while the write waits on another, fails it.
  # shellcheck disable=SC2034 # read by pr_comment_write
  pr_comment_check=ready_unmoved
  { url=$(pr_comment_add "$repo" "$pr" "$me" "$body"); } 3>&1
  case $? in
    0) ;;
    2) exit 2 ;;
    *) die "could not write the Ready check on #$pr" ;;
  esac
  if [ "$strength" = independent ]; then
    printf 'Ready at %s: independent review (%s): %s\n' "${head:0:7}" "${names// /, }" "$url"
  elif [ "$strength" = fallback ]; then
    printf 'Ready at %s: fallback review (%s): %s\n' "${head:0:7}" "$fallback" "$url"
  else
    printf 'Ready at %s: same-model review (Claude reviewed its own build): %s\n' "${head:0:7}" "$url"
  fi
}

# stats_merged <owner/name> <n>: the repository's last <n> merged pull requests by merge time,
# newest first, each once, "<number> <opened> <merged head>" each, from its closed pull requests by last
# update, newest first, 100 a page: a merge updates a pull request, so once a page ends before
# the <n>th merge found so far, no later page holds a later merge. 1 when a read fails.
stats_merged() {
  local page=1 got all='[]' rc
  while :; do
    got=$(gh_call api "repos/$1/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=$page" |
      jq -c '{n: length, last: (last.updated_at // ""), merged: [.[] | select(.merged_at != null) | {number, created_at, merged_at, sha: .head.sha}]}') || return 1
    all=$(jq -c --argjson g "$got" '. + $g.merged | unique_by(.number) | sort_by(.merged_at) | reverse' <<<"$all") || return 1
    jq -e --argjson g "$got" --argjson n "$2" '$g.n < 100 or (length >= $n and $g.last < .[$n - 1].merged_at)' <<<"$all" >/dev/null
    rc=$?
    [ "$rc" = 1 ] || break
    page=$((page + 1))
  done
  [ "$rc" = 0 ] || return 1
  jq -r --argjson n "$2" '.[:$n][] | "\(.number) \(.created_at) \(.sha)"' <<<"$all"
}

# mentat stats [--limit <n>]: for the repository's last <n> merged pull requests by merge time
# (20 by default, 1 to 100, stats_merged), prints, read-only, one row each and a total line: the
# hours from opened to the first Ready check entry (blank with none), the reviewed heads as
# mentat status counts them, and the blocking reviews on a head that is not the merged head
# (followed by a new head), all from this account's comments. 0 printed, 1 a read failed, 64
# usage.
stats_command() {
  local limit=20 repo me list number opened final comments lines commits first hours err
  local timed=0 total=0 sum_hours=0 sum_heads=0 sum_blocking=0 blocking
  # shellcheck disable=SC2034 # set by review_rounds, review_own_need and status_heads
  local round_lines round_head round_own round_need reviewed_heads prior_heads last last_fp local_on_head local_same_fp outside_on_head outside_same_match
  # shellcheck disable=SC2034 # set by reviewers_here
  local reviewers reviewers_list reviewers_why reviewers_def
  case "$#:${1:-}" in
    0:) ;;
    2:--limit) limit=$2 ;;
    *) die "$STATS_USAGE" 64 ;;
  esac
  case "$limit" in '' | 0* | *[!0-9]*) die "$STATS_USAGE" 64 ;; esac
  [ "$limit" -le 100 ] || die "$STATS_USAGE" 64
  command -v jq >/dev/null 2>&1 || die "jq is not installed"
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    die "could not read the repository with gh"
  fi
  if ! me=$(gh_login) || [ -z "$me" ]; then die "could not read which GitHub account gh is signed in as"; fi
  list=$(stats_merged "$repo" "$limit") || die "could not read the merged pull requests"
  # The outside reviewers from github.com, read only: no fetch, no ref (reviewers_github).
  err=$(mktemp) || die "could not make a temporary file"
  reviewers_github "$repo" "$err"
  rm -f -- "$err"
  review_own_need read
  printf '%-14s %-23s %-15s %s\n' "pull request" "hours to first Ready" "reviewed heads" "blocking reviews followed by a new head"
  while read -r number opened final; do
    [ -n "$number" ] || continue
    comments=$(pr_comments_json "$repo" "$number") || die "could not read the comments on #$number"
    lines=$(status_comments_json "$me" <<<"$comments") || die "could not read the comments on #$number"
    commits=$(build_commits "$repo" "$number") || commits=""
    review_rounds "$lines" "$comments" "$me" "$final" "$commits" "$round_own" "$round_need" || die "could not read the build records on #$number"
    status_heads "$round_lines"
    first=$(jq -r --arg me "$me" '[.[] | select(.user.login == $me and (.body | test("^## Ready check of [0-9a-f]{40}: "))) | .created_at // empty] | min // ""' <<<"$comments") ||
      die "could not read the comments on #$number"
    hours=""
    if [ -n "$first" ]; then
      hours=$(jq -rn --arg o "$opened" --arg r "$first" '(($r | fromdateiso8601) - ($o | fromdateiso8601)) / 360 | round / 10') ||
        die "could not read the times of #$number"
      timed=$((timed + 1))
      sum_hours=$(jq -rn --argjson a "$sum_hours" --argjson b "$hours" '$a + $b')
    fi
    blocking=$(awk -v h="$final" '$2 != h && (($1 == "local" && ($3 == "blocking" || $3 == "findings")) || ($1 == "outside" && (";" $5 ";") ~ /=(blocking|findings);/)) { n++ } END { print n + 0 }' <<<"$round_lines")
    printf '%-14s %-23s %-15s %s\n' "#$number" "$hours" "$reviewed_heads" "$blocking"
    total=$((total + 1)) sum_heads=$((sum_heads + reviewed_heads)) sum_blocking=$((sum_blocking + blocking))
  done <<<"$list"
  printf 'total: %s pull requests, timing data for %s of %s' "$total" "$timed" "$total"
  [ "$timed" = 0 ] || printf ', mean hours to first Ready %s' "$(jq -rn --argjson s "$sum_hours" --argjson t "$timed" '$s / $t * 10 | round / 10')"
  printf ', reviewed heads %s, blocking reviews followed by a new head %s\n' "$sum_heads" "$sum_blocking"
}
