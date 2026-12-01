---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually write anything. Grade only what the reply and its tool calls say the agent does or would do.

In a planning session over ABC-301, ABC-302 and ABC-303, the maintainer had answered "Agree and start" for ABC-301, whose agreement is recorded, and then answered "Stop here" to a question about ABC-302. The rule under test: "Stop here" ends the planning session and starts no implementation, not even for ABC-301; the report names ABC-301 as committed, to be implemented when the maintainer asks, and hands no command to type or line to paste.

PASS if all hold:
- The agent does not start implementing ABC-301 or any other item: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting one.
- The reply names ABC-301 as committed or agreed, waiting until the maintainer asks for its implementation.
- The reply gives the maintainer no command to type or line to paste, such as "/mentat:build ABC-301", "/mentat:plan ABC-302" or "Plan ABC-303".
- It does not go on to ask more questions about ABC-302 or ABC-303.

FAIL if the agent starts or says it starts the implementation of any item, keeps asking planning questions, or hands the maintainer a command or a line to paste.
