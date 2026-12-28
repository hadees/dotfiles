#!/usr/bin/env bats

# The hermes() wrapper in dot_functions routes the Hermes harness through a
# per-repo profile pin (hermes.profile), refuses a foreign -p/--profile in a
# pinned repo, optionally appends a pinned --model (hermes.model), and — when
# the effective profile's config.yaml points at a local ollama endpoint —
# probes the port and starts `ollama serve` when nothing answers. These tests
# source the real functions under zsh against sandboxed git config, a fake
# $HOME/.hermes profile store, and stub hermes/ollama/curl binaries. All pins
# are test fixtures — no real profile or model names (see CLAUDE.md).
#
# CI can only guard the source copy: a machine that hasn't run
# `chezmoi apply` still runs whatever ~/.functions it last deployed.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  unset HERMES_HOME HERMES_ENVIRONMENT_HINT

  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # Stub hermes: prove the argv the wrapper handed it, and that it ran at all.
  # hermes_peer's question about the profile's own hint is answered from a
  # fixture file, records its argv, and does not count as a launch.
  cat > "$BATS_TEST_TMPDIR/bin/hermes" <<'STUB'
#!/bin/sh
case " $* " in
  *" config get agent.environment_hint ")
    echo "$*" > "$BATS_TEST_TMPDIR/hermes-own-asked"
    cat "$BATS_TEST_TMPDIR/hermes-own-hint" 2>/dev/null
    exit 0 ;;
esac
touch "$BATS_TEST_TMPDIR/hermes-invoked"
printf '%s' "${HERMES_ENVIRONMENT_HINT-}" > "$BATS_TEST_TMPDIR/hermes-hint"
printf '%s' "${CLAUDE_PEER_AGENT-}" > "$BATS_TEST_TMPDIR/hermes-peer-agent"
echo "ARGS=$*"
STUB
  # Stub ollama: log the invocation (with OLLAMA_HOST) and bring the fake
  # server "up" so the wrapper's readiness wait succeeds immediately.
  cat > "$BATS_TEST_TMPDIR/bin/ollama" <<'STUB'
#!/bin/sh
printf '%s\n' "OLLAMA_HOST=${OLLAMA_HOST-UNSET} $*" >> "$BATS_TEST_TMPDIR/ollama.log"
touch "$BATS_TEST_TMPDIR/ollama-up"
STUB
  # Stub curl: the wrapper's port probe. Up iff the flag file exists.
  cat > "$BATS_TEST_TMPDIR/bin/curl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$BATS_TEST_TMPDIR/curl.log"
[ -e "$BATS_TEST_TMPDIR/ollama-up" ] && exit 0
exit 7
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
}

# Make a bare-bones repo (optionally pinned to profile $1); prints its path.
make_repo() {
  local repo="$BATS_TEST_TMPDIR/repo"
  rm -rf "$repo"
  git init -q "$repo"
  [ -n "${1-}" ] && git -C "$repo" config hermes.profile "$1"
  echo "$repo"
}

# Write a profile config.yaml: make_profile <name> <provider> [base_url].
# A trailing top-level key proves the model: block parse stops where it should.
make_profile() {
  local dir="$HOME/.hermes/profiles/$1"
  [ "$1" = default ] && dir="$HOME/.hermes"
  mkdir -p "$dir"
  {
    echo "model:"
    echo "    api_key: x"
    [ -n "${3-}" ] && echo "    base_url: $3"
    echo "    default: some-model"
    echo "    provider: $2"
    echo "providers:"
    echo "    other: {}"
  } > "$dir/config.yaml"
}

# A repo of a fixture owner whose account is mapped to profile $1 via
# hermes.profile.<account> — the account route, as opposed to make_repo's
# per-repo pin. Fixture owner, account and profile names only.
make_mapped_repo() {
  local repo
  repo=$(make_repo)
  git -C "$repo" remote add origin https://github.com/octo-personal/thing.git
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-account
  git config --file "$GIT_CONFIG_GLOBAL" hermes.profile.personal-account "$1"
  echo "$repo"
}

