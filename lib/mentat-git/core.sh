# shellcheck shell=bash
# mentat-git's core: the run's temporary folder and cleanup, refusals, the checkouts folder,
# the worktree and repository checks, git with Mentat's hooks pinned, and the helpers several
# commands share. Sourced by lib/mentat-git.sh.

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

# --- helpers several commands share ---

# The publisher token's Keychain item; the account's home, the branch and the token helper the
# steps set; the repository as github.com reports it (mg_read_repo); the longest body, spec or
# idea read from standard input.
mg_publish_service=mentat-publish-github
mg_home="" mg_branch="" mg_helper=""
mg_repo_read="" mg_private="" mg_default_branch=""
mg_body_max=65536

# The reviewers module beside this code, which runs review --outside and second opinions;
# mentat-git never uses another copy.
mg_module=$mg_root/plugins/mentat-reviewers

# mg_lower: prints standard input in lower case.
mg_lower() { tr '[:upper:]' '[:lower:]'; }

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

# mg_alternate <folder>: prints the folder as an entry of GIT_ALTERNATE_OBJECT_DIRECTORIES,
# quoted as git unquotes one, so a : or " in its path is part of it.
mg_alternate() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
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

# mg_origin: sets mg_slug to origin's github.com repository (owner/name), from origin's URL
# in the repository's config read as data, taking https://github.com/, ssh://git@github.com/
# and git@github.com: URLs. Refuses any other origin, and a
# url.<base>.insteadOf or pushInsteadOf in the repository's config whose base starts the
# https URL fetched, as git would rewrite even that explicit URL, or origin's URL as configured.
mg_slug=""
# How a refusal from here on ends: what was not done.
mg_nothing="nothing fetched"
mg_origin() {
  local url rest owner name f entries entry bad
  mg_slug=""
  if mg_config "$mg_gitdir/config.worktree" remote.origin.url || mg_config "$mg_common/config" remote.origin.url; then
    url=$mg_val
  else
    mg_die "the repository has no origin URL; $mg_nothing"
  fi
  # Neither origin's URL nor a rewrite's base is printed: either can hold a user name and token.
  bad="origin's URL is not a github.com repository as owner/name (https://github.com/, ssh://git@github.com/ or git@github.com:, then owner/name and nothing else); $mg_nothing"
  case "$url" in
    https://github.com/*) rest=${url#https://github.com/} ;;
    ssh://git@github.com/*) rest=${url#ssh://git@github.com/} ;;
    git@github.com:*) rest=${url#git@github.com:} ;;
    *) mg_die "$bad" ;;
  esac
  rest=${rest%/}
  rest=${rest%.git}
  case "$rest" in */*/* | */ | /*) mg_die "$bad" ;; */*) ;; *) mg_die "$bad" ;; esac
  owner=${rest%%/*} name=${rest#*/}
  case "$owner" in '' | -* | *- | *[!A-Za-z0-9-]*) mg_die "$bad" ;; esac
  case "$name" in '' | . | .. | *[!A-Za-z0-9._-]*) mg_die "$bad" ;; esac
  mg_slug=$owner/$name
  for f in "$mg_common/config" "$mg_gitdir/config.worktree"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^url\..*\.(insteadof|pushinsteadof)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      case "https://github.com/$mg_slug.git" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites https://github.com/$mg_slug.git with a url.<base>.insteadOf or pushInsteadOf in $f; $mg_nothing" ;;
      esac
      case "$url" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites origin's URL with a url.<base>.insteadOf or pushInsteadOf in $f; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_no_http_credential: refuses a repository whose config sets an HTTP header or cookie file,
# plain or for a URL, which git would send to github.com beside the token; refused rather
# than cleared, as a header for a URL may outrank one reset on the command line.
mg_no_http_credential() {
  local f entries entry
  for f in "$mg_common/config" "$mg_gitdir/config.worktree"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^http\.(.*\.)?(extraheader|cookiefile)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      case "${entry%%$'\t'*}" in
        *.extraheader) mg_die "the repository's config sets an HTTP header (http.extraHeader) in $f, which mentat-git refuses; $mg_nothing" ;;
        *.cookiefile) mg_die "the repository's config sets an HTTP cookie file (http.cookieFile) in $f, which mentat-git refuses; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_fetch_helper <agent>: writes git's credential helper into the temporary folder and sets
