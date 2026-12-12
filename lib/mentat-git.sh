# shellcheck shell=bash
# mentat-git's code, sourced by bin/mentat-git after it has cleared the caller's
# environment and fixed PATH. Unlike Mentat's hooks, this is a boundary a sandbox crosses
# (docs/adr/0018-mentat-git-is-a-boundary-a-sandbox-crosses.md): nothing the caller
# controls (its environment, arguments, standard input, a worktree's files) may run code,
# read files or redirect git outside the worktree it names.
#
# mentat_git <account home> <subcommand> [arguments]: the account home is the user's own,
# from the account database, never $HOME. Subcommands:
#   commit <worktree> --tree <id> --base <commit>  Commits a tree the agent staged inside its
#     sandbox first with bin/mentat-stage, on <commit>, where the worktree's branch must point, with the message
#     read from standard input. It takes the tree as data, never reading the worktree's
#     files: the tree's objects come as a pack in <worktree>/.mentat-stage/stage.pack, which
#     it copies (100 MiB at most) and checks as a git server checks a push (index-pack
#     --strict in a quarantine), refusing a submodule; Mentat's pre-commit hook scans the
#     tree. Then it moves the pack into the repository's objects, makes the commit
#     (commit-tree), moves the branch only from <commit> (update-ref) and writes the
#     worktree's index from the commit. No lock is taken, and it removes nothing in the
#     worktree (docs/adr/0022-mentat-git-commit-takes-a-staged-tree.md). 0 committed, or
#     nothing to commit (the tree is <commit>'s, and the index is written from it); 1 refused
#     or failed (nothing committed, the branch and index as they were, and once the pack is
#     moved at most it and a commit left unreachable; or, as it says, committed with the
#     index left as it was); 64 usage.
#   worktree <branch> [--agent <name>] [--resume]  Makes <repository>/.claude/worktrees/<name>, <name> the branch with
#     each / made -, on a new branch with no upstream from origin's default branch as last
#     fetched, or with --resume on the branch when it is a local branch checked out nowhere,
#     through
#     Mentat's own git hooks; <repository> is the checkout (a direct child of the folder
#     ~/.config/mentat/checkouts-folder names) that is the current folder or holds it, found by path alone. A committed symlink is checked out as
#     a plain file holding its target, the worktree's own config keeping core.symlinks false
#     (with extensions.worktreeConfig set in the repository's config). With --agent, the worktree's own
#     record in the git directory names the agent and the branch it was made for, which
#     push requires, and a new branch it makes gets that agent as its owner, in
#     <git directory>/mentat-owners/<branch>, for the branch's life: --resume on a branch
#     with an owner refuses any other agent (taking it over is the maintainer's step), while a
#     branch with no owner record (made before owners were recorded, or by mentat worktree
#     branch) resumes for any agent, as before. An owner record left by a branch plain git
#     deleted is stale: making the branch replaces it, or with no --agent removes it. Prints
#     the worktree's path: 0 made; 3 the branch exists with no --resume, or another command
#     made it meanwhile, which is the lock (nothing made); 1 refused or failed (nothing made:
#     no folder, record or new branch, an existing branch as it was), also on an interrupt;
#     64 usage.
#   fetch --agent <name>  Fetches the branches of origin's github.com repository over HTTPS
#     into refs/remotes/origin/, pruning those of branches it no longer has, and records origin's default branch as origin/HEAD, with no
#     tags, submodules or automatic maintenance, in the checkout worktree finds. Its only
#     credential is the read-only token in the Keychain
#     item of service mentat-read-github and account <name>, which its own credential helper
#     gives to https github.com alone; with no such item it fetches without one. 0 fetched;
#     1 refused or failed (a line names the item when github.com wants a credential); 4 refused
#     by ~/.config/mentat/checkouts-folder (the current folder is in no checkout in its
#     folder, or the file has no usable entry),
#     so a lead tells that refusal from a failed fetch; 64 usage.
#   merge <worktree> --agent <name> --head <commit>  Merges origin's default branch as last
#     fetched into the branch of <worktree>, an agent worktree checked as commit checks it
#     whose own record names <name> and that branch, from git objects alone (merge-tree and
#     commit-tree, git's work tree an empty folder of its own), with a merge commit made as
#     commit makes one, its message git merge's own, after Mentat's pre-commit hook scans it.
#     The branch moves only from <commit>, and the worktree's index is written from the merge;
#     its files are never read or written, so it prints the command that brings them up
#     inside the sandbox. 0 merged, or nothing to merge (origin's default branch is in
#     <commit>); 3 the merge conflicts, its paths named (nothing changed); 1 refused or failed
#     (nothing changed, or as it says); 64 usage.
#   combine --agent <name> <base> [<head>...]  Makes <repository>/.claude/worktrees/combined-<random>,
#     <repository> found as worktree finds it, detached at the combined commit the combined test
#     runs on: <base>, a commit origin's default branch as last fetched contains, with each
#     head (a full commit id the repository has) merged in order, made from git objects alone
#     as mentat worktree merge makes it, its symlinks checked out as worktree checks them out;
#     its own record names the agent and the commit. A head that conflicts is left out, as
#     mentat worktree merge leaves it out. No branch moves. Prints "base <commit>", for each
#     head "merged <head>" or "left out <head>: conflicts with the base alone in <paths>" or
#     "...: conflicts only with heads before it in <paths>", then "combined <commit>" and
#     "worktree <path>": 0 made; 1 refused or failed (nothing made but, at most, objects
#     unreachable), also on an interrupt; 64 usage.
#   remove <worktree> --agent <name>  Removes <worktree>, checked as commit checks it, whose own
#     record names <name> and the branch it is on, or, for combine's, the commit it is still
#     detached at, never forcing: one a host has locked (git worktree lock) or whose git status
#     lists anything but its .mentat-stage folder is kept. One rename moves its folder from the
#     worktrees folder, entered as worktree enters it, into a folder of the run's own in the git
#     directory. There, before git reads it, a walk that follows no symlink refuses a
#     .gitignore, .gitattributes or .gitmodules that is not a regular file of its own or a .git
#     below its root, in any spelling the volume matches, and files in a submodule's folder;
#     then its status is read, every untracked file shown, and its files removed with its
#     record; a folder swapped or linked meanwhile, or a dirty one, is moved back (or, when
#     something took its name, left there and named). Its branch and the branch's owner stay.
#     0 removed; 1 refused or failed (nothing removed, or as it says); 64 usage.
#   cleanup <N> <branch> --agent <name>  What mentat worktree cleanup does, in the repository
#     worktree finds: reads pull request N of origin's github.com repository once, through
#     Mentat's GitHub transport with the read-only token fetch uses (and none to write), and
#     only when it is merged with head branch <branch> and, when the local branch exists, its
#     commit as head, removes the worktree on the branch as remove does (but kept for ignored
#     files too), then deletes the local branch from that commit, and its owner file; never the
#     remote branch. It refuses origin's default branch, main and master, a branch another
#     agent owns, and a worktree remove refuses or that is the main checkout. 0 done or nothing
#     to remove; 1 refused or failed (nothing changed, or as it says); 2 the pull request could
#     not be read (nothing changed); 64 usage.
#   push <worktree> --agent <name> --head <commit> [--dry-run]  Pushes the branch of <worktree>,
#     an agent worktree checked as commit checks it whose own record names <name> and that branch
#     (worktree --agent), a branch whose owner record names no other agent, only while it is at
#     <commit>, which is the commit pushed, to origin's github.com repository over HTTPS, fast-forward only,
#     never origin's default branch as github.com reports it, when github.com, read with the
#     publisher token, reports that token can push to that repository (.permissions.push of
#     GET repos/<owner>/<name>), so a clone of another's repository is refused.
#     ~/.config/mentat/private-words in the account's own home is read first, and missing refuses. The
#     branch name and outgoing commit messages pass the strict public-text check, and the push
#     Mentat's pre-push hook. The token is the publisher token of mentat publish, in the
#     Keychain item of service mentat-publish-github, which a helper reads at each request and
#     gives git through its pipe. A push whose outgoing commits change a file under
#     .github/workflows is refused when the token lacks the workflow scope: read through the
#     transport (X-OAuth-Scopes) when github.com names its scopes, else told from github.com's
#     refusal of the push. --dry-run makes the same reads and checks, running the
#     pre-push hook as the push would, and sends nothing. 0 pushed; 1 refused or failed; 64 usage.
#   pr create <branch> --agent <name> --title <title> [--draft] [--empty-body] [--dry-run]
#     From inside the repository worktree finds, so after the branch's worktree is removed too,
#     opens a pull request (a draft with --draft) with the push permission check and token push
#     uses, from <branch>, a local branch whose owner record names no other agent (none passes),
#     as head and origin's default branch as github.com reports it as base, unless an
#     open pull request already has that head repository and branch. The body is standard
#     input alone, at most 65536 bytes; a blank one is sent, empty, only with --empty-body.
#     The title (one line, at most 256 bytes) and body pass the strict public-text check. Its
#     requests go through Mentat's GitHub transport (lib/github.sh) with the same helper as
#     both its tokens and the account's own home for the transport's write checks, so curl
#     runs with its default config off (-q) and the token on its standard input. 0 opened; 1
#     refused or failed; 64 usage.
#   pr edit <N> --agent <name> [--title <title>] [--body], pr ready|close|comment <N> --agent
#     <name>, pr reply <N> <comment id> --agent <name>  From inside the repository worktree
#     finds, with the push permission check, token and transport pr create uses: edits pull request
#     N's title, its body from standard input with --body, or both; marks it ready (when a
#     draft) and requests the review of the repository's owner unless an organization owns it, the owner wrote it or
#     their latest submitted review approved its head (a failed read of the reviews requests
#     it); closes it, never merging; or posts a comment on it, or a reply in the review thread
#     of comment <comment id>, from standard input. Each first reads N once and refuses unless
#     it is open, its head a branch of the repository itself, not origin's default branch, main
#     or master, whose owner record names no other agent. A title passes pr create's checks; a
#     body, comment or reply is at most 65536 bytes and not blank, and each passes the strict
#     public-text check, and a comment or reply the transport's reserved-heading refusal. No
#     form merges, enables auto-merge or uses admin rights. 0 done; 1 refused or failed; 64 usage.
#   ci <N> --agent <name> [--rerun <job id>] [--require-ci], build-record <N> --agent <name>
#     --head <commit> <name>..., wait-merge <N>... --agent <name>  From inside the repository
#     worktree finds, checked as cleanup checks it, run mentat ci, mentat build-record and
#     mentat wait-merge (lib/shared.sh, lib/build-record.sh, lib/wait-merge.sh), with their
#     output and exits, on its pull requests, through Mentat's GitHub transport alone with the
#     agent's read-only token cleanup reads with. The rerun and the build record each write once,
#     with the publisher token pr create uses and the private word list read first, after reading N once as
#     pr comment does (open, its head a branch of the repository, not the default, that no other
#     agent owns); the record passes the transport's strict public-text check. A refusal of the
#     rerun exits 10, as mentat ci's do. The wait ends with exit 3 after mg_wait_max seconds with
#     every pull request still open. 1 refused or failed, else as those commands; 64 usage.
#   pr view|issue view <N or URL> --agent <name> --json <fields>  From inside the repository
#     worktree finds, before any worktree exists too, prints the fields of the repository's own
#     pull request or issue (a number, or its github.com URL in any case) as mentat pr view and
#     issue view print them, read with the read-only token. 0 printed; 1 refused or failed (another
#     repository's URL is refused); 64 usage.
#   pr diff <N or URL> --agent <name>  As pr view, prints the pull request's diff as mentat pr diff
#     does.
#   status <N> --agent <name> [--request]  As pr view, runs mentat status (lib/status.sh) on pull
#     request N with its output and exits, reading the account that posts (api user) with the
#     publisher token in the Keychain item of service mentat-publish-github, which writes nothing
#     here, and all else with the read-only token; the outside reviewers from .claude/settings.json
#     on the default branch as github.com has it now, read with that token (off when it has no
#     such file, unknown when a read fails), with no fetch. With --request, the spec comes on standard input
#     alone (65536 bytes at most, not blank, no NUL byte), read as mentat status --request reads
#     its file; mentat-git reads no file the caller names. It reads the settings file as review
#     does, and refuses on a fault in it.
#   review <N> --agent <name> [--request] [--require-ci]  As pr comment checks and ties N, runs
#     mentat review's local Claude review (lib/review.sh) with its output and exits, the exit-8
#     rule and the review budget included, reading and posting through the transport with the
#     tokens build-record uses and the outside reviewers as status reads them; the spec as
#     status --request takes it. Its own replacements for the caller's git and environment: the
#     head and base fetched over https with the read-only token, as fetch takes it, into refs
#     of the run's own; a checkout of the head with no symlink (read-tree and checkout-index,
#     core.symlinks false), with a git directory of its own whose HEAD is the head and that
#     leaves no worktree record, all in the run's temporary folder (mg_tmp, in the account's
#     home); the reviewer's runs recorded in <git directory>/mentat-git-cache; and Claude,
#     read-only and offline as mentat review runs it, started with no environment but the fixed
#     PATH, the account's own home (for its sign-in) and user name, and a temporary folder in
#     the run's. Its model, time limit and claude program come from the account's
#     ~/.config/mentat/config.json alone (mg_reviewer_settings), read before anything
#     else is read, never from the caller's environment or the repository's files.
#   review --outside <N> --agent <name> [--request] [--require-ci]  As review, with the same
#     fetch, checkout, folders, cache and checks, runs mentat review --outside's outside review
#     (the reviewers module beside this code, plugins/mentat-reviewers, never another copy)
#     with its output and exits, the exit-8 rule and each reviewer's row included, on the
#     reviewers listed in .claude/settings.json on the default branch as status reads them.
#     Each reviewer's tool starts as Claude does there, with no environment but the fixed PATH,
#     the account's own home and user name and a temporary folder in the run's; its
#     settings (the time limit and those the module names) come from the same file alone.
#   second-opinion [--first] --lead <name> --agent <name>  As pr view, before any worktree exists too, runs
#     mentat second-opinion's second opinions (the reviewers module beside this code) with its
#     output and exits on the idea on standard input alone (65536 bytes at most, not blank, no NUL
#     byte), never a file the caller names; the lead, claude or a reviewer the module ships, is
#     left out. It reads with the read-only token alone, the reviewers as status reads them, and
#     judges origin's default branch as github.com has it now, fetched as review fetches, in a
#     checkout as review's, never the caller's checkout; each tool, Claude's included, starts as
#     review --outside starts them, with the same settings file. The replies are on standard
#     output alone: it writes no file for the caller and posts nothing. --first runs mentat
#     second-opinion --first's one-at-a-time mode.

mg_message_max=65536
mg_root=$(unset CDPATH; cd -P "${BASH_SOURCE[0]%/*}/.." && pwd -P) || return 1
mg_hooks=$mg_root/git-hooks/hooks
# The strict public-text matcher publish runs, given the account's own home, and Mentat's
# GitHub transport, which the GitHub writes go through with its token.
# shellcheck source=lib/public-text-match.sh
. "$mg_root/lib/public-text-match.sh" || return 1
# shellcheck source=lib/github.sh
. "$mg_root/lib/github.sh" || return 1
# The reader of ~/.config/mentat/checkouts-folder, shared with mentat check.
# shellcheck source=lib/checkouts-folder.sh
. "$mg_root/lib/checkouts-folder.sh" || return 1
# Mentat's own ci, build-record and wait-merge, which those steps run through the transport.
# shellcheck source=lib/shared.sh
. "$mg_root/lib/shared.sh" || return 1
# shellcheck source=lib/build-record.sh
. "$mg_root/lib/build-record.sh" || return 1
# shellcheck source=lib/wait-merge.sh
. "$mg_root/lib/wait-merge.sh" || return 1
# shellcheck source=lib/status.sh
. "$mg_root/lib/status.sh" || return 1
# shellcheck source=lib/review.sh
. "$mg_root/lib/review.sh" || return 1
mg_keychain_service=mentat-read-github
# The file in a worktree's own record folder that names the agent it was made for.
mg_agent_file=mentat-agent
mg_usage="usage: mentat-git commit <worktree> --tree <id> --base <commit> (the message on standard input, the tree's objects staged in <worktree>/.mentat-stage/stage.pack by mentat-stage, which prints the --tree and --base arguments), or mentat-git worktree <branch> [--agent <name>] [--resume] (from inside the repository), or mentat-git fetch --agent <name> (from inside the repository), or mentat-git merge <worktree> --agent <name> --head <commit>, or mentat-git combine --agent <name> <base> [<head>...] (from inside the repository), or mentat-git remove <worktree> --agent <name>, or mentat-git cleanup <pull request number> <branch> --agent <name> (from inside the repository), or mentat-git push <worktree> --agent <name> --head <commit> [--dry-run], or mentat-git pr create <branch> --agent <name> --title <title> [--draft] [--empty-body] [--dry-run] (from inside the repository, the body on standard input), or mentat-git pr edit <number> --agent <name> [--title <title>] [--body] (from inside the repository, the body on standard input), or mentat-git pr ready|close|comment <number> --agent <name> (from inside the repository, a comment on standard input), or mentat-git pr reply <number> <comment id> --agent <name> (from inside the repository, the reply on standard input), or mentat-git ci <number> --agent <name> [--rerun <job id>] [--require-ci] (from inside the repository), or mentat-git build-record <number> --agent <name> --head <commit> <name>... (from inside the repository), or mentat-git wait-merge <number>... --agent <name> (from inside the repository), or mentat-git pr view|issue view <number or URL> --agent <name> --json <fields> (from inside the repository), or mentat-git pr diff <number or URL> --agent <name> (from inside the repository), or mentat-git status <number> --agent <name> [--request] (from inside the repository, the spec on standard input with --request), or mentat-git review [--outside] <number> --agent <name> [--request] [--require-ci] (from inside the repository, the spec on standard input with --request), or mentat-git second-opinion [--first] --lead <name> --agent <name> (from inside the repository, the idea on standard input); no form merges"

