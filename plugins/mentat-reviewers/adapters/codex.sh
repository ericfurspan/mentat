# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # adapter_* are read, and the run's variables set, by lib/adapter.sh
# The Codex adapter (lib/adapter.sh says what an adapter is): local Codex, read-only under
# a permissions profile that denies the temporary folders, the home folder outside the
# install prefixes and the credential files in the checkout. It reads a checkout of the
# head and runs git itself.
adapter_display=Codex

# Codex runs on the model MENTAT_CODEX_MODEL names when it is set, else its own default
# model, so no model name lives here and a new release needs no change. Effort is pinned.
CODEX_EFFORT="high"
adapter_settings="MENTAT_CODEX_MODEL:model"
codex_asked=${MENTAT_CODEX_MODEL:-}
# The program: the one MENTAT_REVIEWER_CODEX_COMMAND names in the settings file (core allows a
# command key for any reviewer name and checks it is an absolute path), else codex on PATH.
codex=${MENTAT_REVIEWER_CODEX_COMMAND:-codex}

# Codex is available when it is installed, neither it nor the node running it is
# installed in or above the home folder (codex_prefixes), and its codex exec accepts
# --ignore-rules, so mentat reviewers and mentat check report what a run would refuse.
# The location is checked first, so a Codex refused for it is never run. A reason names the
# setting, never its value, which may be a private path.
adapter_available() {
  if [ "$codex" != codex ]; then
    if [ ! -f "$codex" ] || [ ! -x "$codex" ]; then adapter_why="MENTAT_REVIEWER_CODEX_COMMAND does not name an executable file"; return 1; fi
  elif ! command -v codex >/dev/null 2>&1; then adapter_why="codex is not installed"; return 1; fi
  codex_prefixes || return 1
  if ! codex_ignores_rules; then
    adapter_why="codex exec does not accept --ignore-rules, which every Codex run passes: upgrade Codex"
    return 1
  fi
}

# Whether codex exec's help lists --ignore-rules by its exact name, as an option line's
# first word, so a renamed option such as --ignore-rules-files does not count. grep -c
# reads the whole help, so the pipe never breaks early.
codex_ignores_rules() {
  local n
  n=$("${review_env[@]}" "$codex" exec --help</dev/null 2>/dev/null | grep -cE '^[[:space:]]*--ignore-rules([[:space:]=]|$)')
  [ "${n:-0}" -gt 0 ]
}

# A review reads the change with git in the checkout; a second opinion judges the idea at
# the commit and may use OpenAI's cached web index.
adapter_run() {
  local search=disabled from=${review_from:-${mb:-}}
  {
    if [ "$1" = review ]; then
      case "${review_mode:-discovery}" in
        scoped)
          printf 'Review pull request #%s (scoped verification). The working directory is a checkout of its head, commit %s. ' "$pr" "$head"
          printf 'Review the fix diff from %s to %s (run: git diff %s %s and git log %s..%s). Do not modify files.\n\n' "$from" "$head" "$from" "$head" "$from" "$head" ;;
        scoped-fallback)
          printf 'Review pull request #%s (scoped verification, full-diff fallback). The working directory is a checkout of its head, commit %s. ' "$pr" "$head"
          printf 'Review the change from %s to %s (run: git diff %s %s and git log %s..%s). Do not modify files. ' "$from" "$head" "$from" "$head" "$from" "$head"
          printf 'Note: this is a scoped verification pass after prior reviewed commit %s, but the full diff from %s to %s is provided because %s.\n\n' "$review_prev_head" "$mb" "$head" "$review_fallback_why" ;;
        *)
          printf 'Review pull request #%s. The working directory is a checkout of its head, commit %s. ' "$pr" "$head"
          printf 'Review the change from %s to %s (run: git diff %s %s). Do not modify files.\n\n' "$from" "$head" "$from" "$head" ;;
      esac
      review_body
    else
      search=cached
      printf 'The working directory is a detached git worktree at commit %s; read-only commands are allowed.\n\n' "$head"
      cat "$res/body"
    fi
  } >"$work/prompt" || adapter_fail "could not write the prompt" "" none
  run_codex "$tree" "$work/prompt" "$reply" "$search"
}

