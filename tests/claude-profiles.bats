#!/usr/bin/env bats

# The claude() wrapper in dot_functions picks a Claude Code config directory
# from the cwd's origin remote, via the credential.<url>.username pins and
# claude.profile.<account> mappings in git config. These tests source the
# real functions under zsh against a sandboxed git config, fake repos with
# every supported origin-URL shape, and a stub `claude` binary that reports
# the CLAUDE_CONFIG_DIR it was launched with. All pins here are test
# fixtures — no real account or org names may appear (see CLAUDE.md).
#
# CI can only guard the source copy: a machine that hasn't run
# `chezmoi apply` still runs whatever ~/.functions it last deployed.
# tests/chezmoi.bats guards that the file renders at all.

setup() {
  # python3 is resolved to its real interpreter before HOME is sandboxed, and
  # re-exposed under a stub on PATH below: an asdf shim (as on this machine)
  # resolves relative to $HOME and exits 126 the moment that is overridden.
  REAL_PYTHON3=''
  REAL_PYTHON3="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || REAL_PYTHON3=''
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  # BROWSER/OPEN_AS_ALIAS: a pinned Claude session (where these tests are
  # usually run from) exports both, and the wrapper's inherit/clear rules
  # are exactly what is under test. SSH_CONNECTION gates the pair too.
  # The wrapper's own exports are the same trap: a session launched through
  # the wrapper hands them to these tests, and the defaults under test would
  # be inherited rather than applied.
  unset CLAUDE_PROFILE CLAUDE_CONFIG_DIR CLAUDE_SECOND_SESSION BROWSER OPEN_AS_ALIAS SSH_CONNECTION \
    CLAUDE_CODE_SUBAGENT_MODEL CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL \
    CLAUDE_CODE_PROMPT_CACHE_TTL PONYTAIL_SUBAGENT_MATCHER \
    CLAUDE_CODE_DISABLE_TERMINAL_TITLE CLAUDE_CODEX_PROXY CLAUDE_CODEX_ROUTE \
    CLAUDE_CODEX_REASON ANTHROPIC_BASE_URL ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN \
    ANTHROPIC_UNIX_SOCKET CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX \
    CLAUDE_CODE_USE_FOUNDRY CLAUDE_CODE_USE_ANTHROPIC_AWS \
    CLAUDE_CODE_ENABLE_FINE_GRAINED_TOOL_STREAMING ENABLE_TOOL_SEARCH \
    CLAUDE_CODE_GATEWAY_HINT_HEADERS

  # Fixture pins: one "work" org and one "personal" owner, mapped to two
  # accounts; work maps to the default dir, personal to a separate profile.
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-work-org.username work-account
  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-account
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.work-account '~/.claude'
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.personal-account '~/.claude-personal'
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

  # Stub claude: prove which config dir (if any) the wrapper handed it.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  chmod +x "$BATS_TEST_TMPDIR/bin/claude"
  if [ -n "$REAL_PYTHON3" ]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PYTHON3" > "$BATS_TEST_TMPDIR/bin/python3"
    chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  fi
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  # A fresh API cookie (the stand-in socket is absent, so the cookie is newer
  # than it): no pty test meets the no-cookie launch line unless it removes
  # this file.
  mkdir -p "$HOME/.local/state/iterm2"
  : > "$HOME/.local/state/iterm2/api-cookie"
  # An iTerm2 that does not exist, so no test meets the developer's real one
  # (a Sparkle update past the skill's stamp would add a launch line to every
  # pty test). The tests about the drift line point it at a fake bundle.
  export ITERM2_APP="$BATS_TEST_TMPDIR/no-iterm2.app"

  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
}

# Make a bare-bones repo whose origin is $1; prints its path.
make_repo() {
  local repo="$BATS_TEST_TMPDIR/repo"
  rm -rf "$repo"
  git init -q "$repo"
  git -C "$repo" remote add origin "$1"
  echo "$repo"
}

account_in() {
  run zsh -c "source '$DOTFUNCTIONS'; cd '$1'; gh_account_for_cwd"
}

claude_in() {
  run zsh -c "source '$DOTFUNCTIONS'; cd '$1'; claude"
}

# The profile choice is the same on a machine that routes through claude-codex:
# the one test here that plants a healthy proxy (installed executable, health
# answer), so no other test meets it. tests/claude-proxy.bats is about routing.
@test "claude: a routed launch still gets its account's config dir" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  mkdir -p "$HOME/.cargo/bin"
  printf '#!/bin/sh\nexit 0\n' > "$HOME/.cargo/bin/claude-codex"
  chmod +x "$HOME/.cargo/bin/claude-codex"
  printf '#!/bin/sh\nprintf "{\\"ok\\":true}\\n200"\n' > "$BATS_TEST_TMPDIR/bin/curl"
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-UNSET} ROUTE=${CLAUDE_CODEX_ROUTE-UNSET} URL=${ANTHROPIC_BASE_URL-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal ROUTE=routed URL=http://127.0.0.1:18765" ]
}

@test "dot_functions defines the claude wrapper and account resolver" {
  run zsh -c "source '$DOTFUNCTIONS'; whence -w claude gh_account_for_cwd gh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude: function"* ]]
  [[ "$output" == *"gh_account_for_cwd: function"* ]]
  [[ "$output" == *"gh: function"* ]]
}

@test "resolver: SSH host-alias origin resolves through the owner segment" {
  repo=$(make_repo 'git@github-workalias:octo-work-org/some-repo.git')
  account_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "work-account" ]
}

@test "resolver: plain github.com SSH origin resolves" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  account_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "personal-account" ]
}

@test "resolver: HTTPS origin resolves" {
  repo=$(make_repo 'https://github.com/octo-work-org/some-repo.git')
  account_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "work-account" ]
}

@test "resolver: unpinned owner fails silently" {
  repo=$(make_repo 'git@github.com:someone-else/some-repo.git')
  account_in "$repo"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "resolver: outside any git repo fails silently" {
  account_in "$BATS_TEST_TMPDIR"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "claude: repo mapped to the default dir runs with CLAUDE_CONFIG_DIR unset" {
  # Keychain regression guard: setting CLAUDE_CONFIG_DIR at all — even to
  # ~/.claude itself — switches Claude Code off Keychain auth.
  repo=$(make_repo 'git@github-workalias:octo-work-org/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude: repo mapped to a non-default profile exports its expanded dir" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "claude: unpinned repo falls back to plain claude" {
  repo=$(make_repo 'git@github.com:someone-else/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude: CLAUDE_PROFILE account override beats the cwd" {
  repo=$(make_repo 'git@github-workalias:octo-work-org/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE=personal-account claude"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "claude: CLAUDE_PROFILE literal directory override is used as-is" {
  repo=$(make_repo 'git@github-workalias:octo-work-org/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE='$BATS_TEST_TMPDIR/custom-profile' claude"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/custom-profile" ]
}

@test "claude-doctor: traces resolution and flags a missing login" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrapper: claude: function"* ]]
  [[ "$output" == *"defined: ok (24 helpers)"* ]]
  [[ "$output" == *"binary:  $BATS_TEST_TMPDIR/bin/claude"* ]]
  [[ "$output" == *"account: personal-account"* ]]
  [[ "$output" == *"launch:  $HOME/.claude-personal"* ]]
  [[ "$output" == *"NOT LOGGED IN"* ]]
  # A helper the wrapper needs is gone (Claude Code's shell snapshot has
  # dropped functions before): named, before any line that depends on it.
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; unfunction claude_profile_dir; claude-doctor 2>/dev/null"
  [[ "$output" == *"defined: MISSING claude_profile_dir — a shell snapshot or partial source dropped them; source ~/.functions again"* ]]
}

@test "claude-doctor: titles line reports the claude.terminal-title gate" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"titles:  claude.terminal-title=unset"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" claude.terminal-title false
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"titles:  claude.terminal-title=false"* ]]
  [[ "$output" == *"off (the shim names the row)"* ]]
}

@test "claude-doctor: names the deny guard's rule count and fail-closed wiring" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # denyguard itself needs a real python3 (see setup).
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  ln -s "$BATS_TEST_DIRNAME/../bin/executable_denyguard" "$BATS_TEST_TMPDIR/bin/denyguard"

  mkdir -p "$HOME/.claude-personal"
  cat > "$HOME/.claude-personal/settings.json" <<'JSON'
{
  "permissions": {"deny": ["Read(~/code/octo-secret/**)", "Read(~/.hushfile)"]},
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "timeout": 10,
        "command": "[ -x ~/bin/denyguard ] && exec ~/bin/denyguard hook || { echo 'denyguard: ~/bin/denyguard is not installed; refusing Bash until `dotfiles` deploys it' >&2; exit 2; }"}]}
    ]
  }
}
JSON
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"deny:    2 path rules in $HOME/.claude-personal/settings.json; Bash guard: wired fail-closed; ~/bin/denyguard: "* ]]
  [[ "$output" == *"denies logged: 0"* ]]
}

@test "claude-doctor: memguard line reports the hook wiring, the seat and the log's counts" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # memoryguard itself needs a real python3 (see setup).
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  mkdir -p "$HOME/bin" "$HOME/.claude-personal"
  # A memoryguard already deployed on this machine would answer for the fake
  # HOME's log: keep only PATH entries that hold none.
  local d dirs clean=
  IFS=: read -ra dirs <<< "$PATH"
  for d in "${dirs[@]}"; do [ -x "$d/memoryguard" ] || clean="$clean:$d"; done
  export MG_PATH="$HOME/bin$clean"
  doctor() { run zsh -c "export PATH=\"\$MG_PATH\"; source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"; }

  # Nothing deployed, nothing wired.
  doctor
  [[ "$output" == *"memguard: hook: not wired in $HOME/.claude-personal/settings.json; ~/bin/memoryguard: missing; seat: missing; decisions logged: ? (no memoryguard)"* ]]

  # Deployed, seat present, wired; a log of 4 decisions, one of them an error,
  # one block that the operator later kept.
  ln -s "$BATS_TEST_DIRNAME/../bin/executable_memoryguard" "$HOME/bin/memoryguard"
  mkdir -p "$HOME/.claude-personal/agents" "$HOME/.local/state/memoryguard"
  : > "$HOME/.claude-personal/agents/decide-haiku.md"
  printf '{"hooks": {"PreToolUse": [{"hooks": [{"command": "[ -x ~/bin/memoryguard ] && exec ~/bin/memoryguard hook pre || true"}]}]}}\n' \
    > "$HOME/.claude-personal/settings.json"
  t='2026-11-12T10:00:00Z'
  {
    printf '%s\tp\ts\taaaaaaaa\t1111111111111111\tblock\tdocs\t0.9\t100\t-\n' "$t"
    printf '%s\tp\ts\taaaaaaaa\t2222222222222222\tallow-keep\t-\t-\t-\t-\n' "$t"
    printf '%s\tp\ts\tbbbbbbbb\t3333333333333333\tallow-memory\tmemory\t0.9\t100\t-\n' "$t"
    printf '%s\tp\ts\tcccccccc\t4444444444444444\tallow-error\t-\t-\t-\ttimeout\n' "$t"
  } > "$HOME/.local/state/memoryguard/decisions.tsv"
  doctor
  [[ "$output" == *"memguard: hook: wired in $HOME/.claude-personal/settings.json; ~/bin/memoryguard: present; seat: deployed; decisions logged: 4 (1 refused, 1 errors, 1 refusals later kept)"* ]]

  # A memoryguard that fails (no python3 makes it print nothing and exit 2)
  # must not read as an empty, healthy log.
  rm "$HOME/bin/memoryguard"
  printf '#!/bin/sh\nexit 2\n' > "$HOME/bin/memoryguard"
  chmod +x "$HOME/bin/memoryguard"
  doctor
  [[ "$output" == *"decisions logged: ? (memoryguard log failed)"* ]]
}

