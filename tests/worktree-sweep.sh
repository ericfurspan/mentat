#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat worktree sweep` and the sweep `mentat worktree branch` runs,
# through bin/mentat on real git checkouts at paths with spaces: a bare origin, branches
# merged into main by real merge commits, and worktrees under the main checkout's
# .claude/worktrees. lsof is a stub on PATH (it lists the working directories a case names,
# fails, or runs the real lsof), and a git wrapper on PATH can move or check out a branch
# while the sweep reads origin's merges, between its checks and its deletes. Prints
# PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
root=$(cd -P "$root" && pwd -P)
sleeper=""
trap '[ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null; rm -rf "$root"' EXIT
export STUB="$root/stub"
mkdir -p "$STUB" "$root/bin" "$root/home"
failures=0
check() { if eval "$2"; then printf 'PASS: worktree sweep %s\n' "$1"; else printf 'FAIL: worktree sweep %s\n' "$1"; failures=$((failures + 1)); fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$root/home"
export GIT_CEILING_DIRECTORIES="$root"

real_git=$(command -v git)
real_lsof=$(command -v lsof || true)
export REAL_GIT=$real_git REAL_LSOF=$real_lsof
# lsof: the real one with $STUB/lsof_real; failing with $STUB/lsof_fail; else the working
# directories listed in $STUB/lsof_cwd, one per line, as lsof -F n prints them.
cat >"$root/bin/lsof" <<'STUBEOF'
#!/usr/bin/env bash
[ ! -f "$STUB/lsof_real" ] || exec "$REAL_LSOF" "$@"
[ ! -f "$STUB/lsof_fail" ] || { echo "lsof: test failure" >&2; exit 1; }
[ "$*" = "-nP -F n -d cwd" ] || { echo "lsof stub: unexpected arguments: $*" >&2; exit 1; }
[ -f "$STUB/lsof_cwd" ] || exit 0
i=100
while IFS= read -r d; do i=$((i + 1)); printf 'p%s\nfcwd\nn%s\n' "$i" "$d"; done <"$STUB/lsof_cwd"
STUBEOF
# git: the real one, except that when the sweep reads origin's merges (rev-list
# --first-parent), it first moves the branch named in $STUB/move_branch to a new commit, or
# checks out the branch named in $STUB/checkout_branch in a worktree outside .claude, or
# commits (nothing changed) in, or detaches, the worktree named in $STUB/commit_in or
# $STUB/detach_in, or fails with $STUB/fail_revlist.
cat >"$root/bin/git" <<'STUBEOF'
#!/usr/bin/env bash
case " $* " in
  *" rev-list --first-parent "*)
    [ ! -f "$STUB/fail_revlist" ] || { echo "git: test failure" >&2; exit 1; }
    if [ -f "$STUB/move_branch" ]; then
      b=$(cat "$STUB/move_branch")
      c=$("$REAL_GIT" commit-tree -p "refs/heads/$b" -m moved "refs/heads/$b^{tree}") &&
        "$REAL_GIT" update-ref "refs/heads/$b" "$c" || exit 1
    fi
    if [ -f "$STUB/checkout_branch" ]; then
      b=$(cat "$STUB/checkout_branch")
      "$REAL_GIT" worktree add -q "$STUB/elsewhere $b" "$b" >/dev/null 2>&1 || exit 1
    fi
    [ ! -f "$STUB/commit_in" ] || "$REAL_GIT" -C "$(cat "$STUB/commit_in")" commit -q --allow-empty -m advanced || exit 1
    [ ! -f "$STUB/detach_in" ] || "$REAL_GIT" -C "$(cat "$STUB/detach_in")" checkout -q --detach || exit 1
    ;;
esac
exec "$REAL_GIT" "$@"
STUBEOF
chmod +x "$root/bin/lsof" "$root/bin/git"
export PATH="$root/bin:$PATH"

