#!/usr/bin/env bats

# git-doctor in dot_functions reports, for the cwd, what git itself will do:
# the commit identity the include chain selects (and which file supplied
# it), signing configuration and whether its parts exist, how an scp-style
# origin's SSH alias resolves, and every config file consulted. Sandboxed
# git config and HOME; no network. All names here are fixtures — no real
# account, org, or person may appear (see CLAUDE.md).

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL
  unset CLAUDECODE

  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-acct
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  # Identity arrives only through an include scoped to a directory, the way
  # the overlays scope theirs to a remote — so "from:" proves the include fired.
  REPO="$BATS_TEST_TMPDIR/repo"
  git config --file "$GIT_CONFIG_GLOBAL" "includeIf.gitdir:$REPO/.path" "$HOME/.gitconfig-personal"
  git config --file "$HOME/.gitconfig-personal" user.name "Octo Person"
  git config --file "$HOME/.gitconfig-personal" user.email "octo@example.com"

  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
}

make_repo() {
  rm -rf "$REPO"
  git init -q "$REPO"
  git -C "$REPO" remote add origin "$1"
}

doctor_in() {
  run zsh -c "source '$DOTFUNCTIONS'; cd '$1'; git-doctor"
}

@test "git-doctor: identity from the include that matched, signing off, ssh alias resolved" {
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"defined: ok (5 helpers)"* ]]
  [[ "$output" == *"origin:  git@github-personal:octo-personal/some-repo.git"* ]]
  [[ "$output" == *"account: personal-acct"* ]]
  [[ "$output" == *"author:  Octo Person <octo@example.com>"* ]]
  [[ "$output" == *"from:    $HOME/.gitconfig-personal"* ]]
  [[ "$output" == *"signing: off"* ]]
  # No ~/.ssh/config in the sandbox: the alias resolves to itself.
  [[ "$output" == *"ssh:     github-personal -> github-personal"* ]]
  [[ "$output" == *"configs: "*".gitconfig-personal"* ]]
  # A dropped helper is named before the account line that depends on it.
  run zsh -c "source '$DOTFUNCTIONS'; cd '$REPO'; unfunction git_origin_slug; git-doctor 2>/dev/null"
  [[ "$output" == *"defined: MISSING git_origin_slug — "* ]]
}

@test "git-doctor: no identity in effect is called out loudly" {
  make_repo 'git@github.com:someone-else/some-repo.git'
  # Outside the include's directory scope there is no user.email at all.
  mv "$REPO" "$BATS_TEST_TMPDIR/elsewhere"
  doctor_in "$BATS_TEST_TMPDIR/elsewhere"
  [ "$status" -eq 0 ]
  [[ "$output" == *"account: <no credential pin matched>"* ]]
  [[ "$output" == *"author:  NOT SET"* ]]
  [[ "$output" != *"from:"* ]]
}

@test "git-doctor: signing on reports format, key, and missing signer/key" {
  make_repo 'https://github.com/octo-personal/some-repo.git'
  git config --file "$HOME/.gitconfig-personal" commit.gpgsign true
  git config --file "$HOME/.gitconfig-personal" gpg.format ssh
  git config --file "$HOME/.gitconfig-personal" user.signingkey '~/.ssh/id_missing.pub'
  git config --file "$HOME/.gitconfig-personal" gpg.ssh.program '/nonexistent/op-ssh-sign'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"signing: on (format ssh), key ~/.ssh/id_missing.pub"* ]]
  # Re-declaring an already-local `key` in the gate block made zsh print
  # its value as a stray line whenever signing was on.
  [[ "$output" != *"key='"* ]]
  [[ "$output" == *"WARNING: signing key file ~/.ssh/id_missing.pub does not exist"* ]]
  [[ "$output" == *"signer:  /nonexistent/op-ssh-sign — NOT FOUND"* ]]
  # https origin: says which account the credential helper will use.
  [[ "$output" == *"https:   pushes authenticate via credential helper as 'personal-acct'"* ]]

  # With the key present and a real signer, no warnings.
  mkdir -p "$HOME/.ssh" && : > "$HOME/.ssh/id_missing.pub"
  git config --file "$HOME/.gitconfig-personal" gpg.ssh.program /bin/sh
  doctor_in "$REPO"
  [[ "$output" != *"WARNING"* ]]
  [[ "$output" == *"signer:  /bin/sh"* ]]
}

# A stub that records its own path in $MARK and exits as $2 says. The probe
# must never need a real ssh-keygen: CI's Rocky container has no OpenSSH client.
keygen_stub() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho "%s" >> "%s"\nexit %s\n' "$1" "$MARK" "$2" > "$1"
  chmod +x "$1"
}

