# Findings

Non-blocking findings stay in the review comments and never trigger a fix push or another round.

A reviewer's blocking mark is a claim; the session sorts each finding. Fix what affects correctness, the requirements or security with a realistic trigger. Answer, with evidence, a finding that is wrong, unrealistic, fails closed or needs a broken local setup; on instruction text, also one that only covers a rare or harmless case. Fixes wait while a stop is pending (`stop.md`). A finding goes to the maintainer only when fixing or leaving it changes the agreed scope, the goal or a required safeguard, or the 3-head budget is spent (`stop.md` "Review budget"); their answer to leave it settles it. Log every other disputed finding, with its reason, in Review details, as a risk line and in the Ready message.

Leftovers of something the change removes get a one-time cleanup, not a rule, note or test that keeps them gone; the old form keeps support only where records the change cannot rewrite, or a requirement still in force, need it.

A "needs a spec" finding (`mentat:plan` "No spec needed") is never answered: the change is planned through `mentat:plan`, and once its spec is published, the review runs again on the same branch with it as the request.

A finding raised again with no new evidence is answered by pointing to its Review details line, unless it names a specific error in that answer, which is then sorted on whether the error holds. One the maintainer settled stays settled, keeping its risk line, until the text it was about changes.

A fix to instruction text (skills, agent prompts, reviewer criteria, hook messages, text every session loads) replaces or tightens existing text before it adds any, and its Review details line names the passage it changed. A finding caused by the previous fix reworks that fix first.
