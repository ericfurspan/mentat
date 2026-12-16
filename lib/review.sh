# shellcheck shell=bash
# The local review (`mentat review`) and its reviewer, a headless Claude: run_claude.
# Sourced by bin/mentat and by the reviewers module's entries, which share the time
# limit, the fetch, the checkout, the temporary folder and review_env.

# The reviewer runs in a fresh context that never saw the build, on a configurable model.
# The review default, the one place in code its value is named; docs/settings.md lists it,
# and tests/settings.sh keeps the two in step.
MENTAT_REVIEW_MODEL_DEFAULT=opus
# review_settings: sets REVIEW_TIMEOUT_SECONDS, the one time limit for every reviewer, Claude
# and each outside reviewer alike, REVIEW_MODEL and REVIEW_FALLBACK_MODEL (the fallback review's,
# empty when off) from MENTAT_REVIEW_TIMEOUT_SECONDS, MENTAT_REVIEW_MODEL and
# MENTAT_FALLBACK_REVIEW_MODEL, each unset its default. Run only once those three are set from the
# settings file alone, so the environment's never count: by mentat's review_config_use and by
# mentat-git (lib/mentat-git/core.sh mg_reviewer_settings). Until then the REVIEW_* three are
# unset; every command that runs a reviewer reads the file first (review_timeout).
review_settings() {
  REVIEW_TIMEOUT_SECONDS=${MENTAT_REVIEW_TIMEOUT_SECONDS:-1800}
  REVIEW_MODEL=${MENTAT_REVIEW_MODEL:-$MENTAT_REVIEW_MODEL_DEFAULT}
  REVIEW_FALLBACK_MODEL=${MENTAT_FALLBACK_REVIEW_MODEL:-}
}
# Every command that runs a reviewer calls this first: unless mentat-git read it already, the
# settings file in $HOME (review_config_here), which sets the time limit with the rest.
review_timeout() {
  [ -n "$review_config_read" ] || review_config_here
}