# Signing on with the key $1 (a path, or a literal) and program $2 if given.
# No agent is named, so no test asks this machine's own: a test about the
# agent names a fixture socket and puts its own ssh-add first on PATH.
signing_with() {
  unset SSH_AUTH_SOCK
  make_repo 'https://github.com/octo-personal/some-repo.git'
  git config --file "$HOME/.gitconfig-personal" commit.gpgsign true
  git config --file "$HOME/.gitconfig-personal" gpg.format ssh
  git config --file "$HOME/.gitconfig-personal" user.signingkey "$1"
  if [ -n "${2:-}" ]; then git config --file "$HOME/.gitconfig-personal" gpg.ssh.program "$2"; fi
  MARK="$BATS_TEST_TMPDIR/ran"
  : > "$MARK"
  PATHBIN="$BATS_TEST_TMPDIR/pathbin"
}

private_fixture() {
  mkdir -p "$HOME/.ssh"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
}

doctor_with_path() {
  run zsh -c "PATH='$PATHBIN':\$PATH; source '$DOTFUNCTIONS'; cd '$REPO'; git-doctor"
}

@test "git-doctor key: a private key that loads unattended" {
  signing_with "$HOME/.ssh/id_fixture"
  private_fixture
  keygen_stub "$PATHBIN/ssh-keygen" 0
  doctor_with_path
  [ "$status" -eq 0 ]
  [[ "$output" == *"key:     private key on disk, loads with no passphrase: commits sign with no app, agent or unlock"* ]]
  [ -s "$MARK" ]
}

@test "git-doctor key: a private key that does not load unattended" {
  signing_with "$HOME/.ssh/id_fixture"
  private_fixture
  keygen_stub "$PATHBIN/ssh-keygen" 1
  doctor_with_path
  [[ "$output" == *"key:     private key on disk that does NOT load unattended (a passphrase, or a mode wider than 0600): an unattended commit fails or waits"* ]]
}

@test "git-doctor key: a selector is reported and the probe never runs" {
  signing_with "$HOME/.ssh/id_fixture.pub"
  mkdir -p "$HOME/.ssh"
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  keygen_stub "$PATHBIN/ssh-keygen" 0
  doctor_with_path
  # No gpg.ssh.program: ssh-keygen signs, and it looks nowhere but the agent.
  [[ "$output" == *'key:     public half only (a selector): the private half comes from the agent at $SSH_AUTH_SOCK, and signing waits while that is locked'* ]]
  [ ! -s "$MARK" ]
}

@test "git-doctor key: under op-ssh-sign a literal key or a selector is the app's, not the agent's" {
  signing_with "key::ssh-ed25519 AAAAfake" "$BATS_TEST_TMPDIR/signers/op-ssh-sign"
  keygen_stub "$PATHBIN/ssh-keygen" 0
  keygen_stub "$BATS_TEST_TMPDIR/signers/op-ssh-sign" 0
  doctor_with_path
  [[ "$output" == *"key:     literal public key: the private half comes from 1Password, which op-ssh-sign asks to sign"* ]]
  [[ "$output" != *"key:     "*"SSH_AUTH_SOCK"* ]]
  [[ "$output" == *"signer:  $BATS_TEST_TMPDIR/signers/op-ssh-sign"* ]]
  [[ "$output" != *"MISMATCH"* ]]
  mkdir -p "$HOME/.ssh"
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  git config --file "$HOME/.gitconfig-personal" user.signingkey "$HOME/.ssh/id_fixture.pub"
  doctor_with_path
  [[ "$output" == *"key:     public half only (a selector): the private half comes from 1Password, which op-ssh-sign asks to sign, and signing waits while the app is locked"* ]]
  [[ "$output" != *"key:     "*"SSH_AUTH_SOCK"* ]]
  # Neither the probe nor the signer ran: that would ask 1Password to sign.
  [ ! -s "$MARK" ]
}

@test "git-doctor: op-ssh-sign named for a format other than ssh is a MISMATCH" {
  signing_with "ABCDEF"
  keygen_stub "$BATS_TEST_TMPDIR/signers/op-ssh-sign" 0
  git config --file "$HOME/.gitconfig-personal" gpg.format openpgp
  git config --file "$HOME/.gitconfig-personal" gpg.program "$BATS_TEST_TMPDIR/signers/op-ssh-sign"
  doctor_with_path
  [[ "$output" == *"signer:  $BATS_TEST_TMPDIR/signers/op-ssh-sign — MISMATCH: it makes ssh signatures only, and gpg.format here is openpgp, so git runs it as gpg and commits fail"* ]]
  [ ! -s "$MARK" ]
}

@test "git-doctor key: a literal public key is reported and the probe never runs" {
  signing_with "key::ssh-ed25519 AAAAfake"
  keygen_stub "$PATHBIN/ssh-keygen" 0
  doctor_with_path
  [[ "$output" == *'key:     literal public key: the private half comes from the agent at $SSH_AUTH_SOCK'* ]]
  [ ! -s "$MARK" ]
}

