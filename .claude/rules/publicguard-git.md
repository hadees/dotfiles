---
paths:
  - "**/dot_local/libexec/publicguard/**"
  - "**/tests/fixtures/publicguard-git/**"
  - "**/tests/helpers/publicguard-git-scan-stub"
  - "**/tests/publicguard-git-scan.bats"
  - "**/tests/publicguard-push.bats"
  - "**/tests/publicguard-audit.bats"
  - "**/tests/publicguard-git-e2e.bats"
---

# Git content bound for a public repository (`publicguard push`, `publicguard audit`)

`publicguard.md` judges text posted to GitHub. This is its second kind of
thing: the commits, trees and names a `git push` would publish. The lists of
private strings stay in overlays and are registered the way text checkers are;
the engine and the door are public and hold no name. Nothing in a public file,
test or fixture says which repository has hits or names anything but invented
terms (`octo/dots`, `octo/crawler`, `octo/silent`). The contracts below are
what the pieces were built to and what they do. The overlay's side (register a
deny source, the class keys, the `audit` run, the checklist before a flip) is in
`docs/private-overlays.md`.

| Piece | Deployed as | Source |
| --- | --- | --- |
| the command | `~/bin/publicguard` | `bin/executable_publicguard` |
| the engine (C2) | `~/.local/libexec/publicguard/git-scan` | `dot_local/libexec/publicguard/executable_git-scan` |
| the push door (C7) | `~/.local/libexec/publicguard/push` | `dot_local/libexec/publicguard/executable_push` |
| the audit (C8) | `~/.local/libexec/publicguard/audit.py` | `dot_local/libexec/publicguard/audit.py` |
| the hook that calls the door | `~/.git-hooks/pre-push` | `dot_git-hooks/executable_pre-push`, in its `chain()`, ahead of `hook.pre-push.run` |

The hook looks for the command at `~/bin/publicguard` only, never on `PATH`;
with no `publicguard.deny` registered, `publicguard push` exits 0 before
anything else starts, so a clone of this repository with no overlay is
unaffected.

## C1. Deny source

An overlay registers a file bash can source with the multi-valued git config
`publicguard.deny = <label>:<path>`. The label matches `^[A-Za-z0-9-]+$`; in
the path a leading `~/` and the literal `$HOME` are expanded by the reader. The
engine sources it with `PUBLICGUARD_REPO` exported (the lowercase `owner/repo`
being judged, or empty), then reads:

- `FAMILIES`: the family names that apply to that repository. Empty is an error
  unless `NO_OPINION=1`.
- `<F>_DENY` and `<F>_CANARY` for each family: a PCRE, and a string it must
  match. Both are required.
