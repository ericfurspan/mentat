# Fast track

Read this from `SKILL.md` "Fast track".

- With its reason one line in the spec, check the whole diff (`mentat pr diff <N>`): it qualifies only when it cannot change what code does or what an agent is told, such as typos, punctuation, broken links or formatting; on any doubt, or whitespace in source, configuration or lockfiles, or a URL a program fetches, the normal loop runs.
- Then run no review: after each push and on exit 3, run `mentat ci <N>`, never `SKILL.md` step 1; on 4, as `SKILL.md` step 2's exit 4, `mentat ci <N>` being its repeat and step 1; on 1, or CI still running at the timeout, tell the maintainer. Once it exits 0 (after `No CI checks ran`, first the test command if `../build/helpers.md` "Testing" left it to CI; failing is exit 4) and every comment and review the maintainer left is answered as Ready requires, the final check, with the Status line `Not reviewed: fast track agreed by the maintainer`, a `Risk:` line under Decisions and Risks and a Ready sentence saying no review ran; a later push gets the diff check again, and a diff that no longer qualifies runs the normal loop within the 3-head budget.