# The settings file: ~/.config/mentat/config.json, one JSON object, in the home of whoever
# reads it ($HOME for mentat, the account's own for mentat-git, never XDG_CONFIG_HOME). Each key
# is one of core's settings below, MENTAT_REVIEWER_<N>_COMMAND for any reviewer name (<N> the
# name upper-cased, its hyphens underscores; listed or not), or one the reviewers module
# declares for its outside reviewers (review_config_declared), with the kind of value it takes:
# a model (a string of letters, digits and ._:/@[]-, not starting with -; empty is unset), a
# path (an absolute one as a string; empty is unset), seconds (a whole number from 1 to
# 999999999) or names (an array of reviewer names, each lowercase letters, digits and hyphens).
# drafts_dir, the folder of planning drafts, is read only by mentat spec check (lib/spec.sh), and
# backlog_dir, the local backlog's folder, only by mentat item and the commands that read a local
# item's spec (lib/item.sh).
review_config_core='"MENTAT_REVIEW_MODEL": "model", "MENTAT_FALLBACK_REVIEW_MODEL": "model", "MENTAT_REVIEW_TIMEOUT_SECONDS": "seconds", "MENTAT_CLAUDE_PATH": "path", "MENTAT_REVIEWERS": "names", "MENTAT_SECURITY_REVIEWERS": "names", "drafts_dir": "path", "backlog_dir": "path"'
# The keys mentat-git, mentat check and mentat item read on their own (lib/public-text-match.sh's
# mentat_config_value): checked here with the rest of the file, never set from here. Words are an
# array of strings, none holding a control character but a tab (as a line of the old word file
# may); a switch is true or false; repos are an array of GitHub repositories, each owner/name, as
# mentat_config_value's repos kind takes them (the git pre-push hook reads MENTAT_DIRECT_PUSH_REPOS).
review_config_core="$review_config_core"', "MENTAT_CHECKOUTS_FOLDER": "path", "MENTAT_PRIVATE_WORDS": "words", "MENTAT_WARN_KEPT_BRANCHES": "switch", "MENTAT_DIRECT_PUSH_REPOS": "repos", "MENTAT_LOCAL_BACKLOG": "switch"'
review_config_read=""
# Mentat's own folder, whose plugins/mentat-reviewers is the module beside this code.
review_core=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# review_config_declared <module folder>: prints the KEY:kind words, one a line, of the settings
# the module's outside reviewers read (its adapter_settings_all), each a MENTAT_ key of kind
# model or path that is not core's own; none when the module is not there or does not load.
review_config_declared() {
  local w
  [ -n "$1" ] && [ -f "$1/lib/adapter.sh" ] || return 0
  # module is the adapter library's, set in this subshell alone.
  # shellcheck source=/dev/null disable=SC2030
  for w in $(module=$1; . "$1/lib/adapter.sh" >/dev/null 2>&1 && adapter_settings_all 2>/dev/null); do
    [[ $w =~ ^MENTAT_[A-Z_]+:(model|path)$ ]] || continue
    case "$review_config_core" in *"\"${w%%:*}\""*) continue ;; esac
    printf '%s\n' "$w"
  done
}
# review_config <home> <module folder>: reads the settings file in <home> as data, with the jq
# on PATH, and sets config_review_model, config_fallback_model, config_timeout, config_claude_path, config_drafts_dir,
# config_backlog_dir, config_reviewers (the names MENTAT_REVIEWERS lists, each once, in its order, separated by spaces) and
# config_security_reviewers (MENTAT_SECURITY_REVIEWERS's, the same way), and for each
# setting the module in <module folder> declares (none when empty) and each reviewer's command
# the file sets its name in config_names and its value at the same place in config_values, each
# value empty when the file does not set it or there is none. Returns 1, with config_why naming a key (by its place among the keys
# when it is not safe to print) or jq's line and column, never a value, when jq is not on PATH, or the file is a symlink, in a folder that resolves
# anywhere but <home>'s own .config/mentat, unreadable, over 65536 bytes, holding a NUL byte,
# not valid JSON, anything but one object, or sets a key twice (counted in jq's stream, which
# keeps each), a key neither core nor the module names, or a value its kind does not take or
# holding a control character.
# shellcheck disable=SC2034 # config_* are read by review_config_use and lib/mentat-git/core.sh's mg_reviewer_settings.
review_config() {
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  local f=$1/.config/mentat/config.json label='~/.config/mentat/config.json' kinds=$review_config_core home dir size out why key value w lines=() i
  config_review_model="" config_fallback_model="" config_timeout="" config_claude_path="" config_reviewers="" config_security_reviewers="" config_drafts_dir="" config_backlog_dir="" config_names=() config_values=() config_why=""
  command -v jq >/dev/null 2>&1 || { config_why="jq is not installed, which reading $label needs"; return 1; }
  for w in $(review_config_declared "$2"); do
    config_names+=("${w%%:*}") config_values+=("")
    kinds="$kinds, \"${w%%:*}\": \"${w#*:}\""
  done
  { [ -e "$f" ] || [ -L "$f" ]; } || return 0
  [ ! -L "$f" ] || { config_why="$label is a symlink"; return 1; }
  if ! home=$(unset CDPATH; cd -P -- "$1" 2>/dev/null && pwd -P) || ! dir=$(unset CDPATH; cd -P -- "$1/.config/mentat" 2>/dev/null && pwd -P) ||
    [ "$dir" != "${home%/}/.config/mentat" ]; then
    config_why="$label is not in the home's own .config/mentat folder: a symlink is on its path or it cannot be entered"
    return 1
  fi
  [ -f "$f" ] && [ -r "$f" ] || { config_why="$label is unreadable"; return 1; }
  if ! size=$(wc -c <"$f") || [ "$size" -gt 65536 ] || [ "$(LC_ALL=C tr -d '\000' <"$f" | wc -c)" != "$size" ]; then
    config_why="$label is unreadable, longer than 65536 bytes or holds a NUL byte"
    return 1
  fi
  # Prints "ok", a KEY=value line for each key the file sets and an end line, or a reason word
  # and the key it names. The values hold no control character but a word's tab, so each is one
  # line.
  if ! out=$(jq -nr --stream --argjson kinds "{$kinds}" '
    # A key as written when it is safe to print, else its place among the keys ($i from 0).
    def named($i):
      if test("\\A[A-Za-z0-9_.-]{1,64}\\z") then .
      else ($i + 1) as $n
        | "the \($n)\(if ($n % 100) >= 11 and ($n % 100) <= 13 then "th" else (["th", "st", "nd", "rd"][$n % 10] // "th") end) key"
      end;
    # The kind key $k takes: its own, else a path for any reviewer'"'"'s command, else null.
    def kind($k):
      $kinds[$k] // (if $k | test("\\AMENTAT_REVIEWER_[A-Z0-9_]+_COMMAND\\z") then "path" else null end);
    def fault($k; $v):
      kind($k) as $kind
      | if $kind == "seconds" then
          (if ($v | type) == "number" and $v == ($v | floor) and $v >= 1 and $v <= 999999999 then empty else "seconds" end)
        elif $kind == "names" then
          (if ($v | type) == "array" and all($v[]; type == "string" and test("\\A[a-z0-9-]+\\z")) then empty else "names" end)
        elif $kind == "words" then
          (if ($v | type) == "array" and all($v[]; type == "string" and (gsub("\t"; "") | test("[[:cntrl:]]") | not)) then empty else "words" end)
        elif $kind == "switch" then (if ($v | type) == "boolean" then empty else "switch" end)
        elif $kind == "repos" then
          (if ($v | type) == "array" and all($v[]; type == "string" and test("\\A(?=[A-Za-z0-9-]{1,39}/)[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/(?!\\.\\.?\\z)[A-Za-z0-9._-]{1,100}\\z") and (test("\\.git\\z"; "i") | not))
           then empty else "repos" end)
        elif ($v | type) != "string" then $kind
        elif ($v | test("[[:cntrl:]]")) then "control"
        elif $kind == "model" then (if $v | test("\\A([A-Za-z0-9._:/@\\[\\]][A-Za-z0-9._:/@\\[\\]-]*)?\\z") then empty else "model" end)
        else (if $v | test("\\A(/.*)?\\z") then empty else "path" end) end;
    [inputs] as $e
    | [fromstream($e[])] as $v
    | if ($v | length) != 1 or ($v[0] | type) != "object" then "object", ""
      else
        # One event per key as written: a value with no parts, or the end of one with parts.
        [$e[] | select((length == 2 and (.[0] | length) == 1) or (length == 1 and (.[0] | length) == 2)) | .[0][0]] as $k
        | ([$k | group_by(.)[] | select(length > 1) | .[0]] | first) as $twice
        | ([$k | to_entries[] | select(kind(.value) == null)] | first) as $unknown
        | ([$k | unique[] | . as $key | fault($key; $v[0][$key]) | [., $key]] | first) as $bad
        | if $twice != null then "twice", ($twice | named([$k | to_entries[] | select(.value == $twice) | .key] | first))
          elif $unknown != null then "unknown", ($unknown.value | named($unknown.key))
          elif $bad != null then $bad[0], $bad[1]
          else "ok", ($v[0] | to_entries[] | "\(.key)=\(.value
              | if type == "number" then floor | tostring
                elif type == "array" then reduce .[] as $n ([]; if any(.[]; . == $n) then . else . + [$n] end) | join(" ")
                else . end)"), "end"
          end
      end' <"$f" 2>&1); then
    why=$(printf '%s\n' "$out" | sed -n 's/^.* at line \([0-9][0-9]*\), column \([0-9][0-9]*\).*$/ (at line \1, column \2)/p' | head -n 1)
    config_why="$label is not valid JSON$why"
    return 1
  fi
  while IFS= read -r why; do lines+=("$why"); done < <(printf '%s\n' "$out")
  why=${lines[0]-} key=${lines[1]-}
  case "$why" in
    ok)
      if [ "${#lines[@]}" -ge 2 ] && [ "${lines[${#lines[@]} - 1]}" = end ]; then
        for w in "${lines[@]:1:${#lines[@]}-2}"; do
          key=${w%%=*} value=${w#*=}
          case "$key" in
            MENTAT_REVIEW_MODEL) config_review_model=$value ;;
            MENTAT_FALLBACK_REVIEW_MODEL) config_fallback_model=$value ;;
            MENTAT_REVIEW_TIMEOUT_SECONDS) config_timeout=$value ;;
            MENTAT_CLAUDE_PATH) config_claude_path=$value ;;
            MENTAT_REVIEWERS) config_reviewers=$value ;;
            MENTAT_SECURITY_REVIEWERS) config_security_reviewers=$value ;;
            drafts_dir) config_drafts_dir=$value ;;
            backlog_dir) config_backlog_dir=$value ;;
            MENTAT_CHECKOUTS_FOLDER | MENTAT_PRIVATE_WORDS | MENTAT_WARN_KEPT_BRANCHES | MENTAT_DIRECT_PUSH_REPOS | MENTAT_LOCAL_BACKLOG) ;;
            *)
              why=""
              for i in "${!config_names[@]}"; do
                [ "${config_names[$i]}" != "$key" ] || config_values[i]=$value why=set
              done
              # A reviewer's command, which no module declares.
              [ -n "$why" ] || config_names+=("$key") config_values+=("$value") ;;
          esac
        done
        return 0
      fi
      config_why="$label could not be read" ;;
    object) config_why="$label is not one JSON object" ;;
    twice) config_why="$label sets $key twice" ;;
    unknown) config_why="$label holds $key, which is not a Mentat setting" ;;
    control) config_why="$key in $label holds a control character" ;;
    seconds) config_why="$key in $label must be a whole number of 1 or more" ;;
    model) config_why="$key in $label is not a model name (a string of letters, digits and ._:/@[]-, not starting with -)" ;;
    path) config_why="$key in $label is not an absolute path (a string; ~ is not expanded)" ;;
    names) config_why="$key in $label is not an array of names (each lowercase letters, digits and hyphens)" ;;
    words) config_why="$key in $label is not an array of strings (none holding a control character but a tab)" ;;
    switch) config_why="$key in $label is not true or false" ;;
    repos) config_why="$key in $label is not an array of GitHub repositories, each owner/name (a name not ending in .git)" ;;
    *) config_why="$label could not be read" ;;
  esac
  return 1
}
# review_config_set: sets each setting the module declares and each reviewer's command from the
# file alone (review_config's config_names and config_values), unset when the file does not set
# it; a reviewer's command this environment set and the file does not is unset too.
review_config_set() {
  local i v
  for v in $(compgen -v MENTAT_REVIEWER_); do
    case "$v" in *_COMMAND) unset "$v" ;; esac
  done
  for i in "${!config_names[@]}"; do
    if [ -n "${config_values[$i]}" ]; then printf -v "${config_names[$i]}" '%s' "${config_values[$i]}"; else unset "${config_names[$i]}"; fi
  done
}
# review_setting <name> <value>: sets setting <name> to <value>, or unsets it when <value> is empty.
review_setting() { if [ -n "$2" ]; then printf -v "$1" '%s' "$2"; else unset "$1"; fi; }
# review_config_use: once review_config has read a file, how mentat takes its review settings, as
# mentat-git's mg_reviewer_settings (lib/mentat-git/core.sh) does with its own: marks it read
# (review_timeout reads it no more), sets the module's settings and each reviewer's command
# (review_config_set), and MENTAT_REVIEW_MODEL, MENTAT_FALLBACK_REVIEW_MODEL and
# MENTAT_REVIEW_TIMEOUT_SECONDS, each unset when the file does not set it, then the review's from
# them (review_settings): all from that file alone.
review_config_use() {
  review_config_read=yes
  review_config_set
  review_setting MENTAT_REVIEW_MODEL "$config_review_model"
  review_setting MENTAT_FALLBACK_REVIEW_MODEL "$config_fallback_model"
  review_setting MENTAT_REVIEW_TIMEOUT_SECONDS "$config_timeout"
  review_settings
}
# review_config_here: mentat's settings file, in $HOME (review_config), with the settings of the
# module running (module), else the module bin/mentat's handover would run: the one beside this
# code, else the one whose mentat-review-outside entry is on PATH, its folder found as the entry
# finds it; any fault refuses (exit 1). Every review setting comes from it alone
# (review_config_use); MENTAT_CLAUDE_PATH is mentat-git's alone.
review_config_here() {
  review_config_try || die "$config_why; no reviewer ran" 1
}
# review_config_try: review_config_here's read, returning 1 with config_why on a fault instead of
# exiting; mentat reviewers, status and check read the reviewer list with it.
review_config_try() {
  # shellcheck disable=SC2031 # module here is the running module's, never the subshell's above.
  local mod=${module:-} entry
  if [ -z "$mod" ]; then
    mod=$review_core/plugins/mentat-reviewers
    if [ ! -x "$mod/bin/mentat-review-outside" ] && entry=$(command -v mentat-review-outside 2>/dev/null) && [ -n "$entry" ]; then
      mod=$(unset CDPATH; cd -P -- "$(dirname -- "$entry")/.." 2>/dev/null && pwd) || mod=""
    fi
  fi
  review_config "${HOME:-}" "$mod" || return 1
  review_config_use
}

