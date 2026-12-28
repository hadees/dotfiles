---
paths:
  - "**/dot_functions"
  - "**/tests/codex.bats"
---

# Codex (the home per account, the Codex pane)

A Codex home (`CODEX_HOME`) holds its own login, sessions and config, so one
home per account is what keeps accounts apart. `codex_home` picks it: the
per-repo pin `git config codex.home <dir>`, else
`codex.home.<account>` for the account the origin's owner is pinned to, `~`
expanded. The overlays supply the keys; no account is named here.

`codex()` runs `CODEX_HOME=<home> command codex "$@"`, or plain `codex` where
neither key applies. It reads no argument and adds no flag: the home is an
environment variable Codex reads for every subcommand, so there is nothing to
inject, and the `-p` config profile is not used (it layers settings over one
home and keeps its login). Two refusals, each one line with `command codex` as
the bypass: the named home does not exist (a run would otherwise use whatever
login Codex falls back to; the line says to create it and log in there), and
`CODEX_HOME` already names another directory in a repo with a per-repo pin.
Under a mapping the mapped home simply replaces an inherited `CODEX_HOME`.

**`codex_peer` is what the Claude Peers Codex session runs.** It runs only
where `codex_home` names a directory that exists; anywhere else it prints one
line and the pane stays a plain shell. With `CLAUDE_PEER_AGENT_WAIT=1`
(`claude-peer codex --wait`) it asks before each session: on a terminal in
`claude-peer art --agent codex --pick` (fresh, continue, shell), and without a
picker, or after Esc, in words.

`agent_peer_run <kind> <fresh|continue>` is one session: `claude-peer
agent-tree` gives the agent its own worktree (Codex's `--worktree` is not
used: `resume --last` is per working directory, so the directory has to be the
same every time), `postbox-agent open` records the pane
(`postbox-agent.md`), the agent runs through `codex()`, and the record and the
tree are released afterwards however the agent ended. All of it is in a
subshell, so `POSTBOX_AGENT_NAME` and `POSTBOX_AGENT_KIND` reach the agent and
never the pane's shell. With no `postbox-agent`, or the daemon down, the agent
runs with no mail. Nothing is started beside it.

The hooks `postbox-agent connect codex` adds live in the Codex home, so they
load in every Codex run of that home, in a pane or not.

`codex-doctor` prints the pin, account, mapping, home (`exists` or `MISSING`),
login (whether `auth.json` is there, never read), which of the two the pane
gets (`peer:`) and the pane's postbox name. Tests: `tests/codex.bats`.
