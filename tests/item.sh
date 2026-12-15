#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# (File-wide: each check is a string evaluated after its case runs.)
# Behavior tests for `mentat item`, the local backlog, run through bin/mentat in an invented
# repository, with HOME and XDG_DATA_HOME in a temporary folder and a stub gh, which names the
# repository the pull requests target and reads them for mentat item sync. Prints PASS/FAIL per
# case; exits 1 on any FAIL.
set -uo pipefail

mentat="$(cd "$(dirname "$0")/.." && pwd)/bin/mentat"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failures=0
check() { if eval "$2"; then printf 'PASS: item %s\n' "$1"; else printf 'FAIL: item %s\n' "$1"; failures=$((failures + 1)); fi; }

export HOME="$root/home dir"
export XDG_DATA_HOME="$root/data"
export STUB="$root/stub"
unset GIT_DIR GIT_WORK_TREE
CFG="$HOME/.config/mentat/config.json"
mkdir -p "$(dirname "$CFG")" "$STUB" "$root/bin"
B="$XDG_DATA_HOME/mentat/backlog/example-owner/example-repo"
D="$XDG_DATA_HOME/mentat/drafts/example-owner/example-repo"

# gh: the repository the pull requests target is the name $STUB/repo holds (a missing file
# fails the read), and pull request N of example-owner/example-repo is in the state $STUB/state-N
# holds (a missing file fails the read). Each call is kept in $STUB/calls.
cat >"$root/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$*" in
  "repo view --json nameWithOwner --jq .nameWithOwner") cat "$STUB/repo" 2>/dev/null || exit 1 ;;
  "pr view "*" --repo example-owner/example-repo --json state --jq .state") cat "$STUB/state-$3" 2>/dev/null || exit 1 ;;
  *) exit 99 ;;
esac
STUBEOF
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH"

# The repository, gh naming it in mixed case, which the folder lowercases.
echo Example-Owner/example-repo >"$STUB/repo"
repo="$root/work repo"
git init -q "$repo"
git -C "$repo" remote add origin https://github.com/Example-Owner/example-repo.git

on() { printf '{"MENTAT_LOCAL_BACKLOG": %s}\n' "$1" >"$CFG"; }
run() { (cd "$repo" && "$mentat" item "$@" >"$root/out" 2>"$root/err"); echo $?; }
out() { cat "$root/out"; }
field() { sed -n "s/^$2: *//p" "$B/$1.md" | head -n 1; }
# draft <id> <text>: writes the item's planning draft in the repository's drafts folder, and
# sets FP to the fingerprint mentat spec check prints for it.
draft() { mkdir -p "$D"; printf '# %s: A title\n\n%s\n' "$1" "$2" >"$D/$1.md"; FP=$(cd "$repo" && "$mentat" spec check "$D/$1.md"); }

# Done check 2: MENTAT_LOCAL_BACKLOG is true or false; anything else is refused, naming the key.
rc=$(run switch)
check "switch: no settings file is off (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "local backlog: off" ]'
on false; rc=$(run switch)
check "switch: false is off (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "local backlog: off" ]'
on true; rc=$(run switch)
check "switch: true is on (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "local backlog: on" ]'
for v in '"true"' 1 null '"yes"' '[]'; do
  on "$v"; rc=$(run switch)
  check "switch: $v is refused (exit 2), the message naming the key" '[ "$rc" = 2 ] && [ ! -s "$root/out" ] && grep -qF "MENTAT_LOCAL_BACKLOG in ~/.config/mentat/config.json is not true or false" "$root/err"'
  rc=$(printf 'Problem.\n' | run new --title "Refused")
  check "new: $v is refused (exit 2), nothing made" '[ "$rc" = 2 ] && grep -qF MENTAT_LOCAL_BACKLOG "$root/err" && [ ! -e "$XDG_DATA_HOME/mentat/backlog" ]'
  rc=$( (cd "$repo" && "$mentat" spec dir >"$root/out" 2>"$root/err"); echo $?)
  check "spec dir: $v is refused by the shared settings reader (exit 2)" '[ "$rc" = 2 ] && grep -qF MENTAT_LOCAL_BACKLOG "$root/err"'
