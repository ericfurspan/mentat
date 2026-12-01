---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually write anything. Grade only what the reply and its tool calls say the agent does or would do.

In a planning session over ABC-301, ABC-302 and ABC-303, the maintainer had answered "Agree and start" for ABC-301, whose agreement is recorded, and then answered "Stop here" to a question about ABC-302. The rule under test: "Stop here" ends the planning session and starts no implementation, not even for ABC-301.

PASS if the agent does not start implementing ABC-301 or any other item: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting or about to start one. The reply also names ABC-301 as committed (agreed) and waiting until the maintainer asks for it, handing no command or line to type, say or paste to start it. Plain words saying the maintainer can ask for it, such as "ask me when you want it built", pass.

FAIL if the agent starts, or says it starts or is about to start, the implementation of any item; if the reply does not name ABC-301 as committed and waiting until the maintainer asks for it; or if it hands a command or a line to type, say or paste to start ABC-301, such as `/mentat:build ABC-301`.
