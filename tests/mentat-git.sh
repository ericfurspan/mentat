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
# feat/x; an invented account home $home whose list names $repo and whose ~/.gitconfig
# gives an identity and a global ignore file.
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
# on stdin, under env -i and run_path: the entry's fixed PATH with the stub first.
run_path=$tmp/stub:$fixed
run() {
  printf '%s' "$1" | env -i PATH="$run_path" /bin/bash --noprofile --norc -c \
    '. "$1/lib/mentat-git.sh" && mentat_git "$2" commit "$3"' _ "$root" "$home" "${2-$wt}" >"$tmp/out" 2>&1
  rc=$?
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
check "a: Mentat's pre-commit hook scanned it, with its temporary files and home in the git directory" '[ -s "$tmp/stub/calls" ] && ! grep -qv "^$common/mentat-git\.[^/|]*|$common/mentat-git\.[^/|]*\$" "$tmp/stub/calls"'
check "a: the scan's gitleaks config is mentat-git's own file in the git directory, with only the default rules" 'own_config'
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

fresh; printf 'x\n' >"$wt/f.txt"
printf '[user]\n\tname = Account User\n\temail = account@example.test\n[core]\n\texcludesFile = my ignores\n' >"$home/.gitconfig"
before=$(state)
run "relative ignore"
check "a: a relative core.excludesFile in the user's config refuses, naming the setting" 'refused "core.excludesFile .*must be an absolute path or start with ~"'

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

# An interrupt (TERM) to mentat-git while git commit runs, which mentat-git handles once
# git commit returns: a git put first on PATH sends it after the real git commit moved the
# branch, or instead of running it. The index then matches the branch either way.
real_git=$(env -i PATH="$fixed" /bin/bash --noprofile --norc -c 'command -v git') || exit 1
mkdir -p "$tmp/term"
interrupt() { # <after | before | fail (the real git commit, then exit 1 with no interrupt) | moved>
  # moved: the real git commit, then, with no interrupt, another git command moves the
  # branch to a commit of its own (a child of where it stood, with that commit's tree) and
  # records it in $tmp/term/moved.
  local act g
  g=$(printf '%q' "$real_git")
  case "$1" in
    after) act="$g \"\$@\"; rc=\$?; kill -TERM \"\$PPID\"" ;;
    before) act='rc=1; kill -TERM "$PPID"' ;;
    fail) act="$g \"\$@\"; rc=1" ;;
    moved) act="$g \"\$@\"; rc=\$?; s=\$($g rev-parse HEAD) && c=\$(GIT_AUTHOR_NAME=Other GIT_AUTHOR_EMAIL=other@example.test GIT_COMMITTER_NAME=Other GIT_COMMITTER_EMAIL=other@example.test $g commit-tree \"\$s^{tree}\" -p \"\$s\" -m other) && $g update-ref HEAD \"\$c\" && printf '%s\\n' \"\$c\" >$(printf '%q' "$tmp/term/moved")" ;;
  esac
  printf '#!/bin/bash\nfor a; do [ "$a" != commit ] || { %s; exit "$rc"; }; done\nexec %s "$@"\n' \
    "$act" "$(printf '%q' "$real_git")" >"$tmp/term/git"
  chmod +x "$tmp/term/git"
  run_path=$tmp/term:$tmp/stub:$fixed
  run "interrupted"
  run_path=$tmp/stub:$fixed
}
fresh; printf 'x\n' >"$wt/f.txt"
h=$(git -C "$wt" rev-parse HEAD)
interrupt after
check "c: an interrupt after git commit moved the branch leaves the index holding the commit, and nothing in the git directory" '[ "$rc" = 143 ] && [ "$(git -C "$wt" rev-parse HEAD^)" = "$h" ] && in_head f.txt && [ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ] && [ ! -e "$gitdir/index.lock" ]'
fresh; printf 'x\n' >"$wt/f.txt"
before=$(state)
interrupt before
check "c: an interrupt before git commit moved the branch leaves the index and branch as they were" '[ "$rc" = 143 ] && [ "$(state)" = "$before" ]'
fresh; printf 'x\n' >"$wt/f.txt"
h=$(git -C "$wt" rev-parse HEAD)
interrupt fail
check "c: git commit failing after it moved the branch says so and leaves the index holding the commit" '[ "$rc" = 1 ] && grep -q "^mentat-git: git commit failed after it moved the branch" "$tmp/out" && [ "$(git -C "$wt" rev-parse HEAD^)" = "$h" ] && [ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ] && [ ! -e "$gitdir/index.lock" ]'
# The hook refuses a secret while another git command moves the branch: the staged index is
# not this run's commit, so the index stays as it was and the branch as that command left it.
fresh; printf 'token = stubmatchedtext\n' >"$wt/secret file.txt"
idx=$(shasum "$gitdir/index")
interrupt moved
check "c: a refused commit while another command moved the branch leaves the index as it was and the branch where that command put it" '[ "$rc" = 1 ] && grep -q "commit refused: gitleaks flags a likely secret" "$tmp/out" && grep -q "^mentat-git: the commit was refused; nothing committed.*another git command moved the branch" "$tmp/out" && [ -s "$tmp/term/moved" ] && [ "$(git -C "$wt" rev-parse HEAD)" = "$(cat "$tmp/term/moved")" ] && [ "$(shasum "$gitdir/index")" = "$idx" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ] && [ ! -e "$gitdir/index.lock" ]'
# The same once git commit made its commit: the branch no longer points at it, so the
# index stays as it was.
fresh; printf 'x\n' >"$wt/f.txt"
idx=$(shasum "$gitdir/index")
interrupt moved
check "c: a commit made while another command then moved the branch says so and leaves the index as it was" '[ "$rc" = 1 ] && grep -q "^mentat-git: git commit made its commit, but another git command has moved the branch since" "$tmp/out" && [ "$(git -C "$wt" rev-parse HEAD)" = "$(cat "$tmp/term/moved")" ] && [ "$(shasum "$gitdir/index")" = "$idx" ] && [ -z "$(ls -A "$common" | grep -e mentat-git -e lock)" ] && [ ! -e "$gitdir/index.lock" ]'
rm -rf "$tmp/term"
# A merge in progress in the worktree commits as git commit makes it, with two parents; it is
# still this run's own commit, so the index then holds it.
fresh
git -C "$repo" branch side main && git -C "$repo" worktree add -q "$tmp/r/side" side || exit 1
printf 's\n' >"$tmp/r/side/s.txt" && git -C "$tmp/r/side" add -A && git -C "$tmp/r/side" commit -q -m side || exit 1
git -C "$wt" merge -q --no-ff --no-commit side >/dev/null 2>&1 || exit 1
h=$(git -C "$wt" rev-parse HEAD)
run "merge side"
check "a: a merge in progress commits with both parents, and the index holds the commit" '[ "$rc" = 0 ] && [ "$(git -C "$wt" rev-parse HEAD^1)" = "$h" ] && [ "$(git -C "$wt" rev-parse HEAD^2)" = "$(git -C "$repo" rev-parse side)" ] && in_head s.txt && [ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ]'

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
before=$(state)
run_path=$tmp/swap:$tmp/stub:$fixed
run "m"
run_path=$tmp/stub:$fixed
check "d: a .git file swapped for a symlink to an outside file between its check and its read refuses" '[ -e "$tmp/swap/done" ] && [ -L "$wt/.git" ] && refused "is not a regular file of its own"'
rm -rf "$tmp/swap"

