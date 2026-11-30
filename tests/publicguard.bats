#!/usr/bin/env bats

# bin/publicguard check, status and settings (the hook is in
# publicguard-hook.bats). Every checker, account and repository here is
# invented; the fake gh answers from a file and logs calls.

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real: an asdf shim first on PATH finds no
  # version under a fake HOME and exits 126 instead of running.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  ME="$(id -un)"
  export HOME="$BATS_TEST_TMPDIR/home" USER="$ME" LOGNAME="$ME"
  mkdir -p "$HOME"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
  : > "$GIT_CONFIG_GLOBAL"
  unset PUBLICGUARD
  PG="$BATS_TEST_DIRNAME/../bin/executable_publicguard"
  STUB="$BATS_TEST_DIRNAME/helpers/publicguard-stub"
  GHLOG="$BATS_TEST_TMPDIR/gh.log"
  # A gh that logs its arguments and answers repos/* with $FAKE_VIS (exit 1 if unset).
  cat > "$BATS_TEST_TMPDIR/gh" <<'SH'
#!/bin/sh
echo "$*" >> "$GHLOG"
case $1 in
  auth) echo tok-$4; exit 0 ;;
  api) [ -n "$FAKE_VIS" ] || exit 1; echo "$FAKE_VIS" ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/gh"
  export PUBLICGUARD_GH="$BATS_TEST_TMPDIR/gh" GHLOG
}

# checker <label> <command line>: register one.
checker() { git config --global --add publicguard.check "$1:$2"; }
tally() { wc -c < "$XDG_STATE_HOME/publicguard/$1.count" | tr -d ' '; }

@test "no checker and no home rule passes without any gh call" {
  run --separate-stderr "$PG" check --repo octo/demo <<< "anything"
  [ "$status" -eq 0 ]
  [ -z "$output" ] && [ -z "$stderr" ]
  [ ! -e "$GHLOG" ]
  [ "$(tally passed)" -eq 1 ]
}

@test "a checker that exits 1 is 66 with both lines and the label; nothing on standard output" {
  checker acme 'cat >/dev/null; echo SECRET-OUT; echo SECRET-ERR >&2; exit 1'
  git config --global gh.octo.private-issues octo/private
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 66 ]
  [ -z "$output" ]
  [ "$stderr" = "publicguard: not posted. octo/demo is public and this text names something acme keeps private.
publicguard: file it in octo/private with a first line \"Concerns: octo/demo\", or take the detail out and run it again." ]
  [ "$(tally refused)" -eq 1 ]
}

@test "with no private repository named, the second line says the owner's private repository" {
  checker acme 'exit 1'
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 66 ]
  [[ "$stderr" == *"file it in the owner's private repository with a first line"* ]]
}

@test "two checkers: the second one hits, and the first hit ends the run" {
  checker one 'cat >/dev/null; exit 0'
  checker two 'cat >/dev/null; exit 1'
  checker three "touch '$BATS_TEST_TMPDIR/three-ran'"
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 66 ]
  [[ "$stderr" == *"names something two keeps private"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/three-ran" ]
}

@test "a checker receives the text on standard input" {
  checker acme "cat > '$BATS_TEST_TMPDIR/seen'"
  run "$PG" check --repo octo/demo --visibility public <<< "hello there"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/seen")" = "hello there" ]
  [ "$(tally passed)" -eq 1 ]
}

@test "a checker that exits 3 is 67 and counted broken" {
  checker acme 'exit 3'
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 67 ]
  [ "$stderr" = "publicguard: not posted. octo/demo could not be checked (acme)." ]
  [ "$(tally broken)" -eq 1 ]
}

@test "a checker that runs past the limit is 67" {
  checker slow 'sleep 20'
  PUBLICGUARD_TIMEOUT=1 run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 67 ]
  [ "$stderr" = "publicguard: not posted. octo/demo could not be checked (slow)." ]
}

@test "a malformed checker entry is 67 and its command line is not printed" {
  git config --global --add publicguard.check 'no label here'
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 67 ]
  [[ "$stderr" != *"no label here"* ]]
}

@test "--visibility private passes without running a checker" {
  checker acme "touch '$BATS_TEST_TMPDIR/ran'; exit 1"
  run "$PG" check --repo octo/demo --visibility private <<< "text"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/ran" ]
  [ "$(tally private)" -eq 1 ]
}

@test "the visibility is read with the pinned account's token, and never cached" {
  checker acme 'exit 0'
  git config --global credential.https://github.com/octo.username octo-acct
  export FAKE_VIS=private
  run "$PG" check --repo Octo/demo <<< "text"
  [ "$status" -eq 0 ]
  run "$PG" check --repo Octo/demo <<< "text"
  [ "$(grep -c '^api repos/Octo/demo' "$GHLOG")" -eq 2 ]
  grep -q '^auth token --user octo-acct' "$GHLOG"
}

@test "an unreadable visibility with a checker is 67, for a private target too; without one it is 0" {
  checker acme 'exit 0'
  run --separate-stderr "$PG" check --repo octo/private <<< "text"
  [ "$status" -eq 67 ]
  [ "$stderr" = "publicguard: not posted. octo/private could not be checked (visibility)." ]
  [ "$(tally unknown)" -eq 1 ]
  : > "$GIT_CONFIG_GLOBAL"
  run "$PG" check --repo octo/private <<< "text"
  [ "$status" -eq 0 ]
}

@test "a token that cannot be read is 67" {
  checker acme 'exit 0'
  git config --global credential.https://github.com/octo.username octo-acct
  printf '#!/bin/sh\nexit 1\n' > "$BATS_TEST_TMPDIR/gh"
  run "$PG" check --repo octo/demo <<< "text"
  [ "$status" -eq 67 ]
}

