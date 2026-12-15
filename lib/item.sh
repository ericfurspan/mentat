# shellcheck shell=bash
# mentat item: the local backlog (skills/backlog/local.md), and its only writer. Sourced by
# bin/mentat and by the reviewers module's outside review; mentat-git never loads it, so there a
# pull request whose spec is in the local backlog has none (lib/review.sh local_spec_resolve).
#
# The local backlog is one folder outside any git work tree, private to the user: backlog_dir in
# ~/.config/mentat/config.json (lib/review.sh review_config), else $XDG_DATA_HOME/mentat/backlog,
# else ~/.local/share/mentat/backlog, checked as the drafts folder is (lib/spec.sh private_dir).
# It holds one folder per repository, <owner>/<repo>, named, lowercased, from the repository the
# pull requests target, as gh names it (lib/spec.sh repo_slug), and in it one file per item,
# L<n>.md:
#
#   # L<n>: <title>
#   <blank>
#   Stage: <Inbox|Backlog|Todo|In Progress|Done>
#   Rank: <the Todo order, 1 first, or nothing>
#   Blocked by: <L<n>, L<m>, ... or nothing>
#   Branch: <the item's branch, or nothing>
#   Pull requests: <#N, or #N part for one part of an item split over several, ... or nothing>
#   <blank>
#   ## Description      the item shape (skills/backlog/SKILL.md "Item shape")
#   ## Decisions        decisions lines
#   ## Agent records    Spec fingerprint: <12 hex>, agreed <date>[; waits], Approved
#                       fingerprint: <12 hex> and the other agent records
#   ## Spec             last, to the end of the file: the agreed spec, without its heading and
#                       the blank lines right after it
#
# Every write takes the repository folder's lock (item_lock) and replaces the file whole, by a
# rename, so a reader never sees half a file. MENTAT_LOCAL_BACKLOG in the settings file, true or
# false, decides only where new items go: with it off, items made before stay readable and
# writable here.
#
#   mentat item switch  Prints "local backlog: on" or "local backlog: off". 0 printed, 2 the
#     settings file cannot be read.
#   mentat item new --title <title> [--stage Inbox|Backlog]  Makes the next L<n> (Backlog by
#     default), its description from standard input, and prints its id. 0 made, 1 refused (the
#     switch is off, or the title or description is blank or holds a line break), 3 an item not
#     Done has that exact title (its id printed, nothing made), 2 the folder or settings cannot
#     be read or written.
#   mentat item show <id> [--version]  Prints the item's file, or with --version its version,
#     the first 12 hex characters of the SHA-256 of the file, which edit takes.
#   mentat item list [--stage <stage>] [--pr <N>] [--branch <name>]  Prints one line per item,
#     "<id><tab><stage><tab><rank or -><tab><title>", by stage (Inbox to Done), then rank, then
#     number; each option keeps only the items it matches.
#   mentat item edit <id> --base <version>  Replaces the item with the file on standard input,
#     only while its version is still <version>: 3 when it changed since (nothing written). The
#     new file must be an item with the same id; its spec and its fingerprint records stay as
#     they are (agree writes them; only "; waits" may go), and it may be in Todo or In Progress
#     only with an approved fingerprint. 1 refused, naming why.
#   mentat item agree <id> --draft <file> --approved <fingerprint> [--blocked-by <id>]...  The
#     agreement (skills/backlog/SKILL.md "Agreement") in one write: checks the draft as mentat spec
#     check does with that fingerprint, then writes its text as the spec, the blocked-by links,
#     the spec fingerprint read back from the written file (refused unless it is the approved one)
#     with "; waits", the approved fingerprint, and, from Inbox or Backlog, Todo with the last
#     rank. A Done item or a blocker that is not an item here is refused (1). The draft is never
#     touched, so a failed or interrupted agreement leaves the item as it was and can run again.
#   mentat item sync  Moves to Done each item not Done whose pull requests are none open and one
#     not marked part merged, reading each with gh; a pull request closed without merging leaves
#     its item open, said so. It starts nothing else. 0 done, 1 a read failed or an item changed
#     meanwhile (each said; the others still moved).
# Usage errors exit 64.

