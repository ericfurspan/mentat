#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for mentat-git commit, worktree, fetch, merge, combine, remove and cleanup (bin/mentat-git, lib/mentat-git.sh and lib/mentat-git/), on real git
# repositories at paths with spaces. The caller's environment is tested through the entry
# file alone, which reads the real account's checkouts folder setting and so refuses every invented
# repository: a hostile environment must still end in that refusal, with no marker file
# made and nothing changed. The other cases run lib/mentat-git.sh's mentat_git with an
# invented account home, under env -i and the entry's own fixed PATH, with a stub gitleaks
# put first. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
entry=$root/bin/mentat-git
failures=0
check() { if eval "$2"; then printf 'PASS: mentat-git %s\n' "$1"; else printf 'FAIL: mentat-git %s\n' "$1"; failures=$((failures + 1)); fi; }

base=$(mktemp -d) || exit 1
base=$(cd -P "$base" && pwd -P) || exit 1
trap 'rm -rf "$base"' EXIT
tmp="$base/with space"
mkdir -p "$tmp/stub" "$tmp/testhome" || exit 1
# The test's own git: no global or system config, no hooks path from an agent's shell.
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE MENTAT_OWN_HOOK MENTAT_GIT_HOOKS_DIR XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$tmp/testhome"
export GIT_AUTHOR_NAME=Setup GIT_AUTHOR_EMAIL=setup@example.test GIT_COMMITTER_NAME=Setup GIT_COMMITTER_EMAIL=setup@example.test
fixed=$(sed -n '1s/^.* PATH=\([^ ]*\) .*$/\1/p' "$entry")
marker="$tmp/marker"

# gitleaks: a stub that records each run (its TMPDIR and HOME, and the GITLEAKS_CONFIG it
# sees with that file's contents) and finds stubmatchedtext in its stdin, as the real one
# finds a secret.
cat >"$tmp/stub/gitleaks" <<EOF
#!/bin/bash
calls=$(printf '%q' "$tmp/stub/calls")
configs=$(printf '%q' "$tmp/stub/configs")
printf '%s|%s\n' "\$TMPDIR" "\$HOME" >>"\$calls"
{ printf 'GITLEAKS_CONFIG=%s\n' "\${GITLEAKS_CONFIG-(unset)}"
  cat -- "\${GITLEAKS_CONFIG:-/nonexistent}" 2>/dev/null || echo '(unreadable)'
  echo --; } >>"\$configs"
report="" code=1
while [ \$# -gt 0 ]; do
  case "\$1" in --report-path) report=\$2; shift ;; --exit-code) code=\$2; shift ;; esac
  shift
done
line=\$(grep -n stubmatchedtext | head -n 1 | cut -d: -f1)
if [ -z "\$line" ]; then echo '[]' >"\$report"; exit 0; fi
printf '[{"RuleID":"stub-rule","StartLine":%s}]\n' "\$line" >"\$report"
exit "\$code"
EOF
chmod +x "$tmp/stub/gitleaks"
# A program that only makes the marker, for config and hooks that would run one.
printf '#!/bin/sh\n: >%s\n' "$(printf '%q' "$marker")" >"$tmp/stub/mark"
chmod +x "$tmp/stub/mark"
# The same, on a path with no space, for config values git runs through a shell.
prog=$base/mark
cp "$tmp/stub/mark" "$prog"

# fresh: a repository at $repo (main, with origin/HEAD naming main) and a worktree $wt on
# feat/x; an invented account home $home whose settings file's MENTAT_CHECKOUTS_FOLDER names $tmp/r, the folder $repo is in,
# and whose ~/.gitconfig gives an identity. cfset <value> sets that key to another value.
fresh() {
  rm -rf "$tmp/r" "$marker" "$tmp/stub/calls" "$tmp/stub/configs"
  repo="$tmp/r/main repo" home="$tmp/r/account home"
  common=$repo/.git
  mkdir -p "$home/.config/mentat" "$tmp/r/out" || exit 1
  git init -q -b main "$repo" || exit 1
  printf 'kept\n' >"$repo/kept.txt"
  printf '*.repoignored\n' >"$repo/.gitignore"
  git -C "$repo" add -A && git -C "$repo" commit -q -m first || exit 1
  git -C "$repo" update-ref refs/remotes/origin/main HEAD || exit 1
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main || exit 1
  wt="$repo/.claude/worktrees/wt one"
  git -C "$repo" worktree add -q -b feat/x "$wt" || exit 1
  gitdir=$common/worktrees/$(basename "$(git -C "$wt" rev-parse --git-dir)")
  jq -n --arg f "$tmp/r" '{MENTAT_CHECKOUTS_FOLDER: $f}' >"$home/.config/mentat/config.json" || exit 1
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n' >"$home/.gitconfig"
}
cfset() {
  jq --arg f "$1" '.MENTAT_CHECKOUTS_FOLDER = $f' "$home/.config/mentat/config.json" >"$tmp/cfset.json" &&
    mv "$tmp/cfset.json" "$home/.config/mentat/config.json"
}

# state: what a refused run must leave as it was: the index's bytes, HEAD, the branch, every
# ref, the git directory's top entries (no temporary folder or lock left), the worktree's git
# folder, every object file of the repository, and the worktree's files but for .mentat-stage
# (the sandbox's own folder, which stage writes and the c cases check on their own).
state() {
  { shasum "$gitdir/index" || echo no index
    git -C "$repo" for-each-ref
    cat "$gitdir/HEAD"
    ls -A "$common" "$gitdir"
    (cd "$common/objects" && find . | LC_ALL=C sort)
    (cd "$wt" && find . -path ./.git -prune -o -path ./.mentat-stage -prune -o -print | LC_ALL=C sort)
  } 2>&1
}

# stage [worktree]: stages the worktree's files as an agent does inside its sandbox, which
# cannot write the git directory: with the tests' own git, an index and objects of a scratch
# repository of its own whose objects borrow the repository's (so nothing is written in the
# repository), its ignore rules the worktree's and .mentat-stage left out. Writes the objects
# of the tree as a pack to <worktree>/.mentat-stage/stage.pack and sets tree and base (the
# worktree's branch).
scratch=$tmp/scratch
sgit() { GIT_DIR=$scratch GIT_INDEX_FILE=$scratch/index git "$@"; }
stage() {
  local w=${1-$wt}
  rm -rf "$scratch" && git init -q --bare "$scratch" || return 1
  printf '%s\n' "$common/objects" >"$scratch/objects/info/alternates"
  printf '/.mentat-stage/\n' >>"$scratch/info/exclude"
  base=$(git -C "$w" rev-parse HEAD) && sgit read-tree "$base" && GIT_WORK_TREE=$w sgit add -A &&
    tree=$(sgit write-tree) || return 1
  mkdir -p "$w/.mentat-stage" && pack_of "$tree" >"$w/.mentat-stage/stage.pack"
}
# pack_of <object>...: a pack of the objects reachable from them, from the scratch repository.
pack_of() { sgit rev-list --objects "$@" --not "$base" | sgit pack-objects -q --stdout; }

