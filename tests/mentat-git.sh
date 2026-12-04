#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for mentat-git commit (bin/mentat-git and lib/mentat-git.sh), on real git
# repositories at paths with spaces. The caller's environment is tested through the entry
# file alone, which reads the real account's list and so refuses every invented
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

# gitleaks: a stub that records each run (its TMPDIR and HOME) and finds stubmatchedtext
# in its stdin, as the real one finds a secret.
cat >"$tmp/stub/gitleaks" <<EOF
#!/bin/bash
calls=$(printf '%q' "$tmp/stub/calls")
printf '%s|%s\n' "\$TMPDIR" "\$HOME" >>"\$calls"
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

# fresh: a repository at $repo (main, with origin/HEAD naming main) and a worktree $wt on
# feat/x; an invented account home $home whose list names $repo and whose ~/.gitconfig
# gives an identity and a global ignore file.
fresh() {
  rm -rf "$tmp/r" "$marker" "$tmp/stub/calls"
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
  printf '# invented\n\n%s\n' "$repo" >"$home/.config/mentat/git-repos"
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n[core]\n\texcludesFile = ~/my ignores\n' >"$home/.gitconfig"
  printf '*.userignored\n' >"$home/my ignores"
}

# state: what a refused or empty run must leave as it was: the index's bytes, HEAD, the
# branch, every ref, the git directory's top entries (no temporary folder or lock left),
# the worktree's git folder and its files.
state() {
  { shasum "$gitdir/index" || echo no index
    git -C "$repo" for-each-ref
    cat "$gitdir/HEAD"
    ls -A "$common" "$gitdir"
    (cd "$wt" && find . -path ./.git -prune -o -print | LC_ALL=C sort)
  } 2>&1
}

# run <message> [worktree]: mentat_git commit with the invented account home, the message
# on stdin, under env -i and the entry's fixed PATH with the stub first.
run() {
  printf '%s' "$1" | env -i PATH="$tmp/stub:$fixed" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && mentat_git "$2" commit "$3"' _ "$root" "$home" "${2-$wt}" >"$tmp/out" 2>&1
  rc=$?
}
# refused <what>: the case was refused (exit 1, mentat-git's message) with nothing changed.
refused() { [ "$rc" = 1 ] && grep -q "^mentat-git: .*$1" "$tmp/out" && [ "$(state)" = "$before" ]; }
no_marker() { [ ! -e "$marker" ]; }
head_msg() { git -C "$wt" log -1 --format=%B; }
in_head() { git -C "$wt" cat-file -e "HEAD:$1" 2>/dev/null; }

# a. Changes are staged, but for what the repository's or the user's ignore rules
# exclude, and committed through Mentat's hooks with the user's identity.
fresh
printf 'changed\n' >"$wt/kept.txt"
printf 'new\n' >"$wt/new file.txt"
printf 'x\n' >"$wt/a.repoignored"
printf 'x\n' >"$wt/b.userignored"
h=$(git -C "$wt" rev-parse HEAD)
run $'add things\n\nbody line\n'
check "a: commits every change, exit 0" '[ "$rc" = 0 ] && [ "$(git -C "$wt" rev-parse HEAD^)" = "$h" ] && [ "$(head_msg)" = "$(printf "add things\n\nbody line")" ]'
check "a: stages new and changed files" 'in_head "new file.txt" && [ "$(git -C "$wt" show HEAD:kept.txt)" = changed ]'
check "a: leaves out what the repository's and the user's own ignore files exclude" '! in_head a.repoignored && ! in_head b.userignored'
check "a: commits with the user's own identity, read from their config" '[ "$(git -C "$wt" log -1 --format="%an <%ae> %cn <%ce>")" = "Account User <account@example.test> Account User <account@example.test>" ]'
check "a: Mentat's pre-commit hook scanned it, with its temporary files and home in the git directory" '[ -s "$tmp/stub/calls" ] && ! grep -qv"^$common/mentat-git\.[^/|]*|$common/mentat-git\.[^/|]*\$" "$tmp/stub/calls"'
check "a: the worktree's index holds the commit, and nothing is left in the git directory" '[ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ] && [ ! -e "$gitdir/index.lock" ]'
check "a: the main checkout and its branch are untouched" '[ "$(git -C "$repo" rev-parse main)" = "$h" ]'

