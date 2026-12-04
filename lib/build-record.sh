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
  gh api --paginate "repos/$1/pulls/$2/commits" | jq -cs 'add // [] | map({sha, parents: [.parents[].sha]})'
}

# The text after "built: " in mentat status, from comments JSON $1 by account $2 and
# commits JSON $3 (build_commits): each name with the number of the pull request's
# commits a record naming it covers, then the short ids of the commits no record covers;
# "no build records" with none. A commit two records cover counts once for each name either
# gives.
build_summary() { # $1 comments JSON, $2 login, $3 commits JSON
  local recs
  recs=$(build_records_json "$2" <<<"$1") || return 1
  jq -rn --argjson r "$recs" --argjson c "$3" '
    if ($r | length) == 0 then "no build records" else
      (reduce $r[] as $x ({}; reduce $x.commits[] as $s (.; .[$s] = ((.[$s] // []) as $o | $o + ($x.names - $o))))) as $by |
      (reduce ($c[] | $by[.sha] // empty | .[]) as $n ([];
        if any(.[]; .[0] == $n) then map(if .[0] == $n then [.[0], .[1] + 1] else . end) else . + [[$n, 1]] end)) as $counts |
      [$c[] | select($by[.sha] == null) | .sha[0:7]] as $none |
      (if ($counts | length) == 0 then "no recorded commits" else [$counts[] | "\(.[0]): \(.[1])"] | join(", ") end)
      + (if ($none | length) > 0 then "; not covered: " + ($none | join(", ")) else "" end)
    end'
}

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
  if ! repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || [ -z "$repo" ]; then
    die "could not read the repository with gh; nothing posted"
  fi
  if ! me=$(gh api user --jq .login) || [ -z "$me" ]; then die "could not read which GitHub account gh is signed in as; nothing posted"; fi
  info=$(gh pr view "$pr" --json headRefOid,baseRefName) || die "could not read pull request #$pr; nothing posted"
  head=$(jq -r '.headRefOid // empty' <<<"$info")
  base=$(jq -r '.baseRefName // empty' <<<"$info")
  { [ -n "$head" ] && [ -n "$base" ]; } || die "could not read pull request #$pr; nothing posted"
  [ "$head" = "$want" ] || die "the head of #$pr is $head, not $want; nothing posted" 3
  commits=$(build_commits "$repo" "$pr") || die "could not read the commits of #$pr; nothing posted"
  recs=$(gh api --paginate "repos/$repo/issues/$pr/comments" | build_records_json "$me") || die "could not read the comments on #$pr; nothing posted"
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
  body=$(mktemp) || die "could not write the record; nothing posted"
  # shellcheck disable=SC2064 # expand now, so the path is fixed when the trap is set
  trap "rm -f $(printf %q "$body")" EXIT
  {
    printf '## Build record of %s\n\n' "$head"
    printf -- '- Built by: %s\n' "$list"
    if [ -n "$from" ]; then
      printf -- '- Range: %s..%s (from the previous build record)\n' "$from" "$head"
    else
      printf -- '- Range: %s..%s (from the base of the pull request)\n' "$base" "$head"
    fi
    printf -- '- Commits (%s):\n' "$count"
    while read -r n; do printf -- '  - %s\n' "$n"; done <<<"$range"
  } >"$body" || die "could not write the record; nothing posted"
  if held=$(held_comment "$(cat "$body")" "$repo"); then die "$held"; fi
  if ! tmp=$(gh pr view "$pr" --json headRefOid --jq .headRefOid) || [ -z "$tmp" ]; then
    die "could not read pull request #$pr; nothing posted"
  fi
  [ "$tmp" = "$head" ] || die "the head of #$pr moved from $head to $tmp; nothing posted" 3
  url=$(gh pr comment "$pr" --body-file "$body") || die "could not post the build record on #$pr"
  printf 'posted the build record of %s on #%s (%s commits, built by %s): %s\n' "$head" "$pr" "$count" "$list" "$url"
}
