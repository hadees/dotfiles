---
paths:
  - "**/bin/executable_publicguard"
  - "**/tests/publicguard.bats"
  - "**/tests/publicguard-hook.bats"
---

# Text bound for a public repository (`publicguard`)

`publicguard check --repo <owner>/<repo> [--kind issue|pr|discussion|comment]`
reads the text on standard input and answers by exit status alone. It is the
`denyguard` arrangement (`denyguard.md`): one test, several doors. The doors
that ship with it are the `gh()` wrapper and a PreToolUse hook for what the
wrapper cannot see; any other caller says so in its own rule file (`git grep -l
publicguard .claude/rules` lists them). Nothing here names an account, an
organisation or a repository; every private name comes from git config at run
time.

| Exit | Meaning |
| --- | --- |
| 0 | pass: the target is not public and not marked prepublic, nothing hit, nothing is registered, or `PUBLICGUARD=0` |
| 2 | usage |
| 66 | refused: a checker or the home rule hit |
| 67 | refused: could not tell |

**The public source registers no checker.** A checker is a value of the
multi-valued git config `publicguard.check`, `<label>:<command line>`, and
only an overlay sets it. It runs as `sh -c` with the text on standard input,
its output thrown away, a 5 second limit (`PUBLICGUARD_TIMEOUT` is the tests'
handle). Exit 0 is clean, 1 a hit, anything else a failure. So no pattern ever
reaches a session: a refusal names the label, or the home rule, and nothing
else, and the matched text is never printed. `publicguard.home` (a bool) adds
the home rule: the current user's `/Users/<user>/` or `/home/<user>/`, or the
value of `$HOME` followed by `/`. The words `$HOME/` and `~/` name nobody and
pass.

**A read of the visibility that fails is a refusal (67), for a private target
too.** The target is read with `gh api repos/<slug> --jq .visibility`, never
cached, with the token of the account the owner's credential pin names
(`$PUBLICGUARD_GH` replaces `gh`). With no checker and no home rule the call is
not made. Offline the post would fail as well, so this refuses only when GitHub
answers the post and not the question, and a second try clears it. A repository
an overlay calls private is not trusted to be private: one made public by
mistake is the case this exists for.

**A repository marked to go public is judged as public.** The git config
`publicguard.<owner>/<repo>.class`, else `publicguard.<owner>.class` (owner and
repository lowercase; the repository key wins), holds `prepublic` or
`private`; any other value is `invalid` and is guarded. An overlay supplies
them, as it supplies the credential pins. One rule decides a post or a push:
guarded when the class says `prepublic` (or `invalid`), or when GitHub says
public; the live word is never written down. `check` still reads the visibility
first, so an unreadable one is 67; a repository that reads private is then
judged anyway when its class is `prepublic`, and the refusal says `<slug> is
marked to go public` where it says `<slug> is public`. `private` passes, even
under an owner default of `prepublic`. The check is inert until an overlay
writes a class key.

`publicguard target (--url <url> | --repo <owner>/<repo>) [--dir <path>]
[--live auto|always|never]` prints the verdict for a slug or a remote URL as
one line of six tab-separated fields (`verdict slug class source scope
visibility`), exit 67 for an unreadable visibility, 2 for usage; it never
tallies. `publicguard count <event>` appends to one tally; `publicguard push`
and `publicguard audit` hand over to `${PUBLICGUARD_LIBEXEC:-$HOME/.local/libexec/publicguard}`
(`push` is a silent exit 0, before python starts, while no `publicguard.deny`
is registered). All four, and the contracts they are built to, are in
`publicguard-git.md`.

**A failing checker is never read as clean.** A checker that exits other than
0 or 1, runs past the limit or is malformed is 67.

**The tally** is one byte an event in
`${XDG_STATE_HOME:-$HOME/.local/state}/publicguard/<event>.count` (directory
0700): `passed`, `private`, `refused`, `broken`, `unknown`, `bypassed`,
`hook-refused`, `hook-unseen`, and the push door's `push-passed`, `push-private`,
`push-refused`, `push-broken`, `push-unknown`, `push-elsewhere`. No text, slug or label is stored, and a tally
that cannot be written changes no verdict. `publicguard status` prints two
lines: the first is the text door's, unchanged (`gh-doctor`'s `public:` line
reads it with `head -n1`); the second counts the registered deny sources and
the push tallies.