# An origin, a seed clone that merges on main as GitHub would, and the main checkout W (a
# clone). main ignores *.log, so a worktree can hold an ignored file.
O="$root/the origin.git" SEED="$root/seed" W="$root/main checkout"
git init -q --bare -b main "$O"
git init -q -b main "$SEED"
git -C "$SEED" remote add origin "$O"
(cd "$SEED" && printf '*.log\n' >.gitignore && printf 'a\n' >file.txt && git add -A && git commit -qm one && git push -q origin HEAD:main) || exit 1
git clone -q "$O" "$W" || exit 1
mkdir -p "$W/.claude/worktrees"
printf '.claude/\n' >>"$W/.git/info/exclude"

n=0
# make [wt|branch] [<folder>]: a fresh branch from origin/main with one commit of its own,
# pushed to origin; with wt, made in a worktree at W/.claude/worktrees/<folder> (by default
# "item <n>"). Sets B (the branch), P (the worktree's path) and OID (the branch's tip).
make() {
  n=$((n + 1)) B="feat/item-$n" P="$W/.claude/worktrees/${2:-item $n}"
  if [ "$1" = wt ]; then
    git -C "$W" fetch -q origin && git -C "$W" branch -q --no-track "$B" origin/main || exit 1
    git -C "$W" worktree add -q "$P" "$B" && printf '%s\n' "$n" >"$P/item-$n.txt" &&
      git -C "$P" add "item-$n.txt" && git -C "$P" commit -q -m "work $n" || exit 1
    git -C "$W" push -q origin "refs/heads/$B:refs/heads/$B" || exit 1
  else
    (cd "$SEED" && git fetch -q origin && git checkout -q -B "$B" origin/main && printf '%s\n' "$n" >"item-$n.txt" &&
      git add "item-$n.txt" && git commit -q -m "work $n" && git push -q origin "HEAD:refs/heads/$B" && git checkout -q main) || exit 1
    git -C "$W" fetch -q origin && git -C "$W" branch -q --no-track "$B" "origin/$B" || exit 1
  fi
  OID=$(git -C "$W" rev-parse "refs/heads/$B")
}
# merge [squash] [keep]: merges branch B into origin's main from the seed, with a merge
# commit (or squashed), then deletes the remote branch unless told to keep it.
merge() {
  (cd "$SEED" && git fetch -q origin && git reset -q --hard origin/main) || exit 1
  if [ "${1:-}" = squash ]; then
    (cd "$SEED" && git merge -q --squash "origin/$B" >/dev/null && git commit -qm "squash $B") || exit 1
  else
    (cd "$SEED" && git merge -q --no-ff -m "Merge $B" "origin/$B") || exit 1
  fi
  git -C "$SEED" push -q origin HEAD:main || exit 1
  case " $* " in *" keep "*) ;; *) git -C "$SEED" push -q origin --delete "$B" || exit 1 ;; esac
}
reset_stub() { rm -f "$STUB"/lsof_* "$STUB/move_branch" "$STUB/checkout_branch" "$STUB/fail_revlist" "$STUB/commit_in" "$STUB/detach_in"; }
# sweep [args] from directory $CWD (W by default); stdout and stderr in $root/out.
run() { local d=${CWD:-$W}; (cd "$d" && "$mentat" worktree sweep "$@" >"$root/out" 2>&1); echo $?; }
said() { grep -qF -- "$1" "$root/out"; }
has_branch() { git -C "$W" show-ref --verify --quiet "refs/heads/$1"; }
listed_wt() { git -C "$W" worktree list --porcelain | grep -qxF "worktree $1"; }
has_wt() { [ -d "$1" ] && listed_wt "$1"; }
kept() { has_wt "$P" && has_branch "$B"; }
# list_says <path or "branch <b>"> <reason words>: --list names it as kept, with the reason.
list_says() { run --list >/dev/null && grep -F -- "kept $1: " "$root/out" | grep -qF -- "$2"; }

# a. All conditions hold: the worktree goes, then its branch and its branch config.
reset_stub
make wt; merge
git -C "$W" config "branch.$B.description" "invented note"
rc=$(run)
check "a. merged, idle and clean: exit 0, worktree and branch removed, config gone, each said" '[ "$rc" = 0 ] && [ ! -e "$P" ] && ! listed_wt "$P" && ! has_branch "$B" &&
  ! git -C "$W" config --get "branch.$B.description" >/dev/null && said "removed the worktree at $P" && said "deleted branch $B"'
