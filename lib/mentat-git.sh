# shellcheck shell=bash
# mentat-git's code, sourced by bin/mentat-git after it has cleared the caller's
# environment and fixed PATH. Unlike Mentat's hooks, this is a boundary a sandbox crosses
# (docs/adr/0018-mentat-git-is-a-boundary-a-sandbox-crosses.md): nothing the caller
# controls (its environment, arguments, standard input, a worktree's files) may run code,
# read files or redirect git outside the worktree it names.
#
# mentat_git <account home> <subcommand> [arguments]: the account home is the user's own,
# from the account database, never $HOME. Subcommands:
#   commit <worktree>  Stages every change in the worktree that the repository's ignore
#     rules and the user's global ignore file allow, and commits it with the message read
#     from standard input, through Mentat's own git hooks. 0 committed, or nothing to
#     commit (nothing changed); 1 refused or failed (the index and branch as they were,
#     unless git commit moved the branch to its own commit, when the index matches it, or
#     another git command moved the branch, when the index is as it was); 64 usage. An
#     interrupt leaves them the same way.
#   worktree <branch> [--agent <name>]  Makes <repository>/.claude/worktrees/<name>, <name> the branch with
#     each / made -, on the branch when it is a local branch checked out nowhere, else on a
#     new branch with no upstream from origin's default branch as last fetched, through
#     Mentat's own git hooks; <repository> is the one listed main checkout that is the
#     current folder or holds it, found by path alone. With --agent, the worktree's own
#     record in the git directory names the agent and the branch it was made for, which
#     publish requires. Prints
#     the worktree's path: 0 made; 1 refused or failed (nothing made: no folder, record or
#     new branch, an existing branch as it was), also on an interrupt; 64 usage.
#   fetch --agent <name>  Fetches the branches of origin's github.com repository over HTTPS
#     into refs/remotes/origin/ and records origin's default branch as origin/HEAD, with no
#     tags, submodules or automatic maintenance, in the one listed main checkout that is the
#     current folder or holds it. Its only credential is the read-only token in the Keychain
#     item of service mentat-read-github and account <name>, which its own credential helper
#     gives to https github.com alone; with no such item it fetches without one. 0 fetched;
#     1 refused or failed (a line names the item when github.com wants a credential); 64 usage.

mg_message_max=65536
mg_root=$(unset CDPATH; cd -P "${BASH_SOURCE[0]%/*}/.." && pwd -P) || return 1
mg_hooks=$mg_root/git-hooks/hooks
mg_keychain_service=mentat-read-github
# The file in a worktree's own record folder that names the agent it was made for.
mg_agent_file=mentat-agent
mg_usage="usage: mentat-git commit <worktree> (the message on standard input), or mentat-git worktree <branch> [--agent <name>] (from inside the repository), or mentat-git fetch --agent <name> (from inside the repository)"

mg_tmp="" mg_lock="" mg_ref="" mg_start="" mg_tree=""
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
      mg_git update-ref -d "$mg_new_ref" "$mg_new_oid" 2>/dev/null ||
        ! mg_git rev-parse -q --verify "$mg_new_ref" >/dev/null 2>&1 ||
        printf 'mentat-git: could not delete the branch %s it made\n' "${mg_new_ref#refs/heads/}" >&2
    fi
  fi
  mg_new_src="" mg_new_tmpwt="" mg_new_id="" mg_new_ref="" mg_new_oid="" mg_new_records="" mg_new_moving=""
}
# mg_ours: whether the branch mg_ref names now points at this run's own commit: one whose
# first parent is mg_start, where the branch stood just before git commit (no parent for a
# branch with no commit yet; a merge in progress adds others), and whose tree is mg_tree,
# the staged index's. Not when the branch cannot be read, or another git command has moved it.
mg_ours() {
  local now first
  now=$(mg_git rev-parse -q --verify "$mg_ref^{commit}" 2>/dev/null) && [ -n "$now" ] || return 1
  first=$(mg_git rev-parse -q --verify "$now^1" 2>/dev/null) || first=""
  [ "$first" = "$mg_start" ] && [ "$(mg_git rev-parse -q --verify "$now^{tree}" 2>/dev/null)" = "$mg_tree" ]
}
# mg_cleanup: removes the lock and the temporary folder, with interrupts ignored. Once git
# commit has moved the branch to this run's own commit, it first installs the index staged
# for that commit, so an interrupt never leaves the index behind the branch; otherwise it
# throws it away. For a worktree run that has not succeeded, it removes what the run made.
mg_cleanup() {
  trap '' INT TERM HUP
  mg_unmake
  if [ -n "$mg_lock" ] && [ -n "$mg_ref" ] && [ -f "$mg_tmp/index" ] && mg_ours; then
    mv -f "$mg_tmp/index" "$mg_gitdir/index" ||
      printf 'mentat-git: committed, but the worktree'"'"'s index could not be updated (run git reset in %s)\n' "$mg_wt" >&2
  fi
  [ -z "$mg_lock" ] || rm -f "$mg_lock"
  [ -z "$mg_tmp" ] || rm -rf "$mg_tmp"
  mg_lock="" mg_tmp="" mg_ref=""
}
mg_die() { printf 'mentat-git: %s\n' "$1" >&2; mg_cleanup; exit "${2:-1}"; }

