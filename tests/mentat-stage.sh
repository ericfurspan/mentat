#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for mentat-stage (bin/mentat-stage), the first of a sandboxed agent's two
# commit steps, on real git repositories at paths with spaces, with invented data: what it
# stages and prints, that it writes nothing outside its own .mentat-stage folder, that its
# pack holds only objects the repository lacks, and that mentat-git commit (through
# lib/mentat-git.sh's mentat_git, with an invented account home, as tests/mentat-git.sh runs
# it) commits what it printed. One case runs it live under the real `codex sandbox` (macOS
# only, no model call): see "Live sandbox check" below. Prints PASS/FAIL per case; exits 1
# on any FAIL.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
stage_cmd=$root/bin/mentat-stage
failures=0
check() { if eval "$2"; then printf 'PASS: mentat-stage %s\n' "$1"; else printf 'FAIL: mentat-stage %s\n' "$1"; failures=$((failures + 1)); fi; }

base_dir=$(mktemp -d) || exit 1
base_dir=$(cd -P "$base_dir" && pwd -P) || exit 1
trap 'rm -rf "$base_dir"' EXIT
tmp="$base_dir/with space"
mkdir -p "$tmp/stub" "$tmp/testhome/.config/git" || exit 1
# The test's own git: no system config, a global config of its own whose ignore file is the
# user's, and no hooks path or git folder from an agent's shell.
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES MENTAT_OWN_HOOK MENTAT_GIT_HOOKS_DIR XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/testhome" GIT_CONFIG_GLOBAL="$tmp/testhome/.gitconfig"
printf '*.userignored\n' >"$tmp/testhome/.config/git/ignore"
export GIT_AUTHOR_NAME=Setup GIT_AUTHOR_EMAIL=setup@example.test GIT_COMMITTER_NAME=Setup GIT_COMMITTER_EMAIL=setup@example.test
: >"$GIT_CONFIG_GLOBAL"

# gitleaks for mentat-git commit's pre-commit hook: a stub that finds nothing.
cat >"$tmp/stub/gitleaks" <<'EOF'
#!/bin/bash
report=""
while [ $# -gt 0 ]; do
  case "$1" in --report-path) report=$2; shift ;; esac
  shift
done
cat >/dev/null
echo '[]' >"$report"
EOF
chmod +x "$tmp/stub/gitleaks"
fixed=$(sed -n '1s/^.* PATH=\([^ ]*\) .*$/\1/p' "$root/bin/mentat-git")

# fresh: a repository at $repo (main, with origin/HEAD naming main, and a branch other with a
# blob main lacks) and a worktree $wt on feat/x; an invented account home $home whose settings
# file's MENTAT_CHECKOUTS_FOLDER names $tmp/r, the folder $repo is in, and whose ~/.gitconfig gives an identity.
fresh() {
  rm -rf "$tmp/r"
  repo="$tmp/r/main repo" home="$tmp/r/account home"
  common=$repo/.git
  mkdir -p "$home/.config/mentat" || exit 1
  git init -q -b main "$repo" || exit 1
  mkdir "$repo/real dir" && printf 'inside\n' >"$repo/real dir/f.txt"
  printf 'kept\n' >"$repo/kept.txt"
  printf 'gone\n' >"$repo/gone.txt"
  printf '*.repoignored\n' >"$repo/.gitignore"
  git -C "$repo" add -A && git -C "$repo" commit -q -m first || exit 1
  git -C "$repo" update-ref refs/remotes/origin/main HEAD || exit 1
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main || exit 1
  git -C "$repo" switch -q -c other && printf 'only on other\n' >"$repo/other.txt" &&
    git -C "$repo" add -A && git -C "$repo" commit -q -m other && git -C "$repo" switch -q main || exit 1
  printf '*.infoignored\n' >>"$common/info/exclude"
  wt="$repo/.claude/worktrees/wt one"
  git -C "$repo" worktree add -q -b feat/x "$wt" || exit 1
  gitdir=$common/worktrees/$(basename "$(git -C "$wt" rev-parse --git-dir)")
  jq -n --arg f "$tmp/r" '{MENTAT_CHECKOUTS_FOLDER: $f}' >"$home/.config/mentat/config.json" || exit 1
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n' >"$home/.gitconfig"
}

