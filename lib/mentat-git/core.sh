# shellcheck shell=bash
# mentat-git's core: the run's temporary folder and cleanup, refusals, the checkouts folder,
# the worktree and repository checks, and git with Mentat's hooks pinned. Sourced by
# lib/mentat-git.sh.

mg_tmp=""
# The largest staged pack commit takes, in bytes: 100 MiB, GitHub's own limit on one file.
mg_pack_max=104857600
# The folder in a worktree the agent stages into, and the pack there.
mg_stage=.mentat-stage mg_stage_pack=stage.pack
# What a worktree run has made so far, which mg_cleanup removes unless it succeeded. git
# makes the worktree at mg_new_tmpwt, inside the git directory's temporary folder; one rename
# then moves mg_new_src (that folder, or the .claude or worktrees folder above it there) into
# the main checkout. Until then nothing is made where a sandbox can write; once the rename
# has started (mg_new_moving) and mg_new_src is gone from the temporary folder, the worktree
# is in place and nothing is removed (git removes its own folder when it fails, so a source
# gone before the rename means nothing). Also: its record (mg_new_id), a branch it made at
# mg_new_oid (mg_new_ref), and whether the git directory had no worktrees folder before
# (mg_new_records).
mg_new_src="" mg_new_tmpwt="" mg_new_id="" mg_new_ref="" mg_new_oid="" mg_new_records="" mg_new_moving=""
# mg_record_of <folder in the git directory>: sets mg_new_id to the worktree record that
# names that folder, as git writes it there (absolute, or relative from the record), by the
# text alone: other records name folders a sandbox can swap, so no path is followed. Empty
# when there is none.
mg_record_of() {
  local rec line
  mg_new_id=""
  for rec in "$mg_common/worktrees/"*/gitdir; do
    [ -f "$rec" ] || continue
    line=$(mg_first_line "$rec") || continue
    [ "$line" = "$1/.git" ] || [ "$line" = "../../${1#"$mg_common"/}/.git" ] || continue
    mg_new_id=${rec%/gitdir}
    mg_new_id=${mg_new_id##*/}
    return 0
  done
}
# mg_unmake: for a worktree run whose worktree is not in place, removes its record and a
# branch it made while that branch is still where it made it, all inside the git directory
# (mg_cleanup then removes the temporary folder with the worktree in it). Never prunes other
# records, and never removes anything in the main checkout.
mg_unmake() {
  if [ -n "$mg_new_src" ] && { [ -z "$mg_new_moving" ] || [ -e "$mg_new_src" ] || [ -L "$mg_new_src" ]; }; then
    [ -n "$mg_new_id" ] || mg_record_of "$mg_new_tmpwt"
    [ -z "$mg_new_id" ] || rm -rf -- "$mg_common/worktrees/$mg_new_id"
    [ -z "$mg_new_records" ] || rmdir -- "$mg_common/worktrees" 2>/dev/null
    # Only with the commit it was made at: an empty old value would delete it unchecked.
    if [ -n "$mg_new_ref" ] && [ -n "$mg_new_oid" ]; then
      if mg_git update-ref -d "$mg_new_ref" "$mg_new_oid" 2>/dev/null; then
        mg_unown "${mg_new_ref#refs/heads/}"
      else
        ! mg_git rev-parse -q --verify "$mg_new_ref" >/dev/null 2>&1 ||
          printf 'mentat-git: could not delete the branch %s it made\n' "${mg_new_ref#refs/heads/}" >&2
      fi
    fi
  fi
  mg_new_src="" mg_new_tmpwt="" mg_new_id="" mg_new_ref="" mg_new_oid="" mg_new_records="" mg_new_moving=""
}

# A branch's owner: the agent whose worktree --agent made it, in a file of its own in the git
# directory, mentat-owners/<branch>, kept for the branch's life outside any worktree's record,
# so a worktree removed and resumed later keeps it (mg_worktree). Removed wherever mentat-git
# deletes the branch (cleanup, or a worktree run that fails); one whose branch plain git deleted
# is stale, and worktree replaces it, or with no --agent removes it, when it makes the branch.
mg_owners=mentat-owners
# mg_unown <branch>: removes the branch's owner file, and the folders above it left empty.
mg_unown() {
  local f=$mg_common/$mg_owners/$1 d
  rm -f -- "$f"
  d=${f%/*}
  while [ "$d" != "$mg_common" ] && rmdir -- "$d" 2>/dev/null; do d=${d%/*}; done
}
# mg_cleanup: removes the temporary folder, with interrupts ignored. For a worktree run that
# has not succeeded, it first removes what the run made.
mg_cleanup() {
  trap '' INT TERM HUP
  mg_unmake
  [ -z "$mg_tmp" ] || rm -rf "$mg_tmp"
  [ -z "$mg_held_rm" ] || rmdir -- "$mg_held_rm" 2>/dev/null
  mg_tmp="" mg_held_rm=""
}
# The exit of a refusal: 1, or 10 for ci --rerun, as mentat ci refuses a rerun.
mg_fail=1
# The exit of a refusal by the checkouts folder (the repository is not a checkout in it, or
# its setting has no usable entry): empty for mg_fail's, or 4 for fetch, so a
# lead tells it from a failed fetch.
mg_unlisted=""
mg_die() {
  printf 'mentat-git: %s\n' "$1" >&2
  # fetch's refusal by the checkouts folder: the lead stops rather than read a stale copy of origin.
  [ "${2:-}" != 4 ] || [ "$mg_unlisted" != 4 ] ||
    printf 'mentat-git: fetch refused this repository, so its copy of origin is not to be used: stop the item and tell the maintainer\n' >&2
  mg_cleanup
  exit "${2:-$mg_fail}"
}

# mg_checkouts <account home>: sets mg_folder to the one folder that MENTAT_CHECKOUTS_FOLDER in
# ~/.config/mentat/config.json in the account's own home names, whose direct children are the
# repositories mentat-git works in
# (docs/adr/0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md), and mg_cf_label to
# that key, read by lib/checkouts-folder.sh's cf_read and cf_folder_path, as mentat check reads
# it. Fails closed (exits) when it is not set or cf_read cannot use it, and on a folder named
# through a symlink.
mg_folder="" mg_cf_label=""
mg_checkouts() {
  local label rc=0
  mg_folder=""
  cf_read "$1" || rc=$?
  # shellcheck disable=SC2154 # cf_label is set by cf_read.
  label=$cf_label mg_cf_label=$cf_label
  if [ "$rc" = 0 ]; then
    rc=0
    # A folder named through a symlink holds no physical path mentat-git compares; one that is
    # no folder holds none either, and each path is refused as outside it.
    cf_folder_path "$cf_folder" || rc=$?
    [ "$rc" != 1 ] || mg_die "$label: $cf_why, so mentat-git refuses every repository; nothing changed" "$mg_unlisted"
    mg_folder=$cf_folder
    return 0
  fi
  case "$cf_why" in
    "is not set")
      mg_die "$label $cf_why, so mentat-git refuses every repository; nothing changed" "$mg_unlisted" ;;
  esac
  mg_die "$label $cf_why${cf_entry:+ ($cf_entry)}; nothing changed" "$mg_unlisted"
}

# mg_checkout_holding <account home> <folder>: sets mg_found to the checkout that is the folder
# or holds it: the direct child of the checkouts folder (mg_checkouts) on its path. Refuses
# (exits) the checkouts folder itself, a folder outside it, and a folder in a repository nested
# in the checkout: one where the folder, or one above it below the checkout, has a .git of its
# own (a folder, file or anything else), but for the .git file of the checkout's agent worktree
# <checkout>/.claude/worktrees/<name>, a regular file that names a worktree record of the
# checkout itself (mg_own_worktree; mg_target checks a worktree itself further), or that is a
# git folder itself (a bare repository).
mg_found=""
mg_checkout_holding() {
  local rest d
  mg_found=""
  mg_checkouts "$1"
  case "$2" in
    "$mg_folder")
      mg_die "the current folder $2 is the folder $mg_cf_label names, not a checkout in it; nothing changed" "$mg_unlisted" ;;
    "$mg_folder"/?*) ;;
    *) mg_die "the current folder $2 is in no checkout in the folder $mg_cf_label names ($mg_folder); nothing changed" "$mg_unlisted" ;;
  esac
  rest=${2#"$mg_folder"/}
  mg_found=$mg_folder/${rest%%/*}
  d=$2
  while [ "$d" != "$mg_found" ]; do
    if [ -e "$d/.git" ] || [ -L "$d/.git" ]; then
      case "$d" in
        "$mg_found"/.claude/worktrees/*/*) ;;
        "$mg_found"/.claude/worktrees/?*)
          if [ -f "$d/.git" ] && [ ! -L "$d/.git" ]; then
            mg_own_worktree "$mg_found" "$d" ||
              mg_die "$d, which holds the current folder, is not an agent worktree of the checkout $mg_found (its .git names no worktree record of that checkout that names it back), which mentat-git refuses; nothing changed" "$mg_unlisted"
            d=${d%/*}
            continue
          fi ;;
      esac
      mg_die "the current folder $2 is in a repository nested in the checkout $mg_found ($d has a .git of its own), which mentat-git refuses; nothing changed" "$mg_unlisted"
    fi
    # A bare repository (a local remote, say) has no .git: its folder is a git folder itself, as
    # git finds one (HEAD, objects and refs). The checkout's own .git is not a nested one.
    if [ "$d" != "$mg_found/.git" ] && { [ -e "$d/HEAD" ] || [ -L "$d/HEAD" ]; } && [ -d "$d/objects" ] && [ -d "$d/refs" ]; then
      mg_die "the current folder $2 is in a repository nested in the checkout $mg_found ($d is a git folder of its own), which mentat-git refuses; nothing changed" "$mg_unlisted"
    fi
    d=${d%/*}
  done
}

# mg_own_worktree <checkout> <worktree folder>: whether the checkout's own records name the
# folder, as mg_target finds them: exactly one record directly in the checkout's .git/worktrees
# whose gitdir names the folder's .git back, and the folder's .git file, read only through
# mg_dotgit_line (one descriptor, that same regular file with one link) from inside the folder,
# names that record. So a linked worktree of another repository placed there is not taken for
# one, and a .git swapped after it was checked is never read by its name.
mg_own_worktree() {
  local rec line p d gd=""
  for rec in "$1/.git/worktrees/"*/gitdir; do
    [ -f "$rec" ] || continue
    line=$(mg_first_line "$rec") || continue
    case "$line" in /*) p=$line ;; *) p=${rec%/gitdir}/$line ;; esac
    [ "${p##*/}" = .git ] || continue
    d=$(mg_resolve / "${p%/*}") && [ "$d" = "$2" ] || continue
    [ -z "$gd" ] || return 1
    gd=${rec%/gitdir}
  done
  [ -n "$gd" ] || return 1
  line=$(unset CDPATH; cd -P -- "$2" 2>/dev/null && [ "$(pwd -P)" = "$2" ] && mg_dotgit_line) || return 1
  case "$line" in "gitdir: "?*) p=${line#gitdir: } ;; *) return 1 ;; esac
  d=$(mg_resolve "$2" "$p") && [ "$d" = "$gd" ]
}

