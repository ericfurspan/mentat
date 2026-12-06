# shellcheck shell=bash
# mentat build-record, and the build records mentat status reads. Sourced by bin/mentat.

# A build record is a pull request comment naming who built the commits since the
# previous record, so a review can be left to agents that did not build them. Only
# records by the account gh is signed in as count, as for review comments.
# tests/run fails when the record's heading or lines change where they are written.

BUILD_RECORD_USAGE="usage: mentat build-record <pull request number> --head <commit> <name>..."

# Parses raw paginated issue-comments JSON on stdin into one JSON array of the build
# records by $1, oldest first: {head, names: [...], commits: [...]}. A comment whose
# heading or "Built by" line does not parse is not a record.
build_records_json() { # $1 this account's login (reads raw comments JSON from stdin)
  jq -cs --arg me "$1" '
    [ .[][] | select(.user.login == $me) | (.body | split("\n") | map(sub("\r$"; ""))) as $l |
      ($l[0] | capture("^## Build record of (?<sha>[0-9a-f]{40})$")?) as $h | select($h != null) |
      ([$l[] | capture("^- Built by: (?<n>[a-z0-9-]+(, [a-z0-9-]+)*)$")? | .n] | .[0]) as $n | select($n != null) |
      {head: $h.sha, names: ($n | split(", ")), commits: [$l[] | capture("^  - (?<s>[0-9a-f]{40})$")? | .s]} ]'
}

# Reads pull request $2's commits in repository $1 from GitHub, as one JSON array of
# {sha, parents: [...]} in GitHub's order.
build_commits() { # $1 repo, $2 pull request
  gh_call api --paginate "repos/$1/pulls/$2/commits" | jq -cs 'add // [] | map({sha, parents: [.parents[].sha]})'
}

