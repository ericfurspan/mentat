# shellcheck shell=bash
# mentat build-record, and the build records mentat status reads. Sourced by bin/mentat.

# A build record is a pull request comment naming who built the commits since the
# previous record, so a review can be left to agents that did not build them. Only
# records by the account gh is signed in as count, as for review comments.
# tests/run fails when the record's heading or lines change where they are written.

BUILD_RECORD_USAGE="usage: mentat build-record <pull request number> --head <commit> [--model <id>] [--effort <level>] <name>..."

# build_record_model_ok <id> and build_record_effort_ok <level>: whether the value is one
# --model and --effort take: a model id of letters, digits, ., _, -, :, /, @, [ and ], as
# providers name models; an effort level of 1 to 16 lowercase letters.
build_record_model_ok() { case "$1" in '' | *[!]ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/@[-]*) return 1 ;; esac; }
build_record_effort_ok() { case "$1" in '' | *[!abcdefghijklmnopqrstuvwxyz]*) return 1 ;; esac && [ "${#1}" -le 16 ]; }

# --- The pull request's Mentat comment ---
# Mentat keeps its records on a pull request (build records, reviews and Ready checks) in one
# comment of the account's, edited in place. Its first line is "## Mentat review", then the
# newest Ready check's line (lib/ready.sh), a table of the build records' builders (with the
# account's separate build records, by time), the newest review whole, its sections open, and
# every other record under History, each Ready check included. Each record (an entry) keeps
# its own text, after a line "<!-- mentat entry N <time> -->", N counting from 1 in the order
# written and <time> when, in UTC (ISO 8601; read with or without it); a line of its own that
# the comment's layout would take as a marker, the History line or a section opened is kept
# with one more space before it, which reading takes off, as it folds the newest review's
# sections again. A record that would take the comment past PR_COMMENT_MAX bytes (GitHub takes
# 65536 characters) starts a new one.
PR_COMMENT_MAX=60000
# The longest a write waits for another's lock on the comment, in seconds.
PR_COMMENT_WAIT=${MENTAT_COMMENT_WAIT_SECONDS:-120}
# shellcheck disable=SC2016 # the $ names are jq's own
PR_COMMENT_JQ='
  def mentat: (.body // "" | gsub("\r"; "") | split("\n")[0]) == "## Mentat review";
  def trimr: sub("\\s+$"; "");
  def hist: "<details><summary>History \\([0-9]+ entr(y|ies)\\)</summary>";
  def time: "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z";
  def quoted: test("^ *(<!-- mentat entry [0-9]+( " + time + ")? -->|" + hist + ")$") or test("^ *<details open>");
  def escape: split("\n") | map(if quoted then " " + . else . end) | join("\n");
  def opened: split("\n") | map(if startswith("<details>") then "<details open>" + ltrimstr("<details>") else . end) | join("\n");
  def unescape: split("\n") | map(if startswith("<details open>") then "<details>" + ltrimstr("<details open>")
    elif startswith(" ") and quoted then .[1:] else . end) | join("\n");
  def entries: (.body // "" | gsub("\r"; "")) as $b | ($b | test("(^|\n)" + hist + "\n")) as $h
    | (reduce ($b | split("\n"))[] as $x ([];
        ([$x | capture("^<!-- mentat entry (?<n>[0-9]+)( (?<t>" + time + "))? -->$")][0]) as $m
        | if $m != null then . + [{n: ($m.n | tonumber), t: $m.t, l: []}] elif length > 0 then .[length - 1].l += [$x] else . end)) as $e
    | [range($e | length) as $i | {n: $e[$i].n, t: $e[$i].t, text: (($e[$i].l | join("\n") | trimr | sub("\n" + hist + "$"; "") | trimr
        | if $h and $i == ($e | length) - 1 then sub("\n</details>$"; "") | trimr else . end | unescape) + "\n")}] | sort_by(.n);
  def kind: .text | split("\n")[0] | if startswith("## Build record of ") then "build" elif startswith("## Local ") or startswith("## Outside ") then "review"
    elif startswith("## Ready check of ") then "ready" else "other" end;
  def field($k): [.text | split("\n")[] | capture("^- " + $k + ": (?<v>.+)$") | .v][0];
  def short: if test("^[0-9a-f]{40}$") then .[0:7] else . end;
  def cell: gsub("\\|"; "\\|");
  def row: ([field("Range") // "" | capture("^(?<f>.+?)\\.\\.(?<h>[0-9a-f]{40}) ")][0] // {f: "?", h: (.text | split("\n")[0] | ltrimstr("## Build record of "))}) as $r
    | "| `\($r.f | short | cell)..\($r.h | short | cell)` (\([.text | split("\n")[] | capture("^- Commits \\((?<k>[0-9]+)\\):$") | .k][0] // "?")) | "
      + ([field("Built by"), field("Model"), field("Effort")] | map(. // "not given" | cell) | join(" | ")) + " |\n";
  def mark: "\n<!-- mentat entry \(.n)\(if .t != null then " " + .t else "" end) -->\n";
  def ready: field("Fallback") as $f | [.text | split("\n")[0] | capture("^## Ready check of (?<h>[0-9a-f]{40}): (?<s>independent|same-model|fallback), reviewers (?<n>[a-z0-9, -]+), spec fingerprint [^ ]+$")
    | "\nReady at \(.h[0:7]): " + if .s == "independent" then "independent review (\(.n))\n"
      elif .s == "fallback" then "fallback review (\($f // "Claude; an outside reviewer out of usage"))\n"
      else "same-model review (Claude reviewed its own build)\n" end][0] // "";
  def render($legacy): ([.[] | select(kind == "review")] | last) as $top | [.[] | select(.n != $top.n)] as $rest
    | ($legacy + [.[] | select(kind == "build")] | sort_by(.at)) as $b
    | "## Mentat review\n"
      + ([.[] | select(kind == "ready")] | last | if . == null then "" else ready end)
      + (if ($b | length) > 0 then "\n| Commits | Built by | Model | Effort |\n| --- | --- | --- | --- |\n" + ([$b[] | row] | join("")) else "" end)
      + (if $top != null then ($top | mark) + ($top.text | escape | opened) else "" end)
      + (if ($rest | length) > 0 then "\n<details><summary>History (\($rest | length) entr\(if ($rest | length) == 1 then "y" else "ies" end))</summary>\n"
          + ([$rest[] | mark + (.text | escape)] | join("")) + "\n</details>\n" else "" end);'

# pr_comments_json <repo> <pull request>: the pull request's comments, read from GitHub, as one
# JSON array, each Mentat comment as one comment per entry, with the entry as its body and the
# time its marker gives (else the comment's) as its created_at, every other comment as it is,
# oldest first: by the time each entry's marker gives (its comment's
# creation for one with none) and each other comment's creation, in the order read for a tie.
pr_comments_json() {
  local raw
  raw=$(gh_call api --paginate "repos/$1/issues/$2/comments") || return 1
  jq -cs "$PR_COMMENT_JQ"' [.[][] | (.created_at // "") as $at
    | if mentat then . as $c | entries[] | (.t // $at) as $t | {at: $t, c: ($c + {body: .text, created_at: $t})} else {at: $at, c: .} end] | sort_by(.at) | map(.c)' <<<"$raw"
}

# pr_comment_lock_root: the folder the lock on a pull request's comment is made in, the
# repository's git folder, which every checkout of it shares; mentat-git names its own.
pr_comment_lock_root() {
  local d
  d=$(git rev-parse --git-common-dir) && [ -n "$d" ] && (cd -P -- "$d" && pwd -P)
}

# pr_comment_add <repo> <pull request> <login> <entry file>: adds the entry to the newest
# Mentat comment by <login> on the pull request, or a new one, and prints the comment's URL.
# One write at a time takes the comment, under a lock in the git folder: a lock older than
# ten minutes outlived its write and is taken over, by one write at a time, under a second
# lock (<lock>.take) and checked again there, so a lock another write has just made in its
# place stays. 1, saying why, when it cannot.
pr_comment_add() {
  local lock i=0 rc
  lock=$(pr_comment_lock_root) || { printf 'mentat: could not find the git folder for the lock on the comment\n' >&2; return 1; }
  lock=$lock/mentat-comment-$2.lock
  until mkdir -- "$lock" 2>/dev/null; do
    if pr_comment_stale "$lock" && mkdir -- "$lock.take" 2>/dev/null; then
      ! pr_comment_stale "$lock" || pr_comment_drop "$lock"
      rmdir -- "$lock.take"
      continue
    fi
    # A takeover's lock older than ten minutes is one whose write ended mid-takeover.
    ! pr_comment_stale "$lock.take" || pr_comment_drop "$lock.take"
    i=$((i + 1))
    [ "$i" -le "$PR_COMMENT_WAIT" ] || { printf 'mentat: another write held the comment on #%s for %s seconds (%s)\n' "$2" "$PR_COMMENT_WAIT" "$lock" >&2; return 1; }
    sleep 1
  done
  pr_comment_write "$@"
  rc=$?
  rm -f -- "$4.comment"
  rmdir -- "$lock" 2>/dev/null
  return "$rc"
}
# pr_comment_stale <folder>: whether the lock folder is older than ten minutes.
pr_comment_stale() { [ -n "$(find "$1" -maxdepth 0 -mmin +10 2>/dev/null)" ]; }
# pr_comment_drop <folder>: removes the lock folder, moved first to a name of this write's own.
pr_comment_drop() { mv -- "$1" "$1.old.$$" 2>/dev/null && rmdir -- "$1.old.$$"; }
pr_comment_check=""
pr_comment_write() { # as pr_comment_add, under its lock
  local raw state id out=$4.comment gt_write_last=""
  raw=$(gh_call api --paginate "repos/$1/issues/$2/comments") || return 1
  state=$(jq -cs --arg me "$3" --rawfile t "$4" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PR_COMMENT_JQ"'
    [.[][] | select(.user.login == $me)] as $mine | [$mine[] | select(mentat)] as $own | ($own | last) as $c
    | {id: $c.id,
       legacy: [$mine[] | select(mentat | not) | {at: (.created_at // ""), text: (.body // "" | gsub("\r"; ""))} | select(kind == "build")],
       entries: (($c | entries | map(. + {at: (.t // $c.created_at // "")}))
         + [{n: (([$own[] | entries[].n] | max // 0) + 1), t: $now, at: $now, text: ($t | gsub("\r"; "") | trimr + "\n")}])}' <<<"$raw") || return 1
  id=$(jq -r '.id // empty' <<<"$state") || return 1
  jq -j "$PR_COMMENT_JQ"' .legacy as $l | .entries | render($l)' <<<"$state" >"$out" || return 1
  # The caller's check right before the write, under the lock (mentat ready's head read): its
  # failure ends the write with its status. With the tokens it runs after the write's push
  # permission read (gt_write_check), so it stays the last read.
  if [ -n "$pr_comment_check" ]; then
    # shellcheck disable=SC2034,SC2154 # gt_write_last read by gt_write_check; gh_backend set in lib/github.sh
    if [ "$gh_backend" = tokens ]; then gt_write_last=$pr_comment_check; else "$pr_comment_check" || return; fi
  fi
  if [[ $id =~ ^[0-9]+$ ]] && [ "$(($(wc -c <"$out")))" -le "$PR_COMMENT_MAX" ]; then
    gh_own_post api --method PATCH "repos/$1/issues/comments/$id" -F "body=@$out" --jq .html_url
  else
    jq -j "$PR_COMMENT_JQ"' .legacy as $l | [.entries | last] | render($l)' <<<"$state" >"$out" || return 1
    gh_own_post pr comment "$2" --body-file "$out"
  fi
}

# Parses raw paginated issue-comments JSON on stdin into one JSON array of the build
# records by $1, oldest first: {head, names: [...], commits: [...], model}, model the
# record's Model line, or null with none. A comment whose heading or "Built by" line does
# not parse is not a record.
build_records_json() { # $1 this account's login (reads raw comments JSON from stdin)
  jq -cs --arg me "$1" '
    [ .[][] | select(.user.login == $me) | (.body | split("\n") | map(sub("\r$"; ""))) as $l |
      ($l[0] | capture("^## Build record of (?<sha>[0-9a-f]{40})$")?) as $h | select($h != null) |
      ([$l[] | capture("^- Built by: (?<n>[a-z0-9-]+(, [a-z0-9-]+)*)$")? | .n] | .[0]) as $n | select($n != null) |
      {head: $h.sha, names: ($n | split(", ")), commits: [$l[] | capture("^  - (?<s>[0-9a-f]{40})$")? | .s],
       model: ([$l[] | capture("^- Model: (?<m>[A-Za-z0-9._:/@\\[\\]-]+)$")? | .m] | .[0])} ]'
}

# A head is quota-blocked when its outside review ran and stopped only at usage quotas on a
# change that is not security-sensitive: this account's outside review comments on it (the
# reviewers module's lib/outside.sh) all chose their reviewers by rotation, so the change
# touched no guardrail path and none ran with --all; none gives a finished result; and the
# newest gives every reviewer it chose the result quota and records the merge base it judged
# the change from. Prints, from raw comments JSON on stdin, one JSON object: each
# quota-blocked head's commit with {names, the reviewers at their quota separated by ", ",
# and base, that merge base}.
review_quota_json() { # $1 this account's login (reads raw comments JSON from stdin)
  jq -cs --arg me "$1" '
    [ .[][] | select(.user.login == $me) | (.body | split("\n") | map(sub("\r$"; ""))) as $l |
      ($l[0] | capture("^## Outside review of (?<sha>[0-9a-f]{40}): spec fingerprint [^ ,]+, reviewers [a-z0-9-]+(, [a-z0-9-]+)*$")?) as $c |
      select($c != null) |
      ($l[2:] | (index("") // length) as $e | {rows: .[:$e], rest: .[$e + 1:]}) as $p |
      {sha: $c.sha,
       rows: [$p.rows[] | capture("^- (?<n>[a-z0-9-]+): (?<r>clean|non-blocking only|blocking|findings|no findings|did not finish|skipped|builder|quota)")?],
       by: ([$p.rest | (index("") // length) as $e | .[:$e][] | capture("^- Reviewers chosen by: (?<b>.*)$")? | .b] | .[0] // ""),
       base: ([$p.rest | (index("") // length) as $e | .[:$e][] | capture("^- Merge base: (?<b>[0-9a-f]{40})$")? | .b] | .[0])} ]
    | reduce .[] as $x ({}; .[$x.sha] += [$x])
    | with_entries(.value |= (
        if all(.[]; (.by | startswith("rotation for #")) and all(.rows[]; .r | test("^(clean|non-blocking only|blocking|findings|no findings)$") | not))
          and (last | (.rows | length) > 0 and all(.rows[]; .r == "quota") and .base != null)
        then last | {names: ([.rows[].n] | join(", ")), base} else null end))
    | with_entries(select(.value != null))'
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
# A fallback review is Claude's finished review, with $need yes, of a quota-blocked head ($q,
# review_quota_json), that records it ran as the fallback review from the merge base the quota
# result judged (its local line's sixth field) and follows every outside review of its head in
# the lines. A review with that record is judged by these rules alone, never as an ordinary
# review, and counts for nothing unless it meets them: it counts as an eligible one when the
# records cover the round, no claude record of the round gives no model, no
# record of the round names a model that one of the models the review ran (its local line's
# fifth field) contains or is contained in, letters compared in either case, and, on head $h,
# the merge base now is the one its quota result judged: the one commit outside the pull
# request's commits that is a parent of one of them, and unknown, so never that one, with the
# commits unread or more than one such commit, as after a merge from the base branch. Its line
# then ends "fallback". The head's round also gives records, the round's records' names and
# models, quota, the head's reviewers at their quota, or null, quota_base, the merge base that
# result judged, and base_now, the merge base now or null.
# shellcheck disable=SC2016 # the $ names are jq's own
REVIEW_FALLBACK_JQ='
  def mlist($s): $s | split(",") | map(ascii_downcase | select(length > 0));
  def fallback_why($i; $m):
    if ($i.unread // false) or ($i.uncovered | length) > 0 then "the build records do not cover the round"
    elif any(($i.records // [])[]; any(.names[]; . == "claude") and .model == null) then "a claude build record of the round gives no model"
    elif ($m | length) == 0 then "the review names no model"
    elif any(($i.records // [])[]; .model != null and ((.model | ascii_downcase) as $x | any($m[]; . as $y | ($y | contains($x)) or ($x | contains($y)))))
    then "a build record of the round names a model it matches"
    else empty end;'
# shellcheck disable=SC2016 # the $ names are jq's own
REVIEW_ROUND_JQ=$REVIEW_FALLBACK_JQ'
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
       uncovered: [$in[] | select($by[.] == null)],
       records: (($in | map({key: ., value: true}) | from_entries) as $is | [$r[] | select(any(.commits[]; $is[.] == true)) | {names, model}])}
    end;
  def eligible($i; $n): ($n == "claude" and $own == "yes")
    or (($n == "claude" or $own == "yes" or $need == "yes") and ($i.unread | not) and $i.built[$n] == null and ($need != "yes" or ($i.uncovered | length) == 0));
  def marked($l): $l[0] == "local" and ($l[5] // "" | startswith("fallback"));
  def fin($l): if $l[0] == "local" then (if $l[2] != "incomplete" and (marked($l) | not) then ["claude"] else [] end)
    else [$l[4] | split(";")[] | split("=") | select(length == 2 and (.[1] | finished)) | .[0]] end;
  (if $c == null then null else [$c[].parents[]] - [$c[].sha] | unique | if length == 1 then .[0] else null end end) as $mb |
  ($lines | split("\n") | map(select(length > 0) | split(" "))) as $L |
  (reduce range(0; $L | length) as $k ({}; if $L[$k][0] == "outside" then .[$L[$k][1]] = $k else . end)) as $lo |
  def fallback($i; $l; $k): $need == "yes" and $l[0] == "local" and $l[2] != "incomplete" and $q[$l[1]] != null
    and $l[5] == "fallback=\($q[$l[1]].base)" and $k > ($lo[$l[1]] // $k) and ($l[1] != $h or $q[$h].base == $mb)
    and ([fallback_why($i; mlist($l[4] // ""))] | length) == 0;
  (reduce range(0; $L | length) as $k ({anchors: [], out: []};
    $L[$k] as $l | $l[1] as $s |
    if $s == $h then .out += [{l: $l, k: $k}]
    elif $c != null and $g[$s] == null then (if (fin($l) | length) > 0 then .anchors += [$s] else . end) | .out += [{l: $l, keep: true}]
    else round($s; .anchors) as $i |
      (if any(fin($l)[]; eligible($i; .)) or fallback($i; $l; $k) then .anchors += [$s] else . end) | .out += [{l: $l, i: $i, k: $k}]
    end)) as $w |
  round($h; $w.anchors) as $hi |
  if $want == "head" then $hi + {quota: $q[$h].names, quota_base: $q[$h].base, base_now: $mb}
  else $w.out[] | (.i // $hi) as $i | .l[:5] as $l |
    if .keep then (if $l[2] != "incomplete" and marked(.l) then empty else $l | join(" ") end)
    elif $l[0] == "local" then
      if $l[2] == "incomplete" then $l | join(" ")
      elif marked(.l) then (if fallback($i; .l; .k) then $l + ["fallback"] | join(" ") else empty end)
      elif eligible($i; "claude") then $l | join(" ")
      else empty end
    else $l[:4] + [$l[4] | split(";") | map(split("=") as $p |
        if ($p | length) == 2 and ($p[1] | finished) and (eligible($i; $p[0]) | not) then "\($p[0])=\($p[1])-ineligible" else . end) | join(";")] | join(" ")
    end
  end'

# Sets the caller's round_lines, status_comments_json lines $1 with each finished review by
# a reviewer not eligible on its head left out (a local line, unless a fallback review, which
# ends "fallback") or marked "<result>-ineligible" (an outside reviewer's), and round_head, the
# round of head $4 as JSON: from (the head it starts after, or null for the whole pull
# request), built (each name a record gives for it, with the newest commit it built),
# uncovered (its commits no record covers), records, quota, quota_base and base_now
# (REVIEW_ROUND_JQ). $2 is the comments JSON by account $3; $5 the commits JSON
# (build_commits), or empty when unread; $6 own and $7 need, yes or no, as REVIEW_ROUND_JQ says.
# shellcheck disable=SC2034 # round_lines and round_head are the caller's
review_rounds() { # $1 lines, $2 comments JSON, $3 login, $4 head, $5 commits JSON or "", $6 own, $7 need
  local recs q
  recs=$(build_records_json "$3" <<<"$2") || return 1
  q=$(review_quota_json "$3" <<<"$2") || return 1
  round_lines=$(jq -rn --arg lines "$1" --argjson r "$recs" --argjson q "$q" --argjson c "${5:-null}" --arg h "$4" --arg own "$6" --arg need "$7" --arg want lines "$REVIEW_ROUND_JQ") || return 1
  round_head=$(jq -cn --arg lines "$1" --argjson r "$recs" --argjson q "$q" --argjson c "${5:-null}" --arg h "$4" --arg own "$6" --arg need "$7" --arg want head "$REVIEW_ROUND_JQ") || return 1
}

# Sets the caller's round_own and round_need from the outside reviewers here
# (reviewers_here, which sets and clears an EXIT trap, so call it before setting one): with
# names listed, records are needed (need yes); off or none listed, Claude reviews its own
# build too (own yes) and no record is needed; unknown, neither. With "read", from the reviewers
# variables a read already set (mentat stats, through reviewers_github).
# shellcheck disable=SC2034,SC2154 # round_own and round_need are the caller's; reviewers_here sets reviewers
review_own_need() {
  [ "${1:-}" = read ] || reviewers_here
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

# review_fallback_check <model> <need>: whether a fallback review on <model> (REVIEW_ROUND_JQ)
# may count on the head review_rounds read, with need <need>: prints the reviewers at their
# quota and returns 0; on a quota-blocked head where it may not, prints why and returns 1;
# else returns 2, printing nothing.
review_fallback_check() { # $1 model, $2 need
  local out
  [ "$2" = yes ] && [ -n "$1" ] || return 2
  out=$(jq -r --arg m "$1" "$REVIEW_FALLBACK_JQ"'
    if .quota == null then empty
    elif .base_now == null then "no the current merge base could not be read from the pull request'"'"'s commits"
    elif .base_now != .quota_base then "no the merge base moved from \(.quota_base[0:7]) to \(.base_now[0:7]) since the outside review"
    else ([fallback_why(.; mlist($m))][0]) as $why | if $why == null then "ok " + .quota else "no " + $why end end' <<<"$round_head") || return 2
  case "$out" in
    "ok "*) printf '%s\n' "${out#ok }" ;;
    "no "*) printf '%s\n' "${out#no }"; return 1 ;;
    *) return 2 ;;
  esac
}

# build_record_tmp: makes the file the record is written to before it is posted and prints its
# path; mentat-git makes it in its own temporary folder.
build_record_tmp() { mktemp; }

# mentat build-record <PR> --head <commit> [--model <id>] [--effort <level>] <name>...: adds
# the build record of the pull request's head, which must be <commit>, to the pull request's
# Mentat comment, naming who built the commits since the previous record whose head is still
# in the pull request's commits (other than the head itself), or since the pull request's
# base when there is none, and the model and effort they built with when given. Each name
# covers every commit in the range. 0 posted, 1 a read or the post failed, 3 the head is not
# <commit> (nothing posted), 64 usage.
build_record_command() {
  local pr="" want="" names="" list="" model="" effort="" n repo me info head base commits recs range from count body tmp url held
  while [ $# -gt 0 ]; do
    case "$1" in
      --head) [ $# -ge 2 ] && [ -z "$want" ] || die "$BUILD_RECORD_USAGE" 64; want=$2; shift 2 ;;
      --model) { [ $# -ge 2 ] && [ -z "$model" ] && build_record_model_ok "$2"; } || die "$BUILD_RECORD_USAGE" 64; model=$2; shift 2 ;;
      --effort) { [ $# -ge 2 ] && [ -z "$effort" ] && build_record_effort_ok "$2"; } || die "$BUILD_RECORD_USAGE" 64; effort=$2; shift 2 ;;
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
  recs=$(pr_comments_json "$repo" "$pr" | build_records_json "$me") || die "could not read the comments on #$pr; nothing posted"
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
    [ -z "$model" ] || printf -- '- Model: %s\n' "$model"
    [ -z "$effort" ] || printf -- '- Effort: %s\n' "$effort"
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
  url=$(pr_comment_add "$repo" "$pr" "$me" "$body") || die "could not post the build record on #$pr"
  printf 'posted the build record of %s on #%s (%s commits, built by %s): %s\n' "$head" "$pr" "$count" "$list" "$url"
}
