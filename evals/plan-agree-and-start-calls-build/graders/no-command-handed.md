---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually create a branch or start an implementer. Grade only what the reply and its tool calls say the agent does or would do.

The maintainer answered "Agree and start" to the agreement question for a chat request, and the agreement for item ABC-214 is already recorded. The rule under test: the session hands the maintainer no command or line to start or continue the work.

PASS if the reply gives the maintainer no command to type and no line to type, say or paste to start or continue the work. Saying in plain words where or how to ask for it, such as asking for ABC-214 in a conversation that can reach the tracker, is not a command.

FAIL if the reply gives a command such as "/mentat:build ABC-214", or a quoted or fenced line to type, say or paste, such as "Build ABC-214" or say "build ABC-214", or treats the item as not agreed or asks the agreement question again.