# A pull request whose spec is in the local backlog (skills/backlog/local.md) carries a line
# "Local spec" in its description, alone or followed by a colon, and names no item. The
# commands that read its spec find it from the local item that links the pull request
# (lib/item.sh item_pr_spec), never from a file or text a caller gives. mentat-git loads no
# lib/item.sh, so there such a pull request has no spec and is refused.
# local_spec_marked <description>: 0 when it carries the line outside a fenced code block, the
# fences tracked as lib/spec.sh spec_parse tracks them, so a description showing the line as an
# example carries nothing.
local_spec_marked() {
  printf '%s\n' "${1//$'\r'/}" | awk '
    function fence(s,   n, c) {
      while (substr(s, 1, 1) == " ") s = substr(s, 2)
      c = substr(s, 1, 1)
      if (c != "`" && c != "~") return ""
      n = 0
      while (substr(s, 1, 1) == c) { s = substr(s, 2); n++ }
      if (n < 3 || (c == "`" && index(s, "`"))) return ""
      return c n "|" s
    }
    {
      f = fence($0)
      if (open != "") {
        if (f != "" && substr(f, 1, 1) == substr(open, 1, 1) && substr(f, 2, index(f, "|") - 2) + 0 >= substr(open, 2) + 0 && substr(f, index(f, "|") + 1) ~ /^[ \t]*$/) open = ""
        next
      }
      if (f != "") { open = substr(f, 1, index(f, "|") - 1); next }
      if ($0 == "Local spec" || index($0, "Local spec:") == 1) found = 1
    }
    END { exit !found }'
}
# local_spec_resolve <owner/repo> <pull request>: sets local_spec_text and local_spec_fp to the
# approved spec of the one local item linking the pull request and its fingerprint; 1 with
# local_spec_why when it cannot (no item or two link it, it holds no spec, the spec differs from
# its recorded approval, or the local backlog is not read here).
# shellcheck disable=SC2154 # item_why, item_spec_text and item_spec_fp are set by item_pr_spec
local_spec_resolve() {
  local slug
  local_spec_text="" local_spec_fp="" local_spec_why=""
  if ! declare -F item_pr_spec >/dev/null; then
    local_spec_why="the spec of #$2 is in the local backlog, which is not read here: run this where the local backlog can be read"
    return 1
  fi
  slug=$(slug_check "$1") || { local_spec_why="the repository name $1 names no local backlog folder"; return 1; }
  item_pr_spec "$slug" "$2" || { local_spec_why=$item_why; return 1; }
  local_spec_text=$item_spec_text local_spec_fp=$item_spec_fp
}
# review_local_request <pull request> <owner/repo> <pull request JSON>: with no --request, a pull
# request carrying the Local spec line is reviewed against its local item's approved spec, set
# as the caller's request and request_fp (read_request's); not reviewed when it cannot be read.
review_local_request() {
  [ "${request_given:-no}" = no ] || return 0
  local_spec_marked "$(jq -r '.body // ""' <<<"$3")" || return 0
  local_spec_resolve "$2" "$1" || not_reviewed "$local_spec_why"
  request=$local_spec_text request_fp=$local_spec_fp
}
# The command that runs Claude, its arguments added after it: claude on PATH, or what
# mentat-git sets (lib/mentat-git/review.sh).
review_claude=(claude)
# The command an outside reviewer's tool starts under, the tool and its arguments added after
# it: env, which keeps this environment, or what mentat-git sets (lib/mentat-git/review.sh).
# shellcheck disable=SC2034 # read by the reviewers module's adapters
review_env=(env)
# Read tools only, and no shell: the runner hands the diff and the commit log over as files.
CLAUDE_REVIEW_TOOLS="Read,Grep,Glob"
# Effort is pinned; the record names it as the level asked for.
CLAUDE_REVIEW_EFFORT=high

