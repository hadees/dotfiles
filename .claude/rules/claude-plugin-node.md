---
paths:
  - "**/dot_local/libexec/claude-plugin-node/**"
  - "**/tests/claude-plugin-node.bats"
---

# Plugin hooks' `node` (`claude-plugin-node`)

**A plugin's hook runs a bare `node`, and under asdf that is the repo's pin.**
When a repo's `.tool-versions` pins a node that is not installed, asdf's shim
exits 126 ("No version is set for command node") and every hook of every
plugin that calls `node` fails with a non-blocking error: on each prompt, each
session start, each subagent start. A hook is a plugin's own command, so it
cannot be edited here, and a profile's `settings.json` belongs to an overlay.

**The fix is the launch PATH, which Claude Code documents as the lever for a
hook's interpreter.** Hooks run under `sh -c` with the session's environment.
`claude()` puts `~/.local/libexec/claude-plugin-node` first on `PATH`
(removing an earlier occurrence, so a launch from inside a session does not
stack copies) when `asdf` is a command and the wrapper is executable; on any
other machine `PATH` is untouched. It does this on attended and unattended
launches alike. The wrapper is `dot_local/libexec/claude-plugin-node/executable_node`,
POSIX `sh`:

- With `CLAUDE_PLUGIN_ROOT` non-empty (Claude Code exports it to plugin hook
  processes, not to the Bash tool) and `asdf` on `PATH`, it runs the node
  `asdf which node` names from `$HOME`, with the caller's arguments, stdin and
  cwd. An `ASDF_NODEJS_VERSION` in the environment is honoured by asdf itself.
- Otherwise, or when the home default does not resolve, it passes through to
  the next `node` on `PATH` (skipping itself by `-ef`), so project work keeps
  the repo's pin and still fails loudly when that pin is missing.
- **The `system` loop is cut twice.** With the version `system`, asdf's shim
  runs the first non-shim `node` on `PATH`, which is the wrapper. When asdf
  names the wrapper as the home default, it runs the first node outside itself
  and asdf's shims directory (`${ASDF_DATA_DIR:-~/.asdf}/shims`). Any call that
  falls through to the shim, plugin hook or not, carries
  `CLAUDE_PLUGIN_NODE_PASS=<its own pid>`; the exec chain keeps the pid, so the
  wrapper reached again through `system` sees `$$` match and takes that same
  shim-free scan without calling asdf. A child process has another pid, so the
  marker never leaks into its repo pin.
- No other node at all: `claude-plugin-node: no node on PATH` on stderr, exit
  127. That is the only thing it ever prints; a hook's stdout becomes model
  context.

**Two degraded reasons are logged**, one tab-separated line each (UTC time,
reason, `$PWD`, `$CLAUDE_PLUGIN_ROOT`) in
`${XDG_STATE_HOME:-~/.local/state}/claude-plugin-node/degraded.log`:
`home-default-unresolved` (plugin context, asdf manages node, no home default:
the wrapper fell through to the repo's node; an asdf without the `nodejs`
plugin logs nothing) and `no-node-on-path` (plugin
context, no node anywhere). Count either with `grep -c <reason> <log>` or
`wc -l`; a failure to write the log never changes behaviour or exit status.
The home default must stay installed, or every hook falls back to the pin.

**If Claude Code ever set `CLAUDE_PLUGIN_ROOT` in the Bash tool**, every
project `node` call from a session would run the home default instead of the
repo's pin. Observed absent on 2.1.332; the test for plugin context sets it by
hand.

Tests: `tests/claude-plugin-node.bats` (stub `asdf`, home node and shim node in
a fake `HOME`) and, for the `PATH` entry, `tests/claude-profiles.bats`.
