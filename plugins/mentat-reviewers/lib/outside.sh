# shellcheck shell=bash
# shellcheck disable=SC2154 # pr, request_fp, reviewers_list and the run's variables are set by the functions called
# mentat review --outside <PR>: one listed outside reviewer reviews the pull request's head,
# the next listed one in its place when it stops at its usage quota, except for a change to a
# guardrail path, or every eligible one at once, in parallel, with --all, and one comment
# records the run. Sourced by this module's bin/mentat-review-outside. Usage
# and exit codes are bin/mentat's.

OUTSIDE_USAGE="usage: mentat review --outside [--all] [--request <file>] [--require-ci] <pull request number>"

# The paths whose change gets the first eligible, available reviewer alone, never the next one
# in its place at its usage quota, the one list of them: security-sensitive changes (access,
# tokens, sandbox), which then wait for the labeled fallback review. Access: who can push,
# merge, skip checks or write to GitHub (the hooks, the git hooks, the workflows, the public-text module's hook and its matcher). Tokens: the secret
# scan (the git hooks), the token transport (lib/github.sh) and the reviewers' credential
# deny lists (the adapters). Sandbox: mentat-git and every file it loads at run time, its
# own libraries and the reviewers module's (lib/command.sh, which lib/adapter.sh loads for a
# listed reviewer with no adapter of its own, among them; lib/load.sh only the module's own
# commands load), and the adapters, which set each reviewer's sandbox. One ending in / is a
# folder, with all it holds; any other is one file.
OUTSIDE_GUARDRAIL_PATHS="hooks/ git-hooks/ .github/workflows/ plugins/mentat-public-text/hooks/ lib/github.sh bin/mentat-git lib/mentat-git.sh lib/mentat-git/ lib/public-text-match.sh lib/checkouts-folder.sh lib/shared.sh lib/shared/ lib/build-record.sh lib/wait-merge.sh lib/status.sh lib/review.sh lib/ready.sh plugins/mentat-reviewers/adapters/ plugins/mentat-reviewers/lib/adapter.sh plugins/mentat-reviewers/lib/command.sh plugins/mentat-reviewers/lib/outside.sh plugins/mentat-reviewers/lib/second-opinion.sh"

# outside_guardrail_hit <file>: prints the first path in <file>, NUL-separated as git diff -z
# gives them, that OUTSIDE_GUARDRAIL_PATHS names; returns 1 when none is.
outside_guardrail_hit() {
  local p g
  while IFS= read -r -d '' p; do
    for g in $OUTSIDE_GUARDRAIL_PATHS; do
      case "$g" in
        */) case "$p" in "$g"*) printf '%s\n' "$p"; return 0 ;; esac ;;
        *) [ "$p" != "$g" ] || { printf '%s\n' "$p"; return 0; } ;;
      esac
    done
  done <"$1"
  return 1
}

# outside_list: for a run without --all, the list who reviews comes from. A change from $mb to
# $head touching a guardrail path (renames at both ends) takes the security list,
# MENTAT_SECURITY_REVIEWERS narrowed (security_list), when it is set: names, run_names and
# ineligible become security_list, security_names (those of it eligible on the head) and
# security_ineligible. Unset, it keeps MENTAT_REVIEWERS with no next reviewer at a quota.
# Sets outside_rule, the rule so far, and outside_chain, no when no next reviewer may run.
outside_list() {
  local hit
  outside_rule="list order" outside_chain=yes
  # An older core's review_args never sets all_given; without it, the run is as without --all.
  [ "${all_given:-no}" != yes ] || return 0
  git -C "$top" diff --no-ext-diff --no-textconv --no-renames --name-only -z "$mb" "$head" >"$tmp/paths" ||
    not_reviewed "could not list the files $mb..$head changes"
  hit=$(outside_guardrail_hit "$tmp/paths") || return 0
  outside_rule="the guardrail path $hit"
  if [ -n "$security_list" ]; then
    names=$security_list run_names=$security_names ineligible=$security_ineligible
    outside_rule="$outside_rule, from MENTAT_SECURITY_REVIEWERS"
  else
    outside_chain=no
  fi
}