# mg_list_has <account home> <repository>: whether the repository's main checkout is a
# line of the list. Fails closed (exits) when the list is missing, unreadable, holds a NUL,
# no entry, or an entry that is not a plain absolute path. Blank lines and lines starting
# with # are skipped; a trailing slash is dropped. Sets mg_list to the entries, one per line.
mg_list=""
mg_list_has() {
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  local list=$1/.config/mentat/git-repos label='~/.config/mentat/git-repos' size entry count=0 found=no cr=$'\r'
  mg_list=""
  { [ -e "$list" ] || [ -L "$list" ]; } || mg_die "$label is missing, so mentat-git refuses every repository; nothing changed"
  [ -f "$list" ] && [ -r "$list" ] || mg_die "$label is unreadable; nothing changed"
  size=$(wc -c <"$list") && [ "$(LC_ALL=C tr -d '\000' <"$list" | wc -c)" = "$size" ] ||
    mg_die "$label is unreadable or holds a NUL byte; nothing changed"
  # Read from the file itself: a here-string would pass through a temporary file outside
  # the git directory.
  while IFS= read -r entry || [ -n "$entry" ]; do
    entry=${entry%"$cr"}
    case "$entry" in '' | '#'*) continue ;; esac
    while :; do case "$entry" in ?*/) entry=${entry%/} ;; *) break ;; esac; done
    case "$entry" in
      / | [!/]* | *//* | */./* | */../* | */. | */..) mg_die "$label holds an entry that is not a plain absolute path ($entry); nothing changed" ;;
    esac
    count=$((count + 1))
    mg_list="$mg_list$entry"$'\n'
    [ "$entry" != "$2" ] || found=yes
  done <"$list"
  [ "$count" -gt 0 ] || mg_die "$label lists no repository, so mentat-git refuses every repository; nothing changed"
  [ "$found" = yes ]
}

