# Glossary

Mentat's rules, skills, agents, README and top-level docs pages (not decision records) use the heading word for each idea below. `tests/run` fails on a word an entry's Avoid line names, in any case and with its plural, -ed, -ing and hyphenated forms, outside code spans. Machine-read names (file names, setting keys, and subagent, skill and command names) never change here; an entry notes one that differs. A coined term that stays says why on a `Kept:` line.

## agreement question

The one final question that asks the maintainer to agree to a plan's draft, shown with its fingerprint; their yes publishes its spec.

Kept: no plain phrase names this one question, and "approval" already names the maintainer's merge.
Avoid: approval question

## assumption

An unchecked fact a plan relies on that would change the design or the checks if false.

Avoid: material assumption
Machine-read name: the record line `Material assumptions:` keeps its form.

## blocked-by link

The tracker's own link from an agreed item to each item it waits on before it can start. Other waits keep the word "wait".

Avoid: start wait

## forward

To pass a message, answer or write from one session on to another session or to the maintainer, word for word where the sending file says so.

Avoid: relay

## implement

To carry out an agreed item: make its change, test it, get it reviewed and open its pull request.

Avoid: build, built
Machine-read name: `mentat:build`, typed as `/mentat:build`, or asked for in plain words.
## implementation session

A session that implements one or more agreed items.

Avoid: build session
Machine-read name: `mentat:build`, typed as `/mentat:build`, or asked for in plain words.

## implementer

The subagent that edits, tests and commits one change in its own worktree.

Avoid: builder
Machine-read name: `mentat:builder`, `MENTAT_BUILDER_MODEL` and `skills/build/helpers.md`.

## item

One piece of work in the tracker: a Linear issue or a GitHub issue.

Avoid: ticket

## manual step

Something only the maintainer can do that changes something, such as a setting, a secret, an install or a sign-in; the work waits until they have done it.

Avoid: hand step, setup step
