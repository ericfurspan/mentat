# mentat reads every review setting from the settings file

Status: Accepted.

Supersedes [0035](0035-review-settings-live-in-one-json-file-in-the-accounts-home.md) in part, for `mentat` keeping the review model, the fallback review's model and the time limit as environment settings while `mentat-git` read the same three keys from `~/.config/mentat/config.json`, so one key meant two places and a value set in one was silently ignored by the other command. Now `mentat` takes `MENTAT_REVIEW_MODEL`, `MENTAT_FALLBACK_REVIEW_MODEL` and `MENTAT_REVIEW_TIMEOUT_SECONDS` from that file in `$HOME` alone, through the same loader `mentat-git` uses (`review_config` in `lib/review.sh`), never from its environment, and `mentat check` names any of them still set only in its environment. The cost is a breaking move for anyone who set them in Claude Code's `env` block.
