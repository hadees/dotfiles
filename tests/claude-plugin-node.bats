#!/usr/bin/env bats

# The claude-plugin-node wrapper (dot_local/libexec/claude-plugin-node/) runs a
# plugin hook's `node` with the home directory's default node and passes
# everything else through to the next node on PATH. asdf, the home node and the
# "shim" node later on PATH are stubs in a fake HOME; PATH is the wrapper
# directory, those stubs and the system dirs, so no real asdf is met.

bats_require_minimum_version 1.5.0

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  unset XDG_STATE_HOME CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_NODE_PASS
  # asdf's shims directory is "$BATS_TEST_TMPDIR/shims".
  export ASDF_DATA_DIR="$BATS_TEST_TMPDIR"
  WRAP="$HOME/.local/libexec/claude-plugin-node"
  mkdir -p "$WRAP" "$BATS_TEST_TMPDIR/asdfbin" "$BATS_TEST_TMPDIR/shims" "$BATS_TEST_TMPDIR/sysbin" "$BATS_TEST_TMPDIR/proj"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/claude-plugin-node/executable_node" "$WRAP/node"
  LOG="$HOME/.local/state/claude-plugin-node/degraded.log"

  # The home default: reports its cwd, arguments and stdin.
  printf '#!/bin/sh\nprintf "home|%%s|%%s|%%s\\n" "$PWD" "$*" "$(cat)"\n' > "$BATS_TEST_TMPDIR/home-node"
  # asdf answers `which node` only from the fake home, as a pinned repo's cwd would not,
  # and lists a nodejs plugin unless NO_PLUGIN is set. Each call is counted, and
  # past 20 it answers nothing, so a self-exec loop ends instead of hanging.
  # WHICH_NODE overrides the answer.
  cat > "$BATS_TEST_TMPDIR/asdfbin/asdf" <<SH
#!/bin/sh
echo x >> "$BATS_TEST_TMPDIR/asdf-calls"
[ "\$(wc -l < "$BATS_TEST_TMPDIR/asdf-calls")" -le 20 ] || exit 1
case "\$1 \$2" in
  "plugin list") [ -n "\${NO_PLUGIN-}" ] || echo nodejs ;;
  "which node") [ "\$PWD" = "\$HOME" ] && [ -x "$BATS_TEST_TMPDIR/home-node" ] && echo "\${WHICH_NODE:-$BATS_TEST_TMPDIR/home-node}" ;;
esac
exit 0
SH
  # The asdf shim for an uninstalled pin; with SHIM_FORWARD it runs the first
  # node on PATH outside its own directory, as asdf's shim does under `system`.
  cat > "$BATS_TEST_TMPDIR/shims/node" <<'SH'