# A run's own folders. mg_tmp, its temporary folder, is in the account's own home, never in the
# checkout or its git directory, which a sandbox that made the checkout can write: there are the
# token helpers git and curl run, the texts checked before they are sent, git's home and its
# copy of the repository's settings (mg_env). mg_wtmp, made only for a worktree being made, is
# in the git directory, as the worktree's folder must be renamed from there into the checkout
# (mg_hold). mg_acct_home is the account's own home, which mentat_git sets.
mg_tmp="" mg_wtmp="" mg_acct_home=""
# The folder of the runs' temporary folders, in the account home's own .config/mentat, which
# mentat-git trusts as it trusts the settings files there: no sandbox may write it.
mg_runs=mentat-git-runs
# The largest staged pack commit takes, in bytes: 100 MiB, GitHub's own limit on one file.
mg_pack_max=104857600
# The folder in a worktree the agent stages into, and the pack there.
mg_stage=.mentat-stage mg_stage_pack=stage.pack
# What a worktree run has made so far, which mg_cleanup removes unless it succeeded. git
# makes the worktree at mg_new_tmpwt, inside the run's folder in the git directory; one rename
# then moves mg_new_src (that folder, or the .claude or worktrees folder above it there) into
# the main checkout. Until then nothing is made where a sandbox can write; once the rename
# has started (mg_new_moving) and mg_new_src is gone from the temporary folder, the worktree
# is in place and nothing is removed (git removes its own folder when it fails, so a source
# gone before the rename means nothing). Also: its record (mg_new_id), a branch it made at
# mg_new_oid (mg_new_ref), and whether the git directory had no worktrees folder before
# (mg_new_records).
mg_new_src="" mg_new_tmpwt="" mg_new_id="" mg_new_ref="" mg_new_oid="" mg_new_records="" mg_new_moving=""
# mg_record_of <folder in the git directory>: sets mg_new_id to the worktree record that
# names that folder, as git writes it there (absolute, or relative from the record), by the
# text alone: other records name folders a sandbox can swap, so no path is followed. Empty
# when there is none.
mg_record_of() {
  local rec line
  mg_new_id=""
  for rec in "$mg_common/worktrees/"*/gitdir; do
    [ -f "$rec" ] || continue
    line=$(mg_first_line "$rec") || continue
    [ "$line" = "$1/.git" ] || [ "$line" = "../../${1#"$mg_common"/}/.git" ] || continue
    mg_new_id=${rec%/gitdir}
    mg_new_id=${mg_new_id##*/}
    return 0
  done
}
# mg_unmake: for a worktree run whose worktree is not in place, removes its record and a
# branch it made while that branch is still where it made it, all inside the git directory
# (mg_cleanup then removes the temporary folder with the worktree in it). Never prunes other
# records, and never removes anything in the main checkout.
mg_unmake() {
  if [ -n "$mg_new_src" ] && { [ -z "$mg_new_moving" ] || [ -e "$mg_new_src" ] || [ -L "$mg_new_src" ]; }; then
    [ -n "$mg_new_id" ] || mg_record_of "$mg_new_tmpwt"
    [ -z "$mg_new_id" ] || rm -rf -- "$mg_common/worktrees/$mg_new_id"
    [ -z "$mg_new_records" ] || rmdir -- "$mg_common/worktrees" 2>/dev/null
    # Only with the commit it was made at: an empty old value would delete it unchecked.
    if [ -n "$mg_new_ref" ] && [ -n "$mg_new_oid" ]; then
      if mg_git update-ref -d "$mg_new_ref" "$mg_new_oid" 2>/dev/null; then
        mg_unown "${mg_new_ref#refs/heads/}"
      else
        ! mg_git rev-parse -q --verify "$mg_new_ref" >/dev/null 2>&1 ||
          printf 'mentat-git: could not delete the branch %s it made\n' "${mg_new_ref#refs/heads/}" >&2
      fi
    fi
  fi
  mg_new_src="" mg_new_tmpwt="" mg_new_id="" mg_new_ref="" mg_new_oid="" mg_new_records="" mg_new_moving=""
}

# A branch's owner: the agent whose worktree --agent made it, in a file of its own in the git
# directory, mentat-owners/<branch>, kept for the branch's life outside any worktree's record,
# so a worktree removed and resumed later keeps it (mg_worktree). Removed wherever mentat-git
# deletes the branch (cleanup, or a worktree run that fails); one whose branch plain git deleted
# is stale, and worktree replaces it, or with no --agent removes it, when it makes the branch.
mg_owners=mentat-owners
# mg_unown <branch>: removes the branch's owner file, and the folders above it left empty.
mg_unown() {
  local f=$mg_common/$mg_owners/$1 d
  rm -f -- "$f"
  d=${f%/*}
  while [ "$d" != "$mg_common" ] && rmdir -- "$d" 2>/dev/null; do d=${d%/*}; done
}
# mg_cleanup: removes the run's folders, with interrupts ignored. For a worktree run that has
# not succeeded, it first removes what the run made.
mg_cleanup() {
  trap '' INT TERM HUP
  mg_unmake
  [ -z "$mg_tmp" ] || rm -rf "$mg_tmp"
  [ -z "$mg_wtmp" ] || rm -rf "$mg_wtmp"
  [ -z "$mg_held_rm" ] || rmdir -- "$mg_held_rm" 2>/dev/null
  mg_tmp="" mg_wtmp="" mg_held_rm=""
}
# The exit of a refusal: 1, or 10 for ci --rerun, as mentat ci refuses a rerun.
mg_fail=1
# The exit of a refusal by ~/.config/mentat/checkouts-folder (the repository is not a checkout
# in its folder, or the file has no usable entry): empty for mg_fail's, or 4 for fetch, so a
# lead tells it from a failed fetch.
mg_unlisted=""
mg_die() {
  printf 'mentat-git: %s\n' "$1" >&2
  # fetch's refusal by the checkouts folder: the lead stops rather than read a stale copy of origin.
  [ "${2:-}" != 4 ] || [ "$mg_unlisted" != 4 ] ||
    printf 'mentat-git: fetch refused this repository, so its copy of origin is not to be used: stop the item and tell the maintainer\n' >&2
  mg_cleanup
  exit "${2:-$mg_fail}"
}

# mg_checkouts <account home>: sets mg_folder to the one folder that
# ~/.config/mentat/checkouts-folder in the account's own home names, whose direct children are
# the repositories mentat-git works in
# (docs/adr/0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md), read by
# lib/checkouts-folder.sh's cf_read, as mentat check reads it. Fails closed (exits) on every
# file cf_read cannot use.
mg_folder=""
mg_checkouts() {
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  local label='~/.config/mentat/checkouts-folder'
  mg_folder=""
  if cf_read "$1"; then mg_folder=$cf_folder; return 0; fi
  case "$cf_why" in
    "is missing" | "names no folder")
      mg_die "$label $cf_why, so mentat-git refuses every repository; nothing changed" "$mg_unlisted" ;;
  esac
  mg_die "$label $cf_why${cf_entry:+ ($cf_entry)}; nothing changed" "$mg_unlisted"
}

# mg_checkout_holding <account home> <folder>: sets mg_found to the checkout that is the folder
# or holds it: the direct child of the checkouts folder (mg_checkouts) on its path. Refuses
# (exits) the checkouts folder itself, a folder outside it, and a folder in a repository nested
# in the checkout: one where the folder, or one above it below the checkout, has a .git of its
# own (a folder, file or anything else), but for the .git file of the checkout's agent worktree
# <checkout>/.claude/worktrees/<name>, a regular file that names a worktree record of the
# checkout itself (mg_own_worktree; mg_target checks a worktree itself further).
mg_found=""
mg_checkout_holding() {
  local rest d
  mg_found=""
  mg_checkouts "$1"
  case "$2" in
    "$mg_folder")
      mg_die "the current folder $2 is the folder ~/.config/mentat/checkouts-folder names, not a checkout in it; nothing changed" "$mg_unlisted" ;;
    "$mg_folder"/?*) ;;
    *) mg_die "the current folder $2 is in no checkout in the folder ~/.config/mentat/checkouts-folder names ($mg_folder); nothing changed" "$mg_unlisted" ;;
  esac
  rest=${2#"$mg_folder"/}
  mg_found=$mg_folder/${rest%%/*}
  d=$2
  while [ "$d" != "$mg_found" ]; do
    if [ -e "$d/.git" ] || [ -L "$d/.git" ]; then
      case "$d" in
        "$mg_found"/.claude/worktrees/*/*) ;;
        "$mg_found"/.claude/worktrees/?*)
          if [ -f "$d/.git" ] && [ ! -L "$d/.git" ]; then
            mg_own_worktree "$mg_found" "$d" ||
              mg_die "$d, which holds the current folder, is not an agent worktree of the checkout $mg_found (its .git names no worktree record of that checkout that names it back), which mentat-git refuses; nothing changed" "$mg_unlisted"
            d=${d%/*}
            continue
          fi ;;
      esac
      mg_die "the current folder $2 is in a repository nested in the checkout $mg_found ($d has a .git of its own), which mentat-git refuses; nothing changed" "$mg_unlisted"
    fi
    d=${d%/*}
  done
}

# mg_own_worktree <checkout> <worktree folder>: whether the folder's .git file names a worktree
# record directly in the checkout's .git/worktrees, as mg_target finds it, whose gitdir names the
# folder back; so a linked worktree of another repository placed there is not taken for one.
mg_own_worktree() {
  local line p d
  line=$(mg_first_line "$2/.git") || return 1
  case "$line" in "gitdir: "?*) p=${line#gitdir: } ;; *) return 1 ;; esac
  d=$(mg_resolve "$2" "$p") || return 1
  case "$d" in "$1/.git/worktrees/"*/*) return 1 ;; "$1/.git/worktrees/"?*) ;; *) return 1 ;; esac
  line=$(mg_first_line "$d/gitdir") || return 1
  case "$line" in /*) p=$line ;; *) p=$d/$line ;; esac
  [ "${p##*/}" = .git ] && [ "$(mg_resolve / "${p%/*}")" = "$2" ]
}

# mg_resolve <base folder> <path>: prints the physical folder <path> names, relative to
# <base> when not absolute. Returns 1 when it cannot be entered.
mg_resolve() {
  local p=$2
  case "$p" in /*) ;; *) p=$1/$p ;; esac
  (unset CDPATH; cd -P -- "$p" 2>/dev/null && pwd -P)
}

# mg_first_line <file>: prints the first line of at most 4096 bytes of the file.
mg_first_line() {
  local line=""
  IFS= read -r line < <(head -c 4096 "$1" 2>/dev/null) || [ -n "$line" ] || return 1
  printf '%s\n' "$line"
}

# mg_dotgit_line: prints the first line of the worktree's .git file (in the current folder),
# read only through one opened descriptor that is that same regular file with one link: its
# device, inode, type and link count (fstat, through stat with no file argument) must be
# those of .git seen without following links. So a .git swapped for a symlink or a hard
# link to a file outside the worktree is refused, reading nothing more. Prints an empty
# line for an empty file; returns 1 when it is not that file.
mg_dotgit_line() {
  local opened named line=""
  # shellcheck disable=SC2094 # .git is only read: through the descriptor, and stat on its name.
  {
    opened=$(stat -f '%d %i %HT %l' <&3) && named=$(stat -f '%d %i %HT %l' .git) &&
      [ "$opened" = "$named" ] || return 1
    case "$opened" in *' Regular File 1') ;; *) return 1 ;; esac
    IFS= read -r line < <(head -c 4096 <&3) || :
  } 2>/dev/null 3<.git || return 1
  printf '%s\n' "$line"
}

# mg_repo <account home> <repository>: checks the repository's main checkout is a direct child
# of the checkouts folder (so a repository nested in a checkout, or the folder itself, is
# refused), has no symlink from the root of the file system down to it and has a git folder of
# its own (not a symlink) that sends git nowhere outside it, and enters it. A sandbox may have
# made that git folder (3g), so it refuses one with a file git follows elsewhere (commondir,
# alternates, grafts) or a symlink anywhere in it, but in the temporary folders of mentat-git's
# own runs (mentat-git.*), which git never reads and which may hold a worktree with symlinks.
mg_repo() {
  local child f link
  mg_checkouts "$1"
  child=${2#"$mg_folder"/}
  case "$2" in "$mg_folder"/?*) ;; *) child="" ;; esac
  case "$child" in '' | . | .. | */*)
    mg_die "repository $2 is not a checkout directly in the folder ~/.config/mentat/checkouts-folder names ($mg_folder); nothing changed" ;;
  esac
  cd -P -- "$2" 2>/dev/null && [ "$(pwd -P)" = "$2" ] ||
    mg_die "the path to $2 has a symlink or cannot be entered; nothing changed"
  [ -d .git ] && [ ! -L .git ] || mg_die "$2/.git is not the repository's own git folder; nothing changed"
  for f in commondir objects/info/alternates objects/info/http-alternates info/grafts; do
    [ ! -e ".git/$f" ] && [ ! -L ".git/$f" ] ||
      mg_die "$2/.git has $f, so git would read outside it, which mentat-git refuses; nothing changed"
  done
  link=$(cd .git && find -P . -path './mentat-git.*' -prune -o -type l -print -quit) ||
    mg_die "could not list $2/.git; nothing changed"
  [ -z "$link" ] ||
    mg_die "$2/.git holds a symlink, ${link#./}, so git would read outside it, which mentat-git refuses; nothing changed"
}

# mg_target <account home> <worktree>: checks the worktree and enters it. Sets mg_common
# (the main checkout's git directory), mg_gitdir (the worktree's own git directory, found
# from the repository's records) and mg_wt. The worktree must be
# <repo>/.claude/worktrees/<name> for a <repo> directly in the checkouts folder, with no symlink from the root of the
# file system down to it; it then works from inside the folders it checked.
mg_target() {
  local home=$1 wt=$2 name repo d rec line p id="" gd
  case "$wt" in /*) ;; *) mg_die "the worktree must be an absolute path; nothing changed" ;; esac
  while :; do case "$wt" in ?*/) wt=${wt%/} ;; *) break ;; esac; done
  case "$wt" in */.claude/worktrees/?*) ;; *) mg_die "$wt is not in a repository's .claude/worktrees folder; nothing changed" ;; esac
  repo=${wt%/.claude/worktrees/*}
  name=${wt##*/}
  case "$name" in . | ..) mg_die "$wt is not in a repository's .claude/worktrees folder; nothing changed" ;; esac
  [ "$repo/.claude/worktrees/$name" = "$wt" ] || mg_die "$wt is not directly in a repository's .claude/worktrees folder; nothing changed"
  mg_repo "$home" "$repo"

  # Enter each folder after checking it is one, not a symlink, so a folder swapped for a
  # symlink afterwards changes nothing here.
  for d in .claude worktrees "$name"; do
    [ -d "$d" ] && [ ! -L "$d" ] || mg_die "$wt: $d is a symlink or not a folder; nothing changed"
    cd -P -- "$d" 2>/dev/null || mg_die "$wt cannot be entered; nothing changed"
  done
  [ "$(pwd -P)" = "$wt" ] || mg_die "$wt changed while it was checked; nothing changed"
  [ -f .git ] && [ ! -L .git ] || mg_die "$wt/.git is not a worktree's .git file (a nested repository or a symlink); nothing changed"

  # The worktree's git directory comes from the repository's records, never from the
  # worktree's .git file, which must then name the same one.
  for rec in "$repo/.git/worktrees/"*/gitdir; do
    [ -f "$rec" ] || continue
    line=$(mg_first_line "$rec") || continue
    case "$line" in /*) p=$line ;; *) p=${rec%/gitdir}/$line ;; esac
    [ "${p##*/}" = .git ] || continue
    d=$(mg_resolve / "${p%/*}") && [ "$d" = "$wt" ] || continue
    [ -z "$id" ] || mg_die "two worktree records of $repo name $wt; nothing changed"
    id=${rec%/gitdir}
    id=${id##*/}
  done
  [ -n "$id" ] || mg_die "$repo has no worktree record for $wt; nothing changed"
  gd=$repo/.git/worktrees/$id
  line=$(mg_dotgit_line) ||
    mg_die "$wt/.git is not a regular file of its own (a symlink, a hard link, or swapped while it was read); nothing changed"
  case "$line" in "gitdir: "?*) p=${line#gitdir: } ;; *) mg_die "$wt/.git does not name a git folder; nothing changed" ;; esac
  d=$(mg_resolve "$wt" "$p") && [ "$d" = "$gd" ] ||
    mg_die "$wt/.git does not match the repository's record for it; nothing changed"
  line=$(mg_first_line "$gd/commondir") || line=""
  d=$(mg_resolve "$gd" "$line") && [ -n "$line" ] && [ "$d" = "$repo/.git" ] ||
    mg_die "the record for $wt does not belong to $repo; nothing changed"
  mg_common=$repo/.git mg_gitdir=$gd mg_wt=$wt
}

# mg_run_dir: makes the run's temporary folder, mg_tmp, in <account home>/.config/mentat/<mg_runs>,
# a folder of its own (made when missing, 700) that must resolve to that very place, so not
# through a symlink; refuses (exits) otherwise. mentat-git trusts that no sandbox writes the
# home's own .config/mentat, as it trusts the checkouts folder file and word list there.
mg_run_dir() {
  local runs want
  case "$mg_acct_home" in /*) ;; *) mg_die "the account's home folder is not known; nothing changed" ;; esac
  runs=$mg_acct_home/.config/mentat/$mg_runs
  [ -e "$runs" ] || [ -L "$runs" ] || mkdir -m 700 -- "$runs" 2>/dev/null
  want=$(mg_resolve / "$mg_acct_home") && want=${want%/}/.config/mentat/$mg_runs &&
    [ -d "$runs" ] && [ ! -L "$runs" ] && [ "$(mg_resolve / "$runs")" = "$want" ] ||
    mg_die "the folder of mentat-git's runs, $runs, is not a folder of its own in the account home's own .config/mentat (a symlink on its path, or it cannot be made); nothing changed"
  mg_tmp=$(mktemp -d "$want/run.XXXXXX") || mg_die "could not make a temporary folder in $want; nothing changed"
}

# mg_env: makes the run's temporary folder (mg_run_dir) and sets the
# environment every git command and hook here runs with: no system or global config, the
# trusted git directory, this worktree, a home and temporary folder of their own, and a
# gitleaks config of Mentat's own holding only gitleaks' default rules, so the hooks' scan
# never reads a worktree's .gitleaks.toml (which could allow every finding or, through
# [extend] path, open a file outside the worktree). MENTAT_SCAN_IN_TMP makes the scan run
# gitleaks from its own temporary folder, not the worktree, so a worktree's .gitleaksignore
# (which could hide every finding or, through a symlink, open a file outside the worktree)
# is never read either. A repository's own gitleaks rules and ignore file are not used here.
mg_env() {
  local h nl=$'\n'
  mg_run_dir
  trap mg_cleanup EXIT
  trap 'mg_cleanup; exit 130' INT
  trap 'mg_cleanup; exit 143' TERM
  trap 'mg_cleanup; exit 129' HUP
  printf '[extend]\nuseDefault = true\n' >"$mg_tmp/gitleaks.toml" ||
    mg_die "could not write the gitleaks config in $mg_tmp; nothing changed"
  export GITLEAKS_CONFIG=$mg_tmp/gitleaks.toml MENTAT_SCAN_IN_TMP=1
  export HOME=$mg_tmp XDG_CONFIG_HOME=$mg_tmp TMPDIR=$mg_tmp
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
  export GIT_DIR=$mg_gitdir GIT_WORK_TREE=.
  export GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1
  # git's common directory is the run's own copy (mg_shadow), so git, its hooks and every git
  # they start read the repository's settings only from mentat-git's copy of the safe ones.
  mg_shadow_dir
  export GIT_COMMON_DIR=$mg_shadow
  mg_shadow_config
  # Each of Mentat's hooks counts as already entered here, so none chains to the
  # repository's own hook (git-hooks/own-hook.sh).
  MENTAT_OWN_HOOK=""
  for h in "$mg_hooks"/*; do
    MENTAT_OWN_HOOK="${MENTAT_OWN_HOOK:+$MENTAT_OWN_HOOK$nl}${h##*/} $mg_common"
  done
  # So no hook reads a file in a folder the sandbox can write to find the git folder or a
  # hook (git-hooks/own-hook.sh).
  export MENTAT_OWN_HOOK MENTAT_GIT_COMMON=$mg_common
}

# --- the repository's settings, as git reads them here ---
# A sandbox that made a checkout can rewrite its .git/config (and a worktree's config.worktree)
# at any time, so between mentat-git's check of it and git's use. So git never reads them: its
# common directory (GIT_COMMON_DIR, which git, its hooks and every git they start read the
# repository's config from, and which outranks a commondir file) is mg_shadow, a folder of the
# run's own in mg_tmp. There config is mentat-git's copy holding only the keys on a fixed list
# of safe ones (mg_safe_key), taken from one snapshot of the repository's config (mg_snap); every
# other key, program-running, http.* (a proxy or TLS setting), include or url rewrite, has no
# effect. The rest of a common directory is links to the repository's own, which git still
# reads and writes: its objects, refs, packed refs, logs, worktree records, shallow file and
# HEAD. Of info, only a copy of its exclude file is there, so git reads no grafts or attributes
# file from it; hooks, remotes, branches and rr-cache are left out, so git reads none of them. extensions.worktreeConfig is not copied, so git reads
# no worktree's config.worktree either; mg_git gives git the core.symlinks false that
# mentat-git's worktrees keep there.
mg_shadow=""
# The snapshots of the repository's config and of the worktree's config.worktree that the
# checks read (mg_check_repo, mg_origin, mg_no_http_credential, mg_setting); a missing file has
# none.
mg_cfg_repo="" mg_cfg_wt=""
# The largest config file mentat-git copies, in bytes.
mg_config_max=1048576

# mg_shadow_dir: makes mg_shadow in the run's temporary folder, its entries linked to the
# repository's git directory as above.
mg_shadow_dir() {
  local f
  mg_shadow=$mg_tmp/common mg_cfg_repo=$mg_tmp/repo-config mg_cfg_wt=$mg_tmp/worktree-config
  mkdir -- "$mg_shadow" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  for f in HEAD objects refs packed-refs logs worktrees shallow reftable; do
    ln -s -- "$mg_common/$f" "$mg_shadow/$f" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  done
  : >"$mg_shadow/config" || mg_die "could not write the repository's settings in $mg_tmp; nothing changed"
  # The repository's own ignore list, info/exclude, as a copy when it is a regular file of its
  # own; else none, so its files count as untracked (a remove then keeps the worktree).
  mkdir -- "$mg_shadow/info" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  mg_snap "$mg_common/info/exclude" "$mg_shadow/info/exclude" || rm -f -- "$mg_shadow/info/exclude"
}

# mg_snap <file> <copy>: copies the file, when there is one, to <copy>, read only through one
# opened descriptor that is that same regular file with one link (as mg_dotgit_line reads .git),
# at most mg_config_max bytes. With no file, <copy> is removed. Returns 1 for anything else.
mg_snap() {
  local named opened size
  rm -f -- "$2"
  { [ -e "$1" ] || [ -L "$1" ]; } || return 0
  named=$(stat -f '%d %i %HT %l' -- "$1" 2>/dev/null) || return 1
  case "$named" in *' Regular File 1') ;; *) return 1 ;; esac
  # shellcheck disable=SC2094 # The file is only read: through the descriptor, and stat on its name.
  {
    opened=$(stat -f '%d %i %HT %l' <&3) && [ "$opened" = "$named" ] &&
      head -c $((mg_config_max + 1)) <&3 >"$2"
  } 2>/dev/null 3<"$1" || return 1
  size=$(wc -c <"$2") && [ "$size" -le "$mg_config_max" ]
}

# mg_safe_key <key>: whether the key, as git config --list names it, is on the fixed list of
# safe ones git may read here: the repository's format and extensions (but worktreeConfig, so no
# config.worktree is read, and partialClone, which fetches by itself), each remote's URLs and
# fetch lines, and each branch's remote and merge.
mg_safe_key() {
  case "$1" in
    extensions.worktreeconfig | extensions.partialclone) return 1 ;;
    core.repositoryformatversion | extensions.?* | remote.?*.url | remote.?*.pushurl | remote.?*.fetch | \
      branch.?*.remote | branch.?*.merge) return 0 ;;
  esac
  return 1
}