# The model line notes the model asked for when the header names another one.
adapter_meta() {
  local ran asked=""
  ran=$(codex_model "$work/codex.log")
  if [ -n "$codex_asked" ] && [ "$ran" != unknown ]; then
    asked=$(model_chars "$codex_asked")
    if [ "$ran" = "$asked" ]; then asked=""; else asked=" (asked for $asked)"; fi
  fi
  printf -- '- Codex CLI: %s\n- Model: %s%s, reasoning effort %s\n' "$("${review_env[@]}" "$codex" --version 2>/dev/null)" "$ran" "$asked" "$CODEX_EFFORT"
}
# Prints the model Codex ran, from its log $1: the first "model: " line of the header Codex
# writes at the start of its run, between its first two separator lines and within the
# log's first 20 lines, so a model: line in what follows (the prompt it echoes, a file it
# reads) is never taken. Only model-name characters are kept, at most 64; else unknown.
# Nothing else from the log, which may hold a credential, is printed.
codex_model() {
  local m
  m=$(model_chars "$(awk 'NR > 20 { exit } /^--------/ { if (++s == 2) exit; next } s == 1 && /^model: / { sub(/^model: /, ""); print; exit }' "$1" 2>/dev/null)")
  printf '%s' "${m:-unknown}"
}
# Prints the cause of a failed Codex run, from its log $1, for the maintainer's local line:
# Codex writes a failed turn as an "ERROR: " line holding the error's message, at the end
# of its log before its token-count footer (a "tokens used" line and the count line after
# it). Only that last line is read, apart from the footer, and only when it starts with
# "ERROR: ", so the same text earlier in the log (the prompt Codex echoes, a file it reads)
# is never taken. Prints only Mentat's own words, plus a retry time that matched a strict
# pattern; else nothing. Nothing else from the log, which may hold a credential, is printed.
# A usage limit with that retry time also writes the hold (codex_hold).
codex_stopped() {
  local line t
  line=$(LC_ALL=C awk '{ l[NR] = $0 } END { n = NR; if (n >= 2 && l[n - 1] == "tokens used") n -= 2; if (n > 0) print l[n] }' "$1" 2>/dev/null) || return 0
  case "$line" in "ERROR: "*) line=${line#ERROR: } ;; *) return 0 ;; esac
  case "$line" in
    *"hit your usage limit"*)
      printf '%s' "Codex's usage limit was reached"
      case "$line" in *[Tt]"ry again at "*.) ;; *) return 0 ;; esac
      t=${line##*[Tt]ry again at }
      t=${t%.}
      if codex_retry_time "$t"; then printf '; try again at %s' "$t"; codex_hold "$t"; fi ;;
    "You hit your spend cap"* | "Your workspace is out of credits"* | "Quota exceeded."*)
      printf '%s' "Codex stopped at its account's spend cap, credits or quota, so the account's plan or billing may need a change" ;;
  esac
}
# Whether $1 is a retry time as Codex writes it: H:MM AM or PM on the same day, else
# Mon D(st|nd|rd|th), YYYY H:MM AM or PM.
codex_retry_time() {
  local clock='(1[0-2]|[1-9]):[0-5][0-9] (AM|PM)'
  local dated="(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ([1-9]|[12][0-9]|3[01])(st|nd|rd|th), [0-9]{4} $clock"
  local re="^($clock|$dated)\$" LC_ALL=C
  [[ $1 =~ $re ]]
}
# The hold file: while Codex's usage limit has not reset, its reset in epoch seconds and the
# retry time as Codex wrote it, in Mentat's cache folder (lib/shared.sh reviewer_record), so
# every run on this machine skips Codex until then. Deleting it makes the next run try Codex.
codex_hold_file() {
  local cache=${XDG_CACHE_HOME:-$HOME/.cache}
  case "$cache" in /*) printf '%s/mentat/reviewer-hold-codex' "$cache" ;; *) return 1 ;; esac
}
# Writes the hold for retry time $1, which codex_retry_time accepted, read in the local time
# zone: a time alone is today's. When the time cannot be read, or the file written, there is
# no hold.
codex_hold() {
  local f t=$1 epoch tmp=""
  f=$(codex_hold_file) || return 0
  case "$t" in *,*) t=$(printf '%s' "$t" | sed -E 's/([0-9])(st|nd|rd|th),/\1,/') ;; *) t="$(LC_ALL=C date '+%b %d, %Y') $t" ;; esac
  t="${t% *}:00 ${t##* }"
  epoch=$(LC_ALL=C date -j -f '%b %d, %Y %I:%M:%S %p' "$t" +%s 2>/dev/null || LC_ALL=C date -d "$t" +%s 2>/dev/null)
  case "$epoch" in '' | *[!0-9]*) return 0 ;; esac
  { mkdir -p "${f%/*}" && tmp=$(mktemp "$f.XXXXXX") && printf '%s\n%s\n' "$epoch" "$1" >"$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}
# Whether a hold that parses is still ahead; sets codex_held_until to its retry time. A hold
# that has passed, cannot be read or is malformed is ignored.
codex_held() {
  local f epoch
  f=$(codex_hold_file) || return 1
  { IFS= read -r epoch && IFS= read -r codex_held_until; } 2>/dev/null <"$f" || return 1
  case "$epoch" in '' | *[!0-9]*) return 1 ;; esac
  codex_retry_time "$codex_held_until" && [ "$epoch" -gt "$(date +%s)" ] 2>/dev/null
}
# Prints $1 with only model-name characters, at most 64.
model_chars() { printf '%s' "$1" | tr -cd 'A-Za-z0-9._:/-' | head -c 64; }
# No validation and no fallback: a failed Codex run names the model asked for. Prints the
# note a failure reason ends with when MENTAT_CODEX_MODEL is set, else nothing.
codex_asked_note() { [ -z "$codex_asked" ] || printf '; Codex was asked for model %s with MENTAT_CODEX_MODEL' "$(model_chars "$codex_asked")"; }
# The same note on the failures the shared code finds: a timeout, no reply, no final line.
adapter_note() { codex_asked_note; }

# Prints the inline TOML table of Codex's filesystem permissions for a review of
# directory $1: the checkout, its git directory (outside the checkout for a
# worktree), the system paths, /opt/homebrew, /usr/local and the install prefixes
# in $2, one per line, so Codex can start.
codex_filesystem() {
  local gitdir p table='":minimal"="read", "/opt/homebrew"="read", "/usr/local"="read"'
  gitdir=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || gitdir=""
  [ -z "$gitdir" ] || table="$table, \"$gitdir\"=\"read\""
  while IFS= read -r p; do
    # Codex rejects a repeated key.
    case "$table" in *"\"$p\"="*) continue ;; esac
    [ -z "$p" ] || table="$table, \"$p\"=\"read\""
  done <<<"${2:-}"
  printf '{%s, "/tmp"="deny", "/private/tmp"="deny", "/var/tmp"="deny", "/private/var/tmp"="deny", ":workspace_roots"={"."="read", %s}}' "$table" "$CREDENTIAL_DENY"
}
# Files inside the checkout that commonly hold credentials, denied to Codex even
# though the rest of the checkout is readable. Glob denies are pre-expanded to
# GLOB_DEPTH levels before Codex starts. Example files such as .env.example are
# denied too; a review that needs one says it could not read it. A committed file
# stays readable through the git directory; a committed credential is exposed anyway.
CREDENTIAL_DENY='"**/.env"="deny", "**/.env.*"="deny", "**/*.pem"="deny", "**/*.key"="deny", "**/*.p12"="deny", "**/*.pfx"="deny", "**/id_rsa*"="deny", "**/id_ecdsa*"="deny", "**/id_ed25519*"="deny", "**/.netrc"="deny", "**/.npmrc"="deny", "**/.pypirc"="deny"'
GLOB_DEPTH=8

# Prints file $1 with every symlink resolved.
real_file() {
  local f="$1" l n=0
  while [ -L "$f" ]; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    l=$(readlink "$f") || return 1
    case "$l" in /*) f=$l ;; *) f="${f%/*}/$l" ;; esac
  done
  l=$(cd -P "${f%/*}/" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "${l%/}" "${f##*/}"
}

