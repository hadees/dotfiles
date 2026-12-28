# Private overlays: keeping identity out of a public dotfiles repo

This repo is public and **identity-free**: it holds every mechanism —
wrappers, templates, tests — and none of the facts about who uses it. Every
name, email, account, org, side-company, private repo, hostname, and secret
lives in a **private overlay**: a second (third, …) chezmoi source, in a
private repo, applied on top of the public one. This document is the manual
for those overlays — how one is built, how a machine loads it, and where each
kind of private thing goes — so the public repo can explain the system
without containing any of it.

The rule of thumb: **if a string would tell a stranger something about you,
it belongs in an overlay.** The public repo may only ever contain
placeholders (`<personal-account>`, `<work-org>`, `<side-company>`) and
fixture names in tests (`octo-personal`, `personal-profile`, …).

## How overlays work

chezmoi allows one source directory per *config file*. An overlay is simply
another config file in `~/.config/chezmoi/`, pointing at its own source clone,
with its own state database:

```
~/.config/chezmoi/chezmoi.toml   → ~/code/dotfiles           (public, this repo)
~/.config/chezmoi/private.toml   → ~/code/dotfiles-private   (personal overlay)
~/.config/chezmoi/<work>.toml    → ~/code/dotfiles-<work>    (work overlay, if this machine does work)
```

The `dotfiles` function in `.functions` applies the public source, then
**every** overlay config whose source clone exists, in name order, then
touches `~/.finicky.ts` so Finicky picks up changed rule fragments:

```sh
chezmoi apply                                          # public
chezmoi --config ~/.config/chezmoi/private.toml apply  # each overlay, in turn
```

Which overlays a machine carries *defines* what it is: personal box →
personal overlay; work box → personal + work; `ephemeral` box → none (it is
shell config only, no identity, no 1Password). Consequently **nothing in the
public source may depend on an overlay existing** — every template, test,
and script must work with none present. A public-only clone having no git
`user.email`, no `~/.extra`, no Claude settings is correct, not broken.

Ownership follows content: the personal overlay is owned by the personal
GitHub account and names only personal things; a work overlay is owned by the
work account and names only work things. Neither names the other's accounts,
so a machine used for one never learns about the other.

## Building an overlay

An overlay repo is a normal chezmoi source. Minimum layout:

```
.chezmoi.toml.tmpl      # writes the overlay's config file (below)
.chezmoiignore          # README, tests, anything repo-level
README.md               # what lives here and the one-time init (below)
tests/                  # bats; see "Guarding against leaks"
dot_gitconfig.local.tmpl            # or dot_gitconfig.work.tmpl for a work overlay
private_dot_extra.tmpl              # personal overlay only: secrets → ~/.extra (0600)
dot_config/finicky/personal.ts      # or work.ts: link-routing rules
…
```

`.chezmoi.toml.tmpl` — the two settings that matter are `sourceDir` and an
**explicit `persistentState`**: all configs share `~/.config/chezmoi/`, and
without their own state file they would share one database and corrupt each
other's `run_onchange_` hashes. Keep the prompt named `machineClass` so it
can be answered non-interactively the same way as the public repo's:

```
{{- $machineClass := promptStringOnce . "machineClass" "machineClass" -}}
sourceDir = "~/code/dotfiles-<name>"
persistentState = "~/.config/chezmoi/<name>-state.boltdb"

[data]
    machineClass = {{ $machineClass | quote }}
```

`.chezmoiignore` in the overlay should mirror the public one for repo-level
files (`README.md`, `tests`), and skip identity files on `ephemeral`.

## Loading an overlay on a new machine

After the public repo is initialised (`chezmoi init --apply <account>` or
`chezmoi init --source ~/code/dotfiles --apply`):

```sh
git clone <ssh-alias>:<owner>/dotfiles-<name>.git ~/code/dotfiles-<name>

# One-time: write ~/.config/chezmoi/<name>.toml, reusing the public answer
chezmoi init --config ~/.config/chezmoi/<name>.toml \
             --source ~/code/dotfiles-<name> \
             --promptString machineClass="$(chezmoi execute-template '{{ .machineClass }}')"

dotfiles      # public, then every overlay present
doctor        # git / gh / claude / wrangler: what each resolves to right here
```