ITEM_USAGE="usage: mentat item switch | mentat item new --title <title> [--stage Inbox|Backlog] | mentat item show <id> [--version] | mentat item list [--stage <stage>] [--pr <number>] [--branch <name>] | mentat item edit <id> --base <version> | mentat item agree <id> --draft <file> --approved <fingerprint> [--blocked-by <id>]... | mentat item sync"
ITEM_KEYS=$'Stage\nRank\nBlocked by\nBranch\nPull requests'
item_locked="" item_tmp=""

item_command() {
  local item_dir item_slug private_folder private_real item_on
  case "${1:-}" in
    switch)
      [ $# -eq 1 ] || die "$ITEM_USAGE" 64
      item_switch
      if [ "$item_on" = yes ]; then echo "local backlog: on"; else echo "local backlog: off"; fi ;;
    new) shift; item_new "$@" ;;
    show) shift; item_show "$@" ;;
    list) shift; item_list "$@" ;;
    edit) shift; item_edit "$@" ;;
    agree) shift; item_agree "$@" ;;
    sync) [ $# -eq 1 ] || die "$ITEM_USAGE" 64; item_sync ;;
    *) die "$ITEM_USAGE" 64 ;;
  esac
}

# item_id_ok <id>: 0 when it is L followed by a whole number from 1, no leading zero.
item_id_ok() { case "$1" in L[1-9] | L[1-9]*[0-9]) case "${1#L}" in *[!0-9]*) return 1 ;; esac ;; *) return 1 ;; esac; }

# item_switch: sets item_on to yes or no from MENTAT_LOCAL_BACKLOG, after the whole settings
# file's check (review_config_try), which names the key of a value that is not true or false.
# shellcheck disable=SC2154 # config_why is set by review_config_try, mc_* by mentat_config_value
item_switch() {
  local rc=0
  review_config_try || die "$config_why; nothing done" 2
  mentat_config_value "${HOME:-}" MENTAT_LOCAL_BACKLOG boolean || rc=$?
  case "$rc" in
    0) if [ "$mc_value" = true ]; then item_on=yes; else item_on=no; fi ;;
    3) item_on=no ;;
    *) die "$mc_subject $mc_why; nothing done" 2 ;;
  esac
}

# item_repo <owner/repo> [create]: sets item_slug and item_dir, the repository's folder in the
# local backlog, after the backlog folder's checks; with create, both made when missing, else a
# missing one is read as holding no item.
# shellcheck disable=SC2154 # config_why and config_backlog_dir are set by review_config_try
item_repo() {
  review_config_try || die "$config_why; nothing done" 2
  private_dir "local backlog folder" backlog_dir "$config_backlog_dir" backlog item "${2:-check}"
  item_slug=$1 item_dir=$private_folder/$1
  if [ "${2:-}" = create ]; then
    (umask 077 && mkdir -p -- "$item_dir") || die "could not create the local backlog folder: $item_dir" 2
  fi
}
# item_here [create]: item_repo for the repository the pull requests target.
item_here() {
  local slug
  slug=$(repo_slug) || die "could not read the repository with gh, which names the local backlog's folder" 1
  item_repo "$slug" "${1:-}"
}
# item_file <id>: sets item_path to the item's file, which must exist.
item_file() {
  item_id_ok "$1" || die "$ITEM_USAGE" 64
  item_path=$item_dir/$1.md
  [ -f "$item_path" ] || die "no item $1 in the local backlog of $item_slug" 1
}