fresh
git -C "$repo" config user.name "Repo Identity" && git -C "$repo" config user.email repo@example.test
printf 'x\n' >"$wt/f.txt"
run "repo identity"
check "a: the repository's identity comes before the user's" '[ "$rc" = 0 ] && [ "$(git -C "$wt" log -1 --format="%an <%ae>")" = "Repo Identity <repo@example.test>" ]'

fresh
printf '[user]\n\tname = Account User\n\temail = account@example.test\n' >"$home/.gitconfig"
mkdir -p "$home/.config/git" && printf '*.xdgignored\n' >"$home/.config/git/ignore"
printf 'x\n' >"$wt/c.xdgignored"; printf 'x\n' >"$wt/d.txt"
run "default ignore"
check "a: with no excludesFile set, the user's default global ignore file applies" '[ "$rc" = 0 ] && in_head d.txt && ! in_head c.xdgignored'

# b. Nothing to commit.
fresh
printf 'x\n' >"$wt/e.repoignored"
before=$(state)
run "nothing"
check "b: nothing to commit exits 0 and changes nothing" '[ "$rc" = 0 ] && grep -q "nothing to commit" "$tmp/out" && [ "$(state)" = "$before" ]'

# c. Mentat's hook refuses a likely secret.
fresh
printf 'token = stubmatchedtext\n' >"$wt/secret file.txt"
printf 'changed\n' >"$wt/kept.txt"
before=$(state)
run "add secret"
check "c: the hook's refusal is shown, nothing committed, the index and branch as before" 'refused "commit was refused" && grep -q "commit refused: gitleaks flags a likely secret" "$tmp/out" && grep -qF "stub-rule in secret file.txt" "$tmp/out"'

# d. Unsafe targets.
fresh; printf 'x\n' >"$wt/f.txt"; before=$(state)
rm "$home/.config/mentat/git-repos"; run "m"
check "d: a missing list refuses" 'refused "git-repos is missing"'
printf '\n# none\n' >"$home/.config/mentat/git-repos"; run "m"
check "d: a list with no entry refuses" 'refused "lists no repository"'
printf '%s\nrelative/path\n' "$repo" >"$home/.config/mentat/git-repos"; run "m"
check "d: a list with an invalid entry refuses" 'refused "not a plain absolute path"'
printf '%s/../%s\n' "$repo" "$(basename "$repo")" >"$home/.config/mentat/git-repos"; run "m"
check "d: a list entry with .. refuses" 'refused "not a plain absolute path"'
printf '%s/other\n' "$tmp" >"$home/.config/mentat/git-repos"; run "m"
check "d: a repository not listed refuses" 'refused "is not listed"'
chmod 000 "$home/.config/mentat/git-repos"
if [ -r "$home/.config/mentat/git-repos" ]; then rc=1; else run "m"; fi
check "d: an unreadable list refuses" 'refused "git-repos is unreadable"'
chmod 600 "$home/.config/mentat/git-repos"
printf '%s\n' "$repo" >"$home/.config/mentat/git-repos"
run "m" "$repo"
check "d: the main checkout itself refuses" 'refused "not in a repository.s .claude/worktrees folder"'
run "m" "$repo/.claude/worktrees"
check "d: the worktrees folder refuses" 'refused "not in a repository.s .claude/worktrees folder"'
run "m" "$repo/.claude/worktrees/wt one/sub"
check "d: a folder inside a worktree refuses" 'refused "not directly in"'
run "m" "relative/.claude/worktrees/x"
check "d: a relative path refuses" 'refused "must be an absolute path"'
ln -s "$wt" "$repo/.claude/worktrees/link"
before=$(state)
run "m" "$repo/.claude/worktrees/link"
check "d: a worktree reached through a symlink refuses" 'refused "link is a symlink or not a folder"'
rm "$repo/.claude/worktrees/link"

fresh; printf 'x\n' >"$wt/f.txt"
mv "$repo/.claude" "$repo/real claude" && ln -s "real claude" "$repo/.claude"
before=$(state)
run "m"
check "d: a symlinked .claude folder refuses" 'refused ".claude is a symlink or not a folder"'

fresh; printf 'x\n' >"$wt/f.txt"
ln -s "$repo" "$tmp/r/repo link"
printf '%s\n' "$tmp/r/repo link" >"$home/.config/mentat/git-repos"
before=$(state)
run "m" "$tmp/r/repo link/.claude/worktrees/wt one"
check "d: a listed path through a symlink refuses" 'refused "has a symlink"'

fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" worktree add -q -b feat/other "$repo/.claude/worktrees/other"
other=$(cat "$repo/.claude/worktrees/other/.git")
printf '%s\n' "$other" >"$wt/.git"
before=$(state)
run "m"
check "d: a .git file not matching the repository's records refuses" 'refused "does not match the repository.s record"'

fresh; printf 'x\n' >"$wt/f.txt"
mkdir -p "$tmp/r/elsewhere"
git init -q "$tmp/r/elsewhere/fake"
printf 'gitdir: %s\n' "$tmp/r/elsewhere/fake/.git" >"$wt/.git"
before=$(state)
run "m"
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

fresh; printf 'x\n' >"$wt/f.txt"
git init -q "$wt/sub dir/nested"
before=$(state)
run "m"
check "d: a nested repository refuses" 'refused "nested repository"'

fresh; printf 'x\n' >"$wt/f.txt"
printf '[submodule "s"]\n\tpath = s\n\turl = ./s\n' >"$wt/.gitmodules"
before=$(state)
run "m"
check "d: a submodule refuses" 'refused "has submodules"'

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
  eval "$2"
  before=$(state)
  run "m"
  check "e: $1 refuses, running nothing" 'refused "$why" && no_marker'
}
unsafe "a hook of the repository's own" 'cp "$tmp/stub/mark" "$common/hooks/pre-commit"' "git hooks of its own"
unsafe "a hooks path outside the git directory" 'mkdir "$tmp/r/hooks" && git -C "$repo" config core.hooksPath "$tmp/r/hooks"' "outside its git directory"
unsafe "a relative hooks path" 'git -C "$repo" config core.hooksPath hooks' "outside its git directory"
unsafe "a hooks path climbing out of the git directory" 'git -C "$repo" config core.hooksPath "$common/../hooks"' "outside its git directory"
unsafe "a hook in a hooks path inside the git directory" 'mkdir "$common/myhooks" && cp "$tmp/stub/mark" "$common/myhooks/pre-commit" && git -C "$repo" config core.hooksPath "$common/myhooks"' "git hooks of its own"
unsafe "core.fsmonitor naming a program" 'git -C "$repo" config core.fsmonitor "$tmp/stub/mark"' "runs a program or signs (core.fsmonitor)"
unsafe "a clean filter" 'git -C "$repo" config filter.m.clean "$tmp/stub/mark" && printf "*.txt filter=m\n" >"$wt/.gitattributes"' "can run a program (filter.m.clean)"
unsafe "commit signing" 'git -C "$repo" config commit.gpgSign true && git -C "$repo" config gpg.program "$tmp/stub/mark"' "signs (commit.gpgsign)"
unsafe "an include" 'printf "[core]\n\tfsmonitor = %s\n" "$tmp/stub/mark" >"$tmp/r/inc" && git -C "$repo" config include.path "$tmp/r/inc"' "includes another file"
unsafe "a conditional include" 'git -C "$repo" config "includeIf.gitdir:/.path" "$tmp/r/inc"' "includes another file"
unsafe "a config hook" 'git -C "$repo" config hook.m.command "$tmp/stub/mark" && git -C "$repo" config hook.m.event pre-commit' "can run a program (hook.m."
unsafe "core.worktree" 'git -C "$repo" config core.worktree "$tmp/r"' "moves the work tree"
unsafe "program config in the worktree's own config" 'git -C "$repo" config extensions.worktreeConfig true && git -C "$wt" config --worktree core.fsmonitor "$tmp/stub/mark"' "core.fsmonitor"

fresh; printf 'x\n' >"$wt/f.txt"
mkdir "$common/inside hooks" && git -C "$repo" config core.hooksPath "$common/inside hooks"
run "inside"
check "e: a hooks path inside the git directory with no hooks is allowed" '[ "$rc" = 0 ] && in_head f.txt'
fresh; printf 'x\n' >"$wt/f.txt"
git -C "$repo" config commit.gpgSign false && git -C "$repo" config core.fsmonitor false
run "off"
check "e: signing and fsmonitor turned off are allowed" '[ "$rc" = 0 ] && in_head f.txt'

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

