#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat wait-merge`, run through bin/mentat under /bin/bash (macOS's
# bash 3.2) with a stub gh that answers each pull request's reads in turn from a script and
# records every call. The test-only MENTAT_WAIT_MERGE_INTERVAL_SECONDS and
# MENTAT_WAIT_MERGE_LIMIT_SECONDS shorten the rounds and the failure limit. Prints
# PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub dir"
mkdir -p "$STUB" "$root/bin" "$root/home"
export HOME="$root/home"
# The stub gh stands for one signed in, as gh records a sign-in, so the wait does not end at once
# as it does with no sign-in (lib/gate-hint.sh).
export GH_CONFIG_DIR="$root/gh"
mkdir -p "$GH_CONFIG_DIR" && printf 'github.com:\n    user: invented-agent\n' >"$GH_CONFIG_DIR/hosts.yml"
failures=0
check() { if eval "$2"; then printf 'PASS: wait-merge %s\n' "$1"; else printf 'FAIL: wait-merge %s\n' "$1"; failures=$((failures + 1)); fi; }

# gh: each `pr view <N> --json state,mergedBy` answers the next line of $STUB/pr-<N>, the
# last line again once they run out. A line is MERGED:<login> (MERGED: for no merger),
# CLOSED, OPEN, FAIL:<message> (to stderr, exit 1) or JUNK (output that is not JSON).
# Every call is recorded; any other call fails.
cat >"$root/bin/gh" <<'STUBEOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$*" in
  "pr view "*" --json state,mergedBy") n=$3 ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
f="$STUB/pr-$n"
[ -f "$f" ] || { echo "no pull requests found for branch \"$n\"" >&2; exit 1; }
c=$(cat "$STUB/count-$n" 2>/dev/null || echo 0)
c=$((c + 1))
echo "$c" >"$STUB/count-$n"
total=$(wc -l <"$f" | tr -d ' ')
[ "$c" -le "$total" ] || c=$total
line=$(sed -n "${c}p" "$f")
case "$line" in
  MERGED:) echo '{"mergedBy":null,"state":"MERGED"}' ;;
  MERGED:*) printf '{"mergedBy":{"id":"U_test","is_bot":false,"login":"%s","name":"Test"},"state":"MERGED"}\n' "${line#MERGED:}" ;;
  CLOSED) echo '{"mergedBy":null,"state":"CLOSED"}' ;;
  OPEN) echo '{"mergedBy":null,"state":"OPEN"}' ;;
  FAIL:*) echo "${line#FAIL:}" >&2; exit 1 ;;
  JUNK) echo 'not json at all' ;;
esac
STUBEOF
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH"

# script <N> <line>...: what the stub answers for pull request <N>.
script() { local n=$1; shift; printf '%s\n' "$@" >"$STUB/pr-$n"; }
# run <args>...: a fresh stub record, then mentat wait-merge under bash 3.2, stopped after
# 20 seconds; stdout in $root/out, stderr in $root/err. The interval and limit come from
# INTERVAL and LIMIT.
run() {
  rm -f "$STUB/calls" "$STUB"/count-*
  MENTAT_WAIT_MERGE_INTERVAL_SECONDS=${INTERVAL:-0.1} MENTAT_WAIT_MERGE_LIMIT_SECONDS=${LIMIT:-30} \
    perl -e 'alarm 20; exec @ARGV' /bin/bash "$mentat" wait-merge "$@" >"$root/out" 2>"$root/err"
  echo $?
}
out_is() { [ "$(cat "$root/out")" = "$1" ]; }
calls() { if [ -f "$STUB/calls" ]; then wc -l <"$STUB/calls" | tr -d ' '; else echo 0; fi; }
# Only reads of the given numbers, nothing else.
only_reads() { ! grep -vE '^pr view [0-9]+ --json state,mergedBy$' "$STUB/calls"; }
reads_of() { grep -cxF "pr view $1 --json state,mergedBy" "$STUB/calls"; }

# Merged: one read, its merger printed, exit 0.
rm -f "$STUB"/pr-*
script 12 MERGED:alice-example
rc=$(run 12)
check "a merged pull request: exit 0 with its merger, after one read" \
  '[ "$rc" = 0 ] && out_is "#12 merged by alice-example" && [ "$(calls)" = 1 ] && only_reads && [ ! -s "$root/err" ]'