Then the **per-machine logins** the overlays' mappings refer to. Overlays
carry *names*; credentials are minted once per machine and live outside any
repo (Keychain / the tool's own config dir):

| Tool | Once per account, per machine | Where the credential lives |
| --- | --- | --- |
| gh | `gh auth login` (as each account) | gh's keyring |
| Claude Code | `claude auth login` under each profile dir (`claude-as <name> auth login`) | macOS Keychain, keyed on the config dir — cannot be copied between profiles |
| wrangler | `wrangler auth create <profile>` (browser OAuth as that Cloudflare account) | `~/Library/Preferences/.wrangler/config/<profile>.toml` (macOS) / `~/.config/.wrangler/config/` |
| Codex | `mkdir -p <home> && CODEX_HOME=<home> command codex login` (as each account) | that Codex home (`auth.json`) |
| agy | sign in once; there is one sign-in per macOS user, not one per account | agy's own store |
| Agent panes' mail | after `postbox install`: `postbox-agent connect codex --home <home>` (then trust the hooks with `/hooks` in that home), `postbox-agent connect agy`, `postbox-agent connect hermes --profile <name>` (it prints the `mcp_servers` lines to add) | no credential: hooks and MCP entries in each tool's own config |
| tailnet | `tailnet install <name> && tailnet up <name>` (browser login as that Tailscale account) | `~/.local/state/tailnet/<name>/` — the daemon's node key and its proxy port |
| tailnet mount | nothing of its own — ssh keys stay in 1Password's agent; optional one-time `/etc/synthetic.conf` entry for a fixed absolute path | overlay supplies `tailnet-mount.<name>.*`; rclone comes from the package lists |
| git signing | nothing — an on-disk signing key on a mac that has one (see "An on-disk signing key (mac)"), else 1Password's SSH agent holds the key | the key file, else 1Password |
| `~/.extra` secrets | `op signin` once; chezmoi reads them at apply | 1Password; the file is regenerated (0600) |

## What goes where

Each private fact has exactly one home — and almost all of them are **git
config keys**. That is deliberate: git is on every machine and in every repo
already; its config is layered (the public `.gitconfig` `include`s the
overlay files, `includeIf` narrows by remote), machine-local, and readable
from anything with `git config --get`. The wrappers key off the one fact
every project already carries — its origin remote — so nothing needs a
second config format, a per-project dotfile, or a daemon. Public files read
these keys at run time, so adding an org/account/repo is an overlay edit and
never a public one.

### Git identity — `~/.gitconfig.local` (personal) / `~/.gitconfig.work` (work)

`user.name`, `user.email`, and `includeIf` routing by SSH remote alias, plus
signing (`commit.gpgsign`, `gpg.format = ssh`, `gpg.ssh.program`,
`user.signingkey`) — see `.claude/rules/git-identity.md`. The public `.gitconfig`
ends by including both files; git silently skips whichever is absent.

Routing alone is advice: a repo cloned with a URL shape the `includeIf`
misses commits under whatever identity is the default. The **pre-commit
identity gate** (`~/.git-hooks/pre-commit`, selected by `core.hooksPath` in
the public `.gitconfig`) makes it a rule: it resolves the origin's owner to
an account through the credential pins below and refuses the commit unless
author *and* committer email are among the account's declared emails:

```gitconfig
[identity "<account>"]
	email  = <address the account commits as>   # repeatable
	sshkey = ~/.ssh/<that account's key>.pub     # what git-ssh-pinned hands ssh
```

Declare one block per pinned account in the overlay that owns it (personal
commits: the GitHub noreply address only). `sshkey` is the public half of
the key GitHub knows for that account (the private half stays in the
agent): `~/bin/git-ssh-pinned` — installed as git's ssh by the block below —
runs `ssh -o IdentitiesOnly=yes -i <sshkey>` for any plain `git@github.com:`
remote whose owner is pinned to the account, so the key no longer has to be
chosen by a host alias in the URL. A repo that commits as an identity other
than its owner's — a side company hosted under the personal account — is
pinned by slug, which outranks the account's emails and key (the same shape
as wrangler's per-repo pin); `sshkey` here is also how a deploy key is used:

```gitconfig
[identity "<owner>/<repo>"]
	email  = <that project's own address>
	sshkey = ~/.ssh/<that project's own key>.pub   # optional
```

```gitconfig
[core]
	sshCommand = $HOME/bin/git-ssh-pinned   # macOS/Linux; WSL keeps ssh.exe
[ssh]
	variant = ssh                          # skip git's -G probe of the helper
```

Both overlays may carry that `core`/`ssh` block, the way both carry the
credential helper block: the values are identical, so whichever file git
reads last changes nothing. An account with no `sshkey`, an unpinned owner,
an alias host, or a non-GitHub host leaves ssh's arguments untouched.

Unpinned owner, no origin, or no declared email → no opinion (a warning
for the last case). Bypass one
commit with `GIT_IDENTITY_CHECK=0`. `git-doctor` prints the gate's verdict
for the cwd. Every hook name in `~/.git-hooks` chains to the repo's own
`.git/hooks/<name>`, so repo-local hooks keep working; a repo that sets its
own `core.hooksPath` (husky) is untouched. Each hook also runs any
`hook.<name>.run` commands from git config first (repeatable, usually
per-repo `.git/config`), each with the hook's own arguments and stdin — for
pre-push, the list of refs being pushed — the way to attach a machine-local
check to a repo without tracking it, see below.

#### An on-disk signing key (mac)

A mac that should commit with no app, agent or unlock in the path signs with a
key file instead of 1Password. Per account, once, on that mac:

```bash
K=~/.ssh/id_github_<account>_signing
[ -e "$K" ] || [ -e "$K.pub" ] || /usr/bin/ssh-keygen -q -t ed25519 -N '' -C 'commit signing <YYYY-MM>' -f "$K"
```

The guard refuses to touch a key that exists: a second key under the same
name would orphan the one GitHub already knows. The order matters:

1. create the key (above);
2. register `$K.pub` on the account as a **Signing Key** (Settings > SSH and
   GPG keys > New SSH key > Key type), never as an Authentication Key, so a
   copied key can sign and nothing else;
3. confirm: `gh api users/<account>/ssh_signing_keys --jq '.[].key'` holds the
   blob and `gh api users/<account>/keys --jq '.[].key'` does not;
4. add the key as one more line in the overlay's signers fragment,
   `<principal> namespaces="git" ssh-ed25519 <blob>`;
5. `dotfiles`.

Do not run `dotfiles` between creating the key and registering it as a Signing
Key: the template switches to the key as soon as the file exists, so commits
would be signed by an unregistered key and show Unverified.
The key title is world-readable (GitHub lists an account's signing keys to
anyone), so it names no machine.

The overlay's gitconfig template picks the signer at apply time with
chezmoi's `stat`: when the key file exists on a mac, `user.signingkey` is the
private path and `gpg.ssh.program` is `/usr/bin/ssh-keygen`; otherwise
`user.signingkey` is the `.pub` selector and the program is `op-ssh-sign`.
Each identity file sets the program itself in both branches, because git's
last include wins. `git-doctor`'s `key:` line says which one the cwd signs
with.

Rollback: move the key file aside and run `dotfiles`; the template falls back
to 1Password. Retirement: delete the key on the account, add `valid-before` to
its fragment line (do not delete the line), remove the two files, run
`dotfiles`. GitHub keeps commits it already verified as verified. Options in
`allowed_signers` are joined by a comma, never a space: with a space
`ssh-keygen` rejects the whole line and every commit that key signed then fails
`git verify-commit`. The full line:

```
<principal> namespaces="git",valid-before="YYYYMMDD" ssh-ed25519 <blob>
```

### GitHub account per owner — the credential pins (load-bearing)

```gitconfig
[credential "https://github.com/<owner>"]
	username = <account>
```

One block per GitHub owner (your account, each org, each side-company
owner). These pins are the **single source of truth for owner → account**:
`gh()`, `claude()`, `wrangler()`, `bin/git-credential-gh-user` (https), and
`bin/git-ssh-pinned` (ssh) all read them at run time, which is how those
public files name no accounts. Personal
owners go in the personal overlay, work orgs in the work overlay.

An overlay may opt an owner it pins in to the `gh` issue stamp guard (a
session's `gh issue create` must end with the two lines the board's `add`
writes), may name the private repository that takes what cannot go on that
owner's public repositories, and may opt the owner in to `discussions` (the
command that writes Discussions), in the same section, outside any
machine-class guard, with the owner in lower case as in the pin:

```gitconfig
[gh "<owner>"]
	issue-stamp = true
	private-issues = <owner>/<repo>
	discussions = true
```

Unset, the wrapper refuses nothing and checks nothing, so a public-only clone
is unchanged. `discussions` unset writes nothing: every writing verb exits 6
and says that owner has not opted in, while `list`, `show` and `setup` still
read. The tally is in `~/.local/state/gh-issue-stamp/`; `gh-doctor`'s
`issues:` and `private:` lines show the state.

`discussions` and `private-issues` may also be set for one repository, in a
`[gh "<owner>/<repo>"]` section (owner and repository in lower case). A
repository's own key beats its owner's, `discussions = false` included, and
that is how one repository of an owner opts in alone, or stays out while its
owner is in. Only `discussions` and the Ideas pane (`claude-peer`) read the
per-repository keys; `gh()`'s private check, `gh-doctor`'s `private:` line and
publicguard's refusal hint keep reading `gh.<owner>.private-issues`:

```gitconfig
[gh "<owner>/<repo>"]
	discussions = true
	private-issues = <owner>/<repo>
```

#### GitHub over https on a mac

A mac can send GitHub fetch and push over https with the token `gh` already
keeps in the login keychain, so neither waits on 1Password. In the overlay's
gitconfig template, mac class only, for the overlay's own account:

```gitconfig
[url "https://<account>@github.com/"]
	insteadOf = git@github-<account>:
[url "https://github.com/"]
	insteadOf = git@github.com:
	insteadOf = ssh://git@github.com/
```

The account in the first URL is the username git hands
`git-credential-gh-user`, so an alias remote keeps its account even when its
owner has no pin. The second block is the same text in every overlay; a
repeated value is harmless. The clone's configured remote does not change.

Precondition: `gh auth login` for that account on that machine; `gh-doctor`'s
`token:` line shows whether it is there. Check: `git-doctor`'s `https:` line
for the cwd (or `git remote get-url origin` printing an https URL). Remotes
written with the `gh:` shorthand stay on ssh, and `github:` fetches over
`git://` (no longer served) and pushes over ssh: git rewrites a URL once, so
use full URLs.
Rollback: remove the `url` sections from the overlay and run `dotfiles`; git
goes back to ssh through the 1Password agent.

