---
paths:
  - "**/bin/executable_claude-tab"
  - "**/bin/executable_tabname"
  - "**/tests/claude-tab.bats"
  - "**/tests/tabname.bats"
---

# claude-tab

**`claude-tab save` and `restore` bring the tabs back after a quit.** An iTerm2
quit takes every session with it, and `claude-peer install` and `default`
require one. `save [file]` writes the live sessions to
`$XDG_STATE_HOME/claude-tab/saved.tsv` (state, not a temporary directory, so it
survives a reboot; the previous file becomes `.prev`): one row per session,
`profile_dir, session_id, cwd, label, name, tty, where, window`, in iTerm2's
tab order. It leaves out peers (`claude-peer peers`, else the `peer-N` name),
sessions with no tty, a `kind` other than `interactive`, a cwd that is gone and
an unusable session id, and counts each on stderr; with nothing to save it
exits 1 and leaves the old file alone. `restore [--dry-run] [--window <id>]
[--delay <s>] [file]` (macOS) resumes each row with `cd -- <cwd> &&
CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE=<profile dir> claude --resume <id>`,
typed with `write text` so the login shell and the `claude` wrapper run it. The
first variable answers the wrapper's second-session question for that launch: two
sessions saved in one directory were both chosen already. The profile is explicit
because history is partitioned per profile directory.

It works in **one window**, the current one or `--window`, and never creates a
window. An empty tab of that window (one session, not the tab running `restore`,
every foreground process a shell, no process of its terminal a `claude-peer`, as
`ps -t` lists them: a peer pane is never empty, whatever its directory) is used only for a session of its
own directory. The tab's directory is iTerm2's `path` variable of that session, read
in the same listing. A saved row takes the first empty tab whose directory is
its `cwd` (both as `pwd -P`; settled for every row first), else the first inside
its work tree (same `git rev-parse --show-toplevel`, `tree_id`), else a new tab.
Another work tree of the same repository is another tab: a peer's slot worktree
has the Lead's repository and must not take the Lead. A tab with no directory,
or one no row matches, is left alone, listed by `--dry-run` as a `leave` row (an
action beside `fill`, `new`, `tell` and `skip:*`, never typed into) and counted
in the summary, as are the empty tabs of other windows. A real run that finds
an empty tab with no path lists again, three listings at most, one second
apart, and says so; a dry run lists once.

**A new tab never takes focus, and is typed into only when its shell is
ready** (`osa_handlers` in `claude-tab`, copied into `worktabs`: they share no
code). No script `activate`s iTerm2. Before each `create tab` or `create window`
the session the operator is on is remembered by id (`frontSession`); right
after the create it is selected again (`reselectSession`: session, tab, then
window, as `focus_script` does), so the new tab opens behind and the front
window stays in front inside iTerm2. Then `typeWhenReady` (poll and limit in
the code comment) waits for shell integration's `is at shell prompt`, else a
shell as the foreground process of the session's tty; it is the only
`write text` in those scripts, so a timeout types nothing. A timeout in a
`new` window keeps the window's id in its answer. Observed before this: a
first `write text` into a tab whose shell had not started was dropped and the
tab sat at a bare `-zsh`. The script answers `notready` and `restore` says `the new tab for <label> never
reached a shell prompt in 10 s; typed nothing` and counts it skipped. Not run
against a live iTerm2: whether `create window` itself pulls the app forward is
unmeasured, and only the generated text is tested. `focus` and `next` keep
`activate`: taking focus is their job.

**`reopen [--window <current|new>] <dir>...`** (macOS) is the one command that
brings a Claude session back per repository, with no saved file. Each
directory is resolved with `pwd -P`; it is skipped when `list` shows a session
of that cwd that has a tty (a headless one has no tab), else it opens a tab in
the current window (`--window new`: one new window, the first directory in its
first tab, the rest in tabs of it) and types `cd -- <dir> && claude --continue`,
so the `claude` wrapper picks the directory's pinned profile. One stdout line
per directory: `<dir>: reopened`, `<dir>: already running`, or `<dir>: failed:
<why>` (not a directory, no current window, osascript refused, no tab, shell
not ready in 10 s). Exit 0 when each is reopened or already running, else 1; 2
for usage. With no conversation in that directory `claude --continue` does what
Claude Code does: in print mode (2.1.334) it started a new one; the
interactive case was not measured. Tests: the `reopen` and `never takes focus`
tests in `tests/claude-tab.bats`.

**Why by directory.** After a relaunch iTerm2 can bring a Claude Peers tab back
with its Lead pane at a shell and its peer panes buried, each serving the
directory iTerm2 saved for it. `restore` cannot see those panes: AppleScript
lists one session for the tab, no iTerm2 variable says a session is in a
workgroup, a restored pane has no `parentSession` (measured on 3.7.9) and
writes no wait file until Return. Filling tabs in listing order could resume
another repository's Lead there (issue 258). The limits: a tab whose Lead pane
and panes were in different repositories before the quit comes back that way,
and the pane's own check refuses there (`claude-peer-restore.md`). `lsof` is not used for the
directory (`lsof-guard.md`).

