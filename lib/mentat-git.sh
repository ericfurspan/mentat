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
#     MENTAT_CHECKOUTS_FOLDER in ~/.config/mentat/config.json names) that is the current folder or holds it, found by path alone. A committed symlink is checked out as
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
#     by the checkouts folder (the current folder is in no checkout in it, or its setting has
#     no usable entry),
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
#     The private word list in the account's own home (MENTAT_PRIVATE_WORDS in
#     ~/.config/mentat/config.json) is read first, and unset or unreadable refuses. The
#     branch name and outgoing commit messages pass the strict public-text check, and the push
#     Mentat's pre-push hook. The token is the publisher token, in the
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
#     --head <commit> [--model <id>] [--effort <level>] <name>..., wait-merge <N>... --agent
#     <name>  From inside the repository worktree finds, checked as cleanup checks it, run
#     mentat ci, mentat build-record and mentat wait-merge (lib/shared/ci.sh, lib/build-record.sh,
#     lib/wait-merge.sh), with their output and exits, on its pull requests, through Mentat's
#     GitHub transport alone with the agent's read-only token cleanup reads with. The rerun
#     and the build record each write once,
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
#     such file, unknown when a read fails), with no fetch; where an outside review stopped at its
#     quota, the head and base branch are fetched with that token for the merge base a fallback
#     review needs. With --request, the spec comes on standard input
#     alone (65536 bytes at most, not blank, no NUL byte), read as mentat status --request reads
#     its file; mentat-git reads no file the caller names. It reads the settings file as review
#     does, and refuses on a fault in it.
#   ready <N> --agent <name> --head <commit> [--request]  As build-record checks and ties N
#     (open, its head a branch of the repository, not the default, that no other agent owns), runs
#     mentat ready (lib/ready.sh) with its output and exits, reading as status reads, the spec as
#     status --request takes it, and adding its one entry to the Mentat comment with the
#     publisher token, through the transport's strict public-text check.
#   review <N> --agent <name> [--request] [--require-ci]  As pr comment checks and ties N, runs
#     mentat review's local Claude review (lib/review.sh) with its output and exits, the exit-8
#     rule and the review budget included, reading and posting through the transport with the
#     tokens build-record uses and the outside reviewers as status reads them; the spec as
#     status --request takes it. Its own replacements for the caller's git and environment: the
#     head and base fetched over https with the read-only token, as fetch takes it, into refs
#     of the run's own; a checkout of the head with no symlink (read-tree and checkout-index,
#     core.symlinks false), with a git directory of its own whose HEAD is the head and that
#     leaves no worktree record, and its other temporary files in the temporary folder in the git
#     directory; the reviewer's runs recorded in <git directory>/mentat-git-cache; and Claude,
#     read-only and offline as mentat review runs it, started with no environment but the fixed
#     PATH, the account's own home (for its sign-in) and user name, and a temporary folder in
#     the git directory. Its model, fallback model, time limit and claude program come from the
#     account's ~/.config/mentat/config.json alone (mg_reviewer_settings), read before anything
#     else is read, never from the caller's environment or the repository's files.
#   review --outside [--all] <N> --agent <name> [--request] [--require-ci]  As review, with the same
#     fetch, checkout, folders, cache and checks, runs mentat review --outside's outside review
#     (the reviewers module beside this code, plugins/mentat-reviewers, never another copy)
#     with its output and exits, the exit-8 rule and each reviewer's row included, on the
#     reviewers listed in .claude/settings.json on the default branch as status reads them.
#     Each reviewer's tool starts as Claude does there, with no environment but the fixed PATH,
#     the account's own home and user name and a temporary folder in the git directory; its
#     settings (the time limit and those the module names) come from the same file alone.
#     --all takes no value and runs every eligible reviewer, as mentat review --outside --all does.
#   second-opinion [--first] --agent <name>  As pr view, before any worktree exists too, runs
#     mentat second-opinion's second opinions (the reviewers module beside this code) with its
#     output and exits on the idea on standard input alone (65536 bytes at most, not blank, no NUL
#     byte), never a file the caller names; Claude, the lead, is never asked. It reads with the
#     read-only token alone, the reviewers as status reads them, and judges origin's default
#     branch as github.com has it now, fetched as review fetches, in a checkout as review's, never
#     the caller's checkout; each tool starts as review --outside starts them, with the same
#     settings file. The replies are on standard output alone: it writes no file for the caller
#     and posts nothing. --first runs mentat second-opinion --first's one-at-a-time mode.