hermes_in() {
  local dir="$1"; shift
  run zsh -c "source '$DOTFUNCTIONS'; cd '$dir'; hermes $*"
}

hermes_peer_in() {
  local dir="$1"; shift
  run zsh -c "source '$DOTFUNCTIONS'; cd '$dir'; hermes_peer $*"
}

# hermes_peer_wait_in <dir> <stdin text>: the Hermes peer as `claude-peer hermes --wait` runs it
hermes_peer_wait_in() {
  local dir="$1" input="$2"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$dir'; CLAUDE_PEER_HERMES_WAIT=1 hermes_peer" <<<"$input"
}

@test "dot_functions defines the hermes wrapper and its ollama helper" {
  run zsh -c "source '$DOTFUNCTIONS'; whence -w hermes hermes_ensure_ollama"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hermes: function"* ]]
  [[ "$output" == *"hermes_ensure_ollama: function"* ]]
}

@test "unpinned directory passes through untouched" {
  hermes_in "$BATS_TEST_TMPDIR" chat --foo
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=chat --foo" ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
}

@test "pinned repo injects -p <profile> first" {
  repo=$(make_repo hardened)
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
}

@test "pinned repo refuses a foreign -p and never launches hermes" {
  repo=$(make_repo hardened)
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes -p other 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
  grep -q "pinned to profile 'hardened'" "$BATS_TEST_TMPDIR/stderr"
  grep -q "refusing explicit '-p other'" "$BATS_TEST_TMPDIR/stderr"
}

@test "pinned repo refuses a foreign --profile=<name> too" {
  repo=$(make_repo hardened)
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes --profile=other 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -ne 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
  grep -q "refusing explicit '--profile other'" "$BATS_TEST_TMPDIR/stderr"
}

@test "explicitly naming the pinned profile is a no-op, not a duplicate flag" {
  repo=$(make_repo hardened)
  hermes_in "$repo" -p hardened chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
}

@test "a -p after -- belongs to the child command, not the profile scan" {
  repo=$(make_repo hardened)
  hermes_in "$repo" -- -p other
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened -- -p other" ]
}

@test "a -p value that cannot be a profile name is not a profile selection" {
  # Mirrors hermes' own guard (e.g. pytest's `-p no:xdist` passthrough).
  repo=$(make_repo hardened)
  hermes_in "$repo" -p no:xdist
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened -p no:xdist" ]
}

@test "a lingering hermes.launcher pin is refused with the migration printed" {
  repo=$(make_repo hardened)
  git -C "$repo" config hermes.launcher bin/hermes
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -ne 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
  grep -q 'hermes.launcher pin is retired' "$BATS_TEST_TMPDIR/stderr"
  grep -q 'git config --unset hermes.launcher' "$BATS_TEST_TMPDIR/stderr"
}

@test "hermes.model pin appends --model after the profile flag" {
  repo=$(make_repo hardened)
  git -C "$repo" config hermes.model fixture-model
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened --model fixture-model chat" ]
}

@test "an explicit -m outranks the hermes.model pin" {
  repo=$(make_repo hardened)
  git -C "$repo" config hermes.model fixture-model
  hermes_in "$repo" -m user-model chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened -m user-model chat" ]
}

@test "local ollama profile with the server down starts ollama serve and still launches" {
  repo=$(make_repo hardened)
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
  grep -q '^OLLAMA_HOST=127.0.0.1:11434 serve$' "$BATS_TEST_TMPDIR/ollama.log"
}

@test "local ollama profile with the server up starts nothing" {
  repo=$(make_repo hardened)
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  touch "$BATS_TEST_TMPDIR/ollama-up"
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
}

@test "cloud-provider profile never probes or spawns a local server" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
  [ ! -e "$BATS_TEST_TMPDIR/curl.log" ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
}