#!/bin/sh
if [ -n "${SHIM_FORWARD-}" ]; then
  # Past 20 calls it is a loop: stop it, as asdf has no such guard.
  echo x >> "${0%/*}/shim-calls"
  [ "$(wc -l < "${0%/*}/shim-calls")" -le 20 ] || { echo "shim loop" >&2; exit 99; }
  me=$(dirname "$0")
  IFS=:
  for d in $PATH; do
    [ "$d" -ef "$me" ] || ! [ -x "$d/node" ] || exec "$d/node" "$@"
  done
  exit 1
fi
echo "shim $*"
echo "No version is set for command node" >&2
exit "${SHIM_EXIT:-126}"
SH
  # The system node, after the shims on PATH.
  printf '#!/bin/sh\necho "system $*"\n' > "$BATS_TEST_TMPDIR/sysbin/node"
  chmod +x "$BATS_TEST_TMPDIR/home-node" "$BATS_TEST_TMPDIR/asdfbin/asdf" "$BATS_TEST_TMPDIR/shims/node" "$BATS_TEST_TMPDIR/sysbin/node" "$WRAP/node"

  BASE="/usr/bin:/bin"
  # The tools the wrapper itself needs and nothing else, for a PATH with no node anywhere.
  mkdir -p "$BATS_TEST_TMPDIR/tools"
  for t in sh mkdir date; do ln -s "$(command -v $t)" "$BATS_TEST_TMPDIR/tools/$t"; done
}

# Run the wrapper by absolute path, as a hook finds it, in a pinned repo's cwd,
# with "in" on stdin; $1 is PATH, $2 the exit status expected.
hook() {
  P="$1"
  run -"$2" --separate-stderr env PATH="$P" sh -c 'cd "$1" && printf in | "$2" a b' sh "$BATS_TEST_TMPDIR/proj" "$WRAP/node"
}

@test "plugin context runs the home node with its arguments, stdin and the caller's cwd" {
  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "home|$BATS_TEST_TMPDIR/proj|a b|in" ]
  [ ! -e "$LOG" ]
}

@test "no plugin context passes through to the next node, exit 126 included" {
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BASE" 126
  [ "$status" -eq 126 ]
  [ "$output" = "shim a b" ]
  [[ "$stderr" == *"No version is set"* ]]
  [ ! -e "$LOG" ]
}

@test "no asdf on PATH passes through even in plugin context, and logs nothing" {
  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BATS_TEST_TMPDIR/shims:$BASE" 126
  [ "$status" -eq 126 ]
  [ "$output" = "shim a b" ]
  [ ! -e "$LOG" ]
}

@test "plugin context with no home default falls through and logs one home-default-unresolved line" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_EXIT=0
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
  [ "$(wc -l < "$LOG" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2 "$LOG")" = home-default-unresolved ]
  [ "$(cut -f4 "$LOG")" = /plugin ]
  [[ "$(cut -f1 "$LOG")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]
}

@test "no other node: exit 127, one stderr line, empty stdout, and a log line only in plugin context" {
  hook "$WRAP:$BATS_TEST_TMPDIR/tools" 127
  [ "$status" -eq 127 ]
  [ -z "$output" ]
  [ "$stderr" = "claude-plugin-node: no node on PATH" ]
  [ ! -e "$LOG" ]

  export CLAUDE_PLUGIN_ROOT=/plugin
  hook "$WRAP:$BATS_TEST_TMPDIR/tools" 127
  [ "$status" -eq 127 ]
  [ -z "$output" ]
  [ "$(wc -l < "$LOG" | tr -d ' ')" -eq 1 ]
  [ "$(cut -f2 "$LOG")" = no-node-on-path ]
}

@test "the wrapper's directory twice on PATH does not loop" {
  SHIM_EXIT=0 hook "$WRAP:$WRAP:$BATS_TEST_TMPDIR/shims:$WRAP:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
}

@test "a logging failure changes neither the exit status nor the output" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_EXIT=0 XDG_STATE_HOME="$BATS_TEST_TMPDIR/not-a-dir"
  : > "$XDG_STATE_HOME"
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
  [ "$stderr" = "No version is set for command node" ]
}

@test "asdf naming the wrapper itself (version system) runs the system node, past the shims" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_FORWARD=1 WHICH_NODE="$WRAP/node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BATS_TEST_TMPDIR/sysbin:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "system a b" ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/asdf-calls")" -le 3 ]
  [ ! -e "$LOG" ]
}

@test "a hook that falls through to a forwarding shim ends at the system node, with one log line" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_FORWARD=1
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BATS_TEST_TMPDIR/sysbin:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "system a b" ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/asdf-calls")" -le 4 ]
  [ "$(wc -l < "$LOG" | tr -d ' ')" -eq 1 ]
}

@test "a wrapper whose own pid is the re-entry marker never calls asdf and skips the shims" {
  export CLAUDE_PLUGIN_ROOT=/plugin
  run -0 env PATH="$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BATS_TEST_TMPDIR/sysbin:$BASE" \
    sh -c 'CLAUDE_PLUGIN_NODE_PASS=$$ exec "$1" a b' sh "$WRAP/node"
  [ "$output" = "system a b" ]
  [ ! -e "$BATS_TEST_TMPDIR/asdf-calls" ]
}

@test "a re-entry marker naming another process is ignored" {
  export CLAUDE_PLUGIN_ROOT=/plugin CLAUDE_PLUGIN_NODE_PASS=1
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BATS_TEST_TMPDIR/sysbin:$BASE" 0
  [ "$output" = "home|$BATS_TEST_TMPDIR/proj|a b|in" ]
}

@test "outside plugin context the re-entry marker is the falling-through process's own pid" {
  printf '#!/bin/sh\nprintf "%%s %%s\\n" "$$" "${CLAUDE_PLUGIN_NODE_PASS-unset}"\n' > "$BATS_TEST_TMPDIR/sysbin/node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/sysbin:$BASE" 0
  [ "${output%% *}" = "${output#* }" ]
}

@test "outside plugin context, version system ends at the system node instead of looping" {
  export SHIM_FORWARD=1
  run -0 env PATH="$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BATS_TEST_TMPDIR/sysbin:$BASE" "$WRAP/node" a b
  [ "$output" = "system a b" ]
  [ ! -e "$BATS_TEST_TMPDIR/asdf-calls" ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/shims/shim-calls")" -le 2 ]
}

@test "an asdf without the nodejs plugin falls through and logs nothing" {
  export CLAUDE_PLUGIN_ROOT=/plugin SHIM_EXIT=0 NO_PLUGIN=1
  rm "$BATS_TEST_TMPDIR/home-node"
  hook "$WRAP:$BATS_TEST_TMPDIR/asdfbin:$BATS_TEST_TMPDIR/shims:$BASE" 0
  [ "$status" -eq 0 ]
  [ "$output" = "shim a b" ]
  [ ! -e "$LOG" ]
}