# mg_shadow_config: takes one snapshot of the repository's config, and of the worktree's
# config.worktree when the run is in an agent worktree, into mg_cfg_repo and mg_cfg_wt, which
# mentat-git's checks then read, and writes mg_shadow's config from the repository's snapshot,
# its safe keys alone. Refuses (exits) a config that is not a regular file of its own.
mg_shadow_config() {
  local entry key value cfg=$mg_shadow/config
  mg_snap "$mg_common/config" "$mg_cfg_repo" ||
    mg_die "$mg_common/config is not a regular file of its own (a symlink, a hard link, another kind of file, over $mg_config_max bytes, or swapped while it was read); nothing changed"
  rm -f -- "$mg_cfg_wt"
  if [ "$mg_gitdir" != "$mg_common" ]; then
    mg_snap "$mg_gitdir/config.worktree" "$mg_cfg_wt" ||
      mg_die "$mg_gitdir/config.worktree is not a regular file of its own (a symlink, a hard link, another kind of file, over $mg_config_max bytes, or swapped while it was read); nothing changed"
  fi
  : >"$cfg.new" || mg_die "could not write the repository's settings in $mg_tmp; nothing changed"
  if [ -f "$mg_cfg_repo" ]; then
    git config --file "$mg_cfg_repo" --no-includes -z --list >"$mg_tmp/repo-entries" 2>/dev/null ||
      mg_die "could not read $mg_common/config; nothing changed"
    while IFS= read -r -d '' entry; do
      key=${entry%%$'\n'*}
      case "$entry" in *$'\n'*) value=${entry#*$'\n'} ;; *) value=true ;; esac
      mg_safe_key "$key" || continue
      git config --file "$cfg.new" --add "$key" "$value" ||
        mg_die "could not copy $key from $mg_common/config; nothing changed"
    done <"$mg_tmp/repo-entries"
  fi
  mv -f -- "$cfg.new" "$cfg" || mg_die "could not write the repository's settings in $mg_tmp; nothing changed"
}

# mg_cfg_name <file>: prints the file a snapshot was taken of, for messages; another file as is.
mg_cfg_name() {
  case "$1" in
    "$mg_cfg_repo") printf '%s' "$mg_common/config" ;;
    "$mg_cfg_wt") printf '%s' "$mg_gitdir/config.worktree" ;;
    *) printf '%s' "$1" ;;
  esac
}

# mg_config <file> <key> [--type=path]: sets mg_val to the last value of <key> in the
# git config file, read as data with no includes. 0 found, 1 not set or no such file;
# exits when the file cannot be read. Never call it in a subshell: its exit must clean up.
mg_val=""
mg_config() {
  local v rc
  mg_val=""
  [ -f "$1" ] || return 1
  v=$(git config --file "$1" --no-includes ${3:+"$3"} --get "$2" 2>/dev/null)
  rc=$?
  case "$rc" in
    0) mg_val=$v ;;
    1) return 1 ;;
    *) mg_die "could not read the git config $(mg_cfg_name "$1"); nothing changed" ;;
  esac
}

# mg_unsafe_key <key> <value>: prints why a repository config entry is refused, by a fixed
# list of what makes git run a program (signing included), include another file or move
# the work tree; returns 1 when it is not on the list.
mg_unsafe_key() {
  local v
  v=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  # A subsection that can hold a URL, and so a user name and token, is not printed.
  case "$1" in
    include.path) printf 'includes another file (%s)' "$1" ;;
    includeif.*.path) printf 'includes another file (includeif.<condition>.path)' ;;
    credential.*.helper) printf 'can run a program (credential.<url>.helper)' ;;
    core.worktree) printf 'moves the work tree (%s)' "$1" ;;
    core.fsmonitor | commit.gpgsign | tag.gpgsign | push.gpgsign | rebase.gpgsign)
      case "$v" in false | no | off | 0) return 1 ;; esac
      printf 'runs a program or signs (%s)' "$1" ;;
    core.sshcommand | core.gitproxy | core.askpass | core.editor | core.pager | \
      core.alternaterefscommand | sequence.editor | gpg.program | gpg.*.program | \
      credential.helper | diff.external | diff.*.command | \
      diff.*.textconv | filter.*.clean | filter.*.smudge | filter.*.process | \
      merge.*.driver | pager.* | interactive.difffilter | hook.*.command | hook.*.event | \
      gc.recentobjectshook | uploadpack.packobjectshook | trailer.*.command | \
      trailer.*.cmd | remote.*.uploadpack | remote.*.receivepack | remote.*.vcs | \
      remote.*.promisor | extensions.partialclone)
      printf 'can run a program (%s)' "$1" ;;
    *) return 1 ;;
  esac
}

# mg_own_hooks <folder>: whether the folder holds anything but git's .sample files.
mg_own_hooks() {
  local f
  for f in "$1"/* "$1"/.[!.]*; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    case "${f##*/}" in *.sample) ;; *) return 0 ;; esac
  done
  return 1
}

