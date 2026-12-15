#!/usr/bin/env bats

# The claude-gh shim (dot_local/libexec/claude-gh/) is a `gh` that claude()
# puts first on a session's PATH, so a script gets the account gh() picks from
# the credential pins. The shim and its pin helper are deployed to a fake
# HOME, the shim first on PATH ahead of a stub gh that records every call; all
# pins are fixtures (see CLAUDE.md). gh() carries its own lookup and calls
# neither, so the "parity" test checks the two agree. The PATH entry itself is
# tested in tests/claude-profiles.bats.

bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset GH_TOKEN GITHUB_TOKEN GH_PIN_CHECKED GH_REPO GH_ISSUE_STAMP GH_PRIVATE_CHECK GH_STUB_EXIT CLAUDE_CODE_SESSION_ID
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

  # Stub gh: answers the token lookup (GH_STUB_NO_TOKEN: it has none), logs
  # every call, and otherwise reports the GH_TOKEN it was given. `cat` echoes
  # stdin; GH_STUB_EXIT sets the status.
  CALLS="$BATS_TEST_TMPDIR/calls"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<STUB
#!/bin/sh
echo "\$*" >> "$CALLS"
if [ "\$1" = auth ] && [ "\$2" = token ] && [ "\$3" = --user ]; then
  [ -z "\${GH_STUB_NO_TOKEN-}" ] || exit 1
  echo "tok-\$4"; exit 0
fi
if [ "\$1" = cat ]; then cat; exit 0; fi
echo "GH_TOKEN=\${GH_TOKEN-UNSET} args: \$*"
exit "\${GH_STUB_EXIT:-0}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  # The shim first, as claude() leaves it; git and zsh from the system dirs.
  export PATH="$SHIMDIR:$BATS_TEST_TMPDIR/bin:$PATH"
  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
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
  run zsh -c "source '$DOTFUNCTIONS'; cd '$1'; git_origin_slug \"\${@:2}\"" zsh "$@"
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

# gh() calls nothing under ~/.local/libexec, so a missing or broken helper
# costs the shell neither its account nor its guards.
@test "without the helper: gh() pins the account and keeps its session guards" {
  rm "$HOME/.local/libexec/gh-pin/gh-pin-token"
  git config --file "$GIT_CONFIG_GLOBAL" gh.octo-work-org.issue-stamp true
  repo=$(make_repo 'git@github.com:octo-work-org/r.git')
  run --separate-stderr zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; gh pr list"
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=tok-work-acct args: pr list" ]
  [ "$stderr" = "" ] || { echo "stderr: $stderr"; false; }
  : > "$CALLS"
  CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=test-session run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; gh issue create --title t --body b"
  [ "$status" -eq 64 ]
  ! grep -q '^issue create' "$CALLS" || { echo 'the unstamped create ran'; false; }
}

# The account pick exists twice: in gh() and in the shim's helper. Each row is
# the token expected, an origin and a command line; gh() (no shim on PATH) and
# the shim (no function) must both give the stub that token.
@test "parity: gh() and the shim pick the same token for every argument and origin shape" {
  work='git@github.com:octo-work-org/some-repo.git'
  mine='git@github.com:octo-personal/some-repo.git'
  while IFS='|' read -r want origin line; do
    [ -n "$want" ] || continue
    repo=$(make_repo "$origin")
    mkdir -p "$repo/notes/octo-work-org"
    touch "$repo/notes/octo-work-org/x.md"
    cd "$repo"
    run env -u CLAUDECODE PATH="${PATH#"$SHIMDIR:"}" zsh -c "source '$DOTFUNCTIONS'; gh $line"
    fn=$output
    run zsh -c "gh $line"
    [ "$fn" = "$output" ] || { echo "$origin | gh $line: gh() -> $fn, shim -> $output"; false; }
    [[ "$output" == "GH_TOKEN=$want args: "* ]] || { echo "$origin | gh $line -> $output, wanted $want"; false; }
  done <<CASES
tok-work-acct|$work|pr list
tok-personal-acct|$mine|pr list
tok-work-acct|https://github.com/OCTO-WORK-ORG/r.git|pr list
tok-work-acct|github-alias:octo-work-org/r|pr list
UNSET|git@github.com:somebody-else/some-repo.git|pr list
UNSET|git@github.com:somebody-else/octo-work-org.git|pr list
UNSET|/some/local/path.git|pr list
tok-work-acct|$mine|repo list octo-work-org
tok-work-acct|$mine|api orgs/octo-work-org
tok-work-acct|$mine|api /repos/Octo-Work-Org/r
tok-work-acct|$mine|pr list --repo octo-work-org/other
tok-work-acct|$mine|pr list -R github-alias:octo-work-org/r.git
tok-work-acct|$mine|pr view https://github.com/octo-work-org/r/pull/3
tok-personal-acct|$mine|issue list --search octo-work-org
tok-personal-acct|$mine|issue list --search=octo-work-org
tok-personal-acct|$mine|issue list --label octo-work-org
tok-personal-acct|$mine|search issues 'bug in octo-work-org/r'
tok-personal-acct|$mine|gist create notes/octo-work-org/x.md
tok-personal-acct|$mine|gist create ./notes/octo-work-org/missing.md
UNSET|$work|auth status
CASES
}

# In a session `command gh` inside gh() finds the shim. gh() has already
# looked, and says so with GH_PIN_CHECKED, so the stub is asked for a token
# once and the warning prints once.
@test "gh() typed in a session: the shim it reaches does not look again" {
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  GH_STUB_NO_TOKEN=1 run --separate-stderr zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; gh pr list"
  [ "$status" -eq 0 ]
  [ "$output" = "GH_TOKEN=UNSET args: pr list" ]
  [ "$stderr" = "gh: no token for pinned account 'work-acct'; running as the active account" ] || { echo "stderr: $stderr"; false; }
  [ "$(cat "$CALLS")" = $'auth token --user work-acct\npr list' ]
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
