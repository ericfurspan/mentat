# shellcheck shell=bash
# mentat-git remove and cleanup. Sourced by lib/mentat-git.sh.

# --- remove and cleanup ---
# A worktree is removed the way worktree puts one in place, in reverse: from the worktrees
# folder held (mg_enter), one rename moves its folder into a folder of the run's own in the git
# directory, which no sandbox can write, and only there is its status read and its files
# removed, so nothing a sandbox swaps or links meanwhile is followed out of the repository.

# mg_held_rm: that folder, which mg_cleanup removes only while empty; mg_wt_name: the worktree's
# folder name in it.
mg_held_rm="" mg_wt_name=""

# mg_enter <folder>: enters the folder, named in the current folder, after checking it is one (no
# symlink) and that the folder entered is that same one (device and inode), as mg_hold does.
mg_enter() {
  local id
  id=$(stat -f '%d %i %HT' -- "$1" 2>/dev/null) && [ "${id#* * }" = Directory ] &&
    cd -P -- "$1" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ]
}

# mg_put_back <why>: moves what mg_remove moved into mg_held_rm back to its name in the worktrees
# folder held (the current folder), with one rename that follows no symlink and fails where
# anything but an empty folder is, then refuses with why. What cannot go back is left where it
# is held, and named.
mg_put_back() {
  local p=$mg_held_rm/$mg_wt_name
  if [ -e "$p" ] || [ -L "$p" ]; then
    mv -f -- "$p" . 2>/dev/null
    if [ -e "$p" ] || [ -L "$p" ]; then
      mg_held_rm=""
      mg_die "$1, and something took its name meanwhile, so it could not be put back: it is in $p"
    fi
  fi
  mg_die "$1; $mg_nothing"
}