# mg_check_repo: refuses, changing nothing, a repository with hooks of its own, a hooks
# folder or hooks path that does not resolve to a folder inside its git directory, or config on
# mg_unsafe_key's list, in the repository's config or this worktree's config.worktree.
mg_check_repo() {
  local f entries entry key value why hp="" d
  # The default hooks folder, when there is one, counts by where it resolves too.
  if [ -e "$mg_common/hooks" ] || [ -L "$mg_common/hooks" ]; then
    d=$(mg_resolve / "$mg_common/hooks") ||
      mg_die "the repository's hooks folder $mg_common/hooks is not a folder that exists, so mentat-git cannot tell where it leads; nothing changed"
    case "$d" in "$mg_common"/?*) ;; *)
      mg_die "the repository's hooks folder $mg_common/hooks resolves outside its git directory ($d); nothing changed" ;;
    esac
  fi
  ! mg_own_hooks "$mg_common/hooks" ||
    mg_die "the repository has git hooks of its own in $mg_common/hooks, which mentat-git does not run; nothing changed"
  # The settings checked are the snapshot git's own copy is written from, taken again here for
  # the worktree this check is for.
  mg_shadow_config
  for f in "$mg_cfg_repo" "$mg_cfg_wt"; do
    [ -f "$f" ] || continue
    entries=$(git config --file "$f" --no-includes -z --list 2>/dev/null | tr '\0\n' '\n\t') ||
      mg_die "could not read $(mg_cfg_name "$f"); nothing changed"
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      key=${entry%%$'\t'*}
      case "$entry" in *$'\t'*) value=${entry#*$'\t'} ;; *) value="" ;; esac
      if why=$(mg_unsafe_key "$key" "$value"); then
        mg_die "the repository's config $why, which mentat-git refuses; nothing changed"
      fi
      [ "$key" != core.hookspath ] || hp=$value
    done <<<"$entries"
  done
  [ -n "$hp" ] || return 0
  # A hooks path under the git directory counts by where it resolves, symlinks followed; one
  # that does not resolve to a folder (not made yet, or not a folder) is refused, so it never
  # passes through a parent that resolves outside.
  case "$hp" in
    "$mg_common"/*/../* | "$mg_common"/../* | "$mg_common"/*/.. | "$mg_common"/..) ;;
    "$mg_common"/*)
      d=$(mg_resolve / "$hp") ||
        mg_die "the repository's core.hooksPath ($hp) is not a folder that exists, so mentat-git cannot tell where it leads; nothing changed"
      case "$d" in
        "$mg_common"/?*)
          ! mg_own_hooks "$d" ||
            mg_die "the repository has git hooks of its own in $hp, which mentat-git does not run; nothing changed"
          return 0 ;;
      esac ;;
  esac
  mg_die "the repository's core.hooksPath ($hp) is outside its git directory; nothing changed"
}

# mg_git <arguments>: git with Mentat's hooks pinned, nothing that runs a program, and the
# options a subcommand adds in mg_args (for commit, the folder git starts in and the identity).
mg_args=()
mg_git() {
  # In an agent worktree, the core.symlinks false its config.worktree holds, which git does not
  # read here (mg_shadow).
  local links=()
  [ -z "$mg_gitdir" ] || [ "$mg_gitdir" = "$mg_common" ] || links=(-c core.symlinks=false)
  git -c "core.hooksPath=$mg_hooks" -c core.fsmonitor=false -c commit.gpgSign=false \
    -c gc.auto=0 -c maintenance.auto=false ${links[@]+"${links[@]}"} ${mg_args[@]+"${mg_args[@]}"} "$@"
}

# mg_setting <account home> <key> [--type=path]: sets mg_val to <key> from this
# worktree's config.worktree, else the repository's config, else the user's own global
# config (their ~/.config/git/config, then ~/.gitconfig, the later winning as in git),
# each read as data with no includes; ~ in a path is the account home. 0 found, 1 not.
mg_setting() {
  local f out="" found=1 home_was=$HOME
  ! mg_config "$mg_cfg_wt" "$2" ${3:+"$3"} || return 0
  ! mg_config "$mg_cfg_repo" "$2" ${3:+"$3"} || return 0
  HOME=$1
  for f in "$1/.config/git/config" "$1/.gitconfig"; do
    if mg_config "$f" "$2" ${3:+"$3"}; then out=$mg_val found=0; fi
  done
  HOME=$home_was
  mg_val=$out
  return "$found"
}

# mg_oid <text>: whether the text is a full object id (40 or 64 lowercase hexadecimal
# digits), so nothing a caller gives git as one is read as a revision or an option.
mg_oid() {
  case "$1" in '' | *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 40 ] || [ "${#1}" -eq 64 ]
}

# mg_stage_copy: copies the staged pack to $mg_tmp/stage.pack, reaching it only through the
# worktree folder mg_target entered (the current folder), and leaves the current folder in
# the stage folder. It enters the stage folder as mg_worktree enters folders: after checking
# it is one (no symlink), and that the folder entered is that same one (device and inode).
# The pack must be a regular file with one link, checked on its name before it is opened (so
# a FIFO, whose opening waits for a writer, is never opened), then read only through one
# opened descriptor whose device, inode, type and link count (fstat, through stat with no
# file argument) are those of the name, as mg_dotgit_line reads .git. It copies at most
# mg_pack_max bytes, plus one to tell a larger pack, which it refuses.
mg_stage_copy() {
  local where=$mg_wt/$mg_stage id named opened size rc=1
  local bad="$where/$mg_stage_pack is not a regular file of its own (missing, a symlink, a hard link, another kind of file, or swapped while it was read); nothing changed"
  id=$(stat -f '%d %i %HT' -- "$mg_stage" 2>/dev/null) && [ "${id#* * }" = Directory ] ||
    mg_die "$where is missing, a symlink or not a folder (stage the tree into it inside the sandbox first); nothing changed"
  cd -P -- "$mg_stage" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ] ||
    mg_die "$where changed while it was checked; nothing changed"
  named=$(stat -f '%d %i %HT %l' -- "$mg_stage_pack" 2>/dev/null) || mg_die "$bad"
  case "$named" in *' Regular File 1') ;; *) mg_die "$bad" ;; esac
  # shellcheck disable=SC2094 # The pack is only read: through the descriptor, and stat on its name.
  {
    opened=$(stat -f '%d %i %HT %l' <&3) && [ "$opened" = "$named" ] &&
      [ "$(stat -f '%d %i %HT %l' -- "$mg_stage_pack")" = "$named" ] && rc=2 &&
      head -c $((mg_pack_max + 1)) <&3 >"$mg_tmp/stage.pack" && rc=0
  } 2>/dev/null 3<"$mg_stage_pack"
  case "$rc" in
    0) ;;
    2) mg_die "could not copy $where/$mg_stage_pack; nothing changed" ;;
    *) mg_die "$bad" ;;
  esac
  size=$(wc -c <"$mg_tmp/stage.pack") || mg_die "could not read the copy of $where/$mg_stage_pack; nothing changed"
  [ "$size" -le "$mg_pack_max" ] ||
    mg_die "$where/$mg_stage_pack is larger than $mg_pack_max bytes; nothing changed"
}

# mg_alternate <folder>: prints the folder as an entry of GIT_ALTERNATE_OBJECT_DIRECTORIES,
# quoted as git unquotes one, so a : or " in its path is part of it.
mg_alternate() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
}

# mg_check_tree <tree>: refuses unless the object is a tree, and a tree with no gitlink (a
# submodule) anywhere in it and no .gitmodules at its root, in any case, as a file system
# may not tell cases apart. Reads objects only, never a work tree.
mg_check_tree() {
  [ "$(mg_git cat-file -t "$1" 2>/dev/null)" = tree ] ||
    mg_die "$1 is not a tree in the staged pack or the repository; nothing changed"
  # Each entry starts a line once its ending NUL is a newline; a name holding a newline can
  # only add a line, and so a refusal.
  { mg_git ls-tree -r -z "$1" >"$mg_tmp/entries" && tr '\0' '\n' <"$mg_tmp/entries" >"$mg_tmp/lines"; } ||
    mg_die "git could not list the staged tree; nothing changed"
  ! grep -q '^160000 ' "$mg_tmp/lines" ||
    mg_die "the staged tree has a submodule (a gitlink), which mentat-git refuses; nothing changed"
  { mg_git ls-tree -z --name-only "$1" >"$mg_tmp/entries" && tr '\0' '\n' <"$mg_tmp/entries" | mg_lower >"$mg_tmp/lines"; } ||
    mg_die "git could not list the staged tree; nothing changed"
  ! grep -qx '\.gitmodules' "$mg_tmp/lines" ||
    mg_die "the staged tree has a .gitmodules file at its root (submodules), which mentat-git refuses; nothing changed"
}

# mg_index <commit or tree> <index file>: writes the index file from the commit or tree
# alone: no work tree is read, so it holds no file-stat data.
mg_index() {
  rm -f -- "$2" && GIT_INDEX_FILE=$2 mg_git read-tree "$1"
}

# mg_default <what cannot be told>: sets mg_def to origin's default branch as last
# recorded. With no record (no origin, or an origin/HEAD missing or naming no branch origin
# has) no branch can be told from it, so it refuses.
mg_def=""
mg_default() {
  local def
  def=$(mg_git symbolic-ref -q refs/remotes/origin/HEAD) && mg_git rev-parse -q --verify "$def" >/dev/null || def=""
  case "$def" in refs/remotes/origin/?*) mg_def=${def#refs/remotes/origin/} ;; *)
    mg_die "origin's default branch is not recorded (refs/remotes/origin/HEAD is missing or names no branch), so mentat-git cannot tell whether $1; run git remote set-head origin --auto in ${mg_common%/.git} to record it; nothing changed" ;;
  esac
}

# mg_commit <account home> <worktree> <tree> <base>: commits the tree the agent staged inside
# its sandbox on the base (docs/adr/0022-mentat-git-commit-takes-a-staged-tree.md). It
# never reads the worktree's files: only its .git file (mg_target) and the staged pack
# (mg_stage_copy). Git's work tree is an empty folder of its own, and the pack's objects
# stay in a quarantine in the temporary folder until every check has passed.
mg_commit() {
  local home=$1 wt=$2 tree=$3 base=$4 msg size branch cur line pack q f new subject merge=""
  local parents=()
  { mg_oid "$tree" && mg_oid "$base"; } ||
    mg_die "the tree and the base must each be a full object id (40 or 64 lowercase hexadecimal digits); nothing changed"
  mg_target "$home" "$wt"
  mg_env
  # Git never sees the worktree: its work tree is an empty folder of this run's own, where
  # every git command here starts (-C) and the hook runs.
  mkdir -- "$mg_tmp/wt" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_WORK_TREE=$mg_tmp/wt
  mg_check_repo
  [ -f "$mg_hooks/pre-commit" ] && [ -x "$mg_hooks/pre-commit" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
    mg_die "Mentat's git hooks are missing from $mg_hooks; nothing changed"

  mg_identity "$home"

  branch=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; nothing changed"
  branch=${branch#refs/heads/}
  mg_default "$mg_wt is on it"
  case "$branch" in main | master | "$mg_def") mg_die "$mg_wt is on the default branch $branch; nothing changed" ;; esac
  # The tree was staged from the base: a branch that has moved since is refused before the
  # pack is read.
  cur=$(mg_git rev-parse -q --verify "refs/heads/$branch^{commit}" 2>/dev/null) || cur=""
  [ "$cur" = "$base" ] ||
    mg_die "$branch is at ${cur:-no commit}, not the base $base (stage the tree again from where the branch is now); nothing changed"

  msg=$mg_tmp/message
  head -c $((mg_message_max + 1)) >"$msg" || mg_die "could not read the commit message from standard input; nothing changed"
  size=$(wc -c <"$msg") || mg_die "could not read the commit message; nothing changed"
  [ "$size" -le "$mg_message_max" ] || mg_die "the commit message is longer than $mg_message_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$msg" || mg_die "the commit message on standard input is missing or blank; nothing changed"
  # Cleaned up as git commit -F cleans it up.
  mg_git stripspace <"$msg" >"$mg_tmp/clean" || mg_die "git could not clean up the commit message; nothing changed"

  mg_stage_copy
  cd -- "$mg_tmp/wt" || mg_die "could not enter $mg_tmp/wt; nothing changed"

  # The pack is checked as a git server checks a push: indexed with --strict (every object
  # well formed, and every object an object in it needs present) into a quarantine, with the
  # repository's objects as alternates, so nothing reaches the repository until it is moved.
  q=$mg_tmp/objects
  mkdir -p -- "$q/pack" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_OBJECT_DIRECTORY=$q GIT_ALTERNATE_OBJECT_DIRECTORIES
  GIT_ALTERNATE_OBJECT_DIRECTORIES=$(mg_alternate "$mg_common/objects")
  line=$(mg_git index-pack --strict --stdin <"$mg_tmp/stage.pack") ||
    mg_die "the staged pack is malformed, or lacks an object the objects in it need (git's error above); nothing changed"
  pack=${line#pack$'\t'}
  { [ "$line" = "pack"$'\t'"$pack" ] && mg_oid "$pack"; } || mg_die "git indexed the staged pack, but did not name it; nothing changed"
  mg_check_tree "$tree"

  # A tree that is the base's is nothing to commit: the pack is thrown away, and the
  # worktree's index written from the branch's commit.
  if [ "$(mg_git rev-parse -q --verify "$base^{tree}" 2>/dev/null)" = "$tree" ]; then
    { mg_index "$base" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
      mg_die "nothing to commit, but the worktree's index could not be written from the branch's commit"
    mg_cleanup
    printf 'mentat-git: nothing to commit in %s\n' "$mg_wt"
    return 0
  fi

  # A merge in progress adds each commit MERGE_HEAD names, as git commit does.
  parents=(-p "$base")
  if [ -f "$mg_gitdir/MERGE_HEAD" ]; then
    merge=yes
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      mg_oid "$line" && [ "$(mg_git cat-file -t "$line" 2>/dev/null)" = commit ] ||
        mg_die "MERGE_HEAD in $mg_gitdir names something that is not a commit; nothing changed"
      parents+=(-p "$line")
    done <"$mg_gitdir/MERGE_HEAD"
  fi

  # Mentat's pre-commit hook, run directly on an index read from the tree, with git's
  # options as mg_git sets them and the quarantine's objects in reach.
  mg_index "$tree" "$mg_tmp/index" || mg_die "git could not read the staged tree into an index; nothing changed"
  mg_scan "$mg_tmp/index" || mg_die "the commit was refused; nothing committed, and the index and branch are as they were"

  # The pack goes into the repository's objects (its index last, so git never sees a pack
  # without one); the commit is then written there.
  for f in pack rev idx; do
    [ -e "$q/pack/pack-$pack.$f" ] || [ "$f" = rev ] ||
      mg_die "git indexed the staged pack, but its .$f file is missing; nothing changed"
    [ -e "$q/pack/pack-$pack.$f" ] && [ ! -e "$mg_common/objects/pack/pack-$pack.$f" ] || continue
    mv -- "$q/pack/pack-$pack.$f" "$mg_common/objects/pack/" ||
      mg_die "could not move the staged pack into the repository's objects; nothing committed, and the index and branch are as they were"
  done
  unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
  { new=$(mg_git commit-tree "$tree" "${parents[@]}" -F "$mg_tmp/clean") && mg_oid "$new"; } ||
    mg_die "git could not make the commit; nothing committed, and the index and branch are as they were"
  IFS= read -r subject <"$mg_tmp/clean" || :
  # From moving the branch to writing the index, an interrupt waits, so the index is not left
  # behind the branch but by a failure, which says so.
  trap '' INT TERM HUP
  mg_git update-ref -m "commit${merge:+ (merge)}: $subject" "refs/heads/$branch" "$new" "$base" ||
    mg_die "$branch could not be moved from $base (another command moved it meanwhile); nothing committed, and the index is as it was"
  [ -z "$merge" ] || rm -f -- "$mg_gitdir/MERGE_HEAD" "$mg_gitdir/MERGE_MSG" "$mg_gitdir/MERGE_MODE" "$mg_gitdir/AUTO_MERGE" ||
    printf 'mentat-git: committed, but the merge state files could not all be removed from %s\n' "$mg_gitdir" >&2
  { mg_index "$new" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
    mg_die "committed ${new:0:7} on $branch, but the worktree's index could not be written from it (run git reset in $mg_wt)"
  mg_cleanup
  printf 'mentat-git: committed %s on %s: %s\n' "${new:0:7}" "$branch" "$subject"
}

# mg_identity <account home>: sets mg_args to git's folder, the run's own empty work tree
# $mg_tmp/wt, and the commit identity: the repository's, else the user's own, both read as data.
mg_identity() {
  local name="" email=""
  if mg_setting "$1" user.name; then name=$mg_val; fi
  if mg_setting "$1" user.email; then email=$mg_val; fi
  [ -n "$name" ] && [ -n "$email" ] ||
    mg_die "no commit identity (user.name and user.email) in the repository's or the user's git config; nothing changed"
  mg_args=(-C "$mg_tmp/wt" -c "user.name=$name" -c "user.email=$email" -c user.useConfigOnly=true)
}

# mg_scan <index file>: Mentat's pre-commit hook, run directly on the index, with git's options
# as mg_git sets them, from the current folder (the run's own empty work tree).
mg_scan() {
  local params
  params="$(mg_sq "core.hooksPath=$mg_hooks") $(mg_sq core.fsmonitor=false) $(mg_sq gc.auto=0) $(mg_sq maintenance.auto=false)"
  GIT_INDEX_FILE=$1 GIT_CONFIG_PARAMETERS=$params "$mg_hooks/pre-commit"
}

# mg_quarantine: sends the objects git writes from here on to a folder of the run's own, with
# the repository's objects as alternates, until mg_unquarantine; mg_cleanup removes them.
mg_quarantine() {
  mkdir -p -- "$mg_tmp/objects" || mg_die "could not make a folder in $mg_tmp; $mg_nothing"
  export GIT_OBJECT_DIRECTORY=$mg_tmp/objects GIT_ALTERNATE_OBJECT_DIRECTORIES
  GIT_ALTERNATE_OBJECT_DIRECTORIES=$(mg_alternate "$mg_common/objects")
}
mg_unquarantine() { unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES; }

# mg_merge_tree <ours> <theirs>: git merge-tree --write-tree of the two commits, from git
# objects alone. Sets mg_tree to the merged tree, or on a conflict returns 1 with mg_paths the
# conflicting paths (as git quotes them), comma-separated; exits when git fails.
mg_tree="" mg_paths=""
mg_merge_tree() {
  local out rc=0
  mg_tree="" mg_paths=""
  out=$(mg_git merge-tree --write-tree --name-only --no-messages "$1" "$2" 2>"$mg_tmp/merge-errors") || rc=$?
  case "$rc" in
    0 | 1) mg_tree=${out%%$'\n'*} ;;
    *) cat -- "$mg_tmp/merge-errors" >&2
       mg_die "git could not merge $2 into $1 (git's error above; merge-tree needs git 2.38 or later); $mg_nothing" ;;
  esac
  mg_oid "$mg_tree" || mg_die "git merge-tree gave no tree for $2 into $1; $mg_nothing"
  [ "$rc" = 1 ] || return 0
  mg_paths=$(printf '%s\n' "$out" | awk 'NR > 1 && $0 != "" { printf "%s%s", (n++ ? ", " : ""), $0 }')
  return 1
}

# mg_merge <account home> <worktree> <agent> <head>: merges origin's default branch as last
# fetched into the branch of an agent's worktree from git objects alone (merge-tree and
# commit-tree), with git's work tree an empty folder of the run's own, so the worktree's files
# are never read or written; the caller brings them up inside its sandbox with the command it
# prints. The objects stay in a quarantine until the merge is clean and Mentat's pre-commit
# hook passed it.
mg_merge() {
  local home=$1 wt=$2 agent=$3 head=$4 lower cur up tree new msg
  mg_nothing="nothing changed"
  mg_oid "$head" || mg_die "the head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing changed"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
  mg_target "$home" "$wt"
  mg_env
  mkdir -- "$mg_tmp/wt" || mg_die "could not make a folder in $mg_tmp; nothing changed"
  export GIT_WORK_TREE=$mg_tmp/wt
  mg_check_repo
  [ -f "$mg_hooks/pre-commit" ] && [ -x "$mg_hooks/pre-commit" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
    mg_die "Mentat's git hooks are missing from $mg_hooks; nothing changed"
  mg_agent_tie "$agent"
  mg_default "$mg_branch is it"
  lower=$(printf '%s' "$mg_branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$mg_wt is on the default branch $mg_branch (or main or master); nothing changed" ;;
  esac
  mg_identity "$home"
  cd -- "$mg_tmp/wt" || mg_die "could not enter $mg_tmp/wt; nothing changed"

  cur=$(mg_git rev-parse -q --verify "refs/heads/$mg_branch^{commit}" 2>/dev/null) || cur=""
  [ "$cur" = "$head" ] ||
    mg_die "$mg_branch is at ${cur:-no commit}, not the head $head (it moved; read it again); nothing changed"
  up=$(mg_git rev-parse -q --verify "refs/remotes/origin/$mg_def^{commit}") || mg_die "origin/$mg_def is not a commit; nothing changed"
  if mg_git merge-base --is-ancestor "$up" "$head"; then
    mg_cleanup
    printf 'mentat-git: %s has origin/%s (%s) already; nothing to merge\n' "$mg_branch" "$mg_def" "${up:0:7}"
    return 0
  fi

  # Checked in the quarantine: a conflict, or the hook's refusal, leaves no object behind.
  mg_quarantine
  mg_merge_tree "$head" "$up" ||
    mg_die "merging origin/$mg_def into $mg_branch conflicts in $mg_paths; mentat-git takes no conflicting merge, so ask the maintainer to merge it; nothing changed" 3
  tree=$mg_tree
  mg_index "$tree" "$mg_tmp/index" || mg_die "git could not read the merged tree into an index; nothing changed"
  mg_scan "$mg_tmp/index" || mg_die "the merge was refused; nothing changed"
  # The same merge again, into the repository's objects, then its commit.
  mg_unquarantine
  mg_merge_tree "$head" "$up" && [ "$mg_tree" = "$tree" ] ||
    mg_die "git could not write the merge into the repository's objects; nothing merged, and the branch and index are as they were"
  msg="Merge remote-tracking branch 'origin/$mg_def' into $mg_branch"
  printf '%s\n' "$msg" >"$mg_tmp/message" || mg_die "could not write the merge message in $mg_tmp; nothing changed"
  { new=$(mg_git commit-tree "$tree" -p "$head" -p "$up" -F "$mg_tmp/message") && mg_oid "$new"; } ||
    mg_die "git could not make the merge commit; nothing merged, and the branch and index are as they were"
  # From moving the branch to writing the index, an interrupt waits, as in commit.
  trap '' INT TERM HUP
  mg_git update-ref -m "merge: $msg" "refs/heads/$mg_branch" "$new" "$head" ||
    mg_die "$mg_branch could not be moved from $head (another command moved it meanwhile); nothing merged, and the index is as it was"
  { mg_index "$new" "$mg_tmp/index" && mv -f -- "$mg_tmp/index" "$mg_gitdir/index"; } ||
    mg_die "merged origin/$mg_def into $mg_branch as ${new:0:7}, but the worktree's index could not be written from it (run git reset in $mg_wt)"
  mg_cleanup
  printf "mentat-git: merged origin/%s (%s) into %s as %s; the worktree's files are as they were, so bring them up inside your sandbox with:\n" \
    "$mg_def" "${up:0:7}" "$mg_branch" "${new:0:7}"
  # A two-tree read-tree from the head to the merge, on an index of the sandbox's own (the
  # worktree's own is in the git directory, which the sandbox cannot write): it deletes, adds
  # and rewrites files as the worktree's config checks them out, and refuses, writing nothing,
  # when a file it would change has local edits or an untracked file is in the way.
  # shellcheck disable=SC2016 # The line's own code, which the sandbox's shell expands.
  printf '(i=$(mktemp -d) && trap '"'"'rm -rf "$i"'"'"' EXIT && export GIT_INDEX_FILE="$i/index" && cd %s && git read-tree %s && git update-index -q --refresh && git read-tree -u -m %s %s)\n' \
    "$(mg_sq "$mg_wt")" "$head" "$head" "$new"
}

# mg_lower: prints standard input in lower case.
mg_lower() { tr '[:upper:]' '[:lower:]'; }

mg_worktree() {
  local home=$1 branch=$2 agent=${3:-} resume=${4:-} repo here name lower refs n oid own line new=no nl=$'\n'
  # The repository is the checkout in the checkouts folder the current folder is, or is in, by its
  # path: no .git file is read to find it, and a repository nested in it is refused.
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo

  case "$branch" in -* | HEAD) mg_die "$branch is not a valid branch name; nothing changed" ;; esac
  mg_git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || mg_die "$branch is not a valid branch name; nothing changed"
  # Branch names compare in any case, as a case-insensitive file system may not tell them apart.
  mg_default "$branch is it"
  lower=$(printf '%s' "$branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$branch is origin's default branch or main or master; nothing changed" ;;
  esac
  oid=$(mg_git rev-parse -q --verify "refs/remotes/origin/$mg_def^{commit}") ||
    mg_die "origin/$mg_def is not a commit; nothing changed"
  refs=$(mg_git for-each-ref --format='%(refname)' refs/heads/) || mg_die "git could not list the branches; nothing changed"
  n=$(printf '%s\n' "$refs" | mg_lower | grep -cFx "refs/heads/$lower")
  # grep reads all its input here (no -q), so printf never fails on a closed pipe.
  # An existing branch is the lock another run holds, unless the caller resumes its own.
  if printf '%s\n' "$refs" | grep -Fx "refs/heads/$branch" >/dev/null; then
    [ "$n" -le 1 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    [ -n "$resume" ] || mg_die "the branch $branch already exists, which is the lock (--resume opens a branch of your own); nothing made" 3
    refs=$(mg_git worktree list --porcelain) || mg_die "git could not list the worktrees; nothing changed"
    ! printf '%s\n' "$refs" | mg_lower | grep -Fx "branch refs/heads/$lower" >/dev/null ||
      mg_die "$branch is checked out in a worktree of $repo already; nothing changed"
    # Its owner, when it has one, alone resumes it; a branch with none resumes for any agent.
    own=$mg_common/$mg_owners/$branch
    if [ -e "$own" ] || [ -L "$own" ]; then
      { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
        mg_die "the owner record of $branch in $mg_common/$mg_owners cannot be read; nothing made"
      [ "$line" = "agent $agent" ] ||
        mg_die "$branch belongs to the agent ${line#agent }; taking it over is the maintainer's step; nothing made"
    fi
  else
    [ "$n" -eq 0 ] || mg_die "$branch differs only in case from an existing branch; nothing changed"
    [ -z "$resume" ] || mg_die "$branch does not exist, so there is nothing to resume; nothing made"
    new=yes
  fi

  name=${branch//\//-}
  mg_hold "$repo" "$name"
  # A new branch is made only where no branch of that name is (the empty old value), with no
  # upstream, so a branch another command made meanwhile is never taken over or deleted.
  if [ "$new" = yes ]; then
    if ! mg_git update-ref -m "mentat-git worktree: from origin/$mg_def" "refs/heads/$branch" "$oid" "" 2>/dev/null; then
      ! mg_git rev-parse -q --verify "refs/heads/$branch" >/dev/null 2>&1 ||
        mg_die "the branch $branch already exists, which is the lock (another command made it meanwhile); nothing made" 3
      mg_die "git could not make the branch $branch; nothing made"
    fi
    mg_new_ref=refs/heads/$branch mg_new_oid=$oid
    # The agent that made it owns it from now on (with the branch removed again on a failure).
    # An owner file already there is stale, its branch deleted by plain git: replaced, or with
    # no agent removed.
    own=$mg_common/$mg_owners/$branch
    if [ -n "$agent" ]; then
      { mkdir -p -- "${own%/*}" && printf 'agent %s\n' "$agent" >"$own"; } ||
        mg_die "could not record the agent $agent as the owner of $branch; nothing made"
    else
      mg_unown "$branch"
    fi
  fi
  # The agent it is made for, and its branch, which push and merge require.
  mg_put "$repo" "$name" "${agent:+agent $agent${nl}branch refs/heads/$branch}" "$branch"
  printf '%s\n' "$repo/.claude/worktrees/$name"
}

# mg_hold <repository> <folder name>: from the repository's main checkout (the current
# folder), walks down to .claude/worktrees, entering each folder on the way after checking it
# is one (no symlink) and that the folder entered is that same one (device and inode), and
# stays in the deepest that exists (mg_held, relative to the repository; mg_top is the first
# one missing). A sandbox can rename or swap these folders at any time, so from here nothing
# is reached through their paths: git makes the worktree inside the git directory, which no
# sandbox can write, and one rename relative to the folder held here puts it in place
# (mg_put). Each step is told by how deep the walk is, never by its name, which the folder
# name may equal (a branch named worktrees). Refuses a folder of that name already there.
mg_held="" mg_top=""
mg_hold() {
  local repo=$1 name=$2 p id
  mg_held="" mg_top=""
  for p in .claude worktrees "$name"; do
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then mg_top=$p; break; fi
    [ "$mg_held" != /.claude/worktrees ] || mg_die "$repo/.claude/worktrees/$name already exists; nothing changed"
    id=$(stat -f '%d %i %HT' -- "$p" 2>/dev/null) && [ "${id#* * }" = Directory ] ||
      mg_die "$repo/.claude/worktrees: $p is a symlink or not a folder; nothing changed"
    cd -P -- "$p" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ] ||
      mg_die "$repo/.claude/worktrees: $p changed while it was checked; nothing changed"
    mg_held=$mg_held/$p
  done
  [ "$(pwd -P)" = "$repo$mg_held" ] || mg_die "$repo$mg_held changed while it was checked; nothing changed"

  # The worktree is made at the same place under a folder of the run's own in the git
  # directory, on the checkout's volume, so git's record of it is named after it and one rename
  # puts it in place; mg_new_src is the folder the rename moves.
  mg_wtmp=$(mktemp -d "$mg_common/mentat-git.XXXXXX") || { mg_wtmp=""; mg_die "could not make a temporary folder in $mg_common; nothing changed"; }
  mg_new_tmpwt=$mg_wtmp/w/.claude/worktrees/$name
  mkdir -p -- "$mg_wtmp/w/.claude/worktrees" || mg_die "could not make a folder in $mg_wtmp; nothing changed"
  case "$mg_held" in
    '') mg_new_src=$mg_wtmp/w/.claude ;;
    /.claude) mg_new_src=$mg_wtmp/w/.claude/worktrees ;;
    *) mg_new_src=$mg_new_tmpwt ;;
  esac
  # git makes the records folder when there is none; removed again only while empty.
  [ -e "$mg_common/worktrees" ] || [ -L "$mg_common/worktrees" ] || mg_new_records=yes
}

# mg_put <repository> <folder name> <agent record> <commit or branch> [--detach]: after
# mg_hold, makes the worktree on the branch (or detached at the commit) in the temporary
# folder and puts it in place at <repository>/.claude/worktrees/<folder name>, with the agent
# record, when not empty, in its own record folder. Unmade on any failure (mg_cleanup).
mg_put() {
  local repo=$1 name=$2 record=$3 rev=$4 rec line id where=$1/.claude/worktrees/$2
  # git's own output and the hooks' go to standard error; standard output is the caller's. A
  # committed symlink is checked out as a plain file holding its target (core.symlinks
  # false), so nothing outside the sandbox that reads the worktree follows one out of it.
  # git makes its records folder through mg_shadow's link to it only when the folder is there.
  { [ -z "$mg_new_records" ] || mkdir -- "$mg_common/worktrees"; } ||
    mg_die "could not make $mg_common/worktrees; nothing made"
  mg_git -c core.symlinks=false worktree add -q ${5:+"$5"} -- "$mg_new_tmpwt" "$rev" >&2 ||
    mg_die "git could not make the worktree $where; nothing made"
  mg_record_of "$mg_new_tmpwt"
  [ -n "$mg_new_id" ] || mg_die "git made no record of the worktree $where; nothing made"

  # The record and the worktree's .git file name where the worktree will be, written while
  # both are inside the git directory: relative, as git wrote them, else absolute.
  rec=$mg_common/worktrees/$mg_new_id
  line=$(mg_first_line "$rec/gitdir") || line=""
  case "$line" in
    /*) printf '%s\n' "$where/.git" >"$rec/gitdir" &&
          printf 'gitdir: %s\n' "$rec" >"$mg_new_tmpwt/.git" ;;
    *) printf '../../../.claude/worktrees/%s/.git\n' "$name" >"$rec/gitdir" &&
         printf 'gitdir: ../../../.git/worktrees/%s\n' "$mg_new_id" >"$mg_new_tmpwt/.git" ;;
  esac || mg_die "could not record where the worktree $where goes; nothing made"
  # The worktree keeps core.symlinks false in its own config, in its record folder, so git
  # there sees those plain files as the symlinks committed and a commit keeps them so.
  git config --file "$rec/config.worktree" core.symlinks false ||
    mg_die "could not set core.symlinks for the worktree $where; nothing made"
  # The agent record goes with the worktree's own record (mg_unmake, git worktree remove).
  if [ -n "$record" ]; then
    printf '%s\n' "$record" >"$rec/$mg_agent_file" ||
      mg_die "could not record the agent for the worktree $where; nothing made"
  fi
  # git reads a worktree's own config only with extensions.worktreeConfig in the repository's,
  # set before the worktree is in place, so a failure here unmakes it.
  if ! mg_config "$mg_cfg_repo" extensions.worktreeconfig --type=bool || [ "$mg_val" != true ]; then
    git config --file "$mg_common/config" extensions.worktreeConfig true ||
      mg_die "could not set extensions.worktreeConfig in $mg_common/config for the worktree $where; nothing made"
  fi

  # The rename: mv into the held folder (.) moves the source to ./<its name> with one
  # rename(2), which follows no symlink there and fails where anything but an empty folder
  # is. Done when the source is gone from the temporary folder; then the folder held must
  # still be the one checked, and the moved folder the one git made, or it is moved back.
  id=$(stat -f '%d %i' -- "$mg_new_src") || mg_die "could not read $mg_new_src; nothing made"
  mg_new_moving=yes
  mv -f -- "$mg_new_src" . 2>/dev/null
  { [ ! -e "$mg_new_src" ] && [ ! -L "$mg_new_src" ]; } ||
    mg_die "could not put the worktree in place at $where (something was made on the way meanwhile); nothing made"
  if [ "$(pwd -P)" != "$repo$mg_held" ] || [ "$(stat -f '%d %i' -- "$mg_top" 2>/dev/null)" != "$id" ]; then
    mv -f -- "$mg_top" "${mg_new_src%/*}" 2>/dev/null
    mg_die "$repo$mg_held changed while the worktree was made; nothing made"
  fi
  mg_new_src="" mg_new_ref="" mg_new_oid=""
  mg_cleanup
}

# mg_keep_objects: moves the loose objects the quarantine holds into the repository's objects,
# leaving any it has already.
mg_keep_objects() {
  local f d
  for f in "$mg_tmp/objects"/[0-9a-f][0-9a-f]/*; do
    [ -f "$f" ] || continue
    d=${f%/*}
    d=$mg_common/objects/${d##*/}
    { [ -d "$d" ] || mkdir -- "$d"; } && { [ -e "$d/${f##*/}" ] || mv -- "$f" "$d/"; } || return 1
  done
}

