# shellcheck shell=bash
# shellcheck disable=SC2154 # module, res, name, run_pids and the run's variables are the caller's
# Outside reviewers as adapters. A reviewer the module has its own adapter for runs through
# adapters/<name>.sh; every other listed name runs through lib/command.sh, the one adapter that
# runs the command the settings file names for it (MENTAT_REVIEWER_<N>_COMMAND). An adapter is
# loaded only in its own subshell, never in the command's own shell, and sets or defines:
#   adapter_display     the name people read.
#   adapter_available   an offline check that starts no reviewer and reads no network:
#                       returns 0, or sets adapter_why (public-safe words) and returns 1.
#   adapter_run MODE    runs the reviewer read-only, MODE review (no web search) or opinion
#                       (web search allowed), and writes its whole reply to $reply. It
#                       waits on its tool with adapter_wait and reports a failure with
#                       adapter_fail, which exits.
#   adapter_meta        optional: prints the record's lines on the tool and the model that ran.
#   adapter_settings    each MENTAT_* setting it reads, as KEY:kind, kind model (a model name)
#                       or path (an absolute path), separated by spaces; mentat and
#                       mentat-git take these from ~/.config/mentat/config.json alone
#                       (adapter_settings_all, core's review_config). A reviewer's command
#                       needs no declaring: core allows it for any name.
# The run gives the adapter: name, adapter_mode, top (the repository), head (the commit
# read), tree (a checkout of head, made with the repository's hooks off), work (an empty
# folder of the adapter's own) and reply; for a review also pr, repo, mb (the merge
# base), review_mode (discovery, scoped or scoped-fallback), review_from (the diff start
# commit), review_prev_head, review_fallback_why, data (the folder holding the diff and
# the commit log) and the prompt parts (review_body); for a second opinion the prompt's body in $res/body. Each run's results
# are files in $res named for the reviewer: display, why (did not finish, in public-safe
# words), local (what only the maintainer reads, such as a failure's cause), raise (the
# line that tells the maintainer now), quota (the reviewer stopped at its usage quota), reply,
# final, meta and secs.

# The command each adapter starts its tool under: core's review_env (lib/review.sh), or what
# mentat-git set before loading this file; env, keeping this environment, with an earlier core
# that has none, which a core shipping without this module's folder may be.
[ "${review_env+set}" = set ] || review_env=(env)

# Prints the adapter file of reviewer $1: its own, else the command adapter. The name was
# checked as lowercase letters, digits and hyphens when the list was read, so it is never a
# path.
adapter_file() {
  if [ -f "$module/adapters/$1.sh" ]; then printf '%s\n' "$module/adapters/$1.sh"; else printf '%s\n' "$module/lib/command.sh"; fi
}

# mentat-reviewer-list: one line per name, "available <name>" or "unavailable <name> <why>",
# from each adapter's offline check.
adapter_list() {
  local n name
  for n in "$@"; do
    name=$n
    (
      # shellcheck disable=SC2030 # this subshell's own, as each runner's is
      adapter_why="" adapter_display=$n
      # shellcheck source=/dev/null
      . "$(adapter_file "$n")" >/dev/null 2>&1 || { printf 'unavailable %s the mentat-reviewers module could not load it\n' "$n"; exit 0; }
      if adapter_available >/dev/null 2>&1; then printf 'available %s\n' "$n"
      else printf 'unavailable %s %s\n' "$n" "${adapter_why:-its check failed}"; fi
    )
  done
}