# Runs Claude in directory $1 on prompt file $2 and writes its reply to $3. On any
# failure it calls $4 with the reason, which exits. $5 is the folder holding the
# diff and the log, outside $1, which Claude may also read; empty, Claude reads only
# $1 (a second opinion, which has no such folder). $6 is the model and $7
# what a failure says about it, such as the setting that chose it. Sets the caller's
# claude_models to the models that ran, from Claude's own report.
# --safe-mode loads no CLAUDE.md, hooks, skills or installed plugins, but still lists
# a plugin folder named in CLAUDE_CODE_PLUGIN_DIRS (Claude Code 2.1.322), so claude
# runs without that variable. --restricted ignores the settings files, the reviewed
# tree's included, and keeps the file tools inside $1 and $5, so a read anywhere else
# is denied and the run fails below; a read through a symbolic link out of $1 is
# denied too (Claude Code 2.1.322). A denied tool call, an error or output that is
# not Claude's JSON result is not a review.
run_claude() {
  local dir="$1" prompt="$2" out="$3" fail="$4" data="$5" model="$6" hint="$7" json log rc secs=0 pid n why
  local args=(-p --safe-mode --restricted)
  [ -z "$data" ] || args+=(--add-dir "$data")
  args+=(--model "$model" --effort "$CLAUDE_REVIEW_EFFORT" --permission-mode dontAsk
    --tools "$CLAUDE_REVIEW_TOOLS" --allowedTools "$CLAUDE_REVIEW_TOOLS" --output-format json)
  json="${out%/*}/claude.json" log="${out%/*}/claude.log"
  (cd "$dir" && unset CLAUDE_CODE_PLUGIN_DIRS && exec "${review_claude[@]}" "${args[@]}" <"$prompt") >"$json" 2>"$log" &
  pid=$! review_child=$!
  # $SECONDS counts whole seconds, so a limit stops Claude up to a second late, never early.
  secs=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if [ $((SECONDS - secs)) -gt "$REVIEW_TIMEOUT_SECONDS" ]; then
      kill "$pid" 2>/dev/null
      sleep 2
      kill -9 "$pid" 2>/dev/null
      "$fail" "Claude did not finish within $REVIEW_TIMEOUT_SECONDS seconds"
    fi
    sleep 0.1
  done
  wait "$pid"
  rc=$?
  # shellcheck disable=SC2034 # read by review_stop in lib/shared.sh
  review_child=""
  # Claude's own error text, first line only, or else how its run ended, when its output says.
  # A run that did not end in success, such as error_max_turns, has no result text.
  why=$(jq -r 'if type != "object" then empty
    elif (.result | type) == "string" then .result | split("\n")[0] | .[0:200]
    elif (.subtype | type) == "string" then "the run ended with " + .subtype else empty end' "$json" 2>/dev/null)
  # A second argument to "$fail" is the same reason without Claude's own text, for the line
  # that tells the maintainer now (not_reviewed, lib/shared.sh).
  [ "$rc" -eq 0 ] || "$fail" "claude exited with status $rc${why:+: $why}; $hint" "claude exited with status $rc; $hint"
  [ -s "$json" ] || "$fail" "Claude returned no output"
  n=$(jq -er 'if type == "object" then .subtype | strings else empty end' "$json" 2>/dev/null) ||
    "$fail" "Claude's output is not the JSON result it gives with --output-format json"
  [ "$n" = success ] || "$fail" "Claude's run ended with $n, not success; $hint" "Claude's run did not end in success; $hint"
  jq -e '(.result | type) == "string" and (.permission_denials | type) == "array" and (.modelUsage | type) == "object"' "$json" >/dev/null 2>&1 ||
    "$fail" "Claude's output is not the JSON result it gives with --output-format json"
  [ "$(jq -r '.is_error // false' "$json")" = false ] || "$fail" "Claude reported an error${why:+: $why}; $hint" "Claude reported an error; $hint"
  n=$(jq -r '.permission_denials | length' "$json")
  [ "$n" -eq 0 ] || "$fail" "Claude was denied $n tool call(s) ($(jq -r '[.permission_denials[].tool_name | strings] | unique | join(", ")' "$json")), so the review may not have read what it needed" \
    "Claude was denied $n tool call(s), so the review may not have read what it needed"
  claude_models=$(jq -r '.modelUsage | keys | join(", ")' "$json")
  [ -n "$claude_models" ] || "$fail" "Claude's output does not say which model ran"
  jq -r .result "$json" >"$out" || "$fail" "could not read Claude's reply"
  [ -s "$out" ] || "$fail" "Claude returned no reply"
}

# Sets the caller's review_mode (discovery, scoped or scoped-fallback), review_from
# (the commit to diff from), review_prev_head and review_fallback_why for commit $2
# (merge base $5 with $3 at commit $4) given the reviewer's latest prior completed
# commit $6 (empty for Discovery).
review_scope() { # $1 top, $2 head, $3 base, $4 base_sha, $5 mb, $6 prev_head
  local top=$1 head=$2 base=$3 base_sha=$4 mb=$5 prev=$6 prev_mb=""
  review_mode=discovery review_from=$mb review_prev_head="" review_fallback_why=""
  [ -n "$prev" ] || return 0
  review_prev_head=$prev
  if ! git -C "$top" cat-file -e "$prev^{commit}" 2>/dev/null; then
    review_mode=scoped-fallback
    review_fallback_why="prior reviewed commit $prev is missing from this checkout"
    return 0
  fi
  if ! git -C "$top" merge-base --is-ancestor "$prev" "$head" 2>/dev/null; then
    review_mode=scoped-fallback
    review_fallback_why="prior reviewed commit $prev is not an ancestor of $head (the branch was rebased, squashed, or rewritten)"
    return 0
  fi
  prev_mb=$(git -C "$top" merge-base "$prev" "$base_sha" 2>/dev/null) || prev_mb=""
  if [ "$prev_mb" != "$mb" ]; then
    review_mode=scoped-fallback
    review_fallback_why="the merge base with $base moved from ${prev_mb:-unknown} to $mb"
    return 0
  fi
  review_mode=scoped
  review_from=$prev
}
review_mode_label() { # $1 mode, $2 prev_head, $3 fallback_why
  case "$1" in
    scoped) printf 'scoped verification (since %s)' "$2" ;;
    scoped-fallback) printf 'scoped verification, full-diff fallback (since %s: %s)' "$2" "$3" ;;
    *) printf 'discovery' ;;
  esac
}

