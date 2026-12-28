#!/usr/bin/env bats

# Full init + apply into an isolated $HOME per machine class, so the real
# machine is never touched and no real config is read or written. Applies
# use --exclude scripts: the .chezmoiscripts package installers must never
# run brew/apt inside a test. XDG dirs
# must be pinned too, not just HOME: GitHub's ubuntu runners export
# XDG_CONFIG_HOME, which chezmoi prefers over $HOME/.config — without the
# override, the first test's machineClass leaks into every later test via
# promptStringOnce.

chez() {
  HOME="$TMPHOME" \
  XDG_CONFIG_HOME="$TMPHOME/.config" \
  XDG_DATA_HOME="$TMPHOME/.local/share" \
  XDG_STATE_HOME="$TMPHOME/.local/state" \
  XDG_CACHE_HOME="$TMPHOME/.cache" \
    chezmoi "$@"
}

setup() {
  command -v chezmoi > /dev/null 2>&1 || skip "chezmoi not installed"
  TMPHOME="$(mktemp -d)"
}

# Content-level leak guard: after an apply, nothing in the rendered home may
# look like a secret. Generic patterns only — a test naming a real account,
# org, or address would itself be the leak (see the NOTE below). Excluded as
# known-benign: vendored vim syntax files (upstream maintainer addresses),
# .gitconfig's git@github.com URL rewrites (hosts, not identities), and a
# `{{ onepasswordRead ` template line (an op:// reference shape, not a rendered
# secret; CLAUDE.md carries one but is not deployed).
assert_no_secret_leaks() {
  local leaks
  leaks="$(grep -rEIn --exclude-dir=.vim \
    -e 'op://' \
    -e 'ghp_[A-Za-z0-9]{16,}' \
    -e 'gho_[A-Za-z0-9]{16,}' \
    -e 'github_pat_[A-Za-z0-9_]{20,}' \
    -e 'AKIA[0-9A-Z]{16}' \
    -e 'BEGIN [A-Z ]*PRIVATE KEY' \
    -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
    "$TMPHOME" | grep -vE 'git@(gist\.)?github\.com|\{\{ onepasswordRead ' || true)"
  echo "$leaks"
  [ -z "$leaks" ]
}

teardown() {
  rm -rf "$TMPHOME"
}

@test "ephemeral class deploys shell config and nothing sensitive" {
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=ephemeral --apply --exclude scripts
  # Shell layer lands
  [ -f "$TMPHOME/.zshrc" ]
  [ -f "$TMPHOME/.aliases" ]
  [ -f "$TMPHOME/.functions" ]
  [ -x "$TMPHOME/bin/has-glyphs" ]
  [ -x "$TMPHOME/bin/tabname" ]
  [ -x "$TMPHOME/bin/branchname" ]
  [ -x "$TMPHOME/bin/claude-peer" ]
  # Rendered shell files parse
  zsh -n "$TMPHOME/.zshrc"
  zsh -n "$TMPHOME/.aliases"
  # No identity, secrets, or long-lived-machine tooling. Note .extra and
  # .gitconfig.local are absent from every class now that they come from the
  # private overlay — these two assertions are belt-and-braces, and the
  # .chezmoiignore entries that used to cover them are gone.
  [ ! -e "$TMPHOME/.extra" ]
  [ ! -e "$TMPHOME/.gitconfig.local" ]
  [ ! -e "$TMPHOME/.claude" ]
  [ ! -e "$TMPHOME/.config/claude-peer" ]
  [ ! -e "$TMPHOME/.config/iterm2" ]
  [ ! -e "$TMPHOME/.local/share/postbox-agent" ]
  # Repo-level files never deploy
  [ ! -e "$TMPHOME/CLAUDE.md" ]
  [ ! -e "$TMPHOME/com.googlecode.iterm2.plist" ]
  [ ! -e "$TMPHOME/README.md" ]
  [ ! -e "$TMPHOME/docs" ]
  [ ! -e "$TMPHOME/Brewfile" ]
  [ ! -e "$TMPHOME/packages-apt.txt" ]
  [ ! -e "$TMPHOME/packages-apt-wsl.txt" ]
  [ ! -e "$TMPHOME/tests" ]
  [ ! -e "$TMPHOME/.macos" ]
  # Nothing rendered may look like a secret
  assert_no_secret_leaks
}