A_B=$B

# b. Ignored files present: kept, with the reason.
reset_stub
make wt; merge
printf 'x\n' >"$P/notes.log"
rc=$(run)
check "b. ignored files: exit 0, worktree and branch kept, said why" '[ "$rc" = 0 ] && kept && said "kept $P: " && list_says "$P" "ignored files"'
B_P=$P B_B=$B

# Untracked and modified files are kept too.
reset_stub
make wt; merge
printf 'y\n' >"$P/new.txt"
rc=$(run)
check "an untracked file: kept" '[ "$rc" = 0 ] && kept && list_says "$P" "uncommitted"'
make wt; merge
printf 'b\n' >"$P/file.txt"
rc=$(run)
check "a modified file: kept" '[ "$rc" = 0 ] && kept && list_says "$P" "uncommitted"'

# c. A process inside: kept (one lsof scan names its working directory there).
reset_stub
make wt "in use"; merge
mkdir -p "$P/sub dir"
printf '%s\n' "/elsewhere" "$P/sub dir" >"$STUB/lsof_cwd"
rc=$(run)
check "c. a process with its working directory inside: kept" '[ "$rc" = 0 ] && kept && list_says "$P" "in use"'
check "c. a process in a folder whose name only starts with it does not count" 'printf "%s\n" "$P-other" >"$STUB/lsof_cwd" && [ "$(run)" = 0 ] && ! has_wt "$P" && ! has_branch "$B"'
# The same with the real lsof and a real process inside.
if [ -n "$real_lsof" ]; then
  reset_stub
  make wt "real process"; merge
  (cd "$P" && exec sleep 60) &
  sleeper=$!
  touch "$STUB/lsof_real"
  sleep 1
  rc=$(run)
  check "c. a real process inside, seen by the real lsof: kept" '[ "$rc" = 0 ] && kept && said "kept $P: "'
  kill "$sleeper" 2>/dev/null; wait "$sleeper" 2>/dev/null; sleeper=""
  rc=$(run)
  check "c. once the process ends, the real lsof sees none: removed" '[ "$rc" = 0 ] && ! has_wt "$P" && ! has_branch "$B"'
else
  check "c. the real lsof is installed for the real-process case" 'false'
fi

# d. Locked: kept.
reset_stub
make wt; merge
git -C "$W" worktree lock "$P"
rc=$(run)
check "d. locked: kept" '[ "$rc" = 0 ] && kept && list_says "$P" "locked"'

# e. Squash-merged: not removed (not a merge commit's second parent).
reset_stub
make wt; merge squash
rc=$(run)
check "e. squash-merged: kept, said not merged by a merge commit" '[ "$rc" = 0 ] && kept && list_says "$P" "not merged by a merge commit"'

# Merged by a merge commit, but the merge commit is not on main's first-parent line: kept.
reset_stub
make wt; E_B=$B E_P=$P E_OID=$OID
(cd "$SEED" && git fetch -q origin && git checkout -q -b side origin/main && git merge -q --no-ff -m "side merge" "origin/$E_B" &&
  git checkout -q main && git reset -q --hard origin/main && git commit -q --allow-empty -m "on main" &&
  git merge -q --no-ff -m "Merge side" side && git push -q origin HEAD:main && git push -q origin --delete "$E_B") || exit 1
B=$E_B P=$E_P
rc=$(run)
check "a merge only off main's first-parent line: kept" '[ "$rc" = 0 ] && kept'

# f. A merged branch checked out outside .claude/worktrees: kept, worktree and branch.
reset_stub
make branch; merge
F_P="$root/outside wt"
git -C "$W" worktree add -q "$F_P" "$B"
rc=$(run)
check "f. merged branch checked out outside .claude/worktrees: kept" '[ "$rc" = 0 ] && has_wt "$F_P" && has_branch "$B" && list_says "branch $B" "outside"'

