# Session Status, the Claude Code integration, and Workgroups

New in 3.7. Every session can carry a **status** — a word, a coloured dot,
a text colour, an optional detail — shown as the tab's subtitle, gathered in
the **Session Status** toolbelt tool, and browsable across windows in the
**Cockpit**. Programs set it in five ways: two escape codes, the `it2` CLI, a
trigger, and `it2 handle-agent-hook` (`cc-status` before 3.7.7), the hook
program behind the Claude Code integration.

Verified against the 3.7.6 bundle (menu nib, executable strings, `it2
--help`), re-checked on 3.7.7 and 3.7.9 (the 3.7.9 bundle diffed against
3.7.7's and 3.7.8's) and on 3.7.10 (diffed against 3.7.9's), and the
3.7.0–3.7.10 release notes. None of it has a page on
iterm2.com; the in-app help text of the Session Status tool is the only
first-party description, and it is quoted below.

## Seeing it

- **View > Toolbelt > Session Status** turns the tool on; **View > Toolbelt >
  Show Toolbelt** shows the toolbelt itself. Both are needed, and both are
  per window. From a script, the Python API's main-menu identifiers are
  `Show Toolbelt` and `Toolbelt.Session Status`:

  ```python
  for ident in ("Show Toolbelt", "Toolbelt.Session Status"):
      if not (await iterm2.MainMenu.async_get_menu_item_state(c, ident)).checked:
          await iterm2.MainMenu.async_select_menu_item(c, ident)
  ```

  Selecting toggles, so read the state first or you will close what was open.
- Each row: session name, dot, status text, detail, and a keyboard shortcut
  to jump there. Rows sort by status priority (customisable — the binary
  carries a `StatusPriority` popover), not by tab order. A gear-menu option
  hides the status *text* from tab subtitles and keeps only the dot
  (`ShowSessionStatusInTabSubtitle`).
- The ⚙ button sets the priority order. Default: waiting, done, error,
  working, idle. Since 3.7.10 each priority pattern also has a **Dot** and a
  **Text** colour well; a filled well overrides the colour the program chose,
  and an empty one keeps it (release notes). That covers the colours this
  repo's shim paints, for any status that matches the pattern.
- **Snooze** (right-click a row): the row sinks to the bottom and dims, and
  un-snoozes by itself the next time its status changes. So a snooze lasts
  only until the next hook repaints the row, which for a Claude row is the
  next tool call or Stop. 3.7.10 adds a time limit (15 minutes to 4 hours, or
  a chosen length), which wakes the row even with no change, offers snooze on
  the tab's context menu too, and keeps snoozes across a restore.
- The bell button at the bottom of the tool is **Window > Notify on Status
  Change**: the next status change in that window raises an alert, then the
  toggle turns itself off. It is only available while the tool is open.
- **Cockpit** (`revealCockpit:` in the menu) is the cross-window view:
  group by status, window or workgroup, filter by status, and (3.7.5) a
  composer docked at the bottom that sends one command to many sessions —
  `@` picks the targets, Shift-Return sends.
- Session variables: `status` (3.7.5); app-scope counters
  `workingSessionCount` and `waitingSessionCount` for a badge or a status-bar
  interpolated string.

Statuses the app knows by name: `idle`, `working`, `waiting`, and since 3.7.5
`done` and `error`, which sort just below `waiting`. 3.7.8 adds a purple
**`background`** status for Claude Code and Codex: `it2` since 3.7.8 carries
the literal `background` and `#af5fff`, the one colour 3.7.7's `it2` lacks.
The release notes say it is shown "instead of “working”" when a turn is over
while agents or commands it started keep running, which is the 3.7.0 rule in
the table below; not measured here. A keypress in a `done`
or `error` session marks it seen and returns it to idle. Any other word is
shown as written; where it sorts is unspecified.

## Setting it

### OSC 21337 — one status per session

The tool's own help, verbatim:

> **Control Sequence (OSC 21337):** Programs can set tab status directly:
> `printf '\e]21337;status=Working;indicator=#ffa500\a'`

Keys, separated by `;`: `status=TEXT`, `indicator=COLOR` (the dot),
`status-color=COLOR` (the text), `detail=TEXT` ("wraps up to 3 lines"). Colours
are `#RRGGBB` or xterm `rgb:RR/GG/BB`. An empty value clears that field.

### OSC 7501 — the Program Status Protocol (3.7.5)

> **Program Status Protocol (OSC 7501):** A program can report that it is
> idle, working, waiting on you, done, or failed, and can report on several
> tasks at once. A session with more than one lists up to four of them, most
> urgent first, under its own row.

Use it instead of 21337 when one program runs several things at once; each
task needing attention can post its own notification. No public spec exists;
the only wire format visible in the binary is a `7501;?` query form.

### `it2 session set-status`

`it2` is the 3.7 CLI (`Contents/Resources/utilities/it2`, put on `PATH` by
shell integration, compiled Swift). The status verbs:

```
it2 session set-status --status working --dot-color '#ff9500' \
                       --text-color '#ff9500' --detail 'building'
it2 session get-status                # JSON: status, text_color, dot_color,
                                      # detail, background_tasks, turn_open
it2 session get-background-tasks
```

`set-status` targets the active session unless given `--session <id>`, or
`--tmux "$TMUX" --tmux-pane "$TMUX_PANE"` from inside a tmux-integration pane.
Beyond the visible fields it stores two values the app keeps for later
queries: `--background-tasks N` (or `--background-tasks-delta ±N`, applied
atomically, clamped at zero) and `--turn-open true|false`. `--if-turn-open`
and `--if-background-tasks` make an update conditional on what is currently
stored, so a caller acting on a status it read a moment ago cannot overwrite
a newer one. `--expires-on <status>` (3.7.5) names the status to fall back to
when the work is over. `--quiet-if-unresolved` exits 0 when a tmux pane
cannot be resolved, for hooks that run on every event.

**Two traps.** `set-status` keeps every field it is not given, so a reset that
sends only `--status idle` leaves the old dot colour; send the full set. And
the flag names are derived from Swift property names, so `--background-tasks`
does not appear as a literal in the binary — `strings` will tell you it is
gone when it is not. Read `it2 session set-status --help`.

`it2` also works over SSH Integration (the request is routed back through
the conductor, behind a per-session permission prompt naming the host).

### The Set Tab Status trigger

Settings > Profiles > Advanced > Triggers: a regex on terminal output sets
status text, dot colour and text colour. Since 3.7.10 it offers Done, Error
and Background beside Working, Waiting and Idle, and picking one fills in the
integration's colours. 3.7 also added trigger actions
**Set Profile Setting** (pair it with Job Started / Job Ended event triggers),
**Enter Workgroup** and its exit counterpart, and event triggers that fire on
session end, a hostname change, or a variable changing.

## The Claude Code integration

Menu items **Install / Reinstall / Uninstall Claude Code Integration**; a
setup wizard (`Claude Code Integration Setup`) runs on first use. What it
installs:

- a symlink `~/.config/iterm2/cc-status` → `Contents/Resources/utilities/cc-status`,
  which the app re-creates if anything else is put there
  (`ensureCCStatusSymlink`);
- one hook entry per Claude Code hook event in `settings.json`. Up to 3.7.6
  each ran that symlink; `cc-status` read the hook payload on stdin
  (`notification_type`, `permission_prompt`, `last_assistant_message`,
  `background_tasks`) and called `it2 session set-status`. Since 3.7.7 the
  installer writes `"~/.config/iterm2/it2" handle-agent-hook` (a second
  symlink, `~/.config/iterm2/it2`, sits beside `cc-status`), `cc-status` is a
  trampoline that execs `it2 handle-agent-hook`, and all the payload handling,
  detail text and colours live in `it2` with unchanged strings.
  `it2 handle-agent-hook [--agent claude|codex]` is the hook program;
- optionally the Enter / Exit Workgroup triggers on your profiles.

**Which `settings.json`.** The installer writes one config directory, recorded
as `NoSyncClaudeCodeConfigDirPath`. Since 3.7.5 it honours `$CLAUDE_CONFIG_DIR`
(it used to always write `~/.claude`). On a machine with several Claude Code
profiles that is one profile per install: the others get no rows until their
`settings.json` carries the hooks too.

Behaviour that changed inside 3.7, worth knowing before debugging a row:

| Version | Change |
| --- | --- |
| 3.7.0 | A Stop with background tasks still registered keeps the row at "working" (needs Claude Code 2.1.198+). That registry never ages out, which is why this repo puts a shim in front of `cc-status` — see "Session Status rows come from Claude Code hooks, through a shim" in the dotfiles `CLAUDE.md`. |
| 3.7.5 | A finished turn reports `done`, an API error `error`; Esc returns the row to idle; rows appear for Claude Code in tmux-*integration* panes, never in plain tmux. |
| 3.7.5 | The health check no longer calls a hook "broken" for `$HOME`, `~` or a wrapper script in the command, Reinstall keeps such commands instead of adding a duplicate, Uninstall leaves alone a command that also runs other programs, and a symlinked `settings.json` (chezmoi, Stow) is updated through the link instead of being replaced. |
| 3.7.5 | `cc-status --agent codex` follows Codex CLI from `~/.codex/hooks.json`; there is no installer for it. |
| 3.7.6 | A `settings.json` with a syntax error is left alone, not overwritten. |
| 3.7.7 | Hooks run `it2 handle-agent-hook`; `cc-status` only forwards to it. The health check counts a hook only if its command names a program inside `~/.config/iterm2` (the "dot dir"), so a `cc-status` at any other path, such as this repo's shim, reads as no hook. It checks ten events (the wired set minus `SubagentStart`) and reads one file: `settings.json` in `NoSyncClaudeCodeConfigDirPath`, once per iTerm2 launch, on the first local `claude` job. Failing raises **Claude Code Integration Looks Broken**. It never re-adds hooks by itself. Reinstall appends a dot-dir entry for every event without one, rewrites the file with sorted keys, moves the recorded directory and strips its own entries from the old one. Uninstall also removes the workgroup and the Enter/Exit triggers. Hooks on one event run in parallel, so a shim entry beside a raw `it2` entry is a race the last writer wins. |
| 3.7.7 | The integration installs on a host reached through SSH Integration (iTerm2 > Install Claude Code Integration from a session there, a tmux Integration pane included), so Claude Code there reports status too; Uninstall removes it from every connected host. |
| 3.7.7 | `it2 session set-status` gained `--expires-on progress-end` with `--then-status/--then-dot-color/--then-text-color/--then-detail`, `--progress`, `--turn-open`, `--if-turn-open`, `--if-background-tasks`, `--background-tasks-delta`, `--json`, `--quiet-if-unresolved`, `--tmux/--tmux-pane`; `it2 session get-status` prints `status, text_color, dot_color, detail, background_tasks, turn_open`. |
| 3.7.8 | Purple `background` status for Claude Code and Codex; Program Status Protocol (OSC 7501) reports from Claude Code are followed (release notes only). |
| 3.7.8 | `it2 session delete-clipping`; `add-clipping` prints the ID; the Code Review model selector (under Workgroups, below). |
| 3.7.8 | `it2` gained strings for an agent name in `set_session_status(agent` (beside the help sentence "Which agent's hook is writing this status (claude or codex). Set by handle-agent-hook."), an `agentFlagRefused` reply field, an `it2-consent.lock` file and the sentence "Ask macOS for permission to send iTerm2 AppleEvents, then exit."; what they do was not read. None is in 3.7.7's `it2`; 3.7.9's has the same `strings` as 3.7.8's. `cc-status` and `imgcat` differ byte-wise from 3.7.7's, `it2tip` does not. |
| 3.7.9 | A security release: replies sent back to programs strip control characters that could be injected into the shell (title reports too), after a crafted file shown with `cat` could run commands through the Kitty image and drag-and-drop protocols (release notes; behaviour not tested). The executable gained `stringByReplacingControlCharactersWithSpace`, which 3.7.8's lacks; nothing else recorded here changed from 3.7.8. |
| 3.7.10 | New `it2 session set-agent-conversation` (`--ended` when it ends): "Agent hooks run this when a conversation starts or resumes"; with the agent named (claude or codex) iTerm2 offers to resume the conversation in a restored session after a restart ends it (advanced setting `offerToResumeAgentConversations`), and it remembers the page a workgroup browser showed for each conversation. |
| 3.7.10 | `it2 session set-var --peer-name <name>` sets a variable on another member of the workgroup, at once or when it starts. The setup gains optional steps: rich tab content, and a browser peer in the Claude Code workgroup that follows `\(user.browserURL)`, whose setup adds a permission rule to Claude Code and offers instructions for a skill or the global `CLAUDE.md` (it confirms before appending them), on an SSH Integration host too. On a machine whose Claude settings and `CLAUDE.md` come from chezmoi, decline that step or carry its edits into the source. |
| 3.7.10 | `it2 handle-agent-hook` on a remote host (the Python client, `Contents/Resources/it2.py`) always exits 0, and that client's own connection failures exit 1, never 2: on such a host, a hook run from another terminal had blocked every prompt. Fewer Apple Events per hook (`references/python-api.md`). |

## Workgroups

A workgroup turns one session into a cluster: split panes, tabs or "peers"
with their own name, command and toolbar, entered and left as a unit
(**Enter Workgroup** / **Exit Workgroup**, `nextWorkgroupPeer:` /
`previousWorkgroupPeer:` to move between peers). The Claude Code workgroup
adds **Diff** and **Code Review** peers; review comments become **Clippings**
(**Show Clippings**, ⌥⇧⌘G since 3.7.4), which can be sent back to Claude Code
— automatically when idle, if *Auto Send Clippings When Idle* is on.
`it2 session add-clipping <type> <title> <detail>` (prints the new clipping's
unique ID since 3.7.8), `delete-clipping <id>` (3.7.8: live clippings only, not
archived ones) and `archive-clippings` drive the list from a script; all take
`--session` or `--tmux`/`--tmux-pane`. 3.7.8 also puts a **Code Review Model**
selector on the Code Review peer (release notes: "Fable, Opus, Sonnet, Haiku, or
type any model name"; a star button makes one the default). The binary carries
`NoSyncWorkgroupCodeReviewModelRecents` and
`NoSyncClaudeCodeReviewModelSelectorBackfilled`, so neither reaches a custom
prefs folder. The workgroup toolbar can show an **AI Usage** gauge: Claude
subscription usage read through the `claude` CLI, using `CLAUDE_CONFIG_DIR`
from your shell.

The Session Status tool's *Merge workgroup statuses* collapses a workgroup's
peers into one row.

Since 3.7.10 a workgroup no longer checks git status every two seconds
regardless (release notes): not at all while off screen; on screen every two
seconds while the agent works, every five while a Diff session waits for
changes, and otherwise on Return, at the end of the agent's turn and every 30
seconds. A collapsed tab group shows an icon when one of its tabs needs
attention.

Read from the v3.7.7 source:

- A peer's command (a split's or tab's too) is wrapped in an interactive login
  shell, so shell functions apply: `PTYSession.swift:2214-2217, 2660-2690`
  calls `ITAddressBookMgr.commandByWrapping(inLoginShell:)`, which is
  `/usr/bin/login -f[q]pl <user> <ShellLauncher> --launch_shell - -i -c
  <command>` (`ITAddressBookMgr.m:848-861`).
- Members spawn in the leader's working directory at entry and are pinned there
  (`forceUseOldCWD: true`, `WorkgroupSessionSpawner.swift:299-330, 400-415`;
  for peers `PTYSession.swift:2486, 2677`), so a Diff peer keeps diffing the
  repo the workgroup was opened on.
- The Session Status tool is per window, and *Merge workgroup statuses*
  collapses a workgroup to its visible peer (`ToolStatus.swift:58-60, 926-933,
  1043-1067`).
- With merge off, rows sort (`ToolStatus.swift:38-52`): snoozed last, then
  priority, then the row whose status changed longest ago first ("Let stale
  ones rise to the top"), then session id. Priority is the index of the first
  pattern that is a lowercased substring of the status text
  (`StatusPrioritySettings.swift:160-171`); the default list is `wait, done,
  error, work, idle` (`:29`), text matching none sorts after every pattern
  (`:150`), no text sorts last. So the longest-waiting row is first, and a
  `done` stays until the user has seen it (`iTermProgramStatus.swift:693-694`,
  stated for OSC 7501 records). The comparator has no tab or workgroup field,
  so nothing a hook writes can keep one tab's peers together.
- The peer bar spins a segment only while its peer is `working`
  (`iTermWorkgroupPeerPort.swift:194`), so waiting, idle and never-started look
  alike. `it2 session list` does not list buried peers: it walks the split tree
  and floating panes of each tab (`it2cli/Sources/it2core/Helpers.swift:35-42`).
- Peers spawn eagerly at entry, not on first switch: `enter` loops
  `spawnPeer` for every peer child (`iTermWorkgroupInstance.swift:937-951`),
  and a regular peer's command starts at once, buried until activated.
- Peers of peers never spawn: peers are collected only for the root
  (`iTermWorkgroupInstance.swift:907-913`) and for split/tab hosts
  (`WorkgroupChildSpawning.swift:161-168`).
- The git poller behind the changed-file and base selectors follows the
  leader's PWD, wired once per instance
  (`iTermWorkgroupInstance.swift:1080-1100`); the base selector is a free-form
  combo box whose value is quoted into the diff command, so `main..<branch>`
  there shows a branch's commits. (This repo's Claude Peers definitions have no
  Diff peer; only the builtin does.)
- The only ways in are the Shell > Workgroups menu and triggers; there is no
  sdef, `it2` or Python API verb (`WorkgroupMenu.swift:10-16`).
- **`open 'iterm2:reveal?sessionid=x:<guid>'` reveals any session, a buried
  peer included.** The app handles its own scheme
  (`iTermApplicationDelegate.m:2414-2416`); path `reveal` takes `sessionid`,
  drops everything up to the first colon and calls `revealSessionWithGUID:`
  (`:2093-2114`, `iTermController.m:1717-1727`: tabs, buried sessions and peer
  ports), the same `reveal` a Session Status row click runs
  (`ToolStatus.swift:1477`, `PTYSession.m:17565-17593`). No cookie, AppleScript
  or grant; it brought forward both a background tab and a buried peer on the
  live app (3.7.7). `it2 session focus` is refused for a buried peer
  (`iTermAPIHelper.m:3180-3196`). The opener exits 0 whatever iTerm2 did, so
  confirm by the front session's tty.
- The Enter trigger does nothing in a session already in a workgroup, and the
  Exit trigger is `leaderOnly`: the leader's job ending exits the group, a
  peer's does not (`PTYSession.m:27008-27019, 27050-27066`).
- Definitions live in the `Workgroups` defaults key
  (`iTermUserDefaults.m:52`). With a custom prefs folder, launch deletes the
  domain's syncable keys and loads the folder's plist, and quit writes it back
  when any pref changed (`iTermRemotePreferences.m:1636-1660, 1768-1830`), so
  an edit lands only while iTerm2 is quit.
- A buried peer still appears in the Session Status tool, and a row click swaps
  it in (`ToolStatus.swift:1184, 1477`, `PTYSession.m:17565-17590`).
- A workgroup member's end action is forced to the default, so a member whose
  program exits stays as an ended pane with a restart offer and does not close
  (`PTYSession.m:5173-5184`, `:5148-5170`).
- Any member's *termination* (closing its pane) exits the whole group
  (`iTermWorkgroupInstance.swift:248-258, 266-311`).
- The "session ended very soon" warning is skipped for workgroup members
  (`PTYSession.m:4041-4043`).
- A peer is launched with no inherited environment (`environment: nil`), and an
  empty command means the profile's own command (`PTYSession.swift:2214-2217,
  2660-2690`).

Distinct from this repo's `workset` (a set of git worktrees one Claude Code
session spans) and `worktabs` (tabs opened by group): a workgroup is an
iTerm2 layout around one session, and knows nothing about git worktrees.

## Floating panes (3.7.5)

Panes that float over the split layout: **New Floating Pane with Current
Profile**, plus a *Floating Panes* menu (Bring to Front, Send to Back, Dock
Floating Pane, Hide Floating Panes, Move Floating Pane Up/Down/Left/Right).
Saved in arrangements. From AppleScript, `create floating pane` on a session
(`with profile`, `command`) — the one 3.7 addition to the dictionary. tmux
integration maps them to tmux floating panes (tmux 3.7+; moving one needs
3.8).

3.7.8 adds **Move Session to Floating Pane**, which turns a split pane into a
floating one (menu title in the binary; the release notes say tmux integration
needs tmux 3.8 for it).

## Nested tab groups (3.7.8)

Tab groups nest one level deep (release notes). The binary has the parent
group in the API (`parent_group_id` on creating a group, a `set_tab_group_parent`
request), the refusals "A tab group can't be nested in itself" and "No such
parent tab group in this window", and `TmuxController` selectors that save
and read back group parents (`saveTabGroupParents:`,
`getTabGroupParentsResponse:`); the release notes say tab groups of tmux
Integration tabs are remembered by the tmux session and come back with their
names and colors after a detach and reattach. The Python package is not in
the app; at tag v3.7.9 `Window.async_create_tab_group(name, tabs,
color=None, parent=None)` takes the parent (`create_tab_group` is the RPC), and a `TabGroup` has `parent_group_id` and `async_set_parent`. A
menu title **Move Tab to New Sub-group…** is in the executable (UTF-16).

## The Companion app

An iPhone app, **iTerm2 Buddy**, that pairs by QR code (**Pair Companion Device**, settings
under **Companion Device Settings**) over a Noise-encrypted channel through a
relay: browse sessions, watch live output, type, answer warnings, and
receive status-change and AI-chat notifications (`it2 notify <title>
<body>`). Since 3.7.5 pairing does not require AI ("Terminal viewing &
control only"). The pairing identity is kept in the Keychain beside the AI
keys; relay state is `NoSyncCompanion*`, so it never reaches a custom prefs
folder. Like the AI plugin, the code ships as a separately signed plugin
(`com.googlecode.iterm2.iTermCompanion`) that the setup wizard installs.

## Docs vs. the binary (3.7.6)

| Claim | Reality |
| --- | --- |
| There is documentation for any of this | None on iterm2.com. The Session Status tool's help text (`ToolStatus.HelpMarkdown`) and the release notes are all there is. |
| The help text says to add the trigger in "Prefs > Profiles > Advanced > Triggers" | Stale "Prefs"; everything else in 3.7 says Settings. |
| `it2tip`, the app's own feature tour | Had not one entry for Session Status, Workgroups, floating panes, the Cockpit or the Companion through 3.7.9; 3.7.10 added them. |
| `--background-tasks` is a flag of `it2 session set-status` | It is, but the literal is absent from the binary; ArgumentParser derives it from `_backgroundTasks`. |
| Release notes: "Shell > New Floating Pane with Current Profile" | The item exists with that title; this record did not confirm its parent menu. |
