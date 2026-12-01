#!/usr/bin/env bats

# The claude-plugin-node wrapper (dot_local/libexec/claude-plugin-node/) runs a
# plugin hook's `node` with the home directory's default node and passes
# everything else through to the next node on PATH. asdf, the home node and the
# "shim" node later on PATH are stubs in a fake HOME; PATH is the wrapper
# directory, those stubs and the system dirs, so no real asdf is met.

bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  unset XDG_STATE_HOME CLAUDE_PLUGIN_ROOT
  WRAP="$HOME/.local/libexec/claude-plugin-node"
  mkdir -p "$WRAP" "$BATS_TEST_TMPDIR/asdfbin" "$BATS_TEST_TMPDIR/shimbin" "$BATS_TEST_TMPDIR/proj"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/claude-plugin-node/executable_node" "$WRAP/node"
  LOG="$HOME/.local/state/claude-plugin-node/degraded.log"

  # The home default: reports its cwd, arguments and stdin.
  printf '#!/bin/sh\nprintf "home|%%s|%%s|%%s\\n" "$PWD" "$*" "$(cat)"\n' > "$BATS_TEST_TMPDIR/home-node"
  # asdf answers `which node` only from the fake home, as a pinned repo's cwd would not.
  printf '#!/bin/sh\n[ "$1 $2" = "which node" ] && [ "$PWD" = "$HOME" ] && [ -x "%s" ] && echo "%s"\n' \
    "$BATS_TEST_TMPDIR/home-node" "$BATS_TEST_TMPDIR/home-node" > "$BATS_TEST_TMPDIR/asdfbin/asdf"
  # The asdf shim for an uninstalled pin.
  printf '#!/bin/sh\necho "shim $*"\necho "No version is set for command node" >&2\nexit "${SHIM_EXIT:-126}"\n' \
    > "$BATS_TEST_TMPDIR/shimbin/node"
  chmod +x "$BATS_TEST_TMPDIR/home-node" "$BATS_TEST_TMPDIR/asdfbin/asdf" "$BATS_TEST_TMPDIR/shimbin/node" "$WRAP/node"

  BASE="/usr/bin:/bin"
}

# Run the wrapper by absolute path, as a hook finds it, in a pinned repo's cwd,
# with "in" on stdin; $1 is PATH, $2 the exit status expected.
hook() {
  P="$1"
  run -"$2" --separate-stderr env PATH="$P" sh -c 'cd "$1" && printf in | "$2" a b' sh "$BATS_TEST_TMPDIR/proj" "$WRAP/node"
}

@test "plugin context runs the home node with its arguments, stdin and the caller's cwd" {
  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shimbin:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "home|$BATS_TEST_TMPDIR/proj|a b|in" ]
  [ ! -e "$LOG" ]
}

@test "no plugin context passes through to the next node, exit 126 included" {
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shimbin:$BASE" 126
  [ "$status" -eq 126 ]
  [ "$output" = "shim a b" ]
  [[ "$stderr" == *"No version is set"* ]]
  [ ! -e "$LOG" ]
}

@test "no asdf on PATH passes through even in plugin context, and logs nothing" {
  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BATS_TEST_TMPDIR/shimbin:$BASE" 126
  [ "$status" -eq 126 ]
  [ "$output" = "shim a b" ]
  [ ! -e "$LOG" ]
}

@test "plugin context with no home default falls through and logs one home-default-unresolved line" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_EXIT=0
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shimbin:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
  [ "$(wc -l < "$LOG" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2 "$LOG")" = home-default-unresolved ]
  [ "$(cut -f4 "$LOG")" = /plugin ]
  [[ "$(cut -f1 "$LOG")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]
}

@test "no other node: exit 127, one stderr line, empty stdout, and a log line only in plugin context" {
  hook "$WRAP:$BASE" 127
  [ "$status" -eq 127 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-plugin-node: no node on PATH" ]
  [ ! -e "$LOG" ]

  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BASE" 127
  [ "$status" -eq 127 ]
  [ -z "$output" ]
  [ "$(wc -l < "$LOG" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2 "$LOG")" = no-node-on-path ]
}

@test "the wrapper's directory twice on PATH does not loop" {
  SHIM_EXIT=0 hook "$WRAP:$WRAP:$BATS_TEST_TMPDIR/shimbin:$WRAP:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
}

@test "a logging failure changes neither the exit status nor the output" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_EXIT=0 XDG_STATE_HOME="$BATS_TEST_TMPDIR/not-a-dir"
  : > "$XDG_STATE_HOME"
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shimbin:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
  [ "$stderr" = "No version is set for command node" ]
}
