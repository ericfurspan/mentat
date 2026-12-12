# shellcheck shell=bash
# shellcheck disable=SC2034 # cf_folder, cf_why, cf_entry, cf_label and cf_from are for its callers.
# The one reader of the checkouts folder, MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json,
# else ~/.config/mentat/checkouts-folder, for mentat-git (lib/mentat-git.sh's mg_checkouts, which
# refuses on it) and mentat check (lib/check.sh's c_checkouts_folder, which warns on it), so the
# two never disagree about it
# (docs/adr/0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md). The key is read
# with lib/public-text-match.sh's mentat_config_value, which both have loaded.

# cf_read <account home>: sets cf_folder to the one folder that MENTAT_CHECKOUTS_FOLDER in
# <home>/.config/mentat/config.json names (cf_from key) or, when that file does not set it or
# sets it to an empty string, <home>/.config/mentat/checkouts-folder (cf_from file); cf_label
# names the one read, as the user writes it. Returns 2, with cf_why starting "is missing", when
# neither is there; 1, with cf_why saying why after cf_label, when the settings file cannot be read
# (cf_label then names that file, or the key when its value is no string: such a file may set
# the key, so it refuses whatever the old file names), or the entry, the key's value or a line of
# the old file, is not a plain absolute path (that entry then in cf_entry). For the old file:
# Blank lines and lines starting with # are skipped; and it is refused as cf_read_file says.
# A trailing slash is dropped.
cf_folder="" cf_why="" cf_entry="" cf_label="" cf_from=""
cf_read() {
  local rc=0
  cf_folder="" cf_why="" cf_entry="" cf_label="" cf_from=key
  mentat_config_value "$1" MENTAT_CHECKOUTS_FOLDER string || rc=$?
  # shellcheck disable=SC2154 # mc_value, mc_subject and mc_why are set by mentat_config_value.
  case "$rc" in
    0)
      if [ -n "$mc_value" ]; then
        # shellcheck disable=SC2088 # The path as the user writes it, for messages.
        cf_label='MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json'
        cf_entry_ok "$mc_value" || { cf_why="is not a plain absolute path"; return 1; }
        return 0
      fi ;;
    2) cf_label=$mc_subject cf_why=$mc_why; return 1 ;;
  esac
  cf_from=file rc=0
  cf_read_file "$1" || rc=$?
  [ "$rc" != 2 ] || cf_why="is missing and MENTAT_CHECKOUTS_FOLDER is not set in ~/.config/mentat/config.json"
  return "$rc"
}

# cf_entry_ok <entry>: sets cf_folder to the entry, any trailing slash dropped, when it is a
# plain absolute path; else returns 1 with the entry in cf_entry.
cf_entry_ok() {
  local entry=$1
  while :; do case "$entry" in ?*/) entry=${entry%/} ;; *) break ;; esac; done
  case "$entry" in
    / | [!/]* | *//* | */./* | */../* | */. | */..) cf_entry=$entry; return 1 ;;
  esac
  cf_folder=$entry
}

# cf_read_file <account home>: cf_read for <home>/.config/mentat/checkouts-folder alone, which
# mentat check also reads beside the key to compare. Returns 2, with cf_why "is missing", when
# there is no such file; 1, with cf_why saying why after the file's name, when it is a symlink, in
# a folder that resolves anywhere but the account home's own .config/mentat (both sides resolved,
# so a link at ~/.config or ~/.config/mentat is refused, a home reached through one is not),
# unreadable, holds a NUL, no entry, more than one, or an entry that is not a plain absolute path
# (that entry then in cf_entry).
cf_read_file() {
  local file=$1/.config/mentat/checkouts-folder size entry count=0 cr=$'\r' home dir
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  cf_folder="" cf_why="" cf_entry="" cf_label='~/.config/mentat/checkouts-folder'
  if ! { [ -e "$file" ] || [ -L "$file" ]; }; then cf_why="is missing"; return 2; fi
  if [ -L "$file" ]; then cf_why="is a symlink"; return 1; fi
  if ! { home=$(cf_resolve "$1") && dir=$(cf_resolve "$1/.config/mentat") && [ "$dir" = "${home%/}/.config/mentat" ]; }; then
    cf_why="is not in the account home's own .config/mentat folder: a symlink is on its path or it cannot be entered"
    return 1
  fi
  if ! { [ -f "$file" ] && [ -r "$file" ]; }; then cf_why="is unreadable"; return 1; fi
  if ! size=$(wc -c <"$file") || [ "$(LC_ALL=C tr -d '\000' <"$file" | wc -c)" != "$size" ]; then
    cf_why="is unreadable or holds a NUL byte"
    return 1
  fi
  # Read from the file itself: a here-string would pass through a temporary file.
  while IFS= read -r entry || [ -n "$entry" ]; do
    entry=${entry%"$cr"}
    case "$entry" in '' | '#'*) continue ;; esac
    cf_entry_ok "$entry" || { cf_folder="" cf_why="holds an entry that is not a plain absolute path"; return 1; }
    count=$((count + 1))
    if [ "$count" != 1 ]; then cf_folder="" cf_why="names more than one folder, and it takes one"; return 1; fi
  done <"$file"
  if [ "$count" = 0 ]; then cf_why="names no folder"; return 1; fi
  return 0
}

# cf_folder_path <folder>: whether mentat-git can find checkouts in the folder cf_read gave,
# whose children it compares with physical paths: 0 when it is a folder whose path has no
# symlink; 1, with cf_why, when it has one on its path; 2, with cf_why, when it is no folder
# (no path is under it, so mentat-git refuses every one there anyway).
cf_folder_path() {
  local p
  if ! p=$(cf_resolve "$1"); then cf_why="the folder it names is not a folder"; return 2; fi
  [ "$p" != "$1" ] || return 0
  cf_why="the folder it names has a symlink on its path"
  return 1
}

# cf_resolve <absolute path>: prints the physical folder the path names; returns 1 when it
# cannot be entered.
cf_resolve() {
  (unset CDPATH; cd -P -- "$1" 2>/dev/null && pwd -P)
}