@test "claude-doctor: topics line reports the hook wiring, the script, the on-demand topics and the log" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  # shared-memory itself needs a real python3 (see setup).
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  mkdir -p "$HOME/bin" "$HOME/.claude-personal"
  unset SHARED_MEMORY_DIR
  export XDG_STATE_HOME="$HOME/.local/state"
  # A shared-memory already deployed on this machine would answer for the fake
  # HOME: keep only PATH entries that hold none.
  local d dirs clean=
  IFS=: read -ra dirs <<< "$PATH"
  for d in "${dirs[@]}"; do [ -x "$d/shared-memory" ] || clean="$clean:$d"; done
  export SM_PATH="$HOME/bin$clean"
  doctor() { run zsh -c "export PATH=\"\$SM_PATH\"; source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"; }

  # Nothing deployed, nothing wired: "?" rather than a healthy zero.
  doctor
  [[ "$output" == *"topics:  hook: not wired in $HOME/.claude-personal/settings.json; ~/bin/shared-memory: missing; on demand: ?; injected: ?"* ]]

  # Deployed, two of the three commands wired (start and tool): one
  # always-loaded topic, one topic per hook class and one pointer; a log of 3
  # injections, 2 already told, an error and a nopython row (a skipped topic
  # and an oversize one are neither).
  ln -s "$BATS_TEST_DIRNAME/../bin/executable_shared-memory" "$HOME/bin/shared-memory"
  mkdir -p "$HOME/.claude-shared/topics" "$HOME/.local/state/shared-memory"
  printf '# Memory\n\n@topics/always-one.md\n\n- `seeing-pane.md`: a pane.\n- `delegation-and-model-routing.md`: a main conversation.\n' > "$HOME/.claude-shared/CLAUDE.md"
  for t in always-one delegation-and-model-routing claude-peers commit-signing tailnet-routed-ssh seeing-pane; do
    printf '## %s\n\ntext\n' "$t" > "$HOME/.claude-shared/topics/$t.md"
  done
  printf '{"hooks": {"x": "shared-memory hook start", "y": "shared-memory hook tool"}}\n' > "$HOME/.claude-personal/settings.json"
  {
    printf '2026-11-12T10:00:00Z\t.claude-personal\tstart\tclaude-peers\tinjected\n'
    printf '2026-11-12T10:00:00Z\t.claude-personal\ttool\tcommit-signing\tinjected\n'
    printf '2026-11-12T10:01:00Z\t.claude-personal\ttool\ttailnet-routed-ssh\tinjected\n'
    printf '2026-11-12T10:02:00Z\t.claude-personal\ttool\tcommit-signing\ttold\n'
    printf '2026-11-12T10:03:00Z\t.claude-personal\ttool\tcommit-signing\ttold\n'
    printf '2026-11-12T10:04:00Z\t.claude-personal\tstart\tlead\terror\n'
    printf '2026-11-12T10:05:00Z\t.claude-personal\tstart\t-\tnopython\n'
    printf '2026-11-12T10:06:00Z\t.claude-personal\tstart\tlead\timported\n'
    printf '2026-11-12T10:07:00Z\t.claude-personal\tstart\tlead\toversize\n'
  } > "$HOME/.local/state/shared-memory/injections.tsv"
  doctor
  [[ "$output" == *"topics:  hook: partly wired (missing main) in $HOME/.claude-personal/settings.json; ~/bin/shared-memory: present; on demand: 5 (main 1, start 1, tool 2, pointer 1); injected: 3 (2 already told, 2 errors)"* ]]

  # All three commands wired.
  printf '{"hooks": {"x": "shared-memory hook start", "y": "shared-memory hook main", "z": "shared-memory hook tool"}}\n' > "$HOME/.claude-personal/settings.json"
  doctor
  [[ "$output" == *"topics:  hook: wired in $HOME/.claude-personal/settings.json; "* ]]

  # A shared-memory that fails (no python3 makes it print nothing and exit 1)
  # must not read as an empty, healthy log.
  rm "$HOME/bin/shared-memory"
  printf '#!/bin/sh\nexit 1\n' > "$HOME/bin/shared-memory"
  chmod +x "$HOME/bin/shared-memory"
  doctor
  [[ "$output" == *"~/bin/shared-memory: present; on demand: ?; injected: ?"* ]]
}

@test "claude-doctor: tabstatus counts events on the shim, on iTerm2's own hook, on neither" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  command -v python3 >/dev/null || skip "python3 not installed"
  # A real python3 for the same reason as the deny test above.
  REAL_PYTHON3="$(python3 -c 'import sys; print(sys.executable)')"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PYTHON3" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  mkdir -p "$HOME/.claude-personal" "$HOME/.local/libexec/cc-status-shim" "$HOME/.local/state/tabstatus"
  settings="$HOME/.claude-personal/settings.json"
  shim="$HOME/.local/libexec/cc-status-shim/cc-status"
  tabstatus() { run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"; }
  wiring() { run zsh -c "source '$DOTFUNCTIONS'; tabstatus_wiring '$1'"; }

  tabstatus
  [[ "$output" == *"tabstatus: no settings.json in $settings; shim: MISSING"* ]]

  printf '#!/bin/sh\n' > "$shim"; chmod +x "$shim"
  printf 'a\tplan-fable\nb\twork-sonnet\n' > "$HOME/.local/state/tabstatus/s1.seats"
  # C as the rule file spells it, built from $HOME (the same construction as tests/cc-status-shim.bats).
  C="p=\$(cat); [ $HOME/.local/state/iterm2/api-cookie -nt \"$HOME/Library/Application Support/iTerm2/private/socket\" ] && read -r ITERM2_COOKIE ITERM2_KEY <$HOME/.local/state/iterm2/api-cookie && [ -n \"\$ITERM2_KEY\" ] && export ITERM2_COOKIE ITERM2_KEY; printf '%s' \"\$p\" | $HOME/.config/iterm2/it2 handle-agent-hook; printf '%s' \"\$p\" | $HOME/.local/libexec/cc-status-shim/cc-status after"
  # Fixtures: every one of the eleven events on the bare shim (all), on C (c),
  # on C with a quoted iTerm2 handler entry beside it on ten (beside); then
  # Stop on a bare iTerm2 cc-status and SubagentStart on nothing (bare), and
  # Stop on the guarded form (guarded).
  python3 - "$settings" "$shim" "$HOME" "$C" <<'PY'
import json, sys
path, shim, home, c = sys.argv[1:]
ev = "SessionStart SessionEnd UserPromptSubmit PreToolUse PostToolUse PermissionRequest Notification Stop StopFailure SubagentStart SubagentStop".split()
def entry(cmd): return [{"hooks": [{"type": "command", "command": cmd}]}]
raw = home + "/.config/iterm2/cc-status"
handler = '"%s/.config/iterm2/it2" handle-agent-hook' % home
for name, over in (("all", {}), ("bare", {"Stop": raw, "SubagentStart": None}),
                   ("guarded", {"Stop": "[ -x %s ] && %s || true" % (raw, raw), "SubagentStart": None})):
    hooks = {e: entry(over.get(e, shim)) for e in ev if over.get(e, shim) is not None}
    json.dump({"hooks": hooks}, open(path + "." + name, "w"))
hooks = {e: entry(c) for e in ev}
json.dump({"hooks": hooks}, open(path + ".c", "w"))
for e in ev:
    if e != "SubagentStart": hooks[e] = hooks[e] + entry(handler)
json.dump({"hooks": hooks}, open(path + ".beside", "w"))
PY
  wiring "$settings.all"
  [ "$status" -eq 0 ]
  [ "$output" = "events=11 shim=11 after=0 raw=0 both=0 none=0 owned=0" ]
  wiring "$settings.c"
  [ "$output" = "events=11 shim=11 after=11 raw=0 both=0 none=0 owned=10" ]
  wiring "$settings.beside"
  [ "$output" = "events=11 shim=11 after=11 raw=10 both=10 none=0 owned=10" ]
  wiring "$settings.bare"
  [ "$output" = "events=11 shim=9 after=0 raw=1 both=0 none=1 owned=1" ]
  wiring "$settings.guarded"
  [ "$output" = "events=11 shim=9 after=0 raw=1 both=0 none=1 owned=1" ]

  cp "$settings.all" "$settings"
  tabstatus
  [ "$status" -eq 0 ]
  [[ "$output" == *"tabstatus: shim on 11/11 events (handler first on 0), raw iTerm2 hook on 0, both on 0, none on 0 in $settings; shim: $shim; seats live: 2"* ]]
  cp "$settings.c" "$settings"
  tabstatus
  [[ "$output" == *"tabstatus: shim on 11/11 events (handler first on 11), raw iTerm2 hook on 0, both on 0, none on 0 in $settings"* ]]
  cp "$settings.bare" "$settings"
  tabstatus
  [[ "$output" == *"tabstatus: shim on 9/11 events (handler first on 0), raw iTerm2 hook on 1, both on 0, none on 1 in $settings"* ]]
  echo '{not json' > "$settings"
  wiring "$settings"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  tabstatus
  [[ "$output" == *"tabstatus: ? (unreadable settings.json) in $settings"* ]]
}

@test "claude-doctor: names the logged-in account from the profile's .claude.json" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  mkdir -p "$HOME/.claude-personal"
  echo '{"oauthAccount":{"emailAddress":"person@example.com"}}' \
    > "$HOME/.claude-personal/.claude.json"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"logged in as person@example.com"* ]]
}

@test "no underscore-prefixed function names in dot_functions" {
  # Claude Code's shell snapshot (Bash tool, `!` commands) carries shell
  # functions over but silently drops underscore-prefixed ones, leaving
  # callers like claude() half-defined in those shells.
  run grep -En '^(function +_|_[A-Za-z0-9_]+ *\(\))' "$BATS_TEST_DIRNAME/../dot_functions"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "claude-doctor: unpinned repo reports the bare-claude fallback" {
  repo=$(make_repo 'git@github.com:someone-else/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"account: <no credential pin matched>"* ]]
  [[ "$output" == *"(bare claude fallback)"* ]]
}

@test "resolver: mixed-case origin owner resolves through the lowercase pin" {
  # GitHub owners are case-insensitive; the pins are recorded lowercase.
  repo=$(make_repo 'git@github.com:Octo-Personal/Some-Repo.git')
  account_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "personal-account" ]
}

@test "claude: non-repo cwd uses claude.profile.default when pinned" {
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.default '~/.claude-fallback'
  claude_in "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-fallback" ]
}

