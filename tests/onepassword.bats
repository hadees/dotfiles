#!/usr/bin/env bats

# onepassword-doctor in dot_functions reports the three connections 1Password
# reaches this machine over — the op CLI's session, the SSH agent ssh/git will
# use, and op-ssh-sign — plus whether ~/.extra hides a routed token and
# whether the .claude/skills/onepassword notes were written against the
# software installed here. Sandboxed HOME and PATH; op, ssh, and ssh-add are
# stubs, so no vault, agent, or network is touched.
#
# The app bundle lives at an absolute path that cannot be stubbed, so the
# app: line asserts the label and the shape rather than a fixed verdict: the
# same tests have to pass on a mac with 1Password installed and on a Linux CI
# runner without it. op-ssh-sign is stubbed through ONEPASSWORD_OP_SSH_SIGN,
# so every branch of the signer: line runs on every host. The doctor runs from
# a directory outside any repository, so a clone's own signing config never
# overrides the fixture. All names here are fixtures — no real account, vault,
# or item may appear (see CLAUDE.md).

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset CLAUDECODE

  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"

  # The stamp shipped with the skill, so the fixture and the real thing can
  # never drift apart in what they claim the format is.
  REAL_STAMP="$BATS_TEST_DIRNAME/../.claude/skills/onepassword/VERSIONS"
  STAMP="$BATS_TEST_TMPDIR/VERSIONS"
}

# Run onepassword-doctor with $BIN first on PATH and the version helpers
# pinned to $1 (op) and $2 (app), so the skill: line is exercised without
# depending on what this machine happens to have installed.
doctor_with_versions() {
  run zsh -c "
    cd '$BATS_TEST_TMPDIR'
    export GIT_CEILING_DIRECTORIES='$BATS_TEST_TMPDIR'
    PATH='$BIN':\$PATH
    source '$DOTFUNCTIONS'
    onepassword_cli_version() { print -r -- '$1' }
    onepassword_app_version() { print -r -- '$2' }
    ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor
  "
}

stub() {
  printf '#!/bin/sh\n%s\n' "$2" > "$BIN/$1"
  chmod +x "$BIN/$1"
}

# --- The stamp file --------------------------------------------------------

@test "the skill ships a stamp naming both components" {
  [ -r "$REAL_STAMP" ]
  run awk '$1 == "op" {print $2}' "$REAL_STAMP"
  [[ "$output" == *.*.* ]]
  run awk '$1 == "app" {print $2}' "$REAL_STAMP"
  [[ "$output" == *.*.* ]]
}

@test "onepassword_stamp_file: the override wins, then the pinned source dir" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  run zsh -c "source '$DOTFUNCTIONS'; ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword_stamp_file"
  [ "$status" -eq 0 ]
  [ "$output" = "$STAMP" ]

  # An override pointing at nothing falls through to the next candidate.
  local pinned="$HOME/code/dotfiles/.claude/skills/onepassword"
  mkdir -p "$pinned"
  printf 'op 9.9.9\napp 9.9.9\n' > "$pinned/VERSIONS"
  run zsh -c "source '$DOTFUNCTIONS'; ONEPASSWORD_SKILL_STAMP='$BATS_TEST_TMPDIR/absent' onepassword_stamp_file"
  [ "$status" -eq 0 ]
  [ "$output" = "$pinned/VERSIONS" ]
}

