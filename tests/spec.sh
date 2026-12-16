#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat spec check` and `mentat spec dir`, run through bin/mentat on invented drafts, with HOME
# and XDG_DATA_HOME in a temporary folder. Prints PASS/FAIL per case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failures=0
check() { if eval "$2"; then printf 'PASS: spec %s\n' "$1"; else printf 'FAIL: spec %s\n' "$1"; failures=$((failures + 1)); fi; }

export HOME="$root/home dir"
export XDG_DATA_HOME="$root/data"
mkdir -p "$HOME"
D="$XDG_DATA_HOME/mentat/drafts"
mkdir -p "$D"
unset GIT_DIR GIT_WORK_TREE

# An approved draft: a title line naming the item, the spec under ### headings, so it nests under
# a tracker's ## Spec section, and the Clarifications log last. A marker and a Clarifications
# heading inside fenced code blocks count for nothing.
cat >"$D/ABC-12.md" <<'EOF'
# ABC-12: Make the greeting configurable

### Problem

The greeting is fixed.

### Approach

Read it from the settings file, as this example shows:

```text
[NEEDS CLARIFICATION: an example marker, not a real one]
## Clarifications
```

~~~
[NEEDS CLARIFICATION: another example]
~~~

### Done checks

1. The greeting comes from the settings file.

## Clarifications

### Session 2026-01-02

- Q: Which file holds it? → A: The settings file.
EOF
PUBLISHABLE='### Problem

The greeting is fixed.

### Approach

Read it from the settings file, as this example shows:

```text
[NEEDS CLARIFICATION: an example marker, not a real one]
## Clarifications
```

~~~
[NEEDS CLARIFICATION: another example]
~~~

### Done checks

1. The greeting comes from the settings file.'
FP=$(printf '%s' "$PUBLISHABLE" | shasum -a 256 | cut -c1-12)

run() { "$mentat" spec check "$@" >"$root/out" 2>"$root/err"; echo $?; }
out() { cat "$root/out"; }
drun() { "$mentat" spec dir >"$root/out" 2>"$root/err"; echo $?; }

rc=$(run "$D/ABC-12.md")
check "with no fingerprint, prints the publishable text's fingerprint (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$FP" ] && [ ! -s "$root/err" ]'
rc=$(run "$D/ABC-12.md" "$FP")
check "an approved draft prints the publishable text, without the title line or Clarifications, fenced lines kept (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$PUBLISHABLE" ] && [ ! -s "$root/err" ]'
check "the printed text's mentat fingerprint is the approved one" '[ "$("$mentat" fingerprint "$root/out" 2>/dev/null)" = "$FP" ]'

# A changed draft: its publishable text no longer has the approved fingerprint.
sed 's/is fixed\./is fixed in code./' "$D/ABC-12.md" >"$D/changed.md"
rc=$(run "$D/changed.md" "$FP")
check "a draft changed after the approval is refused (exit 1), printing no text" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "differs" "$root/err"'

# A change to the Clarifications log alone keeps the approval.
sed 's/The settings file\./The settings file, at its top./' "$D/ABC-12.md" >"$D/log-changed.md"
rc=$(run "$D/log-changed.md" "$FP")
check "a change only to the Clarifications log keeps the approved fingerprint (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$PUBLISHABLE" ]'

# A marker outside a fence is refused, in the spec or in the log.
awk '{ print } /^The greeting is fixed\.$/ { print "[NEEDS CLARIFICATION: Which users see it? → All users.]" }' "$D/ABC-12.md" >"$D/marker.md"
rc=$(run "$D/marker.md")
check "a marker left in the spec is refused (exit 1), naming its line" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "line 6" "$root/err"'
rc=$(run "$D/marker.md" "$FP")
check "a marker is refused with a fingerprint given too (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ]'
awk '{ print } /^- Q: Which file/ { print "- [NEEDS CLARIFICATION: still open]" }' "$D/ABC-12.md" >"$D/log-marker.md"
rc=$(run "$D/log-marker.md")
check "a marker in the Clarifications log is refused too (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ]'