# mg_resolve <base folder> <path>: prints the physical folder <path> names, relative to
# <base> when not absolute. Returns 1 when it cannot be entered.
mg_resolve() {
  local p=$2
  case "$p" in /*) ;; *) p=$1/$p ;; esac
  (unset CDPATH; cd -P -- "$p" 2>/dev/null && pwd -P)
}

# mg_first_line <file>: prints the first line of at most 4096 bytes of the file.
mg_first_line() {
  local line=""
  IFS= read -r line < <(head -c 4096 "$1" 2>/dev/null) || [ -n "$line" ] || return 1
  printf '%s\n' "$line"
}

# mg_dotgit_line: prints the first line of the worktree's .git file (in the current folder),
# read only through one opened descriptor that is that same regular file with one link: its
# device, inode, type and link count (fstat, through stat with no file argument) must be
# those of .git seen without following links. So a .git swapped for a symlink or a hard
# link to a file outside the worktree is refused, reading nothing more. Prints an empty
# line for an empty file; returns 1 when it is not that file.
mg_dotgit_line() {
  local opened named line=""
  # shellcheck disable=SC2094 # .git is only read: through the descriptor, and stat on its name.
  {
    opened=$(stat -f '%d %i %HT %l' <&3) && named=$(stat -f '%d %i %HT %l' .git) &&
      [ "$opened" = "$named" ] || return 1
    case "$opened" in *' Regular File 1') ;; *) return 1 ;; esac
    IFS= read -r line < <(head -c 4096 <&3) || :
  } 2>/dev/null 3<.git || return 1
  printf '%s\n' "$line"
}

# mg_repo <account home> <repository>: checks the repository's main checkout is a direct child
# of the checkouts folder (so a repository nested in a checkout, or the folder itself, is
# refused), has no symlink from the root of the file system down to it and has a git folder of
# its own (not a symlink), and enters it.
mg_repo() {
  local child
  mg_checkouts "$1"
  child=${2#"$mg_folder"/}
  case "$2" in "$mg_folder"/?*) ;; *) child="" ;; esac
  case "$child" in '' | . | .. | */*)
    mg_die "repository $2 is not a checkout directly in the folder $mg_cf_label names ($mg_folder); nothing changed" ;;
  esac
  cd -P -- "$2" 2>/dev/null && [ "$(pwd -P)" = "$2" ] ||
    mg_die "the path to $2 has a symlink or cannot be entered; nothing changed"
  [ -d .git ] && [ ! -L .git ] || mg_die "$2/.git is not the repository's own git folder; nothing changed"
}