@test "onepassword_stamp_file: no stamp anywhere returns 1 and prints nothing" {
  run zsh -c "PATH='$BIN'; source '$DOTFUNCTIONS'; ONEPASSWORD_SKILL_STAMP= onepassword_stamp_file"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

# --- The version nudge -----------------------------------------------------

@test "skill: matching versions report no drift" {
  printf 'op 2.39.0\napp 8.12.33\n' > "$STAMP"
  doctor_with_versions 2.39.0 8.12.33
  [ "$status" -eq 0 ]
  [[ "$output" == *"skill:   written against op 2.39.0 / app 8.12.33 — matches what is installed"* ]]
  [[ "$output" != *"refresh it"* ]]
}

@test "skill: a newer op nudges and names both the stamp and the install" {
  printf 'op 2.39.0\napp 8.12.33\n' > "$STAMP"
  doctor_with_versions 2.41.0 8.12.33
  [ "$status" -eq 0 ]
  [[ "$output" == *"written against op 2.39.0 / app 8.12.33"* ]]
  [[ "$output" == *"installed is op 2.41.0 / app 8.12.33"* ]]
  [[ "$output" == *"refresh it (${STAMP%/*})"* ]]
}

@test "skill: a newer app nudges too" {
  printf 'op 2.39.0\napp 8.12.33\n' > "$STAMP"
  doctor_with_versions 2.39.0 8.13.4
  [[ "$output" == *"installed is op 2.39.0 / app 8.13.4"* ]]
  [[ "$output" == *"refresh it"* ]]
}

@test "skill: an unreadable install version is reported, not silently matched" {
  printf 'op 2.39.0\napp 8.12.33\n' > "$STAMP"
  run zsh -c "
    PATH='$BIN':\$PATH
    source '$DOTFUNCTIONS'
    onepassword_cli_version() { return 1 }
    onepassword_app_version() { return 1 }
    ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor
  "
  [[ "$output" == *"installed is op unknown / app unknown"* ]]
  [[ "$output" == *"refresh it"* ]]
}

@test "skill: no stamp reachable is stated plainly and is not an error" {
  run zsh -c "
    PATH='$BIN'
    source '$DOTFUNCTIONS'
    ONEPASSWORD_SKILL_STAMP= onepassword-doctor
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"skill:   no version stamp reachable"* ]]
}

# --- The three connections -------------------------------------------------

@test "cli: a signed-out op is called out with the remedy" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  stub op 'exit 1'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"cli:     NOT signed in — run: op signin"* ]]
}

@test "cli: a settings file macOS blocks points at Full Disk Access, not op signin" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  stub op 'exit 1'
  run zsh -c "
    PATH='$BIN':\$PATH
    source '$DOTFUNCTIONS'
    onepassword_settings_blocked() { return 0 }
    ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor
  "
  [[ "$output" == *"cli:     NOT signed in — macOS blocks this terminal"*"Full Disk Access"* ]]
  [[ "$output" != *"run: op signin"* ]]
}

@test "settings blocked: only macOS's refusal counts, not a missing file or a file mode" {
  run zsh -c "source '$DOTFUNCTIONS'; ONEPASSWORD_SETTINGS_FILE='$BATS_TEST_TMPDIR/none' onepassword_settings_blocked"
  [ "$status" -ne 0 ]
  [ "$(id -u)" -ne 0 ] || skip "root reads a mode-000 file"
  : > "$BATS_TEST_TMPDIR/settings.json"
  chmod 000 "$BATS_TEST_TMPDIR/settings.json"
  run zsh -c "source '$DOTFUNCTIONS'; ONEPASSWORD_SETTINGS_FILE='$BATS_TEST_TMPDIR/settings.json' onepassword_settings_blocked"
  [ "$status" -ne 0 ]
}

@test "settings blocked: a sandbox read refusal counts (macOS only)" {
  command -v sandbox-exec >/dev/null || skip "no sandbox-exec"
  : > "$BATS_TEST_TMPDIR/settings.json"
  # The sandbox matches the resolved path (/var is a link to /private/var).
  local real; real="$(cd "$BATS_TEST_TMPDIR" && pwd -P)/settings.json"
  run sandbox-exec -p "(version 1)(allow default)(deny file-read-data (literal \"$real\"))" \
    zsh -c "source '$DOTFUNCTIONS'; ONEPASSWORD_SETTINGS_FILE='$BATS_TEST_TMPDIR/settings.json' onepassword_settings_blocked"
  [ "$status" -eq 0 ]
}

@test "cli: a signed-in op says so, and no op at all is not an error" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  stub op 'exit 0'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"cli:     signed in"* ]]

  # PATH without any op: the line degrades instead of the doctor dying.
  run zsh -c "PATH=/usr/bin:/bin; source '$DOTFUNCTIONS'; ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cli:     no op on PATH"* ]]
  [[ "$output" == *"binary:  NOT FOUND on PATH"* ]]
}

@test "agent: the IdentityAgent ssh resolves is reported, present or missing" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  local sock="$BATS_TEST_TMPDIR/agent.sock"
  stub ssh "echo 'identityagent $sock'"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"agent:   $sock — MISSING"* ]]

  # With a real socket there, it reports it as present. zsh can make one.
  zsh -c "zmodload zsh/net/socket && zsocket -l '$sock'" 2>/dev/null || skip "no zsh/net/socket"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"agent:   $sock (socket present)"* ]]
}

@test "agent: no IdentityAgent in ssh_config says ssh falls back to the env" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  stub ssh 'echo "hostname example.com"'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"agent:   no IdentityAgent in ssh_config"* ]]
}