# f. A hostile caller: the user's global config is read only as data.
fresh; printf 'x\n' >"$wt/f.txt"
mkdir "$tmp/r/global hooks" && cp "$tmp/stub/mark" "$tmp/r/global hooks/pre-commit"
printf '[user]\n\tname = Included\n' >"$tmp/r/inc"
{
  printf '[user]\n\tname = Account User\n\temail = account@example.test\n'
  printf '[core]\n\thooksPath = %s\n\tfsmonitor = %s\n\tpager = %s\n' "$tmp/r/global hooks" "$tmp/stub/mark" "$tmp/stub/mark"
  printf '[filter "m"]\n\tclean = %s\n' "$tmp/stub/mark"
  printf '[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = %s\n' "$tmp/stub/mark"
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

# g. No commit identity.
fresh; printf 'x\n' >"$wt/f.txt"
rm "$home/.gitconfig"; before=$(state)
run "m"
check "g: no identity in the repository or the user's config refuses" 'refused "no commit identity"'
fresh; printf 'x\n' >"$wt/f.txt"
printf '[user]\n\tname = Account User\n' >"$home/.gitconfig"; before=$(state)
run "m"
check "g: a name with no email refuses" 'refused "no commit identity"'

# f. A hostile caller's environment, through the entry file. The real account's list
# never names this invented repository, so each run must end in the list's refusal (the
# list missing or the repository not listed), with no marker and nothing changed, though
# the caller's HOME names a list that does list it.
fresh; printf 'x\n' >"$wt/f.txt"
mkdir -p "$tmp/hostile bin" "$tmp/hostile tmp"
for c in git gitleaks jq bash env sh dirname readlink cat head tr cmp mktemp find id grep sed; do
  printf '#!/bin/sh\n: >%s\nexit 0\n' "$(printf '%q' "$marker")" >"$tmp/hostile bin/$c"
  chmod +x "$tmp/hostile bin/$c"
done
printf ': >%s\n' "$(printf '%q' "$marker")" >"$tmp/benv"
printf '[core]\n\tfsmonitor = %s\n' "$tmp/stub/mark" >"$tmp/hostile.gitconfig"
printf 'hostile\n' >"$tmp/message"
before=$(state)
# The functions are exported last, so only the entry file could run them.
# shellcheck disable=SC2329,SC2164,SC2059 # The functions only the entry file could run.
entry_run() {
  (
    cd() { : >"$marker"; builtin cd "$@"; }
    printf() { : >"$marker"; builtin printf "$@"; }
    command() { : >"$marker"; builtin command "$@"; }
    unset() { : >"$marker"; builtin unset "$@"; }
    export -f cd printf command unset
    HOME=$home TMPDIR="$tmp/hostile tmp" BASH_ENV="$tmp/benv" ENV="$tmp/benv" \
      PATH="$tmp/hostile bin:$PATH" GIT_DIR="$tmp/r/elsewhere" GIT_WORK_TREE="$tmp" GIT_INDEX_FILE="$tmp/r/idx" \
      GIT_CONFIG_PARAMETERS="'core.fsmonitor=$tmp/stub/mark'" GIT_CONFIG_GLOBAL="$tmp/hostile.gitconfig" \
      GIT_CONFIG_SYSTEM="$tmp/hostile.gitconfig" GIT_CONFIG_NOSYSTEM='' GIT_EXEC_PATH="$tmp/hostile bin" \
      CDPATH="$tmp" "$entry" commit "$wt" <"$tmp/message"
  ) >"$tmp/out" 2>&1
  rc=$?
}
entry_run
check "f: the entry file runs and ends in the list's refusal, not a missing tool" '[ "$rc" = 1 ] && grep -Eq "^mentat-git: (~/.config/mentat/git-repos is missing|~/.config/mentat/git-repos lists no|repository .* is not listed)" "$tmp/out" && ! grep -q "fixed PATH" "$tmp/out"'
check "f: no hostile PATH, HOME, TMPDIR, BASH_ENV, exported function or GIT_ variable takes effect" 'no_marker && [ -z "$(ls -A "$tmp/hostile tmp")" ] && [ "$(state)" = "$before" ]'
printf '' | "$entry" commit relative >"$tmp/out" 2>&1; rc=$?
check "f: the entry file refuses a relative path" '[ "$rc" = 1 ] && grep -q "must be an absolute path" "$tmp/out"'
"$entry" commit >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 with no worktree" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: mentat-git commit <worktree>" "$tmp/out"'

[ "$failures" -eq 0 ] || exit 1