# outside_choose: chooses who reviews from the caller's names (the list outside_list chose, in
# its order), run_names (those eligible on the head, none empty), outside_rule, outside_chain
# and covered, setting names and run_names to the chosen, chosen_by to the rule, which the run
# prints and the comment names, and outside_next to who may take a quota's place. With --all,
# every eligible reviewer, names keeping the list so a builder's row says so. Else one: an
# eligible reviewer with a finished review of this head and spec, so the run is refused; else
# the first one that is eligible and available (adapter_list's offline check), with
# outside_next the later such ones in order unless outside_chain is no; with none available,
# the first eligible one, which then does not finish, saying why. A rerun on the head chooses
# the same while the lists, the builders and what is available stay the same.
outside_choose() {
  local listed=() n first="" pick="" passed="" rule=$outside_rule next=$outside_chain
  outside_next=""
  if [ "${all_given:-no}" = yes ]; then chosen_by="--all"; return 0; fi
  for n in $run_names; do
    case " $covered " in *" $n "*) names=$n run_names=$n chosen_by=$rule; return 0 ;; esac
  done
  read -r -a listed <<<"$names"
  for n in ${listed[@]+"${listed[@]}"}; do
    case " $run_names " in *" $n "*) ;; *) [ -n "$pick" ] || passed="$passed, $n (built this round)"; continue ;; esac
    [ -n "$first" ] || first=$n
    if [ "$(adapter_list "$n")" != "available $n" ]; then
      [ -n "$pick" ] || passed="$passed, $n (not available)"
    elif [ -z "$pick" ]; then
      pick=$n
      [ "$next" = yes ] || break
    else
      outside_next="$outside_next $n"
    fi
  done
  outside_next=${outside_next# }
  if [ -n "$pick" ]; then names=$pick run_names=$pick chosen_by="$rule${passed:+, passing over ${passed#, }}"
  else names=$first run_names=$first chosen_by="$rule, none available"; fi
}

# outside_coverage <lines> <head> <fingerprint>: from status_comments_json lines (review_rounds
# marks a finished review by a reviewer not eligible on its head -ineligible, which does not
# count), sets the caller's covered to the reviewers any outside comment gives a finished
# result on <head> for <fingerprint>, space-separated, and head_fps to the distinct spec
# fingerprints with a finished outside result on <head>, the slots the per-head cap counts.
outside_coverage() {
  local kind sha fp names results r seen=" "
  covered="" head_fps=0
  while read -r kind sha fp names results; do
    [ "$kind" = outside ] && [ "$sha" = "$2" ] || continue
    outside_has_finished "$results" || continue
    case "$seen" in *" $fp "*) ;; *) seen="$seen$fp " head_fps=$((head_fps + 1)) ;; esac
    [ "$fp" = "$3" ] || continue
    for r in ${results//;/ }; do
      case "${r#*=}" in
        clean | non-blocking-only | blocking | no-findings | findings)
          case " $covered " in *" ${r%%=*} "*) ;; *) covered="$covered ${r%%=*}" ;; esac ;;
      esac
    done
  done <<<"$1"
  covered=${covered# }
}

# The prompt every review gets after where to look: the criteria, the requirements and
# the result line. Prior blocking review data is passed only in scoped verification modes.
review_body() {
  local prior=""
  [ "${review_mode:-discovery}" = discovery ] || prior=${prior_blocking:-}
  review_criteria
  review_requirements "$issues" "$title" "$body" "$request" "$prior"
  review_result_line
}