`publicguard settings` prints the PreToolUse entry for an overlay to paste into
a profile's `settings.json`; it edits nothing. The entry ends in `|| true`, so a
missing `~/bin/publicguard` lets the call go.

## The hook

`publicguard hook` reads one PreToolUse payload and acts only on a write. It
answers a refusal with the decision object `denyguard` prints
(`hookSpecificOutput`, `permissionDecision` `deny`, the reason) and **always
exits 0**: a status of 2 would block the call. Four shapes are a write:

- `gh api graphql`, only when the command, or a file it names as `query=@file`
  or after `--input`, holds the word `mutation`. A query is never checked,
  whatever fields it carries: the board's and every session's reads carry
  `-f`.
- `gh api <other endpoint>` with `-X` or `--method` naming anything but `GET`;
  or, with no method named, any of `-f`, `-F`, `--field`, `--raw-field`,
  `--input` (`gh api` then sends `POST`).
- `command gh` or a path ending `/gh`, then `issue`, `pr` or `discussion` and
  `create`, `new`, `edit` or `comment`. A plain `gh` of that shape is the
  wrapper's and is not matched.
- a tool named `^mcp__.*github.*__(create|update|add)_`.

**The text** is what would be posted, not the command line: the part after `=`
of each `-f`, `-F`, `--field`, `--raw-field` (a value `@file` is that file),
`--title`/`-t`, `--body`/`-b`, and the content of the file after `--body-file`
or `--input` (relative to the payload's `cwd`; a missing file is skipped; one
over 262,144 bytes is unseen). `$HOME`, `${HOME}`, `$USER`, `${USER}` and a
leading `~/` are replaced first, so `"see $HOME/x"` is the home directory's
path. The command is split with `shlex`; one that cannot be split is checked
whole. A value that still holds `$name`, `${`, `$(` or a backtick, or `@-`/`-`,
is *unseen*: on a public or unknown target that is a refusal telling the
session to pass the text as a file, counted `hook unseen`. A GraphQL variable
in single quotes (`$id`) is read the same way, which is why a mutation goes in
a file.

**The target** of a GraphQL mutation is a `GH_REPO=<owner>/<repo>` assignment
in the command and nothing else, never the cwd: a mutation names its target by
an opaque id, so a session standing in a private checkout would otherwise
pass a write to a public repository. Any other `gh api` takes the first
`repos/<owner>/<repo>` in the endpoint, else `GH_REPO=`, else the cwd's origin
when the endpoint holds `{owner}`. `command gh <noun>` takes `-R`/`--repo`,
else `GH_REPO=`, else the cwd's origin; an MCP tool its `owner` and `repo`. No
target found is unknown and checked as public, with no visibility read; the
refusal says to name it with `GH_REPO=`. The order is `check`'s own: nothing
registered (or `PUBLICGUARD=0`) passes; a target that is not public passes
with nothing read; then unseen; then the home rule and the checkers. A
refusal by a checker or the home rule is counted `hook refused`; a visibility
that cannot be read or a checker that fails keeps `unknown` and `broken`. An
error after a call matched is a refusal, `publicguard could not check this`,
counted `broken`; a payload that is not JSON, or no python3, is silence.

**It fails open on everything but a match.** `sh` looks for `gh` or `github`
in the payload before python starts, so an ordinary Bash call costs a shell
and nothing else. A hook past its 10 second limit does not block the call.

**What it does not see.**

- `echo "gh api -X POST ..."` and any quoted word holding a gh command line is
  matched as if it were run, so an echo of a write with a hit in it is refused.
- a `GH_REPO=` that names the wrong repository; a script file that calls `gh`;
  `curl` to the API; a write a subprocess makes.
- a mutation held in a variable (`-f query="$Q"`): the word `mutation` is not
  in the command, so it reads as a query.

**The tells.** `publicguard status`: `hook refused` rising with sessions
retrying under `GH_REPO=` means a target is read wrongly; `hook unseen` rising
means sessions are posting from variables; `broken` is a hook that could not
decide.

**What it cannot do.** A checker is a pattern list: it cannot see that a
sentence is about money or a home network. That is why ideas are posted in the
owner's private repository first and become public only on the operator's yes,
not because this check passed.

`tests/helpers/publicguard-stub` stands in for `check` in other commands'
tests; one test here holds the real command and the stand-in to the same lines
for 66 and 67, but for the label.