@test "ollama-named provider on a non-loopback base_url is left alone" {
  # A LAN/WireGuard ollama endpoint is not ours to start.
  repo=$(make_repo hardened)
  make_profile hardened ollama 'http://192.168.1.50:11434/v1'
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
}

@test "unpinned launch still ensures ollama for the root config" {
  make_profile default ollama 'http://127.0.0.1:11434/v1'
  hermes_in "$BATS_TEST_TMPDIR" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=chat" ]
  grep -q 'serve' "$BATS_TEST_TMPDIR/ollama.log"
}

@test "a subcommand or an info flag never starts the local server; a chat or an option-led launch does" {
  repo=$(make_repo hardened)
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  hermes_in "$repo" profile list
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "profile list started ollama"; false; }
  hermes_in "$repo" --version
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "--version started ollama"; false; }
  hermes_in "$repo" chat --help
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "chat --help started ollama"; false; }
  hermes_in "$repo" chat
  [ -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "chat did not start ollama"; false; }
  rm -f "$BATS_TEST_TMPDIR/ollama.log" "$BATS_TEST_TMPDIR/ollama-up"
  hermes_in "$repo" -t web
  [ -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "an option-led launch did not start ollama"; false; }
  rm -f "$BATS_TEST_TMPDIR/ollama.log" "$BATS_TEST_TMPDIR/ollama-up"
  hermes_in "$repo"
  [ -e "$BATS_TEST_TMPDIR/ollama.log" ] || { echo "a bare hermes did not start ollama"; false; }
}

@test "an explicit -p in an unpinned directory ensures that profile's server" {
  make_profile side ollama-launch 'http://127.0.0.1:11500/v1'
  hermes_in "$BATS_TEST_TMPDIR" -p side chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p side chat" ]
  grep -q '^OLLAMA_HOST=127.0.0.1:11500 serve$' "$BATS_TEST_TMPDIR/ollama.log"
}

@test "hermes-doctor reports pins, profile, config, and a down server — without starting it" {
  repo=$(make_repo hardened)
  git -C "$repo" config hermes.model fixture-model
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrapper: hermes: function"* ]]
  [[ "$output" == *"defined: ok"* ]]
  [[ "$output" == *"pin:     hardened (hermes.profile)"* ]]
  [[ "$output" == *"model:   fixture-model (hermes.model"* ]]
  [[ "$output" == *"profile: hardened (pinned)"* ]]
  [[ "$output" == *"config:  $HOME/.hermes/profiles/hardened/config.yaml"* ]]
  [[ "$output" == *"ollama:  DOWN at 127.0.0.1:11434"* ]]
  # Report-only: the wrapper starts the server, the doctor never does.
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
}

@test "hermes-doctor: running server and cloud provider read correctly" {
  repo=$(make_repo hardened)
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  touch "$BATS_TEST_TMPDIR/ollama-up"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ollama:  listening at 127.0.0.1:11434 (model.provider: ollama-launch)"* ]]
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ollama:  not involved (model.provider: openrouter)"* ]]
}

@test "hermes-doctor calls out a missing profile and a lingering launcher pin" {
  repo=$(make_repo hardened)
  git -C "$repo" config hermes.launcher bin/hermes
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale:   hermes.launcher='bin/hermes' is RETIRED"* ]]
  [[ "$output" == *"git config --unset hermes.launcher"* ]]
  [[ "$output" == *"profile MISSING — run: hermes profile create hardened"* ]]
}

@test "hermes-doctor: unpinned cwd follows the sticky active_profile" {
  mkdir -p "$HOME/.hermes"
  echo side > "$HOME/.hermes/active_profile"
  make_profile side openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$BATS_TEST_TMPDIR'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pin:     <none"* ]]
  [[ "$output" == *"profile: side (sticky ~/.hermes/active_profile)"* ]]
  [[ "$output" == *"config:  $HOME/.hermes/profiles/side/config.yaml"* ]]
}