# mg_target <account home> <worktree>: checks the worktree and enters it. Sets mg_common
# (the main checkout's git directory), mg_gitdir (the worktree's own git directory, found
# from the repository's records) and mg_wt. The worktree must be
# <repo>/.claude/worktrees/<name> for a <repo> directly in the checkouts folder, with no symlink from the root of the
# file system down to it; it then works from inside the folders it checked.
mg_target() {
  local home=$1 wt=$2 name repo d rec line p id="" gd
  case "$wt" in /*) ;; *) mg_die "the worktree must be an absolute path; nothing changed" ;; esac
  while :; do case "$wt" in ?*/) wt=${wt%/} ;; *) break ;; esac; done
  case "$wt" in */.claude/worktrees/?*) ;; *) mg_die "$wt is not in a repository's .claude/worktrees folder; nothing changed" ;; esac
  repo=${wt%/.claude/worktrees/*}
  name=${wt##*/}
  case "$name" in . | ..) mg_die "$wt is not in a repository's .claude/worktrees folder; nothing changed" ;; esac
  [ "$repo/.claude/worktrees/$name" = "$wt" ] || mg_die "$wt is not directly in a repository's .claude/worktrees folder; nothing changed"
  mg_repo "$home" "$repo"

  # Enter each folder after checking it is one, not a symlink, so a folder swapped for a
  # symlink afterwards changes nothing here.
  for d in .claude worktrees "$name"; do
    [ -d "$d" ] && [ ! -L "$d" ] || mg_die "$wt: $d is a symlink or not a folder; nothing changed"
    cd -P -- "$d" 2>/dev/null || mg_die "$wt cannot be entered; nothing changed"
  done
  [ "$(pwd -P)" = "$wt" ] || mg_die "$wt changed while it was checked; nothing changed"
  [ -f .git ] && [ ! -L .git ] || mg_die "$wt/.git is not a worktree's .git file (a nested repository or a symlink); nothing changed"

  # The worktree's git directory comes from the repository's records, never from the
  # worktree's .git file, which must then name the same one.
  for rec in "$repo/.git/worktrees/"*/gitdir; do
    [ -f "$rec" ] || continue
    line=$(mg_first_line "$rec") || continue
    case "$line" in /*) p=$line ;; *) p=${rec%/gitdir}/$line ;; esac
    [ "${p##*/}" = .git ] || continue
    d=$(mg_resolve / "${p%/*}") && [ "$d" = "$wt" ] || continue
    [ -z "$id" ] || mg_die "two worktree records of $repo name $wt; nothing changed"
    id=${rec%/gitdir}
    id=${id##*/}
  done
  [ -n "$id" ] || mg_die "$repo has no worktree record for $wt; nothing changed"
  gd=$repo/.git/worktrees/$id
  line=$(mg_dotgit_line) ||
    mg_die "$wt/.git is not a regular file of its own (a symlink, a hard link, or swapped while it was read); nothing changed"
  case "$line" in "gitdir: "?*) p=${line#gitdir: } ;; *) mg_die "$wt/.git does not name a git folder; nothing changed" ;; esac
  d=$(mg_resolve "$wt" "$p") && [ "$d" = "$gd" ] ||
    mg_die "$wt/.git does not match the repository's record for it; nothing changed"
  line=$(mg_first_line "$gd/commondir") || line=""
  d=$(mg_resolve "$gd" "$line") && [ -n "$line" ] && [ "$d" = "$repo/.git" ] ||
    mg_die "the record for $wt does not belong to $repo; nothing changed"
  mg_common=$repo/.git mg_gitdir=$gd mg_wt=$wt
}

