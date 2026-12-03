## Commit signing failures

- Commits are signed with SSH-format signatures; there is no GPG keypair
  despite the `gpgsign` name. Which signer a machine uses is machine-local,
  and `git-doctor` names it in its `signing:`, `key:` and `signer:` lines.
  Two are in use: an on-disk signing key (`key:` reads `private key on
  disk`, the signer is `ssh-keygen`), which needs no app, agent or unlock;
  and 1Password (`signer:` ends `op-ssh-sign`, the key a `.pub` selector),
  which signs only while the app is unlocked.
- On-disk key: a signature that fails is a fault, never a lock, and nothing
  I unlock will clear it. `Couldn't load public key` with `No such file or
  directory` means the key file is gone; `UNPROTECTED PRIVATE KEY FILE`
  means its mode is wider than 0600; `invalid format` means the key and the
  signer come from different setups (`git-doctor` says `MISMATCH`). Stop,
  and report the error with `git-doctor`'s three lines.
- 1Password signer: three connections fail independently: the `op` CLI to
  the app, `ssh` to the agent socket named in `~/.ssh/config`, and
  `op-ssh-sign`'s own link to the app. `op-ssh-sign` never reads
  `SSH_AUTH_SOCK`, and `ssh-add -l` speaks only to that variable — so an
  agent listing keys is not evidence a commit will sign, and "The agent has
  no identities" is not evidence anything is broken. `git commit` dying
  with `error: 1Password: failed to fill whole buffer` / `fatal: failed to
  write commit object` means the app's reply came up short: locked, an
  approval prompt unanswered, or the app restarting. Tell me to unlock or
  approve, then retry the same commit. It clears with **no config change**,
  which is the proof nothing is misconfigured.
- Never work around it: no `--no-gpg-sign`, no `commit.gpgsign = false`, no
  repo-local `user.signingkey` or `user.email`. Identity and signing come
  from the include chain keyed on the remote URL.
- A push or fetch over ssh authenticates through the 1Password agent on
  either setup, so it can wait on an unlock when a commit does not.
- `git-doctor` shows the selected identity, signing config, and whether the
  key and signer exist; `onepassword-doctor` reports the three channels
  separately; `doctor` runs every doctor.