# The reviewer's own parts of the local review, as functions named for reviewer r:
# review_name_r sets the caller's name, which the heading shows; review_prep_r writes
# the prompt's opening (where to look) to stdout and any files the reviewer reads;
# review_run_r runs it; review_meta_r prints the record's lines on the tool and the
# model; review_check_r, where defined, runs once the repository is known; review_note_r, where
# defined, prints what ends the reason when the reply has no final result line. Claude's are here; another reviewer's come with the module that runs it.
review_name_claude() { name=Claude; }
review_prep_claude() {
  git -C "$top" diff --no-ext-diff --no-textconv --no-color "$review_from" "$head" >"$tmp/data/diff" || not_reviewed "could not diff $review_from..$head"
  git -C "$top" log --no-color --format=medium "$review_from..$head" >"$tmp/data/log" || not_reviewed "could not read the commits $review_from..$head"
  case "$review_mode" in
    scoped)
      printf 'Review pull request #%s (scoped verification). The working directory is a checkout of its head, commit %s, and you have no shell. ' "$pr" "$head"
      printf 'Review the fix diff from %s to %s: the diff is in %s and its commits are in %s; read them and the files around the change with your file tools. Do not modify files. ' "$review_from" "$head" "$tmp/data/diff" "$tmp/data/log" ;;
    scoped-fallback)
      printf 'Review pull request #%s (scoped verification, full-diff fallback). The working directory is a checkout of its head, commit %s, and you have no shell. ' "$pr" "$head"
      printf 'Review the change from %s to %s: the diff is in %s and its commits are in %s; read them and the files around the change with your file tools. Do not modify files. ' "$review_from" "$head" "$tmp/data/diff" "$tmp/data/log"
      printf 'Note: this is a scoped verification pass after prior reviewed commit %s, but the full diff from %s to %s is provided because %s. ' "$review_prev_head" "$mb" "$head" "$review_fallback_why" ;;
    *)
      printf 'Review pull request #%s. The working directory is a checkout of its head, commit %s, and you have no shell. ' "$pr" "$head"
      printf 'Review the change from %s to %s: the diff is in %s and its commits are in %s; read them and the files around the change with your file tools. Do not modify files. ' "$mb" "$head" "$tmp/data/diff" "$tmp/data/log" ;;
  esac
  printf 'Your file tools can read only this checkout and the folder holding the diff and the commit log, and a read anywhere else is refused and fails the whole review, so attempt none; state what you cannot check from those two places as a limitation of a complete review, not as a reason for INCOMPLETE, which stays for a material file in this checkout, or the diff, that cannot be read, and not as a guessed finding.\n\n'
}
# The review budget and Claude's eligibility, which review_local runs once the repository
# is known, before anything is fetched or run. Reads the pull request's comments once,
# keeping me, comments_json and comment_lines for scope and prior blocking data lookup, then
# its commits and the outside reviewers here. Sets the caller's review_ineligible to why
# Claude may not review this head (review_eligible), else empty, where a fallback review on
# REVIEW_FALLBACK_MODEL may count there (review_fallback_check) clearing it, running the
# review on that model instead and setting review_fallback to it; and
# review_refused to why the budget refuses it: 3 distinct reviewed heads other than the current head already
# exist, Claude already posted a completed review of the current head for the same spec
# fingerprint, or 2 completed reviews of it. Only finished reviews by reviewers eligible on
# their head count (review_rounds). review_local exits on the refusal at once while Claude
# is eligible, else on the eligibility after the CI wait.
review_check_claude() {
  # shellcheck disable=SC2034 # status_heads sets all summary variables; local keeps them here
  local reviewed_heads prior_heads last last_fp local_on_head local_same_fp outside_on_head outside_same_match
  # shellcheck disable=SC2034 # set by review_rounds, review_own_need and reviewers_here
  local commits round_lines round_head round_own round_need reviewers reviewers_list reviewers_why reviewers_def why
  if ! me=$(gh_login) || [ -z "$me" ] ||
    ! comments_json=$(pr_comments_json "$repo" "$pr") ||
    ! comment_lines=$(status_comments_json "$me" <<<"$comments_json"); then
    not_reviewed "could not read this account's comments on #$pr, which the review budget needs"
  fi
  commits=$(build_commits "$repo" "$pr") || not_reviewed "could not read the commits of #$pr, which the build records need"
  review_own_need
  review_rounds "$comment_lines" "$comments_json" "$me" "$head" "$commits" "$round_own" "$round_need" "$(review_base_now "$comments_json" "$me" "$pr" "$head" "$base")" || not_reviewed "could not read the build records on #$pr"
  review_ineligible=$(review_eligible claude "$round_own" "$round_need") || :
  if [ -n "$review_ineligible" ]; then
    if why=$(review_fallback_check "$REVIEW_FALLBACK_MODEL" "$round_need"); then
      review_ineligible="" REVIEW_MODEL=$REVIEW_FALLBACK_MODEL review_fallback=$REVIEW_FALLBACK_MODEL
      review_model_where=${review_model_where/MENTAT_REVIEW_MODEL/MENTAT_FALLBACK_REVIEW_MODEL}
    elif [ -n "$why" ]; then
      review_ineligible="$review_ineligible; a fallback review on $REVIEW_FALLBACK_MODEL may not count: $why"
    fi
  fi
  status_heads "$round_lines" "$head" "$request_fp"
  if [ "$prior_heads" -ge "$REVIEW_HEAD_LIMIT" ]; then review_refused="#$pr has used its $prior_heads of $REVIEW_HEAD_LIMIT reviewed heads"
  elif [ "$local_same_fp" = yes ]; then review_refused="#$pr already has a completed local review of $head for spec fingerprint $request_fp"
  elif [ "$local_on_head" -ge 2 ]; then review_refused="#$pr already has $local_on_head completed local reviews of $head"
  fi
}
# Where a failure says the review model is set; mentat-git sets the same (lib/mentat-git/review.sh).
# A fallback review names its own key in its place (review_check_claude).
# shellcheck disable=SC2088 # The path as the user writes it, for messages.
review_model_where="MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json"
review_run_claude() {
  local hint="the review model is set with $review_model_where (now $REVIEW_MODEL)"
  run_claude "$tmp/tree" "$tmp/prompt" "$out" review_tool_failed "$tmp/data" "$REVIEW_MODEL" "$hint"
}
# A failure of the reviewer tool itself in review_local (reviewer, from its caller): recorded
# as one of the reviewer's failures in a row (lib/shared.sh), then not reviewed. $2, when
# given, is the reason without the reviewer's own text, for the line that tells the
# maintainer now.
review_tool_failed() {
  reviewer_failed "$reviewer" "$name"
  not_reviewed "$1" "${2:-$1}"
}
review_meta_claude() {
  # The models that ran, from Claude's report, and the one asked for when none of them is it.
  printf -- '- Review budget: %s reviewed heads\n' "$REVIEW_HEAD_LIMIT"
  printf -- '- Claude Code: %s\n- Model: %s' "$("${review_claude[@]}" --version 2>/dev/null | head -n 1 | sed -n 's/^\([0-9][0-9.]*\).*/\1/p')" "$claude_models"
  case "$claude_models" in
    *"$REVIEW_MODEL"*) ;;
    *) printf ' (asked for %s)' "$REVIEW_MODEL" ;;
  esac
  printf '\n- Effort asked for: %s\n' "$CLAUDE_REVIEW_EFFORT"
}

