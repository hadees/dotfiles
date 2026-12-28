#!/usr/bin/env bats

# codex() in dot_functions picks a Codex home per account or per repo,
# codex_peer is what the Claude Peers Codex pane runs, and codex-doctor traces
# both. These tests source the real functions under zsh against a sandboxed
# git config and the stand-ins of tests/fixtures/agent-peers/bin, so no real
# Codex home or agent is touched. All pins are test fixtures (see CLAUDE.md).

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
  TREE="$REPO/.claude/worktrees/codex"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$REPO" worktree add -q --detach "$TREE"
  printf '%s\n' "$TREE" >"$STUB/agent-tree.path"
}

# The account of $REPO mapped to a home that exists; sets CXHOME.
routed() {
  CXHOME="$HOME/codex-fixture"
  mkdir -p "$CXHOME"
  git config --file "$GIT_CONFIG_GLOBAL" codex.home.personal-account "$CXHOME"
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

PEER_NONE="claude-peer: no Codex home for this account; plain shell (codex-doctor explains)"
PROMPT="Codex: Return starts codex here, c continues the last conversation, q leaves a shell"

@test "codex: an unrouted directory passes through, arguments as given" {
  in_repo "codex exec -m some-model 'two words' -- -p"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$STUB/codex.calls")" = "exec -m some-model two words -- -p" ]
  grep -q 'CODEX_HOME=$' "$STUB/codex.env"
}

@test "codex: the account mapping sets CODEX_HOME for the run only, ~ expanded" {
  mkdir -p "$HOME/codex-fixture"
  git config --file "$GIT_CONFIG_GLOBAL" codex.home.personal-account '~/codex-fixture'
  in_repo 'codex resume --last; print -r -- "after=${CODEX_HOME-unset}"'
  [ "$status" -eq 0 ]
  [ "$output" = "after=unset" ]
  [ "$(cat "$STUB/codex.calls")" = "resume --last" ]
  grep -q "CODEX_HOME=$HOME/codex-fixture\$" "$STUB/codex.env"
}

@test "codex: the per-repo pin outranks the account mapping" {
  routed
  mkdir -p "$HOME/codex-pinned"
  git -C "$REPO" config codex.home "$HOME/codex-pinned"
  in_repo codex
  [ "$status" -eq 0 ]
  grep -q "CODEX_HOME=$HOME/codex-pinned\$" "$STUB/codex.env"
}

@test "codex: a home that does not exist is refused, naming the key and the bypass" {
  git config --file "$GIT_CONFIG_GLOBAL" codex.home.personal-account "$HOME/nowhere"
  in_repo codex
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "codex: codex.home.personal-account names $HOME/nowhere, which does not exist"*"(bypass: command codex)" ]]
  [ ! -e "$STUB/codex.calls" ]
}

@test "codex: another CODEX_HOME is refused under a per-repo pin, and replaced under a mapping" {
  routed
  export CODEX_HOME="$HOME/elsewhere"
  in_repo codex
  [ "$status" -eq 0 ]
  grep -q "CODEX_HOME=$CXHOME\$" "$STUB/codex.env"
  rm "$STUB/codex.calls"
  git -C "$REPO" config codex.home "$CXHOME"
  in_repo codex
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODEX_HOME is $HOME/elsewhere"*"(bypass: command codex)" ]]
  [ ! -e "$STUB/codex.calls" ]
  export CODEX_HOME="$CXHOME/"
  in_repo codex
  [ "$status" -eq 0 ]
}

@test "codex_peer: unrouted, or a home that is missing, is one line and a plain shell" {
  in_repo codex_peer
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  git config --file "$GIT_CONFIG_GLOBAL" codex.home.personal-account "$HOME/nowhere"
  CLAUDE_PEER_AGENT_WAIT=1 in_repo codex_peer
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  [ ! -e "$STUB/codex.calls" ]
  [ ! -e "$STUB/claude-peer.calls" ]
}