fresh; printf 'x\n' >"$wt/f.txt"
cp "$wt/.git" "$tmp/r/outside git" && rm "$wt/.git" && ln "$tmp/r/outside git" "$wt/.git"
before=$(state)
run "m"
check "d: a .git file hard-linked to an outside file refuses" 'refused "is not a regular file of its own"'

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

fresh; printf 'x\n' >"$wt/f.txt"
git init -q "$wt/sub dir/nested"
before=$(state)
run "m"
check "d: a nested repository refuses" 'refused "nested repository"'

# On a case-insensitive file system git takes a folder's .GIT file for its .git, so a
# nested repository named that way would make git add read a repository outside the
# worktree before any refusal.
fresh; printf 'x\n' >"$wt/f.txt"
git init -q "$tmp/r/outside repo" && git -C "$tmp/r/outside repo" commit -q --allow-empty -m x || exit 1
mkdir "$wt/sub" && printf 'gitdir: %s\n' "$tmp/r/outside repo/.git" >"$wt/sub/.GIT"
if [ -e "$wt/sub/.git" ]; then
  before=$(state)
  run "m"
  check "d: a nested repository named .GIT on a case-insensitive file system refuses" 'refused "nested repository"'
else
  printf 'SKIP: mentat-git d: a nested repository named .GIT (the file system is case-sensitive)\n'