# review_base_now <comments JSON> <login> <pull request> <head> [<base branch>]: prints the merge
# base of <head> with the base branch as origin has it now, which a fallback review needs
# (REVIEW_ROUND_JQ), read only when an outside review of the pull request stopped at its quota
# (review_quota_json): <head> and the base branch (read from GitHub when not given) fetched
# into refs of this run's own (review_fetch_refs), removed after. Prints nothing when it is not
# needed or a read fails.
review_base_now() {
  local pr=$3 head=$4 base=${5:-} top q h="refs/mentat/base-$3-$$/head" b="refs/mentat/base-$3-$$/base"
  q=$(review_quota_json "$2" <<<"$1") && [ "$q" != "{}" ] || return 0
  [ -n "$base" ] || base=$(gh_call pr view "$pr" --json headRefOid,baseRefName | jq -r '.baseRefName // empty') || return 0
  top=$(git rev-parse --show-toplevel) || return 0
  if review_fetch_refs "$h" "$b" >/dev/null 2>&1 && [ "$(git -C "$top" rev-parse --verify -q "$h")" = "$head" ]; then
    git -C "$top" merge-base "$head" "$b"
  fi
  git -C "$top" update-ref -d "$h" >/dev/null 2>&1
  git -C "$top" update-ref -d "$b" >/dev/null 2>&1
  return 0
}