@test "claude: non-repo cwd without a default pin stays bare claude" {
  claude_in "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude: subagents default to sonnet, in every profile" {
  # The default stub only echoes the config dir; extend it to prove which
  # subagent model the wrapper handed down. Asserted with no profile pinned
  # because the default applies to every profile, mapped or bare.
  printf '#!/bin/sh\necho "SUBAGENT=${CLAUDE_CODE_SUBAGENT_MODEL-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "SUBAGENT=sonnet" ]
}

@test "claude: cache TTLs pin one hour and the ponytail matcher names the writing seats" {
  # Subagents default to a five-minute prompt-cache TTL, and a session on
  # usage credits drops the main conversation to five minutes too; the
  # wrapper pins both to the hour. The matcher only matters once the ponytail
  # plugin is installed, but the default must be exported regardless.
  printf '#!/bin/sh\necho "SUB=${CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL-UNSET} MAIN=${CLAUDE_CODE_PROMPT_CACHE_TTL-UNSET} MATCH=${PONYTAIL_SUBAGENT_MATCHER-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = 'SUB=1h MAIN=1h MATCH=^(work-|unstick-)' ]
}

# A PATH with no asdf on it unless the system dirs carry one (callers skip
# then): stubs, a git that forwards to the real one, and the system dirs.
bare_path() {
  mkdir -p "$BATS_TEST_TMPDIR/tools"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v git)" > "$BATS_TEST_TMPDIR/tools/git"
  chmod +x "$BATS_TEST_TMPDIR/tools/git"
  echo "$BATS_TEST_TMPDIR/bin:$BATS_TEST_TMPDIR/tools:/usr/bin:/bin"
}

plugin_node_dir() {
  PLUGIN_NODE_DIR="$HOME/.local/libexec/claude-plugin-node"
  mkdir -p "$PLUGIN_NODE_DIR"
  printf '#!/bin/sh\n' > "$PLUGIN_NODE_DIR/node"
  chmod +x "$PLUGIN_NODE_DIR/node"
}

@test "claude: the plugin-node wrapper's directory goes first on PATH when asdf and the wrapper exist" {
  plugin_node_dir
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/bin/asdf"
  chmod +x "$BATS_TEST_TMPDIR/bin/asdf"
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "${output%%:*}" = "$PLUGIN_NODE_DIR" ]
}

@test "claude: PATH is byte-identical when asdf is absent" {
  [ ! -x /usr/bin/asdf ] && [ ! -x /bin/asdf ] || skip "asdf is installed in the system dirs"
  plugin_node_dir
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  PATH="$(bare_path)"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "$PATH" ]
}

@test "claude: PATH is byte-identical when the plugin-node wrapper is absent" {
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/bin/asdf"
  chmod +x "$BATS_TEST_TMPDIR/bin/asdf"
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "$PATH" ]
}

@test "claude: a launch from inside a session leaves one occurrence of the plugin-node directory" {
  plugin_node_dir
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/bin/asdf"
  chmod +x "$BATS_TEST_TMPDIR/bin/asdf"
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  PATH="/usr/local/sbin:$PLUGIN_NODE_DIR:$PATH"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "${output%%:*}" = "$PLUGIN_NODE_DIR" ]
  [ "$(printf '%s' "$output" | tr ':' '\n' | grep -cxF "$PLUGIN_NODE_DIR")" -eq 1 ]
}

gh_shim_dir() {
  GH_SHIM_DIR="$HOME/.local/libexec/claude-gh"
  mkdir -p "$GH_SHIM_DIR"
  printf '#!/bin/sh\n' > "$GH_SHIM_DIR/gh"
  chmod +x "$GH_SHIM_DIR/gh"
}

@test "claude: a launch from inside a session leaves one occurrence of the gh shim directory first" {
  gh_shim_dir
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  PATH="/usr/local/sbin:$GH_SHIM_DIR:$PATH"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "${output%%:*}" = "$GH_SHIM_DIR" ]
  [ "$(printf '%s' "$output" | tr ':' '\n' | grep -cxF "$GH_SHIM_DIR")" -eq 1 ]
}

@test "claude: PATH is byte-identical when the gh shim is absent" {
  printf '#!/bin/sh\necho "$PATH"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "$PATH" ]
}

@test "claude: an already-set cache TTL beats the default" {
  printf '#!/bin/sh\necho "SUB=${CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL=5m claude"
  [ "$status" -eq 0 ]
  [ "$output" = "SUB=5m" ]
}

@test "claude: an already-set subagent model beats the default" {
  # `CLAUDE_CODE_SUBAGENT_MODEL=opus claude` is the per-launch override; the
  # wrapper must not stamp its default over a value somebody chose.
  printf '#!/bin/sh\necho "SUBAGENT=${CLAUDE_CODE_SUBAGENT_MODEL-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_SUBAGENT_MODEL=opus claude"
  [ "$status" -eq 0 ]
  [ "$output" = "SUBAGENT=opus" ]
}

@test "claude: Claude Code's own titles are left alone by default" {
  printf '#!/bin/sh\necho "TITLE=${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "TITLE=UNSET" ]
}

@test "claude: an explicit value passes through untouched when the gate is off" {
  printf '#!/bin/sh\necho "TITLE=${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_DISABLE_TERMINAL_TITLE=0 claude"
  [ "$status" -eq 0 ]
  [ "$output" = "TITLE=0" ]
  run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_DISABLE_TERMINAL_TITLE=yes claude"
  [ "$status" -eq 0 ]
  [ "$output" = "TITLE=yes" ]
}

@test "claude: claude.terminal-title false turns Claude's titles off" {
  printf '#!/bin/sh\necho "TITLE=${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  git config --file "$GIT_CONFIG_GLOBAL" claude.terminal-title false
  run zsh -c "source '$DOTFUNCTIONS'; claude"
  [ "$status" -eq 0 ]
  [ "$output" = "TITLE=1" ]
}

@test "claude: under the gate an empty, 0, false, no or off value gives one launch Claude's titles back" {
  # Claude Code reads the variable as a raw string, so any non-empty value
  # disables titles; under the gate the wrapper turns the off-spellings into
  # unset.
  printf '#!/bin/sh\necho "TITLE=${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  git config --file "$GIT_CONFIG_GLOBAL" claude.terminal-title false
  for v in '' 0 false No OFF; do
    run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_DISABLE_TERMINAL_TITLE='$v' claude"
    [ "$status" -eq 0 ]
    [ "$output" = "TITLE=UNSET" ]
  done
}

@test "claude: under the gate any other set value is kept" {
  printf '#!/bin/sh\necho "TITLE=${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  git config --file "$GIT_CONFIG_GLOBAL" claude.terminal-title false
  run zsh -c "source '$DOTFUNCTIONS'; CLAUDE_CODE_DISABLE_TERMINAL_TITLE=yes claude"
  [ "$status" -eq 0 ]
  [ "$output" = "TITLE=yes" ]
}

@test "claude: CLAUDE_PROFILE typo warns on stderr and falls back to the default profile" {
  # A typo'd account name must not become a relative CLAUDE_CONFIG_DIR — the
  # wrapper warns and launches the default profile instead, even in a repo
  # that would otherwise have mapped to a non-default one.
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE=presonal-account claude 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
  grep -q "CLAUDE_PROFILE='presonal-account' is neither a mapped account nor an absolute or ~ directory" \
    "$BATS_TEST_TMPDIR/stderr"
}

@test "claude: a trailing slash on a mapping of the default directory still unsets CLAUDE_CONFIG_DIR" {
  # "$HOME/.claude/" is not equal to "$HOME/.claude" as a string, and a set
  # CLAUDE_CONFIG_DIR, even to the default directory, reads as logged out.
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.work-account "$HOME/.claude/"
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude: CLAUDE_PROFILE spelled with a trailing slash is normalised" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE='$HOME/.claude/' claude"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE='$BATS_TEST_TMPDIR//custom-profile/../custom-profile/' claude"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/custom-profile" ]
}

@test "claude: a bare word is only ever a mapped name, even when a directory of that name exists" {
  # A relative CLAUDE_CONFIG_DIR would follow the cwd.
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  mkdir "$repo/docs"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE=docs claude 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
  grep -q "CLAUDE_PROFILE='docs' is neither a mapped account nor an absolute or ~ directory" \
    "$BATS_TEST_TMPDIR/stderr"
}

@test "pin: a bare existing directory name warns and falls back to the owner's account" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  mkdir "$repo/docs"
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-personal/some-repo.profile' docs
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
  grep -q "claude.octo-personal/some-repo.profile='docs' is neither a mapped account nor an absolute or ~ directory" \
    "$BATS_TEST_TMPDIR/stderr"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-as docs 2>&1"
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown profile 'docs'"* ]]
}