@test "git-doctor key: an on-disk key under op-ssh-sign is a MISMATCH" {
  signing_with "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/signers/op-ssh-sign"
  private_fixture
  keygen_stub "$PATHBIN/ssh-keygen" 0
  keygen_stub "$BATS_TEST_TMPDIR/signers/op-ssh-sign" 0
  doctor_with_path
  [[ "$output" == *"signer:  $BATS_TEST_TMPDIR/signers/op-ssh-sign — MISMATCH: it signs only for a .pub selector or a literal key whose private half 1Password holds; an on-disk key needs gpg.ssh.program = ssh-keygen"* ]]
  # The signer is never run: that would ask 1Password to sign.
  [[ "$(cat "$MARK")" != *op-ssh-sign* ]]
}

@test "git-doctor key: the probe uses the ssh-keygen git will sign with, not the one on PATH" {
  signing_with "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/chosen/ssh-keygen"
  private_fixture
  keygen_stub "$PATHBIN/ssh-keygen" 1
  keygen_stub "$BATS_TEST_TMPDIR/chosen/ssh-keygen" 0
  doctor_with_path
  [[ "$output" == *"key:     private key on disk, loads with no passphrase"* ]]
  [[ "$(cat "$MARK")" == *"$BATS_TEST_TMPDIR/chosen/ssh-keygen"* ]]
  [[ "$(cat "$MARK")" != *"$PATHBIN/ssh-keygen"* ]]
}

@test "git-doctor key: under ssh-keygen a .pub with its private key beside it is probed as that key" {
  signing_with "$HOME/.ssh/id_fixture.pub" "$BATS_TEST_TMPDIR/chosen/ssh-keygen"
  private_fixture
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  keygen_stub "$BATS_TEST_TMPDIR/chosen/ssh-keygen" 0
  doctor_with_path
  [[ "$output" == *"key:     private key on disk, loads with no passphrase"* ]]
  [[ "$(cat "$MARK")" == *"$BATS_TEST_TMPDIR/chosen/ssh-keygen"* ]]
  # Under any other program the same .pub stays a selector and nothing runs;
  # where a program this file does not know finds the private half is not claimed.
  : > "$MARK"
  git config --file "$HOME/.gitconfig-personal" gpg.ssh.program "$BATS_TEST_TMPDIR/chosen/other-signer"
  doctor_with_path
  [[ "$output" == *"key:     public half only (a selector): the private half comes from the signer or an agent, and signing waits while that is locked"* ]]
  [ ! -s "$MARK" ]
}

@test "git-doctor key: a key file this user cannot read is said so, not taken for a selector" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every file"
  signing_with "$HOME/.ssh/id_fixture"
  private_fixture
  chmod 000 "$HOME/.ssh/id_fixture"
  keygen_stub "$PATHBIN/ssh-keygen" 0
  doctor_with_path
  chmod 600 "$HOME/.ssh/id_fixture"
  [ "$status" -eq 0 ]
  [[ "$output" == *"key:     key file exists but this user cannot read it (mode or owner): an unattended commit fails"* ]]
  [[ "$output" != *"selector"* ]]
  # Nothing leaks from the failed read, and the probe never ran on it.
  [[ "$output" != *"ermission denied"* ]]
  [ ! -s "$MARK" ]
}

# An ssh-keygen stub that answers -l with the fingerprint $3, as a real one
# does for a private key whether or not it loads, and otherwise exits as $2.
keygen_stub_fp() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho "%s" >> "%s"\n[ "$1" = -l ] && { echo "256 %s fixture (ED25519)"; exit 0; }\nexit %s\n' "$1" "$MARK" "$3" "$2" > "$1"
  chmod +x "$1"
}

# An ssh-add first on PATH whose agent lists one key, fingerprint $1.
agent_stub() {
  mkdir -p "$PATHBIN"
  printf '#!/bin/sh\necho ssh-add >> "%s"\necho "256 %s fixture (ED25519)"\n' "$MARK" "$1" > "$PATHBIN/ssh-add"
  chmod +x "$PATHBIN/ssh-add"
}

@test "git-doctor key: an agent holding the same key is asked before the file" {
  signing_with "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/chosen/ssh-keygen"
  private_fixture
  keygen_stub_fp "$BATS_TEST_TMPDIR/chosen/ssh-keygen" 0 SHA256:fixtureAAAA
  agent_stub SHA256:fixtureAAAA
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_path
  [[ "$output" == *'key:     private key on disk, but the agent at $SSH_AUTH_SOCK holds the same key and ssh-keygen asks it first: commits sign through that agent, not from the file, and wait while it is locked'* ]]
  [[ "$output" != *"no app, agent or unlock"* ]]
  # A key that needs a passphrase signs through that agent as well.
  keygen_stub_fp "$BATS_TEST_TMPDIR/chosen/ssh-keygen" 1 SHA256:fixtureAAAA
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_path
  [[ "$output" == *"key:     private key on disk, but the agent at"* ]]
  [[ "$output" != *"does NOT load unattended"* ]]
  # An agent holding some other key leaves the file to sign.
  keygen_stub_fp "$BATS_TEST_TMPDIR/chosen/ssh-keygen" 0 SHA256:fixtureAAAA
  agent_stub SHA256:fixtureBBBB
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_path
  [[ "$output" == *"key:     private key on disk, loads with no passphrase: commits sign with no app, agent or unlock"* ]]
  # With no agent named, none is asked.
  : > "$MARK"
  agent_stub SHA256:fixtureAAAA
  doctor_with_path
  [[ "$output" == *"key:     private key on disk, loads with no passphrase: commits sign with no app, agent or unlock"* ]]
  [[ "$(cat "$MARK")" != *ssh-add* ]]
}

