---
paths:
  - "**/bin/executable_git-ssh-pinned"
  - "**/bin/executable_git-credential-gh-user"
  - "**/dot_gitconfig"
  - "**/tests/git-ssh-pinned.bats"
  - "**/tests/git-credential-gh-user.bats"
  - "**/tests/gh-wrapper.bats"
---

# Commit signing

Commits are signed with **SSH-format signatures**, not GPG. Signing is
entirely machine-local: the tracked `.gitconfig` does NOT enable it, so a
fresh machine defaults to unsigned commits instead of failing on a missing
signer. Each machine opts in via untracked files:

- `~/.gitconfig.local` (from the private overlay) and any per-identity include
  it pulls in set `commit.gpgsign = true`, `gpg.format = ssh`, and a
  `gpg.ssh.program` and `user.signingkey` that depend on the signer below.
- A mac whose overlay finds `~/.ssh/id_github_<account>_signing` signs with
  that file through `/usr/bin/ssh-keygen`: generated on that machine, no
  passphrase, mode 0600, one per account, in no repository and no vault,
  registered on GitHub as a Signing Key and never as an authentication key,
  its public half one more line in the overlay's signers fragment with
  `namespaces="git"`. Nothing in that path is an app, an agent or a lock, so a
  commit never waits on an unlock (`git-doctor`'s `key:` line says whether this
  machine is on it).
- Why: 1Password signs only while unlocked and locks with the Mac, and on
  2026-12-02 that stopped four unattended workers at `git commit` with the
  auto-lock already at its maximum.
- The overlay template picks the branch at apply time with chezmoi's `stat`,
  so a mac with no such file signs through `op-ssh-sign` with the `.pub`
  selector exactly as before (`gpg.ssh.program = .../op-ssh-sign`,
  `user.signingkey = ~/.ssh/*.pub`); moving the file aside and running
  `dotfiles` is the rollback.
- Each identity file sets `gpg.ssh.program` itself in both branches, because
  git's last include wins and the other overlay's file may be on the other
  branch.
- `~/.ssh/config` points `IdentityAgent` at the 1Password agent socket; the
  authentication keys `git-ssh-pinned` selects stay in 1Password and never
  touch disk, and their `.pub` files are just selectors. Signing keys never
  authenticate.
- Retiring a key: delete it on the account, add `valid-before="YYYYMMDD"` to
  its fragment line, remove the files, `dotfiles`. GitHub keeps commits it
  already verified as verified.

**Which key authenticates a `git@github.com:` remote** is the same question
for ssh that the credential helper answers for https (which it does for
`github.com` and `gist.github.com` only, and declines silently for any other
host or for plain http), and it has the same answer: `bin/git-ssh-pinned`, installed as `core.sshCommand` by the
overlays. With several GitHub keys in one agent, ssh offers them in the
agent's order and GitHub takes the first that authenticates — so a plain
`git@github.com:` URL lands on whichever account owns *that* key, and every
other account's private repos are "Repository not found". The old fix was a
per-account `Host github-<account>` alias in every remote URL. The helper
reads the owner out of the remote command git hands it (`git-upload-pack
'<owner>/<repo>.git'`), resolves it through the credential pins to an
account, and runs `ssh -o IdentitiesOnly=yes -i <identity.<account>.sshkey>`
— a `.pub` selector; the private half stays in 1Password. It touches nothing
else: an alias host, an unpinned owner, an account with no key declared, a
non-GitHub host, or git's `-G` variant probe all pass through untouched, and
`GIT_SSH_COMMAND=ssh` outranks it for one command. `identity.<owner>/<repo>
.sshkey` pins one repo (a deploy key, a side project) above its owner's
account, mirroring the gate's per-repo email pin. `git-doctor`'s `ssh:` line
traces the same lookup for the cwd. Tests: `tests/git-ssh-pinned.bats`
(stub ssh, sandboxed git config; the last test drives it through real git).
The WSL class keeps its `core.sshCommand = ssh.exe` — that ssh reads the
Windows-side config, where these key paths mean nothing.

**Transport on a mac.** The overlays rewrite `git@github-<account>:` to
`https://<account>@github.com/`, and the plain `git@github.com:` and
`ssh://git@github.com/` forms to `https://github.com/`, with
`url.*.insteadOf`, mac class only. git then asks `git-credential-gh-user`,
which serves the token for the username in the URL, or for the owner's pin
when the URL has none, so an alias remote keeps its account even when its
owner is unpinned. Why: a locked 1Password stopped fetch and push on
2026-12-02, and the token is the one every `gh` call already uses, so no new
secret exists. The clone's configured remote does not change, and
`includeIf hasconfig:remote.*.url` matches that configured text (measured on
git 2.56.0); the wrappers, the pre-commit gate and `routes` read it too, so
identity and routing do not move. Hooks run for any transport and
`publicguard` reads both URL shapes. `git-ssh-pinned` still serves every host
that is not rewritten and every machine that is not a mac; gist remotes are
not rewritten. `git-doctor`'s `rewrite:` line shows the URL git will really
use. Rollback: remove the two `url` sections and run `dotfiles`.

On a machine without 1Password (e.g. a remote Linux box), nothing needs
disabling — signing is simply never enabled there. To sign on a remote you
keep around, forward your local 1Password SSH agent over the connection and
set `user.signingkey` to the literal public key (not `op-ssh-sign`, which
only exists locally). There is **no GPG keypair** in this setup despite the
`gpgsign` name.

When signing breaks, read `onepassword.md` before touching any config — with
the 1Password signer the usual failure is transient and not a misconfiguration
at all; with an on-disk key a failure is a fault (`commit-signing.md` topic).
