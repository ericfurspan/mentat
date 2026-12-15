#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat ci`, which waits for CI on a pull request's head and
# reviews nothing, and for the review command's usage errors, using a stub gh.
# The wait for CI is the same one every review runs after its model run. Prints PASS/FAIL per
# case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin"
failures=0
check() { if eval "$2"; then printf 'PASS: review %s\n' "$1"; else printf 'FAIL: review %s\n' "$1"; failures=$((failures + 1)); fi; }

# State lives in $STUB: head, mergeable (MERGEABLE when absent, mergeable_later from the
# second read on; fail fails the read), and check_runs.json (check_runs_later.json from the
# second read on, check_runs_last.json from the third). A file named push_on_ci holds a head to switch to when CI is read.
# An Actions job, a check run's annotations, a workflow run and its jobs
# read job_<job id>.json, annotations_<check run id>.json, run.json (run_later.json from the
# second CI read on) and run_jobs.json (the jobs of all the run's attempts; run_jobs_<run
# id>.json first, for a run of its own); a missing file,
# as by a wrong id, is a failed read, as is a job's read before the CI read that
# job_<job id>_from names. A job's rerun request fails while a file named
# rerun_fails exists; else it runs the file on_rerun, if any, as the state GitHub shows after it.
# The repository read fails while a file named repo_fails exists; its details (the default
# branch) are the file repo.json. The pull request's base branch is the file base. A branch's
# tip is the file ref_<branch>.json, else base_ref.json. CI on commit 3333... reads
# base_runs.json (base_runs_later.json from the third read on), counted in base_reads, and
# on commit 4444... reads other_runs.json. Any other call is recorded and fails.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "repo view") [ ! -f "$STUB/repo_fails" ] || exit 1; echo owner/repo ;;
  "pr view")
    case "$*" in
      *mergeable*)
        n=$(($(cat "$STUB/merge_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/merge_reads"
        m=MERGEABLE; [ -f "$STUB/mergeable" ] && m=$(cat "$STUB/mergeable")
        [ "$n" -gt 1 ] && [ -f "$STUB/mergeable_later" ] && m=$(cat "$STUB/mergeable_later")
        [ "$m" != fail ] || exit 1
        echo "$m" ;;
      *headRefOid*) cat "$STUB/head" ;;
      *baseRefName*) cat "$STUB/base" 2>/dev/null || exit 99 ;;
      *) exit 99 ;;
    esac ;;
  "api --paginate")
    case "$3" in
      */commits/4444444444444444444444444444444444444444/check-runs) cat "$STUB/other_runs.json" 2>/dev/null || exit 99 ;;
      */commits/3333333333333333333333333333333333333333/check-runs)
        n=$(($(cat "$STUB/base_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/base_reads"
        if [ "$n" -ge 3 ] && [ -f "$STUB/base_runs_later.json" ]; then cat "$STUB/base_runs_later.json"; else cat "$STUB/base_runs.json" 2>/dev/null || exit 99; fi ;;
      */check-runs)
        n=$(($(cat "$STUB/ci_reads" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/ci_reads"
        [ -f "$STUB/push_on_ci" ] && cp "$STUB/push_on_ci" "$STUB/head"
        if [ "$n" -ge 3 ] && [ -f "$STUB/check_runs_last.json" ]; then cat "$STUB/check_runs_last.json"
        elif [ "$n" -ge 2 ] && [ -f "$STUB/check_runs_later.json" ]; then cat "$STUB/check_runs_later.json"; else cat "$STUB/check_runs.json"; fi ;;
      "repos/owner/repo/actions/runs/"*"/jobs?filter=all")
        r=${3#repos/owner/repo/actions/runs/}; r=${r%%/*}
        cat "$STUB/run_jobs_$r.json" 2>/dev/null || cat "$STUB/run_jobs.json" 2>/dev/null || exit 99 ;;
      *) exit 99 ;;
    esac ;;
  "api -X")
    case "$3 $4" in
      "POST repos/owner/repo/actions/jobs/"*/rerun)
        [ ! -f "$STUB/rerun_fails" ] || exit 1
        # shellcheck disable=SC1091
        [ ! -f "$STUB/on_rerun" ] || . "$STUB/on_rerun" ;;
      *) exit 99 ;;
    esac ;;
  "api repos/owner/repo/actions/jobs/"*)
    [ ! -f "$STUB/job_${2##*/}_from" ] || [ "$(cat "$STUB/ci_reads" 2>/dev/null || echo 0)" -ge "$(cat "$STUB/job_${2##*/}_from")" ] || exit 99
    cat "$STUB/job_${2##*/}.json" 2>/dev/null || exit 99 ;;
  "api repos/owner/repo") cat "$STUB/repo.json" 2>/dev/null || exit 99 ;;
  "api repos/owner/repo/git/ref/heads/"*) cat "$STUB/ref_${2#repos/owner/repo/git/ref/heads/}.json" 2>/dev/null || cat "$STUB/base_ref.json" 2>/dev/null || exit 99 ;;
  "api repos/owner/repo/check-runs/"*/annotations) id=${2%/annotations}; cat "$STUB/annotations_${id##*/}.json" 2>/dev/null || exit 99 ;;
  "api repos/owner/repo/actions/runs/"*)
    if [ "$(cat "$STUB/ci_reads" 2>/dev/null || echo 0)" -ge 2 ] && [ -f "$STUB/run_later.json" ]; then cat "$STUB/run_later.json"
    else cat "$STUB/run.json" 2>/dev/null || exit 99; fi ;;
  *) exit 99 ;;
esac
STUBEOF
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH" MENTAT_REVIEW_INTERVAL_SECONDS=1 MENTAT_CI_TIMEOUT_SECONDS=2 MENTAT_CI_GRACE_SECONDS=1