# mg_populated <path in the index>: whether the held worktree has anything at the path but an
# empty folder, walking its folders from the root by lookups that follow no symlink, so names
# match as the volume matches them; a folder missing on the way is nothing there.
mg_populated() {
  local rest=$1 p=$mg_held_rm/$mg_wt_name c e
  while :; do
    c=${rest%%/*}
    case "$c" in '' | . | ..) return 0 ;; esac
    p=$p/$c
    [ -e "$p" ] || [ -h "$p" ] || return 1
    { [ -d "$p" ] && [ ! -h "$p" ]; } || return 0
    [ "$c" != "$rest" ] || break
    rest=${rest#*/}
  done
  for e in "$p"/* "$p"/.[!.]* "$p"/..?*; do
    if [ -e "$e" ] || [ -h "$e" ]; then return 0; fi
  done
  return 1
}

# mg_remove <account home> <worktree> <agent> [--ignored]: removes a worktree the gate made for
# the agent (its own record names the agent, and its branch or, for combine's, the commit it is
# detached at), never forcing: one a host has locked (git worktree lock) or whose status lists
# anything but its .mentat-stage folder (with --ignored, ignored files too) is kept. Its record
# goes with it; its branch, and the branch's owner, stay. Refusals end with mg_nothing.
mg_remove() {
  local home=$1 agent=$3 ignored=${4:-} id repo st line bad
  mg_target "$home" "$2"
  id=$(stat -f '%d %i' . 2>/dev/null) || mg_die "could not read $mg_wt; $mg_nothing"
  [ -n "$mg_tmp" ] || mg_env
  export GIT_DIR=$mg_gitdir GIT_WORK_TREE=.
  mg_check_repo
  mg_agent_tie "$agent" detached
  if [ -e "$mg_gitdir/locked" ]; then
    line=$(mg_first_line "$mg_gitdir/locked") || line=""
    mg_die "$mg_wt is locked (git worktree lock${line:+: $line}), as a host locks the worktree its agent runs in; kept it; $mg_nothing"
  fi

  repo=${mg_common%/.git} mg_wt_name=${mg_wt##*/}
  { cd -P -- "$repo" 2>/dev/null && [ "$(pwd -P)" = "$repo" ] && mg_enter .claude && mg_enter worktrees &&
    [ "$(pwd -P)" = "$repo/.claude/worktrees" ]; } ||
    mg_die "$repo/.claude/worktrees: a folder on the way is a symlink or not a folder, or changed while it was checked; $mg_nothing"
  [ "$(stat -f '%d %i %HT' -- "$mg_wt_name" 2>/dev/null)" = "$id Directory" ] ||
    mg_die "$mg_wt changed while it was checked; $mg_nothing"
  mg_held_rm=$(mktemp -d "$mg_common/mentat-remove.XXXXXX") || { mg_held_rm=""; mg_die "could not make a folder in $mg_common; $mg_nothing"; }
  # From the move on, an interrupt waits, so the worktree is left held only by a failure that
  # names it.
  trap '' INT TERM HUP
  mv -f -- "$mg_wt_name" "$mg_held_rm/" 2>/dev/null
  [ "$(stat -f '%d %i %HT' -- "$mg_held_rm/$mg_wt_name" 2>/dev/null)" = "$id Directory" ] ||
    mg_put_back "$mg_wt changed while it was checked"

  # Before git reads anything there: git opens each folder's .gitignore, .gitattributes and
  # .gitmodules following symlinks, and reads a .git it meets below the root, by names the volume
  # matches as it matches them (in any case, or with a long s for s, on macOS's default volume).
  # So each folder, found by a walk that follows no symlink (find -P, which opens no file), is
  # asked for those names through the volume's own lookups, and any there is refused unless it is
  # a regular file of its own; any .git below the root is refused.
  # shellcheck disable=SC2016 # The lookup loop's own code, which its shell expands.
  (cd -P -- "$mg_held_rm/$mg_wt_name" 2>/dev/null && find -P . -type d -exec /bin/sh -c '
    for d; do
      for n in .gitignore .gitattributes .gitmodules .git; do
        [ "$d/$n" != ./.git ] || continue
        if [ -e "$d/$n" ] || [ -h "$d/$n" ]; then printf "%s\0" "$d/$n"; fi
      done
    done' sh {} + 2>/dev/null) >"$mg_tmp/found" || mg_put_back "could not list the folders of $mg_wt"
  while IFS= read -r -d '' bad; do
    case "$bad" in */.git) ;; *)
      [ "$(stat -f '%HT %l' -- "$mg_held_rm/$mg_wt_name/$bad" 2>/dev/null)" != "Regular File 1" ] || continue ;;
    esac
    mg_put_back "$mg_wt holds $bad, which mentat-git does not let git read (an ignore, attributes or .gitmodules file that is not a regular file of its own, or a .git below its root, in any spelling the volume matches); kept it"
  done <"$mg_tmp/found"
  # Submodules are not entered, as git would run in a folder whose .git the sandbox wrote, so the
  # folder at each tracked submodule path, its paths read from the index NUL-delimited, must be
  # empty or missing.
  mg_git ls-files -s -z >"$mg_tmp/index-entries" 2>/dev/null || mg_put_back "git could not list the submodules of $mg_wt"
  while IFS= read -r -d '' line; do
    case "$line" in "160000 "*) ;; *) continue ;; esac
    ! mg_populated "${line#*$'\t'}" ||
      mg_put_back "$mg_wt has files in the submodule folder ${line#*$'\t'}, or something else at its path, which git status does not show; kept it"
  done <"$mg_tmp/index-entries"
  # Every untracked file shown, whatever the repository's config says, and no ignore or
  # attributes file read from a path the config names.
  st=$(cd -P -- "$mg_held_rm/$mg_wt_name" 2>/dev/null &&
    mg_git -c core.excludesFile=/dev/null -c core.attributesFile=/dev/null --no-optional-locks status --porcelain \
      --untracked-files=all --ignore-submodules=all ${ignored:+--ignored} -- . ':(top,exclude).mentat-stage' \
      2>"$mg_tmp/status-errors") || {
    cat -- "$mg_tmp/status-errors" >&2
    mg_put_back "git could not read the status of $mg_wt (git's error above)"
  }
  [ -z "$st" ] || mg_put_back "$mg_wt is not clean (git status${ignored:+ $ignored} lists:"$'\n'"$st"$'\n'"); kept it"
  rm -rf -- "$mg_held_rm" 2>/dev/null ||
    mg_die "could not remove all of the files of $mg_wt: what is left is in $mg_held_rm, and its record $mg_gitdir is kept"
  mg_held_rm=""
  rm -rf -- "$mg_gitdir" || mg_die "removed the files of $mg_wt, but not its record $mg_gitdir"
  rmdir -- "$mg_common/worktrees" 2>/dev/null
}

# mg_remove_cmd <account home> <worktree> <agent>: mentat-git remove.
mg_remove_cmd() {
  mg_nothing="nothing removed"
  mg_remove "$1" "$2" "$3"
  mg_cleanup
  printf 'mentat-git: removed the worktree %s%s\n' "$mg_wt" "${mg_branch:+, keeping its branch $mg_branch}"
}

# mg_read_helpers <agent>: writes the token helpers cleanup gives Mentat's GitHub transport. The
# read helper (mg_helper) prints curl's Authorization header with the read-only token in the
# agent's Keychain item, which it reads at each request with no HOME, as fetch's credential
# helper reads it, so the token is in no file, argument or environment variable; the publish
# helper refuses, so nothing is written.
mg_read_helpers() {
  mg_helper=$mg_tmp/read-token-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf '[ "$1" = header ] || exit 1\n'
    printf 'token=$(unset HOME; security find-generic-password -s %s -a %s -w 2>/dev/null) || exit 1\n' \
      "$(mg_sq "$mg_keychain_service")" "$(mg_sq "$1")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 1 ;; esac\n'
    printf 'printf '"'"'Authorization: Bearer %%s\\n'"'"' "$token"\n'
  } >"$mg_helper" || mg_die "could not write the token helpers in $mg_tmp; nothing changed"
  printf '#!/bin/sh\nexit 1\n' >"$mg_tmp/no-writes" || mg_die "could not write the token helpers in $mg_tmp; nothing changed"
  chmod 700 "$mg_helper" "$mg_tmp/no-writes" || mg_die "could not make the token helpers in $mg_tmp runnable; nothing changed"
}