# adapter_settings_all: prints each shipped adapter's adapter_settings words, one per line, each
# adapter loaded in its own subshell; one that does not load gives none.
adapter_settings_all() {
  local f w
  for f in "$module"/adapters/*.sh; do
    [ -f "$f" ] || continue
    (
      adapter_settings=""
      # shellcheck source=/dev/null
      . "$f" >/dev/null 2>&1 || exit 0
      for w in $adapter_settings; do printf '%s\n' "$w"; done
    )
  done
}

# Ends a runner: the reviewer did not finish, for reason $1, which is posted and so names
# no local path and holds no tool output. $2, optional, is what only the maintainer reads,
# such as a failure's cause. $3: empty, a failure of the reviewer's own that counts in
# its failures in a row (lib/shared.sh reviewer_failed), told now from the second in a
# row; now, counted the same and told now from the first, for a step the reviewer must
# not take; none, not counted, such as a usage quota that resets (adapter_quota). Only a
# review counts or is told now; a second opinion never is.
adapter_fail() { # $1 public reason, $2 local detail, $3 empty, now or none
  review_raise=""
  if [ "${adapter_mode:-}" = review ] && [ "${3:-}" != none ]; then
    # shellcheck disable=SC2031 # set in this runner by adapter_go
    reviewer_failed "$name" "${adapter_display:-$name}"
    # shellcheck disable=SC2031 # the same
    [ "${3:-}" != now ] || review_raise=${review_raise:-${adapter_display:-$name}}
  fi
  printf '%s\n' "$(printf '%s' "$1" | tr '\n' ' ')" >"$res/$name.why"
  [ -z "${2:-}" ] || printf '%s\n' "$(printf '%s' "$2" | tr '\n' ' ')" >"$res/$name.local"
  [ -z "$review_raise" ] || printf '%s: %s%s\n' "$review_raise" "$1" "${2:+; $2}" >"$res/$name.raise"
  exit 1
}

# Ends a runner as adapter_fail does, with its arguments, for a reviewer that stopped at its
# usage quota, or was not started until it resets, which the outside review's row gives as
# the result quota. $3 none for a quota with a known reset, which is not counted; a quota
# that does not reset on its own, such as a spend cap, is counted as other failures are.
adapter_quota() { # $1 public reason, $2 local detail, $3 empty or none
  : >"$res/$name.quota"
  adapter_fail "$@"
}

# Prints reason $1 for a failure the shared code finds in a reviewer's run, followed by the
# adapter's own note when it defines adapter_note (a public-safe text starting "; ").
adapter_noted() { # $1 reason
  printf '%s' "$1"
  if declare -F adapter_note >/dev/null; then adapter_note; fi
}

# Waits for the reviewer's tool, process $1, under the one time limit for every reviewer,
# REVIEW_TIMEOUT_SECONDS: past it, the tool is stopped (TERM, then KILL two seconds later)
# and the reviewer did not finish, with $2 as adapter_fail's local detail. Sets the
# caller's adapter_rc to the tool's exit status. $SECONDS counts whole seconds, so the
# limit stops a tool up to a second late, never early.
adapter_wait() { # $1 pid, $2 local detail on a timeout
  local secs=$SECONDS
  while kill -0 "$1" 2>/dev/null; do
    if [ $((SECONDS - secs)) -gt "$REVIEW_TIMEOUT_SECONDS" ]; then
      kill "$1" 2>/dev/null
      sleep 2
      kill -9 "$1" 2>/dev/null
      wait "$1" 2>/dev/null
      # shellcheck disable=SC2031 # set in this runner by adapter_go
      adapter_fail "$(adapter_noted "$adapter_display did not finish within $REVIEW_TIMEOUT_SECONDS seconds")" "${2:-}"
    fi
    sleep 0.1
  done
  wait "$1"
  # shellcheck disable=SC2034 # read by the adapter that called it
  adapter_rc=$?
}

# In a runner: loads the adapter of $name (adapter_file) for mode $1 and runs it, leaving its
# whole reply in $reply. One whose offline check fails did not finish.
adapter_go() { # $1 review or opinion
  adapter_mode=$1 adapter_display=$name adapter_why=""
  # shellcheck source=/dev/null
  . "$(adapter_file "$name")" || adapter_fail "the mentat-reviewers module could not load it" "" none
  printf '%s\n' "$adapter_display" >"$res/$name.display"
  adapter_available || adapter_fail "${adapter_why:-its check failed}" "" none
  work="$res/$name.work" reply="$res/$name.work/reply"
  mkdir "$work" || adapter_fail "could not create a temporary folder" "" none
  adapter_run "$1"
  [ -s "$reply" ] || adapter_fail "$(adapter_noted "$adapter_display returned no reply")"
}

# A runner stopped by its parent stops its tool, and then exits, which runs its EXIT
# trap. (bash 3.2 has no wait -n and no $BASHPID.)
adapters_stop() {
  local p
  for p in $(jobs -p); do kill "$p" 2>/dev/null; done
  sleep 2
  for p in $(jobs -p); do kill -9 "$p" 2>/dev/null; done
  wait
  exit 143
}

# The parent stopped: stop every runner, wait for them, then leave.
adapters_cancel() {
  local p
  for p in $run_pids; do kill "$p" 2>/dev/null; done
  wait
  exit 143
}

# Runs function $1 once per name in $2..., each in its own background subshell with name
# set, in parallel, and waits for all, writing how long each took to $res/<name>.secs and
# printing, on stderr, the raise line of each as it ends.
# A runner ends with exit, so only the runner stops. Sets the caller's run_pids.
adapters_run() { # $1 runner, $2... names
  local runner=$1 n i alive pids=()
  shift
  SECONDS=0
  run_pids=""
  for n in "$@"; do
    ( name=$n; trap adapters_stop TERM; "$runner" ) &
    pids+=("$!")
    run_pids="$run_pids $!"
  done
  while :; do
    alive=no i=0
    for n in "$@"; do
      if kill -0 "${pids[$i]}" 2>/dev/null; then alive=yes
      elif [ ! -e "$res/$n.secs" ]; then
        printf '%s\n' "$SECONDS" >"$res/$n.secs"
        # Its raise is told now, not after the slowest reviewer ends.
        [ ! -s "$res/$n.raise" ] || printf 'mentat: tell the maintainer now: %s\n' "$(cat "$res/$n.raise")" >&2
      fi
      i=$((i + 1))
    done
    [ "$alive" = yes ] || break
    sleep 0.1
  done
  for n in ${pids[@]+"${pids[@]}"}; do wait "$n"; done
}

# The name reviewer $1 is shown by: its display name once loaded, else its name.
adapter_shown() { if [ -s "$res/$1.display" ]; then cat "$res/$1.display"; else printf '%s\n' "$1"; fi; }
# Why reviewer $1 did not finish, in public-safe words.
adapter_why_text() { if [ -s "$res/$1.why" ]; then cat "$res/$1.why"; else printf 'it ended without a result\n'; fi; }
# Prints, on stderr, what only the maintainer reads about reviewer $1's run. The line that
# tells the maintainer now, when its failure raised one, adapters_run printed as it ended.
adapter_local_lines() {
  [ ! -s "$res/$1.local" ] || printf 'mentat: %s: %s\n' "$1" "$(cat "$res/$1.local")" >&2
}