# g. A branch with no worktree: deleted when its remote branch is gone, kept when present.
reset_stub
make branch; merge
G1=$B
git -C "$W" config "branch.$G1.remote" origin
make branch; merge keep
G2=$B
rc=$(run)
check "g. branch with no worktree, remote branch gone: deleted, with its config" '[ "$rc" = 0 ] && ! has_branch "$G1" && ! git -C "$W" config --get "branch.$G1.remote" >/dev/null && said "deleted branch $G1"'
check "g. branch with no worktree, remote branch present: kept" 'has_branch "$G2" && list_says "branch $G2" "origin/$G2 still exists"'
check "the default branch main is never deleted" 'has_branch main'

# h. A record whose folder is gone: kept, record and branch.
reset_stub
make wt; merge
rm -rf "$P"
rc=$(run)
check "h. record whose folder is gone: record and branch kept" '[ "$rc" = 0 ] && listed_wt "$P" && has_branch "$B" && list_says "$P" "folder is gone"'

# i. The checkout the sweep runs in: kept.
reset_stub
make wt; merge
rc=$(CWD=$P run)
check "i. the checkout the sweep runs in: kept" '[ "$rc" = 0 ] && kept && (CWD=$P list_says "$P" "runs in")'

# A worktree with another worktree inside it: kept.
reset_stub
make wt; merge
OUTER_P=$P OUTER_B=$B
make wt "item $((n + 1))"
git -C "$W" worktree remove "$P"
git -C "$W" worktree add -q "$OUTER_P/inner" "$B"
rc=$(run)
check "a worktree with another inside: kept" '[ "$rc" = 0 ] && has_wt "$OUTER_P" && has_branch "$OUTER_B" && list_says "$OUTER_P" "inside"'

# j. lsof missing or failing: no worktree removed, a branch with no worktree still deleted.
reset_stub
make wt; merge
J_P=$P J_B=$B
make branch; merge
J_BR=$B
touch "$STUB/lsof_fail"
rc=$(run)
check "j. lsof failing: worktree kept, branch with no worktree deleted" '[ "$rc" = 0 ] && has_wt "$J_P" && has_branch "$J_B" && ! has_branch "$J_BR" && said "lsof"'
reset_stub
make branch; merge
J_BR=$B
mv "$root/bin/lsof" "$root/lsof.off"
nolsof=$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxE '/usr/sbin|/sbin' | paste -sd : -)
if PATH=$nolsof command -v lsof >/dev/null; then
  check "j. lsof can be hidden from PATH" 'false'
else
  rc=$( (cd "$W" && PATH=$nolsof "$mentat" worktree sweep >"$root/out" 2>&1); echo $?)
  check "j. lsof missing: worktree kept, branch with no worktree deleted" '[ "$rc" = 0 ] && has_wt "$J_P" && has_branch "$J_B" && ! has_branch "$J_BR" && said "lsof"'
fi
mv "$root/lsof.off" "$root/bin/lsof"
rc=$(run)
check "j. with lsof back, that worktree goes" '[ "$rc" = 0 ] && ! has_wt "$J_P" && ! has_branch "$J_B"'