mg_message_max=65536
mg_root=$(unset CDPATH; cd -P "${BASH_SOURCE[0]%/*}/.." && pwd -P) || return 1
mg_hooks=$mg_root/git-hooks/hooks
# The strict public-text matcher publish runs, given the account's own home, and Mentat's
# GitHub transport, which the GitHub writes go through with its token.
# shellcheck source=lib/public-text-match.sh
. "$mg_root/lib/public-text-match.sh" || return 1
# shellcheck source=lib/github.sh
. "$mg_root/lib/github.sh" || return 1
# The reader of the checkouts folder, shared with mentat check.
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
# shellcheck source=lib/ready.sh
. "$mg_root/lib/ready.sh" || return 1
mg_keychain_service=mentat-read-github
# The file in a worktree's own record folder that names the agent it was made for.
mg_agent_file=mentat-agent
mg_usage="usage: mentat-git commit <worktree> --tree <id> --base <commit> (the message on standard input, the tree's objects staged in <worktree>/.mentat-stage/stage.pack by mentat-stage, which prints the --tree and --base arguments), or mentat-git worktree <branch> [--agent <name>] [--resume] (from inside the repository), or mentat-git fetch --agent <name> (from inside the repository), or mentat-git merge <worktree> --agent <name> --head <commit>, or mentat-git combine --agent <name> <base> [<head>...] (from inside the repository), or mentat-git remove <worktree> --agent <name>, or mentat-git cleanup <pull request number> <branch> --agent <name> (from inside the repository), or mentat-git push <worktree> --agent <name> --head <commit> [--dry-run], or mentat-git pr create <branch> --agent <name> --title <title> [--draft] [--empty-body] [--dry-run] (from inside the repository, the body on standard input), or mentat-git pr edit <number> --agent <name> [--title <title>] [--body] (from inside the repository, the body on standard input), or mentat-git pr ready|close|comment <number> --agent <name> (from inside the repository, a comment on standard input), or mentat-git pr reply <number> <comment id> --agent <name> (from inside the repository, the reply on standard input), or mentat-git ci <number> --agent <name> [--rerun <job id>] [--require-ci] (from inside the repository), or mentat-git build-record <number> --agent <name> --head <commit> [--model <id>] [--effort <level>] <name>... (from inside the repository), or mentat-git wait-merge <number>... --agent <name> (from inside the repository), or mentat-git pr view|issue view <number or URL> --agent <name> --json <fields> (from inside the repository), or mentat-git pr diff <number or URL> --agent <name> (from inside the repository), or mentat-git status <number> --agent <name> [--request] (from inside the repository, the spec on standard input with --request), or mentat-git ready <number> --agent <name> --head <commit> [--request] (from inside the repository, the spec on standard input with --request), or mentat-git review [--outside [--all]] <number> --agent <name> [--request] [--require-ci] (from inside the repository, the spec on standard input with --request), or mentat-git second-opinion [--first] --agent <name> (from inside the repository, the idea on standard input); no form merges"

# The rest of mentat-git's code, by concern, each file beside this one by a fixed name.
# shellcheck source=lib/mentat-git/core.sh
. "$mg_root/lib/mentat-git/core.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/commit.sh
. "$mg_root/lib/mentat-git/commit.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/worktree.sh
. "$mg_root/lib/mentat-git/worktree.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/remove.sh
. "$mg_root/lib/mentat-git/remove.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/fetch.sh
. "$mg_root/lib/mentat-git/fetch.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/publish.sh
. "$mg_root/lib/mentat-git/publish.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/gh-steps.sh
. "$mg_root/lib/mentat-git/gh-steps.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1
# shellcheck source=lib/mentat-git/review.sh
. "$mg_root/lib/mentat-git/review.sh"
# shellcheck disable=SC2181 # Checked apart, not with ||, so shellcheck lints the file as top-level code.
[ "$?" = 0 ] || return 1