# The parts of an item file, read as data.
# item_field <file> <key>: the value of a header line.
item_field() {
  awk -v k="$2" 'NR <= 2 { next } $0 == "" { exit } index($0, k ":") == 1 { v = substr($0, length(k) + 2); sub(/^ /, "", v); print v; exit }' "$1"
}
item_title() { sed -n '1s/^# L[0-9]*: //p' "$1"; }
# item_spec <file>: the text after the first "## Spec" line, without the blank lines right after it.
item_spec() { awk 'f && !s && /^[ \t]*$/ { next } f { s = 1; print; next } $0 == "## Spec" { f = 1 }' "$1"; }
# item_record <file> <label>: the 12 hex characters the last "<label>: " line of the Agent
# records section starts with, or nothing.
item_record() {
  local v
  v=$(awk -v k="$2" '$0 == "## Agent records" { f = 1; next } f && /^## / { f = 0 } f && index($0, k ": ") == 1 { v = substr($0, length(k) + 3) } END { print v }' "$1")
  v=${v:0:12}
  case "$v" in *[!0123456789abcdef]*) return 0 ;; esac
  [ ${#v} -ne 12 ] || printf '%s\n' "$v"
}
item_version() { shasum -a 256 <"$1" | cut -c1-12; }
# item_links_pr <file> <N>: 0 when its pull requests name #N.
item_links_pr() {
  local prs
  prs=$(item_field "$1" "Pull requests")
  case ", $prs," in *", #$2,"* | *", #$2 part,"*) return 0 ;; esac
  return 1
}
# item_set <file> <key> <value>...: prints the file with those header lines set.
item_set() {
  local f=$1 sets=""
  shift
  while [ $# -ge 2 ]; do sets="$sets$1"$'\t'"$2"$'\n'; shift 2; done
  ITEM_SETS=$sets awk 'BEGIN { n = split(ENVIRON["ITEM_SETS"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") { p = index(a[i], "\t"); v[substr(a[i], 1, p - 1)] = substr(a[i], p + 1) } }
    NR >= 3 && !done { if ($0 == "") done = 1; else { k = substr($0, 1, index($0, ":") - 1); if (k in v) $0 = k ":" (v[k] == "" ? "" : " " v[k]) } }
    { print }' "$f"
}
# item_lint <file> <id>: prints the first way the file is not an item with that id, or nothing.
item_lint() {
  local l v blocked_re='^L[1-9][0-9]*(, L[1-9][0-9]*)*$' prs_re='^#[1-9][0-9]*( part)?(, #[1-9][0-9]*( part)?)*$'
  l=$(sed -n 1p "$1")
  case "$l" in "# $2: "*[![:space:]]*) ;; *) echo "its first line is not \"# $2: <title>\""; return ;; esac
  [ -z "$(sed -n 2p "$1")" ] || { echo "its second line is not blank"; return; }
  [ "$(sed -n 3,7p "$1" | awk '!index($0, ":") { print "?"; next } { print substr($0, 1, index($0, ":") - 1) }')" = "$ITEM_KEYS" ] &&
    [ "$(sed -n 8p "$1" | wc -l | tr -d ' ')" = 1 ] && [ -z "$(sed -n 8p "$1")" ] ||
    { echo "its header is not the lines Stage, Rank, Blocked by, Branch and Pull requests, in that order, then a blank line"; return; }
  case "$(item_field "$1" Stage)" in Inbox | Backlog | Todo | "In Progress" | Done) ;; *) echo "its stage is not Inbox, Backlog, Todo, In Progress or Done"; return ;; esac
  v=$(item_field "$1" Rank)
  case "$v" in '') ;; 0* | *[!0-9]*) echo "its rank is not a whole number from 1"; return ;; esac
  v=$(item_field "$1" "Blocked by")
  [ -z "$v" ] || [[ $v =~ $blocked_re ]] || { echo "its blocked-by links are not ids separated by \", \""; return; }
  v=$(item_field "$1" "Pull requests")
  [ -z "$v" ] || [[ $v =~ $prs_re ]] || { echo "its pull requests are not #N or #N part, separated by \", \""; return; }
  awk '$0 == "## Agent records" { r = NR } $0 == "## Spec" && r { s = 1 } END { exit !s }' "$1" || echo "it has no \"## Agent records\" section followed by a \"## Spec\" section"
}