# A Clarifications section at the end of the draft runs to its end.
{ printf '# new-greeting: Greeting\n\n### Problem\n\nFixed.\n\n## Clarifications\n\n### Session 2026-01-02\n\n- Q: Why? → A: Because.\n'; } >"$D/new-greeting.md"
rc=$(run "$D/new-greeting.md")
check "a Clarifications section last in the draft runs to its end" '[ "$rc" = 0 ] && [ "$(out)" = "$(printf "### Problem\n\nFixed." | shasum -a 256 | cut -c1-12)" ]'

# A Clarifications log between spec sections runs to the next ## heading, which is kept with its text.
{ printf '# new-notes: Notes\n\n### Problem\n\nFixed.\n\n## Clarifications\n\n### Session 2026-01-02\n\n- Q: Why? → A: Because.\n\n## Notes\n\nKept.\n'; } >"$D/new-notes.md"
rc=$(run "$D/new-notes.md")
check "a Clarifications log between spec sections runs to the next ## heading, the text after it kept (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(printf "### Problem\n\nFixed.\n\n## Notes\n\nKept." | shasum -a 256 | cut -c1-12)" ]'

# A fence indented under a numbered step is a fence: its marker and heading count for nothing.
printf '# ABC-13: Steps\n\n### Approach\n\n1. Write the example:\n\n    ```text\n    [NEEDS CLARIFICATION: an example marker]\n    ## Clarifications\n    ```\n\n2. Ship it.\n' >"$D/ABC-13.md"
rc=$(run "$D/ABC-13.md")
check "a marker and a Clarifications heading in a fence indented under a numbered step count for nothing (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(printf "%s" "$(sed 1,2d "$D/ABC-13.md")" | shasum -a 256 | cut -c1-12)" ]'

# A drafts folder inside a git work tree is refused, the folder named in the settings file.
repo="$root/a repo"
git init -q "$repo"
mkdir -p "$repo/drafts"
cp "$D/ABC-12.md" "$repo/drafts/ABC-12.md"
mkdir -p "$HOME/.config/mentat"
jq -n --arg d "$repo/drafts" '{drafts_dir: $d}' >"$HOME/.config/mentat/config.json"
rc=$(run "$repo/drafts/ABC-12.md" "$FP")
check "a drafts_dir inside a git work tree is refused (exit 1), printing no text" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "git work tree" "$root/err"'
rc=$(run "$repo/drafts/ABC-12.md")
check "a drafts_dir inside a git work tree is refused with no fingerprint given (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ]'
rc=$(drun)
check "spec dir refuses a drafts_dir inside a git work tree (exit 1), printing no folder" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "git work tree" "$root/err"'
jq -n --arg d "$repo/new drafts/inner" '{drafts_dir: $d}' >"$HOME/.config/mentat/config.json"
rc=$(drun)
check "spec dir refuses a missing drafts_dir inside a git work tree (exit 1) and does not create it" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && [ ! -e "$repo/new drafts" ]'

# drafts_dir outside any work tree is read from the settings file.
mkdir -p "$root/elsewhere"
cp "$D/ABC-12.md" "$root/elsewhere/ABC-12.md"
jq -n --arg d "$root/elsewhere" '{drafts_dir: $d}' >"$HOME/.config/mentat/config.json"
rc=$(run "$root/elsewhere/ABC-12.md" "$FP")
check "drafts_dir from the settings file is the drafts folder (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$PUBLISHABLE" ]'
rc=$(drun)
check "spec dir prints drafts_dir from the settings file (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$root/elsewhere" ] && [ ! -s "$root/err" ]'
rc=$(run "$D/ABC-12.md" "$FP")
check "a draft outside drafts_dir is refused (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "not in the drafts folder" "$root/err"'