@test "git-doctor key: under ssh the signer is gpg.ssh.program or ssh-keygen, never gpg.program" {
  signing_with "$HOME/.ssh/id_fixture.pub"
  private_fixture
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  keygen_stub "$PATHBIN/ssh-keygen" 0
  keygen_stub "$BATS_TEST_TMPDIR/signers/op-ssh-sign" 0
  # git reads gpg.program for openpgp alone, so here ssh-keygen from PATH signs.
  git config --file "$HOME/.gitconfig-personal" gpg.program "$BATS_TEST_TMPDIR/signers/op-ssh-sign"
  doctor_with_path
  [[ "$output" == *"key:     private key on disk, loads with no passphrase"* ]]
  [[ "$output" != *"MISMATCH"* ]]
  [[ "$output" != *"signer:  $BATS_TEST_TMPDIR/signers/op-ssh-sign"* ]]
  [[ "$(cat "$MARK")" == *"$PATHBIN/ssh-keygen"* ]]
}

@test "git-doctor: commit.gpgsign is on in any spelling git takes for true" {
  signing_with "key::ssh-ed25519 AAAAfake"
  git config --file "$HOME/.gitconfig-personal" commit.gpgsign yes
  doctor_in "$REPO"
  [[ "$output" == *"signing: on (format ssh)"* ]]
}

@test "git_signing_program: the program git runs, format by format" {
  program_for() {
    run zsh -c "source '$DOTFUNCTIONS'; cd '$BATS_TEST_TMPDIR'; git_signing_program $1"
    [ "$status" -eq 0 ]
  }
  # Nothing set: nothing printed, git runs the format's default.
  for fmt in '' openpgp x509 ssh; do program_for "$fmt"; [ -z "$output" ]; done
  # gpg.program is a second name for gpg.openpgp.program and for nothing else.
  git config --file "$GIT_CONFIG_GLOBAL" gpg.program '/fixture dir/gpg'
  program_for ''; [ "$output" = '/fixture dir/gpg' ]
  program_for openpgp; [ "$output" = '/fixture dir/gpg' ]
  program_for ssh; [ -z "$output" ]
  program_for x509; [ -z "$output" ]
  git config --file "$GIT_CONFIG_GLOBAL" gpg.ssh.program /fixture/ssh-keygen
  git config --file "$GIT_CONFIG_GLOBAL" gpg.x509.program /fixture/gpgsm
  program_for ssh; [ "$output" = /fixture/ssh-keygen ]
  program_for x509; [ "$output" = /fixture/gpgsm ]
  # Of the two openpgp names the later one in config order wins, either way round.
  printf '[gpg "openpgp"]\n\tprogram = /fixture/later-gpg\n' >> "$GIT_CONFIG_GLOBAL"
  program_for openpgp; [ "$output" = /fixture/later-gpg ]
  printf '[gpg]\n\tprogram = /fixture/latest-gpg\n' >> "$GIT_CONFIG_GLOBAL"
  program_for openpgp; [ "$output" = /fixture/latest-gpg ]
  program_for ssh; [ "$output" = /fixture/ssh-keygen ]
}

