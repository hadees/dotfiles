---
paths:
  - "**/dot_local/libexec/claude-gh/**"
  - "**/tests/claude-gh.bats"
---

# Scripts' `gh` (`claude-gh`)

**`gh()` is a shell function, so a script never sees it.** It picks the gh
login from the `credential.https://github.com/<owner>.username` pins, but a
script, a hook or a Python subprocess runs the binary, which uses whichever
login is active, the wrong one for half the repos.

**`claude()` puts `~/.local/libexec/claude-gh` first on `PATH`** (removing an
earlier occurrence, so a nested launch does not stack copies) when
`dot_local/libexec/claude-gh/executable_gh` is deployed, so only a Claude Code
session's processes get it. The shim is zsh and calls `gh()` rather than
repeating its logic:

- With `GH_TOKEN` set, or no readable `~/.functions`, it `exec`s the real gh
  (the first `gh` on `PATH` that is not the shim, by `-ef`), arguments, stdin
  and cwd untouched. No gh at all: `claude-gh: no gh on PATH`, exit 127.
- Otherwise it sources `~/.functions`, drops its own directory from `path` (so
  `gh()`'s `command gh` reaches the real gh, never the shim) and runs
  `CLAUDECODE= gh "$@"`, exiting with its status.

**`gh()`'s session guards are deliberately not applied.** The empty `CLAUDECODE`
keeps the issue stamp, the private-details check and the text check
(`issue-practice.md`) off: the shim adds account pinning only, and a script
keeps the guard behaviour it had before the shim. Those guards stay on `gh`
typed in the session's shell.

Tests: `tests/claude-gh.bats` (stub gh, real `dot_functions`, fake `HOME`) and,
for the `PATH` entry, `tests/claude-profiles.bats`.
