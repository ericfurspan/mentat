# shellcheck shell=bash
# mentat worktree: the git checks a build makes on branches and worktrees, as
# skills/build/helpers.md words them. Sourced by bin/mentat.

worktree_usage="usage: mentat worktree branch <name> | mentat worktree sweep [--list] | mentat worktree snapshot [<checkout>] | mentat worktree verify <line> [<checkout>] | mentat worktree cleanup <pull request number> <branch> | mentat worktree merge <base commit> [<head commit>...]"

worktree_command() {
  local sub=${1:-}
  [ $# -eq 0 ] || shift
  case "$sub" in
    branch) worktree_branch "$@" ;;
    sweep) worktree_sweep "$@" ;;
    snapshot) worktree_snapshot "$@" ;;
    verify) worktree_verify "$@" ;;
    cleanup) worktree_cleanup "$@" ;;
    merge) worktree_merge "$@" ;;
    *) die "$worktree_usage" 64 ;;
  esac
}

# The main checkout of the repository the current directory is in: the folder above the
# common git directory. Prints nothing outside a repository.
main_checkout() {
  local common
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
  [ -z "$common" ] || dirname "$common"
}

# Reads checkout $1 as the main-checkout check notes it. Sets wt_top, wt_branch (the
# branch, or detached), wt_head, wt_status (git status --porcelain, without
# .claude/worktrees, less its final newline), wt_clean (clean or dirty) and wt_hash (the
# SHA-256 of that command's exact output).
# Returns 1 when the checkout cannot be read, 3 when it is on a branch named detached,
# which the snapshot line cannot tell apart from a detached HEAD.
wt_read() { # $1 checkout
  wt_top="" wt_branch="" wt_head="" wt_status="" wt_clean="" wt_hash=""
  [ -n "$1" ] || return 1
  if ! wt_top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || [ -z "$wt_top" ]; then return 1; fi
  wt_head=$(git -C "$wt_top" rev-parse --verify -q HEAD) || return 1
  if wt_branch=$(git -C "$wt_top" symbolic-ref -q --short HEAD); then
    [ "$wt_branch" != detached ] || return 3
  else
    wt_branch=detached
  fi
  # The x keeps the output's trailing newline, so the hash is of git's exact bytes.
  wt_status=$(git -C "$wt_top" status --porcelain -- ':(exclude).claude/worktrees' && printf x) || return 1
  wt_status=${wt_status%x}
  if ! wt_hash=$(printf '%s' "$wt_status" | shasum -a 256 | cut -d ' ' -f 1) || [ ${#wt_hash} != 64 ]; then return 1; fi
  wt_status=${wt_status%$'\n'}
  wt_clean=clean
  [ -z "$wt_status" ] || wt_clean=dirty
}

# wt_read, exiting 2 when checkout $1 cannot be read or is on a branch named detached.
wt_read_or_die() { # $1 checkout
  local rc=0
  wt_read "$1" || rc=$?
  [ "$rc" != 3 ] || die "the checkout is on a branch named detached, which cannot be told apart from a detached HEAD in a snapshot line: $1" 2
  [ "$rc" = 0 ] || die "could not read the checkout${1:+: $1}" 2
}

# mentat worktree snapshot [<checkout>]: one line, "<branch|detached> <HEAD> <clean|dirty>
# <status hash>", for checkout $1, by default the main checkout. 2 when it cannot be read
# or is on a branch named detached.
worktree_snapshot() {
  local c
  [ $# -le 1 ] || die "usage: mentat worktree snapshot [<checkout>]" 64
  if [ $# -eq 1 ]; then c=$1; else c=$(main_checkout); fi
  wt_read_or_die "$c"
  printf '%s %s %s %s\n' "$wt_branch" "$wt_head" "$wt_clean" "$wt_hash"
}

# Whether $1 is 40 or 64 lowercase hex characters (a commit; $2 64 alone, for a hash).
wt_hex() { # $1 text, $2 "64" for 64 only
  case "$1" in '' | *[!0-9a-f]*) return 1 ;; esac
  [ ${#1} = 64 ] || { [ "${2:-}" != 64 ] && [ ${#1} = 40 ]; }
}

# mentat worktree verify <line> [<checkout>]: compares the checkout (by default the main
# checkout) with a snapshot line, by the rule of "Main-checkout check" in
# skills/build/helpers.md: unchanged when the branch is the noted one, the status hash is
# the noted one, and HEAD is the noted one or moved only forward along origin/<branch> as
# last fetched (no fetch). Detached at the snapshot, only the same HEAD passes. 0 unchanged,
# 1 changed (each difference named, with the current status paths on a status change),
# 2 the line cannot be parsed or the checkout cannot be read or is on a branch named
# detached (never reported unchanged). Either way it says when the snapshot's checkout was
# not clean, which makes the check weaker.
worktree_verify() {
  local line c b h s x rest changed=no
  [ $# -eq 1 ] || [ $# -eq 2 ] || die "usage: mentat worktree verify <line> [<checkout>]" 64
  line=$1
  case "$line" in *$'\n'*) die "could not parse the snapshot line: it holds more than one line" 2 ;; esac
  read -r b h s x rest <<<"$line"
  if [ -n "$rest" ] || [ "$b $h $s $x" != "$line" ] || ! wt_hex "$h" || ! wt_hex "$x" 64 ||
    { [ "$s" != clean ] && [ "$s" != dirty ]; } ||
    { [ "$b" != detached ] && ! git check-ref-format "refs/heads/$b"; }; then
    die "could not parse the snapshot line: $line" 2
  fi
  if [ $# -eq 2 ]; then c=$2; else c=$(main_checkout); fi
  wt_read_or_die "$c"
  if [ "$wt_branch" != "$b" ]; then
    changed=yes
    printf 'branch: was %s, now %s\n' "$b" "$wt_branch"
  fi
  if [ "$wt_hash" != "$x" ]; then
    changed=yes
    if [ -z "$wt_status" ]; then printf 'status: changed, now clean\n'
    else printf 'status: changed, now:\n%s\n' "$wt_status" | sed '2,$s/^/  /'; fi
  fi
  if [ "$wt_head" != "$h" ]; then
    if [ "$b" = detached ]; then
      changed=yes
      printf 'HEAD: moved from %s to %s (detached at the snapshot: only the same HEAD passes)\n' "$h" "$wt_head"
    elif ! git -C "$wt_top" merge-base --is-ancestor "$h" "$wt_head" 2>/dev/null ||
      ! git -C "$wt_top" merge-base --is-ancestor "$wt_head" "refs/remotes/origin/$b" 2>/dev/null; then
      changed=yes
      printf 'HEAD: moved from %s to %s, not only forward along origin/%s as last fetched\n' "$h" "$wt_head" "$b"
    fi
  fi
  [ "$s" = clean ] || printf 'note: the checkout was not clean at the snapshot, so this check is weaker (it does not see edits to files already changed)\n'
  if [ "$changed" = yes ]; then printf 'changed: %s\n' "$wt_top"; return 1; fi
  printf 'unchanged: %s\n' "$wt_top"
}

# mentat worktree branch <name>: makes local branch <name> from origin's default branch as
# fetched now (with --prune), with no upstream, after the sweep (sw_run) of merged worktrees
# and branches, which never fails it and prints one line when it removes or keeps anything.
# A branch that already exists is the lock a build run skips on: exit 1 before any network
# read. 2 when the fetch fails or the default branch cannot be found; no branch is made
# unless it exits 0.
worktree_branch() {
  local name top def swept
  case "${1:-}" in '' | -*) die "usage: mentat worktree branch <name>" 64 ;; esac
  if [ $# -ne 1 ] || ! git check-ref-format "refs/heads/$1"; then die "usage: mentat worktree branch <name>" 64; fi
  name=$1
  if ! top=$(git rev-parse --show-toplevel 2>/dev/null) || [ -z "$top" ]; then die "not inside a git checkout" 2; fi
  if git -C "$top" show-ref --verify --quiet "refs/heads/$name"; then die "branch $name already exists; nothing fetched or made" 1; fi
  GIT_TERMINAL_PROMPT=0 git -C "$top" fetch -q --prune origin || die "could not fetch origin; branch $name not made" 2
  def=$(default_branch "$top")
  [ -n "$def" ] || die "origin's default branch could not be found; branch $name not made" 2
  # In a subshell of its own, so its failure (die exits) only says so here.
  if swept=$(sw_run "$top" "$def" quiet 2>/dev/null); then
    [ -z "$swept" ] || printf '%s\n' "$swept"
  else
    printf 'worktree sweep: did not finish, so merged worktrees may be left (mentat worktree sweep says why)\n'
  fi
  git -C "$top" branch -q --no-track "$name" "refs/remotes/origin/$def" || die "could not make branch $name from origin/$def" 2
  printf 'made branch %s from origin/%s\n' "$name" "$def"
}

# The physical path of folder $1 (symbolic links resolved), or $1 as given when it cannot
# be entered, so paths git records and paths the shell reports compare equal.
wt_phys() { (cd -P "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

# wt_phys for a path that may be gone: its folder above resolved, its own name kept.
wt_phys_any() {
  if [ -d "$1" ]; then wt_phys "$1"; else printf '%s/%s\n' "$(wt_phys "$(dirname "$1")")" "$(basename "$1")"; fi
}

# mentat worktree sweep [--list]: fetches origin with --prune (--list fetches nothing and
# changes nothing), then sw_run in the current checkout. 0 done, 2 the fetch failed, no
# default branch is known or git could not be read (nothing changed), 64 usage. With no
# default branch known, --list first names each worktree under .claude/worktrees as kept.
worktree_sweep() {
  local mode=run top def
  case "$#:${1:-}" in
    0:) ;;
    1:--list) mode=list ;;
    *) die "usage: mentat worktree sweep [--list]" 64 ;;
  esac
  if ! top=$(git rev-parse --show-toplevel 2>/dev/null) || [ -z "$top" ]; then die "not inside a git checkout; nothing changed" 2; fi
  if [ "$mode" = run ]; then
    GIT_TERMINAL_PROMPT=0 git -C "$top" fetch -q --prune origin || die "could not fetch origin; nothing changed" 2
  fi
  def=$(default_branch "$top")
  if [ -z "$def" ]; then
    [ "$mode" = run ] || sw_run "$top" "" list
    die "origin's default branch could not be found; nothing changed" 2
  fi
  sw_run "$top" "$def" "$mode"
}

# sw_run <checkout> <default branch> <run|list|quiet>: the sweep, from local refs alone. A
# branch may go when its tip is the second parent of a merge commit on origin/<default>'s
# first-parent line, refs/remotes/origin/<branch> is absent, it is not the default branch and
# mentat-git does not own it. A worktree under the main checkout's .claude/worktrees on such a
# branch is removed (git worktree remove, never --force), then its branch deleted, when its
# folder exists, it is on a branch, mentat-git did not make it (its own git record holds no
# mentat-agent file and no core.symlinks false config; read before anything in the worktree),
# it is not locked, not the checkout this runs in and holds no other worktree, no rebase,
# merge, cherry-pick, revert or bisect is in progress, no index entry is skip-worktree or
# assume-unchanged, it has no initialized submodule, git status --ignored --untracked-files=all lists nothing outside
# .mentat-stage, and one lsof scan shows no process with its working directory inside
# (lsof missing or failing: no worktree is removed), and just before its removal its HEAD is
# still its branch at the tip checked. A branch no worktree has goes under the
# branch conditions alone. Each branch delete re-reads the worktrees first (a branch a rebase
# or bisect in any worktree names counts as checked out) and deletes only
# the tip checked (git update-ref -d), then its branch.<name> config. Worktrees elsewhere,
# detached ones and records whose folder is gone are never removed. run prints each removal
# and each kept item with its reason; list prints what would go and what stays, changing
# nothing; quiet prints only one summary line, and none when nothing was removed or kept.
# Kept items are worktrees under .claude/worktrees and branches merged as above. Exits 2
# (through die) when git cannot be read.
sw_run() {
  local top=$1 def=$2 mode=$3 nl=$'\n' common main wtdir here lsof_out lsof_ok=yes cwds wl tips seconds
  local i j c p ph br b tip rec reason l r st err removed=0 deleted=0 kept=0 out=""
  local -a wp wb wlk rid rpath
  common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$common" ] ||
    die "could not read the repository; nothing changed" 2
  main=$(wt_phys "$(dirname "$common")")
  wtdir=$main/.claude/worktrees
  here=$(wt_phys "$top")
  # The one lsof scan: each process's working directory, as physical paths.
  if lsof_out=$(lsof -nP -F n -d cwd 2>/dev/null); then cwds=$(printf '%s\n' "$lsof_out" | sed -n 's/^n//p'); else lsof_ok=no cwds=""; fi

  # Read in this order, so a branch moved or checked out after these reads is caught by the
  # delete's own checks: the worktrees, the branch tips, then origin's merges.
  wl=$(git -C "$top" worktree list --porcelain) || die "could not list the worktrees; nothing changed" 2
  c=0
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) c=$((c + 1)) wp[c]=${l#worktree } wb[c]="" wlk[c]=no ;;
      "branch refs/heads/"*) wb[c]=${l#branch refs/heads/} ;;
      locked | "locked "*) wlk[c]=yes ;;
    esac
  done <<<"$wl"
  if [ -z "$def" ]; then # list with no default branch known: each worktree here, kept
    i=1
    while [ "$i" -lt "${#wp[@]}" ]; do
      i=$((i + 1))
      case "$(wt_phys_any "${wp[i]}")" in "$wtdir"/?*) printf 'kept %s: no default branch known\n' "${wp[i]}" ;; esac
    done
    return 0
  fi
  tips=$(git -C "$top" for-each-ref --format='%(objectname) %(refname:lstrip=2)' refs/heads/) ||
    die "could not list the branches; nothing changed" 2
  git -C "$top" rev-parse -q --verify "refs/remotes/origin/$def^{commit}" >/dev/null ||
    die "origin/$def has not been fetched; nothing changed" 2
  seconds=$(git -C "$top" rev-list --first-parent --merges --parents "refs/remotes/origin/$def" --) ||
    die "could not read the merges on origin/$def; nothing changed" 2
  seconds=$(printf '%s\n' "$seconds" | awk '{ print $3 }')
  # Each worktree's own git record (in the common git directory, which nothing in a worktree
  # can change), by the folder its gitdir file names, absolute or relative to the record.
  c=0
  for r in "$common"/worktrees/*/gitdir; do
    [ -f "$r" ] || continue
    IFS= read -r l <"$r" || [ -n "$l" ] || continue
    case "$l" in /*) ;; *) l=${r%/gitdir}/$l ;; esac
    c=$((c + 1)) rid[c]=${r%/gitdir} rpath[c]=$(wt_phys_any "$(dirname "$l")")
  done

  sw_say() { [ "$mode" = quiet ] || printf '%s\n' "$1"; }
  sw_tip() { # $1 branch: its tip as read above
    local o n
    while read -r o n; do [ "$n" != "$1" ] || { printf '%s' "$o"; return 0; }; done <<<"$tips"
    return 1
  }
  sw_merged() { case "$nl$seconds$nl" in *"$nl$1$nl"*) return 0 ;; esac; return 1; }
  # sw_branch_ok <branch> <tip>: whether the branch may go; else sets reason.
  sw_branch_ok() {
    reason=""
    if [ "$1" = "$def" ]; then reason="the default branch"
    elif ! sw_merged "$2"; then reason="not merged by a merge commit on origin/$def"
    elif git -C "$top" show-ref --verify --quiet "refs/remotes/origin/$1"; then reason="origin/$1 still exists (as last fetched)"
    elif [ -e "$common/mentat-owners/$1" ] || [ -L "$common/mentat-owners/$1" ]; then reason="mentat-git owns it"
    fi
    [ -z "$reason" ]
  }
  # sw_delete <branch> <tip>: deletes the branch at that tip when no worktree has it now.
  sw_delete() {
    local now names n rest l found=no
    if ! now=$(git -C "$top" worktree list --porcelain); then reason="the worktrees could not be read again"; return 1; fi
    if grep -qxF "branch refs/heads/$1" <<<"$now"; then reason="it is checked out in a worktree now"; return 1; fi
    # A rebase or bisect in any worktree detaches its HEAD but still has the branch.
    for n in "$common" "$common"/worktrees/*; do
      for rest in rebase-merge/head-name rebase-apply/head-name BISECT_START; do
        [ -e "$n/$rest" ] || continue
        l=""
        { IFS= read -r l <"$n/$rest"; } 2>/dev/null
        case "$l" in "refs/heads/$1" | "$1" | "") reason="a rebase or bisect in progress has it"; return 1 ;; esac
      done
    done
    if [ "$mode" = list ]; then return 0; fi
    if ! git -C "$top" update-ref -d "refs/heads/$1" "$2" 2>/dev/null; then reason="it moved since it was checked, or git could not delete it"; return 1; fi
    # Its config, when it has any: keys branch.<name>.<key>, the key holding no dot.
    if names=$(git -C "$top" config --name-only --get-regexp '^branch\.' 2>/dev/null); then
      while IFS= read -r n; do
        rest=${n#"branch.$1."}
        if [ "$rest" != "$n" ] && [ "${rest#*.}" = "$rest" ]; then found=yes; fi
      done <<<"$names"
    fi
    if [ "$found" = yes ] && ! git -C "$top" config --remove-section "branch.$1" 2>/dev/null; then
      sw_say "deleted branch $1, but its branch.$1 config could not be removed"
    fi
    return 0
  }
  sw_keep() { kept=$((kept + 1)); sw_say "kept $1: $2"; }

  # The worktrees, the main checkout (the first) aside.
  i=1
  while [ "$i" -lt "${#wp[@]}" ]; do
    i=$((i + 1))
    p=${wp[i]} br=${wb[i]}
    ph=$(wt_phys_any "$p")
    case "$ph" in
      "$wtdir"/?*) ;;
      *)
        if [ -n "$br" ] && tip=$(sw_tip "$br") && sw_merged "$tip"; then sw_keep "branch $br" "checked out at $p, outside .claude/worktrees"; fi
        continue ;;
    esac
    if [ ! -d "$p" ]; then sw_keep "$p" "its folder is gone (git's record of it stays)"; continue; fi
    if [ -z "$br" ]; then sw_keep "$p" "detached"; continue; fi
    rec=""
    j=0
    while [ "$j" -lt "${#rid[@]}" ]; do
      j=$((j + 1))
      [ "${rpath[j]}" != "$ph" ] || { rec=${rid[j]}; break; }
    done
    if [ -z "$rec" ]; then sw_keep "$p" "its git record could not be found"; continue; fi
    if [ -e "$rec/mentat-agent" ] || [ "$(git config --file "$rec/config.worktree" --get core.symlinks 2>/dev/null)" = false ]; then
      sw_keep "$p" "made by mentat-git"; continue
    fi
    if [ "${wlk[i]}" = yes ] || [ -e "$rec/locked" ]; then sw_keep "$p" "locked"; continue; fi
    if ! tip=$(sw_tip "$br"); then sw_keep "$p" "its branch $br could not be read"; continue; fi
    if ! sw_branch_ok "$br" "$tip"; then sw_keep "$p" "$reason"; continue; fi
    if [ "$ph" = "$here" ]; then sw_keep "$p" "the checkout this sweep runs in"; continue; fi
    reason=""
    j=0
    while [ "$j" -lt "${#wp[@]}" ]; do
      j=$((j + 1))
      [ "$j" != "$i" ] || continue
      case "$(wt_phys_any "${wp[j]}")" in "$ph"/*) reason="another worktree is inside it: ${wp[j]}"; break ;; esac
    done
    if [ -n "$reason" ]; then sw_keep "$p" "$reason"; continue; fi
    for r in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG sequencer; do
      if [ -e "$rec/$r" ]; then reason="a rebase, merge, cherry-pick, revert or bisect is in progress"; break; fi
    done
    if [ -n "$reason" ]; then sw_keep "$p" "$reason"; continue; fi
    if ! st=$(git -C "$p" --no-optional-locks ls-files -v 2>/dev/null); then sw_keep "$p" "its index could not be read"; continue; fi
    if LC_ALL=C grep -qE '^([a-z]|S) ' <<<"$st"; then sw_keep "$p" "it has skip-worktree or assume-unchanged entries"; continue; fi
    # Submodules, as git worktree remove sees them: its record has modules, or a gitlink's
    # folder holds a .git.
    [ ! -e "$rec/modules" ] || reason="has submodules"
    while [ -z "$reason" ] && IFS= read -r -d '' l; do
      case "$l" in 160000\ *) [ ! -e "$p/${l#*$'\t'}/.git" ] || reason="has submodules" ;; esac
    done < <(git -C "$p" --no-optional-locks ls-files -s -z 2>/dev/null)
    if [ -n "$reason" ]; then sw_keep "$p" "$reason"; continue; fi
    if ! st=$(git -C "$p" --no-optional-locks status --porcelain --ignored --untracked-files=all -- ':(top,exclude).mentat-stage' 2>/dev/null); then
      sw_keep "$p" "its status could not be read"; continue
    fi
    if [ -n "$st" ]; then
      if grep -qv '^!! ' <<<"$st"; then sw_keep "$p" "uncommitted changes or untracked files"; else sw_keep "$p" "ignored files"; fi
      continue
    fi
    if [ "$lsof_ok" = no ]; then sw_keep "$p" "lsof could not be run, so a process inside cannot be ruled out"; continue; fi
    reason=""
    while IFS= read -r l; do
      case "$l" in "$ph" | "$ph"/*) reason="in use: a process has its working directory inside"; break ;; esac
    done <<<"$cwds"
    if [ -n "$reason" ]; then sw_keep "$p" "$reason"; continue; fi
    if [ "$mode" = list ]; then sw_say "would remove the worktree at $p and its branch $br"; continue; fi
    # Its HEAD and branch read again: still on the branch, at the tip checked.
    l=""
    { IFS= read -r l <"$rec/HEAD"; } 2>/dev/null
    if [ "$l" != "ref: refs/heads/$br" ] || [ "$(git -C "$top" rev-parse -q --verify "refs/heads/$br" 2>/dev/null)" != "$tip" ]; then
      sw_keep "$p" "its HEAD or branch changed since it was checked"; continue
    fi
    if ! err=$(git -C "$top" worktree remove "$p" 2>&1); then sw_keep "$p" "git refused to remove it: ${err//$'\n'/ }"; continue; fi
    removed=$((removed + 1))
    sw_say "removed the worktree at $p"
    if sw_delete "$br" "$tip"; then deleted=$((deleted + 1)); sw_say "deleted branch $br"; else sw_keep "branch $br" "$reason"; fi
  done

  # Branches no worktree has (a record whose folder is gone still has its branch).
  while read -r tip b; do
    [ -n "$b" ] || continue
    grep -qxF "branch refs/heads/$b" <<<"$wl" && continue
    sw_merged "$tip" || continue
    if ! sw_branch_ok "$b" "$tip"; then sw_keep "branch $b" "$reason"; continue; fi
    if ! sw_delete "$b" "$tip"; then sw_keep "branch $b" "$reason"; continue; fi
    if [ "$mode" = list ]; then sw_say "would delete branch $b"; continue; fi
    deleted=$((deleted + 1))
    sw_say "deleted branch $b"
  done <<<"$tips"

  if [ "$mode" = quiet ] && [ $((removed + deleted + kept)) -gt 0 ]; then
    out="worktree sweep: removed $removed merged worktree(s) and deleted $deleted branch(es); kept $kept (mentat worktree sweep --list says why)"
    printf '%s\n' "$out"
  fi
  return 0
}

# mentat worktree cleanup <PR> <branch>: after a merge, removes the worktree on <branch>
# and then the local branch, as "After merge" in skills/build/helpers.md says, with every
# check made before anything changes: the pull request is MERGED with head branch name
# <branch>; when the local branch exists, the pull request's head is its commit; when a
# worktree has the branch, it is not the checkout this runs in, no other worktree is
# nested under it, and git status --porcelain --ignored prints nothing in it. The removal
# is never forced and the remote branch is never touched. 0 done or nothing to remove,
# 1 the first failed check named (or git refused the removal, or the branch delete failed
# after it), 2 the pull request could not be read.
worktree_cleanup() {
  local pr branch top json state head_name head_oid tip list l path="" wt="" here wt_p q st err
  case "${1:-}" in '' | *[!0-9]*) die "usage: mentat worktree cleanup <pull request number> <branch>" 64 ;; esac
  case "${2:-}" in '' | -*) die "usage: mentat worktree cleanup <pull request number> <branch>" 64 ;; esac
  if [ $# -ne 2 ] || ! git check-ref-format "refs/heads/$2"; then die "usage: mentat worktree cleanup <pull request number> <branch>" 64; fi
  pr=$1 branch=$2
  if ! top=$(git rev-parse --show-toplevel 2>/dev/null) || [ -z "$top" ]; then die "not inside a git checkout; nothing changed" 1; fi

  # The pull request: one read. A failed or unusable read is not "not merged".
  if ! json=$(gh_call pr view "$pr" --json state,headRefName,headRefOid 2>/dev/null) ||
    ! state=$(printf '%s' "$json" | jq -er '.state | strings' 2>/dev/null) ||
    ! head_name=$(printf '%s' "$json" | jq -er '.headRefName | strings' 2>/dev/null) ||
    ! head_oid=$(printf '%s' "$json" | jq -er '.headRefOid | strings' 2>/dev/null) ||
    [ -z "$state" ] || [ -z "$head_name" ] || ! wt_hex "$head_oid"; then
    die "could not read pull request #$pr (gh failed or is signed out, or there is no such pull request); nothing changed" 2
  fi
  [ "$state" = MERGED ] || die "pull request #$pr is not merged (its state is $state); nothing changed" 1
  [ "$head_name" = "$branch" ] || die "pull request #$pr's head branch is $head_name, not $branch; nothing changed" 1

  # The local branch, when it exists, is the pull request's head.
  if git -C "$top" show-ref --verify --quiet "refs/heads/$branch"; then
    tip=$(git -C "$top" rev-parse --verify -q "refs/heads/$branch") || die "could not read branch $branch; nothing changed" 1
    [ "$tip" = "$head_oid" ] || die "pull request #$pr's head is $head_oid, but branch $branch is at $tip; nothing changed" 1
  else
    tip=""
  fi

  # The worktree on the branch, if any, from git's list (a path may hold spaces).
  list=$(git -C "$top" worktree list --porcelain) || die "could not list the worktrees; nothing changed" 1
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) path=${l#worktree } ;;
      "branch "*) [ "${l#branch }" != "refs/heads/$branch" ] || wt=$path ;;
    esac
  done <<<"$list"

  if [ -z "$tip" ] && [ -z "$wt" ]; then
    printf 'nothing to remove: branch %s is gone and no worktree has it; pull request #%s merged\n' "$branch" "$pr"
    return 0
  fi

  if [ -n "$wt" ]; then
    wt_p=$(wt_phys "$wt")
    here=$(wt_phys "$top")
    [ "$here" != "$wt_p" ] || die "the worktree at $wt on $branch is the checkout this command runs in; nothing changed" 1
    while IFS= read -r l; do
      case "$l" in "worktree "*) ;; *) continue ;; esac
      q=$(wt_phys "${l#worktree }")
      case "$q" in "$wt_p"/*) die "the worktree at $wt on $branch has another worktree under it: ${l#worktree }; nothing changed" 1 ;; esac
    done <<<"$list"
    st=$(git -C "$wt" status --porcelain --ignored 2>/dev/null) || die "could not read the status of the worktree at $wt on $branch; nothing changed" 1
    [ -z "$st" ] || die "the worktree at $wt on $branch is not clean (git status --porcelain --ignored lists:
$st
); nothing changed" 1
    if ! err=$(git -C "$top" worktree remove "$wt" 2>&1); then
      die "git refused to remove the worktree at $wt: ${err//$'\n'/ }; kept it and branch $branch" 1
    fi
    printf 'removed the worktree at %s\n' "$wt"
  fi
  if ! err=$(git -C "$top" branch -D "$branch" 2>&1); then
    die "could not delete branch $branch: ${err//$'\n'/ }; branch $branch is left" 1
  fi
  printf 'deleted branch %s (the remote branch is left alone)\n' "$branch"
}

# mentat worktree merge <base> [<head>...]: makes the combined commit that the combined test
# in skills/build/helpers.md runs on: the base, then each head merged in the order given,
# with git merge-tree --write-tree and git commit-tree, so no worktree, index, branch or
# other ref changes (only new objects are written). Each head is checked against the base
# alone first: one that conflicts with it is left out as such, even when it would merge onto
# the heads before it; one that then conflicts with those heads is left out as conflicting
# only with them. Prints
# one line per head, "merged <head>" or "left out <head>: conflicts with the base alone"
# or "left out <head>: conflicts only with heads before it", then "combined <commit>",
# the base itself when every head was left out. With no head, the base is checked the same
# way and only "combined <base>" is printed, with no object written. Commits are full hex
# ids. 0 every head merged (or no head given), 1 some left out, 2 a commit cannot be read
# here or git fails (git 2.38 or later is needed; nothing printed on stdout), 64 usage.
worktree_merge() {
  local usage="usage: mentat worktree merge <base commit> [<head commit>...]" a base cur h out tree rc where report="" left=no
  [ $# -ge 1 ] || die "$usage" 64
  for a in "$@"; do wt_hex "$a" || die "$usage" 64; done
  git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository; nothing combined" 2
  for a in "$@"; do
    git cat-file -e "$a^{commit}" 2>/dev/null || die "commit $a cannot be read here; nothing combined" 2
  done
  base=$1 cur=$1
  shift
  for h in "$@"; do
    # Against the base alone first, so a head that conflicts with it is said so even when
    # it would merge onto the heads before it.
    if [ "$cur" != "$base" ]; then
      rc=0
      git merge-tree --write-tree --no-messages "$base" "$h" >/dev/null 2>&1 || rc=$?
      case $rc in
        0) ;;
        1) left=yes; report="${report}left out $h: conflicts with the base alone"$'\n'; continue ;;
        *) die "git merge-tree failed on $h against the base (it needs git 2.38 or later); nothing combined" 2 ;;
      esac
    fi
    rc=0
    out=$(git merge-tree --write-tree --no-messages "$cur" "$h" 2>/dev/null) || rc=$?
    case $rc in
      0)
        tree=${out%%$'\n'*}
        wt_hex "$tree" || die "git merge-tree gave no tree for $h; nothing combined" 2
        if ! cur=$(GIT_AUTHOR_NAME=mentat GIT_AUTHOR_EMAIL=mentat@localhost.invalid \
          GIT_COMMITTER_NAME=mentat GIT_COMMITTER_EMAIL=mentat@localhost.invalid \
          git commit-tree "$tree" -p "$cur" -p "$h" -m "mentat combined test: merge $h" </dev/null) || ! wt_hex "$cur"; then
          die "git commit-tree failed on $h; nothing combined" 2
        fi
        report="${report}merged $h"$'\n'
        ;;
      1)
        left=yes
        where="conflicts only with heads before it"
        [ "$cur" != "$base" ] || where="conflicts with the base alone"
        report="${report}left out $h: $where"$'\n'
        ;;
      *) die "git merge-tree failed on $h (it needs git 2.38 or later); nothing combined" 2 ;;
    esac
  done
  printf '%scombined %s\n' "$report" "$cur"
  [ "$left" = no ] || return 1
}