@test "git-doctor: a plain github.com origin traces the key git-ssh-pinned will use" {
  make_repo 'git@github.com:octo-personal/some-repo.git'
  # Without core.sshCommand there is nothing to trace: the host resolves as
  # any other alias would.
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     github.com -> github.com"* ]]
  [[ "$output" != *"git-ssh-pinned"* ]]

  # The overlays' line, verbatim; the helper deployed where it points.
  git config --file "$GIT_CONFIG_GLOBAL" core.sshCommand '$HOME/bin/git-ssh-pinned'
  mkdir -p "$HOME/bin"
  cp "$BATS_TEST_DIRNAME/../bin/executable_git-ssh-pinned" "$HOME/bin/git-ssh-pinned"; chmod +x "$HOME/bin/git-ssh-pinned"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ssh:     git@github.com via git-ssh-pinned -> no identity.personal-acct.sshkey declared for 'personal-acct'; the agent picks the key"* ]]

  git config --file "$GIT_CONFIG_GLOBAL" identity.personal-acct.sshkey '~/.ssh/id_personal.pub'
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     git@github.com via git-ssh-pinned -> key ~/.ssh/id_personal.pub (identity.personal-acct.sshkey) — WARNING: file does not exist"* ]]

  mkdir -p "$HOME/.ssh" && : > "$HOME/.ssh/id_personal.pub"
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     git@github.com via git-ssh-pinned -> key ~/.ssh/id_personal.pub (identity.personal-acct.sshkey), IdentitiesOnly"* ]]
  [[ "$output" != *"WARNING"* ]]

  # A per-repo pin outranks the account's key and says so.
  : > "$HOME/.ssh/id_side.pub"
  git config --file "$GIT_CONFIG_GLOBAL" identity.octo-personal/some-repo.sshkey '~/.ssh/id_side.pub'
  doctor_in "$REPO"
  [[ "$output" == *"-> key ~/.ssh/id_side.pub (identity.octo-personal/some-repo.sshkey (per-repo pin)), IdentitiesOnly"* ]]

  # ssh:// form of the same remote traces the same way.
  git -C "$REPO" remote set-url origin 'ssh://git@github.com/octo-personal/some-repo.git'
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     git@github.com via git-ssh-pinned -> key ~/.ssh/id_side.pub"* ]]

  # Unpinned owner: the helper passes through, and the doctor says so.
  make_repo 'git@github.com:someone-else/some-repo.git'
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     git@github.com via git-ssh-pinned -> owner unpinned; the agent picks the key"* ]]

  # An alias host is left to ssh config, helper or not.
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     github-personal -> github-personal"* ]]
  [[ "$output" != *"via git-ssh-pinned"* ]]

  # core.sshCommand pointing at nothing is the loudest line: every ssh
  # remote fails, whatever its shape.
  rm "$HOME/bin/git-ssh-pinned"
  doctor_in "$REPO"
  [[ "$output" == *"ssh:     core.sshCommand=\$HOME/bin/git-ssh-pinned — NOT FOUND"* ]]
}

@test "doctor: runs every doctor in order" {
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  # Stubs so gh-/wrangler-doctor have something harmless to talk to.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/gh"; chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  run zsh -c "PATH='$BATS_TEST_TMPDIR/bin':\$PATH; source '$DOTFUNCTIONS'; cd '$REPO'; doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == "shell:   zsh "*"== git-doctor"*"== gh-doctor"*"== claude-doctor"*"== wrangler-doctor"*"== hermes-doctor"*"== codex-doctor"*"== agy-doctor"*"== tailnet-doctor"*"== worktabs-doctor"*"== postbox-doctor"*"== remote-mcp-doctor"*"== workboard-doctor"*"== workset-doctor"*"== onepassword-doctor"*"== iterm2-doctor"* ]]
  [[ "$output" == *"author:  Octo Person <octo@example.com>"* ]]
}

