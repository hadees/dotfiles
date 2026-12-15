#!/usr/bin/env bats

# The claude-gh shim (dot_local/libexec/claude-gh/) is a `gh` that claude()
# puts first on a session's PATH, so a script gets the account gh() picks from
# the credential pins. The real dot_functions is deployed to a fake HOME, the
# shim first on PATH ahead of a stub gh that records every call; all pins are
# fixtures (see CLAUDE.md). The PATH entry itself is tested in
# tests/claude-profiles.bats.

bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset GH_TOKEN GH_REPO GH_ISSUE_STAMP GH_PRIVATE_CHECK GH_STUB_EXIT CLAUDE_CODE_SESSION_ID
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  SHIMDIR="$HOME/.local/libexec/claude-gh"
  mkdir -p "$SHIMDIR" "$BATS_TEST_TMPDIR/bin"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/claude-gh/executable_gh" "$SHIMDIR/gh"
  cp "$BATS_TEST_DIRNAME/../dot_functions" "$HOME/.functions"
  chmod +x "$SHIMDIR/gh"

  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-work-org.username work-acct
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-acct
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

  # Stub gh: answers the token lookup, logs every call, and otherwise reports
  # the GH_TOKEN it was given. `cat` echoes stdin; GH_STUB_EXIT sets the status.
  CALLS="$BATS_TEST_TMPDIR/calls"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<STUB
#!/bin/sh
echo "\$*" >> "$CALLS"
if [ "\$1" = auth ] && [ "\$2" = token ] && [ "\$3" = --user ]; then echo "tok-\$4"; exit 0; fi
if [ "\$1" = cat ]; then cat; exit 0; fi
echo "GH_TOKEN=\${GH_TOKEN-UNSET} args: \$*"
exit "\${GH_STUB_EXIT:-0}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  # The shim first, as claude() leaves it; git and zsh from the system dirs.
  export PATH="$SHIMDIR:$BATS_TEST_TMPDIR/bin:$PATH"
}

# A repo whose origin is $1; prints its path.
make_repo() {
  local repo="$BATS_TEST_TMPDIR/repo"
  git init -q "$repo"
  git -C "$repo" remote add origin "$1"
  echo "$repo"
}

@test "claude-gh: the cwd origin's pin gives the real gh that login's token" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  run gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=tok-work-acct args: pr list" ]
}

@test "claude-gh: --repo owner/x outranks the cwd's origin" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  cd "$repo"
  run gh pr list --repo octo-work-org/other
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=tok-work-acct args: pr list --repo octo-work-org/other" ]
}

@test "claude-gh: a preset GH_TOKEN passes straight through, no lookup" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  GH_TOKEN=mine run gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=mine args: pr list" ]
  [ "$(cat "$CALLS")" = "pr list" ]
}

@test "claude-gh: an unpinned owner gets no token" {
  repo=$(make_repo 'git@github.com:somebody-else/some-repo.git')
  cd "$repo"
  run gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
}

@test "claude-gh: no readable ~/.functions passes straight through" {
  rm "$HOME/.functions"
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  run gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
}

@test "claude-gh: it never calls itself, though it is first on PATH" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  run gh pr list
  [ "$status" -eq 0 ]
  # The token lookup and the call itself, each once, both by the stub.
  [ "$(wc -l < "$CALLS" | tr -d ' ')" -eq 2 ]
}

@test "claude-gh: auth subcommands pass through with no token" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  run gh auth status
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=UNSET args: auth status" ]
}

@test "claude-gh: CLAUDECODE set still runs none of gh()'s session guards" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  # In a pinned owner's repo, gh() with CLAUDECODE would ask `gh api` for the
  # repository's visibility first; here the stub sees only the create.
  CLAUDECODE=1 run gh issue create --title t --body b
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=tok-work-acct args: issue create --title t --body b" ]
  ! grep -q '^api' "$CALLS"
}

@test "claude-gh: the real gh's exit status and stdin pass through" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  run sh -c 'printf hello | gh cat'
  [ "$status" -eq 0 ]
  [ "$output" = "hello" ]
  GH_STUB_EXIT=7 run gh pr list
  [ "$status" -eq 7 ]
  GH_TOKEN=mine GH_STUB_EXIT=9 run gh pr list
  [ "$status" -eq 9 ]
}

@test "claude-gh: no gh other than itself on PATH prints a message and exits 127" {
  rm "$BATS_TEST_TMPDIR/bin/gh"
  run -127 --separate-stderr env PATH="$SHIMDIR:/usr/bin:/bin" "$SHIMDIR/gh" pr list
  [ "$output" = "" ]
  [ "$stderr" = "claude-gh: no gh on PATH" ]
}