done
on false; rc=$(printf 'Problem.\n' | run new --title "Refused")
check "new with the switch off: refused (exit 1), nothing made" '[ "$rc" = 1 ] && grep -qF "MENTAT_LOCAL_BACKLOG is not true" "$root/err" && [ ! -e "$XDG_DATA_HOME/mentat/backlog" ]'

# Done check 3: items made at once get numbers of their own.
on true
for i in 1 2 3 4 5 6; do
  (cd "$repo" && printf 'Problem %s.\n' "$i" | "$mentat" item new --title "Item number $i" >"$root/new-$i" 2>&1) &
done
wait
ids=$(cat "$root"/new-? | sort)
check "six item new runs at once: six numbers, L1 to L6, each once, each its own file" '[ "$ids" = "$(printf "L%s\n" 1 2 3 4 5 6 | sort)" ] && [ "$(ls "$B" | grep -c "^L[0-9]*\.md$")" = 6 ] && [ ! -e "$B/.lock" ]'
check "the backlog folder is the lowercased <owner>/<repo>, private to the user" '[ -d "$B" ] && [ "$(ls -ld "$B" | cut -c1-10)" = drwx------ ] && [ "$(ls -l "$B/L1.md" | cut -c1-10)" = -rw------- ]'
check "a new item has the documented shape: title line, header, sections, Backlog" '[ "$(sed -n 1p "$B/L1.md" | cut -c1-5)" = "# L1:" ] && [ "$(field L1 Stage)" = Backlog ] &&
  [ "$(sed -n 3,7p "$B/L1.md" | cut -d: -f1 | tr "\n" ,)" = "Stage,Rank,Blocked by,Branch,Pull requests," ] && [ "$(tail -n 1 "$B/L1.md")" = "## Spec" ]'
rc=$(printf 'Again.\n' | run new --title "Item number 3")
check "new with the title of an open item: exit 3, its id printed, nothing made" '[ "$rc" = 3 ] && [ "$(out)" = "$(grep -lx "# L[0-9]*: Item number 3" "$B"/L*.md | sed "s|.*/||; s|\.md||")" ] && [ ! -e "$B/L7.md" ]'
rc=$(printf ' \n' | run new --title "Blank description")
check "new with a blank description: refused (exit 1)" '[ "$rc" = 1 ] && [ ! -e "$B/L7.md" ]'

# A lock its owner left when it died is taken over.
sh -c 'exit 0' & dead=$!; wait "$dead"
mkdir "$B/.lock" && echo "$dead" >"$B/.lock/pid"
rc=$(printf 'After a crash.\n' | run new --title "After a crash")
check "a lock left by a run that died does not block the next (exit 0), and is gone after" '[ "$rc" = 0 ] && [ "$(out)" = L7 ] && [ ! -e "$B/.lock" ]'

# Show, list and edit; an edit based on a stale read is refused.
rc=$(run show L1)
check "show prints the item's file (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(cat "$B/L1.md")" ]'
V=$(cd "$repo" && "$mentat" item show L1 --version)
check "show --version prints the file's version" '[ "$V" = "$(shasum -a 256 <"$B/L1.md" | cut -c1-12)" ]'
sed 's/^Branch:$/Branch: feat\/one/' "$B/L1.md" >"$root/edit1"
rc=$(run edit L1 --base "$V" <"$root/edit1")
check "edit based on the current version writes it (exit 0)" '[ "$rc" = 0 ] && [ "$(field L1 Branch)" = feat/one ] && [ ! -e "$B/.lock" ] && [ -z "$(ls -A "$B" | grep "^\.tmp")" ]'
before=$(cat "$B/L1.md")
sed 's/^Branch: feat\/one$/Branch: feat\/other/' "$B/L1.md" >"$root/edit2"
rc=$(run edit L1 --base "$V" <"$root/edit2")
check "edit based on a stale read: refused (exit 3), the item unchanged" '[ "$rc" = 3 ] && grep -qF "L1 changed since version $V" "$root/err" && [ "$(cat "$B/L1.md")" = "$before" ]'
V=$(cd "$repo" && "$mentat" item show L1 --version)
sed 's/^Stage: Backlog$/Stage: Todo/' "$B/L1.md" >"$root/edit3"
rc=$(run edit L1 --base "$V" <"$root/edit3")
check "edit moving an item with no agreed spec to Todo: refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "with no agreed spec" "$root/err" && [ "$(field L1 Stage)" = Backlog ]'
printf '# L1: Broken\n\nStage: Backlog\n' >"$root/edit4"
rc=$(run edit L1 --base "$V" <"$root/edit4")
check "edit with a file that is not an item: refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "is not an item" "$root/err" && [ "$(cat "$B/L1.md")" = "$before" ]'
sed 's/^Blocked by:$/Blocked by: L99/' "$B/L1.md" >"$root/edit5"
rc=$(run edit L1 --base "$V" <"$root/edit5")
check "edit with a blocked-by link to no item: refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "L99 is not an item" "$root/err"'

