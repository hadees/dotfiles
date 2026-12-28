---
paths:
  - "**/dot_functions"
  - "**/tests/git-doctor.bats"
---

# The doctors

`wrangler-doctor` traces the wrangler routing for the cwd (pin, mapping,
profile existence, binding, what wrangler will use) without running
wrangler; `gh-doctor` and `claude-doctor` do the same for their wrappers
(`gh-doctor` also verifies the stored token really authenticates as the
pinned account, since gh's keyring has handed back the wrong one before;
its `pins:` line flags a pin recorded with a capital: the wrappers and hooks
lowercase the owner before looking it up, so they need the lowercase pin,
while git's own credential match is case-sensitive, so a remote spelled with
capitals still needs that spelling as well),
and `git-doctor` covers git itself: the commit identity the include chain
selected and which file supplied it, signing config and whether its
key/signer exist and, for an SSH key, whether it is a private key on disk that
loads unattended (`key:`), the origin's SSH alias resolution, https credential
routing. A `rewrite:` line shows the URL git will really use when
`insteadOf`, `pushInsteadOf` or `pushurl` changes the configured one (one URL
for fetch and push, or one for each), and the transport lines then follow it,
under `via:     fetch` and `via:     push` when the two differ.
Each wrapper's doctor also prints a `binary:` line — which
executable will run, a version-manager shim followed to the install it
selects for the cwd (or "not installed under the selected node"), and the
version read off the install without executing it (npm `package.json`,
cask/native path segment). `doctor` runs them all (git, gh, claude,
wrangler, hermes, codex, agy, tailnet, worktabs, postbox, remote-mcp, workboard, workset,
onepassword (its `signer:` line says whether git in the cwd signs through
1Password), iterm2 — the last two
are not per-repo, but 1Password is what signing and `~/.extra` rest on and
iTerm2 is the terminal the rest run inside, so their failures arrive
disguised as per-repo ones). Every doctor also opens with a `defined:` line — are
the helpers its wrapper (and the doctor itself) call actually defined in
this shell — printed before any line that depends on one, because a
missing helper makes a doctor misreport confidently (`account: <no pin
matched>`) rather than fail; Claude Code's shell snapshot has dropped
functions silently before. The lists are checked against the function
bodies by `tests/git-doctor.bats`, so they cannot go stale.
`tailnet-doctor` adds `helpers:` — it runs the wrappers' real decision
path on a loopback URL and a host no tailnet has and reports the first
thing that goes wrong; the wrappers fail open, so a broken helper is
silent there and this is where it shows. `doctor` itself opens with a
`shell:` line — zsh version, `under Claude Code` when its Bash tool is
the caller, and the calling shell's non-default pattern/glob options —
read before any `emulate`, so a pasted transcript says which shell it
came from.

`codex-doctor` traces the Codex home for the cwd and what the Claude Peers
Codex pane would run, without running codex (`codex.md`).

`agy-doctor` says whether the cwd gets the Claude Peers agy pane and by which
key, without running agy, which it does not wrap (`agy.md`).

`gh-doctor` prints three more lines after its account lines. `issues:` says
`stamp guard on`, `stamp guard off (this owner has not opted in:
gh.<owner>.issue-stamp)` or `stamp guard not here (no pinned owner)` for the
cwd's origin owner, then the tally (`stamped`, `refused`, `unchecked`,
`bypassed`). `private:` appears only where the owner has
`gh.<owner>.private-issues`, and shows where private details go and the
counts `asked`, `passed`, `unkeyed`, `unknown` and `bypassed`
(`issue-practice.md`).
`public:` is `publicguard status`'s line followed by `wrapper unseen <n>`
(`issue-practice.md`), or `publicguard not deployed`.

`workboard-doctor` prints `wrapper:` and `defined:` as `<none>` (the work board
is a script that calls no helpers), `script:` (the path, `WARNING` when it is
not `~/bin/workboard`, `NOT FOUND (chezmoi apply; macOS only)` when nothing is on `PATH`), `agent:` (`no
plist`, `deployed, not loaded (workboard install)` or `loaded`: the
LaunchAgent's own state, read with `launchctl print`), then `workboard status`
indented, which is counts, ages and fixed words only (`server: not running`
when nothing answers). It reads and starts nothing.

`iterm2-cookie` is the verb `iterm2-doctor` will point at, not a doctor: it
mints the API cookie the hooks read, and `iterm2_cookie_state` names whether
that cookie is fresh, stale, rejected or absent (see `cc-status-shim.md`).

`iterm2-doctor` prints two lines after `cc-status:`. `cookie:` is the static
state (`fresh`, `stale`, `rejected`, `absent`). Without iTerm2's
`disable-automation-auth` file the fix is `run iterm2-cookie`; with it, the
fix is `the next attended claude launch mints one`, and when `api-cookie.failed`
has lines newer than the API socket the line ends ` (N automatic mints failed
this run, last: <why>; run iterm2-cookie)`. It only reads files and starts
nothing. Whether iTerm2 accepts the cookie is `iterm2-cookie status`'s
question. `osascript:` is the size of `~/.local/state/iterm2/uncookied` (hook
events that ran without a cookie), that file's birth time, and the number of processes whose command
line contains `request cookie and key for app named`, from one `ps`; `0 … since
never` when the file does not exist. `iterm2_cookie_state` and
`iterm2_allows_all_apps` are in its `defined:` list.

`iterm2-doctor` then prints `hooks:` and `shim:`. `hooks:` is one line per
profile directory that has a `settings.json` (from `claude_profile_dirs`:
`~/.claude`, `$CLAUDE_CONFIG_DIR`, every `claude.profile.*` value): iTerm2
3.7.7's health check `passes (10/10 owned)` or `FAILS (K/10 owned)`, how many
events run the handler first and how many carry a raw iTerm2 entry beside the
shim, and a marker on the directory iTerm2's launch alert reads
(`NoSyncClaudeCodeConfigDirPath`). The judgement is the 3.7.7 rule, so read it
with the `skill:` line. `shim:` is `can paint`, `cannot paint: <reason>` or
`MISSING`, decided from the shim's `explain after` (which calls nothing; the
doctor still runs nothing of iTerm2's). `tabstatus_wiring` and
`claude_profile_dirs` are in its `defined:` list.

`store:`, directly after `prefs:`, is `iterm2-prefs status --line`: whether
iTerm2 loads the composed preferences folder, how many source changes wait and
how many keys changed in iTerm2 are kept, or that the store is a folder inside
a git repository. It is `iterm2-prefs not deployed` when the command is absent.
The command reads the domain, `ps` and the fragment files and writes nothing, so
the doctor stays report-only.

`panes:`, directly after `store:`, is `pane-sight status --line`: `ready (<r> reads,
<s> shots, <x> refused)` or `not ready: <the first missing piece>`, or `pane-sight
not deployed`. It reads files and `defaults` and asks iTerm2 nothing, so the
doctor stays report-only.

`claude-doctor`'s `proxy:` line, after `iterm2:`, says how the session reaches
the model: `scope=session` from the markers `claude()` exported (never
re-decided, so a recovered daemon changes nothing), `unverified` in a Claude
Code session that has none, else `scope=next-launch`, the decision a launch here
would make. `proxybin:` follows with the fixed executable, the pinned version
and the version in Cargo's `~/.cargo/.crates.toml` (`unknown` when unreadable),
without running it. A missing executable reads `MISSING` only when
`CLAUDE_CODEX_PROXY` is set or the LaunchAgent plist is deployed, else
`not installed; optional`. Both read only; the helpers are in `defined:`.
