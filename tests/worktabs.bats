#!/usr/bin/env bats

# bin/worktabs puts a set of terminal tabs back on screen: one iTerm2 window
# per group, one tab per entry, each tab typing `cd <dir> && <command>` into a
# login shell so any wrapper in ~/.functions still applies. These tests drive
# the real script under a sandboxed HOME with stub osascript/open/ps/uname/
# osacompile binaries that record their argv — no window is ever opened. All
# names here are fixtures: no real account, project, or group name may appear
# (see CLAUDE.md).

setup() {
  # Pin python3 while HOME is still real: an asdf shim first on PATH finds no
  # version under the fake HOME and exits 126 instead of running.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset XDG_STATE_HOME
  export WORKTABS_STATE="$BATS_TEST_TMPDIR/state"
  export ITERM_SCRIPTS="$BATS_TEST_TMPDIR/Scripts"
  export ITERM_PROFILES="$BATS_TEST_TMPDIR/DynamicProfiles"
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

  WS="$BATS_TEST_DIRNAME/../bin/executable_worktabs"
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  export OSA_LOG="$BATS_TEST_TMPDIR/osascript.log"
  export OSA_SCRIPT="$BATS_TEST_TMPDIR/osascript.script"
  export OPEN_LOG="$BATS_TEST_TMPDIR/open.log"
  : > "$OSA_LOG"; : > "$OPEN_LOG"
  export FAKE_OS=Darwin
  export FAKE_PROCS="iTerm2"
  export FAKE_MARKS=""
  export FAKE_OPENED=""
  export FAKE_ORPHANS=0

  # osascript: record what it was handed. Answer the marker query with
  # FAKE_MARKS, and the start script with FAKE_OPENED — the start script now
  # returns the entries it actually opened, which is what the summary reports.
  # Its first line is the count of sessions carrying the profile but no tag.
  cat > "$BIN/osascript" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$OSA_LOG"
cat > "$OSA_SCRIPT"
[ -z "${FAKE_OSA_FAIL:-}" ] || { echo "-1743: not authorised" >&2; exit 1; }
case "$(cat "$OSA_SCRIPT")" in
  *"return out"*)          printf '%s\n' "${FAKE_MARKS:-}";;
  *"orphans="*) printf 'orphans=%s unready=%s\n' "${FAKE_ORPHANS:-0}" "${FAKE_UNREADY:-}"
                [ -z "${FAKE_OPENED:-}" ] || printf '%s\n' "$FAKE_OPENED";;
esac
exit 0
STUB
  export PROCS_FILE="$BATS_TEST_TMPDIR/procs"
  export OPEN_ENV="$BATS_TEST_TMPDIR/open-env"
  cat > "$BIN/open" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$OPEN_LOG"
# Record the environment the app would inherit — `open` hands its own
# environment to the app it launches, and the app keeps it for its whole run.
env > "$OPEN_ENV"
# launching it makes it visible to the next ps, as the real thing would
printf 'iTerm2\n' > "$PROCS_FILE"
exit 0
STUB
  cat > "$BIN/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${FAKE_OS:-Darwin}"
STUB
  cat > "$BIN/ps" <<'STUB'
#!/bin/sh
if [ -f "${PROCS_FILE:-}" ]; then cat "$PROCS_FILE"; exit 0; fi
for p in ${FAKE_PROCS:-}; do printf '%s\n' "$p"; done
STUB
  cat > "$BIN/osacompile" <<'STUB'
#!/bin/sh
# -o <out> <src> : copy the source through so its text stays greppable, which
# is how the real script recognises its own AutoLaunch.scpt.
out=""; src=""
while [ $# -gt 0 ]; do
  case $1 in -o) out=$2; shift 2;; *) src=$1; shift;; esac