# mg_list_holding <account home> <folder>: sets mg_found to the one listed main checkout
# that is the folder or holds it, comparing paths only (nothing in the folder is read).
# Refuses (exits) when none does, or more than one.
mg_found=""
mg_list_holding() {
  local rest entry
  mg_found=""
  mg_list_has "$1" "" || :
  rest=$mg_list
  while [ -n "$rest" ]; do
    entry=${rest%%$'\n'*}
    rest=${rest#*$'\n'}
    case "$2/" in "$entry"/*) ;; *) continue ;; esac
    [ "$entry" != "$mg_found" ] || continue
    [ -z "$mg_found" ] ||
      mg_die "the current folder $2 is in more than one repository listed in ~/.config/mentat/git-repos ($mg_found and $entry); nothing changed"
    mg_found=$entry
  done
  [ -n "$mg_found" ] ||
    mg_die "the current folder $2 is in no repository listed in ~/.config/mentat/git-repos; nothing changed"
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

# mg_repo <account home> <repository>: checks the repository's main checkout is listed, has
# no symlink from the root of the file system down to it and has a git folder of its own
# (not a symlink), and enters it.
mg_repo() {
  mg_list_has "$1" "$2" || mg_die "repository $2 is not listed in ~/.config/mentat/git-repos; nothing changed"
  cd -P -- "$2" 2>/dev/null && [ "$(pwd -P)" = "$2" ] ||
    mg_die "the path to $2 has a symlink or cannot be entered; nothing changed"
  [ -d .git ] && [ ! -L .git ] || mg_die "$2/.git is not the repository's own git folder; nothing changed"
}

# mg_target <account home> <worktree>: checks the worktree and enters it. Sets mg_common
# (the main checkout's git directory), mg_gitdir (the worktree's own git directory, found
# from the repository's records) and mg_wt. The worktree must be
# <repo>/.claude/worktrees/<name> for a listed <repo>, with no symlink from the root of the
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
# identity and global ignore file mg_commit found.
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

# mg_no_gitlink: refuses when the index GIT_INDEX_FILE names holds a gitlink (a submodule),
# reading it only.
mg_no_gitlink() {
  local staged
  staged=$(mg_git ls-files -s) || mg_die "git could not list the index; nothing changed"
  case "$staged" in 160000\ * | *$'\n'160000\ *) mg_die "$mg_wt has a submodule; nothing changed" ;; esac
}

# mg_has <folder> <name> <find type>...: whether the folder holds an entry named <name> in
# any case, of one of the types (lstat only: nothing in it is opened). Exits when find fails.
mg_has() {
  local dir=$1 name=$2 t found
  shift 2
  for t; do
    found=$(find "$dir" -mindepth 1 -maxdepth 1 -iname "$name" -type "$t" -print 2>/dev/null) ||
      mg_die "could not look for nested repositories in $mg_wt; nothing changed"
    [ -z "$found" ] || return 0
  done
  return 1
}

# mg_no_bare: refuses a worktree holding, outside its own .git, a folder git's own test takes
# as a repository folder though it has no .git entry (a bare repository): a HEAD file or
# symlink with an objects and a refs folder, or with a commondir file. Names match in any
# case, as the file system may not tell them apart; symlinks count, as git follows them. It
# decides by these names alone and never runs git in such a folder.
mg_no_bare() {
  local f dir
  find . -path ./.git -prune -o -iname HEAD \( -type f -o -type l \) -print0 >"$mg_tmp/heads" 2>/dev/null ||
    mg_die "could not look for nested repositories in $mg_wt; nothing changed"
  while IFS= read -r -d '' f; do
    dir=${f%/*}
    if { mg_has "$dir" objects d l && mg_has "$dir" refs d l; } || mg_has "$dir" commondir f l; then
      mg_die "$mg_wt holds a nested bare repository ($dir); nothing changed"
    fi
  done <"$mg_tmp/heads"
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

mg_commit() {
  local home=$1 wt=$2 name email excludes msg size branch rc d
  mg_target "$home" "$wt"
  mg_env
  mg_check_repo
  [ -f "$mg_hooks/pre-commit" ] && [ -x "$mg_hooks/pre-commit" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
    mg_die "Mentat's git hooks are missing from $mg_hooks; nothing changed"

  # The repository's identity, else the user's own, both read as data.
  name="" email=""
  if mg_setting "$home" user.name; then name=$mg_val; fi
  if mg_setting "$home" user.email; then email=$mg_val; fi
  [ -n "$name" ] && [ -n "$email" ] ||
    mg_die "no commit identity (user.name and user.email) in the repository's or the user's git config; nothing changed"
  mg_args=(-c "user.name=$name" -c "user.email=$email" -c user.useConfigOnly=true)
  # The user's global ignore file, where their config resolves it (else git's default),
  # which git reads as ignore patterns only. A repository's own core.excludesFile would
  # take its place, so it is refused.
  if mg_config "$mg_gitdir/config.worktree" core.excludesFile || mg_config "$mg_common/config" core.excludesFile; then
    mg_die "the repository's config sets core.excludesFile, which would replace the user's own global ignore file, so mentat-git refuses it; nothing changed"
  fi
  # A relative one would be read from wherever git runs, so it is refused, not dropped.
  if mg_setting "$home" core.excludesFile --type=path; then excludes=$mg_val; else excludes=$home/.config/git/ignore; fi
  case "$excludes" in
    /*) mg_args+=(-c "core.excludesFile=$excludes") ;;
    *) mg_die "the user's git config sets core.excludesFile to $excludes, which must be an absolute path or start with ~; nothing changed" ;;
  esac

  branch=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; nothing changed"
  branch=${branch#refs/heads/}
  mg_default "$mg_wt is on it"
  case "$branch" in main | master | "$mg_def") mg_die "$mg_wt is on the default branch $branch; nothing changed" ;; esac

  [ ! -e .gitmodules ] && [ ! -L .gitmodules ] || mg_die "$mg_wt has submodules (.gitmodules); nothing changed"
  # Any case: on a case-insensitive file system git takes .GIT for .git.
  if ! d=$(find . -path ./.git -prune -o -iname .git -print 2>/dev/null); then
    mg_die "could not look for nested repositories in $mg_wt; nothing changed"
  fi
  [ -z "$d" ] || mg_die "$mg_wt holds a nested repository (${d%%$'\n'*}); nothing changed"
  mg_no_bare

  msg=$mg_tmp/message
  head -c $((mg_message_max + 1)) >"$msg" || mg_die "could not read the commit message from standard input; nothing changed"
  size=$(wc -c <"$msg") || mg_die "could not read the commit message; nothing changed"
  [ "$size" -le "$mg_message_max" ] || mg_die "the commit message is longer than $mg_message_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$msg" || mg_die "the commit message on standard input is missing or blank; nothing changed"

  # Stage into a copy of the index; the worktree's own index changes only after a commit.
  (set -C; : >"$mg_gitdir/index.lock") 2>/dev/null ||
    mg_die "the worktree's index is locked by another git command; nothing changed"
  mg_lock=$mg_gitdir/index.lock
  if [ -f "$mg_gitdir/index" ]; then
    cp "$mg_gitdir/index" "$mg_tmp/index" || mg_die "could not copy the index; nothing changed"
  fi
  export GIT_INDEX_FILE=$mg_tmp/index
  # A gitlink already in the index is refused before git add writes any object; the one
  # after staging catches a nested repository made after the search above.
  mg_no_gitlink
  mg_git add -A || mg_die "git could not stage the changes; nothing changed"
  mg_no_gitlink
  mg_git diff --cached --quiet --no-ext-diff --no-textconv
  rc=$?
  case "$rc" in
    0) printf 'mentat-git: nothing to commit in %s\n' "$mg_wt"; mg_cleanup; return 0 ;;
    1) ;;
    *) mg_die "git could not compare the staged changes; nothing changed" ;;
  esac
  # From here mg_cleanup, on any exit or interrupt, installs the staged index once the
  # branch points at this run's own commit, and throws it away while it does not.
  mg_tree=$(mg_git write-tree) || mg_die "git could not write the staged tree; the index and branch are as they were"
  mg_start=$(mg_git rev-parse -q --verify "refs/heads/$branch") || mg_start=""
  mg_ref=refs/heads/$branch
  if ! mg_git commit -F "$msg"; then
    ! mg_ours || mg_die "git commit failed after it moved the branch to its new commit; the worktree's index is updated to match it"
    d=$(mg_git rev-parse -q --verify "$mg_ref" 2>/dev/null) || d=""
    [ "$d" = "$mg_start" ] ||
      mg_die "the commit was refused; nothing committed, and the index is as it was, but another git command moved the branch meanwhile"
    mg_die "the commit was refused; nothing committed, and the index and branch are as they were"
  fi
  if ! mg_ours; then
    mg_ref=""
    mg_die "git commit made its commit, but another git command has moved the branch since, so the worktree's index is left as it was"
  fi
  if ! mv -f "$mg_tmp/index" "$mg_gitdir/index"; then
    mg_ref=""
    mg_die "committed, but the worktree's index could not be updated (run git reset in $mg_wt)"
  fi
  mg_cleanup
}

# mg_lower: prints standard input in lower case.
mg_lower() { tr '[:upper:]' '[:lower:]'; }

mg_worktree() {
  local home=$1 branch=$2 agent=${3:-} repo here name lower refs n oid rec p id line held top new=no
  # The repository is the listed main checkout the current folder is, or is in, by its
  # path alone: nothing in the folder (no .git file) is read to find it.
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_list_holding "$home" "$here"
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
  if printf '%s\n' "$refs" | grep -Fx "refs/heads/$branch" >/dev/null; then
    [ "$n" -le 1 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    refs=$(mg_git worktree list --porcelain) || mg_die "git could not list the worktrees; nothing changed"
    ! printf '%s\n' "$refs" | mg_lower | grep -Fx "branch refs/heads/$lower" >/dev/null ||
      mg_die "$branch is checked out in a worktree of $repo already; nothing changed"
  else
    [ "$n" -eq 0 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    new=yes
  fi

  # Walk down from the repository, entering each folder on the way after checking it is one
  # (no symlink) and that the folder entered is that same one (device and inode), and stay
  # in the deepest that exists. A sandbox can rename or swap these folders at any time, so
  # from here nothing is reached through their paths: git makes the worktree inside the git
  # directory, which no sandbox can write, and one rename relative to the folder held here
  # puts it in place. Each step is told by how deep the walk is, never by its name, which
  # the branch's may equal (a branch named worktrees).
  name=${branch//\//-}
  held="" top=""
  for p in .claude worktrees "$name"; do
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then top=$p; break; fi
    [ "$held" != /.claude/worktrees ] || mg_die "$repo/.claude/worktrees/$name already exists; nothing changed"
    id=$(stat -f '%d %i %HT' -- "$p" 2>/dev/null) && [ "${id#* * }" = Directory ] ||
      mg_die "$repo/.claude/worktrees: $p is a symlink or not a folder; nothing changed"
    cd -P -- "$p" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ] ||
      mg_die "$repo/.claude/worktrees: $p changed while it was checked; nothing changed"
    held=$held/$p
  done
  [ "$(pwd -P)" = "$repo$held" ] || mg_die "$repo$held changed while it was checked; nothing changed"

  # The worktree is made at the same place under the temporary folder, so git's record of it
  # is named after it; mg_new_src is the folder the rename moves.
  mg_new_tmpwt=$mg_tmp/w/.claude/worktrees/$name
  mkdir -p -- "$mg_tmp/w/.claude/worktrees" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  case "$held" in
    '') mg_new_src=$mg_tmp/w/.claude ;;
    /.claude) mg_new_src=$mg_tmp/w/.claude/worktrees ;;
    *) mg_new_src=$mg_new_tmpwt ;;
  esac
  # git makes the records folder when there is none; removed again only while empty.
  [ -e "$mg_common/worktrees" ] || [ -L "$mg_common/worktrees" ] || mg_new_records=yes

  # A new branch is made only where no branch of that name is (the empty old value), with no
  # upstream, so a branch another command made meanwhile is never taken over or deleted.
  if [ "$new" = yes ]; then
    mg_git update-ref -m "mentat-git worktree: from origin/$mg_def" "refs/heads/$branch" "$oid" "" 2>/dev/null ||
      mg_die "git could not make the branch $branch (another command may have made it); nothing made"
    mg_new_ref=refs/heads/$branch mg_new_oid=$oid
  fi
  # git's own output and the hooks' go to standard error; standard output holds the path.
  mg_git worktree add -q -- "$mg_new_tmpwt" "$branch" >&2 ||
    mg_die "git could not make the worktree $repo/.claude/worktrees/$name; nothing made"
  mg_record_of "$mg_new_tmpwt"
  [ -n "$mg_new_id" ] || mg_die "git made no record of the worktree $repo/.claude/worktrees/$name; nothing made"

  # The record and the worktree's .git file name where the worktree will be, written while
  # both are inside the git directory: relative, as git wrote them, else absolute.
  rec=$mg_common/worktrees/$mg_new_id
  line=$(mg_first_line "$rec/gitdir") || line=""
  case "$line" in
    /*) printf '%s\n' "$repo/.claude/worktrees/$name/.git" >"$rec/gitdir" &&
          printf 'gitdir: %s\n' "$rec" >"$mg_new_tmpwt/.git" ;;
    *) printf '../../../.claude/worktrees/%s/.git\n' "$name" >"$rec/gitdir" &&
         printf 'gitdir: ../../../.git/worktrees/%s\n' "$mg_new_id" >"$mg_new_tmpwt/.git" ;;
  esac || mg_die "could not record where the worktree $repo/.claude/worktrees/$name goes; nothing made"
  # The agent it is made for, and its branch, in its own record folder, which mentat-git
  # publish requires and which goes with the record (mg_unmake, git worktree remove).
  if [ -n "$agent" ]; then
    printf 'agent %s\nbranch refs/heads/%s\n' "$agent" "$branch" >"$rec/$mg_agent_file" ||
      mg_die "could not record the agent $agent for the worktree $repo/.claude/worktrees/$name; nothing made"
  fi

  # The rename: mv into the held folder (.) moves the source to ./<its name> with one
  # rename(2), which follows no symlink there and fails where anything but an empty folder
  # is. Done when the source is gone from the temporary folder; then the folder held must
  # still be the one checked, and the moved folder the one git made, or it is moved back.
  id=$(stat -f '%d %i' -- "$mg_new_src") || mg_die "could not read $mg_new_src; nothing made"
  mg_new_moving=yes
  mv -f -- "$mg_new_src" . 2>/dev/null
  { [ ! -e "$mg_new_src" ] && [ ! -L "$mg_new_src" ]; } ||
    mg_die "could not put the worktree in place at $repo/.claude/worktrees/$name (something was made on the way meanwhile); nothing made"
  if [ "$(pwd -P)" != "$repo$held" ] || [ "$(stat -f '%d %i' -- "$top" 2>/dev/null)" != "$id" ]; then
    mv -f -- "$top" "${mg_new_src%/*}" 2>/dev/null
    mg_die "$repo$held changed while the worktree was made; nothing made"
  fi
  mg_new_src="" mg_new_ref="" mg_new_oid=""
  mg_cleanup
  printf '%s\n' "$repo/.claude/worktrees/$name"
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

# mg_origin: sets mg_slug to origin's github.com repository (owner/name), from origin's URL
# in the repository's config read as data, taking https://github.com/, ssh://git@github.com/
# and git@github.com: URLs as mentat publish does. Refuses any other origin, and a
# url.<base>.insteadOf or pushInsteadOf in the repository's config whose base starts the
# https URL fetched, as git would rewrite even that explicit URL, or origin's URL as configured.
mg_slug=""
mg_origin() {
  local url rest owner name f entries entry bad
  mg_slug=""
  if mg_config "$mg_gitdir/config.worktree" remote.origin.url || mg_config "$mg_common/config" remote.origin.url; then
    url=$mg_val
  else
    mg_die "the repository has no origin URL; nothing fetched"
  fi
  # Neither origin's URL nor a rewrite's base is printed: either can hold a user name and token.
  bad="origin's URL is not a github.com repository as owner/name (https://github.com/, ssh://git@github.com/ or git@github.com:, then owner/name and nothing else); nothing fetched"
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
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; nothing fetched" ;; esac
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      case "https://github.com/$mg_slug.git" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites https://github.com/$mg_slug.git with a url.<base>.insteadOf or pushInsteadOf in $f; nothing fetched" ;;
      esac
      case "$url" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites origin's URL with a url.<base>.insteadOf or pushInsteadOf in $f; nothing fetched" ;;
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
    case "$?" in 0 | 1) ;; *) mg_die "could not read $f; nothing fetched" ;; esac
    while IFS= read -r entry; do
      case "${entry%%$'\t'*}" in
        *.extraheader) mg_die "the repository's config sets an HTTP header (http.extraHeader) in $f, which mentat-git fetch refuses; nothing fetched" ;;
        *.cookiefile) mg_die "the repository's config sets an HTTP cookie file (http.cookieFile) in $f, which mentat-git fetch refuses; nothing fetched" ;;
      esac
    done <<<"$entries"
  done
}

# mg_fetch_failed <what git was doing>: refuses after git could not read origin, with a line
# naming the agent's Keychain item, told by what github.com asked of the credential helper.
mg_item=""
mg_fetch_failed() {
  if [ -e "$mg_tmp/offered" ]; then
    mg_die "github.com refused the read-only token in $mg_item while git $1 (the token is rejected or expired, or cannot read $mg_slug); nothing fetched"
  elif [ -e "$mg_tmp/asked" ]; then
    mg_die "github.com asked for a credential for $mg_slug (a private repository) while git $1, and $mg_item is missing or holds no token; nothing fetched"
  fi
  mg_die "git could not reach $mg_slug on github.com while it $1, and github.com did not ask for the token in $mg_item (git's error above); nothing fetched"
}

mg_fetch() {
  local home=$1 agent=$2 here repo url helper advert def cur
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_list_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_origin
  mg_no_http_credential
  url=https://github.com/$mg_slug.git
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"

  # The credential helper, git's only one: for https github.com alone, it reads the token from
  # the Keychain, with no HOME so security finds the account's own keychains, and gives it to
  # git through git's pipe, so the token is in no file, argument or environment variable. It
  # notes that it was asked, and that it gave a token, for mg_fetch_failed.
  helper=$mg_tmp/credential-helper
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

  # Origin's default branch, as github.com reports it.
  advert=$(mg_git ls-remote --symref "$url" HEAD) || mg_fetch_failed "read origin's default branch"
  def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -z "$def" ] || ! mg_git check-ref-format "refs/heads/$def" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug (it may have no branches); nothing fetched"
  fi

  # Branches only, into origin's remote-tracking refs, all or none; git's output to standard error.
  mg_git fetch --atomic --no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance \
    "$url" '+refs/heads/*:refs/remotes/origin/*' >&2 || mg_fetch_failed "fetched its branches"
  mg_git rev-parse -q --verify "refs/remotes/origin/$def^{commit}" >/dev/null ||
    mg_die "fetched $mg_slug, but not its default branch $def, so origin's default branch is not recorded"
  cur=$(mg_git symbolic-ref -q refs/remotes/origin/HEAD) || cur=""
  if [ "$cur" != "refs/remotes/origin/$def" ]; then
    mg_git symbolic-ref -m "mentat-git fetch: origin's default branch" refs/remotes/origin/HEAD "refs/remotes/origin/$def" ||
      mg_die "fetched $mg_slug, but could not record its default branch $def as origin/HEAD"
  fi
  mg_cleanup
  printf 'mentat-git: fetched %s into refs/remotes/origin/, its default branch %s\n' "$mg_slug" "$def"
}

mentat_git() {
  local home=$1
  shift
  umask 022
  unset CDPATH
  case "$home" in /*) ;; *) mg_die "the account's home folder could not be found; nothing changed" ;; esac
  case "${1:-}" in
    commit)
      [ $# -eq 2 ] && [ -n "$2" ] || mg_die "$mg_usage" 64
      mg_commit "$home" "$2" ;;
    worktree)
      { [ $# -eq 2 ] || { [ $# -eq 4 ] && [ "$3" = --agent ] && [ -n "$4" ]; }; } && [ -n "$2" ] || mg_die "$mg_usage" 64
      [ $# -eq 2 ] || mg_valid_agent "$4" ||
        mg_die "$4 is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
      mg_worktree "$home" "$2" "${4:-}" ;;
    fetch)
      [ $# -eq 3 ] && [ "$2" = --agent ] && [ -n "$3" ] || mg_die "$mg_usage" 64
      mg_valid_agent "$3" ||
        mg_die "$3 is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
      mg_fetch "$home" "$3" ;;
    *) mg_die "$mg_usage" 64 ;;
  esac
}
