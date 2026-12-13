# shellcheck shell=bash
# mentat-git commit and merge: commits made from git objects alone, on a staged tree or a
# merge. Sourced by lib/mentat-git.sh.

# mg_stage_copy: copies the staged pack to $mg_tmp/stage.pack, reaching it only through the
# worktree folder mg_target entered (the current folder), and leaves the current folder in
# the stage folder. It enters the stage folder as mg_worktree enters folders: after checking
# it is one (no symlink), and that the folder entered is that same one (device and inode).
# The pack must be a regular file with one link, checked on its name before it is opened (so
# a FIFO, whose opening waits for a writer, is never opened), then read only through one
# opened descriptor whose device, inode, type and link count (fstat, through stat with no
# file argument) are those of the name, as mg_dotgit_line reads .git. It copies at most
# mg_pack_max bytes, plus one to tell a larger pack, which it refuses.
mg_stage_copy() {
  local where=$mg_wt/$mg_stage id named opened size rc=1
  local bad="$where/$mg_stage_pack is not a regular file of its own (missing, a symlink, a hard link, another kind of file, or swapped while it was read); nothing changed"
  id=$(stat -f '%d %i %HT' -- "$mg_stage" 2>/dev/null) && [ "${id#* * }" = Directory ] ||
    mg_die "$where is missing, a symlink or not a folder (stage the tree into it inside the sandbox first); nothing changed"
  cd -P -- "$mg_stage" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ] ||
    mg_die "$where changed while it was checked; nothing changed"
  named=$(stat -f '%d %i %HT %l' -- "$mg_stage_pack" 2>/dev/null) || mg_die "$bad"
  case "$named" in *' Regular File 1') ;; *) mg_die "$bad" ;; esac
  # shellcheck disable=SC2094 # The pack is only read: through the descriptor, and stat on its name.
  {
    opened=$(stat -f '%d %i %HT %l' <&3) && [ "$opened" = "$named" ] &&
      [ "$(stat -f '%d %i %HT %l' -- "$mg_stage_pack")" = "$named" ] && rc=2 &&
      head -c $((mg_pack_max + 1)) <&3 >"$mg_tmp/stage.pack" && rc=0
  } 2>/dev/null 3<"$mg_stage_pack"
  case "$rc" in
    0) ;;
    2) mg_die "could not copy $where/$mg_stage_pack; nothing changed" ;;
    *) mg_die "$bad" ;;
  esac
  size=$(wc -c <"$mg_tmp/stage.pack") || mg_die "could not read the copy of $where/$mg_stage_pack; nothing changed"
  [ "$size" -le "$mg_pack_max" ] ||
    mg_die "$where/$mg_stage_pack is larger than $mg_pack_max bytes; nothing changed"
}

# mg_alternate <folder>: prints the folder as an entry of GIT_ALTERNATE_OBJECT_DIRECTORIES,
# quoted as git unquotes one, so a : or " in its path is part of it.
mg_alternate() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
}

# mg_check_tree <tree>: refuses unless the object is a tree, and a tree with no gitlink (a
# submodule) anywhere in it and no .gitmodules at its root, in any case, as a file system
# may not tell cases apart. Reads objects only, never a work tree.
mg_check_tree() {
  [ "$(mg_git cat-file -t "$1" 2>/dev/null)" = tree ] ||
    mg_die "$1 is not a tree in the staged pack or the repository; nothing changed"
  # Each entry starts a line once its ending NUL is a newline; a name holding a newline can
  # only add a line, and so a refusal.
  { mg_git ls-tree -r -z "$1" >"$mg_tmp/entries" && tr '\0' '\n' <"$mg_tmp/entries" >"$mg_tmp/lines"; } ||
    mg_die "git could not list the staged tree; nothing changed"
  ! grep -q '^160000 ' "$mg_tmp/lines" ||
    mg_die "the staged tree has a submodule (a gitlink), which mentat-git refuses; nothing changed"
  { mg_git ls-tree -z --name-only "$1" >"$mg_tmp/entries" && tr '\0' '\n' <"$mg_tmp/entries" | mg_lower >"$mg_tmp/lines"; } ||
    mg_die "git could not list the staged tree; nothing changed"
  ! grep -qx '\.gitmodules' "$mg_tmp/lines" ||
    mg_die "the staged tree has a .gitmodules file at its root (submodules), which mentat-git refuses; nothing changed"
}

