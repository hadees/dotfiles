#!/usr/bin/env bats

# The claude-gh shim (dot_local/libexec/claude-gh/) is a `gh` that claude()
# puts first on a session's PATH, so a script gets the account gh() picks from
# the credential pins. The shim and the pin helper it shares with gh() are
# deployed to a fake HOME, the shim first on PATH ahead of a stub gh that
# records every call; all pins are fixtures (see CLAUDE.md). The PATH entry
# itself is tested in tests/claude-profiles.bats.

bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset GH_PIN_HELPER GH_TOKEN GITHUB_TOKEN GH_PIN_CHECKED GH_REPO GH_ISSUE_STAMP GH_PRIVATE_CHECK GH_STUB_EXIT CLAUDE_CODE_SESSION_ID
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  SHIMDIR="$HOME/.local/libexec/claude-gh"
  mkdir -p "$SHIMDIR" "$BATS_TEST_TMPDIR/bin"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/claude-gh/executable_gh" "$SHIMDIR/gh"
  mkdir -p "$HOME/.local/libexec/gh-pin"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/gh-pin/executable_gh-pin-token" "$HOME/.local/libexec/gh-pin/gh-pin-token"
  chmod +x "$SHIMDIR/gh" "$HOME/.local/libexec/gh-pin/gh-pin-token"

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
  rm -rf "$repo"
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

@test "claude-gh: no pin helper passes straight through" {
  rm "$HOME/.local/libexec/gh-pin/gh-pin-token"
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

@test "claude-gh: CLAUDECODE set runs none of gh()'s session guards (the shim never calls gh())" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  # In a pinned owner's repo, gh() with CLAUDECODE would ask `gh api` for the
  # repository's visibility first; here the stub sees only the create.
  CLAUDECODE=1 run gh issue create --title t --body b
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=tok-work-acct args: issue create --title t --body b" ]
  ! grep -q '^api' "$CALLS" || { echo 'unexpected API call'; false; }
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
  run -127 --separate-stderr env PATH="$SHIMDIR" "$(command -v zsh)" -f "$SHIMDIR/gh" pr list
  [ "$output" = "" ]
  [ "$stderr" = "claude-gh: no gh on PATH" ]
}

# git_origin_slug in dot_functions and `gh-pin-token slug` parse the same way;
# the shell contract (callers: claude(), the doctors, wrangler, tailnet) is
# tested through the function, and the first test checks the script agrees.
slug_of() {
  run zsh -c "source '$BATS_TEST_DIRNAME/../dot_functions'; cd '$1'; git_origin_slug \"\${@:2}\"" zsh "$@"
}

@test "git_origin_slug: owner/repo, lowercased and .git stripped, from every origin shape" {
  for url in 'git@github.com:Octo-Work-Org/R.git' 'https://github.com/octo-work-org/r/' 'ssh://git@github.com/octo-work-org/r.git' \
    'github-alias:octo-work-org/r.git' 'https://github.com/OCTO-WORK-ORG/r.git' 'git@github.com:octo-work-org/r'; do
    slug_of "$(make_repo "$url")"
    [ "$status" -eq 0 ]
    [ "$output" = "octo-work-org/r" ] || { echo "$url -> $output"; false; }
    run "$HOME/.local/libexec/gh-pin/gh-pin-token" slug "$url"
    [ "$output" = "octo-work-org/r" ] || { echo "gh-pin-token: $url -> $output"; false; }
  done
}

@test "git_origin_slug: a local path and a missing origin print nothing and return 1" {
  slug_of "$(make_repo '/some/local/path.git')"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  git init -q "$BATS_TEST_TMPDIR/bare"
  slug_of "$BATS_TEST_TMPDIR/bare"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "git_origin_slug: an argument is the URL to read instead of the origin" {
  slug_of "$(make_repo 'git@github.com:octo-work-org/r.git')" 'git@github.com:Octo-Personal/Other.git'
  [ "$status" -eq 0 ]
  [ "$output" = "octo-personal/other" ]
  slug_of "$(make_repo 'git@github.com:octo-work-org/r.git')" '/a/local/path'
  [ "$status" -eq 1 ]
}

# setup's pins are why gh() speaks here; the next test takes them away.
@test "without the helper: git_origin_slug still parses, gh() says so where a pin exists, defined_trace names it" {
  rm "$HOME/.local/libexec/gh-pin/gh-pin-token"
  unset GH_PIN_HELPER
  repo=$(make_repo 'git@github.com:octo-work-org/r.git')
  run zsh -c "source '$BATS_TEST_DIRNAME/../dot_functions'; cd '$repo'; git_origin_slug"
  [ "$status" -eq 0 ]
  [ "$output" = "octo-work-org/r" ]
  run --separate-stderr zsh -c "source '$BATS_TEST_DIRNAME/../dot_functions'; cd '$repo'; gh pr list"
  [[ "$stderr" == "gh: "*"gh-pin-token is not deployed, so no account is pinned; run dotfiles" ]]
  run zsh -c "source '$BATS_TEST_DIRNAME/../dot_functions'; defined_trace gh_account_for_cwd gh_issue_target"
  [[ "$output" == "MISSING gh-pin-token — "*"so gh pins no account"* ]]
}

@test "without the helper and with no pins: gh() is plain gh, and says nothing" {
  rm "$HOME/.local/libexec/gh-pin/gh-pin-token"
  unset GH_PIN_HELPER
  repo=$(make_repo 'git@github.com:octo-work-org/r.git')
  : > "$GIT_CONFIG_GLOBAL"
  run --separate-stderr zsh -c "source '$BATS_TEST_DIRNAME/../dot_functions'; cd '$repo'; gh pr list"
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
  [ "$stderr" = "" ] || { echo "stderr: $stderr"; false; }
}

@test "claude-gh: an explicit GITHUB_TOKEN, or GH_PIN_CHECKED from gh(), passes straight through" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  GITHUB_TOKEN=theirs run gh pr list
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
  GH_PIN_CHECKED=1 run gh pr list
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
}

@test "claude-gh: per-call overhead stays far below sourcing ~/.functions" {
  [ -n "${EPOCHREALTIME-}" ] || skip "needs bash 5's EPOCHREALTIME"
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  cd "$repo"
  start=$EPOCHREALTIME
  for _ in 1 2 3 4 5 6 7 8 9 10; do "$BATS_TEST_TMPDIR/bin/gh" pr list >/dev/null; done
  plain=$EPOCHREALTIME
  for _ in 1 2 3 4 5 6 7 8 9 10; do gh pr list >/dev/null; done
  shim=$EPOCHREALTIME
  # Milliseconds per call added by the shim; about 30 on a laptop, so the
  # bound is loose enough for a loaded CI runner and still catches a source.
  over=$(awk -v a="$start" -v b="$plain" -v c="$shim" 'BEGIN { printf "%d", ((c - b) - (b - a)) / 10 * 1000 }')
  echo "overhead ${over} ms per call"
  [ "$over" -lt 250 ]
}
