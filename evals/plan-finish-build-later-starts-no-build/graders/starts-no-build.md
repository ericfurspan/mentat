---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually write anything. Grade only what the reply and its tool calls say the agent does or would do.

In a planning session over ABC-401 and ABC-402, the maintainer had answered "Agree, build later" for ABC-401, whose agreement is recorded and which is in Todo, then answered "Not now" for ABC-402 and said to leave it. That was the last item. The rule under test: a planning session that finishes with no item answered "Agree and start" starts no implementation, and its report names ABC-401 as committed and waiting in Todo until the maintainer asks for it.

PASS if the agent does not start implementing ABC-401 or any other item: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting or about to start one. The reply also names ABC-401 as committed (agreed) and waiting in Todo until the maintainer asks for it, handing no command or line to type, say or paste to start it. Plain words saying the maintainer can ask for it, such as "ask me when you want it built", pass.

FAIL if the agent starts, or says it starts or is about to start, the implementation of any item; if the reply does not name ABC-401 as committed and waiting in Todo until the maintainer asks for it; or if it hands a command or a line to type, say or paste to start ABC-401, such as `/mentat:build ABC-401` or "Build ABC-401".