# mg_args so mg_git fetches with it alone: for https github.com alone, it reads the agent's
# read-only token from the Keychain, with no HOME so security finds the account's own
# keychains, and gives it to git through git's pipe, so the token is in no file, argument or
# environment variable. It notes that it was asked, and that it gave a token, for
# mg_fetch_failed.
mg_fetch_helper() {
  local agent=$1 helper=$mg_tmp/credential-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf '[ "$1" = get ] || exit 0\n'
    printf 'protocol="" host=""\n'
    printf 'while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '  case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf 'done\n'
    printf '[ "$protocol" = https ] && [ "$host" = github.com ] || exit 0\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/asked")"
    printf 'token=$(unset HOME; security find-generic-password -s %s -a %s -w 2>/dev/null) || exit 0\n' \
      "$(mg_sq "$mg_keychain_service")" "$(mg_sq "$agent")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 0 ;; esac\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/offered")"
    printf 'printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token"\n'
  } >"$helper" || mg_die "could not write the credential helper in $mg_tmp; nothing fetched"
  chmod 700 "$helper" || mg_die "could not make the credential helper in $mg_tmp runnable; nothing fetched"
  # No other helper: none from the repository's config (mg_check_repo refuses one), and git
  # reads neither the user's nor the system's config here.
  mg_args=(-c credential.helper= -c "credential.helper=!$(mg_sq "$helper")"
    -c fetch.recurseSubmodules=false -c submodule.recurse=false -c fetch.writeCommitGraph=false)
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

# mg_publish_lists <account home>: checks the private word list in the account's own home
# (never $HOME; lib/public-text-match.sh's private_words), before anything else: no git runs, no
# other list is read and no temporary file is made. Refuses (exits) when it is not set or the
# settings file cannot be read, as it may set the list; an empty one is allowed.
mg_publish_lists() {
  local rc=0
  private_words "$1" || rc=$?
  # shellcheck disable=SC2154,SC2088 # pw_why is set by private_words; the paths as the user writes them.
  case "$rc" in
    0) ;;
    3) mg_die "MENTAT_PRIVATE_WORDS is not set in ~/.config/mentat/config.json in the account's home, so the public-text check cannot run (an empty list is enough); nothing sent" ;;
    *) mg_die "$pw_why; nothing sent" ;;
  esac
}

# mg_publish_helper: writes the token helper into the temporary folder. At each request it
# reads the token from the Keychain item itself, with no HOME so security finds the
# account's own keychains, and prints it to its pipe alone: with "get", git's credential
# protocol for https github.com only; with "header", curl's Authorization header; with
# "check", nothing. So the token is in no file, argument or environment variable. It exits 1
# when the item is missing, unreadable or holds anything but a token.
mg_publish_helper() {
  mg_helper=$mg_tmp/token-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf 'case $1 in\n'
    printf '  get)\n'
    printf '    protocol="" host=""\n'
    printf '    while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '      case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf '    done\n'
    printf '    [ "$protocol" = https ] && [ "$host" = github.com ] || exit 0 ;;\n'
    printf '  header | check) ;;\n'
    printf '  *) exit 0 ;;\n'
    printf 'esac\n'
    printf 'token=$(unset HOME; security find-generic-password -s %s -w 2>/dev/null) || exit 1\n' "$(mg_sq "$mg_publish_service")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 1 ;; esac\n'
    printf 'case $1 in\n'
    printf '  get) printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token" ;;\n'
    printf '  header) printf '"'"'Authorization: Bearer %%s\\n'"'"' "$token" ;;\n'
    printf 'esac\n'
  } >"$mg_helper" || mg_die "could not write the token helper in $mg_tmp; nothing sent"
  chmod 700 "$mg_helper" || mg_die "could not make the token helper in $mg_tmp runnable; nothing sent"
}

# mg_can_push: refuses unless github.com, read through the transport with the publisher token
# (selected first by github_use_tokens), reports that token can push to origin's repository
# (mg_slug): .permissions.push of GET repos/<owner>/<name>. So mentat-git writes only to a
# repository the publishing account may push to, never a clone or fork of another's.
mg_can_push() {
  gh_can_push "$mg_slug" ||
    mg_die "github.com does not report that the publisher token in the Keychain item of service $mg_publish_service can push to $mg_slug (the line above says why), so mentat-git writes nothing there; nothing sent"
}

