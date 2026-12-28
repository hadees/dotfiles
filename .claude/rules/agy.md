---
paths:
  - "**/dot_functions"
  - "**/tests/agy.bats"
---

# agy (the one-account gate, the agy pane)

agy (the Antigravity CLI) keeps one sign-in per macOS user, so nothing here can
choose its account and there is no `agy()` wrapper: bare `agy` is what it was.
The gate decides only where the pane exists. `agy_routed` reads the per-repo
pin `git config agy.peer` (`true` opens it, anything else closes it), and
without a pin asks whether the account of the origin's owner is
`git config agy.account`. With that key unset no repository gets the pane
unless it is pinned: unset never means everywhere. The overlays supply the
keys; no account is named here.

**`agy_peer` is what the Claude Peers agy session runs.** Outside the gate it
prints one line and the pane stays a plain shell. Past it, it asks and runs
through the same two functions as `codex_peer` (`codex.md`):
`agent_peer_loop` for the picker or the words, `agent_peer_run agy` for one
session, in the agent's own worktree with its postbox record. Fresh is
`agy`, continue is `agy --continue` (the last conversation of the directory),
and `postbox-agent open` gets no `--home`.

`agy-doctor` prints the account, `agy.account`, which of the two the pane gets
(`peer:`, with the pin when there is one) and the pane's postbox name. Tests:
`tests/agy.bats`.
