## Commit signing failures

- Commits are signed with SSH-format signatures; there is no GPG keypair
  despite the `gpgsign` name. Which signer a machine uses is machine-local,
  and `git-doctor` names it in its `signing:`, `key:` and `signer:` lines.
  Decide by the `signer:` line and the `key:` line.
- Signer `ssh-keygen` (any path, or no `signer:` line: git then runs it from
  `PATH`) and the key a file on disk (`key:` reads
  `private key on disk, loads with no passphrase`): no app, agent or unlock is
  in the path, so a signature that fails is a fault in the key or the config,
  never a lock, and nothing I unlock will clear it. That covers `does NOT load
  unattended` (a passphrase, which only an attended commit can type, or a
  mode wider than 0600), `cannot read it`, and
  an empty, truncated or non-key file (`git-doctor` may call it `public half
  only`). `Couldn't load public key` with `No such file or directory` means
  the key file is gone, or exists but is empty, truncated or not a key;
  `UNPROTECTED PRIVATE KEY FILE` means its mode is wider than 0600;
  `error: 1Password: invalid ssh public key` means `op-ssh-sign` was handed
  an on-disk private key (`git-doctor` says `MISMATCH`), and it prints the
  WHOLE PRIVATE KEY on stderr: never paste, quote or report that stderr.
  Stop, and report only the first error line with `git-doctor`'s `key:` and
  `signer:` lines.
- Only these wait on an unlock or an approval: the signer `op-ssh-sign` (a
  `.pub` selector or a literal key, `key:` reads `public half only` or
  `literal public key`); the signer `ssh-keygen` with a `.pub` selector whose
  private half is in the agent at `$SSH_AUTH_SOCK` (`public half only`; if the
  agent has no such key, or the file is empty or not a key, it is the fault
  above); or `key:` reading `the agent at $SSH_AUTH_SOCK holds the same key`.
  Those sign through that agent or app and wait while it is locked.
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
- A push or fetch is authenticated apart from signing. `git-doctor`'s
  `https:` line saying `authenticate via credential helper` means, where an
  overlay wires `git-credential-gh-user`, the `gh` token in the login
  keychain: no unlock, and a failure is a missing `gh` login for that
  account; tell me to log in. Its `ssh:` line means the agent (1Password on
  a mac), which can wait on an unlock when a commit does not.
- `git-doctor` shows the selected identity, signing config, and whether the
  key and signer exist; `onepassword-doctor` reports the three channels
  separately; `doctor` runs every doctor.