done
[ -n "$out" ] && cp "$src" "$out"
exit 0
STUB
  chmod +x "$BIN"/*
  export PATH="$BIN:$PATH"

  PROJ="$BATS_TEST_TMPDIR/proj"
  mkdir -p "$PROJ/one" "$PROJ/two" "$PROJ/three"
}

entry() { # name key value
  git config --file "$GIT_CONFIG_GLOBAL" "workspace.$1.$2" "$3"
}

ws() { run sh "$WS" "$@"; }

# --- configuration ----------------------------------------------------------

@test "list: entries come back in config order, not sorted" {
  entry zeta dir "$PROJ/one"
  entry alpha dir "$PROJ/two"
  entry mid dir "$PROJ/three"
  ws list
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = zeta ]
  [ "${lines[1]}" = alpha ]
  [ "${lines[2]}" = mid ]
}

@test "list: an entry is named once however many keys it has" {
  entry solo dir "$PROJ/one"
  entry solo command "true"
  entry solo title "Solo"
  entry solo window grp
  ws list
  [ "${#lines[@]}" -eq 1 ]
  [ "${lines[0]}" = solo ]
}

@test "a key with no subsection is not mistaken for an entry" {
  entry real dir "$PROJ/one"
  git config --file "$GIT_CONFIG_GLOBAL" workspace.something bare
  ws list
  [ "$output" = real ]
}

@test "~ in dir expands to HOME" {
  mkdir -p "$HOME/inside"
  entry tilde dir '~/inside'
  ws plan
  [[ "$output" == *"$HOME/inside"* ]]
  [[ "$output" == *$'\t'ok$'\t'* ]]
}

@test "an invalid entry name is warned about and skipped, never silently dropped" {
  entry good dir "$PROJ/one"
  # Both shapes git will happily store. A space is the interesting one: it used
  # to vanish during name extraction, so the entry did nothing and said nothing.
  git config --file "$GIT_CONFIG_GLOBAL" 'workspace.bad name.dir' "$PROJ/two"
  git config --file "$GIT_CONFIG_GLOBAL" 'workspace.bad!name.dir' "$PROJ/three"
  ws plan
  [[ "$output" == *"ignoring workspace.bad name."*"may only hold letters, digits"* ]]
  [[ "$output" == *"ignoring workspace.bad!name."*"may only hold letters, digits"* ]]
  [[ "$output" == *good* ]]
  # …and neither reaches the plan as an openable row.
  [ "$(printf '%s\n' "$output" | awk -F'\t' '$3=="ok"' | wc -l | tr -d ' ')" -eq 1 ]
}

# --- grouping ---------------------------------------------------------------

@test "an explicit window key groups entries together" {
  entry one dir "$PROJ/one"; entry one window shared
  entry two dir "$PROJ/two"; entry two window shared
  ws plan
  [ "$(printf '%s\n' "$output" | awk -F'\t' '$1=="shared"' | wc -l | tr -d ' ')" -eq 2 ]
}

@test "an entry with no window key gets a window of its own, named for it" {
  entry lonely dir "$PROJ/one"
  ws plan
  [[ "$output" == lonely$'\t'lonely$'\t'ok* ]]
}

@test "groups: reports each group with its openable count" {
  entry a dir "$PROJ/one"; entry a window pair
  entry b dir "$PROJ/two"; entry b window pair
  entry c dir "$PROJ/three"
  ws groups
  [[ "$output" == *"pair"$'\t'"2"$'\t'"0"* ]]
  [[ "$output" == *"c"$'\t'"1"$'\t'"0"* ]]
}

@test "groups: an already-open tab counts as open" {
  entry a dir "$PROJ/one"; entry a window pair
  entry b dir "$PROJ/two"; entry b window pair
  FAKE_MARKS="a" ws groups
  [[ "$output" == *"pair"$'\t'"2"$'\t'"1"* ]]
}

@test "groups: a disabled or missing-dir entry is not counted as openable" {
  entry ok1 dir "$PROJ/one"; entry ok1 window grp
  entry gone dir "$PROJ/nowhere"; entry gone window grp
  entry off dir "$PROJ/two"; entry off window grp; entry off disabled true
  ws groups
  [[ "$output" == *"grp"$'\t'"1"$'\t'"0"* ]]
}

# --- the plan ---------------------------------------------------------------

@test "plan: a command is appended to the cd, and omitted when unset" {
  entry withcmd dir "$PROJ/one"; entry withcmd command 'some-cmd --flag'
  entry nocmd dir "$PROJ/two"
  ws plan
  [[ "$output" == *"cd -- '$PROJ/one' && some-cmd --flag"* ]]
  [[ "$output" == *"cd -- '$PROJ/two'"* ]]
  [[ "$output" != *"$PROJ/two' &&"* ]]
}

@test "plan: a directory with a quote in it is still safely quoted" {
  mkdir -p "$PROJ/it's"
  entry quoted dir "$PROJ/it's"
  ws plan
  [[ "$output" == *"'$PROJ/it'\\''s'"* ]]
}

@test "plan: a missing directory is no-dir, a disabled entry is disabled" {
  entry gone dir "$PROJ/nowhere"
  entry off dir "$PROJ/one"; entry off disabled true
  entry fine dir "$PROJ/two"
  ws plan
  [[ "$output" == *$'\t'gone$'\t'no-dir* ]]
  [[ "$output" == *$'\t'off$'\t'disabled* ]]
  [[ "$output" == *$'\t'fine$'\t'ok* ]]
}

@test "plan: an entry with no dir at all is no-dir, not a crash" {
  entry nodir title "Has no directory"
  ws plan
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'nodir$'\t'no-dir* ]]
}

@test "plan: title defaults to the entry name and is overridable" {
  entry plain dir "$PROJ/one"
  entry fancy dir "$PROJ/two"; entry fancy title 'A Nicer Name'
  ws plan
  [[ "$output" == *$'\t'plain$'\t'ok$'\t'plain$'\t'* ]]
  [[ "$output" == *$'\t'fancy$'\t'ok$'\t'"A Nicer Name"$'\t'* ]]
}

# --- selectors --------------------------------------------------------------

@test "plan: a selector may name a single entry" {
  entry a dir "$PROJ/one"; entry b dir "$PROJ/two"
  ws plan a
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == *$'\t'a$'\t'* ]]
}

@test "plan: a selector may name a whole group" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  entry c dir "$PROJ/three"
  ws plan grp
  [ "${#lines[@]}" -eq 2 ]
  [[ "$output" != *$'\t'c$'\t'* ]]
}

@test "plan: selectors combine without duplicating a row" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  ws plan grp a
  [ "${#lines[@]}" -eq 2 ]
}

@test "plan: an unknown selector is an error, not an empty plan" {
  entry a dir "$PROJ/one"
  ws plan nonesuch
  [ "$status" -ne 0 ]
  [[ "$output" == *"no entry or group 'nonesuch'"* ]]
}

# --- generated AppleScript --------------------------------------------------

@test "script: only openable rows reach the plan, and each carries its command" {
  entry a dir "$PROJ/one"; entry a command 'run-a'
  entry gone dir "$PROJ/nowhere"
  entry off dir "$PROJ/two"; entry off disabled true
  ws script
  [[ "$output" == *'set end of thePlan to {"a", "a", "a", "export WORKTABS_GROUP='"'"'a'"'"'; cd -- '"'"$PROJ/one"'"' && run-a"}'* ]]
  [[ "$output" != *gone* ]]
  [[ "$output" != *'"off"'* ]]
}

@test "script: a session variable, not a title, identifies a tab" {
  entry a dir "$PROJ/one"
  ws script
  [[ "$output" == *'set variable named "user.workspaceSession" to n'* ]]
  [[ "$output" == *'set variable named "user.workspaceWindow" to g'* ]]
}

@test "script: an unset iTerm2 variable is tested, never coerced blindly" {
  entry a dir "$PROJ/one"
  ws script
  [[ "$output" == *"if v is not missing value then set m to (v as text)"* ]]
}

@test "script: windows are addressed by id and nothing is ever closed" {
  entry a dir "$PROJ/one"
  ws script
  [[ "$output" == *"first window whose id is"* ]]
  [[ "$output" != *"close "* ]]
}

# --- start ------------------------------------------------------------------

@test "start: nothing configured says so and opens nothing" {
  ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing configured"* ]]
  [ ! -s "$OSA_LOG" ]
}

@test "start: a missing directory is warned about and the rest still opens" {
  entry gone dir "$PROJ/nowhere"
  entry fine dir "$PROJ/one"
  FAKE_OPENED="fine" ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping 'gone'"* ]]
  [[ "$output" == *"opened fine -> window fine"* ]]
}

@test "start: only entries the script actually opened are reported" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  # `a` was already on screen: the AppleScript returns only `b`.
  FAKE_OPENED="b" ws start
  [[ "$output" == *"opened b -> window grp"* ]]
  [[ "$output" != *"opened a"* ]]
}

@test "start: a re-run that opens nothing says so rather than claiming credit" {
  entry a dir "$PROJ/one"
  FAKE_OPENED="" ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"everything already open"* ]]
  [[ "$output" != *"opened a"* ]]
}

@test "start: every openable entry is disabled -> nothing openable" {
  entry off dir "$PROJ/one"; entry off disabled true
  ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing openable"* ]]
}

@test "start: a refused Apple Event fails loudly with the remediation" {
  entry a dir "$PROJ/one"
  FAKE_OSA_FAIL=1 ws start
  [ "$status" -ne 0 ]
  [[ "$output" == *"Automation"* ]]
}

@test "start: iTerm2 not running is launched first, then driven" {
  entry a dir "$PROJ/one"
  FAKE_PROCS="" FAKE_OPENED="a" ws start
  [ "$status" -eq 0 ]
  # It had to launch it...
  [ -s "$OPEN_LOG" ]
  [[ "$(cat "$OPEN_LOG")" == *iterm2* ]] || [[ "$(cat "$OPEN_LOG")" == *iTerm* ]]
  # ...and then actually script it, rather than giving up.
  [ -s "$OSA_LOG" ]
  [[ "$output" == *"opened a"* ]]
}

# --- new --------------------------------------------------------------------

@test "new: opens one more tab for an entry that is already open" {
  entry a dir "$PROJ/one"; entry a window grp
  FAKE_MARKS="a" FAKE_OPENED="a" ws new a
  [ "$status" -eq 0 ]
  [[ "$output" == *"opened another a -> window grp"* ]]
  # The script it ran has the idempotency skip switched off…
  grep -q '^set forceOpen to true$' "$OSA_SCRIPT"
  grep -q 'if forceOpen or n is not in openMarks then' "$OSA_SCRIPT"
  # …and only this entry in its plan.
  [ "$(grep -c 'set end of thePlan' "$OSA_SCRIPT")" -eq 1 ]
}

@test "new: start keeps its skip — the same condition reads false there" {
  entry a dir "$PROJ/one"
  ws script a
  [ "$status" -eq 0 ]
  [[ "$output" == *"set forceOpen to false"* ]]
}

@test "new: one entry only — a group name, a missing dir and a disabled entry are refused" {
  entry a dir "$PROJ/one"; entry a window grp
  entry gone dir "$PROJ/nope"
  entry off dir "$PROJ/two"; entry off disabled true
  ws new grp
  [ "$status" -ne 0 ]
  [[ "$output" == *"'grp' is a group"* ]]
  ws new gone
  [ "$status" -ne 0 ]
  [[ "$output" == *"is not a directory"* ]]
  ws new off
  [ "$status" -ne 0 ]
  [[ "$output" == *"'off' is disabled"* ]]
  ws new
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: worktabs new <entry>"* ]]
  ws new a b
  [ "$status" -ne 0 ]
  # Nothing above may have driven iTerm2.
  [ ! -s "$OSA_LOG" ]
}

@test "new: iTerm2 opening nothing is an error, not a quiet success" {
  entry a dir "$PROJ/one"
  FAKE_OPENED="" ws new a
  [ "$status" -ne 0 ]
  [[ "$output" == *"opened nothing for 'a'"* ]]
}

@test "new: refuses off macOS like the other acting commands" {
  entry a dir "$PROJ/one"
  FAKE_OS=Linux ws new a
  [ "$status" -ne 0 ]
  [[ "$output" == *"macOS"* ]]
}

# new <entry> branch… — one tab per branch, each in that branch's worktree.

repo() { # dir — a fixture repo with one commit on main
  git init -q "$1"
  git -C "$1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
}

@test "new branches: one worktree and one tab per branch, exclude appended once" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"; entry a window grp
  FAKE_OPENED=$'a\na' ws new a feat/x fix/y
  [ "$status" -eq 0 ]
  [[ "$output" == *$'feat/x\t'*$'/.claude/worktrees/feat-x\tcreated'* ]]
  [[ "$output" == *$'fix/y\t'*$'/.claude/worktrees/fix-y\tcreated'* ]]
  [[ "$output" == *"opened another a @feat-x -> window grp"* ]]
  [[ "$output" == *"opened another a @fix-y -> window grp"* ]]
  list=$(git -C "$PROJ/one" worktree list)
  [[ "$list" == *"/.claude/worktrees/feat-x"*"[feat/x]"* ]]
  [[ "$list" == *"/.claude/worktrees/fix-y"*"[fix/y]"* ]]
  [ "$(grep -cxF '**/.claude/worktrees/' "$PROJ/one/.git/info/exclude")" -eq 1 ]
  grep -q '^set forceOpen to true$' "$OSA_SCRIPT"
  [ "$(grep -c 'set end of thePlan' "$OSA_SCRIPT")" -eq 2 ]
  grep 'set end of thePlan' "$OSA_SCRIPT" | grep -q "cd -- '.*/.claude/worktrees/feat-x'"
  grep 'set end of thePlan' "$OSA_SCRIPT" | grep -q "cd -- '.*/.claude/worktrees/fix-y'"
}