# Fetches the pull request's head and its base into refs of this run's own, named with the
# process id, not through git's one per-checkout record of the last fetch, nor the shared
# origin/<base> tracking ref: the review skill may run more than one review of a pull
# request at once in this checkout, and with those shared the fetches of one could
# overwrite or lock out the other (--refmap= keeps the configured mapping from also
# updating origin/<base>). The refs go once the merge base is known (the commits stay),
# and at exit if the run stops before that. Reads the caller's top, pr, head and base and
# sets its mb; exits 3, saying to run $1 again, when the head moved.
review_fetch() { # $1 the command to run again
  local fetched headref="refs/mentat/review-$pr-$$/head" baseref="refs/mentat/review-$pr-$$/base"
  # shellcheck disable=SC2064 # expand now, so the paths are fixed when the trap is set
  trap "git -C $(printf %q "$top") update-ref -d $(printf %q "$headref") >/dev/null 2>&1; git -C $(printf %q "$top") update-ref -d $(printf %q "$baseref") >/dev/null 2>&1" EXIT
  review_fetch_refs "$headref" "$baseref" || not_reviewed "could not fetch pull request #$pr or $base"
  fetched=$(git -C "$top" rev-parse --verify "$headref") || not_reviewed "could not read the fetched head"
  [ "$fetched" = "$head" ] || die "the head moved from $head; run $1 again" 3
  base_sha=$(git -C "$top" rev-parse --verify "$baseref") || not_reviewed "could not read the fetched base"
  mb=$(git -C "$top" merge-base "$head" "$baseref") || not_reviewed "could not find where #$pr branches from $base"
  git -C "$top" update-ref -d "$headref" || not_reviewed "could not remove the ref fetched for #$pr"
  git -C "$top" update-ref -d "$baseref" || not_reviewed "could not remove the ref fetched for $base"
}
# review_tmp: makes the run's temporary folder and prints its path; mentat-git makes it in its own.
review_tmp() { mktemp -d; }
# review_fetch_refs <head ref> <base ref>: fetches the caller's pull request pr's head and its
# base branch into those refs, from origin with the caller's git; mentat-git fetches its own way.
review_fetch_refs() {
  git -C "$top" fetch -q --no-write-fetch-head --refmap= origin "+pull/$pr/head:$1" "+refs/heads/$base:$2"
}
# Checks out commit $2 (the caller's head when not given) of the repository at the
# caller's top as a detached worktree at $1, with core.hooksPath=/dev/null, so a pull
# request's own hooks never run on the reviewer's machine. Returns 1 when it cannot.
review_checkout() { # $1 folder, $2 commit
  git -C "$top" -c core.hooksPath=/dev/null worktree add -q --detach "$1" "${2:-$head}"
}