# mg_env: makes the temporary folder inside the repository's git directory and sets the
# environment every git command and hook here runs with: no system or global config, the
# trusted git directory, this worktree, a home and temporary folder of their own, and a
# gitleaks config of Mentat's own holding only gitleaks' default rules, so the hooks' scan
# never reads a worktree's .gitleaks.toml (which could allow every finding or, through
# [extend] path, open a file outside the worktree). MENTAT_SCAN_IN_TMP makes the scan run
# gitleaks from its own temporary folder, not the worktree, so a worktree's .gitleaksignore
# (which could hide every finding or, through a symlink, open a file outside the worktree)
# is never read either. A repository's own gitleaks rules and ignore file are not used here.
mg_env() {
  local h nl=$'\n'
  mg_tmp=$(mktemp -d "$mg_common/mentat-git.XXXXXX") || mg_die "could not make a temporary folder in $mg_common; nothing changed"
  trap mg_cleanup EXIT
  trap 'mg_cleanup; exit 130' INT
  trap 'mg_cleanup; exit 143' TERM
  trap 'mg_cleanup; exit 129' HUP
  printf '[extend]\nuseDefault = true\n' >"$mg_tmp/gitleaks.toml" ||
    mg_die "could not write the gitleaks config in $mg_tmp; nothing changed"
  export GITLEAKS_CONFIG=$mg_tmp/gitleaks.toml MENTAT_SCAN_IN_TMP=1
  export HOME=$mg_tmp XDG_CONFIG_HOME=$mg_tmp TMPDIR=$mg_tmp
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
  export GIT_DIR=$mg_gitdir GIT_WORK_TREE=.
  export GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1
  # Each of Mentat's hooks counts as already entered here, so none chains to the
  # repository's own hook (git-hooks/own-hook.sh).
  MENTAT_OWN_HOOK=""
  for h in "$mg_hooks"/*; do
    MENTAT_OWN_HOOK="${MENTAT_OWN_HOOK:+$MENTAT_OWN_HOOK$nl}${h##*/} $mg_common"
  done
  # So no hook reads a file in a folder the sandbox can write to find the git folder or a
  # hook (git-hooks/own-hook.sh).
  export MENTAT_OWN_HOOK MENTAT_GIT_COMMON=$mg_common
}