@test "new branches: running it again reuses both worktrees and still opens two tabs" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"; entry a window grp
  FAKE_OPENED=$'a\na' ws new a feat/x fix/y
  [ "$status" -eq 0 ]
  FAKE_OPENED=$'a\na' ws new a feat/x fix/y
  [ "$status" -eq 0 ]
  [[ "$output" == *$'feat/x\t'*$'\treused'* ]]
  [[ "$output" == *$'fix/y\t'*$'\treused'* ]]
  [[ "$output" != *created* ]]
  [ "$(git -C "$PROJ/one" worktree list | wc -l)" -eq 3 ]
  [ "$(grep -c 'set end of thePlan' "$OSA_SCRIPT")" -eq 2 ]
  [ "$(grep -cxF '**/.claude/worktrees/' "$PROJ/one/.git/info/exclude")" -eq 1 ]
}

@test "new branches: a branch checked out in the main checkout is refused, nothing created" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  ws new a feat/x main
  [ "$status" -ne 0 ]
  [[ "$output" == *"'main' is already checked out at "*"/one"* ]]
  [ ! -e "$PROJ/one/.claude/worktrees" ]
  [ ! -s "$OSA_LOG" ]
}

@test "new branches: other worktree on the path, a bad name and a duplicate are refused" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  git -C "$PROJ/one" worktree add -q -b other "$PROJ/one/.claude/worktrees/feat-x" >/dev/null 2>&1
  ws new a feat/x
  [ "$status" -ne 0 ]
  [[ "$output" == *"exists on branch other"* ]]
  ws new a bad..name
  [ "$status" -ne 0 ]
  [[ "$output" == *"'bad..name' is not a branch name"* ]]
  ws new a fix/y fix/y
  [ "$status" -ne 0 ]
  [[ "$output" == *"'fix/y' given twice"* ]]
  [ ! -e "$PROJ/one/.claude/worktrees/fix-y" ]
  [ "$(git -C "$PROJ/one" worktree list | wc -l)" -eq 2 ]
  [ ! -s "$OSA_LOG" ]
}