@test "typo alias: cladue routes through the same profile selection as claude" {
  # dot_aliases maps fat-fingered spellings to `claude`, which must expand to
  # the wrapper function, not a bare binary. `eval` forces alias expansion
  # after both files are sourced.
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$BATS_TEST_DIRNAME/../dot_aliases'; source '$DOTFUNCTIONS'; cd '$repo'; eval cladue"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

# --- dotfiles() sequencing -------------------------------------------------
#
# dotfiles() applies the public source, then every overlay config in
# ~/.config/chezmoi/*.toml (skipping chezmoi.toml itself) whose source clone
# exists. The stub chezmoi logs each invocation's argv to $CHEZMOI_LOG,
# answers `--config <cfg> source-path` from a companion `<cfg>.src` file
# (which never matches the *.toml glob), and fails the plain `apply` when
# $CHEZMOI_FAIL exists.

make_chezmoi_stub() {
  CHEZMOI_LOG="$BATS_TEST_TMPDIR/chezmoi.log"
  CHEZMOI_FAIL="$BATS_TEST_TMPDIR/chezmoi.fail"
  : > "$CHEZMOI_LOG"
  cat > "$BATS_TEST_TMPDIR/bin/chezmoi" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$BATS_TEST_TMPDIR/chezmoi.log"
case " $* " in
  *" source-path "*)
    cfg=
    while [ $# -gt 0 ]; do
      [ "$1" = --config ] && cfg=$2
      shift
    done
    cat "$cfg.src" 2>/dev/null
    exit 0
    ;;
esac
if [ "$*" = apply ] && [ -e "$BATS_TEST_TMPDIR/chezmoi.fail" ]; then
  exit 1
fi
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/chezmoi"
}

# Add an overlay config named $1 whose stubbed source-path answer is $2.
make_overlay_cfg() {
  mkdir -p "$HOME/.config/chezmoi"
  touch "$HOME/.config/chezmoi/$1"
  echo "$2" > "$HOME/.config/chezmoi/$1.src"
}

@test "dotfiles: touches ~/.finicky.ts after applying, only if it exists" {
  make_chezmoi_stub
  # Finicky caches its bundled config on this file's mtime; overlay fragments
  # it imports change without touching it, so dotfiles() bumps it.
  touch -t 200001010000 "$HOME/.finicky.ts"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  [ "$(date -r "$HOME/.finicky.ts" +%Y)" != 2000 ]
  # Absent, it must not be created.
  rm "$HOME/.finicky.ts"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.finicky.ts" ]
}

@test "dotfiles: works under Claude Code's zsh options (no bare glob qualifiers)" {
  make_chezmoi_stub
  # Under NO_BARE_GLOB_QUAL the overlay glob's `(N)` is literal text and
  # NOMATCH aborted the function after the public apply, so no overlay was
  # ever applied from such a shell. Same options as tests/tailnet.bats.
  opts="no_bare_glob_qual no_case_glob glob_star_short no_extended_glob nomatch"
  run zsh -c "setopt $opts; source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  [ "$(cat "$CHEZMOI_LOG")" = "apply" ]
  mkdir -p "$BATS_TEST_TMPDIR/src1"
  make_overlay_cfg one.toml "$BATS_TEST_TMPDIR/src1"
  : > "$CHEZMOI_LOG"
  run zsh -c "setopt $opts; source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  [ "$(cat "$CHEZMOI_LOG")" = $'apply\n--config '"$HOME"$'/.config/chezmoi/one.toml source-path\n--config '"$HOME"$'/.config/chezmoi/one.toml apply' ]
}

@test "dotfiles: no overlay configs means exactly one apply" {
  make_chezmoi_stub
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  run cat "$CHEZMOI_LOG"
  [ "$output" = "apply" ]
}

@test "dotfiles: applies each overlay after the public source, in order, with --config" {
  make_chezmoi_stub
  mkdir -p "$BATS_TEST_TMPDIR/src1" "$BATS_TEST_TMPDIR/src2"
  make_overlay_cfg fake1.toml "$BATS_TEST_TMPDIR/src1"
  make_overlay_cfg fake2.toml "$BATS_TEST_TMPDIR/src2"
  # The public config itself must never be re-applied as an overlay.
  touch "$HOME/.config/chezmoi/chezmoi.toml"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  run grep 'apply$' "$CHEZMOI_LOG"
  [ "$output" = "apply
--config $HOME/.config/chezmoi/fake1.toml apply
--config $HOME/.config/chezmoi/fake2.toml apply" ]
  ! grep -q 'chezmoi\.toml' "$CHEZMOI_LOG" || { echo "chezmoi.toml was applied"; false; }
}

@test "dotfiles: skips an overlay whose source clone is missing" {
  make_chezmoi_stub
  mkdir -p "$BATS_TEST_TMPDIR/src2"
  make_overlay_cfg fake1.toml "$BATS_TEST_TMPDIR/missing-src"
  make_overlay_cfg fake2.toml "$BATS_TEST_TMPDIR/src2"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  ! grep -q 'fake1\.toml apply' "$CHEZMOI_LOG" || { echo "fake1.toml was applied"; false; }
  run grep 'apply$' "$CHEZMOI_LOG"
  [ "$output" = "apply
--config $HOME/.config/chezmoi/fake2.toml apply" ]
}

@test "dotfiles: a failed public apply aborts before any overlay runs" {
  make_chezmoi_stub
  touch "$CHEZMOI_FAIL"
  mkdir -p "$BATS_TEST_TMPDIR/src1"
  make_overlay_cfg fake1.toml "$BATS_TEST_TMPDIR/src1"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -ne 0 ]
  run cat "$CHEZMOI_LOG"
  [ "$output" = "apply" ]
}

@test "dotfiles: a Claude settings file the app rewrote is applied with --force, naming the keys it overwrites" {
  make_chezmoi_stub
  # this stub answers `cat` with the source's rendering of the file
  cat > "$BATS_TEST_TMPDIR/bin/chezmoi" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$BATS_TEST_TMPDIR/chezmoi.log"
[ "$1" = cat ] && { cat "$BATS_TEST_TMPDIR/want.json"; exit 0; }
exit 0
STUB
  mkdir -p "$HOME/.claude-x"
  f="$HOME/.claude-x/settings.json"
  printf '{"model": "y"}\n' > "$BATS_TEST_TMPDIR/want.json"
  printf '{"extra": true, "model": "x"}\n' > "$f"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles: ~/.claude-x/settings.json: overwriting what Claude Code changed: extra model"* ]]
  grep -qx "apply --force $f" "$BATS_TEST_TMPDIR/chezmoi.log"
  # only the order differs: forced, and nothing is named
  printf '{"b": 1, "a": 2}\n' > "$BATS_TEST_TMPDIR/want.json"
  printf '{"a": 2, "b": 1}\n' > "$f"
  : > "$BATS_TEST_TMPDIR/chezmoi.log"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ] && [ -z "$output" ]
  grep -qx "apply --force $f" "$BATS_TEST_TMPDIR/chezmoi.log"
  # with options (a dry run, a target) nothing is forced
  : > "$BATS_TEST_TMPDIR/chezmoi.log"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles --dry-run"
  [ "$status" -eq 0 ]
  ! grep -q -- --force "$BATS_TEST_TMPDIR/chezmoi.log" || false
  # identical: left to the plain apply
  cp "$BATS_TEST_TMPDIR/want.json" "$f"
  : > "$BATS_TEST_TMPDIR/chezmoi.log"
  run zsh -c "source '$DOTFUNCTIONS'; dotfiles"
  [ "$status" -eq 0 ]
  ! grep -q -- --force "$BATS_TEST_TMPDIR/chezmoi.log" || false
}

# --- claude-as: explicit per-account launcher ------------------------------
#
# `claude-as <profile> [args...]` pins one invocation to a named profile,
# routing through the claude() wrapper. Fixture mappings only — no real
# account names (see CLAUDE.md).

@test "claude-as: mapped alias pins the profile and forwards args intact" {
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.octo-alias '~/.claude-octo'
  # Extend the stub to also prove the argv it received.
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-UNSET}"\necho "ARGS=$*"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude-as octo-alias -p 'hello world' --model foo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-octo"* ]]
  [[ "$output" == *"ARGS=-p hello world --model foo"* ]]
}

@test "claude-as: stdin passes through to claude untouched" {
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.octo-alias '~/.claude-octo'
  printf '#!/bin/sh\ncat\n' > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; echo round-trip-marker | claude-as octo-alias"
  [ "$status" -eq 0 ]
  [ "$output" = "round-trip-marker" ]
}

@test "claude-as: unknown profile errors, lists profiles, never launches claude" {
  # An explicit request must never silently fall back to another account.
  printf '#!/bin/sh\ntouch "$BATS_TEST_TMPDIR/claude-invoked"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  run zsh -c "source '$DOTFUNCTIONS'; claude-as no-such-profile 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-invoked" ]
  grep -q "unknown profile 'no-such-profile'" "$BATS_TEST_TMPDIR/stderr"
  grep -q '^work-account$' "$BATS_TEST_TMPDIR/stderr"
  grep -q '^personal-account$' "$BATS_TEST_TMPDIR/stderr"
}

@test "claude-as: no arguments prints usage and the profile list on stderr" {
  run zsh -c "source '$DOTFUNCTIONS'; claude-as 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  grep -q 'usage: claude-as <profile>' "$BATS_TEST_TMPDIR/stderr"
  grep -q '^work-account$' "$BATS_TEST_TMPDIR/stderr"
  grep -q '^personal-account$' "$BATS_TEST_TMPDIR/stderr"
}

@test "claude-as: a literal existing directory works as the profile" {
  mkdir -p "$BATS_TEST_TMPDIR/literal-profile"
  run zsh -c "source '$DOTFUNCTIONS'; claude-as '$BATS_TEST_TMPDIR/literal-profile'"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/literal-profile" ]
}

# --- Per-repo pin: claude.<owner>/<repo>.profile ----------------------------
#
# The owner's account is the default, not the only answer. A pin moves one
# repo to another login — the same shape and precedence as
# wrangler.<owner>/<repo>.profile — without touching the account mapping every
# other repo of that owner relies on.