@test "mac class without the clone pins no sourceDir, and init --apply still applies" {
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=mac --apply --exclude scripts
  ! grep -q 'sourceDir' "$TMPHOME/.config/chezmoi/chezmoi.toml" || { echo "chezmoi.toml pins sourceDir"; false; }
  grep -q 'machineClass = "mac"' "$TMPHOME/.config/chezmoi/chezmoi.toml"
  [ -f "$TMPHOME/.zshrc" ]
}

@test "mac class pins sourceDir and deploys the shell layer" {
  cd "$BATS_TEST_DIRNAME/.."
  mkdir -p "$TMPHOME/code" && ln -s "$PWD" "$TMPHOME/code/dotfiles"
  chez init --source "$PWD" --promptString machineClass=mac --apply --exclude scripts
  # The mac-only bit that renders identically on every platform: the config
  # pins the development clone as the source of truth.
  grep -q 'sourceDir = "~/code/dotfiles"' "$TMPHOME/.config/chezmoi/chezmoi.toml"
  grep -q 'machineClass = "mac"' "$TMPHOME/.config/chezmoi/chezmoi.toml"
  # Shell layer lands and parses
  [ -f "$TMPHOME/.zshrc" ]
  [ -f "$TMPHOME/.functions" ]
  [ -f "$TMPHOME/.local/share/postbox-agent/hermes/postbox-wake/__init__.py" ]
  zsh -n "$TMPHOME/.zshrc"
  # macOS GUI config deploys only where a GUI exists — .chezmoiignore keys
  # these off the OS, not the machine class, so gate on uname for Linux CI.
  if [ "$(uname -s)" = "Darwin" ]; then
    [ -f "$TMPHOME/.mackup.cfg" ]
    [ -f "$TMPHOME/.finicky.ts" ]
    [ -f "$TMPHOME/.config/finicky/lib.ts" ]
    [ -f "$TMPHOME/.config/iterm2/prefs.d/10-base.plist" ]
    [ -x "$TMPHOME/bin/iterm2-prefs" ]
    [ -x "$TMPHOME/bin/iterm2-relaunch" ]
    [ -x "$TMPHOME/bin/screen-heads-up" ]
    [ -x "$TMPHOME/bin/workboard" ]
    [ -x "$TMPHOME/bin/pane-sight" ]
    [ -x "$TMPHOME/bin/pane-read" ]
    [ -x "$TMPHOME/bin/pane-shot" ]
    [ -x "$TMPHOME/bin/peer-console" ]
    [ -x "$TMPHOME/bin/lsof" ]
  else
    [ ! -e "$TMPHOME/.mackup.cfg" ]
    [ ! -e "$TMPHOME/.finicky.ts" ]
    [ ! -e "$TMPHOME/.config/finicky" ]
    [ ! -e "$TMPHOME/.config/iterm2" ]
    [ ! -e "$TMPHOME/bin/iterm2-prefs" ]
    [ ! -e "$TMPHOME/bin/iterm2-relaunch" ]
    [ ! -e "$TMPHOME/bin/screen-heads-up" ]
    [ ! -e "$TMPHOME/bin/workboard" ]
    [ ! -e "$TMPHOME/bin/pane-sight" ]
    [ ! -L "$TMPHOME/bin/pane-read" ]
    [ ! -L "$TMPHOME/bin/pane-shot" ]
    [ ! -e "$TMPHOME/bin/peer-console" ]
    [ ! -e "$TMPHOME/bin/lsof" ]
  fi
  # Repo-level, on every OS: iTerm2 reads the clone (PrefsCustomFolder), so a
  # copy in $HOME is read by nothing, and CLAUDE.md is guidance for this repo
  # rather than for $HOME.
  [ ! -e "$TMPHOME/com.googlecode.iterm2.plist" ]
  [ ! -e "$TMPHOME/CLAUDE.md" ]
  assert_no_secret_leaks
}