# mg_combine <account home> <agent> <base> [<head>...]: makes a worktree for the combined test,
# in the repository's .claude/worktrees folder, detached at the base the caller pinned (a
# commit origin's default branch as last fetched contains) with each head merged in order,
# from git objects alone (merge-tree and commit-tree, git's work tree an empty folder of the
# run's own), as mentat worktree merge makes the combined commit: a head that conflicts is left
# out, said to conflict with the base alone or only with the heads before it. No branch moves,
# and nothing is pushed.
mg_combine() {
  local home=$1 agent=$2 base=$3 here repo cur h report="" name
  shift 3
  mg_nothing="nothing made"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing made"
  for h in "$base" "$@"; do
    mg_oid "$h" || mg_die "the base and each head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing made"
  done
  # The repository, found as worktree finds it.
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_default "the base is on it"
  for h in "$base" "$@"; do
    [ "$(mg_git cat-file -t "$h" 2>/dev/null)" = commit ] || mg_die "$h is not a commit in $repo; nothing made"
  done
  mg_git merge-base --is-ancestor "$base" "refs/remotes/origin/$mg_def" 2>/dev/null ||
    mg_die "$base is not on origin/$mg_def as last fetched; nothing made"

  # Its folder is named after the temporary folder's random suffix, so each run makes a new
  # one; the way to it is checked first, so a refusal there leaves no object behind either.
  name=combined-${mg_tmp##*.}
  mg_hold "$repo" "$name"

  # The merges, in a quarantine until the worktree is made. Each head is checked against the
  # base alone first, so one that conflicts with it is said so even when it would merge onto
  # the heads before it.
  mkdir -- "$mg_tmp/e" || mg_die "could not make a folder in $mg_tmp; nothing made"
  mg_quarantine
  mg_args=(-C "$mg_tmp/e")
  cur=$base
  for h in "$@"; do
    if [ "$cur" != "$base" ] && ! GIT_WORK_TREE=$mg_tmp/e GIT_INDEX_FILE=$mg_tmp/e.index mg_merge_tree "$base" "$h"; then
      report="${report}left out $h: conflicts with the base alone in $mg_paths"$'\n'
      continue
    fi
    if ! GIT_WORK_TREE=$mg_tmp/e GIT_INDEX_FILE=$mg_tmp/e.index mg_merge_tree "$cur" "$h"; then
      if [ "$cur" = "$base" ]; then
        report="${report}left out $h: conflicts with the base alone in $mg_paths"$'\n'
      else
        report="${report}left out $h: conflicts only with heads before it in $mg_paths"$'\n'
      fi
      continue
    fi
    { cur=$(GIT_AUTHOR_NAME=mentat GIT_AUTHOR_EMAIL=mentat@localhost.invalid GIT_COMMITTER_NAME=mentat \
      GIT_COMMITTER_EMAIL=mentat@localhost.invalid mg_git commit-tree "$mg_tree" -p "$cur" -p "$h" \
      -m "mentat combined test: merge $h" </dev/null) && mg_oid "$cur"; } ||
      mg_die "git could not make the combined commit for $h; nothing made"
    report="${report}merged $h"$'\n'
  done
  mg_args=()
  mg_unquarantine
  mg_keep_objects || mg_die "could not move the combined commit's objects into $mg_common/objects; nothing made"

  mg_put "$repo" "$name" "agent $agent"$'\n'"detached $cur" "$cur" --detach
  printf 'base %s\n%scombined %s\nworktree %s\n' "$base" "$report" "$cur" "$repo/.claude/worktrees/$name"
}

# --- remove and cleanup ---
# A worktree is removed the way worktree puts one in place, in reverse: from the worktrees
# folder held (mg_enter), one rename moves its folder into a folder of the run's own in the git
# directory, which no sandbox can write, and only there is its status read and its files
# removed, so nothing a sandbox swaps or links meanwhile is followed out of the repository.

# mg_held_rm: that folder, which mg_cleanup removes only while empty; mg_wt_name: the worktree's
# folder name in it.
mg_held_rm="" mg_wt_name=""

# mg_enter <folder>: enters the folder, named in the current folder, after checking it is one (no
# symlink) and that the folder entered is that same one (device and inode), as mg_hold does.
mg_enter() {
  local id
  id=$(stat -f '%d %i %HT' -- "$1" 2>/dev/null) && [ "${id#* * }" = Directory ] &&
    cd -P -- "$1" 2>/dev/null && [ "$(stat -f '%d %i %HT' . 2>/dev/null)" = "$id" ]
}

# mg_put_back <why>: moves what mg_remove moved into mg_held_rm back to its name in the worktrees
# folder held (the current folder), with one rename that follows no symlink and fails where
# anything but an empty folder is, then refuses with why. What cannot go back is left where it
# is held, and named.
mg_put_back() {
  local p=$mg_held_rm/$mg_wt_name
  if [ -e "$p" ] || [ -L "$p" ]; then
    mv -f -- "$p" . 2>/dev/null
    if [ -e "$p" ] || [ -L "$p" ]; then
      mg_held_rm=""
      mg_die "$1, and something took its name meanwhile, so it could not be put back: it is in $p"
    fi
  fi
  mg_die "$1; $mg_nothing"
}

# mg_populated <path in the index>: whether the held worktree has anything at the path but an
# empty folder, walking its folders from the root by lookups that follow no symlink, so names
# match as the volume matches them; a folder missing on the way is nothing there.
mg_populated() {
  local rest=$1 p=$mg_held_rm/$mg_wt_name c e
  while :; do
    c=${rest%%/*}
    case "$c" in '' | . | ..) return 0 ;; esac
    p=$p/$c
    [ -e "$p" ] || [ -h "$p" ] || return 1
    { [ -d "$p" ] && [ ! -h "$p" ]; } || return 0
    [ "$c" != "$rest" ] || break
    rest=${rest#*/}
  done
  for e in "$p"/* "$p"/.[!.]* "$p"/..?*; do
    if [ -e "$e" ] || [ -h "$e" ]; then return 0; fi
  done
  return 1
}

# mg_remove <account home> <worktree> <agent> [--ignored]: removes a worktree the gate made for
# the agent (its own record names the agent, and its branch or, for combine's, the commit it is
# detached at), never forcing: one a host has locked (git worktree lock) or whose status lists
# anything but its .mentat-stage folder (with --ignored, ignored files too) is kept. Its record
# goes with it; its branch, and the branch's owner, stay. Refusals end with mg_nothing.
mg_remove() {
  local home=$1 agent=$3 ignored=${4:-} id repo st line bad
  mg_target "$home" "$2"
  id=$(stat -f '%d %i' . 2>/dev/null) || mg_die "could not read $mg_wt; $mg_nothing"
  [ -n "$mg_tmp" ] || mg_env
  export GIT_DIR=$mg_gitdir GIT_WORK_TREE=.
  mg_check_repo
  mg_agent_tie "$agent" detached
  if [ -e "$mg_gitdir/locked" ]; then
    line=$(mg_first_line "$mg_gitdir/locked") || line=""
    mg_die "$mg_wt is locked (git worktree lock${line:+: $line}), as a host locks the worktree its agent runs in; kept it; $mg_nothing"
  fi

  repo=${mg_common%/.git} mg_wt_name=${mg_wt##*/}
  { cd -P -- "$repo" 2>/dev/null && [ "$(pwd -P)" = "$repo" ] && mg_enter .claude && mg_enter worktrees &&
    [ "$(pwd -P)" = "$repo/.claude/worktrees" ]; } ||
    mg_die "$repo/.claude/worktrees: a folder on the way is a symlink or not a folder, or changed while it was checked; $mg_nothing"
  [ "$(stat -f '%d %i %HT' -- "$mg_wt_name" 2>/dev/null)" = "$id Directory" ] ||
    mg_die "$mg_wt changed while it was checked; $mg_nothing"
  mg_held_rm=$(mktemp -d "$mg_common/mentat-remove.XXXXXX") || { mg_held_rm=""; mg_die "could not make a folder in $mg_common; $mg_nothing"; }
  # From the move on, an interrupt waits, so the worktree is left held only by a failure that
  # names it.
  trap '' INT TERM HUP
  mv -f -- "$mg_wt_name" "$mg_held_rm/" 2>/dev/null
  [ "$(stat -f '%d %i %HT' -- "$mg_held_rm/$mg_wt_name" 2>/dev/null)" = "$id Directory" ] ||
    mg_put_back "$mg_wt changed while it was checked"

  # Before git reads anything there: git opens each folder's .gitignore, .gitattributes and
  # .gitmodules following symlinks, and reads a .git it meets below the root, by names the volume
  # matches as it matches them (in any case, or with a long s for s, on macOS's default volume).
  # So each folder, found by a walk that follows no symlink (find -P, which opens no file), is
  # asked for those names through the volume's own lookups, and any there is refused unless it is
  # a regular file of its own; any .git below the root is refused.
  # shellcheck disable=SC2016 # The lookup loop's own code, which its shell expands.
  (cd -P -- "$mg_held_rm/$mg_wt_name" 2>/dev/null && find -P . -type d -exec /bin/sh -c '
    for d; do
      for n in .gitignore .gitattributes .gitmodules .git; do
        [ "$d/$n" != ./.git ] || continue
        if [ -e "$d/$n" ] || [ -h "$d/$n" ]; then printf "%s\0" "$d/$n"; fi
      done
    done' sh {} + 2>/dev/null) >"$mg_tmp/found" || mg_put_back "could not list the folders of $mg_wt"
  while IFS= read -r -d '' bad; do
    case "$bad" in */.git) ;; *)
      [ "$(stat -f '%HT %l' -- "$mg_held_rm/$mg_wt_name/$bad" 2>/dev/null)" != "Regular File 1" ] || continue ;;
    esac
    mg_put_back "$mg_wt holds $bad, which mentat-git does not let git read (an ignore, attributes or .gitmodules file that is not a regular file of its own, or a .git below its root, in any spelling the volume matches); kept it"
  done <"$mg_tmp/found"
  # Submodules are not entered, as git would run in a folder whose .git the sandbox wrote, so the
  # folder at each tracked submodule path, its paths read from the index NUL-delimited, must be
  # empty or missing.
  mg_git ls-files -s -z >"$mg_tmp/index-entries" 2>/dev/null || mg_put_back "git could not list the submodules of $mg_wt"
  while IFS= read -r -d '' line; do
    case "$line" in "160000 "*) ;; *) continue ;; esac
    ! mg_populated "${line#*$'\t'}" ||
      mg_put_back "$mg_wt has files in the submodule folder ${line#*$'\t'}, or something else at its path, which git status does not show; kept it"
  done <"$mg_tmp/index-entries"
  # Every untracked file shown, whatever the repository's config says, and no ignore or
  # attributes file read from a path the config names.
  st=$(cd -P -- "$mg_held_rm/$mg_wt_name" 2>/dev/null &&
    mg_git -c core.excludesFile=/dev/null -c core.attributesFile=/dev/null --no-optional-locks status --porcelain \
      --untracked-files=all --ignore-submodules=all ${ignored:+--ignored} -- . ':(top,exclude).mentat-stage' \
      2>"$mg_tmp/status-errors") || {
    cat -- "$mg_tmp/status-errors" >&2
    mg_put_back "git could not read the status of $mg_wt (git's error above)"
  }
  [ -z "$st" ] || mg_put_back "$mg_wt is not clean (git status${ignored:+ $ignored} lists:"$'\n'"$st"$'\n'"); kept it"
  rm -rf -- "$mg_held_rm" 2>/dev/null ||
    mg_die "could not remove all of the files of $mg_wt: what is left is in $mg_held_rm, and its record $mg_gitdir is kept"
  mg_held_rm=""
  rm -rf -- "$mg_gitdir" || mg_die "removed the files of $mg_wt, but not its record $mg_gitdir"
  rmdir -- "$mg_common/worktrees" 2>/dev/null
}

# mg_remove_cmd <account home> <worktree> <agent>: mentat-git remove.
mg_remove_cmd() {
  mg_nothing="nothing removed"
  mg_remove "$1" "$2" "$3"
  mg_cleanup
  printf 'mentat-git: removed the worktree %s%s\n' "$mg_wt" "${mg_branch:+, keeping its branch $mg_branch}"
}

# mg_read_helpers <agent>: writes the token helpers cleanup gives Mentat's GitHub transport. The
# read helper (mg_helper) prints curl's Authorization header with the read-only token in the
# agent's Keychain item, which it reads at each request with no HOME, as fetch's credential
# helper reads it, so the token is in no file, argument or environment variable; the publish
# helper refuses, so nothing is written.
mg_read_helpers() {
  mg_helper=$mg_tmp/read-token-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf '[ "$1" = header ] || exit 1\n'
    printf 'token=$(unset HOME; security find-generic-password -s %s -a %s -w 2>/dev/null) || exit 1\n' \
      "$(mg_sq "$mg_keychain_service")" "$(mg_sq "$1")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 1 ;; esac\n'
    printf 'printf '"'"'Authorization: Bearer %%s\\n'"'"' "$token"\n'
  } >"$mg_helper" || mg_die "could not write the token helpers in $mg_tmp; nothing changed"
  printf '#!/bin/sh\nexit 1\n' >"$mg_tmp/no-writes" || mg_die "could not write the token helpers in $mg_tmp; nothing changed"
  chmod 700 "$mg_helper" "$mg_tmp/no-writes" || mg_die "could not make the token helpers in $mg_tmp runnable; nothing changed"
}

# mg_after_merge <account home> <pull request> <branch> <agent>: mentat-git cleanup, which does
# what mentat worktree cleanup does, with every check made before anything changes.
mg_after_merge() {
  local home=$1 n=$2 branch=$3 agent=$4 here repo lower own line json state head_name head_oid tip list l path="" wt=""
  mg_nothing="nothing changed"
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || mg_die "$mg_usage" 64
  mg_default "$branch is it"
  lower=$(printf '%s' "$branch" | mg_lower)
  case "$lower" in main | master | "$(printf '%s' "$mg_def" | mg_lower)")
    mg_die "$branch is origin's default branch or main or master; nothing changed" ;;
  esac
  mg_origin
  # The branch's owner, when it has one, alone cleans it up.
  own=$mg_common/$mg_owners/$branch
  if [ -e "$own" ] || [ -L "$own" ]; then
    { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
      mg_die "the owner record of $branch in $mg_common/$mg_owners cannot be read; nothing changed"
    [ "$line" = "agent $agent" ] || mg_die "$branch belongs to the agent ${line#agent }, whose cleanup it is; nothing changed"
  fi
  for l in curl security; do
    command -v "$l" >/dev/null 2>&1 || mg_die "$l is not on mentat-git's fixed PATH ($PATH); nothing changed"
  done

  # The pull request: one read, through the transport with the read-only token. A failed or
  # unusable read is not "not merged".
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_read_helpers "$agent"
  github_use_tokens "$mg_helper" "$mg_tmp/no-writes" "$home" ||
    mg_die "could not select the read-only token for Mentat's GitHub transport; nothing changed"
  if ! json=$(gh_call pr view "$n" -R "$mg_slug" --json state,headRefName,headRefOid) ||
    ! state=$(printf '%s' "$json" | jq -er '.state | strings' 2>/dev/null) ||
    ! head_name=$(printf '%s' "$json" | jq -er '.headRefName | strings' 2>/dev/null) ||
    ! head_oid=$(printf '%s' "$json" | jq -er '.headRefOid | strings' 2>/dev/null) || ! mg_oid "$head_oid"; then
    mg_die "could not read pull request #$n of $mg_slug with the read-only token in $mg_item (the line above says why: a 401 is a token rejected or expired, a failed request may be a missing item), or there is no such pull request; nothing changed" 2
  fi
  [ "$state" = MERGED ] || mg_die "pull request #$n is not merged (its state is $state); nothing changed"
  [ "$head_name" = "$branch" ] || mg_die "pull request #$n's head branch is $head_name, not $branch; nothing changed"
  # The local branch, when it exists, is the pull request's head.
  tip=$(mg_git rev-parse -q --verify "refs/heads/$branch^{commit}" 2>/dev/null) || tip=""
  [ -z "$tip" ] || [ "$tip" = "$head_oid" ] ||
    mg_die "pull request #$n's head is $head_oid, but branch $branch is at $tip; nothing changed"

  # The worktree on the branch, if any, from git's list.
  # git lists the main checkout first, by the common directory it reads (mg_shadow), so the
  # first entry counts as $repo.
  list=$(mg_git worktree list --porcelain) || mg_die "git could not list the worktrees; nothing changed"
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) if [ -z "$path" ]; then path=$repo; else path=${l#worktree }; fi ;;
      "branch "*) [ "${l#branch }" != "refs/heads/$branch" ] || wt=$path ;;
    esac
  done <<<"$list"
  [ "$wt" != "$repo" ] || mg_die "the main checkout $repo is on $branch; nothing changed"
  if [ -z "$tip" ] && [ -z "$wt" ]; then
    mg_unown "$branch"
    mg_cleanup
    printf 'mentat-git: nothing to remove: branch %s is gone and no worktree has it; pull request #%s merged\n' "$branch" "$n"
    return 0
  fi
  if [ -n "$wt" ]; then
    mg_remove "$home" "$wt" "$agent" --ignored
    printf 'mentat-git: removed the worktree %s\n' "$mg_wt"
    export GIT_DIR=$mg_common
  fi
  # Only from the commit checked: an empty old value would delete it unchecked.
  if [ -n "$tip" ]; then
    mg_git update-ref -m "mentat-git cleanup: pull request #$n merged" -d "refs/heads/$branch" "$tip" 2>"$mg_tmp/delete-errors" || {
      cat -- "$mg_tmp/delete-errors" >&2
      mg_die "could not delete branch $branch (git's error above); branch $branch is left"
    }
  fi
  mg_unown "$branch"
  mg_cleanup
  printf 'mentat-git: deleted branch %s (the remote branch is left alone)\n' "$branch"
}


# mg_sq <text>: prints the text single-quoted for sh.
mg_sq() {
  local s=$1 out=""
  while :; do
    case "$s" in
      *\'*) out="$out${s%%\'*}'\\''"; s=${s#*\'} ;;
      *) out="$out$s"; break ;;
    esac
  done
  printf "'%s'" "$out"
}

# mg_valid_agent <name>: whether the name can be an agent's: 1 to 64 letters, digits, ., _
# and -, starting with a letter or digit.
mg_valid_agent() {
  case "$1" in '' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}

# mg_origin: sets mg_slug to origin's github.com repository (owner/name), from origin's URL
# in the repository's config read as data, taking https://github.com/, ssh://git@github.com/
# and git@github.com: URLs as mentat publish does. Refuses any other origin, and a
# url.<base>.insteadOf or pushInsteadOf in the repository's config whose base starts the
# https URL fetched, as git would rewrite even that explicit URL, or origin's URL as configured.
mg_slug=""
# How a refusal from here on ends: what was not done.
mg_nothing="nothing fetched"
mg_origin() {
  local url rest owner name f n entries entry bad
  mg_slug=""
  if mg_config "$mg_cfg_wt" remote.origin.url || mg_config "$mg_cfg_repo" remote.origin.url; then
    url=$mg_val
  else
    mg_die "the repository has no origin URL; $mg_nothing"
  fi
  # Neither origin's URL nor a rewrite's base is printed: either can hold a user name and token.
  bad="origin's URL is not a github.com repository as owner/name (https://github.com/, ssh://git@github.com/ or git@github.com:, then owner/name and nothing else); $mg_nothing"
  case "$url" in
    https://github.com/*) rest=${url#https://github.com/} ;;
    ssh://git@github.com/*) rest=${url#ssh://git@github.com/} ;;
    git@github.com:*) rest=${url#git@github.com:} ;;
    *) mg_die "$bad" ;;
  esac
  rest=${rest%/}
  rest=${rest%.git}
  case "$rest" in */*/* | */ | /*) mg_die "$bad" ;; */*) ;; *) mg_die "$bad" ;; esac
  owner=${rest%%/*} name=${rest#*/}
  case "$owner" in '' | -* | *- | *[!A-Za-z0-9-]*) mg_die "$bad" ;; esac
  case "$name" in '' | . | .. | *[!A-Za-z0-9._-]*) mg_die "$bad" ;; esac
  mg_slug=$owner/$name
  for f in "$mg_cfg_repo" "$mg_cfg_wt"; do
    [ -f "$f" ] || continue
    n=$(mg_cfg_name "$f")
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^url\..*\.(insteadof|pushinsteadof)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $n; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      case "https://github.com/$mg_slug.git" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites https://github.com/$mg_slug.git with a url.<base>.insteadOf or pushInsteadOf in $n; $mg_nothing" ;;
      esac
      case "$url" in "${entry#*$'\t'}"*)
        mg_die "the repository's config rewrites origin's URL with a url.<base>.insteadOf or pushInsteadOf in $n; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_no_http_credential: refuses a repository whose config sets an HTTP header or cookie file,
# plain or for a URL, which git would send to github.com beside the token; refused rather
# than cleared, as a header for a URL may outrank one reset on the command line.
mg_no_http_credential() {
  local f n entries entry
  for f in "$mg_cfg_repo" "$mg_cfg_wt"; do
    [ -f "$f" ] || continue
    n=$(mg_cfg_name "$f")
    entries=$(git config --file "$f" --no-includes -z --get-regexp '^http\.(.*\.)?(extraheader|cookiefile)$' 2>/dev/null | tr '\0\n' '\n\t')
    case "$?" in 0 | 1) ;; *) mg_die "could not read $n; $mg_nothing" ;; esac
    while IFS= read -r entry; do
      case "${entry%%$'\t'*}" in
        *.extraheader) mg_die "the repository's config sets an HTTP header (http.extraHeader) in $n, which mentat-git refuses; $mg_nothing" ;;
        *.cookiefile) mg_die "the repository's config sets an HTTP cookie file (http.cookieFile) in $n, which mentat-git refuses; $mg_nothing" ;;
      esac
    done <<<"$entries"
  done
}

# mg_fetch_failed <what git was doing>: refuses after git could not read origin, with a line
# naming the agent's Keychain item, told by what github.com asked of the credential helper.
mg_item=""
mg_fetch_failed() {
  if [ -e "$mg_tmp/offered" ]; then
    mg_die "github.com refused the read-only token in $mg_item while git $1 (the token is rejected or expired, or cannot read $mg_slug); nothing fetched"
  elif [ -e "$mg_tmp/asked" ]; then
    mg_die "github.com asked for a credential for $mg_slug (a private repository) while git $1, and $mg_item is missing or holds no token; nothing fetched"
  fi
  mg_die "git could not reach $mg_slug on github.com while it $1, and github.com did not ask for the token in $mg_item (git's error above); nothing fetched"
}