# Every doctor's `defined:` list must name every helper its wrapper (and the
# doctor itself) can reach, or a dropped one goes unreported. Derived from
# the compiled function bodies rather than a second hand-kept list: any word
# of a body that is a defined function with a `_` in its name is a helper
# (wrappers and doctors are hyphenated or bare; env vars are uppercase),
# followed transitively. Black-box check: unfunction each derived helper and
# the doctor must report it. PATH is cut to the base system so no real
# gh/wrangler/tailnet is consulted.
@test "doctors: every reachable helper is covered by the defined: line" {
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  run zsh -c '
    PATH=/usr/bin:/bin; source "$1"; cd "$2"
    callees() {
      emulate -L zsh
      local -A seen; local -a queue; local f w
      queue=("$@")
      while (( ${#queue} )); do
        f=$queue[1]; shift queue
        for w in ${(s: :)${"$(functions -- $f)"//[^A-Za-z0-9_-]/ }}; do
          [[ $w == *_* && $w != $f && $w != defined_trace && -n ${functions[$w]-} && -z ${seen[$w]-} ]] || continue
          seen[$w]=1; queue+=($w)
        done
      done
      print -r -- ${(ok)seen}
    }
    typeset -A wrapped=(claude claude worktabs "" postbox "" remote-mcp "" workboard "" workset workset wrangler wrangler gh gh hermes hermes codex codex agy "" tailnet "ssh scp sftp curl tailnet-as" git "" onepassword "" iterm2 "")
    local d h n=0 bad=0
    for d in claude worktabs postbox remote-mcp workboard workset wrangler gh hermes codex agy tailnet git onepassword iterm2; do
      for h in $(callees ${=wrapped[$d]} $d-doctor); do
        n=$((n+1))
        [[ "$( (unfunction $h; $d-doctor) 2>/dev/null )" == *"defined: MISSING"*" $h "* ]] \
          || { print -r -- "$d-doctor: defined: does not cover $h"; bad=1; }
      done
    done
    print -r -- "checked $n"
    exit $bad
  ' zsh "$DOTFUNCTIONS" "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == "checked "* ]]
  # Sanity: the derivation found a plausible number of helpers.
  n=${output#checked }
  [ "$n" -ge 25 ]
}

@test "git-doctor: an insteadOf rewrite to https is named, and the transport follows it" {
  # The user part is joined at run time: a literal user@host in a tracked file
  # is an email address to tests/no-secrets.bats.
  local base="https://some-acct@""github.com/"
  git config --file "$GIT_CONFIG_GLOBAL" "url.${base}.insteadOf" 'git@github-personal:'
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"origin:  git@github-personal:octo-personal/some-repo.git"* ]]
  [[ "$output" == *"rewrite: ${base}octo-personal/some-repo.git (url.*.insteadOf): fetch and push go this way, not as the origin line reads"* ]]
  # The account line still reads the configured origin, not the rewritten URL.
  [[ "$output" == *"account: personal-acct"* ]]
  [[ "$output" == *"https:   pushes authenticate via credential helper as 'some-acct'"* ]]
  # One transport, not two.
  [[ "$output" != *$'\nssh:'* ]]
}

@test "git-doctor: a rewrite with no user in it falls back to the pinned account" {
  git config --file "$GIT_CONFIG_GLOBAL" 'url.https://github.com/.insteadOf' 'git@github.com:'
  make_repo 'git@github.com:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rewrite: https://github.com/octo-personal/some-repo.git"* ]]
  [[ "$output" == *"https:   pushes authenticate via credential helper as 'personal-acct'"* ]]
  [[ "$output" != *$'\nssh:'* ]]
}

@test "git-doctor: no rewrite configured prints no rewrite line" {
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *"rewrite:"* ]]
  [[ "$output" == *$'\nssh:'* ]]
}

@test "git-doctor: a password in a rewrite base or in origin is never printed, the user stays" {
  # Obviously fake; joined at run time so no user@host sits in the file.
  local base="https://some-acct:fake-token-0000@""github.com/" plain="https://some-acct@""github.com/"
  git config --file "$GIT_CONFIG_GLOBAL" "url.${base}.insteadOf" 'git@github-personal:'
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *fake-token-0000* ]]
  [[ "$output" == *"rewrite: ${plain}octo-personal/some-repo.git"* ]]
  # A password in the URL means git never asks the helper.
  [[ "$output" == *"https:   the URL carries its own credential (user 'some-acct'), so git does not ask the credential helper"* ]]
  [[ "$output" != *"via credential helper"* ]]

  git config --file "$GIT_CONFIG_GLOBAL" --unset-all "url.${base}.insteadOf"
  make_repo "https://some-acct:fake-token-0000@""github.com/octo-personal/some-repo.git"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *fake-token-0000* ]]
  [[ "$output" == *"origin:  ${plain}octo-personal/some-repo.git"* ]]
}

@test "git-doctor: an empty user with a password, or a token as the user, never prints the token" {
  local u
  # `:password@host` (empty user), then a token where the login goes: with a
  # ghp_ prefix, with a github_pat_ prefix, and one with no prefix that is
  # longer than any login (41 characters).
  for u in ":fake-token-0000" "ghp_fake0000" "github_pat_fake0000" "$(printf 'f%.0s' {1..41})"; do
    make_repo "https://${u}@""github.com/octo-personal/some-repo.git"
    doctor_in "$REPO"
    [ "$status" -eq 0 ]
    [[ "$output" != *fake0000* ]]
    [[ "$output" != *fake-token-0000* ]]
    [[ "$output" != *ffffffffff* ]]
    [[ "$output" == *"origin:  https://"* ]]
  done
  make_repo "https://ghp_fake0000@""github.com/octo-personal/some-repo.git"
  doctor_in "$REPO"
  [[ "$output" == *"origin:  https://<credential>@github.com/octo-personal/some-repo.git"* ]]
  [[ "$output" == *"https:   pushes authenticate via credential helper as '<credential>'"* ]]
  make_repo "https://:fake-token-0000@""github.com/octo-personal/some-repo.git"
  doctor_in "$REPO"
  [[ "$output" == *"https:   the URL carries its own credential, so git does not ask the credential helper"* ]]
}

@test "git-doctor: a push that goes another way than the fetch is traced separately" {
  git config --file "$GIT_CONFIG_GLOBAL" 'url.https://github.com/.insteadOf' 'git@github-personal:'
  git config --file "$GIT_CONFIG_GLOBAL" 'url.git@github-push:.pushInsteadOf' 'git@github-personal:'
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rewrite: fetch https://github.com/octo-personal/some-repo.git, push git@github-push:octo-personal/some-repo.git"* ]]
  [[ "$output" != *"fetch and push go this way"* ]]
  [[ "$output" == *$'\nvia:     fetch\nhttps:   fetches authenticate via credential helper as \'personal-acct\''* ]]
  [[ "$output" == *$'\nvia:     push\nssh:     github-push'* ]]
}

@test "git-doctor: a remote with two urls and no rewrite prints no rewrite line" {
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  git -C "$REPO" config --add remote.origin.url 'git@github-personal:octo-personal/mirror.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *"rewrite:"* ]]
  [[ "$output" != *"via:"* ]]
}