- `NO_OPINION=1`: the source says nothing about this repository (a fork of
  somebody else's project). Nothing is scanned and the engine says so.
- `IDENTITIES=1`: author and committer emails are checked against
  `IDENTITY_DENY`, proven on `IDENTITY_CANARY` (both then required). The
  engine scans one line a commit, `<sha> <author email> <committer email>`, so a
  pattern that ends in `$` can only hit the committer's address. The fixture's
  does; a real pattern that wants author hits too must not end-anchor.
- `EXCLUDES`: a bash array of pathspecs kept out of the tree, path and
  added-line scans. May be unset.
- `ACCEPTED_COMMITS`: words, exactly 7 hex characters each; commits whose
  added lines are accepted as they stand. Never their messages.
- `ACCEPTED_PATHS`: lines; paths that history touched and that are accepted.

A placeholder is exempted inside the family's own pattern with a lookahead;
there is no separate allow list. `tests/fixtures/publicguard-git/deny.bash` is
the fixture source, every term invented; its home-path canary is joined from
two pieces so the file never holds a whole path.

## C2. The engine

`$HOME/.local/libexec/publicguard/git-scan`, bash, run with the repository as
its working directory:

```
git-scan <deny-file> [<remote> [<url>]]   push: ref lines on standard input
git-scan <deny-file> --worktree           the checkout, untracked files included
git-scan <deny-file> --all                names, trees and whole history of every branch and tag
```

Environment: `PUBLICGUARD_REPO` (C1), `PUBLICGUARD_LABEL` (default `scan`),
`PUBLICGUARD_SCAN_COUNT` (a file path; when set the engine writes the number of
hit lines to it, `0` when clean, the word `skip` under `NO_OPINION=1`). Exit 0
is clean or no opinion, 1 hits, 2 the scan could not be trusted (a canary that
does not fire, a git error, a `/dev/null` standard input in push mode, a
malformed source). Standard error: `publicguard[<label>]: forbidden strings in
<what> (<context>):`, each hit indented two spaces, then on exit 1 a last line
`publicguard[<label>]: refusing: <n> hit lines.`; under `NO_OPINION=1` the one
line `publicguard[<label>]: no opinion on <slug>; not scanned.`. Nothing on
standard output, and no pattern is ever printed. In push mode, a remote that
`git ls-remote` cannot list is not an error: the engine says so on standard
error and checks the whole ancestry of each pushed ref. In `--worktree` mode a
path with a clean filter is left out, because `git grep` reads the raw file, and
what such a path would publish is checked as stored by `--all` and at push.
`tests/helpers/publicguard-git-scan-stub` stands in for it: it logs each call
to `$GIT_SCAN_STUB_LOG` and takes its exit and hit count from the first
matching line of `$GIT_SCAN_STUB_RULES` (`<label> <mode> <slug> <exit>
<hits>`, `*` for anything, mode `push`, `worktree` or `all`, hits may be
`skip`). It prints no `publicguard[<label>]:` line; only the real engine does.

## C3. Class keys

`publicguard.<owner>/<repo>.class`, then `publicguard.<owner>.class`; owner and
repo lowercase; the repository key wins. The values are `prepublic` and
`private`; anything else is `invalid` and is treated as guarded. The overlay
that owns the owner supplies them, as it supplies the credential pins. One
rule decides a push or a post: guarded when the class says `prepublic`, or when
GitHub says the repository is public. *public* is read live and never written
down.

## C4. `publicguard target`

```
publicguard target (--url <url> | --repo <owner>/<repo>) [--dir <path>] [--live auto|always|never]
```

Prints one line of six tab-separated fields whatever the exit, `verdict slug
class source scope visibility`:

- `verdict`: `guard`, `pass`, `unknown`, `elsewhere` or `unread`.
- `slug`: lowercase `owner/repo`, or `-`.
- `class`: `prepublic`, `private`, `invalid` or `none`.
- `source`: `repo`, `owner` or `-`.
- `scope`: the word `git config --show-scope` gives for the class value, or `-`.
- `visibility`: `public`, `private`, `internal`, `?` (read and failed) or `-`
  (not read).

A slug comes from `scheme://[user@]host/owner/repo` only when the host is
`github.com`, or `[user@]host:owner/repo` for any host (ssh aliases); a
trailing `/` and `.git` are dropped; anything that is not exactly two
components is `elsewhere`. With `--dir` the class is read with `git -C <dir>`.
Class `prepublic` or `invalid` is `guard` (the visibility is read only under
`--live always`). Otherwise `--live never` is `unread`, and else the visibility
is read: `public` is `guard`, `private` or `internal` is `pass`, an unreadable
one is `unknown`. Exit 67 for `unknown`, 2 for usage, else 0. It never tallies.
`tests/helpers/publicguard-stub` answers `target` from the file
`$PUBLICGUARD_STUB_TARGETS` (lines in this six-field form, matched on the slug)
and `count` into `$PUBLICGUARD_STUB_LOG`.

## C5. Tally events

`publicguard count <event>` appends one byte to that event's tally, exit 2 for
an event not in its list. The events the push door adds are `push-passed`,
`push-private`, `push-refused`, `push-broken`, `push-unknown` and
`push-elsewhere`.

## C6. Dispatch

`publicguard push <args>` runs
`${PUBLICGUARD_LIBEXEC:-$HOME/.local/libexec/publicguard}/push`, and
`publicguard audit <args>` runs `python3 -I .../audit.py`, each with the
arguments after the verb. For `push` the sh header first runs `git config
--get-all publicguard.deny`; empty output is exit 0 before anything else
starts. A missing libexec file with a list registered is exit 1 with one line.
A libexec program finds the command as `${PUBLICGUARD_BIN:-$HOME/bin/publicguard}`.

## C7. The push door

`push <remote> [<url>]`, ref lines on standard input, POSIX sh.

1. No `publicguard.deny`: exit 0, nothing printed, nothing counted.
2. The URL is `$2`, else `remote.<$1>.pushurl`, else `remote.<$1>.url`, else `$1`.
3. Run `target --url <url>`. Exit 67: count `push-unknown`, print
   `publicguard: push refused. <slug>'s visibility could not be read, so it
   cannot be told from a public repository. Try again.`, exit 1; there is no
   lenient branch. Any other failure: count `push-broken`, print `publicguard:
   push refused. publicguard could not classify the target.`, exit 1.
   `elsewhere`: count `push-elsewhere`, exit 0. `pass`: count `push-private`,
   exit 0.
4. `guard`: standard input is copied to a file once, and each source's engine
   is run on it with `PUBLICGUARD_REPO` and `PUBLICGUARD_LABEL` set. A value
   that is malformed, a file that cannot be read, or an engine that is not
   executable counts as exit 2 for that source.
5. All 0: count `push-passed`, exit 0, silent but for an engine's own no-opinion
   line. Any 1: count `push-refused`, print `publicguard: push refused. <slug>
   is <public|marked prepublic> and <labels> found text kept private (listed
   above).`, and, when the visibility is not `public` and the source is
   `owner`, a second line `publicguard: a repository that will never be public
   is pinned in the overlay that owns <owner>: [publicguard "<slug>"] class =
   private`; exit 1. Otherwise (a 2 and no 1): count `push-broken`, print
   `publicguard: push refused. <label> could not scan <slug>.`, exit 1.

`PUBLICGUARD=0` is not read. The URL is never printed, only the slug.

## C8. `publicguard audit`

```
publicguard audit [--owner <owner>]... [--verbose] [--tsv] [<root>...]
```

Roots: the arguments, else `git config --get-all routes.root`, else
`$HOME/code`; two levels deep, stopping at the first repository, skipping
dot-directories and `node_modules`. A clone is *managed* when `target --url
<origin> --dir <clone> --live never` gives a class other than `none`, and, with
`--owner`, its owner is listed. Nothing is run or read inside an unmanaged clone
beyond its origin URL. One `--tsv` row per managed clone, six fields:

- `project`: the path below its root.
- `class`: `prepublic`, `private` or `invalid`; `*` appended for a repository
  pin; `!` appended when the scope is not `global`.
- `github`: `public`, `private`, `internal`, `?`.
- `gate`: `on`, or `off:hookspath` (the clone's `core.hooksPath` is not
  `${PUBLICGUARD_HOOKS:-$HOME/.git-hooks}`), `off:no-hook` (no executable
  `pre-push` there), `off:no-door` (that file does not hold the word
  `publicguard`), `off:no-publicguard` (`$PUBLICGUARD_BIN` not executable).
- `tree`: `clean`, a hit count, `skip` (every source has no opinion), `broken`,
  or `-` when not guarded.
- `verdict`: `ok`, or `FAIL:` and a comma list of `tree`, `gate`,
  `private-but-public`, `unknown-visibility`, `broken`, `invalid-class`,
  `local-pin` (class `private` from a scope that is not `global`).

Guarded means `target --live always` says `guard`; the tree is the engine's
`--worktree` mode under every registered source, counts summed from
`PUBLICGUARD_SCAN_COUNT` (two sources with one hit line each give `2`). It reads
no history. `--tsv` prints the rows and nothing else. Without it the same
columns are padded under a header, then one footer line on standard error,
`publicguard audit: <n> managed, <n> unmanaged, <n> without an origin; sources:
<labels>`. `--verbose` also prints
the engine's hit lines per failing clone. Exit 0 with no `FAIL`, 1 otherwise, 2
for usage. No source registered: one line, exit 0.

## Tests

`tests/publicguard-git-scan.bats` (the engine), `tests/publicguard-push.bats`
(the door, against the stand-ins), `tests/publicguard-audit.bats` (the audit,
against the stand-ins) and `tests/publicguard-git-e2e.bats`: the real hooks,
command and libexec files copied into a sandbox home the way chezmoi deploys
them, a real `git push` to `git@github.com:octo/dots.git` served from a local bare
repository by a fake `GIT_SSH_COMMAND` (a remote addressed by a path is
`elsewhere` to the door, so every pass would be for the wrong reason), and a
fake `gh` that is the only stand-in. It asserts the engine's own
`publicguard[<label>]:` lines, which no stand-in prints.