mg_fetch() {
  local home=$1 agent=$2 here repo url advert def cur
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing changed"
  mg_checkout_holding "$home" "$here"
  repo=$mg_found
  mg_repo "$home" "$repo"
  mg_common=$repo/.git mg_gitdir=$repo/.git
  mg_env
  mg_check_repo
  mg_origin
  mg_no_http_credential
  url=https://github.com/$mg_slug.git
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_fetch_helper "$agent"

  # Origin's default branch, as github.com reports it.
  advert=$(mg_git ls-remote --symref "$url" HEAD) || mg_fetch_failed "read origin's default branch"
  def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -z "$def" ] || ! mg_git check-ref-format "refs/heads/$def" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug (it may have no branches); nothing fetched"
  fi

  # Branches only, into origin's remote-tracking refs, all or none, pruning those of branches
  # github.com no longer has; git's output to standard error.
  mg_git fetch --atomic --prune --no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance \
    "$url" '+refs/heads/*:refs/remotes/origin/*' >&2 || mg_fetch_failed "fetched its branches"
  mg_git rev-parse -q --verify "refs/remotes/origin/$def^{commit}" >/dev/null ||
    mg_die "fetched $mg_slug, but not its default branch $def, so origin's default branch is not recorded"
  cur=$(mg_git symbolic-ref -q refs/remotes/origin/HEAD) || cur=""
  if [ "$cur" != "refs/remotes/origin/$def" ]; then
    mg_git symbolic-ref -m "mentat-git fetch: origin's default branch" refs/remotes/origin/HEAD "refs/remotes/origin/$def" ||
      mg_die "fetched $mg_slug, but could not record its default branch $def as origin/HEAD"
  fi
  mg_cleanup
  printf 'mentat-git: fetched %s into refs/remotes/origin/, its default branch %s\n' "$mg_slug" "$def"
}

# mg_fetch_helper <agent>: writes git's credential helper into the temporary folder and sets
# mg_args so mg_git fetches with it alone: for https github.com alone, it reads the agent's
# read-only token from the Keychain, with no HOME so security finds the account's own
# keychains, and gives it to git through git's pipe, so the token is in no file, argument or
# environment variable. It notes that it was asked, and that it gave a token, for
# mg_fetch_failed.
mg_fetch_helper() {
  local agent=$1 helper=$mg_tmp/credential-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf '[ "$1" = get ] || exit 0\n'
    printf 'protocol="" host=""\n'
    printf 'while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '  case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf 'done\n'
    printf '[ "$protocol" = https ] && [ "$host" = github.com ] || exit 0\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/asked")"
    printf 'token=$(unset HOME; security find-generic-password -s %s -a %s -w 2>/dev/null) || exit 0\n' \
      "$(mg_sq "$mg_keychain_service")" "$(mg_sq "$agent")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 0 ;; esac\n'
    printf ': >%s\n' "$(mg_sq "$mg_tmp/offered")"
    printf 'printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token"\n'
  } >"$helper" || mg_die "could not write the credential helper in $mg_tmp; nothing fetched"
  chmod 700 "$helper" || mg_die "could not make the credential helper in $mg_tmp runnable; nothing fetched"
  # No other helper: none from the repository's config (mg_check_repo refuses one), and git
  # reads neither the user's nor the system's config here.
  mg_args=(-c credential.helper= -c "credential.helper=!$(mg_sq "$helper")"
    -c fetch.recurseSubmodules=false -c submodule.recurse=false -c fetch.writeCommitGraph=false)
}

# --- push and pull request writes ---
# It pushes an agent's branch with the publisher token of mentat publish, so it crosses the
# same boundary as the rest (docs/adr/0021-mentat-git-publish-crosses-the-same-boundary.md):
# its word list comes from the account's own home, its worktree, agent and branch from the git
# directory, its target is a repository github.com reports the publisher token can push to,
# and its token reaches git and curl only through a pipe. The public-text check and the
# pre-push hook's secret scan stay nets for mistakes.

mg_publish_service=mentat-publish-github
mg_home="" mg_branch="" mg_helper="" mg_dry=""
mg_repo_read="" mg_private="" mg_default_branch=""
mg_body_max=65536 mg_title_max=256 mg_body=""

# mg_publish_lists <account home>: checks the private word list in the account's own home
# (never $HOME), before anything else: no git runs, no other list is read and no temporary
# file is made. Refuses (exits) when it is missing or unreadable; an empty one is allowed.
mg_publish_lists() {
  # shellcheck disable=SC2088 # The path as the user writes it, for messages.
  local words=$1/.config/mentat/private-words wlabel='~/.config/mentat/private-words'
  { [ -e "$words" ] || [ -L "$words" ]; } ||
    mg_die "$wlabel is missing in the account's home, so the public-text check cannot run (an empty file is enough); nothing sent"
  if ! { [ -f "$words" ] && [ -r "$words" ] && head -c 1 "$words" >/dev/null 2>&1; }; then
    mg_die "$wlabel is unreadable; nothing sent"
  fi
}

# mg_can_push: refuses unless github.com, read through the transport with the publisher token
# (selected first by github_use_tokens), reports that token can push to origin's repository
# (mg_slug): .permissions.push of GET repos/<owner>/<name>. So mentat-git writes only to a
# repository the publishing account may push to, never a clone or fork of another's.
mg_can_push() {
  gh_can_push "$mg_slug" ||
    mg_die "github.com does not report that the publisher token in the Keychain item of service $mg_publish_service can push to $mg_slug (the line above says why), so mentat-git writes nothing there; nothing sent"
}

# mg_agent_tie <agent> [detached]: refuses unless the worktree's own record in the git directory
# names the agent (mentat-git worktree --agent wrote it) and the branch the worktree is on now,
# or, given detached, the commit a combined-test worktree (combine) is still detached at. Sets
# mg_branch to that branch, empty for a detached one. Its refusals end with mg_nothing.
mg_agent_tie() {
  local rec=$mg_gitdir/$mg_agent_file a="" b="" cur
  [ -f "$rec" ] && [ ! -L "$rec" ] ||
    mg_die "$mg_wt has no record of the agent it was made for (mentat-git worktree <branch> --agent <name> makes one); $mg_nothing"
  { IFS= read -r a; IFS= read -r b; } <"$rec" 2>/dev/null || :
  [ "$a" = "agent $1" ] || mg_die "$mg_wt was not made for the agent $1; $mg_nothing"
  mg_branch=""
  if [ -n "${2:-}" ] && [ "${b%% *}" = detached ]; then
    ! mg_git symbolic-ref -q HEAD >/dev/null && [ "$(mg_git rev-parse -q --verify HEAD)" = "${b#detached }" ] ||
      mg_die "$mg_wt is not detached at the commit recorded for it; $mg_nothing"
    return 0
  fi
  cur=$(mg_git symbolic-ref -q HEAD) || mg_die "$mg_wt is not on a branch; $mg_nothing"
  [ "$b" = "branch $cur" ] || mg_die "$mg_wt is on ${cur#refs/heads/}, not the branch recorded for it; $mg_nothing"
  mg_branch=${cur#refs/heads/}
}

# mg_publish_helper: writes the token helper into the temporary folder. At each request it
# reads the token from the Keychain item itself, with no HOME so security finds the
# account's own keychains, and prints it to its pipe alone: with "get", git's credential
# protocol for https github.com only; with "header", curl's Authorization header; with
# "check", nothing. So the token is in no file, argument or environment variable. It exits 1
# when the item is missing, unreadable or holds anything but a token.
mg_publish_helper() {
  mg_helper=$mg_tmp/token-helper
  # shellcheck disable=SC2016 # The helper's own code, which its shell expands.
  {
    printf '#!/bin/sh\n'
    printf 'case $1 in\n'
    printf '  get)\n'
    printf '    protocol="" host=""\n'
    printf '    while IFS= read -r line && [ -n "$line" ]; do\n'
    printf '      case $line in protocol=*) protocol=${line#protocol=} ;; host=*) host=${line#host=} ;; esac\n'
    printf '    done\n'
    printf '    [ "$protocol" = https ] && [ "$host" = github.com ] || exit 0 ;;\n'
    printf '  header | check) ;;\n'
    printf '  *) exit 0 ;;\n'
    printf 'esac\n'
    printf 'token=$(unset HOME; security find-generic-password -s %s -w 2>/dev/null) || exit 1\n' "$(mg_sq "$mg_publish_service")"
    printf 'case $token in "" | *[!A-Za-z0-9_]*) exit 1 ;; esac\n'
    printf 'case $1 in\n'
    printf '  get) printf '"'"'username=x-access-token\\npassword=%%s\\n'"'"' "$token" ;;\n'
    printf '  header) printf '"'"'Authorization: Bearer %%s\\n'"'"' "$token" ;;\n'
    printf 'esac\n'
  } >"$mg_helper" || mg_die "could not write the token helper in $mg_tmp; nothing sent"
  chmod 700 "$mg_helper" || mg_die "could not make the token helper in $mg_tmp runnable; nothing sent"
}

# mg_gh <what it was doing> <gh arguments>...: one request through Mentat's GitHub transport
# with the token, its output in $mg_tmp/reply. Refuses when it fails, naming the item, after
# the transport's own line saying why (GitHub's message and HTTP status).
mg_gh() {
  local what=$1
  shift
  gh_call "$@" >"$mg_tmp/reply" ||
    mg_die "github.com could not $what with the token in $mg_item (the line above says why: a 401 is a token rejected or expired); nothing sent"
}

# mg_read_repo: reads the repository once, into mg_private ("true" only when GitHub says
# so) and mg_default_branch.
mg_read_repo() {
  [ -z "$mg_repo_read" ] || return 0
  mg_gh "read $mg_slug" repo view "$mg_slug" --json isPrivate,defaultBranchRef
  mg_private=$(jq -r 'if type == "object" and .isPrivate == true then "true" else "false" end' "$mg_tmp/reply" 2>/dev/null) || mg_private=""
  mg_default_branch=$(jq -r 'if type == "object" and (.defaultBranchRef.name | type) == "string" then .defaultBranchRef.name else empty end' "$mg_tmp/reply" 2>/dev/null) ||
    mg_default_branch=""
  mg_repo_read=yes
}

# mg_public <what> <text>: the strict public-text check, with the account's own home, as
# mentat publish makes it: a hit passes only when GitHub reports the repository private.
mg_public() {
  local hit rc=0
  hit=$(public_text_match "$mg_home" "$2" strict) || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    2) mg_die "$1 could not be checked, as ~/.config/mentat/private-words is unreadable; nothing sent" ;;
    *) mg_die "$1 could not be checked (the public-text check failed); nothing sent" ;;
  esac
  mg_read_repo
  [ "$mg_private" != true ] || return 0
  mg_die "$1 for a public repository holds $hit; nothing sent"
}

# mg_not_default <origin's default branch>: refuses when the worktree's branch is it, main or
# master, in any case.
mg_not_default() {
  local lower def
  lower=$(printf '%s' "$mg_branch" | mg_lower) def=$(printf '%s' "$1" | mg_lower)
  case "$lower" in main | master | "$def")
    mg_die "$mg_branch is origin's default branch $1 (or main or master), which mentat-git never publishes; nothing sent" ;;
  esac
}

# mg_workflow_refused <a workflow file the push changes>: refuses the push for the token's
# missing workflow scope.
mg_workflow_refused() {
  mg_die "$mg_branch changes a workflow file (${1:-under .github/workflows}), and the token in $mg_item lacks the workflow scope github.com needs to take it; give that token the workflow scope, or leave the change to the maintainer; nothing pushed"
}

# mg_workflow_scope <a workflow file the push changes>: reads the token's scopes, which
# github.com names in X-OAuth-Scopes for a classic token, through the transport, and refuses
# when they lack workflow. A reply with no such header (a fine-grained token's) refuses
# nothing here: github.com's own refusal of the push says so (mg_publish_push).
mg_workflow_scope() {
  local scopes
  mg_gh "read the token's scopes" api -i user
  # The headers end at the first blank line; "has:" marks a header present, even empty.
  scopes=$(tr -d '\r' <"$mg_tmp/reply" | awk '/^$/ { exit } tolower($0) ~ /^x-oauth-scopes:/ { sub(/^[^:]*:[ \t]*/, ""); print "has:" $0; exit }')
  [ -n "$scopes" ] || return 0
  printf '%s\n' "${scopes#has:}" | tr ',' '\n' | tr -d ' \t' | grep -qx workflow || mg_workflow_refused "$1"
}

mg_publish_push() {
  local url=https://github.com/$mg_slug.git lsha advert def rsha have msgs params wf zero=0000000000000000000000000000000000000000
  lsha=$(mg_git rev-parse -q --verify "refs/heads/$mg_branch^{commit}") || mg_die "$mg_branch has no commit; nothing sent"
  # The commit pushed is the one checked here, so a branch that moves later changes nothing sent.
  [ "$lsha" = "$mg_expect" ] || mg_die "$mg_branch is at $lsha, not the head $mg_expect (it moved; read it again); nothing sent"
  mg_public "the branch name" "$mg_branch"

  # Origin's branches and default branch, read live from github.com with the token.
  advert=$(mg_git ls-remote --symref "$url") ||
    mg_die "git could not read the branches of $mg_slug on github.com with the token in $mg_item (git's error above); nothing sent"
  def=$(printf '%s\n' "$advert" | awk '$1 == "ref:" && $3 == "HEAD" && sub(/^refs\/heads\//, "", $2) { print $2; exit }')
  if [ -z "$def" ] || ! mg_git check-ref-format "refs/heads/$def" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug (it may have no branches, so this push would make one); nothing sent"
  fi
  mg_not_default "$def"
  # Fast-forward only: the branch on github.com, when there is one, must be in this one.
  rsha=$(printf '%s\n' "$advert" | awk -v r="refs/heads/$mg_branch" '$2 == r { print $1; exit }')
  if [ -n "$rsha" ]; then
    if ! mg_git cat-file -e "$rsha^{commit}" 2>/dev/null || ! mg_git merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null; then
      mg_die "pushing $mg_branch is not a fast-forward of the branch on github.com (at $rsha); nothing sent"
    fi
  fi
  have=$(printf '%s\n' "$advert" | awk '$1 ~ /^[0-9a-f]+$/ && length($1) >= 40 { print $1 }' | sort -u |
    mg_git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null |
    awk '$2 == "commit" || $2 == "tag" { print "^" $1 }') || have=""
  # shellcheck disable=SC2086 # $have is a list of ^<object> exclusions.
  msgs=$(printf '%s\n' "$lsha" $have | mg_git log --format=%B --stdin --) ||
    mg_die "git could not list the outgoing commit messages of $mg_branch; nothing sent"
  mg_public "the outgoing commit messages" "$msgs"
  # A workflow file an outgoing commit changes (a merge against each parent, as github.com
  # counts it) needs the token's workflow scope. The commits github.com has are bounded by
  # its advertised tips known here and by origin's refs as last fetched from it. With no
  # advertised tip known here, the outgoing commits are unknown, so github.com's own refusal
  # tells it (below).
  wf=""
  if [ -n "$have" ]; then
    # shellcheck disable=SC2086 # $have is a list of ^<object> exclusions.
    wf=$({ printf '%s\n' "$lsha" $have; mg_git for-each-ref --format='^%(objectname)' refs/remotes/origin/; } |
      mg_git log -m --format= --name-only --no-renames --stdin -- .github/workflows) ||
      mg_die "git could not list the workflow files the outgoing commits of $mg_branch change; nothing sent"
    wf=$(printf '%s\n' "$wf" | sed -n '/./{p;q;}')
  fi
  [ -z "$wf" ] || mg_workflow_scope "$wf"

  # Mentat's pre-push hook refuses a push it cannot check against github.com's refs.
  export MENTAT_PUBLISH_PUSH=1
  if [ -n "$mg_dry" ]; then
    # The hook as git push runs it: the credential through GIT_CONFIG_PARAMETERS, so it reads
    # github.com's refs and scans only what the push would send, and the ref line git sends.
    params="$(mg_sq credential.helper=) $(mg_sq "credential.helper=!$(mg_sq "$mg_helper")")"
    GIT_CONFIG_PARAMETERS=$params "$mg_hooks/pre-push" origin "$url" \
      <<<"refs/heads/$mg_branch $lsha refs/heads/$mg_branch ${rsha:-$zero}" ||
      mg_die "the push was refused by Mentat's pre-push hook; nothing sent"
    mg_cleanup
    printf 'mentat-git: dry run: would push %s (%s) to %s; nothing sent\n' "$mg_branch" "${lsha:0:7}" "$mg_slug"
    return 0
  fi
  # The pinned commit, to the explicit URL (no remote's pushurl), with no tags or submodules;
  # no + on the refspec, so github.com takes a fast-forward alone. git's output to standard error.
  # git's errors are kept to tell github.com's workflow refusal, which a token whose replies
  # name no scopes (a fine-grained token's) meets only here.
  if ! mg_git push --no-follow-tags --recurse-submodules=no "$url" "$lsha:refs/heads/$mg_branch" >&2 2>"$mg_tmp/push-errors"; then
    cat "$mg_tmp/push-errors" >&2
    ! grep -q 'to create or update workflow' "$mg_tmp/push-errors" || mg_workflow_refused "$wf"
    mg_die "the push was refused or failed (git's error, or Mentat's pre-push hook's, above); nothing pushed"
  fi
  cat "$mg_tmp/push-errors" >&2
  mg_cleanup
  printf 'mentat-git: pushed %s (%s) to %s\n' "$mg_branch" "${lsha:0:7}" "$mg_slug"
}

# mg_publish_body <empty-body flag>: reads the body from standard input alone, at most
# mg_body_max bytes, into a file in the temporary folder and mg_body. A body with no
# character but spaces is sent only with the flag, and then empty; the flag with a body
# refuses.
mg_publish_body() {
  local f=$mg_tmp/body size
  head -c $((mg_body_max + 1)) >"$f" || mg_die "could not read the body from standard input; nothing sent"
  size=$(wc -c <"$f") && [ "$(LC_ALL=C tr -d '\000' <"$f" | wc -c)" = "$size" ] ||
    mg_die "could not read the body, or it holds a NUL byte; nothing sent"
  [ "$size" -le "$mg_body_max" ] || mg_die "the body on standard input is longer than $mg_body_max bytes; nothing sent"
  if grep -q '[^[:space:]]' "$f"; then
    [ -z "$1" ] || mg_die "--empty-body was given with a body on standard input; nothing sent"
    mg_body=$(cat "$f" && printf x) || mg_die "could not read the body; nothing sent"
    mg_body=${mg_body%x}
  else
    [ -n "$1" ] || mg_die "the body on standard input is missing or blank (with --empty-body, an empty body is sent); nothing sent"
    : >"$f" || mg_die "could not empty the body; nothing sent"
    mg_body=""
  fi
}

mg_publish_pr() {
  local title=$1 draft=$2 base head_q n slug_lc reply=$mg_tmp/reply num link
  mg_public "the pull request title" "$title"
  [ -z "$mg_body" ] || mg_public "the pull request body" "$mg_body"
  # Origin's default branch, as github.com reports it, is the base.
  mg_read_repo
  base=$mg_default_branch
  if [ -z "$base" ] || ! mg_git check-ref-format "refs/heads/$base" >/dev/null 2>&1; then
    mg_die "github.com reports no default branch for $mg_slug; nothing sent"
  fi
  mg_not_default "$base"

  # Any open pull request whose head is this repository's branch of that name refuses.
  head_q=$(jq -rn --arg v "${mg_slug%%/*}:$mg_branch" '$v | @uri') || mg_die "could not encode the head branch; nothing sent"
  mg_gh "list the open pull requests of $mg_slug" api "repos/$mg_slug/pulls?state=open&head=$head_q&per_page=100"
  slug_lc=$(printf '%s' "$mg_slug" | mg_lower)
  n=$(jq -r --arg h "$mg_branch" --arg r "$slug_lc" \
    'if type == "array" then ([.[] | select(.head.ref == $h and ((.head.repo.full_name // "") | ascii_downcase) == $r) | .number] | first // "") else error("not a list") end' \
    "$reply" 2>/dev/null) || mg_die "could not read the open pull requests of $mg_slug; nothing sent"
  [ -z "$n" ] || mg_die "pull request #$n is already open from $mg_branch in $mg_slug; nothing sent"

  if [ -n "$mg_dry" ]; then
    mg_cleanup
    printf 'mentat-git: dry run: would open a %spull request from %s into %s in %s; nothing sent\n' "${draft:+draft }" "$mg_branch" "$base" "$mg_slug"
    return 0
  fi
  # The transport's write path checks the push permission and the title and body again.
  mg_gh "open a pull request from $mg_branch in $mg_slug" pr create -R "$mg_slug" ${draft:+--draft} \
    --title "$title" --body-file "$mg_tmp/body" --base "$base" --head "$mg_branch"
  IFS= read -r link <"$reply" || [ -n "$link" ] || link=""
  num=${link##*/pull/}
  # GitHub's link names the repository in its own letter case, which origin's URL may not.
  case "$(printf '%s' "$link" | mg_lower)" in "https://github.com/$slug_lc/pull/"?*) ;; *) num="" ;; esac
  case "$num" in '' | *[!0-9]*) mg_die "github.com answered with no pull request link; it may have opened one from $mg_branch" ;; esac
  mg_cleanup
  printf 'mentat-git: opened %spull request #%s: %s\n' "${draft:+draft }" "$num" "$link"
}

# mg_owner_ok <agent> <branch>: refuses when the branch's owner record names another agent; a
# branch with no owner record passes, as cleanup lets it.
mg_owner_ok() {
  local own=$mg_common/$mg_owners/$2 line
  { [ -e "$own" ] || [ -L "$own" ]; } || return 0
  { [ -f "$own" ] && [ ! -L "$own" ] && line=$(mg_first_line "$own"); } ||
    mg_die "the owner record of $2 in $mg_common/$mg_owners cannot be read; $mg_nothing"
  [ "$line" = "agent $1" ] || mg_die "$2 belongs to the agent ${line#agent }, so only that agent writes to it; $mg_nothing"
}