mentat_git() {
  local home=$1 wt tree="" base="" branch agent="" resume="" n job="" req="" ci="" outside="" all="" first="" names=() model="" effort=""
  shift
  umask 022
  unset CDPATH
  case "$home" in /*) ;; *) mg_die "the account's home folder could not be found; nothing changed" ;; esac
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
      # <number> --agent <name> --head <commit> [--model <id>] [--effort <level>] <name>..., the
      # options in any order, the model and effort as mentat build-record takes them.
      [ $# -ge 2 ] || mg_die "$mg_usage" 64
      n=$2
      shift 2
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --head) [ $# -ge 2 ] && [ -z "$base" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; base=$2; shift 2 ;;
          --model) { [ $# -ge 2 ] && [ -z "$model" ] && build_record_model_ok "$2"; } || mg_die "$mg_usage" 64; model=$2; shift 2 ;;
          --effort) { [ $# -ge 2 ] && [ -z "$effort" ] && build_record_effort_ok "$2"; } || mg_die "$mg_usage" 64; effort=$2; shift 2 ;;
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
      mg_run build_record_command "$n" --head "$base" ${model:+--model "$model"} ${effort:+--effort "$effort"} "${names[@]}" ;;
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
      # A fallback review's merge base now is read with a fetch (review_base_now).
      mg_no_http_credential
      mg_fetch_helper "$agent"
      if [ -n "$req" ]; then
        mg_spec "$mg_tmp/spec"
        mg_run status "$n" --request "$mg_tmp/spec"
      fi
      mg_run status "$n" ;;
    ready)
      # <number> --agent <name> --head <commit> [--request], in any order; with --request, the
      # spec on standard input.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --head) [ $# -ge 2 ] && [ -z "$base" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; base=$2; shift 2 ;;
          --request) [ -z "$req" ] || mg_die "$mg_usage" 64; req=yes; shift ;;
          '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;;
          *) [ -z "${n:-}" ] || mg_die "$mg_usage" 64; n=$1; shift ;;
        esac
      done
      case "$base" in *[!0123456789abcdef]*) mg_die "$mg_usage" 64 ;; esac
      [ -n "${n:-}" ] && [ -n "$agent" ] && [ "${#base}" -eq 40 ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent" write
      mg_pr_tie "$n" "$agent"
      mg_reviewer_settings "$home"
      mg_no_http_credential
      mg_fetch_helper "$agent"
      if [ -n "$req" ]; then
        mg_spec "$mg_tmp/spec"
        mg_run ready_command "$n" --head "$base" --request "$mg_tmp/spec"
      fi
      mg_run ready_command "$n" --head "$base" ;;
    review)
      # [--outside [--all]] <number> --agent <name> [--request] [--require-ci], in any order;
      # with --request, the spec on standard input. --all, the outside review's alone, takes no
      # value: it passes the fixed word --all on.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --outside) [ -z "$outside" ] || mg_die "$mg_usage" 64; outside=yes; shift ;;
          --all) [ -z "$all" ] || mg_die "$mg_usage" 64; all=yes; shift ;;
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          --request) [ -z "$req" ] || mg_die "$mg_usage" 64; req=yes; shift ;;
          --require-ci) [ -z "$ci" ] || mg_die "$mg_usage" 64; ci=yes; shift ;;
          '' | 0* | *[!0-9]*) mg_die "$mg_usage" 64 ;;
          *) [ -z "${n:-}" ] || mg_die "$mg_usage" 64; n=$1; shift ;;
        esac
      done
      [ -n "${n:-}" ] && [ -n "$agent" ] || mg_die "$mg_usage" 64
      [ -z "$all" ] || [ -n "$outside" ] || mg_die "$mg_usage" 64
      mg_gh_steps "$home" "$agent" write
      mg_reviewer_settings "$home"
      [ -z "$req" ] || mg_spec "$mg_tmp/spec"
      mg_review "$home" "$agent" "$n" "$req" "$ci" "$outside" "$all" ;;
    second-opinion)
      # [--first] --agent <name>, in either order; the idea on standard input. Any other word,
      # an option naming a lead included, is a usage error: Claude leads. --first takes no value:
      # it passes the fixed mode yes on.
      shift
      while [ $# -gt 0 ]; do
        case "$1" in
          --first) [ -z "$first" ] || mg_die "$mg_usage" 64; first=yes; shift ;;
          --agent) [ $# -ge 2 ] && [ -z "$agent" ] && [ -n "$2" ] || mg_die "$mg_usage" 64; agent=$2; shift 2 ;;
          *) mg_die "$mg_usage" 64 ;;
        esac
      done
      [ -n "$agent" ] || mg_die "$mg_usage" 64
      [ -f "$mg_module/lib/adapter.sh" ] && [ -f "$mg_module/lib/second-opinion.sh" ] ||
        mg_die "second-opinion needs the mentat-reviewers module beside mentat-git, in $mg_module, which was not found; no second opinion"
      mg_gh_steps "$home" "$agent"
      mg_reviewer_settings "$home"
      mg_spec "$mg_tmp/idea" idea
      mg_opinion "$home" "$agent" "${first:-no}" ;;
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