# mg_config <file> <key> [--type=path]: sets mg_val to the last value of <key> in the
# git config file, read as data with no includes. 0 found, 1 not set or no such file;
# exits when the file cannot be read. Never call it in a subshell: its exit must clean up.
mg_val=""
mg_config() {
  local v rc
  mg_val=""
  [ -f "$1" ] || return 1
  v=$(git config --file "$1" --no-includes ${3:+"$3"} --get "$2" 2>/dev/null)
  rc=$?
  case "$rc" in
    0) mg_val=$v ;;
    1) return 1 ;;
    *) mg_die "could not read the git config $1; nothing changed" ;;
  esac
}

# mg_unsafe_key <key> <value>: prints why a repository config entry is refused, by a fixed
# list of what makes git run a program (signing included), include another file or move
# the work tree; returns 1 when it is not on the list.
mg_unsafe_key() {
  local v
  v=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  # A subsection that can hold a URL, and so a user name and token, is not printed.
  case "$1" in
    include.path) printf 'includes another file (%s)' "$1" ;;
    includeif.*.path) printf 'includes another file (includeif.<condition>.path)' ;;
    credential.*.helper) printf 'can run a program (credential.<url>.helper)' ;;
    core.worktree) printf 'moves the work tree (%s)' "$1" ;;
    core.fsmonitor | commit.gpgsign | tag.gpgsign | push.gpgsign | rebase.gpgsign)
      case "$v" in false | no | off | 0) return 1 ;; esac
      printf 'runs a program or signs (%s)' "$1" ;;
    core.sshcommand | core.gitproxy | core.askpass | core.editor | core.pager | \
      core.alternaterefscommand | sequence.editor | gpg.program | gpg.*.program | \
      credential.helper | diff.external | diff.*.command | \
      diff.*.textconv | filter.*.clean | filter.*.smudge | filter.*.process | \
      merge.*.driver | pager.* | interactive.difffilter | hook.*.command | hook.*.event | \
      gc.recentobjectshook | uploadpack.packobjectshook | trailer.*.command | \
      trailer.*.cmd | remote.*.uploadpack | remote.*.receivepack | remote.*.vcs | \
      remote.*.promisor | extensions.partialclone)
      printf 'can run a program (%s)' "$1" ;;
    *) return 1 ;;
  esac
}