@test "git-doctor: no credential form in origin, a rewrite base or a pushurl is ever printed" {
  # Every fake secret, and each side of a raw `@` or `:` inside one, carries
  # the marker zzfake; the login never does. The host is joined at run time so
  # no user@host literal sits in the file.
  local host="@""github.com/" repo="octo-personal/some-repo.git" form
  local -a forms=(
    "some-acct:zzfake1"                 # user:password
    ":zzfake1"                          # empty user
    "some-acct:zzfake1@zzfake2"         # raw @ in the password
    "some-acct:zzfake1@zzfake2@zzfake3"
    "some-acct:zzfake1:zzfake2"         # raw : in the password
    "some-acct@zzfake1:zzfake2"         # raw @ before the colon
    "some-acct:zzfake1%40zzfake2"       # percent-encoded @
    "some-acct:zzfake1/zzfake2"         # raw / ? or # in the password: git's
    "some-acct:zzfake1?zzfake2"         # host ends there, the password does not
    "some-acct:zzfake1#zzfake2"
    "ghp_zzfake1" "gho_zzfake1" "ghu_zzfake1" "ghs_zzfake1" "ghr_zzfake1"
    "github_pat_zzfake1"
    "zzfake$(printf 'z%.0s' {1..34})"   # 40 characters, no known prefix
  )
  for form in "${forms[@]}"; do
    # As the origin itself.
    make_repo "https://${form}${host}${repo}"
    doctor_in "$REPO"
    [ "$status" -eq 0 ]
    [[ "$output" != *zzfake* ]]
    [[ "$output" == *"origin:  https://"*"github.com/${repo}"* ]]
    # As a rewrite base.
    git config --file "$GIT_CONFIG_GLOBAL" "url.https://${form}${host}.insteadOf" 'git@github-personal:'
    make_repo "git@github-personal:${repo}"
    doctor_in "$REPO"
    git config --file "$GIT_CONFIG_GLOBAL" --unset-all "url.https://${form}${host}.insteadOf"
    [ "$status" -eq 0 ]
    [[ "$output" != *zzfake* ]]
    [[ "$output" == *"rewrite: https://"*"github.com/${repo}"* ]]
    # As a pushurl beside a fetch URL with no credential.
    make_repo "https://github.com/${repo}"
    git -C "$REPO" config remote.origin.pushurl "https://${form}${host}${repo}"
    doctor_in "$REPO"
    [ "$status" -eq 0 ]
    [[ "$output" != *zzfake* ]]
    [[ "$output" == *$'\nvia:     push\n'* ]]
  done
}

@test "git-doctor: a raw @ in a URL password ends the user where git ends it" {
  local host="@""github.com/" repo="octo-personal/some-repo.git"
  make_repo "https://some-acct:zzfake1@zzfake2${host}${repo}"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *zzfake* ]]
  [[ "$output" == *"origin:  https://some-acct${host}${repo}"* ]]
  [[ "$output" == *"https:   the URL carries its own credential (user 'some-acct'), so git does not ask the credential helper"* ]]
  # A raw / ends the host for git, so no credential path is claimed.
  make_repo "https://some-acct:zzfake1/zzfake2${host}${repo}"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *zzfake* ]]
  [[ "$output" == *"origin:  https://some-acct${host}${repo}"* ]]
  [[ "$output" == *"https:   git ends the host at the first '/', '?' or '#', and in this URL one comes before the '@' (a raw one in the password): percent-encode it"* ]]
  [[ "$output" != *"credential helper"* ]]
}

@test "git-doctor: an @ in the path is not a user, and a port is not a password" {
  # Joined at run time: a name, an @ and a dotted word in a tracked file is an
  # email address to tests/no-secrets.bats.
  make_repo "https://github.com/octo-personal/some-repo@""v1.git"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"origin:  https://github.com/octo-personal/some-repo@""v1.git"* ]]
  [[ "$output" == *"https:   pushes authenticate via credential helper as 'personal-acct'"* ]]
  make_repo "https://example.test:8443/octo-personal/some-repo@""v1.git"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"origin:  https://example.test:8443/octo-personal/some-repo@""v1.git"* ]]
}

@test "git-doctor: fetch and push that differ only by a password are traced separately" {
  local host="@""github.com/" repo="octo-personal/some-repo.git"
  local own="the URL carries its own credential (user 'some-acct'), so git does not ask the credential helper"
  # The password is on the push URL only.
  make_repo "https://some-acct${host}${repo}"
  git -C "$REPO" config remote.origin.pushurl "https://some-acct:zzfake1${host}${repo}"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *zzfake* ]]
  [[ "$output" == *$'\nvia:     fetch\nhttps:   fetches authenticate via credential helper as \'some-acct\''* ]]
  [[ "$output" == *$'\nvia:     push\nhttps:   '"$own"* ]]
  # And on the fetch URL only.
  make_repo "https://some-acct:zzfake1${host}${repo}"
  git -C "$REPO" config remote.origin.pushurl "https://some-acct${host}${repo}"
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *zzfake* ]]
  [[ "$output" == *$'\nvia:     fetch\nhttps:   '"$own"* ]]
  [[ "$output" == *$'\nvia:     push\nhttps:   pushes authenticate via credential helper as \'some-acct\''* ]]
}

