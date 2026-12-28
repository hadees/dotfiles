#!/usr/bin/env bats

# agy_routed in dot_functions decides where the Claude Peers agy pane exists,
# agy_peer is what that pane runs, and agy-doctor traces both. These tests
# source the real functions under zsh against a sandboxed git config and the
# stand-ins of tests/fixtures/agent-peers/bin, so no real agy is run or its
# config touched. All pins are test fixtures (see CLAUDE.md).

bats_require_minimum_version 1.5.0
load helpers/agent-peers

setup() {
  # pinned before HOME is faked: an asdf shim resolves nothing under it
  REAL_PYTHON3="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null || true)"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset CODEX_HOME CLAUDE_PEER_AGENT CLAUDE_PEER_AGENT_WAIT POSTBOX_AGENT_NAME POSTBOX_AGENT_KIND
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-account

  agent_peers_stubs
  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
  STUB="$BATS_TEST_TMPDIR/stub"

  REPO="$BATS_TEST_TMPDIR/repo"
  git init -q "$REPO"
  git -C "$REPO" remote add origin https://github.com/octo-personal/thing.git
  # the agent's tree is a worktree of $REPO, as claude-peer makes it
  TREE="$REPO/.claude/worktrees/agy"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$REPO" worktree add -q --detach "$TREE"
  printf '%s\n' "$TREE" >"$STUB/agent-tree.path"
}

# agy.account set to the account of $REPO
routed() {
  git config --file "$GIT_CONFIG_GLOBAL" agy.account personal-account
}

# in_repo <zsh code>: run it in $REPO with the functions sourced
in_repo() {
  run zsh -c "source '$DOTFUNCTIONS'; cd '$REPO'; $1"
}

# pty_in_repo <typed> <zsh code>: the same on a pseudo-terminal, for the picker
pty_in_repo() {
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  printf "source '%s'; cd '%s'; %s; print rc=\$?\n" "$DOTFUNCTIONS" "$REPO" "$2" \
    >"$BATS_TEST_TMPDIR/pty-inner.zsh"
  run "$REAL_PYTHON3" -c '
import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp("zsh", ["zsh", sys.argv[1]])
os.write(fd, sys.argv[2].encode())
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    sys.stdout.buffer.write(data)
os.waitpid(pid, 0)
' "$BATS_TEST_TMPDIR/pty-inner.zsh" "$1"
}

PEER_NONE="claude-peer: agy is not for this account; plain shell (agy-doctor explains)"
PROMPT="agy: Return starts agy here, c continues the last conversation, q leaves a shell"

@test "agy_routed: agy.account unset routes nowhere, with or without an account for the cwd" {
  in_repo agy_routed
  [ "$status" -eq 1 ]
  git -C "$REPO" remote remove origin
  in_repo agy_routed
  [ "$status" -eq 1 ]
}

@test "agy_routed: only the account agy.account names" {
  routed
  in_repo agy_routed
  [ "$status" -eq 0 ]
  git config --file "$GIT_CONFIG_GLOBAL" agy.account other-account
  in_repo agy_routed
  [ "$status" -eq 1 ]
}

@test "agy_routed: the pin agy.peer=true opens a repo the account does not" {
  git -C "$REPO" config agy.peer true
  in_repo agy_routed
  [ "$status" -eq 0 ]
}

@test "agy_routed: the pin agy.peer=false, or anything but true, closes a repo the account opens" {
  routed
  for v in false flase; do
    git -C "$REPO" config agy.peer "$v"
    in_repo agy_routed
    [ "$status" -eq 1 ]
  done
}

@test "agy_peer: an unrouted repository is one line and a plain shell, nothing run" {
  CLAUDE_PEER_AGENT_WAIT=1 in_repo agy_peer
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  [ ! -e "$STUB/agy.calls" ]
  [ ! -e "$STUB/claude-peer.calls" ]
  [ ! -e "$STUB/postbox-agent.calls" ]
}

@test "agy_peer: one fresh run in the agent's tree, recorded with no --home, nothing left in the pane's shell" {
  routed
  CLAUDE_PEER_AGENT=agy in_repo \
    'agy_peer; print -r -- "pid=$$ name=${POSTBOX_AGENT_NAME-unset} kind=${POSTBOX_AGENT_KIND-unset}"'
  [ "$status" -eq 0 ]
  pid=${output#pid=}
  pid=${pid%% *}
  [ "$output" = "pid=$pid name=unset kind=unset" ]
  [ "$(cat "$STUB/agy.calls")" = "" ]
  [ "$(cat "$STUB/agy.env")" = "CLAUDE_PEER_AGENT=agy POSTBOX_AGENT_NAME=QuietFox POSTBOX_AGENT_KIND=agy CODEX_HOME=" ]
  [ "$(cat "$STUB/claude-peer.calls")" = "agent-tree agy --fresh --pid $pid
agent-tree agy --release --pid $pid" ]
  [ "$(cat "$STUB/postbox-agent.calls")" = "open agy --dir $TREE --pid $pid $TREE
close QuietFox --pid $pid" ]
}

@test "agy_peer: waiting without a terminal asks in words: Return starts, c is agy --continue, q leaves" {
  routed
  CLAUDE_PEER_AGENT_WAIT=1 in_repo agy_peer <<<$'\nc\nx\nq'
  [ "$status" -eq 0 ]
  [ "$(grep -cxF "$PROMPT" <<<"$output")" -eq 4 ]
  [ "$(cat "$STUB/agy.calls")" = $'\n--continue' ]
  grep -q '^agent-tree agy --pid ' "$STUB/claude-peer.calls"
}

@test "agy_peer: on a terminal the picker chooses: fresh, continue, shell" {
  routed
  printf '0\n4\n1\n' >"$STUB/pick.rc"
  CLAUDE_PEER_AGENT_WAIT=1 pty_in_repo '' agy_peer
  [[ "$output" == *"rc=0"* ]]
  [[ "$output" != *"Return starts agy"* ]]
  [ "$(cat "$STUB/agy.calls")" = $'\n--continue' ]
  [ "$(grep -c '^art --agent agy --pick$' "$STUB/claude-peer.calls")" -eq 3 ]
}

@test "agy-doctor: a routed repo names the agy peer and its postbox name" {
  routed
  in_repo agy-doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrapper: <none — agy is not wrapped>"* ]]
  [[ "$output" == *"defined: ok"* ]]
  [[ "$output" == *"account: personal-account"* ]]
  [[ "$output" == *"agy.account: personal-account"* ]]
  [[ "$output" == *"peer:    agy (what the Claude Peers agy peer runs here)"* ]]
  [[ "$output" == *"postbox: QuietFox"* ]]
  [ ! -e "$STUB/agy.calls" ]
}

@test "agy-doctor: an unrouted and a pinned-off repo are plain shells, and say why" {
  in_repo agy-doctor
  [[ "$output" == *"agy.account: <not set"* ]]
  [[ "$output" == *"peer:    plain shell (agy is not for this account)"* ]]
  routed
  git -C "$REPO" config agy.peer false
  in_repo agy-doctor
  [[ "$output" == *"peer:    plain shell (agy.peer=false)"* ]]
}