@test "finicky: composer, helpers, and overwritable fragment stubs deploy on macOS" {
  [ "$(uname -s)" = "Darwin" ] || skip "Finicky is macOS-only"
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=mac --apply --exclude scripts
  # The composer imports exactly the two overlay-owned fragments...
  grep -q 'from "./.config/finicky/personal.ts"' "$TMPHOME/.finicky.ts"
  grep -q 'from "./.config/finicky/work.ts"' "$TMPHOME/.finicky.ts"
  # ...which the public repo only stubs (create_: written when missing) so
  # the bundle always resolves; an overlay overwrites its own without a
  # fight because create_ never rewrites an existing file.
  grep -q '^export default \[\];' "$TMPHOME/.config/finicky/personal.ts"
  grep -q '^export default \[\];' "$TMPHOME/.config/finicky/work.ts"
  echo 'export default [{ match: "x", browser: "y" }];' > "$TMPHOME/.config/finicky/work.ts"
  chez apply --source "$PWD" --exclude scripts
  grep -q 'match: "x"' "$TMPHOME/.config/finicky/work.ts"
  # (Identity stays out of the public composer/lib by construction; the
  # personal overlay's no-public-leak test polices the whole public tree.)
  # And Finicky is in the bundle.
  grep -q "^cask 'finicky'" Brewfile
}

@test "an invalid machineClass fails init before anything is applied" {
  cd "$BATS_TEST_DIRNAME/.."
  run chez init --source "$PWD" --promptString machineClass=bogus --apply --exclude scripts
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *machineClass* ]]
  [ ! -e "$TMPHOME/.zshrc" ]
}

