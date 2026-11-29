---
paths:
  - "**/bin/executable_claude-peer"
  - "**/dot_functions"
  - "**/tests/claude-peer.bats"
  - "**/tests/claude-peer-screen.bats"
---

# Claude peers: a restored pane asks before it serves

After an iTerm2 crash, iTerm2 re-creates a workgroup's peer panes with the
directory it saved, which can be another repository than the leader's. Such a
pane runs `claude-peer run --as <slot> --wait`, takes `LEADER=$(pwd -P)` and would
serve that other repository: a tab of one profile showed a Claude of another.
A pane cannot see who opened it, so the entry leaves a record and the pane
looks for it. The pane itself is in `claude-peer.md`.

**The record.** When `claude()` sends the `claudePeerEnter` key (the same
condition, claude-profiles.md), it also writes
`${XDG_STATE_HOME:-~/.local/state}/claude-peer/entered/<epoch>.<pid>`, one line,
`<epoch seconds><TAB><pwd -P>` (`$EPOCHSECONDS`, loaded for the nonce). Nothing is
printed and any failure is silent: the launch never waits on it.

**The check.** It runs only where `claude()` could have written a record: `$ITERM_SESSION_ID`
set and the enter state file (`enter_file`) readable, the gate `claude_peer_key` uses. Without
both, `pane` carries on as before the check, with no prompt. Then `pane` runs `pane_entered` first, before the `claude-peer.start
auto` branch and before the first wait-file write. A record whose directory
equals the pane's `LEADER` and whose epoch is at most `CLAUDE_PEER_ENTRY_WINDOW`
seconds before now (default 60) or at most 5 after it means a workgroup entry
opened the pane, and it carries on as ever. Otherwise `pane_restored` prints the first
line below, then two more that depend on what the pane sees in its tab's Lead pane
(the next section), and none of this when it sees a Lead in its own repository:

    <Label>: no workgroup entry was recorded for this pane; it would serve <repo>.
    No Lead is running in this tab.
    Return if this tab is <repo>'s, q for a shell.

The middle and last lines are the `nolead` form. The `unknown` form reads `This tab's
Lead cannot be seen (<why>).` and the same last line. The `differ` form reads `This tab's
Lead is in <lname> (<dir>): this pane starts nothing here.` and `Return checks again, q
for a shell.`