# mg_agent_tie <agent> [detached]: refuses unless the worktree's own record in the git directory
# names the agent (mentat-git worktree --agent wrote it) and the branch the worktree is on now,
# or, given detached, the commit a combined-test worktree (combine) is still detached at. Sets
# mg_branch to that branch, empty for a detached one. Its refusals end with mg_nothing.
mg_agent_tie() {
  local rec=$mg_gitdir/$mg_agent_file a="" b="" cur
  [ -f "$rec" ] && [ ! -L "$rec" ] ||
    mg_die "$mg_wt has no record of the agent it was made for (mentat-git worktree <branch> --agent <name> makes one); $mg_nothing"
  { IFS= read -r a; IFS= read -r b; } <"$rec" 2>/dev/null || :
  [ "$a" = "agent $1" ] || mg_die "$mg_wt was not made for the agent $1; $mg_nothing"
  mg_branch=""
  if [ -n "${2:-}" ] && [ "${b%% *}" = detached ]; then
    ! mg_git symbolic-ref -q HEAD >/dev/null && [ "$(mg_git rev-parse -q --verify HEAD)" = "${b#detached }" ] ||
      mg_die "$mg_wt is not detached at the commit recorded for it; $mg_nothing"
    return 0
  fi
  cur=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; $mg_nothing"
  [ "$b" = "branch $cur" ] || mg_die "$mg_wt is on ${cur#refs/heads/}, not the branch recorded for it; $mg_nothing"
  mg_branch=${cur#refs/heads/}
}

# mg_gh <what it was doing> <gh arguments>...: one request through Mentat's GitHub transport
# with the token, its output in $mg_tmp/reply. Refuses when it fails, naming the item, after
# the transport's own line saying why (GitHub's message and HTTP status).
mg_item=""
mg_gh() {
  local what=$1
  shift
  gh_call "$@" >"$mg_tmp/reply" ||
    mg_die "github.com could not $what with the token in $mg_item (the line above says why: a 401 is a token rejected or expired); nothing sent"
}

# mg_read_repo: reads the repository once, into mg_private ("true" only when GitHub says
# so) and mg_default_branch.
mg_read_repo() {
  [ -z "$mg_repo_read" ] || return 0
  mg_gh "read $mg_slug" repo view "$mg_slug" --json isPrivate,defaultBranchRef
  mg_private=$(jq -r 'if type == "object" and .isPrivate == true then "true" else "false" end' "$mg_tmp/reply" 2>/dev/null) || mg_private=""
  mg_default_branch=$(jq -r 'if type == "object" and (.defaultBranchRef.name | type) == "string" then .defaultBranchRef.name else empty end' "$mg_tmp/reply" 2>/dev/null) ||
    mg_default_branch=""
  mg_repo_read=yes
}

# mg_not_default <origin's default branch>: refuses when the worktree's branch is it, main or
# master, in any case.
mg_not_default() {
  local lower def
  lower=$(printf '%s' "$mg_branch" | mg_lower) def=$(printf '%s' "$1" | mg_lower)
  case "$lower" in main | master | "$def")
    mg_die "$mg_branch is origin's default branch $1 (or main or master), which mentat-git never publishes; nothing sent" ;;
  esac
}

# mg_owner_ok <agent> <branch>: refuses when the branch's owner record names another agent; a
# branch with no owner record passes, as cleanup lets it.
mg_owner_ok() {
  local own=$mg_common/$mg_owners/$2 line
  { [ -e "$own" ] || [ -L "$own" ]; } || return 0
  { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
    mg_die "the owner record of $2 in $mg_common/$mg_owners cannot be read; $mg_nothing"
  [ "$line" = "agent $1" ] || mg_die "$2 belongs to the agent ${line#agent }, so only that agent writes to it; $mg_nothing"
}

# mg_pr_tie <number> <agent>: reads pull request <number> once, and refuses unless it is open,
# its head a branch of the repository itself that is not origin's default branch (as github.com
# reports it), main or master, and that branch has no owner record naming another agent. Sets
# mg_branch, mg_pr_head (its head commit), mg_pr_author (its author's login) and mg_pr_draft.
mg_pr_head="" mg_pr_author="" mg_pr_draft=""
mg_pr_tie() {
  local n=$1 f=$mg_tmp/pull state repo
  mg_gh "read pull request #$n of $mg_slug" api "repos/$mg_slug/pulls/$n"
  mv -f -- "$mg_tmp/reply" "$f" || mg_die "could not keep the reply in $mg_tmp; nothing sent"
  state=$(jq -r 'if type == "object" and (.state | type) == "string" then .state else "" end' "$f" 2>/dev/null) || state=""
  [ -n "$state" ] || mg_die "github.com's reply for pull request #$n of $mg_slug is not a pull request; nothing sent"
  [ "$state" = open ] || mg_die "pull request #$n is not open (its state is $state); nothing sent"
  repo=$(jq -r '.head.repo.full_name // "" | strings' "$f" 2>/dev/null) || repo=""
  [ "$(printf '%s' "$repo" | mg_lower)" = "$(printf '%s' "$mg_slug" | mg_lower)" ] ||
    mg_die "pull request #$n's head is not a branch of $mg_slug; nothing sent"
  mg_branch=$(jq -r '.head.ref // "" | strings' "$f" 2>/dev/null) || mg_branch=""
  mg_pr_head=$(jq -r '.head.sha // "" | strings' "$f" 2>/dev/null) || mg_pr_head=""
  mg_pr_author=$(jq -r '.user.login // "" | strings' "$f" 2>/dev/null) || mg_pr_author=""
  mg_pr_draft=$(jq -r 'if .draft == true then "yes" else "" end' "$f" 2>/dev/null) || mg_pr_draft=""
  { mg_git check-ref-format "refs/heads/$mg_branch" >/dev/null 2>&1 && mg_oid "$mg_pr_head"; } ||
    mg_die "github.com's reply for pull request #$n of $mg_slug names no head branch and commit; nothing sent"
  mg_read_repo
  [ -n "$mg_default_branch" ] || mg_die "github.com reports no default branch for $mg_slug; nothing sent"
  mg_not_default "$mg_default_branch"
  mg_owner_ok "$2" "$mg_branch"
}

# mg_gh_steps <account home> <agent> [write | login]: in the repository worktree finds, checked
# as cleanup checks it, selects the transport's tokens: for reads, the agent's read-only token as
# cleanup reads with it; with write, after the word list is read first as pr create reads it,
# the publisher token for writes, once github.com reports it can push to the repository
# (mg_can_push; the transport checks each write's repository again), else none; with login, the publisher token for the transport's api user alone
# (status writes nothing). The transport's requests name that repository.
mg_gh_steps() {
  local home=$1 agent=$2 write=${3:-} here read t
  mg_nothing="nothing changed"
  if [ "$write" = write ]; then
    mg_nothing="nothing sent"
    mg_publish_lists "$home"
  fi
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); $mg_nothing"
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; $mg_nothing"
  mg_checkout_holding "$home" "$here"
  mg_repo "$home" "$mg_found"
  mg_common=$mg_found/.git mg_gitdir=$mg_found/.git
  mg_env
  mg_check_repo
  mg_origin
  for t in curl security; do
    command -v "$t" >/dev/null 2>&1 || mg_die "$t is not on mentat-git's fixed PATH ($PATH); $mg_nothing"
  done
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_read_helpers "$agent"
  read=$mg_helper mg_helper=$mg_tmp/no-writes
  if [ -n "$write" ]; then
    mg_publish_helper
    "$mg_helper" check ||
      mg_die "no token could be read from the Keychain item of service $mg_publish_service (it is missing, holds anything but a token, or the Keychain would not give it to mentat-git); $mg_nothing"
  fi
  github_use_tokens "$read" "$mg_helper" "$home" || mg_die "could not select the tokens for Mentat's GitHub transport; $mg_nothing"
  # Checked first, so a step that runs a reviewer runs none for a repository it cannot post to.
  [ "$write" != write ] || mg_can_push
  gh_repo=$mg_slug mg_home=$home
}