# gitstate: every path in the git folder and every file's contents.
gitstate() { (cd "$common" && find . | LC_ALL=C sort && find . -type f -exec shasum {} + | LC_ALL=C sort) 2>&1; }
# wtfiles: every path in the worktree but its .git file and .mentat-stage, and every file's
# contents.
wtfiles() { (cd "$wt" && find . -path ./.git -prune -o -path ./.mentat-stage -prune -o -print | LC_ALL=C sort && find . -path ./.mentat-stage -prune -o -type f -exec shasum {} + | LC_ALL=C sort) 2>&1; }

# stage_run [worktree]: runs mentat-stage under /bin/bash from $where (default the
# worktree), its standard output to $out, standard error to $tmp/err, exit code to $rc.
stage_run() {
  out=$(cd "${where:-$wt}" && /bin/bash "$stage_cmd" "$@" 2>"$tmp/err")
  rc=$?
}
# parsed: the output is one line, --tree <id> --base <id>, full ids; sets tree and head.
tree="" head=""
parsed() {
  tree="" head=""
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] || return 1
  case "$out" in "--tree "*" --base "*) ;; *) return 1 ;; esac
  # shellcheck disable=SC2086 # the output, split into words as a shell splits it
  set -- $out
  [ $# = 4 ] && [ "${#2}" = 40 ] && [ "${#4}" = 40 ] || return 1
  tree=$2 head=$4
}
# unpack: indexes the staged pack, strictly, into a quarantine of its own with the
# repository's objects as alternates (so a pack lacking an object it needs fails), as
# mentat-git commit does; qgit runs git with its objects in reach.
q=$tmp/q
qgit() { GIT_OBJECT_DIRECTORY=$q GIT_ALTERNATE_OBJECT_DIRECTORIES=$common/objects git -C "$repo" "$@"; }
unpack() {
  rm -rf "$q" && mkdir -p "$q/pack" || return 1
  qgit index-pack --strict --stdin <"$wt/.mentat-stage/stage.pack" >/dev/null
}
# packed: the ids in the staged pack, one per line.
packed() { git verify-pack -v "$q"/pack/pack-*.idx | awk '$2 ~ /^(blob|tree|commit|tag)$/ { print $1 }'; }
# in_repo <id>: the repository alone holds the object.
in_repo() { git -C "$repo" cat-file -e "$1" 2>/dev/null; }
entry() { qgit ls-tree "$tree" -- "$1"; }
# commit_run <message> <args>: mentat_git commit of the worktree with the arguments
# mentat-stage printed, word for word, with the invented account home, under env -i and
# the entry's fixed PATH with the stub first.
commit_run() {
  # shellcheck disable=SC2086 # the printed arguments, split into words as a shell splits them
  printf '%s' "$1" | env -i PATH="$tmp/stub:$fixed" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && shift && mentat_git "$@"' \
    _ "$root" "$home" commit "$wt" $2 >"$tmp/cout" 2>&1
  crc=$?
}