# item_lock: takes the repository folder's lock, a folder made with mkdir holding its owner's
# process id, waiting up to 30 seconds; a lock whose owner is gone is removed first, one remover
# at a time (a second lock), so a run that died never blocks the next. An owner kill -0 cannot
# signal is gone only when ps lists no such process either, so another user's live run keeps its
# lock. Released on exit, only while its process id file still names this process.
item_lock() {
  local lock=$item_dir/.lock pid tries=0
  while ! mkdir -- "$lock" 2>/dev/null; do
    pid=$(cat -- "$lock/pid" 2>/dev/null) || pid=""
    case "$pid" in '' | *[!0-9]*) ;; *)
      if ! kill -0 "$pid" 2>/dev/null && ! ps -p "$pid" >/dev/null 2>&1 && mkdir -- "$lock.reclaim" 2>/dev/null; then
        # Read again under the second lock: only a lock still held by that gone process goes.
        [ "$(cat -- "$lock/pid" 2>/dev/null)" != "$pid" ] || rm -rf -- "$lock"
        rmdir -- "$lock.reclaim"
        continue
      fi ;;
    esac
    tries=$((tries + 1))
    [ "$tries" -le 300 ] || die "the local backlog of $item_slug is locked by another run (process ${pid:-unknown}, $lock); nothing changed" 2
    sleep 0.1
  done
  item_locked=$lock
  trap item_unlock EXIT
  if ! printf '%s\n' "$$" >"$lock/pid"; then
    rm -rf -- "$lock"
    item_locked=""
    die "could not write the lock $lock; nothing changed" 2
  fi
  # Only a run holding the lock writes a temporary file, so one found now was left by a run
  # that died.
  rm -f -- "$item_dir"/.tmp.*
}
item_unlock() {
  [ -z "$item_tmp" ] || rm -f -- "$item_tmp"
  [ -z "$item_locked" ] || [ "$(cat -- "$item_locked/pid" 2>/dev/null)" != "$$" ] || rm -rf -- "$item_locked"
  item_locked="" item_tmp=""
}
# item_new_tmp: sets item_tmp to a new file in the repository folder, private to the user.
item_new_tmp() { item_tmp=$(umask 077 && mktemp "$item_dir/.tmp.XXXXXX") || die "could not write in $item_dir; nothing changed" 2; }
# item_commit <file>: moves item_tmp onto the item's file in one rename.
item_commit() { mv -f -- "$item_tmp" "$1" || die "could not write $1; nothing changed" 2; item_tmp=""; }

item_new() {
  local title="" given=no stage=Backlog desc f n max=0 id
  while [ $# -gt 0 ]; do
    case "$1" in
      --title) [ $# -ge 2 ] && [ "$given" = no ] || die "$ITEM_USAGE" 64; title=$2 given=yes; shift 2 ;;
      --stage) [ $# -ge 2 ] || die "$ITEM_USAGE" 64; stage=$2; shift 2 ;;
      *) die "$ITEM_USAGE" 64 ;;
    esac
  done
  [ "$given" = yes ] || die "$ITEM_USAGE" 64
  case "$stage" in Inbox | Backlog) ;; *) die "$ITEM_USAGE" 64 ;; esac
  case "$title" in *[![:space:]]*) ;; *) die "the title is blank; nothing made" 1 ;; esac
  case "$title" in *$'\n'* | *$'\r'*) die "the title holds a line break; nothing made" 1 ;; esac
  item_switch
  [ "$item_on" = yes ] || die "MENTAT_LOCAL_BACKLOG is not true in ~/.config/mentat/config.json, so no new item goes to the local backlog; nothing made" 1
  desc=$(cat) || die "could not read the description from standard input; nothing made" 2
  case "$desc" in *[![:space:]]*) ;; *) die "the description on standard input is blank; nothing made" 1 ;; esac
  case $'\n'"$desc"$'\n' in
    *$'\n## Description\n'* | *$'\n## Decisions\n'* | *$'\n## Agent records\n'* | *$'\n## Spec\n'*)
      die "the description holds a heading the item file keeps for its own sections; nothing made" 1 ;;
  esac
  item_here create
  item_lock
  for f in "$item_dir"/L*.md; do
    [ -f "$f" ] || continue
    n=${f##*/L}; n=${n%.md}
    case "$n" in '' | 0* | *[!0-9]*) continue ;; esac
    [ "$n" -le "$max" ] || max=$n
    if [ "$(item_title "$f")" = "$title" ] && [ "$(item_field "$f" Stage)" != Done ]; then
      printf 'L%s\n' "$n"
      die "L$n, not Done, has that title; nothing made" 3
    fi
  done
  id=L$((max + 1))
  item_new_tmp
  { printf '# %s: %s\n\nStage: %s\nRank:\nBlocked by:\nBranch:\nPull requests:\n\n## Description\n\n%s\n\n## Decisions\n\n## Agent records\n\n## Spec\n' "$id" "$title" "$stage" "$desc"; } >"$item_tmp" ||
    die "could not write in $item_dir; nothing made" 2
  [ ! -e "$item_dir/$id.md" ] || die "$item_dir/$id.md exists; nothing made" 2
  item_commit "$item_dir/$id.md"
  printf '%s\n' "$id"
}

item_show() {
  local item_path
  case "$#:${2:-}" in 1:) ;; 2:--version) ;; *) die "$ITEM_USAGE" 64 ;; esac
  item_id_ok "$1" || die "$ITEM_USAGE" 64
  item_here
  item_file "$1"
  if [ $# -eq 2 ]; then item_version "$item_path"; else cat -- "$item_path"; fi
}