@test "new branches: two branches that slug to one worktree directory are refused, nothing created" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  ws new a a/b a-b
  [ "$status" -ne 0 ]
  [[ "$output" == *"'a/b' and 'a-b' would share the worktree directory a-b"* ]]
  [ ! -e "$PROJ/one/.claude/worktrees" ]
  [ ! -s "$OSA_LOG" ]
}

@test "new branches: a directory that is not a repository top is refused" {
  entry a dir "$PROJ/two"
  ws new a feat/x
  [ "$status" -ne 0 ]
  [[ "$output" == *"not the top of a git work tree"* ]]
  [ ! -s "$OSA_LOG" ]
}

@test "new branches: the base is HEAD without origin/HEAD, origin/HEAD with one" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  FAKE_OPENED=a ws new a feat/x
  [ "$status" -eq 0 ]
  [ "$(git -C "$PROJ/one/.claude/worktrees/feat-x" rev-parse HEAD)" = "$(git -C "$PROJ/one" rev-parse HEAD)" ]
  # A remote whose HEAD is behind the local one: the new branch must start there.
  git -C "$PROJ/one" remote add origin "$PROJ/one"
  git -C "$PROJ/one" fetch -q origin
  git -C "$PROJ/one" remote set-head origin -a >/dev/null
  git -C "$PROJ/one" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m later
  FAKE_OPENED=a ws new a fix/y
  [ "$status" -eq 0 ]
  [ "$(git -C "$PROJ/one/.claude/worktrees/fix-y" rev-parse HEAD)" = "$(git -C "$PROJ/one" rev-parse origin/HEAD)" ]
  [ "$(git -C "$PROJ/one/.claude/worktrees/fix-y" rev-parse HEAD)" != "$(git -C "$PROJ/one" rev-parse HEAD)" ]
}