# mg_pr_tie <number> <agent>: reads pull request <number> once, and refuses unless it is open,
# its head a branch of the repository itself that is not origin's default branch (as github.com
# reports it), main or master, and that branch has no owner record naming another agent. Sets
# mg_branch, mg_pr_head (its head commit), mg_pr_author (its author's login) and mg_pr_draft.
mg_pr_head="" mg_pr_author="" mg_pr_draft=""
mg_pr_tie() {
  local n=$1 f=$mg_tmp/pull state repo
  mg_gh "read pull request #$n of $mg_slug" api "repos/$mg_slug/pulls/$n"
  mv -f -- "$mg_tmp/reply" "$f" || mg_die "could not keep the reply in $mg_tmp; nothing sent"
  state=$(jq -r 'if type == "object" and (.state | type) == "string" then .state else "" end' "$f" 2>/dev/null) || state=""
  [ -n "$state" ] || mg_die "github.com's reply for pull request #$n of $mg_slug is not a pull request; nothing sent"
  [ "$state" = open ] || mg_die "pull request #$n is not open (its state is $state); nothing sent"
  repo=$(jq -r '.head.repo.full_name // "" | strings' "$f" 2>/dev/null) || repo=""
  [ "$(printf '%s' "$repo" | mg_lower)" = "$(printf '%s' "$mg_slug" | mg_lower)" ] ||
    mg_die "pull request #$n's head is not a branch of $mg_slug; nothing sent"
  mg_branch=$(jq -r '.head.ref // "" | strings' "$f" 2>/dev/null) || mg_branch=""
  mg_pr_head=$(jq -r '.head.sha // "" | strings' "$f" 2>/dev/null) || mg_pr_head=""
  mg_pr_author=$(jq -r '.user.login // "" | strings' "$f" 2>/dev/null) || mg_pr_author=""
  mg_pr_draft=$(jq -r 'if .draft == true then "yes" else "" end' "$f" 2>/dev/null) || mg_pr_draft=""
  { mg_git check-ref-format "refs/heads/$mg_branch" >/dev/null 2>&1 && mg_oid "$mg_pr_head"; } ||
    mg_die "github.com's reply for pull request #$n of $mg_slug names no head branch and commit; nothing sent"
  mg_read_repo
  [ -n "$mg_default_branch" ] || mg_die "github.com reports no default branch for $mg_slug; nothing sent"
  mg_not_default "$mg_default_branch"
  mg_owner_ok "$2" "$mg_branch"
}

