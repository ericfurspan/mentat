# shellcheck shell=bash
# shellcheck disable=SC2034 # cf_folder, cf_why, cf_entry and cf_label are for its callers.
# The one reader of the checkouts folder, MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json,
# for mentat-git (lib/mentat-git/core.sh's mg_checkouts, which refuses on it) and mentat check
# (lib/check.sh's c_checkouts_folder, which warns on it), so the two never disagree about it
# (docs/adr/0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md). The key is read
# with lib/public-text-match.sh's mentat_config_value, which both have loaded.

# cf_read <account home>: sets cf_folder to the one folder that MENTAT_CHECKOUTS_FOLDER in
# <home>/.config/mentat/config.json names; cf_label names what was read, as the user writes it.
# Returns 2, with cf_why "is not set", when there is no settings file, it does not set the key
# or sets it to an empty string; 1, with cf_why saying why after cf_label, when the settings
# file cannot be read (cf_label then names that file, or the key when its value is no string),
# or the key's value is not a plain absolute path (that value then in cf_entry). A trailing
# slash is dropped.
cf_folder="" cf_why="" cf_entry="" cf_label=""
cf_read() {
  local rc=0
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  cf_folder="" cf_why="" cf_entry="" cf_label='MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json'
  mentat_config_value "$1" MENTAT_CHECKOUTS_FOLDER string || rc=$?
  # shellcheck disable=SC2154 # mc_value, mc_subject and mc_why are set by mentat_config_value.
  case "$rc" in
    0) [ -n "$mc_value" ] || { cf_why="is not set"; return 2; } ;;
    2) cf_label=$mc_subject cf_why=$mc_why; return 1 ;;
    *) cf_why="is not set"; return 2 ;;
  esac
  cf_entry_ok "$mc_value" || { cf_why="is not a plain absolute path"; return 1; }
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
