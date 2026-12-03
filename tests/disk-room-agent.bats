#!/usr/bin/env bats

# The free-space watch's LaunchAgent (Library/LaunchAgents/local.disk-room.plist.tmpl).
# It is rendered into a throwaway $HOME and read back with plistlib; nothing here
# loads it, so no launchctl is involved. Whether it deploys at all is in
# tests/chezmoi.bats.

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
  # python3 is resolved to its real interpreter before HOME is faked: an asdf
  # shim resolves relative to $HOME and exits 126 under a fake one.
  PY="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || PY=''
  [ -n "$PY" ] || skip "python3 not installed"
  SRC="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # The home holds a space, '&', '<' and a quote: each must stay inside one
  # XML string element.
  TMPHOME="$BATS_TEST_TMPDIR/h o&m<e'"
  mkdir -p "$TMPHOME"
  chez init --source "$SRC" --promptString machineClass=mac > /dev/null
  chez execute-template --source "$SRC" \
    < "$SRC/Library/LaunchAgents/local.disk-room.plist.tmpl" > "$BATS_TEST_TMPDIR/out.plist"
}

# Print the rendered plist's value for the python expression $1 (it sees `p`).
plist_get() {
  "$PY" -I -c 'import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
print(eval(sys.argv[2]))' "$BATS_TEST_TMPDIR/out.plist" "$1"
}

@test "the plist is well-formed" {
  command -v plutil > /dev/null 2>&1 || skip "plutil not installed"
  plutil -lint "$BATS_TEST_TMPDIR/out.plist"
}

@test "the plist is a five-minute tick, shipped disabled, with no KeepAlive" {
  [ "$(plist_get 'p["Label"]')" = local.disk-room ]
  [ "$(plist_get 'p["StartInterval"]')" = 300 ]
  [ "$(plist_get 'p["Disabled"]')" = True ]
  [ "$(plist_get 'p["RunAtLoad"]')" = True ]
  [ "$(plist_get 'p["ProcessType"]')" = Background ]
  [ "$(plist_get '"KeepAlive" in p')" = False ]
}

@test "the plist runs 'disk-room tick' by absolute path and logs under the home" {
  [ "$(plist_get 'len(p["ProgramArguments"])')" = 3 ]
  [ "$(plist_get 'p["ProgramArguments"][0]')" = /bin/sh ]
  [ "$(plist_get 'p["ProgramArguments"][1]')" = "$TMPHOME/bin/disk-room" ]
  [ "$(plist_get 'p["ProgramArguments"][2]')" = tick ]
  [ "$(plist_get 'p["StandardOutPath"]')" = "$TMPHOME/Library/Logs/disk-room.log" ]
  [ "$(plist_get 'p["StandardErrorPath"]')" = "$TMPHOME/Library/Logs/disk-room.log" ]
}

@test "the plist sets HOME and puts the home's bin first on PATH" {
  [ "$(plist_get 'sorted(p["EnvironmentVariables"])')" = "['HOME', 'PATH']" ]
  [ "$(plist_get 'p["EnvironmentVariables"]["HOME"]')" = "$TMPHOME" ]
  [ "$(plist_get 'p["EnvironmentVariables"]["PATH"]')" = "$TMPHOME/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" ]
}

# launchd's own PATH has no Homebrew: without these two directories ahead of the
# system ones, terminal-notifier is not found and every notice records no-notifier.
@test "the plist's PATH reaches Homebrew's bin on both Apple silicon and Intel, ahead of the system's" {
  [ "$(plist_get 'p["EnvironmentVariables"]["PATH"].split(":").index("/opt/homebrew/bin") < p["EnvironmentVariables"]["PATH"].split(":").index("/usr/bin")')" = True ]
  [ "$(plist_get 'p["EnvironmentVariables"]["PATH"].split(":").index("/usr/local/bin") < p["EnvironmentVariables"]["PATH"].split(":").index("/usr/bin")')" = True ]
}
