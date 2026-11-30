---
paths:
  - "**/bin/executable_claude-peer"
  - "**/dot_config/claude-peer/**"
  - "**/tests/claude-peer.bats"
  - "**/tests/claude-peer-screen.bats"
---

# Claude peers: the ideas list, the idea cards and the Ideas pane

What the Ideas pane (slot `ideas`) shows and what a pick starts. The reader is
`claude-peer ideas [--all] [--width N] [<dir>]`, `queue shape` links a session to an idea
file, and `ideas similar` finds an earlier idea. The pane's launch, cap, seat note and clock
are in `claude-peer-bar.md`, the generic pane in `claude-peer.md`.

## The idea cards

- `queue shape [--session SID] [--as NAME] [--ref <ref>] -- <idea file>` records an idea before it has a
  verdict: the session runs it once the idea file has its Goal, and it writes a `shape`
  line, `<value>` being `session=<SID or ->:by=session:similar=<n or ->`, the text the
  idea's title, the file the idea file (absolute; it must be a readable regular file, else
  exit 1). The title is the first line of the file that starts `# `, else the first
  non-empty line under `## Goal`, else the file's name without `idea-` and `.md` with each
  `-` read as a space, cut to 80 characters. The session is `--session`, else
  `$CLAUDE_CODE_SESSION_ID`, else `-`. It finds the card only by the card's `idea` field
  (`cardof`), which a `shape` line sets, and an `add` that reused a `shaping` card keeps. A
  card made by a plain `queue add ... <file>` with no earlier `shape` has no `idea` field, so
  `queue shape` on that file makes a second card and the list shows the file twice. A file
  no card's `idea` names creates a card (kind `idea`, state `shaping`, the next `Q<n>`); a
  file one does name writes a line only when the session or title changed, and then with
  that card's id. It prints the id; on a creation it then prints up to three `similar<TAB>`
  lines, each an `ideas similar` row (below), and `similar=<n>` counts them. It wakes nobody,
  escalates nothing and writes nothing to the log. `/clear` inside a session gives it a new
  id, and the card keeps the old one until `queue shape` is run again.