# mg_pr_write <number> <comment id> <title given> <title> <body given> <sub>: the write by
# number, after mg_pr_tie, each title and body through the strict public-text check first.
mg_pr_write() {
  local n=$1 cid=$2 titled=$3 title=$4 bodied=$5 sub=$6 owner request link args kind
  case "$sub" in
    edit)
      [ -z "$titled" ] || mg_public "the pull request title" "$title"
      [ -z "$bodied" ] || mg_public "the pull request body" "$mg_body"
      args=(pr edit "$n" -R "$mg_slug")
      [ -z "$titled" ] || args+=(--title "$title")
      [ -z "$bodied" ] || args+=(--body-file "$mg_tmp/body")
      mg_gh "edit pull request #$n of $mg_slug" "${args[@]}"
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: edited pull request #%s: %s\n' "$n" "$link" ;;
    comment)
      mg_public "the comment" "$mg_body"
      mg_gh "comment on pull request #$n of $mg_slug" pr comment "$n" -R "$mg_slug" --body-file "$mg_tmp/body"
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: commented on pull request #%s: %s\n' "$n" "$link" ;;
    reply)
      mg_public "the reply" "$mg_body"
      mg_gh "reply in the review thread of comment $cid on pull request #$n of $mg_slug" \
        api --method POST "repos/$mg_slug/pulls/$n/comments/$cid/replies" -F "body=@$mg_tmp/body" --jq '.html_url // ""'
      IFS= read -r link <"$mg_tmp/reply" || [ -n "$link" ] || link=""
      mg_cleanup
      printf 'mentat-git: replied in the review thread on pull request #%s: %s\n' "$n" "$link" ;;
    close)
      mg_gh "close pull request #$n of $mg_slug" pr close "$n" -R "$mg_slug"
      mg_cleanup
      printf 'mentat-git: closed pull request #%s without merging\n' "$n" ;;
    ready)
      # The owner's kind first, as mentat status reads it: an organization is no single owner,
      # whose review is never requested; a kind that cannot be read stops before any write.
      kind=$(gh_call api "repos/$mg_slug" --jq '.owner.type // ""' 2>/dev/null) || kind=""
      case "$kind" in User | Organization) ;; *)
        mg_die "could not read who owns $mg_slug (a user or an organization) with the token in $mg_item; nothing sent" ;;
      esac
      [ -z "$mg_pr_draft" ] || mg_gh "mark pull request #$n of $mg_slug ready" pr ready "$n" -R "$mg_slug"
      # The repository owner's review, unless the owner wrote it or their latest submitted
      # review approved its head; a failed read of the reviews requests it.
      owner=${mg_slug%%/*} request=yes
      if [ "$kind" = Organization ]; then
        request=organization
      elif [ "$(printf '%s' "$mg_pr_author" | mg_lower)" = "$(printf '%s' "$owner" | mg_lower)" ]; then
        request=author
      elif gh_call api --paginate "repos/$mg_slug/pulls/$n/reviews?per_page=100" >"$mg_tmp/reviews" 2>/dev/null &&
        [ "$(jq -rs --arg o "$(printf '%s' "$owner" | mg_lower)" \
          'add // [] | map(select((.user.login // "" | ascii_downcase) == $o and .state != "PENDING")) | last | if . == null then "" else "\(.state) \(.commit_id)" end' \
          "$mg_tmp/reviews" 2>/dev/null)" = "APPROVED $mg_pr_head" ]; then
        request=approved
      fi
      if [ "$request" = yes ]; then
        gh_call pr edit "$n" -R "$mg_slug" --add-reviewer "$owner" >/dev/null ||
          mg_die "pull request #$n is ready, but github.com would not request the review of $owner (the line above says why)"
      fi
      mg_cleanup
      case "$request" in
        yes) printf 'mentat-git: marked pull request #%s ready; requested the review of %s\n' "$n" "$owner" ;;
        author) printf 'mentat-git: marked pull request #%s ready; its author is the owner, so no review is requested\n' "$n" ;;
        approved) printf 'mentat-git: marked pull request #%s ready; %s approved its head already\n' "$n" "$owner" ;;
        organization) printf 'mentat-git: marked pull request #%s ready; an organization owns %s, so it has no single owner whose review to request\n' "$n" "$mg_slug" ;;
      esac ;;
  esac
}

# mg_publish <account home> <push | create | edit | ready | close | comment | reply> <worktree or
# number> [<comment id>] <options>...: push takes an agent's worktree, create a branch and the others a
# pull request's number in the repository the current folder is in. No form merges.
mg_publish() {
  local home=$1 sub=$2 target=$3 cid="" agent="" dry="" title="" titled="" empty="" draft="" bodied="" t here
  shift 3
  if [ "$sub" = reply ]; then
    [ $# -ge 1 ] || mg_die "$mg_usage" 64
    cid=$1
    shift
  fi
  mg_expect=""
  while [ $# -gt 0 ]; do
    case "$sub:$1" in
      *:--agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
      push:--dry-run | create:--dry-run) [ -z "$dry" ] || mg_die "$mg_usage" 64; dry=yes; shift ;;
      push:--head) [ $# -ge 2 ] && [ -z "$mg_expect" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; mg_expect=$2; shift 2 ;;
      create:--title | edit:--title) [ $# -ge 2 ] && [ -z "$titled" ] || mg_die "$mg_usage" 64; title=$2 titled=yes; shift 2 ;;
      create:--empty-body) [ -z "$empty" ] || mg_die "$mg_usage" 64; empty=yes; shift ;;
      create:--draft) [ -z "$draft" ] || mg_die "$mg_usage" 64; draft=yes; shift ;;
      edit:--body) [ -z "$bodied" ] || mg_die "$mg_usage" 64; bodied=yes; shift ;;
      *) mg_die "$mg_usage" 64 ;;
    esac
  done
  [ -n "$agent" ] || mg_die "$mg_usage" 64
  case "$sub" in
    push) [ -n "$mg_expect" ] || mg_die "$mg_usage" 64 ;;
    create) [ -n "$titled" ] || mg_die "$mg_usage" 64 ;;
    edit) [ -n "$titled$bodied" ] || mg_die "$mg_usage" 64 ;;
  esac
  case "$sub" in
    push) ;;
    create) case "$target" in -*) mg_die "$mg_usage" 64 ;; esac ;;
    *) case "$target:${cid:-1}" in [1-9]*:[1-9]*) ;; *) mg_die "$mg_usage" 64 ;; esac
       case "$target$cid" in *[!0-9]*) mg_die "$mg_usage" 64 ;; esac ;;
  esac
  mg_nothing="nothing sent"
  # The lists first, before anything else is read or run.
  mg_publish_lists "$home"
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing sent"
  [ "$sub" != push ] || mg_oid "$mg_expect" ||
    mg_die "the head must be a full object id (40 or 64 lowercase hexadecimal digits); nothing sent"
  if [ -n "$titled" ]; then
    case "$title" in *[![:space:]]*) ;; *) mg_die "the title is empty; nothing sent" ;; esac
    case "$title" in *[[:cntrl:]]*) mg_die "the title must be one line, with no control character; nothing sent" ;; esac
    [ "${#title}" -le "$mg_title_max" ] || mg_die "the title is longer than $mg_title_max bytes; nothing sent"
  fi
  for t in curl security; do
    command -v "$t" >/dev/null 2>&1 || mg_die "$t is not on mentat-git's fixed PATH ($PATH); nothing sent"
  done
  mg_home=$home mg_dry=$dry
  case "$sub" in
    push)
      mg_target "$home" "$target"
      mg_env
      mg_check_repo
      [ -f "$mg_hooks/pre-push" ] && [ -x "$mg_hooks/pre-push" ] && [ -f "$mg_root/git-hooks/own-hook.sh" ] ||
        mg_die "Mentat's git hooks are missing from $mg_hooks; nothing sent"
      mg_agent_tie "$agent"
      mg_owner_ok "$agent" "$mg_branch" ;;
    *)
      here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; nothing sent"
      mg_checkout_holding "$home" "$here"
      mg_repo "$home" "$mg_found"
      mg_common=$mg_found/.git mg_gitdir=$mg_found/.git
      mg_env
      mg_check_repo
      # pr create's branch: a local branch of the repository, whose owner record, when it has
      # one, names the calling agent; its worktree may be gone.
      if [ "$sub" = create ]; then
        mg_git check-ref-format "refs/heads/$target" >/dev/null 2>&1 || mg_die "$mg_usage" 64
        mg_git rev-parse -q --verify "refs/heads/$target^{commit}" >/dev/null ||
          mg_die "the repository has no branch $target; nothing sent"
        mg_branch=$target
        mg_owner_ok "$agent" "$mg_branch"
      fi ;;
  esac
  mg_origin
  mg_no_http_credential
  case "$sub" in
    create) mg_publish_body "$empty" ;;
    comment | reply) mg_publish_body "" ;;
    edit) [ -z "$bodied" ] || mg_publish_body "" ;;
  esac

  mg_item="the Keychain item of service $mg_publish_service"
  mg_publish_helper
  "$mg_helper" check ||
    mg_die "no token could be read from $mg_item (it is missing, holds anything but a token, or the Keychain would not give it to mentat-git); nothing sent"
  # The transport reads and writes with the publisher token alone, its write checks reading
  # the word list in the account's own home.
  github_use_tokens "$mg_helper" "$mg_helper" "$home" || mg_die "could not select the token for Mentat's GitHub transport; nothing sent"
  mg_can_push
  # No credential helper but the token helper: none from the repository's config
  # (mg_check_repo refuses one), and git reads neither the user's nor the system's config.
  mg_args=(-c credential.helper= -c "credential.helper=!$(mg_sq "$mg_helper")" -c push.recurseSubmodules=no -c submodule.recurse=false)
  case "$sub" in
    push) mg_publish_push ;;
    create) mg_publish_pr "$title" "$draft" ;;
    *) mg_pr_tie "$target" "$agent"
       mg_pr_write "$target" "$cid" "$titled" "$title" "$bodied" "$sub" ;;
  esac
}

# --- CI, build records, merge waits and the planning reads ---
# They run Mentat's own commands (lib/shared.sh's ci, lib/build-record.sh and lib/wait-merge.sh)
# and the transport's pr and issue views on the repository worktree finds, through the
# transport alone, its reads with the agent's read-only token and its one write (a job's rerun
# or a build record) with the publisher token, to a repository the publisher token can push to.

# held_comment, which mentat build-record runs before posting (lib/publish.sh's, for gh): here
# the transport's write path makes the strict public-text check on the record, refusing a hit.
held_comment() { return 1; }
# build_record_tmp, the file mentat build-record writes the record to before posting it: here in
# the gate's own temporary folder, mg_tmp (mktemp with no template ignores TMPDIR
# on macOS, and would make it in a folder a sandbox may write).
build_record_tmp() { mktemp "$mg_tmp/build-record.XXXXXX"; }

# ci_before_rerun, which mentat ci runs right before it sends a job's rerun: the pull request read
# and tied again as before the wait (open, its head a branch of the repository that no other
# agent owns), so one closed while the rerun waited for CI is refused then, nothing rerun. In a
# subshell whose refusal keeps the temporary folder, which the token helpers live in.
mg_tie_agent=""
ci_before_rerun() { (mg_cleanup() { :; }; mg_pr_tie "$1" "$mg_tie_agent"); }

# The longest merge wait, in seconds: six hours, after which it exits 3 to be run again.
mg_wait_max=21600

# reviewers_here, which mentat status reads the outside reviewers with (lib/shared.sh's fetches
# origin's default branch with the caller's git): here .claude/settings.json on the default
# branch github.com reports, read now through the transport with the read-only token, so a
# setting changed since the last fetch counts, narrowing the list of the settings file in the
# account's own home (mg_reviewer_settings) as lib/shared.sh's reviewers_settings says; the
# file's list whole when github.com has no such file, unknown when a read fails or the file is
# not a regular file.
reviewers_here() {
  local def ref got f
  reviewers=unknown reviewers_list="" reviewers_why="" reviewers_def=""
  def=$(gh_call api "repos/$mg_slug" --jq .default_branch 2>/dev/null) && [ -n "$def" ] ||
    { reviewers_why="the default branch of $mg_slug could not be read from github.com"; return 0; }
  reviewers_def=$def f=".claude/settings.json on $def"
  ref=$(jq -rn --arg b "$def" '$b | @uri') || { reviewers_why="$f could not be read from github.com"; return 0; }
  if ! got=$(gh_call api "repos/$mg_slug/contents/.claude/settings.json?ref=$ref" 2>"$mg_tmp/reviewers.err"); then
    if grep -q '(HTTP 404)' "$mg_tmp/reviewers.err"; then reviewers_settings all "$f"; else reviewers_why="$f could not be read from github.com"; fi
    return 0
  fi
  [ "$(jq -r 'if type == "object" then .type // "" else "" end' <<<"$got" 2>/dev/null)" = file ] ||
    { reviewers_why="$f is not a regular file"; return 0; }
  if ! got=$(jq -j 'if .encoding == "base64" then .content | gsub("[\\n\\r ]"; "") | @base64d else error("encoding") end' <<<"$got" 2>/dev/null | reviewers_settings_jq); then
    reviewers_why="$f could not be read as JSON"; return 0
  fi
  reviewers_settings "$got" "$f"
}

# mg_gh_steps <account home> <agent> [write | login]: in the repository worktree finds, checked
# as cleanup checks it, selects the transport's tokens: for reads, the agent's read-only token as
# cleanup reads with it; with write, after the word list is read first as pr create reads it,
# the publisher token for writes, once github.com reports it can push to the repository
# (mg_can_push; the transport checks each write's repository again), else none; with login, the publisher token for the transport's api user alone
# (status writes nothing). The transport's requests name that repository.
mg_gh_steps() {
  local home=$1 agent=$2 write=${3:-} here read t
  mg_nothing="nothing changed"
  if [ "$write" = write ]; then
    mg_nothing="nothing sent"
    mg_publish_lists "$home"
  fi
  mg_valid_agent "$agent" ||
    mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); $mg_nothing"
  here=$(pwd -P 2>/dev/null) && [ -n "$here" ] || mg_die "the current folder cannot be found; $mg_nothing"
  mg_checkout_holding "$home" "$here"
  mg_repo "$home" "$mg_found"
  mg_common=$mg_found/.git mg_gitdir=$mg_found/.git
  mg_env
  mg_check_repo
  mg_origin
  for t in curl security; do
    command -v "$t" >/dev/null 2>&1 || mg_die "$t is not on mentat-git's fixed PATH ($PATH); $mg_nothing"
  done
  mg_item="the Keychain item of service $mg_keychain_service and account $agent"
  mg_read_helpers "$agent"
  read=$mg_helper mg_helper=$mg_tmp/no-writes
  if [ -n "$write" ]; then
    mg_publish_helper
    "$mg_helper" check ||
      mg_die "no token could be read from the Keychain item of service $mg_publish_service (it is missing, holds anything but a token, or the Keychain would not give it to mentat-git); $mg_nothing"
  fi
  github_use_tokens "$read" "$mg_helper" "$home" || mg_die "could not select the tokens for Mentat's GitHub transport; $mg_nothing"
  # Checked first, so a step that runs a reviewer runs none for a repository it cannot post to.
  [ "$write" != write ] || mg_can_push
  gh_repo=$mg_slug mg_home=$home
}

# mg_run <command> [arguments]...: runs Mentat's own command in a subshell, so its exits end
# it alone, then removes the temporary folder and exits as it did.
mg_run() {
  local rc
  ("$@")
  rc=$?
  mg_cleanup
  exit "$rc"
}

# mg_spec <file> [idea]: the spec on standard input alone, for status --request, into <file> in
# the temporary folder, which mentat status then reads and fingerprints as it reads its own file;
# or, named so, second-opinion's idea: at most mg_body_max bytes, with no NUL byte and not blank.
mg_spec() {
  local size what=${2:-spec}
  head -c $((mg_body_max + 1)) >"$1" || mg_die "could not read the $what from standard input; nothing changed"
  size=$(wc -c <"$1") && [ "$(LC_ALL=C tr -d '\000' <"$1" | wc -c)" = "$size" ] ||
    mg_die "could not read the $what, or it holds a NUL byte; nothing changed"
  [ "$size" -le "$mg_body_max" ] || mg_die "the $what on standard input is longer than $mg_body_max bytes; nothing changed"
  grep -q '[^[:space:]]' "$1" || mg_die "the $what on standard input is missing or blank; nothing changed"
}

# mg_view <account home> <agent> <pr | issue> <number or URL> <fields>: prints the fields of the
# repository's own pull request or issue, as mentat pr view and issue view print them; with no
# fields, the pull request's diff, as mentat pr diff prints it.
mg_view() {
  local kind=$3 n=$4 lower what mine verb=view
  mg_gh_steps "$1" "$2"
  case "$n" in
    https://*)
      lower=$(printf '%s' "$n" | mg_lower) mine=https://github.com/$(printf '%s' "$mg_slug" | mg_lower)
      if [[ $lower =~ ^https://github\.com/[^/]+/[^/]+/(pull|issues)/([1-9][0-9]*)/?$ ]] &&
        [ "${lower%/"${BASH_REMATCH[1]}"/*}" = "$mine" ] && { [ "$kind" = issue ] || [ "${BASH_REMATCH[1]}" = pull ]; }; then
        n=${BASH_REMATCH[2]}
      else
        what="an issue"
        [ "$kind" = issue ] || what="a pull request"
        mg_die "$n is not $what of $mg_slug; nothing changed"
      fi ;;
  esac
  if [ -n "$5" ]; then
    gh_call "$kind" view "$n" -R "$mg_slug" --json "$5" >"$mg_tmp/reply"
  else
    verb="diff"
    gh_call pr diff "$n" -R "$mg_slug" >"$mg_tmp/reply"
  fi ||
    mg_die "github.com could not read the $verb of $kind #$n of $mg_slug with the read-only token in $mg_item (the line above says why: a 401 is a token rejected or expired, a failed request may be a missing item); nothing changed"
  cat -- "$mg_tmp/reply"
  mg_cleanup
}

# mg_view_cmd <account home> <pr | issue | diff> <number or URL> --agent <name> --json <fields>:
# pr view or issue view, the options in either order, the fields names, comma-separated; or pr
# diff, with --agent alone.
mg_view_cmd() {
  local home=$1 kind=$2 n=${3:-} agent="" fields=""
  [ $# -ge 3 ] || mg_die "$mg_usage" 64
  shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
      --json) [ "$kind" != diff ] && [ $# -ge 2 ] && [ -z "$fields" ] && [[ $2 =~ ^[A-Za-z]+(,[A-Za-z]+)*$ ]] || mg_die "$mg_usage" 64; fields=$2; shift 2 ;;
      *) mg_die "$mg_usage" 64 ;;
    esac
  done
  case "$n" in https://github.com/*) ;; '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
  [ -n "$agent" ] || mg_die "$mg_usage" 64
  if [ "$kind" = diff ]; then
    mg_view "$home" "$agent" pr "$n" ""
  else
    [ -n "$fields" ] || mg_die "$mg_usage" 64
    mg_view "$home" "$agent" "$kind" "$n" "$fields"
  fi
}

# --- review ---
# mentat review's local Claude review (lib/review.sh), with the gate's own replacements for
# what it takes from the caller's git and environment, which mg_review sets before it runs.

# review_fetch_refs <head ref> <base ref>: the pull request's head and its base branch, fetched
# over https from origin's github.com repository with the agent's read-only token alone, as
# fetch takes it (mg_fetch_helper), never from origin as configured.
review_fetch_refs() {
  mg_git check-ref-format "refs/heads/$base" >/dev/null 2>&1 || return 1
  mg_git fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance --refmap= \
    "https://github.com/$mg_slug.git" "+refs/pull/$pr/head:$1" "+refs/heads/$base:$2"
}
# review_tmp: the run's temporary folder, in the gate's own, mg_tmp (mktemp -d with
# no template ignores TMPDIR on macOS).
review_tmp() { mktemp -d "$mg_tmp/review.XXXXXX"; }
# review_checkout <folder> [<commit>]: the commit's files (the caller's head when not given) in a
# new folder, from git objects alone through an index of its own, each committed symlink a
# plain file holding its target; no worktree record or hook. Returns 1 when it cannot.
review_checkout() {
  local c=${2:-$head} gd=$1.git
  # Its own git directory beside it, as a linked worktree's is but under no worktrees folder,
  # so git there reads the commit as HEAD in a work tree and no worktree record is made: HEAD
  # the commit, commondir the run's copy of the repository's (mg_shadow), so any git there
  # reads only its safe settings, the index the checkout's; the folder's .git file names it.
  # All of it is in the run's temporary folder, removed with it.
  c=$(mg_git rev-parse --verify -q "$c^{commit}") && mkdir -- "$1" "$gd" &&
    printf '%s\n' "$c" >"$gd/HEAD" && printf '%s\n' "$mg_shadow" >"$gd/commondir" &&
    GIT_INDEX_FILE=$gd/index mg_git read-tree "$c" &&
    GIT_INDEX_FILE=$gd/index GIT_WORK_TREE=$1 mg_git -c core.symlinks=false checkout-index -a -q &&
    printf 'gitdir: %s\n' "$gd" >"$1/.git"
}

# mg_reviewer_settings <account home>: the review settings from ~/.config/mentat/config.json in
# the account's own home alone, read as data by the loader mentat shares (lib/review.sh
# review_config) with the jq on the fixed PATH, its keys core's and those the reviewers module
# beside this code declares (mg_module); a fault refuses (exits). Sets the MENTAT_* settings a
# review reads from that file alone, each unset when the file does not set it, then review's
# from them (review_settings). No file leaves every default.
mg_reviewer_settings() {
  review_config "$1" "$mg_module" || mg_die "$config_why; $mg_nothing"
  # shellcheck disable=SC2034 # read by lib/review.sh's review_timeout
  review_config_read=yes
  mg_review_setting MENTAT_REVIEW_MODEL "$config_review_model"
  mg_review_setting MENTAT_REVIEW_TIMEOUT_SECONDS "$config_timeout"
  mg_review_setting MENTAT_CLAUDE_PATH "$config_claude_path"
  review_config_set
  review_settings
}
# mg_review_setting <name> <value>: sets setting <name>, one named above, to <value>, or unsets it
# when <value> is empty.
mg_review_setting() { if [ -n "$2" ]; then printf -v "$1" '%s' "$2"; else unset "$1"; fi; }

# The reviewers module beside this code, which runs review --outside and second opinions;
# mentat-git never uses another copy.
mg_module=$mg_root/plugins/mentat-reviewers

# mg_reviewer_env <account home> <agent> <what a refusal leaves>: what a review or second opinion
# sets after its checks, before its reviewers run: its fetches' credential helper with the
# read-only token (mg_fetch_helper), review_env and the folders of the gate's own.
mg_reviewer_env() {
  local user
  mg_fetch_helper "$2"
  user=$(id -un) && [ -n "$user" ] || mg_die "the account's user name could not be read; $3"
  mkdir "$mg_tmp/tool-tmp" || mg_die "could not make a temporary folder in $mg_tmp; $3"
  # Each reviewer tool, Claude or an outside reviewer's, with no environment but these: its
  # sign-in is the account's own, never the caller's.
  review_env=(/usr/bin/env -i "PATH=$PATH" "HOME=$1" "USER=$user" "LOGNAME=$user" "TMPDIR=$mg_tmp/tool-tmp")
  # The reviewer's runs in a folder of the gate's own in the git directory, which no sandbox
  # writes; and no signature read, so git log runs no program.
  export XDG_CACHE_HOME=$mg_common/mentat-git-cache GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=log.showSignature GIT_CONFIG_VALUE_0=false
}

# mg_review <account home> <agent> <number> <spec given> <require ci> <outside>: after mg_gh_steps
# write and any spec read, ties pull request <number> as pr comment does, then runs the local
# review, or with <outside> the outside review, with its output and exits.
mg_review() {
  local home=$1 agent=$2 n=$3 outside=$6 claude="" args=()
  if [ -n "$outside" ]; then
    [ -f "$mg_module/lib/adapter.sh" ] && [ -f "$mg_module/lib/outside.sh" ] ||
      mg_die "review --outside needs the mentat-reviewers module beside mentat-git, in $mg_module, which was not found; nothing reviewed"
  else
    claude=${MENTAT_CLAUDE_PATH:-claude}
    case "$claude" in
      /*) [ -f "$claude" ] && [ -x "$claude" ] ||
        mg_die "MENTAT_CLAUDE_PATH in ~/.config/mentat/config.json is not a runnable file; nothing reviewed" ;;
      *) claude=$(command -v claude) ||
        mg_die "claude is not on mentat-git's fixed PATH ($PATH): set MENTAT_CLAUDE_PATH in ~/.config/mentat/config.json to its absolute path; nothing reviewed" ;;
    esac
    review_model_where="MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json"
  fi
  mg_no_http_credential
  mg_pr_tie "$n" "$agent"
  mg_reviewer_env "$home" "$agent" "nothing reviewed"
  [ -n "$outside" ] || review_claude=("${review_env[@]}" "$claude")
  if [ -n "$outside" ]; then
    # mentat review --outside's own arguments: --request <file>, --require-ci, the number.
    [ -z "$4" ] || args+=(--request "$mg_tmp/spec")
    [ -z "$5" ] || args+=(--require-ci)
    mg_run mg_review_outside "$home" ${args[@]+"${args[@]}"} "$n"
  fi
  # shellcheck disable=SC2034 # read by lib/shared.sh's read_request and wait_for_ci
  request_given=no request_file="" require_ci=no
  # shellcheck disable=SC2034
  [ -z "$4" ] || request_given=yes request_file=$mg_tmp/spec
  # shellcheck disable=SC2034
  [ -z "$5" ] || require_ci=yes
  mg_run mg_review_local "$n"
}
mg_review_local() {
  review_timeout
  review_local claude "$1"
}
# mg_review_outside <account home> <mentat review --outside's arguments>...: the reviewers
# module's outside review, with HOME, unexported, the account's home, which an adapter reads
# for where the account's own files are.
mg_review_outside() {
  HOME=$1
  export -n HOME
  shift
  # shellcheck disable=SC2034 # read by the reviewers module's libraries
  module=$mg_module
  # shellcheck source=/dev/null
  { . "$mg_module/lib/adapter.sh" && . "$mg_module/lib/outside.sh"; } ||
    mg_die "could not load the mentat-reviewers module in $mg_module; nothing reviewed"
  outside_review "$@"
}

# --- second opinions ---
# mentat second-opinion (the reviewers module's lib/second-opinion.sh), with the review's tool
# environment, settings and folders, on origin's default branch as github.com has it now.

# mg_opinion <account home> <agent> <lead> <first, yes or no>: after mg_gh_steps, the settings
# and the idea, runs the second opinion with its output and exits. Claude, asked when the lead is another model,
# is the program MENTAT_CLAUDE_PATH names, else claude on the fixed PATH, else none, which the
# second opinion then reports as not installed.
mg_opinion() {
  local claude=${MENTAT_CLAUDE_PATH:-}
  mg_no_http_credential
  mg_reviewer_env "$1" "$2" "no second opinion"
  [ -n "$claude" ] || claude=$(command -v claude) || claude=claude
  review_claude=("${review_env[@]}" "$claude")
  review_model_where="MENTAT_REVIEW_MODEL in ~/.config/mentat/config.json"
  mg_run mg_opinion_run "$1" "$3" "$4"
}
# mg_opinion_run <account home> <lead> <first>: the module's second opinion on the idea, with HOME,
# unexported, the account's home, as mg_review_outside has it, and the gate's own reviewers_here
# and opinion_head.
mg_opinion_run() {
  HOME=$1
  export -n HOME
  # shellcheck disable=SC2034 # read by the reviewers module's libraries
  module=$mg_module
  # shellcheck source=/dev/null
  { . "$mg_module/lib/adapter.sh" && . "$mg_module/lib/second-opinion.sh"; } ||
    mg_die "could not load the mentat-reviewers module in $mg_module; no second opinion"
  # shellcheck disable=SC2329 # opinion_repo calls them
  reviewers_here() { mg_opinion_reviewers; }
  # shellcheck disable=SC2329,SC2034 # opinion_repo calls it and reads what it sets
  opinion_head() { top=$mg_found head=$mg_opinion_commit dirty=""; }
  opinion_repo "$mg_tmp/idea" "$2" "the idea on standard input" "$3"
}
# mg_opinion_reviewers, the gate's reviewers_here for a second opinion: origin's default branch
# as github.com reports it now, fetched over https with the agent's read-only token into a ref of
# the run's own, removed once read, is mg_opinion_commit, the one commit both the reviewer list
# (its .claude/settings.json, as lib/shared.sh's reviewers_read reads it) and the reviewers read,
# so a merge between them changes neither. The caller's checkout is never read, so there is no
# freshness check and no uncommitted change to name.
mg_opinion_reviewers() {
  local ref=refs/mentat/opinion-$$ entry got f
  reviewers=unknown reviewers_list="" reviewers_why="" reviewers_def="" mg_opinion_commit=""
  reviewers_def=$(gh_call api "repos/$mg_slug" --jq .default_branch 2>/dev/null) && [ -n "$reviewers_def" ] ||
    { reviewers_why="the default branch of $mg_slug could not be read from github.com"; return 0; }
  f=".claude/settings.json on $reviewers_def"
  mg_git check-ref-format "refs/heads/$reviewers_def" >/dev/null 2>&1 ||
    die "no second opinion: github.com reports a default branch git takes no ref for" 1
  # shellcheck disable=SC2064 # expand now, so the ref is fixed when the trap is set
  trap "mg_git update-ref -d $ref >/dev/null 2>&1" EXIT
  if ! mg_git fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance --refmap= \
    "https://github.com/$mg_slug.git" "+refs/heads/$reviewers_def:$ref" ||
    ! mg_opinion_commit=$(mg_git rev-parse --verify -q "$ref^{commit}"); then
    die "no second opinion: could not fetch origin's default branch $reviewers_def from $mg_slug with the read-only token in $mg_item" 1
  fi
  mg_git update-ref -d "$ref" || die "no second opinion: could not remove the ref fetched for $reviewers_def" 1
  trap - EXIT
  if ! entry=$(mg_git ls-tree --full-tree "$mg_opinion_commit" -- .claude/settings.json 2>/dev/null); then
    reviewers_why="the files on $reviewers_def could not be listed"; return 0
  fi
  if [ -z "$entry" ]; then reviewers_settings all "$f"; return 0; fi
  case "$entry" in
    "100644 blob "* | "100755 blob "*) ;;
    *) reviewers_why="$f is not a regular file"; return 0 ;;
  esac
  if ! got=$(mg_git cat-file blob "$mg_opinion_commit:.claude/settings.json" 2>/dev/null | reviewers_settings_jq); then
    reviewers_why="$f could not be read as JSON"; return 0
  fi
  reviewers_settings "$got" "$f"
}

mentat_git() {
  local home=$1 wt tree="" base="" branch agent="" resume="" n job="" req="" ci="" outside="" lead="" first="" names=()
  shift
  umask 022
  unset CDPATH
  case "$home" in /*) ;; *) mg_die "the account's home folder could not be found; nothing changed" ;; esac
  mg_acct_home=$home
  case "${1:-}" in
    commit)
      [ $# -eq 6 ] && [ -n "$2" ] || mg_die "$mg_usage" 64
      wt=$2
      shift 2
      # --tree and --base, each once, in either order.
      while [ $# -gt 0 ]; do
        case "$1" in
          --tree) [ -z "$tree" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; tree=$2 ;;
          --base) [ -z "$base" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; base=$2 ;;
          *) mg_die "$mg_usage" 64 ;;
        esac
        shift 2
      done
      mg_commit "$home" "$wt" "$tree" "$base" ;;
    worktree)
      [ $# -ge 2 ] && [ -n "$2" ] || mg_die "$mg_usage" 64
      branch=$2
      shift 2
      # --agent <name> and --resume, each at most once, in either order.
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --resume) [ -z "$resume" ] || mg_die "$mg_usage" 64; resume=yes; shift ;;
          *) mg_die "$mg_usage" 64 ;;
        esac
      done
      [ -z "$agent" ] || mg_valid_agent "$agent" ||
        mg_die "$agent is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
      mg_worktree "$home" "$branch" "$agent" "$resume" ;;
    combine)
      [ $# -ge 4 ] && [ "$2" = --agent ] && [ -n "$3" ] || mg_die "$mg_usage" 64
      agent=$3
      shift 3
      for wt in "$@"; do [ "$wt" != --agent ] || mg_die "$mg_usage" 64; done
      mg_combine "$home" "$agent" "$@" ;;
    merge)
      [ $# -ge 2 ] && [ -n "$2" ] || mg_die "$mg_usage" 64
      wt=$2
      shift 2
      # --agent <name> and --head <commit>, each once, in either order.
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --head) [ $# -ge 2 ] && [ -z "$base" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; base=$2; shift 2 ;;
          *) mg_die "$mg_usage" 64 ;;
        esac
      done
      [ -n "$agent" ] && [ -n "$base" ] || mg_die "$mg_usage" 64
      mg_merge "$home" "$wt" "$agent" "$base" ;;
    remove)
      [ $# -eq 4 ] && [ -n "$2" ] && [ "$3" = --agent ] && [ -n "$4" ] || mg_die "$mg_usage" 64
      mg_valid_agent "$4" ||
        mg_die "$4 is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing removed"
      mg_remove_cmd "$home" "$2" "$4" ;;
    cleanup)
      [ $# -eq 5 ] && [ "$4" = --agent ] && [ -n "$5" ] || mg_die "$mg_usage" 64
      case "$2" in '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
      case "$3" in '' | -*) mg_die "$mg_usage" 64 ;; esac
      mg_valid_agent "$5" ||
        mg_die "$5 is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
      mg_after_merge "$home" "$2" "$3" "$5" ;;
    fetch)
      [ $# -eq 3 ] && [ "$2" = --agent ] && [ -n "$3" ] || mg_die "$mg_usage" 64
      mg_unlisted=4
      mg_valid_agent "$3" ||
        mg_die "$3 is not a valid agent name (1 to 64 letters, digits, ., _ and -, starting with a letter or digit); nothing changed"
      mg_fetch "$home" "$3" ;;
    push)
      [ $# -ge 2 ] && [ -n "$2" ] || mg_die "$mg_usage" 64
      mg_publish "$home" "$@" ;;
    ci)
      # <number> --agent <name> [--rerun <job id>] [--require-ci], in any order, so mentat ci's
      # own arguments with --agent added.
      n=""
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --rerun)
            [ $# -ge 2 ] && [ -z "$job" ] || mg_die "$mg_usage" 64
            case "$2" in '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
            job=$2
            shift 2 ;;
          --require-ci) [ -z "$req" ] || mg_die "$mg_usage" 64; req=--require-ci; shift ;;
          *) [ -z "$n" ] || mg_die "$mg_usage" 64; n=$1; shift ;;
        esac
      done
      case "$n" in '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
      [ -n "$agent" ] || mg_die "$mg_usage" 64
      if [ -n "$job" ]; then
        # The rerun is a write on the agent's own open pull request.
        mg_fail=10
        mg_gh_steps "$home" "$agent" write
        mg_pr_tie "$n" "$agent"
        mg_tie_agent=$agent
        mg_run ci --rerun "$job" ${req:+"$req"} "$n"
      fi
      mg_gh_steps "$home" "$agent"
      mg_run ci ${req:+"$req"} "$n" ;;
    build-record)
      # <number> --agent <name> --head <commit> <name>..., the options in any order.
      [ $# -ge 2 ] || mg_die "$mg_usage" 64
      n=$2
      shift 2
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --head) [ $# -ge 2 ] && [ -z "$base" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; base=$2; shift 2 ;;
          -*) mg_die "$mg_usage" 64 ;;
          *)
            # A builder's name as mentat build-record takes it: lowercase letters, digits and hyphens.
            case "$1" in '' | *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) mg_die "$mg_usage" 64 ;; esac
            names+=("$1")
            shift ;;
        esac
      done
      case "$n" in '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;; esac
      case "$base" in *[!0123456789abcdef]*) mg_die "$mg_usage" 64 ;; esac
      [ "${#base}" -eq 40 ] && [ "${#names[@]}" -gt 0 ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent" write
      mg_pr_tie "$n" "$agent"
      mg_run build_record_command "$n" --head "$base" "${names[@]}" ;;
    wait-merge)
      # <number>... --agent <name>, in any order.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;;
          *) names+=("$1"); shift ;;
        esac
      done
      [ "${#names[@]}" -gt 0 ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent"
      wait_merge_bound=$mg_wait_max
      mg_run wait_merge_command "${names[@]}" ;;
    issue)
      [ "${2:-}" = view ] || mg_die "$mg_usage" 64
      shift 2
      mg_view_cmd "$home" issue "$@" ;;
    status)
      # <number> --agent <name> [--request], in any order; with --request, the spec on standard input.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --request) [ -z "$req" ] || mg_die "$mg_usage" 64; req=yes; shift ;;
          '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;;
          *) [ -z "${n:-}" ] || mg_die "$mg_usage" 64; n=$1; shift ;;
        esac
      done
      [ -n "${n:-}" ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent" login
      mg_reviewer_settings "$home"
      if [ -n "$req" ]; then
        mg_spec "$mg_tmp/spec"
        mg_run status "$n" --request "$mg_tmp/spec"
      fi
      mg_run status "$n" ;;
    review)
      # [--outside] <number> --agent <name> [--request] [--require-ci], in any order; with
      # --request, the spec on standard input.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --outside) [ -z "$outside" ] || mg_die "$mg_usage" 64; outside=yes; shift ;;
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --request) [ -z "$req" ] || mg_die "$mg_usage" 64; req=yes; shift ;;
          --require-ci) [ -z "$ci" ] || mg_die "$mg_usage" 64; ci=yes; shift ;;
          '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;;
          *) [ -z "${n:-}" ] || mg_die "$mg_usage" 64; n=$1; shift ;;
        esac
      done
      [ -n "${n:-}" ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent" write
      mg_reviewer_settings "$home"
      [ -z "$req" ] || mg_spec "$mg_tmp/spec"
      mg_review "$home" "$agent" "$n" "$req" "$ci" "$outside" ;;
    second-opinion)
      # [--first] --lead <name> --agent <name>, in any order; the idea on standard input. The
      # lead is any reviewer name (lowercase letters, digits and hyphens), checked before
      # anything is read. --first takes no value: it passes the fixed mode yes on.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --first) [ -z "$first" ] || mg_die "$mg_usage" 64; first=yes; shift ;;
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --lead) [ $# -ge 2 ] && [ -z "$lead" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; lead=$2; shift 2 ;;
          *) mg_die "$mg_usage" 64 ;;
        esac
      done
      [ -n "$lead" ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      [ -f "$mg_module/lib/adapter.sh" ] && [ -f "$mg_module/lib/second-opinion.sh" ] ||
        mg_die "second-opinion needs the mentat-reviewers module beside mentat-git, in $mg_module, which was not found; no second opinion"
      # Listed letters, not a range: under some locales a-z also matches capitals.
      case "$lead" in *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) mg_die "$mg_usage" 64 ;; esac
      mg_gh_steps "$home" "$agent"
      mg_reviewer_settings "$home"
      mg_spec "$mg_tmp/idea" idea
      mg_opinion "$home" "$agent" "$lead" "${first:-no}" ;;
    pr)
      case "${2:-}" in
        view) shift 2; mg_view_cmd "$home" pr "$@"; return ;;
        diff) shift 2; mg_view_cmd "$home" diff "$@"; return ;;
      esac
      # The pull request writes; none merges, so merge is no form here.
      [ $# -ge 3 ] && [ -n "$3" ] || mg_die "$mg_usage" 64
      case "$2" in create | edit | ready | close | comment | reply) ;; *) mg_die "$mg_usage" 64 ;; esac
      shift
      mg_publish "$home" "$@" ;;
    *) mg_die "$mg_usage" 64 ;;
  esac
}