# A settings file with a fault refuses, before anything is checked.
printf '{"drafts_dir": "relative/path"}\n' >"$HOME/.config/mentat/config.json"
rc=$(run "$root/elsewhere/ABC-12.md" "$FP")
check "a drafts_dir that is not an absolute path refuses (exit 2)" '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "drafts_dir" "$root/err"'
rc=$(drun)
check "spec dir refuses a drafts_dir that is not an absolute path (exit 2)" '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "drafts_dir" "$root/err"'
rm -f "$HOME/.config/mentat/config.json"

# With no drafts_dir, the default folder is printed, created when missing.
rc=$(XDG_DATA_HOME="$root/fresh data" drun)
check "spec dir prints the default drafts folder and creates it when missing (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$root/fresh data/mentat/drafts" ] && [ -d "$root/fresh data/mentat/drafts" ]'

rc=$(run "$D/missing.md" "$FP")
check "a missing draft exits 2" '[ "$rc" = 2 ] && [ ! -s "$root/out" ]'

# spec dir --local: a local backlog item's drafts live in <drafts>/<owner>/<repo>, the repository
# the pull requests target as gh names it (a stub here, naming the one $root/gh-repo holds, or
# failing when it is missing), lowercased, whatever origin's URL says; spec check takes a draft
# there.
mkdir -p "$root/bin"
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
case "$*" in
  "repo view --json nameWithOwner --jq .nameWithOwner") cat "$GH_REPO" 2>/dev/null || exit 1 ;;
  *) exit 99 ;;
esac
STUBEOF
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH" GH_REPO="$root/gh-repo"
echo Example-Owner/Example-Repo >"$GH_REPO"
local_repo="$root/local repo"
git init -q "$local_repo"
git -C "$local_repo" remote add origin https://github.com/fork-owner/old-name.git
rc=$( (cd "$local_repo" && "$mentat" spec dir --local >"$root/out" 2>"$root/err"); echo $?)
check "spec dir --local prints the repository's <owner>/<repo> subfolder of the drafts folder, made private (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$D/example-owner/example-repo" ] && [ -d "$D/example-owner/example-repo" ] && [ "$(ls -ld "$D/example-owner/example-repo" | cut -c1-10)" = drwx------ ] && [ ! -s "$root/err" ]'
cp "$D/ABC-12.md" "$D/example-owner/example-repo/L1.md"
rc=$(run "$D/example-owner/example-repo/L1.md" "$FP")
check "spec check takes a draft in a local item's subfolder (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$PUBLISHABLE" ]'
cp "$D/ABC-12.md" "$D/example-owner/L1.md"
rc=$(run "$D/example-owner/L1.md" "$FP")
check "spec check refuses a draft one folder down, which is no repository's (exit 1)" '[ "$rc" = 1 ] && grep -qF "not in the drafts folder" "$root/err"'
mkdir -p "$D/example-owner/example-repo/deeper"
cp "$D/ABC-12.md" "$D/example-owner/example-repo/deeper/L1.md"
rc=$(run "$D/example-owner/example-repo/deeper/L1.md" "$FP")
check "spec check refuses a draft three folders down (exit 1)" '[ "$rc" = 1 ] && grep -qF "not in the drafts folder" "$root/err"'
for name in .github -repo; do
  echo "Example-Owner/$name" >"$GH_REPO"
  rc=$( (cd "$local_repo" && "$mentat" spec dir --local >"$root/out" 2>"$root/err"); echo $?)
  check "spec dir --local takes a repository name starting with ${name%"${name#?}"} (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$D/example-owner/$name" ] && [ -d "$D/example-owner/$name" ]'
done
for name in Example-Owner/. Example-Owner/.. .owner/repo -owner/repo; do
  echo "$name" >"$GH_REPO"
  rc=$( (cd "$local_repo" && "$mentat" spec dir --local >"$root/out" 2>"$root/err"); echo $?)
  check "spec dir --local refuses the repository name $name (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "could not read the repository with gh" "$root/err"'
done
rm -f "$GH_REPO"
rc=$( (cd "$local_repo" && "$mentat" spec dir --local >"$root/out" 2>"$root/err"); echo $?)
check "spec dir --local when gh cannot name the repository: refused (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "could not read the repository with gh" "$root/err"'
rc=$( (cd "$local_repo" && "$mentat" spec dir >"$root/out" 2>"$root/err"); echo $?)
check "spec dir with no --local is unchanged there (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$D" ]'

