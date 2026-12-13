# Ready is a recorded check, and planning takes one yes

Status: Accepted.

Supersedes [0037](0037-planning-is-an-interview-a-draft-outside-the-repository-and-one-review.md) in part, for asking every open marker one at a time.

The Ready gate's conditions (an eligible review of the final head, CI, the owner review, the Decisions and Risks section) were read by the session from `mentat status` fields, and nothing kept when a pull request first went Ready, so its speed could not be measured. Planning asked every open question one at a time and then played the maintainer's intent back before the final yes.

Now `mentat ready` checks those conditions on an unmoved head and, on a pass, adds `## Ready check of <commit>: <independent|same-model>, reviewers <names>, spec fingerprint <fp|none>` as a timestamped entry to the pull request's Mentat comment, which `mentat stats` reads; earlier entries stay in History. Planning asks only what changes goals, scope, risk, cost, the Done checks or a one-way door, fills in the rest as numbered `Assumed` lines, and one yes on the draft and its fingerprint settles them all. A stored entry, unlike a printed result alone, keeps the first Ready time across sessions and heads at the cost of a fixed line format, and one yes replaces a tap for each answer the session can settle itself, each still listed for the maintainer to change.
