# shellcheck shell=bash
# mentat takeover: checks a handed-over item's branch against its hand-over record, as the
# mentat-lead module's lead skill uses it. Sourced by bin/mentat.

takeover_usage="usage: mentat takeover [--idle <minutes>] <branch> <head>"

# Prints one difference and counts it in the calling takeover_command's diffs.
takeover_diff() { printf '%s\n' "$1"; diffs=$((diffs + 1)); }

# mentat takeover [--idle <minutes>] <branch> <head>: read-only, after the caller fetches origin with pruning
# (git fetch --prune origin), so a branch deleted there is missing here too. 0 when
# origin/<branch> is at <head> (a full commit id) and no worktree on the branch, nor the
# local branch where no worktree with a folder has it, holds uncommitted or unpushed work; 1, printing each
# difference, when not; 2 when the repository cannot be read; 64 on usage errors. Reads only
# refs/remotes/origin/<branch> as last fetched and never fetches; changes no ref or worktree.
# With origin's branch missing, unpushed commits are counted beyond <head>, or said to be
# beyond comparison where this repository lacks <head>. With --idle <minutes> (1 to 9999999),
# origin's branch tip committed within that many minutes of now (its committer date, or one
# in the future) is a difference too.
takeover_command() {
  local branch head origin_ref origin_at="" base="" base_name list line path="" wt_b="" wt_path st tip n diffs=0 seen=0 gone=0 uncompared=0
  local idle="" committed age
  if [ "${1:-}" = --idle ]; then
    [ $# -ge 2 ] || die "$takeover_usage" 64
    case "$2" in '' | 0* | *[!0-9]* | ????????*) die "$takeover_usage (<minutes> is a whole number from 1 to 9999999)" 64 ;; esac
    idle=$2
    shift 2
  fi
  [ $# -eq 2 ] || die "$takeover_usage" 64
  branch=$1 head=$2
  wt_hex "$head" || die "$takeover_usage (<head> is a full commit id)" 64
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "$takeover_usage (not a branch name: $branch)" 64
  git rev-parse --git-dir >/dev/null 2>&1 || die "could not read the repository" 2
  origin_ref="refs/remotes/origin/$branch"

  if git show-ref --verify --quiet "$origin_ref"; then
    origin_at=$(git rev-parse --verify -q "$origin_ref^{commit}") || die "could not read $origin_ref" 2
    [ "$origin_at" = "$head" ] || takeover_diff "origin/$branch is at $origin_at, not $head"
    if [ -n "$idle" ]; then
      committed=$(git log -1 --format=%ct "$origin_at") || die "could not read $origin_ref" 2
      age=$(($(date +%s) - committed))
      if [ "$age" -lt 0 ]; then
        takeover_diff "origin/$branch was committed in the future, within the idle period of $idle minute(s)"
      elif [ "$age" -lt $((idle * 60)) ]; then
        takeover_diff "origin/$branch was committed $((age / 60)) minute(s) ago, within the idle period of $idle minute(s)"
      fi
    fi
    base=$origin_at base_name="origin/$branch"
  else
    takeover_diff "origin/$branch is missing (fetch origin first; never pushed or deleted)"
    # Unpushed commits are then counted beyond the recorded head, where this repository has it.
    if base=$(git rev-parse --verify -q "$head^{commit}"); then base_name=$head; else base=""; fi
  fi

  # Each worktree on the branch, from git's own list; a blank line ends each entry.
  list=$(git worktree list --porcelain && printf x) || die "could not list the worktrees" 2
  list=${list%x}
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) path=${line#worktree } wt_b="" ;;
      "branch "*) wt_b=${line#branch } ;;
      "")
        if [ -n "$path" ] && [ "$wt_b" = "refs/heads/$branch" ]; then
          wt_path=$path
          if [ ! -d "$wt_path" ]; then
            takeover_diff "worktree $wt_path on $branch is missing its folder"
            gone=1
          else
            seen=1
            st=$(git -C "$wt_path" --no-optional-locks status --porcelain --untracked-files=normal -- ':(exclude).claude/worktrees' && printf x) ||
              die "could not read the worktree: $wt_path" 2
            st=${st%x}
            st=${st%$'\n'}
            if [ -n "$st" ]; then
              takeover_diff "worktree $wt_path on $branch holds uncommitted changes:"
              printf '%s\n' "$st" | sed 's/^/  /'
            fi
            if [ -n "$base" ]; then
              tip=$(git -C "$wt_path" rev-parse --verify -q HEAD) || die "could not read the worktree: $wt_path" 2
              n=$(git rev-list --count "$base..$tip") || die "could not read the worktree: $wt_path" 2
              [ "$n" = 0 ] || takeover_diff "worktree $wt_path on $branch holds $n commit(s) not on $base_name"
            else
              uncompared=1
            fi
          fi
        fi
        path="" wt_b=""
        ;;
    esac
  done <<<"$list"

  # A local branch no worktree with a folder has, with commits origin's branch (or the recorded
  # head) lacks; counted once however many worktree records on it lost their folders.
  if [ "$seen" = 0 ] && git show-ref --verify --quiet "refs/heads/$branch"; then
    if [ -n "$base" ]; then
      n=$(git rev-list --count "$base..refs/heads/$branch") || die "could not read the local branch $branch" 2
      if [ "$n" = 0 ]; then
        :
      elif [ "$gone" = 1 ]; then
        takeover_diff "local branch $branch, whose worktree folder is missing, holds $n commit(s) not on $base_name"
      else
        takeover_diff "local branch $branch, on no worktree, holds $n commit(s) not on $base_name"
      fi
    else
      uncompared=1
    fi
  fi
  [ "$uncompared" = 0 ] ||
    takeover_diff "unpushed commits on $branch could not be compared: origin/$branch is missing and $head is not in this repository"

  if [ "$diffs" -gt 0 ]; then return 1; fi
  printf 'origin/%s is at %s; no worktree or local branch on it holds uncommitted or unpushed work\n' "$branch" "$head"
}