@test "pin: a per-repo pin outranks the owner's account mapping" {
  repo=$(make_repo 'git@github.com:octo-work-org/moved-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' personal-account
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "pin: a sibling repo of the same owner is untouched by the pin" {
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' personal-account
  repo=$(make_repo 'git@github.com:octo-work-org/other-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "pin: the origin owner is matched case-insensitively, like the account pins" {
  repo=$(make_repo 'git@github.com:Octo-Work-Org/Moved-Repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' personal-account
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "pin: a literal directory works, as it does for CLAUDE_PROFILE" {
  mkdir -p "$BATS_TEST_TMPDIR/pinned-dir"
  repo=$(make_repo 'git@github.com:octo-work-org/moved-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' \
    "$BATS_TEST_TMPDIR/pinned-dir"
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/pinned-dir" ]
}

@test "pin: an unmapped name warns on stderr and falls back to the owner's account" {
  # Quietly resolving a typo would land the session in another account's
  # history, and history is partitioned per config dir — it would resume
  # nothing rather than fail.
  repo=$(make_repo 'git@github.com:octo-personal/typo-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-personal/typo-repo.profile' persnoal-account
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude 2>'$BATS_TEST_TMPDIR/stderr'"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
  grep -q "claude.octo-personal/typo-repo.profile='persnoal-account'" "$BATS_TEST_TMPDIR/stderr"
}

@test "pin: works for a repo whose owner has no credential pin at all" {
  repo=$(make_repo 'git@github.com:some-other-owner/adopted.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.some-other-owner/adopted.profile' personal-account
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "pin: CLAUDE_PROFILE still outranks it — the per-invocation override wins" {
  repo=$(make_repo 'git@github.com:octo-work-org/moved-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' personal-account
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE=work-account claude"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude-doctor: names the pin and that it outranks the mapping" {
  repo=$(make_repo 'git@github.com:octo-work-org/moved-repo.git')
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-work-org/moved-repo.profile' personal-account
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pin:     claude.octo-work-org/moved-repo.profile = personal-account (outranks the account mapping)"* ]]
  [[ "$output" == *"launch:  $HOME/.claude-personal"* ]]
}

@test "claude-doctor: an unpinned repo says the owner's account decides" {
  repo=$(make_repo 'git@github.com:octo-work-org/other-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pin:     <none — the owner's account decides>"* ]]
}

# --- browser: which profile's window a session's links open in ---------------
# Claude Code runs `$BROWSER <url>` for every link it opens (the OAuth login,
# session and artifact links) and `open` otherwise. The login URL is the same
# for every account, so the wrapper sets BROWSER to open-as with the alias
# pinned for the profile in `claude.<dir>.browser`; open-as tags the URL for
# the link router. The stub claude reports what it inherited.

browser_setup() {
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-UNSET} BROWSER=${BROWSER-UNSET} OPEN_AS_ALIAS=${OPEN_AS_ALIAS-UNSET}"\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  cp "$BATS_TEST_DIRNAME/../bin/executable_open-as" "$BATS_TEST_TMPDIR/bin/open-as"
  chmod +x "$BATS_TEST_TMPDIR/bin/open-as"
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.~/.claude-personal.browser' personal
  git config --file "$GIT_CONFIG_GLOBAL" browser.tag.personal k3v9qwq2x
  # Off-mac the pair is only set with a display and xdg-open; give CI both
  # so the routing tests mean the same thing on every runner.
  export DISPLAY=:0
  printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/xdg-open"
  chmod +x "$BATS_TEST_TMPDIR/bin/xdg-open"
}

@test "browser: a pinned profile launches with BROWSER=open-as and its alias" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=personal" ]
}

@test "browser: the pin may also be keyed by the expanded directory" {
  browser_setup
  git config --file "$GIT_CONFIG_GLOBAL" --unset 'claude.~/.claude-personal.browser'
  git config --file "$GIT_CONFIG_GLOBAL" "claude.$HOME/.claude-personal.browser" personal
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [[ "$output" == *"OPEN_AS_ALIAS=personal" ]]
}

@test "browser: an unpinned profile leaves BROWSER alone — unless it inherited open-as" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  claude_in "$repo"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
  # Somebody's own BROWSER choice is not ours to override.
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; BROWSER=firefox claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=firefox OPEN_AS_ALIAS=UNSET" ]
  # But a parent session's open-as tag must not leak into a profile with no
  # pin of its own — it would route this profile's login to the parent's window.
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; BROWSER=/elsewhere/open-as OPEN_AS_ALIAS=personal claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
  # The alias is ours even when the browser is not: a foreign BROWSER stays,
  # the stray alias goes (open-as's one-argument form would read it).
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; BROWSER=firefox OPEN_AS_ALIAS=personal claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=firefox OPEN_AS_ALIAS=UNSET" ]
}

@test "browser: the bare-claude path clears an inherited pair and touches nothing else" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-unknown/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_CONFIG_DIR=/kept BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=personal claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=/kept BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: <bare claude — no profile resolved, so no pin is consulted; links open in the system default browser>"* ]]
}

@test "browser: over ssh, or with no display off-mac, the pair is not set — Claude Code prints its URLs" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; SSH_CONNECTION='1.2.3.4 1 5.6.7.8 22' claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; SSH_CONNECTION='1.2.3.4 1 5.6.7.8 22' claude-doctor"
  [[ "$output" == *"browser: personal — pinned, but no window can appear here (ssh or no display); Claude Code prints its URLs instead"* ]]
  # Off-mac only: no display means no window. (On a mac `open` always has one.)
  if [[ "$(uname -s)" != Darwin ]]; then
    run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; unset DISPLAY WAYLAND_DISPLAY; claude"
    [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
  fi
}

@test "browser: an alias open-as would reject is refused out loud, never exported" {
  browser_setup
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.~/.claude-personal.browser' 'personal chrome'
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude: the browser pin for this session ('personal chrome') is not a valid open-as alias"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: INVALID pin (claude.octo-personal/some-repo.browser or claude.~/.claude-personal.browser"* ]]
}

@test "browser: iterm2 is refused as a profile pin — it cannot take the login" {
  browser_setup
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.~/.claude-personal.browser' iterm2
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude: the browser pin for this session is 'iterm2'"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: REFUSED pin 'iterm2'"* ]]
}

@test "browser: a per-repo pin outranks the profile's, and its siblings are untouched" {
  browser_setup
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.octo-personal/side-project.browser' side
  git config --file "$GIT_CONFIG_GLOBAL" browser.tag.side sd83hnq2x
  repo=$(make_repo 'git@github.com:octo-personal/Side-Project.git')
  claude_in "$repo"
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=side" ]
  # The same owner's other repos keep the profile's browser.
  repo=$(make_repo 'git@github.com:octo-personal/other.git')
  claude_in "$repo"
  [[ "$output" == *"OPEN_AS_ALIAS=personal" ]]
  # It holds even when CLAUDE_PROFILE picks a different login: the window
  # is the project's, whoever is at the keyboard.
  repo=$(make_repo 'git@github.com:octo-personal/side-project.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE=work-account claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=side" ]
  # And a repo whose profile has no browser pin at all can still have one.
  git config --file "$GIT_CONFIG_GLOBAL" --unset 'claude.~/.claude-personal.browser'
  claude_in "$repo"
  [[ "$output" == *"OPEN_AS_ALIAS=side" ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: side (BROWSER=$BATS_TEST_TMPDIR/bin/open-as, tagged browser.tag.side for the link router) — per-repo pin claude.octo-personal/side-project.browser, outranking the profile's"* ]]
}

@test "browser: a nested launch of another profile re-derives the pair" {
  browser_setup
  git config --file "$GIT_CONFIG_GLOBAL" 'claude.~/.claude.browser' work
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=personal claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET BROWSER=$BATS_TEST_TMPDIR/bin/open-as OPEN_AS_ALIAS=work" ]
}

# A PATH with no open-as anywhere — the developer's real ~/bin is on the
# outer PATH, so removing the stub alone proves nothing.
NO_OPENAS_PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin"

@test "browser: a pin with open-as missing from PATH launches untagged" {
  browser_setup
  rm "$BATS_TEST_TMPDIR/bin/open-as"
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "PATH='$NO_OPENAS_PATH'; source '$DOTFUNCTIONS'; cd '$repo'; claude"
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal BROWSER=UNSET OPEN_AS_ALIAS=UNSET" ]
}

@test "browser: claude's exit status passes through the launch subshell" {
  browser_setup
  printf '#!/bin/sh\nexit 7\n' > "$BATS_TEST_TMPDIR/bin/claude"
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 7 ]
}

@test "claude-doctor: browser line names the alias, the opener and the router tag" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"defined: ok"* ]]
  [[ "$output" == *"browser: personal (BROWSER=$BATS_TEST_TMPDIR/bin/open-as, tagged browser.tag.personal for the link router)"* ]]
  # Pinned, but the router has no token for that alias.
  git config --file "$GIT_CONFIG_GLOBAL" --unset browser.tag.personal
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: personal — pinned, but no browser.tag.personal token"* ]]
  # Pinned, but open-as is not deployed.
  rm "$BATS_TEST_TMPDIR/bin/open-as"
  run zsh -c "PATH='$NO_OPENAS_PATH'; source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"browser: personal — but open-as is NOT on PATH"* ]]
}

@test "claude-doctor: browser line says when no pin exists for the profile, and what BROWSER already says" {
  browser_setup
  repo=$(make_repo 'git@github.com:octo-work-org/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"env:     CLAUDE_PROFILE=<unset> CLAUDE_CONFIG_DIR=<unset> BROWSER=<unset> OPEN_AS_ALIAS=<unset>"* ]]
  [[ "$output" == *"browser: <no claude.~/.claude.browser pin — links open in the system default browser>"* ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; BROWSER=firefox claude-doctor"
  [[ "$output" == *"browser: <no claude.~/.claude.browser pin — links open in BROWSER=firefox>"* ]]
}

# --- a second session in the same directory ---------------------------------
#
# claude() asks before launching where a session is already live. The registry
# it reads is `<profile dir>/sessions/<pid>.json`; these fixtures write that
# file with a pid that is certainly alive (this bats process) or certainly not
# (a reaped child).

# make_session <profile dir> <pid> <cwd> [name]
make_session() {
  mkdir -p "$1/sessions"
  printf '{"pid":%s,"sessionId":"fixture","cwd":"%s","kind":"interactive","name":"%s","status":"idle"}\n' \
    "$2" "$3" "${4:-fixture-session}" > "$1/sessions/$2.json"
}

# Run `claude "$@"` in $PTY_DIR on a pseudo-terminal — the question is only
# asked of a launch somebody is sitting at — and answer it with $PTY_ANSWER,
# typed ahead so a launch that asks nothing simply leaves it unread.
# $PTY_PREFIX, when set, is the variable assignments typed before `claude`. A
# hand-rolled fork-and-read rather than the obvious tools: zsh's zpty returns
# short reads on macOS, and pty.spawn before Python 3.10 never returns there
# once the child exits.
pty_claude() {
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  printf "source '%s'; cd '%s'; %sclaude %s; print rc=\$?\n" "$DOTFUNCTIONS" "$PTY_DIR" "${PTY_PREFIX:+$PTY_PREFIX }" "$*" \
    > "$BATS_TEST_TMPDIR/pty-inner.zsh"
  run python3 -c '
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
' "$BATS_TEST_TMPDIR/pty-inner.zsh" "$PTY_ANSWER"
}

@test "sessions: lists a live session in this directory, in any mapped profile" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  true & dead=$!
  wait "$dead"
  make_session "$HOME/.claude-personal" "$$" "$repo" in-this-dir
  make_session "$HOME/.claude-personal" "$dead" "$repo" exited
  make_session "$HOME/.claude" "$PPID" "$BATS_TEST_TMPDIR" elsewhere
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude_sessions_here"
  [ "$status" -eq 0 ]
  [ "$output" = "$$	$HOME/.claude-personal	in-this-dir	idle" ]
  # The other profile's session is found from its own directory too.
  run zsh -c "source '$DOTFUNCTIONS'; cd '$BATS_TEST_TMPDIR'; claude_sessions_here"
  [ "$output" = "$PPID	$HOME/.claude	elsewhere	idle" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"running: 1 in this directory (pid $$) — claude asks before starting another"* ]]
}

@test "sessions: nothing live here prints nothing, and the doctor says so" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude_sessions_here"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"running: <no session in this directory>"* ]]
}

@test "sessions: found with no profile mapped at all, and in a literal CLAUDE_PROFILE directory" {
  # A public-only clone has no claude.profile.* mapping: the default
  # directory is still looked in, and so is a directory only this launch names.
  git config --file "$GIT_CONFIG_GLOBAL" --unset claude.profile.work-account
  git config --file "$GIT_CONFIG_GLOBAL" --unset claude.profile.personal-account
  repo=$(make_repo 'git@github.com:someone-else/some-repo.git')
  make_session "$HOME/.claude" "$$" "$repo" default-dir
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude_sessions_here"
  [ "$output" = "$$	$HOME/.claude	default-dir	idle" ]
  rm -r "$HOME/.claude/sessions"
  make_session "$BATS_TEST_TMPDIR/custom-profile" "$$" "$repo" literal-dir
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude_sessions_here"
  [ -z "$output" ]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; CLAUDE_PROFILE='$BATS_TEST_TMPDIR/custom-profile' claude-doctor"
  [[ "$output" == *"running: 1 in this directory (pid $$) — claude asks before starting another"* ]]
  export CLAUDE_PROFILE="$BATS_TEST_TMPDIR/custom-profile"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"literal-dir  pid $$  idle  (custom-profile)"* ]]
  [[ "$output" == *"rc=1"* ]]
}

@test "claude: a launch with no terminal is never asked, session or not" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "claude: warns about a live session here, and declining launches nothing" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo" in-this-dir
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"claude: already running in $repo:"* ]]
  [[ "$output" == *"in-this-dir  pid $$  idle  (.claude-personal)"* ]]
  [[ "$output" == *"rc=1"* ]]
  [[ "$output" != *"CLAUDE_CONFIG_DIR="* ]]
}