# k. Between the checks and the delete, the tip moves or the branch is checked out elsewhere:
# not deleted.
reset_stub
make branch; merge
K1=$B
printf '%s' "$K1" >"$STUB/move_branch"
rc=$(run)
check "k. tip moved after the check: branch not deleted" '[ "$rc" = 0 ] && has_branch "$K1" && [ "$(git -C "$W" rev-parse "refs/heads/$K1^")" = "$OID" ]'
reset_stub
make branch; merge
K2=$B
printf '%s' "$K2" >"$STUB/checkout_branch"
rc=$(run)
check "k. checked out elsewhere after the check: branch not deleted" '[ "$rc" = 0 ] && has_branch "$K2" && listed_wt "$STUB/elsewhere $K2"'
reset_stub
# Its worktree, still clean, advances its branch or is detached after the read: kept.
make wt; merge
printf '%s' "$P" >"$STUB/commit_in"
rc=$(run)
check "k. a clean worktree whose branch advanced after the read: kept" '[ "$rc" = 0 ] && kept && said "kept $P: " && [ "$(git -C "$W" rev-parse "refs/heads/$B^")" = "$OID" ]'
reset_stub
make wt; merge
printf '%s' "$P" >"$STUB/detach_in"
rc=$(run)
check "k. a clean worktree detached after the read: worktree and branch kept" '[ "$rc" = 0 ] && kept && said "kept $P: "'
reset_stub
# A branch no worktree has checked out, but another worktree is rebasing or bisecting it
# (its HEAD detached meanwhile): kept.
make branch; merge
REB_B=$B REB_P="$root/rebasing wt"
git -C "$W" worktree add -q "$REB_P" "$REB_B" && (cd "$REB_P" && git rebase -q --exec false HEAD~1 >/dev/null 2>&1)
[ -f "$(git -C "$REB_P" rev-parse --absolute-git-dir)/rebase-merge/head-name" ] || exit 1
make branch; merge
BIS_B=$B BIS_P="$root/bisecting wt"
git -C "$W" worktree add -q "$BIS_P" "$BIS_B" && git -C "$BIS_P" bisect start >/dev/null && git -C "$BIS_P" checkout -q --detach || exit 1
rc=$(run)
check "k. a branch another worktree is rebasing: kept" '[ "$rc" = 0 ] && has_branch "$REB_B" && list_says "branch $REB_B" "in progress"'
check "k. a branch another worktree is bisecting: kept" 'has_branch "$BIS_B" && list_says "branch $BIS_B" "in progress"'

# l. Made by mentat-git (its agent record in the worktree's own git record): kept, never read.
make wt; merge
L_P=$P L_B=$B
printf 'agent invented-agent\nbranch refs/heads/%s\n' "$B" >"$(git -C "$P" rev-parse --absolute-git-dir)/mentat-agent"
printf 'x\n' >"$P/notes.log"
rc=$(run)
check "l. made by mentat-git: kept" '[ "$rc" = 0 ] && kept && list_says "$P" "mentat-git"'
make wt; merge
git config --file "$(git -C "$P" rev-parse --absolute-git-dir)/config.worktree" core.symlinks false
rc=$(run)
check "l. made by mentat-git with no agent (its core.symlinks false config): kept" '[ "$rc" = 0 ] && kept && list_says "$P" "mentat-git"'
make branch; merge
mkdir -p "$W/.git/mentat-owners/feat"
printf 'agent invented-agent\n' >"$W/.git/mentat-owners/$B"
rc=$(run)
check "l. a branch mentat-git owns, with no worktree: kept" '[ "$rc" = 0 ] && has_branch "$B" && list_says "branch $B" "mentat-git"'

# m. Detached: kept.
make wt; merge
M_TIP=$OID
git -C "$P" checkout -q --detach
rc=$(run)
check "m. detached: worktree kept" '[ "$rc" = 0 ] && has_wt "$P" && list_says "$P" "detached"'

# A clean worktree with a populated submodule (git worktree remove refuses it): kept, in
# --list too.
SUB="$root/sub repo"
git init -q -b main "$SUB" && (cd "$SUB" && printf 's\n' >s.txt && git add s.txt && git commit -qm sub) || exit 1
make wt; merge
(cd "$P" && git -c protocol.file.allow=always submodule add -q "$SUB" "the sub" && git commit -qm "add sub" && git push -q origin HEAD) || exit 1
merge
git -C "$W" fetch -q --prune origin
check "a clean worktree with a populated submodule: --list keeps it, says why" 'list_says "$P" "has submodules" && ! said "would remove the worktree at $P"'
rc=$(run)
check "a clean worktree with a populated submodule: kept, says why" '[ "$rc" = 0 ] && kept && said "kept $P: has submodules"'

# --list changes nothing, fetches nothing (so it reads origin as last fetched), and
# names what would go.
make wt; merge
LIST_P=$P LIST_B=$B
rc=$(run --list)
check "--list fetches nothing: before a fetch, the merge on origin is not seen" '[ "$rc" = 0 ] && kept && list_says "$P" "not merged by a merge commit on origin/main"'
git -C "$W" fetch -q --prune origin
before=$(git -C "$W" for-each-ref; git -C "$W" worktree list --porcelain)
rc=$(run --list)
after=$(git -C "$W" for-each-ref; git -C "$W" worktree list --porcelain)
check "--list: exit 0, nothing changed, names what would go and what stays" '[ "$rc" = 0 ] && [ "$before" = "$after" ] && kept &&
  said "would remove the worktree at $P" && said "kept $B_P: "'
