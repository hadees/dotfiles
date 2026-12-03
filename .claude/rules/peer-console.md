---
paths:
  - "**/bin/executable_peer-console"
  - "**/tests/peer-console.bats"
---

# peer-console

**`peer-console` types into the Console pane of the session's tab and hands back what
came of it.** macOS only. The Console is a workgroup peer whose command is
`peer-console pane`: the pane writes down which
iTerm2 session it is, then becomes the operator's zsh with iTerm2's shell integration on,
so iTerm2 keeps prompt marks for it. A session sends one command with
`peer-console run -- <command>`; the tool waits on those marks and prints a state line
and the output. Verbs, exit codes and the state line are in the head of the script and
are the interface other steps build against.

## Why a tool of its own, and why the pane registers itself

- **`pane-sight` stays read-only.** Its rule and tests forbid `send`, `run` and `write
  text` (`.claude/rules/pane-sight.md`). The write half needs its own gate, so it is a
  new file with its own record. For the screen it calls `pane-read` (`read` is `pane-read`
  on the Console's session id, behind the same gate).
- **A hidden peer is in no list.** Measured on iTerm2 3.7.9 on 2026-12-03 with read-only
  calls: a workgroup peer that is not showing is in neither ListSessions's tab list nor its
  buried list (`sources/API/iTermAPIHelper.m:1716-1725`, `:2466-2531` in the iTerm2
  source), though GetPrompt, GetBuffer, SendText and variable gets still reach it by id.
  So nothing can find the Console by listing; it registers itself, and a session finds it
  through the Lead pane.
- **A peer with a command gets no shell integration by itself**
  (`sources/ShellIntegration/ShellIntegrationInjection.swift:28-33`), so `pane` starts
  zsh the way iTerm2 starts a login shell: `ZDOTDIR` at the app's resources,
  `IT2_ORIG_ZDOTDIR` when `ZDOTDIR` was set, `ITERM_INJECT_SHELL_INTEGRATION=1`. Another
  shell is a plain shell sessions cannot drive, and the pane says so. The registration is
  written under umask 077, which is put back before the shell starts: the operator's
  files keep the umask the pane began with.
- **Prompt marks are the whole "knowing when it finished".** Per prompt iTerm2 keeps a
  state (editing, running, finished), the command text, the output range and the exit
  status (GetPrompt). No output is scraped for a marker and no command is wrapped.
- **A prompt's id names the prompt, not a command.** A prompt the shell left with nothing
  run on it (an empty line entered, or Ctrl-C on one: zsh still sends 133;C and 133;D)
  is answered by id either as finished, with the status of whatever ran before and no
  output range, or as editing for good, with the text at the *newest* prompt as its
  command (`getPromptResponseForMark` in `PTYSession.m`, `commandDidEndWithRange` and
  `setReturnCodeForAidMark` in the iTerm2 source). An output range is the one sign that
  a command started. `left_empty` is that check; a record on such a prompt is over:
  `wait` drops it (`cleared` for a stage, `not-accepted` for a run), and `answer` and
  `interrupt` are `not-own`, since the keys would land on what the operator runs now.

## What it sends to iTerm2, and nothing else

Variable *gets* (`tty`, `parentSession.id`), GetPrompt, ListPrompts, GetBuffer and
SendText, one connection per verb, every call under `PEER_CONSOLE_TIMEOUT` (default 5
seconds). Never a variable set, a name, a status, a create, split, close, restart, focus
or activate, and no `osascript` or `screencapture`. The fake `iterm2` package in
`tests/peer-console.bats` records any other attribute or call and teardown fails on it.
The runtime is found as `pane-sight` finds it (`PEER_CONSOLE_PYTHON`, else iTerm2's own
install), checked before iTerm2 is asked anything, and the API cookie shim's clause is
ported. The script reads no variable that judges: `PEER_CONSOLE_TICK` scales the poll and
accept waits and `PEER_CONSOLE_RESOURCES` points `pane` at iTerm2's Resources directory,
both for the tests. The state is under `$HOME/.local/state/peer-console/` (directory
0700, files 0600; `XDG_STATE_HOME` is not consulted, for `pane-sight`'s reason).

## The gate

The sanctioned route and the record, not a sandbox (`pane-sight.md` is the model): a
session with Bash can call iTerm2's API itself. In order, for every verb but `banner`,
`here`, `hook` and `settings`:

1. macOS and the runtime (exit 2, 5).
2. The caller's pane is `ITERM_SESSION_ID`'s part after the colon, else exit 4 `no-pane`.
3. **The caller is on that pane**: its ancestors (`ps -o ppid=`, at most 40) up to the
   first with a terminal; that terminal must be the `tty` iTerm2 reports for the claimed
   pane, else exit 3 `caller-unbound`. An `ITERM_SESSION_ID` typed in front of the command
   names nobody else's tab.
4. The Lead pane is the caller's pane's `parentSession.id`, or the pane itself.
5. The Console is the registered pane (`panes/<id>`, live `pid`) whose own
   `parentSession.id` is that Lead pane, so only sessions of the tab reach it. A live
   registration with no parent at all, whose directory is in the caller's repository, is
   exit 4 `restored` (iTerm2 restored the pane without its link; reopen the tab); else
   exit 4 `no-console`. A caller that is the Console itself is `binding`.
6. The `tty` iTerm2 reports for the Console must be the registered one, else exit 5.
7. A lock (`lock.<id>`, a directory, broken when older than 60 seconds; `status` shows it)
   around the state check and the send.
8. The audit row is written before anything is sent; if it cannot be, nothing is sent
   (exit 5 `audit`).

**One command at a time, only at an empty prompt.** `run` and `stage` need the Console's
last prompt to be editing with nothing typed: running is `busy` (the output names who
typed what), text at the prompt is `typing` (or `staged` when a stage record waits).
`answer` and `interrupt` are the calling session's own `run` only (`not-own` otherwise,
and always for a `stage`). `wait` on a run still at the prompt ten seconds after it was typed
is `not-accepted` at once, never `running`. `answer` also refuses with `secret-prompt` while the Console's
terminal has echo off with canonical mode on (`termios` on the registered `tty`, what
`stty -a` reads); a poll that sees it returns exit 7 at once. A quiet program
(`--quiet`, default 20 seconds, no change on the screen) whose last line ends like a
question (`?` or `:`, `[y/n]`, `(yes/no`) is exit 7 `question`. A terminal that cannot be
opened reads as not hiding anything: the check is a net, not a wall.

## Staged commands: a hand-over, not a bypass

`stage --why <reason> -- <command>` prints a banner in the pane (` STAGED by <who> ` and
the reason, from `peer-console banner`, typed with a leading space so it stays out of
history), then types the command with **no** line ending and records it. The operator
presses Enter, edits it or clears it with Ctrl-U; no verb can press Enter on it, and
while it waits every sending verb is refused (`staged`, `not-own`). The tests assert the
bytes sent. `wait` on a staged command reports `finished` (with `edited=yes` when what ran
differs from what was staged), `cleared` (exit 8: Ctrl-U, with or without an empty line or Ctrl-C after it, or Ctrl-C
on the staged text, which zsh ends as status 130 with no output; an interrupted run
printed `^C` and is `finished` with 130) or `staged` at the time limit. An Enter pressed
before `stage` has seen the text at the prompt still stages it. The
reason is cut to 120 characters and anything outside `A-Za-z0-9 .,:;/_()@%+=-` becomes
`?`, so it cannot close the quote it is typed in. The command is always on the argv of
the Bash call, never stdin or a file, so `denyguard` scans it like any command and the
auto-mode classifier reads it: a path a profile denies cannot be staged or run through
the pane without the same refusal. A command or reason with a newline or any control
character is exit 2 before anything is sent.

## The refused-command net

A counting net behind the rule that a command auto mode refused is only ever staged, not
a wall (`pane-sight.md` is the model for the stance). That rule is stated in postbox's
Console start line (`CONSOLE_LINE` in `bin/executable_postbox`) and in the Console bullet
of `dot_claude-shared/topics/seeing-another-pane.md` (PR #303).

- **`hook denied`** reads one `PermissionDenied` payload on stdin and, for tool `Bash`
  with a `session_id` and a `tool_input.command`, appends to `refused.tsv` (UTC time,
  session id, digest) the SHA-256 of the command with every run of whitespace folded to
  one space and the ends trimmed. It also writes the digest of the command's argv, and for
  `peer-console run|stage … -- <rest>` that of `<rest>`: shell-split, rejoined, and cut at
  the first pipe (`|`, `(`), so `run` sees the same argv: quotes are gone and `| tail`
  never reached it. An unquoted chain (`;`, `&`, `&&`, `||` or a newline) or any redirect
  (`<`, `>`: which word is its descriptor cannot be told, as in `-n 5 > f`), in the whole
  command or in `<rest>`, records no argv digest, only the digest of the whole refused
  command, so it is caught only when re-sent verbatim; a quoted `'a && b'` is one word.
  The net can still block a command auto mode did not refuse after a pipe cut: a refused
  `curl … | sh` blocks `run -- curl …` (deliberate). `<rest>` starts after the first `--`
  that is not an option's value, as `stage` parses it, so a `--why` holding ` -- `
  hides nothing. No command text is stored. It needs no iTerm2, runs under the `python3` on
  `PATH`, prints nothing and exits 0 whatever happens (a `PermissionDenied` hook's output
  can tell the model to retry), and drops rows older than 14 days as it writes.
- **`settings`** prints the one entry (matcher `Bash`, timeout 5) for a profile's
  `hooks.PermissionDenied` and edits nothing: each `settings.json` belongs to its overlay,
  as with `operator-asks settings`. Its entry and `operator-asks`' are two entries side by
  side under the same `PermissionDenied` event: `operator-asks`' runs on every refusal,
  this one, with matcher `Bash`, on a refused Bash command only.
- **`run`** checks right after the gate, before anything is locked or sent: a digest of
  its command recorded for its own `CLAUDE_CODE_SESSION_ID` is exit 3 `refused-before`, a
  `refused:refused-before` audit row, and a stderr line naming `stage`. `stage` is never
  refused by it. `status` shows `refused-net: <n> digests recorded, <m> runs refused`
  (14 days), or `refused-net: not wired` and a pointer to `settings` until `refused.tsv`
  exists.
- **What it misses**: a reworded command; a command with a lone escaped or quoted separator
  (`find … -exec rm {} \;`), read as a chain, so it records no argv digest;
  a trailing `# comment` and a lone quoted `'|'`, which change the words `run` compares;
  a word the shell expands (`~`, `$VAR`, a glob, `$(…)`), hashed as typed by the hook
  but expanded before `run` sees it; and a refusal by a hook or a `deny` rule, for
  which the event never runs (https://code.claude.com/docs/en/hooks says so). Those rest on
  `denyguard` reading the `peer-console` call and on the rule text.
- **Tell that it broke**: the payload's field renamed in a later Claude Code leaves
  `refused-net: not wired` beside `denied:` rows in `operator-asks count`.

## The audit log

`audit.log`: one tab-separated row per call that reached the gate: UTC time, verb, result
(`ok`, `refused:<why>`, `failed:<why>`), the Console's id, the caller
(`CLAUDE_CODE_SESSION_ID` or `-`), detail and the command or answer, tabs and newlines as
spaces, cut to 200 characters (`read` and `status` have no text). `run` and `stage` write
their row before the send with detail `sent`; the end of a `run` or `wait` adds a row with
verb `done` and `exit=<n> dur=<s> lines=<n>`. `status` counts `ok`, `refused` and `failed`
over 7 days, leaving `done` rows out.

## What it is not

- **Not a sandbox**: the record. A session that means to can type into iTerm2 itself.
- **Not the operator's everyday shell.** What the operator types in the Console a session
  can read with `read`, so it is a working surface: no secrets typed there.
- **Limits**: zsh only; a restored Console is not found (`restored`); one command at a
  time; output of a running command is the visible screen, of a finished one the rows
  from the mark's output start to the next prompt; a terminal that cannot be opened is
  not seen to hide input.

Tests: `tests/peer-console.bats` (a fake `iterm2` package scripted by prompt states,
stub `ps`, `uname` and `defaults`; no real iTerm2 touched). Unverified until the first
live run: that `output_range` of a finished prompt spans exactly the command's rows
(GetPrompt, then GetBuffer), that SendText's `\n` is Return, and the two answers for a
prompt left empty, which were read in the source and never seen in a pane.