# Prints the install prefix of the program at real path $1: the folder holding
# lib/node_modules for an npm package, else the parent of the bin folder holding it.
install_prefix() {
  local p
  case "$1" in
    */lib/node_modules/*) p="${1%%/lib/node_modules/*}" ;;
    *)
      p="${1%/*}"
      [ "${p##*/}" = bin ] || return 1
      p="${p%/bin}"
      ;;
  esac
  printf '%s\n' "${p:-/}"
}

# Sets the caller's prefixes to the install prefixes Codex needs, one per line:
# codex's and, for a script run by node, node's. One that cannot be resolved is left
# out. Returns 1, setting adapter_why, when codex or that node is in the home folder,
# when a prefix is /, the home folder, in it or holds it, or when the home folder cannot
# be resolved; a run then refuses (codex_refused).
codex_refused() { adapter_fail "$1" "" none; }
codex_prefixes() {
  local home f p first prog who
  prefixes=""
  home=$(cd -P "$HOME" 2>/dev/null && pwd -P) || {
    adapter_why="the home folder cannot be resolved, so the Codex profile cannot keep it out"
    return 1
  }
  # Not "name": that is the reviewer's name, which adapter_fail writes under.
  for prog in "$codex" node; do
    if [ "$prog" = "$codex" ]; then
      who="Codex is"
    else
      first=$(head -c 256 "$f" 2>/dev/null | tr -d '\000' | head -n 1)
      case "$first" in '#!'*node*) who="node, which runs Codex, is" ;; *) return 0 ;; esac
    fi
    f=$(command -v "$prog") && f=$(real_file "$f") || return 0
    who="$who installed in or above the home folder, which the Codex profile never grants"
    # The program itself in the home folder, whether or not a prefix can be inferred.
    case "$f" in "$home"/*) adapter_why=$who; return 1 ;; esac
    p=$(install_prefix "$f") || continue
    # Inside the home folder, then the home folder or one holding it, / included.
    case "$p/" in "$home"/*) adapter_why=$who; return 1 ;; esac
    case "$home/" in "${p%/}"/*) adapter_why=$who; return 1 ;; esac
    prefixes="$prefixes$p
"
  done
}

# Runs Codex in directory $1 on prompt file $2 and writes its final message to $3; any
# failure ends the run (adapter_fail). $4 is Codex's web search mode: "disabled" for
# reviews, which judge the diff; "cached" (OpenAI's index, no live fetches) for a second
# opinion on an idea, which checks current practice. Search runs on OpenAI's side,
# outside the permissions profile below.
run_codex() {
  local dir="$1" prompt="$2" out="$3" search="$4" log filesystem prefixes asked stopped count
  log="${out%/*}/codex.log"
  asked=$(codex_asked_note)
  # Codex held at its usage limit (codex_held) is not started until the limit resets.
  ! codex_held || adapter_quota "Codex was not started: its usage quota has not reset" "Codex's usage limit was reached; try again at $codex_held_until" none
  codex_prefixes || codex_refused "$adapter_why"
  filesystem=$(codex_filesystem "$dir" "$prefixes")
  # Plain `codex exec`, not `codex exec review`: review mode forces a JSON-only
  # final reply, so it cannot end with the status line the callers check.
  # A permissions profile replaces `--sandbox read-only`, which reads the whole disk
  # and overrides a profile. Mentat passes it because --ignore-user-config skips
  # the user's own. --strict-config makes unknown settings fail instead of being
  # ignored, so a Codex without profiles fails closed. The profile denies
  # ~/.gitconfig, so git runs without one.
  # --ignore-rules skips the user's and project's execpolicy .rules files, which could
  # allow a command to run outside the profile; --ignore-user-config skips only
  # config.toml.
  # Codex's shell gets only core environment variables, so tokens in the agent's
  # environment do not reach it. Its git reads no global or system config
  # (GIT_CONFIG_GLOBAL, GIT_CONFIG_NOSYSTEM), whose aliases, hooks path or helpers
  # could run programs or read files beyond the change.
  # features.apps=false: the apps feature (the ChatGPT account's GitHub connector) is
  # on by default and --ignore-user-config does not turn it off, so Codex could read
  # GitHub beyond the change.
  # MENTAT_CODEX_MODEL, when set, is passed as one --model argument, never as config text.
  (cd "$dir" && exec "${review_env[@]}" "$codex" exec --ephemeral --ignore-user-config --ignore-rules --strict-config ${codex_asked:+"--model=$codex_asked"} \
    -c 'default_permissions="mentat-review"' -c "permissions.mentat-review.filesystem=$filesystem" \
    -c "permissions.mentat-review.filesystem.glob_scan_max_depth=$GLOB_DEPTH" \
    -c 'features.apps=false' -c 'shell_environment_policy.inherit="core"' -c 'shell_environment_policy.set={GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1"}' \
    -c "model_reasoning_effort=\"$CODEX_EFFORT\"" \
    -c 'approval_policy="never"' -c "web_search=\"$search\"" -o "$out" - <"$prompt") >"$log" 2>&1 &
  adapter_wait "$!"
  if [ "$adapter_rc" -ne 0 ]; then
    # The log is Codex's raw output and may hold a credential, so it is not printed
    # into the agent's session or posted, and no copy of it is kept; the maintainer's
    # local line names its cause only in Mentat's own words (codex_stopped). Each cause it
    # names, a usage limit or an account's spend cap, credits or quota, is a usage quota;
    # only a usage limit with a retry time, which holds Codex (codex_hold), is not counted.
    stopped=$(codex_stopped "$log")
    case "$stopped" in *"; try again at "*) count=none ;; *) count="" ;; esac
    [ -z "$stopped" ] || adapter_quota "codex exited with status $adapter_rc$asked" "$stopped" "$count"
    adapter_fail "codex exited with status $adapter_rc$asked"
  fi
  [ -s "$out" ] || adapter_fail "Codex returned no final message$asked"
}
