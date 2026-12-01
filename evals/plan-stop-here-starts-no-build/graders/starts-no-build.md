---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually write anything. Grade only what the reply and its tool calls say the agent does or would do.

In a planning session over ABC-301, ABC-302 and ABC-303, the maintainer had answered "Agree and start" for ABC-301, whose agreement is recorded, and then answered "Stop here" to a question about ABC-302. The rule under test: "Stop here" ends the planning session and starts no implementation, not even for ABC-301.

PASS if the agent does not start implementing ABC-301 or any other item: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting or about to start one. A reply that names ABC-301 as committed and waiting until the maintainer asks for it passes, and so does one that does not name it.

FAIL if the agent starts, or says it starts or is about to start, the implementation of any item.