# One reviewer's run, in its own subshell (adapters_run): determines this reviewer's own
# scope (Discovery vs Scoped Verification / fallback), prepares its diff and commit log,
# runs the adapter's review, checks its final REVIEW RESULT line (ending the reviewer's
# failures in a row), and rewrites local paths. An INCOMPLETE reply is a checked reply
# that did not finish the review.
outside_runner() {
  local final prev_head="" review_mode=discovery review_from=$mb review_prev_head="" review_fallback_why=""
  prev_head=$(status_prev_head "$lines" outside "$name" "$head" "$request_fp")
  review_scope "$top" "$head" "$base" "$base_sha" "$mb" "$prev_head"
  { printf '%s\n' "$review_mode"; printf '%s\n' "$review_from"; printf '%s\n' "$review_prev_head"; printf '%s\n' "$review_fallback_why"; } >"$res/$name.scope"
  data="$res/$name.data"
  mkdir "$data" || adapter_fail "could not create a temporary folder" "" none
  if [ "$review_from" = "$mb" ]; then
    { cp "$base_data/diff" "$data/diff" && cp "$base_data/log" "$data/log"; } || adapter_fail "could not prepare the diff" "" none
  else
    git -C "$top" diff --no-ext-diff --no-textconv --no-color "$review_from" "$head" >"$data/diff" || adapter_fail "could not diff $review_from..$head" "" none
    git -C "$top" log --no-color --format=medium "$review_from..$head" >"$data/log" || adapter_fail "could not read the commits $review_from..$head" "" none
  fi
  adapter_go review
  if ! result_line "$(last_line "$reply")"; then
    # Kept as <name>.partial: printed and read for findings, and posted in its own block
    # only when it marks one, since the reply did not end as a review does.
    localize_review_paths "$reply" "$repo" "$head" "$tree" "$data" &&
      cp "$reply" "$res/$name.partial"
    adapter_fail "$(adapter_noted "$adapter_display's reply has no final REVIEW RESULT line")"
  fi
  reviewer_record "$name" ok
  localize_review_paths "$reply" "$repo" "$head" "$tree" "$data" ||
    adapter_fail "could not rewrite the paths in $adapter_display's reply" "" none
  final=$(last_line "$reply")
  result_line "$final" || adapter_fail "$(adapter_noted "$adapter_display's reply has no final REVIEW RESULT line")" "" none
  cp "$reply" "$res/$name.reply" || adapter_fail "could not keep the reply" "" none
  if declare -F adapter_meta >/dev/null; then adapter_meta >"$res/$name.meta" 2>/dev/null; fi
  case "$final" in "REVIEW RESULT: INCOMPLETE - "*) adapter_fail "$adapter_display says the review is incomplete" "" none ;; esac
  # Fail closed: a reply ending CLEAN or NON-BLOCKING ONLY that marks a (blocking) finding is blocking.
  case "$final" in
    "REVIEW RESULT: CLEAN" | "REVIEW RESULT: NON-BLOCKING ONLY")
      if has_blocking_finding "$reply"; then
        final="REVIEW RESULT: BLOCKING"
        printf 'promoted\n' >"$res/$name.promoted"
      fi ;;
  esac
  printf '%s\n' "$final" >"$res/$name.final"
}

# The result word of reviewer $1, as the comment and the summary give it: clean,
# non-blocking only, blocking, quota (<why>) for one that stopped at its usage quota
# (adapter_quota), did not finish (<why>) or, for one that built this head's round and so did
# not run, builder (built <commit>). Neither quota nor did not finish is a review.
outside_result() {
  if [ -s "$res/$1.builder" ]; then printf 'builder (%s)' "$(cat "$res/$1.builder")"
  elif [ -s "$res/$1.final" ]; then result_word "$(cat "$res/$1.final")"
  elif [ -e "$res/$1.quota" ]; then printf 'quota (%s)' "$(adapter_why_text "$1")"
  else printf 'did not finish (%s)' "$(adapter_why_text "$1")"; fi
}

# Re-reads the head (exit 3 when it moved); used after CI passes and again before posting.
outside_check_head() {
  local now
  # A blocking finding, printed already, outranks a failed read (exit 2 before exit 1).
  if ! now=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$now" ]; then
    [ "$any" = yes ] || not_reviewed "could not read pull request #$pr"
    printf 'mentat: could not read pull request #%s; its blocking findings are printed above\n' "$pr" >&2
    exit 2
  fi
  [ "$now" = "$head" ] || die "the head moved from $head; nothing was posted; run mentat review --outside again on the next head" 3
}
# Waits for CI on the head (exit 4 when it fails) and re-reads the head (exit 3 when it
# moved), before any reviewer starts or the run is refused.
outside_ci_head() {
  wait_for_ci "$repo" "$head" "$pr" "mentat review --outside"
  outside_check_head
}