@test "package-install script templates render to valid shell" {
  cd "$BATS_TEST_DIRNAME/.."
  # Init gives execute-template the sandbox config, so .chezmoi data and the
  # source dir exist. Render only — the scripts must never execute in a test.
  chez init --source "$PWD" --promptString machineClass=linux
  local tmpl rendered shebang
  for tmpl in .chezmoiscripts/*/run_onchange_*.sh.tmpl; do
    rendered="$TMPHOME/$(dirname "$tmpl" | tr / -)-$(basename "$tmpl" .tmpl)"
    chez execute-template --source "$PWD" < "$tmpl" > "$rendered"
    shebang="$(head -n 1 "$rendered")"
    case "$shebang" in
      *bash*) bash -n "$rendered" ;;
      *) sh -n "$rendered" ;;
    esac
  done
  # The linux class installs the shared list only, and apt-get must not share
  # the loop's stdin (it would swallow the remaining package names).
  rendered="$TMPHOME/.chezmoiscripts-linux-run_onchange_install-packages.sh"
  ! grep -q 'packages-apt-wsl.txt' "$rendered" || { echo "linux class mentions the WSL list"; false; }
  grep -E 'apt-get install' "$rendered" | grep -q '"\$pkg" </dev/null' \
    || { echo "apt-get install does not read from /dev/null"; false; }
  # -y must never let apt remove an installed package to make room for one.
  [ "$(grep -E 'apt-get install' "$rendered" | grep -vc -- '--no-remove')" -eq 0 ] \
    || { echo "an apt-get install line lacks --no-remove"; false; }
  # The no-sudo hint must drop comment lines (apostrophes abort xargs) and
  # install one package per call.
  grep -F 'Run manually:' "$rendered" | grep -F "grep -vE" | grep -qF 'xargs -n1' \
    || { echo "the manual-install hint does not filter comments one package at a time"; false; }
}

@test "the wsl class renders the install script with both lists" {
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=wsl
  local rendered="$TMPHOME/wsl-install-packages.sh"
  chez execute-template --source "$PWD" < .chezmoiscripts/linux/run_onchange_install-packages.sh.tmpl > "$rendered"
  sh -n "$rendered"
  grep -q '^set -- .*packages-apt\.txt' "$rendered"
  grep -q '^set -- "\$@" .*packages-apt-wsl\.txt' "$rendered"
  grep -q '^# packages-apt\.txt hash: ' "$rendered"
  grep -q '^# packages-apt-wsl\.txt hash: ' "$rendered"
}

@test "linux class deploys no identity and no secrets" {
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=linux --apply --exclude scripts
  # Identity and secrets live in the private overlay, so a public-only apply
  # must configure none of it. This is the intended end state, not a gap:
  # see "Private overlay" in CLAUDE.md.
  [ ! -e "$TMPHOME/.gitconfig.local" ]
  [ ! -e "$TMPHOME/.extra" ]
  [ ! -e "$TMPHOME/.claude/settings.json" ]
  # ...but the machinery that reads them still deploys
  [ -f "$TMPHOME/.gitconfig" ]
  grep -q "path = ~/.gitconfig.local" "$TMPHOME/.gitconfig"
  [ -x "$TMPHOME/bin/git-credential-gh-user" ]
  [ -x "$TMPHOME/bin/git-ssh-pinned" ]
  [ -x "$TMPHOME/bin/tailnet" ]
  [ -f "$TMPHOME/.local/share/postbox-agent/hermes/postbox-wake/__init__.py" ]
  # Machine-local memory is created when missing
  [ -f "$TMPHOME/.claude/CLAUDE.local.md" ]
  # The seven shipped peer contexts
  [ "$(ls "$TMPHOME"/.config/claude-peer/contexts/*.ctx | wc -l)" -eq 7 ]
  # ...and the approvals ledger, header only
  [ -f "$TMPHOME/.claude-shared/approvals-ledger.md" ]
}

@test "wsl class renders shell config cleanly" {
  cd "$BATS_TEST_DIRNAME/.."
  chez init --source "$PWD" --promptString machineClass=wsl --apply --exclude scripts
  zsh -n "$TMPHOME/.zshrc"
  zsh -n "$TMPHOME/.functions"
  # The wsl-specific git bits (ssh.exe forwarding) moved to the private
  # overlay along with .gitconfig.local; nothing wsl-specific is left here.
  [ ! -e "$TMPHOME/.gitconfig.local" ]
}

# NOTE: the denylist check that asserts no work identity leaks into this repo
# lives in the private overlay (tests/no-public-leak.bats), not here — a test
# naming the forbidden strings would leak them itself.

@test "create_ file is never overwritten on re-apply" {
  cd "$BATS_TEST_DIRNAME/.."
  mkdir -p "$TMPHOME/.claude"
  echo "my custom notes" > "$TMPHOME/.claude/CLAUDE.local.md"
  chez init --source "$PWD" --promptString machineClass=linux --apply --exclude scripts
  grep -q "my custom notes" "$TMPHOME/.claude/CLAUDE.local.md"
}

@test "the approvals ledger is never overwritten on re-apply" {
  cd "$BATS_TEST_DIRNAME/.."
  mkdir -p "$TMPHOME/.claude-shared"
  echo "| S1 | kept |" > "$TMPHOME/.claude-shared/approvals-ledger.md"
  chez init --source "$PWD" --promptString machineClass=linux --apply --exclude scripts
  grep -qF "| S1 | kept |" "$TMPHOME/.claude-shared/approvals-ledger.md"
}

@test "the work board's plist is ignored unless the OS is darwin and the class is mac" {
  local src="$BATS_TEST_DIRNAME/.." os cls rendered
  chez init --source "$src" --promptString machineClass=mac > /dev/null
  for os in darwin linux; do
    for cls in mac linux wsl ephemeral; do
      rendered="$(chez execute-template --source "$src" \
        --override-data "{\"machineClass\":\"$cls\",\"chezmoi\":{\"os\":\"$os\"}}" < "$src/.chezmoiignore")"
      if [ "$os" = darwin ] && [ "$cls" = mac ]; then
        ! grep -qxF 'Library/LaunchAgents/local.workboard.plist' <<< "$rendered" || { echo "$os/$cls ignores the plist"; false; }
      else
        grep -qxF 'Library/LaunchAgents/local.workboard.plist' <<< "$rendered" || { echo "$os/$cls deploys the plist"; false; }
      fi
    done
  done
}

@test "the disk-room plist is ignored unless the OS is darwin and the class is mac" {
  local src="$BATS_TEST_DIRNAME/.." os cls rendered
  chez init --source "$src" --promptString machineClass=mac > /dev/null
  for os in darwin linux; do
    for cls in mac linux wsl ephemeral; do
      rendered="$(chez execute-template --source "$src" \
        --override-data "{\"machineClass\":\"$cls\",\"chezmoi\":{\"os\":\"$os\"}}" < "$src/.chezmoiignore")"
      if [ "$os" = darwin ] && [ "$cls" = mac ]; then
        ! grep -qxF 'Library/LaunchAgents/local.disk-room.plist' <<< "$rendered" || { echo "$os/$cls ignores the plist"; false; }
      else
        grep -qxF 'Library/LaunchAgents/local.disk-room.plist' <<< "$rendered" || { echo "$os/$cls deploys the plist"; false; }
      fi
    done
  done
}

@test "a __pycache__ beside disk-room's parts is never deployed" {
  local src="$BATS_TEST_DIRNAME/.."
  chez init --source "$src" --promptString machineClass=mac > /dev/null
  chez execute-template --source "$src" < "$src/.chezmoiignore" \
    | grep -qxF '.local/libexec/disk-room/__pycache__'
}
