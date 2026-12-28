---
paths:
  - "**/bin/executable_claude-peer"
  - "**/dot_config/claude-peer/**"
  - "**/tests/claude-peer.bats"
  - "**/tests/claude-peer-screen.bats"
---

# Claude peers: the Hermes, agy and Codex panes

The rest of the script is in `claude-peer.md`.

**The Hermes peer** exists only in the definitions with `h` in their id, and is a plain shell
unless a Hermes profile routes the directory; the gate below is now the second
line of defence, speaking only when somebody enters that definition by hand
where nothing routes. `claude-peer hermes [--wait] [-- hermes args…]` needs no repository,
makes no worktree, writes no claim and sets no `CLAUDE_PEER_WORKTREE`; it
settles `CLAUDE_PEER_SETTLE` seconds (with `--wait`, unless `claude-peer.start`
is `auto`, it exports `CLAUDE_PEER_HERMES_WAIT=1` instead and does not settle,
`hermes_peer` asking for Return), then `exec`s an interactive shell that calls the
zsh function `hermes_peer` (see `hermes.md`: the gate is
`hermes_profile`, so no account name is tested here) and then stays a shell
whatever that did, so the pane ends at a prompt, never at iTerm2's restart
banner. A shell without `hermes_peer` (the installed definition is newer than
the deployed functions) says so and stays a shell. Where `hermes.worktree` is
on, each Hermes start fetches the base branch and creates
`<toplevel>/.worktrees/hermes-<id>` plus a branch, removed at exit unless it
holds unpushed commits (leftovers are reaped by the next start once a day old),
and Hermes appends `.worktrees/` to the tracked `.gitignore` of whichever
checkout the leader stands in, once, if that line is missing (Hermes 0.19.0
`cli.py`). The Hermes peer has no Session Status row (rows come from Claude
Code hooks) and is not part of the leader's roll-call. The command exports
`CLAUDE_PEER_AGENT=hermes`.

**The agy and Codex peers**, `claude-peer agy|codex [--wait]`, are in the
definitions that name them. Each exports `CLAUDE_PEER_AGENT=<kind>`, with
`--wait` (unless `claude-peer.start` is `auto`) exports
`CLAUDE_PEER_AGENT_WAIT=1` instead of settling, and `exec`s an interactive shell
that calls `agy_peer` or `codex_peer`, then stays a shell. The account gates are
in those functions (`agy.md`, `codex.md`). The agent's worktree is kept,
`<repo>/.claude/worktrees/<kind>`, since "continue" is per directory:
`agent-tree <kind> [--fresh] --pid <n> [<dir>]` prints it, made as a slot's is,
and holds it in `<git common dir>/claude-peer.agent/<kind>` (line 1 the pid,
line 2 the caller's directory). Another live pid is exit 3, a dead one is taken
over, and `--release --pid <n>` removes only its own. `--fresh` is the Ideas
pane's fresh-tree rule. There is **no claim** and no `CLAUDE_PEER_WORKTREE`: a
claim would make Lead's roll-call announce a peer that never registers as a
Claude; so no roll-call and no Session Status row. Picker: `art --agent <kind>
--pick`.
