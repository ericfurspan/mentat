# shellcheck shell=bash
# mentat-git review and second-opinion. Sourced by lib/mentat-git.sh.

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
# review_tmp: the run's temporary folder, in the gate's own in the git directory (mktemp -d with
# no template ignores TMPDIR on macOS).
review_tmp() { mktemp -d "$mg_tmp/review.XXXXXX"; }
# review_checkout <folder> [<commit>]: the commit's files (the caller's head when not given) in a
# new folder, from git objects alone through an index of its own, each committed symlink a
# plain file holding its target; no worktree record or hook. Returns 1 when it cannot.
review_checkout() {
  local c=${2:-$head} gd=$1.git
  # Its own git directory beside it, as a linked worktree's is but under no worktrees folder,
  # so git there reads the commit as HEAD in a work tree and no worktree record is made: HEAD
  # the commit, commondir the repository's, the index the checkout's; the folder's .git file
  # names it. All of it is in the run's temporary folder, removed with it.
  c=$(mg_git rev-parse --verify -q "$c^{commit}") && mkdir -- "$1" "$gd" &&
    printf '%s\n' "$c" >"$gd/HEAD" && printf '%s\n' "$mg_common" >"$gd/commondir" &&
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

# mg_review <account home> <agent> <number> <spec given> <require ci> <outside> [<all>]: after
# mg_gh_steps write and any spec read, ties pull request <number> as pr comment does, then runs
# the local review, or with <outside> the outside review, with <all> on every eligible reviewer,
# with its output and exits.
mg_review() {
  local home=$1 agent=$2 n=$3 outside=$6 all=${7:-} claude="" args=()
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
    # mentat review --outside's own arguments: --all, --request <file>, --require-ci, the number.
    [ -z "$all" ] || args+=(--all)
    [ -z "$4" ] || args+=(--request "$mg_tmp/spec")
    [ -z "$5" ] || args+=(--require-ci)
    mg_run mg_review_outside "$home" ${args[@]+"${args[@]}"} "$n"
  fi
  # shellcheck disable=SC2034 # read by lib/shared/review.sh's read_request and lib/shared/ci.sh's wait_for_ci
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

# mg_opinion <account home> <agent> <first, yes or no>: after mg_gh_steps, the settings and the
# idea, runs the second opinion with its output and exits.
mg_opinion() {
  mg_no_http_credential
  mg_reviewer_env "$1" "$2" "no second opinion"
  mg_run mg_opinion_run "$1" "$3"
}
# mg_opinion_run <account home> <first>: the module's second opinion on the idea, with HOME,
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
  opinion_repo "$mg_tmp/idea" "the idea on standard input" "$2"
}
# mg_opinion_reviewers, the gate's reviewers_here for a second opinion: origin's default branch
# as github.com reports it now, fetched over https with the agent's read-only token into a ref of
# the run's own, removed once read, is mg_opinion_commit, the one commit both the reviewer list
# (its .claude/settings.json, as lib/shared/reviewers.sh's reviewers_read reads it) and the reviewers read,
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