@test "git-doctor: a login with an underscore, or of 39 characters, prints as itself" {
  local host="@""github.com/" repo="octo-personal/some-repo.git" u
  for u in "some_acct" "$(printf 'a%.0s' {1..39})"; do
    make_repo "https://${u}${host}${repo}"
    doctor_in "$REPO"
    [ "$status" -eq 0 ]
    [[ "$output" == *"origin:  https://${u}${host}${repo}"* ]]
    [[ "$output" == *"https:   pushes authenticate via credential helper as '${u}'"* ]]
  done
}

@test "git-doctor: a URL under another owner is traced with that owner's account and key" {
  local pinned='ssh:     git@github.com via git-ssh-pinned ->'
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-other.username other-acct
  git config --file "$GIT_CONFIG_GLOBAL" core.sshCommand '$HOME/bin/git-ssh-pinned'
  mkdir -p "$HOME/bin" "$HOME/.ssh"
  cp "$BATS_TEST_DIRNAME/../bin/executable_git-ssh-pinned" "$HOME/bin/git-ssh-pinned"; chmod +x "$HOME/bin/git-ssh-pinned"
  : > "$HOME/.ssh/id_personal.pub"; : > "$HOME/.ssh/id_other.pub"; : > "$HOME/.ssh/id_side.pub"
  git config --file "$GIT_CONFIG_GLOBAL" identity.personal-acct.sshkey '~/.ssh/id_personal.pub'
  git config --file "$GIT_CONFIG_GLOBAL" identity.other-acct.sshkey '~/.ssh/id_other.pub'

  # Fetch over https from one owner, push over ssh to another (a fork): each
  # trace names the account of the owner in its own URL, as git-ssh-pinned and
  # git's credential.<url>.username lookup do. The account line stays origin's.
  make_repo 'https://github.com/octo-other/some-repo.git'
  git -C "$REPO" config remote.origin.pushurl 'git@github.com:octo-personal/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"account: other-acct"* ]]
  [[ "$output" == *$'\nvia:     fetch\nhttps:   fetches authenticate via credential helper as \'other-acct\''* ]]
  [[ "$output" == *$'\nvia:     push\n'"$pinned key ~/.ssh/id_personal.pub (identity.personal-acct.sshkey), IdentitiesOnly"* ]]

  # The other way round.
  make_repo 'git@github.com:octo-personal/some-repo.git'
  git -C "$REPO" config remote.origin.pushurl 'https://github.com/octo-other/some-repo.git'
  doctor_in "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"account: personal-acct"* ]]
  [[ "$output" == *$'\nvia:     fetch\n'"$pinned key ~/.ssh/id_personal.pub (identity.personal-acct.sshkey), IdentitiesOnly"* ]]
  [[ "$output" == *$'\nvia:     push\nhttps:   pushes authenticate via credential helper as \'other-acct\''* ]]

  # An insteadOf rewrite that changes the owner, with no separate push URL.
  git config --file "$GIT_CONFIG_GLOBAL" 'url.https://github.com/octo-other/.insteadOf' 'git@github-personal:octo-personal/'
  make_repo 'git@github-personal:octo-personal/some-repo.git'
  doctor_in "$REPO"
  git config --file "$GIT_CONFIG_GLOBAL" --unset-all 'url.https://github.com/octo-other/.insteadOf'
  [ "$status" -eq 0 ]
  [[ "$output" == *"account: personal-acct"* ]]
  [[ "$output" == *"https:   pushes authenticate via credential helper as 'other-acct'"* ]]

  # A per-repo key pin is read under the slug of the URL traced, and an
  # unpinned owner on the push side is said to be unpinned.
  git config --file "$GIT_CONFIG_GLOBAL" identity.octo-other/fork.sshkey '~/.ssh/id_side.pub'
  make_repo 'git@github.com:octo-personal/some-repo.git'
  git -C "$REPO" config remote.origin.pushurl 'git@github.com:octo-other/fork.git'
  doctor_in "$REPO"
  [[ "$output" == *$'\nvia:     push\n'"$pinned key ~/.ssh/id_side.pub (identity.octo-other/fork.sshkey (per-repo pin)), IdentitiesOnly"* ]]
  git -C "$REPO" config remote.origin.pushurl 'git@github.com:someone-else/fork.git'
  doctor_in "$REPO"
  [[ "$output" == *$'\nvia:     fetch\n'"$pinned key ~/.ssh/id_personal.pub"* ]]
  [[ "$output" == *$'\nvia:     push\n'"$pinned owner unpinned; the agent picks the key"* ]]
}
