# shellcheck shell=bash
# mentat ready. Sourced by bin/mentat; mentat-git sources it for its ready step.

READY_USAGE="usage: mentat ready <pull request number> --head <commit> [--request <file>]"

# ready_at <pull request>: prints the pull request's state and head commit, "<STATE> <commit>".
ready_at() { gh_call pr view "$1" --json state,headRefOid | jq -r '"\(.state // "") \(.headRefOid // "")"'; }

# mentat ready <PR> --head <commit> [--request <file>]: the mechanical part of the Ready check
# (skills/review/ready-gate.md). It reads the pull request as mentat status does (status_state)
# and passes only when it is open with head <commit> at the start and right before the write, a
# finished review by a reviewer eligible on that head covers it (and, with --request, matches the
# file's fingerprint, as mentat status --request's "spec: matches"), CI passed on it or none ran,
# the owner review is neither "not requested" nor "unknown" and the Decisions and Risks section
# is present. On a pass it adds a Ready check entry to the pull request's Mentat comment:
#   "## Ready check of <commit>: <independent|same-model>, reviewers <names>, spec fingerprint <fp|none>"
# independent when a counted reviewer did not build the head's round (an outside reviewer, or
# Claude when the build records cover the round and none names it), else same-model (Claude
# reviewing its own build, which counts only with outside reviewers off or none listed).
# 0 recorded, 1 a read or the write failed, 2 not ready (each failed condition printed on
# standard output as "not ready: <why>", nothing written), 64 usage.
ready_command() {
  local pr="" want="" request_file="" given=no fp="" at why="" names="" strength kind sha a b c n r body url held
  # shellcheck disable=SC2034 # set and read by status_state
  local repo me head comments commits lines round_lines round_own round_need round_head outside reviewed head_done head_fp ci spec owner calls built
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
  status_state "$pr" "$fp"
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
  if [ -n "$why" ]; then
    printf '%s' "$why" | sed 's/^/not ready: /'
    exit 2
  fi
  # Independent when an outside reviewer is counted, or Claude on a round the build records
  # cover with no record naming it; else Claude reviewed its own build.
  strength=same-model
  case " $names " in
    " claude ") jq -e '(.unread | not) and .built.claude == null and (.uncovered | length) == 0' <<<"$round_head" >/dev/null && strength=independent ;;
    *) strength=independent ;;
  esac
  body=$(build_record_tmp) || die "could not write the Ready check; nothing written"
  # shellcheck disable=SC2064 # expand now, so the path is fixed when the trap is set
  trap "rm -f $(printf %q "$body")" EXIT
  printf '## Ready check of %s: %s, reviewers %s, spec fingerprint %s\n' "$head" "$strength" "${names// /, }" "${fp:-none}" >"$body" ||
    die "could not write the Ready check; nothing written"
  if held=$(held_comment "$(cat "$body")" "$repo"); then die "$held"; fi
  # The head read again right before the write, so a push during the check fails it.
  at=$(ready_at "$pr") || die "could not read pull request #$pr; nothing written"
  if [ "$at" != "OPEN $want" ]; then
    printf 'not ready: the head of #%s moved from %s to %s during the check, or it was closed\n' "$pr" "$want" "${at#* }"
    exit 2
  fi
  url=$(pr_comment_add "$repo" "$pr" "$me" "$body") || die "could not write the Ready check on #$pr"
  if [ "$strength" = independent ]; then
    printf 'Ready at %s: independent review (%s): %s\n' "${head:0:7}" "${names// /, }" "$url"
  else
    printf 'Ready at %s: same-model review (Claude reviewed its own build): %s\n' "${head:0:7}" "$url"
  fi
}