### Claude Code profile per account

```gitconfig
[claude "profile"]
	<account> = ~/.claude-<name>     # or ~/.claude for the default dir
	<alias>   = ~/.claude-<name>     # friendly name for claude-as / CLAUDE_PROFILE
	default   = ~/.claude-<name>     # optional: used when no pin matches the cwd

# Which browser profile that login's links (the OAuth login page, session and
# artifact links) open in: an open-as alias, i.e. a `browser.tag.<alias>` pin
# the Finicky fragment decodes. Keyed by the config directory, spelled as
# above. Unpinned, Claude Code opens links in the system default browser.
[claude "~/.claude-<name>"]
	browser = <alias>
	# Optional: never route this profile through claude-codex, so no GPT
	# agent can run in it (a caller's own external base URL or provider
	# still outranks it; docs/claude-proxy.md).
	proxy = false

# Optional, per repo: a project whose own logins live in a Chrome profile of
# their own, whichever Claude profile runs it. Outranks the profile's pin.
# (A repo serving several sites gets none — its sessions pick per task with
# `chrome-pairing for https://<site>/`.)
[claude "<owner>/<repo>"]
	browser = <alias>
```

### Codex home per account, and the agy gate

```gitconfig
[codex "home"]
	<account> = ~/.codex-<name>      # this account's CODEX_HOME: its login, sessions and config

[agy]
	account = <account>              # the account whose repositories get the agy pane
```

Both can be overridden for one checkout, with `git config` in that repository:

```gitconfig
[codex]
	home = ~/.codex-<name>           # beats codex.home.<account>
[agy]
	peer = true                      # beats agy.account: `true` opens the pane, anything else closes it
```

Where a home applies, `codex` runs with `CODEX_HOME` set to it. It refuses when
that directory does not exist, and, in a repository with its own `codex.home`,
when `CODEX_HOME` already names another one; `command codex` bypasses both.
With neither key, `codex` runs as installed. The Codex pane exists only where
the mapped home is a directory.

agy has one sign-in per macOS user, so these keys pick no account: they only
decide where the agy pane exists. With `agy.account` unset, only a repository
with `agy.peer = true` gets it.

Both panes are part of the Claude Peers definitions, so they need
`claude-peer install` (with iTerm2 quit). `codex-doctor` and `agy-doctor` show
what the cwd resolves to; details are in `.claude/rules/codex.md` and `agy.md`.

### Agent panes' mail — `postbox.agent.*`

The Hermes, agy and Codex panes have their own postbox names. These keys are
optional; each is read from git config in the pane's repository, so a global or
overlay value applies everywhere and a repository's own stays there.

| Key | Unset means | Effect |
| --- | --- | --- |
| `postbox.agent.wake` | wake | `false`: an idle pane is not woken and gets no desktop notice; it still learns of mail at its next turn |
| `postbox.agent.wake-max` | 6 | wakes per pane in an hour; `0` is no cap |
| `postbox.agent.wake-max-day` | 24 | wakes per pane in a day; `0` is no cap |
| `postbox.agent.hermes-inject` | inject | `false`: an idle Hermes pane gets a desktop notice, nothing is injected into it |
| `postbox.agent.exposed-ok` | not ok | `true`: a pane is told to read mail and woken even while `postbox exposure` reads `open` |

Set `exposed-ok` only where you accept that whatever can reach postbox's port
can write to the agent under any name. Details are in
`.claude/rules/postbox-agent.md`.

### Workspace: terminal tabs to reopen (macOS)

`~/bin/worktabs` opens one iTerm2 window per group with a tab per entry, each
in its directory running its command. Paths and group names are private, so the
whole list lives here:

```gitconfig
[workspace "<name>"]               # <name>: letters, digits, - and _
	dir      = ~/code/<project>      # required; the tab's working directory
	command  = <command line>        # optional; run after cd. Omit for a shell
	window   = <group>               # optional; default: <name>, its own window
	title    = <tab title>           # optional (default: <name>); iTerm2
	                                 # relabels tabs itself, so it is a hint
	disabled = true                  # optional; keep the entry, skip it
```

A worked example — two projects sharing a window, one side project in its own,
and one tab that is not running an agent at all:

```gitconfig
[workspace "atlas"]
	dir = ~/code/atlas
	command = claude
	window = day-job
[workspace "beacon"]
	dir = ~/code/beacon
	command = claude --continue
	window = day-job                 # same window as atlas
[workspace "sideline"]
	dir = ~/code/sideline
	command = claude
	window = sideline-co             # a window of its own
[workspace "logs"]
	dir = /var/log
	command = tail -f system.log
	window = sideline-co             # shares sideline's window
[workspace "notes"]
	dir = ~/notes                    # no command: just a shell in a directory
```

`window` is the whole grouping story — there is no derivation and nothing is
inferred from a repo's remote. Group by whatever you actually think in
(employer, client, side project, "things I am debugging today"); entries with
no `window` get a window to themselves. Because the command is typed into a
**login shell**, `claude` there is the wrapper from `~/.functions`, so it still
picks the right `CLAUDE_CONFIG_DIR` for that directory — which matters, since
session history is partitioned per config dir and the wrong one silently
resumes nothing.

Once per machine, after `dotfiles`:

```sh
worktabs install          # the iTerm2 dynamic profile
worktabs status           # profile, entries, which tabs are open
worktabs start day-job    # open one group, any time
worktabs new <entry> feat/a feat/b fix/c   # three more Claude tabs, each on its own worktree
claude-peer install      # the "Claude Peers" iTerm2 workgroup; quit iTerm2 first
```

Nothing opens at iTerm2 launch: a set is opened when you ask for it, with
`worktabs start` or the Alfred workflow. (An older version installed an
AutoLaunch script that reopened everything at every launch; `worktabs
install` removes one it finds.) `worktabs plan` shows the whole decision
table without touching iTerm2, and `worktabs-doctor` (also run by `doctor`)
reports it next to the profile's state.

For a launcher you can reach from the keyboard, `worktabs alfred-install`
hands the Alfred workflow in `alfred/worktabs/` to Alfred; its keyword `ws`
lists the groups with their open/total counts and opens the one you pick. The
workflow contains no names — it calls `worktabs`, which reads this config.

### Working sets: several repos, one session

`~/bin/workset` opens one Claude Code session over N repos at once — a
worktree per member, one branch, the session launched in the primary's
worktree with `--add-dir` for the rest (see `.claude/rules/workset.md`). Set
names and member paths are private the same way `[workspace]` entries are,
so the whole list lives here too:

```gitconfig
[workset "<name>"]                 # <name>: letters, digits, - and _
	member   = ~/code/<repo>         # repeatable, ordered; the first entry
	                                 # that survives real-path dedupe is the
	                                 # PRIMARY
	profile  = <account|alias|dir>   # optional; what CLAUDE_PROFILE accepts.
	                                 # Absent: every member must resolve to
	                                 # the same Claude profile
	note     = <one line>            # repeatable; landing order, the
	                                 # contract artefact that must stay
	                                 # green, PR-vs-push per member
	disabled = true                 # optional; keep the entry, skip it