# Before the yes, spec check runs mentat issue create's public-text check on a draft in the
# drafts folder itself: a local path or a word of the private word list (invented here) is
# refused when GitHub does not confirm the repository private (the stub prints the visibility
# $root/gh-private holds, or fails when it is missing), naming the category, never the match.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_LOG"
case "$*" in
  "repo view"*"--json isPrivate --jq .isPrivate") cat "$GH_PRIVATE" 2>/dev/null || exit 1 ;;
  *) exit 99 ;;
esac
STUBEOF
export GH_LOG="$root/gh-log" GH_PRIVATE="$root/gh-private"
printf '{"MENTAT_PRIVATE_WORDS": ["Zorblaxian"]}\n' >"$HOME/.config/mentat/config.json"
printf '# new-word: Word\n\n### Problem\n\nThe zorblaxian tracker is slow.\n' >"$D/new-word.md"
printf '# new-path: Path\n\n### Problem\n\nThe log at %s/notes/run.log is slow.\n' "$HOME" >"$D/new-path.md"
fp_of() { printf '%s' "$(sed 1,2d "$1")" | shasum -a 256 | cut -c1-12; }
echo false >"$GH_PRIVATE"
for kind in word:"a configured private name" path:"a local path"; do
  : >"$GH_LOG"
  rc=$(run "$D/new-${kind%%:*}.md")
  check "a public repository's draft holding ${kind#*:} is refused before the yes (exit 1), the match not named" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "${kind#*:}" "$root/err" && ! grep -qiF -e zorblaxian -e "$HOME" "$root/err"'
done
rc=$(run "$D/ABC-12.md")
check "a clean draft for a public repository prints its fingerprint (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$FP" ]'
rc=$(run "$D/new-word.md" "$(fp_of "$D/new-word.md")")
check "the check with an approved fingerprint runs no public-text check (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(sed 1,2d "$D/new-word.md")" ]'
echo true >"$GH_PRIVATE"
for kind in word path; do
  rc=$(run "$D/new-$kind.md")
  check "a private repository's draft holding a $kind prints its fingerprint (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(fp_of "$D/new-$kind.md")" ] && grep -q "isPrivate" "$GH_LOG"'
done
rm -f "$GH_PRIVATE"
rc=$(run "$D/new-word.md")
check "a hit when the repository's visibility cannot be read is refused (exit 1)" '[ "$rc" = 1 ] && [ ! -s "$root/out" ] && grep -qF "a configured private name" "$root/err"'
cp "$D/new-word.md" "$D/example-owner/example-repo/L2.md"
: >"$GH_LOG"
rc=$(run "$D/example-owner/example-repo/L2.md")
check "a local item's draft is not public-text checked, nor GitHub read (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(fp_of "$D/new-word.md")" ] && [ ! -s "$GH_LOG" ]'
printf '{"MENTAT_PRIVATE_WORDS": "Zorblaxian"}\n' >"$HOME/.config/mentat/config.json"
rc=$(run "$D/ABC-12.md")
check "a private word list that cannot be read refuses even a clean draft (exit 2)" '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "MENTAT_PRIVATE_WORDS" "$root/err"'
rm -f "$HOME/.config/mentat/config.json"

for args in "" "check" "check a b c" "other $D/ABC-12.md" "check $D/ABC-12.md not-a-fingerprint" "dir extra" "dir --local extra"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$("$mentat" spec $args >"$root/out" 2>"$root/err"; echo $?)
  check "usage error (exit 64) for: mentat spec $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat spec check <draft> [<approved fingerprint>] | mentat spec dir [--local]" "$root/err" && [ ! -s "$root/out" ]'
done

[ "$failures" -eq 0 ] || exit 1