# commit_run <message> [worktree]: mentat_git commit of $tree on $base with the invented
# account home, the message on stdin, under env -i and run_path: the entry's fixed PATH with
# the stub first. Its process id goes to $tmp/pid.
run_path=$tmp/stub:$fixed
commit_run() {
  printf '%s' "$1" | env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    'printf "%s\n" "$$" >"$1"; . "$2/lib/mentat-git.sh" && mentat_git "$3" commit "$4" --tree "$5" --base "$6"' \
    _ "$tmp/pid" "$root" "$home" "${2-$wt}" "$tree" "$base" >"$tmp/out" 2>&1
  rc=$?
}
# run <message> [worktree]: stages the worktree, when it is one, and commits it; for a path
# that is none, the ids are invented.
zero=0000000000000000000000000000000000000000
run() {
  if [ -f "${2-$wt}/.git" ] && stage "${2-$wt}" >/dev/null 2>&1; then :; else tree=$zero base=$zero; fi
  commit_run "$@"
}
# refused <what>: the case was refused (exit 1, mentat-git's message) with nothing changed.
refused() { [ "$rc" = 1 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ "$(state)" = "$before" ]; }
no_marker() { [ ! -e "$marker" ]; }
# own_config: every gitleaks run recorded saw GITLEAKS_CONFIG name a file in a temporary
# folder mentat-git made in the repository's git directory, holding only gitleaks' default
# rules, so no .gitleaks.toml in the worktree is read.
own_config() {
  local f=$tmp/stub/configs n i want=""
  [ -s "$f" ] || return 1
  n=$(grep -c '^--$' "$f")
  [ "$(grep -c '^GITLEAKS_CONFIG=' "$f")" = "$n" ] || return 1
  ! grep '^GITLEAKS_CONFIG=' "$f" | grep -qv "^GITLEAKS_CONFIG=$common/mentat-git\.[^/]*/[^/]*\$" || return 1
  for ((i = 0; i < n; i++)); do want="${want}[extend]"$'\n'"useDefault = true"$'\n'; done
  [ "$(grep -v -e '^GITLEAKS_CONFIG=' -e '^--$' "$f")" = "${want%$'\n'}" ]
}
head_msg() { git -C "$wt" log -1 --format=%B; }
in_head() { git -C "$wt" cat-file -e "HEAD:$1" 2>/dev/null; }
# clean: git status shows nothing (but the sandbox's own .mentat-stage), and nothing is left
# in the git directory: no temporary folder and no lock.
clean() {
  local p
  [ -z "$(git -C "$wt" status --porcelain -- . ':!.mentat-stage')" ] && [ -z "$(find "$common" -name '*.lock')" ] || return 1
  for p in "$common"/*mentat-git* "$common"/*lock*; do [ ! -e "$p" ] || return 1; done
}

# 7a. A normal commit: the staged tree committed on the base through Mentat's hooks with the
# user's identity; the branch and the worktree's index hold it.
fresh
printf 'changed\n' >"$wt/kept.txt"
printf 'new\n' >"$wt/new file.txt"
h=$(git -C "$wt" rev-parse HEAD)
run $'add things\n\nbody line\n'
check "7a: commits the staged tree on the base, one parent, exit 0" '[ "$rc" = 0 ] && [ "$(git -C "$wt" rev-parse HEAD^)" = "$h" ] && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ] && ! git -C "$wt" rev-parse -q --verify HEAD^2 >/dev/null && [ "$(head_msg)" = "$(printf "add things\n\nbody line")" ]'
check "7a: the commit holds the new and changed files" 'in_head "new file.txt" && [ "$(git -C "$wt" show HEAD:kept.txt)" = changed ]'
check "7a: commits with the user's own identity, read from their config" '[ "$(git -C "$wt" log -1 --format="%an <%ae> %cn <%ce>")" = "Account User <account@example.test> Account User <account@example.test>" ]'
check "7a: Mentat's pre-commit hook scanned it, with its temporary files and home in the git directory" '[ -s "$tmp/stub/calls" ] && ! grep -qv "^$common/mentat-git\.[^/|]*|$common/mentat-git\.[^/|]*\$" "$tmp/stub/calls"'
check "7a: the scan's gitleaks config is mentat-git's own file in the git directory, with only the default rules" 'own_config'
check "7a: the branch and the worktree's index hold the commit, git status is clean, and nothing is left in the git directory" '[ "$(git -C "$wt" rev-parse "feat/x^{tree}")" = "$tree" ] && [ "$(git -C "$wt" write-tree)" = "$tree" ] && clean'
check "7a: the staged pack is left where it was (the trusted side removes nothing in the worktree)" '[ -f "$wt/.mentat-stage/stage.pack" ]'
check "7a: the main checkout and its branch are untouched" '[ "$(git -C "$repo" rev-parse main)" = "$h" ]'

# The message is cleaned up as git commit -F cleans it: blank lines at either end and
# trailing spaces dropped, runs of blank lines made one.
fresh; printf 'x\n' >"$wt/f.txt"
run $'\n\nsubject  \n\n\n\nbody\n\n'
check "7a: the message is cleaned up as git commit -F cleans it" '[ "$rc" = 0 ] && [ "$(head_msg)" = "$(printf "subject\n\nbody")" ]'

fresh
git -C "$repo" config user.name "Repo Identity" && git -C "$repo" config user.email repo@example.test
printf 'x\n' >"$wt/f.txt"
run "repo identity"
check "7a: the repository's identity comes before the user's" '[ "$rc" = 0 ] && [ "$(git -C "$wt" log -1 --format="%an <%ae>")" = "Repo Identity <repo@example.test>" ]'

# 7b. Every worktree file made unreadable once the pack is made: nothing reads them.
fresh
printf 'changed\n' >"$wt/kept.txt"
mkdir "$wt/sub dir" && printf 's\n' >"$wt/sub dir/s.txt"
stage || exit 1
unread=$(cd "$wt" && find . -path ./.git -prune -o -path ./.mentat-stage -prune -o -type f -print)
(cd "$wt" && printf '%s\n' "$unread" | while IFS= read -r f; do chmod 000 "$f"; done && chmod 000 "sub dir")
commit_run "unreadable"
(cd "$wt" && chmod 755 "sub dir" && printf '%s\n' "$unread" | while IFS= read -r f; do chmod 644 "$f"; done)
check "7b: with every worktree file unreadable once the pack is made, the commit still succeeds" '[ -n "$unread" ] && [ "$rc" = 0 ] && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ] && [ "$(git -C "$wt" show "HEAD:sub dir/s.txt")" = s ] && clean'

# 7c. The stage folder or pack not what it must be: refused before anything is read through
# it, nothing changed, the stage folder as it was. The outside pack is a valid one.
stage_state() { (cd "$wt" && find .mentat-stage -exec stat -f '%N %HT %i %l %z' {} + 2>&1 | LC_ALL=C sort); ls -lA "$tmp/r/outside" 2>&1; }
stage_case() { # <setup, after staging> <what it is> <refusal>
  local why=$3
  fresh; printf 'x\n' >"$wt/f.txt"; mkdir -p "$tmp/r/outside"
  stage || exit 1
  eval "$1"
  before=$(state) sbefore=$(stage_state)
  commit_run "m"
  check "7c: $2 refuses, nothing changed" 'refused "$why" && [ "$(stage_state)" = "$sbefore" ]'
}
notdir=".mentat-stage is missing, a symlink or not a folder"
notreg="stage.pack is not a regular file of its own"
stage_case 'rm -rf "$wt/.mentat-stage"' "no .mentat-stage" "$notdir"
stage_case 'mv "$wt/.mentat-stage" "$tmp/r/outside/stage" && ln -s "$tmp/r/outside/stage" "$wt/.mentat-stage"' ".mentat-stage a symlink to an outside folder holding a valid pack" "$notdir"
stage_case 'rm -rf "$wt/.mentat-stage" && : >"$wt/.mentat-stage"' ".mentat-stage a file" "$notdir"
stage_case 'rm "$wt/.mentat-stage/stage.pack"' "no stage.pack" "$notreg"
stage_case 'mv "$wt/.mentat-stage/stage.pack" "$tmp/r/outside/pack" && ln -s "$tmp/r/outside/pack" "$wt/.mentat-stage/stage.pack"' "stage.pack a symlink to an outside valid pack" "$notreg"
stage_case 'ln "$wt/.mentat-stage/stage.pack" "$tmp/r/outside/pack"' "stage.pack a hard link to an outside file" "$notreg"
stage_case 'rm "$wt/.mentat-stage/stage.pack" && mkfifo "$wt/.mentat-stage/stage.pack"' "stage.pack a FIFO (never opened, so the run does not wait)" "$notreg"
stage_case 'rm "$wt/.mentat-stage/stage.pack" && mkdir "$wt/.mentat-stage/stage.pack"' "stage.pack a folder" "$notreg"

# The folder or the pack swapped after its check: a stat put first on PATH runs the real one
# on the first check of the name, then swaps it, with no race. The folder is swapped for
# another real folder holding the same valid pack, so only the device-and-inode check after
# entering it tells them apart; the pack, for a symlink to an outside copy, so only the
# opened descriptor's device and inode tell them apart.
swap_case() { # <name stat is first given> <swap> <what it is> <refusal>
  local why=$4
  fresh; printf 'x\n' >"$wt/f.txt"; mkdir -p "$tmp/r/outside" "$tmp/swap"
  stage || exit 1
  printf '#!/bin/bash\nfor a; do\n  if [ "$a" = %s ] && [ ! -e %s ]; then : >%s; /usr/bin/stat "$@"; rc=$?; %s; exit "$rc"; fi\ndone\nexec /usr/bin/stat "$@"\n' \
    "$(printf '%q' "$1")" "$(printf '%q' "$tmp/swap/done")" "$(printf '%q' "$tmp/swap/done")" "$2" >"$tmp/swap/stat"
  chmod +x "$tmp/swap/stat"
  before=$(state)
  run_path=$tmp/swap:$tmp/stub:$fixed
  commit_run "m"
  run_path=$tmp/stub:$fixed
  check "7c: $3 refuses, nothing changed" '[ -e "$tmp/swap/done" ] && refused "$why"'
  rm -rf "$tmp/swap"
}
q_wt=$(printf '%q' "$wt") q_out=$(printf '%q' "$tmp/r/outside")
swap_case .mentat-stage "/bin/mv $q_wt/.mentat-stage $q_out/aside && /bin/mkdir $q_wt/.mentat-stage && /bin/cp $q_out/aside/stage.pack $q_wt/.mentat-stage/" \
  ".mentat-stage swapped for another folder between its check and entering it" ".mentat-stage changed while it was checked"
swap_case stage.pack "/bin/mv $q_wt/.mentat-stage/stage.pack $q_out/pack && /bin/ln -s $q_out/pack $q_wt/.mentat-stage/stage.pack" \
  "stage.pack swapped for a symlink to an outside valid pack between its check and its opening" "$notreg"

# 7d. A pack that cannot be taken: refused, and nothing kept (state compares every object
# file of the repository and finds no temporary folder).
pack_case() { # <setup, after staging> <what it is> <refusal>
  local why=$3
  fresh; printf 'invented content only this case writes\n' >"$wt/f.txt"
  stage || exit 1
  blob=$(sgit rev-parse "$tree:f.txt")
  eval "$1"
  before=$(state)
  commit_run "m"
  check "7d: $2 refuses, nothing kept" 'refused "$why" && ! git -C "$repo" cat-file -e "$blob" 2>/dev/null'
}
pack_case 'rm "$wt/.mentat-stage/stage.pack" && dd if=/dev/zero of="$wt/.mentat-stage/stage.pack" bs=1 count=0 seek=104857601 2>/dev/null' "a pack over 100 MiB" "larger than 104857600 bytes"
pack_case 'printf "not a pack\n" >"$wt/.mentat-stage/stage.pack"' "a malformed pack" "the staged pack is malformed"
pack_case ': >"$wt/.mentat-stage/stage.pack"' "an empty pack file" "the staged pack is malformed"
pack_case 'printf "%s\n" "$tree" | sgit pack-objects -q --stdout >"$wt/.mentat-stage/stage.pack"' "a pack missing a blob the tree needs" "the staged pack is malformed"
pack_case 'tree=$blob' "a tree id that names a blob in the pack" "is not a tree"
pack_case 'tree=$base' "a tree id that names a commit" "is not a tree"
pack_case 'tree=$(printf "%s" "$tree" | tr 0-9a-f 1-9a-f0)' "a tree id that is in neither the pack nor the repository" "is not a tree"
pack_case 'tree="HEAD^{tree}"' "a tree given as a revision, not an object id" "must each be a full object id"
pack_case 'base=main' "a base given as a branch name, not an object id" "must each be a full object id"

# 7e. A gitlink anywhere in the tree, or a .gitmodules at its root in any case: refused.
tree_case() { # <setup, after staging, which sets tree> <what it is> <refusal>
  local why=$3
  fresh; printf 'x\n' >"$wt/f.txt"
  stage || exit 1
  eval "$1"
  pack_of "$tree" >"$wt/.mentat-stage/stage.pack" || exit 1
  before=$(state)
  commit_run "m"
  check "7e: $2 refuses, nothing kept" 'refused "$why"'
}
gitlink='sub=$(printf "160000 commit %s\tmodule\n" "$base" | sgit mktree) && tree=$( { sgit ls-tree "$tree"; printf "040000 tree %s\tdeep\n" "$sub"; } | sgit mktree)'
tree_case "$gitlink" "a gitlink in a folder of the tree" "has a submodule (a gitlink)"
tree_case 'tree=$( { sgit ls-tree "$tree"; printf "160000 commit %s\tmodule\n" "$base"; } | sgit mktree)' "a gitlink at the root of the tree" "has a submodule (a gitlink)"
tree_case 'printf "[submodule \"s\"]\n\tpath = s\n\turl = ./s\n" >"$wt/.gitmodules" && stage' "a .gitmodules at the root" "has a .gitmodules file at its root"
tree_case 'printf "[submodule \"s\"]\n\tpath = s\n\turl = ./s\n" >"$wt/.GitModules" && stage' "a .GitModules (another case) at the root" "has a .gitmodules file at its root"

# 7f. The branch moved since the base: refused before the stage folder is looked at (here
# there is none, which would be refused otherwise), nothing changed.
fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
git -C "$wt" commit -q --allow-empty -m moved || exit 1
rm -rf "$wt/.mentat-stage"
before=$(state)
commit_run "m"
check "7f: a branch moved since the base refuses before the pack is read, nothing changed" 'refused "feat/x is at .*, not the base $base"'

# 7g. Nothing to commit: the staged tree is the base's. The worktree's index, which another
# command changed, is replaced from the branch's commit; the branch and objects are as they were.
fresh
printf 'x\n' >"$wt/f.txt" && git -C "$wt" add f.txt && rm "$wt/f.txt" || exit 1
stage || exit 1
h=$(git -C "$wt" rev-parse HEAD) objs=$(cd "$common/objects" && find . | LC_ALL=C sort)
commit_run "nothing"
check "7g: nothing to commit exits 0, saying so, the branch and objects as they were" '[ "$rc" = 0 ] && grep -q "nothing to commit" "$tmp/out" && [ "$(git -C "$wt" rev-parse HEAD)" = "$h" ] && [ "$(cd "$common/objects" && find . | LC_ALL=C sort)" = "$objs" ]'
check "7g: nothing to commit replaces the worktree's index from the branch's commit" 'git -C "$wt" diff --cached --quiet && clean'

# 7h. A merge in progress: two parents, the merge state files removed as git commit removes them.
fresh
git -C "$repo" branch side main && git -C "$repo" worktree add -q "$tmp/r/side" side || exit 1
printf 's\n' >"$tmp/r/side/s.txt" && git -C "$tmp/r/side" add -A && git -C "$tmp/r/side" commit -q -m side || exit 1
git -C "$wt" merge -q --no-ff --no-commit side >/dev/null 2>&1 || exit 1
[ -f "$gitdir/MERGE_HEAD" ] && [ -f "$gitdir/MERGE_MSG" ] || exit 1
h=$(git -C "$wt" rev-parse HEAD)
run "merge side"
check "7h: a merge in progress commits with both parents, and the index holds the commit" '[ "$rc" = 0 ] && [ "$(git -C "$wt" rev-parse HEAD^1)" = "$h" ] && [ "$(git -C "$wt" rev-parse HEAD^2)" = "$(git -C "$repo" rev-parse side)" ] && in_head s.txt && clean'
check "7h: the merge state files are removed" '[ ! -e "$gitdir/MERGE_HEAD" ] && [ ! -e "$gitdir/MERGE_MSG" ] && [ ! -e "$gitdir/MERGE_MODE" ] && [ ! -e "$gitdir/AUTO_MERGE" ]'

# A git put first on PATH that, at the first run of git <word>, runs <act> (with $g the real
# git, and $p the run's process id), else the real git.
real_git=$(env -i PATH="$fixed" /bin/bash --noprofile --norc -c 'command -v git') || exit 1
mkdir -p "$tmp/term"
at_git() { # <word> <act>
  printf '#!/bin/bash\ng=%s p=$(cat %s)\nfor a; do\n  if [ "$a" = %s ] && [ ! -e %s ]; then : >%s; %s; fi\ndone\nexec "$g" "$@"\n' \
    "$(printf '%q' "$real_git")" "$(printf '%q' "$tmp/pid")" "$1" "$(printf '%q' "$tmp/term/done")" "$(printf '%q' "$tmp/term/done")" "$2" >"$tmp/term/git"
  chmod +x "$tmp/term/git"
  rm -f "$tmp/term/done"
}

# 7i. Two commits at once in one worktree, of the same tree on the same base: the first's
# update-ref waits while a whole second commit runs. Only the second, whose update-ref finds
# the base, moves the branch; the first refuses, its commit left unreachable.
fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
printf 'second\n' >"$tmp/term/msg"
at_git update-ref "env -i PATH=$(printf '%q' "$tmp/stub:$fixed") /bin/bash --noprofile --norc -c '. \"\$1/lib/mentat-git.sh\" && mentat_git \"\$2\" commit \"\$3\" --tree \"\$4\" --base \"\$5\"' _ $(printf '%q ' "$root" "$home" "$wt" "$tree" "$base") <$(printf '%q' "$tmp/term/msg") >$(printf '%q' "$tmp/term/second") 2>&1"
h=$(git -C "$wt" rev-parse HEAD)
run_path=$tmp/term:$tmp/stub:$fixed
commit_run "outer"
run_path=$tmp/stub:$fixed
check "7i: of two commits at once, only the one whose update-ref finds the base moves the branch" '[ "$(git -C "$wt" log -1 --format=%s)" = second ] && [ "$(git -C "$wt" rev-parse HEAD^)" = "$h" ] && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ] && clean'
check "7i: the other refuses, its commit unreachable" '[ "$rc" = 1 ] && grep -q "^mentat-git: feat/x could not be moved from $base" "$tmp/out" && [ -z "$(git -C "$repo" log --all --format=%s | grep -x outer)" ]'

# 7j. A run killed (KILL, which nothing can catch) at any point: no lock is left, and
# staging and committing again recovers.
for word in index-pack read-tree commit-tree update-ref; do
  fresh; printf 'x\n' >"$wt/f.txt"
  stage || exit 1
  at_git "$word" '"$g" "$@"; kill -KILL "$p"; exit 1'
  run_path=$tmp/term:$tmp/stub:$fixed
  # (The shell's own note of the kill goes nowhere.)
  { commit_run "killed"; } 2>/dev/null
  run_path=$tmp/stub:$fixed
  killed=$rc
  nolock=$(find "$common" -name '*.lock')
  run "again"
  check "7j: a run killed after git $word leaves no lock, and staging and committing again recovers" '[ "$killed" = 137 ] && [ -z "$nolock" ] && [ "$rc" = 0 ] && in_head f.txt && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ] && [ -z "$(git -C "$wt" status --porcelain -- . ":!.mentat-stage")" ] && [ -z "$(find "$common" -name "*.lock")" ]'
done
rm -rf "$tmp/term"

# 7k. A pack holding an object the tree does not need: kept in the repository, unreachable,
# so a push never sends it.
fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
extra=$(printf 'extra only this case writes\n' | sgit hash-object -w --stdin) || exit 1
{ sgit rev-list --objects "$tree" --not "$base"; printf '%s\n' "$extra"; } | sgit pack-objects -q --stdout >"$wt/.mentat-stage/stage.pack" || exit 1
commit_run "extra"
git init -q --bare "$tmp/r/remote.git" && git -C "$wt" push -q "$tmp/r/remote.git" feat/x 2>/dev/null
check "7k: an object the tree does not need is kept, unreachable, and never pushed" '[ "$rc" = 0 ] && git -C "$repo" cat-file -e "$extra" && [ -z "$(git -C "$repo" rev-list --objects --all | grep "^$extra")" ] && git --git-dir="$tmp/r/remote.git" cat-file -e "feat/x:f.txt" && ! git --git-dir="$tmp/r/remote.git" cat-file -e "$extra" 2>/dev/null'

# Mentat's hook refuses a likely secret: nothing committed, and nothing kept.
fresh
printf 'token = stubmatchedtext\n' >"$wt/secret file.txt"
printf 'changed\n' >"$wt/kept.txt"
before=$(state)
run "add secret"
check "c: the hook's refusal is shown, nothing committed or kept, the index and branch as before" 'refused "commit was refused" && grep -q "commit refused: gitleaks flags a likely secret" "$tmp/out" && grep -qF "stub-rule in secret file.txt" "$tmp/out"'

# A worktree's .gitleaks.toml is never the scan's config: neither one that allows
# everything nor one whose [extend] path names a file outside the worktree.
allow_all='[allowlist]
regexes = [".*"]'
outside="$tmp/r/outside config.toml"
toml_cases() { # <setup of the worktree's .gitleaks.toml> <what it is> <secret line> <file> <found> <also checked>
  local file=$4 found=$5 also=$6
  fresh
  printf '[extend]\nuseDefault = true\n%s\n' "$allow_all" >"$outside"
  eval "$1"
  printf '%s\n' "$3" >"$wt/$file"
  before=$(state)
  run "add secret"
  check "c: with a worktree .gitleaks.toml $2, the secret is still refused" 'refused "commit was refused" && grep -q "commit refused: gitleaks flags a likely secret" "$tmp/out" && grep -qxF "$found in $file" "$tmp/out" && eval "$also"'
}
toml_cases 'printf "%s\n" "$allow_all" >"$wt/.gitleaks.toml"' "that allows everything, the scan using mentat-git's own config" "token = stubmatchedtext" "secret file.txt" stub-rule own_config
toml_cases 'printf "[extend]\npath = \"%s\"\n" "$outside" >"$wt/.gitleaks.toml"' "extending a file outside the worktree, the scan using mentat-git's own config" "token = stubmatchedtext" "secret file.txt" stub-rule own_config

# The same with the real gitleaks on the entry's fixed PATH, and an invented token that its
# default rules flag, built in pieces so this file holds no whole one.
if env -i PATH="$fixed" /bin/bash --noprofile --norc -c 'command -v gitleaks && command -v jq' >/dev/null 2>&1; then
  run_path=$fixed
  live_tok="gh"
  live_tok="${live_tok}p_"
  for _p in 9kQ7 mX2v R4L8 nT5p W3zB 6yH9 jC2f D8M4 sV7q; do live_tok="${live_tok}${_p}"; done
  hidden='! grep -qF -- "$live_tok" "$tmp/out"'
  toml_cases 'printf "%s\n" "$allow_all" >"$wt/.gitleaks.toml"' "that allows everything (live gitleaks; the secret never printed)" "val = $live_tok" "live hit.txt" github-pat "$hidden"
  toml_cases 'printf "[extend]\npath = \"%s\"\n" "$outside" >"$wt/.gitleaks.toml"' "extending an allow-all file outside the worktree (live gitleaks; the secret never printed)" "val = $live_tok" "live hit.txt" github-pat "$hidden"
  fresh
  printf '%s\n' "$allow_all" >"$wt/.gitleaks.toml"
  printf 'plain clean content\n' >"$wt/clean.txt"
  run "live clean"
  check "c: (live gitleaks) mentat-git's own config loads, and a clean change commits" '[ "$rc" = 0 ] && in_head clean.txt'
  # A worktree .gitleaksignore never hides a finding: gitleaks reads it from its current
  # folder, following a symlink, so it would also open a file outside the worktree. It is
  # committed first, so the staged diff holds only the secret, and it holds the finding's
  # stdin fingerprint for every line of that diff.
  ignore_fps=""
  for ((i = 1; i <= 60; i++)); do ignore_fps="${ignore_fps}:github-pat:$i"$'\n'; done
  ignore_cases() { # <setup of the worktree's .gitleaksignore> <what it is>
    fresh
    eval "$1"
    git -C "$wt" add .gitleaksignore && git -C "$wt" commit -q -m ignore || exit 1
    printf 'val = %s\n' "$live_tok" >"$wt/live hit.txt"
    before=$(state)
    run "add secret"
    check "c: (live gitleaks) a worktree .gitleaksignore $2 does not hide the secret" 'refused "commit was refused" && grep -qxF "github-pat in live hit.txt" "$tmp/out" && eval "$hidden"'
  }
  ignore_cases 'printf "%s" "$ignore_fps" >"$wt/.gitleaksignore"' "holding the finding's fingerprint"
  ignore_cases 'printf "%s" "$ignore_fps" >"$tmp/r/outside ignore" && ln -s "$tmp/r/outside ignore" "$wt/.gitleaksignore"' "symlinked to an outside file holding the fingerprint"
  run_path=$tmp/stub:$fixed
else
  printf 'SKIP: mentat-git c: live gitleaks checks (gitleaks or jq is not on the entry'"'"'s fixed PATH %s)\n' "$fixed"
fi

# d. Unsafe targets. MENTAT_CHECKOUTS_FOLDER in the settings file names one folder: each
# repository directly in it is a checkout, and nothing else is.
cfg=.config/mentat/config.json cf=.config/mentat/checkouts-folder
CF_UNSET="MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not set, so mentat-git refuses every repository"
fresh; printf 'x\n' >"$wt/f.txt"; before=$(state)
rm "$home/$cfg"; run "m"
check "d (3e): no settings file refuses" 'refused "$CF_UNSET"'
jq -n '{}' >"$home/$cfg"; run "m"
check "d (3e): a settings file without the key refuses" 'refused "$CF_UNSET"'
cfset ""; run "m"
check "d (3e): an empty MENTAT_CHECKOUTS_FOLDER refuses" 'refused "$CF_UNSET"'
cfset relative/path; run "m"
check "d (3e): a MENTAT_CHECKOUTS_FOLDER that is not an absolute path refuses" 'refused "not a plain absolute path"'
cfset "$tmp/r/../$(basename "$tmp/r")"; run "m"
check "d (3e): a MENTAT_CHECKOUTS_FOLDER with .. refuses" 'refused "not a plain absolute path"'
cfset "$tmp/other"; run "m"
check "d (3c): a repository outside the checkouts folder refuses" 'refused "is not a checkout directly in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"'
cfset "$repo"; run "m"
check "d (3d): a checkouts folder naming the repository itself refuses it" 'refused "is not a checkout directly in the folder"'
cfset "$tmp/r"; chmod 000 "$home/$cfg"
if [ -r "$home/$cfg" ]; then rc=1; else run "m"; fi
check "d (3e): an unreadable settings file refuses" 'refused "config.json is unreadable"'
chmod 600 "$home/$cfg"
# The old file alone, or beside an empty key, is not read: it names the folder, so reading it
# would commit.
rm "$home/$cfg"; printf '%s\n' "$tmp/r" >"$home/$cf"; run "m"
check "d (3e): an old checkouts folder file naming the folder, with no settings file, refuses" 'refused "$CF_UNSET"'
jq -n '{MENTAT_CHECKOUTS_FOLDER: ""}' >"$home/$cfg"; run "m"
check "d (3e): an old checkouts folder file naming the folder, beside an empty MENTAT_CHECKOUTS_FOLDER, refuses" 'refused "$CF_UNSET"'
rm "$home/$cf"
cfset "$tmp/r/"; run "m"
check "d (3a, 3f): in a checkout directly in the folder, named with a trailing slash, its agent worktree commits" '[ "$rc" = 0 ] && in_head f.txt'
fresh; printf 'x\n' >"$wt/f.txt"; before=$(state)
run "m" "$repo/.claude/worktrees"
check "d: the worktrees folder refuses" 'refused "not in a repository.s .claude/worktrees folder"'
run "m" "$repo"
check "d: the main checkout itself refuses" 'refused "not in a repository.s .claude/worktrees folder"'
run "m" "$repo/.claude/worktrees/wt one/sub"
check "d: a folder inside a worktree refuses" 'refused "not directly in"'
run "m" "relative/.claude/worktrees/x"
check "d: a relative path refuses" 'refused "must be an absolute path"'
run "m" "$tmp/r/../r/main repo/.claude/worktrees/wt one"
check "d: a path through .. refuses" 'refused "is not a checkout directly in the folder"'
ln -s "$wt" "$repo/.claude/worktrees/link"
before=$(state)
run "m" "$repo/.claude/worktrees/link"
check "d: a worktree reached through a symlink refuses" 'refused "link is a symlink or not a folder"'
rm "$repo/.claude/worktrees/link"

# 3b and 3d: a repository nested in a checkout, with an agent worktree of its own, and the
# checkouts folder itself made a repository with one: neither is a checkout, so nothing commits.
fresh
nested="$repo/nested repo"
git init -q -b main "$nested" && git -C "$nested" commit -q --allow-empty -m first &&
  git -C "$nested" worktree add -q -b feat/n "$nested/.claude/worktrees/n" || exit 1
printf 'x\n' >"$nested/.claude/worktrees/n/f.txt"
nbefore=$(git -C "$nested" for-each-ref; git -C "$nested/.claude/worktrees/n" rev-parse HEAD)
run "m" "$nested/.claude/worktrees/n"
check "d (3b): a repository nested in a checkout is refused, nothing committed" '[ "$rc" = 1 ] && grep -qF "mentat-git: repository $nested is not a checkout directly in the folder" "$tmp/out" && [ "$(git -C "$nested" for-each-ref; git -C "$nested/.claude/worktrees/n" rev-parse HEAD)" = "$nbefore" ]'
fresh
git init -q -b main "$tmp/r" && git -C "$tmp/r" commit -q --allow-empty -m first &&
  git -C "$tmp/r" worktree add -q -b feat/top "$tmp/r/.claude/worktrees/top" || exit 1
printf 'x\n' >"$tmp/r/.claude/worktrees/top/f.txt"
nbefore=$(git -C "$tmp/r" for-each-ref)
run "m" "$tmp/r/.claude/worktrees/top"
check "d (3d): the checkouts folder itself, made a repository, is refused, nothing committed" '[ "$rc" = 1 ] && grep -qF "mentat-git: repository $tmp/r is not a checkout directly in the folder" "$tmp/out" && [ "$(git -C "$tmp/r" for-each-ref)" = "$nbefore" ]'

fresh; printf 'x\n' >"$wt/f.txt"
mv "$repo/.claude" "$repo/real claude" && ln -s "real claude" "$repo/.claude"
before=$(state)
run "m"
check "d: a symlinked .claude folder refuses" 'refused ".claude is a symlink or not a folder"'

fresh; printf 'x\n' >"$wt/f.txt"
ln -s "$repo" "$tmp/r/repo link"
before=$(state)
run "m" "$tmp/r/repo link/.claude/worktrees/wt one"
check "d: a checkout reached through a symlink in the folder refuses" 'refused "has a symlink"'
fresh; printf 'x\n' >"$wt/f.txt"
rm -f "$tmp/folder link" && ln -s "$tmp/r" "$tmp/folder link" && cfset "$tmp/folder link" || exit 1
before=$(state)
run "m" "$tmp/folder link/main repo/.claude/worktrees/wt one"
check "d: a checkouts folder named through a symlink refuses" 'refused "has a symlink"'

# The settings file and its folder: the file must be no symlink, and ~/.config/mentat must
# resolve to the account home's own .config/mentat. Each link leads to a settings file naming
# the folder, so reading through it would commit.
lcase() { # <setup> <what is refused> <message>
  local why=$3
  fresh; printf 'x\n' >"$wt/f.txt"
  mkdir -p "$tmp/r/elsewhere" && cp "$home/$cfg" "$tmp/r/elsewhere/listed" || exit 1
  eval "$1"
  before=$(state)
  run "m"
  check "d (3e): $2 refuses, reading nothing" 'refused "$why" && no_marker'
}
lcase 'ln -sf "$tmp/r/elsewhere/listed" "$home/$cfg"' "a settings file that is a symlink" "/.config/mentat/config.json is a symlink; nothing changed"
lcase 'mv "$home/.config" "$tmp/r/elsewhere/.config" && ln -s "$tmp/r/elsewhere/.config" "$home/.config"' "a symlinked ~/.config" "/.config/mentat/config.json is not in the home's own .config/mentat folder"
lcase 'mv "$home/.config/mentat" "$tmp/r/elsewhere/mentat" && ln -s ../../elsewhere/mentat "$home/.config/mentat"' "a symlinked ~/.config/mentat" "/.config/mentat/config.json is not in the home's own .config/mentat folder"
for gone in .config/mentat .config; do
  fresh; printf 'x\n' >"$wt/f.txt"; before=$(state)
  rm -rf "${home:?}/$gone"; run "m"
  check "d (3e): no ~/$gone refuses as an unset MENTAT_CHECKOUTS_FOLDER" 'refused "$CF_UNSET"'
done
# A home itself reached through a link, or under one: both sides resolve, so its settings file is read.
fresh; printf 'x\n' >"$wt/f.txt"
mv "$home" "$tmp/r/real home" && ln -s "real home" "$home" || exit 1
run "m"
check "d: an account home that is a symlink to a physical folder reads its settings file" '[ "$rc" = 0 ] && in_head f.txt'
fresh; printf 'x\n' >"$wt/f.txt"
mkdir "$tmp/r/real" && mv "$home" "$tmp/r/real/account home" && ln -s real "$tmp/r/link" || exit 1
home="$tmp/r/link/account home"
run "m"
check "d: an account home under a symlinked folder reads its settings file" '[ "$rc" = 0 ] && in_head f.txt'

# MENTAT_CHECKOUTS_FOLDER beside an old checkouts folder file, which is never read: unset or
# empty, or set badly, or in a settings file that cannot be read, it refuses every repository,
# whatever the old file names.
kcfg=$cfg
kcase() { # <settings file JSON, $f the folder> <old file text or -> <what> <expected: commits or the refusal>
  local why=$4
  fresh; printf 'x\n' >"$wt/f.txt"
  jq -n --arg f "$tmp/r" "$1" >"$home/$kcfg" || exit 1
  if [ "$2" = - ]; then rm -f "$home/$cf"; else printf '%s\n' "$2" >"$home/$cf"; fi
  before=$(state)
  run "m"
  if [ "$why" = commits ]; then
    check "d: $3 commits" '[ "$rc" = 0 ] && in_head f.txt'
  else
    check "d (3e): $3 refuses" 'refused "$why"'
  fi
}
kcase '{MENTAT_CHECKOUTS_FOLDER: $f}' - "MENTAT_CHECKOUTS_FOLDER naming the folder, with no old file," commits
kcase '{MENTAT_CHECKOUTS_FOLDER: ($f + "/")}' "$tmp/other" "MENTAT_CHECKOUTS_FOLDER naming the folder with a trailing slash, the old file naming another," commits
kcase '{MENTAT_CHECKOUTS_FOLDER: ($f + "/../other")}' "$tmp/r" "MENTAT_CHECKOUTS_FOLDER naming a path through .., the old file naming the folder," "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not a plain absolute path"
kcase '{MENTAT_CHECKOUTS_FOLDER: ($f + "/other")}' "$tmp/r" "MENTAT_CHECKOUTS_FOLDER naming another folder, the old file naming the folder," "is not a checkout directly in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"
kcase '{MENTAT_CHECKOUTS_FOLDER: ""}' "$tmp/r" "an empty MENTAT_CHECKOUTS_FOLDER, the old file naming the folder," "$CF_UNSET"
kcase '{MENTAT_CHECKOUTS_FOLDER: [$f]}' "$tmp/r" "a MENTAT_CHECKOUTS_FOLDER that is a list, the old file naming the folder," "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json is not a string"
kcase '{MENTAT_REVIEW_MODEL: "opus"}' "$tmp/r" "a settings file without the key, the old file naming the folder," "$CF_UNSET"
fresh; printf 'x\n' >"$wt/f.txt"; printf '{"MENTAT_CHECKOUTS_FOLDER": \n' >"$home/$kcfg"; printf '%s\n' "$tmp/r" >"$home/$cf"; before=$(state)
run "m"
check "d (3e): a settings file that is not JSON refuses, the old file naming the folder" 'refused "~/.config/mentat/config.json is not valid JSON"'
fresh; printf 'x\n' >"$wt/f.txt"; jq -n --arg f "$tmp/r" '{MENTAT_CHECKOUTS_FOLDER: $f}' >"$tmp/r/elsewhere.json" && rm "$home/$kcfg" && ln -s "$tmp/r/elsewhere.json" "$home/$kcfg" || exit 1
before=$(state); run "m"
check "d (3e): a settings file that is a symlink refuses" 'refused "~/.config/mentat/config.json is a symlink"'

fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" worktree add -q -b feat/other "$repo/.claude/worktrees/other"
other=$(cat "$repo/.claude/worktrees/other/.git")
printf '%s\n' "$other" >"$wt/.git"
before=$(state)
run "m"
check "d: a .git file not matching the repository's records refuses" 'refused "does not match the repository.s record"'

# The .git file swapped for a symlink to an outside file holding the right line, after it
# was checked and before it was read: a head put first on PATH swaps it on its first run,
# which reads the repository's records just before the .git file.
fresh; printf 'x\n' >"$wt/f.txt"
cp "$wt/.git" "$tmp/r/outside git"
mkdir -p "$tmp/swap"
q_done=$(printf '%q' "$tmp/swap/done") q_git=$(printf '%q' "$wt/.git") q_out=$(printf '%q' "$tmp/r/outside git")
printf '#!/bin/bash\nif [ ! -e %s ]; then : >%s; /bin/rm -f %s && /bin/ln -s %s %s; fi\nexec /usr/bin/head "$@"\n' \
  "$q_done" "$q_done" "$q_git" "$q_out" "$q_git" >"$tmp/swap/head"
chmod +x "$tmp/swap/head"
stage || exit 1
before=$(state)
run_path=$tmp/swap:$tmp/stub:$fixed
commit_run "m"
run_path=$tmp/stub:$fixed
check "d: a .git file swapped for a symlink to an outside file between its check and its read refuses" '[ -e "$tmp/swap/done" ] && [ -L "$wt/.git" ] && refused "is not a regular file of its own"'
rm -rf "$tmp/swap"

fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
cp "$wt/.git" "$tmp/r/outside git" && rm "$wt/.git" && ln "$tmp/r/outside git" "$wt/.git"
before=$(state)
commit_run "m"
check "d: a .git file hard-linked to an outside file refuses" 'refused "is not a regular file of its own"'

fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
mkdir -p "$tmp/r/elsewhere"
git init -q "$tmp/r/elsewhere/fake"
printf 'gitdir: %s\n' "$tmp/r/elsewhere/fake/.git" >"$wt/.git"
before=$(state)
commit_run "m"
check "d: a .git file naming a git folder outside the repository refuses" 'refused "does not match"'

fresh; printf 'x\n' >"$wt/f.txt"
rm -f "$gitdir/gitdir"
before=$(state)
run "m"
check "d: a worktree with no record in the repository refuses" 'refused "has no worktree record"'

fresh; printf 'x\n' >"$wt/f.txt"
git -C "$wt" checkout -q --detach
before=$(state)
run "m"
check "d: a detached worktree refuses" 'refused "is not on a branch"'

fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" update-ref refs/remotes/origin/feat/x HEAD
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/feat/x
before=$(state)
run "m"
check "d: a worktree on origin's default branch refuses" 'refused "default branch feat/x"'

fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" switch -q -c side && git -C "$wt" switch -q main
before=$(state)
run "m"
check "d: a worktree on main refuses" 'refused "default branch main"'

# With no record of origin's default branch, a worktree on a custom default branch (trunk)
# cannot be told from any other, so every branch is refused until it is recorded.
no_default() { # <setup> <what it is>
  fresh; printf 'x\n' >"$wt/f.txt"
  eval "$1"
  before=$(state)
  run "m"
  check "d: $2 refuses, naming git remote set-head" 'refused "default branch is not recorded" && grep -qF "git remote set-head origin --auto" "$tmp/out"'
}
no_default 'git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD && git -C "$wt" switch -q -c trunk' "a worktree on trunk with no origin/HEAD"
no_default 'git -C "$repo" update-ref --no-deref -d refs/remotes/origin/HEAD && git -C "$repo" update-ref -d refs/remotes/origin/main' "a repository with no origin"
no_default 'git -C "$repo" update-ref -d refs/remotes/origin/main' "an origin/HEAD naming a branch origin does not have"
no_default 'git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD && git -C "$repo" update-ref --no-deref refs/remotes/origin/HEAD main' "an origin/HEAD that names no branch"

# A nested repository in the worktree is never searched for: git outside the sandbox never
# sees the worktree, so only the staged tree counts, where staging made it a gitlink (7e).
fresh; printf 'x\n' >"$wt/f.txt"
git init -q "$wt/sub dir/nested" && git -C "$wt/sub dir/nested" commit -q --allow-empty -m inner || exit 1
before=$(state)
run "nested"
check "6: a nested repository staged as a gitlink refuses by the tree alone" 'refused "has a submodule (a gitlink)"'

fresh; printf 'x\n' >"$wt/f.txt"
rm "$wt/.git" && git init -q "$tmp/r/inner" && mv "$tmp/r/inner/.git" "$wt/.git"
before=$(state)
run "m"
check "d: a worktree whose .git is a repository of its own refuses" 'refused "is not a worktree.s .git file"'

# e. Unsafe repository config.
unsafe() { # <name> <setup command> <refusal>: the setup makes config that would run the marker.
  local why=$3
  fresh
  printf 'x\n' >"$wt/f.txt"
  stage || exit 1
  eval "$2"
  before=$(state)
  commit_run "m"
  check "e: $1 refuses, running nothing" 'refused "$why" && no_marker'
}
unsafe "a hook of the repository's own" 'cp "$tmp/stub/mark" "$common/hooks/pre-commit"' "git hooks of its own"
unsafe "a hooks path outside the git directory" 'mkdir "$tmp/r/hooks" && git -C "$repo" config core.hooksPath "$tmp/r/hooks"' "outside its git directory"
unsafe "a relative hooks path" 'git -C "$repo" config core.hooksPath hooks' "outside its git directory"
unsafe "a hooks path climbing out of the git directory" 'git -C "$repo" config core.hooksPath "$common/../hooks"' "outside its git directory"
unsafe "a hooks path in the git directory that resolves through a symlink to an empty outside folder" 'mkdir "$tmp/r/shared hooks" && ln -s "$tmp/r/shared hooks" "$common/linked hooks" && git -C "$repo" config core.hooksPath "$common/linked hooks"' "core.hooksPath (.*) is outside its git directory"
unsafe "a hooks path that does not exist, in the git directory" 'git -C "$repo" config core.hooksPath "$common/not yet"' "core.hooksPath (.*) is not a folder that exists"
unsafe "a hooks path that does not exist, under a symlink in the git directory to an outside folder" 'mkdir "$tmp/r/shared hooks" && ln -s "$tmp/r/shared hooks" "$common/link" && git -C "$repo" config core.hooksPath "$common/link/not yet"' "core.hooksPath (.*) is not a folder that exists"
unsafe "a default hooks folder that is a symlink to an empty outside folder" 'mkdir "$tmp/r/shared hooks" && rm -rf "$common/hooks" && ln -s "$tmp/r/shared hooks" "$common/hooks"' "hooks folder .* resolves outside its git directory"
unsafe "a hook in a hooks path inside the git directory" 'mkdir "$common/myhooks" && cp "$tmp/stub/mark" "$common/myhooks/pre-commit" && git -C "$repo" config core.hooksPath "$common/myhooks"' "git hooks of its own"
unsafe "core.fsmonitor naming a program" 'git -C "$repo" config core.fsmonitor "$prog"' "runs a program or signs (core.fsmonitor)"
unsafe "a clean filter" 'git -C "$repo" config filter.m.clean "$prog" && printf "*.txt filter=m\n" >"$wt/.gitattributes"' "can run a program (filter.m.clean)"
unsafe "commit signing" 'git -C "$repo" config commit.gpgSign true && git -C "$repo" config gpg.program "$prog"' "signs (commit.gpgsign)"
unsafe "an include" 'printf "[core]\n\tfsmonitor = %s\n" "$prog" >"$tmp/r/inc" && git -C "$repo" config include.path "$tmp/r/inc"' "includes another file"
unsafe "a conditional include" 'git -C "$repo" config "includeIf.gitdir:/.path" "$tmp/r/inc"' "includes another file"
unsafe "a conditional include on a remote URL with credentials" 'git -C "$repo" config "includeIf.hasconfig:remote.*.url:https://someone:invented-token-123@example.com/**.path" "$tmp/r/inc"' "includes another file (includeif.<condition>.path)"
check "e: a conditional include on a remote URL with credentials refuses printing none of them" '! grep -qF invented-token-123 "$tmp/out"'
unsafe "a config hook" 'git -C "$repo" config hook.m.command "$prog" && git -C "$repo" config hook.m.event pre-commit' "can run a program (hook.m."
unsafe "core.worktree" 'git -C "$repo" config core.worktree "$tmp/r"' "moves the work tree"
unsafe "program config in the worktree's own config" 'git -C "$repo" config extensions.worktreeConfig true && git -C "$wt" config --worktree core.fsmonitor "$prog"' "core.fsmonitor"

fresh; printf 'x\n' >"$wt/f.txt"
mkdir "$common/inside hooks" && git -C "$repo" config core.hooksPath "$common/inside hooks"
run "inside"
check "e: a hooks path inside the git directory with no hooks is allowed" '[ "$rc" = 0 ] && in_head f.txt'
fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" config commit.gpgSign false && git -C "$repo" config core.fsmonitor false
run "off"
check "e: signing and fsmonitor turned off are allowed" '[ "$rc" = 0 ] && in_head f.txt'
# Nothing is staged outside the sandbox, so ignore files no longer matter to mentat-git.
fresh; printf 'x\n' >"$wt/f.txt"
printf '*.other\n' >"$tmp/r/repo ignores" && git -C "$repo" config core.excludesFile "$tmp/r/repo ignores"
run "excludes"
check "6: core.excludesFile in the repository's config is no longer refused" '[ "$rc" = 0 ] && in_head f.txt'

# Mentat's hooks never chain to the repository's own: the hooks folder mentat_git pins,
# with the environment it sets, skips a repository hook a run had found.
fresh
cp "$tmp/stub/mark" "$common/hooks/pre-commit"
chain() {
  env -i PATH="$tmp/stub:$fixed" /bin/bash --noprofile --norc -c '
    . "$1/lib/mentat-git.sh" && mg_common=$2 mg_gitdir=$3 && mg_env && cd "$4" && [ -n "$5" ] || unset MENTAT_OWN_HOOK
    "$mg_hooks/pre-commit"' _ "$root" "$common" "$gitdir" "$wt" "$1" >"$tmp/out" 2>&1
}
chain ""
check "e: (the check below can see a chained hook)" '[ -e "$marker" ]'
rm -f "$marker"
chain pinned
check "e: Mentat's hooks under mentat-git never run the repository's own hook" 'no_marker && [ -z "$(ls -A "$common" | grep mentat-git)" ]'

# Git under mentat_git reads no system or global config: only the repository's own and
# the command line's.
fresh
scopes=$(env -i PATH="$tmp/stub:$fixed" /bin/bash --noprofile --norc -c '
  . "$1/lib/mentat-git.sh" && mg_common=$2 mg_gitdir=$3 && mg_env && cd "$4" &&
  mg_git config --list --show-scope | cut -f 1 | sort -u' _ "$root" "$common" "$gitdir" "$wt" 2>&1)
check "e: git reads only the repository's config and the command line's" '[ "$scopes" = "$(printf "command\nlocal")" ]'

# f. A hostile caller: the user's global config is read only as data.
fresh; printf 'x\n' >"$wt/f.txt"
mkdir "$tmp/r/global hooks" && cp "$tmp/stub/mark" "$tmp/r/global hooks/pre-commit"
printf '[user]\n\tname = Included\n' >"$tmp/r/inc"
{
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n'
  printf '[core]\n\thooksPath = %s\n\tfsmonitor = %s\n\tpager = %s\n' "$tmp/r/global hooks" "$prog" "$prog"
  printf '[filter "m"]\n\tclean = %s\n' "$prog"
  printf '[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = %s\n' "$prog"
  printf '[include]\n\tpath = %s\n' "$tmp/r/inc"
} >"$home/.gitconfig"
printf '*.txt filter=m\n' >"$wt/.gitattributes"
run "global"
check "f: the user's global config runs nothing and includes nothing; only its identity is read" '[ "$rc" = 0 ] && no_marker && in_head f.txt && [ "$(git -C "$wt" log -1 --format=%an)" = "Account User" ]'

fresh; printf 'x\n' >"$wt/f.txt"; before=$(state)
run ""
check "f: a missing message refuses" 'refused "missing or blank"'
run $'  \n\t\n'
check "f: a blank message refuses" 'refused "missing or blank"'
run "$(head -c 65537 /dev/zero | tr '\0' a)"
check "f: a message over 64 KiB refuses" 'refused "longer than 65536 bytes"'
run "$(head -c 65536 /dev/zero | tr '\0' a)"
check "f: a message of 64 KiB commits" '[ "$rc" = 0 ] && in_head f.txt'

# The command's form: --tree and --base, each once, in either order.
fresh; printf 'x\n' >"$wt/f.txt"
stage || exit 1
before=$(state)
form() { # <arguments after the worktree>...
  printf 'm' | env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 w=$3 && shift 3 && mentat_git "$h" commit "$w" "$@"' _ "$root" "$home" "$wt" "$@" >"$tmp/out" 2>&1
  rc=$?
}
for a in "" "--tree $tree" "--base $base" "--tree $tree --tree $tree" "--tree $tree --base" "--tree $tree --base $base extra" "--tree $tree --other $base"; do
  # shellcheck disable=SC2086 # Each case is its words.
  form $a
  check "1: commit ${a:-with no options} prints its usage and exits 64, nothing changed" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: mentat-git commit <worktree> --tree <id> --base <commit>" "$tmp/out" && [ "$(state)" = "$before" ]'
done
form --base "$base" --tree "$tree"
check "1: --base before --tree commits" '[ "$rc" = 0 ] && in_head f.txt'

# g. No commit identity.
fresh; printf 'x\n' >"$wt/f.txt"
rm "$home/.gitconfig"; before=$(state)
run "m"
check "g: no identity in the repository or the user's config refuses" 'refused "no commit identity"'
fresh; printf 'x\n' >"$wt/f.txt"
printf '[user]\n\tname = Account User\n' >"$home/.gitconfig"; before=$(state)
run "m"
check "g: a name with no email refuses" 'refused "no commit identity"'

# mentat-git worktree <branch>, run from inside the repository.
# wstate: what a refused or failed worktree run must leave as it was: every branch with its
# commit and upstream, the worktree records, the repository's config, index and HEAD, every
# entry of its git directory, and every file and folder of the main checkout (.claude too).
wstate() {
  { git -C "$repo" for-each-ref --format='%(refname) %(objectname) %(upstream)'
    git -C "$repo" worktree list --porcelain
    shasum "$common/config" "$common/index" "$common/HEAD"
    (cd "$common" && find . | LC_ALL=C sort)
    find "$repo" -path "$common" -prune -o -print | LC_ALL=C sort
  } 2>&1
}
# wrun <branch> [current folder]: mentat_git worktree with the invented account home, under
# env -i and run_path, from the folder (the repository by default); its standard output in
# $tmp/stdout, its errors in $tmp/out.
wrun() {
  (cd "${2-$repo}" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && mentat_git "$2" worktree "$3"' _ "$root" "$home" "$1") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# wrefused <what>: refused (exit 1, mentat-git's message, nothing printed) with nothing made or changed.
wrefused() { [ "$rc" = 1 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]; }
# made <branch> <folder name>: the worktree was made, its path the only line printed, on the
# branch, with its files checked out, and nothing left in the git directory.
made() {
  local p="$repo/.claude/worktrees/$2"
  [ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$p" ] && [ "$(wc -l <"$tmp/stdout")" -eq 1 ] &&
    [ "$(git -C "$p" symbolic-ref HEAD)" = "refs/heads/$1" ] &&
    [ "$(git -C "$p" rev-parse --path-format=absolute --git-common-dir)" = "$common" ] &&
    [ -f "$p/kept.txt" ] && [ -z "$(git -C "$p" status --porcelain)" ] || return 1
  for p in "$common"/*mentat-git* "$common"/*lock*; do [ ! -e "$p" ] || return 1; done
}
no_upstream() { ! git -C "$repo" rev-parse -q --verify "$1@{upstream}" >/dev/null 2>&1 && [ -z "$(git -C "$repo" config --get-regexp "^branch\.$1\." 2>/dev/null)" ]; }

# h. A new branch: made from origin's default branch as last fetched (here one commit behind
# main), with no upstream, though origin is a remote git would set one from (never fetched).
fresh
git -C "$repo" config remote.origin.url "$tmp/r/no such remote" &&
  git -C "$repo" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' || exit 1
o=$(git -C "$repo" rev-parse main)
printf 'later\n' >"$repo/later.txt" && git -C "$repo" add later.txt && git -C "$repo" commit -q -m later || exit 1
wrun feat/new
check "h: a new branch's worktree is made, its path printed alone, exit 0" 'made feat/new feat-new'
check "h: the new branch starts at origin's default branch as last fetched, not the local one" '[ "$(git -C "$repo" rev-parse feat/new)" = "$o" ] && [ ! -e "$repo/.claude/worktrees/feat-new/later.txt" ]'
check "h: the new branch has no upstream" 'no_upstream feat/new'
check "h: the main checkout is untouched" '[ "$(git -C "$repo" symbolic-ref HEAD)" = refs/heads/main ] && [ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ]'
printf 'x\n' >"$repo/.claude/worktrees/feat-new/f.txt"
run "in the new worktree" "$repo/.claude/worktrees/feat-new"
check "h: mentat-git commit then commits in the new worktree" '[ "$rc" = 0 ] && [ "$(git -C "$repo" show feat/new:f.txt)" = x ]'

# With no .claude folder yet, the run makes it.
fresh
git -C "$repo" worktree remove --force "$wt" && git -C "$repo" branch -q -D feat/x && rm -rf "$repo/.claude" || exit 1
wrun new
check "h: with no .claude folder, it is made and the worktree in it" 'made new new && no_upstream new'

# The repository is the checkout in the checkouts folder the current folder is in, however deep.
fresh
mkdir -p "$wt/sub dir"
wrun new "$wt/sub dir"
check "h (3b, 3f): run from a folder deep inside the repository's agent worktree, the worktree is made in the repository" 'made new new'
# 3b: a folder in a repository nested in a checkout is refused, both repositories untouched.
fresh
git init -q -b main "$repo/nested repo" && git -C "$repo/nested repo" commit -q --allow-empty -m first || exit 1
before=$(wstate) nbefore=$(git -C "$repo/nested repo" for-each-ref)
wrun new "$repo/nested repo"
check "h (3b): run from a repository nested in a checkout, it is refused, both repositories untouched" 'wrefused "is in a repository nested in the checkout $repo" && [ ! -e "$repo/nested repo/.claude" ] && [ "$(git -C "$repo/nested repo" for-each-ref)" = "$nbefore" ]'

# A branch named worktrees, like the folder its worktree goes in, is made like any other.
fresh
wrun worktrees
check "h: a branch named worktrees gets its worktree in the worktrees folder" 'made worktrees worktrees && no_upstream worktrees'
fresh
git -C "$repo" worktree remove --force "$wt" && git -C "$repo" branch -q -D feat/x && rm -rf "$repo/.claude/worktrees" || exit 1
wrun worktrees
check "h: with no worktrees folder yet, a branch named worktrees gets its worktree in a new one" 'made worktrees worktrees'

# warun <branch> <arguments after the branch>...: mentat_git worktree with those arguments.
warun() {
  (cd "$repo" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" worktree "$@"' _ "$root" "$home" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# wlocked: the branch exists, which is the lock: exit 3, mentat-git's message, nothing made or changed.
wlocked() { [ "$rc" = 3 ] && grep -q "^mentat-git: .*already exists, which is the lock" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]; }

# i. An existing local branch checked out nowhere: with --resume, the worktree made on it, the
# branch as it was; without, the branch is the lock, and nothing is made.
fresh
git -C "$repo" branch free main && git -C "$repo" config branch.free.remote origin &&
  git -C "$repo" config branch.free.merge refs/heads/free || exit 1
o=$(git -C "$repo" rev-parse free)
before=$(wstate)
wrun free
check "i: an existing branch without --resume is the lock: exit 3, nothing made" 'wlocked'
warun free --resume
check "i: with --resume, an existing branch's worktree is made on it, exit 0" 'made free free'
check "i: the existing branch is as it was, its upstream setting kept" '[ "$(git -C "$repo" rev-parse free)" = "$o" ] && [ "$(git -C "$repo" config branch.free.merge)" = refs/heads/free ]'
fresh
before=$(wstate)
warun free --resume
check "i: --resume for a branch that does not exist refuses, making no branch" 'wrefused "free does not exist" && ! git -C "$repo" rev-parse -q --verify refs/heads/free >/dev/null'
fresh
before=$(wstate)
wrun feat/x
check "i: a branch checked out in another worktree, without --resume, is the lock" 'wlocked'

# r. A committed symlink is checked out as a plain file holding its target, never a link
# that a reader outside the sandbox would follow; the worktree keeps core.symlinks false, so
# git there sees no change and a commit keeps the symlink.
fresh
mkdir -p "$tmp/r/outside" && printf 'outside secret\n' >"$tmp/r/outside/secret" || exit 1
ln -s "$tmp/r/outside/secret" "$repo/link" && git -C "$repo" add link && git -C "$repo" commit -q -m link &&
  git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
wrun feat/link
lwt=$repo/.claude/worktrees/feat-link
check "r: a committed symlink is checked out as a plain file holding its target" 'made feat/link feat-link && [ ! -L "$lwt/link" ] && [ -f "$lwt/link" ] && [ "$(cat "$lwt/link")" = "$tmp/r/outside/secret" ]'
check "r: the worktree keeps core.symlinks false, and git there sees no change" '[ "$(git -C "$lwt" config core.symlinks)" = false ] && [ -z "$(git -C "$lwt" status --porcelain)" ]'
check "r: the main checkout still checks out symlinks" '[ -L "$repo/link" ] && [ "$(git -C "$repo" config --bool core.symlinks || echo true)" != false ]'
printf 'y\n' >"$lwt/y.txt"
# Staged with mentat-stage itself, which reads the worktree's own config, as an agent stages.
staged=$("$root/bin/mentat-stage" "$lwt" 2>/dev/null) && tree=$(printf '%s' "$staged" | awk '{print $2}') && base=$(printf '%s' "$staged" | awk '{print $4}')
commit_run "in the symlink worktree" "$lwt"
check "r: a commit there keeps the symlink a symlink" '[ "$rc" = 0 ] && [ "$(git -C "$repo" ls-tree feat/link link | cut -c1-6)" = 120000 ]'
# The repository's config cannot take extensions.worktreeConfig (another git holds its lock):
# nothing made, and once the lock is gone a retry makes the worktree.
fresh
: >"$common/config.lock"
before=$(wstate)
wrun feat/locked
check "r: a repository config that cannot be written refuses, nothing made (no branch, worktree or record)" \
  'wrefused "extensions.worktreeConfig" && ! git -C "$repo" rev-parse -q --verify refs/heads/feat/locked >/dev/null && [ ! -e "$repo/.claude/worktrees/feat-locked" ] && [ -z "$(grep -l "feat-locked" "$common"/worktrees/*/gitdir 2>/dev/null)" ]'