The wording covers both ways a pane gets there: iTerm2 restoring it after a
crash, and a workgroup entered from Shell > Workgroups rather than by `claude`
(the operator's wording, 2026-11-15). The pane then reads one line from
`${CLAUDE_PEER_TTY:-/dev/tty}`. It writes no wait file and
no `.term` sidecar meanwhile, so `claude-peer start` finds no waiting pane and
exits 4 as it does for none. Return goes on as a normal pane; `q`, Ctrl-C or end
of input is `pane_shell`, the plain shell `q` leaves today; anything else asks
again. Return re-checks the tab's Lead: a `same` verdict makes a normal pane, `nolead`
and `unknown` make one too (and cover that pane's auto start, nothing else), and a
`differ` prints its lines again, so Return never accepts a known mismatch. An overlay pane is checked too: its `LEADER` is the public source root,
which is what `claude()` records from the leader tab. `git config
claude-peer.restore-check false` turns the check off (the test setups do; the restore tests turn it on with `check_on`, which also sets the two conditions).
Each check skips unparseable files. `claude()` prunes the records over a day old
(file modified more than 24 hours ago) as it writes a new one, by the glob
qualifier `(N.mh+24)`, so a launch forks nothing for it.

Tests: `tests/claude-peer.bats` ("restore check: ...", "tab lead: ...") and, for the record,
`tests/claude-profiles.bats` ("workgroup key: a launch that sends ...").

## A pane checks its tab's Lead before every start

The goal, in the operator's words: a pane must not serve a repository its tab's Lead
is not in. Return at the restore prompt used to end the check for the life of the pane,
so a Lead resumed in another repository later was served by it with nothing on screen.

**The chain.** `tab_lead <session id> <dir>` answers "which Claude is in the Lead pane of
my tab, and is it in my repository": the pane's own session id (the part of
`$ITERM_SESSION_ID` after the colon), then `parentSession.id` of that session, then
that session's `tty`, then `ps -t <tty>`, then the registry record
(`<profile>/sessions/<pid>.json`, kind empty or `interactive`, found through
`profile_dirs`) of the Claude on that terminal. iTerm2 creates a live workgroup peer with
the leader as its parent (`PTYSession.swift:2504-2557`, `iTermWorkgroupInstance.swift:964`),
and a session with a parent gets the parent's variables as the frame `parentSession`
(`iTermSessionFactory.m:377-393`, `PTYSession.m:4004-4031`). A peer restored after a
relaunch is made from a saved arrangement with no parent
(`WorkgroupRestorationCoordinator.swift:271-285`), and `parentSession` is a scope frame,
not a saved variable, so such a pane reads `unknown`. The registry layout and
`parentSession` are observed, not interfaces. `claude()` is not
involved, so a Lead started with `command claude` is found too.

Repositories are compared by `repo_id`, the physical git common directory, so a Lead in
a linked worktree or a subdirectory is `same`. A directory with no repository, or one
whose repository cannot be named, is `unknown`, never `differ`; a raw directory is never
compared.

**The verdicts.** `tabl_verdict` is one of four words:

| Verdict | Meaning | Pane opened by a recorded entry | Pane with no entry record |
| --- | --- | --- | --- |
| `same` | a Claude is in the Lead pane, in this pane's repository | starts | starts, no question at pane start |
| `differ` | a Claude is in the Lead pane, in another repository | refuses | refuses |
| `nolead` | no Claude is in the Lead pane | starts, one note | asks at pane start; after Return, starts |
| `unknown` | the Lead pane cannot be seen, for a named reason | starts, one note | asks before every start it makes itself; a `start` request is refused |

The check runs in `pane_go`, the one place every start passes (Return, a pick, `c`, a
typed task, the auto start, a `start` request), before the cap and before a slot is
taken, and at pane start for a pane with no entry record.

**The refusal.** On `differ` the pane prints two lines, starts nothing and leaves the
waiting panes:

    <Label>: this tab's Lead is in <lname> (<dir>), and this pane was opened for <pname> (<LEADER>): nothing started.
    <Label>: this pane starts nothing until its tab's Lead is in <pname>.

`tab_refuse` removes the wait file and writes the marker `<wait file>.refused` (line 1 the
reason, line 2 `$LEADER`); `tab_admit` clears it, and the main loop writes the wait file
only while the pane is not refusing. `pane_cleanup` and `pane_reap` remove the marker with
the pane's other files. `claude-peer start`, when it finds no waiting pane, first prints
`<slot>: its pane (pid <n>, opened for <leader>) refuses: <reason>` for each marker of
a live pane, then its own line, and exits 4; a request already placed that meets a marker
warns `<slot>: its pane (pid <n>) refused: <reason>` and exits 4. `start` never removes a
marker. Once the Lead is in the pane's repository the next Return starts and the pane
waits again. For an overlay pane `<pname>` is its leader's repository, not the overlay's.

**The question.** A pane with no entry record that cannot see its Lead asks before every
start it makes itself:

    <Label>: this tab's Lead cannot be seen (<why>); this pane would start in <rname>.
    Return starts it in <rname>, anything else does not:

Return starts that one session. A `start` request to such a pane is refused with `<Label>:
this tab's Lead cannot be seen (<why>): a start request was refused.`, and `start` says
why; the way out is a fresh entry from `claude`. A pane opened by a recorded entry that
cannot verify still starts, by design: its tab's Lead was in its repository when it
opened.

**The notes.** Each time the check could not verify and a session started anyway, the
coordination log gets `tab lead: unverified (<why>)` (`..., started on Return` after the
question); a refusal logs `tab lead: refused: <reason>`. A note is written once per pane
per state, so `log show` does not fill, and nobody is woken.

**The store.** When the live link resolves, the pane writes the Lead pane's session id to
`${XDG_STATE_HOME:-~/.local/state}/claude-peer/tab-lead/<pane session id>`, and every
call with a valid id sets the file's time to now. A pane opened by a recorded entry
stores its link at start in a background job after `CLAUDE_PEER_SETTLE` seconds. The
prune runs after a call that ended with a live link, looks at files not modified for 30
days, at most 20 a pass, and keeps one whose session `it2 session get-var --session
<id> id` still answers; one iTerm2 no longer knows is removed, a call that ran out of
time or no `it2` removes nothing. Nothing reads the store yet: it is for a restored pane
to find its Lead after a relaunch, which rests on session ids surviving one (not
measured).

**The measurement.** Once per restored pane, before its first prompt, a line
`<UTC time><TAB>live=<set|unset|unknown><TAB>stored=<none|found|gone|unknown>` goes to
`${XDG_STATE_HOME:-~/.local/state}/claude-peer/tab-lead.restored`. It holds no directory,
repository or session id, so any profile may read it, and it changes nothing the pane
does. It says whether a restored pane still has its live link and whether the stored
Lead's session survived the relaunch.

**Handles.** `claude-peer tab-lead [--session <id>] [<dir>]` prints the resolver's
eleven rows (`pane-session`, `pane-repo`, `link`, `lead-session`, `stored-lead`,
`lead-tty`, `lead-pid`, `lead-dir`, `lead-repo`, `verdict`, `why`) and exits 0 whenever
it ran. `CLAUDE_PEER_IT2` names the `it2` to run (else the first executable of
`~/.config/iterm2/it2` and the app's bundled utility, as `pane-sight` finds it);
`CLAUDE_PEER_IT2_WAIT` is whole seconds per call, default 5. Only `it2 session get-var`
is ever sent, the rule `pane-sight.md` keeps for crash reasons, and a call that outlasts
the wait reads as `iTerm2 did not answer`. `git config claude-peer.restore-check false`
turns off both this check and the restored-pane prompt; with no `it2` session id or no
enter file nothing runs and nothing is said.

**Limits.** The Hermes, Agents and PRs panes do not pass `pane_go` and are not checked.
A Lead under a profile directory `profile_dirs` does not list reads as `unknown` when its
process looks like a Claude (`ucomm` exactly `claude`, only digits and dots, or an
argument-list base name `claude`; `claude-codex` is none) and as `nolead` when it does
not. A Lead's registry `cwd` is where it was launched and does not follow a `cd`.

Tests: `tests/claude-peer.bats` ("tab lead: ...", and "restore check: ..." for the
pane-start prompt).

## A pane whose terminal is gone ends

When `KillJobsInServersOnQuit` is off, iTerm2 keeps jobs alive across a quit, but a relaunch
can make fresh panes instead of reattaching, leaving the old `claude-peer run --wait`
processes with no terminal (`ps` tty `??`). They ignore HUP, so they live on: fzf fails
(exit 2), the list falls back, and they stay registered as waiting panes beside the new
ones, so `slots` showed two Betas and `start` could wake a Claude nobody sees.

`pane` records at its start whether it had a terminal (`pn_had`: `${CLAUDE_PEER_TTY:-/dev/tty}`
opens for reading, `pane_tty_ok`: a character device is opened for real, since `/dev/tty`
is readable by mode with no controlling terminal; the tests' FIFO or file counts while it
exists). `pane_lost` is that record with the terminal no longer opening, and it is asked
where the pane learns it: the line reader ended with no line (the quiet wait and
`pane_ask`, so the list and every question), and fzf failed. Then the pane exits 0
without a word and its EXIT trap removes the wait file and sidecars. A pane that never
had a terminal (tests, a detached start) keeps request-only waiting.

The wait file's line 1 once held the picker's output. bash keeps what a write to a dead
terminal could not deliver (EIO) in its stdout buffer and flushes it into whatever
descriptor 1 is redirected to next, here `printf >"$pn_me"`. The pane writes that file
with `env printf`, a process of its own whose buffer is empty. As a second line of
defence `waiters`, which `slots`, `panes`, `start` and the overlay roll-call read,
skips a file whose line 1 does not start with `/`; `pane_reap` already deletes any file
whose pid is dead.

Tests: `tests/claude-peer.bats` ("a waiting pane whose terminal is gone ...", "a pane
with no terminal from the start ...", "slots, panes and start skip a wait file ...").
