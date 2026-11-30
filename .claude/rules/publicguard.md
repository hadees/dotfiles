---
paths:
  - "**/bin/executable_publicguard"
  - "**/tests/publicguard.bats"
---

# Text bound for a public repository (`publicguard`)

`publicguard check --repo <owner>/<repo> [--kind issue|pr|discussion|comment]`
reads the text on standard input and answers by exit status alone. It is the
`denyguard` arrangement (`denyguard.md`): one test, several doors. The doors
are the `gh()` wrapper, `discussions`, the board's `add` and, once built, a
PreToolUse hook for what the wrapper cannot see. Nothing here names an
account, an organisation or a repository; every private name comes from git
config at run time.

| Exit | Meaning |
| --- | --- |
| 0 | pass: the target is not public, nothing hit, nothing is registered, or `PUBLICGUARD=0` |
| 2 | usage |
| 66 | refused: a checker or the home rule hit |
| 67 | refused: could not tell |

**The public source registers no checker.** A checker is a value of the
multi-valued git config `publicguard.check`, `<label>:<command line>`, and
only an overlay sets it. It runs as `sh -c` with the text on standard input,
its output thrown away, a 5 second limit (`PUBLICGUARD_TIMEOUT` is the tests'
handle). Exit 0 is clean, 1 a hit, anything else a failure. So no pattern ever
reaches a session: a refusal names the label and nothing else, and the matched
text is never printed. `publicguard.home` (a bool) adds the home rule: the
current user's `/Users/<user>/` or `/home/<user>/`, or `$HOME` followed by `/`.
The words `$HOME/` and `~/` name nobody and pass.

**A read of the visibility that fails is a refusal (67), for a private target
too.** The target is read with `gh api repos/<slug> --jq .visibility`, never
cached, with the token of the account the owner's credential pin names
(`$PUBLICGUARD_GH` replaces `gh`). With no checker and no home rule the call is
not made. Offline the post would fail as well, so this refuses only when GitHub
answers the post and not the question, and a second try clears it. A repository
an overlay calls private is not trusted to be private: one made public by
mistake is the case this exists for.

**A failing checker is never read as clean.** A checker that exits other than
0 or 1, runs past the limit or is malformed is 67.

**The tally** is one byte an event in
`${XDG_STATE_HOME:-$HOME/.local/state}/publicguard/<event>.count` (directory
0700): `passed`, `private`, `refused`, `broken`, `unknown`, `bypassed`,
`hook-refused`, `hook-unseen`. No text, slug or label is stored, and a tally
that cannot be written changes no verdict. `publicguard status` prints one line
of them.

`publicguard settings` prints the PreToolUse entry for an overlay to paste into
a profile's `settings.json`; it edits nothing. `hook` answers exit 2 until it is
built, so until then nothing sees `gh api`, `command gh` or a GitHub MCP tool.

**What it cannot do.** A checker is a pattern list: it cannot see that a
sentence is about money or a home network. That is why ideas are posted in the
owner's private repository first and become public only on the operator's yes,
not because this check passed.

`tests/helpers/publicguard-stub` stands in for `check` in other commands'
tests; one test here holds the real command and the stand-in to the same lines
for 66 and 67, but for the label.
