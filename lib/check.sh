# shellcheck shell=bash
# mentat check. Sourced by bin/mentat.

# Check reads GitHub and changes nothing there. Locally it changes nothing but this: to
# read whether outside reviewers are on here (reviewers_state in lib/shared.sh), it fetches
# origin's default branch into a temporary ref of its own, deleted after; fetched objects
# and an empty ref folder may stay. It looks only for
# what Mentat itself needs, plus, only when ~/.config/mentat/warn-kept-branches
# exists, one repository setting, whether merged head branches are deleted, which
# it warns about and never changes. The rest of the repository's settings (rulesets, required approvals, merge methods) are the
# owner's and are not read. When the private word list is readable, it also reads the
# names of the private repositories the signed-in account can reach, as owner,
# organization member or collaborator, to compare them with the list, and prints only
# how many are missing. With no list, it says nothing about it.
# When claude is installed, it reads its version and the local plugin list, and prints
# only the Claude Code version, the scope and version of each copy of the Mentat plugin,
# and the names of the Mentat modules installed.
# It says whether agents' git uses Mentat's git hooks (lib/git-hooks.sh), and warns with
# the reason when it does not, reading the global and system git config's core.hooksPath
# for that; when it uses a copy of them, a missing or changed file, or a missing gitleaks
# or jq, is a problem.
KEPT_BRANCHES_FILE="$HOME/.config/mentat/warn-kept-branches"
check_problems=0 check_warnings=0
c_ok() { printf 'OK: %s\n' "$1"; }
c_problem() { printf 'PROBLEM: %s\n' "$1"; check_problems=$((check_problems + 1)); }
c_warn() { printf 'WARN: %s\n' "$1"; check_warnings=$((check_warnings + 1)); }
c_finish() {
  if [ "$check_problems" -gt 0 ]; then
    printf 'Check failed: %d problem(s)\n' "$check_problems"; exit 1
  fi
  printf 'Check OK (%d warning(s))\n' "$check_warnings"; exit 0
}
# Warns with a count, never a name, for each private repository the word list does not
# cover, as the publish check matches it: a repository is covered when it equals a whole
# line without exact:, ignoring case, or the rest of an exact: line, in that case. Blank
# lines and # lines cover nothing. Success with no output means no private
# repositories, not a failed lookup. Pipes, not here-strings: bash 3.2 writes a
# here-string to a temporary file. grep exits 1 when it keeps no line and above 1 on an
# error.
c_word_list_covers_repos() {
  local names plain exact left="" missing=0 rc=0
  names=$(gh_call api -X GET 'user/repos?affiliation=owner,organization_member,collaborator&visibility=private&per_page=100' --paginate --jq '.[].name' 2>/dev/null) || rc=2
  if [ "$rc" = 0 ] && [ -n "$names" ]; then
    plain=$(grep -v -e '^[[:space:]]*$' -e '^#' -e '^exact:' "$PRIVATE_WORDS" 2>/dev/null) || [ $? = 1 ] || rc=2
  fi
  if [ "$rc" = 0 ] && [ -n "$names" ]; then
    exact=$(sed -n 's/^exact:\(..*\)$/\1/p' "$PRIVATE_WORDS" 2>/dev/null) || rc=2
  fi
  if [ "$rc" = 0 ] && [ -n "$names" ]; then
    left=$(printf '%s\n' "$names" | grep -vixF -e "$plain" 2>/dev/null) || [ $? = 1 ] || rc=2
  fi
  if [ "$rc" = 0 ] && [ -n "$left" ]; then
    missing=$(printf '%s\n' "$left" | grep -vxF -c -e "$exact" 2>/dev/null) || rc=$?
  fi
  if [ "$rc" -gt 1 ]; then
    c_warn "could not compare the private word list with your private repositories"
  elif [ "$missing" -gt 0 ]; then
    c_warn "$missing private repository name(s) are not whole lines of the private word list; to list them, run: gh api -X GET 'user/repos?affiliation=owner,organization_member,collaborator&visibility=private&per_page=100' --paginate --jq '.[].name' | grep -vixF -f <(grep -v -e '^[[:space:]]*\$' -e '^#' -e '^exact:' ~/.config/mentat/private-words) | grep -vxF -f <(sed -n 's/^exact:\(..*\)\$/\1/p' ~/.config/mentat/private-words)"
  else
    c_ok "the private word list has every private repository this account can reach"
  fi
}
# Warns when the Mentat plugin is installed at more than one version. Says nothing with
# no claude command. The variable keeps the list off the network and out of the plugin
# cache's in-use markers: without it, claude does both. jq -e fails on empty output, and
# a scope or version that is not one plain word counts as unreadable, so a path cannot print.
# A list it could read is kept in plugin_list for c_modules.
plugin_list=""
c_plugin_copies() {
  local copies list
  command -v claude >/dev/null 2>&1 || return 0
  if ! list=$(CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude plugin list --json </dev/null 2>/dev/null) ||
    ! copies=$(printf '%s' "$list" | jq -er '
    def word: if type == "string" and test("^[A-Za-z0-9._+-]+$") then . else error("unreadable") end;
    if type == "array" then . else error("not a list") end
    | [.[] | select(.id == "mentat@mentat") | {scope: (.scope | word), version: (.version | word)}]
    | if (map(.version) | unique | length) > 1 then map(.scope + " " + .version) | join(", ") else "" end
  ' 2>/dev/null); then
    c_warn "could not compare the installed Mentat plugin copies"
  else
    plugin_list=$list
    if [ -n "$copies" ]; then
      c_warn "the Mentat plugin is installed at different versions: $copies"
    else
      c_ok "no Mentat plugin copies at different versions"
    fi
  fi
}
# Names the optional Mentat modules installed at any scope, from the list c_plugin_copies
# read. Says nothing when it read none.
c_modules() {
  local on
  [ -n "$plugin_list" ] || return 0
  on=$(printf '%s' "$plugin_list" | jq -r '[.[] | .id | strings
    | select(test("^mentat-(reviewers|linear|lead|public-text)@mentat$")) | sub("@mentat$"; "")]
    | unique | join(", ")' 2>/dev/null) || return 0
  if [ -n "$on" ]; then
    c_ok "Mentat modules installed: $on"
  else
    c_ok "no Mentat modules installed (optional: mentat-reviewers, mentat-linear, mentat-lead, mentat-public-text)"
  fi
}
# Why agents' git, as this shell sets it up, does not use Mentat's git hooks when no
# GIT_CONFIG_* entry names a hooks path: the reasons hooks/lib/git-env.sh adds no entry,
# in its order, else that the entry is not set in this shell, as outside a Claude Code
# session.
c_git_hooks_off() {
  local t missing="" p scope all
  if [ "${MENTAT_GIT_HOOKS:-}" = off ]; then printf 'MENTAT_GIT_HOOKS is off\n'; return 0; fi
  for t in gitleaks jq; do command -v "$t" >/dev/null 2>&1 || missing+=" $t"; done
  if [ -n "$missing" ]; then printf 'not installed:%s, which Mentat'"'"'s git hooks need (brew install%s)\n' "$missing" "$missing"; return 0; fi
  if [ "${MENTAT_GIT_HOOKS:-}" != on ]; then
    # Set, even to an empty value, is git listing the key from that scope, as
    # hooks/lib/git-env.sh reads it; git applies GIT_CONFIG_NOSYSTEM, which --system ignores.
    all=$(git config --show-scope --includes --get-all core.hooksPath 2>/dev/null) || all=""
    for scope in global system; do
      p=$(printf '%s\n' "$all" | grep "^$scope"$'\t' | tail -n 1) || true
      [ -n "$p" ] || continue
      p=${p#*$'\t'}
      if [ -n "$p" ]; then p="the hooks path $p"; else p="an empty hooks path"; fi
      printf '%s is set by something else (%s git config); MENTAT_GIT_HOOKS=on uses Mentat'"'"'s in its place\n' "$p" "$scope"
      return 0
    done
  fi
  printf 'it is not set in this shell; run mentat check in a Claude Code session started with Mentat on\n'
}
# The git hooks (lib/git-hooks.sh): whether agents' git uses Mentat's git hooks, and a
# warning saying why when it does not. A hooks path that names a copy of them (a folder
# holding own-hook.sh) is compared with Mentat's files, one problem per problem; one set
# by something else is named. An installed folder named git-templates, the name it was
# copied under before Mentat's folder was renamed, gets a line saying so before the lines
# that print its path.
c_git_hooks() {
  local hooks dir problems p mine IFS=$'\n'
  if ! hooks=$(git_hooks_path); then
    c_warn "agents' git does not use Mentat's git hooks: $(c_git_hooks_off)"
    return 0
  fi
  dir=$(git_hooks_dir)
  # shellcheck disable=SC2154 # root, Mentat's folder, is set by bin/mentat.
  mine=$(cd -P "$root/git-hooks/hooks" 2>/dev/null && pwd -P) || mine=""
  if [ -n "$mine" ] && [ "$(cd -P "$hooks" 2>/dev/null && pwd -P)" = "$mine" ]; then
    c_ok "agents' git uses Mentat's git hooks ($hooks)"
  elif git_hooks_copy "$dir"; then
    c_ok "agents' git uses the hooks path $hooks, set by something else, which holds a copy of Mentat's git hooks"
  else
    c_warn "agents' git does not use Mentat's git hooks: the hooks path $hooks is set by something else"
    return 0
  fi
  case ${dir%/} in git-templates | */git-templates) c_ok "the installed git hooks folder keeps its older name, git-templates" ;; esac
  # shellcheck disable=SC2154 # root, Mentat's folder, is set by bin/mentat.
  if problems=$(git_hooks_problems "$root" "$dir"); then
    c_ok "the git hooks in $dir are installed and current"
    return 0
  fi
  set -f
  for p in $problems; do c_problem "$p"; done
  set +f
}
# Claude Code 2.1.295 or later: it honors the merge hook's onFailure block, where an older
# one lets the hook's failure through, and it applies --tools and --restricted to every
# built-in tool, which the review's reviewer relies on with --safe-mode (2.1.169 and later).
# Says nothing with no claude command. Prints only the version's leading numbers, never
# the rest of what claude prints.
c_claude_version() {
  local v a b c
  command -v claude >/dev/null 2>&1 || return 0
  v=$(CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude --version </dev/null 2>/dev/null | head -n 1 |
    sed -n 's/^\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)\([^0-9.].*\)\{0,1\}$/\1/p')
  if [ -z "$v" ]; then
    c_problem "could not read the Claude Code version: the merge hook and the locked-down mentat review need Claude Code 2.1.295 or later"
    return 0
  fi
  a=${v%%.*} c=${v##*.}
  b=${v#*.} b=${b%.*}
  if [ "$a" -gt 2 ] || { [ "$a" -eq 2 ] && { [ "$b" -gt 1 ] || { [ "$b" -eq 1 ] && [ "$c" -ge 295 ]; }; }; }; then
    c_ok "Claude Code $v is installed (2.1.295 or later, which the merge hook and the locked-down mentat review need)"
  else
    c_problem "Claude Code $v is older than 2.1.295, so the merge hook does not block a call when it fails and the tool limits of mentat review may not hold: update Claude Code"
  fi
}
# Whether outside reviewers are on here (reviewers_state in lib/shared.sh), then each listed
# reviewer from the module's offline check (reviewers_listing), which names the command key of
# one whose command is missing or not executable: a listed one that is not available or skipped
# is a warning, as is none listed. No reviewer runs.
# shellcheck disable=SC2154 # reviewers, reviewers_list, reviewers_why, reviewers_def and reviewers_lines are set by the functions called
c_reviewers() {
  local l state rest n why
  reviewers_here
  case "$reviewers" in
    on)
      if [ -n "$reviewers_list" ]; then c_ok "outside reviewers are on here: $(printf '%s' "$reviewers_list" | sed 's/ /, /g')"
      else c_warn "no outside reviewer is listed here: $(reviewers_none_why), so none will run and the review is weaker"; fi ;;
    off) c_ok "outside reviewers are off here (MENTAT_REVIEWERS in .claude/settings.json on $reviewers_def is off)" ;;
    *) c_warn "outside reviewers are unknown here: $reviewers_why; none will run" ;;
  esac
  reviewers_listing
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    state=${l%% *} rest=${l#* } n=${rest%% *} why=${rest#* }
    case "$state" in
      available) c_ok "outside reviewer $n is listed and available" ;;
      unavailable) c_warn "outside reviewer $n is listed but not available: $why; it will not finish here" ;;
      skipped) c_warn "outside reviewer $n is listed but skipped: $why" ;;
    esac
  done < <(printf '%s\n' "$reviewers_lines")
}
# The review tool: Claude Code, which mentat review needs.
c_review_tools() {
  command -v claude >/dev/null 2>&1 || c_problem "claude is not installed: mentat review needs Claude Code"
}
# The review settings file's reader: jq on mentat-git's fixed PATH, read from its entry's first
# line as the gate looks jq up, a warning when missing; and a warning for an old
# reviewer-settings file, which nothing reads now.
c_review_settings() {
  local fixed
  # shellcheck disable=SC2154 # root, Mentat's folder, is set by bin/mentat.
  fixed=$(sed -n '1s/^#!.* PATH=\([^ ]*\) .*$/\1/p' "$root/bin/mentat-git" 2>/dev/null) || fixed=""
  if [ -z "$fixed" ]; then c_warn "could not read mentat-git's fixed PATH from $root/bin/mentat-git"
  elif (PATH=$fixed; command -v jq >/dev/null 2>&1); then c_ok "jq is on mentat-git's fixed PATH, which reviews through mentat-git need"
  else c_warn "jq is not on mentat-git's fixed PATH ($fixed): mentat-git refuses every step, its reviews included"; fi
  if [ -e "$HOME/.config/mentat/reviewer-settings" ] || [ -L "$HOME/.config/mentat/reviewer-settings" ]; then
    # shellcheck disable=SC2088 # The path as the user writes it.
    c_warn "~/.config/mentat/reviewer-settings is no longer read: move its settings into ~/.config/mentat/config.json (docs/settings.md)"
  fi
}
# mentat-git's checkouts folder: ~/.config/mentat/checkouts-folder read as mentat-git reads it
# (one plain absolute folder; blank lines and # comments skipped), a warning when it would
# refuse every repository and nothing when it is missing (only a sandboxed agent needs it);
# its folder is not printed. And a warning for each old list file, which nothing reads now.
c_checkouts_folder() {
  # shellcheck disable=SC2088 # The paths as the user writes them.
  local file=$HOME/.config/mentat/checkouts-folder label='~/.config/mentat/checkouts-folder' entry folder="" count=0 bad="" cr=$'\r' size
  if [ -e "$file" ] || [ -L "$file" ]; then
    if [ -L "$file" ]; then bad="it is a symlink"
    elif ! { [ -f "$file" ] && [ -r "$file" ]; }; then bad="it is unreadable"
    elif ! size=$(wc -c <"$file") || [ "$(LC_ALL=C tr -d '\000' <"$file" | wc -c)" != "$size" ]; then bad="it is unreadable or holds a NUL byte"
    else
      while IFS= read -r entry || [ -n "$entry" ]; do
        entry=${entry%"$cr"}
        case "$entry" in '' | '#'*) continue ;; esac
        while :; do case "$entry" in ?*/) entry=${entry%/} ;; *) break ;; esac; done
        case "$entry" in / | [!/]* | *//* | */./* | */../* | */. | */..) bad="it holds an entry that is not a plain absolute path"; break ;; esac
        count=$((count + 1)) folder=$entry
      done <"$file"
      if [ -z "$bad" ]; then
        if [ "$count" = 0 ]; then bad="it names no folder"
        elif [ "$count" -gt 1 ]; then bad="it names more than one folder, and it takes one"
        elif [ ! -d "$folder" ]; then bad="the folder it names is not a folder"; fi
      fi
    fi
    if [ -n "$bad" ]; then c_warn "$label cannot be used ($bad), so mentat-git refuses every repository (docs/settings.md)"
    else c_ok "$label names one folder, whose checkouts mentat-git works in"; fi
  fi
  if [ -e "$HOME/.config/mentat/git-repos" ] || [ -L "$HOME/.config/mentat/git-repos" ]; then
    # shellcheck disable=SC2088 # The path as the user writes it.
    c_warn "~/.config/mentat/git-repos is no longer read: name the one folder your checkouts are in in $label (docs/settings.md)"
  fi
  if [ -e "$HOME/.config/mentat/publish-repos" ] || [ -L "$HOME/.config/mentat/publish-repos" ]; then
    # shellcheck disable=SC2088 # The path as the user writes it.
    c_warn "~/.config/mentat/publish-repos is no longer read: mentat-git and mentat publish write only to a repository GitHub reports the publisher token can push to (docs/settings.md)"
  fi
}
check() {
  local repo tool v d list_ok=""
  [ $# -eq 0 ] || die "usage: mentat check" 64
  for tool in git gh jq; do
    if command -v "$tool" >/dev/null 2>&1; then c_ok "$tool is installed"; else c_problem "$tool is not installed"; fi
  done
  [ "$check_problems" = 0 ] || c_finish
  c_review_tools
  c_review_settings
  c_checkouts_folder
  # Only the git hooks need gitleaks: with them in use, c_git_hooks reports a missing one as a problem.
  if command -v gitleaks >/dev/null 2>&1; then
    v=$(gitleaks version 2>/dev/null | head -n 1)
    c_ok "gitleaks is installed (${v:-version unknown})"
  fi
  c_git_hooks
  c_claude_version
  c_plugin_copies
  c_modules
  c_reviewers
  # The publish check still looks for the home path without the list. No list is not a warning.
  if [ ! -e "$PRIVATE_WORDS" ]; then :
  elif [ -f "$PRIVATE_WORDS" ] && [ -r "$PRIVATE_WORDS" ]; then c_ok "the private word list is readable"; list_ok=1
  else c_warn "the private word list ~/.config/mentat/private-words is unreadable: the publish check looks only for the home path"; fi
  # Exit status only: gh auth status can print token details.
  if gh auth status >/dev/null 2>&1; then c_ok "gh is signed in"; else c_problem "gh is not signed in here: run gh auth login, or give gh a token another way, such as GH_TOKEN"; c_finish; fi
  [ -z "$list_ok" ] || c_word_list_covers_repos
  repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || repo=""
  [ -n "$repo" ] || { c_problem "could not tell which GitHub repository this is; run mentat check inside a checkout of it"; c_finish; }
  if gh_call api -X GET "repos/$repo" --jq .full_name >/dev/null 2>&1; then c_ok "$repo is readable"
  else c_problem "could not read $repo"; c_finish; fi
  [ -e "$KEPT_BRANCHES_FILE" ] || c_finish
  d=$(gh_call api -X GET "repos/$repo" --jq .delete_branch_on_merge 2>/dev/null) || d=""
  case "$d" in
    true) c_ok "merged head branches are deleted" ;;
    false) c_warn "merged head branches are kept after merge: turn on 'Automatically delete head branches' in the repository's General settings" ;;
    *) c_warn "could not read whether merged head branches are deleted" ;;
  esac
  c_finish
}