# 1. Every kind of change: a changed, new, deleted and symlinked folder, files each kind of
# ignore rule covers, and a file whose content is a blob the repository has on another branch.
fresh
printf 'changed\n' >"$wt/kept.txt"
printf 'new\n' >"$wt/new file.txt"
rm "$wt/gone.txt"
ln -s "real dir" "$wt/link dir"
printf 'r\n' >"$wt/x.repoignored"
printf 'u\n' >"$wt/x.userignored"
printf 'i\n' >"$wt/x.infoignored"
printf 'only on other\n' >"$wt/same as other.txt"
mkdir "$wt/.mentat-stage" && printf 'stale\n' >"$wt/.mentat-stage/stale"
before=$(gitstate) index_before=$(shasum "$gitdir/index") files_before=$(wtfiles)
stage_run
after=$(gitstate) index_after=$(shasum "$gitdir/index") files_after=$(wtfiles)
check "1: exit 0, nothing on standard error, one line: --tree <id> --base <the worktree's HEAD>" '[ "$rc" = 0 ] && [ ! -s "$tmp/err" ] && parsed && [ "$head" = "$(git -C "$wt" rev-parse HEAD)" ]'
check "1: nothing in the git folder changed (every path and file) and the worktree's index is untouched" '[ -n "$before" ] && [ "$before" = "$after" ] && [ "$index_before" = "$index_after" ]'
check "1: the worktree's own files are as they were, and .mentat-stage ends holding only its .gitignore and the pack" '[ -n "$files_before" ] && [ "$files_before" = "$files_after" ] && [ "$(ls -A "$wt/.mentat-stage" | tr "\n" " ")" = ".gitignore stage.pack " ]'
check "1: the pack is complete: git index-pack --strict takes it with only the repository's objects beside it" 'unpack'
check "1: the tree is what the base is with every change made" '[ "$(qgit show "$tree:kept.txt")" = changed ] && [ "$(qgit show "$tree:new file.txt")" = new ] && [ "$(qgit show "$tree:real dir/f.txt")" = inside ]'
check "1: a deleted file is staged as deleted" '[ -z "$(entry gone.txt)" ] && [ -n "$(git -C "$repo" ls-tree "$head" -- gone.txt)" ]'
check "1: a symlinked folder is staged as a link (mode 120000), not followed" '[ "$(entry "link dir" | cut -c1-11)" = "120000 blob" ] && [ "$(qgit cat-file blob "$tree:link dir")" = "real dir" ] && [ -z "$(qgit ls-tree -r "$tree" -- "link dir/")" ]'
check "1: files ignored by the repository's .gitignore, its info/exclude and the user's own ignore file are not staged, a file beside them is" '[ -n "$(entry "new file.txt")" ] && [ -z "$(entry x.repoignored)$(entry x.userignored)$(entry x.infoignored)" ]'
check "1: .mentat-stage is not staged, and holds the pack and a .gitignore of *, the stale file gone" '[ -z "$(entry .mentat-stage)" ] && [ "$(cat "$wt/.mentat-stage/.gitignore")" = "*" ] && [ -f "$wt/.mentat-stage/stage.pack" ] && [ ! -e "$wt/.mentat-stage/stale" ]'
check "1: the pack holds only objects the repository lacks: the new tree and blobs, not the blob it has on another branch" 'p=$(packed) && [ -n "$p" ] && printf "%s\n" "$p" | grep -qx "$tree" && printf "%s\n" "$p" | grep -qx "$(qgit rev-parse "$tree:new file.txt")" && ! printf "%s\n" "$p" | grep -qx "$(qgit rev-parse "$tree:same as other.txt")" && ! printf "%s\n" "$p" | while read -r o; do in_repo "$o" && exit 0; done'
check "1: .mentat-stage stays out of git status in the worktree" 'st=$(git -C "$wt" status --porcelain) && printf "%s\n" "$st" | grep -q "new file.txt" && ! printf "%s\n" "$st" | grep -q mentat-stage'
commit_run $'stage everything\n' "$out"
check "1: mentat-git commit, given the printed arguments, commits the staged tree on the base" '[ "$crc" = 0 ] && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ] && [ "$(git -C "$wt" rev-parse HEAD^)" = "$head" ] && [ "$(git -C "$wt" show HEAD:kept.txt)" = changed ]'

# 2. Nothing to stage: a valid empty pack, which mentat-git commit takes as nothing to commit.
fresh
where=$tmp stage_run "$wt"
check "2: nothing to stage, given the worktree from elsewhere: exit 0, the base's own tree, an empty pack that indexes" '[ "$rc" = 0 ] && parsed && [ "$tree" = "$(git -C "$repo" rev-parse "$head^{tree}")" ] && unpack && [ -z "$(packed)" ]'
commit_run 'nothing' "$out"
check "2: mentat-git commit takes it as nothing to commit, exit 0, the branch as it was" '[ "$crc" = 0 ] && grep -q "nothing to commit" "$tmp/cout" && [ "$(git -C "$wt" rev-parse HEAD)" = "$head" ]'

# 3. Run by its own path, from a folder inside the worktree, with no argument: it stages the
# whole worktree into the .mentat-stage folder at its top.
fresh
mkdir "$wt/sub dir" && printf 's\n' >"$wt/sub dir/s.txt"
out=$(cd "$wt/sub dir" && "$stage_cmd" 2>"$tmp/err")
rc=$?
check "3: run by its own path from a subfolder: stages the whole worktree at its top" '[ "$rc" = 0 ] && parsed && [ ! -e "$wt/sub dir/.mentat-stage" ] && unpack && [ "$(qgit show "$tree:sub dir/s.txt")" = s ]'

# 4. Not in a worktree, or a worktree with no commit: exit non-zero, the reason on standard
# error, nothing on standard output.
mkdir -p "$tmp/plain"
where=$tmp/plain stage_run
check "4: outside a git worktree: fails with its reason on standard error and nothing printed" '[ "$rc" != 0 ] && [ -z "$out" ] && grep -q "^mentat-stage: " "$tmp/err"'
rm -rf "$tmp/empty" && git init -q "$tmp/empty"
where=$tmp/empty stage_run
check "4: a repository with no commit: fails with its reason on standard error and nothing printed" '[ "$rc" != 0 ] && [ -z "$out" ] && grep -q "^mentat-stage: " "$tmp/err"'

