# Public text is checked in Mentat's publish commands

Status: Accepted.

The `mentat-public-text` hook read every Bash line before it ran, following heredocs, substitutions, `cd` and each file an earlier command might write, and still refused a clean body file written in the same call, because that file did not exist yet. Now `mentat pr`, `mentat issue` and `mentat api` check each value they publish when they run, in every repository, as the token backend already did, and the hook only denies raw `gh` writes, naming the `mentat` command that takes the same write, and denies `mentat` writes while the installed `mentat` lacks the check. A check at run time reads the exact text sent and needs no shell parser, at the cost of refusing raw `gh` writes with clean text while the module is on.