# --- Alfred -----------------------------------------------------------------

@test "alfred: emits one item per group with a stable order" {
  entry a dir "$PROJ/one"; entry a window zeta
  entry b dir "$PROJ/two"; entry b window alpha
  ws alfred
  [ "$status" -eq 0 ]
  # skipknowledge keeps config order instead of letting Alfred reorder.
  [[ "$output" == *'"skipknowledge":true'* ]]
  [[ "$output" == *'"uid":"zeta"'* ]]
  [[ "$output" == *'"arg":"alpha"'* ]]
  # zeta is configured first and must stay first
  [[ "${output%%alpha*}" == *zeta* ]]
}

@test "alfred-install: warns when no Alfred app is installed, and not when one is" {
  mkdir -p "$BATS_TEST_TMPDIR/Applications"
  WORKTABS_APPLICATIONS="$BATS_TEST_TMPDIR/Applications" ws alfred-install "$BATS_TEST_DIRNAME/../alfred/worktabs"
  [[ "$output" == *"Alfred does not appear to be installed"* ]]
  mkdir -p "$BATS_TEST_TMPDIR/Applications/Alfred.app"
  WORKTABS_APPLICATIONS="$BATS_TEST_TMPDIR/Applications" ws alfred-install "$BATS_TEST_DIRNAME/../alfred/worktabs"
  [[ "$output" != *"Alfred does not appear to be installed"* ]]
}

@test "alfred: output is valid JSON" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"
  ws alfred
  run python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert len(d["items"])==2; print("ok")' "$output"
  [ "$status" -eq 0 ]
  [ "$output" = ok ]
}

@test "alfred: no entries at all still emits valid, empty JSON" {
  ws alfred
  run python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["items"]==[]; print("ok")' "$output"
  [ "$status" -eq 0 ]
}

@test "alfred: the subtitle distinguishes open from unopened groups" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  ws alfred
  [[ "$output" == *"none open yet"* ]]
  FAKE_MARKS=$'a\nb' ws alfred
  [[ "$output" == *"all 2 open"* ]]
  FAKE_MARKS="a" ws alfred
  [[ "$output" == *"1 of 2 open"* ]]
}

# --- the AutoLaunch trigger -------------------------------------------------

@test "install: writes the profile and starts nothing at launch" {
  entry a dir "$PROJ/one"
  ws install
  [ "$status" -eq 0 ]
  [ -f "$ITERM_PROFILES/workspace.json" ]
  # The whole point of the change: no launch trigger is created.
  [ ! -e "$ITERM_SCRIPTS/AutoLaunch.scpt" ]
  [[ "$output" == *"nothing runs at launch"* ]]
}

@test "install: clears an AutoLaunch script a previous version installed" {
  # Upgrading a machine must stop the old behaviour, or every iTerm2 launch
  # keeps reopening the set with nothing in the repo to explain why.
  mkdir -p "$ITERM_SCRIPTS"
  printf 'do shell script "nohup /somewhere/workspace start &"\n' \
    > "$ITERM_SCRIPTS/AutoLaunch.scpt"
  ws install
  [ "$status" -eq 0 ]
  [ ! -e "$ITERM_SCRIPTS/AutoLaunch.scpt" ]
  [[ "$output" == *"removed the launch trigger"* ]]
}

@test "install: leaves an AutoLaunch script it did not write alone" {
  mkdir -p "$ITERM_SCRIPTS"
  printf 'display dialog "someone else"\n' > "$ITERM_SCRIPTS/AutoLaunch.scpt"
  ws install
  [ "$status" -eq 0 ]
  [[ "$output" == *"not written by worktabs"* ]]
  [[ "$(cat "$ITERM_SCRIPTS/AutoLaunch.scpt")" == *"someone else"* ]]
}