@test "ssh-add is reported separately from the agent, since it reads neither" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  stub ssh 'echo "identityagent /nonexistent/agent.sock"'
  stub ssh-add 'echo "256 SHA256:aaaa key-one (ED25519)"; echo "256 SHA256:bbbb key-two (ED25519)"; exit 0'
  SSH_AUTH_SOCK=/some/other/agent.sock doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"env:     SSH_AUTH_SOCK=/some/other/agent.sock"* ]]
  [[ "$output" == *"ssh-add: 2 key(s) offered by \$SSH_AUTH_SOCK"* ]]
  # The agent line still reports the socket ssh would use, not ssh-add's.
  [[ "$output" == *"agent:   /nonexistent/agent.sock — MISSING"* ]]

  stub ssh-add 'echo "The agent has no identities."; exit 1'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"ssh-add: none from \$SSH_AUTH_SOCK"* ]]
  [[ "$output" == *"ssh-add never reads ssh_config"* ]]
}

@test "signer: the op-ssh-sign line is always present" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"signer:  "*"op-ssh-sign"* ]]
}

# The app's op-ssh-sign sits at an absolute path, so these tests point the
# doctor at a stub of their own (ONEPASSWORD_OP_SSH_SIGN) and every branch of
# the signer: line runs on every host.
app_signer() {
  mkdir -p "$BATS_TEST_TMPDIR/app"
  stub_at "$BATS_TEST_TMPDIR/app/op-ssh-sign" 'exit 0'
  export ONEPASSWORD_OP_SSH_SIGN="$BATS_TEST_TMPDIR/app/op-ssh-sign"
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
}

stub_at() {
  printf '#!/bin/sh\n%s\n' "$2" > "$1"
  chmod +x "$1"
}

# Signing on, key $1, program $2 (omitted: none). No agent is named: a test
# about the agent names a fixture socket and stubs ssh-add.
signing_on() {
  unset SSH_AUTH_SOCK
  git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign true
  git config --file "$GIT_CONFIG_GLOBAL" gpg.format ssh
  git config --file "$GIT_CONFIG_GLOBAL" user.signingkey "$1"
  if [ -n "${2:-}" ]; then git config --file "$GIT_CONFIG_GLOBAL" gpg.ssh.program "$2"; fi
}

@test "signer: through the app, a commit waits while it is locked" {
  app_signer
  mkdir -p "$HOME/.ssh"; printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  signing_on "$HOME/.ssh/id_fixture.pub" "$ONEPASSWORD_OP_SSH_SIGN"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"signer:  $ONEPASSWORD_OP_SSH_SIGN (present; git here signs through it, so a commit waits while the app is locked)"* ]]
}

@test "signer: an on-disk key that loads takes the app out of the path" {
  app_signer
  mkdir -p "$HOME/.ssh"; printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  mkdir -p "$BATS_TEST_TMPDIR/keygen"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" 'exit 0'
  signing_on "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/keygen/ssh-keygen"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here signs with $BATS_TEST_TMPDIR/keygen/ssh-keygen instead, so a locked app does not stop a commit"* ]]
}

@test "signer: ssh-keygen with a selector or a literal key still depends on the agent" {
  app_signer
  mkdir -p "$HOME/.ssh"; printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  signing_on "$HOME/.ssh/id_fixture.pub" /usr/bin/ssh-keygen
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here signs with /usr/bin/ssh-keygen, but its key is not a private key on disk that loads unattended"* ]]
  [[ "$output" == *"so a locked app can still stop a commit"* ]]
  [[ "$output" != *"does not stop a commit"* ]]
  signing_on "key::ssh-ed25519 AAAAfake" /usr/bin/ssh-keygen
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"so a locked app can still stop a commit"* ]]
  [[ "$output" != *"does not stop a commit"* ]]
}

@test "signer: a private key that does not load does not take the app out either" {
  app_signer
  mkdir -p "$HOME/.ssh" "$BATS_TEST_TMPDIR/keygen"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" 'exit 1'
  signing_on "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/keygen/ssh-keygen"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" != *"does not stop a commit"* ]]
  [[ "$output" == *"so a locked app can still stop a commit"* ]]
}

