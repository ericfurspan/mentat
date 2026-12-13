# shellcheck shell=bash
# mentat-git worktree and combine: worktrees made in the git directory and moved into place.
# Sourced by lib/mentat-git.sh.

# mg_lower: prints standard input in lower case.
mg_lower() { tr '[:upper:]' '[:lower:]'; }

mg_worktree() {
  local home=$1 branch=$2 agent=${3:-} resume=${4:-} repo here name lower refs n oid own line new=no nl=$'\n'
  # The repository is the checkout in the checkouts folder the current folder is, or is in, by its
  # path: no .git file is read to find it, and a repository nested in it is refused.
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo

  case "$branch" in -* | HEAD) mg_die "$branch is not a valid branch name; nothing changed" ;; esac
  mg_git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || mg_die "$branch is not a valid branch name; nothing changed"
  # Branch names compare in any case, as a case-insensitive file system may not tell them apart.
  mg_default "$branch is it"
  lower=$(printf '%s' "$branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$branch is origin's default branch or main or master; nothing changed" ;;
  esac
  oid=$(mg_git rev-parse -q --verify "refs/remotes/origin/$mg_def^{commit}") ||
    mg_die "origin/$mg_def is not a commit; nothing changed"
  refs=$(mg_git for-each-ref --format='%(refname)' refs/heads/) || mg_die "git could not list the branches; nothing changed"
  n=$(printf '%s\n' "$refs" | mg_lower | grep -cFx "refs/heads/$lower")
  # grep reads all its input here (no -q), so printf never fails on a closed pipe.
  # An existing branch is the lock another run holds, unless the caller resumes its own.
  if printf '%s\n' "$refs" | grep -Fx "refs/heads/$branch" >/dev/null; then
    [ "$n" -le 1 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    [ -n "$resume" ] || mg_die "the branch $branch already exists, which is the lock (--resume opens a branch of your own); nothing made" 3
    refs=$(mg_git worktree list --porcelain) || mg_die "git could not list the worktrees; nothing changed"
    ! printf '%s\n' "$refs" | mg_lower | grep -Fx "branch refs/heads/$lower" >/dev/null ||
      mg_die "$branch is checked out in a worktree of $repo already; nothing changed"
    # Its owner, when it has one, alone resumes it; a branch with none resumes for any agent.
    own=$mg_common/$mg_owners/$branch
    if [ -e "$own" ] || [ -L "$own" ]; then
      { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
        mg_die "the owner record of $branch in $mg_common/$mg_owners cannot be read; nothing made"
      [ "$line" = "agent $agent" ] ||
        mg_die "$branch belongs to the agent ${line#agent }; taking it over is the maintainer's step; nothing made"
    fi
  else
    [ "$n" -eq 0 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    [ -z "$resume" ] || mg_die "$branch does not exist, so there is nothing to resume; nothing made"
    new=yes
  fi

  name=${branch//\//-}
  mg_hold "$repo" "$name"
  # A new branch is made only where no branch of that name is (the empty old value), with no
  # upstream, so a branch another command made meanwhile is never taken over or deleted.
  if [ "$new" = yes ]; then
    if ! mg_git update-ref -m "mentat-git worktree: from origin/$mg_def" "refs/heads/$branch" "$oid" "" 2>/dev/null; then
      ! mg_git rev-parse -q --verify "refs/heads/$branch" >/dev/null 2>&1 ||
        mg_die "the branch $branch already exists, which is the lock (another command made it meanwhile); nothing made" 3
      mg_die "git could not make the branch $branch; nothing made"
    fi
    mg_new_ref=refs/heads/$branch mg_new_oid=$oid
    # The agent that made it owns it from now on (with the branch removed again on a failure).
    # An owner file already there is stale, its branch deleted by plain git: replaced, or with
    # no agent removed.
    own=$mg_common/$mg_owners/$branch
    if [ -n "$agent" ]; then
      { mkdir -p -- "${own%/*}" && printf 'agent %s\n' "$agent" >"$own"; } ||
        mg_die "could not record the agent $agent as the owner of $branch; nothing made"
    else
      mg_unown "$branch"
    fi
  fi
  # The agent it is made for, and its branch, which push and merge require.
  mg_put "$repo" "$name" "${agent:+agent $agent${nl}branch refs/heads/$branch}" "$branch"
  printf '%s\n' "$repo/.claude/worktrees/$name"
}

# mg_hold <repository> <folder name>: from the repository's main checkout (the current
# folder), walks down to .claude/worktrees, entering each folder on the way after checking it
# is one (no symlink) and that the folder entered is that same one (device and inode), and
# stays in the deepest that exists (mg_held, relative to the repository; mg_top is the first
# one missing). A sandbox can rename or swap these folders at any time, so from here nothing
# is reached through their paths: git makes the worktree inside the git directory, which no
# sandbox can write, and one rename relative to the folder held here puts it in place
# (mg_put). Each step is told by how deep the walk is, never by its name, which the folder
# name may equal (a branch named worktrees). Refuses a folder of that name already there.
mg_held="" mg_top=""
mg_hold() {
  local repo=$1 name=$2 p id
  mg_held="" mg_top=""
  for p in .claude worktrees "$name"; do
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then mg_top=$p; break; fi
    [ "$mg_held" != /.claude/worktrees ] || mg_die "$repo/.claude/worktrees/$name already exists; nothing changed"
    id=$(stat -f '%d %i %HT' -- "$p" 2>/dev/null) && [ "${id#* * }" = Directory ] ||
      mg_die "$repo/.claude/worktrees: $p is a symlink or not a folder; nothing changed"
    cd -P -- "$p" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ] ||
      mg_die "$repo/.claude/worktrees: $p changed while it was checked; nothing changed"
    mg_held=$mg_held/$p
  done
  [ "$(pwd -P)" = "$repo$mg_held" ] || mg_die "$repo$mg_held changed while it was checked; nothing changed"

  # The worktree is made at the same place under the temporary folder, so git's record of it
  # is named after it; mg_new_src is the folder the rename moves.
  mg_new_tmpwt=$mg_tmp/w/.claude/worktrees/$name
  mkdir -p -- "$mg_tmp/w/.claude/worktrees" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  case "$mg_held" in
    '') mg_new_src=$mg_tmp/w/.claude ;;
    /.claude) mg_new_src=$mg_tmp/w/.claude/worktrees ;;
    *) mg_new_src=$mg_new_tmpwt ;;
  esac
  # git makes the records folder when there is none; removed again only while empty.
  [ -e "$mg_common/worktrees" ] || [ -L "$mg_common/worktrees" ] || mg_new_records=yes
}