item_list() {
  local stage="" pr="" branch="" f id st
  while [ $# -gt 0 ]; do
    case "$1" in
      --stage) [ $# -ge 2 ] && [ -z "$stage" ] || die "$ITEM_USAGE" 64; stage=$2; shift 2 ;;
      --pr) [ $# -ge 2 ] && [ -z "$pr" ] || die "$ITEM_USAGE" 64; pr=$2; shift 2 ;;
      --branch) [ $# -ge 2 ] && [ -z "$branch" ] && [ -n "$2" ] || die "$ITEM_USAGE" 64; branch=$2; shift 2 ;;
      *) die "$ITEM_USAGE" 64 ;;
    esac
  done
  case "$stage" in '' | Inbox | Backlog | Todo | "In Progress" | Done) ;; *) die "$ITEM_USAGE" 64 ;; esac
  case "$pr" in '') ;; 0* | *[!0-9]*) die "$ITEM_USAGE" 64 ;; esac
  item_here
  [ -d "$item_dir" ] || return 0
  for f in "$item_dir"/L*.md; do
    [ -f "$f" ] || continue
    id=${f##*/}; id=${id%.md}
    item_id_ok "$id" || continue
    st=$(item_field "$f" Stage)
    [ -z "$stage" ] || [ "$st" = "$stage" ] || continue
    [ -z "$pr" ] || item_links_pr "$f" "$pr" || continue
    [ -z "$branch" ] || [ "$(item_field "$f" Branch)" = "$branch" ] || continue
    printf '%s\t%s\t%s\t%s\n' "$id" "$st" "$(item_field "$f" Rank)" "$(item_title "$f")"
  done | awk -F'\t' 'BEGIN { o["Inbox"] = 1; o["Backlog"] = 2; o["Todo"] = 3; o["In Progress"] = 4; o["Done"] = 5 }
    { printf "%d\t%09d\t%09d\t%s\t%s\t%s\t%s\n", (($2 in o) ? o[$2] : 6), ($3 == "" ? 999999999 : $3), substr($1, 2), $1, $2, ($3 == "" ? "-" : $3), $4 }' |
    sort -t "$(printf '\t')" -k1,1n -k2,2n -k3,3n | cut -f4-
}