# Live sandbox check. Runs mentat-stage under the real `codex sandbox` (no model call) with
# a permissions profile of the test's own that makes only the worktree writable: the
# repository and this checkout readable, /tmp denied, the rest of the disk unreachable but
# for what Codex needs to start. It is not the profile any agent session uses.
live="live codex sandbox"
live_fail() { printf 'FAIL: mentat-stage %s: %s\n' "$live" "$1"; failures=$((failures + 1)); }
live_run() {
  local d real_codex="" fs chome lout lrc
  local IFS=:
  # shellcheck disable=SC2086 # split PATH on colons
  for d in $PATH; do [ -x "$d/codex" ] && { real_codex=$d/codex; break; }; done
  IFS=$' \t\n'
  [ -n "$real_codex" ] || { live_fail "codex is not installed"; return 0; }
  case "$tmp" in
    /tmp/* | /private/tmp/* | /var/tmp/* | /private/var/tmp/*) live_fail "the test's temporary folder $tmp is under /tmp, which the profile denies; run the test command where TMPDIR is outside it"; return 0 ;;
  esac
  case "$root" in
    /tmp/* | /private/tmp/* | /var/tmp/* | /private/var/tmp/*) live_fail "this checkout $root is under /tmp, which the profile denies; run the test command from a checkout outside it"; return 0 ;;
  esac
  fresh
  printf 'live\n' >"$wt/live file.txt"
  # Control: outside the sandbox, the same write to the git folder succeeds.
  { : >"$common/live-control" && rm -f "$common/live-control"; } 2>/dev/null || { live_fail "the git folder is not writable outside the sandbox"; return 0; }
  chome=$(mktemp -d) || { live_fail "could not create an empty CODEX_HOME"; return 0; }
  fs="{\":minimal\"=\"read\", \"/opt/homebrew\"=\"read\", \"/usr/local\"=\"read\", \"$root\"=\"read\", \"$repo\"=\"read\", \"$wt\"=\"write\", \"/tmp\"=\"deny\", \"/private/tmp\"=\"deny\", \"/var/tmp\"=\"deny\", \"/private/var/tmp\"=\"deny\"}"
  # sandboxed <script> [arguments]: runs the sh script in the worktree under the sandbox,
  # with git's global config /dev/null (the test home is outside the profile).
  sandboxed() {
    local script=$1
    shift
    (cd "$wt" && CODEX_HOME="$chome" GIT_CONFIG_GLOBAL=/dev/null "$real_codex" sandbox -c 'default_permissions="stage-test"' \
      -c "permissions.stage-test.filesystem=$fs" -- sh -c "$script" sh "$@" </dev/null 2>"$tmp/lerr")
  }
  before=$(gitstate)
  out=$(sandboxed '/bin/bash "$1"' "$stage_cmd")
  rc=$?
  after=$(gitstate)
  check "$live: staging succeeds inside the sandbox and prints --tree <id> --base <id>" '[ "$rc" = 0 ] && parsed && unpack && [ "$(qgit show "$tree:live file.txt")" = live ] || { sed -n 1,5p "$tmp/lerr"; false; }'
  check "$live: nothing in the git folder changed" '[ "$before" = "$after" ]'
  lout=$(sandboxed ': >"$1/live-probe"' "$common" 2>&1)
  lrc=$?
  check "$live: a write to the git folder fails, refused by the operating system" '[ "$lrc" != 0 ] && [ ! -e "$common/live-probe" ] && grep -q -E "Operation not permitted|Permission denied|Read-only file system" "$tmp/lerr"'
  commit_run 'live' "$out"
  check "$live: mentat-git commit commits what was staged inside the sandbox" '[ "$crc" = 0 ] && [ "$(git -C "$wt" rev-parse "HEAD^{tree}")" = "$tree" ]'
  printf 'mentat-stage %s ran with %s\n' "$live" "$("$real_codex" --version 2>/dev/null | head -n 1)"
  rm -rf "$chome"
}
if [ "$(uname)" != Darwin ]; then
  printf 'SKIP: mentat-stage %s: %s sandboxing differs from macOS, where Mentat runs\n' "$live" "$(uname)"
else
  live_run
fi

[ "$failures" -eq 0 ]