rm -f "$common/config.lock"
wrun feat/locked
check "r: once the lock is gone, a retry makes the worktree" 'made feat/locked feat-locked && [ "$(git -C "$repo" config --bool extensions.worktreeConfig)" = true ]'

# p. worktree --agent <name>: the worktree's own record in the git directory names the agent
# and the branch it was made for, which mentat-git push and pr create require; with no --agent there is
# no such record.
# agent_record <folder name>: the agent record in the worktree's own record folder.
agent_record() { cat "$(git -C "$repo/.claude/worktrees/$1" rev-parse --absolute-git-dir)/mentat-agent" 2>/dev/null; }
fresh
warun feat/new --agent codex
check "p: worktree --agent makes the worktree, its path printed alone" 'made feat/new feat-new'
check "p: worktree --agent records the agent and the branch in the worktree's record in the git directory" '[ "$(agent_record feat-new)" = "$(printf "agent codex\nbranch refs/heads/feat/new")" ]'
fresh
git -C "$repo" branch free main || exit 1
warun free --resume --agent antigravity.1
check "p: worktree --resume --agent on an existing branch records the agent and that branch" 'made free free && [ "$(agent_record free)" = "$(printf "agent antigravity.1\nbranch refs/heads/free")" ]'
fresh
wrun feat/new
check "p: worktree with no --agent makes no agent record" 'made feat/new feat-new && [ -z "$(agent_record feat-new)" ] && [ ! -e "$common/worktrees/feat-new/mentat-agent" ]'
fresh
before=$(wstate)
warun feat/new --agent "../codex"
check "p: worktree --agent with an invalid name refuses, nothing made" 'wrefused "../codex is not a valid agent name"'
for a in "--agent" "codex" "--agent codex extra" "--other codex" "--resume --resume" "--agent codex --agent codex"; do
  fresh
  before=$(wstate)
  # shellcheck disable=SC2086 # Each case is its words.
  warun feat/new $a
  check "p: worktree feat/new $a prints its usage and exits 64, nothing made" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git worktree <branch> \[--agent <name>\] \[--resume\] (from inside the repository)" "$tmp/out" && [ "$(wstate)" = "$before" ]'