# mg_put <repository> <folder name> <agent record> <commit or branch> [--detach]: after
# mg_hold, makes the worktree on the branch (or detached at the commit) in the temporary
# folder and puts it in place at <repository>/.claude/worktrees/<folder name>, with the agent
# record, when not empty, in its own record folder. Unmade on any failure (mg_cleanup).
mg_put() {
  local repo=$1 name=$2 record=$3 rev=$4 rec line id where=$1/.claude/worktrees/$2
  # git's own output and the hooks' go to standard error; standard output is the caller's. A
  # committed symlink is checked out as a plain file holding its target (core.symlinks
  # false), so nothing outside the sandbox that reads the worktree follows one out of it.
  mg_git -c core.symlinks=false worktree add -q ${5:+"$5"} -- "$mg_new_tmpwt" "$rev" >&2 ||
    mg_die "git could not make the worktree $where; nothing made"
  mg_record_of "$mg_new_tmpwt"
  [ -n "$mg_new_id" ] || mg_die "git made no record of the worktree $where; nothing made"

  # The record and the worktree's .git file name where the worktree will be, written while
  # both are inside the git directory: relative, as git wrote them, else absolute.
  rec=$mg_common/worktrees/$mg_new_id
  line=$(mg_first_line "$rec/gitdir") || line=""
  case "$line" in
    /*) printf '%s\n' "$where/.git" >"$rec/gitdir" &&
          printf 'gitdir: %s\n' "$rec" >"$mg_new_tmpwt/.git" ;;
    *) printf '../../../.claude/worktrees/%s/.git\n' "$name" >"$rec/gitdir" &&
         printf 'gitdir: ../../../.git/worktrees/%s\n' "$mg_new_id" >"$mg_new_tmpwt/.git" ;;
  esac || mg_die "could not record where the worktree $where goes; nothing made"
  # The worktree keeps core.symlinks false in its own config, in its record folder, so git
  # there sees those plain files as the symlinks committed and a commit keeps them so.
  git config --file "$rec/config.worktree" core.symlinks false ||
    mg_die "could not set core.symlinks for the worktree $where; nothing made"
  # The agent record goes with the worktree's own record (mg_unmake, git worktree remove).
  if [ -n "$record" ]; then
    printf '%s\n' "$record" >"$rec/$mg_agent_file" ||
      mg_die "could not record the agent for the worktree $where; nothing made"
  fi
  # git reads a worktree's own config only with extensions.worktreeConfig in the repository's,
  # set before the worktree is in place, so a failure here unmakes it.
  if ! mg_config "$mg_common/config" extensions.worktreeconfig --type=bool || [ "$mg_val" != true ]; then
    git config --file "$mg_common/config" extensions.worktreeConfig true ||
      mg_die "could not set extensions.worktreeConfig in $mg_common/config for the worktree $where; nothing made"
  fi

  # The rename: mv into the held folder (.) moves the source to ./<its name> with one
  # rename(2), which follows no symlink there and fails where anything but an empty folder
  # is. Done when the source is gone from the temporary folder; then the folder held must
  # still be the one checked, and the moved folder the one git made, or it is moved back.
  id=$(stat -f '%d %i' -- "$mg_new_src") || mg_die "could not read $mg_new_src; nothing made"
  mg_new_moving=yes
  mv -f -- "$mg_new_src" . 2>/dev/null
  { [ ! -e "$mg_new_src" ] && [ ! -L "$mg_new_src" ]; } ||
    mg_die "could not put the worktree in place at $where (something was made on the way meanwhile); nothing made"
  if [ "$(pwd -P)" != "$repo$mg_held" ] || [ "$(stat -f '%d %i' -- "$mg_top" 2>/dev/null)" != "$id" ]; then
    mv -f -- "$mg_top" "${mg_new_src%/*}" 2>/dev/null
    mg_die "$repo$mg_held changed while the worktree was made; nothing made"
  fi
  mg_new_src="" mg_new_ref="" mg_new_oid=""
  mg_cleanup
}

# mg_keep_objects: moves the loose objects the quarantine holds into the repository's objects,
# leaving any it has already.
mg_keep_objects() {
  local f d
  for f in "$mg_tmp/objects"/[0-9a-f][0-9a-f]/*; do
    [ -f "$f" ] || continue
    d=${f%/*}
    d=$mg_common/objects/${d##*/}
    { [ -d "$d" ] || mkdir -- "$d"; } && { [ -e "$d/${f##*/}" ] || mv -- "$f" "$d/"; } || return 1
  done
}