@test "uninstall: removes ours and refuses to remove somebody else's" {
  ws install
  [ -f "$ITERM_PROFILES/workspace.json" ]
  mkdir -p "$ITERM_SCRIPTS"
  printf 'do shell script "nohup /somewhere/workspace start &"\n' \
    > "$ITERM_SCRIPTS/AutoLaunch.scpt"
  ws uninstall
  [ ! -f "$ITERM_PROFILES/workspace.json" ]
  [ ! -f "$ITERM_SCRIPTS/AutoLaunch.scpt" ]

  printf 'display dialog "someone else"\n' > "$ITERM_SCRIPTS/AutoLaunch.scpt"
  ws uninstall
  [ "$status" -ne 0 ]
  [ -f "$ITERM_SCRIPTS/AutoLaunch.scpt" ]
}

@test "status: reports no trigger, a stale one, and each entry open or closed" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  ws status
  [[ "$output" == *"trigger:  none"* ]]
  FAKE_MARKS="a" ws status
  [[ "$output" == *"a"*"[open]"* ]]
  [[ "$output" == *"b"*"[closed]"* ]]
  # A leftover from an older version is called out, since it still fires.
  mkdir -p "$ITERM_SCRIPTS"
  printf 'do shell script "nohup /somewhere/workspace start &"\n' \
    > "$ITERM_SCRIPTS/AutoLaunch.scpt"
  ws status
  [[ "$output" == *"trigger:  STALE"* ]]
}

@test "status: nothing configured is stated, not an empty table" {
  ws status
  [ "$status" -eq 0 ]
  [[ "$output" == *"none configured"* ]]
}

@test "status: lists each entry's worktrees with branch, open only where a tab stands in it" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"
  FAKE_OPENED=$'a\na' ws new a feat/x fix/y
  mkdir -p "$PROJ/one/.claude/worktrees/stray"
  FAKE_MARKS=$'a\t'"$PROJ/one/.claude/worktrees/feat-x"$'\na\t' ws status
  [ "$status" -eq 0 ]
  [[ "$output" == *"worktrees:"* ]]
  [[ "$output" == *"a "*"feat-x "*"feat/x [open]"* ]]
  [[ "$output" == *"a "*"fix-y "*"fix/y [closed]"* ]]
  [[ "$output" == *"a "*"stray "*"(not a worktree)"* ]]
  # The entry itself is open (first field), and the listing removed nothing.
  [[ "$output" == *"grp"*"a"*"[open]"* ]]
  [ -d "$PROJ/one/.claude/worktrees/stray" ]
  # Entry b has no worktrees directory: only its table row.
  [ "$(printf '%s\n' "$output" | grep -c '^  b ')" -eq 1 ]
}

@test "status: no worktrees directory means no worktrees block" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  ws status
  [ "$status" -eq 0 ]
  [[ "$output" != *"worktrees:"* ]]
}

@test "new branches: the worktree path is set on the session; plain new and start leave it unset" {
  repo "$PROJ/one"; entry a dir "$PROJ/one"
  FAKE_OPENED=a ws new a feat/x
  grep -q 'user.workspaceWorktree' "$OSA_SCRIPT"
  grep -q "set end of thePlan to {\"a\", \"a\", \"a @feat-x\", .*, \".*/.claude/worktrees/feat-x\"}" "$OSA_SCRIPT"
  FAKE_OPENED=a ws new a
  [ "$(grep -c 'worktrees/' "$OSA_SCRIPT")" -eq 0 ]
}

@test "groups: a mark with a worktree path still counts its entry open" {
  entry a dir "$PROJ/one"; entry a window grp
  FAKE_MARKS=$'a\t/some/worktree' ws groups
  [ "$output" = $'grp\t1\t1' ]
}

# --- portability ------------------------------------------------------------

@test "read-only commands work off macOS; the ones that drive iTerm2 refuse" {
  entry a dir "$PROJ/one"
  FAKE_OS=Linux ws plan
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'a$'\t'ok* ]]
  FAKE_OS=Linux ws alfred
  [ "$status" -eq 0 ]
  FAKE_OS=Linux ws start
  [ "$status" -ne 0 ]
  [[ "$output" == *"needs macOS"* ]]
  FAKE_OS=Linux ws install
  [ "$status" -ne 0 ]
}

@test "an unknown command and no command at all both explain themselves" {
  ws
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage: worktabs"* ]]
  ws bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown command 'bogus'"* ]]
}

# --- the dedicated iTerm2 profile ---------------------------------------------

@test "script: tabs are created with the worktabs profile, falling back if absent" {
  entry a dir "$PROJ/one"
  ws script
  [ "$status" -eq 0 ]
  # Ownership is set by the same command that creates the session, not a step
  # after it, so there is no instant where the tab exists untagged.
  [[ "$output" == *'create window with profile "Workspace"'* ]]
  [[ "$output" == *'create tab with profile "Workspace"'* ]]
  # …but a machine that never ran `install` must still get its tabs.
  [[ "$output" == *"create window with default profile"* ]]
  [[ "$output" == *"create tab with default profile"* ]]
}