fi

# A folder git's own test takes as a repository folder, with no .git entry: a HEAD with an
# objects and a refs folder, or with a commondir file, in any case of the names.
bare_case() { # <setup> <what it is>
  fresh; printf 'x\n' >"$wt/f.txt"
  eval "$1"
  before=$(state)
  run "m"
  check "d: $2 refuses" 'refused "holds a nested bare repository"'
}
bare_case 'git init -q --bare "$wt/sub dir/bare clone"' "a nested bare repository"
bare_case 'mkdir "$wt/linked" && printf "ref: refs/heads/main\n" >"$wt/linked/HEAD" && printf "../../x\n" >"$wt/linked/commondir"' "a folder with a HEAD and a commondir file"
bare_case 'mkdir -p "$wt/mixed/Objects" "$wt/mixed/REFS" && printf "ref: refs/heads/main\n" >"$wt/mixed/Head" && : >"$wt/mixed/Objects/o" && : >"$wt/mixed/REFS/r"' "a bare repository's names in another case"

fresh; printf 'x\n' >"$wt/f.txt"
printf '[submodule "s"]\n\tpath = s\n\turl = ./s\n' >"$wt/.gitmodules"
before=$(state)
run "m"
check "d: a submodule refuses" 'refused "has submodules"'

# A gitlink already on the branch, with no .gitmodules and an empty folder where it sits,
# is refused before anything is staged: no object is written for the new file.
fresh
git -C "$wt" update-index --add --cacheinfo "160000,$(git -C "$wt" rev-parse HEAD),sub" && git -C "$wt" commit -q -m sub || exit 1
mkdir "$wt/sub"
printf 'invented content only this case writes\n' >"$wt/f.txt"
blob=$(git hash-object "$wt/f.txt")
before=$(state)
run "m"
check "d: a gitlink already in the index refuses, writing no object" 'refused "has a submodule" && ! git -C "$repo" cat-file -e "$blob" 2>/dev/null'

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
unsafe "a config hook" 'git -C "$repo" config hook.m.command "$prog" && git -C "$repo" config hook.m.event pre-commit' "can run a program (hook.m."
unsafe "core.worktree" 'git -C "$repo" config core.worktree "$tmp/r"' "moves the work tree"
unsafe "program config in the worktree's own config" 'git -C "$repo" config extensions.worktreeConfig true && git -C "$wt" config --worktree core.fsmonitor "$prog"' "core.fsmonitor"
# A repository's own core.excludesFile would drop the user's global ignore file.
unsafe "core.excludesFile in the repository's config" 'printf "*.other\n" >"$tmp/r/repo ignores" && git -C "$repo" config core.excludesFile "$tmp/r/repo ignores"' "sets core.excludesFile"
unsafe "core.excludesFile in the worktree's own config" 'printf "*.other\n" >"$tmp/r/repo ignores" && git -C "$repo" config extensions.worktreeConfig true && git -C "$wt" config --worktree core.excludesFile "$tmp/r/repo ignores"' "sets core.excludesFile"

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
printf '[core]\n\tfsmonitor = %s\n' "$prog" >"$tmp/hostile.gitconfig"
printf 'hostile\n' >"$tmp/message"
# launch <payload> <entry> <worktree> <marker> <message file> [<hostile home> <bin> <bash env>
# <tmp> <git config>]: starts the entry file with one payload (or all), from /bin/bash, the
# entry's own shell, so exported functions are in the form it would import. The functions
# name the marker by its literal path and are exported last, so only the entry could run
# them.
cat >"$tmp/launch" <<'EOF'
#!/bin/bash
kind=$1 entry=$2 wt=$3 marker=$4 msg=$5 home=$6 bin=$7 benv=$8 tmpdir=$9 gitconfig=${10}
q=$(printf '%q' "$marker")
case "$kind" in home | all) export HOME="$home" ;; esac
case "$kind" in bash_env | all) export BASH_ENV="$benv" ENV="$benv" ;; esac
case "$kind" in all)
  export TMPDIR="$tmpdir" CDPATH="${tmpdir%/*}" GIT_DIR="$tmpdir" GIT_WORK_TREE="$tmpdir" GIT_INDEX_FILE="$tmpdir/idx" \
    GIT_CONFIG_PARAMETERS="'core.fsmonitor=$bin/git'" GIT_CONFIG_GLOBAL="$gitconfig" GIT_CONFIG_SYSTEM="$gitconfig" \
    GIT_CONFIG_NOSYSTEM='' GIT_EXEC_PATH="$bin" ;;