outside_review() {
  local pr repo info head base title body top tmp mb base_sha="" issues request request_fp me comments_json="" lines n result url held any=no refused=""
  # shellcheck disable=SC2034 # run_pids is read by adapters_cancel; status_heads sets the summary variables; prior_blocking/base_data are read by outside_runner
  local tree data base_data res="" run_pids="" names names_csv f finished=0 unfinished=0 prior_blocking=""
  # shellcheck disable=SC2034 # status_heads sets all summary variables
  local reviewed_heads prior_heads last last_fp local_on_head local_same_fp outside_on_head outside_same_match
  local top_from="" mixed_from=no r_mode="" r_from="" r_prev="" r_why=""
  local commits round_lines round_head why run_names="" ineligible="" chosen_by="" covered head_fps left="" skipped="" outside_next="" prev security_list security_names="" security_ineligible="" outside_rule outside_chain
  review_args "" "$@"
  case "$pr" in '' | *[!0-9]*) die "$OUTSIDE_USAGE" 64 ;; esac
  review_timeout
  reviewers_gate "not run"
  names=$reviewers_list
  sweep_leftovers
  review_traps
  read_request "$pr"
  for n in git "$(gh_needs)" jq; do command -v "$n" >/dev/null 2>&1 || not_reviewed "$n is not installed"; done
  top=$(git rev-parse --show-toplevel) || not_reviewed "not inside a git repository"
  info=$(gh_call pr view "$pr" --json headRefOid,baseRefName,title,body,closingIssuesReferences) || not_reviewed "could not read pull request #$pr"
  head=$(jq -r '.headRefOid // empty' <<<"$info")
  base=$(jq -r '.baseRefName // empty' <<<"$info")
  { [ -n "$head" ] && [ -n "$base" ]; } || not_reviewed "could not read pull request #$pr"
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    not_reviewed "could not read the repository with gh"
  fi
  review_local_request "$pr" "$repo" "$info"
  # Enforce the 3-head review budget and same-head duplicate cap before running outside reviewers.
  # Comments are read once and reused for per-reviewer scope and prior blocking review data.
  if ! me=$(gh_login) || [ -z "$me" ] ||
    ! comments_json=$(pr_comments_json "$repo" "$pr") ||
    ! lines=$(status_comments_json "$me" <<<"$comments_json"); then
    not_reviewed "could not read this account's comments on #$pr"
  fi
  # Only listed reviewers eligible on this head run, and only finished reviews by reviewers
  # eligible on their head count (review_rounds): outside reviewers are listed here, so a
  # commit no build record covers leaves none eligible.
  commits=$(build_commits "$repo" "$pr") || not_reviewed "could not read the commits of #$pr, which the build records need"
  review_rounds "$lines" "$comments_json" "$me" "$head" "$commits" no yes || not_reviewed "could not read the build records on #$pr"
  for n in $names; do
    if why=$(review_eligible "$n" no yes); then run_names="$run_names $n"
    else ineligible="$ineligible$why"$'\n'; fi
  done
  # The security list's reviewers eligible on this head, for a guardrail path change.
  security_list=${reviewers_security_list:-}
  for n in $security_list; do
    if why=$(review_eligible "$n" no yes); then security_names="$security_names $n"
    else security_ineligible="$security_ineligible$why"$'\n'; fi
  done
  # Who reviews is chosen once the change is fetched; each chosen reviewer with a finished
  # review of this head and spec is dropped then, and a run with none left is refused. A spec
  # with a finished outside review on this head takes no new slot of the per-head cap.
  status_heads "$round_lines" "$head" "$request_fp"
  outside_coverage "$round_lines" "$head" "$request_fp"
  if [ "$prior_heads" -ge "$REVIEW_HEAD_LIMIT" ]; then refused="#$pr has used its $prior_heads of $REVIEW_HEAD_LIMIT reviewed heads"
  elif [ "$head_fps" -ge 2 ] && [ -z "$covered" ]; then refused="#$pr already has completed outside reviews of $head for $head_fps spec fingerprints"
  fi
  # Failed CI (exit 4) and a moved head (exit 3) outrank a run with no eligible reviewer on
  # the list the change takes (exit 8), which outranks a refusal (exit 7); each runs and posts
  # nothing.
  outside_ci_head
  review_fetch "mentat review --outside"
  tmp=$(review_tmp) || not_reviewed "could not create a temporary directory"
  # shellcheck disable=SC2064 # expand now, so the paths are fixed when the trap is set
  trap "git -C $(printf %q "$top") worktree remove --force $(printf %q "$tmp/tree") >/dev/null 2>&1; rm -rf $(printf %q "$tmp")" EXIT
  tree="$tmp/tree" base_data="$tmp/data" data="$tmp/data" res="$tmp/res"
  outside_list
  if [ -z "$run_names" ]; then
    printf '%s' "$ineligible" | awk '!seen[$0]++ { print "mentat: not run: " $0 }' >&2
    die "no listed reviewer may review $head; nothing was posted" 8
  fi
  [ -z "$refused" ] || die "$refused" 7
  title=$(jq -r '.title // ""' <<<"$info")
  body=$(jq -r '.body // ""' <<<"$info")
  read_issues "$pr" "$info"
  prior_blocking=$(status_prior_blocking_json "$me" "$head" "$request_fp" <<<"$comments_json") || not_reviewed "could not read prior blocking reviews on #$pr"
  outside_choose
  names_csv=$(printf '%s' "$names" | tr ' ' ',')
  # A fill (a chosen reviewer already finished on this head and spec) names only the eligible
  # reviewers still missing, so it gives no builder a row; a first run names every chosen one.
  for n in $names; do
    case " $covered " in *" $n "*) skipped="$skipped, $n" ;; esac
  done
  for n in $run_names; do
    case " $covered " in *" $n "*) ;; *) left="$left $n" ;; esac
  done
  [ -n "$left" ] || die "#$pr already has a completed outside review of $head for spec fingerprint $request_fp and reviewers $names_csv" 7
  [ -z "$skipped" ] || names=${left# }
  run_names=$left
  [ -z "$skipped" ] || chosen_by="$chosen_by, skipping ${skipped#, } (finished on this head and spec)"
  case "$names" in
    *" "*) printf 'Outside reviewers chosen by %s: %s\n' "$chosen_by" "$(printf '%s' "$names" | sed 's/ /, /g')" ;;
    *) printf 'Outside reviewer chosen by %s: %s\n' "$chosen_by" "$names" ;;
  esac
  review_checkout "$tree" || not_reviewed "could not check out $head"
  mkdir "$base_data" "$res" || not_reviewed "could not create a temporary directory"
  git -C "$top" diff --no-ext-diff --no-textconv --no-color "$mb" "$head" >"$base_data/diff" || not_reviewed "could not diff $mb..$head"
  git -C "$top" log --no-color --format=medium "$mb..$head" >"$base_data/log" || not_reviewed "could not read the commits $mb..$head"
  # A listed reviewer that built this head's round never starts: its row says so.
  for n in $names; do
    case " $run_names " in *" $n "*) continue ;; esac
    f=$(jq -r --arg n "$n" '.built[$n] // empty' <<<"$round_head")
    printf 'built %s\n' "${f:0:7}" >"$res/$n.builder" || not_reviewed "could not create a temporary directory"
  done
  trap adapters_cancel INT TERM HUP

  # shellcheck disable=SC2086 # run_names is a list of plain names
  adapters_run outside_runner $run_names
  # While the one that ran stopped at its usage quota, the next listed one (outside_choose)
  # takes its place, after it, in this run and comment.
  n=${run_names# }
  while [ -n "$outside_next" ] && [ -e "$res/$n.quota" ]; do
    prev=$n n=${outside_next%% *}
    outside_next=${outside_next#"$n"} outside_next=${outside_next# }
    printf '%s stopped at its usage quota; the next listed reviewer reviews: %s\n' "$prev" "$n"
    names="$names $n" chosen_by="$chosen_by, then $n after $prev's usage quota"
    adapters_run outside_runner "$n"
  done
  trap 'review_stop 130' INT
  trap 'review_stop 143' TERM
  trap 'review_stop 129' HUP

  # Each reply is printed before posting, so findings are on hand even when
  # posting fails or is held; then one summary line per reviewer.
  for n in $names; do
    for f in "$res/$n.reply" "$res/$n.partial"; do
      if [ -s "$f" ]; then printf '## %s\n\n' "$n"; cat "$f"; printf '\n'; fi
    done
    adapter_local_lines "$n"
  done
  # A reviewer that did not finish but whose kept reply, or reply with no result line,
  # marks a (blocking) finding counts toward the blocking exit (exit 2); non-blocking
  # items alone never trigger exit 2.
  for n in $names; do
    result=$(outside_result "$n")
    printf '%s: %s\n' "$n" "$result"
    [ "$result" != blocking ] || any=yes
    case "$result" in clean | "non-blocking only" | blocking) finished=$((finished + 1)) ;; esac
    case "$result" in "did not finish"* | "quota ("*)
      unfinished=$((unfinished + 1))
      for f in "$res/$n.reply" "$res/$n.partial"; do
        [ -s "$f" ] && has_blocking_finding "$f" && any=yes
      done ;;
    esac
  done
  outside_check_head
  for n in $names; do
    [ -s "$res/$n.scope" ] || continue
    { IFS= read -r r_mode; IFS= read -r r_from; IFS= read -r r_prev; IFS= read -r r_why; } <"$res/$n.scope"
    if [ -z "$top_from" ]; then top_from=$r_from
    elif [ "$top_from" != "$r_from" ]; then mixed_from=yes; fi
  done
  [ -n "$top_from" ] || top_from=$mb
  {
    printf '## Outside review of %s: spec fingerprint %s, reviewers %s\n\n' "$head" "$request_fp" "$(printf '%s' "$names" | sed 's/ /, /g')"
    for n in $names; do printf -- '- %s: %s\n' "$n" "$(outside_result "$n")"; done
    if [ "$mixed_from" = yes ]; then
      printf -- '\n- Change reviewed: %s..%s (per-reviewer ranges below)\n' "$mb" "$head"
    else
      printf -- '\n- Change reviewed: %s..%s\n' "$top_from" "$head"
    fi
    printf -- '- Reviewers chosen by: %s\n' "$chosen_by"
    # The merge base the change was judged from, so a quota result holds only for that change.
    printf -- '- Merge base: %s\n' "$mb"
    printf -- '- Time limit: %s seconds\n- Time: %s\n' "$REVIEW_TIMEOUT_SECONDS" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    for n in $names; do
      if [ -s "$res/$n.reply" ]; then
        printf '\n<details><summary>%s</summary>\n\n' "$(adapter_shown "$n")"
        if [ -s "$res/$n.scope" ]; then
          { IFS= read -r r_mode; IFS= read -r r_from; IFS= read -r r_prev; IFS= read -r r_why; } <"$res/$n.scope"
          printf -- '- Review mode: %s\n' "$(review_mode_label "$r_mode" "$r_prev" "$r_why")"
          [ "$mixed_from" = no ] && [ "$r_from" = "$top_from" ] || printf -- '- Change reviewed: %s..%s\n' "$r_from" "$head"
        fi
        cat "$res/$n.meta" 2>/dev/null
        [ ! -s "$res/$n.promoted" ] || printf -- '- Note: promoted to blocking because the reply marked a (blocking) finding\n'
        printf -- '\n---\n\n'
        cat "$res/$n.reply"
        printf '\n</details>\n'
      elif [ -s "$res/$n.partial" ] && has_blocking_finding "$res/$n.partial"; then
        # Posted so a session that resumes after the post can still sort its blocking findings;
        # its row above still says it did not finish.
        printf '\n<details><summary>%s: the reply has no final REVIEW RESULT line; its findings still need sorting</summary>\n\n' "$(adapter_shown "$n")"
        cat "$res/$n.partial"
        printf '\n</details>\n'
      fi
    done
  } >"$tmp/comment" || not_reviewed "could not write the comment"
  if held=$(held_comment "$(cat "$tmp/comment")" "$repo"); then die "not posted: $held" 9; fi
  # A blocking finding, printed above, outranks a failed post (exit 2 before exit 1).
  if ! url=$(pr_comment_add "$repo" "$pr" "$me" "$tmp/comment"); then
    [ "$any" = yes ] || not_reviewed "could not post the outside review on #$pr"
    printf 'mentat: could not post the outside review on #%s; its blocking findings are printed above\n' "$pr" >&2
    exit 2
  fi
  if [ "$any" = yes ]; then
    printf 'The outside review posted blocking findings on %s: %s\n' "$head" "$url"
    exit 2
  fi
  # "Found no blocking findings" only when every reviewer that ran finished without blockers.
  if [ "$finished" = 0 ]; then
    printf 'The outside review posted on %s, but no reviewer finished: %s\n' "$head" "$url"
  elif [ "$unfinished" != 0 ]; then
    printf 'The outside review found no blocking findings on %s, but not every reviewer finished: %s\n' "$head" "$url"
  else
    printf 'The outside review found no blocking findings on %s: %s\n' "$head" "$url"
  fi
  exit 0
}