@test "script: WORKTABS_PROFILE renames the profile everywhere it is used" {
  entry a dir "$PROJ/one"
  WORKTABS_PROFILE=Scratch ws script
  [ "$status" -eq 0 ]
  [[ "$output" == *'create window with profile "Scratch"'* ]]
  [[ "$output" == *'is "Scratch" then'* ]]
  [[ "$output" != *'"Workspace"'* ]]
}

@test "script: iTerm2 is never activated" {
  entry a dir "$PROJ/one"
  ws script
  [ "$status" -eq 0 ]
  [[ "$output" != *activate* ]]
}

@test "script: the operator's session is remembered before each create and selected again straight after" {
  entry a dir "$PROJ/one"
  ws script
  [ "$status" -eq 0 ]
  # The body of the script, below the handlers: remember, create (window, tab),
  # reselect, then type. Line numbers of the first of each.
  body=$(printf '%s\n' "$output" | sed -n '/^tell application "iTerm2"$/,$p' | tail -n +2)
  line() { printf '%s\n' "$body" | grep -n -m1 -- "$1" | cut -d: -f1; }
  remember=$(line 'my frontSession()')
  win=$(line 'create window')
  tabc=$(line 'create tab')
  reselect=$(line 'my reselectSession(frontId)')
  typed=$(line 'my typeWhenReady(')
  [ -n "$remember" ] && [ -n "$reselect" ] && [ -n "$typed" ]
  [ "$remember" -lt "$win" ]
  [ "$remember" -lt "$tabc" ]
  # Both creates sit between remembering and reselecting, which precedes typing.
  [ "$win" -lt "$reselect" ]
  [ "$tabc" -lt "$reselect" ]
  [ "$reselect" -lt "$typed" ]
  # One remember and one reselect per create site, not per script.
  [ "$(printf '%s\n' "$body" | grep -c 'my frontSession()')" -eq 1 ]
  # `select` of a window is what keeps it in front, and nothing activates the app.
  [[ "$output" == *"select w"* ]]
}

@test "script: nothing is typed outside the handler that waits for the shell" {
  entry a dir "$PROJ/one"
  ws script
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'write text')" -eq 1 ]
  # Within that handler the write comes after both readiness checks.
  p=$(printf '%s\n' "$output" | grep -n 'is at shell prompt' | cut -d: -f1)
  f=$(printf '%s\n' "$output" | grep -n 'ps -t' | cut -d: -f1)
  w=$(printf '%s\n' "$output" | grep -n 'write text' | cut -d: -f1)
  [ "$p" -lt "$f" ] && [ "$f" -lt "$w" ]
  # `if ready then` guards it, and a timeout answers false, which the script reports.
  [[ "$output" == *"if ready then"* ]]
  [[ "$output" == *"if not (my typeWhenReady(sid, c, 50)) then set end of unready to n"* ]]
}

@test "script: the tty fallback accepts the padding macOS ps puts after the shell name" {
  entry a dir "$PROJ/one"
  ws script
  pat=$(printf '%s\n' "$output" | sed -n "s/.*grep -Eq '\\(.*\\)'\"\$/\\1/p")
  [ -n "$pat" ]
  printf 'Ss+  zsh             \n' | grep -Eq "$pat"
  printf 'S+   -zsh\n' | grep -Eq "$pat"
  ! printf 'S    zsh             \n' | grep -Eq "$pat" || { echo "accepted a shell not in the foreground"; false; }
  ! printf 'S+   vim             \n' | grep -Eq "$pat" || { echo "accepted a non-shell"; false; }
}

@test "start: an entry whose shell never came up is named on stderr and nothing else changes" {
  entry a dir "$PROJ/one"; entry a window grp
  entry b dir "$PROJ/two"; entry b window grp
  FAKE_UNREADY="a" FAKE_OPENED="$(printf 'a\nb')" ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"worktabs: a: its tab's shell was not ready after 10 s; typed nothing"* ]]
  [[ "$output" != *"b: its tab's shell"* ]]
  [[ "$output" == *"opened b -> window grp"* ]]
}

@test "start: warns about tabs carrying the profile but no tag" {
  entry a dir "$PROJ/one"
  FAKE_ORPHANS=2 FAKE_OPENED="a" ws start
  [ "$status" -eq 0 ]
  # An interrupted run leaves a tab that can never be reused. Today that was
  # silent and the next run simply opened a duplicate beside it.
  [[ "$output" == *"2 tab(s)"* ]]
  [[ "$output" == *"interrupted"* ]]
  [[ "$output" == *"opened a"* ]]
}

@test "start: says nothing about orphans when there are none" {
  entry a dir "$PROJ/one"
  FAKE_ORPHANS=0 FAKE_OPENED="a" ws start
  [ "$status" -eq 0 ]
  [[ "$output" != *"interrupted"* ]]
  [[ "$output" == *"opened a"* ]]
}