@test "codex_peer: one fresh run in the agent's tree, recorded in order, nothing left in the pane's shell" {
  routed
  # each stand-in behind a shim that notes the order of the calls
  mkdir -p "$BATS_TEST_TMPDIR/order-bin"
  for t in claude-peer postbox-agent codex; do
    printf '#!/bin/sh\necho "%s ${1-} $(pwd -P)" >>"%s"\nexec "%s" "$@"\n' \
      "$t" "$BATS_TEST_TMPDIR/order" "$AGENT_PEERS_BIN/$t" >"$BATS_TEST_TMPDIR/order-bin/$t"
    chmod +x "$BATS_TEST_TMPDIR/order-bin/$t"
  done
  PATH="$BATS_TEST_TMPDIR/order-bin:$PATH" CLAUDE_PEER_AGENT=codex in_repo \
    'codex_peer; print -r -- "pid=$$ pwd=$PWD name=${POSTBOX_AGENT_NAME-unset} kind=${POSTBOX_AGENT_KIND-unset}"'
  [ "$status" -eq 0 ]
  pid=${output#pid=}
  pid=${pid%% *}
  [[ "$output" == "pid=$pid pwd="*"/repo name=unset kind=unset" ]]
  [ "$(cut -d' ' -f1,2 "$BATS_TEST_TMPDIR/order")" = "claude-peer agent-tree
postbox-agent open
codex 
postbox-agent close
claude-peer agent-tree" ]
  [[ "$(sed -n 3p "$BATS_TEST_TMPDIR/order")" == *"/repo/.claude/worktrees/codex" ]]
  [ "$(cat "$STUB/claude-peer.calls")" = "agent-tree codex --fresh --pid $pid
agent-tree codex --release --pid $pid" ]
  [ "$(cat "$STUB/postbox-agent.calls")" = "open codex --dir $TREE --pid $pid --home $CXHOME $TREE
close QuietFox --pid $pid" ]
  [ "$(cat "$STUB/codex.env")" = "CLAUDE_PEER_AGENT=codex POSTBOX_AGENT_NAME=QuietFox POSTBOX_AGENT_KIND=codex CODEX_HOME=$CXHOME" ]
}

@test "codex_peer: an agent that fails is still closed and released, with its status" {
  routed
  echo 7 >"$STUB/codex.rc"
  in_repo codex_peer
  [ "$status" -eq 7 ]
  grep -q '^close QuietFox --pid ' "$STUB/postbox-agent.calls"
  grep -q '^agent-tree codex --release --pid ' "$STUB/claude-peer.calls"
}

@test "codex_peer: with the daemon down, or no postbox-agent, the agent runs with no mail and says nothing" {
  routed
  echo 3 >"$STUB/open.rc"
  in_repo codex_peer
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -q 'POSTBOX_AGENT_NAME= POSTBOX_AGENT_KIND= ' "$STUB/codex.env"
  run ! grep -q '^close' "$STUB/postbox-agent.calls"

  # no postbox-agent anywhere on PATH
  mkdir -p "$BATS_TEST_TMPDIR/some-bin"
  ln -s "$AGENT_PEERS_BIN/codex" "$AGENT_PEERS_BIN/claude-peer" "$BATS_TEST_TMPDIR/some-bin/"
  rm "$STUB/codex.calls" "$STUB/postbox-agent.calls"
  in_repo "PATH='$BATS_TEST_TMPDIR/some-bin:/usr/bin:/bin'; codex_peer"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -e "$STUB/codex.calls" ]
  [ ! -e "$STUB/postbox-agent.calls" ]
}

@test "codex_peer: a tree that cannot be had says so and starts nothing" {
  routed
  echo 3 >"$STUB/agent-tree.rc"
  in_repo codex_peer
  [ "$status" -eq 3 ]
  [ "$output" = "claude-peer stub: agent-tree exit 3" ]
  [ ! -e "$STUB/codex.calls" ]
  [ ! -e "$STUB/postbox-agent.calls" ]
}

@test "codex: an empty codex.home is no pin, so the account's home is named and CODEX_HOME passes" {
  routed
  git -C "$REPO" config codex.home ''
  CODEX_HOME=/elsewhere in_repo codex
  [ "$status" -eq 0 ]
  rmdir "$CXHOME"
  in_repo codex
  [ "$status" -eq 1 ]
  [[ "$output" == *"codex.home.personal-account names "* ]]
}

@test "codex_peer: waiting without a terminal asks in words: Return starts, c continues, q leaves" {
  routed
  CLAUDE_PEER_AGENT_WAIT=1 in_repo codex_peer <<<$'\nc\nx\nq'
  [ "$status" -eq 0 ]
  [ "$(grep -cxF "$PROMPT" <<<"$output")" -eq 4 ]
  [ "$(cat "$STUB/codex.calls")" = $'\nresume --last' ]
  run ! grep -q '^art' "$STUB/claude-peer.calls"
}

@test "codex_peer: on a terminal the picker chooses: fresh, continue, shell" {
  routed
  printf '0\n4\n1\n' >"$STUB/pick.rc"
  CLAUDE_PEER_AGENT_WAIT=1 pty_in_repo '' codex_peer
  [[ "$output" == *"rc=0"* ]]
  [[ "$output" != *"Return starts codex"* ]]
  [ "$(cat "$STUB/codex.calls")" = $'\nresume --last' ]
  [ "$(grep -c '^art --agent codex --pick$' "$STUB/claude-peer.calls")" -eq 3 ]
}

@test "codex_peer: no picker (3) or Esc (6) asks in words" {
  routed
  for st in 3 6; do
    echo "$st" >"$STUB/pick.rc"
    CLAUDE_PEER_AGENT_WAIT=1 pty_in_repo $'q\n' codex_peer
    [[ "$output" == *"$PROMPT"*"rc=0"* ]]
    [ ! -e "$STUB/codex.calls" ]
  done
}

@test "codex-doctor: a routed directory reads home, login, peer and postbox" {
  routed
  in_repo codex-doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrapper: codex: function"* ]]
  [[ "$output" == *"defined: ok"* ]]
  [[ "$output" == *"account: personal-account"* ]]
  [[ "$output" == *"mapping: $CXHOME (codex.home.personal-account)"* ]]
  [[ "$output" == *"home:    $CXHOME (exists)"* ]]
  [[ "$output" == *"login:   no auth.json"* ]]
  [[ "$output" == *"peer:    codex (what the Claude Peers Codex peer runs here)"* ]]
  [[ "$output" == *"postbox: QuietFox"* ]]
  echo not-a-token >"$CXHOME/auth.json"
  in_repo codex-doctor
  [[ "$output" == *"login:   auth.json is there"* ]]
  [[ "$output" != *"not-a-token"* ]]
  [ ! -e "$STUB/codex.calls" ]
}

@test "codex-doctor: a missing home and an unrouted directory are plain shells" {
  in_repo codex-doctor
  [[ "$output" == *"pin:     <none"* ]]
  [[ "$output" == *"home:    <none"* ]]
  [[ "$output" == *"peer:    plain shell (nothing routes here)"* ]]
  git -C "$REPO" config codex.home "$HOME/nowhere"
  in_repo codex-doctor
  [[ "$output" == *"pin:     $HOME/nowhere (codex.home)"* ]]
  [[ "$output" == *"home:    $HOME/nowhere (MISSING)"* ]]
  [[ "$output" == *"peer:    plain shell (the home is missing"* ]]
}
