---
paths:
  - "**/dot_local/libexec/workboard/github.py"
  - "**/dot_local/libexec/workboard/local.py"
  - "**/dot_local/libexec/workboard/model.py"
  - "**/dot_local/share/workboard/board.html"
  - "**/tests/helpers/workboard-shape.py"
  - "**/tests/workboard-*.bats"
---

# Ideas on the board

**The card.** An `idea` card is a Discussion, not work: it stands in stage
`ideas`, the page's Ideas column, and nothing else is ever in that stage. Its
key is `<owner>/<repo>#d<n>`. It carries every key a card has, empty where it
has nothing (`body` is the empty string, `queue` null, `prs` empty), and two of
its own, `kind` (`plan` when the category slug starts `plan`, else `idea`) and
`parked` (it has the label). Nothing folds into it and `list` and the MCP tools
leave it out: it cannot be taken, moved or closed, and the signed tool text
names four stages. **No Discussion's body is read** (the request does not ask
for it), so a private idea sits under its private repository's own key and the
board holds only its title and metadata; that is also why `origin` is
classified from an empty body. The shape is `tests/helpers/workboard-shape.py`;
`kind` and `parked` are on `idea` cards and no other.

**The order** is `_sort_key`'s: parked ideas after all unparked ones, and within
each, a card labelled `needs-human` first, then the most recently updated. The
label does not reach `health.needs_human`, which counts issue cards only.

**The key.** `workboard.<owner/repo>.ideas`, else the owner's (a repository's
own beats it): `none` (default, and any other value), `mine` (the account's own
Discussions) or `all`.

**The request.** For a repository whose `ideas` is `mine` or `all` the request
adds one alias, `ideas:`, the first 30 open Discussions newest-updated first
(number, title, url, update time, author, association, category slug, label
names, never a body); `mine` keeps the account's own after the fetch. More than
30 open sets `ideas_cut` on the repository's entry and counts in
`health.ideas_cut`. **Cost, measured by hand on 2026-11-30:** the request with
the `ideas` alias costs 3 points against one public repository that has
Discussions, the same as without it, so `next_interval` stays 60 s. Against a
repository with Discussions turned off GitHub answers with no error, at the
same cost.