# The text after "built: " in mentat status, from comments JSON $1 by account $2 and
# commits JSON $3 (build_commits): each name with the number of the pull request's
# commits a record naming it covers ("no build records" with none), then the short ids of
# the commits no record covers. A commit two records cover counts once for each name either
# gives.
build_summary() { # $1 comments JSON, $2 login, $3 commits JSON
  local recs
  recs=$(build_records_json "$2" <<<"$1") || return 1
  jq -rn --argjson r "$recs" --argjson c "$3" '
    (reduce $r[] as $x ({}; reduce $x.commits[] as $s (.; .[$s] = ((.[$s] // []) as $o | $o + ($x.names - $o))))) as $by |
    (reduce ($c[] | $by[.sha] // empty | .[]) as $n ([];
      if any(.[]; .[0] == $n) then map(if .[0] == $n then [.[0], .[1] + 1] else . end) else . + [[$n, 1]] end)) as $counts |
    [$c[] | select($by[.sha] == null) | .sha[0:7]] as $none |
    (if ($r | length) == 0 then "no build records" elif ($counts | length) == 0 then "no recorded commits"
     else [$counts[] | "\(.[0]): \(.[1])"] | join(", ") end)
    + (if ($none | length) > 0 then "; not covered: " + ($none | join(", ")) else "" end)'
}

# Only agents that did not build the newest changes review them. A reviewer, claude for
# the local review and its MENTAT_REVIEWERS name otherwise, is eligible on a head when no
# build record names it for the head's round: the pull request's commits the head reaches
# and the last head an eligible reviewer finished on, other than this head, does not
# reach; every commit the head reaches when there is no such head or it is no longer
# among the commits. Reviewed heads are walked oldest first, each round from the heads
# before it. With $own yes (outside reviewers off or none listed) Claude is eligible on
# every head, its own build included; with $need yes (outside reviewers listed) a round
# holding a commit no record covers has no eligible reviewer; with both no (outside
# reviewers unknown) no outside reviewer is eligible. A reviewed head no longer
# among the commits cannot be walked: its reviews count and it ends any earlier round.
# With the commits unread ($c null), only Claude with $own yes is eligible.
# shellcheck disable=SC2016 # the $ names are jq's own
REVIEW_ROUND_JQ='
  def finished: test("^(clean|non-blocking-only|blocking|no-findings|findings)$");
  (if $c == null then {} else $c | map({key: .sha, value: .parents}) | from_entries end) as $g |
  def reach($p): {seen: {($p): true}, todo: [$p]}
    | until(.todo == []; .todo[0] as $x | .todo |= .[1:]
      | reduce ($g[$x] // [])[] as $y (.; if .seen[$y] then . else .seen[$y] = true | .todo += [$y] end))
    | .seen;
  (reduce $r[] as $x ({}; reduce $x.commits[] as $s (.; .[$s] = ((.[$s] // []) as $o | $o + ($x.names - $o))))) as $by |
  def round($s; $a): ([$a[] | select(. != $s)] | last) as $p |
    if $c == null then {from: $p, built: {}, uncovered: [], unread: true}
    elif $g[$s] == null then {from: $p, built: {}, uncovered: [$s]}
    else reach($s) as $n | (if $p == null or $g[$p] == null then {} else reach($p) end) as $o |
      [$c[].sha | select($n[.] and ($o[.] | not))] as $in |
      {from: (if $p != null and $g[$p] != null then $p else null end),
       built: (reduce $in[] as $x ({}; reduce ($by[$x] // [])[] as $m (.; .[$m] = $x))),
       uncovered: [$in[] | select($by[.] == null)]}
    end;
  def eligible($i; $n): ($n == "claude" and $own == "yes")
    or (($n == "claude" or $own == "yes" or $need == "yes") and ($i.unread | not) and $i.built[$n] == null and ($need != "yes" or ($i.uncovered | length) == 0));
  def fin($l): if $l[0] == "local" then (if $l[2] != "incomplete" then ["claude"] else [] end)
    else [$l[4] | split(";")[] | split("=") | select(length == 2 and (.[1] | finished)) | .[0]] end;
  ($lines | split("\n") | map(select(length > 0) | split(" "))) as $L |
  (reduce $L[] as $l ({anchors: [], out: []};
    $l[1] as $s |
    if $s == $h then .out += [{l: $l}]
    elif $c != null and $g[$s] == null then (if (fin($l) | length) > 0 then .anchors += [$s] else . end) | .out += [{l: $l, keep: true}]
    else round($s; .anchors) as $i |
      (if any(fin($l)[]; eligible($i; .)) then .anchors += [$s] else . end) | .out += [{l: $l, i: $i}]
    end)) as $w |
  round($h; $w.anchors) as $hi |
  if $want == "head" then $hi
  else $w.out[] | (.i // $hi) as $i | .l as $l |
    if .keep then $l | join(" ")
    elif $l[0] == "local" then select($l[2] == "incomplete" or eligible($i; "claude")) | $l | join(" ")
    else $l[:4] + [$l[4] | split(";") | map(split("=") as $p |
        if ($p | length) == 2 and ($p[1] | finished) and (eligible($i; $p[0]) | not) then "\($p[0])=\($p[1])-ineligible" else . end) | join(";")] | join(" ")
    end
  end'

# Sets the caller's round_lines, status_comments_json lines $1 with each finished review by
# a reviewer not eligible on its head left out (a local line) or marked "<result>-ineligible"
# (an outside reviewer's), and round_head, the round of head $4 as JSON: from (the head it
# starts after, or null for the whole pull request), built (each name a record gives for it,
# with the newest commit it built) and uncovered (its commits no record covers). $2 is the
# comments JSON by account $3; $5 the commits JSON (build_commits), or empty when unread;
# $6 own and $7 need, yes or no, as REVIEW_ROUND_JQ says.
# shellcheck disable=SC2034 # round_lines and round_head are the caller's
review_rounds() { # $1 lines, $2 comments JSON, $3 login, $4 head, $5 commits JSON or "", $6 own, $7 need
  local recs
  recs=$(build_records_json "$3" <<<"$2") || return 1
  round_lines=$(jq -rn --arg lines "$1" --argjson r "$recs" --argjson c "${5:-null}" --arg h "$4" --arg own "$6" --arg need "$7" --arg want lines "$REVIEW_ROUND_JQ") || return 1
  round_head=$(jq -cn --arg lines "$1" --argjson r "$recs" --argjson c "${5:-null}" --arg h "$4" --arg own "$6" --arg need "$7" --arg want head "$REVIEW_ROUND_JQ") || return 1
}

# Sets the caller's round_own and round_need from the outside reviewers here
# (reviewers_here, which sets and clears an EXIT trap, so call it before setting one): with
# names listed, records are needed (need yes); off or none listed, Claude reviews its own
# build too (own yes) and no record is needed; unknown, neither.
# shellcheck disable=SC2034,SC2154 # round_own and round_need are the caller's; reviewers_here sets reviewers
review_own_need() {
  reviewers_here
  round_own=no round_need=no
  case "$reviewers" in
    on) if [ -n "$reviewers_list" ]; then round_need=yes; else round_own=yes; fi ;;
    off) round_own=yes ;;
  esac
}

# Whether reviewer $1 is eligible on the head review_rounds read, with own $2 and need $3:
# returns 0, or prints why not and returns 1.
review_eligible() { # $1 name, $2 own, $3 need
  local why
  why=$(jq -r --arg n "$1" --arg own "$2" --arg need "$3" '
    (if .from == null then "the whole pull request" else "the commits since \(.from[0:7])" end) as $round |
    if $n == "claude" and $own == "yes" then empty
    elif .unread then "the commits of the pull request could not be read"
    elif .built[$n] != null then "\($n) built \(.built[$n][0:7]), in \($round)"
    elif $need == "yes" and (.uncovered | length) > 0 then "no build record covers \([.uncovered[][0:7]] | join(", ")), in \($round)"
    else empty end' <<<"$round_head") || why="the build records could not be read"
  [ -n "$why" ] || return 0
  printf '%s\n' "$why"
  return 1
}

# build_record_tmp: makes the file the record is written to before it is posted and prints its
# path; mentat-git makes it in its own temporary folder.
build_record_tmp() { mktemp; }

# mentat build-record <PR> --head <commit> <name>...: posts the build record of the
# pull request's head, which must be <commit>, naming who built the commits since the
# previous record whose head is still in the pull request's commits (other than the head
# itself), or since the pull request's base when there is none. Each name covers every
# commit in the range. 0 posted, 1 a read or the post failed, 3 the head is not <commit>
# (nothing posted), 64 usage.
build_record_command() {
  local pr="" want="" names="" list="" n repo me info head base commits recs range from count body tmp url held
  while [ $# -gt 0 ]; do
    case "$1" in
      --head) [ $# -ge 2 ] && [ -z "$want" ] || die "$BUILD_RECORD_USAGE" 64; want=$2; shift 2 ;;
      -*) die "$BUILD_RECORD_USAGE" 64 ;;
      *)
        if [ -z "$pr" ]; then pr=$1; shift; continue; fi
        # A name has the shape MENTAT_REVIEWERS accepts: lowercase letters, digits and hyphens.
        case "$1" in '' | *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) die "$BUILD_RECORD_USAGE" 64 ;; esac
        case " $names " in *" $1 "*) ;; *) names="$names $1" ;; esac
        shift ;;
    esac
  done
  case "$pr" in '' | *[!0-9]*) die "$BUILD_RECORD_USAGE" 64 ;; esac
  case "$want" in *[!0123456789abcdef]*) die "$BUILD_RECORD_USAGE" 64 ;; esac
  [ ${#want} -eq 40 ] && [ -n "$names" ] || die "$BUILD_RECORD_USAGE" 64
  names=${names# }
  list=${names// /, }

  command -v jq >/dev/null 2>&1 || die "jq is not installed; nothing posted"
  if ! repo=$(gh_call repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    die "could not read the repository with gh; nothing posted"
  fi
  if ! me=$(gh_login) || [ -z "$me" ]; then die "could not read which GitHub account gh is signed in as; nothing posted"; fi
  info=$(gh_call pr view "$pr" --json headRefOid,baseRefName) || die "could not read pull request #$pr; nothing posted"
  head=$(jq -r '.headRefOid // empty' <<<"$info")
  base=$(jq -r '.baseRefName // empty' <<<"$info")
  { [ -n "$head" ] && [ -n "$base" ]; } || die "could not read pull request #$pr; nothing posted"
  [ "$head" = "$want" ] || die "the head of #$pr is $head, not $want; nothing posted" 3
  commits=$(build_commits "$repo" "$pr") || die "could not read the commits of #$pr; nothing posted"
  recs=$(gh_call api --paginate "repos/$repo/issues/$pr/comments" | build_records_json "$me") || die "could not read the comments on #$pr; nothing posted"
  # The first line is the previous record's head, or empty for the base; then each commit
  # the head reaches and that head does not, in GitHub's order. Reach is followed through
  # the parents among the pull request's own commits, so a merge counts as any commit.
  range=$(jq -rn --argjson c "$commits" --argjson r "$recs" --arg h "$head" '
    ($c | map({key: .sha, value: .parents}) | from_entries) as $g |
    def reach($p): {seen: {($p): true}, todo: [$p]}
      | until(.todo == []; .todo[0] as $x | .todo |= .[1:]
        | reduce ($g[$x] // [])[] as $y (.; if .seen[$y] then . else .seen[$y] = true | .todo += [$y] end))
      | .seen;
    if $g[$h] == null then error("the head is not among the commits") else
      ([$r[].head | select(. != $h and $g[.] != null)] | last) as $p |
      (if $p == null then {} else reach($p) end) as $old |
      reach($h) as $new |
      ($p // ""), ($c[].sha | select($new[.] and ($old[.] | not)))
    end') || die "could not find the commits of #$pr up to its head $head; nothing posted"
  from=$(head -n 1 <<<"$range")
  range=$(tail -n +2 <<<"$range")
  count=$(grep -c . <<<"$range")
  body=$(build_record_tmp) || die "could not write the record; nothing posted"
  # shellcheck disable=SC2064 # expand now, so the path is fixed when the trap is set
  trap "rm -f $(printf %q "$body")" EXIT
  {
    printf '## Build record of %s\n\n' "$head"
    printf '<details><summary>Built by %s (%s commits)</summary>\n\n' "$list" "$count"
    printf -- '- Built by: %s\n' "$list"
    if [ -n "$from" ]; then
      printf -- '- Range: %s..%s (from the previous build record)\n' "$from" "$head"
    else
      printf -- '- Range: %s..%s (from the base of the pull request)\n' "$base" "$head"
    fi
    printf -- '- Commits (%s):\n' "$count"
    while read -r n; do printf -- '  - %s\n' "$n"; done <<<"$range"
    printf '\n</details>\n'
  } >"$body" || die "could not write the record; nothing posted"
  if held=$(held_comment "$(cat "$body")" "$repo"); then die "$held"; fi
  if ! tmp=$(gh_call pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$tmp" ]; then
    die "could not read pull request #$pr; nothing posted"
  fi
  [ "$tmp" = "$head" ] || die "the head of #$pr moved from $head to $tmp; nothing posted" 3
  url=$(gh_own_post pr comment "$pr" --body-file "$body") || die "could not post the build record on #$pr"
  printf 'posted the build record of %s on #%s (%s commits, built by %s): %s\n' "$head" "$pr" "$count" "$list" "$url"
}