done

# x. The agent that made a branch with worktree --agent owns it for the branch's life, outside
# the worktree's record: once its worktree is removed, only that agent resumes it.
owner_of() { cat "$common/mentat-owners/$1" 2>/dev/null; }
fresh
warun feat/o --agent codex
check "x: worktree --agent making a new branch records the agent as its owner in the git directory" 'made feat/o feat-o && [ "$(owner_of feat/o)" = "agent codex" ]'
git -C "$repo" worktree remove --force "$repo/.claude/worktrees/feat-o" || exit 1
before=$(wstate)
warun feat/o --resume --agent antigravity
check "x: another agent resuming the branch after the worktree is removed refuses, nothing made" 'wrefused "feat/o belongs to the agent codex; taking it over is the maintainer.s step"'
warun feat/o --resume
check "x: resuming an owned branch with no --agent refuses, nothing made" 'wrefused "feat/o belongs to the agent codex"'
warun feat/o --resume --agent codex
check "x: the owner resumes its branch" 'made feat/o feat-o && [ "$(agent_record feat-o)" = "$(printf "agent codex\nbranch refs/heads/feat/o")" ] && [ "$(owner_of feat/o)" = "agent codex" ]'
fresh
git -C "$repo" branch free main || exit 1
warun free --resume --agent antigravity
check "x: a branch with no owner record (made outside mentat-git) resumes as before, recording no owner" 'made free free && [ -z "$(owner_of free)" ]'
fresh
wrun feat/n
check "x: worktree with no --agent records no owner" 'made feat/n feat-n && [ ! -e "$common/mentat-owners" ]'
# A branch deleted with plain git leaves its owner file, which is then stale: making the branch
# again removes it, or with --agent replaces it, so the old owner holds nothing.
stale_owner() { # [arguments after the branch]...
  fresh
  warun feat/s --agent codex
  [ "$rc" = 0 ] && git -C "$repo" worktree remove --force "$repo/.claude/worktrees/feat-s" && git -C "$repo" branch -q -D feat/s || exit 1
  warun feat/s "$@"
}
stale_owner
check "x: worktree making a branch whose owner file is stale (its branch deleted with plain git) removes that file" 'made feat/s feat-s && [ ! -e "$common/mentat-owners" ]'
git -C "$repo" worktree remove --force "$repo/.claude/worktrees/feat-s" || exit 1
warun feat/s --resume --agent antigravity
check "x: once the stale owner file is gone, any agent resumes the branch" 'made feat/s feat-s'
stale_owner --agent antigravity
check "x: worktree --agent making a branch whose owner file is stale replaces it with the new owner" 'made feat/s feat-s && [ "$(owner_of feat/s)" = "agent antigravity" ]'

# j. Refused, nothing made.
wrefuse() { # <setup> <branch> <what is refused> <message> [current folder [--resume]]
  local why=$4
  fresh
  eval "$1"
  before=$(wstate)
  if [ -n "${6-}" ]; then warun "$2" "$6"; else wrun "$2" ${5+"$5"}; fi
  check "j: $3 refuses, nothing made" 'wrefused "$why"'
}
wrefuse : main "the branch main" "main is origin's default branch or main or master"
wrefuse : master "the branch master" "master is origin's default branch or main or master"
wrefuse 'git -C "$repo" update-ref refs/remotes/origin/trunk main && git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk' trunk "origin's default branch trunk" "trunk is origin's default branch"
wrefuse : MAIN "main in another case" "MAIN is origin's default branch or main or master"
wrefuse 'git -C "$repo" branch Free main' free "a name that differs only in case from an existing branch" "free differs only in case from an existing branch"
wrefuse : "bad name" "a name with a space" "is not a valid branch name"
wrefuse : -x "a name starting with -" "is not a valid branch name"
wrefuse : a..b "a name with .." "is not a valid branch name"
wrefuse : HEAD "the name HEAD" "is not a valid branch name"
wrefuse : "@{-1}" "the name @{-1}" "is not a valid branch name"
wrefuse : feat/x "a branch checked out in another worktree, with --resume" "feat/x is checked out in" "$repo" --resume
wrefuse 'git -C "$repo" switch -q -c side' side "a branch checked out in the main checkout, with --resume" "side is checked out in" "$repo" --resume
wrefuse 'mkdir "$repo/.claude/worktrees/feat-new"' feat/new "an existing folder of that name" "already exists"
wrefuse 'git -C "$repo" worktree add -q -b a-b "$repo/.claude/worktrees/a-b"' a/b "a name whose folder another branch's worktree has" "already exists"
wrefuse ': >"$repo/.claude/worktrees/new"' new "an existing file of that name" "already exists"
wrefuse 'mkdir "$repo/.claude/worktrees/worktrees"' worktrees "an existing folder named worktrees for the branch worktrees" "already exists"
wrefuse 'mkdir "$tmp/r/outside" && ln -s "$tmp/r/outside" "$repo/.claude/worktrees/new"' new "a symlink of that name to an outside folder" "already exists"
wrefuse 'ln -s "$tmp/r/nowhere" "$repo/.claude/worktrees/new"' new "a dangling symlink of that name" "already exists"
wrefuse 'mkdir "$tmp/r/outside" && mv "$repo/.claude/worktrees" "$tmp/r/outside/worktrees" && ln -s "$tmp/r/outside/worktrees" "$repo/.claude/worktrees"' new "a symlinked worktrees folder" "worktrees is a symlink or not a folder"
wrefuse 'mv "$repo/.claude" "$repo/real claude" && ln -s "real claude" "$repo/.claude"' new "a symlinked .claude folder" ".claude is a symlink or not a folder"
wrefuse 'git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD' new "no origin/HEAD" "default branch is not recorded"
wrefuse 'git -C "$repo" update-ref -d refs/remotes/origin/main' new "an origin/HEAD naming a missing origin/main" "default branch is not recorded"
wrefuse 'cfset "$tmp/other"' new "a repository outside the checkouts folder (3c)" "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"
wrefuse 'rm "$home/.config/mentat/config.json"' new "no settings file (3e)" "$CF_UNSET"
wrefuse 'rm "$home/.config/mentat/config.json" && printf "%s\n" "$tmp/r" >"$home/.config/mentat/checkouts-folder"' new "an old checkouts folder file naming the folder, with no settings file (3e)" "$CF_UNSET"
wrefuse 'mkdir "$tmp/r/elsewhere" && mv "$home/.config/mentat/config.json" "$tmp/r/elsewhere/listed" && ln -s "$tmp/r/elsewhere/listed" "$home/.config/mentat/config.json"' new "a settings file that is a symlink (3e)" "config.json is a symlink; nothing changed"
wrefuse 'mkdir "$tmp/r/elsewhere" && mv "$home/.config" "$tmp/r/elsewhere/.config" && ln -s "$tmp/r/elsewhere/.config" "$home/.config"' new "a symlinked ~/.config (3e)" "config.json is not in the home's own .config/mentat folder"
wrefuse 'mkdir "$tmp/r/elsewhere" && mv "$home/.config/mentat" "$tmp/r/elsewhere/mentat" && ln -s "$tmp/r/elsewhere/mentat" "$home/.config/mentat"' new "a symlinked ~/.config/mentat (3e)" "config.json is not in the home's own .config/mentat folder"

# The command's form: the repository comes from the current folder's path alone.
wform() { # <setup> <what is refused> <message> <current folder>
  local why=$3
  fresh
  eval "$1"
  before=$(wstate)
  wrun new "$4"
  check "j: run from $2 refuses, nothing made" 'wrefused "$why" && no_marker'
}
wform 'mkdir "$tmp/away"' "a folder outside the checkouts folder (3c)" "the current folder .* is in no checkout in the folder" "$tmp/away"
wform 'mkdir "$tmp/r 2"' "a folder whose path only starts with the checkouts folder's (3c)" "is in no checkout in the folder" "$tmp/r 2"
wform : "the checkouts folder itself (3d)" "the current folder $tmp/r is the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names, not a checkout in it" "$tmp/r"
wform 'mkdir "$tmp/r/away"' "a folder in the checkouts folder with no .git of its own" "away/.git is not the repository's own git folder" "$tmp/r/away"
wform 'rm -f "$tmp/folder link" && ln -s "$tmp/r" "$tmp/folder link" && cfset "$tmp/folder link"' "a checkout through a symlink the setting names" "MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json: the folder it names has a symlink on its path, so mentat-git refuses every repository" "$tmp/folder link/main repo"
# A .git in the current folder naming the repository's records, or linking to its git folder,
# is never read.
wform 'mkdir "$tmp/r/away" && printf "gitdir: %s\n" "$gitdir" >"$tmp/r/away/.git"' "a folder in the checkouts folder whose .git file names a checkout's records" "away/.git is not the repository's own git folder" "$tmp/r/away"
wform 'mkdir "$tmp/r/away" && ln -s "$common" "$tmp/r/away/.git"' "a folder in the checkouts folder whose .git links to a checkout's git folder" "away/.git is not the repository's own git folder" "$tmp/r/away"

# Program-running config is refused before anything runs; the user's global config runs nothing.
wunsafe() { # <name> <setup command> <refusal>
  local why=$3
  fresh
  eval "$2"
  before=$(wstate)
  wrun new
  check "j: $1 refuses, running nothing" 'wrefused "$why" && no_marker'
}
wunsafe "a post-checkout hook of the repository's own" 'cp "$tmp/stub/mark" "$common/hooks/post-checkout"' "git hooks of its own"
wunsafe "a smudge filter, with the branch's .gitattributes naming it" 'printf "*.txt filter=m\n" >"$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m attrs && git -C "$repo" update-ref refs/remotes/origin/main main && git -C "$repo" config filter.m.smudge "$prog"' "can run a program (filter.m.smudge)"
wunsafe "a filter process" 'git -C "$repo" config filter.m.process "$prog"' "can run a program (filter.m.process)"
wunsafe "a hooks path outside the git directory" 'mkdir "$tmp/r/hooks" && cp "$tmp/stub/mark" "$tmp/r/hooks/post-checkout" && git -C "$repo" config core.hooksPath "$tmp/r/hooks"' "outside its git directory"
wunsafe "core.fsmonitor naming a program" 'git -C "$repo" config core.fsmonitor "$prog"' "core.fsmonitor"
wunsafe "an include" 'printf "[filter \"m\"]\n\tsmudge = %s\n" "$prog" >"$tmp/r/inc" && git -C "$repo" config include.path "$tmp/r/inc"' "includes another file"

fresh
mkdir "$tmp/r/global hooks" && cp "$tmp/stub/mark" "$tmp/r/global hooks/post-checkout"
{
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n'
  printf '[core]\n\thooksPath = %s\n\tfsmonitor = %s\n' "$tmp/r/global hooks" "$prog"
  printf '[filter "m"]\n\tsmudge = %s\n\tprocess = %s\n' "$prog" "$prog"
  printf '[branch]\n\tautoSetupMerge = always\n'
} >"$home/.gitconfig"
printf '*.txt filter=m\n' >"$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m attrs &&
  git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
wrun new
check "j: the user's global hooks, filters and fsmonitor run nothing on checkout" 'made new new && no_marker && no_upstream new'

# Mentat's post-checkout hook, as git worktree add runs it (in the new worktree, with no
# GIT_DIR or GIT_WORK_TREE), never runs the repository's own hook.
fresh
cp "$tmp/stub/mark" "$common/hooks/post-checkout"
postco() { # <"" (MENTAT_OWN_HOOK unset) | pinned> [folder the hook runs in]
  env -i PATH="$tmp/stub:$fixed" /bin/bash --noprofile --norc -c '
    . "$1/lib/mentat-git.sh" && mg_common=$2 mg_gitdir=$2 && mg_env && cd "$3" && [ -n "$4" ] || unset MENTAT_OWN_HOOK
    unset GIT_DIR GIT_WORK_TREE
    "$mg_hooks/post-checkout" 0 0 1' _ "$root" "$common" "${2-$wt}" "$1" >"$tmp/out" 2>&1
}
postco ""
check "j: (the check below can see a chained post-checkout hook)" '[ -e "$marker" ]'
rm -f "$marker"
postco pinned
check "j: Mentat's post-checkout hook under mentat-git never runs the repository's own" 'no_marker && [ -z "$(ls -A "$common" | grep mentat-git)" ]'

# What the case below rests on: git worktree add runs post-checkout in the new folder, with
# GIT_DIR and GIT_WORK_TREE unset, so a hook finds the git folder from the folder's .git.
fresh
mkdir "$tmp/r/probe hooks"
printf '#!/bin/sh\n{ pwd -P; printf "%%s|%%s\\n" "${GIT_DIR-unset}" "${GIT_WORK_TREE-unset}"; } >%s\n' "$(printf '%q' "$tmp/r/probe.out")" >"$tmp/r/probe hooks/post-checkout"
chmod +x "$tmp/r/probe hooks/post-checkout"
git -C "$repo" -c core.hooksPath="$tmp/r/probe hooks" worktree add -q -b probe "$tmp/r/probe wt" main >/dev/null 2>&1
check "j: (git runs post-checkout for worktree add in the new folder, with no GIT_DIR or GIT_WORK_TREE)" '[ "$(cat "$tmp/r/probe.out" 2>/dev/null)" = "$(printf "%s\nunset|unset" "$tmp/r/probe wt")" ]'

# The new folder's .git, which a sandbox can rewrite, names a git folder the sandbox made,
# whose common folder holds a post-checkout hook: under mentat-git, Mentat's hook reads
# neither and runs nothing, while plain git still chains as before.
evil() {
  fresh
  mkdir -p "$tmp/r/evil/common/hooks" "$tmp/r/evil/gd" "$tmp/r/new wt" || exit 1
  cp "$tmp/stub/mark" "$tmp/r/evil/common/hooks/post-checkout"
  printf '../common\n' >"$tmp/r/evil/gd/commondir"
  printf 'gitdir: %s\n' "$tmp/r/evil/gd" >"$tmp/r/new wt/.git"
}
evil
postco "" "$tmp/r/new wt"
check "j: (the check below can see a hook the folder's .git leads to)" '[ -e "$marker" ]'
evil
postco pinned "$tmp/r/new wt"
check "j: under mentat-git, Mentat's post-checkout hook never follows a sandbox-written .git to a hook" 'no_marker'
# MENTAT_GIT_COMMON alone, with no MENTAT_OWN_HOOK entry, skips nothing for plain git.
fresh
cp "$tmp/stub/mark" "$common/hooks/post-checkout"
(cd "$wt" && env -i PATH="$fixed" MENTAT_GIT_COMMON="$common" /bin/bash --noprofile --norc "$root/git-hooks/hooks/post-checkout" 0 0 1) >"$tmp/out" 2>&1
check "j: MENTAT_GIT_COMMON alone does not skip the repository's own hook for plain git" '[ -e "$marker" ]'

# k. Checkout fails midway (a file's object is missing), after git made the folder, the
# record and any new branch: nothing is left behind, and an existing branch is as it was.
broken() { # <setup>: origin/main and main at a commit whose new file's object is gone.
  fresh
  printf 'lost\n' >"$repo/lost.txt" && git -C "$repo" add lost.txt && git -C "$repo" commit -q -m lost &&
    git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
  obj=$(git -C "$repo" rev-parse main:lost.txt) && rm -f "$common/objects/${obj:0:2}/${obj:2}" || exit 1
  eval "$1"
  before=$(wstate)
}
broken :
wrun new
check "k: a new branch whose checkout fails leaves no folder, record or branch" 'wrefused "could not make the worktree" && ! git -C "$repo" rev-parse -q --verify refs/heads/new >/dev/null'
broken 'git -C "$repo" branch free main'
warun free --resume
check "k: an existing branch whose checkout fails is left as it was, with no folder or record" 'wrefused "could not make the worktree"'
broken 'git -C "$repo" worktree remove --force "$wt" && git -C "$repo" branch -q -D feat/x && rm -rf "$repo/.claude"'
wrun new
check "k: a failed checkout leaves no .claude folder the run made" 'wrefused "could not make the worktree" && [ ! -e "$repo/.claude" ]'