item_edit() {
  local id base item_path now why new_st
  [ $# -eq 3 ] && [ "$2" = --base ] || die "$ITEM_USAGE" 64
  id=$1 base=$3
  item_id_ok "$id" || die "$ITEM_USAGE" 64
  item_here
  item_file "$id"
  item_lock
  item_new_tmp
  cat >"$item_tmp" || die "could not read the item from standard input; nothing changed" 2
  now=$(item_version "$item_path") || die "could not read $item_path; nothing changed" 2
  [ "$now" = "$base" ] || die "$id changed since version $base (now $now): read it again with mentat item show; nothing changed" 3
  why=$(item_lint "$item_tmp" "$id")
  [ -z "$why" ] || die "the new $id is not an item: $why; nothing changed" 1
  [ "$(item_spec "$item_tmp")" = "$(item_spec "$item_path")" ] || die "the new $id changes its spec, which only mentat item agree writes; nothing changed" 1
  [ "$(item_record "$item_tmp" "Spec fingerprint")" = "$(item_record "$item_path" "Spec fingerprint")" ] &&
    [ "$(item_record "$item_tmp" "Approved fingerprint")" = "$(item_record "$item_path" "Approved fingerprint")" ] ||
    die "the new $id changes its fingerprint records, which only mentat item agree writes; nothing changed" 1
  new_st=$(item_field "$item_tmp" Stage)
  case "$new_st" in
    Todo | "In Progress")
      [ -n "$(item_record "$item_tmp" "Approved fingerprint")" ] || die "the new $id is in $new_st with no agreed spec, which mentat item agree records; nothing changed" 1 ;;
  esac
  item_blockers "$(item_field "$item_tmp" "Blocked by")" "$id"
  item_commit "$item_path"
  printf '%s written: version %s\n' "$id" "$(item_version "$item_path")"
}
# item_blockers <links> <id>: refuses (1) a blocked-by link that is the item itself or no item here.
item_blockers() {
  local b
  for b in ${1//,/ }; do
    [ "$b" != "$2" ] || die "$2 cannot be blocked by itself; nothing changed" 1
    [ -f "$item_dir/$b.md" ] || die "the blocked-by link $b is not an item of $item_slug, so $2 stays out of Todo; nothing changed" 1
  done
}

item_agree() {
  local id="" draft="" approved="" blocked="" item_path text rc stage rank spec_fp today h=0123456789abcdef
  [ $# -ge 1 ] || die "$ITEM_USAGE" 64
  id=$1
  shift
  item_id_ok "$id" || die "$ITEM_USAGE" 64
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) [ $# -ge 2 ] && [ -z "$draft" ] && [ -n "$2" ] || die "$ITEM_USAGE" 64; draft=$2; shift 2 ;;
      --approved) [ $# -ge 2 ] && [ -z "$approved" ] || die "$ITEM_USAGE" 64; approved=$2; shift 2 ;;
      --blocked-by)
        if [ $# -lt 2 ] || ! item_id_ok "$2"; then die "$ITEM_USAGE" 64; fi
        case ", $blocked," in *", $2,"*) ;; *) blocked=${blocked:+$blocked, }$2 ;; esac
        shift 2 ;;
      *) die "$ITEM_USAGE" 64 ;;
    esac
  done
  [ -n "$draft" ] || die "$ITEM_USAGE" 64
  case "$approved" in [$h][$h][$h][$h][$h][$h][$h][$h][$h][$h][$h][$h]) ;; *) die "$ITEM_USAGE" 64 ;; esac
  item_here
  item_file "$id"
  # The draft checked as mentat spec check checks it, which prints the publishable text; its
  # refusal is this command's, with its exit.
  text=$(spec_check "$draft" "$approved")
  rc=$?
  [ "$rc" = 0 ] || exit "$rc"
  item_lock
  stage=$(item_field "$item_path" Stage) rank=$(item_field "$item_path" Rank)
  [ "$stage" != Done ] || die "$id is Done; nothing agreed" 1
  item_blockers "$blocked" "$id"
  if [ "$stage" = Inbox ] || [ "$stage" = Backlog ]; then stage=Todo rank=$(item_next_rank); fi
  today=$(date -u +%Y-%m-%d)
  spec_fp=$(request_fingerprint "$text")
  item_new_tmp
  item_set "$item_path" Stage "$stage" Rank "$rank" "Blocked by" "$blocked" |
    ITEM_SPEC=$text ITEM_RECORDS="Spec fingerprint: $spec_fp, agreed $today; waits"$'\n'"Approved fingerprint: $approved" awk '
      $0 == "## Spec" { exit }
      $0 == "## Agent records" { print; print ""; print ENVIRON["ITEM_RECORDS"]; r = 1; next }
      r && /^## / { r = 0 }
      r && (index($0, "Spec fingerprint: ") == 1 || index($0, "Approved fingerprint: ") == 1) { next }
      { print }
      END { print "## Spec"; print ""; print ENVIRON["ITEM_SPEC"] }' >"$item_tmp" || die "could not write in $item_dir; nothing agreed" 2
  # The spec and records read back from the file to be written, before it replaces the item: the
  # spec's fingerprint, and both records, must be the approved one.
  spec_fp=$(request_fingerprint "$(item_spec "$item_tmp")")
  [ "$spec_fp" = "$approved" ] && [ "$(item_record "$item_tmp" "Spec fingerprint")" = "$approved" ] &&
    [ "$(item_record "$item_tmp" "Approved fingerprint")" = "$approved" ] ||
    die "the spec read back has fingerprint $spec_fp, not the approved $approved; nothing agreed" 2
  item_commit "$item_path"
  printf '%s agreed: spec fingerprint %s, approved %s, %s%s\n' "$id" "$spec_fp" "$approved" "$stage" "${rank:+, rank $rank}"
}
# item_next_rank: one more than the highest rank of an item in Todo.
item_next_rank() {
  local f r max=0
  for f in "$item_dir"/L*.md; do
    [ -f "$f" ] && [ "$(item_field "$f" Stage)" = Todo ] || continue
    r=$(item_field "$f" Rank)
    case "$r" in '' | *[!0-9]*) continue ;; esac
    [ "$r" -le "$max" ] || max=$r
  done
  echo $((max + 1))
}