# mg_combine <account home> <agent> <base> [<head>...]: makes a worktree for the combined test,
# in the repository's .claude/worktrees folder, detached at the base the caller pinned (a
# commit origin's default branch as last fetched contains) with each head merged in order,
# from git objects alone (merge-tree and commit-tree, git's work tree an empty folder of the
# run's own), as mentat worktree merge makes the combined commit: a head that conflicts is left
# out, said to conflict with the base alone or only with the heads before it. No branch moves,
# and nothing is pushed.
mg_combine() {
  local home=$1 agent=$2 base=$3 here repo cur h report="" name
  shift 3
  mg_nothing="nothing made"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing made"
  for h in "$base" "$@"; do
    mg_oid "$h" || mg_die "the base and each head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing made"
  done
  # The repository, found as worktree finds it.
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_default "the base is on it"
  for h in "$base" "$@"; do
    [ "$(mg_git cat-file -t "$h" 2>/dev/null)" = commit ] || mg_die "$h is not a commit in $repo; nothing made"
  done
  mg_git merge-base --is-ancestor "$base" "refs/remotes/origin/$mg_def" 2>/dev/null ||
    mg_die "$base is not on origin/$mg_def as last fetched; nothing made"

  # Its folder is named after the temporary folder's random suffix, so each run makes a new
  # one; the way to it is checked first, so a refusal there leaves no object behind either.
  name=combined-${mg_tmp##*.}
  mg_hold "$repo" "$name"

  # The merges, in a quarantine until the worktree is made. Each head is checked against the
  # base alone first, so one that conflicts with it is said so even when it would merge onto
  # the heads before it.
  mkdir -- "$mg_tmp/e" || mg_die "could not make a folder in $mg_tmp; nothing made"
  mg_quarantine
  mg_args=(-C "$mg_tmp/e")
  cur=$base
  for h in "$@"; do
    if [ "$cur" != "$base" ] && ! GIT_WORK_TREE=$mg_tmp/e GIT_INDEX_FILE=$mg_tmp/e.index mg_merge_tree "$base" "$h"; then
      report="${report}left out $h: conflicts with the base alone in $mg_paths"$'\n'
      continue
    fi
    if ! GIT_WORK_TREE=$mg_tmp/e GIT_INDEX_FILE=$mg_tmp/e.index mg_merge_tree "$cur" "$h"; then
      if [ "$cur" = "$base" ]; then
        report="${report}left out $h: conflicts with the base alone in $mg_paths"$'\n'
      else
        report="${report}left out $h: conflicts only with heads before it in $mg_paths"$'\n'
      fi
      continue
    fi
    { cur=$(GIT_AUTHOR_NAME=mentat GIT_AUTHOR_EMAIL=mentat@localhost.invalid GIT_COMMITTER_NAME=mentat \
      GIT_COMMITTER_EMAIL=mentat@localhost.invalid mg_git commit-tree "$mg_tree" -p "$cur" -p "$h" \
      -m "mentat combined test: merge $h" </dev/null) && mg_oid "$cur"; } ||
      mg_die "git could not make the combined commit for $h; nothing made"
    report="${report}merged $h"$'\n'
  done
  mg_args=()
  mg_unquarantine
  mg_keep_objects || mg_die "could not move the combined commit's objects into $mg_common/objects; nothing made"

  mg_put "$repo" "$name" "agent $agent"$'\n'"detached $cur" "$cur" --detach
  printf 'base %s\n%scombined %s\nworktree %s\n' "$base" "$report" "$cur" "$repo/.claude/worktrees/$name"
}
