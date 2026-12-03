## Commit signing failures

- Commits are signed with SSH-format signatures; there is no GPG keypair
  despite the `gpgsign` name. Which signer a machine uses is machine-local,
  and `git-doctor` names it in its `signing:`, `key:` and `signer:` lines.
  Only a `key:` line reading `private key on disk, loads with no passphrase`
  means a commit signs with no app, agent or unlock. Every other reading is
  the unlock-and-retry path below: `public half only`, `literal public key`,
  `private key on disk, but the agent ... holds the same key` (commits sign
  through the agent and wait while it is locked), and `private key on disk
  that does NOT load unattended`. The signer is `ssh-keygen` for the first,
  `op-ssh-sign` (1Password, which signs only while the app is unlocked) for
  a `.pub` selector.
- On-disk key, `key:` reading `loads with no passphrase`: a signature that
  fails is a fault, never a lock, and nothing I unlock will clear it.
  `Couldn't load public key` with `No such file or directory` means the key
  file is gone, or exists but is empty, truncated or not a key;
  `UNPROTECTED PRIVATE KEY FILE` means its mode is wider than 0600;
  `error: 1Password: invalid ssh public key` means `op-ssh-sign` was handed
  an on-disk private key (`git-doctor` says `MISMATCH`), and it prints the
  WHOLE PRIVATE KEY on stderr: never paste, quote or report that stderr.
  Stop, and report only the first error line with `git-doctor`'s `key:` and
  `signer:` lines.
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