@test "claude: answering y gets past the warning and launches" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  PTY_DIR=$repo PTY_ANSWER=y pty_claude
  [[ "$output" == *"claude: already running in $repo:"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal"* ]]
  [[ "$output" == *"rc=0"* ]]
}

@test "claude: CLAUDE_SECOND_SESSION=yes answers the question for one launch, and the session does not inherit it" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR again=${CLAUDE_SECOND_SESSION-unset}"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  export CLAUDE_SECOND_SESSION=yes
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"already running"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal again=unset"* ]]
  export CLAUDE_SECOND_SESSION=no
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"already running"* ]]
  [[ "$output" == *"rc=1"* ]]
  [[ "$output" != *"CLAUDE_CONFIG_DIR="* ]]
}

@test "claude: the one-command form claude-tab restore types is not asked, and the next launch in that shell is" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  printf '#!/bin/sh\necho "launched $* again=${CLAUDE_SECOND_SESSION-unset}"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  # the prefix is on the first launch only, which leaves the typed-ahead answers
  # unread; two of them, so a first launch that did ask fails here and does not hang
  PTY_PREFIX="CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal'" PTY_DIR=$repo PTY_ANSWER=nn \
    pty_claude '--resume sid-1; print first=$?; claude'
  [[ "$output" == *"launched --resume sid-1 again=unset"*"first=0"*"claude: already running in $repo:"*"rc=1"* ]]
  [ "$(printf '%s\n' "$output" | grep -c 'launched ')" -eq 1 ]
}

@test "claude: claude.second-session-check false turns the question off, and the doctor says so" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  git config --file "$GIT_CONFIG_GLOBAL" claude.second-session-check false
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"already running"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal"* ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"running: 1 in this directory (pid $$) — claude.second-session-check is false, so claude does not ask"* ]]
}

@test "claude: a subcommand, print mode or a version flag is not a second session" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo"
  for args in 'mcp list' '-p hello' '--version' '--model sonnet --print hello'; do
    PTY_DIR=$repo PTY_ANSWER=n pty_claude $args
    [[ "$output" != *"already running"* ]]
    [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal"* ]]
  done
  # No session here: an ordinary launch is not asked either.
  rm -r "$HOME/.claude-personal/sessions"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"already running"* ]]
  [[ "$output" == *"rc=0"* ]]
}

# The launch line about a missing API cookie needs an attended launch, an
# iTerm2 session and an it2; the sandbox cookie from setup makes it fresh. The
# stub it2 logs every call; `auth cookie` fails while it2.deny exists.
cookie_line_setup() {
  mkdir -p "$HOME/.config/iterm2"
  cat > "$HOME/.config/iterm2/it2" <<'EOF2'
#!/bin/sh
echo "$*" >> "$BATS_TEST_TMPDIR/it2.calls"
if [ "$1 $2" = "auth cookie" ]; then
  [ -e "$BATS_TEST_TMPDIR/it2.deny" ] && exit 1
  echo "ITERM2_COOKIE=abc ITERM2_KEY=def"
fi
exit 0
EOF2
  chmod +x "$HOME/.config/iterm2/it2"
  export ITERM_SESSION_ID=w0t0p0:FIXTURE
  # A launch that lasts a moment, as a real one does: the pty hangs up the
  # background mint with the shell when a stub claude returns at once.
  printf '#!/bin/sh\necho "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-UNSET}"\nsleep 1\n' \
    > "$BATS_TEST_TMPDIR/bin/claude"
  IT2_CALLS="$BATS_TEST_TMPDIR/it2.calls"
  COOKIE="$HOME/.local/state/iterm2/api-cookie"
  RECORD="$COOKIE.failed"
}

# iTerm2 allows all apps to connect: it keeps this file.
cookie_allow_all() {
  mkdir -p "$HOME/Library/Application Support/iTerm2"
  : > "$HOME/Library/Application Support/iTerm2/disable-automation-auth"
}

# Poll (ten per second, five seconds, times TESTS_WAIT_SCALE) until the command succeeds.
cookie_wait() {
  local i
  for i in $(seq $((50 * ${TESTS_WAIT_SCALE:-1}))); do "$@" && return 0; sleep 0.1; done
  return 1
}

cookie_has_abc_def() { [ "$(cat "$COOKIE" 2>/dev/null)" = "abc def" ]; }
cookie_records_are() { [ "$(cat "$RECORD" 2>/dev/null | grep -c '')" -eq "$1" ]; }
cookie_record_gone() { [ ! -e "$RECORD" ]; }

@test "claude: an attended launch with no API cookie and no allow-all file says so once, with the state" {
  cookie_line_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  rm "$COOKIE"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"claude: no iTerm2 API cookie for this iTerm2 run (absent), so every hook event starts osascript (iTerm2 issue 13189): run iterm2-cookie"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR="* ]]
  [[ "$output" == *"rc=0"* ]]
  [ "$(printf '%s' "$output" | grep -c 'no iTerm2 API cookie')" -eq 1 ]
  # A set-aside cookie is named as rejected.
  : > "$COOKIE.rejected"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"for this iTerm2 run (rejected)"* ]]
  # Nothing was asked of iTerm2 and nothing recorded.
  [ ! -e "$IT2_CALLS" ] || [ "$(grep -c 'auth cookie' "$IT2_CALLS")" -eq 0 ]
  [ ! -e "$RECORD" ]
}

@test "claude: with the allow-all file, an attended launch mints the cookie in the background and says nothing" {
  cookie_line_setup
  cookie_allow_all
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  rm "$COOKIE"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  [[ "$output" == *"rc=0"* ]]
  cookie_wait cookie_has_abc_def
  [ "$(grep -c -- 'auth cookie --single-use' "$IT2_CALLS")" -eq 1 ]
  # Fresh now: a second launch forks nothing.
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  [ "$(grep -c 'auth cookie' "$IT2_CALLS")" -eq 1 ]
}

@test "claude: with the allow-all file, a failed mint is silent once, then reported until it heals" {
  cookie_line_setup
  cookie_allow_all
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  rm "$COOKIE"
  : > "$BATS_TEST_TMPDIR/it2.deny"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  cookie_wait cookie_records_are 1
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"claude: no iTerm2 API cookie for this iTerm2 run (absent) and minting one failed (iTerm2 handed out no cookie"* ]]
  [[ "$output" == *"so every hook event starts osascript (iTerm2 issue 13189): run iterm2-cookie"* ]]
  [ "$(printf '%s' "$output" | grep -c 'no iTerm2 API cookie')" -eq 1 ]
  cookie_wait cookie_records_are 2
  rm "$BATS_TEST_TMPDIR/it2.deny"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  cookie_wait cookie_has_abc_def
  cookie_wait cookie_record_gone
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
}

@test "claude: a fresh cookie, print mode, no it2, no iTerm2 session or the switch say nothing and mint nothing" {
  cookie_line_setup
  cookie_allow_all
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  rm "$COOKIE"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude -p hello
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  (unset ITERM_SESSION_ID; PTY_DIR=$repo PTY_ANSWER=n pty_claude; [[ "$output" != *"no iTerm2 API cookie"* ]])
  git config --file "$GIT_CONFIG_GLOBAL" claude.iterm2-check false
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  [[ "$output" == *"rc=0"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" --unset claude.iterm2-check
  rm "$HOME/.config/iterm2/it2"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"no iTerm2 API cookie"* ]]
  # Give the mint a moment it would need, then check nothing happened.
  sleep 1
  [ ! -e "$IT2_CALLS" ] || [ "$(grep -c 'auth cookie' "$IT2_CALLS")" -eq 0 ]
  [ ! -e "$COOKIE" ]
  [ ! -e "$RECORD" ]
}

# The launch line about an iTerm2 that has moved past the skill's stamp needs
# an attended launch and a bundle whose Info.plist names another version.
drift_app() {
  export ITERM2_APP="$BATS_TEST_TMPDIR/iTerm.app"
  mkdir -p "$ITERM2_APP/Contents"
  printf '<plist><dict>\n\t<key>CFBundleShortVersionString</key>\n\t<string>99.0.0</string>\n</dict></plist>\n' \
    > "$ITERM2_APP/Contents/Info.plist"
}

@test "claude: an attended launch past the skill's iTerm2 says so once; print mode and the switch do not" {
  drift_app
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"claude: iTerm2 99.0.0 is newer than the skill's notes ("*"): run iterm2-doctor"* ]]
  [[ "$output" == *"rc=0"* ]]
  [ "$(printf '%s' "$output" | grep -c "than the skill's notes")" -eq 1 ]
  PTY_DIR=$repo PTY_ANSWER=n pty_claude -p hello
  [[ "$output" != *"than the skill's notes"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" claude.iterm2-check false
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" != *"than the skill's notes"* ]]
  [[ "$output" == *"rc=0"* ]]
}

@test "claude-doctor: the iterm2 line says match, drift, and a silenced check" {
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"iterm2:  matches the skill's notes"* ]]
  drift_app
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"iterm2:  iTerm2 99.0.0 is newer than the skill's notes ("*"): run iterm2-doctor"* ]]
  [[ "$output" != *"claude does not warn"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" claude.iterm2-check false
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"run iterm2-doctor (claude.iterm2-check is false, so claude does not warn)"* ]]
}

# The wrapper chooses the iTerm2 Workgroup a tab enters by setting the session
# variable user.claudePeerEnter (an OSC 1337 SetUserVar) to <key>:<nonce> once a
# launch is going ahead. It needs a stub `claude-peer here`, the state file that
# `claude-peer default peers` writes, and ITERM_SESSION_ID. hermes_profile reads
# the repo's own `hermes.profile`, so a pin routes a fixture repo.

peer_setup() {
  mkdir -p "$HOME/bin" "$HOME/.local/state/claude-peer"
  printf '#!/bin/sh\n[ "$1" = here ] && echo base\n' > "$HOME/bin/claude-peer"
  chmod +x "$HOME/bin/claude-peer"
  printf 'peers\n' > "$HOME/.local/state/claude-peer/enter"
  export XDG_STATE_HOME="$HOME/.local/state" ITERM_SESSION_ID=w0t0p0:FIXTURE
  unset CLAUDE_PEER_WORKTREE
}

# the key claude() sent, decoded from the escape in $output (empty: none sent)
key_sent() {
  printf '%s' "$output" | tr -d '\r' | sed -n 's/.*SetUserVar=claudePeerEnter=\([A-Za-z0-9+/=]*\).*/\1/p' | base64 -d
}

@test "workgroup key: an unrouted repo sends base, a repo a Hermes profile routes sends base/hermes, with a nonce" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"CLAUDE_CONFIG_DIR="* ]]
  [[ "$(key_sent)" == base:* ]]
  first=$(key_sent)
  git -C "$repo" config hermes.profile fixture-agent
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$(key_sent)" == base/hermes:* ]]
  [ "$(key_sent)" != "$first" ]
}