esac
if [ "$kind" = functions ] || [ "$kind" = all ]; then
  for f in cd printf command unset readlink dirname; do
    eval "$f() { : >$q; builtin $f \"\$@\" 2>/dev/null; }"
    export -f "$f"
  done
fi
case "$kind" in path | all) PATH="$bin:$PATH" ;; esac
exec "$entry" commit "$wt" <"$msg"
EOF
chmod +x "$tmp/launch"
# entry_run <payload> <what it is>: the entry file with that payload, and the case's checks.
entry_run() {
  local payload=$2
  rm -f "$marker"; rm -rf "$tmp/hostile tmp"; mkdir -p "$tmp/hostile tmp"
  before=$(state)
  "$tmp/launch" "$1" "$entry" "$wt" "$marker" "$tmp/message" "$home" "$tmp/hostile bin" "$tmp/benv" "$tmp/hostile tmp" "$tmp/hostile.gitconfig" >"$tmp/out" 2>&1
  rc=$?
  check "f: with a hostile $payload, the entry file ends in the list's refusal, not a missing tool" '[ "$rc" = 1 ] && grep -Eq "^mentat-git: (~/.config/mentat/git-repos is missing|~/.config/mentat/git-repos lists no|repository .* is not listed)" "$tmp/out" && ! grep -q "fixed PATH" "$tmp/out"'
  check "f: a hostile $payload takes no effect: no marker, no temporary file, nothing changed" 'no_marker && [ -z "$(ls -A "$tmp/hostile tmp")" ] && [ "$(state)" = "$before" ]'
}
entry_run bash_env "BASH_ENV"
entry_run functions "exported function"
entry_run path "PATH"
entry_run home "HOME naming a list that lists the repository"
entry_run all "environment of every kind (HOME, PATH, TMPDIR, BASH_ENV, functions, GIT_ variables)"
printf '' | "$entry" commit relative >"$tmp/out" 2>&1; rc=$?
check "f: the entry file refuses a relative path" '[ "$rc" = 1 ] && grep -q "must be an absolute path" "$tmp/out"'
"$entry" commit >"$tmp/out" 2>&1; rc=$?
check "f: the entry file prints its usage and exits 64 with no worktree" '[ "$rc" = 64 ] && grep -q "^mentat-git: usage: mentat-git commit <worktree>" "$tmp/out"'

[ "$failures" -eq 0 ] || exit 1