H=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222
reset() {
  rm -f "$STUB"/*
  echo "$H" >"$STUB/head"
  runs completed success >"$STUB/check_runs.json"
}
runs() { if [ $# = 0 ]; then echo '{"check_runs":[]}'; else printf '{"check_runs":[{"name":"test","status":"%s","conclusion":"%s"}]}\n' "$1" "$2"; fi; }
runci() { "$mentat" ci 7 >"$STUB/out" 2>&1; echo $?; }

reset; runs in_progress null >"$STUB/check_runs.json"; runs completed success >"$STUB/check_runs_later.json"; rc=$(runci)
check "ci waits for running CI, then passes (exit 0)" '[ "$rc" = 0 ] && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "CI passed on $H" "$STUB/out"'
check "ci reads CI by the head commit" 'grep -q "repos/owner/repo/commits/$H/check-runs" "$STUB/calls"'
check "ci posts nothing" '! grep -q -- "-X POST\|pr comment" "$STUB/calls"'
reset; runs completed failure >"$STUB/check_runs.json"; rc=$(runci)
check "ci reports failed CI (exit 4) and names the check, with no review" '[ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- test" "$STUB/out" && ! grep -q "not posted" "$STUB/out"'
reset; runs queued null >"$STUB/check_runs.json"; rc=$(runci)
check "ci reports CI still running at the timeout (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not finish on $H" "$STUB/out"'
reset; runs >"$STUB/check_runs.json"; rc=$(runci)
check "ci with no CI at all passes after the grace period (exit 0), saying no check ran" '[ "$rc" = 0 ] && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "CI passed on $H" "$STUB/out" && grep -qx "No CI checks ran on $H" "$STUB/out"'
reset; echo "$OLD" >"$STUB/push_on_ci"; rc=$(runci)
check "ci catches a push during the wait (exit 3)" '[ "$rc" = 3 ] && ! grep -q "CI passed" "$STUB/out"'
reset; runs completed failure >"$STUB/check_runs.json"; echo "$OLD" >"$STUB/push_on_ci"; rc=$(runci)
check "ci catches a push while CI fails on the old head (exit 3, not 4)" '[ "$rc" = 3 ] && grep -q "the head moved from $H" "$STUB/out" && ! grep -q "CI did not pass" "$STUB/out"'
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
reset; printf '{"check_runs":[{"name":"fast","status":"completed","conclusion":"success","completed_at":"%s"}]}\n' "$now" >"$STUB/check_runs.json"
printf '{"check_runs":[{"name":"fast","status":"completed","conclusion":"success","completed_at":"%s"},{"name":"slow","status":"in_progress","conclusion":null}]}\n' "$now" >"$STUB/check_runs_later.json"
# A grace period far longer than the test, so a clock tick before the first poll cannot end it.
rc=$(MENTAT_CI_GRACE_SECONDS=30 runci)
check "ci waits for checks that register after one passed (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not finish" "$STUB/out" && grep -qx -- "- slow" "$STUB/out"'
reset; runs completed skipped >"$STUB/check_runs.json"; rc=$(runci)
check "ci does not let a skipped check block (exit 0)" '[ "$rc" = 0 ] && grep -q "CI passed on $H" "$STUB/out"'
# A check GitHub never started: cancelled, its Actions job (found from details_url,
# confirmed by check_run_url) with no runner and no steps, and the check run annotated
# that no runner acquired the job. Run 500, job 600, its check run 900: GitHub gives a job
# and its check run one id, but distinct ids here catch code that reads by the wrong one.
job_url=https://github.com/owner/repo/actions/runs/500/job/600
nsruns() { printf '{"check_runs":[{"id":900,"name":"tests","status":"completed","conclusion":"%s","details_url":"%s"}%s]}\n' "$1" "$2" "${3:-}"; }
nsjob() { printf '{"id":600,"run_id":500,"head_sha":"%s","run_attempt":%s,"name":"tests","runner_name":"%s","steps":%s,"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/%s","started_at":"2026-01-01T10:00:00Z","completed_at":"2026-01-01T10:15:00Z"}\n' "${5:-$H}" "$1" "$2" "$3" "$4"; }
nsrun() { printf '{"id":500,"run_attempt":%s,"status":"%s"}\n' "$1" "${2:-completed}"; }
no_runner='[{"annotation_level":"failure","message":"The job was not acquired by Runner of type hosted even after multiple attempts"}]'
# The run's jobs over all its attempts, each argument "<job id>:<name>:<run_attempt>".
nsjobs() {
  local j id name a out=""
  for j in "$@"; do
    IFS=: read -r id name a <<<"$j"
    out="$out${out:+,}{\"id\":$id,\"name\":\"$name\",\"run_attempt\":$a}"
  done
  printf '{"jobs":[%s]}\n' "$out" >"$STUB/run_jobs.json"
}
# Job 600 never started at run attempt $1 (default 1); the job named tests in each earlier
# attempt k is job 590+k.
never_started() {
  local k=1 hist=""
  reset
  nsruns cancelled "$job_url" >"$STUB/check_runs.json"
  nsjob "${1:-1}" "" "[]" 900 >"$STUB/job_600.json"
  printf '%s\n' "$no_runner" >"$STUB/annotations_900.json"
  nsrun "${1:-1}" >"$STUB/run.json"
  while [ "$k" -lt "${1:-1}" ]; do hist="$hist $((590 + k)):tests:$k"; k=$((k + 1)); done
  # shellcheck disable=SC2086
  nsjobs $hist "600:tests:${1:-1}"
  # Its rerun's job, which no check run shows until a fixture says so.
  printf '{"id":601,"run_id":500,"head_sha":"%s","run_attempt":%s,"name":"tests","check_run_url":"https://api.github.com/repos/owner/repo/check-runs/901"}\n' "$H" "$((${1:-1} + 1))" >"$STUB/job_601.json"
}
label="- tests (never started: no runner, no steps; run 500, attempt 1, job 600)"
never_started; rc=$(runci)
check "ci labels a check GitHub never started, with its run and attempt (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qxF -- "$label" "$STUB/out"'
check "ci finds the never-started check's job from its details_url" 'grep -qx "api repos/owner/repo/actions/jobs/600" "$STUB/calls" && grep -qx "api repos/owner/repo/check-runs/900/annotations" "$STUB/calls"'
never_started; nsruns cancelled "$job_url" | sed 's/"id":900/"id":600/' >"$STUB/check_runs.json"
nsjob 1 "" "[]" 600 >"$STUB/job_600.json"; mv "$STUB/annotations_900.json" "$STUB/annotations_600.json"; rc=$(runci)
check "ci labels a never-started check whose job and check run share one id, as on GitHub (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "$label" "$STUB/out"'
never_started 4; rc=$(runci)
check "ci labels a check still never started at attempt 4 with that attempt (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "- tests (never started: no runner, no steps; run 500, attempt 4, job 600)" "$STUB/out"'
# The label's attempt counts this job's own runs: job build (581) was rerun in run attempts 2
# and 3 (582, 583), and tests never started at attempt 1 (591) nor at 4 (600), its first
# rerun. A job also listed again under a later attempt it was not rerun in counts once.
never_started 4; nsjobs 591:tests:1 581:build:1 582:build:2 591:tests:1 583:build:3 591:tests:1 600:tests:4; rc=$(runci)
check "ci labels a never-started job with its own attempt, not the run's (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "- tests (never started: no runner, no steps; run 500, attempt 2, job 600)" "$STUB/out"'
plain() { [ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- tests" "$STUB/out" && ! grep -q "never started" "$STUB/out"; }
failed_line="- tests (failed; run 500, attempt 1, job 600)"
never_started; nsruns failure "$job_url" >"$STUB/check_runs.json"; rc=$(runci)
check "ci gives a failed (not cancelled) Actions check its run, attempt and job, not the never-started label (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qxF -- "$failed_line" "$STUB/out" && ! grep -q "never started" "$STUB/out"'
never_started; nsruns failure "$job_url" >"$STUB/check_runs.json"; nsjob 1 "" "[]" 901 >"$STUB/job_600.json"; rc=$(runci)
check "ci gives a failed check whose job names another check run the plain line (exit 4)" 'plain'
never_started; nsruns failure "https://ci.example.com/build/600" >"$STUB/check_runs.json"; rc=$(runci)
check "ci gives a failed check that is no Actions job the plain line (exit 4)" 'plain'
never_started; nsjob 1 "GitHub Actions 5" "[]" 900 >"$STUB/job_600.json"; rc=$(runci)
check "ci gives a cancelled check whose job had a runner the plain line (exit 4)" 'plain'
never_started; nsjob 1 "" '[{"name":"Set up job"}]' 900 >"$STUB/job_600.json"; rc=$(runci)
check "ci gives a cancelled check whose job ran steps the plain line (exit 4)" 'plain'
never_started; echo '[{"annotation_level":"notice","message":"Due to capacity constraints, jobs may queue longer."}]' >"$STUB/annotations_900.json"; rc=$(runci)
check "ci gives a cancelled check without the no-runner annotation (a person, concurrency group or timeout) the plain line (exit 4)" 'plain'
never_started; nsjob 1 "" "[]" 901 >"$STUB/job_600.json"; rc=$(runci)
check "ci gives a check whose job names another check run the plain line (exit 4)" 'plain'
never_started; nsruns cancelled "https://ci.example.com/build/600" >"$STUB/check_runs.json"; rc=$(runci)
check "ci gives a cancelled check that is no Actions job the plain line, reading no job (exit 4)" 'plain && ! grep -q "actions/jobs" "$STUB/calls"'
never_started; rm "$STUB/job_600.json"; rc=$(runci)
check "ci gives the plain line when the job cannot be read (exit 4)" 'plain'
never_started; rm "$STUB/annotations_900.json"; rc=$(runci)
check "ci gives the plain line when the annotations cannot be read (exit 4)" 'plain'
never_started; nsruns cancelled "$job_url" ',{"id":700,"name":"lint","status":"completed","conclusion":"failure"}' >"$STUB/check_runs.json"; rc=$(runci)
check "ci labels the never-started check and gives another failing check the plain line (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "$label" "$STUB/out" && grep -qx -- "- lint" "$STUB/out"'
reset; echo '{"check_runs":[{"name":"lint (never started: no runner, no steps; run 500, attempt 1, job 600)","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(runci)
check "ci prints a failing check whose name ends in the label's text with its name as it is (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "- lint (never started: no runner, no steps; run 500, attempt 1, job 600)" "$STUB/out"'
reset; echo '{"check_runs":[{"id":700,"name":"alert if service never started","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(runci)
check "ci prints a failing check named with the words never started as its plain line, verbatim (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "- alert if service never started" "$STUB/out"'
# Right after a rerun request the check still shows the old attempt's result while the run's
# attempt 2 holds the check's new job: the wait goes on until the new attempt's result shows.
newer() { nsjobs 600:tests:1 601:tests:2; }
never_started; nsrun 2 >"$STUB/run.json"; newer
echo '{"check_runs":[{"id":601,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"}]}' >"$STUB/check_runs_later.json"
rc=$(runci)
check "ci after a rerun waits past the old attempt's cancelled result for the new one (exit 0)" '[ "$rc" = 0 ] && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "CI passed on $H" "$STUB/out" && ! grep -q "CI did not pass" "$STUB/out"'
never_started; nsrun 2 >"$STUB/run.json"; newer; rc=$(runci)
check "ci never reports the old attempt's result while the run's newer attempt holds the check's job (exit 4, still running)" '[ "$rc" = 4 ] && grep -q "CI did not finish on $H" "$STUB/out" && grep -qx -- "- tests" "$STUB/out" && ! grep -q "CI did not pass\|never started" "$STUB/out"'
never_started; nsrun 2 >"$STUB/run.json"; nsjobs 600:tests:1 599:build:1 601:build:2; rc=$(runci)
check "ci labels a never-started check when its run's newer attempt holds only another check's job (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qxF -- "$label" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
# A workflow may put github.run_attempt in its job's name: in a single-job run, job 600 is
# "tests attempt 1" and its rerun, job 601, "tests attempt 2". The job's attempt and its new
# attempt go by the run and its run attempt, not by name.
renamed() {
  never_started "$@"
  sed 's/"name":"tests"/"name":"tests attempt 1"/' "$STUB/check_runs.json" >"$STUB/renamed.json" && mv "$STUB/renamed.json" "$STUB/check_runs.json"
  sed 's/"name":"tests"/"name":"tests attempt 2"/' "$STUB/job_601.json" >"$STUB/renamed.json" && mv "$STUB/renamed.json" "$STUB/job_601.json"
  printf '{"check_runs":[{"id":900,"name":"tests attempt 1","status":"completed","conclusion":"cancelled","details_url":"%s"},{"id":901,"name":"tests attempt 2","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"}]}\n' "$job_url" >"$STUB/after_rerun.json"
}
renamed 2; nsjobs "591:tests attempt 1:1" "600:tests attempt 2:2"; rc=$(runci)
check "ci labels a never-started job of a single-job run with its run attempt when its name holds the attempt (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "- tests attempt 1 (never started: no runner, no steps; run 500, attempt 2, job 600)" "$STUB/out"'
renamed; nsjobs "600:tests attempt 1:1" "601:tests attempt 2:2"; nsrun 2 >"$STUB/run.json"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"; rc=$(runci)
check "ci passes on a single-job run's renamed new attempt while the old attempt's check run is still listed (exit 0)" '[ "$rc" = 0 ] && grep -q "CI passed on $H" "$STUB/out"'
# A separate check (report, check run 950) links to the new job 601, whose own check run (901)
# is not listed yet: the old attempt's check stays in, so report's pass does not end the wait.
never_started; nsrun 2 >"$STUB/run.json"; newer
nsruns cancelled "$job_url" ',{"id":950,"name":"report","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"}' >"$STUB/check_runs.json"; rc=$(runci)
check "ci keeps a single-job run's old attempt while only another check links to its latest job (exit 4, still running)" '[ "$rc" = 4 ] && grep -q "CI did not finish on $H" "$STUB/out" && grep -qx -- "- tests" "$STUB/out" && ! grep -q "CI passed" "$STUB/out"'
# Attempts 1 and 2 (check runs 900 and 901) both never started, and attempt 3 (job 602) has no
# check run yet: neither old one is left out, so the wait goes on.
renamed; nsjobs "600:tests attempt 1:1" "601:tests attempt 2:2" "602:tests attempt 3:3"; nsrun 3 >"$STUB/run.json"
printf '{"id":601,"run_id":500,"head_sha":"%s","run_attempt":2,"name":"tests attempt 2","runner_name":"","steps":[],"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/901"}\n' "$H" >"$STUB/job_601.json"
cp "$STUB/annotations_900.json" "$STUB/annotations_901.json"
sed 's/"success"/"cancelled"/' "$STUB/after_rerun.json" >"$STUB/check_runs.json"; rc=$(runci)
check "ci waits on a single-job run's old attempts until its latest attempt's check shows (exit 4, still running)" '[ "$rc" = 4 ] && grep -q "CI did not finish on $H" "$STUB/out" && ! grep -q "No CI checks ran\|CI passed" "$STUB/out"'
# The label does not depend on whether GitHub would take a rerun now: a never-started check
# is labeled while its run is still in progress (a sibling job outlasting the wait), and
# without reading the run at all.
never_started; nsrun 1 in_progress >"$STUB/run.json"; rc=$(runci)
check "ci labels a never-started check while its run is still in progress (exit 4)" '[ "$rc" = 4 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qxF -- "$label" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
never_started; rm "$STUB/run.json"; rc=$(runci)
check "ci labels a never-started check without reading its run (exit 4)" '[ "$rc" = 4 ] && grep -qxF -- "$label" "$STUB/out" && ! grep -qx "api repos/owner/repo/actions/runs/500" "$STUB/calls"'
# A failed read of its run's jobs leaves only that check unlabeled; the other checks stand.
never_started; nsruns cancelled "$job_url" ',{"id":700,"name":"lint","status":"completed","conclusion":"failure"}' >"$STUB/check_runs.json"; rm "$STUB/run_jobs.json"; rc=$(runci)
check "ci gives a never-started check the plain line when its run's jobs cannot be read, and still reports the other failing check (exit 4)" 'plain && grep -qx -- "- lint" "$STUB/out"'
# Two never-started checks in run 500, tests (job 600) and lint (job 610); tests has been
# rerun, so the run is on attempt 2 holding its new job 601 (and lint's old job, should the
# list carry it over). While job 601 runs, lint is labeled and tests is not (exit 4).
never_started; nsrun 2 in_progress >"$STUB/run.json"; nsjobs 600:tests:1 601:tests:2 610:lint:1
echo '{"id":610,"run_id":500,"run_attempt":1,"name":"lint","runner_name":"","steps":[],"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/910"}' >"$STUB/job_610.json"
cp "$STUB/annotations_900.json" "$STUB/annotations_910.json"
lint='{"id":910,"name":"lint","status":"completed","conclusion":"cancelled","details_url":"https://github.com/owner/repo/actions/runs/500/job/610"}'
printf '{"check_runs":[{"id":601,"name":"tests","status":"in_progress","conclusion":null,"details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$lint" >"$STUB/check_runs.json"
rc=$(runci)
check "ci with two never-started checks, one rerun and still running, labels the other at once (exit 4)" '[ "$rc" = 4 ] && [ "$(cat "$STUB/ci_reads")" = 1 ] && grep -q "CI did not pass on $H" "$STUB/out" && grep -qxF -- "- lint (never started: no runner, no steps; run 500, attempt 1, job 610)" "$STUB/out" && ! grep -q "^- tests" "$STUB/out"'
# Two jobs of run 500 named tests (600 and 620): which one a label means is not certain, so
# the check gets the plain line, also once the other one's rerun (621) is in the run's newer
# attempt, rather than waiting on that rerun as if it were this job's.
never_started; nsjobs 600:tests:1 620:tests:1; rc=$(runci)
check "ci gives a never-started check the plain line when another job of its run has its name (exit 4)" 'plain'
never_started; nsrun 2 >"$STUB/run.json"; nsjobs 600:tests:1 620:tests:1 621:tests:2; rc=$(runci)
check "ci gives that check the plain line, not a wait, after the same-named job is rerun (exit 4)" 'plain'
# mentat ci --rerun <job id> <N>: reruns the job only once its own read of the head labels that
# job never started, then waits. GitHub shows job 600's new attempt as job 601 (check run 901).
rerunci() { "$mentat" ci --rerun "$1" 7 >"$STUB/out" 2>&1; echo $?; }
rerun_call="api -X POST repos/owner/repo/actions/jobs/600/rerun"
reran() { grep -qxF -- "$rerun_call" "$STUB/calls"; }
no_rerun() { ! grep -q -- "-X POST" "$STUB/calls"; }
new_job() { printf '{"check_runs":[{"id":901,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"}]}\n'; }
# Each wait read starts over after the rerun request (the verifying read was the first).
never_started; echo 'rm -f "$STUB/ci_reads"' >"$STUB/on_rerun"; new_job >"$STUB/check_runs_last.json"
rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun reruns the job, waits past the old attempt still shown after the grace, then passes on the new job (exit 0)" '[ "$rc" = 0 ] && reran && [ "$(cat "$STUB/ci_reads")" -ge 3 ] && grep -q "CI passed on $H" "$STUB/out" && ! grep -q "CI did not pass" "$STUB/out"'
renamed; echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun takes a single-job run's new attempt by its run attempt when its name holds the attempt (exit 0)" '[ "$rc" = 0 ] && reran && grep -q "CI passed on $H" "$STUB/out"'
for gone in job_600.json annotations_900.json; do
  never_started; printf 'rm -f "$STUB/ci_reads" "$STUB/%s"\n' "$gone" >"$STUB/on_rerun"; new_job >"$STUB/check_runs_last.json"
  rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
  check "ci --rerun, with the old job's $gone unreadable right after the rerun, reports no old cancellation and waits for the new job (exit 0)" '[ "$rc" = 0 ] && reran && grep -q "CI passed on $H" "$STUB/out" && ! grep -q "CI did not pass" "$STUB/out"'
done
# The rerun job counts as running until a check run of its new attempt shows; a poll that
# shows neither the old job nor its new one, or a new one that cannot be confirmed, passes
# nothing, and at the timeout the rerun exits 11.
never_started; echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs_later.json"' >"$STUB/on_rerun"
echo '{"check_runs":[{"id":700,"name":"lint","status":"completed","conclusion":"success"}]}' >"$STUB/after_rerun.json"
rc=$(rerunci 600)
check "ci --rerun takes no pass from other checks while a poll omits the rerun job's check (exit 11)" '[ "$rc" = 11 ] && reran && ! grep -q "CI passed" "$STUB/out" && grep -q "did not show" "$STUB/out"'
never_started; echo 'rm -f "$STUB/ci_reads" "$STUB/job_601.json"; cp "$STUB/after_rerun.json" "$STUB/check_runs_later.json"' >"$STUB/on_rerun"; new_job >"$STUB/after_rerun.json"
rc=$(rerunci 600)
check "ci --rerun takes no pass from a check of the job's name whose job is not confirmed its new attempt (exit 11)" '[ "$rc" = 11 ] && reran && ! grep -q "CI passed" "$STUB/out"'
# A cancelled check of the job's run (901) whose job cannot be read yet is held as running
# until a read confirms it the job's new attempt: here from the second read on, when it shows
# never started again, at attempt 2; never, and the rerun exits 11.
for from in 2 99; do
  never_started; nsjobs 600:tests:1 601:tests:2; mv "$STUB/run_jobs.json" "$STUB/after_run_jobs.json"; nsjobs 600:tests:1
  cp "$STUB/annotations_900.json" "$STUB/annotations_901.json"
  printf '{"id":601,"run_id":500,"run_attempt":2,"name":"tests","runner_name":"","steps":[],"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/901"}\n' >"$STUB/job_601.json"
  new_job | sed 's/"success"/"cancelled"/' >"$STUB/after_rerun.json"
  echo "rm -f \"\$STUB/ci_reads\"; echo $from >\"\$STUB/job_601_from\"; cp \"\$STUB/after_rerun.json\" \"\$STUB/check_runs.json\"; cp \"\$STUB/after_run_jobs.json\" \"\$STUB/run_jobs.json\"" >"$STUB/on_rerun"
  rc=$(MENTAT_CI_TIMEOUT_SECONDS=3 rerunci 600)
  if [ "$from" = 2 ]; then
    check "ci --rerun holds a cancelled check of the job's run until its job can be read, then reports it (exit 4)" '[ "$rc" = 4 ] && reran && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -qxF -- "- tests (never started: no runner, no steps; run 500, attempt 2, job 601)" "$STUB/out"'
  else
    check "ci --rerun holds a cancelled check of the job's run whose job is never read, and exits 11 at the timeout" '[ "$rc" = 11 ] && reran && grep -q "did not show" "$STUB/out" && ! grep -q "CI did not pass" "$STUB/out"'
  fi
done
# Another check of the job's name (check run 950) links to the new job 601, whose own check
# run is 901: it is not the new attempt's check, so its pass is not the job's.
never_started; echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs_later.json"' >"$STUB/on_rerun"; new_job | sed 's/"id":901/"id":950/' >"$STUB/after_rerun.json"
rc=$(rerunci 600)
check "ci --rerun takes no pass from a check of the job's name that links to the new job but is not its check run (exit 11)" '[ "$rc" = 11 ] && reran && ! grep -q "CI passed" "$STUB/out" && grep -q "did not show" "$STUB/out"'
# Only a check of the rerun job's run waits for its new attempt. Another check of its name
# (check run 930) that fails before the new attempt shows keeps its result: one of another
# workflow's run (530), one with no Actions job, and one linking to the new job but not its
# check run.
for other in https://github.com/owner/repo/actions/runs/530/job/630 https://ci.example.com/build/630 https://github.com/owner/repo/actions/runs/500/job/601; do
  never_started; nsruns cancelled "$job_url" ",{\"id\":930,\"name\":\"tests\",\"status\":\"completed\",\"conclusion\":\"failure\",\"details_url\":\"$other\"}" >"$STUB/after_rerun.json"
  echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
  check "ci --rerun reports a failing check of the job's name not of its run ($other) before the new attempt shows (exit 4)" '[ "$rc" = 4 ] && reran && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- tests" "$STUB/out" && ! grep -q "did not show" "$STUB/out"'
done
# A separate check (report, check run 940) linking to the old job's logs keeps its own result:
# only the old attempt's check run (900) is left out.
never_started; nsruns cancelled "$job_url" ",$(new_job | sed 's/^{"check_runs":\[//; s/\]}$//'),{\"id\":940,\"name\":\"report\",\"status\":\"completed\",\"conclusion\":\"failure\",\"details_url\":\"$job_url\"}" >"$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun reports a separate failing check that links to the old job (exit 4)" '[ "$rc" = 4 ] && reran && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- report" "$STUB/out" && ! grep -q "^- tests" "$STUB/out"'
# While the old job cannot be read, that check is held as running, not dropped, once the new
# attempt passed.
cp "$STUB/after_rerun.json" "$root/report.json"
never_started; cp "$root/report.json" "$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; echo 99 >"$STUB/job_600_from"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun holds a check of the job's run whose job cannot be read as running after the new attempt passed (exit 4)" '[ "$rc" = 4 ] && reran && ! grep -q "CI passed" "$STUB/out" && grep -q "CI did not finish on $H" "$STUB/out" && grep -qx -- "- report" "$STUB/out"'
# Two workflows' runs each hold a never-started job: tests (run 500, job 600) and lint (run
# 510, job 610, check run 910). After tests' rerun, lint's label does not end the wait until
# tests' new attempt (job 601) shows and passes, so one rerun is settled before the next.
lint_ns='{"id":910,"name":"lint","status":"completed","conclusion":"cancelled","details_url":"https://github.com/owner/repo/actions/runs/510/job/610"}'
lint_510() {
  never_started
  printf '{"id":610,"run_id":510,"run_attempt":1,"name":"lint","runner_name":"","steps":[],"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/910"}\n' >"$STUB/job_610.json"
  cp "$STUB/annotations_900.json" "$STUB/annotations_910.json"
  echo '{"jobs":[{"id":610,"name":"lint","run_attempt":1}]}' >"$STUB/run_jobs_510.json"
  nsruns cancelled "$job_url" ",$lint_ns" >"$STUB/check_runs.json"
}
lint_510
printf '{"check_runs":[{"id":901,"name":"tests","status":"in_progress","conclusion":null,"details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$lint_ns" >"$STUB/running.json"
printf '{"check_runs":[{"id":901,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$lint_ns" >"$STUB/passed.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/running.json" "$STUB/check_runs_later.json"; cp "$STUB/passed.json" "$STUB/check_runs_last.json"' >"$STUB/on_rerun"
rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun with never-started jobs in two runs waits for its own job's new attempt before exiting 4 on the other's label" '[ "$rc" = 4 ] && reran && [ "$(grep -c -- "-X POST" "$STUB/calls")" = 1 ] && [ "$(cat "$STUB/ci_reads")" -ge 3 ] && grep -qxF -- "- lint (never started: no runner, no steps; run 510, attempt 1, job 610)" "$STUB/out" && ! grep -q "^- tests" "$STUB/out"'
# Once the new attempt (901) has passed, a queued check of the same name in another workflow's
# run (530) is not the rerun job, so lint's label ends the wait.
lint_510
printf '{"check_runs":[{"id":901,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},{"id":930,"name":"tests","status":"queued","conclusion":null,"details_url":"https://github.com/owner/repo/actions/runs/530/job/630"},%s]}\n' "$lint_ns" >"$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun ends its wait on another check's label once its job's new attempt passed, whatever else of its name runs (exit 4)" '[ "$rc" = 4 ] && reran && [ "$(cat "$STUB/ci_reads")" = 1 ] && grep -qxF -- "- lint (never started: no runner, no steps; run 510, attempt 1, job 610)" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
# A failing check with no label still ends that wait at once.
never_started; nsruns cancelled "$job_url" ',{"id":700,"name":"lint","status":"completed","conclusion":"failure"}' >"$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun ends its wait at once on a failing check with no label, before the job's new attempt shows (exit 4)" '[ "$rc" = 4 ] && reran && [ "$(cat "$STUB/ci_reads")" = 1 ] && grep -qx -- "- lint" "$STUB/out" && ! grep -q "did not show\|^- tests" "$STUB/out"'
never_started; echo 'rm -f "$STUB/ci_reads"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 11 when the job's new attempt has not shown at the timeout, not as unfinished CI" '[ "$rc" = 11 ] && reran && grep -q "did not show" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
never_started; new_job | sed 's/"completed","conclusion":"success"/"in_progress","conclusion":null/' >"$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 11 when the job's new attempt showed but is still running at the timeout, not as unfinished CI" '[ "$rc" = 11 ] && reran && grep -q "new attempt of job 600 did not finish" "$STUB/out" && ! grep -q "CI did not finish" "$STUB/out"'
never_started; echo 'rm -f "$STUB/ci_reads" "$STUB/check_runs.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 11, not 1, when the job's new attempt never showed and the last read of CI failed" '[ "$rc" = 11 ] && reran && grep -q "did not show" "$STUB/out" && ! grep -q "could not read CI" "$STUB/out"'
never_started; printf 'rm -f "$STUB/ci_reads" "$STUB/check_runs.json"; echo %s >"$STUB/head"\n' "$OLD" >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 3 when the head moved while the job's new attempt never showed and CI could not be read" '[ "$rc" = 3 ] && reran && grep -q "the head moved from $H" "$STUB/out"'
# The new attempt shows running, then every later read of CI fails (not JSON).
never_started; new_job | sed 's/"completed","conclusion":"success"/"in_progress","conclusion":null/' >"$STUB/after_rerun.json"
echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"; echo x >"$STUB/check_runs_later.json"' >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 11, not 1, when the job's new attempt showed running and the last read of CI failed" '[ "$rc" = 11 ] && reran && [ "$(cat "$STUB/ci_reads")" -ge 2 ] && grep -q "new attempt of job 600 did not finish" "$STUB/out" && ! grep -q "could not read CI" "$STUB/out"'
never_started; new_job | sed 's/"completed","conclusion":"success"/"in_progress","conclusion":null/' >"$STUB/after_rerun.json"
printf 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"; echo x >"$STUB/check_runs_later.json"; echo %s >"$STUB/head"\n' "$OLD" >"$STUB/on_rerun"; rc=$(rerunci 600)
check "ci --rerun exits 3 when the head moved while the job's new attempt showed running and the last read of CI failed" '[ "$rc" = 3 ] && reran && grep -q "the head moved from $H" "$STUB/out"'
never_started; rc=$(rerunci 601)
check "ci --rerun refuses a job its read of the head neither labels never started nor shows failed, rerunning nothing (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "neither labeled never started nor a failed check" "$STUB/out"'
never_started; rc=$(rerunci 900)
check "ci --rerun refuses the never-started check run's id, which is not its job's (exit 10)" '[ "$rc" = 10 ] && no_rerun'
reset; echo '{"check_runs":[{"id":700,"name":"lint (never started: no runner, no steps; run 500, attempt 1, job 600)","status":"completed","conclusion":"failure"}]}' >"$STUB/check_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a job named only in a failing check's own name (exit 10)" '[ "$rc" = 10 ] && no_rerun'
never_started; rm "$STUB/job_600.json"; rc=$(rerunci 600)
check "ci --rerun refuses a job it cannot confirm never started, as when its job cannot be read (exit 10)" '[ "$rc" = 10 ] && no_rerun'
never_started; nsruns cancelled "$job_url" ',{"id":700,"name":"lint","status":"completed","conclusion":"failure"}' >"$STUB/check_runs.json"; rc=$(rerunci 600)
check "ci --rerun sends nothing when another check fails on the head, printing the failures as the wait does (exit 4)" '[ "$rc" = 4 ] && no_rerun && grep -q "CI did not pass on $H" "$STUB/out" && grep -qx -- "- lint" "$STUB/out" && grep -qxF -- "$label" "$STUB/out"'
never_started; echo "$OLD" >"$STUB/push_on_ci"; rc=$(rerunci 600)
check "ci --rerun sends nothing when the head moves during its read (exit 3)" '[ "$rc" = 3 ] && no_rerun && grep -q "the head moved from $H" "$STUB/out"'
# A push after the exit-4 report: job 600 ran on the old head, and the pull request's head
# has its own CI, passing. The obsolete cancellation is no blocker.
never_started; nsjob 1 "" "[]" 900 "$OLD" >"$STUB/job_600.json"; runs completed success >"$STUB/check_runs.json"; rc=$(rerunci 600)
check "ci --rerun sends nothing for a job of an old head, saying the head moved (exit 3)" '[ "$rc" = 3 ] && no_rerun && grep -q "the head moved from $OLD" "$STUB/out"'
never_started; : >"$STUB/push_on_ci"; rc=$(rerunci 600)
check "ci --rerun refuses when the head cannot be read again before the request (exit 10)" '[ "$rc" = 10 ] && no_rerun'
never_started; rm "$STUB/head"; rc=$(rerunci 600)
check "ci --rerun refuses when the head cannot be read at all (exit 10)" '[ "$rc" = 10 ] && no_rerun'
never_started; touch "$STUB/repo_fails"; rc=$(rerunci 600)
check "ci --rerun refuses when the repository cannot be read (exit 10)" '[ "$rc" = 10 ] && no_rerun'
# mentat ci --rerun reruns only a single-job run's job: a run whose attempt holds another job
# (build) is refused, as is one whose jobs cannot be read.
never_started; rc=$(rerunci 600)
check "ci --rerun reruns the job of a single-job run" 'reran && grep -qx "api --paginate repos/owner/repo/actions/runs/500/jobs?filter=all" "$STUB/calls"'
never_started; nsjobs 600:tests:1 700:build:1; rc=$(rerunci 600)
check "ci --rerun refuses a job whose run's attempt holds another job, rerunning nothing (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "2 jobs" "$STUB/out"'
# Attempt 1 held tests (591) and build (700); tests alone was retried by hand as attempt 2
# (600), which never started either: the run is not a single-job run.
never_started 2; nsjobs 591:tests:1 700:build:1 600:tests:2; rc=$(rerunci 600)
check "ci --rerun refuses a job whose run held another job in an earlier attempt, rerunning nothing (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "2 jobs" "$STUB/out"'
never_started; rm "$STUB/run_jobs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a job when its run's jobs cannot be read (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "could not read the jobs of run 500" "$STUB/out"'
never_started; rm "$STUB/check_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a job when its read of the head's CI fails (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "could not read CI" "$STUB/out"'
# GitHub takes no rerun while the job's run is in progress: --rerun waits for the run to
# complete first, within the timeout. Run 500 shows in progress at the first read of CI, then
# completed; GitHub then shows the job's new attempt passing.
run_in_progress() {
  never_started; nsrun 1 in_progress >"$STUB/run.json"; nsrun 1 >"$STUB/run_later.json"
  new_job >"$STUB/after_rerun.json"; echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"
}
run_in_progress; rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun waits for the job's run to complete, then reruns it (exit 0)" '[ "$rc" = 0 ] && reran && [ "$(grep -cx "api repos/owner/repo/actions/runs/500" "$STUB/calls")" -ge 2 ] && grep -q "CI passed on $H" "$STUB/out"'
run_in_progress; rm "$STUB/run_later.json"; rc=$(rerunci 600)
check "ci --rerun sends nothing when the job's run does not complete before the timeout (exit 11)" '[ "$rc" = 11 ] && no_rerun && grep -q "did not complete" "$STUB/out"'
run_in_progress; rm "$STUB/run_later.json"; echo "$OLD" >"$STUB/push_on_ci"; rc=$(rerunci 600)
check "ci --rerun says the head moved, not a blocker, when it moved while the run did not complete (exit 3)" '[ "$rc" = 3 ] && no_rerun && grep -q "the head moved from $H" "$STUB/out"'
for bad in missing '{"id":500,"run_attempt":1}'; do
  never_started; if [ "$bad" = missing ]; then rm "$STUB/run.json"; else echo "$bad" >"$STUB/run.json"; fi
  rc=$(rerunci 600)
  check "ci --rerun refuses a job whose run's status cannot be read ($bad) (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "could not read the status of run 500" "$STUB/out"'
done
never_started 4; rc=$(rerunci 600)
check "ci --rerun refuses a job at its attempt 4, after three reruns (exit 10)" '[ "$rc" = 10 ] && no_rerun && grep -q "attempt 4" "$STUB/out"'
# mentat ci --rerun of a failed check: job 600 of single-job run 500 failed at run attempt $1
# (default 1), its check run 900, and the check of its name, tests, passed on the tip of the
# repository's default branch, main ($B), also the pull request's base. Each job in the run's
# list (fjobs, each argument "<job id>:<run attempt>:<conclusion or ns for never started>[:<name,
# default tests>]") has check run <job id> + 300.
B=3333333333333333333333333333333333333333
base_runs() { printf '{"check_runs":[{"id":990,"name":"%s","status":"%s","conclusion":"%s"}]}\n' "${3:-tests}" "$1" "$2"; }
fjobs() {
  local j id a c name more out=""
  for j in "$@"; do
    IFS=: read -r id a c name <<<"$j"
    if [ "$c" = ns ]; then
      more='"conclusion":"cancelled","runner_name":"","steps":[]'
      printf '%s\n' "$no_runner" >"$STUB/annotations_$((id + 300)).json"
    else
      more="\"conclusion\":\"$c\",\"runner_name\":\"GitHub Actions 2\",\"steps\":[{\"name\":\"Set up job\"}]"
    fi
    out="$out${out:+,}{\"id\":$id,\"name\":\"${name:-tests}\",\"run_attempt\":$a,$more,\"check_run_url\":\"https://api.github.com/repos/owner/repo/check-runs/$((id + 300))\"}"
  done
  printf '{"jobs":[%s]}\n' "$out" >"$STUB/run_jobs.json"
}
failed() {
  never_started "${1:-1}"
  nsruns failure "$job_url" >"$STUB/check_runs.json"
  nsjob "${1:-1}" "GitHub Actions 2" '[{"name":"Set up job"}]' 900 >"$STUB/job_600.json"
  fjobs "600:${1:-1}:failure"
  echo main >"$STUB/base"
  echo '{"default_branch":"main"}' >"$STUB/repo.json"
  printf '{"object":{"sha":"%s"}}\n' "$B" >"$STUB/base_ref.json"
  base_runs completed success >"$STUB/base_runs.json"
  new_job >"$STUB/after_rerun.json"
  echo 'rm -f "$STUB/ci_reads"; cp "$STUB/after_rerun.json" "$STUB/check_runs.json"' >"$STUB/on_rerun"
}
rerun_passed() { [ "$rc" = 0 ] && reran && grep -q "Rerunning job 600, which failed at attempt $1 and passed on main ($B)" "$STUB/out" && grep -q "CI passed on $H" "$STUB/out"; }
refused() { [ "$rc" = 10 ] && no_rerun && grep -qF -- "$1" "$STUB/out" && grep -q "nothing rerun" "$STUB/out"; }
failed; rc=$(rerunci 600)
check "ci --rerun reruns a failed job whose check passed on the base branch's tip, then passes (exit 0)" 'rerun_passed 1 && grep -qx "api --paginate repos/owner/repo/commits/$B/check-runs" "$STUB/calls"'
failed; new_job | sed 's/"success"/"failure"/' >"$STUB/after_rerun.json"; rc=$(rerunci 600)
check "ci --rerun of a failed job that fails again exits 4, printing its new attempt's job" '[ "$rc" = 4 ] && reran && grep -qxF -- "- tests (failed; run 500, attempt 2, job 601)" "$STUB/out"'
failed 2; fjobs 591:1:failure 600:2:failure; rc=$(rerunci 600)
check "ci --rerun refuses a failed job whose run already failed at an earlier attempt, its one rerun (exit 10)" 'refused "another attempt of run 500 (attempt 1, job 591) did not pass, so its one rerun is used"'
failed 2; fjobs 591:1:ns 600:2:failure; rc=$(rerunci 600)
check "ci --rerun reruns a failed job whose earlier attempt never started, which is no rerun used (exit 0)" 'rerun_passed 2'
failed 2; fjobs 591:1:ns 600:2:failure; rm "$STUB/annotations_891.json"; rc=$(rerunci 600)
check "ci --rerun counts an earlier attempt not confirmed never started as the rerun used (exit 10)" 'refused "(attempt 1, job 591) did not pass, so its one rerun is used"'
failed 3; fjobs 591:1:failure 592:2:ns 600:3:failure; rc=$(rerunci 600)
check "ci --rerun refuses a failed job after a failed attempt and a never-started one (exit 10)" 'refused "(attempt 1, job 591) did not pass, so its one rerun is used"'
failed; fjobs 600:1:failure 601:2:success; rc=$(rerunci 600)
check "ci --rerun refuses a failed job of an attempt its run has passed (exit 10)" 'refused "run 500 has an attempt after job 600'"'"'s"'
# In a single-job run every attempt is the job's own, whatever its name.
failed 2; fjobs "591:1:failure:tests attempt 1" "600:2:failure:tests attempt 2"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job of a single-job run whose earlier attempt of another name failed (exit 10)" 'refused "(attempt 1, job 591) did not pass, so its one rerun is used"'
# A run of two jobs, build (job 700, check run 1000) and tests (job 600): only tests' own
# attempts count for its rerun, and the wait takes only tests' new attempt (job 601) for it.
build_run='{"id":1000,"name":"build","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/700"}'
two_jobs() {
  printf '{"id":700,"run_id":500,"head_sha":"%s","run_attempt":1,"name":"build","check_run_url":"https://api.github.com/repos/owner/repo/check-runs/1000"}\n' "$H" >"$STUB/job_700.json"
  nsruns failure "$job_url" ",$build_run" >"$STUB/check_runs.json"
  printf '{"check_runs":[{"id":901,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$build_run" >"$STUB/after_rerun.json"
}
failed; fjobs 600:1:failure 700:1:success:build; two_jobs; rc=$(rerunci 600)
check "ci --rerun reruns a failed job of a two-job run, then passes on its new attempt (exit 0)" 'rerun_passed 1'
failed 2; fjobs 701:1:failure:build 591:1:success 702:2:success:build 600:2:failure; two_jobs; rc=$(rerunci 600)
check "ci --rerun reruns a failed job of a two-job run whose other job failed at an earlier attempt (exit 0)" 'rerun_passed 2'
failed 2; fjobs 591:1:failure 701:1:success:build 600:2:failure 702:2:success:build; two_jobs; rc=$(rerunci 600)
check "ci --rerun refuses a failed job of a two-job run whose own earlier attempt failed (exit 10)" 'refused "(attempt 1, job 591) did not pass, so its one rerun is used"'
# A job rerun with it (deploy, job 710, check run 1010, at run attempt 2) passes before tests'
# new attempt shows: it is not taken for tests' result.
failed; fjobs 600:1:failure 700:1:success:build; two_jobs
printf '{"id":710,"run_id":500,"head_sha":"%s","run_attempt":2,"name":"deploy","check_run_url":"https://api.github.com/repos/owner/repo/check-runs/1010"}\n' "$H" >"$STUB/job_710.json"
printf '{"check_runs":[%s,{"id":1010,"name":"deploy","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/710"}]}\n' "$build_run" >"$STUB/after_rerun.json"
rc=$(rerunci 600)
check "ci --rerun of a failed job of a two-job run takes no other job's new attempt for its own (exit 11)" '[ "$rc" = 11 ] && reran && grep -q "did not show" "$STUB/out" && ! grep -q "CI passed" "$STUB/out"'
failed; base_runs completed failure >"$STUB/base_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job whose check failed on the default branch too (exit 10)" 'refused "check tests failed on main ($B) too"'
# The pull request's base, release (tip 4444...), passes the check; the default branch fails it.
failed; base_runs completed failure >"$STUB/base_runs.json"; echo release >"$STUB/base"
printf '{"object":{"sha":"%s"}}\n' 4444444444444444444444444444444444444444 >"$STUB/ref_release.json"
base_runs completed success >"$STUB/other_runs.json"; rc=$(rerunci 600)
check "ci --rerun reads the check on the default branch, not the pull request's other base, and refuses its failure there (exit 10)" 'refused "check tests failed on main ($B) too"'
failed; printf '{"check_runs":[{"id":990,"name":"tests","status":"completed","conclusion":"success"},{"id":991,"name":"tests","status":"completed","conclusion":"failure"}]}\n' >"$STUB/base_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses when any base check of the job's name failed (exit 10)" 'refused "check tests failed on main ($B) too"'
failed; base_runs completed success lint >"$STUB/base_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job whose check is missing on the base branch (exit 10)" 'refused "no check named tests on main ($B)"'
failed; rm "$STUB/base_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job when CI on the base branch cannot be read (exit 10)" 'refused "could not read CI on main ($B)"'
failed; rm "$STUB/repo.json"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job when the repository's default branch cannot be read (exit 10)" 'refused "could not read the default branch of owner/repo"'
failed; rm "$STUB/base_ref.json"; rc=$(rerunci 600)
check "ci --rerun refuses a failed job when the base branch's tip cannot be read (exit 10)" 'refused "could not read the tip of main"'
failed; base_runs in_progress null >"$STUB/base_runs.json"; base_runs completed success >"$STUB/base_runs_later.json"; rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
# Its first two reads come before and after the run is read completed, with no pause between.
check "ci --rerun waits for the base branch's check still running, then reruns on its pass (exit 0)" 'rerun_passed 1 && [ "$(cat "$STUB/base_reads")" -ge 3 ] && grep -qF "Waiting for check tests on main ($B) before rerunning job 600" "$STUB/out"'
failed; base_runs in_progress null >"$STUB/base_runs.json"; rc=$(rerunci 600)
check "ci --rerun refuses when the base branch's check is still running at the timeout (exit 10)" 'refused "check tests is still running on main ($B) after 2 seconds"'
failed; nsruns failure "$job_url" ',{"id":700,"name":"lint","status":"completed","conclusion":"failure"}' >"$STUB/check_runs.json"; rc=$(rerunci 600)
check "ci --rerun of a failed job sends nothing when another check fails, printing both (exit 4)" '[ "$rc" = 4 ] && no_rerun && grep -qxF -- "$failed_line" "$STUB/out" && grep -qx -- "- lint" "$STUB/out"'
# A labeled check of another run, lint (run 510, job 610, check run 910), failed or never
# started: a rerun of tests, failed or never started, goes ahead beside it, and exit 4 names
# lint only once tests' new attempt (job 601) has shown and passed.
lint_failed='{"id":910,"name":"lint","status":"completed","conclusion":"failure","details_url":"https://github.com/owner/repo/actions/runs/510/job/610"}'
lint_job() { printf '{"id":610,"run_id":510,"head_sha":"%s","run_attempt":1,"name":"lint","runner_name":"%s","steps":%s,"check_run_url":"https://api.github.com/repos/owner/repo/check-runs/910"}\n' "$H" "$1" "$2" >"$STUB/job_610.json"; }
beside() { # $1 tests' check conclusion, $2 lint's check run
  nsruns "$1" "$job_url" ",$2" >"$STUB/check_runs.json"
  echo '{"jobs":[{"id":610,"name":"lint","run_attempt":1}]}' >"$STUB/run_jobs_510.json"
  printf '{"check_runs":[{"id":901,"name":"tests","status":"in_progress","conclusion":null,"details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$2" >"$STUB/running.json"
  printf '{"check_runs":[{"id":901,"name":"tests","status":"completed","conclusion":"success","details_url":"https://github.com/owner/repo/actions/runs/500/job/601"},%s]}\n' "$2" >"$STUB/passed.json"
  echo 'rm -f "$STUB/ci_reads"; cp "$STUB/running.json" "$STUB/check_runs_later.json"; cp "$STUB/passed.json" "$STUB/check_runs_last.json"' >"$STUB/on_rerun"
}
settled_on() { [ "$rc" = 4 ] && reran && [ "$(grep -c -- "-X POST" "$STUB/calls")" = 1 ] && [ "$(cat "$STUB/ci_reads")" -ge 3 ] && grep -qxF -- "$1" "$STUB/out" && ! grep -q "^- tests" "$STUB/out"; }
failed; lint_job "GitHub Actions 2" '[{"name":"Set up job"}]'; beside failure "$lint_failed"; rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun reruns a failed job beside another failed check, exiting 4 on the other once its new attempt passed" 'settled_on "- lint (failed; run 510, attempt 1, job 610)"'
never_started; lint_job "GitHub Actions 2" '[{"name":"Set up job"}]'; beside cancelled "$lint_failed"; rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun reruns a never-started job beside a failed check, exiting 4 on the failed one once its new attempt passed" 'settled_on "- lint (failed; run 510, attempt 1, job 610)"'
failed; lint_job "" '[]'; cp "$STUB/annotations_900.json" "$STUB/annotations_910.json"; beside failure "$lint_ns"; rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 rerunci 600)
check "ci --rerun reruns a failed job beside a never-started check, exiting 4 on its label once its new attempt passed" 'settled_on "- lint (never started: no runner, no steps; run 510, attempt 1, job 610)"'
never_started; touch "$STUB/rerun_fails"; rc=$(rerunci 600)
# Its two CI reads both come before the request: one, then one more once the run is completed.
check "ci --rerun reports a failed rerun request and waits for nothing (exit 11)" '[ "$rc" = 11 ] && reran && [ "$(cat "$STUB/ci_reads")" = 2 ] && ! grep -q "CI did not\|CI passed" "$STUB/out"'
rc=$("$mentat" ci --rerun abc 7 >/dev/null 2>&1; echo $?)
check "ci --rerun with a bad job id is a usage error (exit 64)" '[ "$rc" = 64 ]'
rc=$("$mentat" ci abc >/dev/null 2>&1; echo $?)
check "ci with a bad pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'
# mentat ci --require-ci <N>: no CI checks, conflicting PR, or unreadable merge state exits 4.
runci_args() { "$mentat" ci "$@" >"$STUB/out" 2>&1; echo $?; }
merge_reads() { cat "$STUB/merge_reads" 2>/dev/null || echo 0; }
conflict="Pull request #7 conflicts with its base branch, so its tests did not run on $H. Resolve the conflict and push."
reset; rc=$(runci_args --require-ci 7)
check "ci --require-ci with passing CI and mergeable pull request passes (exit 0)" '[ "$rc" = 0 ] && [ "$(merge_reads)" -ge 1 ] && grep -q "CI passed on $H" "$STUB/out"'
reset; runs >"$STUB/check_runs.json"; rc=$(runci_args --require-ci 7)
check "ci --require-ci with no CI check on the head exits 4 and says no check ran" '[ "$rc" = 4 ] && grep -qx "No CI checks ran on $H" "$STUB/out" && ! grep -q "CI passed" "$STUB/out"'
reset; echo CONFLICTING >"$STUB/mergeable"; rc=$(runci_args --require-ci 7)
check "ci --require-ci on a conflicting pull request exits 4 and says it conflicts" '[ "$rc" = 4 ] && grep -qxF "$conflict" "$STUB/out" && ! grep -q "CI passed" "$STUB/out"'
reset; runs >"$STUB/check_runs.json"; echo CONFLICTING >"$STUB/mergeable"; rc=$(runci_args --require-ci 7)
check "ci --require-ci with no CI check on a conflicting pull request exits 4 with the conflict reason" '[ "$rc" = 4 ] && grep -qxF "$conflict" "$STUB/out" && ! grep -q "No CI checks ran" "$STUB/out"'
reset; echo UNKNOWN >"$STUB/mergeable"; echo MERGEABLE >"$STUB/mergeable_later"; rc=$(runci_args --require-ci 7)
check "ci --require-ci waits while merge state is unknown, then passes once mergeable (exit 0)" '[ "$rc" = 0 ] && [ "$(merge_reads)" -ge 2 ] && grep -q "CI passed on $H" "$STUB/out"'
reset; echo UNKNOWN >"$STUB/mergeable"; rc=$(runci_args --require-ci 7)
check "ci --require-ci with merge state unknown through timeout exits 4" '[ "$rc" = 4 ] && grep -qxF "The merge state of pull request #7 could not be read within 2 seconds (last read: UNKNOWN)." "$STUB/out"'
reset; echo fail >"$STUB/mergeable"; rc=$(runci_args --require-ci 7)
check "ci --require-ci with merge state read failing through timeout exits 4" '[ "$rc" = 4 ] && grep -qxF "The merge state of pull request #7 could not be read within 2 seconds (last read: failed)." "$STUB/out"'
reset; echo CONFLICTING >"$STUB/mergeable"; rc=$(runci)
check "ci without --require-ci on a conflicting pull request with passing checks skips merge state (exit 0)" '[ "$rc" = 0 ] && [ "$(merge_reads)" = 0 ]'
reset; echo CONFLICTING >"$STUB/mergeable"; echo "$OLD" >"$STUB/push_on_ci"; rc=$(runci_args --require-ci 7)
check "ci --require-ci on a conflicting pull request whose head moved exits 3, not 4" '[ "$rc" = 3 ] && grep -q "the head moved from $H; run mentat ci again" "$STUB/out" && ! grep -q "conflicts with its base branch" "$STUB/out"'
never_started; echo 'rm -f "$STUB/ci_reads"' >"$STUB/on_rerun"; new_job >"$STUB/check_runs_last.json"
rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 runci_args --rerun 600 --require-ci 7)
check "ci --rerun --require-ci reruns the job, checks merge state, and passes (exit 0)" '[ "$rc" = 0 ] && reran && [ "$(merge_reads)" -ge 1 ] && grep -q "CI passed on $H" "$STUB/out"'
never_started; echo 'rm -f "$STUB/ci_reads"' >"$STUB/on_rerun"; new_job >"$STUB/check_runs_last.json"; echo CONFLICTING >"$STUB/mergeable"
rc=$(MENTAT_CI_TIMEOUT_SECONDS=5 runci_args --require-ci --rerun 600 7)
check "ci --require-ci --rerun works in either order and exits 4 on a conflicting pull request" '[ "$rc" = 4 ] && reran && grep -qxF "$conflict" "$STUB/out"'
for args in "--require-ci --require-ci 7" "--require-ci" "--require-ci 7 8" "7 --require-ci" "--rerun 600 --rerun 601 7"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$("$mentat" ci $args >"$STUB/out" 2>&1; echo $?)
  check "usage error (exit 64) for: ci $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat ci [--rerun <job id>] [--require-ci] <pull request number>" "$STUB/out"'
done
# mentat review takes its options before, after or on both sides of the number. A copy of
# core whose module folder holds a stub outside entry, which writes each argument it gets
# in brackets, one per line, and exits 7; a stub claude notes that it ran.
src_root=$(cd "$(dirname "$mentat")/.." && pwd) || exit 1
mkdir -p "$root/core/plugins/mentat-reviewers/bin" && cp -R "$src_root/bin" "$src_root/lib" "$root/core/" || exit 1
printf '#!/bin/sh\nfor a; do printf "[%%s]\\n" "$a"; done >"$STUB/handed"\nexit 7\n' >"$root/core/plugins/mentat-reviewers/bin/mentat-review-outside"
printf '#!/bin/sh\necho ran >>"$STUB/claude_ran"\nexit 1\n' >"$root/bin/claude"
chmod +x "$root/core/plugins/mentat-reviewers/bin/mentat-review-outside" "$root/bin/claude" || exit 1
review_copy() { reset; "$root/core/bin/mentat" review "$@" >"$STUB/out" 2>&1; echo $?; }
shown() { [ $# -eq 0 ] || printf '"%s" ' "$@"; }
# --outside in any position runs the outside entry with the other options in the order
# --request <file> (whenever given, even empty), --require-ci, --all, the number; never Claude.
outside_case() { # $1 the arguments it must hand over, one word per line in brackets, $2... the arguments
  local want=$1
  shift
  rc=$(review_copy "$@")
  check "mentat review $(shown "$@")runs the outside entry with its other options, reads nothing itself and never runs Claude" '[ "$rc" = 7 ] && [ "$(cat "$STUB/handed")" = "$want" ] && [ ! -f "$STUB/calls" ] && [ ! -f "$STUB/claude_ran" ]'
}
outside_case "[7]" 7 --outside
outside_case "[7]" --outside 7
outside_case $'[--request]\n[f]\n[7]' --request f --outside 7
outside_case $'[--require-ci]\n[7]' --outside 7 --require-ci
outside_case $'[--request]\n[a b]\n[--require-ci]\n[7]' --require-ci 7 --outside --request "a b"
outside_case $'[--request]\n[]\n[7]' 7 --request "" --outside
outside_case $'[--all]\n[7]' --all 7 --outside
outside_case $'[--request]\n[f]\n[--require-ci]\n[--all]\n[7]' 7 --all --require-ci --outside --request f
# Every other form exits 64 with the usage line, which names --outside, before reading,
# handing over or running anything.
usage_case() {
  rc=$(review_copy "$@")
  check "mentat review $(shown "$@")exits 64 with the usage line, reading, handing over and running nothing" '[ "$rc" = 64 ] && [ "$(cat "$STUB/out")" = "mentat: usage: mentat review [--outside [--all]] [--request <file>] [--require-ci] <pull request number>" ] && [ ! -f "$STUB/calls" ] && [ ! -f "$STUB/handed" ] && [ ! -f "$STUB/claude_ran" ]'
}
usage_case
usage_case --require-ci
usage_case --outside
usage_case --request f
usage_case 7 8
usage_case "" 7
usage_case 7 ""
usage_case --outside 7 8
usage_case --outside --outside 7
usage_case 7 --outside --outside
usage_case --outside 7 --outside
usage_case --all 7
usage_case 7 --all --require-ci
usage_case --outside --all 7 --all
usage_case --require-ci 7 --require-ci
usage_case --request f 7 --request g
usage_case --request f --request g 7
usage_case 7 --request
usage_case --outside 7 --request
usage_case 7 --codex
usage_case --outside --codex
usage_case --outside 7 --stop
usage_case 7 --request f --stop
# A reviewer's own mode is gone: every outside reviewer runs with --outside. Each such
# flag exits 64 before reading anything, with the usage line, which names --outside.
for args in "--codex 7" "--codex --request f 7" "--stop 7"; do
  reset
  # shellcheck disable=SC2086 # split on purpose
  rc=$("$mentat" review $args >"$STUB/out" 2>&1; echo $?)
  check "mentat review $args exits 64, posts and reads nothing, and names --outside" '[ "$rc" = 64 ] && [ "$(cat "$STUB/out")" = "mentat: usage: mentat review [--outside [--all]] [--request <file>] [--require-ci] <pull request number>" ] && [ ! -f "$STUB/calls" ]'
done
# The one time limit, MENTAT_REVIEW_TIMEOUT_SECONDS in the settings file of a home of the test's
# own: a whole number of 1 or more, else the review refuses (exit 1) before reading anything.
mkdir -p "$root/home/.config/mentat"
for bad in 0 '"30"' -1 1.5 '""' 1000000000; do
  printf '{"MENTAT_REVIEW_TIMEOUT_SECONDS": %s}\n' "$bad" >"$root/home/.config/mentat/config.json"
  reset; rc=$(HOME="$root/home" "$mentat" review 7 >"$STUB/out" 2>&1; echo $?)
  check "MENTAT_REVIEW_TIMEOUT_SECONDS $bad in the settings file refuses the review (exit 1) and reads nothing" '[ "$rc" = 1 ] && grep -qxF "mentat: MENTAT_REVIEW_TIMEOUT_SECONDS in ~/.config/mentat/config.json must be a whole number of 1 or more; no reviewer ran" "$STUB/out" && [ ! -f "$STUB/calls" ]'
done
rc=$("$mentat" review abc >/dev/null 2>&1; echo $?)
check "bad pull request number is a usage error (exit 64)" '[ "$rc" = 64 ]'

[ "$failures" -eq 0 ]