# agy_routed is stood in for, so each combination is one definition away.
@test "workgroup key: every routed pane is appended in order, only when the keys file lists that key" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  keys="$XDG_STATE_HOME/claude-peer/keys"
  printf '%s\n' base base/hermes base/agy base/codex base/hermes/agy base/hermes/codex \
    base/agy/codex base/hermes/agy/codex >"$keys"
  mkdir -p "$HOME/codex-fixture"
  key_of_repo() {
    run zsh -c "source '$DOTFUNCTIONS'; $1 cd '$repo'; claude_peer_key"
  }
  for h in '' /hermes; do
    for a in '' /agy; do
      for c in '' /codex; do
        git -C "$repo" config --unset hermes.profile || true
        git -C "$repo" config --unset codex.home || true
        [ -z "$h" ] || git -C "$repo" config hermes.profile fixture-agent
        [ -z "$c" ] || git -C "$repo" config codex.home '~/codex-fixture'
        rc=1
        [ -z "$a" ] || rc=0
        key_of_repo "agy_routed() { return $rc; };"
        [ "$output" = "base$h$a$c" ]
      done
    done
  done
  # a home that is not there adds nothing
  git -C "$repo" config codex.home "$HOME/nowhere"
  key_of_repo ''
  [ "$output" = base/hermes ]
  # the wider key missing from the file, or no file: today's key
  git -C "$repo" config codex.home "$HOME/codex-fixture"
  printf '%s\n' base base/hermes base/codex >"$keys"
  key_of_repo ''
  [ "$output" = base/hermes ]
  printf 'base/hermes/codex\n' >"$keys"
  key_of_repo ''
  [ "$output" = base/hermes/codex ]
  rm "$keys"
  key_of_repo ''
  [ "$output" = base/hermes ]
}

@test "workgroup key: sent after the second-session question is answered y, never when it is answered n" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  make_session "$HOME/.claude-personal" "$$" "$repo" in-this-dir
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"Start another here anyway?"* ]]
  [[ "$output" == *"rc=1"* ]]
  [[ "$output" != *"SetUserVar"* ]]
  PTY_DIR=$repo PTY_ANSWER=y pty_claude
  [[ "$output" == *"Start another here anyway?"*$'\033]1337;SetUserVar=claudePeerEnter='*"CLAUDE_CONFIG_DIR="* ]]
  [[ "$(key_sent)" == base:* ]]
}

@test "workgroup key: a launch that sends the key records the entry once, with the epoch and the real cwd" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$(key_sent)" == base:* ]]
  recs=("$HOME"/.local/state/claude-peer/entered/*)
  [ "${#recs[@]}" -eq 1 ]
  [ "$(wc -l <"${recs[0]}")" -eq 1 ]
  IFS=$'\t' read -r epoch dir <"${recs[0]}"
  [ "$dir" = "$(cd "$repo" && pwd -P)" ]
  [ "$(( $(date +%s) - epoch ))" -le 30 ]
  [[ "${recs[0]##*/}" == "$epoch".* ]]
}

@test "workgroup key: a launch that sends the key deletes entry records over a day old and keeps newer ones" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  d=$HOME/.local/state/claude-peer/entered
  mkdir -p "$d"
  touch -t "$(date -v-2d +%Y%m%d%H%M 2>/dev/null || date -d '2 days ago' +%Y%m%d%H%M)" "$d/1.1"
  touch "$d/2.2"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$(key_sent)" == base:* ]]
  [ ! -e "$d/1.1" ]
  [ -e "$d/2.2" ]
  [ "$(ls "$d" | wc -l)" -eq 2 ]
}

@test "workgroup key: a launch that sends no key records nothing" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  for args in 'mcp list' '-p hello'; do
    PTY_DIR=$repo PTY_ANSWER=n pty_claude $args
  done
  (unset ITERM_SESSION_ID; PTY_DIR=$repo PTY_ANSWER=n pty_claude)
  rm "$HOME/.local/state/claude-peer/enter"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [ ! -e "$HOME/.local/state/claude-peer/entered" ]
}

@test "workgroup key: nothing is sent without a terminal, under -p or a subcommand, outside iTerm2, inside a peer, or without the state file" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
  for args in 'mcp list' '-p hello' '--version'; do
    PTY_DIR=$repo PTY_ANSWER=n pty_claude $args
    [[ "$output" == *"CLAUDE_CONFIG_DIR="* ]]
    [[ "$output" != *"SetUserVar"* ]]
  done
  (unset ITERM_SESSION_ID; PTY_DIR=$repo PTY_ANSWER=n pty_claude; [[ "$output" != *"SetUserVar"* ]])
  (CLAUDE_PEER_WORKTREE=$repo PTY_DIR=$repo PTY_ANSWER=n pty_claude; [[ "$output" != *"SetUserVar"* ]])
  rm "$HOME/.local/state/claude-peer/enter"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"CLAUDE_CONFIG_DIR="* ]]
  [[ "$output" != *"SetUserVar"* ]]
}

@test "claude-doctor: the workgroup line prints the key, or why there is none" {
  peer_setup
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"workgroup: base (sent by an attended launch, as user.claudePeerEnter)"* ]]
  git -C "$repo" config hermes.profile fixture-agent
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"workgroup: base/hermes (sent"* ]]
  rm "$HOME/.local/state/claude-peer/enter"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude-doctor"
  [[ "$output" == *"workgroup: not set (~/.local/state/claude-peer/enter is missing"* ]]
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; unset ITERM_SESSION_ID; claude-doctor"
  [[ "$output" == *"workgroup: not set (not in an iTerm2 tab"* ]]
}

# The default directory's CLAUDE.md and rules/ load in every profile started
# under $HOME (Claude Code walks up from the cwd). claude_memory_leaks lists
# what a profile's settings.json does not exclude. The cwd must be under the
# sandbox $HOME for any of it to apply, unlike the repos above.

leaks_in() {
  run zsh -c "source '$DOTFUNCTIONS'; cd '${2:-$HOME}'; claude_memory_leaks '$1'"
}

home_repo() {
  local repo="$HOME/repo"
  rm -rf "$repo"
  git init -q "$repo"
  git -C "$repo" remote add origin "$1"
  echo "$repo"
}

@test "memory leaks: the default CLAUDE.md is listed for a profile with no settings" {
  mkdir -p "$HOME/.claude" "$HOME/.claude-personal"
  : > "$HOME/.claude/CLAUDE.md"
  leaks_in "$HOME/.claude-personal"
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.claude/CLAUDE.md" ]
}

@test "memory leaks: a quoted path in settings.json excludes it" {
  mkdir -p "$HOME/.claude" "$HOME/.claude-personal"
  : > "$HOME/.claude/CLAUDE.md"
  printf '{"claudeMdExcludes":["%s"]}\n' "$HOME/.claude/CLAUDE.md" > "$HOME/.claude-personal/settings.json"
  leaks_in "$HOME/.claude-personal/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "memory leaks: the path inside a deny rule string does not exclude it" {
  mkdir -p "$HOME/.claude" "$HOME/.claude-personal"
  : > "$HOME/.claude/CLAUDE.md"
  printf '{"permissions":{"deny":["Read(%s)"]}}\n' "$HOME/.claude/CLAUDE.md" > "$HOME/.claude-personal/settings.json"
  leaks_in "$HOME/.claude-personal"
  [ "$output" = "$HOME/.claude/CLAUDE.md" ]
}

@test "memory leaks: rules/** is listed while any *.md is under rules, until excluded" {
  mkdir -p "$HOME/.claude/rules/x" "$HOME/.claude-personal"
  : > "$HOME/.claude/rules/x/y.md"
  leaks_in "$HOME/.claude-personal"
  [ "$output" = "$HOME/.claude/rules/**" ]
  printf '{"claudeMdExcludes":["%s"]}\n' "$HOME/.claude/rules/**" > "$HOME/.claude-personal/settings.json"
  leaks_in "$HOME/.claude-personal"
  [ -z "$output" ]
}

@test "memory leaks: nothing for the default profile, an empty dir, or a cwd outside HOME" {
  mkdir -p "$HOME/.claude" "$HOME/.claude-personal" "$BATS_TEST_TMPDIR/elsewhere"
  : > "$HOME/.claude/CLAUDE.md"
  leaks_in "$HOME/.claude"
  [ -z "$output" ]
  leaks_in ''
  [ -z "$output" ]
  leaks_in "$HOME/.claude-personal" "$BATS_TEST_TMPDIR/elsewhere"
  [ -z "$output" ]
  leaks_in "$HOME/.claude-personal" /
  [ -z "$output" ]
}