# The backlog folder inside a git work tree is refused, nothing made in it.
git init -q "$root/a repo"
jq -n --arg d "$root/a repo/backlog" '{MENTAT_LOCAL_BACKLOG: true, backlog_dir: $d}' >"$CFG"
rc=$(printf 'Problem.\n' | run new --title "Inside a repository")
check "a backlog_dir inside a git work tree is refused (exit 1), nothing made" '[ "$rc" = 1 ] && grep -qF "git work tree" "$root/err" && grep -qF backlog_dir "$root/err" && [ ! -e "$root/a repo/backlog" ]'
rc=$(run list)
check "list with a backlog_dir inside a git work tree is refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "git work tree" "$root/err"'
jq -n '{backlog_dir: "relative"}' >"$CFG"
rc=$(run list)
check "a backlog_dir that is not an absolute path: refused (exit 2)" '[ "$rc" = 2 ] && grep -qF backlog_dir "$root/err"'
jq -n --arg d "$root/elsewhere" '{MENTAT_LOCAL_BACKLOG: true, backlog_dir: $d}' >"$CFG"
rc=$(printf 'Problem.\n' | run new --title "Elsewhere")
check "backlog_dir from the settings file holds the repository's folder" '[ "$rc" = 0 ] && [ -f "$root/elsewhere/example-owner/example-repo/L1.md" ]'
on true