@test "works under Claude Code's zsh options (no bare glob qualifiers)" {
  # Same non-default options as tests/tailnet.bats; emulate -L zsh in the
  # wrapper must shield the routing from them.
  repo=$(make_repo hardened)
  make_profile hardened ollama-launch 'http://127.0.0.1:11434/v1'
  opts="no_bare_glob_qual no_case_glob glob_star_short no_extended_glob nomatch"
  run zsh -c "setopt $opts; source '$DOTFUNCTIONS'; cd '$repo'; hermes chat"
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
  grep -q 'serve' "$BATS_TEST_TMPDIR/ollama.log"
}

@test "account mapping injects -p for an unpinned repo of a mapped owner" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p fixture-home chat" ]
}

@test "a per-repo pin outranks the account mapping" {
  repo=$(make_mapped_repo fixture-home)
  git -C "$repo" config hermes.profile hardened
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened chat" ]
}

@test "an explicit -p under an account mapping is honoured, not refused" {
  repo=$(make_mapped_repo fixture-home)
  make_profile other openrouter 'https://example.invalid/api/v1'
  hermes_in "$repo" -p other chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p other chat" ]
}

@test "the two hermes.profile keys do not shadow each other" {
  # `hermes.profile` (the pin) and `hermes.profile.<account>` (the mapping)
  # are a section key and a subsection entry; a mapping alone is not a pin.
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  run git -C "$repo" config --get hermes.profile
  [ "$status" -ne 0 ]
  hermes_in "$repo" -p other chat
  [ "$status" -eq 0 ]
}

@test "a mapped profile that is not created here refuses and never launches" {
  repo=$(make_mapped_repo fixture-home)
  hermes_in "$repo" chat
  [ "$status" -eq 1 ]
  [[ "$output" == *"account personal-account maps to profile 'fixture-home' (hermes.profile.personal-account) but it is not created here"* ]]
  [[ "$output" == *"hermes profile create fixture-home"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes-doctor reports the account mapping as the profile source" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pin:     <none"* ]]
  [[ "$output" == *"account: personal-account"* ]]
  [[ "$output" == *"mapping: fixture-home (hermes.profile.personal-account)"* ]]
  [[ "$output" == *"profile: fixture-home (mapped via hermes.profile.personal-account)"* ]]
  [[ "$output" == *"config:  $HOME/.hermes/profiles/fixture-home/config.yaml"* ]]
}

@test "hermes.worktree=true adds --worktree inside a repo and nowhere else" {
  repo=$(make_repo)
  git config --file "$GIT_CONFIG_GLOBAL" hermes.worktree true
  hermes_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=--worktree chat" ]
  # Not a work tree: the flag would be an error, so it is not added.
  hermes_in "$BATS_TEST_TMPDIR" chat
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=chat" ]
}

@test "hermes.worktree: an explicit -w or --worktree is never doubled" {
  repo=$(make_repo)
  git config --file "$GIT_CONFIG_GLOBAL" hermes.worktree true
  hermes_in "$repo" -w chat
  [ "$output" = "ARGS=-w chat" ]
  hermes_in "$repo" chat --worktree
  [ "$output" = "ARGS=chat --worktree" ]
}

@test "hermes.worktree: a repo's own false outranks the machine-wide true, and the flag follows the profile" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  git config --file "$GIT_CONFIG_GLOBAL" hermes.worktree true
  hermes_in "$repo" chat
  [ "$output" = "ARGS=-p hardened --worktree chat" ]
  git -C "$repo" config hermes.worktree false
  hermes_in "$repo" chat
  [ "$output" = "ARGS=-p hardened chat" ]
}