# mg_run <command> [arguments]...: runs Mentat's own command in a subshell, so its exits end
# it alone, then removes the temporary folder and exits as it did.
mg_run() {
  local rc
  ("$@")
  rc=$?
  mg_cleanup
  exit "$rc"
}

# mg_spec <file> [idea]: the spec on standard input alone, for status --request, into <file> in
# the temporary folder, which mentat status then reads and fingerprints as it reads its own file;
# or, named so, second-opinion's idea: at most mg_body_max bytes, with no NUL byte and not blank.
mg_spec() {
  local size what=${2:-spec}
  head -c $((mg_body_max + 1)) >"$1" || mg_die "could not read the $what from standard input; nothing changed"
  size=$(wc -c <"$1") && [ "$(LC_ALL=C tr -d '\000' <"$1" | wc -c)" = "$size" ] ||
    mg_die "could not read the $what, or it holds a NUL byte; nothing changed"
  [ "$size" -le "$mg_body_max" ] || mg_die "the $what on standard input is longer than $mg_body_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$1" || mg_die "the $what on standard input is missing or blank; nothing changed"
}

# mg_reviewer_settings <account home>: the review settings from ~/.config/mentat/config.json in
# the account's own home alone, read as data by the loader mentat shares (lib/review.sh
# review_config) with the jq on the fixed PATH, its keys core's and those the reviewers module
# beside this code declares (mg_module); a fault refuses (exits). Sets the MENTAT_* settings a
# review reads from that file alone, each unset when the file does not set it, then review's
# from them (review_settings). No file leaves every default.
mg_reviewer_settings() {
  review_config "$1" "$mg_module" || mg_die "$config_why; $mg_nothing"
  # shellcheck disable=SC2034 # read by lib/review.sh's review_timeout
  review_config_read=yes
  mg_review_setting MENTAT_REVIEW_MODEL "$config_review_model"
  mg_review_setting MENTAT_FALLBACK_REVIEW_MODEL "$config_fallback_model"
  mg_review_setting MENTAT_REVIEW_TIMEOUT_SECONDS "$config_timeout"
  mg_review_setting MENTAT_CLAUDE_PATH "$config_claude_path"
  review_config_set
  review_settings
}
# mg_review_setting <name> <value>: sets setting <name>, one named above, to <value>, or unsets it
# when <value> is empty.
mg_review_setting() { if [ -n "$2" ]; then printf -v "$1" '%s' "$2"; else unset "$1"; fi; }
