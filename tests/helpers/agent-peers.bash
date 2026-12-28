# Loaded with `load helpers/agent-peers` by the tests of the agent panes and
# their mail. agent_peers_stubs puts the stand-ins of
# tests/fixtures/agent-peers/bin in front of the real tools; each stand-in's
# header says which files in $BATS_TEST_TMPDIR/stub it answers from.

AGENT_PEERS_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/agent-peers/bin" && pwd)"

# Call it plainly, not inside $( ), or the exports are lost with the subshell.
agent_peers_stubs() {
  mkdir -p "$BATS_TEST_TMPDIR/stub"
  export PATH="$AGENT_PEERS_BIN:$PATH"
  export POSTBOX_AGENT_POSTBOX="$AGENT_PEERS_BIN/postbox"
  export POSTBOX_AGENT_CMD="$AGENT_PEERS_BIN/postbox-agent"
  export POSTBOX_TAILNET="$AGENT_PEERS_BIN/tailnet"
}
