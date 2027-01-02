---
paths:
  - "**/dot_local/libexec/workboard/pane.py"
  - "**/dot_local/share/workboard/pane.html"
  - "**/tests/workboard-here.bats"
  - "**/tests/workboard-pane-contract.bats"
---

# The Board pane: the sleeper and its wake-up

`pane.py` serves what a Board pane (an iTerm2 browser peer whose fixed address is
`http://127.0.0.1:<port>/here`) shows before it has a board, and makes iTerm2 navigate that pane
to its own tab's repository. The helper that talks to iTerm2 is `pane_iterm.py`, not built yet (until it is, a wake-up ends `runtime-missing`; protocol
`workboard-pane/1`, the fixture `tests/fixtures/workboard/pane-bridge.json`). The page cannot ask
for a repository and is never handed a link: **the wake-up carries no capability.**

| Route | Does |
| --- | --- |
| `GET /here` | the sleeper page (`pane.html`), the board's own CSP, `no-store`, no referrer, no marker, nothing of the board |
| `POST /here/claim` | needs `X-Workboard: 1`; the body is exactly `{}` (any field is 400). `202 {"state":"queued"}` starts one helper job, `202 {"state":"busy"}` does not. No other answer varies by repository or carries a URL, redirect or CORS header. `OPTIONS` stays unsupported |

**The sleeper** is the Board peer's `claude-peer art` frame, cached so a changed figure shows on
both surfaces without a copy. Only the art's own glyphs and plain SGR words pass; anything else is
`art-failed`, and the page keeps its header with one fixed sentence, never another figure. The page
posts a wake-up on a load with no label, on focus and on a click, never while one is outstanding
and never on a timer. Its address's `#r=` is a bounded display label, set by the helper's first,
harmless navigation (which is also what asks iTerm2 for its approval); it grants nothing and no
body ever carries it.

**The job** runs one at a time, spaced by a cooldown, started only by a valid wake-up and never at
load (the CLI loads plug-ins too). The helper runs under iTerm2's own Python, found as `open-as`
finds it, on private pipes, and is never downloaded or installed. In order: `resolve`, the helper's
`candidate` (the showing Board's session, its Lead and the Lead's directory); the server matches
that directory to the longest known worktree by whole path components and needs a known repository
with a profile (else `not-on-board` and an `abort`); `prepare` with the repository's display name
only; after `ready`, and only then, the `url` ask for that worktree with the repository's profile
and no ask proof, so the link is that profile's own and the repository's `workboard.<owner/repo>.view`
decides the starting filter as it does for `workboard url`: **a repository whose view is a set or
`all` shows that wider view in its Board pane.** `navigate` sends the link down the helper's stdin
and nothing else sees it. The approval may take longer than the link lives (60 s), which is why the
link is made after `ready`; the TTL is not raised. The bounds are `_run`'s. A helper that ends
without an event or sends anything the protocol does not allow is `protocol-error`; the child is
always reaped.

**After a denied or unanswered approval** (`permission-denied` or `timeout` once the helper has been
asked to prepare) the server starts no job for a backoff unless the request carries
`X-Workboard-Retry: 1`, which only the page's click sends. That stops the page's own focus from
popping an approval sheet every few seconds. `/here/claim` is open TCP, so any local program of any
user can send the header and start a job; the backoff is a courtesy to the operator, not a guard. Do not tick
"remember" on a denial in iTerm2: a remembered Cancel is saved too.

`workboard status` prints the `pane:` line from the counters (`_counts` in `pane.py`): job and
failure counts, never a payload, directory, profile, link or message. `paired` means iTerm2 accepted
the final navigation, not that the page has loaded.

Tests: `tests/workboard-here.bats` (the real `board.py` and `pane.py` over the stub modules, step 0's
stand-in behind a relay that logs the messages and puts a real directory in its candidate),
`tests/workboard-pane-contract.bats`, and `tests/workboard-page.bats` (both pages as text).

**The way back.** A Board page with no usable key returns to `/here` once (`wb-pane-retry`), then
shows a Retry; successful data clears the mark. A keyless `/b/` with no mark is as it was. A spent
`/enter` link is still 403 with its sentence, as text to a plain client and as a page to a browser
(`Accept: text/html`) that carries the same way back.