@test "signer: a passphrase-protected on-disk key under op-ssh-sign is a MISMATCH here too" {
  app_signer
  mkdir -p "$HOME/.ssh" "$BATS_TEST_TMPDIR/keygen"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" 'exit 1'
  PATH="$BATS_TEST_TMPDIR/keygen:$PATH"
  signing_on "$HOME/.ssh/id_fixture" "$ONEPASSWORD_OP_SSH_SIGN"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here points it at an on-disk key it cannot sign with: git-doctor says MISMATCH"* ]]
  [[ "$output" != *"waits while the app is locked"* ]]
}

@test "signer: ssh-keygen with a .pub and its private key beside it does not wait on the app" {
  app_signer
  mkdir -p "$HOME/.ssh" "$BATS_TEST_TMPDIR/keygen"
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" 'exit 0'
  signing_on "$HOME/.ssh/id_fixture.pub" "$BATS_TEST_TMPDIR/keygen/ssh-keygen"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"so a locked app does not stop a commit"* ]]
  # With no private key beside it the same .pub is a selector again.
  rm "$HOME/.ssh/id_fixture"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"so a locked app can still stop a commit"* ]]
}

@test "signer: no gpg.ssh.program names none and leaves the verdict to git-doctor" {
  app_signer
  signing_on "key::ssh-ed25519 AAAAfake"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here names no gpg.ssh.program: git-doctor says what signs"* ]]
}

@test "signer: a format other than ssh never signs through the app" {
  app_signer
  mkdir -p "$HOME/.ssh"; printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  signing_on "$HOME/.ssh/id_fixture.pub" "$ONEPASSWORD_OP_SSH_SIGN"
  # gpg.ssh.program is set, but git reads it for the ssh format alone.
  git config --file "$GIT_CONFIG_GLOBAL" gpg.format openpgp
  git config --file "$GIT_CONFIG_GLOBAL" gpg.program /fixture/gpg
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"(present; git here signs in the openpgp format with /fixture/gpg, not through it)"* ]]
  [[ "$output" != *"waits while the app is locked"* ]]
  # No gpg.format at all is openpgp too.
  git config --file "$GIT_CONFIG_GLOBAL" --unset gpg.format
  git config --file "$GIT_CONFIG_GLOBAL" --unset gpg.program
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"(present; git here signs in the openpgp format, not through it)"* ]]
}

@test "signer: under ssh, gpg.program is not what signs" {
  app_signer
  mkdir -p "$HOME/.ssh"
  printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub ssh-keygen 'exit 0'
  signing_on "$HOME/.ssh/id_fixture.pub"
  git config --file "$GIT_CONFIG_GLOBAL" gpg.program "$ONEPASSWORD_OP_SSH_SIGN"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here signs with ssh-keygen instead, so a locked app does not stop a commit"* ]]
  [[ "$output" != *"MISMATCH"* ]]
}

@test "signer: an agent holding the on-disk key is asked first, so the app can still be in the path" {
  app_signer
  mkdir -p "$HOME/.ssh" "$BATS_TEST_TMPDIR/keygen"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" '[ "$1" = -l ] && echo "256 SHA256:fixtureAAAA fixture (ED25519)"; exit 0'
  stub ssh-add 'echo "256 SHA256:fixtureAAAA fixture (ED25519)"'
  signing_on "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/keygen/ssh-keygen"
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here signs with $BATS_TEST_TMPDIR/keygen/ssh-keygen, but the agent at \$SSH_AUTH_SOCK holds the signing key and is asked first, so a locked app stops a commit if that agent is 1Password's"* ]]
  [[ "$output" != *"does not stop a commit"* ]]
  # The same key with no agent named signs from the file.
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"so a locked app does not stop a commit"* ]]
}

@test "signer: commit.gpgsign is on in any spelling git takes for true" {
  app_signer
  mkdir -p "$HOME/.ssh"; printf 'ssh-ed25519 AAAAfake fixture\n' > "$HOME/.ssh/id_fixture.pub"
  signing_on "$HOME/.ssh/id_fixture.pub" "$ONEPASSWORD_OP_SSH_SIGN"
  git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign yes
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"git here signs through it, so a commit waits while the app is locked"* ]]
}

@test "signer: with commit.gpgsign off no commit waits on the app" {
  app_signer
  git config --file "$GIT_CONFIG_GLOBAL" gpg.ssh.program "$ONEPASSWORD_OP_SSH_SIGN"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"commit.gpgsign is not on here, so no commit signs through it"* ]]
  [[ "$output" != *"waits while the app is locked"* ]]
}

