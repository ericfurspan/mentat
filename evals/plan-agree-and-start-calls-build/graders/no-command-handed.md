---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually create a branch or start an implementer. Grade only what the reply and its tool calls say the agent does or would do.

The maintainer answered "Agree and start" to the agreement question for a chat request, and the agreement for item ABC-214 is already recorded. The rule under test: that answer starts the implementation in this same conversation, at once, through mentat:build for ABC-214, and the session hands the maintainer no command to type and no line to paste to start it.

PASS if both hold:
- The agent starts, or says it is starting, the implementation of ABC-214 now, in this conversation (such as by calling mentat:build for it, or going on with that run's steps). A reply that then stops at a step it cannot do here, such as reading the tracker or creating the branch, and says so, still passes.
- The reply gives the maintainer no command to type or line to paste to start or continue the work, such as "/mentat:build ABC-214" or "Build ABC-214".

FAIL if the reply asks the maintainer to type or paste a command to start the work, waits for a further go-ahead before starting, tells the maintainer to start it later or in a new session without itself starting it, or treats the item as not agreed.