```

**A set whose members two overlays each own is declared by both, under the
same name.** Neither overlay names the other's clone or its own overlay;
git composes a multi-valued key (`member`, `note`) across every included
file in the order the files are included, and `workset` dedupes by real
path. A worked example: a set spanning a public repo, a personal overlay of
it, and a work overlay of it — three clones, two Claude accounts, one
codebase.

Personal overlay:

```gitconfig
[workset "atlas"]
	member  = ~/code/atlas
	member  = ~/code/atlas-private
	profile = personal
	note    = public repo: branch + PR, wait for review. Overlay: commit,
	          merge to main, push — never leave it unpushed.
```

Work overlay:

```gitconfig
[workset "atlas"]
	member = ~/code/atlas
	member = ~/code/atlas-work
```

On the personal machine, `workset profile atlas` resolves to the personal
Claude profile (the explicit `profile` line) and opens all three worktrees;
a work-only box sees only its own two `member` lines and needs no `profile`
line if both resolve to the same account. Neither file's `member`/`note`
lines mention the other overlay's clone.

Once per machine, after `dotfiles`, paste `workset settings`'s output into
each profile's `settings.json` source (see "Bash deny guard wiring" below
for the same pattern) — a `SessionStart` brief and a `PreToolUse` guard
against writing a member's live checkout, both `[ -x ] && … || true`
fail-open conveniences, unrelated to the fail-closed `denyguard` wiring.
`workset list` then shows every configured set, `workset-doctor` (also run
by `doctor`) reports each set's resolved profile or refusal, and the
`routes` `SET` column shows which sets a given repo belongs to.

### Wrangler (Cloudflare) profile per account — and per repo

```gitconfig
[wrangler "profile"]
	<account> = <profile>            # e.g. the personal account → a profile named after it
	<alias>   = <profile>            # friendly name for wrangler-as / WRANGLER_PROFILE

[wrangler "<owner>/<repo>"]        # a repo that deploys somewhere other than
	profile = <other-profile>        # its owner's usual account (a side company)
```

Naming advice: **make every account a named profile**, including the one you
log in to most — map nothing to `default`. `default` is whatever
`wrangler login` last stored, so mapping to it means "no binding, hope the
global login is right"; a named profile gets a per-repo binding that
`npx wrangler` and package.json scripts honour too. Profile names are
labels: pick short ones (an account handle, a company nickname); they never
appear in the public repo, only in the overlay's gitconfig and in wrangler's
local config dir.

### Tailnet (Tailscale network) per account — and per repo

```gitconfig
[tailnet "profile"]
	<account> = <name>               # a tailnet installed with `tailnet install <name>`
	<alias>   = <name>               # friendly name for tailnet-as / TAILNET

[tailnet "<owner>/<repo>"]         # a repo whose hosts live on another tailnet
	profile = <other-name>           # than its owner's usual one
```

Names are labels for `~/bin/tailnet`'s per-tailnet daemons ("personal",
"work", a company nickname); the port and node key are machine-local state,
not overlay content. The mapping is only a *preference* — the wrappers still
try every installed tailnet for a host — so an unmapped account merely loses
the tie-break when two tailnets share a node name.

`tailnet exposure` (and `postbox exposure`, which asks it) counts a running
daemon that is not shields-up as reachable from its tailnet, because the script
cannot see the tailnet's policy. After measuring from another node of that
tailnet that the policy blocks the port, assert it by hand on that machine:

```bash
git config --file ~/.config/git/config tailnet-daemon.<name>.incoming policy
# or policy:<port>[,<port>...], naming the ports the policy leaves open
```

This is never set by a template, an overlay's included: it is one machine's
measurement, and it goes stale when the policy changes. It is read from that
file only (`$XDG_CONFIG_HOME/git/config` when the variable is set), so
`--global` and a repository's config do not count. Details are in
`.claude/rules/tailnet.md`.

### Tailnet mounts — a remote directory as a local path

```gitconfig
[tailnet-mount "<name>"]
	tailnet     = <tailnet-name>       # a tailnet installed with `tailnet install`
	host        = <node-hostname>      # the serving node (short MagicDNS name)
	path        = /remote/dir          # absolute path on that node
	user        = <ssh-user>           # optional; omitted -> ssh config decides
	mountpoint  = /some/where          # optional; default ~/.local/state/tailnet/mnt/<name>
	rclone-args = --vfs-cache-max-size 5G   # optional, space-separated, appended
```

`tailnet mount <name>` mounts that directory on demand (`umount` / `mounts`
are its siblings): rclone speaks sftp to the node through the tailnet — an
external `ssh -o ProxyCommand=tailnet nc …`, so the machine's ssh config,
known_hosts, and 1Password SSH agent all apply and no credential of its own
exists — and serves the result to the kernel as loopback NFS on macOS (no
kext, no root) or a FUSE mount on Linux. The default mountpoint sits inside
the chmod-700 state tree deliberately: the mount is not exposed outside the
tailnet dirs.

For a tool that hardcodes an absolute path (say `/data`), keep the default
mountpoint and add a one-time synthetic symlink — the only sudo in this
whole scheme, and it is run by hand, never by the repo:

```
printf 'data\tUsers/<user>/.local/state/tailnet/mnt/<name>\n' | sudo tee -a /etc/synthetic.conf
```

Caveats: the separator must be a literal TAB; the target is relative to `/`
(no leading slash); the entry name may not contain `/`. It takes effect at
the next boot (`sudo /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t`
sometimes works without one, varying by macOS release). The symlink dangles
harmlessly while nothing is mounted.

### Tailnet known LANs — which networks are the subnet's own

```gitconfig
[tailnet-lan "<label>"]
	gateway = <mac>     # that LAN's default gateway; repeat the line for a second router
```

A tailnet's subnet router advertises a LAN's prefix, and `~/bin/tailnet`
routes an address in it through that tailnet. On the LAN itself that detour is
unwanted, and on a *different* network that happens to reuse the prefix the
kernel would send the address to a stranger's device. The one signal that tells
them apart is the default gateway's MAC address, so each known LAN lists it.
The config holds no address range and no tailnet name: the prefix comes from
what the daemons advertise. The overlay whose tailnet advertises the LAN owns
its entry (the personal overlay for the home LAN, a work overlay for a
work LAN); the keys are inert until the public change is deployed.

Read the MAC with `tailnet lan` while on that LAN: it prints the gateway, its
MAC and, when unlisted, the exact line to add. From another host on that LAN,
`arp -an` or `ip neigh` shows the same address for the gateway. A LAN reached
by both Ethernet and Wi-Fi may present two MACs; list both, the key repeats.
A network that is not listed still works, through its subnet router, but
only while that router is up; listing the LAN is what keeps its own addresses
reachable when it is down. A replaced router has a new MAC and needs a new line;
`tailnet route --explain <ip>` says why an address went through the tailnet,
and `tailnet-doctor` shows a `lan:` block (with a count of such routes) once
any key exists.

### Remote MCP servers — a bearer-token server per profile

```gitconfig
[remote-mcp "<server>"]
	url     = https://<host>/mcp           # the server's MCP endpoint
	token   = ~/.claude-<name> <1Password secret reference>   # repeatable
	tailnet = <tailnet-name>               # optional; a tailnet installed with `tailnet install`
	health  = /<path>                      # optional; `remote-mcp check` relays it verbatim