- **`disc=` is the idea's Discussion.** Where the `discussions` command is there and the
  owner has opted in (`$CLAUDE_PEER_DISCUSSIONS`, else `~/bin/discussions`; exit 6 and a
  missing command change nothing), `queue shape` runs `discussions post <idea file>` after
  its own line, which creates the Discussion in the owner's private repository; on success
  the card's next `shape` line ends `:disc=<owner>/<repo>#d<n>`. A card that has a `disc`
  has it edited by `post --ref` on every `shape`, and a line is written only when the
  session, the title or the `disc` changed. `shape` never fails because GitHub did: exit 1
  and 6 are silent, exit 5 (publicguard's refusal, relayed) says the idea stays the local
  draft. **`--ref <owner>/<repo>#d<n>`** sets the card's `disc` to a Discussion that exists
  (a `shape` line is written when it differs from the card's) and posts nothing; it is what a
  session started from a pick of a Discussion no card names runs (below). A ref of any other
  shape is exit 2.
- **`queue publish <card>`** is the only door to a public Discussion: the card must be an
  `idea` whose `disc` is in the home (`git config gh.<owner>/<repo>.private-issues`, else
  `gh.<owner>.private-issues`), else exit 1.
  It runs `discussions publish <idea file> --ref <disc>`; on success the next `shape` line
  carries the new `disc`, and a card is *published* when its `disc` is outside the home.
  It has no `--yes` and asks nothing: the operator's yes is the seat's to have, by the note.
- `park`, `drop` and `reopen` of a card with a `disc` run `discussions park|drop|reopen`
  first and write their line only when it worked (or exit 6): GitHub and the list never
  disagree for want of a repair. `done` on an idea card with a `disc` only prints the
  `discussions resolve` command. `queue add --kind plan` on one posts the plan to it after
  the card is written; a failure is one line and the add stands.
- **`queue post <card or idea file>`** posts or edits as `shape` does and records `disc`,
  and changes nothing else on the card (its session, title and state stay); a file no card
  names makes the card, session `-`. Lead uses it for ideas that are not its own (the
  migration): `shape` would write Lead's session over the idea's.
- A `shaping` card is no reading of Lead's: `list`, `next`, `take`, the hook and the wake
  start from `waiting` cards, so it shows only in `queue list --all` (`shaping` in the first
  column), `queue show` and `queue set`. A reader for Lead or the work board uses `queue
  list`, never `--all`. `take` refuses it; `drop` and `park` accept it; `reopen` puts a card
  that was never added (shaped, then parked or dropped) back to `shaping`, any other to
  `waiting`.
- **One idea is one card.** For an `idea` or `plan`, a `queue add` that names the card's
  session (`--session`, else `$CLAUDE_CODE_SESSION_ID`) or its file, where that card is
  `shaping`, `parked` or `dropped`, **reuses that card's id** and promotes it to `waiting`,
  keeping the earlier idea file and, when the `add` names none, the earlier session. The
  environment's session id only finds the card; it is not written into the `add` line.
  Kinds `ask` and `unfinished` never reuse.

## The ideas list

A session the pane's clock ends is also a row, which brings it back; the list shows the
`unfinished` reminder once, not beside the idea's own row.

The Ideas pane shows its ideas, not the generic picker's contexts.

- **Rows.** One row per idea of the repository holding `<dir>` (default `$PWD`; from a slot
  worktree, the main checkout's), seven tab-separated columns: `state<TAB>id<TAB>age<TAB>session<TAB>live<TAB>title<TAB>file`.
  `state` is `shaping`, `waiting`, `taken`, `unfinished` (a waiting card of kind
  `unfinished`), `posted`, `parked`, `done` or `dropped`. `id` is `Q<n>`, or `-` for an idea file no
  card names; `session` and `file` are `-` for none. `age` is `dur_of` form since the newer
  of the card's last event and the file's modification time. `live` is the `name` of a live
  registry record whose `sessionId` is the row's session (the pid passing `session_same`,
  every `profile_dirs` directory), else `-`. `title` is the title rule of `queue shape` when
  the row has a readable idea file, else the card's text.
- **Which are rows.** Every card of kind `idea` or `plan`, or with an idea file or a
  session, except an `unfinished` card whose session is another row's; and every
  `idea-*.md` of `${XDG_STATE_HOME:-$HOME/.local/state}/claude-reports/<rname>/` that no
  card names (state `shaping`). Order: one list, newest first, for `shaping`, `waiting`,
  `taken` and `unfinished` together (the state does not order it), then `parked`, newest
  first; `--all` adds `done` and `dropped`. `--width N` (N at least 30) adds an eighth
  column, `display`: `<title> · <state word> · <age>`, the title padded and cut with `…` so
  that no display is wider than N characters. The state word is `open` when `live` is set,
  `with Lead` for `waiting` and `taken`, `on GitHub` for `posted`, else the state. Without python3 it prints no rows,
  one stderr line, exit 0; outside a repository exit 1.
- **The match.** `claude-peer ideas similar (--file <idea file> | -- <words...>)` prints up
  to three rows (`score<TAB>` and the seven columns), most words in common first, then the
  newer idea, for ideas in every state, and exits 3 with none. A word is a lower-case run of
  letters and digits of at least three characters, not in a fixed stop list, with one
  trailing `ing`, `ed`, `es` or `s` removed when four characters remain. Both sides are
  short: the query is the given words or, for `--file`, that file's title and the first
  sentence of its Goal; an idea's text is its title and the first sentence of its Goal (up to
  the first `.`, `?` or `!` that ends a line or is followed by a space, else its first
  paragraph, at most 300 characters), nothing else. A row needs
  `git config claude-peer.idea-match` words in common (default 3; not a number is 3; 1 and 2
  are read as 3; 0 means no row ever). No model is involved, and it never refuses a new idea.

- **The Discussions.** Where the `discussions` command is there and
  `gh.<owner>/<repo>.discussions` is true for the queue repository, or, where that is unset,
  `gh.<owner>.discussions` for its owner (`disc_cache` reads those from git config itself, with
  no network; otherwise it runs nothing, writes no cache and
  reads none left from before, and every row is as it was), the reader also
  reads a cache of `discussions list --state all`, `<git common dir>/claude-peer.discussions`,
  refreshed when older than `git config claude-peer.discussions-ttl` seconds (120; not a
  number is 120; 0 never reads GitHub; `ideas sync` refreshes at once, whatever it says) with
  a 5-second limit, the only time the list waits on the network. A refresh that fails or runs
  out keeps the old cache and says `claude-peer: GitHub was not reached; the list may be
  old`; with no cache at all there is no line and no extra row. Each Discussion of the cache
  that no card's `disc` names is a row of its own (the join is `disc`, compared without
  case): `id` its full ref, `session`, `live` and `file` `-`, title and age from the cache,
  state `posted` (open), `parked`, and with `--all` `done` (resolved) or `dropped` (dropped
  or duplicate). **GitHub wins over a card:** a card whose Discussion the cache says is
  parked, resolved or dropped reads `parked`, `done` or `dropped` whatever its last local
  event; an open one keeps the card's own state. `ideas similar` takes the same rows, a
  Discussion's text being its title and its `gist` column. `ideas sync` prints `ideas: <n> on
  GitHub, <m> local only` over every row, a card with a `disc` counting as on GitHub.

## The Ideas pane

Its rows are `New idea`, then the active ideas newest first, then the parked ones; `done` and
`dropped` are not listed (they still feed the match). The prompt, the title line and the
quiet line read `Ideas`, as do the slot, the log's label and the session name `<repo>-ideas`. The hint is `↵ open · ^T new idea from what you typed ·
esc hide`. The sleeper, Esc, `q`, a `start` request, the cap, the clock and the drift note
are the generic pane's, because the row file keeps its `id<TAB>display` shape. It differs
from the generic pane in four places:

- `^S` (save the typed task) is gone, and the hint drops it; `^T` is the only typed-line key.
- At the quiet line a typed context key no longer runs a named context; it opens the list.
  The quiet line reads `Ideas: Return lists the ideas, c continues the last session, q
  leaves a shell`.
- With `claude-peer.picker off` there is no Ideas pane: `pane_mode` returns early and the
  pane is the generic one, since an `off` picker has no list to fill.
- `git config claude-peer.ideas false` gives the generic picker again. `pane_mode` runs once
  when the pane starts, so this takes effect at the pane's next start (the tab closed and
  reopened); an Ideas pane already open keeps its list.

With fzf the list is the picker; without it the pane prints a numbered list of the first rows
that fit (`New idea` is 1, at most 12), then `… N more: claude-peer ideas` for the rest, which
cannot be picked there, and `n new idea, typed · q shell`. Return in it is `New idea`.

- **A pick.** A row whose session is live in another pane prints that it is open there and
  starts nothing (two terminals on one transcript lose messages). A row with a session whose
  transcript is on disk (`idea_transcript`: `<profile dir>/projects/*/<SID>.jsonl` in some
  `profile_dirs` directory) starts `claude --resume <id>`, with the seat's arguments and no
  `--model`. A resume passes the seat note again, so a resumed old idea gets the current note;
  only a session still open when the note changed keeps the old one. Any other row starts a
  fresh session with one of three first prompts: a row with an idea file names it and tells the
  session to read it and run `claude-peer queue shape` on it; a row with no file whose id is a
  Discussion's ref (a `posted` or `parked` row no card names) says "Continue this idea from its
  Discussion <ref>. Read it with discussions show <ref>, start its idea file from it as the seat
  note says, and run claude-peer queue shape --ref <ref> <the idea file>." (`--ref` is what
  keeps the new card from posting a second Discussion); any other row with no file (a card only)
  says "Continue this idea from the queue (card <id>) ... Start its idea file as the seat note
  says." A resume that exits non-zero within 15 seconds (a Ctrl-C included) is remembered for
  that pane (`pn_nores`), says so once, and the next pick of the row starts fresh. Resuming
  rests on Claude Code keeping the transcript (30 days unless a profile sets
  `cleanupPeriodDays`) and on its search across the repository's worktrees (2.1.223 or
  newer). `idea_transcript` looks in every profile directory, so a transcript in a profile
  the pane will not launch under is a false yes, caught once per pane by the failed resume.
  New idea and a fresh start from a file or a card are `fresh` starts, which get the fresh-tree
  move of `claude-peer-bar.md`; a resume does not, and its worktree is left as it is.
  At the cap the pane says `pick again to open another`.
- **A typed line** (`^T` with a query, Return on no match, the list's `n`) starts a new idea
  with the line as its first prompt, after the match: when an earlier idea shares enough words
  with it, the pane prints `You had this already: <title> (<state word> <age>)` (a second and
  third row numbered) and asks. Return starts the new idea (a reflex key must never resume a
  long conversation), `1` or `r` resumes the first, a number that row, anything else goes back
  to the list; a `start` request still cuts in. The new idea's first prompt then ends with one
  sentence naming the earlier ideas the operator passed over, so the session does not ask again.
- **Corners.** In a state column `open` hides `shaping` and `with Lead` on purpose: what
  matters about that row is that it cannot be opened. Alignment counts characters, so a title
  with double-width characters (CJK, emoji) is out of line.

## The seat note's idea part

The operator signed this wording with the ideas-picker go (2026-11-26); it is in
`ideas_note` (`claude-peer-bar.md`). It tells the session that its idea file's first
line is `# ` and the idea in a few words (the name the list shows), to run `claude-peer queue
shape <idea file>` once the file has its Goal and again after a turn that changed what the file
decides, and, for a line that starts `similar`, to ask
the operator "You had this already: <title> (<state> <age>). Resume it?" (on yes: add what is
new under Open in that idea's file, `queue drop` its own card as a duplicate, tell them to
type /exit and pick the earlier idea in the list, and stop). It says the session is for this
one idea and the pane lists the others, each with a session of its own.

Four sentences about the Discussion replaced the one that only named the card id and the earlier
ideas (the plans-in-Discussions go, 2026-11-29): `queue shape` posts the idea as a private
Discussion where the owner has opted in; the Discussion is private and public only when the
operator says to publish that idea, after they are told that anyone will be able to read it and
that an edit does not take it back, and then the session runs `claude-peer queue publish <this
card>`; from then on `queue shape` edits the public text, so a published idea's file holds
nothing about spend or payment, a home network, a person's identity, an account or an
organisation, or the insides of a private repository, and no path under a home directory, and
the session tells the operator before it shapes again when the idea cannot go on without one.
Every other sentence of the note is as signed. The test compares the note with those sentences
taken out.

Tests: `tests/claude-peer.bats` ("queue shape: ...", "queue publish: ...", "queue post: ...", "ideas: ...", "ideas similar: ...", "ideas sync: ...",
"ideas pane: ...", "ideas seat: ...") and `tests/claude-peer-screen.bats` ("ideas: ..."). `ideafile`, `qshape`
and `idea_live` write the fixtures; `chars` counts characters the way the screen file's `flat`
does, so a width is measured the same under every locale.