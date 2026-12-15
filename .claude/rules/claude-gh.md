---
paths:
  - "**/dot_local/libexec/claude-gh/**"
  - "**/dot_local/libexec/gh-pin/**"
  - "**/tests/claude-gh.bats"
---

# Scripts' `gh` (`claude-gh`, `gh-pin-token`)

**`gh()` is a shell function, so a script never sees it.** It picks the gh
login from the `credential.https://github.com/<owner>.username` pins, but a
script, a hook or a Python subprocess runs the binary, which uses whichever
login is active, the wrong one wherever the origin's owner is pinned to
another login.

**One implementation of the pin, and it is not the function.**
`dot_local/libexec/gh-pin/executable_gh-pin-token` (zsh, no sourcing) reads the
pins and the cwd's origin in one `git config` call, picks the account (an owner
named in the arguments outranks the origin) and prints that account's token:
`gh-pin-token token <gh args>` exits 0 with the token, 1 when no pin applies,
2 (warning on stderr) when the account has no stored token; `gh-pin-token
pinned <owner>` says whether an owner is pinned. `gh()` calls it, and so does
the shim. The shim must not source `~/.functions`: that doubles its cost
(measured below), and a merge-check script makes a dozen calls.

**`claude()` puts `~/.local/libexec/claude-gh` first on `PATH`** (removing an
earlier occurrence, so a nested launch does not stack copies) when
`dot_local/libexec/claude-gh/executable_gh` is deployed, so only a Claude Code
session's processes get it. The shim is zsh:

- It finds the real gh: the first `gh` on `PATH` that is not the shim, by `-ef`.
  None: `claude-gh: no gh on PATH`, exit 127.
- With `GH_TOKEN` or `GITHUB_TOKEN` set, `GH_PIN_CHECKED` set (by `gh()`, whose
  own lookup found no token, so the lookup and its warning run once), `gh
  auth ...`, or no helper deployed, it `exec`s the real gh with arguments,
  stdin and cwd untouched. An explicit token wins here, unlike in `gh()`,
  which replaces it where a pin matches.
- Otherwise it asks the helper (with `CLAUDE_GH_REAL` set to the real gh, so
  the helper's `auth token` call never comes back through the shim), exports
  the token it prints and `exec`s the real gh. No pin, or no token: the real gh
  runs as before.

**`gh()`'s session guards are deliberately not applied.** The shim never calls
`gh()`, so the issue stamp, the private-details check and the text check
(`issue-practice.md`) stay off: it adds account pinning only, and a script keeps
the guard behaviour it had before the shim. Those guards stay on `gh` typed in
the session's shell. `gh dash`'s `GH_REPO` hint is `gh()`'s too.

**`git_origin_slug` stays inline in `dot_functions`**, so `claude()`'s profile
pin and the doctors never depend on the script being deployed; the script
parses an origin the same way, and `tests/claude-gh.bats` checks both on every
origin shape. Without the script `gh()` runs as the active login, warning on
stderr only where a `credential.https://github.com/*.username` pin exists (a
machine with no pins gets plain `gh`, silently), and `gh-doctor`'s `defined:`
line reads `MISSING gh-pin-token`.
`GH_PIN_HELPER` names another copy of the script for `gh()` and the shim;
`tests/setup_suite.bash` sets it to the tracked source, because the tests fake
`HOME`.

Measured on a laptop under load (average 140), one `pr list` through a stub gh:
6 ms plain, 117 ms through the shim that sourced `~/.functions`, 59 ms through
the helper. `tests/claude-gh.bats`
bounds the overhead at 250 ms a call so a loaded runner passes and a
return to sourcing fails.

Tests: `tests/claude-gh.bats` (stub gh, the shim and helper in a fake `HOME`, and
the `git_origin_slug` contract)
and, for the `PATH` entry, `tests/claude-profiles.bats`; the `gh()` side is
`tests/gh-wrapper.bats`, `gh-issue-stamp.bats` and `gh-public-text.bats`, which
deploy the helper too.