check "--list names no worktree outside .claude/worktrees" '! grep -qF "kept $F_P:" "$root/out"'
rc=$(run)
check "after --list, the sweep removes it" '[ "$rc" = 0 ] && ! has_wt "$LIST_P" && ! has_branch "$LIST_B"'

# n. No default branch known: exit 2, nothing done.
make wt; merge
git -C "$O" update-ref --no-deref HEAD "$(git -C "$O" rev-parse main)" && git -C "$W" remote set-head origin -d || exit 1
git -C "$W" config remote.origin.followRemoteHEAD never || exit 1
rc=$(run)
check "n. no default branch known: exit 2, nothing removed, said so" '[ "$rc" = 2 ] && kept && said "default branch" && ! said "kept "'
before=$(git -C "$W" for-each-ref; git -C "$W" worktree list --porcelain)
rc=$(run --list)
after=$(git -C "$W" for-each-ref; git -C "$W" worktree list --porcelain)
check "n. --list with no default branch known: exit 2, nothing changed, each worktree here named as kept, why" '[ "$rc" = 2 ] && [ "$before" = "$after" ] &&
  said "kept $P: no default branch known" && said "kept $B_P: no default branch known" && ! grep -qF "kept $F_P:" "$root/out"'
git -C "$O" symbolic-ref HEAD refs/heads/main
git -C "$W" remote set-head origin main >/dev/null
git -C "$W" config --unset remote.origin.followRemoteHEAD
rc=$(run)
check "n. with the default branch back, that worktree goes" '[ "$rc" = 0 ] && ! has_wt "$P" && ! has_branch "$B"'

# The fetch fails: exit 2, nothing done.
make wt; merge
git -C "$W" remote set-url origin "$root/gone.git"
rc=$(run)
git -C "$W" remote set-url origin "$O"
check "the fetch fails: exit 2, nothing removed" '[ "$rc" = 2 ] && kept && said "fetch"'

# mentat worktree branch fetches with --prune and sweeps after its fetch, before it makes the
# branch, in one line; a sweep failure never fails it.
bw() { (cd "$W" && "$mentat" worktree branch "$1" >"$root/out" 2>&1); echo $?; }
git -C "$SEED" push -q origin HEAD:refs/heads/stale-one
git -C "$W" fetch -q origin
git -C "$SEED" push -q origin --delete stale-one
rc=$(bw "feat/new-a")
check "branch: exit 0, the merged worktree swept first, in one line, then the branch made" '[ "$rc" = 0 ] && ! has_wt "$P" && ! has_branch "$B" && has_branch "feat/new-a" &&
  [ "$(grep -c "sweep" "$root/out")" = 1 ] && [ "$(sed -n 1p "$root/out" | grep -c "sweep")" = 1 ] && said "made branch feat/new-a"'
check "branch: the fetch prunes a remote branch origin deleted" '! git -C "$W" show-ref --verify --quiet refs/remotes/origin/stale-one'
make wt; merge
touch "$STUB/fail_revlist"
rc=$(bw "feat/new-b")
check "branch: the sweep failing still makes the branch (exit 0), the failure said in one line" '[ "$rc" = 0 ] && has_branch "feat/new-b" && kept && [ "$(grep -c "sweep" "$root/out")" = 1 ]'
reset_stub

# Usage.
for args in "--bad" "--list extra" "x"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$(run $args)
  check "usage error (exit 64) for: mentat worktree sweep $args" '[ "$rc" = 64 ] && said "usage: mentat worktree sweep [--list]"'
done
rc=$("$mentat" nonsense >/dev/null 2>"$root/err"; echo $?)
check "mentat's usage names mentat worktree sweep" '[ "$rc" = 64 ] && grep -qF "| mentat worktree sweep [--list]" "$root/err"'

[ "$failures" -eq 0 ]
