# shellcheck shell=bash
# shellcheck disable=SC2034 # cf_folder, cf_why and cf_entry are for its callers.
# The one reader of ~/.config/mentat/checkouts-folder, for mentat-git (lib/mentat-git.sh's
# mg_checkouts, which refuses on it) and mentat check (lib/check.sh's c_checkouts_folder, which
# warns on it), so the two never disagree about a file
# (docs/adr/0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md).

# cf_read <account home>: sets cf_folder to the one folder that <home>/.config/mentat/checkouts-folder
# names. Returns 2, with cf_why "is missing", when there is no such file; 1, with cf_why saying
# why after the file's name, when it is a symlink, in a folder that resolves anywhere but the
# account home's own .config/mentat (both sides resolved, so a link at ~/.config or
# ~/.config/mentat is refused, a home reached through one is not), unreadable, holds a NUL, no
# entry, more than one, or an entry that is not a plain absolute path (that entry then in
# cf_entry). Blank lines and lines starting with # are skipped; a trailing slash is dropped.
cf_folder="" cf_why="" cf_entry=""
cf_read() {
  local file=$1/.config/mentat/checkouts-folder size entry count=0 cr=$'\r' home dir
  cf_folder="" cf_why="" cf_entry=""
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
    while :; do case "$entry" in ?*/) entry=${entry%/} ;; *) break ;; esac; done
    case "$entry" in
      / | [!/]* | *//* | */./* | */../* | */. | */..)
        cf_why="holds an entry that is not a plain absolute path" cf_entry=$entry
        return 1 ;;
    esac
    count=$((count + 1))
    if [ "$count" != 1 ]; then cf_why="names more than one folder, and it takes one"; return 1; fi
    cf_folder=$entry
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