# Closed.
script 12 CLOSED
rc=$(run 12)
check "a closed pull request: exit 0 with #12 closed" \
  '[ "$rc" = 0 ] && out_is "#12 closed" && [ "$(calls)" = 1 ]'

# Open, then merged: it waits rounds, then exits 0.
script 12 OPEN OPEN MERGED:bob-example
rc=$(run 12)
check "open then merged: waits two rounds, then exit 0 with the merger" \
  '[ "$rc" = 0 ] && out_is "#12 merged by bob-example" && [ "$(calls)" = 3 ] && only_reads'

# Several numbers: only the changed one is printed.
rm -f "$STUB"/pr-*
script 12 OPEN OPEN
script 13 OPEN MERGED:carol-example
script 14 OPEN
rc=$(run 12 13 14)
check "several numbers: only the one no longer open is printed, after the round it changed in" \
  '[ "$rc" = 0 ] && out_is "#13 merged by carol-example" && [ "$(reads_of 12)" = 2 ] && [ "$(reads_of 13)" = 2 ] && [ "$(reads_of 14)" = 2 ] && only_reads'

# Several numbers, two changing in the same round: both printed, in the order given.
script 12 OPEN CLOSED
script 13 OPEN MERGED:dana-example
script 14 OPEN OPEN
rc=$(run 14 12 13)
check "several numbers: two changing in the same round are both printed" \
  '[ "$rc" = 0 ] && out_is "#12 closed
#13 merged by dana-example" && [ "$(calls)" = 6 ]'

# A repeated number is read once a round and printed once.
rm -f "$STUB"/pr-*
script 12 MERGED:erin-example
rc=$(run 12 12)
check "a repeated number is read once and printed once" \
  '[ "$rc" = 0 ] && out_is "#12 merged by erin-example" && [ "$(calls)" = 1 ]'

# One failing beside one open: exit 2 after the limit, the last error printed.
rm -f "$STUB"/pr-*
script 12 "FAIL:error connecting to api.github.com (first)" "FAIL:error connecting to api.github.com (last)"
script 13 OPEN
rc=$(LIMIT=1 run 12 13)
check "one failing beside one open: exit 2 after the limit with the last error, nothing on stdout" \
  '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "#12" "$root/err" && grep -qF "error connecting to api.github.com (last)" "$root/err" && [ "$(reads_of 12)" -ge 2 ] && only_reads'

# Output that does not parse to a known state counts as a failed read.
script 12 JUNK
rc=$(LIMIT=1 run 12 13)
check "unreadable output beside one open: exit 2 after the limit" \
  '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "#12" "$root/err"'

# MERGED with no merger is not a usable read: it never prints a merger it does not know.
script 12 MERGED:
rc=$(LIMIT=1 run 12 13)
check "merged with no merger counts as a failed read: exit 2, no merged line" \
  '[ "$rc" = 2 ] && [ ! -s "$root/out" ]'

# Failures shorter than the limit, then success, then merged: exit 0, never 2.
rm -f "$STUB"/pr-*
script 12 "FAIL:HTTP 502" "FAIL:HTTP 502" OPEN MERGED:frank-example
rc=$(LIMIT=30 run 12)
check "failures then recovery: exit 0 with the merger, no failure exit" \
  '[ "$rc" = 0 ] && out_is "#12 merged by frank-example" && [ "$(calls)" = 4 ]'

# A successful read ends the streak: single failures between successes, spread over more
# than the limit, never add up to it.
script 12 "FAIL:HTTP 502" OPEN "FAIL:HTTP 502" OPEN "FAIL:HTTP 502" OPEN "FAIL:HTTP 502" MERGED:gina-example
rc=$(INTERVAL=0.4 LIMIT=1 run 12)
check "a successful read resets the failure streak: exit 0 after failures spread over more than the limit" \
  '[ "$rc" = 0 ] && out_is "#12 merged by gina-example" && [ "$(calls)" = 8 ]'

# Usage: exit 64 with the usage line, and nothing read.
rm -f "$STUB"/pr-*
script 12 MERGED:alice-example
for args in "" "0" "#12" "12a" "-1" "--help" "012" "12 x" "12 ''"; do
  eval "set -- $args"
  rc=$(run "$@")
  check "usage ($args): exit 64 with the wait-merge usage line, nothing read" \
    '[ "$rc" = 64 ] && grep -qF "usage: mentat wait-merge <pull request number>..." "$root/err" && [ "$(calls)" = 0 ]'
done

[ "$failures" -eq 0 ]