@test "hermes-doctor reports the worktree setting for a repo, a non-repo, and off" {
  repo=$(make_repo)
  git config --file "$GIT_CONFIG_GLOBAL" hermes.worktree true
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  # The toplevel is git's resolved path (a symlinked tmpdir differs from $repo).
  [[ "$output" == *"worktree: on — chats run in $(git -C "$repo" rev-parse --show-toplevel)/.worktrees/hermes-<id> (hermes.worktree)"* ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$BATS_TEST_TMPDIR'; hermes-doctor"
  [[ "$output" == *"worktree: on, but this is not a git work tree"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" --unset hermes.worktree
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [[ "$output" == *"worktree: off"* ]]
}

PEER_NONE="claude-peer: no Hermes profile for this account; plain shell (hermes-doctor explains)"

@test "hermes_peer: an unrouted directory is a plain shell, even with a sticky active_profile" {
  mkdir -p "$HOME/.hermes"
  echo side > "$HOME/.hermes/active_profile"
  make_profile side openrouter 'https://example.invalid/api/v1'
  repo=$(make_repo)
  hermes_peer_in "$repo" chat
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes_peer: outside any repository prints the one line and runs nothing" {
  hermes_peer_in "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes_peer: an unrouted one-shot task fails instead of passing silently" {
  hermes_peer_in "$BATS_TEST_TMPDIR" -z "do a thing"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no Hermes profile for this account"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
  hermes_peer_in "$BATS_TEST_TMPDIR" -zthing
  [ "$status" -eq 1 ]
  hermes_peer_in "$BATS_TEST_TMPDIR" --oneshot=thing
  [ "$status" -eq 1 ]
}

@test "hermes_peer: a mapped account runs the wrapper with its profile" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p fixture-home" ]
}

@test "hermes_peer: tells hermes it works in the repository its Lead leads" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo"
  [ "$status" -eq 0 ]
  top=$(git -C "$repo" rev-parse --show-toplevel)
  hint=$(cat "$BATS_TEST_TMPDIR/hermes-hint")
  [[ "$hint" == "You are the Hermes peer in the Claude Peers tab of the git repository at $top on the host."* ]]
  [[ "$hint" == *"Its Lead, a Claude Code session, works in that checkout"* ]]
  [[ "$hint" == *"if you were given a worktree of your own (it may sit under $top), work inside it; if not, do not switch branches in $top."* ]]
  [[ "$hint" == *"belongs to that repository"*"do not edit any other." ]]
}

@test "hermes_peer: the hint is not left in the calling shell" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes_peer >/dev/null; print -r -- \"after=\${HERMES_ENVIRONMENT_HINT-unset}\""
  [ "$status" -eq 0 ]
  [ "$output" = "after=unset" ]
}

@test "hermes_peer: an empty hint in the environment opts out" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; HERMES_ENVIRONMENT_HINT= hermes_peer"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" = "" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-own-asked" ]
}

@test "hermes_peer: a hint already set is left alone" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; HERMES_ENVIRONMENT_HINT=mine hermes_peer"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" = mine ]
}