# mg_own_hooks <folder>: whether the folder holds anything but git's .sample files.
mg_own_hooks() {
  local f
  for f in "$1"/* "$1"/.[!.]*; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    case "${f##*/}" in *.sample) ;; *) return 0 ;; esac
  done
  return 1
}

# mg_check_repo: refuses, changing nothing, a repository with hooks of its own, a hooks
# folder or hooks path that does not resolve to a folder inside its git directory, or config on
# mg_unsafe_key's list, in the repository's config or this worktree's config.worktree.
mg_check_repo() {
  local f entries entry key value why hp="" d
  # The default hooks folder, when there is one, counts by where it resolves too.
  if [ -e "$mg_common/hooks" ] || [ -L "$mg_common/hooks" ]; then
    d=$(mg_resolve / "$mg_common/hooks") ||
      mg_die "the repository's hooks folder $mg_common/hooks is not a folder that exists, so mentat-git cannot tell where it leads; nothing changed"
    case "$d" in "$mg_common"/?*) ;; *)
      mg_die "the repository's hooks folder $mg_common/hooks resolves outside its git directory ($d); nothing changed" ;;
    esac
  fi
  ! mg_own_hooks "$mg_common/hooks" ||
    mg_die "the repository has git hooks of its own in $mg_common/hooks, which mentat-git does not run; nothing changed"
  for f in "$mg_common/config" "$mg_gitdir/config.worktree"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --list 2>/dev/null | tr '\0\n' '\n\t') ||
      mg_die "could not read $f; nothing changed"
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      key=${entry%%$'\t'*}
      case "$entry" in *$'\t'*) value=${entry#*$'\t'} ;; *) value="" ;; esac
      if why=$(mg_unsafe_key "$key" "$value"); then
        mg_die "the repository's config $why, which mentat-git refuses; nothing changed"
      fi
      [ "$key" != core.hookspath ] || hp=$value
    done <<<"$entries"
  done
  [ -n "$hp" ] || return 0
  # A hooks path under the git directory counts by where it resolves, symlinks followed; one
  # that does not resolve to a folder (not made yet, or not a folder) is refused, so it never
  # passes through a parent that resolves outside.
  case "$hp" in
    "$mg_common"/*/../* | "$mg_common"/../* | "$mg_common"/*/.. | "$mg_common"/..) ;;
    "$mg_common"/*)
      d=$(mg_resolve / "$hp") ||
        mg_die "the repository's core.hooksPath ($hp) is not a folder that exists, so mentat-git cannot tell where it leads; nothing changed"
      case "$d" in
        "$mg_common"/?*)
          ! mg_own_hooks "$d" ||
            mg_die "the repository has git hooks of its own in $hp, which mentat-git does not run; nothing changed"
          return 0 ;;
      esac ;;
  esac
  mg_die "the repository's core.hooksPath ($hp) is outside its git directory; nothing changed"
}

# mg_git <arguments>: git with Mentat's hooks pinned, nothing that runs a program, and the
# options a subcommand adds in mg_args (for commit, the folder git starts in and the identity).
mg_args=()
mg_git() {
  git -c "core.hooksPath=$mg_hooks" -c core.fsmonitor=false -c commit.gpgSign=false \
    -c gc.auto=0 -c maintenance.auto=false ${mg_args[@]+"${mg_args[@]}"} "$@"
}

# mg_setting <account home> <key> [--type=path]: sets mg_val to <key> from this
# worktree's config.worktree, else the repository's config, else the user's own global
# config (their ~/.config/git/config, then ~/.gitconfig, the later winning as in git),
# each read as data with no includes; ~ in a path is the account home. 0 found, 1 not.
mg_setting() {
  local f out="" found=1 home_was=$HOME
  ! mg_config "$mg_gitdir/config.worktree" "$2" ${3:+"$3"} || return 0
  ! mg_config "$mg_common/config" "$2" ${3:+"$3"} || return 0
  HOME=$1
  for f in "$1/.config/git/config" "$1/.gitconfig"; do
    if mg_config "$f" "$2" ${3:+"$3"}; then out=$mg_val found=0; fi
  done
  HOME=$home_was
  mg_val=$out
  return "$found"
}

# mg_oid <text>: whether the text is a full object id (40 or 64 lowercase hexadecimal
# digits), so nothing a caller gives git as one is read as a revision or an option.
mg_oid() {
  case "$1" in '' | *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 40 ] || [ "${#1}" -eq 64 ]
}

# mg_sq <text>: prints the text single-quoted for sh.
mg_sq() {
  local s=$1 out=""
  while :; do
    case "$s" in
      *\'*) out="$out${s%%\'*}'\\''"; s=${s#*\'} ;;
      *) out="$out$s"; break ;;
    esac
  done
  printf "'%s'" "$out"
}

# mg_valid_agent <name>: whether the name can be an agent's: 1 to 64 letters, digits, ., _
# and -, starting with a letter or digit.
mg_valid_agent() {
  case "$1" in '' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}