# git worktree add succeeding, then failing or an interrupt (TERM) to mentat-git: a git put
# first on PATH runs the real one, then exits 1 or sends TERM. mentat-git itself removes all
# git made.
mkdir -p "$tmp/term"
# The swaps are a sandbox's: it can write the main checkout (.claude included), not .git.
wbreak() { # <fail | term | hide (git lists no branch, as when one is made meanwhile) | swap-after | swap-before | plant> <branch> [arguments after the branch]...
  local act g word=add w swap
  g=$(printf '%q' "$real_git")
  w=$(printf '%q' "$repo/.claude/worktrees")
  # The worktrees folder moved aside and a symlink to an outside folder put in its place.
  swap="/bin/mv $w $(printf '%q' "$repo/.claude/real wts") && /bin/ln -s $(printf '%q' "$tmp/r/outside") $w"
  case "$1" in
    fail) act="$g \"\$@\"; rc=1" ;;
    term) act="$g \"\$@\"; rc=\$?; kill -TERM \"\$PPID\"" ;;
    hide) act="rc=0" word=for-each-ref ;;
    swap-after) act="$g \"\$@\"; $swap; rc=1" ;;
    swap-before) act="$swap; $g \"\$@\"; rc=\$?" ;;
    plant) act="/bin/rmdir $w/new 2>/dev/null; /bin/ln -s $(printf '%q' "$tmp/r/outside/new") $w/new; $g \"\$@\"; rc=\$?" ;;
    # A real folder at the name, holding a symlink of the same name to an outside folder,
    # for a move into a folder that exists.
    # Another worktree's folder swapped for a symlink to the new one git just made in the
    # temporary folder, so that worktree's record seems to name it; then exit 1, or git's own.
    steer-fail | steer)
      act="$g \"\$@\"; rc=\$?; /bin/mv $(printf '%q' "$wt") $(printf '%q' "$repo/.claude/wt aside") && /bin/ln -s $(printf '%q' "$common")/mentat-git.*/w/.claude/worktrees/zz $(printf '%q' "$wt")"
      [ "$1" = steer ] || act="$act; rc=1" ;;
    plant-folder) act="/bin/mkdir -p $w/new && /bin/ln -s $(printf '%q' "$tmp/r/outside/new") $w/new/new; $g \"\$@\"; rc=\$?" ;;
  esac
  printf '#!/bin/bash\nfor a; do [ "$a" != %s ] || { %s; exit "$rc"; }; done\nexec %s "$@"\n' "$word" "$act" "$g" >"$tmp/term/git"
  chmod +x "$tmp/term/git"
  run_path=$tmp/term:$tmp/stub:$fixed
  warun "${@:2}"
  run_path=$tmp/stub:$fixed
}
fresh; before=$(wstate)
wbreak fail new
check "k: git worktree add failing after it made a new branch's worktree leaves nothing behind" 'wrefused "could not make the worktree"'
fresh; before=$(wstate)
wbreak fail new --agent codex
check "x: a failure after an owned new branch was made leaves no branch or owner record" 'wrefused "could not make the worktree" && [ ! -e "$common/mentat-owners/new" ]'
fresh; git -C "$repo" branch free main; before=$(wstate)
wbreak fail free --resume
check "k: git worktree add failing after it made an existing branch's worktree leaves the branch as it was" 'wrefused "could not make the worktree"'
# The repository already has the format git upgrades it to for relative records, as after
# any earlier relative worktree; git's upgrade itself is not undone.
fresh
git -C "$repo" config core.repositoryformatversion 1 && git -C "$repo" config extensions.relativeWorktrees true &&
  git -C "$repo" config worktree.useRelativePaths true || exit 1
before=$(wstate)
wbreak fail new
check "k: with relative worktree records, a failure after git made the worktree leaves nothing behind" 'wrefused "could not make the worktree"'
fresh; before=$(wstate)
wbreak term new
check "k: an interrupt once git worktree add made the worktree leaves nothing behind" '[ "$rc" = 143 ] && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]'
# A branch made by another command after mentat-git found no branch of that name is never
# deleted: not when the run is then refused, nor when it cannot make the branch itself.
fresh; git -C "$repo" branch free main && mkdir "$repo/.claude/worktrees/free"; before=$(wstate)
wbreak hide free
check "k: a refusal after another command made the branch leaves that branch" 'wrefused "already exists"'
fresh; git -C "$repo" branch free main; before=$(wstate)
wbreak hide free
check "k: a branch another command made meanwhile, at the same commit, is left as it was, and is the lock" 'wlocked'

# j. A folder on the way swapped for a symlink to an outside folder after the checks: nothing
# outside is written, removed or run, and nothing is made.
unmade() { [ "$rc" = 1 ] && [ ! -s "$tmp/stdout" ] && ! git -C "$repo" rev-parse -q --verify refs/heads/new >/dev/null && [ ! -e "$common/worktrees/new" ] && [ -z "$(cd "$common" && find . -name 'mentat-git.*')" ]; }
fresh; mkdir -p "$tmp/r/outside/new" && printf 'kept\n' >"$tmp/r/outside/new/precious"
wbreak swap-after new
check "j: the worktrees folder swapped for a symlink before the cleanup removes nothing outside" '[ -f "$tmp/r/outside/new/precious" ] && unmade'
fresh; mkdir "$tmp/r/outside"
wbreak swap-before new
check "j: the worktrees folder swapped for a symlink during git worktree add writes nothing outside" '[ ! -e "$tmp/r/outside/new" ] && [ -z "$(ls -A "$tmp/r/outside")" ] && unmade && grep -q "^mentat-git: .*changed while the worktree was made" "$tmp/out" && [ ! -e "$repo/.claude/real wts/new" ]'
# The same with --agent, failing after the agent record is written: no record is left.
fresh; mkdir "$tmp/r/outside"
wbreak swap-before new --agent codex
check "p: worktree --agent failing after its records were written leaves no agent record" 'unmade && grep -q "^mentat-git: .*changed while the worktree was made" "$tmp/out" && [ -z "$(find "$common" -name mentat-agent)" ]'
fresh; mkdir -p "$tmp/r/outside/new"
wbreak plant new
check "j: a symlink to an outside folder put at the worktree's name during git worktree add writes nothing outside" '[ -z "$(ls -A "$tmp/r/outside/new")" ] && [ -L "$repo/.claude/worktrees/new" ] && unmade && grep -q "^mentat-git: could not put the worktree in place" "$tmp/out"'
# Another worktree's record, which names a folder a sandbox can swap, is never taken for the
# new worktree's: it is neither rewritten nor removed.
fresh; rec_before=$(cat "$gitdir/gitdir")
wbreak steer-fail zz
check "j: another worktree's record, its folder swapped for a symlink to the new one, is not removed on a failure" '[ "$rc" = 1 ] && [ "$(cat "$gitdir/gitdir" 2>/dev/null)" = "$rec_before" ] && [ ! -e "$common/worktrees/zz" ]'
fresh; rec_before=$(cat "$gitdir/gitdir")
wbreak steer zz
check "j: another worktree's record, its folder swapped for a symlink to the new one, is not rewritten" '[ "$rc" = 0 ] && [ "$(cat "$gitdir/gitdir" 2>/dev/null)" = "$rec_before" ] && [ "$(cat "$repo/.claude/worktrees/zz/.git")" = "gitdir: $common/worktrees/zz" ]'
fresh; mkdir -p "$tmp/r/outside/new"
wbreak plant-folder new
check "j: a folder put at the worktree's name during git worktree add, holding a symlink outside, gets nothing written through it" '[ -z "$(ls -A "$tmp/r/outside/new")" ] && [ "$(ls -A "$repo/.claude/worktrees/new")" = new ] && unmade && grep -q "^mentat-git: could not put the worktree in place" "$tmp/out"'
rm -rf "$tmp/term"

# mentat-git fetch --agent <name>, run from inside the repository. Neither the real Keychain
# nor the network is used. A security stub gives an invented token for the item of service
# mentat-read-github and account codex while $fs/item holds one, logging each call. A git put
# first on PATH stands in for github.com: for ls-remote and fetch of
# https://github.com/invented-owner/invented-repo.git it logs its arguments and environment,
# asks the real git credential fill, with the same config, what git would offer other hosts
# and github.com (its errors, and the helper's, then shown as git's would be), accepts only the token in $fs/accepted while $fs/private exists, and then
# runs the real git on a local bare repository in the URL's place.
fs=$tmp/fetch
mkdir -p "$fs/bin"
# Invented tokens, built in pieces so this file holds no whole one.
tok_ok="Inv"; tok_ok="${tok_ok}ented_read_"; for _p in 7Qx2 Lm9w R4kZ; do tok_ok="${tok_ok}${_p}"; done
tok_bad="Inv"; tok_bad="${tok_bad}ented_stale_"; for _p in 3Hd8 Vn2c P6tY; do tok_bad="${tok_bad}${_p}"; done
qfs=$(printf '%q' "$fs")
cat >"$fs/bin/security" <<EOF
#!/bin/bash
fs=$qfs
printf '%s|%s\n' "\${HOME-unset}" "\$*" >>"\$fs/security.log"
cmd=\$1 s="" a="" w=""
while [ \$# -gt 0 ]; do case "\$1" in -s) s=\$2; shift ;; -a) a=\$2; shift ;; -w) w=yes ;; esac; shift; done
if [ "\$cmd" = find-generic-password ] && [ "\$s" = mentat-read-github ] && [ "\$a" = codex ] && [ "\$w" = yes ] && [ -f "\$fs/item" ]; then
  cat "\$fs/item"; exit 0
fi
echo 'security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.' >&2
exit 44
EOF
cat >"$fs/bin/git" <<EOF
#!/bin/bash
fs=$qfs real=$(printf '%q' "$real_git")
printf '%s\n' "\$*" >>"\$fs/argv"
sub=""
for a; do case "\$a" in ls-remote | fetch) sub=\$a; break ;; esac; done
[ -n "\$sub" ] || exec "\$real" "\$@"
env >>"\$fs/env"
cfg=() args=() prev="" url=""
for a; do
  [ "\$prev" != -c ] || cfg+=(-c "\$a")
  prev=\$a
  case "\$a" in https://*) url=\$a; args+=("\$fs/remote.git") ;; *) args+=("\$a") ;; esac
done
[ "\$url" = https://github.com/invented-owner/invented-repo.git ] || { echo "stub: no remote \$url" >&2; exit 128; }
offered() { printf 'protocol=%s\nhost=%s\n\n' "\$1" "\$2" | "\$real" "\${cfg[@]}" credential fill 2>/dev/null; }
for h in https:gist.github.com http:github.com https:github.com.example.test; do
  ! offered "\${h%%:*}" "\${h#*:}" | grep -q '^password=' || printf '%s\n' "\$h" >>"\$fs/offered-elsewhere"
done
# Its errors, and the helper's, go where git's would.
got=\$(printf 'protocol=https\nhost=github.com\n\n' | "\$real" "\${cfg[@]}" credential fill) || got=""
case "\$got" in *password=*) echo token >>"\$fs/github-offer" ;; *) echo none >>"\$fs/github-offer" ;; esac
if [ -f "\$fs/private" ]; then
  [ -n "\$got" ] || { printf "fatal: could not read Username for 'https://github.com': terminal prompts disabled\n" >&2; exit 128; }
  case "\$got" in *"password=\$(cat "\$fs/accepted")"*) ;; *)
    printf "remote: Invalid username or token.\nfatal: Authentication failed for '%s'\n" "\$url" >&2; exit 128 ;;
  esac
