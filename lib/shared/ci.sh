# shellcheck shell=bash
# The wait for CI and mentat ci. Sourced by lib/shared.sh.

# CI on commit $2 of repository $1: check runs, read by commit so a
# push cannot swap them. Returns when every check passed (success, neutral or
# skipped), or when no check ran, saying so. Exits 4, printing the checks that did
# not pass, when one failed or CI is still running CI_TIMEOUT_SECONDS after the wait
# began. Before that, when the head of pull
# request $3 has moved from the commit, it exits 3 instead, saying to run $4 again
# (a failed read keeps exit 4): CI on an old head often fails or never finishes
# because of the push itself. With the caller's require_ci=yes (mentat review
# --require-ci or mentat ci --require-ci), a head where no check ran is not a pass:
# it exits 4 the same way,
# after saying no check ran. Also with require_ci=yes, GitHub runs no pull_request
# workflow while the pull request conflicts with its base branch, so before "all
# passed" or "no checks" counts, it reads the pull request's merge state: only
# MERGEABLE goes on; CONFLICTING exits 4 the same way, saying so; any other value or
# a failed read is waited on like a running check, and at the timeout exits 4 the
# same way, saying the merge state could not be read. Checks appear a little after a push,
# and not all at once, so neither "no checks" nor "all passed" counts until
# CI_GRACE_SECONDS have passed since the wait began or since the last check
# finished. A failed read is a missed poll; still failing at the timeout, it is
# not reviewed. The wait labels a check GitHub never started (ci_lines with $3, from
# ci_never_started), printing it as "- <name> (never started: no runner, no steps; run <run
# id>, attempt <n>, job <job id>)", whether or not its run is still in progress, and waits on
# it as running while a later attempt of the run holds a job of its name, or, in a single-job
# run, any job, until the read lists its latest attempt's job's own check run. It labels a
# failed check whose Actions job names it as its own check run (ci_failed), printing it as
# "- <name> (failed; run <run id>, attempt <n>, job <job id>)", <n> being the run attempt;
# after a rerun, that label ends the wait as a never-started one does. After mentat ci
# --rerun of job ci_old_job, the old attempt's own check run (ci_old_id) is left out, and
# until a check run of its run shows whose job is of a later run attempt (its check_run_url
# naming that check run, ci_replaces), the job
# counts as running, as the line "pending 0 rerun job <id>", so no other check's result is
# taken for the new attempt's; a check of its run whose job cannot be read is held with it
# until a read confirms it or not; every other check keeps its own result. Another check's
# never-started label ends that wait only once a read shows the new attempt finished
# (ci_unsettled); a failing check with no label ends it at once. When no read has
# shown that check by the timeout, or none has shown it finished, even when the last read
# failed, the wait exits 11 (after exit 3 for a moved head).
ci_old_job="" ci_old_run="" ci_old_attempt="" ci_old_id="" ci_old_name=""
ci_lines() { # $1 repo, $2 commit, $3 any to label: prints "<pass|fail|pending> <epoch finished> <label> <name>" per check, <label> being "<run id>:<attempt>:<job id>" for a check labeled never started, "failed:<run id>:<run attempt>:<job id>" for one labeled failed, "new" for the rerun job's new attempt while it runs, else "-"
  local runs state epoch conclusion id url name ns run cr replaced=no
  runs=$(gh_call api --paginate "repos/$1/commits/$2/check-runs" | jq -rs '.[].check_runs[] |
    [(if .status != "completed" then "pending" elif (.conclusion | IN("success", "neutral", "skipped")) then "pass" else "fail" end),
     ((.completed_at // "1970-01-01T00:00:00Z") | fromdateiso8601 | tostring),
     (.conclusion // "-"), (.id // "-" | tostring), (.details_url // "-"), .name] | join("\t")') || return 1
  while IFS=$'\t' read -r state epoch conclusion id url name; do
    [ -n "$state" ] || continue
    ns=- run=$(ci_run_of "$url")
    if [ -n "$ci_old_job" ]; then
      [ "$id" != "$ci_old_id" ] || continue
      if [ "$run" = "$ci_old_run" ]; then
        case "$(ci_replaces "$1" "$(ci_job_of "$url")" "$id")" in
          yes) replaced=yes; [ "$state" != pending ] || ns=new ;;
          no) ;;
          *) state=pending conclusion=- ;; # its job cannot be read yet: held as running
        esac
      fi
    fi
    if [ -n "${3:-}" ] && [ "$conclusion" = cancelled ]; then
      ns=$(ci_never_started "$1" "$id" "$url")
      case "$ns" in
        # A single-job run's old attempt is left out once the read lists its latest attempt's
        # job's own check run (the one the job's check_run_url names).
        replaced:*) cr=$(gh_call api "repos/$1/actions/jobs/${ns#replaced:}" | jq -r '.check_run_url // "" | sub(".*/check-runs/"; "")') || cr=""
          case "$cr" in '' | *[!0-9]*) ;; *) ! awk -F'\t' -v id="$cr" '$4 == id { f = 1 } END { exit !f }' <<<"$runs" || continue ;; esac
          state=pending ns=- ;;
        stale) state=pending ns=- ;;
        '') ns=- ;;
      esac
    fi
    if [ -n "${3:-}" ] && [ "$conclusion" = failure ] && [ -n "$run" ]; then
      ns=$(ci_failed "$1" "$id" "$url")
      [[ $ns =~ ^failed:[0-9]+:[0-9]+:[0-9]+$ ]] || ns=-
    fi
    printf '%s %s %s %s\n' "$state" "$epoch" "$ns" "$name"
  done <<<"$runs"
  if [ -n "$ci_old_job" ] && [ "$replaced" = no ]; then printf 'pending 0 rerun job %s\n' "$ci_old_job"; fi
}
# Returns 0 while ci_lines output $1 shows the rerun job's new attempt not shown ("rerun") or
# still running ("new"), so another check's never-started label waits for it, one rerun at a
# time.
ci_unsettled() {
  grep -qE '^pending [0-9]+ (rerun|new) ' <<<"$1"
}
# Prints "yes" when check run $3 of repository $1, linking to Actions job $2, is the rerun
# job's new attempt: the job's check_run_url names $3 (its own check run), and the job is in
# run ci_old_run at a run attempt after ci_old_attempt, and, in a run of several jobs, named
# ci_old_name (in a single-job run, with ci_old_name empty, the run's only job, so a later
# attempt of it, whatever its name); "no" for any other check run, and nothing when the job
# cannot be read.
ci_replaces() {
  local job
  job=$(gh_call api "repos/$1/actions/jobs/$2") || return 0
  jq -r --argjson run "$ci_old_run" --argjson a "$ci_old_attempt" --arg id "$3" --arg name "$ci_old_name" '
    if ((.check_run_url // "") | endswith("/check-runs/" + $id)) and .run_id == $run and (.run_attempt // 0) > $a
      and ($name == "" or .name == $name)
    then "yes" else "no" end' <<<"$job" 2>/dev/null
}
# The Actions job id in check run details_url $1, or nothing for any other URL.
ci_job_of() {
  sed -nE 's,^https://[^/]+/[^/]+/[^/]+/actions/runs/[0-9]+/job/([0-9]+)([?#].*)?$,\1,p' <<<"$1"
}
# The Actions run id in check run details_url $1, or nothing for a URL that is no job's.
ci_run_of() {
  sed -nE 's,^https://[^/]+/[^/]+/[^/]+/actions/runs/([0-9]+)/job/[0-9]+([?#].*)?$,\1,p' <<<"$1"
}
# Prints the failing checks in ci_lines output $1, one "- <name>" line each, a never-started
# or failed one with its label.
ci_failing() {
  awk '$1 == "fail" { n = $0; sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", n)
    if ($3 == "-") print "- " n
    else if (split($3, f, ":") == 4) print "- " n " (failed; run " f[2] ", attempt " f[3] ", job " f[4] ")"
    else print "- " n " (never started: no runner, no steps; run " f[1] ", attempt " f[2] ", job " f[3] ")" }' <<<"$1"
}
# For failed check run $2 of repository $1, with details_url $3: prints "failed:<run id>:<run
# attempt>:<job id>" when its Actions job, found from $3, names it as its own check run;
# nothing for any other check or when the job cannot be read.
ci_failed() {
  local job
  job=$(ci_job_of "$3")
  [ -n "$job" ] || return 0
  gh_call api "repos/$1/actions/jobs/$job" | jq -r --arg id "$2" --arg job "$job" '
    select((.check_run_url // "") | endswith("/check-runs/" + $id)) | "failed:\(.run_id):\(.run_attempt):\($job)"' 2>/dev/null || return 0
}
# For cancelled check run $2 of repository $1, with details_url $3: prints "<run id>:<n>:<job
# id>" when its Actions job, found from $3 and confirmed by the job's check_run_url, had no
# runner and no steps, and the check run carries GitHub's annotation that no runner acquired
# the job. <n> is that job's own attempt, so it holds after a resume: in a single-job run
# (each attempt holds one job) its run attempt, whatever the job's name; else how many of
# the run's attempts hold a job of its name, so reruns of other jobs leave it as it is. The
# label does not depend on whether the run is still in progress (mentat ci --rerun waits for
# that). It prints "replaced:<job id>" instead when a later attempt of a single-job run holds
# a job, naming the job of its latest attempt, and "stale" when a later attempt of a
# multi-job run holds a job of the same name. Prints nothing for any other check, when the
# job, annotations or run's jobs cannot be read, or when the run's jobs show another job of
# that name in one attempt, so no label can mean the wrong job.
ci_never_started() {
  local job run_id seen
  job=$(ci_job_of "$3")
  [ -n "$job" ] || return 0
  run_id=$(gh_call api "repos/$1/actions/jobs/$job" | jq -r --arg id "$2" 'select(((.check_run_url // "") | endswith("/check-runs/" + $id))
    and (.runner_name // "") == "" and ((.steps // []) | length) == 0) | .run_id') || return 0
  case "$run_id" in '' | *[!0-9]*) return 0 ;; esac
  gh_call api "repos/$1/check-runs/$2/annotations" | jq -e 'any(.[]; (.message // "") | contains("was not acquired by"))' >/dev/null || return 0
  # Every attempt's jobs, each once (an attempt's list may also carry jobs it did not rerun).
  seen=$(gh_call api --paginate "repos/$1/actions/runs/$run_id/jobs?filter=all" | jq -rs --argjson id "$job" '
    [.[].jobs[]] | unique_by(.id) | (map(select(.id == $id)) | first) as $me
    | if $me == null then "other"
      elif (group_by(.run_attempt) | all(length == 1)) then
        if any(.[]; (.run_attempt // 0) > $me.run_attempt) then "replaced:\(max_by(.run_attempt // 0).id)" else $me.run_attempt end
      else map(select(.name == $me.name)) as $same
      | if ($same | group_by(.run_attempt) | any(length > 1)) then "other"
        elif any($same[]; (.run_attempt // 0) > $me.run_attempt) then "stale"
        else $same | length end end') || return 0
  case "$seen" in
    stale | replaced:*) echo "$seen"; return 0 ;;
    '' | *[!0-9]*) return 0 ;;
  esac
  printf '%s:%s:%s\n' "$run_id" "$seen" "$job"
}
# The record of a failed job's one rerun, GitHub's own run attempts. Of JSON list $2, the jobs
# of all attempts of a run of repository $1, the job's own attempts are all of them in a
# single-job run, else those of job $3's name. Of those it prints "later" when one is of a run
# attempt after $4, job $3's; else "attempt <n>, job <id>" for the first other one that did not
# pass and is not confirmed never started (cancelled, with no runner and no steps, and its
# check run annotated that no runner acquired it, as ci_never_started reads); else "none".
ci_spent() {
  local cands id a ns cr
  cands=$(jq -r --argjson id "$3" --argjson a "$4" '
    (map(select(.id == $id)) | first) as $me
    | if (group_by(.run_attempt) | all(length == 1)) then . else map(select(.name == $me.name)) end
    | if any(.[]; (.run_attempt // 0) > $a) then "later"
    else .[] | select(.id != $id and ((.conclusion // "") | IN("success", "neutral", "skipped") | not))
      | [.id, (.run_attempt // "?"),
         (if .conclusion == "cancelled" and (.runner_name // "") == "" and ((.steps // []) | length) == 0 then "ns" else "-" end),
         (.check_run_url // "" | sub(".*/check-runs/"; "") | if . == "" then "-" else . end)] | map(tostring) | join(" ") end' <<<"$2") || return 1
  [ "$cands" != later ] || { echo later; return 0; }
  while read -r id a ns cr; do
    [ -n "$id" ] || continue
    if [ "$ns" = ns ] && [[ $cr =~ ^[0-9]+$ ]] &&
      gh_call api "repos/$1/check-runs/$cr/annotations" | jq -e 'any(.[]; (.message // "") | contains("was not acquired by"))' >/dev/null; then
      continue
    fi
    echo "attempt $a, job $id"
    return 0
  done <<<"$cands"
  echo none
}
# Exits 3 when pull request $2 has a head other than commit $1; $3 is the command to run again.
ci_moved() {
  local now
  [ -n "$2" ] || return 0
  if now=$(gh_call pr view "$2" --json headRefOid --jq .headRefOid) && [ -n "$now" ] && [ "$now" != "$1" ]; then
    die "the head moved from $1; run $3 again" 3
  fi
}
# Pull request $2's merge state, which it sets in the caller's merge: returns 0 when
# MERGEABLE, exits 4 when CONFLICTING (or 3 when the head moved from
# commit $1, saying to run $3 again), and returns 1 for any other value or a failed read.
ci_merge() { # $1 commit, $2 pull request, $3 command to run again
  merge=$(gh_call pr view "$2" --json mergeable --jq .mergeable) || merge=failed
  case "$merge" in
    MERGEABLE) return 0 ;;
    CONFLICTING)
      ci_moved "$1" "$2" "$3"
      printf 'Pull request #%s conflicts with its base branch, so its tests did not run on %s. Resolve the conflict and push.\n' "$2" "$1"
      exit 4 ;;
  esac
  return 1
}
wait_for_ci() { # $1 repo, $2 commit, $3 pull request, $4 command to run again
  local repo="$1" commit="$2" pr="${3:-}" again="${4:-}" secs=0 lines said=no last merge merge_wait shown=no settled=no
  while :; do
    merge_wait=no
    if lines=$(ci_lines "$repo" "$commit" label); then
      grep -q '^pending 0 rerun ' <<<"$lines" || shown=yes
      ci_unsettled "$lines" || settled=yes
      if [ -z "$lines" ]; then
        if [ "$secs" -ge "$CI_GRACE_SECONDS" ]; then
          [ "${require_ci:-no}" = yes ] || { printf 'No CI checks ran on %s\n' "$commit"; return 0; }
          if ci_merge "$commit" "$pr" "$again"; then
            ci_moved "$commit" "$pr" "$again"
            printf 'No CI checks ran on %s\n' "$commit"
            exit 4
          fi
          merge_wait=yes
        fi
      elif grep -q '^fail [0-9]* - ' <<<"$lines" || { grep -q '^fail ' <<<"$lines" && ! ci_unsettled "$lines"; }; then
        ci_moved "$commit" "$pr" "$again"
        printf 'CI did not pass on %s. Failing checks:\n' "$commit"
        ci_failing "$lines"
        exit 4
      elif ! grep -q '^pending ' <<<"$lines"; then
        last=$(awk '{ if ($2 > m) m = $2 } END { print m + 0 }' <<<"$lines")
        if ! { [ "$secs" -lt "$CI_GRACE_SECONDS" ] && [ $(( $(date -u +%s) - last )) -lt "$CI_GRACE_SECONDS" ]; }; then
          [ "${require_ci:-no}" = yes ] || return 0
          ci_merge "$commit" "$pr" "$again" && return 0
          merge_wait=yes
        fi
      fi
    elif [ "$secs" -ge "$CI_TIMEOUT_SECONDS" ] && { [ -z "$ci_old_job" ] || [ "$settled" = yes ]; }; then
      ci_moved "$commit" "$pr" "$again"
      not_reviewed "could not read CI on $commit"
    fi
    if [ "$secs" -ge "$CI_TIMEOUT_SECONDS" ]; then
      ci_moved "$commit" "$pr" "$again"
      if [ -n "$ci_old_job" ] && [ "$shown" = no ]; then
        die "the new attempt of job $ci_old_job did not show within $CI_TIMEOUT_SECONDS seconds" 11
      fi
      if [ -n "$ci_old_job" ] && [ "$settled" = no ]; then
        die "the new attempt of job $ci_old_job did not finish within $CI_TIMEOUT_SECONDS seconds" 11
      fi
      if [ "$merge_wait" = yes ]; then
        printf 'The merge state of pull request #%s could not be read within %s seconds (last read: %s).\n' "$pr" "$CI_TIMEOUT_SECONDS" "${merge:-empty}"
      else
        printf 'CI did not finish on %s within %s seconds. Still running:\n' "$commit" "$CI_TIMEOUT_SECONDS"
        grep '^pending ' <<<"$lines" | sed -E 's/^pending [0-9]+ [^ ]+ /- /'
      fi
      exit 4
    fi
    [ "$said" = yes ] || { printf 'Waiting for CI on %s\n' "$commit" >&2; said=yes; }
    ci_pause
    secs=$((secs + REVIEW_INTERVAL_SECONDS))
  done
}
# Waits REVIEW_INTERVAL_SECONDS, in the background, so that a signal's trap runs at once
# rather than after the pause.
ci_pause() {
  sleep "$REVIEW_INTERVAL_SECONDS" &
  review_child=$!
  wait "$review_child"
  review_child=""
}
CI_USAGE="usage: mentat ci [--rerun <job id>] [--require-ci] <pull request number>"
# ci_before_rerun <pull request number>: run right before a job's rerun is sent; a failure refuses
# it (exit 10). Nothing here; mentat-git reads and ties the pull request again (lib/mentat-git/gh-steps.sh).
ci_before_rerun() { return 0; }
# mentat ci [--rerun <job id>] [--require-ci] <PR>. With --require-ci, a head with no CI
# checks, a conflicting pull request or an unreadable merge state exits 4 as in mentat review.
# With --rerun, the job is rerun only when this command's
# own read of the head's CI labels that job never started at its attempt 3 or less, or labels
# it failed while no other attempt of it is later or did not pass, unless it never started
# (ci_spent: GitHub's run attempts record the one rerun, per job name in a run of several
# jobs), and the check of its name passed on the tip of the repository's default branch, read
# once and waited on while it runs there; else it exits 10, rerunning nothing, and a failed
# rerun request exits 11. When that read also holds a failing check with no label, it exits 4
# as the wait does, rerunning nothing. A failed read
# of the repository, the job or the head before the request is a refusal (10), and a head
# that moved by the request, or a job of another commit than the head, exits 3, rerunning
# nothing. It also refuses a never-started job when any attempt of its run held more than one
# job, and any job whose run's jobs cannot be read. GitHub takes no rerun while
# the job's run is in progress, so it first waits for the run to complete, reading the head's
# CI again each time, and exits 11, rerunning nothing, when the run is still in progress
# CI_TIMEOUT_SECONDS after the wait began, or 10 when the default branch's check still runs then.
ci() {
  local pr job="" rerun_given=no require_ci=no repo head now lines label run attempt status secs=0 finished=no fail count sha jobs spent="" name="" base="" tip="" base_lines base_state
  while :; do
    case "${1:-}" in
      --rerun)
        [ "$rerun_given" = no ] && [ $# -ge 2 ] || die "$CI_USAGE" 64
        job=$2 rerun_given=yes; shift 2 ;;
      --require-ci)
        [ "$require_ci" = no ] || die "$CI_USAGE" 64
        require_ci=yes; shift ;;
      *) break ;;
    esac
  done
  [ $# -eq 1 ] || die "$CI_USAGE" 64
  pr=$1
  [ "$rerun_given" = no ] || case "$job" in '' | *[!0-9]*) die "$CI_USAGE" 64 ;; esac
  case "$pr" in '' | *[!0-9]*) die "$CI_USAGE" 64 ;; esac
  # Before a rerun request, a failed read refuses the rerun.
  if [ -n "$job" ]; then fail=10; else fail=1; fi
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    die "could not read the repository with gh" "$fail"
  fi
  if ! head=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$head" ]; then die "could not read pull request #$pr" "$fail"; fi
  if [ -n "$job" ]; then
    # What the wait needs to know the job's new attempt by: its run and its run attempt; and
    # the old attempt's own check run (the one the job's check_run_url names), to leave out.
    IFS=$'\t' read -r ci_old_run ci_old_attempt ci_old_id sha < <(gh_call api "repos/$repo/actions/jobs/$job" | jq -r '[.run_id, .run_attempt, (.check_run_url // "" | sub(".*/check-runs/"; "")), .head_sha] | map(. // "" | tostring) | join("\t")')
    case "$ci_old_run$ci_old_attempt$ci_old_id" in *[!0-9]*) ci_old_run="" ;; esac
    if [ -z "$ci_old_run" ] || [ -z "$ci_old_attempt" ] || [ -z "$ci_old_id" ] || [ -z "$sha" ]; then die "could not read job $job; nothing rerun" 10; fi
    # A push since the job ran made its cancellation obsolete: the head's own CI decides.
    [ "$sha" = "$head" ] || die "the head moved from $sha, job $job's commit, to $head; nothing rerun; run mentat ci again" 3
    run=$ci_old_run
    # The jobs of all the run's attempts: a single-job run holds one job in each attempt.
    if ! jobs=$(gh_call api --paginate "repos/$repo/actions/runs/$run/jobs?filter=all" | jq -c -s '[.[].jobs[]] | unique_by(.id)') ||
      ! count=$(jq 'group_by(.run_attempt) | map(length) | max' <<<"$jobs"); then
      die "could not read the jobs of run $run; nothing rerun" 10
    fi
    while :; do
      lines=$(ci_lines "$repo" "$head" label) || die "could not read CI on $head, so job $job is not confirmed failed or never started; nothing rerun" 10
      label=$(awk -v j="$job" '$1 == "fail" { n = split($3, f, ":"); if (f[n] == j && (n == 3 || f[1] == "failed")) { print $3; exit } }' <<<"$lines")
      [ -n "$label" ] || die "job $job is neither labeled never started nor a failed check on $head; nothing rerun" 10
      case "$label" in
        failed:*)
          attempt=${label#failed:*:} attempt=${attempt%%:*}
          # In a run of several jobs, the wait knows the job's new attempt by its name too.
          if [ "$count" != 1 ] && [ -z "$ci_old_name" ]; then
            ci_old_name=$(jq -r --argjson id "$job" 'map(select(.id == $id)) | first | .name // ""' <<<"$jobs") || ci_old_name=""
            [ -n "$ci_old_name" ] || die "could not read the name of job $job in run $run; nothing rerun" 10
          fi
          if [ -z "$spent" ]; then spent=$(ci_spent "$repo" "$jobs" "$job" "$attempt") || die "could not read the jobs of run $run; nothing rerun" 10; fi
          case "$spent" in
            later) die "run $run has an attempt after job $job's; nothing rerun" 10 ;;
            none) ;;
            *) die "another attempt of run $run ($spent) did not pass, so its one rerun is used; nothing rerun" 10 ;;
          esac ;;
        *)
          attempt=${label#*:} attempt=${attempt%%:*}
          # Only a single-job run's never-started job is rerun (each attempt held one job):
          # GitHub's job rerun also reruns the jobs that need it.
          [ "$count" = 1 ] || die "an attempt of run $run has $count jobs, and mentat ci --rerun reruns a never-started job only in a single-job run; nothing rerun" 10
          [ "$attempt" -lt 4 ] || die "job $job never started at attempt $attempt, after three reruns; nothing rerun" 10 ;;
      esac
      # Another failing check with no label needs a fix, not a rerun; another labeled one
      # waits for its own rerun.
      if grep -q '^fail [0-9]* - ' <<<"$lines"; then
        ci_moved "$head" "$pr" "mentat ci"
        printf 'CI did not pass on %s. Failing checks:\n' "$head"
        ci_failing "$lines"
        exit 4
      fi
      # A failed check is rerun only once the check of its name passed on the tip of the
      # repository's default branch, read once, and waited on while it runs there.
      base_state=""
      if [ -z "${label%%failed:*}" ]; then
        name=$(awk -v l="$label" '$1 == "fail" && $3 == l { sub(/^[^ ]+ [^ ]+ [^ ]+ /, ""); print; exit }' <<<"$lines")
        if [ -z "$tip" ]; then
          base=$(gh_call api "repos/$repo" | jq -r '.default_branch // ""') || base=""
          [ -n "$base" ] || die "could not read the default branch of $repo; nothing rerun" 10
          tip=$(gh_call api "repos/$repo/git/ref/heads/$base" | jq -r '.object.sha // ""') || tip=""
          [ -n "$tip" ] || die "could not read the tip of $base; nothing rerun" 10
        fi
        base_lines=$(ci_lines "$repo" "$tip") || die "could not read CI on $base ($tip), so check $name is not confirmed passing there; nothing rerun" 10
        base_state=$(awk -v n="$name" '{ s = $1; sub(/^[^ ]+ [^ ]+ [^ ]+ /, "") } $0 == n { seen[s] = 1 }
          END { print (seen["fail"] ? "fail" : seen["pending"] ? "pending" : seen["pass"] ? "pass" : "missing") }' <<<"$base_lines")
        case "$base_state" in
          fail) die "check $name failed on $base ($tip) too; nothing rerun" 10 ;;
          missing) die "no check named $name on $base ($tip), so its pass there is not confirmed; nothing rerun" 10 ;;
        esac
      fi
      [ "$finished" = no ] || [ "$base_state" = pending ] || break
      if [ "$finished" = no ]; then
        status=$(gh_call api "repos/$repo/actions/runs/$run" | jq -r '.status // ""') || status=""
        case "$status" in
          completed) finished=yes; continue ;;
          queued | in_progress | waiting | requested | pending | action_required) ;;
          *) die "could not read the status of run $run; nothing rerun" 10 ;;
        esac
      fi
      [ "$secs" -lt "$CI_TIMEOUT_SECONDS" ] || ci_moved "$head" "$pr" "mentat ci"
      [ "$secs" -lt "$CI_TIMEOUT_SECONDS" ] || [ "$finished" = yes ] || die "run $run did not complete within $CI_TIMEOUT_SECONDS seconds, and GitHub takes no rerun while it runs; nothing rerun" 11
      [ "$secs" -lt "$CI_TIMEOUT_SECONDS" ] || die "check $name is still running on $base ($tip) after $CI_TIMEOUT_SECONDS seconds, so its pass there is not confirmed; nothing rerun" 10
      if [ "$secs" = 0 ]; then
        if [ "$finished" = no ]; then printf 'Waiting for run %s to complete before rerunning job %s\n' "$run" "$job" >&2
        else printf 'Waiting for check %s on %s (%s) before rerunning job %s\n' "$name" "$base" "$tip" "$job" >&2; fi
      fi
      ci_pause
      secs=$((secs + REVIEW_INTERVAL_SECONDS))
    done
    if ! now=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$now" ]; then die "could not read pull request #$pr; nothing rerun" 10; fi
    [ "$now" = "$head" ] || die "the head moved from $head; nothing rerun; run mentat ci again" 3
    ci_before_rerun "$pr" || die "pull request #$pr was refused right before the rerun; nothing rerun" 10
    gh_call api -X POST "repos/$repo/actions/jobs/$job/rerun" >/dev/null || die "GitHub did not rerun job $job" 11
    if [ -n "$tip" ]; then
      printf 'Rerunning job %s, which failed at attempt %s and passed on %s (%s)\n' "$job" "$attempt" "$base" "$tip"
    else
      printf 'Rerunning job %s, which never started at attempt %s\n' "$job" "$attempt"
    fi
    ci_old_job=$job
  fi
  wait_for_ci "$repo" "$head" "$pr" "mentat ci"
  if ! now=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$now" ]; then die "could not read pull request #$pr"; fi
  [ "$now" = "$head" ] || die "the head moved from $head; run mentat ci again" 3
  printf 'CI passed on %s\n' "$head"
}