@test "claude: a leaking profile warns on stderr and still launches" {
  mkdir -p "$HOME/.claude"
  : > "$HOME/.claude/CLAUDE.md"
  repo=$(home_repo 'git@github.com:octo-personal/some-repo.git')
  claude_in "$repo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"claude: ~/.claude/CLAUDE.md loads here as project memory: it belongs to the default profile, and ~/.claude-personal/settings.json does not list it in claudeMdExcludes"* ]]
  [[ "$output" == *"CLAUDE_CONFIG_DIR=$HOME/.claude-personal"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" claude.memory-check false
  claude_in "$repo"
  [ "$output" = "CLAUDE_CONFIG_DIR=$HOME/.claude-personal" ]
}

@test "claude: the memory warning loop does not leak its variable into the caller" {
  mkdir -p "$HOME/.claude"
  : > "$HOME/.claude/CLAUDE.md"
  repo=$(home_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; claude 2>/dev/null; print -r -- \"line=\${line-UNSET}\""
  [[ "$output" == *"line=UNSET" ]]
}

@test "claude: the default profile never warns about memory" {
  mkdir -p "$HOME/.claude"
  : > "$HOME/.claude/CLAUDE.md"
  repo=$(home_repo 'git@github.com:octo-work-org/some-repo.git')
  claude_in "$repo"
  [ "$output" = "CLAUDE_CONFIG_DIR=UNSET" ]
}

@test "claude-doctor: memory line covers default, outside HOME, clean and LEAK" {
  mkdir -p "$HOME/.claude" "$HOME/.claude-personal"
  : > "$HOME/.claude/CLAUDE.md"
  doctor_in() { run zsh -c "source '$DOTFUNCTIONS'; cd '$1'; claude-doctor"; }
  repo=$(home_repo 'git@github.com:octo-work-org/some-repo.git')
  doctor_in "$repo"
  [[ "$output" == *"memory:  $HOME/.claude is the default directory; its CLAUDE.md is this profile's own"* ]]
  repo=$(home_repo 'git@github.com:octo-personal/some-repo.git')
  doctor_in "$repo"
  [[ "$output" == *"memory:  LEAK: $HOME/.claude/CLAUDE.md loads here as project memory; list them in claudeMdExcludes in $HOME/.claude-personal/settings.json (its overlay)"* ]]
  [[ "$output" != *"claude.memory-check is false"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" claude.memory-check false
  doctor_in "$repo"
  [[ "$output" == *"(its overlay) (claude.memory-check is false, so claude does not warn)"* ]]
  printf '{"claudeMdExcludes":["%s"]}\n' "$HOME/.claude/CLAUDE.md" > "$HOME/.claude-personal/settings.json"
  doctor_in "$repo"
  [[ "$output" == *"memory:  clean: nothing of the default directory's loads here"* ]]
  other="$BATS_TEST_TMPDIR/repo"
  rm -rf "$other"; git init -q "$other"; git -C "$other" remote add origin 'git@github.com:octo-personal/some-repo.git'
  doctor_in "$other"
  [[ "$output" == *"memory:  n/a: $other is not under the home directory"* ]]
}

@test "the wrappers and resolvers do not abort under nounset when optional variables are unset" {
  # A shell that sourced .functions with `setopt nounset` (a script, another
  # tool's zsh) must not die on CLAUDE_PROFILE, GH_TOKEN and the rest.
  for tool in gh wrangler; do
    printf '#!/bin/sh\necho "STUB %s $*"\n' "$tool" > "$BATS_TEST_TMPDIR/bin/$tool"
    chmod +x "$BATS_TEST_TMPDIR/bin/$tool"
  done
  repo=$(home_repo 'git@github.com:octo-personal/some-repo.git')
  run zsh -c "source '$DOTFUNCTIONS'; setopt nounset
    unset CLAUDE_PROFILE GH_TOKEN CLOUDFLARE_API_TOKEN WRANGLER_PROFILE SSH_CONNECTION
    cd '$repo'
    claude_profile_dir; claude; claude-as personal-account; gh --version; wrangler --version" 2>&1
  [[ "$output" != *"parameter not set"* ]] || { echo "a wrapper aborted under nounset: $output"; false; }
  [[ "$output" == *"STUB gh --version"* && "$output" == *"STUB wrangler --version"* ]] || { echo "not every call ran: $output"; false; }
}

# Lead's stable name: an attended launch that sent the workgroup key gets
# `-n <claude-peer name lead>` unless a name was given or a live session here
# already has it.
lead_setup() {
  peer_setup
  printf '#!/bin/sh\ncase $1 in here) echo base;; name) [ "$2" = lead ] && echo repo-lead;; esac\n' > "$HOME/bin/claude-peer"
  printf '#!/bin/sh\necho "args=$*"\n' > "$BATS_TEST_TMPDIR/bin/claude"
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
}
args_sent() { printf '%s' "$output" | tr -d '\r' | sed -n 's/^.*args=/args=/p'; }

@test "lead name: an attended launch in a workgroup tab is named repo-lead; --resume keeps it first" {
  lead_setup
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [ "$(args_sent)" = "args=-n repo-lead" ]
  PTY_DIR=$repo PTY_ANSWER=n pty_claude --resume abc
  [ "$(args_sent)" = "args=-n repo-lead --resume abc" ]
}

@test "lead name: a name given is left alone; a live session here already named so gets none" {
  lead_setup
  PTY_DIR=$repo PTY_ANSWER=n pty_claude -n mine
  [ "$(args_sent)" = "args=-n mine" ]
  PTY_DIR=$repo PTY_ANSWER=n pty_claude --name=mine
  [ "$(args_sent)" = "args=--name=mine" ]
  make_session "$HOME/.claude-personal" "$$" "$repo" repo-lead
  PTY_DIR=$repo PTY_ANSWER=y pty_claude
  [ "$(args_sent)" = "args=" ]
}

@test "lead name: none under -p, inside a peer, or without the enter file" {
  lead_setup
  PTY_DIR=$repo PTY_ANSWER=n pty_claude -p hi
  [ "$(args_sent)" = "args=-p hi" ]
  (CLAUDE_PEER_WORKTREE=$repo PTY_DIR=$repo PTY_ANSWER=n pty_claude; [ "$(args_sent)" = "args=" ])
  rm "$HOME/.local/state/claude-peer/enter"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [ "$(args_sent)" = "args=" ]
}


# The Needs You panel: claude_tab_panel_ensure starts `claude-tab panel ensure`
# only where `panel install` left its marker, in an iTerm2 session, and only
# when nothing listens on the marker's port or a reload is owed. `claude()`
# calls it on an attended launch. The stub claude-tab logs its arguments.
teardown() {
  [ ! -e "$BATS_TEST_TMPDIR/holder.pid" ] || kill "$(cat "$BATS_TEST_TMPDIR/holder.pid")" 2>/dev/null || true
}

panel_setup() {
  cookie_line_setup
  mkdir -p "$HOME/bin" "$HOME/.local/state/claude-tab"
  export XDG_STATE_HOME="$HOME/.local/state"
  printf '#!/bin/sh\necho "$*" >> "%s/panel.calls"\n' "$BATS_TEST_TMPDIR" > "$HOME/bin/claude-tab"
  chmod +x "$HOME/bin/claude-tab"
  PANEL_CALLS="$BATS_TEST_TMPDIR/panel.calls"
  PANEL_DIR="$HOME/.local/state/claude-tab"
  repo=$(make_repo 'git@github.com:octo-personal/some-repo.git')
}
panel_called() { [ "$(cat "$PANEL_CALLS" 2>/dev/null)" = "panel ensure" ]; }

# panel_port closed|listening|full: print a loopback port that this test holds
# for its whole run (killed in teardown); tests/helpers/port-holder.py says what
# each kind is. A full port that this kernel will not produce skips the test.
panel_port() {
  local out="$BATS_TEST_TMPDIR/holder.port" i
  rm -f "$out"
  "$REAL_PYTHON3" "$BATS_TEST_DIRNAME/helpers/port-holder.py" "$1" "$out" >/dev/null 2>&1 </dev/null &
  echo $! > "$BATS_TEST_TMPDIR/holder.pid"
  for i in $(seq 150); do [ -s "$out" ] && break; sleep 0.1; done
  [ "$(cat "$out")" != 0 ] || skip "no port with a full backlog on this kernel"
  cat "$out"
}

# Run the function the way an interactive shell would meet it.
panel_ensure_run() {
  zsh -c 'source "$1"; claude_tab_panel_ensure' _ "$DOTFUNCTIONS"
}

panel_tcp_or_skip() {
  zsh -c 'zmodload zsh/net/tcp' 2>/dev/null || skip "zsh/net/tcp is not available"
}

@test "claude: an attended launch with the panel marker runs panel ensure" {
  panel_setup
  panel_port closed > "$PANEL_DIR/panel.installed"
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  [[ "$output" == *"rc=0"* ]]
  cookie_wait panel_called
}

@test "claude: no marker, no iTerm2 session, or print mode runs no panel ensure" {
  panel_setup
  PTY_DIR=$repo PTY_ANSWER=n pty_claude
  panel_port closed > "$PANEL_DIR/panel.installed"
  (unset ITERM_SESSION_ID; PTY_DIR=$repo PTY_ANSWER=n pty_claude)
  PTY_DIR=$repo PTY_ANSWER=n pty_claude -p hi
  sleep 1
  [ ! -e "$PANEL_CALLS" ]
}

@test "panel ensure function: a closed port starts one panel ensure and prints nothing" {
  panel_setup
  panel_port closed > "$PANEL_DIR/panel.installed"
  run panel_ensure_run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cookie_wait panel_called
}

# The probe runs in a background subshell, so a test that expects no call waits
# for the probe to be over before it looks.
panel_ensure_calls() { cat "$PANEL_CALLS" 2>/dev/null | grep -c '^panel ensure$' || true; }
panel_calls_are() { [ "$(panel_ensure_calls)" -eq "$1" ]; }
panel_no_call() { sleep 1; [ "$(panel_ensure_calls)" -eq 0 ]; }

@test "panel ensure function: a listening port starts nothing" {
  panel_setup
  panel_tcp_or_skip
  panel_port listening > "$PANEL_DIR/panel.installed"
  run panel_ensure_run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  panel_no_call
}

# The promise itself: the shell never waits on the panel's port. A listener
# whose backlog is full leaves a connect neither completed nor refused, and
# ztcp has no timeout, so the connect must not be made in the shell.
@test "panel ensure function: a full backlog does not hold the shell, and the probe waits in the background" {
  panel_setup
  panel_tcp_or_skip
  panel_port full > "$PANEL_DIR/panel.installed"
  run zsh -c 'zmodload zsh/datetime; s=$EPOCHREALTIME; source "$1"; claude_tab_panel_ensure; print -r -- $(( EPOCHREALTIME - s ))' _ "$DOTFUNCTIONS"
  [ "$status" -eq 0 ]
  awk -v t="$output" 'BEGIN { exit !(t + 0 < 1) }' || { echo "took $output s"; false; }
  # Still waiting on the connect, so nothing was started and nothing was skipped.
  panel_no_call
}

@test "panel ensure function: a listening port with panel.reload present starts one panel ensure" {
  panel_setup
  panel_tcp_or_skip
  panel_port listening > "$PANEL_DIR/panel.installed"
  : > "$PANEL_DIR/panel.reload"
  run panel_ensure_run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cookie_wait panel_called
}

@test "panel ensure function: no marker, or a shell without an iTerm2 session, starts nothing" {
  panel_setup
  run panel_ensure_run
  [ -z "$output" ]
  panel_port closed > "$PANEL_DIR/panel.installed"
  run env -u ITERM_SESSION_ID zsh -c 'source "$1"; claude_tab_panel_ensure' _ "$DOTFUNCTIONS"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  panel_no_call
}

# The cookie mint (decided: the shell check may mint the iTerm2 API cookie
# quietly when it is about to start ensure): a stub iterm2_cookie_auto counts its calls.
# It runs before the background `panel ensure`, so the n-th ensure call means
# the n-th run has finished deciding.
panel_mint_run() {
  zsh -c 'source "$1"; iterm2_cookie_auto() { echo mint >> "$BATS_TEST_TMPDIR/mint.calls"; }; claude_tab_panel_ensure' _ "$DOTFUNCTIONS"
}
mint_count() { cat "$BATS_TEST_TMPDIR/mint.calls" 2>/dev/null | grep -c mint || true; }

@test "panel ensure function: a closed port with a cookie that is not fresh mints once, a fresh one does not" {
  panel_setup
  panel_port closed > "$PANEL_DIR/panel.installed"
  run panel_mint_run
  cookie_wait panel_calls_are 1
  [ "$(mint_count)" -eq 0 ]
  rm "$HOME/.local/state/iterm2/api-cookie"
  run panel_mint_run
  [ -z "$output" ] || { echo "out: $output"; false; }
  cookie_wait panel_calls_are 2
  [ "$(mint_count)" -eq 1 ]
  # A failed mint in this iTerm2 run is not retried from here.
  : > "$HOME/.local/state/iterm2/api-cookie.failed"
  run panel_mint_run
  cookie_wait panel_calls_are 3
  [ "$(mint_count)" -eq 1 ]
  rm "$HOME/.local/state/iterm2/api-cookie.failed"
  # Nor where claude.iterm2-check is off.
  git config --file "$GIT_CONFIG_GLOBAL" claude.iterm2-check false
  run panel_mint_run
  cookie_wait panel_calls_are 4
  [ "$(mint_count)" -eq 1 ]
}

@test "panel ensure function: a listening port mints nothing" {
  panel_setup
  panel_tcp_or_skip
  panel_port listening > "$PANEL_DIR/panel.installed"
  rm "$HOME/.local/state/iterm2/api-cookie"
  run panel_mint_run
  panel_no_call
  [ "$(mint_count)" -eq 0 ]
}