fi
exec "\$real" "\${args[@]}"
EOF
chmod +x "$fs/bin/security" "$fs/bin/git"
# ffresh <origin URL> [private] [token in the item]: fresh, with that origin, and a github.com
# stand-in whose default branch trunk, its branch feature/one and its tag v1 are at a commit
# ahead of the local origin/main; it accepts $tok_ok alone while private.
ffresh() {
  fresh
  rm -f "$fs/argv" "$fs/env" "$fs/security.log" "$fs/offered-elsewhere" "$fs/github-offer" "$fs/private" "$fs/item"
  rm -rf "$fs/remote.git"
  git -C "$repo" config remote.origin.url "$1" && git -C "$repo" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' || exit 1
  git init -q --bare -b trunk "$fs/remote.git" || exit 1
  ahead=$(git -C "$repo" commit-tree -p main -m ahead "main^{tree}") &&
    git -C "$repo" push -q "$fs/remote.git" "$ahead:refs/heads/trunk" "$ahead:refs/heads/feature/one" "main:refs/tags/v1" || exit 1
  printf '%s\n' "$tok_ok" >"$fs/accepted"
  [ -z "${2-}" ] || : >"$fs/private"
  [ -z "${3-}" ] || printf '%s\n' "$3" >"$fs/item"
  heads=$(git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads/)
}
# frun [the arguments after fetch]: mentat_git fetch --agent codex (or those arguments) with
# the invented account home, from the repository (or $fdir, when a case sets it), the
# stand-ins first on PATH.
fdir=""
frun() {
  [ $# -gt 0 ] || set -- --agent codex
  (cd "${fdir:-$repo}" && exec env -i PATH="$fs/bin:$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" fetch "$@"' _ "$root" "$home" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# fetched: exit 0, its line printed alone, every branch of the stand-in in origin's
# remote-tracking refs, origin/HEAD naming its default branch, no tag, no FETCH_HEAD, the
# main checkout's branches as they were, and nothing left in the git directory.
fetched() {
  local p
  [ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "mentat-git: fetched invented-owner/invented-repo into refs/remotes/origin/, its default branch trunk" ] &&
    [ "$(git -C "$repo" rev-parse refs/remotes/origin/trunk)" = "$ahead" ] &&
    [ "$(git -C "$repo" rev-parse refs/remotes/origin/feature/one)" = "$ahead" ] &&
    [ "$(git -C "$repo" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/trunk ] &&
    ! git -C "$repo" rev-parse -q --verify refs/tags/v1 >/dev/null && [ ! -e "$common/FETCH_HEAD" ] &&
    [ "$(git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads/)" = "$heads" ] || return 1
  for p in "$common"/*mentat-git* "$common"/*lock*; do [ ! -e "$p" ] || return 1; done
}
# no_token: neither invented token is in any argument, environment, output or log, or
# anywhere in the git directory.
no_token() { ! grep -rqF -e "$tok_ok" -e "$tok_bad" "$tmp/out" "$tmp/stdout" "$fs/argv" "$fs/env" "$fs/security.log" "$common" 2>/dev/null; }
# remote_untouched: neither security nor the github.com stand-in was reached.
remote_untouched() { [ ! -e "$fs/security.log" ] && ! grep -qE '(^| )(ls-remote|fetch)( |$)' "$fs/argv" 2>/dev/null; }

# l. The agent's token item present, on a private repository: fetched with it.
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"
frun
check "l: with the agent's token item, a private repository's branches are fetched into origin's refs, origin/HEAD naming its default branch" 'fetched'
check "l: the token was offered, read from the agent's own item with no HOME" '[ "$(sort -u "$fs/github-offer")" = token ] && [ "$(sort -u "$fs/security.log")" = "unset|find-generic-password -s mentat-read-github -a codex -w" ]'
check "l: the token is offered to https github.com alone" '[ ! -e "$fs/offered-elsewhere" ]'
check "l: the token is in no argument, environment, output, log or file in the git directory" 'no_token'
check "l: the fetch is branches only, over HTTPS, with no tags, submodules, FETCH_HEAD or automatic maintenance" 'grep -F " fetch " "$fs/argv" | grep -F -- "--no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance https://github.com/invented-owner/invented-repo.git +refs/heads/*:refs/remotes/origin/*" >/dev/null'
check "l: no credential helper but mentat-git's own, and git reads neither the user's nor the system's config" 'grep -F " fetch " "$fs/argv" | grep -F -- "-c credential.helper= -c credential.helper=!'"'"'$common/mentat-git." >/dev/null && grep -qx "GIT_CONFIG_GLOBAL=/dev/null" "$fs/env" && grep -qx "GIT_CONFIG_NOSYSTEM=1" "$fs/env"'
# No .netrc: libcurl reads $HOME/.netrc, else the account's own home's when HOME is unset, so
# both network calls run with HOME in mentat-git's own temporary folder (the stand-in never
# reaches libcurl, so this checks the environment those calls get).
check "l: both network calls run with HOME in mentat-git's own temporary folder, never the account's home" '[ "$(grep -c "^HOME=" "$fs/env")" = 2 ] && ! grep "^HOME=" "$fs/env" | grep -qv "^HOME=$common/mentat-git\.[^/]*$"'
# An SSH origin is fetched over HTTPS.
for u in git@github.com:invented-owner/invented-repo.git ssh://git@github.com/invented-owner/invented-repo; do
  ffresh "$u" private "$tok_ok"
  frun
  check "l: an origin of $u is fetched over HTTPS with the token" 'fetched && no_token'
done

# m. No token item: fetched without credentials; a private repository fails naming the item.
ffresh https://github.com/invented-owner/invented-repo.git
frun
check "m: with no token item, a public repository is fetched without credentials" 'fetched && [ "$(sort -u "$fs/github-offer")" = none ] && no_token'
ffresh https://github.com/invented-owner/invented-repo.git private
before=$(wstate)
frun
check "m: with no token item, a private repository fails with a line naming the missing item, nothing changed" 'wrefused "asked for a credential for invented-owner/invented-repo (a private repository) .* the Keychain item of service mentat-read-github and account codex is missing" && grep -q "unset|find-generic-password -s mentat-read-github -a codex -w" "$fs/security.log" && no_token'
# The user's own credential helper is never a fallback.
ffresh https://github.com/invented-owner/invented-repo.git private
printf '[credential]\n\thelper = !%s\n' "$prog" >>"$home/.gitconfig"
before=$(wstate)
frun
check "m: with no token item, the user's own credential helper is never asked" 'wrefused "is missing or holds no token" && no_marker'

# n. A rejected or expired token: fails naming the item.
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_bad"
before=$(wstate)
frun
check "n: a rejected or expired token fails with a line naming the item, nothing changed" 'wrefused "github.com refused the read-only token in the Keychain item of service mentat-read-github and account codex .*rejected or expired" && [ "$(sort -u "$fs/github-offer")" = token ] && no_token'
# An item holding more than a token is never offered.
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"$'\n'"password=$tok_bad"
before=$(wstate)
frun
check "n: an item holding more than a token offers nothing and fails naming the item" 'wrefused "the Keychain item of service mentat-read-github and account codex is missing or holds no token" && [ "$(sort -u "$fs/github-offer")" = none ] && no_token'

# q. Pruned: origin's remote-tracking ref of a branch github.com no longer has goes; a local
# branch of that name stays (fetched compares every local branch).
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"
git -C "$repo" update-ref refs/remotes/origin/gone main && git -C "$repo" branch -q gone main || exit 1
heads=$(git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads/)
frun
check "q: fetch prunes origin's ref of a branch github.com no longer has, leaving the local branch of that name" 'fetched && ! git -C "$repo" rev-parse -q --verify refs/remotes/origin/gone >/dev/null'

# 3b, 3f: run from the checkout's agent worktree, fetch fetches the checkout; from a repository
# nested in the checkout, it is refused with exit 4, both repositories untouched.
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"
fdir=$wt; frun; fdir=""
check "o (3f): from the checkout's agent worktree, fetch fetches the checkout" 'fetched'
ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"
git init -q -b main "$repo/nested repo" || exit 1
before=$(wstate)
fdir="$repo/nested repo"; frun; fdir=""

# o. Refused before the Keychain or github.com is reached, nothing changed.
frefuse() { # <setup> <what is refused> <message> [arguments after fetch]: exit 64 for a usage message, else 1.
  local why=$3 setup=$1 what=$2 code=${fcode:-1}
  shift 3
  case "$why" in usage:*) code=64 ;; esac
  ffresh https://github.com/invented-owner/invented-repo.git private "$tok_ok"
  eval "$setup"
  before=$(wstate)
  frun "$@"
  check "o: $what refuses, nothing changed" '[ "$rc" = "$code" ] && grep -q "^mentat-git: .*$why" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ] && remote_untouched && no_marker'
  # Only the checkouts folder's refusal (exit 4) tells the lead to stop rather than go on with the local copy.
  if [ "$code" = 4 ]; then
    check "o: $what ends telling the lead to stop the item and tell the maintainer" '[ "$(tail -n 1 "$tmp/out")" = "$fstop" ]'
  else
    check "o: $what does not tell the lead to stop" '! grep -qF "$fstop" "$tmp/out"'
  fi
}
fstop="mentat-git: fetch refused this repository, so its copy of origin is not to be used: stop the item and tell the maintainer"
for u in https://gitlab.example.test/invented-owner/invented-repo.git https://github.com.example.test/invented-owner/invented-repo.git \
  http://github.com/invented-owner/invented-repo.git https://github.com/invented-owner/invented-repo/extra.git \
  "https://github.com/invented-owner/invented repo.git" "$fs/remote.git" "ext::$prog"; do
  frefuse 'git -C "$repo" config remote.origin.url "$u"' "an origin of $u" "is not a github.com repository"
done
frefuse 'git -C "$repo" config --unset remote.origin.url' "no origin URL" "has no origin URL"
# A repository outside the checkouts folder, the folder itself, or no usable checkouts folder
# setting exits 4, so a lead tells it from a fetch that failed.
fcode=4
frefuse 'cfset "$tmp/other"' "a repository outside the checkouts folder (3c), with exit 4," "is in no checkout in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"
frefuse 'rm "$home/.config/mentat/config.json"' "no settings file (3e), with exit 4," "$CF_UNSET"
frefuse 'cfset ""' "an empty MENTAT_CHECKOUTS_FOLDER (3e), with exit 4," "$CF_UNSET"
# The old file alone, or beside an empty key, names the repository's folder, and is not read.
frefuse 'rm "$home/.config/mentat/config.json" && printf "%s\n" "$tmp/r" >"$home/.config/mentat/checkouts-folder"' "an old checkouts folder file naming the folder, with no settings file (3e), with exit 4," "$CF_UNSET"
frefuse 'cfset "" && printf "%s\n" "$tmp/r" >"$home/.config/mentat/checkouts-folder"' "an old checkouts folder file naming the folder, beside an empty MENTAT_CHECKOUTS_FOLDER (3e), with exit 4," "$CF_UNSET"
frefuse 'cfset relative' "a MENTAT_CHECKOUTS_FOLDER that is not an absolute path (3e), with exit 4," "not a plain absolute path"
frefuse 'mv "$home/.config/mentat/config.json" "$tmp/r/out/cfg" && ln -s "$tmp/r/out/cfg" "$home/.config/mentat/config.json"' "a settings file that is a symlink (3e), with exit 4," "config.json is a symlink"
fdir=$tmp/r
frefuse : "the checkouts folder itself (3d), with exit 4," "is the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names, not a checkout in it"
fdir=""
fcode=""
frefuse 'git -C "$repo" config "url.$fs/remote.git.insteadOf" https://github.com/invented-owner/' "a url rewrite of github.com (insteadOf)" "config rewrites https://github.com/invented-owner/invented-repo.git"
frefuse 'git -C "$repo" config "url.$fs/remote.git.pushInsteadOf" https://github.com/' "a url rewrite of github.com (pushInsteadOf)" "config rewrites https://github.com/invented-owner/invented-repo.git"
frefuse 'git -C "$repo" config credential.helper "!$prog"' "a credential helper in the repository's config" "can run a program (credential.helper)"
frefuse 'cp "$tmp/stub/mark" "$common/hooks/reference-transaction"' "a reference-transaction hook of the repository's own" "git hooks of its own"
# A refused value that holds credentials is never printed.
fsecret() { # <setup> <what is refused> <message>
  frefuse "$@"
  check "o: $2 refuses printing none of its credentials" '! grep -qF invented-token-123 "$tmp/out" && ! grep -qF invented-token-123 "$tmp/stdout"'
}
for u in https://someone:invented-token-123@example.com/invented-owner/invented-repo.git \
  https://someone:invented-token-123@github.com/invented-owner/invented-repo.git; do
  fsecret 'git -C "$repo" config remote.origin.url "$u"' "an origin of $u" "is not a github.com repository"
done
fsecret 'git -C "$repo" config "url.https://someone:invented-token-123@example.com/.insteadOf" https://github.com/' "a url rewrite of github.com to a URL with credentials" "config rewrites https://github.com/invented-owner/invented-repo.git"
fsecret 'git -C "$repo" config "credential.https://someone:invented-token-123@example.com.helper" "!$prog"' "a credential helper for a URL with credentials" "can run a program (credential.<url>.helper)"
# A rewrite of origin's URL as configured, before git rewrites it.
for u in git@github.com:invented-owner/invented-repo.git ssh://git@github.com/invented-owner/invented-repo; do
  fsecret 'git -C "$repo" config remote.origin.url "$u" && git -C "$repo" config "url.https://someone:invented-token-123@example.com/.insteadOf" "${u%%github.com*}github.com"' "a url rewrite of an origin of $u" "config rewrites origin's URL with a url.<base>.insteadOf or pushInsteadOf in $common/config"
done
# Another credential for github.com in the repository's config: a header or a cookie file.
fsecret 'git -C "$repo" config http.extraHeader "AUTHORIZATION: basic invented-token-123"' "an http.extraHeader" "sets an HTTP header (http.extraHeader)"
fsecret 'git -C "$repo" config "http.https://github.com/.extraHeader" "AUTHORIZATION: basic invented-token-123"' "an http.<url>.extraHeader" "sets an HTTP header (http.extraHeader)"
fsecret 'git -C "$repo" config http.cookieFile "$tmp/r/invented-token-123.cookies"' "an http.cookieFile" "sets an HTTP cookie file (http.cookieFile)"
fsecret 'git -C "$repo" config "http.https://someone:invented-token-123@github.com/.cookieFile" "$tmp/r/cookies"' "an http.<url>.cookieFile" "sets an HTTP cookie file (http.cookieFile)"
frefuse : "no --agent" "usage: .*mentat-git fetch --agent <name>" codex
frefuse : "--agent with no name" "usage: .*mentat-git fetch --agent <name>" --agent
frefuse : "an extra argument" "usage: .*mentat-git fetch --agent <name>" --agent codex extra
for n in "bad name" -x ../codex "codex'" .codex "$(printf 'a%.0s' {1..65})"; do
  frefuse : "the agent name $n" "is not a valid agent name" --agent "$n"
done

# mentat-git merge <worktree> --agent <name> --head <commit>: origin's default branch as last
# fetched merged into the worktree's branch from git objects alone.
# mfresh: fresh, then $wt the worktree mentat-git worktree feat/m --agent codex made, with one
# commit ($head); origin's default branch one commit ahead ($up), changing kept.txt and adding
# a file at a path with a space and a symlink to an outside file. $gitdir is the worktree's own.
mfresh() {
  fresh
  start=$(git -C "$repo" rev-parse main)
  warun feat/m --agent codex
  [ "$rc" = 0 ] || exit 1
  wt=$repo/.claude/worktrees/feat-m
  gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
  printf 'mine\n' >"$wt/mine.txt" && git -C "$wt" add mine.txt && git -C "$wt" commit -q -m mine || exit 1
  head=$(git -C "$wt" rev-parse HEAD)
  mkdir -p "$tmp/r/outside" && printf 'outside secret\n' >"$tmp/r/outside/secret" || exit 1
  printf 'theirs\n' >"$repo/their file.txt" && printf 'kept, theirs\n' >"$repo/kept.txt" &&
    ln -s "$tmp/r/outside/secret" "$repo/their link" || exit 1
  git -C "$repo" add kept.txt "their file.txt" "their link" && git -C "$repo" commit -q -m theirs &&
    git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
  up=$(git -C "$repo" rev-parse main)
}
# mrun [arguments after the worktree]...: mentat_git merge of $wt with those arguments (by
# default --agent codex --head $head), with the invented account home, under env -i and
# run_path; its standard output in $tmp/stdout, its errors in $tmp/out.
mrun() {
  [ $# -gt 0 ] || set -- --agent codex --head "$head"
  (cd "$tmp" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 w=$3 && shift 3 && mentat_git "$h" merge "$w" "$@"' _ "$root" "$home" "$wt" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# mrefused <code> <what>: refused with that exit and mentat-git's message, nothing printed on
# standard output, and nothing changed (objects included).
mrefused() { [ "$rc" = "$1" ] && grep -q "^mentat-git: .*$2" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(state)" = "$before" ]; }

# s. A clean merge: a merge commit of the head and origin's default branch moves the branch,
# the worktree's index is written from it, and its files are left for the sandbox to bring up
# with the command printed, which checks out the symlink as a plain file.
mfresh
mrun
new=$(git -C "$repo" rev-parse feat/m)
check "s: merge makes a merge commit of the head and origin's default branch on the branch, exit 0" '[ "$rc" = 0 ] && [ "$(git -C "$repo" rev-parse feat/m^1)" = "$head" ] && [ "$(git -C "$repo" rev-parse feat/m^2)" = "$up" ] && [ "$(git -C "$repo" log -1 --format=%B feat/m)" = "Merge remote-tracking branch '"'"'origin/main'"'"' into feat/m" ] && [ "$(git -C "$repo" log -1 --format="%an <%ae>" feat/m)" = "Account User <account@example.test>" ]'
check "s: the merge commit holds both sides, the symlink a symlink" '[ "$(git -C "$repo" show feat/m:mine.txt)" = mine ] && [ "$(git -C "$repo" show "feat/m:their file.txt")" = theirs ] && [ "$(git -C "$repo" show feat/m:kept.txt)" = "kept, theirs" ] && [ "$(git -C "$repo" ls-tree feat/m "their link" | cut -c1-6)" = 120000 ]'
check "s: the worktree's index is written from the merge commit, its files left as they were, nothing left in the git directory" 'git -C "$wt" diff --cached --quiet HEAD && [ ! -e "$wt/their file.txt" ] && [ "$(cat "$wt/kept.txt")" = kept ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ]'
check "s: Mentat's pre-commit hook scanned the merge with mentat-git's own gitleaks config" 'own_config'
check "s: merge prints what it made and the command that brings the worktree's files up" '[ "$(sed -n 1p "$tmp/stdout")" = "mentat-git: merged origin/main (${up:0:7}) into feat/m as ${new:0:7}; the worktree'"'"'s files are as they were, so bring them up inside your sandbox with:" ] && [ "$(wc -l <"$tmp/stdout")" -eq 2 ]'
# gdir: every file of the git directory with its contents' hash, which the printed line, run
# where only the sandbox runs it, must leave as it was.
gdir() { (cd "$common" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(shasum <"$f")" "$f"; done); }
g_before=$(gdir)
(cd "$wt" && eval "$(sed -n 2p "$tmp/stdout")") >/dev/null 2>&1
sync_rc=$?
check "s: the printed line succeeds and writes nothing in the git directory" '[ "$sync_rc" = 0 ] && [ "$(gdir)" = "$g_before" ]'
check "s: the printed command brings the worktree's files up, the symlink a plain file holding its target, and git status is clean" '[ "$(cat "$wt/their file.txt")" = theirs ] && [ "$(cat "$wt/kept.txt")" = "kept, theirs" ] && [ ! -L "$wt/their link" ] && [ "$(cat "$wt/their link")" = "$tmp/r/outside/secret" ] && [ -z "$(git -C "$wt" status --porcelain)" ]'

# The default branch deleting a symlink and making another a plain file: the printed line
# removes the one and rewrites the other, which the worktree held as plain files.
fresh
mkdir -p "$tmp/r/outside" && printf 'outside secret\n' >"$tmp/r/outside/secret" || exit 1
ln -s "$tmp/r/outside/secret" "$repo/gone link" && ln -s "$tmp/r/outside/secret" "$repo/typed link" &&
  git -C "$repo" add "gone link" "typed link" && git -C "$repo" commit -q -m links &&
  git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
warun feat/l --agent codex
[ "$rc" = 0 ] || exit 1
wt=$repo/.claude/worktrees/feat-l
gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
printf 'mine\n' >"$wt/mine.txt" && git -C "$wt" add mine.txt && git -C "$wt" commit -q -m mine || exit 1
head=$(git -C "$wt" rev-parse HEAD)
git -C "$repo" rm -q "gone link" && rm "$repo/typed link" && printf 'now a file\n' >"$repo/typed link" &&
  git -C "$repo" add "typed link" && git -C "$repo" commit -q -m unlink && git -C "$repo" update-ref refs/remotes/origin/main main || exit 1
mrun
(cd "$wt" && eval "$(sed -n 2p "$tmp/stdout")") >/dev/null 2>&1
sync_rc=$?
check "s: after a merge deleting a symlink and making another a plain file, the printed line brings the files up and git status is clean" '[ "$rc" = 0 ] && [ "$sync_rc" = 0 ] && [ ! -e "$wt/gone link" ] && [ ! -L "$wt/typed link" ] && [ "$(cat "$wt/typed link")" = "now a file" ] && [ -z "$(git -C "$wt" status --porcelain)" ]'

# A local edit to a file the merge changes: the printed line fails and keeps the edit.
mfresh
printf 'kept, local edit\n' >"$wt/kept.txt"
mrun
(cd "$wt" && eval "$(sed -n 2p "$tmp/stdout")") >/dev/null 2>&1
sync_rc=$?
check "s: with a local edit to a file the merge changes, the printed line fails, keeping the edit and writing no incoming file" '[ "$rc" = 0 ] && [ "$sync_rc" != 0 ] && [ "$(cat "$wt/kept.txt")" = "kept, local edit" ] && [ ! -e "$wt/their file.txt" ]'

# Nothing to merge: origin's default branch is in the head already.
mfresh
git -C "$repo" update-ref refs/remotes/origin/main "$start" || exit 1
before=$(state)
mrun
check "s: with origin's default branch in the head already, merge changes nothing, exit 0" '[ "$rc" = 0 ] && grep -qx "mentat-git: feat/m has origin/main (${start:0:7}) already; nothing to merge" "$tmp/stdout" && [ "$(state)" = "$before" ]'

# t. Refused, nothing changed: no object, ref, index or file.
mfresh
printf 'kept, mine\n' >"$wt/kept.txt" && printf 'mine too\n' >"$wt/their file.txt" &&
  git -C "$wt" add -A && git -C "$wt" commit -q -m clash || exit 1
head=$(git -C "$wt" rev-parse HEAD)
before=$(state)
mrun
check "t: a conflicting merge exits 3 naming each conflicting path, nothing changed" 'mrefused 3 "merging origin/main into feat/m conflicts in kept.txt, their file.txt" && ! grep -q "theirs\|mine" "$tmp/out"'
# mrefuse <setup> <what is refused> <code> <message> [arguments after the worktree]: the
# message and arguments are expanded after mfresh and the setup, so they see this case's ids.
mrefuse() {
  local setup=$1 what=$2 code=$3 why
  mfresh
  eval "$setup"
  eval "why=\"$4\""
  eval "set -- ${5-}"
  before=$(state)
  mrun "$@"
  check "t: $what refuses, nothing changed" 'mrefused "$code" "$why"'
}
mrefuse : "a branch moved from the head given" 1 'feat/m is at $head, not the head $start (it moved' '--agent codex --head "$start"'
mrefuse : "another agent" 1 "was not made for the agent antigravity" '--agent antigravity --head "$head"'
mrefuse 'git -C "$wt" switch -q -c feat/other' "a worktree on another branch than the one recorded" 1 "is on feat/other, not the branch recorded for it"
mrefuse 'wt="$repo/.claude/worktrees/wt one" head=$(git -C "$wt" rev-parse HEAD)' "a worktree with no agent record" 1 "has no record of the agent it was made for"
mrefuse 'cfset "$tmp/other"' "a repository outside the checkouts folder" 1 "is not a checkout directly in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"
mrefuse 'git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD' "no origin/HEAD" 1 "default branch is not recorded"
mrefuse 'cp "$tmp/stub/mark" "$common/hooks/pre-merge-commit"' "a hook of the repository's own" 1 "git hooks of its own"
mrefuse 'git -C "$repo" config merge.m.driver "$prog" && printf "* merge=m\n" >"$repo/.gitattributes"' "a merge driver in the repository's config" 1 "can run a program (merge.m.driver)"
mrefuse : "a head that is not a full object id" 1 "must be a full object id" '--agent codex --head "${head:0:7}"'
mrefuse : "an invalid agent name" 1 "is not a valid agent name" '--agent ../codex --head "$head"'
# A likely secret coming in from origin's default branch: Mentat's pre-commit hook refuses.
mrefuse 'printf "token = stubmatchedtext\n" >"$repo/their secret.txt" && git -C "$repo" add "their secret.txt" && git -C "$repo" commit -q -m secret && git -C "$repo" update-ref refs/remotes/origin/main main' "a merge bringing a likely secret" 1 "merge was refused"
for a in "--agent codex" "--head $zero" "--agent codex --head" "--agent codex --head $zero extra" "--agent codex --agent codex --head $zero"; do
  mfresh
  before=$(state)
  # shellcheck disable=SC2086 # Each case is its words.
  mrun $a
  check "t: merge <worktree> $a prints its usage and exits 64, nothing changed" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git merge <worktree> --agent <name> --head <commit>" "$tmp/out" && [ "$(state)" = "$before" ]'
done

# A failure partway: git update-ref failing as the branch would move leaves the branch and the
# worktree's index as they were and nothing in the git directory (at most objects unreachable).
mfresh
idx=$(shasum <"$gitdir/index")
mkdir -p "$tmp/term"
at_git update-ref 'exit 1'
: >"$tmp/pid"
run_path=$tmp/term:$tmp/stub:$fixed
mrun
run_path=$tmp/stub:$fixed
check "t: merge failing as it moves the branch leaves the branch and the worktree's index as they were" '[ "$rc" = 1 ] && grep -q "^mentat-git: feat/m could not be moved from $head" "$tmp/out" && [ "$(git -C "$repo" rev-parse feat/m)" = "$head" ] && [ "$(shasum <"$gitdir/index")" = "$idx" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ]'
rm -rf "$tmp/term"

# mentat-git combine --agent <name> <base> [<head>...]: a throwaway worktree at the base the
# lead pinned, a commit on origin's default branch, with the heads merged in order, from git objects alone.
# c_mk <commit> <mode> <path> <content>: prints a commit on <commit> that sets <path> to the
# content (a symlink's target for mode 120000), made from objects alone.
c_mk() {
  local idx=$tmp/r/mk-index b t
  rm -f "$idx"
  GIT_INDEX_FILE=$idx git -C "$repo" read-tree "$1" &&
    b=$(printf '%s' "$4" | git -C "$repo" hash-object -w --stdin) &&
    GIT_INDEX_FILE=$idx git -C "$repo" update-index --add --cacheinfo "$2,$b,$3" &&
    t=$(GIT_INDEX_FILE=$idx git -C "$repo" write-tree) && rm -f "$idx" &&
    git -C "$repo" commit-tree "$t" -p "$1" -m "set $3"
}
# cfresh: fresh, with heads off its first commit $m0: $h1 adding "one file.txt" and a symlink
# to an outside file, $h2 adding two.txt, $hx changing kept.txt and $hy adding "one file.txt"
# otherwise; origin's default branch $m1, $m0 with kept.txt changed, so $hx conflicts with it
# alone and $hy only with $h1.
cfresh() {
  fresh
  m0=$(git -C "$repo" rev-parse main)
  mkdir -p "$tmp/r/outside" && printf 'outside secret\n' >"$tmp/r/outside/secret" || exit 1
  h1=$(c_mk "$m0" 100644 "one file.txt" one) && h1=$(c_mk "$h1" 120000 "a link" "$tmp/r/outside/secret") &&
    h2=$(c_mk "$m0" 100644 two.txt two) && m1=$(c_mk "$m0" 100644 kept.txt "kept, base") &&
    hx=$(c_mk "$m0" 100644 kept.txt "kept, x") && hy=$(c_mk "$m0" 100644 "one file.txt" y) &&
    git -C "$repo" update-ref refs/remotes/origin/main "$m1" || exit 1
  heads=$(git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads/)
}
# crun [arguments after combine]...: mentat_git combine with those arguments (by default
# --agent codex $m1 $h1 $h2), with the invented account home, from the repository.
crun() {
  [ $# -gt 0 ] || set -- --agent codex "$m1" "$h1" "$h2"
  craw "$@"
}
# craw [arguments after combine]...: the same with exactly those arguments.
craw() {
  (cd "$repo" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" combine "$@"' _ "$root" "$home" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# cpath: the worktree path combine printed.
cpath() { sed -n 's/^worktree //p' "$tmp/stdout"; }
# crefused <code> <what>: refused with that exit and mentat-git's message, nothing printed, and
# nothing made or changed (objects included).
crefused() { [ "$rc" = "$1" ] && grep -q "^mentat-git: .*$2" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]; }

# u. Two heads merged in order onto the base, in a detached worktree in the repository's
# .claude/worktrees folder; no branch is moved.
cfresh
crun
p=$(cpath)
c=$(git -C "$p" rev-parse HEAD 2>/dev/null)
check "u: combine prints the base, each head merged, the combined commit and the worktree, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(printf "base %s\nmerged %s\nmerged %s\ncombined %s\nworktree %s" "$m1" "$h1" "$h2" "$c" "$p")" ]'
check "u: the worktree is a new folder in .claude/worktrees, detached at the combined commit" 'case "$p" in "$repo/.claude/worktrees/combined-"?*) true ;; *) false ;; esac && ! git -C "$p" symbolic-ref -q HEAD >/dev/null && [ "$(git -C "$p" rev-parse --path-format=absolute --git-common-dir)" = "$common" ]'
check "u: the combined commit is the base with each head merged in order" '[ "$(git -C "$p" rev-parse HEAD^2)" = "$h2" ] && [ "$(git -C "$p" rev-parse HEAD^1^2)" = "$h1" ] && [ "$(git -C "$p" rev-parse HEAD^1^1)" = "$m1" ] && [ "$(cat "$p/kept.txt")" = "kept, base" ] && [ "$(cat "$p/one file.txt")" = one ] && [ "$(cat "$p/two.txt")" = two ]'
check "u: a symlink in a head is checked out as a plain file holding its target, and git there sees no change" '[ ! -L "$p/a link" ] && [ "$(cat "$p/a link")" = "$tmp/r/outside/secret" ] && [ "$(git -C "$p" config core.symlinks)" = false ] && [ -z "$(git -C "$p" status --porcelain)" ]'
check "u: the worktree's own record names the agent and the commit it is detached at" '[ "$(cat "$(git -C "$p" rev-parse --absolute-git-dir)/mentat-agent")" = "$(printf "agent codex\ndetached %s" "$c")" ]'
check "u: no branch moved, and nothing is left in the git directory" '[ "$(git -C "$repo" for-each-ref --format="%(refname) %(objectname)" refs/heads/)" = "$heads" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ]'
cfresh
crun --agent codex "$m1"
p=$(cpath)
check "u: with no head, the worktree is at the base" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(printf "base %s\ncombined %s\nworktree %s" "$m1" "$m1" "$p")" ] && [ "$(git -C "$p" rev-parse HEAD)" = "$m1" ]'

# The base is the one the lead pinned, even once origin's default branch moved past it.
cfresh
later=$(c_mk "$m1" 100644 later.txt later) && git -C "$repo" update-ref refs/remotes/origin/main "$later" || exit 1
crun
p=$(cpath)
check "u: a pinned base is used after origin's default branch moved past it" '[ "$rc" = 0 ] && [ "$(sed -n 1p "$tmp/stdout")" = "base $m1" ] && [ "$(git -C "$p" rev-parse HEAD^1^1)" = "$m1" ] && [ ! -e "$p/later.txt" ]'

# w. A head that conflicts is left out, as mentat worktree merge leaves it out, saying whether
# with the base alone or only with the heads before it, and the worktree is made from the rest.
cfresh
crun --agent codex "$m1" "$h1" "$hx" "$h2" "$hy"
p=$(cpath)
c=$(git -C "$p" rev-parse HEAD 2>/dev/null)
check "w: conflicting heads are left out with their paths, the rest combined, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(printf "base %s\nmerged %s\nleft out %s: conflicts with the base alone in kept.txt\nmerged %s\nleft out %s: conflicts only with heads before it in one file.txt\ncombined %s\nworktree %s" "$m1" "$h1" "$hx" "$h2" "$hy" "$c" "$p")" ]'
check "w: the worktree holds the base with only the heads merged" '[ "$(git -C "$p" rev-parse HEAD^2)" = "$h2" ] && [ "$(git -C "$p" rev-parse HEAD^1^2)" = "$h1" ] && [ "$(git -C "$p" rev-parse HEAD^1^1)" = "$m1" ] && [ "$(cat "$p/kept.txt")" = "kept, base" ] && [ "$(cat "$p/one file.txt")" = one ]'
cfresh
crun --agent codex "$m1" "$hx"
p=$(cpath)
check "w: with every head left out, the worktree is at the base, exit 0" '[ "$rc" = 0 ] && [ "$(cat "$tmp/stdout")" = "$(printf "base %s\nleft out %s: conflicts with the base alone in kept.txt\ncombined %s\nworktree %s" "$m1" "$hx" "$m1" "$p")" ] && [ "$(git -C "$p" rev-parse HEAD)" = "$m1" ]'

# v. Refused, nothing made or changed (objects included).
crefuse() { # <setup> <what is refused> <code> <message> [arguments after combine], the last two expanded after cfresh and the setup.
  local setup=$1 what=$2 code=$3 why
  cfresh
  eval "$setup"
  eval "why=\"$4\""
  eval "set -- ${5-}"
  before=$(wstate)
  crun "$@"
  check "v: $what refuses, nothing made" 'crefused "$code" "$why"'
}
crefuse : "a base not on origin's default branch" 1 '$h2 is not on origin/main as last fetched; nothing made' '--agent codex "$h2" "$h1"'
crefuse : "a base that is no commit" 1 'is not a commit' '--agent codex "$(git -C "$repo" rev-parse "$m1^{tree}")" "$h1"'
crefuse : "a head that is not a full object id" 1 "must be a full object id" '--agent codex "$m1" "${h1:0:7}"'
crefuse : "a head that is no commit" 1 'is not a commit' '--agent codex "$m1" "$(git -C "$repo" rev-parse "$h1^{tree}")"'
crefuse : "an invalid agent name" 1 "is not a valid agent name" '--agent ../codex "$m1" "$h1"'
crefuse 'cfset "$tmp/other"' "a repository outside the checkouts folder" 1 "is in no checkout in the folder"
crefuse 'git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD' "no origin/HEAD" 1 "default branch is not recorded"
crefuse 'cp "$tmp/stub/mark" "$common/hooks/post-checkout"' "a hook of the repository's own" 1 "git hooks of its own"
crefuse 'mv "$repo/.claude/worktrees" "$tmp/r/outside/worktrees" && ln -s "$tmp/r/outside/worktrees" "$repo/.claude/worktrees"' "a symlinked worktrees folder" 1 "worktrees is a symlink or not a folder"
for a in "" "--agent" "$zero" "--agent codex" "--agent codex --agent codex $zero"; do
  cfresh
  before=$(wstate)
  # shellcheck disable=SC2086 # Each case is its words.
  craw $a
  check "v: combine ${a:-with no arguments} prints its usage and exits 64, nothing made" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git combine --agent <name> <base> \[<head>...\] (from inside the repository)" "$tmp/out" && [ "$(wstate)" = "$before" ]'
done

# A failure partway, once git worktree add made the worktree: it failing, or an interrupt
# (TERM) to mentat-git, leaves no folder or record (at most the combined objects, unreachable).
mkdir -p "$tmp/term"
for how in fail term; do
  cfresh
  before=$(wstate | grep -v '^\./objects/')
  case "$how" in
    fail) act='"$g" "$@"; exit 1' ;;
    term) act='"$g" "$@"; kill -TERM "$PPID"; exit 0' ;;
  esac
  printf '#!/bin/bash\ng=%s\nfor a; do [ "$a" != add ] || { %s; }; done\nexec "$g" "$@"\n' "$(printf '%q' "$real_git")" "$act" >"$tmp/term/git"
  chmod +x "$tmp/term/git"
  run_path=$tmp/term:$tmp/stub:$fixed
  crun
  run_path=$tmp/stub:$fixed
  want=1
  [ "$how" = fail ] || want=143
  check "v: combine with git worktree add made, then $how, leaves no folder or record" '[ "$rc" = "$want" ] && [ ! -s "$tmp/stdout" ] && [ "$(wstate | grep -v "^\./objects/")" = "$before" ]'
done
rm -rf "$tmp/term"

# mentat-git remove <worktree> --agent <name>: a clean worktree the gate made, removed with its
# record; its branch and the branch's owner kept.
# rmrun [arguments after remove]...: mentat_git remove (by default $wt --agent codex), with the
# invented account home, under env -i and run_path, from outside the repository.
rmrun() {
  [ $# -gt 0 ] || set -- "$wt" --agent codex
  (cd "$tmp" && exec env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" remove "$@"' _ "$root" "$home" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
# rfresh: fresh, then $wt the worktree mentat-git worktree feat/r --agent codex made, with one
# commit, and $gitdir its record.
rfresh() {
  fresh
  warun feat/r --agent codex
  [ "$rc" = 0 ] || exit 1
  wt=$repo/.claude/worktrees/feat-r
  gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
  printf 'mine\n' >"$wt/mine.txt" && git -C "$wt" add mine.txt && git -C "$wt" commit -q -m mine || exit 1
}
# gone_clean: nothing mentat-git made is left in the git directory (no temporary or holding
# folder, no lock).
gone_clean() {
  local p
  for p in "$common"/*mentat-git* "$common"/mentat-remove.* "$common"/*lock*; do [ ! -e "$p" ] || return 1; done
}
# removed <path> <record>: exit 0 saying so, the folder and its record gone, git lists no
# worktree there, and nothing left in the git directory.
removed() {
  [ "$rc" = 0 ] && grep -q "^mentat-git: removed the worktree $1" "$tmp/stdout" && [ ! -e "$1" ] && [ ! -L "$1" ] &&
    [ ! -e "$2" ] && ! git -C "$repo" worktree list --porcelain | grep -qxF "worktree $1" && gone_clean
}
# rkept <what>: refused (exit 1, mentat-git's message), nothing printed, nothing changed.
rkept() { [ "$rc" = 1 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]; }

# y. A clean worktree is removed; its branch and the branch's owner stay, as the item goes on.
rfresh
rmrun
check "y: remove takes a clean agent worktree away with its record, exit 0" 'removed "$wt" "$gitdir"'
check "y: remove keeps the branch, at its commit, and the branch's owner" '[ "$(git -C "$repo" log -1 --format=%s feat/r)" = mine ] && [ "$(owner_of feat/r)" = "agent codex" ]'
warun feat/r --resume --agent codex
check "y: once removed, the owner resumes its branch" 'made feat/r feat-r'
# The sandbox's own .mentat-stage folder, and files the repository ignores, are no local edits.
rfresh
mkdir -p "$wt/.mentat-stage" && printf 'pack\n' >"$wt/.mentat-stage/stage.pack" && printf 'x\n' >"$wt/build.repoignored" || exit 1
rmrun
check "y: a worktree holding only .mentat-stage and ignored files is removed, as git worktree remove takes it" 'removed "$wt" "$gitdir"'
# A combined-test worktree is removed by the agent that made it.
cfresh
crun
p=$(cpath) pgd=$(git -C "$p" rev-parse --absolute-git-dir)
rmrun "$p" --agent codex
check "y: remove takes away a combined-test worktree its agent made, moving no branch" 'removed "$p" "$pgd" && [ "$(git -C "$repo" for-each-ref --format="%(refname) %(objectname)" refs/heads/)" = "$heads" ]'

# Refused, nothing changed: the worktree, its files and its record are as they were.
rrefuse() { # <setup, after rfresh> <what is refused> <message> [arguments after remove]...
  local setup=$1 what=$2 why=$3
  shift 3
  rfresh
  eval "$setup"
  before=$(wstate)
  rmrun "$@"
  check "y: $what refuses, nothing removed" 'rkept "$why"'
}
rrefuse 'printf "edited\n" >"$wt/mine.txt"' "a worktree with a local edit" "worktrees/feat-r is not clean"
rrefuse 'printf "new\n" >"$wt/new file.txt"' "a worktree with an untracked file" "worktrees/feat-r is not clean"
rrefuse : "another agent" "was not made for the agent antigravity" "$wt" --agent antigravity
rrefuse 'wt="$repo/.claude/worktrees/wt one"' "a worktree the gate did not make (no agent record)" "has no record of the agent it was made for"
rrefuse 'git -C "$repo" worktree lock --reason "held by its host" "$wt"' "a worktree a host holds (git worktree lock)" "is locked"
rrefuse 'ln -s "$wt" "$repo/.claude/worktrees/link"' "a worktree reached through a symlink" "link is a symlink or not a folder" "$repo/.claude/worktrees/link" --agent codex
rrefuse 'mv "$repo/.claude" "$repo/real claude" && ln -s "real claude" "$repo/.claude"' "a symlinked .claude folder" ".claude is a symlink or not a folder"
rrefuse 'cfset "$tmp/other"' "a repository outside the checkouts folder" "is not a checkout directly in the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names"
rrefuse : "an invalid agent name" "is not a valid agent name" "$wt" --agent ../codex
rrefuse : "the main checkout" "is not in a repository.s .claude/worktrees folder" "$repo" --agent codex
cfresh
crun
p=$(cpath)
before=$(wstate)
rmrun "$p" --agent antigravity
check "y: a combined-test worktree another agent made refuses, nothing removed" 'rkept "was not made for the agent antigravity"'
for a in "" "--agent" "--agent codex extra" "codex" "--other codex"; do
  rfresh
  before=$(wstate)
  # shellcheck disable=SC2086 # Each case is its words.
  rmrun "$wt" $a
  check "y: remove <worktree> ${a:-with no options} prints its usage and exits 64, nothing removed" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git remove <worktree> --agent <name>" "$tmp/out" && [ "$(wstate)" = "$before" ]'
done

# The worktree's folder swapped after its checks, as a sandbox can swap it: a stat put first
# on PATH runs the real one on the folder's last check, then swaps the folder for a symlink to
# an outside folder, or for another folder. Nothing outside is moved or removed, and the
# worktree, moved aside by the swap, is as it was.
mkdir -p "$tmp/swap"
rswap() { # <what it is swapped for: link | folder>
  rfresh
  mkdir -p "$tmp/r/outside" && printf 'kept\n' >"$tmp/r/outside/precious" || exit 1
  local put
  case "$1" in
    link) put="/bin/ln -s $(printf '%q' "$tmp/r/outside") $(printf '%q' "$wt")" ;;
    folder) put="/bin/mkdir $(printf '%q' "$wt") && /bin/cp $(printf '%q' "$tmp/r/outside/precious") $(printf '%q' "$wt")/" ;;
  esac
  printf '#!/bin/bash\nfor a; do\n  if [ "$a" = feat-r ] && [ ! -e %s ]; then : >%s; /usr/bin/stat "$@"; rc=$?; /bin/mv %s %s && %s; exit "$rc"; fi\ndone\nexec /usr/bin/stat "$@"\n' \
    "$(printf '%q' "$tmp/swap/done")" "$(printf '%q' "$tmp/swap/done")" "$(printf '%q' "$wt")" "$(printf '%q' "$repo/.claude/aside")" "$put" >"$tmp/swap/stat"
  chmod +x "$tmp/swap/stat"
  rm -f "$tmp/swap/done"
  run_path=$tmp/swap:$tmp/stub:$fixed
  rmrun
  run_path=$tmp/stub:$fixed
}
rswap link
check "y: the worktree folder swapped for a symlink to an outside folder after its checks refuses, moving and removing nothing outside" '[ -e "$tmp/swap/done" ] && [ "$rc" = 1 ] && grep -q "^mentat-git: .*changed while it was checked" "$tmp/out" && [ -L "$wt" ] && [ "$(ls -A "$tmp/r/outside")" = precious ] && [ -f "$repo/.claude/aside/mine.txt" ] && [ -e "$gitdir" ] && gone_clean'
rswap folder
check "y: the worktree folder swapped for another folder after its checks refuses, putting that folder back" '[ -e "$tmp/swap/done" ] && [ "$rc" = 1 ] && grep -q "^mentat-git: .*changed while it was checked" "$tmp/out" && [ "$(ls -A "$wt")" = precious ] && [ -f "$repo/.claude/aside/mine.txt" ] && [ -e "$gitdir" ] && gone_clean'
rm -rf "$tmp/swap"
# A dirty worktree whose name something takes while it is held: it cannot go back, so it is
# left where it was held, named, and nothing of it is removed.
mkdir -p "$tmp/term"
rfresh
printf 'new\n' >"$wt/new file.txt"
at_git status "\"\$g\" \"\$@\"; rc=\$?; /bin/mkdir $(printf '%q' "$wt") && : >$(printf '%q' "$wt/planted"); exit \"\$rc\""
: >"$tmp/pid"
run_path=$tmp/term:$tmp/stub:$fixed
rmrun
run_path=$tmp/stub:$fixed
held=$(sed -n 's/^.*could not be put back: it is in \(.*\)$/\1/p' "$tmp/out")
check "y: a dirty worktree whose name was taken while it was held is left where it was held, named, nothing of it removed" '[ "$rc" = 1 ] && [ -n "$held" ] && [ -f "$held/new file.txt" ] && [ -f "$held/mine.txt" ] && [ -f "$wt/planted" ] && [ -e "$gitdir" ]'
rm -rf "$tmp/term"

# What git would open or follow in the held folder, planted by a sandbox: an ignore or
# attributes file that is a symlink to an outside file (here holding a line of an invented
# private word list), a hard link to it or a FIFO, or a .git below the worktree's root. Each is
# refused before git runs there, the worktree put back and nothing of the outside file shown.
# A git put first on PATH logs each status run, which must not happen.
mkdir -p "$tmp/term"
printf '#!/bin/bash\nfor a; do [ "$a" != status ] || echo status >>%s; done\nexec %s "$@"\n' \
  "$(printf '%q' "$tmp/term/ran")" "$(printf '%q' "$real_git")" >"$tmp/term/git"
chmod +x "$tmp/term/git"
plant() { # <setup, after rfresh, with $out an outside file> <what it is>
  local setup=$1
  rfresh
  out="$tmp/r/outside words"
  printf 'invented-private-line\n' >"$out" && mkdir -p "$wt/notes" || exit 1
  eval "$setup"
  before=$(wstate)
  rm -f "$tmp/term/ran"
  run_path=$tmp/term:$tmp/stub:$fixed
  rmrun
  run_path=$tmp/stub:$fixed
  check "y: $2 refuses before git reads the held folder, the worktree put back, nothing removed" 'rkept "holds ./.*, which mentat-git does not let git read" && [ ! -e "$tmp/term/ran" ] && ! grep -q invented-private-line "$tmp/out"'
}
plant 'ln -s "$out" "$wt/notes/.gitignore"' "a .gitignore that is a symlink to an outside file"
plant 'rm "$wt/.gitignore" && ln -s "$out" "$wt/.gitignore"' "the root .gitignore made a symlink to an outside file"
plant 'ln "$out" "$wt/notes/.gitattributes"' "a .gitattributes hard-linked to an outside file"
plant 'mkfifo "$wt/.gitattributes"' "a .gitattributes that is a FIFO (never opened, so the run does not wait)"
plant 'ln -s "$out" "$wt/.gitmodules"' "a .gitmodules that is a symlink to an outside file"
plant 'printf "gitdir: %s\n" "$out" >"$wt/notes/.git"' "an untracked .git file below the root"
plant 'git init -q "$wt/notes/inner"' "an untracked repository (a .git folder) below the root"
plant 'mkdir -p "$wt/.mentat-stage" && ln -s "$out" "$wt/.mentat-stage/.gitignore"' "a symlinked .gitignore inside .mentat-stage"
# On a volume that matches names as macOS's default does, git's open of .gitignore reaches a
# file spelled in another case, or with a long s (U+017F) for s, so these are refused too.
mkdir -p "$tmp/case probe" && : >"$tmp/case probe/a" || exit 1
if [ -e "$tmp/case probe/A" ]; then
  plant 'ln -s "$out" "$wt/notes/.GitIgnore"' "a .GitIgnore (another case) that is a symlink to an outside file"
  plant 'mkfifo "$wt/.GitAttributes"' "a .GitAttributes (another case) that is a FIFO"
  plant 'git init -q "$wt/notes/inner" && mv "$wt/notes/inner/.git" "$wt/notes/inner/.Git"' "a repository below the root whose .git folder is spelled .Git"
  plant 'ln -s "$out" "$wt/.gitattribute$(printf "\305\277")"' "a .gitattributes spelled with a long s, a symlink to an outside file"
else
  printf 'SKIP: mentat-git y: names in another case (the test volume tells case apart)\n'
fi
rm -rf "$tmp/term"
# The .gitignore mentat-stage itself writes in .mentat-stage is a plain file, and passes.
rfresh
mkdir -p "$wt/.mentat-stage" && printf '*\n' >"$wt/.mentat-stage/.gitignore" && printf 'pack\n' >"$wt/.mentat-stage/stage.pack" || exit 1
rmrun
check "y: the plain .gitignore mentat-stage writes in .mentat-stage passes, and the worktree is removed" 'removed "$wt" "$gitdir"'

# A submodule: a populated folder at a tracked gitlink path keeps the worktree, as git would
# not show what is in it; an empty one (as worktree leaves it) is removed.
gitlink_fresh() {
  rfresh
  git -C "$wt" update-index --add --cacheinfo "160000,$(git -C "$repo" rev-parse main),mod" && git -C "$wt" commit -q -m mod || exit 1
  mkdir -p "$wt/mod"
}
gitlink_fresh
printf 'work in the submodule\n' >"$wt/mod/file.txt"
before=$(wstate)
rmrun
check "y: a populated folder at a submodule's path refuses, the worktree put back, nothing removed" 'rkept "has files in the submodule folder mod"'
gitlink_fresh
rmrun
check "y: an empty folder at a submodule's path is removed with the worktree" 'removed "$wt" "$gitdir"'
# Submodule paths holding a tab or a newline, and one whose folder on disk is spelled in
# another case, as a case-insensitive volume holds it: each populated folder keeps the worktree.
gitlink_named() { # <path in the index> <folder made on disk>
  rfresh
  git -C "$wt" update-index --add --cacheinfo "160000,$(git -C "$repo" rev-parse main),$1" && git -C "$wt" commit -q -m mod || exit 1
  mkdir -p "$wt/$2" && printf 'work in the submodule\n' >"$wt/$2/file.txt" || exit 1
  before=$(wstate)
  rmrun
}
gitlink_named "$(printf 'mod\tx')" "$(printf 'mod\tx')"
check "y: a populated submodule folder whose path holds a tab refuses, nothing removed" 'rkept "has files in the submodule folder"'
gitlink_named "$(printf 'sub/mod\nx')" "$(printf 'sub/mod\nx')"
check "y: a populated submodule folder whose path holds a newline refuses, nothing removed" 'rkept "has files in the submodule folder"'
if [ -e "$tmp/case probe/A" ]; then
  gitlink_named Mod mod
  check "y: a populated submodule folder spelled in another case on disk refuses, nothing removed" 'rkept "has files in the submodule folder"'
fi
# Something other than a folder at a submodule's path, which git status does not show either:
# a symlink to an outside folder with files, and a file.
gitlink_fresh
rmdir "$wt/mod" && mkdir -p "$tmp/outside mod" && printf 'outside\n' >"$tmp/outside mod/file.txt" && ln -s "$tmp/outside mod" "$wt/mod" || exit 1
before=$(wstate)
rmrun
check "y: a symlink at a submodule's path refuses, nothing removed" 'rkept "has files in the submodule folder mod, or something else at its path" && [ -f "$tmp/outside mod/file.txt" ]'
gitlink_fresh
rmdir "$wt/mod" && printf 'a file where the submodule was\n' >"$wt/mod" || exit 1
before=$(wstate)
rmrun
check "y: a file at a submodule's path refuses, nothing removed" 'rkept "has files in the submodule folder mod, or something else at its path"'
# A repository config that shows no untracked files never makes a worktree with new ones look clean.
rrefuse 'git -C "$repo" config status.showUntrackedFiles no && printf "new\n" >"$wt/new file.txt"' "an untracked file, with status.showUntrackedFiles no in the repository's config," "worktrees/feat-r is not clean"

# mentat-git cleanup <N> <branch> --agent <name>: after pull request N merged with the branch's
# head, read through Mentat's GitHub transport with the agent's read-only token, the worktree on
# the branch and the local branch go, with the branch's owner file; the remote branch stays.
# A curl put first on PATH stands in for api.github.com: it logs each request, takes the token
# only as the Authorization header on its standard input, accepts only $fs/accepted, and
# answers GraphQL with $fs/pr.json (no such pull request when it is missing).
cat >"$fs/bin/curl" <<EOF
#!/bin/bash
fs=$qfs
printf '%s\n' "\$*" >>"\$fs/curl.args"
env >>"\$fs/env"
hdr=\$(cat)
m=GET out="" data="" u="" dump=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -X) m=\$2; shift ;;
    -o) out=\$2; shift ;;
    -D) dump=\$2; shift ;;
    --data-binary) data=\${2#@}; shift ;;
    -w | -H | --proto | --connect-timeout | --max-redirs) shift ;;
    https://*) u=\$1 ;;
  esac
  shift
done
vars=""
[ -z "\$data" ] || vars=\$(jq -c .variables "\$data" 2>/dev/null)
printf '%s %s %s\n' "\$m" "\$u" "\$vars" >>"\$fs/requests"
[ -z "\$dump" ] || : >"\$dump"
if [ "\$hdr" != "Authorization: Bearer \$(cat "\$fs/accepted")" ]; then
  echo no >>"\$fs/curl-auth"; printf '{"message":"Bad credentials"}' >"\$out"; printf 401; exit 0
fi
echo yes >>"\$fs/curl-auth"
if [ "\$m \$u" = "POST https://api.github.com/graphql" ] && [ -f "\$fs/pr.json" ]; then cp "\$fs/pr.json" "\$out"
else printf '{"data":{"repository":{"pullRequest":null}}}' >"\$out"; fi
printf 200
EOF
chmod +x "$fs/bin/curl"
# pr_is <state> <head branch> <head commit>: the pull request the stand-in answers with.
pr_is() { printf '{"data":{"repository":{"pullRequest":{"state":"%s","headRefName":"%s","headRefOid":"%s"}}}}' "$1" "$2" "$3" >"$fs/pr.json"; }
# zfresh: rfresh with origin a github.com repository whose copy of feat/r is at the branch's
# commit ($tip), the agent's token item holding $tok_ok, and pull request 7 merged from feat/r at $tip.
zfresh() {
  rfresh
  rm -f "$fs/argv" "$fs/env" "$fs/security.log" "$fs/curl.args" "$fs/curl-auth" "$fs/requests" "$fs/pr.json"
  git -C "$repo" config remote.origin.url https://github.com/invented-owner/invented-repo.git || exit 1
  tip=$(git -C "$repo" rev-parse feat/r) && git -C "$repo" update-ref refs/remotes/origin/feat/r "$tip" || exit 1
  printf '%s\n' "$tok_ok" >"$fs/accepted" && printf '%s\n' "$tok_ok" >"$fs/item" || exit 1
  pr_is MERGED feat/r "$tip"
}
# zrun [arguments after cleanup]...: mentat_git cleanup (by default 7 feat/r --agent codex) from
# the repository, the stand-ins first on PATH.
zrun() {
  [ $# -gt 0 ] || set -- 7 feat/r --agent codex
  zraw "$@"
}
# zraw [arguments after cleanup]...: the same with exactly those arguments.
zraw() {
  (cd "$repo" && exec env -i PATH="$fs/bin:$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && h=$2 && shift 2 && mentat_git "$h" cleanup "$@"' _ "$root" "$home" "$@") \
    </dev/null >"$tmp/stdout" 2>"$tmp/out"
  rc=$?
}
z_token_hidden() { ! grep -rqF -e "$tok_ok" -e "$tok_bad" "$tmp/out" "$tmp/stdout" "$fs/curl.args" "$fs/argv" "$fs/env" "$common" 2>/dev/null; }
# zkept <code> <what>: refused with that exit and mentat-git's message, nothing printed on
# standard output, nothing changed.
zkept() { [ "$rc" = "$1" ] && grep -q "^mentat-git: .*$2" "$tmp/out" && [ ! -s "$tmp/stdout" ] && [ "$(wstate)" = "$before" ]; }

# z. Merged with the branch's head: the worktree, the local branch and its owner file go.
zfresh
mkdir -p "$wt/.mentat-stage" && printf 'pack\n' >"$wt/.mentat-stage/stage.pack" || exit 1
zrun
check "z: cleanup after a merge removes the worktree, then deletes the local branch, exit 0" 'removed "$wt" "$gitdir" && grep -qxF "mentat-git: deleted branch feat/r (the remote branch is left alone)" "$tmp/stdout" && ! git -C "$repo" rev-parse -q --verify refs/heads/feat/r >/dev/null'
check "z: cleanup removes the branch's owner file and the folders it leaves empty" '[ ! -e "$common/mentat-owners" ]'
check "z: cleanup leaves the remote branch alone" '[ "$(git -C "$repo" rev-parse refs/remotes/origin/feat/r)" = "$tip" ]'
check "z: cleanup reads the pull request once, through the transport, with the agent's read-only token" '[ "$(cat "$fs/requests")" = "POST https://api.github.com/graphql {\"owner\":\"invented-owner\",\"name\":\"invented-repo\",\"n\":7}" ] && [ "$(cat "$fs/curl-auth")" = yes ] && grep -q -- "-H User-Agent: mentat " "$fs/curl.args" && [ "$(sort -u "$fs/security.log")" = "unset|find-generic-password -s mentat-read-github -a codex -w" ]'
check "z: the token is in no argument, environment, output or file in the git directory" 'z_token_hidden'
# The branch with no worktree left (removed after its round): the branch and owner file go.
zfresh
rmrun
zrun
check "z: cleanup with the worktree already removed deletes the branch and its owner file" '[ "$rc" = 0 ] && grep -qxF "mentat-git: deleted branch feat/r (the remote branch is left alone)" "$tmp/stdout" && ! git -C "$repo" rev-parse -q --verify refs/heads/feat/r >/dev/null && [ ! -e "$common/mentat-owners" ] && gone_clean'
# Nothing left but a stale owner file (the branch deleted with plain git): it goes.
zfresh
git -C "$repo" worktree remove --force "$wt" && git -C "$repo" branch -q -D feat/r || exit 1
zrun
check "z: cleanup with the branch already gone exits 0, saying nothing was left, and removes the stale owner file" '[ "$rc" = 0 ] && grep -q "^mentat-git: nothing to remove: branch feat/r is gone and no worktree has it" "$tmp/stdout" && [ ! -e "$common/mentat-owners" ]'

# Refused, nothing changed: no worktree, branch or owner file removed.
zrefuse() { # <setup, after zfresh> <what is refused> <code> <message> [arguments after cleanup]...
  local setup=$1 what=$2 code=$3 why=$4
  shift 4
  zfresh
  eval "$setup"
  before=$(wstate)
  zrun "$@"
  check "z: $what refuses, exit $code, nothing removed" 'zkept "$code" "$why"'
}
zrefuse 'printf "new\n" >"$wt/new file.txt"' "a dirty worktree, kept and named," 1 "worktrees/feat-r is not clean"
zrefuse 'printf "x\n" >"$wt/build.repoignored"' "a worktree holding an ignored file (as mentat worktree cleanup)" 1 "worktrees/feat-r is not clean"
zrefuse 'git -C "$repo" worktree lock --reason "held by its host" "$wt"' "a worktree a host holds, kept and named," 1 "worktrees/feat-r is locked"
zrefuse 'pr_is OPEN feat/r "$tip"' "a pull request not merged" 1 "pull request #7 is not merged (its state is OPEN)"
zrefuse 'pr_is MERGED feat/r "$zero"' "a pull request merged with another head" 1 "pull request #7.s head is $zero, but branch feat/r is at"
zrefuse 'pr_is MERGED feat/other "$tip"' "a pull request from another branch" 1 "pull request #7.s head branch is feat/other, not feat/r"
zrefuse 'rm -f "$fs/pr.json"' "no such pull request" 2 "could not read pull request #7"
zrefuse 'printf "%s\n" "$tok_bad" >"$fs/item"' "a rejected token (lookup failure)" 2 "could not read pull request #7"
zrefuse 'rm -f "$fs/item"' "no token item (lookup failure)" 2 "could not read pull request #7"
zrefuse : "another agent than the branch's owner" 1 "feat/r belongs to the agent codex" 7 feat/r --agent antigravity
zrefuse 'wt="$repo/.claude/worktrees/wt one" && tip=$(git -C "$repo" rev-parse feat/x) && pr_is MERGED feat/x "$tip"' "a worktree on the branch the gate did not make" 1 "has no record of the agent it was made for" 7 feat/x --agent codex
zrefuse 'git -C "$repo" worktree remove --force "$wt" && git -C "$repo" switch -q feat/r' "the branch checked out in the main checkout" 1 "the main checkout .* is on feat/r"
zrefuse 'mkdir "$wt/notes" && ln -s "$tmp/r/outside words" "$wt/notes/.gitignore"' "a worktree holding a symlinked .gitignore, kept and named," 1 "holds ./notes/.gitignore, which mentat-git does not let git read"
zrefuse 'cfset "$tmp/other"' "a repository outside the checkouts folder" 1 "is in no checkout in the folder"
check "z: a repository outside the checkouts folder is refused before GitHub is asked" '[ ! -e "$fs/requests" ] && [ ! -e "$fs/security.log" ]'
zrefuse : "the default branch" 1 "main is origin.s default branch or main or master" 7 main --agent codex
zrefuse 'git -C "$repo" config remote.origin.url https://gitlab.example.test/invented-owner/invented-repo.git' "an origin not on github.com" 1 "is not a github.com repository"
for a in "" "7" "7 feat/r" "7 feat/r --agent" "x feat/r --agent codex" "07 feat/r --agent codex" "7 feat/r codex" "7 feat/r --agent codex extra" "7 -x --agent codex" "7 a..b --agent codex"; do
  zfresh
  before=$(wstate)
  # shellcheck disable=SC2086 # Each case is its words.
  zraw $a
  check "z: cleanup ${a:-with no arguments} prints its usage and exits 64, nothing removed" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git cleanup <pull request number> <branch> --agent <name> (from inside the repository)" "$tmp/out" && [ "$(wstate)" = "$before" ] && [ ! -e "$fs/requests" ]'
done

# f. A hostile caller's environment, through the entry file. The real account's checkouts
# folder never holds this invented repository, so each run must end in that setting's refusal
# (unset, unusable, its settings file a symlink or in a linked folder, or the repository not in
# its folder), with no marker and nothing changed, though the caller's HOME names a settings
# file whose folder does hold it.
# shellcheck disable=SC2088 # A pattern of mentat-git's messages, which name the path so.
cf_refusal='(MENTAT_CHECKOUTS_FOLDER in )?~/.config/mentat/config.json (is|cannot)|repository .* is not a checkout directly in the folder|the current folder .* (is in no checkout in the folder|is the folder MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names)'
fresh; printf 'x\n' >"$wt/f.txt"
mkdir -p "$tmp/hostile bin" "$tmp/hostile tmp"
for c in git gitleaks jq security bash env sh dirname readlink cat head tr cmp mktemp find id grep sed; do
  printf '#!/bin/sh\n: >%s\nexit 0\n' "$(printf '%q' "$marker")" >"$tmp/hostile bin/$c"
  chmod +x "$tmp/hostile bin/$c"
done
printf ': >%s\n' "$(printf '%q' "$marker")" >"$tmp/benv"
printf '[core]\n\tfsmonitor = %s\n' "$prog" >"$tmp/hostile.gitconfig"
printf 'hostile\n' >"$tmp/message"
# launch <payload> <entry> <marker> <message file> <hostile home> <bin> <bash env> <tmp>
# <git config> <entry's arguments>...: starts the entry file with one payload (or all), from /bin/bash, the
# entry's own shell, so exported functions are in the form it would import. The functions
# name the marker by its literal path and are exported last, so only the entry could run
# them.
cat >"$tmp/launch" <<'EOF'
#!/bin/bash
kind=$1 entry=$2 marker=$3 msg=$4 home=$5 bin=$6 benv=$7 tmpdir=$8 gitconfig=$9
shift 9
q=$(printf '%q' "$marker")
case "$kind" in home | all) export HOME="$home" ;; esac
case "$kind" in bash_env | all) export BASH_ENV="$benv" ENV="$benv" ;; esac
case "$kind" in all)
  export TMPDIR="$tmpdir" CDPATH="${tmpdir%/*}" GIT_DIR="$tmpdir" GIT_WORK_TREE="$tmpdir" GIT_INDEX_FILE="$tmpdir/idx" \
    GIT_CONFIG_PARAMETERS="'core.fsmonitor=$bin/git'" GIT_CONFIG_GLOBAL="$gitconfig" GIT_CONFIG_SYSTEM="$gitconfig" \
    GIT_CONFIG_NOSYSTEM='' GIT_EXEC_PATH="$bin" GIT_ASKPASS="$bin/git" SSH_ASKPASS="$bin/git" ;;
esac
if [ "$kind" = functions ] || [ "$kind" = all ]; then
  for f in cd printf command unset readlink dirname; do
    eval "$f() { : >$q; builtin $f \"\$@\" 2>/dev/null; }"
    export -f "$f"
  done
fi
case "$kind" in path | all) PATH="$bin:$PATH" ;; esac
exec "$entry" "$@" <"$msg"
EOF
chmod +x "$tmp/launch"
# entry_run <payload> <what it is> <state function> <the entry's arguments>...: the entry
# file with that payload, run from the invented repository (never from a folder a real
# account's checkouts folder may hold), and the case's checks, under the name of its subcommand.
entry_run() {
  local kind=$1 payload=$2 st=$3 sub=$4
  shift 3
  rm -f "$marker"; rm -rf "$tmp/hostile tmp"; mkdir -p "$tmp/hostile tmp"
  before=$($st)
  (cd "$repo" && exec "$tmp/launch" "$kind" "$entry" "$marker" "$tmp/message" "$home" "$tmp/hostile bin" "$tmp/benv" "$tmp/hostile tmp" "$tmp/hostile.gitconfig" "$@") >"$tmp/out" 2>&1
  rc=$?
  # fetch exits 4 on the checkouts folder's refusal; every other step 1.
  lrc=1; [ "$sub" = fetch ] && lrc=4
  check "f: $sub with a hostile $payload, the entry file ends in the checkouts folder's refusal, not a missing tool" '[ "$rc" = "$lrc" ] && grep -Eq "^mentat-git: ($cf_refusal)" "$tmp/out" && ! grep -q "fixed PATH" "$tmp/out"'
  check "f: $sub with a hostile $payload takes no effect: no marker, no temporary file, nothing changed" 'no_marker && [ -z "$(ls -A "$tmp/hostile tmp")" ] && [ "$($st)" = "$before" ]'
}
git -C "$repo" config remote.origin.url https://github.com/invented-owner/invented-repo.git || exit 1
for sub in commit worktree fetch merge combine remove cleanup; do
  case "$sub" in
    commit) set -- state commit "$wt" --tree "$zero" --base "$zero" ;;
    worktree) set -- wstate worktree new ;;
    fetch) set -- wstate fetch --agent codex ;;
    merge) set -- state merge "$wt" --agent codex --head "$zero" ;;
    combine) set -- wstate combine --agent codex "$zero" ;;
    remove) set -- wstate remove "$wt" --agent codex ;;
    cleanup) set -- wstate cleanup 7 feat/x --agent codex ;;
  esac
  entry_run bash_env "BASH_ENV" "$@"
  entry_run functions "exported function" "$@"
  entry_run path "PATH" "$@"
  entry_run home "HOME naming a settings file whose checkouts folder holds the repository" "$@"
  entry_run all "environment of every kind (HOME, PATH, TMPDIR, BASH_ENV, functions, GIT_ variables)" "$@"
done
printf '' | "$entry" commit relative --tree "$zero" --base "$zero" >"$tmp/out" 2>&1; rc=$?
check "f: the entry file refuses a relative path" '[ "$rc" = 1 ] && grep -q "must be an absolute path" "$tmp/out"'
"$entry" commit >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 with no worktree" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: mentat-git commit <worktree> --tree <id> --base <commit>" "$tmp/out"'
"$entry" commit "$wt" >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 with no --tree or --base" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: mentat-git commit <worktree> --tree <id> --base <commit>" "$tmp/out"'
(cd "$repo" && exec "$entry" worktree "$repo" new) </dev/null >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 for worktree given a repository and a branch" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git worktree <branch> \\[--agent <name>\\] \\[--resume\\] (from inside the repository)" "$tmp/out"'
(cd "$repo" && exec "$entry" worktree) </dev/null >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 for worktree with no branch" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git worktree <branch>" "$tmp/out"'
# o. fetch's --agent, through the entry file: refused before the checkouts folder is read.
for a in "" "--agent" "codex" "--agent codex extra"; do
  # shellcheck disable=SC2086 # Each case is its words.
  (cd "$repo" && exec "$entry" fetch $a) </dev/null >"$tmp/out" 2>&1; rc=$?
  check "o: the entry file prints its usage and exits 64 for fetch ${a:-with no arguments}" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: .*mentat-git fetch --agent <name> (from inside the repository)" "$tmp/out"'
done
before=$(wstate)
(cd "$repo" && exec "$entry" fetch --agent "../codex") </dev/null >"$tmp/out" 2>&1; rc=$?
check "o: the entry file refuses an invalid agent name, nothing changed" '[ "$rc" = 1 ] && grep -q "^mentat-git: ../codex is not a valid agent name" "$tmp/out" && [ "$(wstate)" = "$before" ]'
# a. A copy of the install with each part file of lib/mentat-git/ and lib/shared/ missing in turn: loading
# lib/mentat-git.sh fails, so the entry file stops there (exit 1, its line naming that file)
# before any command runs, never reaching the usage it prints for commit with no arguments,
# as the whole copy does (exit 64).
inst="$tmp/install copy"
mkdir -p "$inst" && cp -R "$root/bin" "$root/lib" "$root/git-hooks" "$inst/" || exit 1
"$inst/bin/mentat-git" commit >"$tmp/out" 2>&1; rc=$?
check "a: a whole copy of the install prints commit's usage and exits 64" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: " "$tmp/out"'
for part in "$inst"/lib/mentat-git/*.sh "$inst"/lib/shared/*.sh; do
  part=${part#"$inst/lib/"}
  mv "$inst/lib/$part" "$inst/lib/$part.gone" || exit 1
  "$inst/bin/mentat-git" commit >"$tmp/out" 2>&1; rc=$?
  check "a: with lib/$part missing, the entry file exits 1 before any command runs" '[ "$rc" = 1 ] && grep -qF "$inst/lib/$part" "$tmp/out" && grep -qxF "mentat-git: missing $inst/lib/mentat-git.sh" "$tmp/out" && ! grep -q "usage: " "$tmp/out"'
  mv "$inst/lib/$part.gone" "$inst/lib/$part" || exit 1
done

# docs/settings.md's checkouts folder entry says there is no default, and to name only a folder
# no sandbox can write, holding only checkouts whose git folders no sandbox can write.
gdoc=$(grep '^- The checkouts folder, `MENTAT_CHECKOUTS_FOLDER`' "$root/docs/settings.md")
check "h: docs/settings.md's checkouts-folder entry says there is no default" '[ -n "$gdoc" ] && case "$gdoc" in *"there is no default"*) true ;; *) false ;; esac'
check "h: docs/settings.md's checkouts-folder entry says to name only a folder, and checkouts, no sandbox can write" 'case "$gdoc" in *"name only a folder no sandbox can write, holding only checkouts whose git folders no sandbox can write"*) true ;; *) false ;; esac'

[ "$failures" -eq 0 ] || exit 1