@test "the home rule: the user's home, \$HOME's value and a path of another user" {
  git config --global --type=bool publicguard.home true
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "see /Users/$ME/x"
  [ "$status" -eq 66 ]
  [[ "$stderr" == "publicguard: not posted. octo/demo is public and this text holds a path under a home directory."* ]]
  run "$PG" check --repo octo/demo --visibility public <<< "see /home/$ME/x"
  [ "$status" -eq 66 ]
  run "$PG" check --repo octo/demo --visibility public <<< "see $HOME/x"
  [ "$status" -eq 66 ]
  run "$PG" check --repo octo/demo --visibility public <<< "see /x"
  [ "$status" -eq 0 ]
  run "$PG" check --repo octo/demo --visibility public <<< "see /srv/${ME}-other/x"
  [ "$status" -eq 0 ]
}

@test "the home rule lets the literal words \$HOME/ and ~/ through" {
  git config --global --type=bool publicguard.home true
  run "$PG" check --repo octo/demo --visibility public <<< 'cd $HOME/x and ~/x'
  [ "$status" -eq 0 ]
}

@test "the home rule off passes a home path" {
  git config --global --type=bool publicguard.home false
  run "$PG" check --repo octo/demo --visibility public <<< "see /Users/$ME/x"
  [ "$status" -eq 0 ]
}

@test "the home rule on and a private target passes" {
  git config --global --type=bool publicguard.home true
  run "$PG" check --repo octo/demo --visibility private <<< "see /Users/$ME/x"
  [ "$status" -eq 0 ]
}

@test "PUBLICGUARD=0 passes and is counted bypassed" {
  checker acme 'exit 1'
  PUBLICGUARD=0 run "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 0 ]
  [ "$(tally bypassed)" -eq 1 ]
}

@test "a read-only state directory changes no verdict" {
  checker acme 'exit 1'
  mkdir -p "$XDG_STATE_HOME/publicguard"
  chmod 500 "$XDG_STATE_HOME/publicguard"
  run "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$status" -eq 66 ]
  chmod 700 "$XDG_STATE_HOME/publicguard"
}

@test "the state directory is 0700" {
  checker acme 'exit 0'
  run "$PG" check --repo octo/demo --visibility public <<< "text"
  [ "$(stat -c %a "$XDG_STATE_HOME/publicguard" 2>/dev/null || stat -f %Lp "$XDG_STATE_HOME/publicguard")" = 700 ]
}

@test "usage mistakes are exit 2" {
  run "$PG" check <<< "text"
  [ "$status" -eq 2 ]
  run "$PG" check --repo nonsense <<< "text"
  [ "$status" -eq 2 ]
  run "$PG" check --repo octo/demo --kind nonsense <<< "text"
  [ "$status" -eq 2 ]
  run "$PG" check --repo octo/demo --visibility nonsense <<< "text"
  [ "$status" -eq 2 ]
  run "$PG" nonsense
  [ "$status" -eq 2 ]
}

@test "status prints its one line, with the checkers' labels and the tallies" {
  run "$PG" status
  [ "$output" = "publicguard: 0 checkers (none) · home rule off · passed 0 · private 0 · refused 0 · broken 0 · unknown 0 · bypassed 0 · hook refused 0 · hook unseen 0" ]
  checker acme 'exit 1'
  checker beta 'exit 0'
  git config --global --type=bool publicguard.home true
  "$PG" check --repo octo/demo --visibility private <<< "t"
  "$PG" check --repo octo/demo --visibility public <<< "t" || true
  run "$PG" status
  [ "$output" = "publicguard: 2 checkers (acme,beta) · home rule on · passed 0 · private 1 · refused 1 · broken 0 · unknown 0 · bypassed 0 · hook refused 0 · hook unseen 0" ]
}

@test "settings prints C2's entry byte for byte, and it parses as JSON" {
  run "$PG" settings
  [ "$status" -eq 0 ]
  expected='{
  "matcher": "^Bash$|^mcp__.*github",
  "hooks": [
    {
      "type": "command",
      "timeout": 10,
      "command": "[ -x ~/bin/publicguard ] && exec ~/bin/publicguard hook || true"
    }
  ]
}'
  [ "$output" = "$expected" ]
  printf '%s\n' "$output" | python3 -c 'import json,sys; json.load(sys.stdin)'
}

@test "for 66 and 67 the real command and the stand-in print the same lines but for the label" {
  checker stub 'exit 1'
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "t"
  real66=$stderr
  PUBLICGUARD_STUB_EXIT=66 run --separate-stderr "$STUB" check --repo octo/demo <<< "t"
  [ "$status" -eq 66 ]
  [ "$real66" = "$stderr" ]
  : > "$GIT_CONFIG_GLOBAL"
  checker stub 'exit 3'
  run --separate-stderr "$PG" check --repo octo/demo --visibility public <<< "t"
  real67=$stderr
  PUBLICGUARD_STUB_EXIT=67 run --separate-stderr "$STUB" check --repo octo/demo <<< "t"
  [ "$status" -eq 67 ]
  [ "$real67" = "$stderr" ]
}

@test "no refusal the program prints names the discussions command" {
  [ -z "$(grep discussions "$PG")" ]
}

@test "the source holds no invisible character: nothing above U+007E but the middle dot" {
  run python3 -I -c 'import sys
s = open(sys.argv[1], encoding="utf-8").read()
bad = sorted({hex(ord(c)) for c in s if ord(c) > 0x7E and c != "\u00b7"})
print(bad)
sys.exit(1 if bad else 0)' "$PG"
  [ "$status" -eq 0 ]
}