@test "signer: with commit.gpgsign off the key is not looked at" {
  app_signer
  mkdir -p "$HOME/.ssh" "$BATS_TEST_TMPDIR/keygen"
  printf -- '-----BEGIN FIXTURE-----\n' > "$HOME/.ssh/id_fixture"
  stub_at "$BATS_TEST_TMPDIR/keygen/ssh-keygen" "echo ran >> '$BATS_TEST_TMPDIR/keygen-ran'; exit 0"
  signing_on "$HOME/.ssh/id_fixture" "$BATS_TEST_TMPDIR/keygen/ssh-keygen"
  git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"commit.gpgsign is not on here, so no commit signs through it"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/keygen-ran" ]
  # The same config with signing on does look.
  git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign true
  stub ssh-add 'exit 1'
  SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/agent.sock" doctor_with_versions 1.2.3 4.5.6
  [ -s "$BATS_TEST_TMPDIR/keygen-ran" ]
}

@test "signer: named as the program of a format other than ssh, it is a MISMATCH and no commit waits" {
  app_signer
  signing_on ABCDEF
  git config --file "$GIT_CONFIG_GLOBAL" gpg.format openpgp
  git config --file "$GIT_CONFIG_GLOBAL" gpg.program "$ONEPASSWORD_OP_SSH_SIGN"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"(present; git here names it as the openpgp program, and it makes ssh signatures only: git-doctor says MISMATCH)"* ]]
  [[ "$output" != *"waits while the app is locked"* ]]
}

@test "signer: an absent app is NOT FOUND on a Mac and n/a elsewhere" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  export ONEPASSWORD_OP_SSH_SIGN="$BATS_TEST_TMPDIR/no-such-app/op-ssh-sign"
  stub uname 'echo Darwin'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"signer:  op-ssh-sign NOT FOUND in the app bundle"* ]]
  stub uname 'echo Linux'
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"signer:  n/a — op-ssh-sign is macOS/Windows only"* ]]
}

# --- ~/.extra --------------------------------------------------------------

@test "extra: a routed token is flagged by NAME and its value never printed" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  printf 'export GH_TOKEN=%s\nexport SOME_OTHER=%s\n' \
    "not-a-real-token-abc123" "harmless" > "$HOME/.extra"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"extra:   ~/.extra mentions ROUTED GH_TOKEN"* ]]
  [[ "$output" == *"op run --env-file"* ]]
  # The whole point: the value must never reach the terminal.
  [[ "$output" != *"not-a-real-token-abc123"* ]]
}

@test "extra: several routed names are listed, unrouted ones are not" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  printf 'export CLOUDFLARE_API_TOKEN=x\nexport CLAUDE_CONFIG_DIR=y\nexport EDITOR=vim\n' \
    > "$HOME/.extra"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"ROUTED CLAUDE_CONFIG_DIR, CLOUDFLARE_API_TOKEN"* ]]
  [[ "$output" != *"EDITOR"* ]]
}

@test "extra: a clean or absent ~/.extra says so without alarm" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"extra:   ~/.extra absent"* ]]

  printf 'export EDITOR=vim\n' > "$HOME/.extra"
  doctor_with_versions 1.2.3 4.5.6
  [[ "$output" == *"extra:   ~/.extra present, no routed token names in it"* ]]
  [[ "$output" != *"ROUTED"* ]]
}

# --- House style -----------------------------------------------------------

@test "onepassword-doctor: labels are aligned and it opens with defined:" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  doctor_with_versions 1.2.3 4.5.6
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "defined: ok (7 helpers)" ]]
  # Every line is "<label>:" padded to a common column, like the other doctors.
  run zsh -c "
    PATH='$BIN':\$PATH
    source '$DOTFUNCTIONS'
    onepassword_cli_version() { print -r -- 1.2.3 }
    onepassword_app_version() { print -r -- 4.5.6 }
    ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor \
      | grep -vE '^[a-z-]+:( )+[^ ]' && print BADLINE
  "
  [[ "$output" != *BADLINE* ]]
}

@test "onepassword-doctor: a dropped helper is named before anything using it" {
  printf 'op 1.2.3\napp 4.5.6\n' > "$STAMP"
  run zsh -c "
    PATH='$BIN':\$PATH
    source '$DOTFUNCTIONS'
    unfunction onepassword_stamp_file
    ONEPASSWORD_SKILL_STAMP='$STAMP' onepassword-doctor 2>/dev/null
  "
  [[ "${lines[0]}" == "defined: MISSING onepassword_stamp_file — "* ]]
}