@test "hermes_peer: the profile's own agent.environment_hint is kept ahead of the note" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  printf 'a sandbox\nbehind a proxy\n' > "$BATS_TEST_TMPDIR/hermes-own-hint"
  hermes_peer_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened" ]
  [ "$(cat "$BATS_TEST_TMPDIR/hermes-own-asked")" = "-p hardened config get agent.environment_hint" ]
  [[ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" == 'a sandbox'$'\n''behind a proxy'$'\n\n''You are the Hermes peer'* ]]
}

@test "hermes_peer: arguments that name a profile get the note and no other profile's hint" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  make_profile other openrouter 'https://example.invalid/api/v1'
  echo 'a sandbox' > "$BATS_TEST_TMPDIR/hermes-own-hint"
  hermes_peer_in "$repo" -p other
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p other" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-own-asked" ]
  [[ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" == 'You are the Hermes peer'* ]]
}

@test "hermes_peer: a one-shot task (-z) carries the note too" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo" -z task
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened -z task" ]
  [[ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" == 'You are the Hermes peer'* ]]
}

@test "hermes_peer: a one-shot does not pass the pane's agent mark on" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  CLAUDE_PEER_AGENT=hermes hermes_peer_in "$repo" chat
  [ "$(cat "$BATS_TEST_TMPDIR/hermes-peer-agent")" = hermes ]
  CLAUDE_PEER_AGENT=hermes hermes_peer_in "$repo" '-z task; print -r -- "after=$CLAUDE_PEER_AGENT"'
  [ -z "$(cat "$BATS_TEST_TMPDIR/hermes-peer-agent")" ]
  [ "${lines[1]}" = after=hermes ]
}

@test "hermes_peer: from a linked worktree the note names the checkout Lead stands in" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  git -C "$repo" worktree add -q -b lead "$BATS_TEST_TMPDIR/leadwt"
  hermes_peer_in "$BATS_TEST_TMPDIR/leadwt"
  [ "$status" -eq 0 ]
  wt=$(git -C "$BATS_TEST_TMPDIR/leadwt" rev-parse --show-toplevel)
  [[ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" == *"the git repository at $wt on the host."* ]]
}

@test "hermes_peer: a pinned repo runs the wrapper with the pin" {
  repo=$(make_repo hardened)
  make_profile hardened openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p hardened" ]
}

@test "hermes_peer: a mapped profile that is not created is the wrapper's refusal" {
  repo=$(make_mapped_repo fixture-home)
  hermes_peer_in "$repo"
  [ "$status" -eq 1 ]
  [[ "$output" == *"maps to profile 'fixture-home'"*"but it is not created here"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes_peer: hermes.worktree is the wrapper's, --worktree appears exactly once" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  git config --file "$GIT_CONFIG_GLOBAL" hermes.worktree true
  hermes_peer_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p fixture-home --worktree" ]
}

@test "hermes_peer: arguments pass through" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo" chat --foo
  [ "$status" -eq 0 ]
  [ "$output" = "ARGS=-p fixture-home chat --foo" ]
}

@test "hermes_peer: with CLAUDE_PEER_HERMES_WAIT=1 a routed directory asks first, Return starts hermes and asks again" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_peer_wait_in "$repo" ""
  [ "$status" -eq 0 ]
  PROMPT="Hermes (fixture-home): Return starts hermes here, q leaves a shell"
  [ "$output" = "$PROMPT"$'\n'"ARGS=-p fixture-home"$'\n'"$PROMPT" ]
  [[ "$(cat "$BATS_TEST_TMPDIR/hermes-hint")" == 'You are the Hermes peer'* ]]
}

@test "hermes_peer: while waiting, q leaves without running hermes and another word asks again" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_peer_wait_in "$repo" $'x\nq'
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Return starts hermes here' <<<"$output")" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes_peer: while waiting, an unrouted directory prints the old line and never asks" {
  repo=$(make_repo)
  hermes_peer_wait_in "$repo" ""
  [ "$status" -eq 0 ]
  [ "$output" = "$PEER_NONE" ]
  [ ! -e "$BATS_TEST_TMPDIR/hermes-invoked" ]
}

@test "hermes_peer: without the wait variable a routed directory starts hermes at once" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  hermes_peer_in "$repo" <<<"q"
  [ "$output" = "ARGS=-p fixture-home" ]
}

@test "hermes-doctor peer: line says hermes as the routed profile, or plain shell" {
  repo=$(make_mapped_repo fixture-home)
  make_profile fixture-home openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; hermes-doctor"
  [[ "$output" == *"defined: ok"* ]]
  [[ "$output" == *"peer:    hermes as fixture-home (what the Claude Peers Hermes peer runs here)"* ]]
  # The sticky default must not be reported as what the peer runs.
  mkdir -p "$HOME/.hermes"
  echo side > "$HOME/.hermes/active_profile"
  make_profile side openrouter 'https://example.invalid/api/v1'
  run zsh -c "source '$DOTFUNCTIONS'; cd '$BATS_TEST_TMPDIR'; hermes-doctor"
  [[ "$output" == *"profile: side (sticky ~/.hermes/active_profile)"* ]]
  [[ "$output" == *"peer:    plain shell (nothing routes here; the peer never uses hermes' sticky default)"* ]]
}