# mg_after_merge <account home> <pull request> <branch> <agent>: mentat-git cleanup, which does
# what mentat worktree cleanup does, with every check made before anything changes.
mg_after_merge() {
  local home=$1 n=$2 branch=$3 agent=$4 here repo lower own line json state head_name head_oid tip list l path="" wt=""
  mg_nothing="nothing changed"
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || mg_die "$mg_usage" 64
  mg_default "$branch is it"
  lower=$(printf '%s' "$branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$branch is origin's default branch or main or master; nothing changed" ;;
  esac
  mg_origin
  # The branch's owner, when it has one, alone cleans it up.
  own=$mg_common/$mg_owners/$branch
  if [ -e "$own" ] || [ -L "$own" ]; then
    { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
      mg_die "the owner record of $branch in $mg_common/$mg_owners cannot be read; nothing changed"
    [ "$line" = "agent $agent" ] || mg_die "$branch belongs to the agent ${line#agent }, whose cleanup it is; nothing changed"
  fi
  for l in curl security; do
    command -v "$l" >/dev/null 2>&1 || mg_die "$l is not on mentat-git's fixed PATH ($PATH); nothing changed"
  done

  # The pull request: one read, through the transport with the read-only token. A failed or
  # unusable read is not "not merged".
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_read_helpers "$agent"
  github_use_tokens "$mg_helper" "$mg_tmp/no-writes" "$home" ||
    mg_die "could not select the read-only token for Mentat's GitHub transport; nothing changed"
  if ! json=$(gh_call pr view "$n" -R "$mg_slug" --json state,headRefName,headRefOid) ||
    ! state=$(printf '%s' "$json" | jq -er '.state | strings' 2>/dev/null) ||
    ! head_name=$(printf '%s' "$json" | jq -er '.headRefName | strings' 2>/dev/null) ||
    ! head_oid=$(printf '%s' "$json" | jq -er '.headRefOid | strings' 2>/dev/null) || ! mg_oid "$head_oid"; then
    mg_die "could not read pull request #$n of $mg_slug with the read-only token in $mg_item (the line above says why: a 401 is a token rejected or expired, a failed request may be a missing item), or there is no such pull request; nothing changed" 2
  fi
  [ "$state" = MERGED ] || mg_die "pull request #$n is not merged (its state is $state); nothing changed"
  [ "$head_name" = "$branch" ] || mg_die "pull request #$n's head branch is $head_name, not $branch; nothing changed"
  # The local branch, when it exists, is the pull request's head.
  tip=$(mg_git rev-parse -q --verify "refs/heads/$branch^{commit}" 2>/dev/null) || tip=""
  [ -z "$tip" ] || [ "$tip" = "$head_oid" ] ||
    mg_die "pull request #$n's head is $head_oid, but branch $branch is at $tip; nothing changed"

  # The worktree on the branch, if any, from git's list.
  list=$(mg_git worktree list --porcelain) || mg_die "git could not list the worktrees; nothing changed"
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) path=${l#worktree } ;;
      "branch "*) [ "${l#branch }" != "refs/heads/$branch" ] || wt=$path ;;
    esac
  done <<<"$list"
  [ "$wt" != "$repo" ] || mg_die "the main checkout $repo is on $branch; nothing changed"
  if [ -z "$tip" ] && [ -z "$wt" ]; then
    mg_unown "$branch"
    mg_cleanup
    printf 'mentat-git: nothing to remove: branch %s is gone and no worktree has it; pull request #%s merged\n' "$branch" "$n"
    return 0
  fi
  if [ -n "$wt" ]; then
    mg_remove "$home" "$wt" "$agent" --ignored
    printf 'mentat-git: removed the worktree %s\n' "$mg_wt"
    export GIT_DIR=$mg_common
  fi
  # Only from the commit checked: an empty old value would delete it unchecked.
  if [ -n "$tip" ]; then
    mg_git update-ref -m "mentat-git cleanup: pull request #$n merged" -d "refs/heads/$branch" "$tip" 2>"$mg_tmp/delete-errors" || {
      cat -- "$mg_tmp/delete-errors" >&2
      mg_die "could not delete branch $branch (git's error above); branch $branch is left"
    }
  fi
  mg_unown "$branch"
  mg_cleanup
  printf 'mentat-git: deleted branch %s (the remote branch is left alone)\n' "$branch"
}