# mg_index <commit or tree> <index file>: writes the index file from the commit or tree
# alone: no work tree is read, so it holds no file-stat data.
mg_index() {
  rm -f -- "$2" && GIT_INDEX_FILE=$2 mg_git read-tree "$1"
}

# mg_default <what cannot be told>: sets mg_def to origin's default branch as last
# recorded. With no record (no origin, or an origin/HEAD missing or naming no branch origin
# has) no branch can be told from it, so it refuses.
mg_def=""
mg_default() {
  local def
  def=$(mg_git symbolic-ref -q refs/remotes/origin/HEAD) && mg_git rev-parse -q --verify "$def" >/dev/null || def=""
  case "$def" in refs/remotes/origin/?*) mg_def=${def#refs/remotes/origin/} ;; *)
    mg_die "origin's default branch is not recorded (refs/remotes/origin/HEAD is missing or names no branch), so mentat-git cannot tell whether $1; run git remote set-head origin --auto in ${mg_common%/.git} to record it; nothing changed" ;;
  esac
}

# mg_commit <account home> <worktree> <tree> <base>: commits the tree the agent staged inside
# its sandbox on the base (docs/adr/0022-mentat-git-commit-takes-a-staged-tree.md). It
# never reads the worktree's files: only its .git file (mg_target) and the staged pack
# (mg_stage_copy). Git's work tree is an empty folder of its own, and the pack's objects
# stay in a quarantine in the temporary folder until every check has passed.
mg_commit() {
  local home=$1 wt=$2 tree=$3 base=$4 msg size branch cur line pack q f new subject merge=""
  local parents=()
  { mg_oid "$tree" && mg_oid "$base"; } ||
    mg_die "the tree and the base must each be a full object id (40 or 64 lowercase hexadecimal digits); nothing changed"
  mg_target "$home" "$wt"
  mg_env
  # Git never sees the worktree: its work tree is an empty folder of this run's own, where
  # every git command here starts (-C) and the hook runs.
  mkdir -- "$mg_tmp/wt" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_WORK_TREE=$mg_tmp/wt
  mg_check_repo
  [ -f "$mg_hooks/pre-commit" ] && [ -x "$mg_hooks/pre-commit" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
    mg_die "Mentat's git hooks are missing from $mg_hooks; nothing changed"

  mg_identity "$home"

  branch=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; nothing changed"
  branch=${branch#refs/heads/}
  mg_default "$mg_wt is on it"
  case "$branch" in main | master | "$mg_def") mg_die "$mg_wt is on the default branch $branch; nothing changed" ;; esac
  # The tree was staged from the base: a branch that has moved since is refused before the
  # pack is read.
  cur=$(mg_git rev-parse -q --verify "refs/heads/$branch^{commit}" 2>/dev/null) || cur=""
  [ "$cur" = "$base" ] ||
    mg_die "$branch is at ${cur:-no commit}, not the base $base (stage the tree again from where the branch is now); nothing changed"

  msg=$mg_tmp/message
  head -c $((mg_message_max + 1)) >"$msg" || mg_die "could not read the commit message from standard input; nothing changed"
  size=$(wc -c <"$msg") || mg_die "could not read the commit message; nothing changed"
  [ "$size" -le "$mg_message_max" ] || mg_die "the commit message is longer than $mg_message_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$msg" || mg_die "the commit message on standard input is missing or blank; nothing changed"
  # Cleaned up as git commit -F cleans it up.
  mg_git stripspace <"$msg" >"$mg_tmp/clean" || mg_die "git could not clean up the commit message; nothing changed"

  mg_stage_copy
  cd -- "$mg_tmp/wt" || mg_die "could not enter $mg_tmp/wt; nothing changed"

  # The pack is checked as a git server checks a push: indexed with --strict (every object
  # well formed, and every object an object in it needs present) into a quarantine, with the
  # repository's objects as alternates, so nothing reaches the repository until it is moved.
  q=$mg_tmp/objects
  mkdir -p -- "$q/pack" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_OBJECT_DIRECTORY=$q GIT_ALTERNATE_OBJECT_DIRECTORIES
  GIT_ALTERNATE_OBJECT_DIRECTORIES=$(mg_alternate "$mg_common/objects")
  line=$(mg_git index-pack --strict --stdin <"$mg_tmp/stage.pack") ||
    mg_die "the staged pack is malformed, or lacks an object the objects in it need (git's error above); nothing changed"
  pack=${line#pack$'\t'}
  { [ "$line" = "pack"$'\t'"$pack" ] && mg_oid "$pack"; } || mg_die "git indexed the staged pack, but did not name it; nothing changed"
  mg_check_tree "$tree"

  # A tree that is the base's is nothing to commit: the pack is thrown away, and the
  # worktree's index written from the branch's commit.
  if [ "$(mg_git rev-parse -q --verify "$base^{tree}" 2>/dev/null)" = "$tree" ]; then
    { mg_index "$base" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
      mg_die "nothing to commit, but the worktree's index could not be written from the branch's commit"
    mg_cleanup
    printf 'mentat-git: nothing to commit in %s\n' "$mg_wt"
    return 0
  fi

  # A merge in progress adds each commit MERGE_HEAD names, as git commit does.
  parents=(-p "$base")
  if [ -f "$mg_gitdir/MERGE_HEAD" ]; then
    merge=yes
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      mg_oid "$line" && [ "$(mg_git cat-file -t "$line" 2>/dev/null)" = commit ] ||
        mg_die "MERGE_HEAD in $mg_gitdir names something that is not a commit; nothing changed"
      parents+=(-p "$line")
    done <"$mg_gitdir/MERGE_HEAD"
  fi

  # Mentat's pre-commit hook, run directly on an index read from the tree, with git's
  # options as mg_git sets them and the quarantine's objects in reach.
  mg_index "$tree" "$mg_tmp/index" || mg_die "git could not read the staged tree into an index; nothing changed"
  mg_scan "$mg_tmp/index" || mg_die "the commit was refused; nothing committed, and the index and branch are as they were"

  # The pack goes into the repository's objects (its index last, so git never sees a pack
  # without one); the commit is then written there.
  for f in pack rev idx; do
    [ -e "$q/pack/pack-$pack.$f" ] || [ "$f" = rev ] ||
      mg_die "git indexed the staged pack, but its .$f file is missing; nothing changed"
    [ -e "$q/pack/pack-$pack.$f" ] && [ ! -e "$mg_common/objects/pack/pack-$pack.$f" ] || continue
    mv -- "$q/pack/pack-$pack.$f" "$mg_common/objects/pack/" ||
      mg_die "could not move the staged pack into the repository's objects; nothing committed, and the index and branch are as they were"
  done
  unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
  { new=$(mg_git commit-tree "$tree" "${parents[@]}" -F "$mg_tmp/clean") && mg_oid "$new"; } ||
    mg_die "git could not make the commit; nothing committed, and the index and branch are as they were"
  IFS= read -r subject <"$mg_tmp/clean" || :
  # From moving the branch to writing the index, an interrupt waits, so the index is not left
  # behind the branch but by a failure, which says so.
  trap '' INT TERM HUP
  mg_git update-ref -m "commit${merge:+ (merge)}: $subject" "refs/heads/$branch" "$new" "$base" ||
    mg_die "$branch could not be moved from $base (another command moved it meanwhile); nothing committed, and the index is as it was"
  [ -z "$merge" ] || rm -f -- "$mg_gitdir/MERGE_HEAD" "$mg_gitdir/MERGE_MSG" "$mg_gitdir/MERGE_MODE" "$mg_gitdir/AUTO_MERGE" ||
    printf 'mentat-git: committed, but the merge state files could not all be removed from %s\n' "$mg_gitdir" >&2
  { mg_index "$new" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
    mg_die "committed ${new:0:7} on $branch, but the worktree's index could not be written from it (run git reset in $mg_wt)"
  mg_cleanup
  printf 'mentat-git: committed %s on %s: %s\n' "${new:0:7}" "$branch" "$subject"
}

# mg_identity <account home>: sets mg_args to git's folder, the run's own empty work tree
# $mg_tmp/wt, and the commit identity: the repository's, else the user's own, both read as data.
mg_identity() {
  local name="" email=""
  if mg_setting "$1" user.name; then name=$mg_val; fi
  if mg_setting "$1" user.email; then email=$mg_val; fi
  [ -n "$name" ] && [ -n "$email" ] ||
    mg_die "no commit identity (user.name and user.email) in the repository's or the user's git config; nothing changed"
  mg_args=(-C "$mg_tmp/wt" -c "user.name=$name" -c "user.email=$email" -c user.useConfigOnly=true)
}

# mg_scan <index file>: Mentat's pre-commit hook, run directly on the index, with git's options
# as mg_git sets them, from the current folder (the run's own empty work tree).
mg_scan() {
  local params
  params="$(mg_sq "core.hooksPath=$mg_hooks") $(mg_sq core.fsmonitor=false) $(mg_sq gc.auto=0) $(mg_sq maintenance.auto=false)"
  GIT_INDEX_FILE=$1 GIT_CONFIG_PARAMETERS=$params "$mg_hooks/pre-commit"
}

# mg_quarantine: sends the objects git writes from here on to a folder of the run's own, with
# the repository's objects as alternates, until mg_unquarantine; mg_cleanup removes them.
mg_quarantine() {
  mkdir -p -- "$mg_tmp/objects" || mg_die "could not make a folder in $mg_tmp; $mg_nothing"
  export GIT_OBJECT_DIRECTORY=$mg_tmp/objects GIT_ALTERNATE_OBJECT_DIRECTORIES
  GIT_ALTERNATE_OBJECT_DIRECTORIES=$(mg_alternate "$mg_common/objects")
}
mg_unquarantine() { unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES; }

# mg_merge_tree <ours> <theirs>: git merge-tree --write-tree of the two commits, from git
# objects alone. Sets mg_tree to the merged tree, or on a conflict returns 1 with mg_paths the
# conflicting paths (as git quotes them), comma-separated; exits when git fails.
mg_tree="" mg_paths=""
mg_merge_tree() {
  local out rc=0
  mg_tree="" mg_paths=""
  out=$(mg_git merge-tree --write-tree --name-only --no-messages "$1" "$2" 2>"$mg_tmp/merge-errors") || rc=$?
  case "$rc" in
    0 | 1) mg_tree=${out%%$'\n'*} ;;
    *) cat -- "$mg_tmp/merge-errors" >&2
       mg_die "git could not merge $2 into $1 (git's error above; merge-tree needs git 2.38 or later); $mg_nothing" ;;
  esac
  mg_oid "$mg_tree" || mg_die "git merge-tree gave no tree for $2 into $1; $mg_nothing"
  [ "$rc" = 1 ] || return 0
  mg_paths=$(printf '%s\n' "$out" | awk 'NR > 1 && $0 != "" { printf "%s%s", (n++ ? ", " : ""), $0 }')
  return 1
}

# mg_merge <account home> <worktree> <agent> <head>: merges origin's default branch as last
# fetched into the branch of an agent's worktree from git objects alone (merge-tree and
# commit-tree), with git's work tree an empty folder of the run's own, so the worktree's files
# are never read or written; the caller brings them up inside its sandbox with the command it
# prints. The objects stay in a quarantine until the merge is clean and Mentat's pre-commit
# hook passed it.
mg_merge() {
  local home=$1 wt=$2 agent=$3 head=$4 lower cur up tree new msg
  mg_nothing="nothing changed"
  mg_oid "$head" || mg_die "the head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing changed"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
  mg_target "$home" "$wt"
  mg_env
  mkdir -- "$mg_tmp/wt" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_WORK_TREE=$mg_tmp/wt
  mg_check_repo
  [ -f "$mg_hooks/pre-commit" ] && [ -x "$mg_hooks/pre-commit" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
    mg_die "Mentat's git hooks are missing from $mg_hooks; nothing changed"
  mg_agent_tie "$agent"
  mg_default "$mg_branch is it"
  lower=$(printf '%s' "$mg_branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$mg_wt is on the default branch $mg_branch (or main or master); nothing changed" ;;
  esac
  mg_identity "$home"
  cd -- "$mg_tmp/wt" || mg_die "could not enter $mg_tmp/wt; nothing changed"

  cur=$(mg_git rev-parse -q --verify "refs/heads/$mg_branch^{commit}" 2>/dev/null) || cur=""
  [ "$cur" = "$head" ] ||
    mg_die "$mg_branch is at ${cur:-no commit}, not the head $head (it moved; read it again); nothing changed"
  up=$(mg_git rev-parse -q --verify "refs/remotes/origin/$mg_def^{commit}") || mg_die "origin/$mg_def is not a commit; nothing changed"
  if mg_git merge-base --is-ancestor "$up" "$head"; then
    mg_cleanup
    printf 'mentat-git: %s has origin/%s (%s) already; nothing to merge\n' "$mg_branch" "$mg_def" "${up:0:7}"
    return 0
  fi

  # Checked in the quarantine: a conflict, or the hook's refusal, leaves no object behind.
  mg_quarantine
  mg_merge_tree "$head" "$up" ||
    mg_die "merging origin/$mg_def into $mg_branch conflicts in $mg_paths; mentat-git takes no conflicting merge, so ask the maintainer to merge it; nothing changed" 3
  tree=$mg_tree
  mg_index "$tree" "$mg_tmp/index" || mg_die "git could not read the merged tree into an index; nothing changed"
  mg_scan "$mg_tmp/index" || mg_die "the merge was refused; nothing changed"
  # The same merge again, into the repository's objects, then its commit.
  mg_unquarantine
  mg_merge_tree "$head" "$up" && [ "$mg_tree" = "$tree" ] ||
    mg_die "git could not write the merge into the repository's objects; nothing merged, and the branch and index are as they were"
  msg="Merge remote-tracking branch 'origin/$mg_def' into $mg_branch"
  printf '%s\n' "$msg" >"$mg_tmp/message" || mg_die "could not write the merge message in $mg_tmp; nothing changed"
  { new=$(mg_git commit-tree "$tree" -p "$head" -p "$up" -F "$mg_tmp/message") && mg_oid "$new"; } ||
    mg_die "git could not make the merge commit; nothing merged, and the branch and index are as they were"
  # From moving the branch to writing the index, an interrupt waits, as in commit.
  trap '' INT TERM HUP
  mg_git update-ref -m "merge: $msg" "refs/heads/$mg_branch" "$new" "$head" ||
    mg_die "$mg_branch could not be moved from $head (another command moved it meanwhile); nothing merged, and the index is as it was"
  { mg_index "$new" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
    mg_die "merged origin/$mg_def into $mg_branch as ${new:0:7}, but the worktree's index could not be written from it (run git reset in $mg_wt)"
  mg_cleanup
  printf "mentat-git: merged origin/%s (%s) into %s as %s; the worktree's files are as they were, so bring them up inside your sandbox with:\n" \
    "$mg_def" "${up:0:7}" "$mg_branch" "${new:0:7}"
  # A two-tree read-tree from the head to the merge, on an index of the sandbox's own (the
  # worktree's own is in the git directory, which the sandbox cannot write): it deletes, adds
  # and rewrites files as the worktree's config checks them out, and refuses, writing nothing,
  # when a file it would change has local edits or an untracked file is in the way.
  # shellcheck disable=SC2016 # The line's own code, which the sandbox's shell expands.
  printf '(i=$(mktemp -d) && trap '"'"'rm -rf "$i"'"'"' EXIT && export GIT_INDEX_FILE="$i/index" && cd %s && git read-tree %s && git update-index -q --refresh && git read-tree -u -m %s %s)\n' \
    "$(mg_sq "$mg_wt")" "$head" "$head" "$new"
}