It does not use `worktabs`' script, which makes one window per group: the
operator rejected that. A row whose session is already live in that profile (the
same id, or a live session in its cwd whose id no row has, as after `/clear`; that
one stands for the first such row only, so a second session saved there still comes
back) is skipped, so running it twice is safe. The live check reads the
registry of every directory in the saved file's first column as well as the
pinned ones, because `iterm2-relaunch`'s runner has no `CLAUDE_CONFIG_DIR`. Restored tabs carry no
worktabs mark, so a later `worktabs start` does not recognise them, and a
session opened by `workset open` comes back without its extra directories. The
registry layout is observed, not an interface. Tests: `tests/claude-tab.bats`
(stub osascript/ps/sleep, fixture registries).

**A saved row has nine columns**, `profile_dir, session_id, cwd, label, name,
tty, where, window, status`; `status` is the registry's, `-` when it has none,
and a file without the ninth column restores as before. `save` also writes
`<file>.peers` (`cwd<TAB>slot` for each running slot peer of a saved tab's
directory, from `claude-peer slots`; it rotates to `.peers.prev` with the main
file and is absent when no peer runs) and says `noted <k> running peers in
<file>.peers` on stderr. Overlay peers never show in the leader's `slots`, so
none is noted. `restore` gained four flags: `--prompt <text>`, appended as one
shell-quoted argument to the resume command of every session whose saved status
was not `idle`; `--prompt-for <session id> <text>`, the same for that one
session, idle or not (a live one is not resumed: the text is typed into the tab
its tty belongs to, in any window, `claude-tab: told the live session <label> in
its tab`); `--no-peers`; `--peer-wait <s>` (default 60). A prompt that is empty
or holds a newline, tab or carriage return is a usage error. After the tabs,
each noted peer gets `claude-peer start <slot> --continue -- <prompt>` from its
leader's directory: exit 0 counts as started, 3 as already running, 4 means the
pane is not waiting yet (the leader's `claude` has not entered its workgroup),
so it is tried again every two seconds until `--peer-wait`; the summary is
`claude-tab: peers: <s> started, <a> already running, <f> not started`.
`--dry-run` starts no peer and lists them as `peer<TAB>-<TAB><slot><TAB><leader>`.
Nothing alive is started twice: a row whose session is live is `skip:live`.
`iterm2-relaunch` is the main caller: it runs `save` before the quit and
`restore` after, with the two prompts (`iterm2-relaunch.md`).

**Last, `restore` puts the names back** (`heal_names`). The workgroup's Enter
trigger renames a leader to the root's name ("Lead") after the shim named it
at SessionStart, and a restored session sits idle, so no Stop heals it
(`cc-status-shim.md`, observed 2026-11-23). For each resumed row (matched in the registry by session id alone,
since `--resume` keeps it and a sibling may be live in the same cwd; the session's guid is
`guid_of`) it asks the shim `explain after` on a SessionStart payload of the
cwd for `name=`, reads `it2 session get-var name`, and when that does not
contain the name runs `cc-status after` on the same payload with
`ITERM_SESSION_ID=w0t0p0:<guid>`; no second naming code. It polls every two
seconds for 20 at most: a row leaves the list once healed or when the shim has
no name for it, and nothing says the workgroup has settled, so a session that
needed no heal waits out the 20. Each heal is `claude-tab: renamed <name> back
from <old>`. Without `it2` or the shim (`$CLAUDE_TAB_SHIM`) it does nothing.
The payload is compact JSON because the shim's gate matches `"hook_event_name":
"SessionStart"` literally.

`bin/claude-tab` reads the other side of the same join: `list` prints one
row per live Claude Code session across every profile (from each profile's
`sessions/<pid>.json` registry, the files `claude_sessions_here` reads),
labelled by `tabname`, with the iTerm2 window and title its tty belongs to;
`focus <pid>` brings that tab forward. `list` and `attention` work anywhere; `tabs`,
`focus` and `next` need macOS. Tests: `tests/claude-tab.bats`, `tests/tabname.bats`.
`save` and `restore` bring the sessions back after an iTerm2 quit (see "Claude
peers"). The tab bar reads `<repo> (claude)` during a session; the conversation topic no
longer appears there.

**Which session needs you, and the way to it.** Session Status, with *Merge
workgroup statuses* off, shows every Claude but does not say which to visit;
the registry already does. `claude-tab attention` prints one row per live
session whose registry `status` is exactly `waiting`, longest wait first (then
pid), nothing and exit 0 when none waits. **Nine columns**, tab-separated:
`pid, profile, label, waited_s, reason, tty, where, guid, cwd`. `waited_s` is
whole seconds since `statusUpdatedAt`, `reason` is `waitingFor` (`-` when
empty), `where` and `label` are `list`'s, `guid` is the iTerm2 session id read
from the process's `ITERM_SESSION_ID` with `ps eww` (`-` off macOS or when
absent; a buried peer has one). `waitingFor` has been seen live as
`permission prompt` and as `input needed`, and `attention` prints whatever is
there. `list` is unchanged: `iterm2-relaunch` and the tests parse its eleven
columns.

`next [--dry-run]` (macOS) goes to the first `attention` row and prints
`<label>: <reason>, waiting <dur>`; `--dry-run` prints
`<label><TAB><where><TAB><guid>` and goes nowhere. Exit 0 focused, 1 failed, 2
usage, 3 nobody waiting (`claude-tab: nobody is waiting` on stderr). `focus
<pid>` goes through the same `focus_session`, which takes one of four routes
in this order and sets `FOCUS_ROUTE`: `tab` (the session is in front:
AppleScript by tty), `reveal` (the session has a guid: `open
'iterm2:reveal?sessionid=x:<guid>'`, the opener `/usr/bin/open` or
`$CLAUDE_TAB_OPEN`, believed only when the front tty then reads as the
session's, up to five reads 0.2 s apart; it reaches a buried peer), `swap` (it
is a buried workgroup peer and `it2 session focus <guid>` exited 0;
`$CLAUDE_TAB_IT2`, default `~/.config/iterm2/it2`, five seconds, the API cookie
exported only when newer than iTerm2's socket), `group` (swap refused or `it2`
absent: a visible member of the same workgroup, found through `claude-peer
claim` and `peers --leader`, is brought forward and `next` adds ` (its tab is
in front; pick it in the peer bar)`). `alfred` prints the `attention` rows as
Script Filter JSON, and `alfred/claude-tab/info.plist` (keyword `cn`, a
`focus` on the chosen row, a hotkey running `next`) is installed by hand.
`worktabs alfred-install` is for the `ws` workflow only (it always builds
`Worktabs.alfredworkflow`), so zip `info.plist` to the archive root and open it:

    cd "$(chezmoi source-path)/alfred/claude-tab" && zip -q -j -r "$TMPDIR/claude-tab.alfredworkflow" .
    open "$TMPDIR/claude-tab.alfredworkflow"

**Not yet proven.** The `reveal` route was run live (3.7.7): the URL brought
forward a background tab and a buried peer. The rest of this paragraph predates
it, and the live probe on the running app was skipped, so three things are
unverified. Whether Claude Code's own status reports put member rows
under a tab's merged Session Status row (read from source and docs only).
Whether the shim's paints and those reports can share a row, or the last
writer wins. Whether `it2 session focus` swaps a buried peer in (source says it
is refused, `iTermAPIHelper.m:3190-3195`), so the `swap` route and the `group`
fallback after it have only run against stubs. The Alfred
workflow has never been imported; its hotkey and notification objects are
written from memory of Alfred 5's format and may need a field changed on first
import. The hotkey ships **unassigned**, the operator picks the key in Alfred.
`next` run from that hotkey shows no notification when nobody waits or focus
fails, because both messages go to stderr and Alfred shows only stdout.

**The tell.** The registry is an observed layout. If Claude Code renames
`status` or `waitingFor`, `attention` goes quiet while prompts are open; it is
visible when `list` column 5 reads `waiting` for sessions `attention` lacks.

`bin/tabname [--role] [dir]` (`~/bin/tabname`) is the label: the git toplevel's name, or
for a linked worktree the repo, an `@`, then the worktree name, so the worktrees
under `.claude/worktrees/` stay told apart. Outside a work tree it prints
nothing and exits 1 — never 0 with empty output. It is a script so the shim and
any other tab labeller (an Alfred switcher) share one answer. The worktree
format is `git config tabname.worktree-format '{repo} <glyph>{worktree}'`; the
default is ASCII because the toolbelt renders rows in iTerm2's UI font
(`NSFont.it_toolbelt()`), where a Nerd Font private-use glyph is a tofu box
unless proven otherwise. Set a glyph only after checking it in both the Session
Status tool and the tab bar.

**Roles.** A directory is a *peer* when its own git directory holds a live
`claude-peer.claim` (line 1 a pid that answers `kill -0`, line 2 the leader's
directory, line 3 the label), a *lead* when any live claim under
`<git common dir>/worktrees/*/` names it (or its toplevel) as the leader, and
*plain* otherwise; `--role` prints `<role><TAB><label>`. `tabname` reads the
claim files itself and does not call `claude-peer`, so it works where only it
is deployed. A tab whose peers are all waiting has no claim anywhere and keeps
the plain name; it becomes a lead at its next turn end once a peer runs. The
labels are `tabname.peer-format` (default `{repo} · {peer}`, `{peer}` being the
claim's label) and `tabname.lead-format` (default `{name} ▸ Lead`, `{name}` the
plain label); `{repo}`, `{worktree}`, `{peer}` and `{name}` work in all three
formats. The two role defaults hold ordinary Unicode characters (`·`, `▸`), not
private-use glyphs; live check L5 confirms they render in the toolbelt. `it2`
has `session set-name` and no tab-title verb, so the row name and the tab title
are one string while Claude runs: the role name wins and `[group]` is left off
(`tabstatus.group-prefix true` restores it). At a shell prompt the tab title
still shows `[group] <dir>`. `claude-tab` treats a directory as a peer only when
`claude-peer peers` says so; without `claude-peer` there are none. Tests: `tests/tabname.bats`.