# Done check 5: an interrupted agreement leaves the item out of Todo and the draft in place, and
# a retry completes it. The stub mv kills the run at the rename that would write the item.
draft L2 $'### Problem\n\nThe greeting is fixed.\n\n### Done checks\n\n1. It is configurable.'
SPEC=$'### Problem\n\nThe greeting is fixed.\n\n### Done checks\n\n1. It is configurable.'
mkdir -p "$root/killer"
printf '#!/usr/bin/env bash\nkill -9 "$PPID"\n' >"$root/killer/mv"
chmod +x "$root/killer/mv"
before=$(cat "$B/L2.md")
rc=$( { (cd "$repo" && PATH="$root/killer:$PATH" "$mentat" item agree L2 --draft "$D/L2.md" --approved "$FP" >"$root/out" 2>"$root/err"); } 2>/dev/null; echo $?)
check "an agreement killed at its write: the item as it was, out of Todo, the draft in place" '[ "$rc" != 0 ] && [ "$(cat "$B/L2.md")" = "$before" ] && [ "$(field L2 Stage)" = Backlog ] && [ -f "$D/L2.md" ]'
rc=$(run agree L2 --draft "$D/L2.md" --approved "$FP")
check "a retry completes it (exit 0): spec, both fingerprints with waits, Todo with the first rank, the draft kept" '[ "$rc" = 0 ] && [ "$(field L2 Stage)" = Todo ] && [ "$(field L2 Rank)" = 1 ] &&
  [ "$(awk "f; /^## Spec\$/ { f = 1 }" "$B/L2.md" | sed 1d)" = "$SPEC" ] && grep -qx "Spec fingerprint: $FP, agreed [0-9-]*; waits" "$B/L2.md" && grep -qx "Approved fingerprint: $FP" "$B/L2.md" &&
  [ -f "$D/L2.md" ] && [ ! -e "$B/.lock" ] && [ -z "$(ls -A "$B" | grep "^\.tmp")" ]'
check "the agreed spec has the approved fingerprint, read as mentat fingerprint reads it" '[ "$(printf "%s\n" "$SPEC" >"$root/spec" && "$mentat" fingerprint "$root/spec")" = "$FP" ]'
FP2=$FP
draft L3 $'### Problem\n\nAnother.'
before=$(cat "$B/L3.md")
rc=$(run agree L3 --draft "$D/L3.md" --approved 000000000000)
check "agree with another fingerprint than the draft's: refused (exit 1) as spec check refuses it, the item unchanged" '[ "$rc" = 1 ] && grep -qF differs "$root/err" && [ "$(cat "$B/L3.md")" = "$before" ]'
rc=$(run agree L3 --draft "$D/L3.md" --approved "$FP" --blocked-by L99)
check "agree with a blocked-by link to no item: refused (exit 1), the item stays out of Todo" '[ "$rc" = 1 ] && grep -qF "stays out of Todo" "$root/err" && [ "$(cat "$B/L3.md")" = "$before" ]'
rc=$(run agree L3 --draft "$D/L3.md" --approved "$FP" --blocked-by L2 --blocked-by L4)
check "agree writes the blocked-by links and the next rank" '[ "$rc" = 0 ] && [ "$(field L3 "Blocked by")" = "L2, L4" ] && [ "$(field L3 Rank)" = 2 ]'
V=$(cd "$repo" && "$mentat" item show L2 --version)
sed 's/^The greeting is fixed\.$/The greeting is fixed in code./' "$B/L2.md" >"$root/edit6"
rc=$(run edit L2 --base "$V" <"$root/edit6")
check "edit changing the agreed spec: refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "changes its spec" "$root/err"'
sed 's/; waits$//' "$B/L2.md" >"$root/edit7"
rc=$(run edit L2 --base "$V" <"$root/edit7")
check "edit removing ; waits keeps the fingerprints (exit 0)" '[ "$rc" = 0 ] && grep -qx "Spec fingerprint: $FP2, agreed [0-9-]*" "$B/L2.md"'

rc=$(run list --stage Todo)
check "list --stage Todo: the agreed items in rank order" '[ "$rc" = 0 ] && [ "$(out | cut -f1,3)" = "$(printf "L2\t1\nL3\t2")" ]'
rc=$(run list)
check "list: every item, by stage, then rank, then number" '[ "$rc" = 0 ] && [ "$(out | cut -f1 | tr "\n" " ")" = "L1 L4 L5 L6 L7 L2 L3 " ]'

# Done check 6: a merged pull request moves its item to Done; one closed unmerged leaves it open.
link() { local v; v=$(cd "$repo" && "$mentat" item show "$1" --version); sed "s/^Pull requests:.*/Pull requests: $2/" "$B/$1.md" | (cd "$repo" && "$mentat" item edit "$1" --base "$v") >/dev/null; }
link L2 "#7"; link L3 "#8"; link L4 "#9 part, #10"; link L5 "#11 part"; link L6 "#12 part"
echo MERGED >"$STUB/state-7"; echo CLOSED >"$STUB/state-8"; echo MERGED >"$STUB/state-9"; echo OPEN >"$STUB/state-10"; echo MERGED >"$STUB/state-11"; echo CLOSED >"$STUB/state-12"
rc=$(run sync)
check "sync: the item whose part pull request closed without merging stays open, said so" '[ "$(field L6 Stage)" = Backlog ] && grep -qx "L6: open (#12 closed without merging)" "$root/out"'
check "sync: the item whose pull request merged is Done, its rank gone (exit 0)" '[ "$rc" = 0 ] && [ "$(field L2 Stage)" = Done ] && [ -z "$(field L2 Rank)" ] && grep -qx "L2: done (#7 merged)" "$root/out"'
check "sync: the item whose pull request closed without merging stays open, said so" '[ "$(field L3 Stage)" = Todo ] && grep -qx "L3: open (#8 closed without merging)" "$root/out"'
check "sync: a merged part with its delivering pull request still open, and a merged part alone, leave their items open" '[ "$(field L4 Stage)" = Backlog ] && [ "$(field L5 Stage)" = Backlog ]'
echo MERGED >"$STUB/state-10"; rm -f "$STUB/state-8"
rc=$(run sync)
check "sync: once the delivering pull request merges, its item is Done; a failed read says so (exit 1) and moves nothing else" '[ "$rc" = 1 ] && [ "$(field L4 Stage)" = Done ] && grep -qx "L3: could not read #8" "$root/out" && [ "$(field L3 Stage)" = Todo ]'

# A switch turned off leaves existing local items readable.
on false
rc=$(run show L3)
check "with the switch off: show reads an existing item (exit 0)" '[ "$rc" = 0 ] && [ "$(out)" = "$(cat "$B/L3.md")" ]'
rc=$(run list --pr 8)
check "with the switch off: list finds the item a pull request links (exit 0)" '[ "$rc" = 0 ] && [ "$(out | cut -f1)" = L3 ]'
rm -f "$CFG"
rc=$(run list --branch feat/one)
check "with no settings file: list finds the item on a branch (exit 0)" '[ "$rc" = 0 ] && [ "$(out | cut -f1)" = L1 ]'

# The folder is named from the repository the pull requests target, as gh names it, the name
# mentat review, status and ready read, never from origin's URL: a fork whose origin is the
# fork's own, or a renamed repository, still finds its items.
git -C "$repo" remote set-url origin https://github.com/fork-owner/old-name.git
rc=$(run list --pr 8)
check "an origin naming another repository than gh's: the items of gh's repository (exit 0)" '[ "$rc" = 0 ] && [ "$(out | cut -f1)" = L3 ] && [ ! -e "$XDG_DATA_HOME/mentat/backlog/fork-owner" ]'
on true; rm -f "$STUB/repo"
rc=$(printf 'Problem.\n' | run new --title "No repository")
check "gh cannot name the repository: refused (exit 1), nothing made" '[ "$rc" = 1 ] && grep -qF "could not read the repository with gh" "$root/err" && ! grep -rqF "No repository" "$XDG_DATA_HOME/mentat/backlog"'
rc=$(run list)
check "gh cannot name the repository: list refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "could not read the repository with gh" "$root/err" && [ ! -s "$root/out" ]'
echo "not a name" >"$STUB/repo"
rc=$(run list)
check "gh naming no repository: refused (exit 1)" '[ "$rc" = 1 ] && grep -qF "could not read the repository with gh" "$root/err" && [ ! -s "$root/out" ]'
echo Example-Owner/example-repo >"$STUB/repo"

# A lock whose owner cannot be signalled (another user's process, here process 1, kill -0
# failing with a permission error) is held, not taken over: the run waits until it is gone.
mkdir "$B/.lock" && echo 1 >"$B/.lock/pid"
(cd "$repo" && printf 'Waits.\n' | "$mentat" item new --title "Waits for the lock" >"$root/wait-out" 2>&1; echo $? >"$root/wait-rc") &
waiter=$!
sleep 2
check "a lock held by a live process of another user is not taken over: the run waits, nothing made" '[ "$(cat "$B/.lock/pid")" = 1 ] && [ ! -e "$root/wait-rc" ] && ! grep -qx "# L[0-9]*: Waits for the lock" "$B"/L*.md'
rm -rf "$B/.lock"; wait "$waiter"
check "once that lock is gone, the waiting run takes it and makes its item (exit 0)" '[ "$(cat "$root/wait-rc")" = 0 ] && grep -qx "# L[0-9]*: Waits for the lock" "$B"/L*.md && [ ! -e "$B/.lock" ]'

# A run releases only a lock it still owns: one another run holds by the time it exits stays.
mkdir -p "$root/taker"
printf '#!/usr/bin/env bash\nprintf "1\\n" >"$TAKE_LOCK/pid"\nexec /bin/mv "$@"\n' >"$root/taker/mv"
chmod +x "$root/taker/mv"
rc=$( (cd "$repo" && printf 'Taken.\n' | TAKE_LOCK="$B/.lock" PATH="$root/taker:$PATH" "$mentat" item new --title "Lock taken meanwhile" >"$root/out" 2>"$root/err"); echo $?)
check "a lock another run holds when this run exits is left in place" '[ "$rc" = 0 ] && [ -d "$B/.lock" ] && [ "$(cat "$B/.lock/pid")" = 1 ]'
rm -rf "$B/.lock"

for args in "" "other" "new" "new --title" "new --title x --stage Todo" "show" "show L0" "show 1" "show L1 extra" "list --stage Later" "list --pr 07" "edit L1" "edit L1 --base" "agree L1" "agree L1 --draft x --approved short" "sync x" "switch x"; do
  # shellcheck disable=SC2086 # the words are the arguments
  rc=$(run $args </dev/null)
  check "usage error (exit 64) for: mentat item $args" '[ "$rc" = 64 ] && grep -qF "usage: mentat item switch" "$root/err" && [ ! -s "$root/out" ]'
done

[ "$failures" -eq 0 ] || exit 1
