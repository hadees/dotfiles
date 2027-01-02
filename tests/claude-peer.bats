#!/usr/bin/env bats

# ~/bin/claude-peer: make or reuse a worktree for a slot or a branch under
# <repo>/.claude/worktrees/<name>, cd into it and run claude through the shell as
# a child, with a claim that lasts as long as the session. A stub shell stands in
# for $SHELL so nothing starts a real claude.
# Everything runs in a sandboxed HOME against fixture repos with invented names.

bats_require_minimum_version 1.5.0

setup() {
  BIN="$BATS_TEST_DIRNAME/../bin/executable_claude-peer"
  # Pin python3 while HOME is still real: an asdf shim first on PATH finds no
  # version under the fake HOME and exits 126 instead of running.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  # Run inside a peer slot or a Claude session, the suite must not inherit either
  # (a profile's CLAUDE_CONFIG_DIR would show the live sessions' registry).
  unset CLAUDE_PEER_WORKTREE CLAUDE_PEER_SELF CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR
  # Run from an iTerm2 tab, a real session id would put sockets under the real look
  # directory.
  unset ITERM_SESSION_ID CLAUDE_PEER_LOOK
  export HOME="$BATS_TEST_TMPDIR/home"
  # a runner or a shell that exports XDG_CONFIG_HOME would put the script's
  # config root outside the sandbox
  unset XDG_CONFIG_HOME
  export XDG_STATE_HOME="$HOME/.local/state"
  mkdir -p "$HOME" "$BATS_TEST_TMPDIR/bin"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CEILING_DIRECTORIES="$BATS_TEST_TMPDIR"
  export CLAUDE_PEER_SETTLE=0
  git config --global user.name octo
  git config --global user.email octo@example.com
  git config --global init.defaultBranch main
  git config --global claude-peer.picker off
  # the restored-pane tests turn it on; the rest open panes no workgroup entry made
  git config --global claude-peer.restore-check false
  # the tab-lead tests plant an it2 here; with none planted it is missing, never the real one
  export CLAUDE_PEER_IT2="$BATS_TEST_TMPDIR/bin/it2"
  cat >"$BATS_TEST_TMPDIR/bin/fakeshell" <<'STUB'
#!/bin/sh
# FAKE_SHELL_RAW=<file>: one line per argument, as it arrived, newlines as |
# One append for the whole block: a reader counting lines must not see a launch half written.
if [ -n "${FAKE_SHELL_RAW-}" ] && [ $# -gt 0 ]; then
  blk=
  for a in "$@"; do
    blk="${blk}A:$(printf '%s' "$a" | tr '\n' '|')
"
  done
  printf '%s' "$blk" >>"$FAKE_SHELL_RAW"
fi
# What a pane adds to every session that is not a hand-off (the ideas seat) is
# left out of what the tests below read, unless FAKE_SHELL_SEAT is set: they are
# about the other arguments.
if [ -z "${FAKE_SHELL_SEAT-}" ]; then
  nn='

'
  c=$#
  while [ "$c" -gt 0 ]; do
    a=$1; shift; c=$((c - 1))
    case $a in
      --disallowedTools|--settings) shift; c=$((c - 1)); continue;;
      --append-system-prompt)
        v=$1; shift; c=$((c - 1))
        case $v in
          'Ideas seat.'*) continue;;
          *"${nn}Ideas seat."*) v=${v%%"${nn}Ideas seat."*};;
        esac
        set -- "$@" "$a" "$v"; continue;;
    esac
    set -- "$@" "$a"
  done
fi
echo "pwd=$PWD"
echo "peer=${CLAUDE_PEER_WORKTREE-unset}"
echo "hermeswait=${CLAUDE_PEER_HERMES_WAIT-unset}"
echo "args=$*"
[ -z "${FAKE_SHELL_LOG-}" ] || echo "pwd=$PWD args=$*" >>"$FAKE_SHELL_LOG"
[ -z "${FAKE_SHELL_PID-}" ] || echo $$ >"$FAKE_SHELL_PID"
[ -z "${FAKE_SHELL_LAST-}" ] || { for last; do :; done; printf '%s' "$last" >"$FAKE_SHELL_LAST"; echo $# >"$FAKE_SHELL_LAST.n"; }
[ -z "${FAKE_SHELL_NOTERM-}" ] || trap '' TERM
[ -z "${FAKE_SHELL_DO-}" ] || sh -c "$FAKE_SHELL_DO"
[ -z "${FAKE_SHELL_SLEEP-}" ] || sleep "$FAKE_SHELL_SLEEP"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/fakeshell"
  export SHELL="$BATS_TEST_TMPDIR/bin/fakeshell"
  export FAKE_SHELL_LOG="$BATS_TEST_TMPDIR/shell.log"
  PANES=
  mkdir -p "$BATS_TEST_TMPDIR/proj"
  REPO=$(cd "$BATS_TEST_TMPDIR/proj" && pwd -P)
  git -C "$REPO" init -q
  echo one >"$REPO/tracked.txt"
  git -C "$REPO" add .
  git -C "$REPO" commit -qm 'initial commit'
  cd "$REPO"
}

# show_panes: what each pane printed (the tail of pane-<tag>.out), for a failed test's
# log; bats shows nothing of a failed test's files. Always returns 0.
show_panes() {
  local f
  for f in "$BATS_TEST_TMPDIR"/pane-*.out; do
    [ -s "$f" ] || continue
    echo "--- ${f##*/} (last 40 lines)"
    tail -n 40 "$f"
  done
  return 0
}

teardown() {
  local p
  [ -z "${BATS_TEST_COMPLETED-}${BATS_TEST_SKIPPED-}" ] && show_panes || true
  for p in $PANES; do kill "$p" 2>/dev/null || true; done
  case ${CLAUDE_PEER_LOOK-} in /tmp/cpl.*) rm -rf "$CLAUDE_PEER_LOOK";; esac
}

# no <command>...: fails when the command succeeds. A bare `! cmd` never fails a bats
# test mid-body (errexit ignores a negated command).
no() { if "$@"; then return 1; fi; }

@test "run: creates the worktree, cd's into it, execs an interactive shell" {
  run sh "$BIN" run feat/x
  [ "$status" -eq 0 ]
  [[ "$output" == *"feat/x"$'\t'"$REPO/.claude/worktrees/feat-x"$'\t'"created"* ]]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/feat-x"* ]]
  [[ "$output" == *'args=-i -c n=$1; shift; claude -n "$n" "$@" claude-peer proj-feat-x'* ]]
  git worktree list | grep -F "$REPO/.claude/worktrees/feat-x" | grep -F '[feat/x]'
  [ "$(grep -cxF '**/.claude/worktrees/' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "run: arguments after -- reach claude" {
  run sh "$BIN" run feat/x -- --continue
  [ "$status" -eq 0 ]
  [[ "$output" == *'claude -n "$n" "$@" claude-peer proj-feat-x --continue' ]]
}

@test "run: a second run reuses the worktree and still execs in it" {
  sh "$BIN" run feat/x >/dev/null
  run sh "$BIN" run feat/x
  [ "$status" -eq 0 ]
  [[ "$output" == *"feat/x"$'\t'"$REPO/.claude/worktrees/feat-x"$'\t'"reused"* ]]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/feat-x"* ]]
  [ "$(git worktree list | grep -c 'feat-x')" -eq 1 ]
  [ "$(grep -cxF '**/.claude/worktrees/' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "run: from a linked worktree, the new worktree lands under the main checkout" {
  git worktree add -q -b side "$BATS_TEST_TMPDIR/linked"
  cd "$BATS_TEST_TMPDIR/linked"
  run sh "$BIN" run fix/y
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/fix-y"* ]]
  [ -d "$REPO/.claude/worktrees/fix-y" ]
  [ ! -e "$BATS_TEST_TMPDIR/linked/.claude" ]
}

@test "run: a branch checked out in the main checkout is refused, nothing created" {
  run sh "$BIN" run main
  [ "$status" -eq 1 ]
  [[ "$output" == *"already checked out at $REPO"* ]]
  [[ "$output" != *"pwd="* ]]
  [ ! -e "$REPO/.claude/worktrees" ]
}

@test "run: a bad branch name and a non-repo are refused" {
  run sh "$BIN" run 'bad..name'
  [ "$status" -eq 1 ]
  [[ "$output" == *"'bad..name' is not a branch name"* ]]
  [[ "$output" != *"pwd="* ]]
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" run feat/x
  [ "$status" -eq 1 ]
  [[ "$output" == *"not inside a non-bare git repository"* ]]
}

@test "path prints the worktree path; plan flags a conflict and exits 1" {
  run sh "$BIN" path feat/x
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO/.claude/worktrees/feat-x" ]
  [ ! -e "$REPO/.claude" ]
  run sh "$BIN" plan feat/x main
  [ "$status" -eq 1 ]
  [[ "$output" == *"feat/x"$'\t'"$REPO/.claude/worktrees/feat-x"$'\t'"create"* ]]
  [[ "$output" == *"main"$'\t'*$'\t'"conflict:"* ]]
  [ ! -e "$REPO/.claude" ]
}

@test "run: a new branch is cut from origin/HEAD when there is one, else HEAD" {
  sh "$BIN" run feat/a >/dev/null
  [ "$(git rev-parse feat/a)" = "$(git rev-parse HEAD)" ]

  git clone -q --bare "$REPO" "$BATS_TEST_TMPDIR/remote.git"
  git remote add origin "$BATS_TEST_TMPDIR/remote.git"
  git fetch -q origin
  git remote set-head origin -a >/dev/null
  echo two >"$REPO/tracked.txt"
  git commit -qam 'local only'
  sh "$BIN" run feat/b >/dev/null
  [ "$(git rev-parse feat/b)" = "$(git rev-parse origin/HEAD)" ]
  [ "$(git rev-parse feat/b)" != "$(git rev-parse HEAD)" ]
}

# --- slots: claim, lock, soft landing, peers ----------------------------------------

# claim_of <worktree>: the claim file inside the worktree's git directory
claim_of() { echo "$(git -C "$1" rev-parse --absolute-git-dir)/claude-peer.claim"; }

# wait_claim <worktree>: until a backgrounded run has written its claim
wait_claim() {
  local i
  for i in $(seq 1 $((100 * ${TESTS_WAIT_SCALE:-1}))); do
    [ -f "$(claim_of "$1" 2>/dev/null)" ] && return 0
    sleep 0.1
  done
  return 1
}

# remote_head: an origin whose HEAD differs from the local one
remote_head() {
  git clone -q --bare "$REPO" "$BATS_TEST_TMPDIR/remote.git"
  git remote add origin "$BATS_TEST_TMPDIR/remote.git"
  git fetch -q origin
  git remote set-head origin -a >/dev/null
  echo two >"$REPO/tracked.txt"
  git commit -qam 'local only'
}

@test "run --as: a new slot is a detached worktree at origin/HEAD, the session is named for it" {
  remote_head
  run sh "$BIN" run --as alpha </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"created"* ]]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/alpha"* ]]
  [[ "$output" == *"peer=$REPO/.claude/worktrees/alpha"* ]]
  [[ "$output" == *'claude -n "$n" "$@" claude-peer proj-alpha' ]]
  no git -C "$REPO/.claude/worktrees/alpha" symbolic-ref -q HEAD
  [ "$(git -C "$REPO/.claude/worktrees/alpha" rev-parse HEAD)" = "$(git rev-parse origin/HEAD)" ]
  [ "$(git branch --list | wc -l)" -eq 1 ]
  [ "$(grep -cxF '**/.claude/worktrees/' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "run --as: a new slot records its base beside the claim, outside the tree" {
  remote_head
  run --separate-stderr sh "$BIN" run --as alpha </dev/null
  [ "$status" -eq 0 ]
  wt=$REPO/.claude/worktrees/alpha
  [ "$(cat "$REPO/.git/worktrees/alpha/claude-peer.base")" = $'main\nrefs/remotes/origin/main' ]
  [ -z "$(git -C "$wt" status --porcelain)" ]
  [[ "$stderr" != *base* ]]
  run sh "$BATS_TEST_DIRNAME/../bin/executable_branchname" --state "$wt"
  [ "$output" = "base"$'\t'"(main)"$'\t'"refs/remotes/origin/main"$'\t'"main" ]
}

@test "run --as: with no remote the base is the main checkout's branch; detached, no record" {
  git switch -qc trunk
  sh "$BIN" run --as alpha >/dev/null
  [ "$(cat "$REPO/.git/worktrees/alpha/claude-peer.base")" = $'trunk\nrefs/heads/trunk' ]
  git switch -q --detach
  run sh "$BIN" run --as beta
  [ "$status" -eq 0 ]
  [ ! -e "$REPO/.git/worktrees/beta/claude-peer.base" ]
}

@test "run --as: a reused slot records from origin/HEAD only, and never rewrites a record" {
  sh "$BIN" run --as alpha >/dev/null
  rec=$REPO/.git/worktrees/alpha/claude-peer.base
  rm "$rec"
  sh "$BIN" run --as alpha >/dev/null
  [ ! -e "$rec" ]
  remote_head
  sh "$BIN" run --as alpha >/dev/null
  [ "$(cat "$rec")" = $'main\nrefs/remotes/origin/main' ]
  printf 'sentinel\nkept' >"$rec"
  sh "$BIN" run --as alpha >/dev/null
  [ "$(cat "$rec")" = $'sentinel\nkept' ]
}

@test "run <branch>: a branch peer gets no base record" {
  remote_head
  sh "$BIN" run feat/x >/dev/null
  [ ! -e "$REPO/.git/worktrees/feat-x/claude-peer.base" ]
}

@test "run --as: a record that cannot be written is one line on stderr, and the slot still starts" {
  remote_head
  sh "$BIN" run --as alpha >/dev/null
  rec=$REPO/.git/worktrees/alpha/claude-peer.base
  rm "$rec"; mkdir "$rec"
  run --separate-stderr sh "$BIN" run --as alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/alpha"* ]]
  [ "$stderr" = "claude-peer: alpha: could not record the base; the status line will show the commit" ]
}

@test "run --as: arguments after -- reach claude, after the session name" {
  run sh "$BIN" run --as alpha -- --continue
  [ "$status" -eq 0 ]
  [[ "$output" == *'claude-peer proj-alpha --continue' ]]
}

@test "run --as: a slot is reused in whatever state it was left" {
  sh "$BIN" run --as alpha >/dev/null
  wt=$REPO/.claude/worktrees/alpha
  echo dirty >"$wt/tracked.txt"
  run sh "$BIN" run --as alpha
  [[ "$output" == *"alpha"$'\t'"$wt"$'\t'"reused"* ]]
  [[ "$output" == *"pwd=$wt"* ]]
  [ "$(cat "$wt/tracked.txt")" = dirty ]
  git -C "$wt" stash -q
  git -C "$wt" checkout -q -b feat/mine
  echo more >"$wt/untracked.txt"
  run sh "$BIN" run --as alpha
  [[ "$output" == *"reused"* ]]
  [ "$(git -C "$wt" symbolic-ref --short HEAD)" = feat/mine ]
  [ -f "$wt/untracked.txt" ]
}

@test "run --as: the claim has three lines while the session runs and is gone after" {
  FAKE_SHELL_SLEEP=2 sh "$BIN" run --as alpha >/dev/null &
  rpid=$!
  wt=$REPO/.claude/worktrees/alpha
  wait_claim "$wt"
  c=$(claim_of "$wt")
  [ "$(sed -n 1p "$c")" = "$rpid" ]
  [ "$(sed -n 2p "$c")" = "$REPO" ]
  [ "$(sed -n 3p "$c")" = Alpha ]
  [ "$(wc -l <"$c" | tr -d ' ')" -eq 3 ]
  run sh "$BIN" peers
  [ "$output" = "$wt"$'\t'"$rpid"$'\t'"$REPO"$'\t'"Alpha" ]
  wait "$rpid"
  [ ! -e "$c" ]
  run sh "$BIN" peers
  [ -z "$output" ]
}

@test "run <branch>: the claim carries the slug and the directory it was started from" {
  mkdir "$REPO/sub"
  cd "$REPO/sub"
  FAKE_SHELL_SLEEP=2 sh "$BIN" run feat/x >/dev/null &
  rpid=$!
  wt=$REPO/.claude/worktrees/feat-x
  wait_claim "$wt"
  c=$(claim_of "$wt")
  [ "$(sed -n 1p "$c")" = "$rpid" ]
  [ "$(sed -n 2p "$c")" = "$(pwd -P)" ]
  [ "$(sed -n 3p "$c")" = feat-x ]
  wait "$rpid"
  [ ! -e "$c" ]
}

@test "run: exports CLAUDE_PEER_WORKTREE, on the slot path and on the branch path" {
  run sh "$BIN" run --as alpha
  [[ "$output" == *"peer=$REPO/.claude/worktrees/alpha"* ]]
  run sh "$BIN" run feat/x
  [[ "$output" == *"peer=$REPO/.claude/worktrees/feat-x"* ]]
}

@test "run --as: a slot with a live claim exits 3 and starts nothing" {
  FAKE_SHELL_SLEEP=2 sh "$BIN" run --as alpha >/dev/null &
  rpid=$!
  wait_claim "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" run --as alpha
  [ "$status" -eq 3 ]
  [[ "$output" == *"in use by the peers of $REPO (pid $rpid)"* ]]
  [[ "$output" != *"pwd="* ]]
  [ "$(git worktree list | grep -c alpha)" -eq 1 ]
  wait "$rpid"
}

@test "run --as: two different slots started together get one worktree each" {
  FAKE_SHELL_SLEEP=1 sh "$BIN" run --as alpha >"$BATS_TEST_TMPDIR/out1" 2>&1 &
  p1=$!
  FAKE_SHELL_SLEEP=1 sh "$BIN" run --as beta >"$BATS_TEST_TMPDIR/out2" 2>&1 &
  p2=$!
  wait "$p1"; wait "$p2"
  grep -q "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"created" "$BATS_TEST_TMPDIR/out1"
  grep -q "beta"$'\t'"$REPO/.claude/worktrees/beta"$'\t'"created" "$BATS_TEST_TMPDIR/out2"
  [ "$(git worktree list | grep -c -e '/alpha ' -e '/beta ')" -eq 2 ]
  [ ! -e "$REPO/.git/claude-peer.lock" ]
}

@test "run --as: a registered worktree whose directory is gone, and a plain directory, are refused" {
  sh "$BIN" run --as alpha >/dev/null
  rm -rf "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" run --as alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"registered but missing"* ]]
  [[ "$output" == *"git worktree prune"* ]]
  [[ "$output" != *"pwd="* ]]
  git worktree prune
  run sh "$BIN" run --as alpha
  [[ "$output" == *"alpha"$'\t'*$'\t'"created"* ]]
  mkdir -p "$REPO/.claude/worktrees/gamma"
  run sh "$BIN" run --as gamma
  [ "$status" -eq 1 ]
  [[ "$output" == *"exists but is not a git worktree"* ]]
}

@test "run --as: a bad slot name, and a slot with a branch, are refused, nothing created" {
  run sh "$BIN" run --as 'Bad Slot'
  [ "$status" -eq 1 ]
  [[ "$output" == *"'Bad Slot' is not a slot name"* ]]
  run sh "$BIN" run --as Alpha
  [ "$status" -eq 1 ]
  run sh "$BIN" run --as alpha feat/x
  [ "$status" -eq 2 ]
  run sh "$BIN" run --as
  [ "$status" -eq 2 ]
  [[ "$output" != *"pwd="* ]]
  [ ! -e "$REPO/.claude/worktrees" ]
}

@test "run: bare, in a repository or not, is one line and a plain shell, nothing created" {
  run sh "$BIN" run
  [ "$status" -eq 0 ]
  [[ "$output" == *"predates named slots; quit iTerm2 and run claude-peer install. Plain shell."* ]]
  [[ "$output" == *'args=-i' ]]
  [[ "$output" == *"peer=unset"* ]]
  [ ! -e "$REPO/.claude/worktrees" ]
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" run --
  [ "$status" -eq 0 ]
  [[ "$output" == *"predates named slots"* ]]
  [[ "$output" == *'args=-i' ]]
}

@test "run --as: a lock left by a dead pid is broken; one held by a live pid times out" {
  ln -s 2147483646 "$REPO/.git/claude-peer.lock"
  run sh "$BIN" run --as alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"alpha"$'\t'*$'\t'"created"* ]]
  [ ! -e "$REPO/.git/claude-peer.lock" ]
  ln -s "$$" "$REPO/.git/claude-peer.lock"
  CLAUDE_PEER_LOCK_WAIT=1 run sh "$BIN" run --as beta
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not lock"*"held by pid $$"* ]]
  [[ "$output" != *"pwd="* ]]
}

@test "run --as: from inside a slot worktree the next slot lands under the main checkout" {
  sh "$BIN" run --as alpha >/dev/null
  cd "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" run --as beta
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwd=$REPO/.claude/worktrees/beta"* ]]
  [ ! -e "$REPO/.claude/worktrees/alpha/.claude" ]
}

@test "peers: lists live claims with labels, drops dead ones, filters by leader, silent outside a repository" {
  sh "$BIN" run --as alpha >/dev/null
  sh "$BIN" run feat/x >/dev/null
  run sh "$BIN" peers
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  sleep 300 & s1=$!
  sleep 300 & s2=$!
  mkdir "$BATS_TEST_TMPDIR/lead"
  printf '%s\n%s\n%s\n' "$s1" "$REPO" Alpha >"$(claim_of "$REPO/.claude/worktrees/alpha")"
  printf '%s\n%s\n' "$s2" "$BATS_TEST_TMPDIR/lead" >"$(claim_of "$REPO/.claude/worktrees/feat-x")"
  run sh "$BIN" peers
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO/.claude/worktrees/alpha	$s1	$REPO	Alpha"$'\n'"$REPO/.claude/worktrees/feat-x	$s2	$BATS_TEST_TMPDIR/lead	-" ]
  run sh "$BIN" peers --leader "$REPO"
  [ "$output" = "$REPO/.claude/worktrees/alpha	$s1	$REPO	Alpha" ]
  run sh "$BIN" peers --leader "$BATS_TEST_TMPDIR/nonexistent"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  kill "$s1"; wait "$s1" 2>/dev/null || true
  run sh "$BIN" peers "$REPO/.claude/worktrees/feat-x"
  [ "$output" = "$REPO/.claude/worktrees/feat-x	$s2	$BATS_TEST_TMPDIR/lead	-" ]
  kill "$s2"
  cd "$BATS_TEST_TMPDIR"
  mkdir norepo; cd norepo
  run sh "$BIN" peers
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "status: the peers line counts running slots and waiting panes; leftover names peer-N worktrees from the old layout" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist" FAKE_LOAD=0
  run sh "$BIN" status
  [[ "$output" == *"peers: 0 running, 0 waiting in $REPO"* ]]
  [[ "$output" != *"leftover:"* ]]
  git worktree add -q --detach "$REPO/.claude/worktrees/peer-1"
  git worktree add -q --detach "$REPO/.claude/worktrees/peer-2"
  run sh "$BIN" status
  [[ "$output" == *"leftover: 2 peer-N worktrees from the retired scratch layout (peer-1, peer-2); git worktree remove <path> for each"* ]]
  git worktree remove "$REPO/.claude/worktrees/peer-1"
  git worktree remove "$REPO/.claude/worktrees/peer-2"
  FAKE_SHELL_SLEEP=3 sh "$BIN" run --as alpha >/dev/null &
  rpid=$!
  wait_claim "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" status
  [[ "$output" == *"peers: 1 running, 0 waiting in $REPO: Alpha (alpha)"* ]]
  [[ "$output" != *"leftover:"* ]]
  wait "$rpid"
  pane beta
  run sh "$BIN" status
  [[ "$output" == *"peers: 0 running, 1 waiting in $REPO"* ]]
  cd "$BATS_TEST_TMPDIR"; mkdir norepo; cd norepo
  run sh "$BIN" status
  [[ "$output" != *"peers:"* ]]
}

# --- waiting panes, start, stop, slots ------------------------------------------------
# A pane runs in the background with a FIFO for its terminal; `press` types a line
# into it. The stub shell logs to $FAKE_SHELL_LOG and sleeps FAKE_SHELL_SLEEP, so a
# session lasts long enough for `start` to see its claim.

# until_ok '<command>': retry for ten seconds (times TESTS_WAIT_SCALE, which the
# parallel CI jobs set: a loaded runner starts processes late). UNTIL_OK_TRIES
# overrides the count. On giving up it prints the command and the stderr of the last
# try only; the stderr of earlier tries is dropped on purpose.
until_ok() {
  local i n=${UNTIL_OK_TRIES:-$((100 * ${TESTS_WAIT_SCALE:-1}))}
  local err=$BATS_TEST_TMPDIR/.until_ok.err
  for i in $(seq 1 "$n"); do
    eval "$1" 2>"$err" && return 0
    sleep 0.1
  done
  echo "until_ok: gave up after $n tries: $1"
  if [ -s "$err" ]; then
    echo "until_ok: stderr of the last try:"
    cat "$err"
  fi
  return 1
}

@test "harness: until_ok gives up with one line and the stderr of its last try" {
  UNTIL_OK_TRIES=3 run until_ok 'echo oops >&2; false'
  [ "$status" -eq 1 ]
  [ "$(grep -cx oops <<<"$output")" -eq 1 ]
  [[ "$output" == *"until_ok: gave up after 3 tries: echo oops >&2; false"* ]]
}

@test "harness: a failed test's teardown shows what each pane printed" {
  seq 1 50 | sed 's/^/line /' >"$BATS_TEST_TMPDIR/pane-a.out"
  : >"$BATS_TEST_TMPDIR/pane-b.out"
  run show_panes
  [ "$status" -eq 0 ]
  [[ "$output" == *"--- pane-a.out (last 40 lines)"* ]]
  [[ "$output" == *"line 11"$'\n'* && "$output" == *"line 50" ]]
  [[ "$output" != *"line 10"* ]]
  [[ "$output" != *"pane-b.out"* ]]
}

# pane <slot> [<dir> [<tag>]]: a waiting pane started in <dir> (default $REPO);
# its terminal is the FIFO tty-<tag> (tag defaults to the slot), or $PANE_TTY.
pane() {
  local s=$1 d=${2:-$REPO} t=${3:-$1}
  local tty=$BATS_TEST_TMPDIR/tty-$t
  [ -p "$tty" ] || mkfifo "$tty"
  ( cd "$d" && export CLAUDE_PEER_TTY="${PANE_TTY:-$tty}" &&
    exec ${PANE_SH:-sh} "$BIN" run --as "$s" --wait >"$BATS_TEST_TMPDIR/pane-$t.out" 2>&1 3>&- ) &
  LAST_PANE=$!
  PANES="$PANES $LAST_PANE"
  # -s: the pane creates the file and then writes it, and `slots` skips one with no line 1
  until_ok "[ -s '$(git -C "$d" rev-parse --path-format=absolute --git-common-dir)/claude-peer.wait/$s.$LAST_PANE' ]"
}

# press <tag> <text>: type a line into that pane's terminal
press() {
  ( printf '%s\n' "$2" >"$BATS_TEST_TMPDIR/tty-$1" ) 3>&- &
  PANES="$PANES $!"
}

# hold_tty <tag>: keep a writer on that pane's FIFO terminal until teardown, for a
# test that types more than one line. A pane opens its terminal afresh for each
# line; a reopen that finds only the last press's writer still there reads end of
# input once that writer exits, and a real terminal never does. Not for typeline,
# whose writer must block until the pane opens the FIFO.
hold_tty() {
  ( exec sleep 600 ) <>"$BATS_TEST_TMPDIR/tty-$1" 3>&- &
  PANES="$PANES $!"
}

shell_runs() { [ -f "$FAKE_SHELL_LOG" ] && grep -c . "$FAKE_SHELL_LOG" || echo 0; }

# hold <slot> [<dir>]: a session in <slot> from another leader, for a while
hold() {
  mkdir -p "${2:-$REPO/sub}"
  ( cd "${2:-$REPO/sub}" && FAKE_SHELL_LOG=/dev/null FAKE_SHELL_SLEEP=${HOLD:-8} exec sh "$BIN" run --as "$1" >/dev/null 2>&1 3>&- ) &
  PANES="$PANES $!"
  wait_claim "$REPO/.claude/worktrees/$1"
}

@test "run --as --wait: a waiting pane makes no worktree, claim, lock or shell" {
  pane alpha
  run sh "$BIN" slots
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"waiting"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"$LAST_PANE"$'\t'"$REPO"$'\t'"proj-alpha" ]
  [ ! -e "$REPO/.claude/worktrees" ]
  [ ! -e "$REPO/.git/claude-peer.lock" ]
  [ "$(shell_runs)" -eq 0 ]
  run sh "$BIN" peers
  [ -z "$output" ]
  until_ok 'grep -q "^Alpha: Return starts a Claude here, c continues the last session, q leaves a shell$" "$BATS_TEST_TMPDIR/pane-alpha.out"'
}

@test "run --as --wait: Return starts a session, and the pane waits again when it ends" {
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "pwd=$REPO/.claude/worktrees/alpha args=.*claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
  run sh "$BIN" slots
  [[ "$output" == "alpha"$'\t'"running"$'\t'* ]]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ -z "$(sh "$BIN" peers)" ]
  [ "$(find "$REPO/.git" -name claude-peer.claim | wc -l | tr -d ' ')" -eq 0 ]
  [ "$(grep -c "Return starts a Claude here" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 2 ]
  grep -qx "Alpha" "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "run --as: a slot's first checkout prints nothing of git's, direct or in a pane" {
  run --separate-stderr sh "$BIN" run --as alpha
  [ "$status" -eq 0 ]
  [[ "$output" == "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"created"* ]]
  [[ "$stderr" != *"Preparing worktree"* ]]
  [[ "$stderr" != *"HEAD is now at"* ]]
  FAKE_SHELL_SLEEP=1 pane beta
  press beta ''
  until_ok 'grep -qx "Beta" "$BATS_TEST_TMPDIR/pane-beta.out"'
  [ "$(grep -c "Preparing worktree" "$BATS_TEST_TMPDIR/pane-beta.out")" -eq 0 ]
}

@test "run --as: a checkout git refuses still shows git's own reason" {
  git init -q "$BATS_TEST_TMPDIR/empty"
  cd "$BATS_TEST_TMPDIR/empty"
  run sh "$BIN" run --as alpha
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -q '^fatal: '
  printf '%s\n' "$output" | grep -qx 'claude-peer: alpha: git worktree add failed'
  [[ "$output" != *"pwd="* ]]
}

@test "run --as --wait: c continues, q leaves a shell, anything else asks again" {
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha c
  until_ok 'grep -q "claude-peer proj-alpha --continue\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  press alpha x
  until_ok '[ "$(grep -c "Return starts a Claude here" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 3 ]'
  [ "$(shell_runs)" -eq 1 ]
  press alpha q
  until_ok '[ "$(tail -n 1 "$FAKE_SHELL_LOG")" = "pwd=$REPO args=-i" ]'
  [ -z "$(sh "$BIN" slots)" ]
  if ls "$REPO/.git/claude-peer.wait/" | grep .; then return 1; fi
}

@test "run --as --wait: outside a repository it is one line and a plain shell" {
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" run --as alpha --wait
  [ "$status" -eq 0 ]
  [[ "$output" == *"not in a git repository, so there is no worktree to give this peer; plain shell"* ]]
  [[ "$output" == *'args=-i' ]]
}

# The restored-pane check. claude() records each workgroup entry as
# $XDG_STATE_HOME/claude-peer/entered/<epoch>.<pid>, "<epoch><TAB><directory>"; a
# pane with no record for its leader in the last minute asks before it serves.

# enter_record <seconds ago> [<dir>]: a record as claude() writes it
enter_record() {
  local e=$(( $(date +%s) - $1 ))
  mkdir -p "$XDG_STATE_HOME/claude-peer/entered"
  printf '%s\t%s\n' "$e" "${2:-$REPO}" >"$XDG_STATE_HOME/claude-peer/entered/$e.$RANDOM"
}

# check_on: the check on where claude() could have written a record: in an iTerm2
# tab, with the enter state file `claude-peer default peers` writes
check_on() {
  git config --global --unset claude-peer.restore-check
  export ITERM_SESSION_ID=w0t0p0:FIXTURE
  mkdir -p "$XDG_STATE_HOME/claude-peer"
  echo peers >"$XDG_STATE_HOME/claude-peer/enter"
}

# restored_pane: a pane with the check on, no wait for its wait file; its terminal is tty-alpha
restored_pane() {
  check_on
  mkfifo "$BATS_TEST_TMPDIR/tty-alpha"
  ( cd "$REPO" && export CLAUDE_PEER_TTY="$BATS_TEST_TMPDIR/tty-alpha" &&
    exec sh "$BIN" run --as alpha --wait >"$BATS_TEST_TMPDIR/pane-alpha.out" 2>&1 3>&- ) &
  PANES="$PANES $!"
}

no_wait_files() { [ -z "$(ls "$REPO/.git/claude-peer.wait" 2>/dev/null)" ]; }

@test "restore check: a fresh record for the leader makes a normal waiting pane" {
  check_on
  enter_record 5
  pane alpha
  no grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
}

@test "restore check: no record asks first, writes no wait file, start finds nothing; Return makes a pane" {
  restored_pane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "Alpha: no workgroup entry was recorded for this pane; it would serve proj." ]
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "This tab's Lead cannot be seen (this pane has no iTerm2 session id)." ]
  [ "$(sed -n 3p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "Return if this tab is proj's, q for a shell." ]
  no_wait_files
  run sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  hold_tty alpha
  press alpha 'x'
  until_ok '[ "$(grep -c "Return if this tab" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 2 ]'
  no_wait_files
  press alpha ''
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(shell_runs)" -eq 0 ]
}

@test "restore check: q leaves a plain shell and no wait file" {
  restored_pane
  until_ok 'grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  press alpha q
  until_ok '[ "$(tail -n 1 "$FAKE_SHELL_LOG")" = "pwd=$REPO args=-i" ]'
  no_wait_files
}

@test "restore check: end of input leaves a plain shell" {
  restored_pane
  until_ok 'grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  ( : >"$BATS_TEST_TMPDIR/tty-alpha" ) 3>&-   # a writer that closes with nothing written
  until_ok '[ "$(tail -n 1 "$FAKE_SHELL_LOG")" = "pwd=$REPO args=-i" ]'
  no_wait_files
}

@test "restore check: a record for another directory, or older than the window, does not count" {
  enter_record 5 "$REPO/sub"
  enter_record 120
  restored_pane
  until_ok 'grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  no_wait_files
}

@test "restore check: without an iTerm2 tab or the enter file no record could exist, so the pane serves without asking" {
  check_on
  rm "$XDG_STATE_HOME/claude-peer/enter"
  pane alpha
  no grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
  kill "$LAST_PANE"
  echo peers >"$XDG_STATE_HOME/claude-peer/enter"
  unset ITERM_SESSION_ID
  pane beta
  no grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-beta.out"
  [ "$(sh "$BIN" slots | cut -f2 | sort -u)" = waiting ]
}

@test "restore check: an unparseable record is skipped and nothing is deleted" {
  enter_record 5
  d=$XDG_STATE_HOME/claude-peer/entered
  echo junk >"$d/junk"
  check_on
  pane alpha
  no grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(ls "$d" | wc -l)" -eq 2 ]
}

# --- the Lead of a pane's tab -----------------------------------------------------
# `tab-lead` asks iTerm2 (an it2 stub answering from $IT2_TABLE) for the pane's
# parentSession.id and that session's tty, lists the terminal's processes (a ps stub
# answering `-t <tty>` from $PS_TABLE) and reads the registry record of the Claude on it.

TL_PANE=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
TL_LEAD=bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb

# tl_world: the stubs, empty tables, a registry under CLAUDE_CONFIG_DIR and the repository other
tl_world() {
  export IT2_TABLE="$BATS_TEST_TMPDIR/it2.table" IT2_LOG="$BATS_TEST_TMPDIR/it2.log" IT2_PID="$BATS_TEST_TMPDIR/it2.pid"
  export PS_TABLE="$BATS_TEST_TMPDIR/ps.table" CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/cfg"
  : >"$IT2_TABLE"; : >"$PS_TABLE"
  mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
  cat >"$BATS_TEST_TMPDIR/bin/it2" <<'STUB'
#!/bin/sh
# session get-var --session <id> <var>, from $IT2_TABLE: <session> TAB <var> TAB <value|UNSET|FAIL|HANG>
echo "$*" >>"$IT2_LOG"
echo $$ >"$IT2_PID"
[ "$1 $2" = "session get-var" ] || exit 97
row=$(awk -F'\t' -v s="$4" -v v="$5" '$1 == s && $2 == v { print $3; exit }' "$IT2_TABLE")
case $row in
  FAIL) exit 1;;
  HANG) exec sleep 600;;
  UNSET|'') echo "Variable '$5' not set";;
  *) printf '"%s"\n' "$(printf '%s' "$row" | sed 's,/,\\/,g')";;
esac
STUB
  cat >"$BATS_TEST_TMPDIR/bin/ps" <<'STUB'
#!/bin/sh
# -t <tty> -o pid=,ucomm=|pid=,args= from $PS_TABLE: <tty> TAB <pid> TAB <ucomm> TAB <args>; the rest is ps
if [ "${1-}" = -t ]; then
  col=3; [ "$4" = pid=,args= ] && col=4
  awk -F'\t' -v t="$2" -v c="$col" '$1 == t { print $2 " " $c }' "$PS_TABLE"
  exit 0
fi
for p in /bin/ps /usr/bin/ps; do [ -x "$p" ] && exec "$p" "$@"; done
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/it2" "$BATS_TEST_TMPDIR/bin/ps"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  OTHER="$BATS_TEST_TMPDIR/other"
  mkdir -p "$OTHER"
  git -C "$OTHER" init -q
  git -C "$OTHER" commit -qm 'initial commit' --allow-empty
  OTHER=$(cd "$OTHER" && pwd -P)
}

# it2_row <session> <var> <value|UNSET|FAIL|HANG>
it2_row() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$IT2_TABLE"; }

# tl_proc <tty> <ucomm> <args> [<cwd> [<kind>]]: a live process on <tty> in the ps table, and
# with <cwd> its registry record; its pid is TL_P
tl_proc() {
  sleep 600 3>&- &
  TL_P=$!
  PANES="$PANES $TL_P"
  printf '%s\t%s\t%s\t%s\n' "$1" "$TL_P" "$2" "$3" >>"$PS_TABLE"
  [ -z "${4-}" ] || tl_record "$TL_P" "$4" "${5-interactive}"
}

tl_record() { printf '{"pid":%s,"cwd":"%s","kind":"%s"}\n' "$1" "$2" "$3" >"$CLAUDE_CONFIG_DIR/sessions/$1.json"; }

# tl_lead <dir>: this pane's Lead pane runs claude on ttys900, launched in <dir>
tl_lead() {
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 claude claude "$1"
}

# tl_run [<dir>]: the verb for the pane TL_PANE; the rows are read with tl_get
tl_run() { run sh "$BIN" tab-lead --session "$TL_PANE" "${1-$REPO}"; }
tl_get() { printf '%s\n' "$output" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'; }

# tl_is <verdict> [<why>]: the last tl_run ended so
tl_is() {
  [ "$status" -eq 0 ]
  [ "$(tl_get verdict)" = "$1" ]
  [ "$(tl_get why)" = "${2:--}" ]
}

@test "tab lead: a Lead in this repository is same, with the eleven rows in order" {
  tl_world
  tl_lead "$REPO"
  tl_run
  tl_is same
  [ "$(printf '%s\n' "$output" | cut -f1 | tr '\n' ' ')" = "pane-session pane-repo link lead-session stored-lead lead-tty lead-pid lead-dir lead-repo verdict why " ]
  [ "$(tl_get pane-session)" = "$TL_PANE" ]
  [ "$(tl_get pane-repo)" = "$REPO" ]
  [ "$(tl_get link)" = live ]
  [ "$(tl_get lead-session)" = "$TL_LEAD" ]
  [ "$(tl_get stored-lead)" = - ]
  [ "$(tl_get lead-tty)" = /dev/ttys900 ]
  [ "$(tl_get lead-pid)" = "$TL_P" ]
  [ "$(tl_get lead-dir)" = "$REPO" ]
  [ "$(tl_get lead-repo)" = "$REPO" ]
}

@test "tab lead: a Lead in another repository is differ and both roots are in the rows" {
  tl_world
  tl_lead "$OTHER"
  tl_run
  tl_is differ
  [ "$(tl_get pane-repo)" = "$REPO" ]
  [ "$(tl_get lead-dir)" = "$OTHER" ]
  [ "$(tl_get lead-repo)" = "$OTHER" ]
}

@test "tab lead: a Lead in a linked worktree or a subdirectory of the repository is same" {
  tl_world
  tl_lead "$REPO"
  git worktree add -q -b linked "$BATS_TEST_TMPDIR/linked"
  mkdir -p "$REPO/sub"
  tl_record "$TL_P" "$(cd "$BATS_TEST_TMPDIR/linked" && pwd -P)" interactive
  tl_run
  tl_is same
  [ "$(tl_get lead-repo)" = "$REPO" ]
  tl_record "$TL_P" "$REPO/sub" interactive
  tl_run
  tl_is same
  # and a pane in the linked worktree reads a Lead in the main checkout as the same one
  tl_record "$TL_P" "$REPO" interactive
  tl_run "$BATS_TEST_TMPDIR/linked"
  tl_is same
}

@test "tab lead: a Lead in no repository is unknown, never differ" {
  tl_world
  mkdir "$BATS_TEST_TMPDIR/norepo"
  tl_lead "$BATS_TEST_TMPDIR/norepo"
  tl_run
  tl_is unknown "the Lead's repository cannot be resolved"
  tl_run "$BATS_TEST_TMPDIR/norepo"
  tl_is unknown "this pane's repository cannot be resolved"
}

@test "tab lead: no session on the Lead pane's terminal is nolead; a record that is not interactive is ignored" {
  tl_world
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 zsh '-zsh'
  tl_run
  tl_is nolead
  tl_proc ttys900 node 'node worker.js' "$OTHER" headless
  tl_run
  tl_is nolead
}

@test "tab lead: a claude named for its version is unknown without a record and the Lead with one" {
  tl_world
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 2.1.332 /opt/claude/versions/2.1.332
  tl_run
  tl_is unknown "a claude no registry lists is on the Lead pane's terminal"
  tl_record "$TL_P" "$OTHER" interactive
  tl_run
  tl_is differ
  [ "$(tl_get lead-pid)" = "$TL_P" ]
}

@test "tab lead: a claude-codex process alone is nolead" {
  tl_world
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 claude-codex 'claude-codex --serve'
  tl_run
  tl_is nolead
}

@test "tab lead: each reason a pane cannot see its Lead is named" {
  tl_world
  # no session id
  run sh "$BIN" tab-lead --session FIXTURE "$REPO"
  tl_is unknown "this pane has no iTerm2 session id"
  [ "$(tl_get pane-session)" = - ]
  # no it2
  CLAUDE_PEER_IT2="$BATS_TEST_TMPDIR/none" tl_run
  tl_is unknown "it2 is missing"
  # iTerm2 does not know the pane, then fails, then answers with no session id
  tl_run
  tl_is unknown "nothing links this pane to a Lead pane"
  [ "$(tl_get link)" = none ]
  it2_row "$TL_PANE" parentSession.id FAIL
  tl_run
  tl_is unknown "iTerm2 did not answer"
  : >"$IT2_TABLE"
  it2_row "$TL_PANE" parentSession.id "not an id"
  tl_run
  tl_is unknown "iTerm2 did not answer"
  # the Lead pane has no terminal, or a terminal that is no path
  : >"$IT2_TABLE"
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  tl_run
  tl_is unknown "the Lead pane has no terminal"
  it2_row "$TL_LEAD" tty 'ttys900'
  tl_run
  tl_is unknown "iTerm2 did not answer"
  : >"$IT2_TABLE"
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty '/dev/ttys900;x'
  tl_run
  tl_is unknown "iTerm2 did not answer"
  # a terminal that lists nothing
  : >"$IT2_TABLE"
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys901
  tl_run
  tl_is unknown "the Lead pane's terminal lists no process"
}

@test "tab lead: a Lead whose directory is gone, a peer's, or two repositories on the terminal is unknown" {
  tl_world
  tl_lead "$BATS_TEST_TMPDIR/gone"
  tl_run
  tl_is unknown "the Lead's directory cannot be read"
  tl_record "$TL_P" "$REPO" interactive
  echo "$TL_P" >"$REPO/.git/claude-peer.claim"
  tl_run
  tl_is unknown "the session on the Lead pane's terminal is a peer"
  rm "$REPO/.git/claude-peer.claim"
  tl_run
  tl_is same
  tl_proc ttys900 claude claude "$OTHER"
  tl_run
  tl_is unknown "sessions of more than one repository are on the Lead pane's terminal"
}

@test "tab lead: the store holds the Lead's id after a live link; an old file is kept fresh and shown as stored-lead" {
  tl_world
  tl_lead "$REPO"
  st="$XDG_STATE_HOME/claude-peer/tab-lead/$TL_PANE"
  tl_run
  [ "$(cat "$st")" = "$TL_LEAD" ]
  # a later call that finds no link shows the old one and refreshes the file
  echo "cccccccc-cccc-cccc-cccc-cccccccccccc" >"$st"
  touch -t 202001010000 "$st"
  : >"$IT2_TABLE"
  tl_run
  tl_is unknown "nothing links this pane to a Lead pane"
  [ "$(tl_get stored-lead)" = cccccccc-cccc-cccc-cccc-cccccccccccc ]
  [ -z "$(find "$st" -mmin +1)" ]
  [ "$(cat "$st")" = cccccccc-cccc-cccc-cccc-cccccccccccc ]
}

@test "tab lead: only session get-var is sent, at most twice" {
  tl_world
  tl_lead "$OTHER"
  tl_run
  tl_is differ
  [ "$(grep -c . "$IT2_LOG")" -eq 2 ]
  [ "$(grep -c '^session get-var ' "$IT2_LOG")" -eq 2 ]
  : >"$IT2_LOG"
  run sh "$BIN" tab-lead --session FIXTURE "$REPO"
  [ ! -s "$IT2_LOG" ]
}

@test "tab lead: an instant it2 returns at once whatever the wait" {
  tl_world
  tl_lead "$REPO"
  SECONDS=0
  CLAUDE_PEER_IT2_WAIT=30 tl_run
  tl_is same
  [ "$SECONDS" -lt $((10 * ${TESTS_WAIT_SCALE:-1})) ]
}

@test "tab lead: an it2 that hangs is killed at the wait and the pane reads iTerm2 did not answer" {
  tl_world
  it2_row "$TL_PANE" parentSession.id HANG
  CLAUDE_PEER_IT2_WAIT=1 tl_run
  tl_is unknown "iTerm2 did not answer"
  until_ok '! kill -0 "$(cat "$IT2_PID")" 2>/dev/null'
}

@test "tab lead: a usage error exits 2" {
  run sh "$BIN" tab-lead --bogus
  [ "$status" -eq 2 ]
  run sh "$BIN" tab-lead --session
  [ "$status" -eq 2 ]
  run sh "$BIN" tab-lead a b
  [ "$status" -eq 2 ]
}

# Every start checks the tab's Lead (`tab_gate`). The pane is TL_PANE's session in $REPO.

# tab_on [restored]: the check on, a session id for the pane, an entry record unless the
# pane is to be restored. No stubs: a test that wants them calls tl_world first.
tab_on() {
  check_on
  export ITERM_SESSION_ID=w0t0p0:$TL_PANE
  [ "${1-}" = restored ] || enter_record 5
}

# tab_restored_pane: pane alpha with no entry record, past the restore question, waiting
tab_restored_pane() {
  tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  press alpha ''
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
}

# tab_rpane: pane alpha at the restore check, nothing typed, its terminal held open
tab_rpane() {
  local tty=$BATS_TEST_TMPDIR/tty-alpha
  mkfifo "$tty"
  ( cd "$REPO" && export CLAUDE_PEER_TTY="$tty" &&
    exec sh "$BIN" run --as alpha --wait >"$BATS_TEST_TMPDIR/pane-alpha.out" 2>&1 3>&- ) &
  LAST_PANE=$!
  PANES="$PANES $LAST_PANE"
  hold_tty alpha
}

# tab_meas: the lines of the measurement file
tab_meas() { cat "$XDG_STATE_HOME/claude-peer/tab-lead.restored" 2>/dev/null || true; }

# tab_log: the notes of the pane's log, tab lead ones only
tab_log() { grep -F "tab lead: " "$REPO/.git/claude-peer.log" 2>/dev/null || true; }

@test "tab lead: a Lead in the pane's repository starts, with no note" {
  tab_on
  tl_world
  tl_lead "$REPO"
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "pwd=$REPO/.claude/worktrees/alpha args=.*claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
  [ -z "$(tab_log)" ]
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.refused" ]
}

@test "tab lead: a Lead in another repository refuses naming both, starts nothing, and start says why" {
  tab_on
  tl_world
  tl_lead "$OTHER"
  pane alpha
  press alpha ''
  want="Alpha: this tab's Lead is in other ($OTHER), and this pane was opened for proj ($REPO): nothing started."
  until_ok 'grep -qxF -- "$want" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  until_ok 'grep -qxF -- "Alpha: this pane starts nothing until its tab'"'"'s Lead is in proj." "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(shell_runs)" -eq 0 ]
  [ -z "$(find "$REPO/.git" -name 'claude-peer.claim' -o -name 'claude-peer.lock')" ]
  [ ! -e "$REPO/.claude/worktrees" ]
  no grep -q "$(printf '\tend\t')" "$REPO/.git/claude-peer.log"
  [ -z "$(sh "$BIN" slots)" ]
  [ "$(sed -n 1p "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.refused")" = "this tab's Lead is in other, this pane was opened for proj" ]
  [ "$(sed -n 2p "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.refused")" = "$REPO" ]
  run --separate-stderr sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"alpha: its pane (pid $LAST_PANE, opened for $REPO) refuses: this tab's Lead is in other, this pane was opened for proj"*"no pane is waiting in this repository"* ]]
  [ "$(tab_log | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(tab_log)" == *"tab lead: refused: this tab's Lead is in other, this pane was opened for proj" ]]
}

@test "tab lead: a second Return refuses again with one note, and the next one starts once the Lead is right" {
  tab_on
  tl_world
  tl_lead "$OTHER"
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(pane_count alpha "nothing started.")" -eq 1 ]'
  press alpha ''
  until_ok '[ "$(pane_count alpha "nothing started.")" -eq 2 ]'
  [ "$(tab_log | wc -l | tr -d ' ')" -eq 1 ]
  tl_record "$TL_P" "$REPO" interactive
  press alpha ''
  until_ok 'grep -q "pwd=$REPO/.claude/worktrees/alpha args=.*claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.refused" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(pane_count alpha "nothing started.")" -eq 2 ]
}

@test "tab lead: a start request to a waiting pane whose Lead has moved is refused at once, hand-off or not" {
  tab_on
  tl_world
  tl_lead "$REPO"
  pane alpha
  tl_record "$TL_P" "$OTHER" interactive
  SECONDS=0
  CLAUDE_PEER_START_WAIT=30 run --separate-stderr sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"alpha: its pane (pid $LAST_PANE) refused: this tab's Lead is in other, this pane was opened for proj"* ]]
  [ "$SECONDS" -lt $((15 * ${TESTS_WAIT_SCALE:-1})) ]
  [ "$(shell_runs)" -eq 0 ]
  [ -z "$(sh "$BIN" slots)" ]
  # back in the right repository, a Return serves again and a hand-off request is refused alike
  tl_record "$TL_P" "$REPO" interactive
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  tl_record "$TL_P" "$OTHER" interactive
  SECONDS=0
  CLAUDE_PEER_START_WAIT=30 CLAUDE_PID=4242 run --separate-stderr sh "$BIN" start alpha --handoff do it
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"refused: this tab's Lead is in other"* ]]
  [ "$SECONDS" -lt $((15 * ${TESTS_WAIT_SCALE:-1})) ]
  [ "$(shell_runs)" -eq 1 ]
  no grep -q "$(printf '\tgone\t')" "$REPO/.git/claude-peer.log"
}

@test "tab lead: the refusal comes before the cap message" {
  tab_on
  tl_world
  tl_lead "$OTHER"
  fake_ideas_sessions aa proj
  pane alpha
  press alpha ''
  until_ok 'grep -qF "nothing started." "$BATS_TEST_TMPDIR/pane-alpha.out"'
  no grep -q "already open in this repository" "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "tab lead: a pane opened by an entry starts when its Lead cannot be seen, and notes it once over two starts" {
  tab_on
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha
  [ "$status" -eq 0 ]
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  [ "$(tab_log | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(tab_log)" == *"$(printf '\tAlpha\tnote\ttab lead: unverified (it2 is missing)')" ]]
}

@test "tab lead: a pane opened by an entry with no Claude on its Lead's terminal starts, with one note" {
  tab_on
  tl_world
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 zsh '-zsh'
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  [ "$(tab_log | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(tab_log)" == *"tab lead: unverified (no session on the Lead pane's terminal)" ]]
}

@test "restore check: a Lead in the pane's repository makes a waiting pane with no question, and the measurement says live=set" {
  tab_on restored
  tl_world
  tl_lead "$REPO"
  tab_rpane
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
  no grep -q "no workgroup entry was recorded" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(tab_meas | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(tab_meas)" == *$'\tlive=set\tstored=none' ]]
}

@test "restore check: a Lead in another repository prints the three lines, Return prints them again, nothing waits until the record moves" {
  tab_on restored
  tl_world
  tl_lead "$OTHER"
  tab_rpane
  until_ok '[ "$(pane_count alpha "this pane starts nothing here.")" -eq 1 ]'
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "Alpha: no workgroup entry was recorded for this pane; it would serve proj." ]
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "This tab's Lead is in other ($OTHER): this pane starts nothing here." ]
  [ "$(sed -n 3p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "Return checks again, q for a shell." ]
  no_wait_files
  press alpha ''
  until_ok '[ "$(pane_count alpha "this pane starts nothing here.")" -eq 2 ]'
  no_wait_files
  run sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  tl_record "$TL_P" "$REPO" interactive
  press alpha ''
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
  [ "$(pane_count alpha "this pane starts nothing here.")" -eq 2 ]
  [ "$(shell_runs)" -eq 0 ]
}

@test "restore check: no Lead running prints its two lines and Return makes a waiting pane" {
  tab_on restored
  tl_world
  it2_row "$TL_PANE" parentSession.id "$TL_LEAD"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tl_proc ttys900 zsh zsh
  tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "No Lead is running in this tab." ]
  [ "$(sed -n 3p "$BATS_TEST_TMPDIR/pane-alpha.out")" = "Return if this tab is proj's, q for a shell." ]
  no_wait_files
  press alpha ''
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
  [ "$(pane_count alpha "no workgroup entry")" -eq 1 ]
}

@test "restore check: with start auto and no it2, Return at the prompt starts one session with no second question, and the next start asks" {
  git config --global claude-peer.start auto
  tab_on restored
  FAKE_SHELL_SLEEP=1 tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
  [ "$(pane_count alpha "Return starts it in proj, anything else does not: ")" -eq 0 ]
  press alpha ''
  until_ok '[ "$(pane_count alpha "Return starts it in proj, anything else does not: ")" -eq 1 ]'
  [ "$(shell_runs)" -eq 1 ]
}

@test "restore check: the measurement is one line per restored pane: found, gone, none" {
  tab_on restored
  tl_world
  mkdir -p "$XDG_STATE_HOME/claude-peer/tab-lead"
  printf '%s\n' "$TL_LEAD" >"$XDG_STATE_HOME/claude-peer/tab-lead/$TL_PANE"
  it2_row "$TL_LEAD" tty /dev/ttys900
  tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  press alpha x
  until_ok '[ "$(pane_count alpha "Return if this tab is proj")" -eq 2 ]'
  press alpha ''
  until_ok "[ -s '$REPO/.git/claude-peer.wait/alpha.$LAST_PANE' ]"
  [ "$(tab_meas | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(tab_meas)" == *$'\tlive=unset\tstored=found' ]]
  kill "$LAST_PANE"
  rm -f "$XDG_STATE_HOME/claude-peer/tab-lead.restored" "$BATS_TEST_TMPDIR/tty-alpha" "$BATS_TEST_TMPDIR/pane-alpha.out"
  : >"$IT2_TABLE"; it2_row "$TL_LEAD" tty FAIL
  tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [[ "$(tab_meas)" == *$'\tlive=unset\tstored=gone' ]]
  kill "$LAST_PANE"
  rm -f "$XDG_STATE_HOME/claude-peer/tab-lead.restored" "$XDG_STATE_HOME/claude-peer/tab-lead/$TL_PANE" "$BATS_TEST_TMPDIR/tty-alpha" "$BATS_TEST_TMPDIR/pane-alpha.out"
  tab_rpane
  until_ok 'grep -q "Return if this tab is proj" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [[ "$(tab_meas)" == *$'\tlive=unset\tstored=none' ]]
}

@test "restore check: a pane a recorded entry opened stores its link to the Lead pane" {
  tab_on
  tl_world
  tl_lead "$REPO"
  pane alpha
  until_ok '[ "$(cat "$XDG_STATE_HOME/claude-peer/tab-lead/$TL_PANE" 2>/dev/null)" = "$TL_LEAD" ]'
}

@test "restore check: the prune keeps an old link whose session iTerm2 knows, removes one it does not, and leaves both with no it2" {
  tab_on
  tl_world
  tl_lead "$REPO"
  d=$XDG_STATE_HOME/claude-peer/tab-lead
  mkdir -p "$d"
  keep=cccccccc-cccc-cccc-cccc-cccccccccccc gone=dddddddd-dddd-dddd-dddd-dddddddddddd
  printf '%s\n' "$TL_LEAD" >"$d/$keep"; printf '%s\n' "$TL_LEAD" >"$d/$gone"
  touch -t 202001010000 "$d/$keep" "$d/$gone"
  it2_row "$gone" id FAIL
  pane alpha
  # the prune removes one and touches the other in either order: wait for both
  until_ok '[ ! -e "$d/$gone" ] && [ -z "$(find "$d/$keep" -mtime +1)" ]'
  # no it2: nothing is removed
  printf '%s\n' "$TL_LEAD" >"$d/$gone"; touch -t 202001010000 "$d/$gone"
  CLAUDE_PEER_IT2=/nonexistent
  export CLAUDE_PEER_IT2
  eval "$(sed -n '/^look_ok() {/,/^}/p;/^tl_it2() {/,/^}/p;/^tab_prune() {/,/^}/p' "$BIN")"
  tab_prune
  [ -e "$d/$gone" ]
}

@test "tab lead: a restored pane that cannot see its Lead asks before each start; Return starts, anything else does not" {
  tab_on restored
  FAKE_SHELL_SLEEP=1 tab_restored_pane
  press alpha ''
  until_ok '[ "$(pane_count alpha "Return starts it in proj, anything else does not: ")" -eq 1 ]'
  grep -qxF "Alpha: this tab's Lead cannot be seen (it2 is missing); this pane would start in proj." "$BATS_TEST_TMPDIR/pane-alpha.out"
  press alpha x
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(shell_runs)" -eq 0 ]
  press alpha ''
  until_ok '[ "$(pane_count alpha "Return starts it in proj, anything else does not: ")" -eq 2 ]'
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [[ "$(tab_log)" == *"tab lead: unverified (it2 is missing), started on Return" ]]
  [ "$(tab_log | wc -l | tr -d ' ')" -eq 1 ]
}

@test "tab lead: a start request to that pane is refused, nothing starts, and a later Return still asks and starts" {
  tab_on restored
  FAKE_SHELL_SLEEP=1 tab_restored_pane
  run --separate-stderr sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"refused: this tab's Lead cannot be seen (it2 is missing)"* ]]
  [ "$(shell_runs)" -eq 0 ]
  [ -z "$(sh "$BIN" slots)" ]
  grep -qxF "Alpha: this tab's Lead cannot be seen (it2 is missing): a start request was refused." "$BATS_TEST_TMPDIR/pane-alpha.out"
  run --separate-stderr sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"refuses: this tab's Lead cannot be seen (it2 is missing)"*"no pane is waiting"* ]]
  press alpha ''
  until_ok '[ "$(pane_count alpha "Return starts it in proj, anything else does not: ")" -eq 1 ]'
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.refused" ]
}

@test "tab lead: an overlay pane is checked against its leader's repository, not the overlay" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  tab_on
  tl_world
  tl_lead "$REPO"
  FAKE_SHELL_SLEEP=1 opane fake1 "$OV1"
  hold_tty fake1
  press fake1 ''
  until_ok 'grep -q "pwd=$OV1/.claude/worktrees/overlay args=.*claude-peer ov1-overlay\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" overlays | cut -f3)" = waiting ]'
  tl_record "$TL_P" "$OTHER" interactive
  press fake1 ''
  until_ok 'grep -qF "this pane starts nothing until its tab" "$BATS_TEST_TMPDIR/pane-fake1.out"'
  grep -qxF "Fake1: this tab's Lead is in other ($OTHER), and this pane was opened for proj ($REPO): nothing started." "$BATS_TEST_TMPDIR/pane-fake1.out"
  [ -z "$(grep -F "Fake1: this" "$BATS_TEST_TMPDIR/pane-fake1.out" | grep ov1)" ]
  [ "$(shell_runs)" -eq 1 ]
}

@test "tab lead: with the check off nothing asks iTerm2" {
  tl_world
  tl_lead "$OTHER"
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  [ ! -s "$IT2_LOG" ]
  [ -z "$(tab_log)" ]
}

@test "start: wakes the pane; the prompt arrives as one final argument" {
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"started"$'\t'"proj-alpha" ]
  # the claim exists a moment before the shell has run
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "fix the thing" ]
  [ "$(cat "$BATS_TEST_TMPDIR/last.n")" -eq 6 ]
  grep -q "claude-peer proj-alpha fix the thing\$" "$FAKE_SHELL_LOG"
}

@test "start: a prompt from stdin arrives byte for byte" {
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  want=$'say "hi" $HOME `x` \'y\' \\n\nsecond line'
  run sh -c 'printf "%s" "$1" | sh "$2" start alpha -' _ "$want" "$BIN"
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "$want" ]
  [ "$(cat "$BATS_TEST_TMPDIR/last.n")" -eq 6 ]
}

@test "start: --continue goes before the prompt; with no prompt it is the only extra argument" {
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  run sh "$BIN" start alpha --continue go on
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --continue go on\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  : >"$FAKE_SHELL_LOG"; rm -f "$BATS_TEST_TMPDIR/last.n"
  run sh "$BIN" start alpha --continue
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  grep -q "claude-peer proj-alpha --continue\$" "$FAKE_SHELL_LOG"
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "--continue" ]
}

# claude-peer.model: a default model for a fresh start that has none of its own
modelfix() {
  ctxfix
  printf 'title: M\nmodel: sonnet\n\nm {input}\n' >"$CLAUDE_PEER_CONTEXTS/50-m.ctx"
  printf 'title: A\nagent: plan-fable\n\na\n' >"$CLAUDE_PEER_CONTEXTS/51-a.ctx"
  printf 'title: N\n\nn\n' >"$CLAUDE_PEER_CONTEXTS/52-n.ctx"
}

@test "claude-peer.model: a plain start and a context with no model get --model" {
  modelfix
  git -C "$REPO" config claude-peer.model opus
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --model opus fix the thing\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha --context n
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --model opus n\$" "$FAKE_SHELL_LOG"'
}

@test "claude-peer.model: a context's own model wins; a context with an agent gets none" {
  modelfix
  git -C "$REPO" config claude-peer.model opus
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha --context m go
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --model sonnet m go\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha --context a
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --agent plan-fable a\$" "$FAKE_SHELL_LOG"'
  no grep -q -- "opus" "$FAKE_SHELL_LOG"
  # the key is live: a plain start takes it
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha plain
  until_ok 'grep -q "claude-peer proj-alpha --model opus plain\$" "$FAKE_SHELL_LOG"'
}

@test "claude-peer.model: --continue gets none, and so does an unset key" {
  modelfix
  git -C "$REPO" config claude-peer.model opus
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha --continue go on
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --continue go on\$" "$FAKE_SHELL_LOG"'
  no grep -q -- "--model" "$FAKE_SHELL_LOG"
  # the key is live: a plain start takes it
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha plain
  until_ok 'grep -q "claude-peer proj-alpha --model opus plain\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$REPO" config --unset claude-peer.model
  run sh "$BIN" start alpha fix it
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha fix it\$" "$FAKE_SHELL_LOG"'
}

@test "claude-peer.model: a value that could read as a flag, or holds a space, is ignored with one stderr line" {
  git -C "$REPO" config claude-peer.model -x
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha fix the thing\$" "$FAKE_SHELL_LOG"'
  [ "$(grep -c "claude-peer: claude-peer.model '-x' is not a model name; ignored" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 1 ]
  no grep -q -- "--model" "$FAKE_SHELL_LOG"
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$REPO" config claude-peer.model 'a b'
  run sh "$BIN" start alpha again
  until_ok 'grep -q "claude-peer proj-alpha again\$" "$FAKE_SHELL_LOG"'
  grep -q "claude-peer.model 'a b' is not a model name; ignored" "$BATS_TEST_TMPDIR/pane-alpha.out"
  no grep -q -- "--model" "$FAKE_SHELL_LOG"
}

@test "claude-peer.permission-mode: a fresh and a continued start get --permission-mode, an unset key none" {
  git -C "$REPO" config claude-peer.permission-mode auto
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --permission-mode auto fix the thing\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha --continue go on
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --continue --permission-mode auto go on\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$REPO" config --unset claude-peer.permission-mode
  run sh "$BIN" start alpha plain
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha plain\$" "$FAKE_SHELL_LOG"'
  [ "$(grep -c -- "--permission-mode" "$FAKE_SHELL_LOG")" -eq 2 ]
}

@test "claude-peer.permission-mode: bypassPermissions and a value with a space are ignored with one stderr line" {
  git -C "$REPO" config claude-peer.permission-mode bypassPermissions
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha fix the thing\$" "$FAKE_SHELL_LOG"'
  [ "$(grep -c "claude-peer: claude-peer.permission-mode 'bypassPermissions' is not a permission mode; ignored" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 1 ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$REPO" config claude-peer.permission-mode 'two words'
  run sh "$BIN" start alpha again
  until_ok 'grep -q "claude-peer proj-alpha again\$" "$FAKE_SHELL_LOG"'
  grep -q "claude-peer.permission-mode 'two words' is not a permission mode; ignored" "$BATS_TEST_TMPDIR/pane-alpha.out"
  no grep -q -- "--permission-mode" "$FAKE_SHELL_LOG"
}

@test "start: no waiting pane is 4, a running slot is 3, a prompt that begins with - is 2" {
  run sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$output" == *"no pane is waiting in this repository"* ]]
  hold alpha
  run sh "$BIN" start alpha
  [ "$status" -eq 3 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"running"$'\t'"proj-alpha" ]
  run sh "$BIN" start beta -- -x
  [ "$status" -eq 2 ]
  run sh "$BIN" start beta -x
  [ "$status" -eq 2 ]
  run sh "$BIN" start 'Bad Slot'
  [ "$status" -eq 1 ]
  [ "$(shell_runs)" -eq 0 ]
}

@test "start: two leaders' panes for one slot, --leader picks one, an unrelated directory neither" {
  FAKE_SHELL_SLEEP=2 pane alpha "$REPO" a
  mkdir "$REPO/sub" "$REPO/other"
  FAKE_SHELL_SLEEP=2 pane alpha "$REPO/sub" b
  pb=$LAST_PANE
  cd "$REPO/other"
  run sh "$BIN" start alpha
  [ "$status" -eq 4 ]
  [[ "$output" == *"$REPO"*"$REPO/sub"* ]]
  [ "$(sh "$BIN" slots | grep -c waiting)" -eq 2 ]
  run sh "$BIN" start alpha --leader "$REPO/sub"
  [ "$status" -eq 0 ]
  run sh "$BIN" peers
  [ "$(printf '%s' "$output" | cut -f2,3)" = "$pb"$'\t'"$REPO/sub" ]
  [ "$(sh "$BIN" slots | grep -c waiting)" -eq 1 ]
}

@test "start: a pane with no terminal still starts on a request" {
  FAKE_SHELL_SLEEP=2 PANE_TTY=/nonexistent pane alpha
  run sh "$BIN" start alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"started"$'\t'"proj-alpha" ]]
}

# A pane iTerm2 did not reattach after a quit keeps running with no terminal. One that
# had a terminal and lost it ends; one that never had one waits for a request.

# lose_tty <tag>: the terminal goes away as iTerm2's does: the reader is cut short with
# no line, and what it read from no longer exists
lose_tty() {
  local t=$BATS_TEST_TMPDIR/tty-$1
  ( exec 3>"$t"; rm -f "$t"; exec 3>&- ) &
  PANES="$PANES $!"
}

pane_ended() { until_ok "! kill -0 '$1' 2>/dev/null"; }

@test "a waiting pane whose terminal is gone ends and leaves no wait file" {
  pane alpha
  lose_tty alpha
  pane_ended "$LAST_PANE"
  no_wait_files
  [ -z "$(sh "$BIN" slots)" ]
}

@test "a pane at the numbered list whose terminal is gone ends too" {
  git config --global claude-peer.picker list
  pane alpha
  pane_says alpha "$LISTHINT"
  lose_tty alpha
  pane_ended "$LAST_PANE"
  no_wait_files
}

@test "a pane whose fzf fails after the terminal is gone ends instead of using the list" {
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_RC=2 FAKE_FZF_SLEEP=2 pane alpha
  rm -f "$BATS_TEST_TMPDIR/tty-alpha"   # no reader is open while fzf runs, so nothing to cut short
  pane_ended "$LAST_PANE"
  no_wait_files
  no grep -qF 'fzf failed' "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "a pane with no terminal from the start keeps waiting, and start still wakes it" {
  FAKE_SHELL_SLEEP=1 PANE_TTY=/nonexistent pane alpha
  sleep 1
  kill -0 "$LAST_PANE"
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
  run sh "$BIN" start alpha
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
}

@test "slots, panes and start skip a wait file whose first line is not a directory" {
  sleep 30 & sp=$!
  PANES="$PANES $sp"
  w=$REPO/.git/claude-peer.wait
  mkdir -p "$w"
  printf '%s\n%s\n%s\n' 'claude-peer: fzf failed (exit 2); using the list' "$LISTHINT" 'Beta ▸ /tmp' >"$w/beta.$sp"
  [ -z "$(sh "$BIN" slots)" ]
  [ -z "$(sh "$BIN" panes)" ]
  run sh "$BIN" start beta
  [ "$status" -eq 4 ]
}

@test "a wait file with a dead pid is reaped by the next pane even when its first line is not a directory" {
  w=$REPO/.git/claude-peer.wait
  mkdir -p "$w"
  printf 'junk\n3\n' >"$w/beta.2147483646"
  pane alpha
  no ls "$w/beta.2147483646" 2>/dev/null
}

@test "start: a slot the pane did not start with is still started in it" {
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start beta
  [ "$status" -eq 0 ]
  [ "$output" = "beta"$'\t'"$REPO/.claude/worktrees/beta"$'\t'"started"$'\t'"proj-beta" ]
  [ ! -e "$REPO/.claude/worktrees/alpha" ]
}

@test "stop: TERMs an idle session, refuses a busy one, --force stops anything under the claim" {
  cfg=$BATS_TEST_TMPDIR/cfg
  mkdir -p "$cfg/sessions"
  export CLAUDE_CONFIG_DIR=$cfg
  run sh "$BIN" stop alpha
  [ "$status" -eq 3 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"not-running" ]
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha is unknown; stop --force to stop it anyway"* ]]
  printf '{"pid": %s, "status": "busy"}\n' "$sp" >"$cfg/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha is busy; stop --force"* ]]
  kill -0 "$sp"
  printf '{"pid": %s, "status": "idle"}\n' "$sp" >"$cfg/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"stopped" ]
  no kill -0 "$sp" 2>/dev/null
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ -d "$REPO/.claude/worktrees/alpha" ]
}

@test "stop: the default config directory is searched with no CLAUDE_CONFIG_DIR and no profile mapping" {
  unset CLAUDE_CONFIG_DIR
  mkdir -p "$HOME/.claude/sessions"
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  printf '{"pid": %s, "status": "idle"}\n' "$sp" >"$HOME/.claude/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"stopped" ]]
  no kill -0 "$sp" 2>/dev/null
}

@test "stop --force: no registry record, every process under the claim is stopped" {
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/empty
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  run sh "$BIN" stop alpha --force
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"stopped" ]]
  no kill -0 "$sp" 2>/dev/null
}

# A live fixture session in slot alpha (the fake shell, a child of the claim's pid), its registry
# directory in $cfg and its pid in $sp; STOP_HANDOFF=1 starts it as a hand-off.
stop_fixture() {
  cfg=$BATS_TEST_TMPDIR/cfg; mkdir -p "$cfg/sessions"; export CLAUDE_CONFIG_DIR=$cfg
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  if [ -n "${STOP_HANDOFF-}" ]; then CLAUDE_PID=4242 sh "$BIN" start alpha --handoff the task >/dev/null
  else sh "$BIN" start alpha >/dev/null; fi
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
}
# status, then more JSON members (each led by a comma)
stop_record() {
  printf '{"pid":%s,"sessionId":"aaaa-bbbb","name":"proj-alpha","status":"%s"%s}\n' "$sp" "$1" "${2-}" >"$cfg/sessions/$sp.json"
}

@test "stop: a shell session is stopped only after a done since it started; every refusal is a note" {
  stop_fixture
  stop_record shell
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha has a background shell and no done since it started; stop --force"* ]]
  kill -0 "$sp"
  [ "$(grep -c '	note	stop refused: Alpha has a background shell and no done since it started$' "$REPO/$LOG")" -eq 1 ]
  printf '2000-01-01T00:00:00Z\tAlpha\tdone\tbefore it started\n' >>"$REPO/$LOG"
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  kill -0 "$sp"
  stop_record busy
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  grep -q '	note	stop refused: Alpha is busy$' "$REPO/$LOG"
  stop_record shell
  sh "$BIN" log --as Alpha done "DONE: report" >/dev/null
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"stopped" ]]
  no kill -0 "$sp" 2>/dev/null
}

@test "stop: a record named for another session is refused, --force or not, and nothing is signalled" {
  stop_fixture
  printf '{"pid":%s,"name":"other-alpha","status":"idle"}\n' "$sp" >"$cfg/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha is not the session its claim names"* ]]
  run sh "$BIN" stop alpha --force
  [ "$status" -eq 5 ]
  kill -0 "$sp"
  [ "$(grep -c '	note	stop refused: Alpha is not the session its claim names$' "$REPO/$LOG")" -eq 2 ]
  [ ! -e "$(stopmark)" ]
}

@test "stop: the process must be the one the record names (procStart), and a different one is left alive" {
  stop_fixture
  stop_record idle ',"procStart":"Mon Jan 1 00:00:00 2001"'
  run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha is not the process its record names"* ]]
  kill -0 "$sp"
  grep -q '	note	stop refused: Alpha is not the process its record names$' "$REPO/$LOG"
  [ ! -e "$(stopmark)" ]
  # as Claude Code writes it: single spaces, where ps pads a one-digit day
  ps_start=$(TZ=UTC LC_ALL=C ps -o lstart= -p "$sp" | tr -s ' ' | sed 's/^ //; s/ $//')
  stop_record idle ",\"procStart\":\"$ps_start\""
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  no kill -0 "$sp" 2>/dev/null
}

@test "stop: the line carries the session id and whether a done was logged; log show is unchanged" {
  stop_fixture
  stop_record idle
  # The log and the claim count whole seconds, and the restart below starts a session in the
  # same second as this one: a done stamped now would sit inside the second session's first
  # second. So the claim starts 10 s ago and the done is logged 5 s ago.
  cf=$(claim_of "$REPO/.claude/worktrees/alpha"); now=$(date +%s)
  sed "7s/.*/$((now - 10))/" "$cf" >"$cf.new" && mv "$cf.new" "$cf"
  printf '%s\tAlpha\tdone\tDONE: report\n' "$(date -u -d "@$((now - 5))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$((now - 5))" +%Y-%m-%dT%H:%M:%SZ)" >>"$REPO/$LOG"
  before=$(sh "$BIN" log show)
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  [ "$(grep '	stop	' "$REPO/$LOG" | cut -f2-6)" = "Lead"$'\t'"stop"$'\t'"Alpha by Lead"$'\t'"session=aaaa-bbbb"$'\t'"report=logged" ]
  [ "$(sh "$BIN" log show)" = "$before" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  : >"$BATS_TEST_TMPDIR/shpid"
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  printf '{"pid":%s,"sessionId":"a b","status":"idle"}\n' "$sp" >"$cfg/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  [ "$(grep '	stop	' "$REPO/$LOG" | tail -1 | cut -f5,6)" = "session=-"$'\t'"report=none" ]
}

@test "stop: a hand-off stopped with no done since it started says so on stderr; a plain start does not" {
  STOP_HANDOFF=1 stop_fixture
  stop_record idle
  sh "$BIN" stop alpha >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
  grep -qF 'claude-peer: alpha logged no done since it started, so its report is not in: claude-peer start alpha --continue --handoff -- "write the report you owe"' "$BATS_TEST_TMPDIR/err"
  [ "$(wc -l <"$BATS_TEST_TMPDIR/err" | tr -d ' ')" -eq 1 ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  : >"$BATS_TEST_TMPDIR/shpid"
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  stop_record idle
  sh "$BIN" stop alpha >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
  [ ! -s "$BATS_TEST_TMPDIR/err" ]
}

# A session whose worktree is gone: a fixture pane (pid $op) with a child (pid $oc) holding
# a registry record named for slot gamma, and the pane's .term file in the wait directory.
orphan_fixture() {
  cfg=$BATS_TEST_TMPDIR/cfg; mkdir -p "$cfg/sessions"; export CLAUDE_CONFIG_DIR=$cfg
  owd=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/claude-peer.wait
  mkdir -p "$owd"
  sh -c 'sleep 30 & echo $! >"$1"; wait' sh "$BATS_TEST_TMPDIR/ocpid" 3>&- 2>/dev/null &
  op=$!
  PANES="$PANES $op"
  until_ok '[ -s "$BATS_TEST_TMPDIR/ocpid" ]'
  oc=$(cat "$BATS_TEST_TMPDIR/ocpid")
  PANES="$PANES $oc"
  printf -- '-\n-\n' >"$owd/gamma.$op.term"
}
# status, then more JSON members (each led by a comma)
orphan_record() {
  printf '{"pid":%s,"sessionId":"aaaa-bbbb","name":"proj-gamma","status":"%s"%s}\n' "$oc" "$1" "${2-}" >"$cfg/sessions/$oc.json"
}
# <minutes>: the JSON member for a status that last changed that long ago
idle_for() { printf ',"statusUpdatedAt":%s' $(( ($(date +%s) - $1 * 60) * 1000 )); }
# rewrite line 4 of alpha's claim, who started it
claim_by() {
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  awk -v v="$1" 'NR == 4 { $0 = v } 1' "$cl" >"$cl.new" && mv "$cl.new" "$cl"
}

@test "stop: a session whose worktree is gone is found by its pane and stopped; the line says so" {
  orphan_fixture
  orphan_record idle
  run sh "$BIN" stop gamma
  [ "$status" -eq 0 ]
  [ "$output" = "gamma"$'\t'"$REPO/.claude/worktrees/gamma"$'\t'"stopped" ]
  no kill -0 "$oc" 2>/dev/null
  [ "$(grep '	stop	' "$REPO/$LOG" | cut -f2-7)" = "proj"$'\t'"stop"$'\t'"Gamma by proj"$'\t'"session=aaaa-bbbb"$'\t'"report=none"$'\t'"worktree=gone" ]
}

@test "stop: an orphan that is busy is refused and kept; --force stops it" {
  orphan_fixture
  orphan_record busy
  run sh "$BIN" stop gamma
  [ "$status" -eq 5 ]
  [[ "$output" == *"gamma is busy; stop --force"* ]]
  grep -q '	note	stop refused: Gamma is busy$' "$REPO/$LOG"
  kill -0 "$oc"
  run sh "$BIN" stop gamma --force
  [ "$status" -eq 0 ]
  no kill -0 "$oc" 2>/dev/null
}

@test "stop: a pane that is waiting is no orphan, nor is one whose record names another slot" {
  orphan_fixture
  orphan_record idle
  printf '%s\n' "$REPO" >"$owd/gamma.$op"
  run sh "$BIN" stop gamma
  [ "$status" -eq 3 ]
  [[ "$output" == *$'\t'"not-running" ]]
  kill -0 "$oc"
  rm "$owd/gamma.$op"
  run sh "$BIN" stop zeta
  [ "$status" -eq 3 ]
  kill -0 "$oc"
}

@test "stop: a Claude caller is held off a pane-started peer until it has sat idle pane-idle-minutes" {
  stop_fixture
  claim_by pane
  stop_record idle "$(idle_for 59)"
  CLAUDE_PID=1234 run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha was started at its pane and was active 59m ago; stop --force"* ]]
  grep -q '	note	stop refused: Alpha was started at its pane and was active 59m ago$' "$REPO/$LOG"
  kill -0 "$sp"
  stop_record idle
  CLAUDE_PID=1234 run sh "$BIN" stop alpha
  [ "$status" -eq 5 ]
  [[ "$output" == *"alpha was started at its pane and its record has no time"* ]]
  stop_record idle "$(idle_for 61)"
  CLAUDE_PID=1234 run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  no kill -0 "$sp" 2>/dev/null
}

@test "stop: the operator's own shell is never held, and neither is pane-idle-minutes 0" {
  stop_fixture
  claim_by pane
  stop_record idle "$(idle_for 59)"
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  : >"$BATS_TEST_TMPDIR/shpid"
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  claim_by pane
  stop_record idle "$(idle_for 1)"
  git config claude-peer.pane-idle-minutes 0
  CLAUDE_PID=1234 run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  no kill -0 "$sp" 2>/dev/null
}

@test "stop: a hand-off peer is never held by the pane clock; an orphan is" {
  STOP_HANDOFF=1 stop_fixture
  stop_record idle "$(idle_for 1)"
  CLAUDE_PID=1234 run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  no kill -0 "$sp" 2>/dev/null
  orphan_fixture
  orphan_record idle "$(idle_for 59)"
  CLAUDE_PID=1234 run sh "$BIN" stop gamma
  [ "$status" -eq 5 ]
  [[ "$output" == *"gamma was started at its pane and was active 59m ago"* ]]
  kill -0 "$oc"
  git config claude-peer.pane-idle-minutes 30
  CLAUDE_PID=1234 run sh "$BIN" stop gamma
  [ "$status" -eq 0 ]
  no kill -0 "$oc" 2>/dev/null
}

@test "claude-peer.start = auto: the pane starts a session after the settle delay, then waits" {
  git config claude-peer.start auto
  mkfifo "$BATS_TEST_TMPDIR/tty-alpha"
  CLAUDE_PEER_SETTLE=2 FAKE_SHELL_SLEEP=1 CLAUDE_PEER_TTY="$BATS_TEST_TMPDIR/tty-alpha" \
    sh "$BIN" run --as alpha --wait >"$BATS_TEST_TMPDIR/pane-alpha.out" 2>&1 3>&- &
  PANES="$PANES $!"
  sleep 0.5
  [ "$(shell_runs)" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(shell_runs)" -eq 1 ]
}

@test "the pool: a taken name sends the pane to the pool's fifth, and says so" {
  hold alpha
  pane alpha
  press alpha ''
  until_ok 'grep -q "claude-peer proj-epsilon\$" "$FAKE_SHELL_LOG"'
  grep -qF "Epsilon (this pane's Alpha is in use by the peers of $REPO/sub)" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ ! -e "$REPO/.claude/worktrees/beta" ]
}

@test "the pool: a pane takes its own slot when free, whatever order the panes start in" {
  FAKE_SHELL_SLEEP=3 pane gamma
  press gamma ''
  until_ok 'grep -q "claude-peer proj-gamma\$" "$FAKE_SHELL_LOG"'
  no grep -q "Gamma (" "$BATS_TEST_TMPDIR/pane-gamma.out"
}

@test "the pool: with every name held the pane says so and goes on waiting" {
  git config claude-peer.slots 'alpha beta'
  hold alpha
  hold beta
  pane alpha
  press alpha ''
  until_ok 'grep -q "all 2 slots are in use in $REPO" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  until_ok '[ "$(grep -c "Return tries again" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 1 ]'
  [ "$(sh "$BIN" slots | grep -c waiting)" -eq 1 ]
  [ "$(shell_runs)" -eq 0 ]
  no grep -q "	end	" "$REPO/$LOG" 2>/dev/null
}

@test "the pool: a configured pool falls back to a free one of the first four" {
  git config claude-peer.slots 'alpha beta gamma delta epsilon'
  hold alpha
  hold epsilon
  pane alpha
  press alpha ''
  until_ok 'grep -q "claude-peer proj-beta\$" "$FAKE_SHELL_LOG"'
}

@test "start next: the pane's own slot when free, else by the pool; all held is 3" {
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start next
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"started"$'\t'"proj-alpha" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git config claude-peer.slots 'alpha beta'
  hold alpha
  hold beta
  run sh "$BIN" start next
  [ "$status" -eq 3 ]
  [[ "$output" == *"all 2 slots are in use"* ]]
}

@test "a waiting pane's stale files are cleared by the next pane that registers" {
  mkdir -p "$REPO/.git/claude-peer.wait"
  w=$REPO/.git/claude-peer.wait
  : >"$w/alpha.2147483646"; : >"$w/alpha.2147483646.key"; : >"$w/beta.2147483646.start"
  pane gamma
  if ls "$w" | grep 2147483646; then return 1; fi
  [ "$(sh "$BIN" slots | cut -f1)" = gamma ]
}

@test "a killed pane takes its reader and its wait file with it" {
  pane alpha
  pp=$LAST_PANE
  # the wait file exists before the pane draws and forks its reader: wait for the reader
  until_ok 'grep -q "^Alpha: Return" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  until_ok 'kids=$(ps -Ao pid=,ppid= | awk -v p="$pp" "\$2 == p { print \$1 }"); [ -n "$kids" ]'
  kill "$pp"
  until_ok '! kill -0 $pp 2>/dev/null'
  for k in $kids; do until_ok "! kill -0 $k 2>/dev/null"; done
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
}

# panes and the terminal file a pane records beside its wait file

term_of() { cat "$REPO/.git/claude-peer.wait/$1.$2.term"; }

@test "a pane records its terminal: the session id without its w0t0p0 prefix, and the suite" {
  unset IT2_SUITE
  ITERM_SESSION_ID=w1t2p3:ABCD-1234 pane alpha
  [ "$(term_of alpha "$LAST_PANE")" = "ABCD-1234"$'\n'"-" ]
  IT2_SUITE=bench ITERM_SESSION_ID=w0t0p1:EF56 pane beta
  [ "$(term_of beta "$LAST_PANE")" = "EF56"$'\n'"bench" ]
}

@test "outside iTerm2 the pane records - and waits as before" {
  unset ITERM_SESSION_ID IT2_SUITE
  pane alpha
  [ "$(term_of alpha "$LAST_PANE")" = "-"$'\n'"-" ]
  ITERM_SESSION_ID= pane beta
  [ "$(term_of beta "$LAST_PANE")" = "-"$'\n'"-" ]
  run sh "$BIN" slots
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1,2)" = "alpha"$'\t'"waiting"$'\n'"beta"$'\t'"waiting" ]
}

@test "panes: a waiting pane and a running one, each with its id and its session name" {
  unset IT2_SUITE
  ITERM_SESSION_ID=w0t0p1:AAAA pane alpha
  wp=$LAST_PANE
  ITERM_SESSION_ID=w0t0p2:BBBB IT2_SUITE=bench FAKE_SHELL_SLEEP=8 pane beta
  rp=$LAST_PANE
  press beta ''
  wait_claim "$REPO/.claude/worktrees/beta"
  run sh "$BIN" panes
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"waiting"$'\t'"$wp"$'\t'"$REPO"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"AAAA"$'\t'"-"$'\t'"proj-alpha"$'\n'"beta"$'\t'"running"$'\t'"$rp"$'\t'"$REPO"$'\t'"$REPO/.claude/worktrees/beta"$'\t'"BBBB"$'\t'"bench"$'\t'"proj-beta" ]
  cd "$BATS_TEST_TMPDIR"
  run sh "$BIN" panes "$REPO"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 2 ]
}

@test "panes --all: every repository's panes from the machine-wide index; the file goes with the pane and a dead pid's is removed" {
  unset IT2_SUITE
  ITERM_SESSION_ID=w0t0p1:AAAA pane alpha
  wp=$LAST_PANE
  idx=$HOME/.local/state/claude-peer/panes
  [ "$(cat "$idx/$wp")" = "$REPO" ]
  printf '%s\n' "$REPO" >"$idx/999999"
  cd "$BATS_TEST_TMPDIR"
  run sh "$BIN" panes --all
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"waiting"$'\t'"$wp"$'\t'"$REPO"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"AAAA"$'\t'"-"$'\t'"proj-alpha" ]
  [ ! -e "$idx/999999" ]
  kill -TERM "$wp"
  until_ok '[ ! -e "$idx/$wp" ]'
}

@test "panes: a pane without the file prints - and -" {
  pane alpha
  rm "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.term"
  run sh "$BIN" panes
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"waiting"$'\t'"$LAST_PANE"$'\t'"$REPO"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"-"$'\t'"-"$'\t'"proj-alpha" ]
}

@test "the terminal file stays while a session runs and goes when the pane ends" {
  ITERM_SESSION_ID=w0t0p1:AAAA FAKE_SHELL_SLEEP=8 pane alpha
  pp=$LAST_PANE
  press alpha ''
  wait_claim "$REPO/.claude/worktrees/alpha"
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$pp" ]
  [ "$(term_of alpha "$pp" | sed -n 1p)" = AAAA ]
  kill "$pp"
  until_ok '! kill -0 $pp 2>/dev/null'
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
}

@test "slots, peers and waiters do not list the terminal file" {
  pane alpha
  [ -f "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.term" ]
  : >"$REPO/.git/claude-peer.wait/beta.$LAST_PANE.term"
  run sh "$BIN" slots
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  [ -z "$(sh "$BIN" peers)" ]
  [ "$(sh "$BIN" panes | wc -l | tr -d ' ')" -eq 1 ]
}

@test "panes outside a repository prints nothing and exits 0" {
  mkdir "$BATS_TEST_TMPDIR/plain"
  cd "$BATS_TEST_TMPDIR/plain"
  run sh "$BIN" panes
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run sh "$BIN" panes "$BATS_TEST_TMPDIR/nope"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run sh "$BIN" panes a b
  [ "$status" -eq 2 ]
}

@test "hermes --wait: asks hermes_peer to wait for Return, unless claude-peer.start is auto" {
  run sh "$BIN" hermes --wait
  [ "$status" -eq 0 ]
  [[ "$output" == *"hermeswait=1"* ]]
  run sh "$BIN" hermes
  [[ "$output" == *"hermeswait=unset"* ]]
  git config claude-peer.start auto
  run sh "$BIN" hermes --wait -- --foo
  [[ "$output" == *"hermeswait=unset"* ]]
  [[ "$output" == *' claude-peer --foo' ]]
}

# --- the coordination log ---------------------------------------------------------

# slot_wt <slot> <Label>: a slot worktree with a live claim (the test's own pid),
# led from $REPO
slot_wt() {
  git worktree add -q --detach "$REPO/.claude/worktrees/$1" HEAD
  printf '%s\n%s\n%s\n' "$$" "$REPO" "$2" >"$(claim_of "$REPO/.claude/worktrees/$1")"
}

LOG=.git/claude-peer.log

@test "log claim: a shared path is one overlap line, the exit is 0, and the claim is in the log" {
  slot_wt alpha Alpha; slot_wt beta Beta
  mkdir -p "$REPO/lib/sub"
  cd "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" log claim rework the lib -- lib/sub
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cd "$REPO/.claude/worktrees/beta"
  run sh "$BIN" log claim tidy the helpers -- lib/sub/x.sh docs
  [ "$status" -eq 0 ]
  [ "$output" = "overlap"$'\t'"Alpha"$'\t'"lib/sub"$'\t'"rework the lib" ]
  [ "$(wc -l <"$REPO/$LOG" | tr -d ' ')" -eq 2 ]
  [ "$(cut -f2,3,4,5 "$REPO/$LOG" | sed -n 2p)" = "Beta"$'\t'"claim"$'\t'"tidy the helpers"$'\t'"lib/sub/x.sh" ]
  [[ "$(cut -f1 "$REPO/$LOG" | sed -n 1p)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "log claim: a directory overlaps what is under it, both ways; paths are taken from the cwd or absolute; the top overlaps all" {
  slot_wt alpha Alpha; slot_wt beta Beta
  cd "$REPO/.claude/worktrees/alpha"
  mkdir -p bin
  sh "$BIN" log claim a -- bin/tool
  cd "$REPO/.claude/worktrees/beta"
  run sh "$BIN" log claim b -- bin/
  [ "$output" = "overlap"$'\t'"Alpha"$'\t'"bin/tool"$'\t'"a" ]
  run sh "$BIN" log claim c -- bin/tool2
  [ -z "$output" ]
  mkdir -p bin; cd bin
  run sh "$BIN" log claim d -- tool
  [ "$output" = "overlap"$'\t'"Alpha"$'\t'"bin/tool"$'\t'"a" ]
  run sh "$BIN" log claim e -- "$REPO/.claude/worktrees/beta/bin/tool"
  [[ "$output" == *"overlap"$'\t'"Alpha"$'\t'"bin/tool"* ]]
  cd "$REPO/.claude/worktrees/beta"
  run sh "$BIN" log claim f -- .
  [ "$output" = "overlap"$'\t'"Alpha"$'\t'"bin/tool"$'\t'"a" ]
  run sh "$BIN" log claim no paths at all
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "log: done closes the caller's claims, a stop line closes that label's, claims of nobody else are touched" {
  slot_wt alpha Alpha; slot_wt beta Beta
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log claim a -- lib
  cd "$REPO/.claude/worktrees/beta"
  sh "$BIN" log claim b -- other
  run sh "$BIN" log claim c -- lib
  [ "$(printf '%s\n' "$output" | grep -c '^overlap')" -eq 1 ]
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log done finished
  cd "$REPO/.claude/worktrees/beta"
  run sh "$BIN" log claim d -- lib
  [ -z "$output" ]
  # a stop line for Beta closes Beta's claims, whoever wrote it
  cd "$REPO"
  sh "$BIN" log --as Gamma claim g -- other
  printf '2000-01-01T00:00:00Z\tLead\tstop\tBeta by Lead\n' >>"$REPO/$LOG"
  run sh "$BIN" log --as Gamma claim h -- lib
  [ -z "$output" ]
  run sh "$BIN" log show
  [ "$(printf '%s\n' "$output" | cut -f2,3 | sort | tr '\n' ' ')" = "Gamma"$'\t'"claim Gamma"$'\t'"claim " ]
}

@test "log: who is the slot's label in a claimed worktree, Lead where a live claim names the cwd, the directory name elsewhere, and --as wins" {
  slot_wt alpha Alpha
  cd "$REPO/.claude/worktrees/alpha"
  mkdir sub; cd sub
  sh "$BIN" log note from a slot
  cd "$REPO"
  sh "$BIN" log note from the leader
  mkdir "$BATS_TEST_TMPDIR/elsewhere"; git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/elsewhere/other" HEAD
  cd "$BATS_TEST_TMPDIR/elsewhere/other"
  sh "$BIN" log note from nowhere
  sh "$BIN" log --as Zed note overridden
  [ "$(cut -f2,3,4 "$REPO/$LOG")" = "Alpha"$'\t'"note"$'\t'"from a slot"$'\n'"Lead"$'\t'"note"$'\t'"from the leader"$'\n'"other"$'\t'"note"$'\t'"from nowhere"$'\n'"Zed"$'\t'"note"$'\t'"overridden" ]
}

@test "log: a tab or newline in text or a path is written as a space, one line per entry" {
  cd "$REPO"
  sh "$BIN" log --as X note "$(printf 'one\ttwo\nthree')"
  sh "$BIN" log --as X claim "$(printf 'a\tb\nc')" -- "$(printf 'p\tq')"
  [ "$(wc -l <"$REPO/$LOG" | tr -d ' ')" -eq 2 ]
  [ "$(sed -n 1p "$REPO/$LOG" | cut -f4)" = "one two three" ]
  [ "$(sed -n 2p "$REPO/$LOG" | cut -f4,5 | tr '\t' '|')" = "a b c|p q" ]
}

@test "log show: open claims and the last day's notes; --all is the file; outside a repository nothing, exit 0" {
  cd "$REPO"
  printf '2000-01-01T00:00:00Z\tOld\tnote\tancient\n2000-01-01T00:00:00Z\tOld\tclaim\tstill open\tlib\n' >"$REPO/$LOG"
  sh "$BIN" log --as New note recent
  run sh "$BIN" log show
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f2,3,4 | tr '\t' '|')" = "Old|claim|still open"$'\n'"New|note|recent" ]
  run sh "$BIN" log show --all
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 3 ]
  cd "$BATS_TEST_TMPDIR"; mkdir -p norepo; cd norepo
  run sh "$BIN" log show
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run sh "$BIN" log note x
  [ "$status" -eq 1 ]
}

# A postbox stub that records each call; the call is detached, so wait for it.
pb_stub() {
  export CLAUDE_PEER_POSTBOX="$BATS_TEST_TMPDIR/bin/postbox" PB_CALLS="$BATS_TEST_TMPDIR/pb.calls"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$PB_CALLS"\n' >"$CLAUDE_PEER_POSTBOX"
  chmod +x "$CLAUDE_PEER_POSTBOX"
}
pb_wait() { # count; the tries times TESTS_WAIT_SCALE, which the parallel CI jobs set
  local i
  for i in $(seq 1 $((40 * ${TESTS_WAIT_SCALE:-1}))); do [ "$(grep -c . "$PB_CALLS" 2>/dev/null || echo 0)" -ge "$1" ] && return 0; sleep 0.05; done
  return 1
}

@test "log: a tab's claim, note and done each call postbox lead-news for its claim's leader" {
  pb_stub; slot_wt alpha Alpha
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log claim fix thing -- lib; pb_wait 1
  sh "$BIN" log note halfway; pb_wait 2
  sh "$BIN" log done; pb_wait 3
  [ "$(cat "$PB_CALLS")" = "lead-news $REPO - -"$'\n'"lead-news $REPO - -"$'\n'"lead-news $REPO - -" ]
}

@test "log: Lead's lines, the leader directory's while a tab runs, and log show call nothing" {
  pb_stub; slot_wt alpha Alpha
  cd "$REPO"
  sh "$BIN" log --as Lead note mine
  sh "$BIN" log note from the leader
  sh "$BIN" log show >/dev/null
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log --as Lead note also mine
  sleep 0.5
  [ ! -e "$PB_CALLS" ]
}

@test "log: Hermes from a directory with no claim passes the main checkout" {
  pb_stub
  mkdir "$BATS_TEST_TMPDIR/elsewhere"; git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/elsewhere/h" HEAD
  cd "$BATS_TEST_TMPDIR/elsewhere/h"
  sh "$BIN" log --as Hermes note x; pb_wait 1
  [ "$(cat "$PB_CALLS")" = "lead-news $REPO - -" ]
}

@test "log: without an executable postbox, claim exits 0 and prints exactly its overlap lines" {
  export CLAUDE_PEER_POSTBOX="$BATS_TEST_TMPDIR/nope"
  slot_wt alpha Alpha; slot_wt beta Beta
  cd "$REPO/.claude/worktrees/alpha"; sh "$BIN" log claim a -- lib
  cd "$REPO/.claude/worktrees/beta"
  run sh "$BIN" log claim b -- lib
  [ "$status" -eq 0 ]
  [ "$output" = "overlap"$'\t'"Alpha"$'\t'"lib"$'\t'"a" ]
}

@test "log: every worktree reads the one file in the common git directory; a bad verb is usage" {
  slot_wt alpha Alpha
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log note hello
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-peer.log" ]
  [ -f "$REPO/$LOG" ]
  run sh "$BIN" log bogus
  [ "$status" -eq 2 ]
  run sh "$BIN" log claim
  [ "$status" -eq 2 ]
}

@test "start and stop each append their line, and the prompt is passed on untouched" {
  cfg=$BATS_TEST_TMPDIR/cfg
  mkdir -p "$cfg/sessions"
  export CLAUDE_CONFIG_DIR=$cfg
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  sh "$BIN" start alpha some words >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "some words" ]
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  [ "$(cut -f2,3,4 "$REPO/$LOG")" = "Lead"$'\t'"start"$'\t'"Alpha by Lead" ]
  printf '{"pid": %s, "status": "idle"}\n' "$sp" >"$cfg/sessions/$sp.json"
  sh "$BIN" stop alpha >/dev/null
  # the pane's `end` races `stop`'s line; both are there, in either order
  until_ok '[ "$(grep -c . "$REPO/$LOG")" -eq 3 ]'
  grep -qx "Lead"$'\t'"stop"$'\t'"Alpha by Lead" <(cut -f2,3,4 "$REPO/$LOG")
  grep -Eqx "Alpha"$'\t'"end"$'\t'"Alpha ended after [0-9]+s \(some words\) \(stopped by Lead\)" <(cut -f2,3,4 "$REPO/$LOG")
}

@test "end: a session that ends logs one end line, which closes its label's claims" {
  FAKE_SHELL_SLEEP=1 pane alpha
  sh "$BIN" log --as Alpha claim fixing -- some/file >/dev/null
  sh "$BIN" start alpha the task >/dev/null
  until_ok 'grep -q "	end	" "$REPO/$LOG"'
  [ "$(grep -c "	end	" "$REPO/$LOG")" -eq 1 ]
  [[ "$(grep "	end	" "$REPO/$LOG" | cut -f2,3,4)" =~ ^Alpha$'\t'end$'\t'Alpha\ ended\ after\ [0-9]+s\ \(the\ task\)$ ]]
  run sh "$BIN" log --as Beta claim other -- some
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  if sh "$BIN" log show | grep -q "	Alpha	claim	"; then return 1; fi
}

# --- workgroup / install / status ----------------------------------------------
# Stubs stand in for ps, uname and defaults; the fixture plist is built with
# plistlib and holds a builtin workgroup plus a sentinel key.

stubs() {
  local b="$BATS_TEST_TMPDIR/bin"
  cat >"$b/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${FAKE_OS:-Darwin}"
STUB
  cat >"$b/ps" <<'STUB'
#!/bin/sh
for p in ${FAKE_PROCS:-}; do printf '%s\n' "$p"; done
STUB
  cat >"$b/defaults" <<'STUB'
#!/bin/sh
case $1 in
  read) case $3 in
          LoadPrefsFromCustomFolder) [ -n "${FAKE_LOAD-}" ] && printf '%s\n' "$FAKE_LOAD" || exit 1;;
          PrefsCustomFolder) printf '%s\n' "$FAKE_FOLDER";;
        esac;;
  export) cat "$FAKE_DOMAIN";;
  import) cat >"$FAKE_DOMAIN";;
esac
STUB
  chmod +x "$b"/uname "$b"/ps "$b"/defaults
  export PATH="$b:$PATH"
}

# mkprefs <path> [xml|binary|empty|junk]
mkprefs() {
  python3 -I - "$1" "${2:-xml}" <<'PY'
import json, plistlib, sys
path, kind = sys.argv[1:3]
builtin = [{"uniqueIdentifier": "builtin.claudeCode", "name": "Fixture Builtin", "sessions": [
    {"uniqueIdentifier": "builtin.claudeCode.main", "kind": {"kind": "root"}, "displayName": "Main",
     "command": "", "perFileCommand": "", "urlString": "", "mode": "regular",
     "toolbarItems": [{"kind": "modeSwitcher"}, {"kind": "gitStatus"}, {"kind": "fixtureItem"}]},
    {"uniqueIdentifier": "builtin.claudeCode.diff", "parentID": "builtin.claudeCode.main",
     "kind": {"kind": "peer"}, "displayName": "Review", "command": "fixture-diff \\(gitBase)",
     "perFileCommand": "fixture-diff \\(gitBase) -- \\(file)", "urlString": "", "mode": "diff",
     "toolbarItems": [{"kind": "modeSwitcher"}, {"kind": "navigation",
                      "reloadShortcut": {"serialized": "0x1-0x2-0x3"}}]}]}]
pl = {"Ponies": "sentinel"}
if kind == "junk":
    pl["Workgroups"] = b"not json"
elif kind != "empty":
    pl["Workgroups"] = json.dumps(builtin).encode()
with open(path, "wb") as f:
    plistlib.dump(pl, f, fmt=plistlib.FMT_BINARY if kind == "binary" else plistlib.FMT_XML)
PY
}

# groups <path>: the decoded Workgroups of a plist, one JSON document
groups() {
  python3 -I -c 'import json, plistlib, sys; print(json.dumps(json.loads(plistlib.load(open(sys.argv[1], "rb"))["Workgroups"])))' "$1"
}

# pyget <json> <python expression over g>
pyget() { python3 -I -c 'import json, sys; g = json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2"; }

# The eight definitions install writes, in order.
GIDS="claudePeer.workgroup claudePeer.h claudePeer.a claudePeer.c claudePeer.ha claudePeer.hc claudePeer.ac claudePeer.hac"
# The store's ids after an install over the fixture builtin, as pyget prints them.
ALL_IDS="['builtin.claudeCode', 'claudePeer.workgroup', 'claudePeer.h', 'claudePeer.a', 'claudePeer.c', 'claudePeer.ha', 'claudePeer.hc', 'claudePeer.ac', 'claudePeer.hac']"

# said <written|replaced>: what install says of the eight definitions
said() {
  local n out=
  for n in "" " + Hermes" " + agy" " + Codex" " + Hermes + agy" " + Hermes + Codex" " + agy + Codex" " + Hermes + agy + Codex"; do
    out="$out${out:+ and }\"Claude Peers$n\" $1"
  done
  printf '%s' "$out"
}

# var_params <profile>: what params prints for the eight variable triggers
var_params() {
  local g out=
  for g in $GIDS; do out="$out${out:+ }$1:$g:v"; done
  printf '%s' "$out"
}

@test "workgroup: Claude Peers is four sessions, Lead the root, Ideas, Console and PRs, no Diff, no Hermes" {
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist" run sh "$BIN" workgroup
  [ "$status" -eq 0 ]
  [ "$(pyget "$output" '[g["uniqueIdentifier"], g["name"]]')" = "['claudePeer.workgroup', 'Claude Peers']" ]
  [ "$(pyget "$output" '[s["uniqueIdentifier"] for s in g["sessions"]]')" = "['claudePeer.main', 'claudePeer.ideas', 'claudePeer.console', 'claudePeer.prs']" ]
  [ "$(pyget "$output" '[s["displayName"] for s in g["sessions"]]')" = "['Lead', 'Ideas', 'Console', 'PRs']" ]
  [ "$(pyget "$output" 'g["sessions"][0]["kind"]')" = "{'kind': 'root'}" ]
  [ "$(pyget "$output" '[s["command"] for s in g["sessions"]]')" = "['', 'claude-peer run --as ideas --wait', 'claude-peer console', 'claude-peer prs']" ]
  # the fixture builtin's root has a third item; nothing is copied from it
  [ "$(pyget "$output" '[i["kind"] for i in g["sessions"][0]["toolbarItems"]]')" = "['modeSwitcher', 'gitStatus']" ]
  [ "$(pyget "$output" '[s["toolbarItems"] for s in g["sessions"][1:]]')" = "[[{'kind': 'modeSwitcher'}], [{'kind': 'modeSwitcher'}], [{'kind': 'modeSwitcher'}]]" ]
  [ "$(pyget "$output" '[s["kind"]["kind"] for s in g["sessions"][1:]]')" = "['peer', 'peer', 'peer']" ]
  [ "$(pyget "$output" '[s["parentID"] for s in g["sessions"][1:]]')" = "['claudePeer.main', 'claudePeer.main', 'claudePeer.main']" ]
  [ "$(pyget "$output" 'any(s["mode"] != "regular" or "profileGUID" in s or s["urlString"] or s["perFileCommand"] or "hermes" in s["command"] for s in g["sessions"])')" = False ]
}

@test "workgroup: reads no store, so none needs to exist" {
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/absent.plist" run sh "$BIN" workgroup
  [ "$status" -eq 0 ]
  [ "$(pyget "$output" '[s["displayName"] for s in g["sessions"]]')" = "['Lead', 'Ideas', 'Console', 'PRs']" ]
}

@test "install: Claude Peers + Hermes is the same four under claudePeer.h plus Hermes last" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist" sh "$BIN" install >/dev/null
  g=$(groups "$BATS_TEST_TMPDIR/prefs.plist")
  h=$(python3 -I -c 'import json, sys; print(json.dumps(json.loads(sys.argv[1])[2]))' "$g")
  [ "$(pyget "$h" '[g["uniqueIdentifier"], g["name"]]')" = "['claudePeer.h', 'Claude Peers + Hermes']" ]
  [ "$(pyget "$h" '[s["uniqueIdentifier"] for s in g["sessions"]]')" = "['claudePeer.h.main', 'claudePeer.h.ideas', 'claudePeer.h.console', 'claudePeer.h.prs', 'claudePeer.h.hermes']" ]
  [ "$(pyget "$h" '[s["displayName"] for s in g["sessions"]]')" = "['Lead', 'Ideas', 'Console', 'PRs', 'Hermes']" ]
  [ "$(pyget "$h" 'set(s["parentID"] for s in g["sessions"][1:])')" = "{'claudePeer.h.main'}" ]
  [ "$(pyget "$h" 'g["sessions"][-1]["command"]')" = "claude-peer hermes --wait" ]
  [ "$(pyget "$h" '[s["command"] for s in g["sessions"][1:4]]')" = "['claude-peer run --as ideas --wait', 'claude-peer console', 'claude-peer prs']" ]
  [ "$(pyget "$h" 'g["sessions"][0]["kind"]')" = "{'kind': 'root'}" ]
}

@test "install: refused while iTerm2 runs, the store untouched" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  cp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
  FAKE_PROCS="iTerm2" CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist" run sh "$BIN" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"quit iTerm2 first"* ]]
  cmp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
}

@test "install: folder store gains the eight workgroups after the builtin, which is untouched; a second run replaces them" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  before=$(pyget "$(groups "$CLAUDE_PEER_PREFS")" 'json.dumps(g[0], sort_keys=True)')
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(said written) in $CLAUDE_PEER_PREFS"* ]]
  g=$(groups "$CLAUDE_PEER_PREFS")
  [ "$(pyget "$g" '[x["uniqueIdentifier"] for x in g]')" = "$ALL_IDS" ]
  [ "$(pyget "$g" 'json.dumps(g[0], sort_keys=True)')" = "$before" ]
  grep -q '<?xml' "$CLAUDE_PEER_PREFS"
  [ "$(python3 -I -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb"))["Ponies"])' "$CLAUDE_PEER_PREFS")" = sentinel ]
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(said replaced)"* ]]
  [ "$(pyget "$(groups "$CLAUDE_PEER_PREFS")" 'len(g)')" = 9 ]
  # a binary plist stays binary
  mkprefs "$BATS_TEST_TMPDIR/bin.plist" binary
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/bin.plist" run sh "$BIN" install
  [ "$status" -eq 0 ]
  [ "$(head -c 6 "$BATS_TEST_TMPDIR/bin.plist")" = bplist ]
}

@test "install: domain store is exported, edited and imported back" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist" FAKE_LOAD=0
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"written in the com.googlecode.iterm2 domain"* ]]
  [ "$(pyget "$(groups "$FAKE_DOMAIN")" '[x["uniqueIdentifier"] for x in g]')" = "$ALL_IDS" ]
}

@test "install: a Workgroups value that is not JSON is refused, nothing written" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist" junk
  cp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist" run sh "$BIN" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a JSON list"* ]]
  cmp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
}

@test "status: store, iTerm2, workgroup and hermes lines, no builtin line; off macOS it refuses" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  mkdir "$BATS_TEST_TMPDIR/prefsdir"
  mkprefs "$BATS_TEST_TMPDIR/prefsdir/com.googlecode.iterm2.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist" FAKE_LOAD=1 FAKE_FOLDER="$BATS_TEST_TMPDIR/prefsdir"
  run sh "$BIN" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"store: folder $BATS_TEST_TMPDIR/prefsdir/com.googlecode.iterm2.plist"* ]]
  [[ "$output" == *"iterm2: not running (install allowed)"* ]]
  [[ "$output" == *"workgroup: not installed"* ]]
  [[ "$output" == *"hermes: not installed"* ]]
  [[ "$output" == *"agents: not installed — claude-peer install (with iTerm2 quit)"* ]]
  [[ "$output" != *"builtin:"* ]]
  FAKE_PROCS=iTerm2 run sh "$BIN" status
  [[ "$output" == *"iterm2: running"* ]]
  sh "$BIN" install >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed (4 sessions: Lead, Ideas, Console, PRs)"* ]]
  [[ "$output" == *"hermes: installed (5 sessions: Lead, Ideas, Console, PRs, Hermes)"* ]]
  [[ "$output" == *$'\n'"agents: installed (6 definitions)"$'\n'* ]]
  FAKE_OS=Linux run sh "$BIN" status
  [[ "$output" == *"status needs macOS"* ]]
  FAKE_OS=Linux run sh "$BIN" install
  [ "$status" -eq 2 ]
}

@test "status: the five-pane definition of the Alpha to Delta bar says out of date; install clears it" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist"
  python3 -I - "$FAKE_DOMAIN" <<'PY'
import json, plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
groups = json.loads(pl["Workgroups"])
slots = ["alpha", "beta", "gamma", "delta"]
def sess(i, n, kind, cmd):
    return {"uniqueIdentifier": i, "kind": {"kind": kind}, "displayName": n, "command": cmd}
groups.append({"uniqueIdentifier": "claudePeer.workgroup", "name": "Claude Peers",
               "sessions": [sess("claudePeer.main", "Lead", "root", "")] +
               [sess("claudePeer." + x, x.capitalize(), "peer", "claude-peer run --as %s --wait" % x) for x in slots]})
pl["Workgroups"] = json.dumps(groups).encode()
plistlib.dump(pl, open(sys.argv[1], "wb"))
PY
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed, out of date (5 sessions: Lead, Alpha, Beta, Gamma, Delta); this version defines 4 (Lead, Ideas, Console, PRs)"* ]]
  CLAUDE_PEER_PREFS="$FAKE_DOMAIN" sh "$BIN" install >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed (4 sessions: Lead, Ideas, Console, PRs)"* ]]
  [[ "$output" != *"out of date"* ]]
}

@test "status: the six-session definition of v3 says out of date and hermes not installed; install clears both" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist"
  python3 -I - "$FAKE_DOMAIN" <<'PY'
import json, plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
groups = json.loads(pl["Workgroups"])
names = ["Chat", "Diff", "Chat 2", "Chat 3", "Chat 4", "Hermes"]
groups.append({"uniqueIdentifier": "claudePeer.workgroup", "name": "Claude Peers", "sessions": [
    {"uniqueIdentifier": "claudePeer.s%d" % i, "displayName": n, "command": "claude-peer run"}
    for i, n in enumerate(names)]})
pl["Workgroups"] = json.dumps(groups).encode()
plistlib.dump(pl, open(sys.argv[1], "wb"))
PY
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed, out of date (6 sessions: Chat, Diff, Chat 2, Chat 3, Chat 4, Hermes); this version defines 4 (Lead, Ideas, Console, PRs)"* ]]
  [[ "$output" == *"hermes: not installed"* ]]
  CLAUDE_PEER_PREFS="$FAKE_DOMAIN" sh "$BIN" install >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed (4 sessions: "* ]]
  [[ "$output" == *"hermes: installed (5 sessions: "* ]]
  [[ "$output" != *"out of date"* ]]
}

@test "status: reads the store that is true: the folder while iTerm2 is quit, the domain while it runs" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  mkdir "$BATS_TEST_TMPDIR/prefsdir"
  mkprefs "$BATS_TEST_TMPDIR/prefsdir/com.googlecode.iterm2.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist" FAKE_LOAD=1 FAKE_FOLDER="$BATS_TEST_TMPDIR/prefsdir"
  # install into the folder with iTerm2 quit; the domain stays as it was
  sh "$BIN" install >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"workgroup: installed (4 sessions: Lead, Ideas, Console, PRs)"* ]]
  FAKE_PROCS=iTerm2 run sh "$BIN" status
  [[ "$output" == *"workgroup: not installed"* ]]
  [[ "$output" == *"hermes: not installed"* ]]
}

@test "status: the agents line counts what is installed and what is out of date" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist"
  CLAUDE_PEER_PREFS="$FAKE_DOMAIN" sh "$BIN" install >/dev/null
  # edit <python over gs>: rewrite the installed definitions
  edit() {
    python3 -I - "$FAKE_DOMAIN" "$1" <<'PY'
import json, plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
gs = json.loads(pl["Workgroups"])
exec(sys.argv[2])
pl["Workgroups"] = json.dumps(gs).encode()
plistlib.dump(pl, open(sys.argv[1], "wb"))
PY
  }
  edit 'gs[:] = [g for g in gs if g["uniqueIdentifier"] != "claudePeer.ac"]'
  run sh "$BIN" status
  [[ "$output" == *$'\n'"agents: 5 of 6 installed — claude-peer install (with iTerm2 quit)"$'\n'* ]]
  edit 'next(g for g in gs if g["uniqueIdentifier"] == "claudePeer.a")["sessions"].pop()'
  run sh "$BIN" status
  [[ "$output" == *"agents: 5 of 6 installed, 1 out of date — claude-peer install (with iTerm2 quit)"* ]]
  [[ "$output" == *"workgroup: installed (4 sessions: "* ]]
}

# each definition with an agent pane, as install writes it
@test "install: the definitions with agent panes are today's four under their own id, then one pane per agent in bar order" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist" sh "$BIN" install >/dev/null
  groups "$BATS_TEST_TMPDIR/prefs.plist" >"$BATS_TEST_TMPDIR/groups.json"
  python3 -I - "$BATS_TEST_TMPDIR/groups.json" <<'PY'
import json, sys
gs = {g["uniqueIdentifier"]: g for g in json.load(open(sys.argv[1]))}
base = gs["claudePeer.workgroup"]["sessions"]
label = {"hermes": "Hermes", "agy": "agy", "codex": "Codex"}
for gid, kinds in (("claudePeer.a", ["agy"]), ("claudePeer.c", ["codex"]),
                   ("claudePeer.ha", ["hermes", "agy"]), ("claudePeer.hc", ["hermes", "codex"]),
                   ("claudePeer.ac", ["agy", "codex"]), ("claudePeer.hac", ["hermes", "agy", "codex"])):
    g = gs[gid]
    s = g["sessions"]
    assert g["name"] == " + ".join(["Claude Peers"] + [label[k] for k in kinds]), g["name"]
    ids = [gid + x for x in [".main", ".ideas", ".console", ".prs"] + ["." + k for k in kinds]]
    assert [x["uniqueIdentifier"] for x in s] == ids, s
    assert [x["displayName"] for x in s] == ["Lead", "Ideas", "Console", "PRs"] + [label[k] for k in kinds], s
    assert [x["command"] for x in s] == [x["command"] for x in base] + ["claude-peer %s --wait" % k for k in kinds], s
    assert s[0]["kind"] == {"kind": "root"} and "parentID" not in s[0], s
    assert all(x["kind"] == {"kind": "peer"} and x["parentID"] == gid + ".main" for x in s[1:]), s
PY
}

@test "workgroup: the definition with agent panes, for Hermes alone, is the Hermes twin" {
  sed -n "/^peer_py() {/,/^PYEOF\$/p" "$BIN" | sed '1,2d;$d' >"$BATS_TEST_TMPDIR/peer.py"
  python3 -I - "$BATS_TEST_TMPDIR/peer.py" <<'PY'
import contextlib, io, sys
src = open(sys.argv[1]).read()
sys.argv = ["-", "workgroup", "domain", ""]
ns = {}
with contextlib.redirect_stdout(io.StringIO()):
    exec(src, ns)
base = ns["build"]()[0]
assert ns["with_agents"](base, ("hermes",)) == ns["with_hermes"](base)
PY
}

@test "install: writes one key per definition, replaced not appended; a refused or failed install writes none" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist" junk
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  keys="$XDG_STATE_HOME/claude-peer/keys"
  run sh "$BIN" install
  [ "$status" -eq 1 ]
  [ ! -e "$keys" ]
  mkprefs "$CLAUDE_PEER_PREFS"
  FAKE_PROCS=iTerm2 run sh "$BIN" install
  [ "$status" -eq 1 ]
  [ ! -e "$keys" ]
  sh "$BIN" install >/dev/null
  sh "$BIN" install >/dev/null
  [ "$(cat "$keys")" = "base
base/hermes
base/agy
base/codex
base/hermes/agy
base/hermes/codex
base/agy/codex
base/hermes/agy/codex" ]
}

# --- hermes ----------------------------------------------------------------------

@test "hermes: execs an interactive shell that runs hermes_peer, with or without a repository" {
  run sh "$BIN" hermes
  [ "$status" -eq 0 ]
  [[ "$output" == *'args=-i -c '*'hermes_peer "$@"'*'exec "${SHELL:-/bin/sh}" -i'*' claude-peer' ]]
  [[ "$output" == *"peer=unset"* ]]
  run sh "$BIN" hermes -- --foo
  [ "$status" -eq 0 ]
  [[ "$output" == *' claude-peer --foo' ]]
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" hermes
  [ "$status" -eq 0 ]
  [[ "$output" == *"hermes_peer"* ]]
  [ -z "$(find "$REPO/.git" -name claude-peer.claim)" ]
}

@test "hermes: a stray argument without -- is a usage error; the settle delay applies" {
  run sh "$BIN" hermes --foo
  [ "$status" -eq 2 ]
  cat >"$BATS_TEST_TMPDIR/bin/sleep" <<'STUB'
#!/bin/sh
echo "$*" >>"$SLEEP_LOG"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/sleep"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" SLEEP_LOG="$BATS_TEST_TMPDIR/sleep.log"
  CLAUDE_PEER_SETTLE=3 sh "$BIN" hermes >/dev/null
  [ "$(cat "$SLEEP_LOG")" = 3 ]
}

@test "hermes: the snippet runs hermes_peer when defined and says so when not" {
  # run the real snippet under sh, standing in for the login shell
  real_sh=$(command -v sh)
  cat >"$BATS_TEST_TMPDIR/bin/fakeshell" <<STUB
#!/bin/sh
[ "\${2-}" = -c ] || { echo interactive; exit 0; }
snippet=\$3; shift 3
exec $real_sh -c "\$snippet" "\$@"
STUB
  run sh "$BIN" hermes
  [[ "$output" == *"hermes_peer is not defined in this shell; plain shell (chezmoi apply)"* ]]
  [[ "$output" == *"interactive"* ]]
}

# --- agy and Codex -----------------------------------------------------------------

# what an agent pane's shell sees of I5 and the wait flag
AGENT_ENV='echo "agent=${CLAUDE_PEER_AGENT-unset} wait=${CLAUDE_PEER_AGENT_WAIT-unset}"'

@test "agy, codex: an interactive shell that runs its _peer function; --wait asks it to wait, unless claude-peer.start is auto" {
  unset CLAUDE_PEER_AGENT CLAUDE_PEER_AGENT_WAIT
  export FAKE_SHELL_DO=$AGENT_ENV
  for k in agy codex; do
    run sh "$BIN" "$k"
    [ "$status" -eq 0 ]
    [[ "$output" == *'args=-i -c if typeset -f '"$k"'_peer '*"$k"'_peer "$@"'*'exec "${SHELL:-/bin/sh}" -i claude-peer'* ]]
    [[ "$output" == *"agent=$k wait=unset"* ]]
    [[ "$output" == *"peer=unset"* ]]
    run sh "$BIN" "$k" --wait
    [[ "$output" == *"agent=$k wait=1"* ]]
    git config claude-peer.start auto
    run sh "$BIN" "$k" --wait
    [[ "$output" == *"agent=$k wait=unset"* ]]
    git config --unset claude-peer.start
    run sh "$BIN" "$k" --foo
    [ "$status" -eq 2 ]
  done
  [ ! -e "$REPO/.claude" ]
}

@test "hermes: the pane's environment names the agent, with and without --wait" {
  unset CLAUDE_PEER_AGENT
  export FAKE_SHELL_DO=$AGENT_ENV
  run sh "$BIN" hermes
  [[ "$output" == *"agent=hermes "* ]]
  run sh "$BIN" hermes --wait
  [[ "$output" == *"agent=hermes "* ]]
}

@test "codex: the snippet says so when the function is not defined" {
  real_sh=$(command -v sh)
  cat >"$BATS_TEST_TMPDIR/bin/fakeshell" <<STUB
#!/bin/sh
[ "\${2-}" = -c ] || { echo interactive; exit 0; }
snippet=\$3; shift 3
exec $real_sh -c "\$snippet" "\$@"
STUB
  run sh "$BIN" codex
  [[ "$output" == *"codex_peer is not defined in this shell; plain shell (chezmoi apply)"* ]]
  [[ "$output" == *"interactive"* ]]
}

# holder <kind>: the two lines of the holder file
holder() { cat "$REPO/.git/claude-peer.agent/$1"; }

@test "agent-tree: a detached worktree at origin/HEAD, only its path on stdout, a holder and no claim" {
  git clone -q --bare "$REPO" "$BATS_TEST_TMPDIR/remote.git"
  git remote add origin "$BATS_TEST_TMPDIR/remote.git"
  git fetch -q origin
  git remote set-head origin main
  git commit -q --allow-empty -m 'local only'
  run --separate-stderr sh "$BIN" agent-tree codex --fresh --pid $$
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO/.claude/worktrees/codex" ]
  [ -z "$stderr" ]
  [ "$(git -C "$output" rev-parse HEAD)" = "$(git rev-parse origin/HEAD)" ]
  no git -C "$output" symbolic-ref -q HEAD
  [ "$(grep -cxF '**/.claude/worktrees/' "$REPO/.git/info/exclude")" -eq 1 ]
  [ "$(holder codex)" = "$$"$'\n'"$REPO" ]
  [ -z "$(find "$REPO/.git" -name claude-peer.claim)" ]
  [ ! -e "$REPO/.git/claude-peer.lock" ]
  run sh "$BIN" slots
  [ -z "$output" ]
  run sh "$BIN" peers
  [ -z "$output" ]
}

@test "agent-tree: reused as left, from a linked worktree and a given directory" {
  run sh "$BIN" agent-tree agy --pid $$
  [ "$status" -eq 0 ]
  echo work >"$output/new.txt"
  git -C "$output" switch -q -c topic
  git worktree add -q -b side "$BATS_TEST_TMPDIR/linked"
  cd "$BATS_TEST_TMPDIR"
  run sh "$BIN" agent-tree agy --fresh --pid $$ "$BATS_TEST_TMPDIR/linked"
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO/.claude/worktrees/agy" ]
  [ -f "$output/new.txt" ]
  [ "$(git -C "$output" symbolic-ref --short HEAD)" = topic ]
  [ "$(holder agy | sed -n 2p)" = "$(cd "$BATS_TEST_TMPDIR/linked" && pwd -P)" ]
}

@test "agent-tree: a live holder is refused, a dead one taken over, and a release removes only its own" {
  sleep 60 &
  local live=$!
  PANES="$live"
  sh "$BIN" agent-tree codex --pid "$live" >/dev/null
  run --separate-stderr sh "$BIN" agent-tree codex --pid $$
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-peer: codex is already open for $REPO (pid $live)" ]
  [ "$(holder codex | sed -n 1p)" = "$live" ]
  # the other kind has its own holder
  run sh "$BIN" agent-tree agy --pid $$
  [ "$status" -eq 0 ]
  run sh "$BIN" agent-tree codex --release --pid $$
  [ "$status" -eq 0 ]
  [ "$(holder codex | sed -n 1p)" = "$live" ]
  kill "$live"
  wait "$live" 2>/dev/null || true
  run sh "$BIN" agent-tree codex --pid $$
  [ "$status" -eq 0 ]
  [ "$(holder codex | sed -n 1p)" = "$$" ]
  run sh "$BIN" agent-tree codex --release --pid $$
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$REPO/.git/claude-peer.agent/codex" ]
}

@test "agent-tree: outside a repository and a failed git are 1 with one line; a release there is 0" {
  mkdir -p "$REPO/.claude/worktrees/codex" "$BATS_TEST_TMPDIR/norepo"
  run --separate-stderr sh "$BIN" agent-tree codex --pid $$
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-peer: codex: $REPO/.claude/worktrees/codex exists but is not a git worktree" ]
  [ ! -e "$REPO/.git/claude-peer.agent/codex" ]
  [ ! -e "$REPO/.git/claude-peer.lock" ]
  cd "$BATS_TEST_TMPDIR/norepo"
  run --separate-stderr sh "$BIN" agent-tree codex --pid $$
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-peer: not inside a non-bare git repository" ]
  run sh "$BIN" agent-tree codex --release --pid $$
  [ "$status" -eq 0 ]
  run sh "$BIN" agent-tree codex
  [ "$status" -eq 2 ]
  run sh "$BIN" agent-tree hermes --pid $$
  [ "$status" -eq 2 ]
}

@test "agent-tree --fresh: moves a clean detached tree behind origin/HEAD, and no other" {
  git clone -q --bare "$REPO" "$BATS_TEST_TMPDIR/remote.git"
  git remote add origin "$BATS_TEST_TMPDIR/remote.git"
  git fetch -q origin
  git remote set-head origin main
  wt=$(sh "$BIN" agent-tree codex --pid $$)
  old=$(git rev-parse HEAD)
  git commit -q --allow-empty -m next
  git push -q origin main
  new=$(git rev-parse HEAD)
  sh "$BIN" agent-tree codex --pid $$ >/dev/null
  [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ]
  echo dirt >"$wt/dirt"
  sh "$BIN" agent-tree codex --fresh --pid $$ >/dev/null
  [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ]
  rm "$wt/dirt"
  sh "$BIN" agent-tree codex --fresh --pid $$ >/dev/null
  [ "$(git -C "$wt" rev-parse HEAD)" = "$new" ]
  git -C "$wt" commit -q --allow-empty -m mine
  mine=$(git -C "$wt" rev-parse HEAD)
  sh "$BIN" agent-tree codex --fresh --pid $$ >/dev/null
  [ "$(git -C "$wt" rev-parse HEAD)" = "$mine" ]
}

@test "art --agent --pick: 3 and silent with no terminal; another kind or no --pick is usage" {
  run sh "$BIN" art --agent codex --pick </dev/null
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  run sh "$BIN" art --agent hermes --pick
  [ "$status" -eq 2 ]
  run sh "$BIN" art --agent codex
  [ "$status" -eq 2 ]
}

@test "agents: the removed pane says so in one line and leaves a plain shell, with or without a repository" {
  run sh "$BIN" agents
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude-peer: the Agents pane was removed from the bar; claude-peer install (with iTerm2 quit) drops it; plain shell"* ]]
  [[ "$output" == *"args=-i"* ]]
  [[ "$output" != *"claude agents"* ]]
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" agents
  [ "$status" -eq 0 ]
  [[ "$output" == *"the Agents pane was removed"* ]]
  [[ "$output" == *"args=-i"* ]]
  run sh "$BIN" agents --foo
  [ "$status" -eq 2 ]
}

@test "console: execs peer-console with exactly pane, where the caller stands, even in a linked worktree; no claim, slot or worktree" {
  cat >"$BATS_TEST_TMPDIR/bin/peer-console" <<'STUB'
#!/bin/sh
echo "console pwd=$PWD args=$*"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/peer-console"
  export CLAUDE_PEER_CONSOLE="$BATS_TEST_TMPDIR/bin/peer-console"
  git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/linked"
  cd "$BATS_TEST_TMPDIR/linked"
  run sh "$BIN" console
  [ "$status" -eq 0 ]
  [ "$output" = "console pwd=$BATS_TEST_TMPDIR/linked args=pane" ]
  cd "$REPO"
  run sh "$BIN" console
  [ "$output" = "console pwd=$REPO args=pane" ]
  [ -z "$(find "$REPO/.git" -name 'claude-peer.*' -not -name claude-peer.base)" ]
  [ "$(git -C "$REPO" worktree list | wc -l)" -eq 2 ]
  run sh "$BIN" console --foo
  [ "$status" -eq 2 ]
}

@test "console: without peer-console it says so in one line and leaves a plain shell, with or without a repository" {
  export CLAUDE_PEER_CONSOLE="$BATS_TEST_TMPDIR/absent"
  run sh "$BIN" console
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude-peer: console: peer-console is not installed here; plain shell"* ]]
  [[ "$output" == *"args=-i"* ]]
  unset CLAUDE_PEER_CONSOLE
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" console
  [ "$status" -eq 0 ]
  [[ "$output" == *"peer-console is not installed here"* ]]
  [[ "$output" == *"args=-i"* ]]
}

# pane_snippet: the shell snippet a viewer pane hands to the login shell, run under sh
pane_snippet() {
  real_sh=$(command -v sh)
  cat >"$BATS_TEST_TMPDIR/bin/fakeshell" <<STUB
#!/bin/sh
[ "\${2-}" = -c ] || { echo "plain shell"; exit 0; }
snippet=\$3; shift 3
exec $real_sh -c "\$snippet" "\$@"
STUB
}

@test "prs: gh dash through an interactive shell in the main checkout, even from a linked worktree; no claim, slot or worktree" {
  git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/linked"
  cd "$BATS_TEST_TMPDIR/linked"
  run sh "$BIN" prs
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwd=$REPO"$'\n'* ]]
  [[ "$output" == *'args=-i -c '*'gh dash'*'exec "${SHELL:-/bin/sh}" -i'*' claude-peer' ]]
  [ -z "$(find "$REPO/.git" -name 'claude-peer.*' -not -name claude-peer.base)" ]
  [ "$(git -C "$REPO" worktree list | wc -l)" -eq 2 ]
  run sh "$BIN" prs --foo
  [ "$status" -eq 2 ]
}

@test "prs: outside a repository it is one line and a plain shell" {
  mkdir "$BATS_TEST_TMPDIR/norepo"
  cd "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" prs
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude-peer: prs: not inside a git repository; plain shell"* ]]
  [[ "$output" == *"args=-i"* ]]
  [[ "$output" != *"gh dash"* ]]
}

# gh_stub <extension list output>: a gh that logs its calls and answers `extension list`
gh_stub() {
  cat >"$BATS_TEST_TMPDIR/bin/gh" <<STUB
#!/bin/sh
echo "gh \$* in \$PWD" >>"\$GH_LOG"
[ "\$1 \$2" = "extension list" ] && printf '%s\n' '$1'
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" GH_LOG="$BATS_TEST_TMPDIR/gh.log"
}

@test "prs: gh dash runs in the main checkout, then a shell" {
  pane_snippet
  gh_stub $'gh dash\tdlvhdr/gh-dash\tv4.26.3'
  sh "$BIN" prs >"$BATS_TEST_TMPDIR/out.txt"
  [ "$(cat "$GH_LOG")" = "gh extension list in $REPO"$'\n'"gh dash in $REPO" ]
  grep -q "plain shell" "$BATS_TEST_TMPDIR/out.txt"
}

@test "prs: without the gh dash extension it says so in one line, runs nothing, and leaves a shell" {
  pane_snippet
  gh_stub $'gh other\tsomeone/gh-other\tv1'
  sh "$BIN" prs >"$BATS_TEST_TMPDIR/out.txt" 2>&1
  [ "$(cat "$GH_LOG")" = "gh extension list in $REPO" ]
  [ "$(grep -c 'gh dash extension is not installed' "$BATS_TEST_TMPDIR/out.txt")" = 1 ]
  grep -q "plain shell" "$BATS_TEST_TMPDIR/out.txt"
}

# --- default --------------------------------------------------------------------

# addprofiles <path>: two profiles whose Enter Workgroup trigger aims at the
# builtin, plus a third whose trigger enters some other workgroup.
addprofiles() {
  python3 -I - "$1" <<'PY'
import plistlib, sys
p = sys.argv[1]
raw = open(p, "rb").read()
pl = plistlib.loads(raw)
def prof(name, param):
    return {"Name": name, "Triggers": [
        {"action": "iTermEnterWorkgroupTrigger", "regex": "", "parameter": param},
        {"action": "iTermExitWorkgroupTrigger", "regex": "", "parameter": ""}]}
pl["New Bookmarks"] = [prof("One", "builtin.claudeCode"), prof("Two", "builtin.claudeCode"),
                       prof("Other", "someone.else")]
open(p, "wb").write(plistlib.dumps(pl, fmt=plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML))
PY
}

# params <path>: each profile's Enter Workgroup triggers as name:parameter:state
# (j = the job trigger, v = a variable trigger; * = disabled), space separated
params() {
  python3 -I -c '
import plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
out = []
for b in pl["New Bookmarks"]:
    for t in b["Triggers"]:
        if t["action"] == "iTermEnterWorkgroupTrigger":
            v = "variableName" in (t.get("eventParams") or {})
            out.append("%s:%s:%s%s" % (b["Name"], t["parameter"], "v" if v else "j", "*" if t.get("disabled") else ""))
print(" ".join(out))' "$1"
}

enter_file() { echo "$XDG_STATE_HOME/claude-peer/enter"; }

@test "default: peers disables the job trigger and adds one variable trigger per workgroup; builtin restores the starting state" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  before=$(params "$CLAUDE_PEER_PREFS")
  sh "$BIN" install >/dev/null
  [ ! -e "$(enter_file)" ]
  run sh "$BIN" default peers
  [ "$status" -eq 0 ]
  [[ "$output" == *"picks the workgroup of each tab"*"2 of 2 profiles changed"* ]]
  [ "$(cat "$(enter_file)")" = peers ]
  [ "$(params "$CLAUDE_PEER_PREFS")" = "One:builtin.claudeCode:j* $(var_params One) Two:builtin.claudeCode:j* $(var_params Two) Other:someone.else:j" ]
  # the trigger as iTerm2 holds it (L9)
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
vs = [t for b in pl["New Bookmarks"][:1] for t in b["Triggers"] if "eventParams" in t]
assert vs[0] == {"action": "iTermEnterWorkgroupTrigger", "matchType": 115, "parameter": "claudePeer.workgroup",
    "eventParams": {"variableName": "user.claudePeerEnter", "variableValueRegex": "^base:"},
    "disabled": 0, "regex": "", "contentregex": "", "partial": False}, vs[0]
assert [t["eventParams"]["variableValueRegex"] for t in vs] == ["^base%s:" % k for k in
    ("", "/hermes", "/agy", "/codex", "/hermes/agy", "/hermes/codex", "/agy/codex", "/hermes/agy/codex")], vs
assert pl["Ponies"] == "sentinel"
PY
  run sh "$BIN" default peers
  [[ "$output" == *"0 of 2 profiles changed"* ]]
  [ "$(params "$CLAUDE_PEER_PREFS" | wc -w)" -eq 19 ]
  run sh "$BIN" default builtin
  [ "$status" -eq 0 ]
  [ ! -e "$(enter_file)" ]
  [ "$(params "$CLAUDE_PEER_PREFS")" = "$before" ]
}

@test "default: a trigger it did not write survives both directions, and a job trigger left at Claude Peers by the old default goes back to the builtin" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import plistlib, sys
p = sys.argv[1]; pl = plistlib.load(open(p, "rb"))
pl["New Bookmarks"][0]["Triggers"].append({"action": "iTermEnterWorkgroupTrigger", "matchType": 115, "parameter": "someone.else",
    "eventParams": {"variableName": "user.somethingElse", "variableValueRegex": "^x"}, "disabled": 0, "regex": ""})
pl["New Bookmarks"][1]["Triggers"][0]["parameter"] = "claudePeer.workgroup"
plistlib.dump(pl, open(p, "wb"))
PY
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  [[ "$(params "$CLAUDE_PEER_PREFS")" == *"One:someone.else:v "* ]]
  sh "$BIN" default builtin >/dev/null
  [ "$(params "$CLAUDE_PEER_PREFS")" = "One:builtin.claudeCode:j One:someone.else:v Two:builtin.claudeCode:j Other:someone.else:j" ]
}

@test "install: with the enter file present it adds the trigger of a new workgroup and removes that of a pruned one" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import json, plistlib, sys
p = sys.argv[1]; pl = plistlib.load(open(p, "rb"))
g = json.loads(pl["Workgroups"])
g.append({"uniqueIdentifier": "claudePeer.v.web", "name": "Claude Peers: web", "sessions": []})
g = [x for x in g if x["uniqueIdentifier"] != "claudePeer.h"]
pl["Workgroups"] = json.dumps(g).encode()
plistlib.dump(pl, open(p, "wb"))
PY
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import plistlib, sys
p = sys.argv[1]; pl = plistlib.load(open(p, "rb"))
for b in pl["New Bookmarks"]:
    b["Triggers"] = [t for t in b["Triggers"] if (t.get("eventParams") or {}).get("variableValueRegex") != "^base/hermes:"] + [
        {"action": "iTermEnterWorkgroupTrigger", "matchType": 115, "parameter": "claudePeer.gone",
         "eventParams": {"variableName": "user.claudePeerEnter", "variableValueRegex": "^gone:"}, "disabled": 0, "regex": ""}] if b["Name"] != "Other" else b["Triggers"]
plistlib.dump(pl, open(p, "wb"))
PY
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"variable triggers changed in 2 profiles"* ]]
  want=
  for p in One Two; do
    want="$want$p:builtin.claudeCode:j*"
    for g in workgroup a c ha hc ac hac v.web h; do want="$want $p:claudePeer.$g:v"; done
    want="$want "
  done
  [ "$(params "$CLAUDE_PEER_PREFS")" = "${want}Other:someone.else:j" ]
}

@test "install: without the enter file it touches no trigger" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  before=$(params "$CLAUDE_PEER_PREFS")
  run sh "$BIN" install
  [[ "$output" != *"variable triggers"* ]]
  [ "$(params "$CLAUDE_PEER_PREFS")" = "$before" ]
}

@test "default: refused while iTerm2 runs, before install, without triggers, or with a bad argument" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  cp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  FAKE_PROCS="iTerm2" run sh "$BIN" default peers
  [ "$status" -eq 1 ]; [[ "$output" == *"quit iTerm2 first"* ]]
  run sh "$BIN" default peers
  [ "$status" -eq 1 ]; [[ "$output" == *"not installed"* ]]
  cmp "$BATS_TEST_TMPDIR/prefs.plist" "$BATS_TEST_TMPDIR/before.plist"
  [ ! -e "$(enter_file)" ]
  run sh "$BIN" default sideways
  [ "$status" -eq 2 ]
  mkprefs "$BATS_TEST_TMPDIR/bare.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/bare.plist" run sh "$BIN" default builtin
  [ "$status" -eq 1 ]; [[ "$output" == *"no profile has an Enter Workgroup trigger"* ]]
}

@test "here: prints the key for the base workgroup" {
  run sh "$BIN" here
  [ "$status" -eq 0 ]
  [ "$output" = base ]
  run sh "$BIN" here extra
  [ "$status" -eq 2 ]
}

@test "status: the default line reads builtin, peers or mixed from the profiles, and says when the enter file disagrees" {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  addprofiles "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist" FAKE_LOAD=0
  run sh "$BIN" status
  [[ "$output" == *"default: builtin (2 profiles enter Claude Code)"* ]]
  [[ "$output" != *"enter file"* ]]
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"default: peers (2 profiles, 8 workgroups by variable)"* ]]
  [[ "$output" != *"enter file"* ]]
  rm "$(enter_file)"
  run sh "$BIN" status
  [[ "$output" == *"the triggers say peers but the enter file is missing"* ]]
  printf 'peers\n' >"$(enter_file)"
  python3 -I - "$FAKE_DOMAIN" <<'PY'
import plistlib, sys
p = sys.argv[1]; pl = plistlib.load(open(p, "rb"))
pl["New Bookmarks"][0]["Triggers"][0]["disabled"] = 0
plistlib.dump(pl, open(p, "wb"))
PY
  run sh "$BIN" status
  [[ "$output" == *"default: mixed (1 of 2 profiles enter by variable)"* ]]
}

# --- contexts -----------------------------------------------------------------

ctxfix() { # three fixture repositories and a context tree
  export CLAUDE_PEER_CONTEXTS="$BATS_TEST_TMPDIR/ctx"
  git remote add origin git@example.invalid:octo/proj.git
  mkdir -p "$BATS_TEST_TMPDIR/other" "$BATS_TEST_TMPDIR/bare"
  git -C "$BATS_TEST_TMPDIR/other" init -q
  git -C "$BATS_TEST_TMPDIR/other" remote add origin https://example.invalid/Octo/Other
  git -C "$BATS_TEST_TMPDIR/bare" init -q
  mkdir -p "$CLAUDE_PEER_CONTEXTS/octo/proj" "$CLAUDE_PEER_CONTEXTS/octo/other"
  printf 'title: Greet\nask: Who\nmodel: sonnet\neffort: low\nsystem: be brief\n\nHello {input}, again {input}.\nKeep {owner}.\n\n\n' >"$CLAUDE_PEER_CONTEXTS/20-greet.ctx"
  printf 'title: Plain\n\nJust this.\n' >"$CLAUDE_PEER_CONTEXTS/10-plain.ctx"
  printf 'title: Owner level\n\nowner\n' >"$CLAUDE_PEER_CONTEXTS/octo/30-mine.ctx"
  printf 'title: Greet for octo\nagent: plan-fable\nmode: continue\n\nowner greet\n' >"$CLAUDE_PEER_CONTEXTS/octo/05-greet.ctx"
  printf 'title: Deploy proj\n\nproj\n' >"$CLAUDE_PEER_CONTEXTS/octo/proj/10-deploy.ctx"
  printf 'title: Deploy other\n\nother\n' >"$CLAUDE_PEER_CONTEXTS/octo/other/10-deploy.ctx"
}

names() { printf '%s\n' "$output" | cut -f1 | tr '\n' ' '; }

@test "context list: the three levels in order, a deeper same-name file replaces and takes the later place" {
  ctxfix
  run sh "$BIN" context list
  [ "$status" -eq 0 ]
  [ "$(names)" = "plain greet mine deploy " ]
  [[ "$output" == *"greet"$'\t'"Greet for octo"$'\t'"-"$'\t'"agent=plan-fable mode=continue"$'\t'"$CLAUDE_PEER_CONTEXTS/octo/05-greet.ctx"* ]]
  [[ "$output" == *"deploy"$'\t'"Deploy proj"* ]]
}

@test "context list: a capitalised origin folds, another repository's directory is never read, a linked worktree gives its leader's rows" {
  ctxfix
  cd "$BATS_TEST_TMPDIR/other"
  run sh "$BIN" context list
  [ "$(names)" = "plain greet mine deploy " ]
  [[ "$output" == *"Deploy other"* ]]
  [[ "$output" != *"Deploy proj"* ]]
  cd "$REPO"
  sh "$BIN" context list >"$BATS_TEST_TMPDIR/main.rows"
  git worktree add -q "$REPO/.claude/worktrees/alpha" -b alpha
  cd "$REPO/.claude/worktrees/alpha"
  run sh "$BIN" context list
  [ "$output" = "$(cat "$BATS_TEST_TMPDIR/main.rows")" ]
}

@test "context list: no origin reads the top level only with a silent stderr; a missing root is empty and exit 0" {
  ctxfix
  cd "$BATS_TEST_TMPDIR/bare"
  run --separate-stderr sh "$BIN" context list
  [ "$status" -eq 0 ]
  [ "$(names)" = "plain greet " ]
  [ -z "$stderr" ]
  CLAUDE_PEER_CONTEXTS="$BATS_TEST_TMPDIR/none" run --separate-stderr sh "$BIN" context list
  [ "$status" -eq 0 ]
  [ -z "$output$stderr" ]
}

@test "context list: an origin without owner/repo reads the top level and says so once" {
  ctxfix
  git remote set-url origin 'host:../../etc'
  run --separate-stderr sh "$BIN" context list
  [ "$status" -eq 0 ]
  [ "$(names)" = "plain greet " ]
  [ "$stderr" = "claude-peer: origin 'host:../../etc' gives no owner/repo; only the general contexts apply" ]
}

@test "context list --all: every file once, no override; an invalid file is skipped with a stderr line" {
  ctxfix
  printf 'title: Bad\nrepo: octo/proj\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/40-bad.ctx"
  printf 'title: Not a context\n' >"$CLAUDE_PEER_CONTEXTS/notes.txt"
  printf 'title: Bad name\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/Bad.ctx"
  run --separate-stderr sh "$BIN" context list --all
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 6 ]
  [ "$(printf '%s\n' "$output" | grep -c "	greet	\|^greet	")" -eq 2 ]
  [ "$stderr" = "claude-peer: $CLAUDE_PEER_CONTEXTS/40-bad.ctx: repo: is not a key (a per-repository context goes in <owner>/<repo>/)" ]
}

@test "context list: an invalid file is left out with a stderr line" {
  ctxfix
  printf 'title: Bad\nmodel: --evil\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/40-bad.ctx"
  run --separate-stderr sh "$BIN" context list
  [ "$(names)" = "plain greet mine deploy " ]
  [[ "$stderr" == *"40-bad.ctx: model: '--evil' is not a plain value" ]]
}

@test "context show: header, scope, flags in start's order, and the prompt with the value substituted everywhere" {
  ctxfix
  run sh "$BIN" context show plain
  [ "$status" -eq 0 ]
  [ "$output" = "plain — Plain"$'\n'"file: $CLAUDE_PEER_CONTEXTS/10-plain.ctx"$'\n'"scope: everywhere"$'\n\n'"Just this." ]
  run sh "$BIN" context show deploy
  [[ "$output" == *"scope: octo/proj"* ]]
  run sh "$BIN" context show mine
  [[ "$output" == *"scope: octo"$'\n'* ]]
  run sh "$BIN" context show greet w
  [[ "$output" == *$'flag: --continue\nflag: --agent plan-fable\n\nowner greet'* ]]
  cd "$BATS_TEST_TMPDIR/bare"
  run sh "$BIN" context show greet w
  [[ "$output" == *$'asks: Who\nflag: --model sonnet\nflag: --effort low\nflag: --append-system-prompt be brief\n\nHello w, again w.'* ]]
  cd "$REPO"
  run sh "$BIN" context show 20-greet
  [ "$status" -eq 1 ]
  [[ "$output" == *"no context '20-greet' here (claude-peer context list)"* ]]
}

@test "context show: the value arrives byte for byte; {owner} is left alone; a body without {input} gets it appended; no value leaves {input} visible" {
  ctxfix
  rm "$CLAUDE_PEER_CONTEXTS/octo/05-greet.ctx"
  v=$'a & b \\1 \\n "q" \'s\'\nline two'
  run sh "$BIN" context show greet "$v"
  [ "$status" -eq 0 ]
  want="Hello $v, again $v."$'\n'"Keep {owner}."
  [[ "$output" == *$'\n\n'"$want" ]]
  [ "${output##*$'\n\n'}" = "$want" ]
  run sh "$BIN" context show greet
  [[ "$output" == *"Hello {input}, again {input}."* ]]
  run sh "$BIN" context show plain extra words
  [[ "$output" == *$'\n\nJust this.\n\nextra words' ]]
}

@test "context show: @ names describe the built-in rows; an invalid file fails with its reason" {
  ctxfix
  run sh "$BIN" context show @resume
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "@resume — Resume a session" ]
  [ "${#lines[@]}" -eq 2 ]
  printf 'title: Bad\nrepo: octo/proj\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/octo/proj/20-bad.ctx"
  run --separate-stderr sh "$BIN" context show bad
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"repo: is not a key (a per-repository context goes in <owner>/<repo>/)" ]]
  printf 'title: Bad\nbogus: 1\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/octo/proj/20-bad.ctx"
  run --separate-stderr sh "$BIN" context show bad
  [[ "$stderr" == *"unknown key 'bogus'" ]]
  printf 'title: Bad\nmode: sideways\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/octo/proj/20-bad.ctx"
  run --separate-stderr sh "$BIN" context show bad
  [ "$status" -eq 1 ]
  printf 'title Bad\n\nx\n' >"$CLAUDE_PEER_CONTEXTS/octo/proj/20-bad.ctx"
  run --separate-stderr sh "$BIN" context show bad
  [[ "$stderr" == *"header line without ': ': title Bad" ]]
}

@test "context dir: the root, and with --repo the repository's directory; no origin is exit 1" {
  ctxfix
  run sh "$BIN" context dir
  [ "$output" = "$CLAUDE_PEER_CONTEXTS" ]
  run sh "$BIN" context dir --repo
  [ "$status" -eq 0 ]
  [ "$output" = "$CLAUDE_PEER_CONTEXTS/octo/proj" ]
  run sh "$BIN" context dir --repo "$BATS_TEST_TMPDIR/other"
  [ "$output" = "$CLAUDE_PEER_CONTEXTS/octo/other" ]
  run sh "$BIN" context dir --repo "$BATS_TEST_TMPDIR/bare"
  [ "$status" -eq 1 ]
  [[ "$output" == *"this repository has no origin remote, so it has no context directory" ]]
}

@test "context: the root defaults under XDG_CONFIG_HOME, else HOME/.config" {
  run sh "$BIN" context dir
  [ "$output" = "$HOME/.config/claude-peer/contexts" ]
  XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg" run sh "$BIN" context dir
  [ "$output" = "$BATS_TEST_TMPDIR/xdg/claude-peer/contexts" ]
}

@test "context: the shipped catalogue lists seven rows, shows the value last, keeps {owner}, and audit carries its system line" {
  export CLAUDE_PEER_CONTEXTS="$BATS_TEST_DIRNAME/../dot_config/claude-peer/contexts"
  run --separate-stderr sh "$BIN" context list --all
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 7 ]
  [ -z "$stderr" ]
  run sh "$BIN" context show prs 12 13
  [[ "$output" == *"12 13" ]]
  [[ "$output" == *"repos/{owner}/{repo}/rules/branches/"* ]]
  run sh "$BIN" context show audit
  [[ "$output" == *"flag: --append-system-prompt"* ]]
}

# --- start --context ---------------------------------------------------------------

# hello: every flag a context can set, and a body that takes the value
hellofix() {
  ctxfix
  printf 'title: Hello\nask: Who\nagent: plan-fable\nmodel: sonnet\neffort: low\nsystem: be brief\n\nHello {input}.\n' >"$CLAUDE_PEER_CONTEXTS/30-hello.ctx"
  printf 'title: Say\n\nSay: {input}!\n' >"$CLAUDE_PEER_CONTEXTS/40-say.ctx"
}

@test "start --context: the flags go in the fixed order before the prompt, the claim has ten lines, the pane says who and what" {
  hellofix
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha --context hello World
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --agent plan-fable --model sonnet --effort low --append-system-prompt be brief Hello World\.\$" "$FAKE_SHELL_LOG"'
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(wc -l <"$cl" | tr -d ' ')" -eq 10 ]
  [ "$(sed -n 4p "$cl")" = Lead ]
  [ "$(sed -n 5p "$cl")" = hello ]
  [ "$(sed -n 6p "$cl")" = "hello: World" ]
  [[ "$(sed -n 7p "$cl")" =~ ^[0-9]+$ ]]
  run sh "$BIN" peers
  [ "$(printf '%s' "$output" | awk -F'\t' '{ print NF }')" -eq 4 ]
  grep -qx "Alpha · started by Lead · hello: World" "$BATS_TEST_TMPDIR/pane-alpha.out"
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.meta" ]
}

@test "start --context: a multi-line value from stdin arrives byte for byte inside the prompt; a plain start still names its prompt" {
  hellofix
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  want=$'a & \\ "q" $HOME\nsecond line'
  run sh -c 'printf "%s" "$1" | sh "$2" start alpha --context say -' _ "$want" "$BIN"
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "Say: $want!" ]
  [ "$(cat "$BATS_TEST_TMPDIR/last.n")" -eq 6 ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  until_ok 'grep -qx "Alpha · started by Lead · fix the thing" "$BATS_TEST_TMPDIR/pane-alpha.out"'
}

@test "start --context: a context with mode continue puts --continue first" {
  hellofix
  FAKE_SHELL_SLEEP=2 pane alpha
  run sh "$BIN" start alpha --context greet
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha --continue --agent plan-fable owner greet\$" "$FAKE_SHELL_LOG"'
}

@test "start --context: --continue with it is 2, an unknown context 1, a missing value 2; none wakes the pane" {
  hellofix
  pane alpha
  run sh "$BIN" start alpha --continue --context hello World
  [ "$status" -eq 2 ]
  run sh "$BIN" start alpha --context nope World
  [ "$status" -eq 1 ]
  [[ "$output" == *"no context 'nope' here"* ]]
  run sh "$BIN" start alpha --context hello
  [ "$status" -eq 2 ]
  [[ "$output" == *"context hello needs a value: Who"* ]]
  [ "$(shell_runs)" -eq 0 ]
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.start" ]
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.meta" ]
}

@test "start --context: a pane whose wait file has no line 2 predates contexts, exit 4; a plain start still works" {
  hellofix
  FAKE_SHELL_SLEEP=2 pane alpha
  printf '%s\n' "$REPO" >"$REPO/.git/claude-peer.wait/alpha.$LAST_PANE"
  run sh "$BIN" start alpha --context hello World
  [ "$status" -eq 4 ]
  [[ "$output" == *"the waiting pane (pid $LAST_PANE) predates contexts; reopen its tab"* ]]
  [ "$(shell_runs)" -eq 0 ]
  run sh "$BIN" start alpha fix it
  [ "$status" -eq 0 ]
}

# --- the picker in the waiting pane -------------------------------------------------

# A stand-in fzf. `--version` prints FAKE_FZF_VERSION and notes the call. Otherwise
# it logs its arguments (one per line) and the FZF_DEFAULT_OPTS it got, keeps the
# rows, counts its calls, and on the first call ends as FAKE_FZF_OUT / FAKE_FZF_RC
# say (after FAKE_FZF_SLEEP seconds when set); a later call waits like a real fzf
# (FAKE_FZF_SLEEP2, default 30) and ends as FAKE_FZF_OUT2 / FAKE_FZF_RC2 (130).
# A TERM while it waits is noted.
fzfstub() {
  mkdir -p "$BATS_TEST_TMPDIR/fzfbin"
  cat >"$BATS_TEST_TMPDIR/fzfbin/fzf" <<'STUB'
#!/bin/sh
if [ "${1-}" = --version ]; then
  echo x >>"$FAKE_FZF_LOG.version"
  echo "${FAKE_FZF_VERSION:-0.75.0 (stub)}"
  exit 0
fi
printf '%s\n' "$@" >"$FAKE_FZF_LOG"
printf '%s\n' "${FZF_DEFAULT_OPTS-unset}" >"$FAKE_FZF_LOG.opts"
echo x >>"$FAKE_FZF_LOG.calls"
cat >"$FAKE_FZF_LOG.rows"
out=${FAKE_FZF_OUT-} rc=${FAKE_FZF_RC-0} sl=${FAKE_FZF_SLEEP-}
if [ "$(wc -l <"$FAKE_FZF_LOG.calls")" -gt 1 ]; then
  out=${FAKE_FZF_OUT2-} rc=${FAKE_FZF_RC2-130} sl=${FAKE_FZF_SLEEP2-30}
fi
if [ -n "$sl" ]; then
  trap 'echo TERM >>"$FAKE_FZF_LOG.term"; kill $sp 2>/dev/null; exit 143' TERM
  sleep "$sl" & sp=$!
  wait $sp
fi
printf '%s' "$out"
exit "$rc"
STUB
  chmod +x "$BATS_TEST_TMPDIR/fzfbin/fzf"
  export PATH="$BATS_TEST_TMPDIR/fzfbin:$PATH"
  export FAKE_FZF_LOG="$BATS_TEST_TMPDIR/fzf.log"
  unset FZF_DEFAULT_OPTS
}

fzf_calls() { [ -f "$FAKE_FZF_LOG.calls" ] && wc -l <"$FAKE_FZF_LOG.calls" | tr -d ' ' || echo 0; }

# typeline <tag> <text>: press, and return once the pane has read the line, so
# the next line cannot overtake it
typeline() { press "$1" "$2"; until_ok "! kill -0 $! 2>/dev/null"; }

# pane_count <tag> <text>: how many times the pane's output has that text (a prompt
# has no newline after it, so lines are not anchored)
pane_count() { grep -oF -- "$2" "$BATS_TEST_TMPDIR/pane-$1.out" | wc -l | tr -d ' '; }

# pane_says <slot-tag> <text>: wait until the pane's output has that text on a line
pane_says() { until_ok "grep -qF -- '$2' '$BATS_TEST_TMPDIR/pane-$1.out'"; }

LISTHINT='c continue · r resume · n task · s task, saved · q shell'

@test "picker list: with no setting and no terminal the list is open at once, titles in one column; one Return is a blank session" {
  hellofix
  git config --global --unset claude-peer.picker
  FAKE_SHELL_SLEEP=2 pane alpha
  pane_says alpha "$LISTHINT"
  o=$BATS_TEST_TMPDIR/pane-alpha.out
  no grep -q 'Return picks' "$o"
  no grep -qF ' (asks:' "$o"
  [ "$(grep -E '^ ?[0-9]+  ' "$o" | sed -E 's/^ ?[0-9]+  ([a-z]+) +.*/\1/' | tr '\n' ' ')" = "fresh plain hello say greet mine deploy continue resume task shell " ]
  grep -qx ' 1  fresh     A new session, no prompt' "$o"
  grep -qx ' 3  hello     Hello' "$o"
  grep -qx ' 8  continue  Pick up the last conversation' "$o"
  grep -qx ' 9  resume    Choose an earlier conversation' "$o"
  grep -qx '10  task      Type a task and start it' "$o"
  grep -qx '11  shell     Drop to a shell' "$o"
  typeline alpha ''
  until_ok 'grep -q "claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(sed -n 4p "$cl")" = pane ]
  [ "$(sed -n 5p "$cl")" = - ]
}

@test "picker list: a number starts that context and asks for its value; a context name, continue and c work; an empty answer is the list again" {
  hellofix
  git config --global claude-peer.picker list
  FAKE_SHELL_SLEEP=2 pane alpha
  pane_says alpha "$LISTHINT"
  typeline alpha 3
  pane_says alpha 'Who: '
  typeline alpha World
  until_ok 'grep -q "claude-peer proj-alpha --agent plan-fable --model sonnet --effort low --append-system-prompt be brief Hello World\.\$" "$FAKE_SHELL_LOG"'
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(sed -n 4p "$cl")" = pane ]
  [ "$(sed -n 5p "$cl")" = hello ]
  [ "$(sed -n 6p "$cl")" = "hello: World" ]
  # the session ends: the list is open again
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 2 ]'
  typeline alpha hello
  typeline alpha ''
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 3 ]'
  typeline alpha hello
  typeline alpha Again
  until_ok 'grep -q "append-system-prompt be brief Hello Again\.\$" "$FAKE_SHELL_LOG"'
  [ "$(shell_runs)" -eq 2 ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  typeline alpha nosuch
  typeline alpha continue
  until_ok 'grep -q "claude-peer proj-alpha --continue\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  typeline alpha c
  until_ok '[ "$(grep -c "claude-peer proj-alpha --continue\$" "$FAKE_SHELL_LOG")" -eq 2 ]'
}

@test "picker list: r ends the argument list with --resume and nothing after it" {
  hellofix
  git config --global claude-peer.picker list
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  pane_says alpha "$LISTHINT"
  typeline alpha r
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = --resume ]
  [ "$(cat "$BATS_TEST_TMPDIR/last.n")" -eq 6 ]
  grep -q "claude-peer proj-alpha --resume\$" "$FAKE_SHELL_LOG"
}

@test "picker list: n takes the typed task as the prompt; an empty task and an unknown answer show the list again" {
  hellofix
  git config --global claude-peer.picker list
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  pane_says alpha "$LISTHINT"
  typeline alpha zzz
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 2 ]'
  typeline alpha n
  pane_says alpha 'Task: '
  typeline alpha ''
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 3 ]'
  [ "$(shell_runs)" -eq 0 ]
  typeline alpha n
  typeline alpha 'fix the thing'
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "fix the thing" ]
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(sed -n 4p "$cl")" = pane ]
  [ "$(sed -n 6p "$cl")" = "fix the thing" ]
  # the FIFO echoes no Return, so an answered question and the header share a
  # line here; on a terminal they are two lines
  grep -q 'Task: Alpha · fix the thing$' "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "picker list: q, and the number of the shell row, leave a shell and the wait file" {
  hellofix
  git config --global claude-peer.picker list
  pane alpha
  pp=$LAST_PANE
  pane_says alpha "$LISTHINT"
  typeline alpha q
  until_ok '! kill -0 $pp 2>/dev/null'
  grep -qx "pwd=$REPO args=-i" "$FAKE_SHELL_LOG"
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
  pane alpha
  pp=$LAST_PANE
  pane_says alpha "$LISTHINT"
  typeline alpha 11
  until_ok '! kill -0 $pp 2>/dev/null'
  [ "$(grep -cx "pwd=$REPO args=-i" "$FAKE_SHELL_LOG")" -eq 2 ]
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
}

@test "picker list: s saves the task as 90-<name>.ctx for this repository; the same name again, and a bad name, are refused and the task still starts" {
  hellofix
  git config --global claude-peer.picker list
  FAKE_SHELL_SLEEP=2 pane alpha
  pane_says alpha "$LISTHINT"
  typeline alpha s
  typeline alpha 'fix ci please'
  pane_says alpha 'Save as (a name like fix-ci, Return skips): '
  typeline alpha fix-ci
  until_ok 'grep -q "claude-peer proj-alpha fix ci please\$" "$FAKE_SHELL_LOG"'
  f=$CLAUDE_PEER_CONTEXTS/octo/proj/90-fix-ci.ctx
  [ "$(cat "$f")" = $'title: fix ci please\n\nfix ci please' ]
  grep -qF "saved as fix-ci ($f)" "$BATS_TEST_TMPDIR/pane-alpha.out"
  run sh "$BIN" context list
  [[ "$output" == *"fix-ci"$'\t'"fix ci please"* ]]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  typeline alpha s
  typeline alpha 'second try'
  typeline alpha fix-ci
  until_ok 'grep -q "claude-peer proj-alpha second try\$" "$FAKE_SHELL_LOG"'
  grep -qF "not saved: fix-ci already exists in $CLAUDE_PEER_CONTEXTS/octo/proj" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(cat "$f")" = $'title: fix ci please\n\nfix ci please' ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  # a name another file of the directory already has, and a bad name
  typeline alpha s
  typeline alpha 'third'
  typeline alpha deploy
  until_ok 'grep -q "claude-peer proj-alpha third\$" "$FAKE_SHELL_LOG"'
  grep -qF "not saved: deploy already exists in " "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ ! -e "$CLAUDE_PEER_CONTEXTS/octo/proj/90-deploy.ctx" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  typeline alpha s
  typeline alpha 'fourth'
  typeline alpha 'Bad Name'
  until_ok 'grep -q "claude-peer proj-alpha fourth\$" "$FAKE_SHELL_LOG"'
  grep -qF "not saved: 'Bad Name' is not a name" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(ls "$CLAUDE_PEER_CONTEXTS/octo/proj" | wc -l | tr -d ' ')" -eq 2 ]
  # a long task: the saved title is its first 40 characters
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  typeline alpha s
  typeline alpha 'a task whose first line runs well past forty characters'
  typeline alpha longone
  until_ok '[ "$(sed -n 1p "$CLAUDE_PEER_CONTEXTS/octo/proj/90-longone.ctx" 2>/dev/null)" = "title: a task whose first line runs well past f" ]'
}

@test "picker list: the same name saved from a pane in one repository and one in another lands in each repository's own directory" {
  hellofix
  git config --global claude-peer.picker list
  git -C "$BATS_TEST_TMPDIR/other" commit -q --allow-empty -m init
  FAKE_SHELL_SLEEP=2 pane alpha
  FAKE_SHELL_SLEEP=2 pane alpha "$BATS_TEST_TMPDIR/other" o
  pane_says alpha "$LISTHINT"
  pane_says o "$LISTHINT"
  typeline alpha s
  typeline o s
  typeline alpha 'in proj'
  typeline o 'in other'
  typeline alpha same
  typeline o same
  until_ok '[ -f "$CLAUDE_PEER_CONTEXTS/octo/proj/90-same.ctx" ] && [ -f "$CLAUDE_PEER_CONTEXTS/octo/other/90-same.ctx" ]'
  until_ok 'grep -q "args=.*in other\$" "$FAKE_SHELL_LOG" && grep -q "args=.*in proj\$" "$FAKE_SHELL_LOG"'
  no grep -qF 'not saved' "$BATS_TEST_TMPDIR/pane-alpha.out" "$BATS_TEST_TMPDIR/pane-o.out"
  run sh "$BIN" context list
  [[ "$output" == *"same"$'\t'"in proj"* ]]
  [[ "$output" != *"in other"* ]]
  cd "$BATS_TEST_TMPDIR/other"
  run sh "$BIN" context list
  [[ "$output" == *"same"$'\t'"in other"* ]]
  [[ "$output" != *"in proj"* ]]
}

@test "picker list: a save in a repository with no origin says so, asks no name, and the task still starts" {
  hellofix
  git config --global claude-peer.picker list
  git -C "$BATS_TEST_TMPDIR/bare" commit -q --allow-empty -m init
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha "$BATS_TEST_TMPDIR/bare" b
  pane_says b "$LISTHINT"
  typeline b s
  typeline b 'no home for this'
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "no home for this" ]
  grep -qF "not saved: this repository has no origin remote, so it has no context directory" "$BATS_TEST_TMPDIR/pane-b.out"
  no grep -q 'Save as' "$BATS_TEST_TMPDIR/pane-b.out"
  [ ! -e "$CLAUDE_PEER_CONTEXTS/90-no-home-for-this.ctx" ]
}

@test "picker list: a start from outside interrupts the list and the question after it" {
  hellofix
  git config --global claude-peer.picker list
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  pane_says alpha "$LISTHINT"
  CLAUDE_PEER_START_WAIT=10 run sh "$BIN" start alpha first
  [ "$status" -eq 0 ]
  o=$BATS_TEST_TMPDIR/pane-alpha.out
  until_ok 'grep -qx "Alpha · started by Lead · first" "$o"'
  until_ok '[ "$(cat "$BATS_TEST_TMPDIR/last" 2>/dev/null)" = first ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 2 ]'
  typeline alpha 3
  pane_says alpha 'Who: '
  CLAUDE_PEER_START_WAIT=10 run sh "$BIN" start alpha hello
  [ "$status" -eq 0 ]
  until_ok '[ "$(cat "$BATS_TEST_TMPDIR/last")" = hello ]'
  until_ok 'grep -qx "Alpha · started by Lead · hello" "$o"'
  grep -qx 'Alpha ▸ Who: ' "$o"
  [ "$(grep -c "Preparing worktree" "$o")" -eq 0 ]
  [ "$(grep -cx '' "$o")" -eq 0 ]
}

@test "picker fzf: open with no key pressed, small and flat: the call's flags, the rows in order, and a canned pick starts that context" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_OUT=$'\n\nhello\thello     Hello\n' FAKE_SHELL_SLEEP=2 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.rows" ]'
  no grep -q 'Return picks' "$BATS_TEST_TMPDIR/pane-alpha.out"
  for a in --expect=ctrl-t,ctrl-s --print-query --no-multi --no-sort --no-mouse --layout=reverse \
      --header-first --info=hidden --no-separator '--delimiter=\t' --with-nth=2 '--prompt=Alpha ▸ ' \
      --height=13 --margin=0,0,0,0 --color=header:-1 '--pointer=▸' '--gutter= '; do
    grep -qxF -- "$a" "$FAKE_FZF_LOG"
  done
  grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -qF 'esc hide'
  grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -qF '^S …and save it'
  no grep -q -- '--preview' "$FAKE_FZF_LOG"
  no grep -qxF -- '--height=100%' "$FAKE_FZF_LOG"
  [ "$(cut -f1 "$FAKE_FZF_LOG.rows" | tr '\n' ' ')" = "@fresh plain hello say greet mine deploy @continue @resume @task @shell " ]
  [ "$(sed -n 3p "$FAKE_FZF_LOG.rows")" = $'hello\thello     Hello' ]
  pane_says alpha 'Who: '
  typeline alpha World
  until_ok 'grep -q "append-system-prompt be brief Hello World\.\$" "$FAKE_SHELL_LOG"'
  # the session ends and the picker is open again, with no key pressed
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  [ "$(shell_runs)" -eq 1 ]
}

# fzfsize <size>: a pane at that CLAUDE_PEER_SIZE; returns once fzf was called
fzfsize() {
  rm -f "$FAKE_FZF_LOG" "$FAKE_FZF_LOG.calls"
  CLAUDE_PEER_SIZE=$1 FAKE_FZF_SLEEP=30 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
}

@test "picker fzf: centred from 80 columns, at most the pane's height, the short hint under 56" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  git config --global claude-peer.art false   # C4b's geometry; the sleeper's is tested below
  fzfsize '40 120'
  grep -qxF -- --margin=0,31,0,31 "$FAKE_FZF_LOG"
  grep -qxF -- --height=13 "$FAKE_FZF_LOG"
  fzfsize '40 70'
  grep -qxF -- --margin=0,0,0,0 "$FAKE_FZF_LOG"
  fzfsize '10 120'
  grep -qxF -- --height=10 "$FAKE_FZF_LOG"
  fzfsize '40 50'
  grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -qF 'esc hide'
  if grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -qF '^S'; then return 1; fi
}

@test "picker fzf: the short hint under 56 columns, and a block wide enough for the widest row" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  git config --global claude-peer.art false   # C4b's geometry; the sleeper's is tested below
  fzfsize '40 55'
  [ "$(grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -cF '^S')" -eq 0 ]
  fzfsize '40 56'
  grep -F -- '--header=' "$FAKE_FZF_LOG" | grep -qF '^S …and save it'
  printf 'title: A title that is exactly forty chars long\n\nWide.\n' >"$CLAUDE_PEER_CONTEXTS/50-sixteen-chars-nm.ctx"
  fzfsize '40 120'
  grep -qxF -- --margin=0,30,0,29 "$FAKE_FZF_LOG"
}

@test "picker fzf: only the colour words of FZF_DEFAULT_OPTS reach fzf, and the variable does not" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  export FZF_DEFAULT_OPTS='--height 40% --border --color=bg:#1a1a1a --color $(id) --preview x'
  FAKE_FZF_SLEEP=30 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  [ "$(cat "$FAKE_FZF_LOG.opts")" = unset ]
  grep -qxF -- '--color=bg:#1a1a1a' "$FAKE_FZF_LOG"
  no grep -qxF -- '--border' "$FAKE_FZF_LOG"
  no grep -q -- '--preview' "$FAKE_FZF_LOG"
  no grep -qF '$(' "$FAKE_FZF_LOG"
  no grep -qxF -- '40%' "$FAKE_FZF_LOG"
}

@test "picker fzf: older than 0.75 is the list, said once; list and off never run fzf at all" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_VERSION='0.44.1 (debian)' pane alpha
  pane_says alpha "$LISTHINT"
  [ "$(pane_count alpha "claude-peer: fzf 0.44.1 is older than 0.75; using the list")" -eq 1 ]
  [ ! -e "$FAKE_FZF_LOG.calls" ]
  [ -s "$FAKE_FZF_LOG.version" ]
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.version"
  git config --global claude-peer.picker list
  pane alpha
  pane_says alpha "$LISTHINT"
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  git config --global claude-peer.picker off
  pane alpha
  pane_says alpha 'Alpha: Return starts a Claude here'
  [ ! -e "$FAKE_FZF_LOG.version" ]
  [ ! -e "$FAKE_FZF_LOG.calls" ]
}

@test "picker fzf: Esc (130), an empty exit 0 and an empty exit 1 go quiet and stay there; Return opens the picker again" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  for o in 'FAKE_FZF_RC=130' 'FAKE_FZF_RC=0' "FAKE_FZF_RC=1 FAKE_FZF_OUT=$'\n\n'"; do
    rm -f "$FAKE_FZF_LOG.calls"
    eval "$o pane alpha"
    pane_says alpha 'Alpha: Return picks a context, c continues the last session, q leaves a shell'
    sleep 2
    [ "$(fzf_calls)" -eq 1 ]
    [ "$(pane_count alpha "Alpha: Return picks")" -eq 1 ]
    typeline alpha ''
    until_ok '[ "$(fzf_calls)" -eq 2 ]'
    kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  done
  [ "$(shell_runs)" -eq 0 ]
}

@test "picker fzf: the shell row leaves a shell; a context row, ctrl-t, exit 1 with a query and ctrl-s behave as before; ctrl-t with nothing typed opens it again" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_SLEEP=1 FAKE_FZF_OUT=$'\n\n@shell\tshell     Drop to a shell\n' pane alpha
  pp=$LAST_PANE
  until_ok '! kill -0 $pp 2>/dev/null'
  grep -qx "pwd=$REPO args=-i" "$FAKE_SHELL_LOG"
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_OUT=$'\n\n@continue\tcontinue\n' FAKE_SHELL_SLEEP=2 pane alpha
  until_ok 'grep -q "claude-peer proj-alpha --continue\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_OUT=$'use this\nctrl-t\n@fresh\tfresh\n' FAKE_SHELL_SLEEP=2 pane alpha
  until_ok 'grep -q "claude-peer proj-alpha use this\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'typed and unmatched\n\n' FAKE_SHELL_SLEEP=2 pane alpha
  until_ok 'grep -q "claude-peer proj-alpha typed and unmatched\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'save me\nctrl-s\n' FAKE_SHELL_SLEEP=2 pane alpha
  pane_says alpha 'Save as (a name like fix-ci, Return skips): '
  typeline alpha keeper
  until_ok 'grep -q "claude-peer proj-alpha save me\$" "$FAKE_SHELL_LOG"'
  [ "$(cat "$CLAUDE_PEER_CONTEXTS/octo/proj/90-keeper.ctx")" = $'title: save me\n\nsave me' ]
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  [ "$(shell_runs)" -eq 5 ]
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'\nctrl-t\n' pane alpha
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  [ "$(shell_runs)" -eq 5 ]
}

@test "picker fzf: exit 2 says so once and uses the list from then on" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_RC=2 FAKE_SHELL_SLEEP=1 pane alpha
  pane_says alpha "$LISTHINT"
  grep -qF "claude-peer: fzf failed (exit 2); using the list" "$BATS_TEST_TMPDIR/pane-alpha.out"
  typeline alpha r
  until_ok 'grep -q "claude-peer proj-alpha --resume\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(pane_count alpha "$LISTHINT")" -eq 2 ]'
  [ "$(pane_count alpha "fzf failed")" -eq 1 ]
  [ "$(fzf_calls)" -eq 1 ]
}

@test "picker fzf: a start from outside while fzf is open closes it with TERM at once and the session gets the prompt" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_SLEEP=30 FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
  CLAUDE_PEER_START_WAIT=10 run sh "$BIN" start alpha hello
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = hello ]
  until_ok '[ -f "$FAKE_FZF_LOG.term" ]'
  grep -qx "Alpha · started by Lead · hello" "$BATS_TEST_TMPDIR/pane-alpha.out"
  no grep -q "picker closed" "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(grep -c "Preparing worktree" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 0 ]
  [ "$(grep -cx '' "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 0 ]
}

@test "picker fzf: a start from outside cuts into the question a picked row asks, and its line starts a line" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  git -C "$REPO" worktree add -q --detach "$REPO/.claude/worktrees/alpha" HEAD
  FAKE_FZF_OUT=$'\n\nhello\thello     Hello\n' FAKE_SHELL_SLEEP=2 pane alpha
  pane_says alpha 'Who: '
  CLAUDE_PEER_START_WAIT=10 run sh "$BIN" start alpha hi
  [ "$status" -eq 0 ]
  o=$BATS_TEST_TMPDIR/pane-alpha.out
  until_ok 'grep -qx "Alpha · started by Lead · hi" "$o"'
  grep -qx 'Who: ' "$o"
  [ "$(grep -cx '' "$o")" -eq 0 ]
}

@test "picker fzf: a killed pane takes its fzf and its wait file with it" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_SLEEP=30 pane alpha
  pp=$LAST_PANE
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  kids=$(ps -Ao pid=,ppid= | awk -v p="$pp" '$2 == p { print $1 }')
  [ -n "$kids" ]
  kill "$pp"
  until_ok '! kill -0 $pp 2>/dev/null'
  for k in $kids; do until_ok "! kill -0 $k 2>/dev/null"; done
  until_ok '[ -f "$FAKE_FZF_LOG.term" ]'
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
}

@test "contexts: every shipped title is at most 40 characters" {
  for f in "$BATS_TEST_DIRNAME"/../dot_config/claude-peer/contexts/*.ctx; do
    t=$(sed -n 's/^title: //p' "$f" | sed -n 1p)
    [ -n "$t" ]
    [ "${#t}" -le 40 ] || { echo "$f: ${#t}"; false; }
  done
}

@test "picker off: Return is a blank session and the hint is today's line; a context name is not special" {
  hellofix
  FAKE_SHELL_SLEEP=2 pane alpha
  until_ok 'grep -qx "Alpha: Return starts a Claude here, c continues the last session, q leaves a shell" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  typeline alpha hello
  until_ok '[ "$(pane_count alpha "Alpha: Return starts")" -eq 2 ]'
  [ "$(shell_runs)" -eq 0 ]
  typeline alpha ''
  until_ok 'grep -q "claude-peer proj-alpha\$" "$FAKE_SHELL_LOG"'
}

# --- the sleeper --------------------------------------------------------------------

ESC=$'\033'

# fzf_header: the --header= argument the stub got (it spans lines: one per header line)
fzf_header() { sed -n '/^--header=/,/^--print-query$/p' "$FAKE_FZF_LOG" | sed '$d'; }

@test "art: nine lines, four eyes, the reference colours and the three z's; --z, --256, the slot's cap" {
  run sh "$BIN" art --slot beta --truecolor
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 9 ]
  [ "$(printf '%s' "$output" | grep -o '▬' | wc -l | tr -d ' ')" -eq 4 ]
  [[ "$output" == *'48;2;90;120;200'* && "$output" == *'48;2;217;119;87'* ]]
  [[ "$output" == *"${ESC}[1mZ"* && "$output" == *"${ESC}[38;5;250mz"* && "$output" == *"${ESC}[2mz"* ]]
  run sh "$BIN" art --slot beta --truecolor --z none
  [[ "$output" != *z* && "$output" != *Z* ]]
  run sh "$BIN" art --slot alpha --truecolor
  [[ "$output" != *'90;120;200'* && "$output" == *'153;204;153'* ]]
  run sh "$BIN" art --slot beta --256
  [[ "$output" != *'38;2;'* && "$output" != *'48;2;'* ]]
  git config --global claude-peer.beta.cap '#102030'
  run sh "$BIN" art --slot beta --truecolor
  [[ "$output" == *'48;2;16;32;48'* && "$output" == *'11;22;33'* && "$output" != *'90;120;200'* ]]
}

@test "art: claude-peer.art-file replaces the figure; one that does not parse says why and the built-in is drawn" {
  printf 'palette X 1 2 3\nmargin 1\nframe asleep\n.XX\n.XX\n' >"$BATS_TEST_TMPDIR/one.art"
  git config --global claude-peer.art-file "$BATS_TEST_TMPDIR/one.art"
  run sh "$BIN" art --truecolor
  [ "$status" -eq 0 ]
  [ "$output" = "  ${ESC}[48;2;1;2;3m ${ESC}[0m${ESC}[48;2;1;2;3m ${ESC}[0m" ]
  printf 'palette X 1 2 3\nframe asleep\nXX\nX\n' >"$BATS_TEST_TMPDIR/bad.art"
  git config --global claude-peer.art-file "$BATS_TEST_TMPDIR/bad.art"
  run --separate-stderr sh "$BIN" art --truecolor
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-peer: $BATS_TEST_TMPDIR/bad.art: line 4: frame asleep has rows of unequal width" ]
  [ "${#lines[@]}" -eq 9 ]
  [ "$(printf '%s' "$output" | grep -o '▬' | wc -l | tr -d ' ')" -eq 4 ]
}

@test "sleeper in fzf: beside at 120 columns, under at 60, none at 15 rows or with claude-peer.art false" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  fzfsize '40 120'
  [ "$(fzf_header | grep -o '▬' | wc -l | tr -d ' ')" -eq 4 ]
  fzf_header | grep -qF '✻ '
  fzf_header | grep -F '✻ ' | grep -F Alpha | grep -qF proj
  fzf_header | grep -qF 'waiting · ⏎ pick a context'
  fzf_header | grep -qF 'esc hide'
  grep -qxF -- --height=23 "$FAKE_FZF_LOG"
  grep -qxF -- --margin=0,31,0,31 "$FAKE_FZF_LOG"
  fzfsize '17 120'
  grep -qxF -- --height=17 "$FAKE_FZF_LOG"
  fzfsize '15 120'
  if fzf_header | grep -qF '▬'; then return 1; fi
  grep -qxF -- --height=13 "$FAKE_FZF_LOG"
  fzfsize '40 60'
  [ "$(fzf_header | wc -l | tr -d ' ')" -eq 13 ]
  fzf_header | sed -n 10p | grep -qF '✻ '
  fzf_header | sed -n 11p | grep -qF 'waiting · ⏎ pick a context'
  [ -z "$(fzf_header | sed -n 12p)" ]
  grep -qxF -- --margin=0,0,0,0 "$FAKE_FZF_LOG"
  git config --global claude-peer.art false
  fzfsize '40 120'
  if fzf_header | grep -qF '▬'; then return 1; fi
  grep -qxF -- --height=13 "$FAKE_FZF_LOG"
}

@test "sleeper: the selector takes the hat's colour while the sleeper shows, and fzf keeps its own without it" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  COLORTERM=truecolor fzfsize '40 120'
  grep -qxF -- '--color=pointer:#99cc99,prompt:#99cc99' "$FAKE_FZF_LOG"
  COLORTERM= fzfsize '40 120'
  grep -qxF -- '--color=pointer:114,prompt:114' "$FAKE_FZF_LOG"
  git config --global claude-peer.alpha.cap '#f2777a'
  COLORTERM=truecolor fzfsize '40 120'
  grep -qxF -- '--color=pointer:#f2777a,prompt:#f2777a' "$FAKE_FZF_LOG"
  COLORTERM=truecolor fzfsize '15 120'
  [ "$(grep -c -- '--color=pointer' "$FAKE_FZF_LOG")" -eq 0 ]
  git config --global claude-peer.art false
  COLORTERM=truecolor fzfsize '40 120'
  [ "$(grep -c -- '--color=pointer' "$FAKE_FZF_LOG")" -eq 0 ]
}

@test "sleeper above the list: the prompt takes the hat's colour; without the sleeper it is plain" {
  hellofix
  git config --global claude-peer.picker list
  COLORTERM=truecolor CLAUDE_PEER_SIZE='40 120' pane alpha
  pane_says alpha "$LISTHINT"
  grep -qF $'\033[38;2;153;204;153mAlpha ▸\033[0m ' "$BATS_TEST_TMPDIR/pane-alpha.out"
  COLORTERM=truecolor pane beta
  pane_says beta "$LISTHINT"
  grep -qF 'Beta ▸ ' "$BATS_TEST_TMPDIR/pane-beta.out"
  [ "$(grep -c $'\033\\[38;' "$BATS_TEST_TMPDIR/pane-beta.out")" -eq 0 ]
}

# tick_of: the timer's script, cut out of the logged fzf arguments (it is the last one)
tick_of() { sed -n '/^--bind=every(1):bg-transform:/,$p' "$FAKE_FZF_LOG" | sed '1s/^--bind=every(1):bg-transform://'; }

@test "sleeper moves: the timer's arguments come last, five frame files, and the tick picks the pose" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  CLAUDE_PEER_SIZE='40 120' FAKE_FZF_SLEEP=30 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  grep -qxF -- '--with-shell=sh -c' "$FAKE_FZF_LOG"
  grep -qxF -- '--bind=change,focus:rebind(every(1))' "$FAKE_FZF_LOG"
  [ "$(grep -c '^--bind=every(1):bg-transform:' "$FAKE_FZF_LOG")" -eq 1 ]
  [ "$(tick_of | sed 1d | grep -c '^--')" -eq 0 ]
  f=$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.frame
  for k in 0 1 2 3 still; do
    [ "$(grep -o '▬' "$f.$k" | wc -l | tr -d ' ')" -eq 4 ]
  done
  [ "$(cat "$f.0")" != "$(cat "$f.2")" ]
  [ "$(grep -c $'\033\\[1mZ\\|\033\\[38;5;250mz\\|\033\\[2mz' "$f.3")" -eq 0 ]
  [ "$(fzf_header | sed '1s/^--header=//')" = "$(cat "$f.0")" ]
  tick=$(tick_of)
  export CLAUDE_PEER_FRAMES=$f CLAUDE_PEER_ART_SECONDS=20
  [ "$(FZF_IDLE_TIME_MS=1200 sh -c "$tick")" = "change-header:$(cat "$f.1")" ]
  [ "$(FZF_IDLE_TIME_MS=6700 sh -c "$tick")" = "change-header:$(cat "$f.3")" ]
  [ "$(FZF_IDLE_TIME_MS=25000 sh -c "$tick")" = "unbind(every(1))+change-header:$(cat "$f.still")" ]
  still=$(cat "$f.still")
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  # the still frame is A1's header: what the pane shows when it never moves
  git config --global claude-peer.art-seconds 0
  fzfsize '40 120'
  [ "$(fzf_header | sed '1s/^--header=//')" = "$still" ]
}

@test "sleeper moves: with art-seconds 0, with the art off, and at 15 rows there is no timer and no frame file" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  local how
  for how in 'seconds 40 120' 'off 40 120' 'small 15 120'; do
    set -- $how
    git config --global --unset claude-peer.art-seconds || true
    git config --global --unset claude-peer.art || true
    case $1 in seconds) git config --global claude-peer.art-seconds 0;; off) git config --global claude-peer.art false;; esac
    rm -f "$FAKE_FZF_LOG" "$FAKE_FZF_LOG.calls"
    CLAUDE_PEER_SIZE="$2 $3" FAKE_FZF_SLEEP=30 pane alpha
    until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
    [ "$(grep -c 'every(1)' "$FAKE_FZF_LOG")" -eq 0 ]
    [ "$(grep -c -- '--with-shell' "$FAKE_FZF_LOG")" -eq 0 ]
    [ "$(ls "$REPO/.git/claude-peer.wait" | grep -c frame)" -eq 0 ]
    kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  done
}

@test "sleeper moves: a killed pane takes its fzf, its frame files and its wait file with it" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  CLAUDE_PEER_SIZE='40 120' FAKE_FZF_SLEEP=30 pane alpha
  pp=$LAST_PANE
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  [ -f "$REPO/.git/claude-peer.wait/alpha.$pp.frame.still" ]
  kids=$(ps -Ao pid=,ppid= | awk -v p="$pp" '$2 == p { print $1 }')
  [ -n "$kids" ]
  kill "$pp"
  until_ok '! kill -0 $pp 2>/dev/null'
  for k in $kids; do until_ok "! kill -0 $k 2>/dev/null"; done
  [ -z "$(ls "$REPO/.git/claude-peer.wait")" ]
}

# lookfix: a look directory of its own (a socket path is at most 104 bytes: the sandbox
# HOME is too long), the marker in it, and a session id; removed by teardown
LOOKID=11111111-2222-3333-4444-555555555555
lookfix() {
  CLAUDE_PEER_LOOK=$(mktemp -d /tmp/cpl.XXXXXX)
  export CLAUDE_PEER_LOOK ITERM_SESSION_ID=w0t0p0:$LOOKID
  echo variable >"$CLAUDE_PEER_LOOK/kind"
}

@test "sleeper look: with the marker and a session id fzf listens, starts unbound, and rotates by itself" {
  hellofix
  fzfstub
  lookfix
  git config --global claude-peer.picker fzf
  CLAUDE_PEER_SIZE='40 120' FAKE_FZF_SLEEP=30 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  w=$REPO/.git/claude-peer.wait/alpha.$LAST_PANE
  [ "$(tail -n 1 "$FAKE_FZF_LOG")" = '--bind=every(1):change-with-nth(2|3|4|5)' ]
  local a
  for a in "--listen=$CLAUDE_PEER_LOOK/$LOOKID.sock" '--bind=start:unbind(every(1))' --ansi --header-lines=11 --with-nth=2; do
    [ "$(grep -cxF -- "$a" "$FAKE_FZF_LOG")" -eq 1 ]
  done
  [ "$(grep -c -- '^--header=\|--with-shell\|bg-transform\|rebind' "$FAKE_FZF_LOG")" -eq 0 ]
  local r=$FAKE_FZF_LOG.rows k n=2
  [ "$(awk -F'\t' 'NR <= 11 && (NF != 6 || $1 != "-")' "$r" | wc -l | tr -d ' ')" -eq 0 ]
  for k in 0 1 2 3 still; do
    [ "$(sed -n 1,11p "$r" | cut -f$n)" = "$(cat "$w.frame.$k")" ]
    n=$((n + 1))
  done
  [ "$(sed -n '12,$p' "$r" | cut -f1)" = "$(cut -f1 "$w.rows")" ]
  for n in 2 3 4 5 6; do
    [ "$(sed -n '12,$p' "$r" | cut -f$n)" = "$(cut -f2 "$w.rows")" ]
  done
}

@test "sleeper look: a pane that opens while it is the one looked at starts bound" {
  hellofix
  fzfstub
  lookfix
  git config --global claude-peer.picker fzf
  echo "$LOOKID" >"$CLAUDE_PEER_LOOK/focus"
  fzfsize '40 120'
  [ "$(grep -c 'start:unbind' "$FAKE_FZF_LOG")" -eq 0 ]
  [ "$(grep -cxF -- "--listen=$CLAUDE_PEER_LOOK/$LOOKID.sock" "$FAKE_FZF_LOG")" -eq 1 ]
  [ "$(tail -n 1 "$FAKE_FZF_LOG")" = '--bind=every(1):change-with-nth(2|3|4|5)' ]
}

@test "sleeper look: without the marker, without a session id, with a malformed one, with art-seconds set, or with a path over 100 bytes it is today's timer" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  local how
  for how in marker id malformed seconds long; do
    lookfix
    case $how in
      marker) rm "$CLAUDE_PEER_LOOK/kind";;
      id) unset ITERM_SESSION_ID;;
      malformed) export ITERM_SESSION_ID=w0t0p0:not-a-session-id;;
      seconds) git config --global claude-peer.art-seconds 5;;
      long) mkdir "$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 60))"
            echo variable >"$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 60))/kind"
            CLAUDE_PEER_LOOK=$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 60));;
    esac
    fzfsize '40 120'
    [ "$(grep -c '^--bind=every(1):bg-transform:' "$FAKE_FZF_LOG")" -eq 1 ] || { echo "$how: no timer"; return 1; }
    [ "$(grep -c '^--header=' "$FAKE_FZF_LOG")" -eq 1 ] || { echo "$how: no header"; return 1; }
    [ "$(grep -c -- '--listen' "$FAKE_FZF_LOG")" -eq 0 ] || { echo "$how: listens"; return 1; }
    git config --global --unset claude-peer.art-seconds || true
    case $CLAUDE_PEER_LOOK in /tmp/cpl.*/*) CLAUDE_PEER_LOOK=${CLAUDE_PEER_LOOK%/*};; esac
    rm -rf "$CLAUDE_PEER_LOOK"
  done
}

@test "sleeper look: under dash, with no ITERM_SESSION_ID and no art-seconds, the pane still opens its fzf" {
  command -v dash >/dev/null || skip "dash is not installed"
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  unset ITERM_SESSION_ID
  PANE_SH=$(command -v dash) CLAUDE_PEER_SIZE='40 120' FAKE_FZF_SLEEP=30 pane alpha
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  [ "$(grep -c 'not set' "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 0 ]
  [ "$(grep -c -- '--listen' "$FAKE_FZF_LOG")" -eq 0 ]
}

@test "sleeper look: art-seconds 0 or the art off holds still and listens to nothing" {
  hellofix
  fzfstub
  lookfix
  git config --global claude-peer.picker fzf
  local how
  for how in seconds off; do
    case $how in seconds) git config --global claude-peer.art-seconds 0;; off) git config --global --unset claude-peer.art-seconds; git config --global claude-peer.art false;; esac
    fzfsize '40 120'
    [ "$(grep -c -- '--listen\|every(1)' "$FAKE_FZF_LOG")" -eq 0 ]
  done
}

@test "sleeper look: a killed pane takes its socket path with it" {
  hellofix
  fzfstub
  lookfix
  git config --global claude-peer.picker fzf
  CLAUDE_PEER_SIZE='40 120' FAKE_FZF_SLEEP=30 pane alpha
  pp=$LAST_PANE
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  : >"$CLAUDE_PEER_LOOK/$LOOKID.sock"
  [ -f "$REPO/.git/claude-peer.wait/alpha.$pp.frame.feed" ]
  kill "$pp"
  until_ok '[ ! -e "$CLAUDE_PEER_LOOK/$LOOKID.sock" ]'
  until_ok '[ ! -e "$REPO/.git/claude-peer.wait/alpha.$pp.frame.feed" ]'
}

# lookcurl: a curl that logs its arguments and exits FAKE_CURL_RC; looksock <id>: a socket
# file that nothing listens on; looklog: the curl calls as `<id> <action>` lines; with
# FAKE_CURL_SLOW set, a call whose arguments contain it sleeps FAKE_CURL_SLEEP seconds first
lookcurl() {
  mkdir -p "$BATS_TEST_TMPDIR/curlbin"
  printf '#!/bin/sh\n[ -z "$FAKE_CURL_SLOW" ] || case "$*" in *"$FAKE_CURL_SLOW"*) sleep "${FAKE_CURL_SLEEP:-1}";; esac\necho "$*" >>"$FAKE_CURL_LOG"\nexit "${FAKE_CURL_RC:-0}"\n' >"$BATS_TEST_TMPDIR/curlbin/curl"
  chmod +x "$BATS_TEST_TMPDIR/curlbin/curl"
  export PATH="$BATS_TEST_TMPDIR/curlbin:$PATH" FAKE_CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
}
looksock() { python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$CLAUDE_PEER_LOOK/$1.sock"; }
looklog() { [ ! -f "$FAKE_CURL_LOG" ] || sed -E 's/.*--unix-socket [^ ]*\/([^/ ]*)\.sock .* -d ([^ ]*) .*/\1 \2/' "$FAKE_CURL_LOG"; }
LOOKID2=22222222-3333-4444-5555-666666666666
LOOKID3=33333333-4444-5555-6666-777777777777
LOOKID4=44444444-5555-6666-7777-888888888888
# lookbound: how many ids in looklog end on a rebind
lookbound() { looklog | awk '{ a[$1] = $2 } END { n = 0; for (i in a) if (a[i] ~ /^rebind/) n++; print n }'; }
# lookhold: hold the look lock from a background process (the one lock tool this machine has)
lookhold() {
  (
    exec 9>>"$CLAUDE_PEER_LOOK/lock" 3>&-
    if command -v flock >/dev/null 2>&1; then flock 9; else lockf -s -t 0 9; fi
    : >"$BATS_TEST_TMPDIR/held"
    exec sleep 30
  ) &
  LOOKHOLD=$!
  until_ok '[ -f "$BATS_TEST_TMPDIR/held" ]'
}

# locktool: skip unless a tool here locks a descriptor, tried as look_lock tries them
locktool() {
  local rc=0
  if command -v flock >/dev/null 2>&1; then
    (exec 9>>"$BATS_TEST_TMPDIR/locktool"; flock -n 9) 2>/dev/null || rc=$?
    [ "$rc" -gt 1 ] || return 0
  fi
  if command -v lockf >/dev/null 2>&1; then
    rc=0
    (exec 9>>"$BATS_TEST_TMPDIR/locktool"; lockf -s -t 0 9) 2>/dev/null || rc=$?
    case $rc in 0|75) return 0;; esac
  fi
  skip "no tool here locks a descriptor"
}

@test "look gained: the first one writes focus and binds that pane; a repeat does nothing" {
  lookfix; lookcurl; looksock "$LOOKID"
  run --separate-stderr sh "$BIN" look gained "$LOOKID"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))" ]
  sh "$BIN" look gained "$LOOKID"
  [ "$(looklog | wc -l | tr -d ' ')" -eq 1 ]
}

@test "look gained: the pane looked at before is unbound first, then the new one bound" {
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"
  sh "$BIN" look gained "$LOOKID"
  sh "$BIN" look gained "$LOOKID2"
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))
$LOOKID unbind(every(1))
$LOOKID2 rebind(every(1))" ]
}

@test "look gained: a burst A, B, A, B, stale and repeated ids included, ends with only B bound" {
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"
  local i
  for i in "$LOOKID" "$LOOKID2" "$LOOKID" "$LOOKID2" "$LOOKID2"; do sh "$BIN" look gained "$i"; done
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))
$LOOKID unbind(every(1))
$LOOKID2 rebind(every(1))
$LOOKID2 unbind(every(1))
$LOOKID rebind(every(1))
$LOOKID unbind(every(1))
$LOOKID2 rebind(every(1))" ]
}

@test "look gained: a session that is not a waiting pane still takes the focus, and the old pane stops" {
  lookfix; lookcurl; looksock "$LOOKID"
  sh "$BIN" look gained "$LOOKID"
  sh "$BIN" look gained "$LOOKID2"
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]
  [ "$(looklog | tail -n 1)" = "$LOOKID unbind(every(1))" ]
  [ "$(looklog | wc -l | tr -d ' ')" -eq 2 ]
}

@test "look lost: the focused session empties focus and is unbound; another session's lost leaves focus alone" {
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"
  sh "$BIN" look gained "$LOOKID"
  sh "$BIN" look lost "$LOOKID2"
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID" ]
  sh "$BIN" look lost "$LOOKID"
  [ -z "$(cat "$CLAUDE_PEER_LOOK/focus")" ]
  [ "$(looklog | tail -n 2)" = "$LOOKID2 unbind(every(1))
$LOOKID unbind(every(1))" ]
  [ ! -e "$CLAUDE_PEER_LOOK/focus.$$" ]
}

@test "look: an empty id, a malformed id, a damaged focus file, a missing directory and a failing curl are all exit 0 with no output, and a socket that did not answer is still there" {
  lookfix; lookcurl; looksock "$LOOKID"
  local v args
  for args in "gained" "gained ''" "gained not-an-id" "lost not-an-id" "gained ../../etc/passwd"; do
    run --separate-stderr eval "sh '$BIN' look $args"
    [ "$status" -eq 0 ] && [ -z "$output" ] && [ -z "$stderr" ] || { echo "$args: $status $output $stderr"; return 1; }
  done
  [ ! -e "$CLAUDE_PEER_LOOK/focus" ]
  [ -z "$(looklog)" ]
  # a damaged focus file must not name a path
  echo ../../x >"$CLAUDE_PEER_LOOK/focus"
  run --separate-stderr sh "$BIN" look gained "$LOOKID"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))" ]
  # a curl that fails, a socket that does not answer
  FAKE_CURL_RC=7 run --separate-stderr sh "$BIN" look gained "$LOOKID2"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ -S "$CLAUDE_PEER_LOOK/$LOOKID.sock" ]
  # a missing directory
  CLAUDE_PEER_LOOK=$BATS_TEST_TMPDIR/nodir run --separate-stderr sh "$BIN" look gained "$LOOKID"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
}

@test "look: an unknown word is a usage error" {
  run sh "$BIN" look
  [ "$status" -eq 2 ]
  run sh "$BIN" look sideways
  [ "$status" -eq 2 ]
  # on and off take no argument; this stops at the usage error before any store is read
  run sh "$BIN" look on extra
  [ "$status" -eq 2 ]
}

@test "look gained: calls that overlap leave one pane bound, the one in focus" {
  locktool
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"; looksock "$LOOKID3"; looksock "$LOOKID4"
  sh "$BIN" look gained "$LOOKID"
  FAKE_CURL_SLOW="$LOOKID.sock" FAKE_CURL_SLEEP=1 sh "$BIN" look gained "$LOOKID2" 3>&- &
  until_ok '[ "$(head -n 1 "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]'
  sh "$BIN" look gained "$LOOKID3" 3>&- &
  sh "$BIN" look gained "$LOOKID4" 3>&- &
  wait
  [ "$(looklog | wc -l | tr -d ' ')" -eq 7 ]
  [ "$(looklog | head -n 4)" = "$LOOKID rebind(every(1))
$LOOKID unbind(every(1))
$LOOKID2 rebind(every(1))
$LOOKID2 unbind(every(1))" ]
  local f
  f=$(cat "$CLAUDE_PEER_LOOK/focus")
  [ "$f" = "$LOOKID3" ] || [ "$f" = "$LOOKID4" ]
  [ "$(looklog | tail -n 1)" = "$f rebind(every(1))" ]
  [ "$(lookbound)" -eq 1 ]
  [ ! -e "$CLAUDE_PEER_LOOK/unlocked" ]
}

@test "look: a call killed while it holds the lock leaves nothing to break" {
  locktool
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"; looksock "$LOOKID3"
  sh "$BIN" look gained "$LOOKID"
  FAKE_CURL_SLOW="$LOOKID.sock" FAKE_CURL_SLEEP=2 sh "$BIN" look gained "$LOOKID2" 3>&- &
  local pid=$!
  until_ok '[ "$(head -n 1 "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]'
  kill -9 "$pid"
  run --separate-stderr sh "$BIN" look gained "$LOOKID3"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID3" ]
  CLAUDE_PEER_LOOK_WAIT=0 sh "$BIN" look gained "$LOOKID"
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID" ]
  [ ! -e "$CLAUDE_PEER_LOOK/unlocked" ]
}

@test "look: a holder that outlives the wait is passed, and counted" {
  locktool
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"
  lookhold
  CLAUDE_PEER_LOOK_WAIT=1 run --separate-stderr sh "$BIN" look gained "$LOOKID"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/unlocked")" = timeout ]
  CLAUDE_PEER_LOOK_WAIT=1 sh "$BIN" look gained "$LOOKID2"
  [ "$(cat "$CLAUDE_PEER_LOOK/unlocked")" = "timeout
timeout" ]
  kill "$LOOKHOLD"
}

@test "look: with no tool that locks a descriptor it goes ahead and says so once" {
  lookfix; lookcurl; looksock "$LOOKID"; looksock "$LOOKID2"
  local t
  for t in flock lockf; do
    printf '#!/bin/sh\nexit 64\n' >"$BATS_TEST_TMPDIR/curlbin/$t"
    chmod +x "$BATS_TEST_TMPDIR/curlbin/$t"
  done
  run --separate-stderr sh "$BIN" look gained "$LOOKID"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  run --separate-stderr sh "$BIN" look gained "$LOOKID2"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/focus")" = "$LOOKID2" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))
$LOOKID unbind(every(1))
$LOOKID2 rebind(every(1))" ]
  [ "$(cat "$CLAUDE_PEER_LOOK/unlocked")" = notool ]
}

@test "look: a look directory that cannot be written is still exit 0 with no output" {
  lookfix; lookcurl; looksock "$LOOKID"
  chmod 500 "$CLAUDE_PEER_LOOK"
  run --separate-stderr sh "$BIN" look gained "$LOOKID"
  chmod 700 "$CLAUDE_PEER_LOOK"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(looklog)" = "$LOOKID rebind(every(1))" ]
}

# --- look on / off, and the look line of status ---------------------------------
# Every test below points CLAUDE_PEER_PREFS at a fixture plist and CLAUDE_PEER_LOOK at a
# directory of its own: nothing here reads or writes iTerm2's preferences or the real
# look directory. lookprefs also gives profile One a Run Command trigger that is not ours.

lookprefs() {
  stubs
  mkprefs "$BATS_TEST_TMPDIR/prefs.plist"
  addprofiles "$BATS_TEST_TMPDIR/prefs.plist"
  python3 -I - "$BATS_TEST_TMPDIR/prefs.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
pl = plistlib.load(open(p, "rb"))
pl["New Bookmarks"][0]["Triggers"].append({"action": "ScriptTrigger", "regex": "", "parameter": "echo hi"})
plistlib.dump(pl, open(p, "wb"), fmt=plistlib.FMT_XML)
PY
  export CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/prefs.plist"
  CLAUDE_PEER_LOOK=$(mktemp -d /tmp/cpl.XXXXXX)
  export CLAUDE_PEER_LOOK
}
lookline() { sh "$BIN" status | grep '^look:'; }
# lookage <seconds>: make focus that old
lookage() { python3 -I -c 'import os, sys, time; t = time.time() - int(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$CLAUDE_PEER_LOOK/focus" "$1"; }
# looklisten <id>: a socket something accepts (and drops) connections on, until teardown
looklisten() {
  python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)
open(sys.argv[2], "w").close()
while True: s.accept()[0].close()' "$CLAUDE_PEER_LOOK/$1.sock" "$BATS_TEST_TMPDIR/listening" &
  PANES="$PANES $!"
  until_ok '[ -f "$BATS_TEST_TMPDIR/listening" ]'
}

@test "look on: one trigger, exactly this one, in each profile that enters a workgroup, and nowhere else; a second run changes nothing" {
  lookprefs
  echo timeout >"$CLAUDE_PEER_LOOK/unlocked"; : >"$CLAUDE_PEER_LOOK/lock"; echo "$LOOKID" >"$CLAUDE_PEER_LOOK/focus"
  run sh "$BIN" look on
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$output" == *"2 of 2 profiles changed" ]]
  # the stored parameter: one line whose only backslash is the \0 of the changed value
  cat >"$BATS_TEST_TMPDIR/look.cmd" <<'LINE'
g='\0'; p="$HOME/bin/claude-peer"; f="$HOME/.local/state/claude-peer/look/focus"; [ -x "$p" ] || exit 0; o=; [ -r "$f" ] && read -r o <"$f"; [ "$o" = "$g" ] || exec "$p" look gained "$g"
LINE
  python3 -I - "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/look.cmd" <<'PY'
import plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
LINE = open(sys.argv[2]).read().rstrip("\n")
want = {"action": "ScriptTrigger", "matchType": 115, "parameter": LINE,
        "eventParams": {"variableName": "tab.window.currentTab.currentSession.id",
                        "variableValueRegex": "^[0-9A-Fa-f-]{36}$"},
        "disabled": 0, "regex": "", "contentregex": "", "partial": False}
assert LINE.count("\\") == 1, LINE
by = {b["Name"]: b for b in pl["New Bookmarks"]}
for n in ("One", "Two"):
    ours = [t for t in by[n]["Triggers"] if t["action"] == "ScriptTrigger" and "look gained" in t["parameter"]]
    assert ours == [want], ours
assert {"action": "ScriptTrigger", "regex": "", "parameter": "echo hi"} in by["One"]["Triggers"]
assert by["Other"]["Triggers"] == [
    {"action": "iTermEnterWorkgroupTrigger", "regex": "", "parameter": "someone.else"},
    {"action": "iTermExitWorkgroupTrigger", "regex": "", "parameter": ""}], by["Other"]
assert pl["Ponies"] == "sentinel"
PY
  [ "$(cat "$CLAUDE_PEER_LOOK/kind")" = variable ]
  # the files of an earlier run: focus and unlocked start again, lock is never removed
  [ ! -e "$CLAUDE_PEER_LOOK/focus" ]; [ ! -e "$CLAUDE_PEER_LOOK/unlocked" ]; [ -e "$CLAUDE_PEER_LOOK/lock" ]
  cp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/after.plist"
  run sh "$BIN" look on
  [ "$status" -eq 0 ]
  [[ "$output" == *"0 of 2 profiles changed" ]]
  cmp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/after.plist"
}

@test "look on: the parameter has no interpolation, the profile's flag is not written, and the store names \$HOME, never the home directory" {
  lookprefs
  sh "$BIN" look on >/dev/null
  python3 -I - "$CLAUDE_PEER_PREFS" "$HOME" <<'PY'
import plistlib, sys
raw = open(sys.argv[1], "rb").read()
assert sys.argv[2].encode() not in raw
pl = plistlib.loads(raw)
for b in pl["New Bookmarks"]:
    assert "Triggers Use Interpolated Strings" not in b, b["Name"]
    for t in b["Triggers"]:
        assert "\\(" not in t["parameter"], t
PY
}

@test "look off: only its own trigger goes, with the marker; default peers, default builtin and install leave it where it is" {
  lookprefs
  sh "$BIN" look on >/dev/null
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  sh "$BIN" default builtin >/dev/null
  [ "$(grep -c 'look gained' "$CLAUDE_PEER_PREFS")" -eq 2 ]
  echo timeout >"$CLAUDE_PEER_LOOK/unlocked"; echo "$LOOKID" >"$CLAUDE_PEER_LOOK/focus"; : >"$CLAUDE_PEER_LOOK/lock"
  run sh "$BIN" look off
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 of 2 profiles changed" ]]
  no grep -q 'look gained' "$CLAUDE_PEER_PREFS"
  grep -q 'echo hi' "$CLAUDE_PEER_PREFS"
  [ ! -e "$CLAUDE_PEER_LOOK/kind" ]; [ ! -e "$CLAUDE_PEER_LOOK/focus" ]; [ ! -e "$CLAUDE_PEER_LOOK/unlocked" ]
  [ -e "$CLAUDE_PEER_LOOK/lock" ]
  run sh "$BIN" look off
  [[ "$output" == *"0 of 2 profiles changed" ]]
}

@test "look on: sockets nobody answers on go with it, one that answers stays" {
  lookprefs
  looksock "$LOOKID"; looklisten "$LOOKID2"
  sh "$BIN" look on >/dev/null
  [ ! -e "$CLAUDE_PEER_LOOK/$LOOKID.sock" ]; [ -S "$CLAUDE_PEER_LOOK/$LOOKID2.sock" ]
}

@test "look on: refused while iTerm2 runs, with no such profile, or off macOS; nothing written, no marker" {
  lookprefs
  cp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/before.plist"
  FAKE_PROCS=iTerm2 run sh "$BIN" look on
  [ "$status" -eq 1 ]; [[ "$output" == *"quit iTerm2 first"* ]]
  FAKE_OS=Linux run sh "$BIN" look on
  [ "$status" -eq 2 ]; [[ "$output" == *"needs macOS"* ]]
  cmp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/before.plist"
  [ ! -e "$CLAUDE_PEER_LOOK/kind" ]
  mkprefs "$BATS_TEST_TMPDIR/bare.plist"
  CLAUDE_PEER_PREFS="$BATS_TEST_TMPDIR/bare.plist" run sh "$BIN" look on
  [ "$status" -eq 1 ]; [[ "$output" == *"no profile has an Enter Workgroup trigger"* ]]
  [ ! -e "$CLAUDE_PEER_LOOK/kind" ]
}

@test "status: the look line reads off, on, marker without trigger, trigger without marker, and out of date" {
  lookprefs
  [ "$(lookline)" = "look: off" ]
  # marker without any trigger, then without one profile's
  echo variable >"$CLAUDE_PEER_LOOK/kind"
  [ "$(lookline)" = "look: the marker says on but 2 of 2 profiles lack the trigger (iTerm2's Reinstall rewrites triggers) — claude-peer look on (with iTerm2 quit)" ]
  sh "$BIN" look on >/dev/null
  looksock "$LOOKID"; looklisten "$LOOKID2"
  [ "$(lookline)" = "look: on (variable trigger in 2 of 2 profiles); 1 panes listening, 1 stale; last event never" ]
  echo "$LOOKID" >"$CLAUDE_PEER_LOOK/focus"; lookage 10800
  [ "$(lookline)" = "look: on (variable trigger in 2 of 2 profiles); 1 panes listening, 1 stale; last event 3h ago" ]
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import plistlib, sys
p = sys.argv[1]
pl = plistlib.load(open(p, "rb"))
pl["New Bookmarks"][1]["Triggers"] = [t for t in pl["New Bookmarks"][1]["Triggers"] if t["action"] != "ScriptTrigger"]
plistlib.dump(pl, open(p, "wb"), fmt=plistlib.FMT_XML)
PY
  [ "$(lookline)" = "look: the marker says on but 1 of 2 profiles lack the trigger (iTerm2's Reinstall rewrites triggers) — claude-peer look on (with iTerm2 quit)" ]
  sh "$BIN" look on >/dev/null
  rm "$CLAUDE_PEER_LOOK/kind"
  [ "$(lookline)" = "look: 2 profiles carry the trigger but the marker is missing, so no pane listens — claude-peer look on (with iTerm2 quit)" ]
  echo variable >"$CLAUDE_PEER_LOOK/kind"
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import plistlib, sys
p = sys.argv[1]
pl = plistlib.load(open(p, "rb"))
for t in pl["New Bookmarks"][0]["Triggers"]:
    if "look gained" in t["parameter"]:
        t["parameter"] += " # older"
plistlib.dump(pl, open(p, "wb"), fmt=plistlib.FMT_XML)
PY
  [ "$(lookline)" = "look: installed, out of date (this version's trigger differs) — claude-peer look on (with iTerm2 quit)" ]
}

@test "look on: a look directory too long for a socket path is refused with its length, and nothing is written" {
  lookprefs
  cp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/before.plist"
  long=$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 60))
  CLAUDE_PEER_LOOK=$long run sh "$BIN" look on
  [ "$status" -eq 1 ]
  [[ "$output" == *"is ${#long} bytes"*"at most 58"* ]]
  cmp "$CLAUDE_PEER_PREFS" "$BATS_TEST_TMPDIR/before.plist"
  [ ! -e "$long" ]
  # exactly at the limit still installs
  CLAUDE_PEER_LOOK=$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 $((58 - ${#CLAUDE_PEER_LOOK} - 1)))) run sh "$BIN" look on
  [ "$status" -eq 0 ]
}

@test "status: the look line says when the look directory is too long for a socket path" {
  lookprefs
  sh "$BIN" look on >/dev/null
  long=$CLAUDE_PEER_LOOK/$(printf 'a%.0s' $(seq 1 60))
  mkdir "$long"; echo variable >"$long/kind"
  CLAUDE_PEER_LOOK=$long run sh "$BIN" status
  [[ "$output" == *"look: on "*"; socket path too long (the look directory is ${#long} bytes, the limit 58), so no pane listens"* ]]
}

@test "status: warns that CLAUDE_PEER_LOOK moves the panes' sockets but not the trigger's, only while look is on" {
  lookprefs
  run sh "$BIN" status
  [[ "$output" != *"CLAUDE_PEER_LOOK"* ]]
  sh "$BIN" look on >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"warning: CLAUDE_PEER_LOOK is set"* ]]
  run env -u CLAUDE_PEER_LOOK sh "$BIN" status
  [[ "$output" != *"CLAUDE_PEER_LOOK"* ]]
}

@test "status: the look line counts events that passed a held lock, and says when nothing can lock" {
  lookprefs
  sh "$BIN" look on >/dev/null
  base="look: on (variable trigger in 2 of 2 profiles); 0 panes listening, 0 stale; last event never"
  [ "$(lookline)" = "$base" ]
  : >"$CLAUDE_PEER_LOOK/unlocked"
  [ "$(lookline)" = "$base" ]
  printf 'timeout\ntimeout\n' >"$CLAUDE_PEER_LOOK/unlocked"
  [ "$(lookline)" = "$base; 2 events passed a held lock" ]
  echo notool >"$CLAUDE_PEER_LOOK/unlocked"
  [ "$(lookline)" = "$base; events are not serialised (no flock, and no lockf that locks a descriptor)" ]
}

@test "sleeper: a repository name too long for the block is cut, the label never" {
  local long=a-repository-name-of-forty-characters-x
  long=${long}y
  [ "${#long}" -eq 40 ]
  mkdir -p "$BATS_TEST_TMPDIR/$long"
  git -C "$BATS_TEST_TMPDIR/$long" init -q
  git -C "$BATS_TEST_TMPDIR/$long" commit -q --allow-empty -m init
  fzfstub
  git config --global claude-peer.picker fzf
  rm -f "$FAKE_FZF_LOG.calls"
  CLAUDE_PEER_SIZE='40 80' FAKE_FZF_SLEEP=30 pane alpha "$BATS_TEST_TMPDIR/$long"
  until_ok '[ -f "$FAKE_FZF_LOG.calls" ]'
  # 78 wide, 75 of header, 46 beside the figure: `✻ Alpha · ` and 36 of the name
  fzf_header | grep -F '✻ ' | grep -qF "Alpha${ESC}[0m · ${long:0:36}"
  if fzf_header | grep -qF "${long:0:37}"; then return 1; fi
}

@test "sleeper above the list: the figure's lines start at the block's text, then an empty line, then row 1" {
  hellofix
  git config --global claude-peer.picker list
  CLAUDE_PEER_SIZE='40 120' pane alpha
  pane_says alpha "$LISTHINT"
  local out="$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(sed -n 1,9p "$out" | grep -c "^$(printf '%33s' '')")" -eq 9 ]
  [ "$(sed -n 1,9p "$out" | grep -o '▬' | wc -l | tr -d ' ')" -eq 4 ]
  [ -z "$(sed -n 10p "$out")" ]
  sed -n 11p "$out" | grep -q "^$(printf '%31s' '') 1  fresh"
}

@test "sleeper quiet: Esc prints the figure with the quiet hint, no old line, and art --screen prints the same" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  CLAUDE_PEER_SIZE='40 120' FAKE_FZF_RC=130 pane alpha
  pane_says alpha '⏎ picker · c continue · q shell'
  local out="$BATS_TEST_TMPDIR/pane-alpha.out"
  [ "$(grep -o '▬' "$out" | wc -l | tr -d ' ')" -eq 4 ]
  no grep -q 'Alpha: Return picks' "$out"
  [ "$(CLAUDE_PEER_SIZE='40 120' sh "$BIN" art --screen --slot alpha)" = "$(cat "$out")" ]
}

# quiet_erases <size> <lines…>: Esc at that size, then each line typed; prints the output
quiet_erases() {
  local size=$1; shift
  rm -f "$FAKE_FZF_LOG.calls"
  CLAUDE_PEER_SIZE=$size FAKE_FZF_RC=130 pane alpha
  until_ok '[ "$(fzf_calls)" -eq 1 ]'
  sleep 1
  local l
  for l; do typeline alpha "$l"; done
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
}

@test "sleeper quiet: Return, and a mistyped line, erase the quiet block in place first; nothing is erased without it" {
  hellofix
  fzfstub
  git config --global claude-peer.picker fzf
  local out="$BATS_TEST_TMPDIR/pane-alpha.out" erase11="${ESC}[11A"$'\r'"${ESC}[J"
  quiet_erases '40 120' ''
  [ "$(pane_count alpha "$erase11")" -eq 1 ]
  # after the block and its empty line, and the last thing before the stub's second call
  [[ "$(cat "$out")" == *'q shell'*$'\n\n'"$erase11" ]]
  quiet_erases '40 120' x ''
  [ "$(pane_count alpha "$erase11")" -eq 2 ]
  quiet_erases '40 60' ''
  [ "$(pane_count alpha "${ESC}[13A"$'\r'"${ESC}[J")" -eq 1 ]
  quiet_erases '' ''
  no grep -qE "${ESC}\[[0-9]+A" "$out"
  git config --global claude-peer.art false
  quiet_erases '40 120' ''
  no grep -qE "${ESC}\[[0-9]+A" "$out"
}

# hermes_banner [body]: an installed Hermes whose banner holds a small invented
# figure (never the real one), in the shape Hermes writes it: rich colour tags,
# one triple-quoted string. With an argument, that is the file instead.
hermes_banner() {
  local d=$HOME/.hermes/hermes-agent/hermes_cli
  mkdir -p "$d"
  if [ $# -gt 0 ]; then printf '%s' "$1" >"$d/banner.py"; return; fi
  printf '%s\n' 'OTHER = """x"""' \
    'HERMES_CADUCEUS = """[#CD7F32]⢀⣿⡀[/]' \
    "[bold]⣿⣿⣿⣿[/]"$'\033[31m' \
    '⠈⣿⠁"""' 'def f(): pass' >"$d/banner.py"
}

plain() { sed $'s/\033\\[[0-9;?]*[A-Za-z]//g'; }

@test "art --hermes: the installed figure, tags and control bytes gone, dark bronze, the waiting line" {
  hermes_banner
  run --separate-stderr sh "$BIN" art --hermes --truecolor
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | plain)" = "$(printf '  %s\n' '⢀⣿⡀' '⣿⣿⣿⣿' '⠈⣿⠁'; echo; printf '  waiting · ⏎ to start Hermes · q for a shell')" ]
  [[ "$output" == *'38;2;150;92;36'* ]]
  [[ "$output" != *'255;214;150'* ]]
  [[ "$output" != *$'\033[31m'* ]]
  [[ "$output" != *[Zz]* ]]
}

@test "art --hermes --at: the band's centre is the shine; --256 draws in 256 colours only" {
  hermes_banner
  run sh "$BIN" art --hermes --truecolor --at 6
  [[ "$output" == *'38;2;255;214;150m⢀'* ]]
  run sh "$BIN" art --hermes --256 --at 6
  [ "$status" -eq 0 ]
  [[ "$output" != *'38;2;'* ]]
  [[ "$output" == *'38;5;'* ]]
}

@test "art --hermes: no Hermes, no figure in it, or an empty one is status 3 and prints nothing" {
  run --separate-stderr sh "$BIN" art --hermes
  [ "$status" -eq 3 ] && [ -z "$output" ] && [ -z "$stderr" ]
  hermes_banner 'BANNER = """x"""'
  run --separate-stderr sh "$BIN" art --hermes
  [ "$status" -eq 3 ] && [ -z "$output" ] && [ -z "$stderr" ]
  hermes_banner 'HERMES_CADUCEUS = """[gold][/]
"""'
  run --separate-stderr sh "$BIN" art --hermes
  [ "$status" -eq 3 ] && [ -z "$output" ] && [ -z "$stderr" ]
}

@test "art --hermes --wait: off a terminal it is status 3 and silent" {
  hermes_banner
  run --separate-stderr sh "$BIN" art --hermes --wait </dev/null
  [ "$status" -eq 3 ] && [ -z "$output" ] && [ -z "$stderr" ]
}

# --- hand-offs: start --handoff, claim lines 8-10, the claim verb, log idle -------

NOTE_END='A report left only in this pane reaches nobody.'

@test "start --handoff: the prompt gains the note, the claim ends handoff, the pid and the session id" {
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb run sh "$BIN" start alpha --handoff fix thing
  [ "$status" -eq 0 ]
  [ "$output" = "alpha"$'\t'"$REPO/.claude/worktrees/alpha"$'\t'"started"$'\t'"proj-alpha" ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  last=$(cat "$BATS_TEST_TMPDIR/last")
  [[ "$last" == "fix thing"$'\n\n'"Hand-off from Lead. "*"$NOTE_END" ]]
  [[ "$last" == *'${XDG_STATE_HOME:-$HOME/.local/state}/claude-reports/proj/ '* ]]
  for h in Asked State Decided Learned Open Session; do [[ "$last" == *"$h"* ]]; done
  [[ "$last" != *peer-lifetime.md* ]]
  [[ "$last" == *'Open: what is unfinished'* ]]
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(wc -l <"$cl" | tr -d ' ')" -eq 10 ]
  [ "$(sed -n '8,10p' "$cl" | tr '\n' ' ')" = "handoff 4242 aaaa-bbbb " ]
}

@test "start --handoff: the note points at peer-lifetime.md when that topic is deployed, and then skips the meanings" {
  mkdir -p "$HOME/.claude-shared/topics"
  : >"$HOME/.claude-shared/topics/peer-lifetime.md"
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb run sh "$BIN" start alpha --handoff fix thing
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  last=$(cat "$BATS_TEST_TMPDIR/last")
  [[ "$last" == *"~/.claude-shared/topics/peer-lifetime.md says what goes under each"* ]]
  for h in Asked State Decided Learned Open Session; do [[ "$last" == *"$h"* ]]; done
  [[ "$last" != *'Open: what is unfinished'* ]]
  [[ "$last" == *"$NOTE_END" ]]
}

@test "start without --handoff: the prompt is untouched, the claim ends - pid sid, and stderr says nobody is told" {
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb run sh "$BIN" start alpha fix thing
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "claude-peer: not a hand-off: nobody is told when Alpha finishes (--handoff)" ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [ "$(cat "$BATS_TEST_TMPDIR/last")" = "fix thing" ]
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  [ "$(sed -n '8,10p' "$cl" | tr '\n' ' ')" = "- 4242 aaaa-bbbb " ]
}

@test "start: a Return start in the pane writes - - - and no hand-off line" {
  FAKE_SHELL_SLEEP=2 pane alpha
  press alpha ''
  wait_claim "$REPO/.claude/worktrees/alpha"
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  until_ok '[ "$(wc -l <"'"$cl"'" | tr -d " ")" -eq 10 ]'
  [ "$(sed -n '8,10p' "$cl" | tr '\n' ' ')" = "- - - " ]
  ! grep -q 'not a hand-off' "$BATS_TEST_TMPDIR/pane-alpha.out" || { echo "a Return start warned"; false; }
}

@test "start --handoff: no words, from a peer, or without CLAUDE_PID is 2, and none wakes the pane" {
  pane alpha
  CLAUDE_PID=4242 run sh "$BIN" start alpha --handoff
  [ "$status" -eq 2 ]
  [[ "$output" == *"--handoff needs something to hand over"* ]]
  CLAUDE_PID=4242 CLAUDE_PEER_WORKTREE=/x run sh "$BIN" start alpha --handoff fix
  [ "$status" -eq 2 ]
  [[ "$output" == *"--handoff is Lead's; a peer tells Lead with claude-peer log"* ]]
  run sh "$BIN" start alpha --handoff fix
  [ "$status" -eq 2 ]
  [[ "$output" == *"--handoff needs a Claude session to tell; run it from one"* ]]
  CLAUDE_PID=x run sh "$BIN" start alpha --handoff fix
  [ "$status" -eq 2 ]
  [ "$(shell_runs)" -eq 0 ]
  [ "$(sh "$BIN" slots | cut -f2)" = waiting ]
  [ ! -e "$REPO/.git/claude-peer.wait/alpha.$LAST_PANE.start" ]
}

@test "start --handoff: a pane of protocol 2 is 4, and still starts for --context" {
  hellofix
  FAKE_SHELL_SLEEP=2 pane alpha
  printf '%s\n2\n' "$REPO" >"$REPO/.git/claude-peer.wait/alpha.$LAST_PANE"
  CLAUDE_PID=4242 run sh "$BIN" start alpha --handoff fix it
  [ "$status" -eq 4 ]
  [[ "$output" == *"the waiting pane (pid $LAST_PANE) predates hand-offs; reopen its tab"* ]]
  [ "$(shell_runs)" -eq 0 ]
  run sh "$BIN" start alpha --context say World
  [ "$status" -eq 0 ]
}

@test "start --context --handoff: the note follows the substituted body" {
  hellofix
  FAKE_SHELL_SLEEP=2 FAKE_SHELL_LAST="$BATS_TEST_TMPDIR/last" pane alpha
  CLAUDE_PID=4242 run sh "$BIN" start alpha --context say --handoff World
  [ "$status" -eq 0 ]
  until_ok '[ -s "$BATS_TEST_TMPDIR/last.n" ]'
  [[ "$(cat "$BATS_TEST_TMPDIR/last")" == "Say: World!"$'\n\n'"Hand-off from Lead. "*"$NOTE_END" ]]
}

@test "claim: ten rows for a hand-off, - for a seven-line claim, exit 1 for a waiting slot; peers keeps four columns" {
  slot_wt alpha Alpha
  cl=$(claim_of "$REPO/.claude/worktrees/alpha")
  printf 'Lead\n-\nfix\n1700000000\nhandoff\n4242\naaaa-bbbb\n' >>"$cl"
  run sh "$BIN" claim "$REPO/.claude/worktrees/alpha"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 10 ]
  [ "${lines[1]}" = "leader"$'\t'"$REPO" ]
  [ "${lines[7]}" = "handoff"$'\t'"handoff" ]
  [ "${lines[9]}" = "lead-sid"$'\t'"aaaa-bbbb" ]
  printf '%s\n%s\nAlpha\nLead\n-\nfix\n1700000000\n' "$$" "$REPO" >"$cl"
  run sh "$BIN" claim "$REPO/.claude/worktrees/alpha"
  [ "$(printf '%s\n' "$output" | sed -n '8,10p' | cut -f2 | tr '\n' ' ')" = "- - - " ]
  run sh "$BIN" peers
  [ "$(printf '%s' "$output" | awk -F'\t' '{ print NF }')" -eq 4 ]
  pane beta
  run sh "$BIN" claim "$REPO/.claude/worktrees/beta"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "log idle: once per turn without a done, with the leader, pid and session id passed to postbox" {
  pb_stub; slot_wt alpha Alpha; slot_wt beta Beta
  printf 'Lead\n-\nfix\n%s\nhandoff\n4242\naaaa-bbbb\n' "$(($(date +%s) - 125))" >>"$(claim_of "$REPO/.claude/worktrees/alpha")"
  cd "$REPO/.claude/worktrees/alpha"
  sh "$BIN" log idle said-this; pb_wait 1
  [ "$(grep -c . "$REPO/$LOG")" -eq 1 ]
  [ "$(cut -f2,3,4 "$REPO/$LOG")" = "Alpha"$'\t'"idle"$'\t'"Alpha stopped after 2m without logging done: said-this" ]
  [ "$(cat "$PB_CALLS")" = "lead-news $REPO 4242 aaaa-bbbb" ]
  sleep 1
  sh "$BIN" log done x; pb_wait 2
  sh "$BIN" log idle; sleep 0.5
  [ "$(grep -c . "$REPO/$LOG")" -eq 2 ]
  [ "$(grep -c . "$PB_CALLS")" -eq 2 ]
  sleep 1
  sh "$BIN" log idle; pb_wait 3
  [ "$(cut -f3 "$REPO/$LOG" | tail -n 1)" = idle ]
  cd "$REPO/.claude/worktrees/beta"
  sh "$BIN" log idle
  [ "$(grep -c . "$REPO/$LOG")" -eq 3 ]
  cd "$REPO"
  sh "$BIN" log --as Alpha idle text
  [ "$(tail -n 1 "$REPO/$LOG" | cut -f2,3,4)" = "Alpha"$'\t'"idle"$'\t'"text" ]
  run sh "$BIN" log --as Alpha idle
  [ "$status" -eq 2 ]
}

@test "log idle: the turn mark goes when the session ends" {
  FAKE_SHELL_SLEEP=2 pane alpha
  CLAUDE_PID=4242 sh "$BIN" start alpha --handoff fix >/dev/null
  ( cd "$REPO/.claude/worktrees/alpha" && sh "$BIN" log idle )
  tf="$(git -C "$REPO/.claude/worktrees/alpha" rev-parse --absolute-git-dir)/claude-peer.turn"
  [ -s "$tf" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ ! -e "$tf" ]
}

# --- how a handed-over session ended: gone, or end (stopped by …) -----------------

stopmark() { echo "$(git -C "$REPO/.claude/worktrees/alpha" rev-parse --absolute-git-dir)/claude-peer.stop"; }

@test "gone: a hand-off that ends by itself logs gone, closes its claims and tells Lead with both ids" {
  pb_stub
  FAKE_SHELL_SLEEP=1 pane alpha
  sh "$BIN" log --as Alpha claim fixing -- some/file >/dev/null
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb sh "$BIN" start alpha --handoff the task >/dev/null
  until_ok 'grep -q "	gone	" "$REPO/$LOG"'
  [[ "$(grep "	gone	" "$REPO/$LOG" | cut -f2,3,4)" =~ ^Alpha$'\t'gone$'\t'Alpha\ ended\ after\ [0-9]+s\ \(the\ task\)$ ]]
  ! grep -q "	end	" "$REPO/$LOG" || { echo "a hand-off logged end"; false; }
  pb_wait 2   # the fixture's own claim is one call
  [ "$(grep -cx "lead-news $REPO 4242 aaaa-bbbb" "$PB_CALLS")" -eq 1 ]
  ! sh "$BIN" log show | grep -q "	Alpha	claim	" || { echo "gone left Alpha's claim open"; false; }
}

@test "gone: stop on a hand-off logs end (stopped by Lead), tells nobody, and leaves no mark" {
  pb_stub
  cfg=$BATS_TEST_TMPDIR/cfg; mkdir -p "$cfg/sessions"; export CLAUDE_CONFIG_DIR=$cfg
  FAKE_SHELL_SLEEP=30 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  CLAUDE_PID=4242 sh "$BIN" start alpha --handoff the task >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  sp=$(cat "$BATS_TEST_TMPDIR/shpid")
  printf '{"pid": %s, "status": "idle"}\n' "$sp" >"$cfg/sessions/$sp.json"
  run sh "$BIN" stop alpha
  [ "$status" -eq 0 ]
  until_ok 'grep -q "	end	" "$REPO/$LOG"'
  [[ "$(grep "	end	" "$REPO/$LOG" | cut -f4)" == *"(the task) (stopped by Lead)" ]]
  ! grep -q "	gone	" "$REPO/$LOG" || { echo "a stopped hand-off logged gone"; false; }
  sleep 0.5
  ! grep -q lead-news "$PB_CALLS" 2>/dev/null || { echo "a requested stop told Lead"; false; }
  [ ! -e "$(stopmark)" ]
}

@test "gone: a plain session ends with the plain end line and no call, whatever stale mark was left" {
  pb_stub
  FAKE_SHELL_SLEEP=1 pane alpha
  git -C "$REPO" worktree add -q --detach "$REPO/.claude/worktrees/alpha" HEAD
  echo Ghost >"$(stopmark)"
  sh "$BIN" start alpha the task >/dev/null
  until_ok 'grep -q "	end	" "$REPO/$LOG"'
  [[ "$(grep "	end	" "$REPO/$LOG" | cut -f4)" =~ ^Alpha\ ended\ after\ [0-9]+s\ \(the\ task\)$ ]]
  sleep 0.5
  [ ! -e "$PB_CALLS" ]
}

@test "gone: a stop that times out leaves no mark" {
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/empty CLAUDE_PEER_STOP_WAIT=1
  FAKE_SHELL_NOTERM=1 FAKE_SHELL_SLEEP=6 FAKE_SHELL_PID="$BATS_TEST_TMPDIR/shpid" pane alpha
  sh "$BIN" start alpha >/dev/null
  until_ok '[ -s "$BATS_TEST_TMPDIR/shpid" ]'
  run sh "$BIN" stop alpha --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not exit within 1s"* ]]
  [ ! -e "$(stopmark)" ]
}

@test "start --handoff starts the stall clock with the leader, worktree, pane pid and both ids; not when off or plain" {
  pb_stub
  FAKE_SHELL_SLEEP=3 pane alpha
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb sh "$BIN" start alpha --handoff fix >/dev/null
  pb_wait 1
  [ "$(grep handoff-check "$PB_CALLS")" = "handoff-check $REPO $REPO/.claude/worktrees/alpha $LAST_PANE 4242 aaaa-bbbb" ]
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  : >"$PB_CALLS"
  git config claude-peer.stall-minutes 0
  CLAUDE_PID=4242 sh "$BIN" start alpha --handoff fix >/dev/null
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git config --unset claude-peer.stall-minutes
  CLAUDE_PID=4242 sh "$BIN" start alpha fix >/dev/null 2>&1
  sleep 0.5
  ! grep -q handoff-check "$PB_CALLS" || { echo "a clock started when off or plain"; false; }
}

@test "name: a slot is <repo>-<slot>; lead is <repo>-lead, <repo>-<worktree>-lead in a linked worktree; outside a repository 1" {
  run sh "$BIN" name alpha
  [ "$output" = proj-alpha ]
  run sh "$BIN" name lead
  [ "$output" = proj-lead ]
  git worktree add -q --detach "$REPO/.claude/worktrees/feat-a" HEAD
  run sh "$BIN" name lead "$REPO/.claude/worktrees/feat-a"
  [ "$output" = proj-feat-a-lead ]
  mkdir "$BATS_TEST_TMPDIR/norepo"
  run sh "$BIN" name lead "$BATS_TEST_TMPDIR/norepo"
  [ "$status" -eq 1 ]
}

@test "name: lead, claude, hermes, agy and codex are not slots, for run, start or a branch called lead" {
  for w in lead claude hermes agy codex; do
    run sh "$BIN" run --as "$w"
    [ "$status" -eq 1 ]
    [[ "$output" == *"'$w' is not a slot name"* ]]
    run sh "$BIN" start "$w" x
    [ "$status" -eq 1 ]
    [[ "$output" == *"'$w' is not a slot name"* ]]
  done
  run sh "$BIN" run lead
  [ "$status" -eq 1 ]
  [[ "$output" == *"lead is Lead's name"* ]]
}

@test "run: a branch named agy or codex is refused, nothing made: it is the agent pane's worktree" {
  for b in agy codex; do
    run sh "$BIN" run "$b"
    [ "$status" -eq 1 ]
    [ "$output" = "claude-peer: '$b' is not a branch a peer can run on: $b is an agent pane's worktree" ]
    no git show-ref --verify -q "refs/heads/$b"
  done
  [ ! -e "$REPO/.claude" ]
}

# --- overlays ----------------------------------------------------------------------
# An overlay is a ~/.config/chezmoi/<name>.toml (other than chezmoi.toml) whose
# `chezmoi --config <cfg> source-path` is a git repository. A chezmoi stub answers
# from <cfg>.src, so nothing reads the real configs; fixtures are invented.

# overlay_stub: a chezmoi stub first on PATH. `--config <cfg> source-path` prints
# the content of <cfg>.src, a bare `source-path` prints $FAKE_CHEZMOI_SOURCE,
# $FAKE_CHEZMOI_FAIL makes every call fail; each call is logged.
overlay_stub() {
  cat >"$BATS_TEST_TMPDIR/bin/chezmoi" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$BATS_TEST_TMPDIR/chezmoi.log"
[ -z "${FAKE_CHEZMOI_FAIL-}" ] || exit 1
case " $* " in
  *" source-path "*)
    cfg=
    while [ $# -gt 0 ]; do
      [ "$1" = --config ] && cfg=$2
      shift
    done
    if [ -n "$cfg" ]; then cat "$cfg.src" 2>/dev/null
    elif [ -n "${FAKE_CHEZMOI_SOURCE-}" ]; then printf '%s\n' "$FAKE_CHEZMOI_SOURCE"
    fi
    exit 0;;
esac
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/chezmoi"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

# overlay_cfg <file> <dir>: ~/.config/chezmoi/<file>, whose source is <dir>
overlay_cfg() {
  mkdir -p "$HOME/.config/chezmoi"
  : >"$HOME/.config/chezmoi/$1"
  printf '%s\n' "$2" >"$HOME/.config/chezmoi/$1.src"
}

# overlay_repo <name>: a repository with one commit under the test directory; prints its physical path
overlay_repo() {
  mkdir -p "$BATS_TEST_TMPDIR/$1"
  git -C "$BATS_TEST_TMPDIR/$1" init -q
  git -C "$BATS_TEST_TMPDIR/$1" commit -q --allow-empty -m initial
  ( cd "$BATS_TEST_TMPDIR/$1" && pwd -P )
}

# ov_busy <repo> <leader>: a live claim in a linked worktree of <repo> and a live wait file, both led from <leader>
ov_busy() {
  git -C "$1" worktree add -q --detach "$1/.claude/worktrees/alpha"
  sleep 60 & OV_CLAIM=$!
  sleep 60 & OV_WAIT=$!
  PANES="$PANES $OV_CLAIM $OV_WAIT"
  if [ "${3-}" != wait-only ]; then
    printf '%s\n%s\nAlpha\n' "$OV_CLAIM" "$2" >"$(git -C "$1/.claude/worktrees/alpha" rev-parse --absolute-git-dir)/claude-peer.claim"
  fi
  mkdir -p "$1/.git/claude-peer.wait"
  printf '%s\n' "$2" >"$1/.git/claude-peer.wait/beta.$OV_WAIT"
}

@test "overlays: none configured prints nothing and never runs chezmoi" {
  overlay_stub
  run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # chezmoi.toml alone is no overlay either
  OV1=$(overlay_repo ov1)
  overlay_cfg chezmoi.toml "$OV1"
  run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  [ ! -e "$BATS_TEST_TMPDIR/chezmoi.log" ]
}

@test "overlays: one overlay is a row, idle; chezmoi.toml is never a row" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg chezmoi.toml "$OV1"
  overlay_cfg fake1.toml "$OV1"
  run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"idle"$'\t'"-"$'\t'"-" ]
  [ -z "$stderr" ]
  ! grep -qF "chezmoi.toml" "$BATS_TEST_TMPDIR/chezmoi.log" || { echo "chezmoi.toml was asked"; false; }
}

@test "overlays: two overlays list in name order, by C order not the locale's" {
  overlay_stub
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg fake_a.toml "$OV1"
  overlay_cfg fake-b.toml "$OV2"
  # A locale that sorts '-' after '_', so C order is what decides; skip where
  # none is installed (Rocky's minimal container has none).
  loc=$(locale -a 2>/dev/null | grep -ixE 'en_US\.utf-?8' | head -n 1)
  [ -n "$loc" ] || skip "no en_US UTF-8 locale installed"
  LC_ALL=$loc run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1 | paste -sd' ' -)" = "fake-b fake_a" ]
  [ "$(printf '%s\n' "$output" | cut -f2 | paste -sd' ' -)" = "$OV2 $OV1" ]
  [ -z "$stderr" ]
}

@test "overlays: a config name becomes a label name" {
  overlay_stub
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg Fake.Two.toml "$OV1"
  overlay_cfg 9x.toml "$OV2"
  run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1 | paste -sd' ' -)" = "fake-two o-9x" ]
}

@test "overlays: a linked worktree as the source resolves to its main checkout" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  git -C "$OV1" worktree add -q --detach "$BATS_TEST_TMPDIR/ov1-linked"
  overlay_cfg fake1.toml "$BATS_TEST_TMPDIR/ov1-linked/"
  run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f2)" = "$OV1" ]
}

@test "overlays: a candidate that cannot be one is named on stderr and left out" {
  overlay_stub
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2); OV3=$(overlay_repo ov3); OV4=$(overlay_repo ov4)
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  overlay_cfg fake1.toml "$OV1"
  overlay_cfg fake1b.toml "$OV1"
  overlay_cfg fake2.toml "$BATS_TEST_TMPDIR/missing"
  overlay_cfg fake3.toml "$BATS_TEST_TMPDIR/plain"
  overlay_cfg fake4.toml "$OV2"
  overlay_cfg Fake.Five.toml "$OV3"
  overlay_cfg fake-five.toml "$OV4"
  : >"$HOME/.config/chezmoi/fake6.toml"
  FAKE_CHEZMOI_SOURCE="$OV2" run --separate-stderr sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1,2 | paste -sd' ' -)" = "$(printf 'fake-five\t%s fake1\t%s' "$OV3" "$OV1")" ]
  [ "$(printf '%s\n' "$stderr" | wc -l | tr -d ' ')" -eq 6 ]
  [[ "$stderr" == *"claude-peer: overlay config fake1b.toml: same repository as fake1.toml; skipped"* ]]
  [[ "$stderr" == *"claude-peer: overlay config fake2.toml: chezmoi names no source directory; skipped"* ]]
  [[ "$stderr" == *"claude-peer: overlay config fake3.toml: $BATS_TEST_TMPDIR/plain is not inside a non-bare git repository; skipped"* ]]
  [[ "$stderr" == *"claude-peer: overlay config fake4.toml: its source is the public source; skipped"* ]]
  [[ "$stderr" == *"claude-peer: overlay config fake-five.toml: the name 'fake-five' is already taken by Fake.Five.toml; skipped"* ]]
  [[ "$stderr" == *"claude-peer: overlay config fake6.toml: chezmoi names no source directory; skipped"* ]]
}

@test "overlays: candidates without chezmoi on PATH are one line and no rows" {
  local d="$BATS_TEST_TMPDIR/minimal" t
  mkdir -p "$d"
  for t in git sort tr awk sed cut uname; do ln -s "$(command -v $t)" "$d/$t"; done
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  run --separate-stderr env PATH="$d" /bin/sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-peer: chezmoi is not on PATH; overlays cannot be resolved" ]
}

@test "overlays: a pane of another repository's tab makes the state waiting or running" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  ov_busy "$OV1" "$REPO" wait-only
  run sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"waiting"$'\t'"$REPO"$'\t'"$OV_WAIT" ]
  # a live claim beats a wait file
  printf '%s\n%s\nAlpha\n' "$OV_CLAIM" "$REPO" >"$(git -C "$OV1/.claude/worktrees/alpha" rev-parse --absolute-git-dir)/claude-peer.claim"
  run sh "$BIN" overlays
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"running"$'\t'"$REPO"$'\t'"$OV_CLAIM" ]
}

@test "overlays: a pane led from inside the overlay itself leaves it idle" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  mkdir -p "$OV1/sub"
  ov_busy "$OV1" "$OV1/sub"
  run sh "$BIN" overlays
  [ "$status" -eq 0 ]
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"idle"$'\t'"-"$'\t'"-" ]
  printf '%s\n' "$OV1" >"$OV1/.git/claude-peer.wait/beta.$OV_WAIT"
  run sh "$BIN" overlays
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"idle"$'\t'"-"$'\t'"-" ]
}

@test "overlays: arguments are usage, exit 2" {
  # an unknown verb is exit 2 as well, so the verb must also be known
  run sh "$BIN" overlays extra
  [ "$status" -eq 2 ]
  [[ "$output" != *"unknown command"* ]]
  [[ "$output" == *"Usage: claude-peer"* ]]
}

# opane <name> <root> [<leader dir> [<tag>]]: a waiting `overlay <name>` pane started in
# <leader dir> (default $REPO), waiting on the wait file in the OVERLAY's git directory;
# its terminal is the FIFO tty-<tag> (tag defaults to the name)
opane() {
  local n=$1 r=$2 d=${3:-$REPO} t=${4:-$1}
  local tty=$BATS_TEST_TMPDIR/tty-$t
  [ -p "$tty" ] || mkfifo "$tty"
  ( cd "$d" && export CLAUDE_PEER_TTY="$tty" &&
    exec sh "$BIN" overlay "$n" >"$BATS_TEST_TMPDIR/pane-$t.out" 2>&1 3>&- ) &
  LAST_PANE=$!
  PANES="$PANES $LAST_PANE"
  until_ok "[ -s '$r/.git/claude-peer.wait/overlay.$LAST_PANE' ]"
}

# obg <arg> <tag>: `overlay <arg>` in the background from $REPO, output in bg-<tag>.out, then
# wait for the plain shell (a version that wrongly makes it a waiting pane must fail the
# test, not hang it)
obg() {
  ( cd "$REPO" && exec sh "$BIN" overlay "$1" >"$BATS_TEST_TMPDIR/bg-$2.out" 2>&1 3>&- ) &
  PANES="$PANES $!"
  until_ok "grep -q '^args=-i\$' '$BATS_TEST_TMPDIR/bg-$2.out'"
}

@test "overlay: a waiting pane stands in the overlay and leaves the leader's repository alone" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  opane fake1 "$OV1"
  [ "$(sed -n 1p "$OV1/.git/claude-peer.wait/overlay.$LAST_PANE")" = "$REPO" ]
  [ ! -e "$OV1/.claude/worktrees/overlay" ]
  [ -z "$(find "$OV1/.git" -name 'claude-peer.claim' -o -name 'claude-peer.lock')" ]
  [ ! -e "$REPO/.claude" ]
  [ -z "$(find "$REPO/.git" -name 'claude-peer.*')" ]
  [ "$(shell_runs)" -eq 0 ]
  until_ok 'grep -q "^Fake1: Return starts a Claude here, c continues the last session, q leaves a shell$" "$BATS_TEST_TMPDIR/pane-fake1.out"'
  run sh "$BIN" overlays
  [ "$output" = "fake1"$'\t'"$OV1"$'\t'"waiting"$'\t'"$REPO"$'\t'"$LAST_PANE" ]
}

@test "overlay: Return starts a session in the overlay's own slot, claimed for the leader" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  FAKE_SHELL_SLEEP=3 opane fake1 "$OV1"
  press fake1 ''
  until_ok 'grep -q "pwd=$OV1/.claude/worktrees/overlay args=.*claude-peer ov1-overlay\$" "$FAKE_SHELL_LOG"'
  local c; c=$(claim_of "$OV1/.claude/worktrees/overlay")
  [ "$(sed -n 2p "$c")" = "$REPO" ]
  [ "$(sed -n 3p "$c")" = "Overlay" ]
  [ "$(grep -cxF '**/.claude/worktrees/' "$OV1/.git/info/exclude")" -eq 1 ]
  [ ! -e "$REPO/.claude" ]
  [ -z "$(find "$REPO/.git" -name 'claude-peer.*')" ]
  grep -qx "Overlay" "$BATS_TEST_TMPDIR/pane-fake1.out"
}

@test "overlay: a new worktree is detached at origin/HEAD when the overlay has one" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  git clone -q --bare "$OV1" "$BATS_TEST_TMPDIR/ov1-remote.git"
  git -C "$OV1" remote add origin "$BATS_TEST_TMPDIR/ov1-remote.git"
  git -C "$OV1" fetch -q origin
  git -C "$OV1" remote set-head origin -a >/dev/null
  git -C "$OV1" commit -q --allow-empty -m 'local only'
  FAKE_SHELL_SLEEP=2 opane fake1 "$OV1"
  press fake1 ''
  until_ok 'grep -q "claude-peer ov1-overlay\$" "$FAKE_SHELL_LOG"'
  no git -C "$OV1/.claude/worktrees/overlay" symbolic-ref -q HEAD
  [ "$(git -C "$OV1/.claude/worktrees/overlay" rev-parse HEAD)" = "$(git -C "$OV1" rev-parse origin/HEAD)" ]
  [ "$(git -C "$OV1" rev-parse HEAD)" != "$(git -C "$OV1" rev-parse origin/HEAD)" ]
}

@test "overlay: a slot left on a branch with a dirty file is reused untouched" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  git -C "$OV1" worktree add -q -b side "$OV1/.claude/worktrees/overlay"
  echo edit >"$OV1/.claude/worktrees/overlay/scratch.txt"
  git -C "$OV1/.claude/worktrees/overlay" add scratch.txt
  FAKE_SHELL_SLEEP=2 opane fake1 "$OV1"
  press fake1 ''
  until_ok 'grep -q "pwd=$OV1/.claude/worktrees/overlay args=.*claude-peer ov1-overlay\$" "$FAKE_SHELL_LOG"'
  [ "$(git -C "$OV1/.claude/worktrees/overlay" symbolic-ref --short HEAD)" = side ]
  [ "$(git -C "$OV1/.claude/worktrees/overlay" status --porcelain)" = "A  scratch.txt" ]
}

@test "overlay: a second leader's pane takes the overlay's pool and says the first is in use" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  git -C "$OV1" config claude-peer.pane-max 0
  mkdir "$REPO/sub"
  FAKE_SHELL_SLEEP=4 opane fake1 "$OV1" "$REPO" a
  press a ''
  until_ok 'grep -q "claude-peer ov1-overlay\$" "$FAKE_SHELL_LOG"'
  FAKE_SHELL_SLEEP=2 opane fake1 "$OV1" "$REPO/sub" b
  press b ''
  until_ok 'grep -q "claude-peer ov1-epsilon\$" "$FAKE_SHELL_LOG"'
  grep -qF "Epsilon (this pane's Fake1 is in use by the peers of $REPO)" "$BATS_TEST_TMPDIR/pane-b.out"
}

@test "overlay: an unknown name, and an overlay deleted after listing, are one line and a plain shell" {
  overlay_stub
  OV1=$(overlay_repo ov1)
  overlay_cfg fake1.toml "$OV1"
  run sh "$BIN" overlay nope
  [ "$status" -eq 0 ]
  [[ "$output" == "claude-peer: no overlay 'nope' on this machine (claude-peer overlays lists them; a changed set needs claude-peer install with iTerm2 quit); plain shell"$'\n'"pwd=$REPO"$'\n'* ]]
  [[ "$output" == *"args=-i" ]]
  run sh "$BIN" overlay 2
  [[ "$output" == *"no overlay pane 2 is installed on this machine"* ]]
  rm -rf "$OV1"
  run sh "$BIN" overlay fake1
  [ "$status" -eq 0 ]
  [[ "$output" == *"no overlay 'fake1' on this machine"* ]]
  [[ "$output" == *"pwd=$REPO"$'\n'* ]]
  [[ "$output" == *"args=-i" ]]
}

@test "overlay: no argument or two is usage, exit 2" {
  run sh "$BIN" overlay
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage: claude-peer"* ]]
  [[ "$output" != *"unknown command"* ]]
  run sh "$BIN" overlay fake1 fake2
  [ "$status" -eq 2 ]
}

@test "overlay: CLAUDE_PROFILE is unset for the session, and a number reaches the pane install wrote" {
  overlay_stub
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg fake_a.toml "$OV1"
  overlay_cfg fake-b.toml "$OV2"
  cat >"$BATS_TEST_TMPDIR/bin/profshell" <<'STUB'
#!/bin/sh
echo "pwd=$PWD profile=${CLAUDE_PROFILE-unset}" >>"$FAKE_SHELL_LOG"
sleep 1
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/profshell"
  export SHELL="$BATS_TEST_TMPDIR/bin/profshell"
  export CLAUDE_PROFILE=x
  # rows sort fake-b, fake_a; the state file says pane 1 is fake-b
  mkdir -p "$XDG_STATE_HOME/claude-peer"
  printf 'fake-b fake_a\n' >"$XDG_STATE_HOME/claude-peer/overlays"
  opane 1 "$OV2" "$REPO" one
  press one ''
  until_ok 'grep -q "^pwd=$OV2/.claude/worktrees/overlay profile=unset\$" "$FAKE_SHELL_LOG"'
  grep -q "^Fake-b: Return" "$BATS_TEST_TMPDIR/pane-one.out"
}

@test "overlay: a number is the pane install wrote, by the state file, not the row of overlays now" {
  overlay_stub
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg fake_a.toml "$OV1"
  overlay_cfg fake-b.toml "$OV2"
  mkdir -p "$XDG_STATE_HOME/claude-peer"
  printf 'fake_a\n' >"$XDG_STATE_HOME/claude-peer/overlays"
  # row 1 of `overlays` is fake-b; the pane install wrote as 1 is fake_a
  opane 1 "$OV1"
  # the pane writes its wait file before its first line
  until_ok 'grep -q "^Fake_a: Return" "$BATS_TEST_TMPDIR/pane-1.out"'
  [ ! -e "$OV2/.git/claude-peer.wait" ]
}

@test "overlay: a number with no pane behind it is one line and a plain shell" {
  overlay_stub
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  local f="$XDG_STATE_HOME/claude-peer/overlays" m
  obg 1 nofile
  mkdir -p "${f%/*}"
  printf 'fake1\n' >"$f"
  obg 2 past
  obg 0 zero
  for m in "nofile 1" "past 2" "zero 0"; do
    [ "$(sed -n 1p "$BATS_TEST_TMPDIR/bg-${m% *}.out")" = "claude-peer: no overlay pane ${m#* } is installed on this machine (claude-peer status says what is; claude-peer install with iTerm2 quit writes them); plain shell" ]
    grep -qx "pwd=$REPO" "$BATS_TEST_TMPDIR/bg-${m% *}.out"
  done
  # a name in the state file that this machine no longer has
  printf 'gone fake1\n' >"$f"
  obg 1 gone
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/bg-gone.out")" = "claude-peer: no overlay 'gone' on this machine (claude-peer overlays lists them; a changed set needs claude-peer install with iTerm2 quit); plain shell" ]
  grep -qx "pwd=$REPO" "$BATS_TEST_TMPDIR/bg-gone.out"
}

# ov_prefs [outside]: the stubs, a chezmoi stub and a fixture store with iTerm2 quit. The
# store sits in a git repository (a prefs folder in a clone), so bar labels are positions;
# `outside` puts it outside every repository, where they are the overlays' display labels.
ov_prefs() {
  stubs
  overlay_stub
  local d="$BATS_TEST_TMPDIR/prefsclone"
  if [ "${1-}" = outside ]; then d="$BATS_TEST_TMPDIR/prefsstate"; mkdir -p "$d"
  else mkdir -p "$d" && git -C "$d" init -q; fi
  mkprefs "$d/prefs.plist"
  export CLAUDE_PEER_PREFS="$d/prefs.plist"
  OV_STATE="$XDG_STATE_HOME/claude-peer/overlays"
}

@test "install overlays: with none configured it is today's install, and no state file exists" {
  ov_prefs
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [ "$output" = "claude-peer: $(said written) in $CLAUDE_PEER_PREFS; start iTerm2, then Shell > Workgroups > Claude Peers in a plain tab" ]
  [ "$(pyget "$(groups "$CLAUDE_PEER_PREFS")" '[x["uniqueIdentifier"] for x in g]')" = "$ALL_IDS" ]
  [ ! -e "$OV_STATE" ]
  [ ! -e "$BATS_TEST_TMPDIR/chezmoi.log" ]
}

# ov_seed <names...>: the pair an install of the Alpha to Delta bar wrote, built the way
# `with_overlays` does from the installed definitions (run `install` first), and a state file
ov_seed() {
  python3 -I - "$CLAUDE_PEER_PREFS" "$#" <<'PY'
import copy, json, plistlib, sys
path, n = sys.argv[1], int(sys.argv[2])
pl = plistlib.load(open(path, "rb"))
gs = json.loads(pl["Workgroups"])
def pair(src, gid, name):
    g = copy.deepcopy(next(x for x in gs if x["uniqueIdentifier"] == src))
    old = "claudePeer" if src == "claudePeer.workgroup" else src  # the id prefix of the sessions
    for s in g["sessions"]:
        s["uniqueIdentifier"] = gid + s["uniqueIdentifier"][len(old):]
        if "parentID" in s:
            s["parentID"] = gid + s["parentID"][len(old):]
    g.update(uniqueIdentifier=gid, name=name)
    g["sessions"] += [{"uniqueIdentifier": "%s.o.%d" % (gid, i), "kind": {"kind": "peer"},
                       "displayName": "Overlay %d" % i, "command": "claude-peer overlay %d" % i,
                       "parentID": gid + ".main", "perFileCommand": "", "urlString": "", "mode": "regular",
                       "toolbarItems": [{"kind": "modeSwitcher"}]} for i in range(1, n + 1)]
    return g
gs += [pair("claudePeer.workgroup", "claudePeer.v.overlays", "Claude Peers + Overlays"),
       pair("claudePeer.h", "claudePeer.v.overlays.h", "Claude Peers + Hermes + Overlays")]
pl["Workgroups"] = json.dumps(gs).encode()
plistlib.dump(pl, open(path, "wb"))
PY
  mkdir -p "${OV_STATE%/*}"
  printf '%s\n' "$*" >"$OV_STATE"
}

@test "install overlays: with overlays configured it builds no overlay pair, writes no state file, and never asks chezmoi" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  overlay_cfg fake2.toml "$(overlay_repo ov2)"
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [ "$output" = "claude-peer: $(said written) in $CLAUDE_PEER_PREFS; start iTerm2, then Shell > Workgroups > Claude Peers in a plain tab" ]
  [ "$(pyget "$(groups "$CLAUDE_PEER_PREFS")" '[x["uniqueIdentifier"] for x in g]')" = "$ALL_IDS" ]
  [ ! -e "$OV_STATE" ]
  [ ! -e "$BATS_TEST_TMPDIR/chezmoi.log" ]
}

@test "install overlays: a store holding the overlay pair loses it and the state file, and the other groups stay" {
  ov_prefs
  sh "$BIN" install >/dev/null
  ov_seed fake1 fake2
  [ "$(pyget "$(groups "$CLAUDE_PEER_PREFS")" 'len(g)')" = 11 ]
  run sh "$BIN" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(said replaced) and \"Claude Peers + Overlays\" removed and \"Claude Peers + Hermes + Overlays\" removed"* ]]
  [ "$(pyget "$(groups "$CLAUDE_PEER_PREFS")" '[x["uniqueIdentifier"] for x in g]')" = "$ALL_IDS" ]
  [ ! -e "$OV_STATE" ]
  # here answers base again, even in the public source with an overlay on the machine
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  cd "$REPO"
  FAKE_CHEZMOI_SOURCE="$REPO" run sh "$BIN" here
  [ "$output" = base ]
}

@test "install overlays: the pair's variable triggers go with it" {
  ov_prefs
  addprofiles "$CLAUDE_PEER_PREFS"
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  before=$(params "$CLAUDE_PEER_PREFS")
  ov_seed fake1
  sh "$BIN" install >/dev/null
  sh "$BIN" default peers >/dev/null
  [ "$(params "$CLAUDE_PEER_PREFS")" = "$before" ]
}

@test "tracked plists: every overlay pane in a tracked Workgroups value is labelled by position" {
  # install decides at install time; a store moved into a clone afterwards would carry the
  # names into git, base64-encoded where no text guard reads. This reads every tracked one.
  git config --file "$GIT_CONFIG_GLOBAL" safe.directory '*'  # a CI container checkout is owned by another uid
  local top; top=$(git -C "$BATS_TEST_DIRNAME" rev-parse --show-toplevel)
  git -C "$top" ls-files -z -- '*.plist' | python3 -I -c '
import json, plistlib, re, sys, os
top, bad = sys.argv[1], []
for f in sys.stdin.read().split("\0"):
    if not f: continue
    try: pl = plistlib.load(open(os.path.join(top, f), "rb"))
    except Exception: continue
    wg = pl.get("Workgroups") if isinstance(pl, dict) else None
    if wg is None: continue
    for g in json.loads(wg):
        for s in g.get("sessions", []):
            m = re.search(r"\.o\.(\d+)$", str(s.get("uniqueIdentifier", "")))
            if m and s.get("displayName") != "Overlay " + m.group(1):
                bad.append("%s: %s" % (f, s.get("uniqueIdentifier")))
if bad: print("\n".join(bad)); sys.exit(1)
' "$top"
}

@test "overlay pane: the hat takes the colour of the pane's position, not the slot's" {
  ov_prefs outside
  hellofix
  git config --global claude-peer.picker list
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg fake1.toml "$OV1"
  overlay_cfg fake2.toml "$OV2"
  mkdir -p "${OV_STATE%/*}" && printf 'fake1 fake2\n' >"$OV_STATE"
  COLORTERM=truecolor CLAUDE_PEER_SIZE='40 120' opane 2 "$OV2"
  until_ok 'grep -qF "$LISTHINT" "$BATS_TEST_TMPDIR/pane-2.out"'
  grep -qF $'\033[38;2;90;120;200mFake2 ▸\033[0m ' "$BATS_TEST_TMPDIR/pane-2.out"
  COLORTERM=truecolor CLAUDE_PEER_SIZE='40 120' opane fake1 "$OV1" "$REPO" b
  until_ok 'grep -qF "$LISTHINT" "$BATS_TEST_TMPDIR/pane-b.out"'
  grep -qF $'\033[38;2;153;204;153mFake1 ▸\033[0m ' "$BATS_TEST_TMPDIR/pane-b.out"
}

@test "overlay pane: the header is the display label from git config" {
  ov_prefs outside
  OV1=$(overlay_repo ov1)
  git -C "$OV1" remote add origin git@github.com:fk/one.git
  overlay_cfg fake1.toml "$OV1"
  git config --global claude-peer.fk/one.label "FK 1"
  mkdir -p "${OV_STATE%/*}" && printf 'fake1\n' >"$OV_STATE"
  opane 1 "$OV1"
  until_ok 'grep -q "^FK 1: Return" "$BATS_TEST_TMPDIR/pane-1.out"'
}

# --- overlays: status ---------------------------------------------------------------

# ov_status: status, from inside $REPO, with the public source at $REPO
ov_status() { FAKE_CHEZMOI_SOURCE="$REPO" run --separate-stderr sh "$BIN" status; }

@test "status overlays: a machine with none prints no overlay line at all" {
  ov_prefs
  run sh "$BIN" status
  [ "$status" -eq 0 ]
  [[ "$output" != *overlay* ]]
  [[ "$output" != *"out of date"* ]]
  sh "$BIN" install >/dev/null
  run sh "$BIN" status
  [[ "$output" == *"hermes: installed"* ]]
  [[ "$output" != *overlay* ]]
}

@test "status overlays: not installed says what this machine has" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  overlay_cfg fake2.toml "$(overlay_repo ov2)"
  ov_status
  [ "$status" -eq 0 ]
  [[ "$output" == *"overlays: not installed — this machine has 2 (Fake1, Fake2); claude-peer install (with iTerm2 quit)"* ]]
  [[ "$output" != *"state file"* ]]
}

@test "status overlays: installed, then out of date when the set changes, then none now" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  overlay_cfg fake2.toml "$(overlay_repo ov2)"
  sh "$BIN" install >/dev/null
  ov_seed fake1 fake2
  ov_status
  [[ "$output" == *"overlays: installed (2 panes: Overlay 1 = Fake1, Overlay 2 = Fake2)"* ]]
  [[ "$output" != *"out of date"* ]]
  [[ "$output" != *"state file"* ]]
  overlay_cfg fake3.toml "$(overlay_repo ov3)"
  ov_status
  [[ "$output" == *"overlays: installed, out of date (Overlay 1 = Fake1, Overlay 2 = Fake2); this machine has 3 (Overlay 1 = Fake1, Overlay 2 = Fake2, Overlay 3 = Fake3) — claude-peer install (with iTerm2 quit)"* ]]
  rm "$HOME"/.config/chezmoi/fake*.toml
  ov_status
  [[ "$output" == *"overlays: installed (Overlay 1 = Fake1, Overlay 2 = Fake2), but this machine has none now — claude-peer install (with iTerm2 quit) removes them"* ]]
}

@test "status overlays: one group of the pair missing is out of date" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  sh "$BIN" install >/dev/null
  ov_seed fake1
  python3 -I - "$CLAUDE_PEER_PREFS" <<'PY'
import json, plistlib, sys
pl = plistlib.load(open(sys.argv[1], "rb"))
gs = [g for g in json.loads(pl["Workgroups"]) if g["uniqueIdentifier"] != "claudePeer.v.overlays.h"]
pl["Workgroups"] = json.dumps(gs).encode()
plistlib.dump(pl, open(sys.argv[1], "wb"))
PY
  ov_status
  [[ "$output" == *"overlays: installed, out of date (Overlay 1 = Fake1); this machine has 1 (Overlay 1 = Fake1)"* ]]
}

@test "status overlays: as many overlays under other names is out of date" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  sh "$BIN" install >/dev/null
  ov_seed fake1
  rm "$HOME/.config/chezmoi/fake1.toml" "$HOME/.config/chezmoi/fake1.toml.src"
  overlay_cfg fake9.toml "$(overlay_repo ov9)"
  ov_status
  [[ "$output" == *"overlays: installed, out of date (Overlay 1 = Fake1); this machine has 1 (Overlay 1 = Fake9) — claude-peer install (with iTerm2 quit)"* ]]
}

@test "status overlays: the state file and the store disagree in both directions" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  sh "$BIN" install >/dev/null
  ov_seed fake1
  rm "$OV_STATE"
  ov_status
  [[ "$output" == *"overlays: installed (1 panes: Overlay 1 = Fake1)"* ]]
  [[ "$output" == *"overlays: installed, but the state file is missing, so claude-peer here stays base and no overlay pane finds its overlay — claude-peer install (with iTerm2 quit)"* ]]
  mkdir -p "${OV_STATE%/*}"
  printf 'fake1 fake9\n' >"$OV_STATE"
  mkprefs "$CLAUDE_PEER_PREFS"
  ov_status
  [[ "$output" == *"overlays: not installed — this machine has 1 (Fake1)"* ]]
  [[ "$output" == *"overlays: the state file lists fake1 fake9 but no overlay workgroup is installed, so a claude tab in the chezmoi source enters no workgroup — claude-peer install (with iTerm2 quit)"* ]]
  # a state file alone, with no overlay on the machine and none installed, is still said
  rm "$HOME/.config/chezmoi/fake1.toml"
  ov_status
  [[ "$output" == *"overlays: the state file lists fake1 fake9 but no overlay workgroup"* ]]
}

@test "status overlays: while iTerm2 runs the domain is what is read, for the overlay lines too" {
  ov_prefs
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  sh "$BIN" install >/dev/null
  ov_seed fake1
  mkprefs "$BATS_TEST_TMPDIR/domain.plist"
  export FAKE_DOMAIN="$BATS_TEST_TMPDIR/domain.plist"
  ov_status
  [[ "$output" == *"overlays: installed (1 panes: Overlay 1 = Fake1)"* ]]
  FAKE_PROCS=iTerm2 ov_status
  [[ "$output" == *"overlays: not installed — this machine has 1 (Fake1)"* ]]
}

@test "status overlays: from the shell, where tabs enter from and who is in each pane" {
  ov_prefs
  OV1=$(overlay_repo ov1); OV2=$(overlay_repo ov2)
  overlay_cfg fake1.toml "$OV1"
  overlay_cfg fake2.toml "$OV2"
  ov_status
  [ "$status" -eq 0 ]
  [[ "$output" == *"overlays: entered from $REPO"* ]]
  [[ "$output" == *"overlay: fake1 idle in $OV1"* ]]
  [[ "$output" == *"overlay: fake2 idle in $OV2"* ]]
  [[ "$output" == *"peers: 0 running, 0 waiting in $REPO"*"overlays: entered from"* ]]
  ov_busy "$OV2" "$REPO" wait-only
  ov_status
  [[ "$output" == *"overlay: fake2 waiting in $OV2 (tab of $REPO, pid $OV_WAIT)"* ]]
  printf '%s\n%s\nAlpha\n' "$OV_CLAIM" "$REPO" >"$(git -C "$OV2/.claude/worktrees/alpha" rev-parse --absolute-git-dir)/claude-peer.claim"
  ov_status
  [[ "$output" == *"overlay: fake2 running in $OV2 (tab of $REPO, pid $OV_CLAIM)"* ]]
  [[ "$output" == *"overlay: fake1 idle in $OV1"* ]]
  # no source directory for the public source
  run --separate-stderr sh "$BIN" status
  [[ "$output" == *"overlays: chezmoi names no source directory in a git repository, so no tab enters them"* ]]
}

# --- overlays: here ---------------------------------------------------------------

# ov_here: here, from the directory given, with the public source at $REPO
ov_here() { cd "${1:-$REPO}"; FAKE_CHEZMOI_SOURCE="$REPO" run --separate-stderr sh "$BIN" here; }

# ov_ready: one overlay and the state file install writes
ov_ready() {
  overlay_stub
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  mkdir -p "$XDG_STATE_HOME/claude-peer"
  echo fake1 >"$XDG_STATE_HOME/claude-peer/overlays"
}

@test "here overlays: the public source with an overlay and the state file enters the overlay workgroup" {
  ov_ready
  ov_here
  [ "$status" -eq 0 ]
  [ "$output" = overlays ]
  [ -z "$stderr" ]
  # a linked worktree of the public source is the public source
  git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/linked"
  ov_here "$BATS_TEST_TMPDIR/linked"
  [ "$output" = overlays ]
  [ -z "$stderr" ]
  # as is a subdirectory of it
  mkdir "$REPO/sub"
  ov_here "$REPO/sub"
  [ "$output" = overlays ]
}

@test "here overlays: every other case stays base, silently" {
  ov_ready
  # another repository
  OTHER=$(overlay_repo other)
  ov_here "$OTHER"
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
  # no repository
  mkdir "$BATS_TEST_TMPDIR/plain"
  ov_here "$BATS_TEST_TMPDIR/plain"
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
  # chezmoi fails
  FAKE_CHEZMOI_FAIL=1 ov_here
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
  # no overlay now
  rm "$HOME/.config/chezmoi/fake1.toml" "$HOME/.config/chezmoi/fake1.toml.src"
  ov_here
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
  # an empty state file
  overlay_cfg fake1.toml "$(overlay_repo ov1b)"
  : >"$XDG_STATE_HOME/claude-peer/overlays"
  ov_here
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
}

@test "here overlays: without the state file a deployed script still answers base, and never asks chezmoi" {
  overlay_stub
  overlay_cfg fake1.toml "$(overlay_repo ov1)"
  ov_here
  [ "$status" -eq 0 ]; [ "$output" = base ]; [ -z "$stderr" ]
  [ ! -e "$BATS_TEST_TMPDIR/chezmoi.log" ]
  run sh "$BIN" here extra
  [ "$status" -eq 2 ]
}

# --- the jobs record -------------------------------------------------------------
# job hook turns Claude Code's subagent events into lines of claude-peer.jobs; jobs
# reads them back. Payloads are fixtures: the layout of a real transcript's
# .meta.json is observed, not an interface.

JOBS=.git/claude-peer.jobs

# job_hook <json>: run the hook with that payload, from the main checkout
job_hook() { cd "$REPO" && printf '%s' "$1" | sh "$BIN" job hook; }

# job_payload <event> <id> <type> <cwd> [<extra json members>]
job_payload() {
  printf '{"hook_event_name":"%s","agent_id":"%s","agent_type":"%s","cwd":"%s"%s}' "$1" "$2" "$3" "$4" "${5:+,$5}"
}

@test "job hook: start, stop and report each write one line; nothing reaches stdout, the exit is 0" {
  git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/wt" -b job-x
  mkdir -p "$BATS_TEST_TMPDIR/sub"
  : >"$BATS_TEST_TMPDIR/sub/agent-a1.jsonl"
  printf '{"agentType":"work-sonnet","description":"Build step 1"}' >"$BATS_TEST_TMPDIR/sub/agent-a1.meta.json"
  run --separate-stderr job_hook "$(job_payload SubagentStart a1 work-sonnet "$BATS_TEST_TMPDIR/wt")"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  run --separate-stderr job_hook "$(job_payload PostToolUse a1 work-sonnet "$BATS_TEST_TMPDIR/wt" \
    '"tool_name":"SubagentHandback","tool_input":{"message":"DONE\nthe account is in ~/.local/state/claude-reports/proj/step1.md. ok"}')"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  run --separate-stderr job_hook "$(job_payload SubagentStop a1 work-sonnet "$REPO" \
    "\"agent_transcript_path\":\"$BATS_TEST_TMPDIR/sub/agent-a1.jsonl\"")"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(wc -l <"$REPO/$JOBS" | tr -d ' ')" -eq 3 ]
  # who is Lead outside a peer; the worktree is the cwd when it is not the main checkout, else -
  [ "$(sed -n 1p "$REPO/$JOBS" | cut -f2-)" = "$(printf 'Lead\tstart\ta1\twork-sonnet\t\t%s' "$BATS_TEST_TMPDIR/wt")" ]
  [ "$(sed -n 2p "$REPO/$JOBS" | cut -f2-6)" = "$(printf 'Lead\treport\ta1\twork-sonnet\tDONE ~/.local/state/claude-reports/proj/step1.md')" ]
  [ "$(sed -n 3p "$REPO/$JOBS" | cut -f2-)" = "$(printf 'Lead\tstop\ta1\twork-sonnet\tBuild step 1\t-')" ]
}

@test "job hook: a peer's session is its label; internal agents (no type), no agent id, other events, bad JSON and no repository write nothing" {
  CLAUDE_PEER_WORKTREE="$REPO/.claude/worktrees/alpha" job_hook "$(job_payload SubagentStart a2 scout-haiku "$REPO")"
  [ "$(sed -n 1p "$REPO/$JOBS" | cut -f2-5 | tr '\t' ' ')" = "Alpha start a2 scout-haiku" ]
  job_hook "$(job_payload SubagentStop a3 '' "$REPO")"
  job_hook "$(job_payload SubagentStart a3 '' "$REPO")"
  job_hook "$(job_payload SubagentStart '' scout-haiku "$REPO")"
  job_hook "$(job_payload PreToolUse a4 scout-haiku "$REPO" '"tool_name":"SubagentHandback"')"
  job_hook "$(job_payload PostToolUse a4 scout-haiku "$REPO" '"tool_name":"Bash"')"
  run --separate-stderr job_hook 'this is not json'
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  run --separate-stderr job_hook ''
  [ "$status" -eq 0 ]; [ -z "$output" ]
  mkdir "$BATS_TEST_TMPDIR/plain"
  run --separate-stderr job_hook "$(job_payload SubagentStart a5 scout-haiku "$BATS_TEST_TMPDIR/plain")"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(wc -l <"$REPO/$JOBS" | tr -d ' ')" -eq 1 ]
}

@test "job hook: an unwritable jobs file is still silent and exit 0" {
  mkdir "$REPO/$JOBS"
  run --separate-stderr job_hook "$(job_payload SubagentStart a6 scout-haiku "$REPO")"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
}

@test "jobs: a start, a report and a stop are one reported row with the description; a running and an ended row beside it" {
  mkdir -p "$BATS_TEST_TMPDIR/sub"
  : >"$BATS_TEST_TMPDIR/sub/agent-b1.jsonl"
  printf '{"description":"Plan the thing"}' >"$BATS_TEST_TMPDIR/sub/agent-b1.meta.json"
  job_hook "$(job_payload SubagentStart b1 plan-fable "$REPO")"
  job_hook "$(job_payload PostToolUse b1 plan-fable "$REPO" '"tool_name":"SubagentHandback","tool_input":{"message":"DONE_WITH_CONCERNS: one thing"}')"
  job_hook "$(job_payload SubagentStop b1 plan-fable "$REPO" "\"agent_transcript_path\":\"$BATS_TEST_TMPDIR/sub/agent-b1.jsonl\"")"
  job_hook "$(job_payload SubagentStart b2 scout-haiku "$REPO")"
  job_hook "$(job_payload SubagentStart b3 scout-haiku "$REPO")"
  job_hook "$(job_payload SubagentStop b3 scout-haiku "$REPO")"
  run sh "$BIN" jobs
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 3 ]
  # state, id, who, type, started, ended, worktree, description, report
  printf '%s\n' "$output" | awk -F'\t' '$1 == "reported" && $2 == "b1" && $3 == "Lead" && $4 == "plan-fable" && $5 != "-" && $6 != "-" && $7 == "-" && $8 == "Plan the thing" && $9 == "DONE_WITH_CONCERNS: one thing" { f = 1 } END { exit !f }'
  printf '%s\n' "$output" | awk -F'\t' '$2 == "b2" && $1 == "running" && $6 == "-" && $8 == "-" && $9 == "-" { f = 1 } END { exit !f }'
  printf '%s\n' "$output" | awk -F'\t' '$2 == "b3" && $1 == "ended" { f = 1 } END { exit !f }'
}

@test "jobs: the window is 24 hours, --since HOURS widens it, --all is the file, newest first; a <dir>, no repository, a bad number" {
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '2020-01-01T00:00:00Z\tLead\tstart\told1\twork-sonnet\t\t-\n%s\tLead\tstart\tnew1\twork-sonnet\t\t-\n' "$now" >"$REPO/$JOBS"
  run sh "$BIN" jobs
  [ "$(printf '%s\n' "$output" | cut -f2)" = new1 ]
  run sh "$BIN" jobs --all
  [ "$(printf '%s\n' "$output" | cut -f2 | tr '\n' ' ')" = "new1 old1 " ]
  run sh "$BIN" jobs --since 1000000
  [ "$(printf '%s\n' "$output" | cut -f2 | tr '\n' ' ')" = "new1 old1 " ]
  cd "$BATS_TEST_TMPDIR"
  run sh "$BIN" jobs "$REPO"
  [ "$(printf '%s\n' "$output" | cut -f2)" = new1 ]
  run sh "$BIN" jobs
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run sh "$BIN" jobs --since x
  [ "$status" -eq 2 ]
}

@test "jobs_running: true for a started and not stopped agent of that who in the last day, false for a stopped, another's or an old one" {
  eval "$(sed -n '/^jobs_file() /p;/^jobs_rows() {/,/^}/p;/^jobs_running() {/,/^}/p' "$BIN")"
  cd "$REPO"
  no jobs_running Lead
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '2020-01-01T00:00:00Z\tLead\tstart\told\tx\t\t-\n%s\tAlpha\tstart\tp1\tx\t\t-\n%s\tLead\tstart\tl1\tx\t\t-\n%s\tLead\tstop\tl1\tx\t\t-\n' "$now" "$now" "$now" >"$JOBS"
  no jobs_running Lead
  jobs_running Alpha
  printf '%s\tLead\tstart\tl2\tx\t\t-\n' "$now" >>"$JOBS"
  jobs_running Lead
}

@test "job settings: prints the three hook entries and edits nothing; a bad verb is usage" {
  run sh "$BIN" job settings
  [ "$status" -eq 0 ]
  for e in SubagentStart SubagentStop PostToolUse; do [[ "$output" == *"\"$e\": ["* ]]; done
  [[ "$output" == *'"matcher": "SubagentHandback"'* ]]
  [ "$(printf '%s\n' "$output" | grep -c 'claude-peer job hook || true", "timeout": 5')" -eq 3 ]
  run sh "$BIN" job
  [ "$status" -eq 2 ]
}

# --- the queue ---------------------------------------------------------------------
# Cards in claude-peer.queue, ordered by a formula in python's integers. Fixture cards
# are written with a time `ago` seconds back (whole hours plus ten minutes, so the hours
# a card has waited do not tip over while the test runs); the ids, texts and files are
# invented.

Q=.git/claude-peer.queue

ago() { python3 -c 'import sys, time; print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - int(sys.argv[1]))))' "$1"; }

# qline <hours ago> <id> <value> <text> [<file>]
qline() { printf '%s\t%s\tadd\tLead\t%s\t%s\t%s\n' "$(ago $(( $1 * 3600 + 600 )))" "$2" "$3" "$4" "${5:--}" >>"$REPO/$Q"; }

# a postbox that only records its calls; qwait_pb <n> waits for n of them
qpb() {
  printf '#!/bin/sh\necho "$*" >>"%s/pb.log"\n' "$BATS_TEST_TMPDIR" >"$BATS_TEST_TMPDIR/pb"
  chmod +x "$BATS_TEST_TMPDIR/pb"
  export CLAUDE_PEER_POSTBOX="$BATS_TEST_TMPDIR/pb"
}
# (the tries times TESTS_WAIT_SCALE, which the parallel CI jobs set)
qwait_pb() {
  local i
  for i in $(seq 1 $((100 * ${TESTS_WAIT_SCALE:-1}))); do
    [ "$(cat "$BATS_TEST_TMPDIR/pb.log" 2>/dev/null | wc -l | tr -d ' ')" -ge "$1" ] && return 0
    sleep 0.1
  done
  return 1
}

# qidea <name> [<missing heading>]: an idea file under the test directory, on stdout its path
qidea() {
  local f="$BATS_TEST_TMPDIR/$1.md" h
  : >"$f"
  for h in Goal Matters Constraints Decided Open Next; do
    [ "$h" = "${2-}" ] || printf '## %s\nsomething under %s\n\n' "$h" "$h" >>"$f"
  done
  printf '%s\n' "$f"
}

# ids of the list's rows, space separated
qids() { printf '%s\n' "$output" | cut -f2 | tr '\n' ' '; }

@test "queue add: a complete idea file prints Q1 and writes one line; a file with no ## Next is refused with a refused line" {
  qpb
  f=$(qidea idea1)
  run sh "$BIN" queue add -- "Try the thing" "$f"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2-3,5-7 "$REPO/$Q" | tr '\t' ' ')" = "Q1 add idea:w=0:u=0:p=0:s=? Try the thing $f" ]
  bad=$(qidea idea2 Next)
  run --separate-stderr sh "$BIN" queue add -- "Half an idea" "$bad"
  [ "$status" -eq 1 ]; [ -z "$output" ]
  [[ "$stderr" == *"## Next"* ]]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 2 ]
  [ "$(sed -n 2p "$REPO/$Q" | cut -f2-3)" = "$(printf -- '-\trefused')" ]
  [[ "$(sed -n 2p "$REPO/$Q" | cut -f6)" == *"## Next"* ]]
  run sh "$BIN" queue add -- "No file at all"
  [ "$status" -eq 1 ]
  run sh "$BIN" queue add --kind plan -- "A plan, no file"
  [ "$status" -eq 1 ]
  # an ask and an unfinished card need no file
  run sh "$BIN" queue add --kind ask --waiting --size S --prio 2 --unblocks 1 --session s-1 --as Alpha -- "Which one"
  [ "$output" = Q2 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f2-5 | tr '\t' ' ')" = "Q2 add Alpha ask:w=1:u=1:p=2:s=S:session=s-1" ]
  run sh "$BIN" queue add --kind unfinished -- "Left half done"
  [ "$output" = Q3 ]
}

@test "queue add: the idea file's definition of done is all six headings in order and text under Goal and under Next" {
  qpb
  f=$(qidea idea3 Matters)
  run --separate-stderr sh "$BIN" queue add -- x "$f"
  [ "$status" -eq 1 ]; [[ "$stderr" == *"## Matters"* ]]
  printf '## Goal\n\n## Matters\nx\n## Constraints\nx\n## Decided\nx\n## Open\nx\n## Next\nx\n' >"$BATS_TEST_TMPDIR/empty-goal.md"
  run --separate-stderr sh "$BIN" queue add -- x "$BATS_TEST_TMPDIR/empty-goal.md"
  [ "$status" -eq 1 ]; [[ "$stderr" == *"under ## Goal"* ]]
  printf '## Goal\nx\n## Constraints\nx\n## Matters\nx\n## Decided\nx\n## Open\nx\n## Next\nx\n' >"$BATS_TEST_TMPDIR/order.md"
  run --separate-stderr sh "$BIN" queue add -- x "$BATS_TEST_TMPDIR/order.md"
  [ "$status" -eq 1 ]; [[ "$stderr" == *"not in order"* ]]
  run --separate-stderr sh "$BIN" queue add -- x "$BATS_TEST_TMPDIR/no-such-file.md"
  [ "$status" -eq 1 ]; [[ "$stderr" == *"no such file"* ]]
  # a relative file is stored absolute
  cp "$(qidea idea4)" rel.md
  run sh "$BIN" queue add -- x rel.md
  [ "$output" = Q1 ]
  [ "$(tail -n 1 "$Q" | cut -f7)" = "$REPO/rel.md" ]
}

@test "queue add: an id comes from the highest id in the file; a bad option is exit 2" {
  qpb
  qline 0 Q7 'ask:w=0:u=0:p=0:s=?' "old"
  run sh "$BIN" queue add --kind ask -- "next"
  [ "$output" = Q8 ]
  for bad in "--kind nope -- x" "--prio 4 -- x" "--size XL -- x" "--unblocks 10 -- x" "--session a/b -- x" "--kind ask" "--kind ask -- x y z"; do
    # shellcheck disable=SC2086
    run sh "$BIN" queue add $bad
    [ "$status" -eq 2 ]
  done
}

# Hand-worked, with ages of whole hours (u = 20 x min(unblocks, 3), p = 10 x prio,
# h = 1 x min(hours, 24), the sum divided by 1, 2 or 4 for S, M or L):
#   Q1  u=1 p=0 S, 3h:   (20 + 0 + 3) / 1 = 23.0
#   Q2  p=3 M, 1h:       (0 + 30 + 1) / 2 = 15.5
#   Q3  L, 48h:          (0 + 0 + 24) / 4 = 6.0    (the hours are capped at 24)
#   Q4  waiting L, 0h:   0 / 4 = 0.0               (tier 1, so first whatever the score)
#   Q5  u=5 p=1 M, 10h:  (60 + 10 + 10) / 2 = 40.0 (the unblocks are capped at 3)
@test "queue list: five cards in pull order with hand-worked scores; the waiting one first at score 0; the age and terms columns" {
  qpb
  qline 3 Q1 'ask:w=0:u=1:p=0:s=S' "one" /x/one.md
  qline 1 Q2 'ask:w=0:u=0:p=3:s=M' "two"
  qline 48 Q3 'ask:w=0:u=0:p=0:s=L' "three"
  qline 0 Q4 'ask:w=1:u=0:p=0:s=L' "four"
  qline 10 Q5 'ask:w=0:u=5:p=1:s=M' "five"
  run sh "$BIN" queue list
  [ "$status" -eq 0 ]
  [ "$(qids)" = "Q4 Q5 Q1 Q2 Q3 " ]
  # order, id, tier, score, lo, hi, terms, age, kind, who, cand, text, file
  [ "$(printf '%s\n' "$output" | sed -n 1p | cut -f1-7,9-12 | tr '\t' '|')" = "1|Q4|1|0.0|0.0|0.0|u=0 p=0 h=0 /4|ask|Lead|yes|four" ]
  [ "$(printf '%s\n' "$output" | sed -n 2p | cut -f1-7 | tr '\t' '|')" = "2|Q5|2|40.0|40.0|40.0|u=60 p=10 h=10 /2" ]
  [ "$(printf '%s\n' "$output" | sed -n 3p | cut -f4,7,8,13 | tr '\t' '|')" = "23.0|u=20 p=0 h=3 /1|3h|/x/one.md" ]
  [ "$(printf '%s\n' "$output" | sed -n 4p | cut -f4,7 | tr '\t' '|')" = "15.5|u=0 p=30 h=1 /2" ]
  [ "$(printf '%s\n' "$output" | sed -n 5p | cut -f4,7,8 | tr '\t' '|')" = "6.0|u=0 p=0 h=24 /4|2d" ]
  # only the waiting card is a candidate
  [ "$(printf '%s\n' "$output" | cut -f11 | tr '\n' ' ')" = "yes - - - - " ]
  # not marked waiting it is tier 2 at 0.0, and the best of tier 2 stands alone
  run sh "$BIN" queue set Q4 waiting=0
  [ "$status" -eq 0 ]
  run sh "$BIN" queue next
  [ "$status" -eq 0 ]; [ "$(qids)" = "Q5 " ]
  # a bigger size lowers a score: Q5 is now 80 / 4 = 20.0 and Q1 leads
  run sh "$BIN" queue set Q5 size=L
  run sh "$BIN" queue list
  [ "$(printf '%s\n' "$output" | sed -n 1p | cut -f2,4,7 | tr '\t' '|')" = "Q1|23.0|u=20 p=0 h=3 /1" ]
  [ "$(printf '%s\n' "$output" | sed -n 2p | cut -f2,4 | tr '\t' '|')" = "Q5|20.0" ]
}

# ? scores as M and has a range, lo as L and hi as S.
#   Q1  p=3 ?, 0h:      mid 15.0, lo 7.5, hi 30.0
#   Q2  p=2 S, 0h:      20.0
#   The largest lo is 20.0 (Q2's); Q1.hi 30.0 and Q2.hi 20.0 both reach 0.85 x 20.0, so both
#   are candidates. Then Q1 at u=3 p=3: mid 45.0, lo 22.5, hi 90.0, and Q2 (p=1 S) is 10.0,
#   below 0.85 x 22.5: Q1 is alone.
@test "queue next: a card of unknown size has a range, is a candidate beside a close known card and is alone once its low end clears the margin" {
  qpb
  qline 0 Q1 'ask:w=0:u=0:p=3:s=?' "unknown"
  qline 0 Q2 'ask:w=0:u=0:p=2:s=S' "known"
  run sh "$BIN" queue next
  [ "$status" -eq 0 ]
  [ "$(qids)" = "Q2 Q1 " ]
  [ "$(printf '%s\n' "$output" | sed -n 2p | cut -f4-7 | tr '\t' '|')" = "15.0|7.5|30.0|u=0 p=30 h=0 /2 size?" ]
  sh "$BIN" queue set Q1 unblocks=3
  sh "$BIN" queue set Q1 prio=3
  sh "$BIN" queue set Q2 prio=1
  run sh "$BIN" queue next
  [ "$(qids)" = "Q1 " ]
  [ "$(printf '%s\n' "$output" | cut -f4-6 | tr '\t' '|')" = "45.0|22.5|90.0" ]
}

@test "queue list: claude-peer.queue-weights changes the order; an unknown name or a bad value is one stderr line each and is ignored" {
  qpb
  qline 0 Q1 'ask:w=0:u=0:p=3:s=S' "prio"
  qline 0 Q2 'ask:w=0:u=1:p=0:s=S' "unblocks"
  run sh "$BIN" queue list
  [ "$(qids)" = "Q1 Q2 " ]
  git config claude-peer.queue-weights "prio=0"
  run sh "$BIN" queue list
  [ "$(qids)" = "Q2 Q1 " ]
  git config claude-peer.queue-weights "prio=0 bogus=3 unblocks=x"
  run --separate-stderr sh "$BIN" queue list
  [ "$(qids)" = "Q2 Q1 " ]
  [ "$(printf '%s\n' "$stderr" | wc -l | tr -d ' ')" -eq 2 ]
  [[ "$stderr" == *'ignored "bogus=3"'* ]]
  git config claude-peer.queue-weights "hour=5 hourcap=2"
  qline 10 Q3 'ask:w=0:u=0:p=0:s=S' "old"
  run sh "$BIN" queue list
  [ "$(printf '%s\n' "$output" | grep -c 'h=10')" -eq 1 ]
}

@test "queue take: records the card's position; take then done leaves list; with a card taken only waiting and unblocking cards are offered" {
  qpb
  qline 0 Q1 'ask:w=0:u=0:p=0:s=S' "plain"
  qline 0 Q2 'ask:w=0:u=0:p=3:s=S' "first"
  run sh "$BIN" queue take Q1
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f2-3,5 | tr '\t' ' ')" = "Q1 take order=2" ]
  run sh "$BIN" queue list
  [ "$(qids)" = "Q2 " ]
  # Q1 is taken: Q2 has no unblocks and it is not marked waiting, so it is not offered
  run sh "$BIN" queue next
  [ "$status" -eq 3 ]; [ -z "$output" ]
  qline 0 Q3 'ask:w=0:u=1:p=0:s=S' "unblocks"
  run sh "$BIN" queue next
  [ "$(qids)" = "Q3 " ]
  qline 0 Q4 'ask:w=1:u=0:p=0:s=S' "waiting"
  run sh "$BIN" queue next
  [ "$(qids)" = "Q4 " ]
  run sh "$BIN" queue done Q1
  [ "$status" -eq 0 ]
  # the waiting cards in pull order, then the others newest first with their state in the first column
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "1 Q4,2 Q2,3 Q3,done Q1," ]
}

@test "queue verbs: an unknown id or a state the verb does not apply to is exit 3 with one line; drop and park need a reason; set, link and show" {
  qpb
  qline 0 Q1 'ask:w=0:u=0:p=0:s=S' "one"
  run --separate-stderr sh "$BIN" queue take Q9
  [ "$status" -eq 3 ]; [ "$(printf '%s\n' "$stderr" | wc -l | tr -d ' ')" -eq 1 ]
  run sh "$BIN" queue done Q1
  [ "$status" -eq 3 ]
  run sh "$BIN" queue reopen Q1
  [ "$status" -eq 3 ]
  run sh "$BIN" queue drop Q1
  [ "$status" -eq 2 ]
  run sh "$BIN" queue park Q1
  [ "$status" -eq 2 ]
  run sh "$BIN" queue park Q1 later when the bar is done
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f2-3,6 | tr '\t' ' ')" = "Q1 park later when the bar is done" ]
  run sh "$BIN" queue take Q1
  [ "$status" -eq 3 ]
  run sh "$BIN" queue reopen Q1
  [ "$status" -eq 0 ]
  run sh "$BIN" queue list
  [ "$(qids)" = "Q1 " ]
  run sh "$BIN" queue set Q1 prio=7
  [ "$status" -eq 2 ]
  run sh "$BIN" queue set Q9 prio=1
  [ "$status" -eq 3 ]
  run sh "$BIN" queue set Q1 unblocks=2
  [ "$status" -eq 0 ]
  run sh "$BIN" queue link Q1 41
  [ "$status" -eq 0 ]
  run sh "$BIN" queue link Q1 https://example.com/issues/41
  [ "$status" -eq 0 ]
  run sh "$BIN" queue link Q1 soon
  [ "$status" -eq 2 ]
  run sh "$BIN" queue list
  [ "$(printf '%s\n' "$output" | cut -f4 | head -n 1)" = 40.0 ]
  run sh "$BIN" queue show Q1
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'Q1')" -eq 6 ]
  run sh "$BIN" queue show Q9
  [ "$status" -eq 3 ]
}

@test "queue show: a card with a session says how to reopen it, by the slot's --continue when it is the slot's latest" {
  qpb
  export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/cfg"
  mkdir -p "$REPO/.claude/worktrees/alpha"
  pd="$CLAUDE_CONFIG_DIR/projects/$(cd "$REPO/.claude/worktrees/alpha" && pwd -P | tr -c 'A-Za-z0-9\n' -)"
  mkdir -p "$pd"
  : >"$pd/s-old.jsonl"
  touch -t 202001010000 "$pd/s-old.jsonl"
  : >"$pd/s-new.jsonl"
  sh "$BIN" queue add --kind ask --as Alpha --session s-old -- "from the old one"
  sh "$BIN" queue add --kind ask --as Alpha --session s-new -- "from the new one"
  sh "$BIN" queue add --kind ask --as Gamma --session s-3 -- "no such slot"
  run sh "$BIN" queue show Q2
  [ "$(printf '%s\n' "$output" | tail -n 1)" = "reopen: claude-peer start alpha --continue" ]
  run sh "$BIN" queue show Q1
  [ "$(printf '%s\n' "$output" | tail -n 1)" = "reopen: claude --resume s-old   (in $REPO/.claude/worktrees/alpha)" ]
  run sh "$BIN" queue show Q3
  [ "$(printf '%s\n' "$output" | tail -n 1)" = "reopen: claude --resume s-3   (in $REPO)" ]
}

@test "queue add: nothing in flight wakes Lead once; a card taken, or a running agent of Lead's, wakes nobody" {
  qpb
  run sh "$BIN" queue add --kind ask -- "first"
  [ "$status" -eq 0 ]
  qwait_pb 1
  [ "$(wc -l <"$BATS_TEST_TMPDIR/pb.log" | tr -d ' ')" -eq 1 ]
  [ "$(cat "$BATS_TEST_TMPDIR/pb.log")" = "lead-news $REPO - -" ]
  [ "$(cut -f3-4 .git/claude-peer.log | tr '\t' ' ')" = "note queue: Q1 is waiting and nothing is in flight" ]
  # a card taken: no log line, no postbox call
  sh "$BIN" queue take Q1
  : >"$BATS_TEST_TMPDIR/pb.log"
  run sh "$BIN" queue add --kind ask -- "second"
  [ "$(grep -c 'Q2 is waiting' .git/claude-peer.log)" -eq 0 ]
  # a running job of Lead's: the same
  sh "$BIN" queue done Q1
  job_hook "$(job_payload SubagentStart w1 work-sonnet "$REPO")"
  run sh "$BIN" queue add --kind ask -- "third"
  [ "$(grep -c 'Q3 is waiting' .git/claude-peer.log)" -eq 0 ]
  job_hook "$(job_payload SubagentStop w1 work-sonnet "$REPO")"
  run sh "$BIN" queue add --kind ask -- "fourth"
  [ "$(grep -c 'Q4 is waiting' .git/claude-peer.log)" -eq 1 ]
  qwait_pb 1
  [ "$(wc -l <"$BATS_TEST_TMPDIR/pb.log" | tr -d ' ')" -eq 1 ]
}

@test "queue escalation: an old waiting card is escalated once across two adds, and by a stop event of the job hook; 0 minutes never" {
  qpb
  qline 3 Q1 'ask:w=1:u=0:p=0:s=S' "marked waiting"
  qline 3 Q2 'ask:w=0:u=0:p=3:s=S' "not waiting"
  sh "$BIN" queue take Q2
  run sh "$BIN" queue add --kind ask -- "a"
  run sh "$BIN" queue add --kind ask -- "b"
  [ "$(grep -c "$(printf '\tQ1\tescalated\t')" "$Q")" -eq 1 ]
  [ "$(grep -c "$(printf '\tQ2\tescalated\t')" "$Q")" -eq 0 ]
  [ "$(grep -c 'queue: Q1 has waited 1[0-9][0-9]m and it is marked waiting' .git/claude-peer.log)" -eq 1 ]
  [ "$(cut -f2 .git/claude-peer.log | grep -c Queue)" -eq 1 ]
  qwait_pb 1
  # a stop event looks too; a start event does not
  qline 4 Q9 'ask:w=1:u=0:p=0:s=S' "another"
  job_hook "$(job_payload SubagentStart e1 scout-haiku "$REPO")"
  [ "$(grep -c "$(printf '\tQ9\tescalated\t')" "$Q")" -eq 0 ]
  run --separate-stderr job_hook "$(job_payload SubagentStop e1 scout-haiku "$REPO")"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  [ "$(grep -c "$(printf '\tQ9\tescalated\t')" "$Q")" -eq 1 ]
  # 0 turns it off
  git config claude-peer.queue-wait-minutes 0
  qline 5 Q10 'ask:w=1:u=0:p=0:s=S' "yet another"
  job_hook "$(job_payload SubagentStop e2 scout-haiku "$REPO")"
  [ "$(grep -c "$(printf '\tQ10\tescalated\t')" "$Q")" -eq 0 ]
}

# qhook_payload <command> [<cwd> [<extra json members>]]: the PostToolUse payload of a Bash call
qhook_payload() {
  printf '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"%s}' "$1" "${2:-$REPO}" "${3:+,$3}"
}
qhook() { printf '%s' "$1" | sh "$BIN" queue hook; }
# qhook_text: the additionalContext of the hook's JSON in $output, after checking the event name
qhook_text() {
  printf '%s' "$output" | python3 -c 'import json, sys; d = json.load(sys.stdin)["hookSpecificOutput"]; assert d["hookEventName"] == "PostToolUse"; print(d["additionalContext"])'
}

@test "queue hook: silent for another command, an agent, a peer's session, a linked worktree and an empty queue; always exit 0" {
  qpb
  qline 0 Q1 'ask:w=0:u=0:p=0:s=S' "one"
  run --separate-stderr qhook "$(qhook_payload 'git status')"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ -z "$stderr" ]
  run qhook "$(qhook_payload 'gh pr merge 3' "$REPO" '"agent_id":"a1"')"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  CLAUDE_PEER_WORKTREE="$REPO/.claude/worktrees/alpha" run qhook "$(qhook_payload 'gh pr merge 3')"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  git worktree add -q "$BATS_TEST_TMPDIR/linked" -b linked
  run qhook "$(qhook_payload 'gh pr merge 3' "$BATS_TEST_TMPDIR/linked")"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run qhook 'not json'
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run qhook ''
  [ "$status" -eq 0 ]; [ -z "$output" ]
  # a subdirectory of the main checkout counts as inside it
  mkdir sub
  run qhook "$(qhook_payload 'gh pr merge 3' "$REPO/sub")"
  [ "$status" -eq 0 ]; [ -n "$output" ]
  sh "$BIN" queue drop Q1 not worth it
  run qhook "$(qhook_payload 'gh pr merge 3')"
  [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "queue hook: one candidate is named with its score and terms and how many more wait; the output is JSON" {
  qpb
  qline 0 Q1 'idea:w=0:u=0:p=3:s=S' "Big thing" /x/idea.md
  qline 0 Q2 'ask:w=0:u=0:p=0:s=S' "small one"
  qline 0 Q3 'unfinished:w=0:u=0:p=0:s=S' "left over"
  run qhook "$(qhook_payload 'gh pr merge 3 --squash')"
  [ "$status" -eq 0 ]
  run qhook_text
  [ "$status" -eq 0 ]
  [[ "$output" == "queue: next card is Q1 (idea, score 30.0: u=0 p=30 h=0 /1): Big thing. File: /x/idea.md. Take it with claude-peer queue take Q1, or park or drop it with a reason."* ]]
  [[ "$output" == *"Nothing worth doing is an answer: say so and stop; never invent work. 1 more waiting." ]]
}

@test "queue hook: two close cards are a brief for one scout-haiku; a card taken is named first, and alone when nothing else is offered" {
  qpb
  qline 2 Q1 'plan:w=0:u=0:p=3:s=S' "B" /x/b.md
  qline 0 Q2 'idea:w=0:u=0:p=3:s=S' "A" /x/a.md
  qline 0 Q3 'ask:w=0:u=0:p=1:s=S' "weak"
  run qhook "$(qhook_payload 'gh pr merge 3')"
  run qhook_text
  [ "$output" = "queue: 2 cards are too close to call. Spawn one scout-haiku with exactly this brief, then take the id it returns: \"Read these files: Q1 /x/b.md, Q2 /x/a.md. For any marked size?, say S, M or L. Reply with one id and two lines saying why it goes first, or NONE and one line. Read nothing else.\" 1 more waiting." ]
  sh "$BIN" queue take Q1
  run qhook "$(qhook_payload 'gh pr merge 3')"
  run qhook_text
  [ "$output" = "queue: Q1 is still taken; if this merge finished it, claude-peer queue done Q1." ]
  qline 0 Q4 'ask:w=1:u=0:p=0:s=S' "a waiting ask"
  run qhook "$(qhook_payload 'gh pr merge 3')"
  run qhook_text
  [[ "$output" == "queue: Q1 is still taken; if this merge finished it, claude-peer queue done Q1. queue: next card is Q4 (ask, score 0.0: u=0 p=0 h=0 /1): a waiting ask. File: -."* ]]
}

@test "queue settings: one PostToolUse entry for Bash that carries the if filter on gh pr merge; edits nothing; a bad verb is usage" {
  run sh "$BIN" queue settings
  [ "$status" -eq 0 ]
  [[ "$output" == *'"matcher": "Bash"'* ]]
  [[ "$output" == *'"if": "Bash(gh pr merge *)"'* ]]
  [[ "$output" == *'claude-peer queue hook || true", "timeout": 5'* ]]
  run sh "$BIN" queue
  [ "$status" -eq 2 ]
  run sh "$BIN" queue nope
  [ "$status" -eq 2 ]
}

# --- the ideas seat: every session a pane starts that is not a hand-off ---------------
# FAKE_SHELL_SEAT=1 keeps the seat's arguments in the stub's log; FAKE_SHELL_RAW=<file>
# has every argument on a line of its own (A:<argument>, newlines as |).

# seat_args <file>: the arguments after the session name, one per line
seat_args() { sed -n '/^A:proj-alpha$/,$p' "$1" | sed 1d; }

# seat_n <file> <n>: until at least n arguments after the session name have arrived
seat_n() { until_ok "[ \"\$(seat_args '$1' | wc -l | tr -d ' ')\" -ge $2 ]"; }

# fake_ideas_sessions <name>...: a live session of each name in the registry of $CLAUDE_CONFIG_DIR
fake_ideas_sessions() {
  local n
  mkdir -p "$BATS_TEST_TMPDIR/cfg/sessions"
  for n in "$@"; do
    sleep 300 3>&- &
    PANES="$PANES $!"
    # this repository's session (proj) runs in it; another repository's in a clone of its own
    d=$REPO; [ "$n" = proj ] || { d=$BATS_TEST_TMPDIR/other-$n; [ -d "$d" ] || git init -q "$d"; }
    printf '{"pid":%s,"name":"%s-ideas","status":"idle","cwd":"%s"}\n' "$!" "$n" "$d" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  done
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
}

@test "ideas seat: a Return start gets the deny list as one argument, then the note, and no --settings" {
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  seat_n "$raw" 4
  [ "$(seat_args "$raw" | sed -n 1p)" = "A:--disallowedTools" ]
  [ "$(seat_args "$raw" | sed -n 2p)" = "A:Agent(work-sonnet),Agent(unstick-fable)" ]
  [ "$(seat_args "$raw" | sed -n 3p)" = "A:--append-system-prompt" ]
  no grep -q -e '--settings' -e crossSessionInbound "$raw"
  note=$(seat_args "$raw" | sed -n 4p)
  [[ "$note" == "A:Ideas seat. "* ]]
  [[ "$note" == *'/claude-reports/proj/idea-<slug>.md'* ]]
  [[ "$note" == *"claude-peer queue add --kind plan"* ]]
  [[ "$note" != *"<rname>"* ]]
  [[ "$note" == *"claude-peer queue shape"* ]]
  [[ "$note" == *"You had this already"* ]]
  [[ "$note" == *"queue park|drop"* ]]
  [[ "$note" == *"the pane lists the operator's others"* ]]
  [[ "$note" == *"type /exit"* ]]
  [[ "$note" == *"You may message the repository's Lead and other repositories' sessions"* ]]
  [[ "$note" == *"Lead may message you"* ]]
  [[ "$note" != *"not to be interrupted"* ]]
  [[ "$note" != *"message another session"* ]]
  [[ "$note" != *"Your one aim"* ]]
  [[ "$note" != *"c brings it back"* ]]
  ! printf '%s' "$note" | grep -Eiw 'he|his|him|she|her'
  [ "$(seat_args "$raw" | wc -l | tr -d ' ')" -eq 4 ]
}

@test "ideas seat: a typed task is still the last argument, after the seat's flags" {
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  run sh "$BIN" start alpha fix the thing
  [ "$status" -eq 0 ]
  seat_n "$raw" 5
  [ "$(seat_args "$raw" | tail -1)" = "A:fix the thing" ]
  [ "$(seat_args "$raw" | grep -c '^A:--disallowedTools$')" -eq 1 ]
  [ "$(seat_args "$raw" | grep -c '^A:--append-system-prompt$')" -eq 1 ]
}

@test "ideas seat: --continue and the permission mode come first, the seat follows them" {
  git -C "$REPO" config claude-peer.permission-mode auto
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  run sh "$BIN" start alpha --continue go on
  [ "$status" -eq 0 ]
  seat_n "$raw" 8
  [ "$(seat_args "$raw" | sed -n 1,4p | tr '\n' ' ')" = "A:--continue A:--permission-mode A:auto A:--disallowedTools " ]
}

@test "ideas seat: a hand-off start gets none of the three" {
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  CLAUDE_PID=4242 run sh "$BIN" start alpha --handoff fix thing
  [ "$status" -eq 0 ]
  seat_n "$raw" 1
  [ "$(seat_args "$raw" | wc -l | tr -d ' ')" -eq 1 ]
  no grep -q -e 'disallowedTools' -e 'settings' -e 'Ideas seat' "$raw"
}

@test "ideas seat: a start from a context keeps the edit tools away, and its note offers no small job" {
  ctxfix
  printf 'title: Look (read-only)\nsystem: change nothing\n\nlook around\n' >"$CLAUDE_PEER_CONTEXTS/35-look.ctx"
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  run sh "$BIN" start alpha --context look
  [ "$status" -eq 0 ]
  until_ok 'grep -q "^A:look around" "$raw"'
  grep -qxF 'A:Edit,NotebookEdit,Agent(work-sonnet),Agent(unstick-fable)' "$raw"
  grep -qF 'You do not edit the repository, commit, merge, deploy or dispatch work-sonnet. Ask a question once' "$raw"
  no grep -qiF 'small job' "$raw"
  no grep -qF 'pull request' "$raw"
}

@test "ideas seat: pane-deny none drops the deny pair and keeps the rest; a value that could be a flag is said once" {
  raw=$BATS_TEST_TMPDIR/raw
  git -C "$REPO" config claude-peer.pane-deny none
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  seat_n "$raw" 2
  [ "$(seat_args "$raw" | sed -n 1p)" = "A:--append-system-prompt" ]
  no grep -q disallowedTools "$raw"
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$REPO" config claude-peer.pane-deny -x
  press alpha ''
  until_ok '[ "$(grep -c "^A:--disallowedTools\$" "$raw")" -eq 1 ]'
  [ "$(grep -c "claude-peer.pane-deny '-x' could read as a flag; ignored" "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 1 ]
  grep -q '^A:Agent(work-sonnet)' "$raw"
}

@test "ideas seat: a context with system: gets one --append-system-prompt holding both, its text first" {
  hellofix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  run sh "$BIN" start alpha --context hello World
  [ "$status" -eq 0 ]
  until_ok 'grep -q "^A:Hello World" "$raw"'
  [ "$(grep -c '^A:--append-system-prompt$' "$raw")" -eq 1 ]
  [[ "$(grep -A1 '^A:--append-system-prompt$' "$raw" | tail -1)" == "A:be brief||Ideas seat. "* ]]
}

@test "ideas seat: a clean detached slot behind origin/HEAD is moved to it, a dirty one is left" {
  remote_head
  sh "$BIN" run --as alpha </dev/null >/dev/null
  wt=$REPO/.claude/worktrees/alpha
  old=$(git -C "$wt" rev-parse HEAD)
  git update-ref refs/remotes/origin/main "$(git rev-parse HEAD)"
  [ "$(git rev-parse origin/HEAD)" != "$old" ]
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(git -C "$wt" rev-parse HEAD)" = "$(git rev-parse origin/HEAD)" ]'
  no git -C "$wt" symbolic-ref -q HEAD
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  git -C "$wt" checkout -q --detach "$old"
  echo stray >"$wt/stray.txt"
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ]
}

@test "ideas seat: a clean detached slot whose commits are on no branch of the remote is left where it is" {
  remote_head
  sh "$BIN" run --as alpha </dev/null >/dev/null
  wt=$REPO/.claude/worktrees/alpha
  git -C "$wt" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m detached
  mine=$(git -C "$wt" rev-parse HEAD)
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  until_ok '[ "$(sh "$BIN" slots | cut -f2)" = waiting ]'
  [ "$(git -C "$wt" rev-parse HEAD)" = "$mine" ]
}

@test "ideas seat: this repository's open Ideas session makes the first Return say so, the second starts and notes it" {
  fake_ideas_sessions aa proj
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  until_ok 'grep -q "^claude-peer: proj-ideas is already open in this repository; Return again opens another\$" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(shell_runs)" -eq 0 ]
  [ -z "$(sh "$BIN" peers)" ]
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  grep -q "$(printf '\tAlpha\tnote\tpane over cap: 2')" "$REPO/.git/claude-peer.log"
  [ "$(grep -c 'already open in this repository' "$BATS_TEST_TMPDIR/pane-alpha.out")" -eq 1 ]
}

# lead_recs <name>...: a live interactive session in the leader directory for each name
lead_recs() {
  mkdir -p "$BATS_TEST_TMPDIR/cfg/sessions"
  for n in "$@"; do
    sleep 300 3>&- &
    PANES="$PANES $!"
    printf '{"pid":%s,"name":"%s","kind":"interactive","status":"idle","cwd":"%s"}\n' "$!" "$n" "$(cd "$REPO" && pwd -P)" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  done
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
}

@test "ideas seat: with one Lead, a pane's session in a pool slot makes the next pane say so" {
  lead_recs proj-lead
  FAKE_SHELL_SLEEP=30 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  FAKE_SHELL_SLEEP=1 pane beta
  press beta ''
  until_ok 'grep -q "proj-alpha is already open in this repository" "$BATS_TEST_TMPDIR/pane-beta.out"'
  [ "$(shell_runs)" -eq 1 ]
}

@test "ideas seat: an Ideas session in no claimed slot is not counted as a Lead as well" {
  lead_recs proj-lead
  fake_ideas_sessions proj
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "claude-peer: proj-ideas is already open in this repository" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(shell_runs)" -eq 0 ]
}

@test "ideas seat: a headless session does not raise the cap and a hand-off does not fill it" {
  lead_recs proj-lead
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"proj-9","kind":"headless","cwd":"%s"}\n' "$!" "$REPO" >"$CLAUDE_CONFIG_DIR/sessions/$!.json"
  FAKE_SHELL_SLEEP=30 pane alpha
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb run sh "$BIN" start alpha --handoff a step
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-alpha" "$FAKE_SHELL_LOG"'
  FAKE_SHELL_SLEEP=30 pane beta
  press beta ''
  until_ok 'grep -q "claude-peer proj-beta" "$FAKE_SHELL_LOG"'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-beta.out"
  FAKE_SHELL_SLEEP=1 pane gamma
  press gamma ''
  until_ok 'grep -q "proj-beta is already open in this repository" "$BATS_TEST_TMPDIR/pane-gamma.out"'
  no grep -q "claude-peer proj-gamma" "$FAKE_SHELL_LOG"
}

# ideas_claim <line 8, or nothing>: a live claim on slot ideas, and the record of its session
ideas_claim() {
  git -C "$REPO" worktree add -q --detach "$REPO/.claude/worktrees/ideas"
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '%s\n%s\nIdeas\n' "$!" "$REPO" >"$(claim_of "$REPO/.claude/worktrees/ideas")"
  [ -z "${1-}" ] || printf 'pane\n-\n-\n1\n%s\n-\n-\n' "$1" >>"$(claim_of "$REPO/.claude/worktrees/ideas")"
  printf '{"pid":%s,"name":"proj-ideas","kind":"interactive","cwd":"%s"}\n' "$!" "$REPO/.claude/worktrees/ideas" >"$CLAUDE_CONFIG_DIR/sessions/$!.json"
}

@test "ideas seat: a pane's ideas session with a claim and a record is counted once" {
  lead_recs proj-lead proj-next-ideas
  ideas_claim -
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "ideas seat: a hand-off in slot ideas does not fill the cap" {
  lead_recs proj-lead
  ideas_claim handoff
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "ideas seat: a session run by hand in slot ideas fills the cap, a Lead or a session listed by two spellings of one profile is one, and 01 is 1" {
  lead_recs proj-lead
  git -C "$REPO" config claude.profile.again "$CLAUDE_CONFIG_DIR/"
  git -C "$REPO" config claude-peer.pane-max 01
  ideas_claim
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "claude-peer: proj-ideas is already open in this repository" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(shell_runs)" -eq 0 ]
  # one Lead and a cap of 2: the session counted twice would fill it
  git -C "$REPO" config claude-peer.pane-max 02
  FAKE_SHELL_SLEEP=1 pane beta
  press beta ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-beta.out"
  git -C "$REPO" config claude-peer.pane-max 08
  FAKE_SHELL_SLEEP=1 pane gamma
  press gamma ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
}

@test "ideas seat: a Lead in a linked worktree, reached by a symlink, counts as a second Lead" {
  git -C "$REPO" worktree add -q --detach "$BATS_TEST_TMPDIR/linked"
  ln -s "$BATS_TEST_TMPDIR/linked" "$BATS_TEST_TMPDIR/by-link"
  lead_recs proj-lead
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"proj-linked-lead","kind":"interactive","cwd":"%s"}\n' "$!" "$BATS_TEST_TMPDIR/by-link" >"$CLAUDE_CONFIG_DIR/sessions/$!.json"
  FAKE_SHELL_SLEEP=30 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  FAKE_SHELL_SLEEP=1 pane beta
  press beta ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
}

@test "ideas seat: a second session in the leader directory allows a second Ideas session, not a third" {
  lead_recs proj-lead proj-20
  FAKE_SHELL_SLEEP=30 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  FAKE_SHELL_SLEEP=30 pane beta
  press beta ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-beta.out"
  no grep -q 'pane over cap' "$REPO/.git/claude-peer.log"
  FAKE_SHELL_SLEEP=1 pane gamma
  press gamma ''
  until_ok 'grep -q "proj-alpha, proj-beta is already open in this repository" "$BATS_TEST_TMPDIR/pane-gamma.out"'
  [ "$(shell_runs)" -eq 2 ]
}

@test "ideas seat: a start at the cap is refused where it was typed, at once, and a hand-off is not" {
  lead_recs proj-lead
  FAKE_SHELL_SLEEP=30 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  FAKE_SHELL_SLEEP=30 pane beta
  CLAUDE_PEER_START_WAIT=10 run --separate-stderr sh "$BIN" start beta a task
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-peer: proj-alpha is already open in this repository; its pane asks once and then opens another" ]
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-beta.out"
  [ "$(shell_runs)" -eq 1 ]
  CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID=aaaa-bbbb run sh "$BIN" start beta --handoff a step
  [ "$status" -eq 0 ]
  until_ok 'grep -q "claude-peer proj-beta" "$FAKE_SHELL_LOG"'
}

@test "ideas seat: an Ideas session running in this repository's slot worktree counts" {
  git -C "$REPO" worktree add -q --detach "$REPO/.claude/worktrees/ideas"
  mkdir -p "$BATS_TEST_TMPDIR/cfg/sessions"
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"proj-ideas","status":"idle","cwd":"%s"}\n' "$!" "$REPO/.claude/worktrees/ideas" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "proj-ideas is already open in this repository" "$BATS_TEST_TMPDIR/pane-alpha.out"'
  [ "$(shell_runs)" -eq 0 ]
}

@test "ideas seat: other repositories' Ideas sessions never count, and pane-max 0 never warns" {
  fake_ideas_sessions aa bb
  # another repository also called proj: its proj-ideas is not this one's
  twin=$BATS_TEST_TMPDIR/elsewhere/proj; mkdir -p "$twin"; git init -q "$twin"
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"proj-ideas","status":"idle","cwd":"%s"}\n' "$!" "$twin" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  # a record with no cwd is nobody's: git -C "" would answer for the pane's own directory
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"proj-ideas","status":"idle"}\n' "$!" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  FAKE_SHELL_SLEEP=1 pane beta
  press beta ''
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-beta.out"
  fake_ideas_sessions proj
  git -C "$REPO" config claude-peer.pane-max 0
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  no grep -q 'already open' "$BATS_TEST_TMPDIR/pane-alpha.out"
  [ ! -e "$REPO/.git/claude-peer.log" ] || no grep -q 'pane over cap' "$REPO/.git/claude-peer.log"
}

@test "ideas seat: a session that commits, dirties the tree or takes a branch leaves a pane drift note, and nobody is told" {
  FAKE_SHELL_DO='git commit -q --allow-empty -m x' pane alpha
  press alpha ''
  until_ok 'grep -q "pane drift: commits in alpha" "$REPO/.git/claude-peer.log"'
  FAKE_SHELL_DO='echo stray >stray.txt' pane beta
  press beta ''
  until_ok 'grep -q "pane drift: dirty in beta" "$REPO/.git/claude-peer.log"'
  FAKE_SHELL_DO='git checkout -q -b side' pane gamma
  press gamma ''
  until_ok 'grep -q "pane drift: branch side in gamma" "$REPO/.git/claude-peer.log"'
  [ "$(grep -c 'pane drift' "$REPO/.git/claude-peer.log")" -eq 3 ]
}

@test "ideas seat: a session that touches nothing leaves no drift note, even in a worktree that was on a branch" {
  git -C "$REPO" worktree add -q -b onbranch "$REPO/.claude/worktrees/alpha"
  FAKE_SHELL_SLEEP=1 pane alpha
  press alpha c
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  no grep -q "pane drift" "$REPO/.git/claude-peer.log"
}

# --- the pane's clock: it ends what is finished or forgotten ---------------------------

# clock_env: a registry the stub sessions write their record into (reg.sh, as Claude Code
# does: the record is named for the process, status times are milliseconds) and a tick
# short enough to wait for; the tick is unique to the test, so `ps` can find its sleeps
clock_env() {
  T=$(printf '\t')
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg CLAUDE_PEER_TICK=0.3$$
  mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
  git -C "$REPO" config claude-peer.pane-end-minutes 1
  cat >"$BATS_TEST_TMPDIR/reg.sh" <<'REG'
printf '{"sessionId":"%s","status":"%s","statusUpdatedAt":%s}\n' "${REG_SID:-sess-1}" "$REG_STATUS" \
  $(( ($(date +%s) - REG_AGE * 60) * 1000 )) >"$CLAUDE_CONFIG_DIR/sessions/$PPID.json"
touch -a -t 200001010000 "$CLAUDE_PEER_TTY"   # the Return that started it is old input here
REG
  CLOCK_DO=". '$BATS_TEST_TMPDIR/reg.sh'"
  # CLOCK_SEEN: the stub session stays until the clock has seen its id (at most 30 s), then
  # a second more for a few ticks; a fixed time was missed by a loaded runner's watcher
  CLOCK_SEEN='i=0; until [ -s "$(git rev-parse --absolute-git-dir)/claude-peer.stop.sid" ] || [ $i -ge 300 ]; do sleep 0.1; i=$((i+1)); done; sleep 1'
}

# clock_sleeps: the watchers' sleeps now running
clock_sleeps() { ps -Ao args= | grep -c "[s]leep $CLAUDE_PEER_TICK"; }

@test "pane clock: an idle session past the limit is ended by TERM, the end line says so and names the session, and a card is left that wakes nobody" {
  clock_env
  qpb
  REG_STATUS=idle REG_AGE=120 FAKE_SHELL_DO=$CLOCK_DO FAKE_SHELL_SLEEP=20 pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  grep -Eq "Alpha${T}end${T}Alpha ended after [0-9]+s \(stopped by the pane, idle 1m\)${T}session=sess-1\$" "$REPO/.git/claude-peer.log"
  until_ok 'grep -q "${T}unfinished:w=0:u=0:p=0:s=?:session=sess-1${T}a conversation (left unfinished)" "$REPO/.git/claude-peer.queue"'
  [ "$(grep -c unfinished "$REPO/.git/claude-peer.queue")" -eq 1 ]
  sh "$BIN" queue list --all | grep -q "unfinished"
  run sh "$BIN" queue next
  [ "$status" -eq 3 ]
  [ ! -e "$BATS_TEST_TMPDIR/pb.log" ]
  [ -z "$(ls "$REPO"/.git/worktrees/alpha/claude-peer.stop* 2>/dev/null)" ]
}

@test "pane clock: a session with a fresh status, a busy one and one whose subagent just wrote are left alone" {
  clock_env
  git -C "$REPO" config claude-peer.pane-max 0
  mkdir -p "$CLAUDE_CONFIG_DIR/projects/x/sess-3/subagents"
  REG_STATUS=idle REG_AGE=0 REG_SID=sess-1 FAKE_SHELL_DO="$CLOCK_DO; $CLOCK_SEEN" pane alpha
  REG_STATUS=busy REG_AGE=120 REG_SID=sess-2 FAKE_SHELL_DO="$CLOCK_DO; $CLOCK_SEEN" pane beta
  REG_STATUS=idle REG_AGE=120 REG_SID=sess-3 FAKE_SHELL_DO="$CLOCK_DO; : >'$CLAUDE_CONFIG_DIR/projects/x/sess-3/subagents/agent-1.jsonl'; $CLOCK_SEEN" pane gamma
  press alpha ''
  press beta ''
  press gamma ''
  until_ok '[ "$(grep -c " ended after " "$REPO/.git/claude-peer.log")" -eq 3 ]'
  no grep -q "stopped by" "$REPO/.git/claude-peer.log"
  # each still names its session, which the clock saw at a tick
  grep -Eq "Alpha${T}end${T}.*${T}session=sess-1\$" "$REPO/.git/claude-peer.log"
  grep -Eq "Gamma${T}end${T}.*${T}session=sess-3\$" "$REPO/.git/claude-peer.log"
  [ ! -s "$REPO/.git/claude-peer.queue" ]
}

@test "pane clock: the session's id is replaced whole at a tick, never emptied in place, and a new id reaches the end line" {
  clock_env
  # another inode proves a later tick ran and did not write into the file a kill could catch empty
  cat >"$BATS_TEST_TMPDIR/ids.sh" <<'IDS'
s=$(git rev-parse --absolute-git-dir)/claude-peer.stop.sid
try() { i=0; until eval "$1"; do [ $i -lt 300 ] || return 1; sleep 0.1; i=$((i+1)); done; }
ino() { ls -i "$s" 2>/dev/null | awk '{ print $1 }'; }
try '[ -s "$s" ]' && was=$(ino) && [ -n "$was" ] && try 'now=$(ino); [ -n "$now" ] && [ "$now" != "$was" ]' && echo replaced >>"$IDS_OUT"
REG_SID=sess-2; . "$IDS_REG"
try 'grep -qx sess-2 "$s"' && echo changed >>"$IDS_OUT"
IDS
  export IDS_OUT=$BATS_TEST_TMPDIR/ids.out IDS_REG=$BATS_TEST_TMPDIR/reg.sh
  REG_STATUS=busy REG_AGE=0 REG_SID=sess-1 FAKE_SHELL_DO="$CLOCK_DO; . '$BATS_TEST_TMPDIR/ids.sh'" pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  [ "$(cat "$IDS_OUT")" = "$(printf 'replaced\nchanged')" ]
  grep -Eq "Alpha${T}end${T}.*${T}session=sess-2\$" "$REPO/.git/claude-peer.log"
  [ -z "$(ls "$REPO"/.git/worktrees/alpha/claude-peer.stop* 2>/dev/null)" ]
}

@test "pane clock: a killed pane's leftover id, whole or half written, is not the next session's and none is left after it, also with pane-end-minutes 0" {
  clock_env
  git -C "$REPO" config claude-peer.pane-end-minutes 0
  git -C "$REPO" worktree add -q --detach "$REPO/.claude/worktrees/alpha"
  local s=$REPO/.git/worktrees/alpha/claude-peer.stop.sid
  echo sess-old >"$s"
  echo sess-old >"$s.tmp"
  # no clock runs here, so nothing else writes these two: the session lists what the start
  # left of them, then leaves a half-written id as a clock killed before its move does
  FAKE_SHELL_DO="{ ls '$s' '$s.tmp' 2>/dev/null; echo started; } >'$BATS_TEST_TMPDIR/at-start'; : >'$s.tmp'" FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  grep -Eq "Alpha${T}end${T}.*${T}session=-\$" "$REPO/.git/claude-peer.log"
  [ "$(cat "$BATS_TEST_TMPDIR/at-start")" = started ]
  [ -z "$(ls "$REPO"/.git/worktrees/alpha/claude-peer.stop* 2>/dev/null)" ]
}

@test "pane clock: a terminal typed at within the limit keeps an idle session, one not typed at for the limit does not" {
  clock_env
  REG_STATUS=idle REG_AGE=120 FAKE_SHELL_DO="$CLOCK_DO; touch -a \"\$CLAUDE_PEER_TTY\"" FAKE_SHELL_SLEEP=3 pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  no grep -q "stopped by" "$REPO/.git/claude-peer.log"
  # the same session with input two minutes ago (the limit is one) is ended
  REG_STATUS=idle REG_AGE=120 FAKE_SHELL_DO="$CLOCK_DO; touch -a -d '-2 minutes' \"\$CLAUDE_PEER_TTY\" 2>/dev/null || touch -a -t \$(date -v-2M +%Y%m%d%H%M) \"\$CLAUDE_PEER_TTY\"" FAKE_SHELL_SLEEP=20 pane beta
  press beta ''
  until_ok 'grep -q "Beta ended after" "$REPO/.git/claude-peer.log"'
  grep -Eq "Beta${T}end${T}.*\(stopped by the pane, idle 1m\)" "$REPO/.git/claude-peer.log"
}

@test "pane clock: after a verdict the shorter limit applies and no unfinished card is added" {
  clock_env
  git -C "$REPO" config claude-peer.pane-end-minutes 500
  git -C "$REPO" config claude-peer.pane-done-minutes 1
  REG_STATUS=idle REG_AGE=120 FAKE_SHELL_DO="$CLOCK_DO; sh '$BIN' queue add --kind ask --as Alpha -- 'a thing for Lead'" FAKE_SHELL_SLEEP=20 pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  grep -Eq "Alpha${T}end${T}.*\(stopped by the pane, finished\)${T}session=sess-1\$" "$REPO/.git/claude-peer.log"
  sleep 0.5   # the card, when there is one, is added just after the end line
  [ "$(grep -c "${T}add${T}" "$REPO/.git/claude-peer.queue")" -eq 1 ]
  no grep -q unfinished "$REPO/.git/claude-peer.queue"
}

@test "pane clock: a pane-done-minutes of 0 keeps the long limit after a verdict" {
  clock_env
  git -C "$REPO" config claude-peer.pane-end-minutes 500
  git -C "$REPO" config claude-peer.pane-done-minutes 0
  REG_STATUS=idle REG_AGE=120 FAKE_SHELL_DO="$CLOCK_DO; sh '$BIN' queue add --kind ask --as Alpha -- 'a thing for Lead'" FAKE_SHELL_SLEEP=3 pane alpha
  press alpha ''
  until_ok 'grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  no grep -q "stopped by" "$REPO/.git/claude-peer.log"
}

@test "pane clock: one watcher while a session runs, none after it, none for a hand-off or with pane-end-minutes 0" {
  clock_env
  local count="$BATS_TEST_TMPDIR/count.sh"
  cat >"$count" <<'CNT'
n=0
for i in 1 2 3 4 5 6 7 8 9 10; do
  c=$(ps -Ao args= | grep -c "[s]leep $CLAUDE_PEER_TICK")
  [ "$c" -le "$n" ] || n=$c
  sleep 0.05
done
echo "$n" >"$1"
CNT
  REG_STATUS=busy REG_AGE=0 FAKE_SHELL_DO="$CLOCK_DO; sh '$count' '$BATS_TEST_TMPDIR/n.alpha'" FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  until_ok '[ -f "$BATS_TEST_TMPDIR/n.alpha" ] && grep -q "Alpha ended after" "$REPO/.git/claude-peer.log"'
  [ "$(cat "$BATS_TEST_TMPDIR/n.alpha")" -eq 1 ]
  until_ok '[ "$(clock_sleeps)" -eq 0 ]'
  # a hand-off is the control arm: no clock
  REG_STATUS=busy REG_AGE=0 FAKE_SHELL_DO="$CLOCK_DO; sh '$count' '$BATS_TEST_TMPDIR/n.beta'" FAKE_SHELL_SLEEP=1 pane beta
  CLAUDE_PID=4242 sh "$BIN" start beta --handoff do it >/dev/null
  until_ok '[ -f "$BATS_TEST_TMPDIR/n.beta" ] && grep -q "Beta${T}gone" "$REPO/.git/claude-peer.log"'
  [ "$(cat "$BATS_TEST_TMPDIR/n.beta")" -eq 0 ]
  # pane-end-minutes 0 never ends a session
  git -C "$REPO" config claude-peer.pane-end-minutes 0
  REG_STATUS=busy REG_AGE=0 FAKE_SHELL_DO="$CLOCK_DO; sh '$count' '$BATS_TEST_TMPDIR/n.gamma'" FAKE_SHELL_SLEEP=1 pane gamma
  press gamma ''
  until_ok '[ -f "$BATS_TEST_TMPDIR/n.gamma" ] && grep -q "Gamma ended after" "$REPO/.git/claude-peer.log"'
  [ "$(cat "$BATS_TEST_TMPDIR/n.gamma")" -eq 0 ]
}

@test "pane clock: a pane that is killed takes its watcher and the sleep with it" {
  clock_env
  REG_STATUS=busy REG_AGE=0 FAKE_SHELL_DO=$CLOCK_DO FAKE_SHELL_SLEEP=20 pane alpha
  press alpha ''
  until_ok '[ "$(clock_sleeps)" -ge 1 ]'
  kill "$LAST_PANE"
  until_ok '[ "$(clock_sleeps)" -eq 0 ]'
}

@test "queue add: an unfinished card is listed and never offered, and wakes nobody even with nothing in flight" {
  qpb
  run sh "$BIN" queue add --kind unfinished --session abc-1 -- "a conversation (left unfinished)"
  [ "$status" -eq 0 ]
  [ "$output" = Q1 ]
  sleep 0.3
  [ ! -e "$BATS_TEST_TMPDIR/pb.log" ]
  no grep -q "nothing is in flight" .git/claude-peer.log
  sh "$BIN" queue list | grep -q "unfinished"
  run sh "$BIN" queue next
  [ "$status" -eq 3 ]
}

# --- a card at birth: queue shape and the shaping state ------------------------------
# Idea files and fixture shape lines for the cards that exist before an idea has a verdict.

# ideafile <slug> <title> [<goal line>]: a complete idea file under the reports directory
# of the fixture repository, on stdout its path
ideafile() {
  local f="$XDG_STATE_HOME/claude-reports/proj/idea-$1.md" h
  mkdir -p "${f%/*}"
  : >"$f"
  [ -z "$2" ] || printf '# %s\n\n' "$2" >>"$f"
  for h in Goal Matters Constraints Decided Open Next; do
    if [ "$h" = Goal ]; then printf '## Goal\n%s\n\n' "${3:-the goal of $1}" >>"$f"
    else printf '## %s\nsomething under %s\n\n' "$h" "$h" >>"$f"; fi
  done
  printf '%s\n' "$f"
}

# qshape <hours ago> <id> <who> <SID or -> <title> <file>: a shape line written that long ago
qshape() {
  printf '%s\t%s\tshape\t%s\tsession=%s:by=session:similar=-\t%s\t%s\n' "$(ago $(( $1 * 3600 + 600 )))" "$2" "$3" "$4" "$5" "$6" >>"$REPO/$Q"
}

@test "queue shape: a first call prints Q1 and writes one line with the title from the # line; the same call again writes nothing; another session writes a second line with the same id; a missing file is exit 1" {
  f=$(ideafile one "A first idea")
  run sh "$BIN" queue shape --session s-1 --as Ideas -- "$f"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2-7 "$REPO/$Q" | tr '\t' ' ')" = "Q1 shape Ideas session=s-1:by=session:similar=0 A first idea $f" ]
  run sh "$BIN" queue shape --session s-1 --as Ideas -- "$f"
  [ "$output" = Q1 ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 1 ]
  run sh "$BIN" queue shape --session s-2 -- "$f"
  [ "$output" = Q1 ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 2 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f2-3,5 | tr '\t' ' ')" = "Q1 shape session=s-2:by=session:similar=-" ]
  # a changed title is a new line; another file is another card
  sed -i.bak 's/^# A first idea/# A first idea, renamed/' "$f"
  run sh "$BIN" queue shape --session s-2 -- "$f"
  [ "$output" = Q1 ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq 3 ]
  run sh "$BIN" queue shape --session s-3 -- "$(ideafile two "Another")"
  [ "$output" = Q2 ]
  # the session comes from the environment when --session is not given
  CLAUDE_CODE_SESSION_ID=env-1 run sh "$BIN" queue shape -- "$(ideafile three "Third")"
  [ "$output" = Q3 ]
  [[ "$(tail -n 1 "$REPO/$Q" | cut -f5)" == session=env-1:* ]]
  n=$(wc -l <"$REPO/$Q" | tr -d ' ')
  run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$BATS_TEST_TMPDIR/nothing.md"
  [ "$status" -eq 1 ]; [ -z "$output" ]
  [ "$stderr" = "claude-peer: queue shape: no such file: $BATS_TEST_TMPDIR/nothing.md" ]
  [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq "$n" ]
  # a card is always recorded by the session: there is no --by
  run sh "$BIN" queue shape --by session -- "$f"
  [ "$status" -eq 2 ]
}

@test "queue shape: the title is the # line, else the first line under ## Goal, else the file name" {
  d="$XDG_STATE_HOME/claude-reports/proj"
  mkdir -p "$d"
  printf '## Goal\n\nthe goal line\nmore\n\n## Next\nx\n' >"$d/idea-no-heading.md"
  run sh "$BIN" queue shape -- "$d/idea-no-heading.md"
  [ "$(tail -n 1 "$REPO/$Q" | cut -f6)" = "the goal line" ]
  printf 'nothing of use\n' >"$d/idea-plain-file-name.md"
  run sh "$BIN" queue shape -- "$d/idea-plain-file-name.md"
  [ "$(tail -n 1 "$REPO/$Q" | cut -f6)" = "plain file name" ]
  # a long title is cut to 80 characters
  long=$(printf 'x%.0s' $(seq 1 100))
  run sh "$BIN" queue shape -- "$(ideafile long "$long")"
  [ "$(tail -n 1 "$REPO/$Q" | cut -f6 | tr -d '\n' | wc -c | tr -d ' ')" -eq 80 ]
}

@test "queue shape: a shaping card is in no reading Lead makes, wakes nobody and writes no log line" {
  qpb
  qshape 3 Q1 Ideas s-1 "First" "$(ideafile one First)"
  run sh "$BIN" queue shape --session s-2 -- "$(ideafile two Second)"
  [ "$output" = Q2 ]
  run sh "$BIN" queue list
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run sh "$BIN" queue next
  [ "$status" -eq 3 ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "shaping Q2,shaping Q1," ]
  run qhook "$(qhook_payload 'gh pr merge 3')"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  sleep 0.3
  [ ! -e "$BATS_TEST_TMPDIR/pb.log" ]
  [ ! -e .git/claude-peer.log ]
  # show and set work on it
  run sh "$BIN" queue show Q1
  [ "$status" -eq 0 ]
  run sh "$BIN" queue set Q1 prio=2
  [ "$status" -eq 0 ]
  run sh "$BIN" queue list
  [ -z "$output" ]
}

@test "queue shape: take, done and reopen on a shaping card are exit 3 and write nothing; park then reopen is shaping again; drop works" {
  qshape 3 Q1 Ideas s-1 "First" "$(ideafile one First)"
  n=$(wc -l <"$REPO/$Q" | tr -d ' ')
  for v in take done reopen; do
    run sh "$BIN" queue "$v" Q1
    [ "$status" -eq 3 ]
    [ "$(wc -l <"$REPO/$Q" | tr -d ' ')" -eq "$n" ]
  done
  run sh "$BIN" queue park Q1 later
  [ "$status" -eq 0 ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1 | head -n 1)" = parked ]
  run sh "$BIN" queue reopen Q1
  [ "$status" -eq 0 ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1 | head -n 1)" = shaping ]
  run sh "$BIN" queue list
  [ -z "$output" ]
  run sh "$BIN" queue drop Q1 not wanted
  [ "$status" -eq 0 ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1 | head -n 1)" = dropped ]
}

@test "queue add: from the session of a shaping card it is that card's id and the card is waiting; another file or no session is a new id; a second add after the promotion is a new id; an ask never reuses" {
  qpb
  f=$(ideafile one First)
  qshape 3 Q1 Ideas s-1 "First" "$f"
  qshape 2 Q2 Ideas s-2 "Second" "$(ideafile two Second)"
  CLAUDE_CODE_SESSION_ID=s-1 run sh "$BIN" queue add -- "Do the first thing" "$(qidea other)"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]
  run sh "$BIN" queue list
  [ "$(qids)" = "Q1 " ]
  [ "$(printf '%s\n' "$output" | cut -f12)" = "Do the first thing" ]
  run sh "$BIN" queue show Q1
  [ "$(printf '%s\n' "$output" | grep -c 'Q1')" -eq 2 ]
  # the same session again: the card is waiting now, so a new id
  CLAUDE_CODE_SESSION_ID=s-1 run sh "$BIN" queue add -- "Another from the same session" "$(qidea other2)"
  [ "$output" = Q3 ]
  # --session names it too, for a plan whose file is another path
  run sh "$BIN" queue add --kind plan --session s-2 -- "A plan" "$(qidea plan1)"
  [ "$output" = Q2 ]
  # no session, another file: new
  run sh "$BIN" queue add -- "Unrelated" "$(qidea other3)"
  [ "$output" = Q4 ]
  # the idea file names it as well
  qshape 1 Q5 Ideas - "Fifth" "$(ideafile five Fifth)"
  run sh "$BIN" queue add -- "Fifth, done" "$XDG_STATE_HOME/claude-reports/proj/idea-five.md"
  [ "$output" = Q5 ]
  # an ask and an unfinished card never reuse
  qshape 1 Q6 Ideas s-6 "Sixth" "$(ideafile six Sixth)"
  CLAUDE_CODE_SESSION_ID=s-6 run sh "$BIN" queue add --kind ask --session s-6 -- "A question"
  [ "$output" = Q7 ]
  run sh "$BIN" queue add --kind unfinished --session s-6 -- "left unfinished"
  [ "$output" = Q8 ]
  # a promoted card is written as the caller passed it: no session= the caller did not pass
  [ "$(awk -F'\t' '$2 == "Q1" && $3 == "add" { print $5 }' "$REPO/$Q")" = "idea:w=0:u=0:p=0:s=?" ]
}

@test "verdict_since: false after a shape line, true after the promotion" {
  eval "$(sed -n '/^queue_file() /p;/^verdict_since() {/,/^}/p' "$BIN")"
  cd "$REPO"
  start=$(( $(date +%s) - 60 ))
  qshape 0 Q1 Ideas s-1 "First" "$(ideafile one First)"
  no verdict_since Ideas "$start"
  CLAUDE_CODE_SESSION_ID=s-1 sh "$BIN" queue add --as Ideas -- "Do it" "$(qidea other)"
  verdict_since Ideas "$start"
}

# --- the reader: ideas and ideas similar ---------------------------------------------

# oldfile <hours> <file>: its modification time that long ago, and ten minutes
oldfile() { python3 -c 'import os, sys, time; t = time.time() - int(sys.argv[1]) * 3600 - 600; os.utime(sys.argv[2], (t, t))' "$1" "$2"; }

# qev <hours ago> <id> <event> <who> <value> <text>: a line of that event, written that long ago
qev() { printf '%s\t%s\t%s\t%s\t%s\t%s\t-\n' "$(ago $(( $1 * 3600 + 600 )))" "$2" "$3" "$4" "$5" "$6" >>"$REPO/$Q"; }

# idea_live <SID> <name>: a live session in the registry of $CLAUDE_CONFIG_DIR (the sleep is
# on PANES, which teardown kills)
idea_live() {
  mkdir -p "$BATS_TEST_TMPDIR/cfg/sessions"
  sleep 300 3>&- &
  PANES="$PANES $!"
  printf '{"pid":%s,"name":"%s","status":"idle","sessionId":"%s"}\n' "$!" "$2" "$1" >"$BATS_TEST_TMPDIR/cfg/sessions/$!.json"
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
}

# idea_dead <SID> <name>: the same record, its pid that of a process that has ended
idea_dead() {
  mkdir -p "$BATS_TEST_TMPDIR/cfg/sessions"
  sleep 0 3>&- &
  local p=$!
  wait "$p"
  printf '{"pid":%s,"name":"%s","status":"idle","sessionId":"%s"}\n' "$p" "$2" "$1" >"$BATS_TEST_TMPDIR/cfg/sessions/$p.json"
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
}

# idea_transcript_at <SID>: Claude Code's transcript of that session, in $CLAUDE_CONFIG_DIR
idea_transcript_at() {
  mkdir -p "$CLAUDE_CONFIG_DIR/projects/x"
  : >"$CLAUDE_CONFIG_DIR/projects/x/$1.jsonl"
}

# chars: the characters of each input line (bytes but UTF-8 continuation bytes, in the C
# locale), so a width measures the same under every locale
chars() { LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{ print length($0) }'; }

@test "ideas: open ideas come newest first, then the parked, a card and its own file are one row, --all adds the dropped" {
  fa=$(ideafile alpha "Alpha idea"); oldfile 5 "$fa"
  fb=$(ideafile beta "Beta idea"); oldfile 10 "$fb"
  qshape 3 Q1 Ideas s-1 "Beta idea" "$fb"
  fc=$(ideafile gamma "Gamma idea"); oldfile 10 "$fc"
  qshape 6 Q2 Ideas s-2 "Gamma idea" "$fc"
  qline 2 Q2 "idea:w=0:u=0:p=0:s=?" "Gamma, for Lead" "$fc"
  fd=$(ideafile delta "Delta idea"); oldfile 10 "$fd"
  qshape 4 Q3 Ideas s-3 "Delta idea" "$fd"
  qev 1 Q3 park Ideas - later
  fe=$(ideafile epsilon "Epsilon idea"); oldfile 10 "$fe"
  qshape 8 Q4 Ideas s-4 "Epsilon idea" "$fe"
  qev 7 Q4 drop Ideas - "not wanted"
  run sh "$BIN" ideas
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ' | tr '\n' ',')" = "waiting Q2 2h,shaping Q1 3h,shaping - 5h,parked Q3 1h," ]
  [ "$(printf '%s\n' "$output" | cut -f4 | tr '\n' ',')" = "s-2,s-1,-,s-3," ]
  # the title is the file's, not the card's text
  [ "$(printf '%s\n' "$output" | cut -f6 | tr '\n' ',')" = "Gamma idea,Beta idea,Alpha idea,Delta idea," ]
  [ "$(printf '%s\n' "$output" | cut -f7 | tr '\n' ',')" = "$fc,$fb,$fa,$fd," ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' '{ print NF }' | sort -u)" = 7 ]
  run sh "$BIN" ideas --all
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ' | tail -n 1)" = "dropped Q4 7h" ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 5 ]
  [ "$(printf '%s\n' "$output" | cut -f7 | sort | uniq -d | wc -l | tr -d ' ')" -eq 0 ]
}

@test "ideas: an unfinished card that shares a session with another row is not a row; one with a session of its own is; an ask with neither file nor session is not" {
  f=$(ideafile one First); oldfile 10 "$f"
  qshape 3 Q1 Ideas s-1 First "$f"
  qline 2 Q2 "unfinished:w=0:u=0:p=0:s=?:session=s-1" "(left unfinished)"
  qline 1 Q3 "unfinished:w=0:u=0:p=0:s=?:session=s-9" "a conversation (left unfinished)"
  qline 1 Q4 "ask:w=0:u=0:p=0:s=?" "a question"
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | cut -f1-4,6,7 | tr '\t' ' ' | tr '\n' ',')" = "unfinished Q3 1h s-9 a conversation (left unfinished) -,shaping Q1 3h s-1 First $f," ]
}

@test "ideas: a live session marks its row with the record's name; a record whose pid is dead does not" {
  f1=$(ideafile one First); oldfile 10 "$f1"
  f2=$(ideafile two Second); oldfile 10 "$f2"
  qshape 3 Q1 Ideas s-1 First "$f1"
  qshape 2 Q2 Ideas s-2 Second "$f2"
  idea_live s-1 proj-ideas
  idea_dead s-2 gone-ideas
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | cut -f2,5 | tr '\t' ' ' | tr '\n' ',')" = "Q2 -,Q1 proj-ideas," ]
}

@test "ideas --width: eight columns, every display the same number of characters and none over the width, in any locale" {
  long="A very long idea title that goes on and on and on for ages"
  f1=$(ideafile one "$long"); oldfile 10 "$f1"
  f2=$(ideafile two "Café idea"); oldfile 10 "$f2"
  f3=$(ideafile three "Short"); oldfile 10 "$f3"
  qshape 5 Q1 Ideas s-1 "$long" "$f1"
  qline 4 Q1 "idea:w=0:u=0:p=0:s=?" "Do the long one" "$f1"
  qshape 3 Q2 Ideas s-2 "Café idea" "$f2"
  qshape 2 Q3 Ideas s-3 Short "$f3"
  idea_live s-2 proj-ideas
  run sh "$BIN" ideas --width 40
  [ "$status" -eq 0 ]
  first=$output
  [ "$(printf '%s\n' "$output" | awk -F'\t' '{ print NF }' | sort -u)" = 8 ]
  [ "$(printf '%s\n' "$output" | cut -f8 | chars | sort -u | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | cut -f8 | chars | sort -u)" -le 40 ]
  printf '%s\n' "$output" | cut -f8 | grep -q '^A very long idea title… · with Lead · 4h$'
  printf '%s\n' "$output" | cut -f8 | grep -q '^Café idea  *· open  *· 3h$'
  printf '%s\n' "$output" | cut -f8 | grep -q '^Short  *· shaping  *· 2h$'
  run env LC_ALL=C sh "$BIN" ideas --width 40
  [ "$output" = "$first" ]
  run sh "$BIN" ideas --width 29
  [ "$status" -eq 2 ]
}

@test "ideas similar: three shared words with a title or first Goal sentence is a row; two, or words only in a later sentence, is not" {
  f1=$(ideafile pick "Picker of ideas for the ideas pane" "Show the operator their ideas to resume when the pane waits. A second sentence mentions queue cards sessions transcripts.")
  qshape 9 Q1 Ideas s-1 "Picker of ideas for the ideas pane" "$f1"
  qev 8 Q1 park Ideas - later
  f2=$(ideafile res "Operator ideas resume" "Resume ideas.")
  qshape 7 Q2 Ideas s-2 "Operator ideas resume" "$f2"
  qev 6 Q2 drop Ideas - "no longer wanted"
  oldfile 20 "$f1"; oldfile 20 "$f2"
  run sh "$BIN" ideas similar -- show the operator ideas
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ' | head -n 1)" = "3 parked Q1" ]
  run sh "$BIN" ideas similar -- operator ideas
  [ "$status" -eq 3 ]; [ -z "$output" ]
  run sh "$BIN" ideas similar -- operator ideas banana kiwi
  [ "$status" -eq 3 ]
  # in the later sentences of the Goal only
  run sh "$BIN" ideas similar -- queue cards sessions
  [ "$status" -eq 3 ]
  # more words in common first; a dropped idea is found
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ' | tr '\n' ',')" = "4 parked Q1,3 dropped Q2," ]
  # the least number of words: 5 finds nothing here, 1 and 2 are 3, 0 is off
  git config claude-peer.idea-match 5
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 3 ]
  git config claude-peer.idea-match 1
  run sh "$BIN" ideas similar -- operator ideas
  [ "$status" -eq 3 ]
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 0 ]
  git config claude-peer.idea-match 0
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 3 ]
  git config claude-peer.idea-match many
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 0 ]
  git config --unset claude-peer.idea-match
  # --file never returns its own idea
  run sh "$BIN" ideas similar --file "$f1"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f2,3 | tr '\t' ' ')" = "dropped Q2" ]
  run sh "$BIN" ideas similar
  [ "$status" -eq 2 ]
}

@test "queue shape: a new idea prints the ideas that read like it and writes how many; an update prints the id alone; a new idea like none prints the id alone" {
  f1=$(ideafile pick "Picker of ideas for the ideas pane" "Show the operator their ideas to resume when the pane waits.")
  qshape 9 Q1 Ideas s-1 "Picker of ideas for the ideas pane" "$f1"
  qev 8 Q1 park Ideas - later
  oldfile 20 "$f1"
  f2=$(ideafile like "Show operator ideas to resume" "The pane lists them.")
  run sh "$BIN" queue shape --session s-2 -- "$f2"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -n 1)" = Q2 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 2 ]
  [ "$(printf '%s\n' "$output" | sed -n 2p | cut -f1-4 | tr '\t' ' ')" = "similar 5 parked Q1" ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f5)" = "session=s-2:by=session:similar=1" ]
  run sh "$BIN" queue shape --session s-3 -- "$f2"
  [ "$output" = Q2 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f5)" = "session=s-3:by=session:similar=-" ]
  f3=$(ideafile cook "Cook dinner for guests" "Buy vegetables and bread.")
  run sh "$BIN" queue shape --session s-4 -- "$f3"
  [ "$output" = Q3 ]
  [ "$(tail -n 1 "$REPO/$Q" | cut -f5)" = "session=s-4:by=session:similar=0" ]
}

@test "ideas: outside a repository it is exit 1; from a slot worktree and with a directory it reads the main checkout's ideas" {
  f=$(ideafile one First); oldfile 10 "$f"
  qshape 3 Q1 Ideas s-1 First "$f"
  run sh "$BIN" ideas
  main=$output
  [ -n "$main" ]
  git worktree add -q "$REPO/.claude/worktrees/x" -b wt-x
  cd "$REPO/.claude/worktrees/x"
  run sh "$BIN" ideas
  [ "$output" = "$main" ]
  mkdir "$BATS_TEST_TMPDIR/out"
  cd "$BATS_TEST_TMPDIR/out"
  run sh "$BIN" ideas
  [ "$status" -eq 1 ]
  run sh "$BIN" ideas similar -- operator ideas resume pane
  [ "$status" -eq 1 ]
  run sh "$BIN" ideas "$REPO"
  [ "$output" = "$main" ]
}

@test "idea_transcript: true when Claude Code has the session's transcript in a profile directory" {
  eval "$(sed -n '/^profile_dirs() {/,/^}/p;/^idea_transcript() {/,/^}/p' "$BIN")"
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
  mkdir -p "$CLAUDE_CONFIG_DIR"
  idea_transcript_at s-1
  idea_transcript s-1
  no idea_transcript s-2
}

# --- the Ideas pane: the wait screen -------------------------------------------------
# The pane of slot `ideas` lists ideas where every other pane lists contexts. Rows of the
# fixture: 1 New idea, 2 Beta (a card, session s-1), 3 Alpha (a file no card names), 4 Delta
# (parked, session s-2).

# ideas_fix: three ideas in the order above; the list picker
ideas_fix() {
  local fa fb fd
  fa=$(ideafile alpha "Alpha idea"); oldfile 10 "$fa"
  fb=$(ideafile beta "Beta idea"); oldfile 10 "$fb"
  fd=$(ideafile delta "Delta idea"); oldfile 10 "$fd"
  qshape 3 Q1 Ideas s-1 "Beta idea" "$fb"
  qshape 5 Q2 Ideas s-2 "Delta idea" "$fd"
  qev 1 Q2 park Ideas - later
  FA=$fa FB=$fb FD=$fd
  git config --global claude-peer.picker list
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
  mkdir -p "$CLAUDE_CONFIG_DIR"
}

# isl_args <file>: the arguments after the Ideas session's name; isl_n <file> <n> waits for n
isl_args() { sed -n '/^A:proj-ideas$/,$p' "$1" | sed 1d; }
isl_n() { until_ok "[ \"\$(isl_args '$1' | wc -l | tr -d ' ')\" -ge $2 ]"; }

ISLHINT='n new idea, typed · q shell'

@test "ideas pane: slot ideas lists New idea and the ideas, parked last, and no context rows; another slot lists what it always did" {
  ideas_fix
  FAKE_SHELL_SLEEP=2 pane ideas
  pane_says ideas "$ISLHINT"
  o=$BATS_TEST_TMPDIR/pane-ideas.out
  [ "$(grep -E '^ ?[0-9]+  ' "$o" | sed -E 's/^ ?[0-9]+  //; s/ +· .*//' | tr '\n' ',')" = "New idea,Beta idea,Alpha idea,Delta idea," ]
  grep -qE '^ 2  Beta idea +· shaping +· +3h$' "$o"
  grep -qE '^ 4  Delta idea +· parked +· +1h$' "$o"
  grep -qF 'Ideas ▸' "$o"
  no grep -qE 'Pick up the last conversation|Choose an earlier|Drop to a shell|A new session, no prompt' "$o"
  pane alpha
  pane_says alpha "$LISTHINT"
  grep -qx ' 1  fresh     A new session, no prompt' "$BATS_TEST_TMPDIR/pane-alpha.out"
}

@test "ideas pane: claude-peer.ideas false gives slot ideas the generic list" {
  ideas_fix
  git config --global claude-peer.ideas false
  pane ideas
  pane_says ideas "$LISTHINT"
  no grep -q 'New idea' "$BATS_TEST_TMPDIR/pane-ideas.out"
}

@test "ideas pane: Return starts a session with no prompt and no --resume; n asks for a line and starts it" {
  ideas_fix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  typeline ideas ''
  isl_n "$raw" 4
  [ "$(isl_args "$raw" | head -n 1)" = "A:--disallowedTools" ]
  [ "$(isl_args "$raw" | wc -l | tr -d ' ')" -eq 4 ]
  no grep -q -e '--resume' "$raw"
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  typeline ideas n
  pane_says ideas 'Idea: '
  typeline ideas 'a new thought'
  isl_n "$raw" 9
  [ "$(isl_args "$raw" | tail -n 1)" = "A:a new thought" ]
}

@test "ideas pane: a row with a session and a transcript resumes by id, the seat's arguments follow and no --model is passed" {
  ideas_fix
  idea_transcript_at s-1
  git config claude-peer.model opus
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  pane_says ideas "$ISLHINT"
  typeline ideas 2
  isl_n "$raw" 6
  [ "$(isl_args "$raw" | sed -n 1,2p | tr '\n' ' ')" = "A:--resume A:s-1 " ]
  [ "$(isl_args "$raw" | sed -n 3p)" = "A:--disallowedTools" ]
  [ "$(isl_args "$raw" | wc -l | tr -d ' ')" -eq 6 ]
  no grep -q -e '--model' "$raw"
}

@test "ideas pane: a row whose transcript is gone, and a row with no session, start fresh from the file and tell the session to link itself" {
  ideas_fix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  typeline ideas 2
  isl_n "$raw" 5
  no grep -q -e '--resume' "$raw"
  [ "$(isl_args "$raw" | tail -n 1)" = "A:Continue this idea. Its file is $FB: read it first, then run claude-peer queue shape $FB so this session is the one the pane's list brings back, and carry on from its Open and Next." ]
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  typeline ideas 3
  isl_n "$raw" 10
  [[ "$(isl_args "$raw" | tail -n 1)" == "A:Continue this idea. Its file is $FA: read it first, then run claude-peer queue shape $FA "* ]]
  no grep -q -e '--resume' "$raw"
}

@test "ideas pane: a row that is open in another pane is not opened twice; the line is printed and the list is drawn again" {
  ideas_fix
  idea_transcript_at s-1
  idea_live s-1 proj-ideas
  pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  typeline ideas 2
  pane_says ideas 'claude-peer: Beta idea is open in proj-ideas; it comes back here when that session ends'
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  [ "$(shell_runs)" -eq 0 ]
  grep -qE '^ 2  Beta idea +· open +· +3h$' "$BATS_TEST_TMPDIR/pane-ideas.out"
}

@test "ideas pane: a resume that ends at once is said once and the next pick of that idea starts fresh from its file" {
  ideas_fix
  idea_transcript_at s-1
  cat >"$BATS_TEST_TMPDIR/bin/failshell" <<'STUB'
#!/bin/sh
echo "args=$*" >>"$FAKE_SHELL_LOG"
exit 3
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/failshell"
  export SHELL=$BATS_TEST_TMPDIR/bin/failshell
  pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  typeline ideas 2
  pane_says ideas 'claude-peer: that session did not open (exit 3); pick the idea again to start it fresh from its file'
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  grep -q -e '--resume s-1' "$FAKE_SHELL_LOG"
  typeline ideas 2
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  [ "$(grep -c -e '--resume' "$FAKE_SHELL_LOG")" -eq 1 ]
  tail -n 1 "$FAKE_SHELL_LOG" | grep -qF "Continue this idea. Its file is $FB"
  [ "$(pane_count ideas 'that session did not open')" -eq 1 ]
}

@test "ideas pane: the fresh-tree rule holds for New idea and an idea started from its file, and not for a resume" {
  remote_head
  ideas_fix
  idea_transcript_at s-1
  sh "$BIN" run --as ideas </dev/null >/dev/null
  wt=$REPO/.claude/worktrees/ideas
  old=$(git -C "$wt" rev-parse HEAD)
  git update-ref refs/remotes/origin/main "$(git rev-parse HEAD)"
  head=$(git rev-parse origin/HEAD)
  [ "$head" != "$old" ]
  FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  # a resume leaves the slot where it was
  typeline ideas 2
  until_ok '[ "$(shell_runs)" -eq 2 ]'
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ]
  # an idea started fresh from its file moves it
  typeline ideas 3
  until_ok '[ "$(git -C "$wt" rev-parse HEAD)" = "$head" ]'
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 3 ]'
  git -C "$wt" checkout -q --detach "$old"
  # so does New idea
  typeline ideas ''
  until_ok '[ "$(git -C "$wt" rev-parse HEAD)" = "$head" ]'
}

@test "ideas pane: after an idea pick has ended, a hand-off start gets no --resume and none of the seat's arguments" {
  ideas_fix
  idea_transcript_at s-1
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  pane_says ideas "$ISLHINT"
  typeline ideas 2
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  : >"$raw"
  CLAUDE_PID=4242 run sh "$BIN" start ideas --handoff fix thing
  [ "$status" -eq 0 ]
  isl_n "$raw" 1
  [ "$(isl_args "$raw" | wc -l | tr -d ' ')" -eq 1 ]
  no grep -q -e '--resume' -e 'disallowedTools' "$raw"
}

@test "ideas pane: with fzf the rows are the ideas, the prompt is Ideas, ctrl-t alone is expected; a pick resumes, ^T and exit 1 with a query start that line" {
  ideas_fix
  idea_transcript_at s-1
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_OUT=$'\n\n@i1\tBeta idea\n' FAKE_SHELL_SLEEP=2 pane ideas
  until_ok 'grep -q -e "--resume s-1" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  [ "$(cut -f1 "$FAKE_FZF_LOG.rows" | tr '\n' ' ')" = "@new @i1 @i2 @i3 " ]
  grep -qx -- '--prompt=Ideas ▸ ' "$FAKE_FZF_LOG"
  grep -qx -- '--expect=ctrl-t' "$FAKE_FZF_LOG"
  fzf_header | grep -q '↵ open · ^T new idea from what you typed · esc hide'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_OUT=$'a typed idea\nctrl-t\n@new\tNew idea\n' FAKE_SHELL_SLEEP=2 pane ideas
  until_ok 'grep -q "claude-peer proj-ideas a typed idea\$" "$FAKE_SHELL_LOG"'
  until_ok '[ "$(fzf_calls)" -eq 2 ]'
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'another idea\n\n' FAKE_SHELL_SLEEP=2 pane ideas
  until_ok 'grep -q "claude-peer proj-ideas another idea\$" "$FAKE_SHELL_LOG"'
}

@test "ideas pane: art --screen shows the Ideas quiet block for slot ideas and today's for another slot" {
  git config --global claude-peer.picker list
  CLAUDE_PEER_SIZE='24 80' run sh "$BIN" art --screen --slot ideas
  [ "$status" -eq 0 ]
  [[ "$output" == *'✻ '*'Ideas'*' · proj'* ]]
  [[ "$output" == *'⏎ ideas · c continue · q shell'* ]]
  CLAUDE_PEER_SIZE='24 80' run sh "$BIN" art --screen --slot alpha
  [[ "$output" == *'⏎ picker · c continue · q shell'* ]]
  CLAUDE_PEER_SIZE='12 60' run sh "$BIN" art --screen --slot ideas
  [ "$output" = 'Ideas: Return lists the ideas, c continues the last session, q leaves a shell' ]
}

# --- the Ideas pane: the typed line's duplicate check ---------------------------------

# dup_fix [two]: ideas_fix plus an idea (card Q3, session s-9 with a transcript) that a line
# about "nightly backup rotation" reads like; with an argument a second one (a file, no card)
dup_fix() {
  ideas_fix
  FM=$(ideafile backup "Rework the nightly backup rotation" "Rotate the nightly backups to cold storage."); oldfile 10 "$FM"
  qshape 10 Q3 Ideas s-9 "Rework the nightly backup rotation" "$FM"
  idea_transcript_at s-9
  if [ -n "${1-}" ]; then
    FN=$(ideafile archive "Nightly backup rotation for the archive" "Keep the archive backups."); oldfile 12 "$FN"
  fi
}

# dup_ask <slot>: n, then the line that matches the fixture; the question is on screen
dup_ask() {
  typeline "$1" n
  pane_says "$1" 'Idea: '
  typeline "$1" 'nightly backup rotation'
}

@test "ideas pane: a typed line that matches shows the block and starts nothing until answered; Return starts the new idea, 1 and r resume the earlier one, anything else draws the list again" {
  dup_fix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  dup_ask ideas
  pane_says ideas 'You had this already: Rework the nightly backup rotation (shaping 10h).'
  pane_says ideas 'Return starts the new idea · 1 or r resumes it: '
  [ "$(shell_runs)" -eq 0 ]
  typeline ideas ''
  isl_n "$raw" 5
  grep -qF 'Earlier ideas the operator was shown and passed over for this one: Q3 (Rework the nightly backup rotation). Do not ask about them again.' "$raw"
  no grep -q -e '--resume' "$raw"
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  dup_ask ideas
  until_ok '[ "$(pane_count ideas "Return starts the new idea")" -eq 2 ]'
  typeline ideas 1
  until_ok 'grep -q -e "--resume" "$raw"'
  grep -qx 'A:s-9' "$raw"
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 3 ]'
  dup_ask ideas
  until_ok '[ "$(pane_count ideas "Return starts the new idea")" -eq 3 ]'
  typeline ideas r
  until_ok '[ "$(grep -c -e "--resume" "$raw")" -eq 2 ]'
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 4 ]'
  runs=$(shell_runs)
  dup_ask ideas
  until_ok '[ "$(pane_count ideas "Return starts the new idea")" -eq 4 ]'
  typeline ideas x
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 5 ]'
  [ "$(shell_runs)" -eq "$runs" ]
}

@test "ideas pane: with two matches the block numbers the second and 2 resumes it" {
  dup_fix two
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  dup_ask ideas
  pane_says ideas 'You had this already:'
  pane_says ideas '  2  '
  grep -qE '^ *2  Nightly backup rotation for the archive \(shaping 12h\)$' "$BATS_TEST_TMPDIR/pane-ideas.out"
  typeline ideas 2
  isl_n "$raw" 5
  [[ "$(isl_args "$raw" | tail -n 1)" == "A:Continue this idea. Its file is $FN"* ]]
  no grep -q -e '--resume' "$raw"
}

@test "ideas pane: a typed line that matches nothing starts at once with no block, and so does a matching line when claude-peer.idea-match is 0" {
  dup_fix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  typeline ideas n
  pane_says ideas 'Idea: '
  typeline ideas 'a wholly different thought'
  isl_n "$raw" 5
  [ "$(isl_args "$raw" | tail -n 1)" = "A:a wholly different thought" ]
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  git config claude-peer.idea-match 0
  dup_ask ideas
  isl_n "$raw" 10
  [ "$(isl_args "$raw" | tail -n 1)" = "A:nightly backup rotation" ]
  no grep -q 'You had this already: Rework' "$BATS_TEST_TMPDIR/pane-ideas.out"
}

@test "ideas pane: with fzf, exit 1 with a query that matches shows the block in the Ideas pane; in slot alpha and in ideas with claude-peer.ideas false it starts the task with no block" {
  dup_fix
  fzfstub
  git config --global claude-peer.picker fzf
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'nightly backup rotation\n\n' FAKE_SHELL_SLEEP=2 pane ideas
  hold_tty ideas
  pane_says ideas 'You had this already: Rework the nightly backup rotation (shaping 10h).'
  [ "$(shell_runs)" -eq 0 ]
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'nightly backup rotation\n\n' FAKE_SHELL_SLEEP=2 pane alpha
  until_ok 'grep -q "claude-peer proj-alpha nightly backup rotation\$" "$FAKE_SHELL_LOG"'
  no grep -q 'You had this already' "$BATS_TEST_TMPDIR/pane-alpha.out"
  kill "$LAST_PANE"; wait "$LAST_PANE" 2>/dev/null || true
  rm -f "$FAKE_FZF_LOG.calls"
  git config --global claude-peer.ideas false
  FAKE_FZF_RC=1 FAKE_FZF_OUT=$'nightly backup rotation\n\n' FAKE_SHELL_SLEEP=2 pane ideas
  until_ok 'grep -q "claude-peer proj-ideas nightly backup rotation\$" "$FAKE_SHELL_LOG"'
  no grep -q 'You had this already' "$BATS_TEST_TMPDIR/pane-ideas.out"
}

@test "ideas pane: a start request while the question is open is served and the question is gone" {
  dup_fix
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  dup_ask ideas
  pane_says ideas 'Return starts the new idea'
  run sh "$BIN" start ideas some other task
  until_ok '[ "$(shell_runs)" -eq 1 ]'
  isl_n "$raw" 5
  [ "$(isl_args "$raw" | tail -n 1)" = "A:some other task" ]
  no grep -q 'Earlier ideas the operator was shown' "$raw"
  until_ok '[ "$(pane_count ideas "$ISLHINT")" -eq 2 ]'
  [ "$(shell_runs)" -eq 1 ]
}

@test "ideas pane: the cap says pick again in slot ideas and Return again in slot alpha" {
  git config --global claude-peer.picker list
  fake_ideas_sessions aa proj
  FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  press ideas ''
  pane_says ideas 'claude-peer: proj-ideas is already open in this repository; pick again to open another'
  FAKE_SHELL_SLEEP=1 pane alpha
  hold_tty alpha
  press alpha ''
  pane_says alpha 'claude-peer: proj-ideas is already open in this repository; Return again opens another'
  [ "$(shell_runs)" -eq 0 ]
}

# --- the queue reaches the Discussion ------------------------------------------------
# discsetup: the fixture repository as octo/demo with octo/private as its home, and the
# discussions stand-in (C3) in front of the command, logging each call to $DL.
discsetup() {
  git -C "$REPO" remote add origin https://github.com/octo/demo.git
  git config gh.octo.private-issues octo/private
  export CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_DIRNAME/helpers/discussions-stub"
  export DISCUSSIONS_STUB_LOG="$BATS_TEST_TMPDIR/disc.log"
  DL=$DISCUSSIONS_STUB_LOG
  # no cache of the Discussions list (the reading tests below turn it on with discread)
  git config claude-peer.discussions-ttl 0
  qpb
}

# qlast <field>: a field of the queue's last line
qlast() { tail -n 1 "$REPO/$Q" | cut -f"$1"; }
qlines() { wc -l <"$REPO/$Q" | tr -d ' '; }

@test "queue shape: a new idea is posted after its local line and the next shape line carries disc; posting again edits that Discussion and writes a line only when something changed" {
  discsetup
  f=$(ideafile one "A first idea")
  run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$f"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]; [ -z "$stderr" ]
  # A: no --ref and no repository option
  [ "$(cat "$DL")" = "post $f" ]
  [ "$(qlines)" -eq 2 ]
  [ "$(sed -n 1p "$REPO/$Q" | cut -f5)" = "session=s-1:by=session:similar=0" ]
  [ "$(qlast 5)" = "session=s-1:by=session:similar=0:disc=octo/private#d7" ]
  # B: the Discussion is edited by its ref; the same session and title write no line
  run sh "$BIN" queue shape --session s-1 -- "$f"
  [ "$output" = Q1 ]
  [ "$(tail -n 1 "$DL")" = "post $f --ref octo/private#d7" ]
  [ "$(qlines)" -eq 2 ]
  # another session writes a line, and it keeps the disc
  run sh "$BIN" queue shape --session s-2 -- "$f"
  [ "$(qlines)" -eq 3 ]
  [ "$(qlast 5)" = "session=s-2:by=session:similar=-:disc=octo/private#d7" ]
  [ "$(tail -n 1 "$DL")" = "post $f --ref octo/private#d7" ]
}

@test "queue shape: a stand-in at exit 6 or 1 or no command at all is silent and exits 0; exit 5 relays and says the idea stays the local draft; a failed edit says the Discussion was not changed" {
  discsetup
  n=0
  for rc in 6 1; do
    n=$((n + 1))
    DISCUSSIONS_STUB_EXIT=$rc run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$(ideafile "rc$rc" "Idea $rc")"
    [ "$status" -eq 0 ]; [ "$output" = "Q$n" ]; [ -z "$stderr" ]
    [ "$(qlines)" -eq "$n" ]; [[ "$(qlast 5)" != *disc=* ]]
  done
  CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_TMPDIR/nothing" run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$(ideafile none "No command")"
  [ "$status" -eq 0 ]; [ "$output" = Q3 ]; [ -z "$stderr" ]
  [ "$(qlines)" -eq 3 ]; [[ "$(qlast 5)" != *disc=* ]]
  DISCUSSIONS_STUB_EXIT=5 run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$(ideafile five "Refused")"
  [ "$status" -eq 0 ]; [ "$output" = Q4 ]
  [ "$stderr" = "claude-peer: the Discussion was not posted; the idea stays as the local draft" ]
  [ "$(qlines)" -eq 4 ]; [[ "$(qlast 5)" != *disc=* ]]
  # a card that has its disc: exit 5 on an edit
  f=$(ideafile ok "Posted")
  run sh "$BIN" queue shape --session s-1 -- "$f"
  [ "$output" = Q5 ]; n=$(qlines)
  DISCUSSIONS_STUB_EXIT=5 run --separate-stderr sh "$BIN" queue shape --session s-1 -- "$f"
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-peer: the Discussion was not changed; the idea stays as the local draft" ]
  [ "$(qlines)" -eq "$n" ]
}

@test "queue publish: a card with a private Discussion runs publish with its ref and the next shape line carries the new disc; anything else is exit 1 and writes nothing" {
  discsetup
  f=$(ideafile one "A first idea")
  run sh "$BIN" queue shape --session s-1 -- "$f"
  : >"$DL"
  run --separate-stderr sh "$BIN" queue publish Q1
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'octo/demo#d9\thttps://example.invalid/d/9\tpublished')" ]
  [ "$(cat "$DL")" = "publish $f --ref octo/private#d7" ]
  [ "$(qlast 5)" = "session=s-1:by=session:similar=-:disc=octo/demo#d9" ]
  # it is public now, so it is not in the home and cannot be published again
  : >"$DL"; n=$(qlines)
  run --separate-stderr sh "$BIN" queue publish Q1
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-peer: Q1 has no private Discussion to publish" ]
  [ ! -s "$DL" ]; [ "$(qlines)" -eq "$n" ]
  # a card with no disc
  DISCUSSIONS_STUB_EXIT=6 run sh "$BIN" queue shape --session s-2 -- "$(ideafile two Second)"
  run --separate-stderr sh "$BIN" queue publish Q2
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-peer: Q2 has no private Discussion to publish" ]
  run sh "$BIN" queue publish Q9
  [ "$status" -eq 3 ]
  # a failure relays its standard error, writes no line and is exit 1
  run sh "$BIN" queue shape --session s-3 -- "$(ideafile three Third)"
  n=$(qlines)
  DISCUSSIONS_STUB_EXIT=6 run --separate-stderr sh "$BIN" queue publish Q3
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"octo has not opted in"* ]]
  [ "$(qlines)" -eq "$n" ]
  # only queue publish runs publish: shape never does
  run sh "$BIN" queue shape --session s-4 -- "$f"
  [ "$(grep -c '^publish ' "$DL")" -eq 1 ]
}

@test "queue verbs: park, drop and reopen of a card with a Discussion go to GitHub first and write no local line when that fails; a card with none behaves as before" {
  discsetup
  f=$(ideafile one "A first idea")
  run sh "$BIN" queue shape --session s-1 -- "$f"
  : >"$DL"; n=$(qlines)
  run sh "$BIN" queue park Q1 not now
  [ "$status" -eq 0 ]
  [ "$(cat "$DL")" = "park octo/private#d7 not now" ]
  [ "$(qlast 3)" = park ]
  run sh "$BIN" queue reopen Q1
  [ "$(tail -n 1 "$DL")" = "reopen octo/private#d7" ]
  [ "$(qlast 3)" = reopen ]
  # a failure: one line, exit 1, no local line, and the state is as it was
  n=$(qlines)
  DISCUSSIONS_STUB_EXIT=1 run --separate-stderr sh "$BIN" queue drop Q1 gone
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-peer: octo/private#d7 could not be changed on GitHub; nothing changed here" ]
  [ "$(qlines)" -eq "$n" ]
  DISCUSSIONS_STUB_EXIT=5 run --separate-stderr sh "$BIN" queue park Q1 gone
  [ "$status" -eq 1 ]; [ "$(qlines)" -eq "$n" ]
  # exit 6 is as if there were no Discussion
  DISCUSSIONS_STUB_EXIT=6 run --separate-stderr sh "$BIN" queue drop Q1 gone
  [ "$status" -eq 0 ]; [ -z "$stderr" ]; [ "$(qlast 3)" = drop ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1 | head -n 1)" = dropped ]
  # a verb that does not apply never reaches GitHub
  : >"$DL"
  run sh "$BIN" queue take Q1
  run sh "$BIN" queue done Q1
  [ "$status" -eq 3 ]; [ ! -s "$DL" ]
  # a card with no disc
  DISCUSSIONS_STUB_EXIT=6 run sh "$BIN" queue shape --session s-2 -- "$(ideafile two Second)"
  : >"$DL"
  run sh "$BIN" queue park Q2 later
  [ "$status" -eq 0 ]; [ ! -s "$DL" ]
}

@test "queue verbs: add --kind plan on a card with a Discussion posts the plan to it and a failure leaves the add standing; done on an idea card with one only says how to close it" {
  discsetup
  f=$(ideafile one "A first idea")
  p=$(ideafile plan "The plan")
  run sh "$BIN" queue shape --session s-1 -- "$f"
  : >"$DL"
  run --separate-stderr sh "$BIN" queue add --kind plan --session s-1 -- "build it" "$p"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]; [ -z "$stderr" ]
  [ "$(cat "$DL")" = "post $f --ref octo/private#d7 --plan $p" ]
  run sh "$BIN" queue list
  [ "$(qids)" = "Q1 " ]
  # a failing post is one line and the card is still added
  : >"$REPO/$Q"
  f2=$(ideafile two "Second")
  run sh "$BIN" queue shape --session s-2 -- "$f2"
  DISCUSSIONS_STUB_EXIT=1 run --separate-stderr sh "$BIN" queue add --kind plan --session s-2 -- "build it" "$p"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]
  [ "$stderr" = "claude-peer: octo/private#d7 could not be given the plan; the card is added" ]
  [ "$(qlast 3)" = add ]
  # G: done on an idea card with a Discussion changes nothing remote
  f3=$(ideafile three "Third")
  run sh "$BIN" queue shape --session s-3 -- "$f3"
  run sh "$BIN" queue add --kind idea --session s-3 -- "do it" "$f3"
  [ "$output" = Q2 ]
  run sh "$BIN" queue take Q2
  : >"$DL"
  run --separate-stderr sh "$BIN" queue done Q2
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-peer: close its Discussion with: discussions resolve octo/private#d7 <the issue or pull request>" ]
  [ ! -s "$DL" ]; [ "$(qlast 3)" = done ]
}

@test "queue post: a file no card names makes a card with session -, an idea's own card keeps its session, title and state; it records disc and nothing else" {
  discsetup
  f=$(ideafile one "A first idea")
  DISCUSSIONS_STUB_EXIT=6 run sh "$BIN" queue shape --session s-1 --as Ideas -- "$f"
  [ "$output" = Q1 ]; [ "$(qlines)" -eq 1 ]
  : >"$DL"
  run sh "$BIN" queue post Q1
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]
  [ "$(cat "$DL")" = "post $f" ]
  [ "$(qlast 3)" = shape ]; [ "$(qlast 4)" = Ideas ]
  [ "$(qlast 5)" = "session=s-1:by=session:similar=-:disc=octo/private#d7" ]
  [ "$(qlast 6)" = "A first idea" ]
  run sh "$BIN" queue list --all
  [ "$(printf '%s\n' "$output" | cut -f1,2 | head -n 1 | tr '\t' ' ')" = "shaping Q1" ]
  # by the idea file, a card that has its disc is edited by ref
  run sh "$BIN" queue post "$f"
  [ "$output" = Q1 ]
  [ "$(tail -n 1 "$DL")" = "post $f --ref octo/private#d7" ]
  # a file no card names
  g=$(ideafile two "Another idea")
  run sh "$BIN" queue post "$g"
  [ "$status" -eq 0 ]; [ "$output" = Q2 ]
  [ "$(tail -n 1 "$DL")" = "post $g" ]
  [ "$(sed -n '$p' "$REPO/$Q" | cut -f5)" = "session=-:by=session:similar=-:disc=octo/private#d7" ]
  run sh "$BIN" queue post Q9
  [ "$status" -eq 3 ]
}

# --- the ideas list reads the Discussions ----------------------------------------------
# discread: discsetup with the cache on, the stand-in's list the fixture one (C3's nine
# columns: octo/private#d1 open idea, d2 open plan, d3 parked, d4 resolved, d5 dropped,
# octo/demo#d9 a published open idea)
discread() {
  discsetup
  git config --unset claude-peer.discussions-ttl
  git config gh.octo.discussions true
  export DISCUSSIONS_STUB_LIST="$BATS_TEST_DIRNAME/fixtures/discussions/list.tsv"
  CACHE="$REPO/.git/claude-peer.discussions"
}

# qdisc <hours ago> <id> <SID> <title> <file> <disc>: a shape line that carries disc
qdisc() {
  printf '%s\t%s\tshape\tIdeas\tsession=%s:by=session:similar=-:disc=%s\t%s\t%s\n' "$(ago $(( $1 * 3600 + 600 )))" "$2" "$3" "$6" "$4" "$5" >>"$REPO/$Q"
}

@test "ideas: a Discussion no card names is a row, posted or parked, with its ref as the id and - for session, live and file; --all adds the resolved and the dropped; the cache is written" {
  discread
  run --separate-stderr sh "$BIN" ideas
  [ "$status" -eq 0 ]; [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "posted octo/private#d1,posted octo/private#d2,posted octo/demo#d9,parked octo/private#d3," ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' '{ print NF }' | sort -u)" = 7 ]
  [ "$(printf '%s\n' "$output" | cut -f4,5,7 | sort -u)" = "$(printf -- '-\t-\t-')" ]
  [ "$(printf '%s\n' "$output" | cut -f6 | head -n 1)" = "Show ideas by repository" ]
  printf '%s\n' "$output" | cut -f3 | grep -Eqv '^[0-9]+[smhd]$' && false
  [ "$(cat "$DL")" = "list --state all" ]
  [ -s "$CACHE" ]
  run sh "$BIN" ideas --all
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "posted octo/private#d1,posted octo/private#d2,posted octo/demo#d9,parked octo/private#d3,done octo/private#d4,dropped octo/private#d5," ]
}

@test "ideas: a card whose Discussion is the cache's reads parked, done or dropped whatever its last local event, an open one keeps its own state, and no Discussion is shown twice" {
  discread
  for n in 1 2 3 4; do eval "f$n=\$(ideafile c$n \"Card $n\")"; oldfile 10 "$(eval echo \$f$n)"; done
  qdisc 9 Q1 s-1 "Card 1" "$f1" octo/private#d3
  qdisc 8 Q2 s-2 "Card 2" "$f2" octo/private#d4
  qline 7 Q2 "idea:w=0:u=0:p=0:s=?" "Card 2 for Lead" "$f2"
  qdisc 6 Q3 s-3 "Card 3" "$f3" octo/private#d5
  qdisc 5 Q4 s-4 "Card 4" "$f4" octo/private#d1
  run sh "$BIN" ideas --all
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "shaping Q4,posted octo/private#d2,posted octo/demo#d9,parked Q1,dropped Q3,done Q2," ]
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ' | tr '\n' ',')" = "shaping Q4,posted octo/private#d2,posted octo/demo#d9,parked Q1," ]
}

@test "ideas --width: a posted row's state word is on GitHub, and every display is the same number of characters and none over the width" {
  discread
  run sh "$BIN" ideas --width 60
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' '{ print NF }' | sort -u)" = 8 ]
  [ "$(printf '%s\n' "$output" | cut -f8 | chars | sort -u | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | cut -f8 | chars | sort -u)" -le 60 ]
  printf '%s\n' "$output" | cut -f8 | grep -Eq '^Show ideas by repository  *· on GitHub  *· +[0-9]+[smhd]$'
  printf '%s\n' "$output" | cut -f8 | grep -Eq '^Wake the queue from a hook  *· parked  *· +[0-9]+[smhd]$'
}

@test "queue shape: --ref records the Discussion as the card's disc and posts nothing; the next shape edits that Discussion; a bad ref is exit 2" {
  discsetup
  f=$(ideafile one "A first idea")
  run --separate-stderr sh "$BIN" queue shape --session s-1 --ref octo/private#d1 -- "$f"
  [ "$status" -eq 0 ]; [ "$output" = Q1 ]; [ -z "$stderr" ]
  [ ! -s "$DL" ]
  [ "$(qlines)" -eq 1 ]
  [ "$(qlast 5)" = "session=s-1:by=session:similar=0:disc=octo/private#d1" ]
  run sh "$BIN" queue shape --session s-1 -- "$f"
  [ "$output" = Q1 ]
  [ "$(cat "$DL")" = "post $f --ref octo/private#d1" ]
  [ "$(qlines)" -eq 1 ]
  # a card that has no disc gets one from --ref, with no post
  g=$(ideafile two "A second idea")
  DISCUSSIONS_STUB_EXIT=6 run sh "$BIN" queue shape --session s-2 -- "$g"
  [ "$output" = Q2 ]; : >"$DL"
  run sh "$BIN" queue shape --session s-2 --ref octo/demo#d9 -- "$g"
  [ "$status" -eq 0 ]; [ ! -s "$DL" ]
  [ "$(qlast 5)" = "session=s-2:by=session:similar=-:disc=octo/demo#d9" ]
  run sh "$BIN" queue shape --ref d1 -- "$f"
  [ "$status" -eq 2 ]
  run sh "$BIN" queue shape --ref 'octo/private#d1 x' -- "$f"
  [ "$status" -eq 2 ]
}

@test "ideas pane: a pick of a Discussion no card names starts fresh from the Discussion, with no resume, and the prompt names the ref and --ref" {
  discread
  git config --global claude-peer.picker list
  export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/cfg
  mkdir -p "$CLAUDE_CONFIG_DIR"
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane ideas
  hold_tty ideas
  pane_says ideas "$ISLHINT"
  grep -qE '^ 2  Show ideas by repository +· on GitHub +· ' "$BATS_TEST_TMPDIR/pane-ideas.out"
  typeline ideas 2
  isl_n "$raw" 5
  no grep -q -e '--resume' "$raw"
  [ "$(isl_args "$raw" | tail -n 1)" = "A:Continue this idea from its Discussion octo/private#d1. Read it with discussions show octo/private#d1, start its idea file from it as the seat note says, and run claude-peer queue shape --ref octo/private#d1 <the idea file>." ]
}

@test "ideas seat: the note holds the Discussion sentences, and every other sentence it had" {
  raw=$BATS_TEST_TMPDIR/raw
  FAKE_SHELL_SEAT=1 FAKE_SHELL_RAW=$raw FAKE_SHELL_SLEEP=1 pane alpha
  press alpha ''
  seat_n "$raw" 4
  note=$(seat_args "$raw" | sed -n 4p)
  new="posts the idea as a private GitHub Discussion where the repository's owner has turned that on, and prints the idea's card id and any earlier idea that reads like this one. Run it again after a turn that changed what the file decides, so the Discussion follows the file. The Discussion is in the owner's private repository and becomes public only when the operator says to publish this idea: tell them then that anyone will be able to read it and that an edit does not take it back, and on their yes run claude-peer queue publish <this card>. From then on queue shape edits the public text, so a published idea's file holds nothing about spend or payment, a home network, a person's identity, an account or an organisation, or the insides of a private repository, and no path under a home directory; when the idea cannot go on without one of those, tell the operator before you run queue shape again."
  [[ "$note" == *"so the pane's list can bring it back, $new For a line that starts \`similar\`"* ]]
  # with those sentences taken out, the old text is what is left
  old="As soon as the file has its Goal, run claude-peer queue shape <the idea file>: it records this session against the idea, so the pane's list can bring it back, and it prints the idea's card id and any earlier idea that reads like this one."
  rest=${note/"$new"/"and it prints the idea's card id and any earlier idea that reads like this one."}
  [[ "$rest" == *"$old For a line that starts"* ]]
  [[ "$rest" == *"Ideas seat. The operator opened this pane"*"Shape the idea with the operator in chat"*"On yes, add what is new here under Open"* ]]
  # small jobs are finished here; merges and deploys are not
  [[ "$note" == *"A small job this idea turns up is yours to finish once the operator says go"*"Where the repository is public, so are the branch name"*"You do not merge, deploy or dispatch work-sonnet."* ]]
  [[ "$note" != *"You do not edit the repository"* ]]
  ! printf '%s' "$note" | grep -Eiw 'he|his|him|she|her'
}

@test "ideas: a title with a tab in the cache is one row of seven columns" {
  discread
  printf 'open\tidea\t-\tocto/private#d20\t1795000000\town\tTab\there  twice\thttps://example.invalid/d/20\t-\n' >"$BATS_TEST_TMPDIR/tab.tsv"
  export DISCUSSIONS_STUB_LIST="$BATS_TEST_TMPDIR/tab.tsv"
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | awk -F'\t' '{ print NF }' | sort -u)" = 7 ]
  [ "$(printf '%s\n' "$output" | cut -f6)" = "Tab here twice" ]
}

@test "ideas: a fresh cache is read without asking GitHub, a stale one is refreshed, ttl 0 never asks and not a number is 120" {
  discread
  run sh "$BIN" ideas
  run sh "$BIN" ideas
  [ "$(wc -l <"$DL" | tr -d ' ')" -eq 1 ]
  touch -t 202001010000 "$CACHE"
  run sh "$BIN" ideas
  [ "$(wc -l <"$DL" | tr -d ' ')" -eq 2 ]
  git config claude-peer.discussions-ttl many
  run sh "$BIN" ideas
  [ "$(wc -l <"$DL" | tr -d ' ')" -eq 2 ]
  git config claude-peer.discussions-ttl 0
  touch -t 202001010000 "$CACHE"
  run --separate-stderr sh "$BIN" ideas
  [ "$(wc -l <"$DL" | tr -d ' ')" -eq 2 ]; [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | grep -c posted)" -eq 3 ]
}

@test "ideas: a cache that cannot be refreshed is used as it is with one line on standard error; no cache gives today's rows, and so does an owner not opted in even over an old cache" {
  discread
  f=$(ideafile one "Local idea"); oldfile 10 "$f"
  DISCUSSIONS_STUB_EXIT=1 run --separate-stderr sh "$BIN" ideas
  [ "$status" -eq 0 ]; [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ')" = "shaping -" ]
  [ ! -e "$CACHE" ]
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 5 ]
  touch -t 202001010000 "$CACHE"
  DISCUSSIONS_STUB_EXIT=1 run --separate-stderr sh "$BIN" ideas
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-peer: GitHub was not reached; the list may be old" ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 5 ]
  git config gh.octo.discussions false
  run --separate-stderr sh "$BIN" ideas
  [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ')" = "shaping -" ]
  CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_TMPDIR/nothing" run --separate-stderr sh "$BIN" ideas
  [ -z "$stderr" ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
}

@test "ideas, ideas similar and ideas sync: an owner whose key is not true is never read, no cache is written or read, and nothing is printed" {
  discread
  f=$(ideafile one "Local idea"); oldfile 10 "$f"
  run sh "$BIN" ideas
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 5 ]
  rm -f "$DL"
  for key in unset false; do
    if [ "$key" = unset ]; then git config --unset gh.octo.discussions; else git config gh.octo.discussions false; fi
    # a cache left from an earlier time is not read
    run --separate-stderr sh "$BIN" ideas
    [ "$status" -eq 0 ]; [ -z "$stderr" ]
    [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t' ' ')" = "shaping -" ]
    run --separate-stderr sh "$BIN" ideas similar -- Local idea
    [ -z "$stderr" ]
    [[ "$output" != *octo/* ]]
    run --separate-stderr sh "$BIN" ideas sync
    [ "$status" -eq 0 ]; [ -z "$stderr" ]
    [ "$output" = "ideas: 0 on GitHub, 1 local only" ]
    [ ! -e "$DL" ] || ! grep -q '^list' "$DL"
  done
  rm -f "$CACHE"
  run sh "$BIN" ideas
  run sh "$BIN" ideas sync
  [ ! -e "$CACHE" ]
  [ ! -e "$DL" ]
  git config gh.octo.discussions true
  rm -f "$CACHE"
  run sh "$BIN" ideas
  [ -e "$CACHE" ]
}

@test "ideas: a repository's own key decides before its owner's: true with the owner's unset reads the cache; false with the owner's true reads nothing and writes no cache" {
  discread
  f=$(ideafile one "Local idea"); oldfile 10 "$f"
  git config --unset gh.octo.discussions
  git config gh.octo/demo.discussions true
  rm -f "$CACHE" "$DL"
  run sh "$BIN" ideas
  [ -e "$CACHE" ]
  git config gh.octo.discussions true
  git config gh.octo/demo.discussions false
  rm -f "$CACHE" "$DL"
  run --separate-stderr sh "$BIN" ideas
  [ "$status" -eq 0 ]; [ -z "$stderr" ]
  [ ! -e "$CACHE" ]
  [ ! -e "$DL" ]
}

@test "ideas: with the key unset a slow discussions command is not waited for" {
  discread
  git config --unset gh.octo.discussions
  printf '#!/bin/sh\nsleep 10\n' >"$BATS_TEST_TMPDIR/slow"; chmod +x "$BATS_TEST_TMPDIR/slow"
  start=$SECONDS
  CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_TMPDIR/slow" run sh "$BIN" ideas
  [ $((SECONDS - start)) -lt 2 ]
  [ "$status" -eq 0 ]
}

@test "ideas: a refresh that runs past five seconds is stopped, the old cache is used and the line is said" {
  discread
  run sh "$BIN" ideas
  touch -t 202001010000 "$CACHE"
  # The stand-in outlasts the bound by far, so a pass means it was stopped, not waited for;
  # the bound leaves room for the rest of `ideas` on a loaded runner.
  printf '#!/bin/sh\nsleep 30\n' >"$BATS_TEST_TMPDIR/slow"; chmod +x "$BATS_TEST_TMPDIR/slow"
  start=$SECONDS
  CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_TMPDIR/slow" run --separate-stderr sh "$BIN" ideas
  [ $((SECONDS - start)) -lt 20 ]
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-peer: GitHub was not reached; the list may be old" ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 4 ]
}

@test "ideas similar: a Discussion no card names is found by its title and gist, in any state, with the same three words needed" {
  discread
  run sh "$BIN" ideas similar -- pane idea list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ' | tr '\n' ',')" = "3 posted octo/private#d1,3 posted octo/demo#d9," ]
  run sh "$BIN" ideas similar -- plan label list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ')" = "3 done octo/private#d4" ]
  run sh "$BIN" ideas similar -- pane idea
  [ "$status" -eq 3 ]
  # a card with the Discussion is the card's row only
  f=$(ideafile c1 "Show ideas by repository"); oldfile 10 "$f"
  qdisc 9 Q1 s-1 "Show ideas by repository" "$f" octo/private#d1
  run sh "$BIN" ideas similar -- show ideas repository
  [ "$(printf '%s\n' "$output" | cut -f1-3 | tr '\t' ' ')" = "3 shaping Q1" ]
}

@test "ideas sync: refreshes the cache at once, ttl 0 included, and says how many are on GitHub and how many local only" {
  discread
  f=$(ideafile c1 "Card one"); oldfile 10 "$f"
  qdisc 9 Q1 s-1 "Card one" "$f" octo/private#d1
  ideafile loose "Loose idea" >/dev/null
  git config claude-peer.discussions-ttl 0
  run --separate-stderr sh "$BIN" ideas sync
  [ "$status" -eq 0 ]; [ "$output" = "ideas: 6 on GitHub, 1 local only" ]
  [ "$(cat "$DL")" = "list --state all" ]
  run sh "$BIN" ideas sync
  [ "$(wc -l <"$DL" | tr -d ' ')" -eq 2 ]
  DISCUSSIONS_STUB_EXIT=1 run --separate-stderr sh "$BIN" ideas sync
  [ "$output" = "ideas: 6 on GitHub, 1 local only" ]
  [ "$stderr" = "claude-peer: GitHub was not reached; the list may be old" ]
  run sh "$BIN" ideas sync extra
  [ "$status" -eq 2 ]
  CLAUDE_PEER_DISCUSSIONS="$BATS_TEST_TMPDIR/nothing" run sh "$BIN" ideas sync
  [ "$output" = "ideas: 1 on GitHub, 1 local only" ]
}