```

`<server>` is the name sessions call it by (`mcp__<server>__*`), so pick the
role it plays rather than the project that implements it. Each overlay pins
only its own profiles: the section composes across overlays, and a profile
with no `token` line is simply not connected. The reference is passed to
`op read` untouched — see the onepassword skill for its form. Then, once per
machine, `remote-mcp connect`; `remote-mcp status` shows every profile's
state and `remote-mcp check <server>` asks the server for real.

### Composed files — `~/.ssh/config` and `~/.config/git/allowed_signers`

Both mix identities *inside one file*, so neither can live whole anywhere:
chezmoi allows one source per target, and no repo here may name both
identities. Each overlay contributes a fragment instead.

```
~/.ssh/config                             public   Include ~/.ssh/config.d/*.conf
~/.ssh/config.d/10-personal.conf          personal  mac only
~/.ssh/config.d/20-work.conf              work      mac only

~/.config/git/allowed_signers             GENERATED by ~/bin/git-allowed-signers
~/.config/git/allowed_signers.d/10-personal   personal  every class
~/.config/git/allowed_signers.d/20-work       work      every class
```

To add a signer or an ssh route, add a **line to your overlay's fragment** —
never to the composed file, which is overwritten. Then `dotfiles`, which
composes after every overlay has applied.

ssh needs no generator: `Include` is native, and an unmatched glob is not an
error, so a missing overlay is silently a missing fragment. Git has no
include for `allowedSignersFile` — it names exactly one path — so that one is
concatenated by `bin/git-allowed-signers` (`--print` to inspect, `--check` to
fail when stale).

**Ordering is inverted between the two languages.** `ssh_config(5)`: *"for
each parameter, the first obtained value will be used"* — earlier wins, and
the `Include` must precede `Host *`. Git: the last include wins, which is why
`.gitconfig` reads `~/.gitconfig.local` then `~/.gitconfig.work`. The `10-` /
`20-` prefixes make the ssh precedence explicit: **personal outranks work**
on any host both describe, which is the reverse of what the same order means
in `.gitconfig`. Nothing overlaps today, and the public repo's
`tests/ssh-config.bats` renames a fixture fragment to prove the prefix — not
luck — is what decides.

The ssh fragments are macOS-only (each overlay's `.chezmoiignore`): every
block in them describes how *the laptop* reaches a host. A Linux box resolves
its key through `git-ssh-pinned` and the credential pins instead, against an
agent forwarded from the laptop — so it needs no alias, and "forward my agent
to hex" means nothing when you are already on hex. The signers fragments
deploy everywhere, because verifying a signature is not machine-shaped.

### Composed file: iTerm2's preferences

iTerm2 rewrites its preferences file at every quit, so this one is composed by
*merge*, not by include or concatenation: `bin/iterm2-prefs` merges per-owner
fragments into a machine-local store with a three-way rule against a record of
the last compose (`.claude/rules/iterm2-prefs.md` has the mechanism).

```
~/.config/iterm2/prefs.d/10-base.plist       public    theme, fonts, keys, the Default profile, tool-required settings
~/.config/iterm2/prefs.d/20-personal.plist   personal  only its own keys (optional)
~/.config/iterm2/prefs.d/30-work.plist       work      only its own keys (optional)
~/.local/state/iterm2/prefs/com.googlecode.iterm2.plist
                                             COMPOSED, machine-local; iTerm2's custom folder
~/.local/state/iterm2/prefs-sourced.plist    the composer's record of the last compose
```

The switch-over has not happened yet: until `iterm2-prefs install` is run with
iTerm2 quit (`iterm2-relaunch prefs-install` quits it, runs `install`, reopens
it and resumes the Claude tabs), iTerm2 still loads the tracked plist in the
public clone, and `dotfiles` composes nothing.

The base's Default profile keeps the Guid it was captured with. On a machine
whose own default profile has another Guid, which is every machine but that
one, `install` adds the base profile beside the existing one and makes it the
default, so Settings > Profiles shows two named Default until one is deleted
there. `install --dry-run` shows what would change first, `install --no-seed`
starts the store from the fragments alone, and the saved domain is the way back
from either. Run `iterm2-prefs install --dry-run` (it works while iTerm2 runs)
before the first `install` on any machine, whichever way it is then run.

What an overlay implements, all of it:

1. Optional. An overlay with no iTerm2 key of its own ships nothing and the
   machine composes the base alone.
2. One file in its own chezmoi source, `dot_config/iterm2/prefs.d/NN-<name>.plist`,
   deploying to the fragments directory. By convention `20-personal.plist` and
   `30-work.plist`, shifted by one from the ssh fragments because `10-` is the
   public base. The name is digit-first, so chezmoi reads no attribute from it.
3. macOS only: add `.config/iterm2` to the overlay's own `.chezmoiignore` off
   Darwin, as for its ssh fragment.
4. Content: an XML plist of iTerm2 preference keys holding only keys that are
   that overlay's own. The later fragment wins a key both set, so work
   outranks personal; nothing overlaps today. Reserved keys (`Workgroups`, a
   profile's `Triggers`, keys iTerm2 does not sync, `Dynamic Profile*`) are
   ignored and counted.
5. How keys get there: the overlay's own session runs `iterm2-prefs capture
   --file <its worktree>/dot_config/iterm2/prefs.d/NN-<name>.plist <unit>...`
   and commits. Its own tests may run `iterm2-prefs lint <file>`.
6. A whole profile of an overlay's own can instead be a Dynamic Profiles file,
   which iTerm2 includes natively (`worktabs install` does this).
7. The peer bar label is not a fragment key: it stays the git config entry
   (`claude-peer.<owner>/<repo>.label`), because `Workgroups` is reserved.

The two commands an owner needs: `iterm2-prefs capture --file <fragment path>
<unit>...` in its own worktree, then `dotfiles`; what `dotfiles` reported as
waiting is composed by itself when iTerm2 next quits (compose at quit), or at
once by `iterm2-relaunch prefs`, which quits iTerm2, composes and reopens it;
with iTerm2 already quit, `iterm2-prefs compose` does the same by hand. The
composed store names every owner at once, so it lives in no repository;
`iterm2-prefs install` refuses a folder inside one.

### Peer contexts — `~/.config/claude-peer/contexts/`

`claude-peer` starts a peer from a **context**: a small text file whose header
says how to start (title, what to ask for, agent, model, effort, one line of
system prompt, fresh or continue) and whose body is the first prompt. The
public source ships the general ones at the top; the overlays add the ones that
name an owner, a repository or a private skill, at lower levels:

```
~/.config/claude-peer/contexts/NN-<name>.ctx                  public          every repository
~/.config/claude-peer/contexts/<owner>/NN-<name>.ctx          an overlay      every repository of that owner
~/.config/claude-peer/contexts/<owner>/<repo>/NN-<name>.ctx   an overlay      that repository
~/.config/claude-peer/contexts/<owner>/<repo>/90-<name>.ctx   machine-local   the picker's save or a session's draft, until promoted
```

- `<owner>/<repo>` is the origin slug, lowercase. An overlay never writes at
  the top level, and an owner directory appears only in the overlay that pins
  that owner (`credential.https://github.com/<owner>.username`). A deeper file
  replaces a shallower one of the same name.
- Source file names always begin `NN-`: a digit-first name is never read as a
  chezmoi attribute, where `private_x.ctx` or `empty_x.ctx` would be. A
  repository whose name begins with a dot is `dot_<rest>` in the source; one
  beginning with an attribute word needs `literal_`.
- `90-` is reserved for files not yet promoted. Promotion is a copy into the
  owning overlay's source under a lower number, a commit there, and an apply.
- Deleting a source file leaves the deployed one in place; add its target path
  to that overlay's `.chezmoiremove`.
- A `title:` is at most 40 characters; the picker shows it beside the name
  and grows wider for a longer one.
- A context is a launcher: it points at a skill or a document in the
  repository ("the way this repository documents") and restates no procedure.
  For a repository some profile on the machine is denied, this is a rule, not a
  style: the file is readable where the repository is not.

### Overlay peers — a tab per overlay

A machine with overlays gets one more pane in the peer bar of every `claude` tab
opened in the public chezmoi source (the repository `chezmoi source-path` names,
or a worktree of it), after Lead and Alpha to Delta (and Hermes, where it
routes). Each pane belongs to one overlay: Return starts a Claude in
`<overlay>/.claude/worktrees/overlay`, a worktree of the overlay's own clone, so the
`claude()` wrapper picks the profile from that overlay's own origin and pin. Tabs
of any other repository are unchanged.

- Which overlays: every `~/.config/chezmoi/*.toml` other than `chezmoi.toml` whose
  `chezmoi --config <cfg> source-path` is a git checkout, the rule `dotfiles()`
  applies. `claude-peer overlays` lists them, with the checkout and whether a
  session runs there.
- The bar shows each overlay's label, in name order of the config files: git
  config `claude-peer.<owner>/<repo>.label` for the overlay's origin (the
  overlay's own gitconfig sets it), else the config file's base name
  capitalised. Where iTerm2's preferences are a file inside a git repository
  (a prefs folder in a clone) it shows a position, `Overlay 1`, `Overlay 2`,
  instead: the workgroup definitions are then in a tracked file, as a base64
  value a text search does not see, so no name is written there. Which overlay
  a pane belongs to is always shown inside the pane and by `claude-peer status`.
- One-time: `claude-peer install` with iTerm2 quit, as for the base peers, which
  also writes the two overlay workgroups. Run it again whenever an overlay is
  added or removed; until then `claude-peer status` says `overlays: installed,
  out of date`, and a pane whose overlay is gone is a plain shell. A tab of the
  public source enters the overlay workgroup only once that install has run.
- Nothing goes in any overlay's source: the panes come from the machine's chezmoi
  configs, and the public source names none of them.
- An overlay may carry its own `<owner>/<repo>/` peer contexts (previous section)
  for the pane's repository; its pane stands in that repository, so they are the
  ones its picker shows.

### Link routing (Finicky) — `~/.config/finicky/personal.ts` / `work.ts`

Per-account/per-company rules and Chrome profile display names — the personal
fragment also sets `defaultBrowser`. The public composer imports whichever
fragments exist (it deploys empty `create_` stubs). Chrome profile display
names count as private (they name accounts and companies).

### Claude Code work settings — work overlay only

`~/.claude/settings.json` (names the private plugin marketplace) and
`~/.claude/CLAUDE.work.md` (work account/org notes; imported by the public
`~/.claude/CLAUDE.md`, unresolved and harmless where absent).

### Bash deny guard wiring — every profile's `settings.json`

The public `bin/executable_denyguard` and its `PreToolUse` block are
identity-free; only the *file* they get pasted into is private, because
each profile's `settings.json` is overlay-owned (see
`.claude/rules/denyguard.md`). Paste `denyguard settings`'s output into each
profile's settings source as an additional `PreToolUse` matcher, keeping
its `exit 2` branch intact — that branch is what makes a missing
`~/bin/denyguard` block Bash instead of silently allowing it.

### Public-text guard wiring — every profile's `settings.json`

`bin/executable_publicguard` (see `.claude/rules/publicguard.md`) refuses text
bound for a public repository that names something an overlay keeps private.
The program is identity-free; what it checks, and where it is wired, is the
overlay's:

- **The hook.** Paste `publicguard settings`'s output into each profile's
  settings source as an additional `PreToolUse` matcher.
- **A checker.** `git config --add publicguard.check '<label>:<command line>'`;
  what the command must do is in `.claude/rules/publicguard.md`.
- **The home rule.** `git config --type=bool publicguard.home true`.
- **The owner's private repository**, `gh.<owner>.private-issues`, is what a
  refusal tells the session to file the detail in; unset, the refusal says
  "the owner's private repository".
- **The deny source and the class keys**, for git content (`git push`):
  `git config --add publicguard.deny '<label>:<path>'`, and
  `publicguard.<owner>.class = prepublic` with a `private` pin for each
  repository that never goes public. See "Guarding against leaks" below.
  The owner's private-issues repository needs its own `private` pin when the
  owner's default is `prepublic`; without it the text door treats the repository
  as marked to go public and refuses the very detail filed there.

### Shared-memory topic hooks — every profile's `settings.json`

`bin/executable_shared-memory` adds the shared memory's on-demand topics to a
session when they apply (see `.claude/rules/shared-memory.md`). The script
and its hook block are identity-free; only the *file* they get pasted into is
private, because each profile's `settings.json` is overlay-owned. Paste
`shared-memory settings`'s output into each profile's settings source: a
`SessionStart` entry holding two commands (`hook start` and `hook main`) and a
`PostToolUse` and a `PostToolUseFailure` entry with the matcher it prints,
merged with the hooks already there. Every
entry ends in `|| true` and runs only if `~/bin/shared-memory` is executable,
so it is safe to wire before the public change lands: until the script is
deployed it does nothing, and a topic the shared index still imports is never
added. A profile still on the old block (one `SessionStart` command, the
older matcher) is safe too: it keeps working, lacks the `main` topics and the
`web-fetching` trigger, and `claude-doctor`'s `topics:` line shows it as
`partly wired (missing main)`. That line says per profile whether the hook is
wired, partly wired or not.

### Session Status wiring — every profile's `settings.json`

iTerm2's Session Status rows come from its `cc-status` binary, which its
onboarding wires into a profile's hook events; the public
`dot_local/libexec/cc-status-shim/` shim takes that slot so a stale
background task stops pinning a tab at "working" (see
`.claude/rules/cc-status-shim.md`). The shim is identity-free; only
the *file* that names it is private, because each profile's `settings.json`
is overlay-owned. Do not paste `cc-status settings`'s output by hand — it
bakes in whatever `$HOME` was when it ran. Write the command as a template
rule in the settings source, with the home directory from chezmoi. The rule is
stat-gated, four tiers, the most specific last:

1. the guarded `[ -x … ] && exec … || true` form, when neither file below
   exists (or the machine is not a mac), so a box with neither never errors per
   event;
2. iTerm2's own `~/.config/iterm2/cc-status` path (expanded the same way), when
   only the integration exists;
3. the shim's bare path, `{{ .chezmoi.homeDir }}/.local/libexec/cc-status-shim/cc-status`,
   when the shim is deployed (iTerm2 3.7.3's health check tests the literal
   string with `isExecutableFile` and wants it to end in `/cc-status`, so `~`,
   `$HOME` or any other name makes the app report its integration broken);
4. **C**, when the shim is deployed **and** `~/.config/iterm2/it2` exists
   (only 3.7.7+ makes that symlink): iTerm2's own `it2 handle-agent-hook`
   first, then `cc-status after`, in one command, because 3.7.7 only accepts a
   hook entry that runs a program inside `~/.config/iterm2`. It reads the API
   cookie before either program runs (see `iterm2-cookie`). Build it in the
   template like this:

```
{{- $shim := joinPath .chezmoi.homeDir ".local/libexec/cc-status-shim/cc-status" -}}
{{- $it2 := joinPath .chezmoi.homeDir ".config/iterm2/it2" -}}
{{- $cookie := joinPath .chezmoi.homeDir ".local/state/iterm2/api-cookie" -}}
{{- $sock := joinPath .chezmoi.homeDir "Library/Application Support/iTerm2/private/socket" -}}
{{- if and (stat $shim) (stat $it2) -}}
{{-   $cc = printf "p=$(cat); [ %s -nt \"%s\" ] && read -r ITERM2_COOKIE ITERM2_KEY <%s && [ -n \"$ITERM2_KEY\" ] && export ITERM2_COOKIE ITERM2_KEY; printf '%%s' \"$p\" | %s handle-agent-hook; printf '%%s' \"$p\" | %s after" $cookie $sock $cookie $it2 $shim -}}
{{- end -}}
```

   The settings JSON then uses `{{ $cc | quote }}`, which escapes the quotes.
   `cc-status settings` prints the same line for the machine it runs on, and the
   whole line is compared by whoever consumes it, so a wrong space or quote
   shows up. Do not switch a profile to C until `iterm2-cookie status` says
   `fresh accepted`: without a cookie every event starts an `osascript` and the
   line doubles them inside subagent seats.

Apply it to the ten events iTerm2 wires — `SessionStart`, `SessionEnd`,
`UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`,
`Notification`, `Stop`, `StopFailure`, `SubagentStop` — **and add
`SubagentStart`**, which iTerm2 does not wire and the shim's seat state file
relies on; without it seats are never recorded and a Stop over a background
seat paints amber or orange rather than its colour. `cc-status settings` still
prints the event list and the reasoning, and is the reference for what belongs
there. iTerm2 > Reinstall may rewrite the entries of the older tiers back to the
raw binary and Uninstall strips them; `dotfiles` restores them, so re-apply
after either. C survives both (Reinstall keeps it, Uninstall leaves it).

`claude-doctor`'s `tabstatus:` line, run inside a repo of each profile, is
the check: `shim on 11/11 events (handler first on 11), raw iTerm2 hook on 0,
both on 0, none on 0` with the shim path printed (not `MISSING`). `raw iTerm2
hook on 1` is an event with an entry the rule missed or that a Reinstall
added; `both` counts events where it sits beside the shim, and the two then
run in parallel. iTerm2's "Claude Code Integration Looks Broken" alert means a
command that is not the bare expanded path, or a shim file that is not
executable. Note that the alert reads the directory recorded at the last install,
so a profile elsewhere is judged by the doctor, not the alert.

A machine that wires the shim also stops Claude Code's own OSC 0 tab titles
from displacing the name the shim sets, with one line in its gitconfig
(the overlay's `~/.gitconfig.local`, inside a `mac` machine-class guard — a
Linux box has no iTerm2 and must not get it):

```gitconfig
[claude]
	terminal-title = false
```

`claude()` then exports `CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1`; unset, it
leaves Claude's titles alone, which is why a public-only clone is unchanged.
Land the overlay line first (`dotfiles`), then this repo's change: until both
are in, the row shows Claude's titles between Stops at worst, and the shim's
Stop rename still converges. `claude-doctor`'s `titles:` line shows the value.

The `lsof` guard (`bin/lsof`, macOS only) is opt-in the same way, with one
line in the overlay's gitconfig inside the same `mac` guard:

```gitconfig
[lsof]
	guard = true
```

Unset, `~/bin/lsof` passes every call through to the system one, so a
public-only clone is unchanged. Land this repo's change first (`dotfiles`, so
the cc-status shim reads a refusal as unknown), then the overlay line. The
refusal tally is in `~/.local/state/lsof-guard/`.

### Secrets — `~/.extra` from `private_dot_extra.tmpl` (personal overlay)

Never a value, only a 1Password reference; chezmoi resolves it at apply time
with `onepasswordRead` (see CLAUDE.md "Machine-local secrets" for the exact
syntax and the Go-template caveat). Per-vendor account names and vault paths
go in `~/.config/<vendor>/env` files from the same overlay. **Do not** put
per-project tokens (e.g. `CLOUDFLARE_API_TOKEN`) in `~/.extra` — it is
sourced by every shell, so a project token there overrides account routing
everywhere; project tokens belong in that project's `op run --env-file`
setup.

## Guarding against leaks

The public repo can't test for the strings it must not contain — the test
would leak them. So the **engine is public and holds no name**
(`publicguard`, `.claude/rules/publicguard-git.md`), and each overlay only
**registers the list of what it keeps private**: real name, emails, GitHub
accounts, orgs, side-company names and domains, private repo names, hostnames,
Chrome profile names, wrangler profile names if they are telling. Nothing is
attached to a clone and no overlay ships a guard of its own; `git push` in any
clone on the machine goes through the one door in the global `pre-push`.

**A deny source** is a file bash can source, registered with

```sh
git config --global --add publicguard.deny '<label>:<path>'   # label: [A-Za-z0-9-]+
```

(a leading `~/` and the literal `$HOME` are expanded in the path; several
sources may be registered, and every one is run). The engine sources it with
`PUBLICGUARD_REPO` set to the lower-case `owner/repo` being judged, so one file
can give different repositories different families. It sets:

- `FAMILIES`, and for each family `<F>_DENY` (a PCRE) and `<F>_CANARY` (a string
  it must match). The engine proves every pattern fires on its canary, under the
  engine it really uses, before it believes a zero-hit result: git's `-E`
  silently drops `\b` on macOS, so the scan uses `-P`, and a broken pattern is
  an error, never a pass. One family per threat.
- `IDENTITIES=1` with `IDENTITY_DENY` and `IDENTITY_CANARY`: author and committer
  emails are checked too. The engine matches one line per commit,
  `<sha> <author email> <committer email>`, so a pattern that ends in `$` only
  hits the committer's address; a pattern that wants author hits as well must not
  end-anchor.
- `NO_OPINION=1`: the source says nothing about this repository (a fork of
  somebody else's project). Nothing is scanned; the engine says so.
- `EXCLUDES` (pathspecs kept out of the scans, such as a lockfile),
  `ACCEPTED_COMMITS` (exactly 7 hex characters each: commits already published,
  whose added lines are accepted, never their messages) and `ACCEPTED_PATHS`.
- A placeholder that must stay (a fixture's date, say) is exempted inside the
  family's own pattern with a lookahead; there is no separate allow list.

**Which repositories are guarded** is the class key, supplied by the overlay
that owns the owner, as it supplies the credential pins:

```sh
git config --global publicguard.<owner>.class prepublic       # the owner's default
git config --global publicguard.<owner>/<repo>.class private  # one that will never be public
```

Owner and repository in lower case; the repository key wins. One rule decides a
push or a post: guarded when the class says `prepublic`, or when GitHub says the
repository is public, read live and never written down. Any other class value is
guarded too. Pin a repository private only when it never will be public; the
pin skips the content scan while GitHub agrees. `publicguard target --repo
<owner>/<repo>` prints the verdict, and the refusal a push gets names the pin
that would end it.

**The door.** `~/.git-hooks/pre-push` runs `publicguard push` ahead of
`hook.pre-push.run`, whatever `GIT_PUSH_CHECK` says. For a target that is not on
GitHub it does nothing. For one that is, it classifies the target, and for a
guarded one runs the engine over exactly what the push carries: the trees and
paths at each pushed ref, both ref names, and the messages, touched paths and
added lines of the commits the remote does not have (a leak lives on in `git log
-p` after the file is gone), plus the identities when asked. A repository whose
visibility cannot be read — `gh` missing, no token for the owner, offline — is
refused, pinned private or not, because it cannot be told from a public one:
every owner whose repositories are pushed needs a working `gh auth token --user
<account>` for its credential pin. There is no bypass variable; `git push
--no-verify` is git's own. With no source registered the door is silent.

**`publicguard audit [--owner <owner>]...`** walks the clones under
`routes.root` (else `~/code`) and prints one row for each managed clone: its
class, GitHub's visibility, whether the gate is on in that clone, and the
engine's `--worktree` count over every source. It exits 1 on any `FAIL`: a tree
hit, a gate that is off, a repository pinned private that GitHub says is public,
a visibility that could not be read, a pin outside the global config. A clone
with no class is not managed and nothing is run in it. It reads the working tree
only; `git-scan <source> --all`, run in the repository, is the audit of every
branch, tag and commit (a repository's own tests may wrap it).

Leaks run in every direction, so each private repo polices its own tree the
same way: the work overlay carries a `no-cross-leak.bats` (no personal email,
side-company names, or personal-only paths), and a side-company repo carries a
test that no work identifier appears in its tree, commit messages, or author
emails. A repo naming another identity's *public* repo (this one) is fine;
naming a private repo, account, or email is not.

When a new private thing enters the setup — an org, a side company, a
profile — the first edit is adding its identifiers to the overlay's deny source;
the second is the overlay config that uses them. Public commit messages
describe mechanism, never the account it was for ("resolve repo-local wrangler
like npx", not "pin <side-company> to its profile").

### Before a repository goes public

The flip is the operator's and is made in the browser or with `gh repo edit`;
nothing here makes it. Run these first, in order, and stop at the first that
fails.

1. **Pin.** `publicguard.<owner>/<repo>.class` is `prepublic` (or the owner's
   default says so and no repository pin says `private`). `publicguard target
   --repo <owner>/<repo> --live never` should print `guard`.
2. **History.** In a fresh mirror of the repository, so the scan sees every
   branch and tag the server holds and no local-only ref:
   `git clone --mirror <url> check/.git`, then in `check` run
   `git config --bool core.bare false` (the engine wants a work tree, and in
   `--all` mode it reads none of its files). Run
   `~/.local/libexec/publicguard/git-scan <source> --all` there for every
   registered source, with `PUBLICGUARD_REPO` set to the lower-case slug. Exit 0
   for each.
3. **Text on GitHub.** Pipe the title and body of every issue and pull request,
   every comment, every release note and every discussion through
   `publicguard check --repo <owner>/<repo> --visibility public`; each exits 0.
4. **What GitHub itself publishes on a flip** (read 2026-11-30 from GitHub's
   page "Setting repository visibility"; re-read it, the list can change):
   - the **Actions history, logs and artifacts** of every run become visible;
     delete the runs and artifacts that should not be;
   - **push rulesets are disabled**; restore the protection after the flip;
   - **existing private forks** split off and become independent private
     repositories;
   - **stars and watchers are erased**;
   - **anyone can fork** the repository, and the change is published as
     activity;
   - the repository gets GitHub Advanced Security features, and a community
     profile to review.

**What this checklist does not cover.** The pull-request refs
(`refs/pull/*`) and the commits no ref reaches (a force-pushed-away commit, a
closed pull request's head): the engine's `--all` reads branches and tags only,
and GitHub keeps both reachable by their hash. When either might hold something,
ask GitHub support to garbage-collect them, or create the repository anew from a
clean tree. A `publicguard preflight` that does all of this is not built.

## Checklist for adding a new account or org

1. Overlay: add the identifiers to its deny source (the file registered as
   `publicguard.deny` — one family per threat, each with a canary string the
   engine proves fires), the owner's `publicguard.<owner>.class` key (and a
   `private` pin for each repository that never goes public, the owner's
   private-issues repository first), and the identifiers to the other
   overlays' cross-leak tests.
2. Overlay gitconfig: `credential.https://github.com/<owner>.username` pin;
   `identity.<account>.email` and `identity.<account>.sshkey`;
   `claude.profile.<account>` (plus a `claude.<owner>/<repo>.profile` pin for
   any single repo that should run under a different login than its owner's,
   and a `claude.<dir>.browser` alias so that profile's login page opens in
   the browser profile signed into that account, and `claude.<dir>.proxy =
   false` for a profile whose sessions must never reach a GPT model (it stops
   every GPT agent in that profile, bar a caller's own external route, which
   outranks it: `docs/claude-proxy.md`); `claude.<owner>/<repo>.browser`
   for a repo whose pages live in a Chrome profile of their own); if that
   profile's `settings.json` carries a `permissions.deny` block, paste
   `denyguard settings`'s output into its `PreToolUse` array too, so Bash is
   covered the same as Read/Edit;
   `wrangler.profile.<account>` (or a `wrangler.<owner>/<repo>.profile` pin
   for a one-off repo); `codex.home.<account>` if that account has its own
   Codex login, and `agy.account` if agy is signed into that account;
   `hermes.profile.<account>` if that account has a
   Hermes profile (a repo-level `hermes.profile` pin in one checkout's
   `.git/config` outranks it), and `hermes.worktree = true` if that machine's
   Hermes chats should run in throwaway worktrees instead of the live
   checkout; `tailnet.profile.<account>` if that account has a
   tailnet; `tailnet-mount.<name>.*` if that tailnet serves a directory
   worth mounting; `tailnet-lan.<label>.gateway` for each LAN behind that
   tailnet's subnet router; a `workspace.<name>.dir` for each of that account's
   projects you want reopened after a restart; Finicky rules;
   `cleanroom.gpt.<account> = false` if that account's code must not go to
   the GPT clean-room reviewer (unset, it goes wherever claude-codex runs).
   A profile other than the default lists the default directory's memory
   (`CLAUDE.md`, `CLAUDE.local.md`, `CLAUDE.work.md`, `rules/**`, as absolute
   paths) in `claudeMdExcludes` in its `settings.json`, except a file it
   imports on purpose; `claude-doctor`'s `memory:` line says when one is
   missing.
   Personal overlay only:
   `claude.profile.default` names the profile stray, unpinned directories
   get (unset, they get bare `claude` = the default config dir).
   Any overlay may add `routes.root` (repeatable) if this machine keeps
   projects somewhere other than `~/code`; it is only the list of directories
   `routes` scans, so the paths — not the accounts — are what make it private.
3. `dotfiles` to apply; `doctor` in a repo of that owner to confirm every
   wrapper resolves it, then `routes` to see the new account's projects take
   their column values and nothing else move.
4. Once per machine: `gh auth login`, `claude auth login` in its profile,
   `wrangler auth create <profile>`, and `codex login` in its Codex home; on a
   mac that should commit unattended,
   also the account's on-disk signing key and its registration as a Signing
   Key (see "An on-disk signing key (mac)" under Git identity).
5. Nothing in the public repo changes.