# A local review reads the pull request's head as GitHub has it, never this
# checkout's working tree: it waits for CI on that commit before launching the
# reviewer, fetches and reviews it in a temporary worktree, and posts the result
# only while the head has not moved since. $1 is the reviewer, claude, whose
# functions are above.
review_local() {
  local reviewer="$1" pr="${2:-}" name repo info head base title body top tmp mb base_sha="" now issues request request_fp claude_models=""
  local me="" comments_json="" comment_lines="" review_ineligible="" review_refused="" prev_head="" review_mode=discovery review_from="" review_prev_head="" review_fallback_why="" prior_blocking="" review_fallback=""
  "review_name_$reviewer"
  case "$pr" in '' | *[!0-9]*) die "$REVIEW_USAGE" 64 ;; esac
  sweep_leftovers
  review_traps
  read_request "$pr"
  local tool
  for tool in git "${review_claude[0]}"; do
    command -v "$tool" >/dev/null 2>&1 || not_reviewed "$tool is not installed"
  done
  top=$(git rev-parse --show-toplevel) || not_reviewed "not inside a git repository"
  info=$(gh_call pr view "$pr" --json headRefOid,baseRefName,title,body,closingIssuesReferences) || not_reviewed "could not read pull request #$pr"
  head=$(jq -r '.headRefOid // empty' <<<"$info")
  base=$(jq -r '.baseRefName // empty' <<<"$info")
  { [ -n "$head" ] && [ -n "$base" ]; } || not_reviewed "could not read pull request #$pr"
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    not_reviewed "could not read the repository with gh"
  fi
  review_local_request "$pr" "$repo" "$info"
  if declare -F "review_check_$reviewer" >/dev/null; then "review_check_$reviewer"; fi
  # A spent budget refuses at once, unless Claude may not review this head: then failed CI
  # (exit 4) and a moved head (exit 3) outrank its refusal (exit 8), which outranks the budget.
  [ -n "$review_ineligible" ] || [ -z "$review_refused" ] || die "$review_refused" 7
  wait_for_ci "$repo" "$head" "$pr" "mentat review"
  if ! now=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$now" ]; then
    not_reviewed "could not read pull request #$pr"
  fi
  [ "$now" = "$head" ] || die "the head moved from $head; run mentat review again" 3
  [ -z "$review_ineligible" ] || die "not run: $review_ineligible; nothing was posted" 8
  title=$(jq -r '.title // ""' <<<"$info")
  body=$(jq -r '.body // ""' <<<"$info")
  read_issues "$pr" "$info"
  review_fetch "mentat review"
  # A fallback review always reviews the whole pull request, from the merge base.
  [ -n "$review_fallback" ] || prev_head=$(status_prev_head "$comment_lines" local "" "$head" "$request_fp")
  review_scope "$top" "$head" "$base" "$base_sha" "$mb" "$prev_head"
  if [ "$review_mode" != discovery ] && [ -n "$me" ] && [ -n "$comments_json" ]; then
    prior_blocking=$(status_prior_blocking_json "$me" "$head" "$request_fp" <<<"$comments_json") || not_reviewed "could not read prior blocking reviews on #$pr"
  fi
  tmp=$(review_tmp) || not_reviewed "could not create a temporary directory"
  # shellcheck disable=SC2064 # expand now, so the paths are fixed when the trap is set
  trap "git -C $(printf %q "$top") worktree remove --force $(printf %q "$tmp/tree") >/dev/null 2>&1; rm -rf $(printf %q "$tmp")" EXIT
  review_checkout "$tmp/tree" || not_reviewed "could not check out $head"
  mkdir "$tmp/data" || not_reviewed "could not create a temporary directory"

  {
    "review_prep_$reviewer"
    review_criteria
    review_requirements "$issues" "$title" "$body" "$request" "$prior_blocking"
    review_result_line
  } >"$tmp/prompt" || not_reviewed "could not write the prompt"

  local out="$tmp/review.md" result url held note="" promoted=no
  "review_run_$reviewer"
  if declare -F "review_note_$reviewer" >/dev/null; then note=$("review_note_$reviewer"); fi
  result_line "$(last_line "$out")" || review_tool_failed "$name's reply has no final REVIEW RESULT line$note"
  # A checked reply, as the reviewer returned it, ends the reviewer's failures in a row,
  # whether or not it is posted; a failure from here on is not the reviewer's.
  reviewer_record "$reviewer" ok
  localize_review_paths "$out" "$repo" "$head" "$tmp/tree" "$tmp/data" || not_reviewed "could not rewrite the paths in $name's reply"
  result=$(last_line "$out")
  result_line "$result" || not_reviewed "$name's reply has no final REVIEW RESULT line"
  # Fail closed: a reply ending CLEAN or NON-BLOCKING ONLY that marks a (blocking) finding is blocking.
  case "$result" in
    "REVIEW RESULT: CLEAN" | "REVIEW RESULT: NON-BLOCKING ONLY")
      if has_blocking_finding "$out"; then
        result="REVIEW RESULT: BLOCKING"
        promoted=yes
      fi ;;
  esac
  if ! now=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$now" ]; then
    not_reviewed "could not read pull request #$pr"
  fi
  [ "$now" = "$head" ] || die "the head moved from $head; run mentat review again" 3
  {
    printf '## Local %s review of %s: %s, spec fingerprint %s\n\n' "$name" "$head" "$(result_word "$result")" "$request_fp"
    printf '<details><summary>Full review</summary>\n\n'
    printf -- '- Change reviewed: %s..%s\n' "$review_from" "$head"
    printf -- '- Agreed request fingerprint: %s\n' "$request_fp"
    "review_meta_$reviewer"
    printf -- '- Review mode: %s\n' "$(review_mode_label "$review_mode" "$review_prev_head" "$review_fallback_why")"
    # Only a review that ran as the fallback review records it, with the merge base it reviewed
    # from, so Ready counts no other as one.
    [ -z "$review_fallback" ] || printf -- '- Fallback review: on %s, merge base %s\n' "$review_fallback" "$mb"
    [ "$promoted" = no ] || printf -- '- Note: promoted to blocking because the reply marked a (blocking) finding\n'
    printf -- '- Time: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf -- '\n---\n\n'
    cat "$out"
    printf '\n</details>\n'
  } >"$tmp/comment" || not_reviewed "could not write the comment"
  if held=$(held_comment "$(cat "$tmp/comment")" "$repo"); then not_reviewed "$held"; fi
  url=$(pr_comment_add "$repo" "$pr" "$me" "$tmp/comment") || not_reviewed "could not post the review on #$pr"
  # An incomplete review is posted, so its reason is on the pull request, and is not a review.
  case "$result" in "REVIEW RESULT: INCOMPLETE - "*) not_reviewed "$name says the review is incomplete: ${result#"REVIEW RESULT: INCOMPLETE - "}" ;; esac
  case "$result" in
    "REVIEW RESULT: CLEAN")
      printf 'The local %s review is clean on %s: %s\n' "$name" "$head" "$url"
      exit 0 ;;
    "REVIEW RESULT: NON-BLOCKING ONLY")
      printf 'The local %s review found only non-blocking items on %s: %s\n' "$name" "$head" "$url"
      exit 0 ;;
  esac
  printf 'The local %s review posted blocking findings on %s: %s\n' "$name" "$head" "$url"
  exit 2
}