@test "start: the orphan count is never mistaken for an opened entry" {
  entry a dir "$PROJ/one"
  FAKE_ORPHANS=1 FAKE_OPENED="" ws start
  [ "$status" -eq 0 ]
  [[ "$output" == *"everything already open"* ]]
  [[ "$output" != *"opened orphans"* ]]
}

@test "install: writes a dynamic profile that inherits Default" {
  entry a dir "$PROJ/one"
  ws install
  [ "$status" -eq 0 ]
  prof="$ITERM_PROFILES/workspace.json"
  [ -f "$prof" ]
  run python3 -c "import json,sys; d=json.load(open(sys.argv[1]))['Profiles'][0]; print(d['Name'], d['Dynamic Profile Parent Name'], d['Guid'])" "$prof"
  [ "$status" -eq 0 ]
  # Inherited, not copied: it cannot drift from Default the way a duplicate would.
  [[ "$output" == "Workspace Default workspace-launcher-profile" ]]
}

@test "install: reinstalling keeps one profile rather than adding another" {
  entry a dir "$PROJ/one"
  ws install
  first=$(cat "$ITERM_PROFILES/workspace.json")
  ws install
  [ "$status" -eq 0 ]
  [ "$(ls "$ITERM_PROFILES" | wc -l | tr -d ' ')" = 1 ]
  [ "$(cat "$ITERM_PROFILES/workspace.json")" = "$first" ]
}

@test "uninstall: removes the profile along with the trigger" {
  entry a dir "$PROJ/one"
  ws install
  [ -f "$ITERM_PROFILES/workspace.json" ]
  ws uninstall
  [ "$status" -eq 0 ]
  [ ! -f "$ITERM_PROFILES/workspace.json" ]
}

@test "status: reports whether the profile is installed" {
  entry a dir "$PROJ/one"
  ws status
  [[ "$output" == *"profile:"*"not installed"* ]]
  ws install
  ws status
  [ "$status" -eq 0 ]
  [[ "$output" == *"profile:"*"Workspace"* ]]
  [[ "$output" != *"not installed"* ]]
}

@test "script: the generated AppleScript is emitted without running anything" {
  entry a dir "$PROJ/one"
  ws script
  [ "$status" -eq 0 ]
  # The AppleScript is built with an unquoted heredoc, so a backtick or a $(…)
  # anywhere in it — a comment included — is command substitution: the shell
  # runs it and drops the output into the script. A prose backtick around a
  # command name did exactly that.
  [[ "$output" != *"command not found"* ]]
  [[ "$output" != *'`'* ]]
  [[ "$output" == *'"worktabs install" was never run'* ]]
}

# --- the group reaches the prompt ---------------------------------------------

@test "plan: every command exports its group so the prompt can prefix the title" {
  entry a dir "$PROJ/one"
  entry a window grp
  entry b dir "$PROJ/two"
  entry b command "run-b"
  entry b window grp
  ws plan
  [ "$status" -eq 0 ]
  # The launcher cannot set the tab title itself: precmd rewrites it at the
  # first prompt, and iTerm2's Custom Tab Title renders once at session
  # creation, before the session is tagged. Exporting is what survives.
  [[ "${lines[0]}" == *"export WORKTABS_GROUP='grp'; cd -- "* ]]
  [[ "${lines[1]}" == *"export WORKTABS_GROUP='grp'; cd -- "*"&& run-b"* ]]
}

@test "plan: a group name with a quote in it is still shell-safe" {
  entry a dir "$PROJ/one"
  entry a window "it's"
  ws plan
  [ "$status" -eq 0 ]
  [[ "$output" == *"export WORKTABS_GROUP='it'\\''s';"* ]]
}

# --- launching iTerm2 must not hand it this session's environment -----------

@test "start: launching iTerm2 strips Claude Code's session markers" {
  entry a dir "$PROJ/one"
  # `open` gives the app its own environment, and the app keeps it for its
  # whole run, so every tab would inherit these. `claude` in a session marked
  # as a child silently stops saving transcripts — and these tabs exist to
  # run claude.
  FAKE_PROCS="" CLAUDE_CODE_CHILD_SESSION=1 CLAUDE_CODE_SESSION_ID=deadbeef \
    CLAUDE_CODE_ENTRYPOINT=cli FAKE_OPENED="a" ws start
  [ "$status" -eq 0 ]
  [ -f "$OPEN_ENV" ]
  run grep -c '^CLAUDE_CODE_' "$OPEN_ENV"
  [ "$output" = 0 ]
}

@test "start: scrubbing the markers leaves the rest of the environment alone" {
  entry a dir "$PROJ/one"
  FAKE_PROCS="" CLAUDE_CODE_CHILD_SESSION=1 WORKSPACE_CANARY=keepme \
    FAKE_OPENED="a" ws start
  [ "$status" -eq 0 ]
  grep -q '^WORKSPACE_CANARY=keepme$' "$OPEN_ENV"
  grep -q '^PATH=' "$OPEN_ENV"
}