item_sync() {
  local f id prs link n state open merged closed pending="" failed=0 v item_path
  item_here
  [ -d "$item_dir" ] || return 0
  for f in "$item_dir"/L*.md; do
    [ -f "$f" ] || continue
    id=${f##*/}; id=${id%.md}
    item_id_ok "$id" && [ "$(item_field "$f" Stage)" != Done ] || continue
    prs=$(item_field "$f" "Pull requests")
    [ -n "$prs" ] || continue
    v=$(item_version "$f") open="" merged="" closed=""
    # Each link is "#N", which delivers the item, or "#N part", one part of it.
    while IFS= read -r link; do
      [ -n "$link" ] || continue
      n=${link%% *}; n=${n#\#}
      if ! state=$(gh_call pr view "$n" --repo "$item_slug" --json state --jq .state) ||
        { [ "$state" != OPEN ] && [ "$state" != MERGED ] && [ "$state" != CLOSED ]; }; then
        printf '%s: could not read #%s\n' "$id" "$n"
        failed=1 open=unread
        continue
      fi
      case "$state:$link" in
        OPEN:*) [ "$open" = unread ] || open="$open #$n" ;;
        *" part") ;;
        MERGED:*) merged="$merged,#$n" ;;
        CLOSED:*) closed="$closed #$n" ;;
      esac
    done <<<"${prs//, /$'\n'}"
    if [ -z "$open" ] && [ -n "$merged" ]; then pending="$pending $id=$v:${merged#,}"
    elif [ -n "$closed" ] && [ "$open" != unread ]; then printf '%s: open (%s closed without merging)\n' "$id" "${closed# }"
    fi
  done
  [ -n "$pending" ] || return "$failed"
  # Written under the lock only while each item is still as read.
  item_lock
  for link in $pending; do
    id=${link%%=*} v=${link#*=} merged=${link#*:}
    v=${v%%:*} item_path=$item_dir/$id.md
    if [ "$(item_version "$item_path")" != "$v" ]; then
      printf '%s changed while its pull requests were read: run mentat item sync again\n' "$id"
      failed=1
      continue
    fi
    item_new_tmp
    item_set "$item_path" Stage Done Rank "" >"$item_tmp" || die "could not write in $item_dir" 2
    item_commit "$item_path"
    printf '%s: done (%s merged)\n' "$id" "${merged//,/, }"
  done
  return "$failed"
}

# item_pr_spec <owner/repo> <pull request>: for lib/review.sh's local_spec_resolve, sets
# item_spec_id, item_spec_text and item_spec_fp from the one item of that repository whose pull
# requests name it, when its spec's fingerprint is the one its records say was approved and
# agreed; 1 with item_why when no item or more than one links it, it holds no spec or no
# recorded approval, or the spec differs from it. Prints nothing; dies when the local backlog
# folder or the settings file cannot be read.
# shellcheck disable=SC2034 # item_spec_text, item_spec_fp and item_why are read by local_spec_resolve, private_real is set by private_dir
item_pr_spec() {
  local item_dir item_slug private_folder private_real f ids="" n=0 approved agreed
  item_spec_id="" item_spec_text="" item_spec_fp="" item_why=""
  item_repo "$1"
  for f in "$item_dir"/L*.md; do
    if [ ! -f "$f" ] || ! item_links_pr "$f" "$2"; then continue; fi
    item_spec_id=${f##*/}; item_spec_id=${item_spec_id%.md}
    ids="$ids, $item_spec_id" n=$((n + 1))
  done
  case "$n" in
    0) item_why="no item in the local backlog of $1 links #$2"; return 1 ;;
    1) ;;
    *) item_why="more than one item in the local backlog of $1 links #$2 (${ids#, })"; return 1 ;;
  esac
  f=$item_dir/$item_spec_id.md
  item_spec_text=$(item_spec "$f")
  case "$item_spec_text" in *[![:space:]]*) ;; *) item_why="$item_spec_id, which links #$2, holds no spec"; return 1 ;; esac
  item_spec_fp=$(request_fingerprint "$item_spec_text")
  approved=$(item_record "$f" "Approved fingerprint") agreed=$(item_record "$f" "Spec fingerprint")
  [ -n "$approved" ] && [ -n "$agreed" ] || { item_why="$item_spec_id, which links #$2, records no agreed and approved fingerprint"; return 1; }
  if [ "$item_spec_fp" != "$approved" ] || [ "$item_spec_fp" != "$agreed" ]; then
    item_why="the spec of $item_spec_id, which links #$2, has fingerprint $item_spec_fp, not the approved $approved: it changed after the approval"
    return 1
  fi
}
