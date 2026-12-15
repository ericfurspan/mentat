# shellcheck shell=bash
# mentat status. Sourced by bin/mentat.

# Status prints one line of a pull request's review state, read from the comments
# the review commands post (lib/review.sh, and the reviewers module's outside review),
# the owner's review and whether the description has the "Decisions and Risks" section,
# where the calls made without the maintainer are logged, or its older "Calls made without
# the maintainer" heading; then a second line, starting "built:", from the build records
# (lib/build-record.sh). Only finished reviews by reviewers eligible on their head count
# (review_rounds there), so it also reads the outside reviewers here as mentat reviewers
# does. It posts, edits and pushes nothing. Only comments by the account
# gh is signed in as count: anyone who can comment could post the same text.
# tests/run fails when a comment heading these match changes where it is written.

# Parses raw paginated issue-comments JSON on stdin into one summary line per review comment
# by $1, oldest first:
#   "local <sha> <clean|non-blocking-only|blocking|no-findings|findings|incomplete> <fingerprint> [<models> [fallback=[<merge base>]]]"
#   "outside <sha> <fingerprint> <names> <results>"
# <models> are the models the review's record says ran, separated by commas, each kept to
# model-name characters; fallback= follows when its record, above the reply, says it ran as the
# fallback review (lib/review.sh), with the merge base it reviewed from when the record gives one. A reviewer that stopped at its usage quota has the result quota.
# Legacy "no findings" and "findings" headings are kept for pull requests open across the
# change. Any other comment is not read, an outside reviewer's own comment from before the
# outside review included.
status_comments_json() { # $1 this account's login (reads raw comments JSON from stdin)
  jq -rs --arg me "$1" '
    def review($who): capture("^## Local " + $who + " review of (?<sha>[0-9a-f]{40}): (?<res>clean|non-blocking only|blocking|no findings|findings|incomplete), spec fingerprint (?<fp>[^ ]+)$");
    .[][] | select(.user.login == $me) | (.body | split("\n") | map(sub("\r$"; ""))) as $l | $l[0] as $h |
    if ($h | test("^## Local Claude review of ")) then
      ([$l[] | capture("^- Model: (?<m>.*)$")? | .m][0] // "" | sub(" \\(asked for .*\\)$"; "") | split(", ")
        | map(gsub("[^A-Za-z0-9._:/@\\[\\]-]"; "") | select(length > 0)) | join(",")) as $m |
      (($l | index("---") // length) as $e | [$l[:$e][] | select(startswith("- Fallback review: "))][0]) as $fb |
      ([$fb // "" | capture(", merge base (?<b>[0-9a-f]{40})$")? | .b][0] // "") as $fbase |
      $h | review("Claude") | "local \(.sha) \(.res | gsub(" "; "-")) \(.fp)" + (if $m == "" then "" else " " + $m + (if $fb != null then " fallback=" + $fbase else "" end) end)
    elif ($h | test("^## Outside review of [0-9a-f]{40}: spec fingerprint [^ ,]+, reviewers [a-z0-9-]+(, [a-z0-9-]+)*$")) then
      ($h | capture("^## Outside review of (?<sha>[0-9a-f]{40}): spec fingerprint (?<fp>[^ ,]+), reviewers (?<list>.*)$")) as $c |
      ($l[2:] | (index("") // length) as $e | .[:$e]) as $rows |
      ([$rows[] | capture("^- (?<n>[a-z0-9-]+): (?<r>clean|non-blocking only|blocking|findings|no findings|did not finish|skipped|builder|quota)")? | "\(.n)=\(.r | gsub(" "; "-"))"] | join(";")) as $r |
      "outside \($c.sha) \($c.fp) \($c.list | gsub(", "; ",")) \(if $r == "" then "none" else $r end)"
    else empty end'
}

# The jq test for a (blocking) finding line among a comment's lines.
STATUS_HAS_BLOCKING_JQ='def has_blocking: any(.[]; test("^[ \t]*([-*+]|[0-9]+\\.)?[ \t]*(\\*\\*)?\\(blocking\\)"));'

# Prints all prior blocking review comment bodies (oldest first, separated by ---) by $1 on
# heads other than $2 with spec fingerprint $3, from raw paginated comments JSON on stdin.
# Includes Local Claude blocking and legacy findings comments, Outside reviews where any
# reviewer posted blocking or legacy findings, and incomplete/did-not-finish review comments
# containing a (blocking) finding line.
status_prior_blocking_json() { # $1 login, $2 cur_head, $3 cur_fp (reads raw comments JSON from stdin)
  jq -rs --arg me "$1" --arg head "$2" --arg fp "$3" "$STATUS_HAS_BLOCKING_JQ"'
    [ .[][] | select(.user.login == $me) |
      (.body | split("\n") | map(sub("\r$"; ""))) as $l | $l[0] as $h |
      if ($h | test("^## Local Claude review of ")) then
        ($h | capture("^## Local Claude review of (?<sha>[0-9a-f]{40}): (?<res>clean|non-blocking only|blocking|no findings|findings|incomplete), spec fingerprint (?<fp>[^ ]+)$")?) as $c |
        select($c != null and $c.sha != $head and $c.fp == $fp and
          ($c.res == "blocking" or $c.res == "findings" or ($c.res == "incomplete" and ($l | has_blocking)))) |
        .body
      elif ($h | test("^## Outside review of [0-9a-f]{40}: spec fingerprint [^ ,]+, reviewers [a-z0-9-]+(, [a-z0-9-]+)*$")) then
        ($h | capture("^## Outside review of (?<sha>[0-9a-f]{40}): spec fingerprint (?<fp>[^ ,]+), reviewers (?<list>.*)$")) as $c |
        ($l[2:] | (index("") // length) as $e | .[:$e]) as $rows |
        ([$rows[] | capture("^- (?<n>[a-z0-9-]+): (?<r>clean|non-blocking only|blocking|findings|no findings|did not finish|skipped|builder)")? | .r]) as $r |
        select($c.sha != $head and $c.fp == $fp and
          (any($r[]; . == "blocking" or . == "findings") or (any($r[]; . == "did not finish") and ($l | has_blocking)))) |
        .body
      else empty end
    ] | join("\n\n---\n\n")'
}

# Prints "<fingerprint> <name>" for each reviewer given a did not finish row in an outside
# comment by $1 on $2 whose own <details> block marks a (blocking) finding line, from raw
# comments JSON on stdin. A reviewer's block is one whose summary, lowercased, is its name or
# starts with its name and a colon, as the outside review writes it (its adapter's display name,
# else its name); a line in another reviewer's block never marks it.
status_unfinished_blocking_json() { # $1 login, $2 sha (reads raw comments JSON from stdin)
  jq -rs --arg me "$1" --arg head "$2" "$STATUS_HAS_BLOCKING_JQ"'
    .[][] | select(.user.login == $me) | (.body | split("\n") | map(sub("\r$"; ""))) as $l | $l[0] as $h |
    select($h | test("^## Outside review of [0-9a-f]{40}: spec fingerprint [^ ,]+, reviewers [a-z0-9-]+(, [a-z0-9-]+)*$")) |
    ($h | capture("^## Outside review of (?<sha>[0-9a-f]{40}): spec fingerprint (?<fp>[^ ,]+), reviewers")) as $c |
    select($c.sha == $head) |
    [range(0; $l | length) as $i | ($l[$i] | capture("^<details><summary>(?<s>.*)</summary>$")) as $m |
      {s: ($m.s | ascii_downcase), b: ($l[$i + 1:] | (index("</details>") // length) as $e | .[:$e])}] as $blocks |
    ($l[2:] | (index("") // length) as $e | .[:$e])[] | capture("^- (?<n>[a-z0-9-]+): did not finish")? | .n as $n |
    select(any($blocks[]; (.s == $n or (.s | startswith($n + ":"))) and (.b | has_blocking))) | "\($c.fp) \($n)"'
}

# Prints the latest prior head SHA (other than $4) where the reviewer completed a review
# for spec fingerprint $5, from status_comments_json lines $1; prints nothing if none.
# $2 is "local" (for Local Claude, $3 empty) or "outside" (for outside reviewer named $3).
status_prev_head() { # $1 lines, $2 local|outside, $3 reviewer name or "", $4 cur_head, $5 cur_fp
  local lines=$1 mode=$2 who=$3 cur_head=$4 cur_fp=$5
  local kind sha a b c prev=""
  while read -r kind sha a b c; do
    [ -n "$kind" ] || continue
    [ "$sha" != "$cur_head" ] || continue
    if [ "$mode" = local ]; then
      # A fallback review (its record, fallback=) is never where a later review starts.
      case " ${c:-} " in *" fallback="*) continue ;; esac
      [ "$kind" = local ] && [ "$a" != incomplete ] && [ "$b" = "$cur_fp" ] && prev=$sha
    else
      [ "$kind" = outside ] && [ "$a" = "$cur_fp" ] || continue
      case ";${c:-};" in
        *";$who=clean;"* | *";$who=non-blocking-only;"* | *";$who=blocking;"* | *";$who=no-findings;"* | *";$who=findings;"*)
          prev=$sha ;;
      esac
    fi
  done <<<"$lines"
  printf '%s' "$prev"
}

# Whether an outside review's results string $1 has at least one finished reviewer.
outside_has_finished() {
  case ";${1:-};" in
    *"=clean;"* | *"=non-blocking-only;"* | *"=blocking;"* | *"=no-findings;"* | *"=findings;"*) return 0 ;;
  esac
  return 1
}

# Summarizes completed reviews in status_comments_json lines $1.
# Optional arguments: $2 current head SHA, $3 current spec fingerprint, $4 outside reviewer list (comma-separated).
# A reviewed head is a distinct commit SHA with at least one completed review by this account:
# a Local Claude review other than incomplete, or an Outside review with at least one finished reviewer.
# Sets the caller's reviewed_heads, prior_heads (distinct reviewed heads other than $2),
# last, last_fp (the latest completed Local Claude review), local_on_head, local_same_fp,
# outside_on_head and outside_same_match. Also read by mentat review and mentat review --outside.
status_heads() {
  local lines=$1 cur_head=${2:-} cur_fp=${3:-} cur_names=${4:-}
  local kind sha a b c seen_heads=" " seen_prior=" "
  reviewed_heads=0 prior_heads=0 last="" last_fp=""
  local_on_head=0 local_same_fp=no outside_on_head=0 outside_same_match=no
  while read -r kind sha a b c; do
    [ -n "$kind" ] || continue
    case "$kind" in
      local)
        [ "$a" != incomplete ] || continue
        last=$sha last_fp=$b
        if [ -n "$cur_head" ] && [ "$sha" = "$cur_head" ]; then
          local_on_head=$((local_on_head + 1))
          [ -n "$cur_fp" ] && [ "$b" = "$cur_fp" ] && local_same_fp=yes
        fi ;;
      outside)
        outside_has_finished "$c" || continue
        if [ -n "$cur_head" ] && [ "$sha" = "$cur_head" ]; then
          outside_on_head=$((outside_on_head + 1))
          [ -n "$cur_fp" ] && [ "$a" = "$cur_fp" ] && [ -n "$cur_names" ] && [ "$b" = "$cur_names" ] && outside_same_match=yes
        fi ;;
      *) continue ;;
    esac
    case "$seen_heads" in
      *" $sha "*) ;;
      *) seen_heads="$seen_heads$sha "; reviewed_heads=$((reviewed_heads + 1)) ;;
    esac
    if [ -z "$cur_head" ] || [ "$sha" != "$cur_head" ]; then
      case "$seen_prior" in
        *" $sha "*) ;;
        *) seen_prior="$seen_prior$sha "; prior_heads=$((prior_heads + 1)) ;;
      esac
    fi
  done <<<"$lines"
}

# The review of the owner of repository $1 on its pull request $2, whose head is $3,
# the first that holds: "no single owner" (an organization owns the repository),
# "author" (the owner opened it), "approved on head" (the owner's latest submitted
# review is APPROVED on $3, as skills/review/ready-gate.md reads it), "requested" (the
# owner is among the requested reviewers), else "not requested". Each read is made only
# when the answer needs it; one that fails gives "unknown (<why>)" and stops nothing.
status_owner_review() {
  local owner=${1%%/*} kind state requested
  kind=$(gh_call api "repos/$1" --jq .owner.type) || kind=""
  case "$kind" in
    Organization) echo "no single owner"; return ;;
    User) ;;
    *) echo "unknown (could not read the repository owner)"; return ;;
  esac
  if ! state=$(gh_call pr view "$2" --json author,reviews | jq -r --arg o "$owner" --arg h "$3" '
    ([.reviews[] | select(.author.login == $o and .state != "PENDING")] | sort_by(.submittedAt) | last) as $r
    | if .author.login == $o then "author"
      elif $r != null and $r.state == "APPROVED" and $r.commit.oid == $h then "approved on head"
      else "" end'); then
    echo "unknown (could not read the reviews)"; return
  fi
  if [ -n "$state" ]; then echo "$state"; return; fi
  if ! requested=$(gh_call pr view "$2" --json reviewRequests | jq -r --arg o "$owner" 'any(.reviewRequests[]; .login == $o)'); then
    echo "unknown (could not read the requested reviewers)"; return
  fi
  if [ "$requested" = true ]; then echo requested; else echo "not requested"; fi
}

# Whether the description of pull request $1 has the "Decisions and Risks" section
# (skills/pr/SKILL.md), where the calls made without the maintainer are logged: "present"
# when some line of it, CR stripped, is a Markdown ATX heading with that text, or with the
# older "Calls made without the maintainer" that pull requests opened before it still have,
# at any level, wherever a template puts it, else "missing"; with $2 current, the older heading
# does not count (mentat ready). A read that fails gives "unknown (<why>)" and stops nothing.
# tests/run checks the skill's template still writes that heading.
status_calls_section() {
  local body cr=$'\r'
  if ! body=$(gh_call pr view "$1" --json body --jq .body); then
    echo "unknown (could not read the description)"; return
  fi
  body=${body//$cr/}
  # Drop fenced code blocks: a fence opens on a line of three or more backticks or tildes,
  # indented up to three spaces, and closes on a later line starting with at least as many
  # of the same character; an unclosed fence runs to the end. Outside fences, also drop HTML
  # comment blocks: a line starting, after up to three spaces, with <!-- opens one, which runs
  # through the first line holding --> after that <!--; an unclosed comment runs to the end.
  body=$(awk '
    function run(s, c,   n) { n = 0; while (substr(s, n + 1, 1) == c) n++; return n }
    {
      if (hc) { if (index($0, "-->")) hc = 0; next }
      s = $0; i = 0
      while (i < 3 && substr(s, 1, 1) == " ") { s = substr(s, 2); i++ }
      c = substr(s, 1, 1)
      if (fc == "") {
        if ((c == "`" || c == "~") && run(s, c) >= 3) { fc = c; fn = run(s, c); next }
        if (substr(s, 1, 4) == "<!--") { if (!index(substr(s, 5), "-->")) hc = 1; next }
        print
      } else if (c == fc && run(s, c) >= fn) fc = ""
    }' <<<"$body")
  local headings='Decisions and Risks|Calls made without the maintainer'
  [ "${2:-}" != current ] || headings='Decisions and Risks'
  if grep -Eq "^#{1,6} +($headings)( +#+)? *\$" <<<"$body"; then echo present; else echo missing; fi
}

# status_request <file>: reads the agreed request file as mentat review --request does
# (read_request) and sets the caller's fp to its fingerprint; dies when it cannot.
status_request() {
  local request
  if [ ! -f "$1" ] || [ ! -r "$1" ] || ! request=$(cat "$1"); then
    die "could not read the agreed request file: $1"
  fi
  case "$request" in *[![:space:]]*) ;; *) die "the agreed request file is empty: $1" ;; esac
  if ! fp=$(request_fingerprint "$request") || [ -z "$fp" ]; then die "could not fingerprint the agreed request"; fi
}

# status_state <pull request> [<fingerprint> [current]]: reads the pull request's review state,
# as mentat status prints it, into the caller's variables: repo, me, head, comments, commits,
# lines (the review lines review_rounds keeps), round_own, round_need, round_head, the
# status_heads variables, outside, reviewed, head_done, head_fp, fallback (a fallback review
# of the head, REVIEW_ROUND_JQ: "Claude on <models>; <reviewers> out of usage", else empty), ci
# (none, running, passed or failed), owner, calls (status_calls_section, given current) and built; with a fingerprint,
# spec (the text after "spec: "). Dies when a read it needs fails. mentat status and mentat
# ready (lib/ready.sh) read it alike.
status_state() {
  local pr=$1 want_fp=${2:-} kind sha ofp names results outside_sha="" combined unfinished_blocking checks statuses
  # shellcheck disable=SC2034 # set by reviewers_here
  local reviewers reviewers_list reviewers_why reviewers_def
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    die "could not read the repository with gh"
  fi
  if ! me=$(gh_login) || [ -z "$me" ]; then die "could not read which GitHub account gh is signed in as"; fi
  if ! head=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$head" ]; then die "could not read pull request #$pr"; fi
  comments=$(pr_comments_json "$repo" "$pr") || die "could not read the comments on #$pr"
  lines=$(status_comments_json "$me" <<<"$comments") || die "could not read the comments on #$pr"
  commits=$(build_commits "$repo" "$pr") || commits=""
  # Only finished reviews by reviewers eligible on their head count (review_rounds); with the
  # commits unread, only Claude's where it reviews its own build.
  review_own_need
  review_rounds "$lines" "$comments" "$me" "$head" "$commits" "$round_own" "$round_need" "$(review_base_now "$comments" "$me" "$pr" "$head")" || die "could not read the build records on #$pr"
  lines=$round_lines
  status_heads "$lines"
  # The outside review on the current head, or else on the last head Claude reviewed:
  # the outside comments on that commit, so parallel runs that finish before Claude
  # still show on the head and comment order does not matter.
  outside=none
  while read -r kind sha ofp names results; do
    [ "$kind" = outside ] || continue
    if [ "$sha" = "$head" ]; then
      outside_sha=$sha
    elif [ -z "$outside_sha" ] && [ -n "$last" ] && [ "$sha" = "$last" ]; then
      outside_sha=$sha
    fi
  done <<<"$lines"
  # Its spec is the requested one when an outside comment on that commit has it, else the latest
  # comment's; every outside comment on that commit and spec adds to it, in the order the
  # reviewers first appear, a reviewer's latest finished result outranking any other, so a rerun
  # that fills a missing reviewer shows with the reviews before it. A reviewer whose did not finish
  # row there has its own block marking a (blocking) finding shows blocking for a later finish
  # without one, so a clean retry does not hide that finding.
  if [ -n "$outside_sha" ]; then
    unfinished_blocking=$(status_unfinished_blocking_json "$me" "$outside_sha" <<<"$comments" | tr '\n' ';') ||
      die "could not read the outside reviews on #$pr"
    combined=$(awk -v s="$outside_sha" -v want="$want_fp" -v hb=";$unfinished_blocking" '
      $1 == "outside" && $2 == s { n++; F[n] = $3; L[n] = $4; R[n] = $5; fp = $3; if ($3 == want) has = 1 }
      END {
        if (has) fp = want
        for (i = 1; i <= n; i++) {
          if (F[i] != fp) continue
          k = split(L[i], a, ",")
          for (j = 1; j <= k; j++) if (!(a[j] in seen)) { seen[a[j]] = 1; order[++m] = a[j] }
          k = split(R[i], b, ";")
          for (j = 1; j <= k; j++) {
            p = index(b[j], "="); if (!p) continue
            who = substr(b[j], 1, p - 1); r = substr(b[j], p + 1)
            fin = r ~ /^(clean|non-blocking-only|blocking|no-findings|findings)$/
            if (fin || !(who in done)) res[who] = r
            if (fin) done[who] = 1
          }
        }
        for (who in res) if (index(hb, ";" fp " " who ";") && res[who] ~ /^(clean|non-blocking-only|no-findings)$/) res[who] = "blocking"
        names = ""; results = ""
        for (j = 1; j <= m; j++) {
          names = names (j > 1 ? "," : "") order[j]
          if (order[j] in res) results = results (results == "" ? "" : ";") order[j] "=" res[order[j]]
        }
        print fp " " names " " (results == "" ? "none" : results)
      }' <<<"$lines") || die "could not read the outside reviews on #$pr"
    read -r ofp names results <<<"$combined"
    results=${results//=did-not-finish/=did not finish}
    results=${results//-ineligible/ (not counted)}
    results=${results//=no-findings/=no findings}
    results=${results//=non-blocking-only/=non-blocking only}
    results=${results//=/: }
    outside="posted on ${outside_sha:0:7} (${results//;/, }; spec fingerprint $ofp"
    if [ -n "$want_fp" ]; then
      if [ "$ofp" = "$want_fp" ]; then outside="$outside, spec matches"; else outside="$outside, spec differs"; fi
    fi
    outside="$outside; reviewers ${names//,/, })"
  fi
  # The head is reviewed when any reviewer finished a review of it: a Local Claude review other
  # than incomplete, or an outside review with a finished reviewer. The latest such comment gives
  # the spec fingerprint. With none, head reviewed names the last commit a Local Claude review
  # finished on and spec: says no review yet, since an older head's spec is not the head's.
  head_fp="" head_done=no fallback=""
  # A local line is "local <sha> <result> <fingerprint> [<models> [fallback]]", an outside line
  # "outside <sha> <fingerprint> <names> <results>".
  while read -r kind sha ofp names results; do
    [ "$sha" = "$head" ] || continue
    if [ "$kind" = local ] && [ "$ofp" != incomplete ]; then
      head_done=yes head_fp=$names
      case "$results" in
        *" fallback")
          results=${results% fallback}
          fallback="Claude on ${results//,/, }; $(jq -r '.quota // ""' <<<"$round_head") out of usage" ;;
      esac
    elif [ "$kind" = outside ] && outside_has_finished "$results"; then head_done=yes head_fp=$ofp
    fi
  done <<<"$lines"
  if [ "$head_done" = yes ]; then reviewed="yes${fallback:+ (fallback review: $fallback)}" last_fp=$head_fp
  elif [ -z "$last" ]; then reviewed="no (no review yet)"
  else reviewed="no (last reviewed ${last:0:7})"; fi
  # CI is the head's check runs and its commit statuses (GitHub's combined status, each
  # context's latest), which a provider may report through instead: none only with neither.
  checks=$(ci_lines "$repo" "$head") || die "could not read CI on $head"
  statuses=$(gh_call api --paginate "repos/$repo/commits/$head/status" | jq -rs '.[].statuses[]?.state') ||
    die "could not read the commit statuses on $head"
  if [ -z "$checks$statuses" ]; then ci=none
  elif grep -q '^fail ' <<<"$checks" || { [ -n "$statuses" ] && grep -qvx 'success\|pending' <<<"$statuses"; }; then ci=failed
  elif grep -q '^pending ' <<<"$checks" || grep -qx pending <<<"$statuses"; then ci=running
  else ci=passed; fi
  if [ -n "$want_fp" ]; then
    if [ "$head_done" = no ]; then spec="no review yet"
    elif [ "$last_fp" = "$want_fp" ]; then spec=matches
    else spec="differs (last review ${last_fp:-none}, file $want_fp)"; fi
  fi
  owner=$(status_owner_review "$repo" "$pr" "$head")
  calls=$(status_calls_section "$pr" "${3:-}")
  # Who made the pull request's commits, from the build records (lib/build-record.sh). A read
  # that fails gives "unknown (<why>)" and stops nothing.
  if [ -z "$commits" ]; then built="unknown (could not read the commits)"
  elif ! built=$(build_summary "$comments" "$me" "$commits"); then built="unknown (could not read the build records)"
  fi
}

status() {
  local pr="" request_file="" fp="" out local_bad="" body slug
  # shellcheck disable=SC2034 # set by local_spec_resolve
  local local_spec_text local_spec_fp local_spec_why
  # shellcheck disable=SC2034 # set and read by status_state
  local repo me head comments commits lines round_lines round_own round_need round_head outside reviewed head_done head_fp fallback ci spec owner calls built
  # shellcheck disable=SC2034 # set by status_heads
  local reviewed_heads prior_heads last last_fp local_on_head local_same_fp outside_on_head outside_same_match
  [ $# -ge 1 ] && pr=$1
  case "$#:${2:-}" in
    1:) ;;
    3:--request) request_file=$3 ;;
    *) pr="" ;;
  esac
  case "$pr" in '' | *[!0-9]*) die "usage: mentat status <pull request number> [--request <file>]" 64 ;; esac
  [ $# -ne 3 ] || status_request "$request_file"
  # With no --request, a pull request carrying the Local spec line (lib/review.sh) is read against
  # the approved spec of the local item linking it; one that cannot be read shows spec: unknown.
  # A description that cannot be read is left to the calls section, which says so.
  if [ $# -eq 1 ] && body=$(gh_call pr view "$pr" --json body --jq .body 2>/dev/null) && local_spec_marked "$body"; then
    if ! slug=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$slug" ]; then local_bad="could not read the repository"
    elif local_spec_resolve "$slug" "$pr"; then fp=$local_spec_fp
    else local_bad=$local_spec_why; fi
  fi
  status_state "$pr" "$fp"
  out="head ${head:0:7}, reviewed heads $reviewed_heads of $REVIEW_HEAD_LIMIT, head reviewed: $reviewed, outside: $outside, ci: $ci"
  if [ -n "$fp" ]; then out="$out, spec: $spec"
  elif [ -n "$local_bad" ]; then out="$out, spec: unknown ($local_bad)"; fi
  out="$out, owner review: $owner, calls section: $calls"
  printf '%s\nbuilt: %s\n' "$out" "$built"
}
