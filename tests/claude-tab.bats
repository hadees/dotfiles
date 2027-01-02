#!/usr/bin/env bats

# bin/claude-tab lists the live Claude Code sessions across every profile and
# brings the chosen one's iTerm2 tab forward. These tests drive the real script
# under a sandboxed HOME with stub ps/uname binaries and the REAL tabname, so
# the join between the two scripts (exit 1 means nogit, the format key flows
# through) is what is pinned. Sessions are registry fixtures; no window is
# ever touched. All names here are fixtures (see CLAUDE.md).

bats_require_minimum_version 1.5.0

setup() {
  # python3 is resolved to its real interpreter before HOME is sandboxed, and
  # re-exposed under a stub on PATH below: an asdf shim resolves relative to
  # $HOME and exits 126 the moment that is overridden.
  REAL_PYTHON3=''
  REAL_PYTHON3="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || REAL_PYTHON3=''
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/bin"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  unset CLAUDE_CONFIG_DIR CLAUDE_PROFILE XDG_STATE_HOME CLAUDE_TAB_TABNAME
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.work-account '~/.claude'
  git config --file "$GIT_CONFIG_GLOBAL" claude.profile.personal-account '~/.claude-personal'

  CT="$BATS_TEST_DIRNAME/../bin/executable_claude-tab"
  ln -s "$BATS_TEST_DIRNAME/../bin/executable_tabname" "$HOME/bin/tabname"

  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PYTHON3" > "$BIN/python3"
  export FAKE_OS=Darwin
  export FAKE_PROCS="iTerm2"
  # The opener of the reveal URL: logs its argument, never touches the real iTerm2.
  # FAKE_FRONT is the file the stub osascript prints for the front-tty read.
  export CLAUDE_TAB_OPEN="$BATS_TEST_TMPDIR/open" OPEN_LOG="$BATS_TEST_TMPDIR/open-log" FAKE_FRONT="$BATS_TEST_TMPDIR/front"
  : > "$OPEN_LOG"
  printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "$OPEN_LOG"\nexit "${FAKE_OPEN_EXIT:-0}"\n' > "$CLAUDE_TAB_OPEN"
  chmod +x "$CLAUDE_TAB_OPEN"
  export PS_TABLE="$BATS_TEST_TMPDIR/ps-table"
  : > "$PS_TABLE"
  cat > "$BIN/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${FAKE_OS:-Darwin}"
STUB
  # ps: `-Ao` lists process names (FAKE_PROCS); `-t <tty>` answers "stat ucomm"
  # rows from the file PS_TTY_DIR/<tty>; `-p a,b` answers from the PS_TABLE
  # file ("pid ppid tty" per line), padded the way real ps pads. A parent-walk
  # query for a pid with no row answers FAKE_OWN_TTY, the tty restore runs on.
  export PS_TTY_DIR="$BATS_TEST_TMPDIR/ps-tty"
  mkdir -p "$PS_TTY_DIR"
  # `ps eww -o command= -p <pid>` answers the file PS_ENV_DIR/<pid>, or nothing.
  export PS_ENV_DIR="$BATS_TEST_TMPDIR/ps-env"
  mkdir -p "$PS_ENV_DIR"
  cat > "$BIN/ps" <<'STUB'
#!/bin/sh
case "$*" in
  *eww*) while [ $# -gt 0 ]; do case $1 in -p) pid=$2; shift 2;; *) shift;; esac; done
         cat "$PS_ENV_DIR/$pid" 2>/dev/null; exit 0;;
  *-Ao*) for p in ${FAKE_PROCS:-}; do printf '%s\n' "$p"; done; exit 0;;
esac
fmt=3
case "$*" in *"-o ppid=,tty="*) fmt=2;; esac
while [ $# -gt 0 ]; do case $1 in -p) ids=$2; shift 2;; -t) tt=$2; shift 2;; *) shift;; esac; done
if [ -n "${tt:-}" ]; then cat "$PS_TTY_DIR/$(printf '%s' "$tt" | tr / _)" 2>/dev/null; exit 0; fi
for id in $(printf '%s' "$ids" | tr ',' ' '); do
  found=0
  while read -r pid ppid tty; do
    [ "$pid" = "$id" ] || continue
    found=1
    if [ "$fmt" = 2 ]; then printf '%5s %-7s\n' "$ppid" "$tty"
    else printf '%5s %5s %-7s\n' "$pid" "$ppid" "$tty"; fi
  done < "$PS_TABLE"
  if [ "$found" = 0 ] && [ "$fmt" = 2 ] && [ -n "${FAKE_OWN_TTY:-}" ]; then
    printf '%5s %-7s\n' 1 "$FAKE_OWN_TTY"
  fi
done
exit 0
STUB
  # osascript: logs its arguments, keeps the script it was fed, and answers by
  # which script it was (the listing, or the focus). FAKE_OSA_FAIL is the
  # Automation-denied failure.
  export OSA_LOG="$BATS_TEST_TMPDIR/osa-log" OSA_SCRIPT="$BATS_TEST_TMPDIR/osa-script"
  export OSA_ALL="$BATS_TEST_TMPDIR/osa-all"
  export RESTORE_N="$BATS_TEST_TMPDIR/restore-n" WRITE_N="$BATS_TEST_TMPDIR/write-n"
  : > "$OSA_LOG"; : > "$OSA_ALL"
  cat > "$BIN/osascript" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$OSA_LOG"
cat > "$OSA_SCRIPT"
cat "$OSA_SCRIPT" >> "$OSA_ALL"
if [ -n "${FAKE_OSA_FAIL:-}" ]; then
  echo "execution error: Not authorised to send Apple events to iTerm2. (-1743)" >&2
  exit 1
fi
if grep -q '^-- restore:' "$OSA_SCRIPT"; then
  # the n-th listing of a test is FAKE_RESTORE_TABS_<n> when set, else FAKE_RESTORE_TABS
  n=$(( $(cat "$RESTORE_N" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$RESTORE_N"
  eval "v=\${FAKE_RESTORE_TABS_$n-\${FAKE_RESTORE_TABS:-}}"
  printf '%s\n' "$v"
elif grep -q 'if not frontmost' "$OSA_SCRIPT"; then cat "$FAKE_FRONT" 2>/dev/null
elif grep -q 'return out' "$OSA_SCRIPT"; then printf '%s\n' "${FAKE_TABS:-}"
elif grep -q 'write text' "$OSA_SCRIPT"; then
  # the n-th typing of a test is FAKE_WRITE_<n> when set, else FAKE_WRITE
  n=$(( $(cat "$WRITE_N" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$WRITE_N"
  eval "v=\${FAKE_WRITE_$n-\${FAKE_WRITE-ok}}"
  printf '%s\n' "$v"
elif grep -q 'select w' "$OSA_SCRIPT"; then printf '%s\n' "${FAKE_FOCUS-ok}"
fi
exit 0
STUB
  # sleep: logs short sleeps and returns at once; the 300 s sleepers live_pid
  # starts go to the real one.
  export SLEEP_LOG="$BATS_TEST_TMPDIR/sleep-log"
  : > "$SLEEP_LOG"
  printf '#!/bin/sh\ncase "${1:-0}" in 300) exec %s 300;; esac\nprintf "%%s\\n" "$*" >> "$SLEEP_LOG"\n' "$(command -v sleep)" > "$BIN/sleep"
  chmod +x "$BIN"/*
  export PATH="$BIN:$PATH"
}

# make_session <profile dir> <pid> <cwd> [name] [status] [sessionId] [kind]
make_session() {
  mkdir -p "$1/sessions"
  printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"%s","name":"%s","status":"%s"}\n' \
    "$2" "${6:-fixture}" "$3" "${7:-interactive}" "${4:-fixture-session}" "${5:-idle}" > "$1/sessions/$2.json"
}

# make_waiting <profile dir> <pid> <cwd> <since ms or ""> <reason or "">: a waiting
# session; an empty since or reason leaves the field out of the record.
make_waiting() {
  mkdir -p "$1/sessions"
  printf '{"pid":%s,"sessionId":"w%s","cwd":"%s","kind":"interactive","status":"waiting"%s%s}\n' \
    "$2" "$2" "$3" "${4:+,\"statusUpdatedAt\":$4}" "${5:+,\"waitingFor\":\"$5\"}" > "$1/sessions/$2.json"
}

# make_repo <name> : a repo with one commit; prints its path.
make_repo() {
  r="$BATS_TEST_TMPDIR/$1"
  mkdir -p "$r"
  git -C "$r" init -q
  git -C "$r" -c user.name=Fixture -c user.email=fixture@example.com commit -q --allow-empty -m init
  printf '%s\n' "$r"
}

# make_worktree <repo path> <name> : a linked worktree under .claude/worktrees.
make_worktree() {
  git -C "$1" worktree add -q "$1/.claude/worktrees/$2" -b "$2"
}

# live_pid : sets LIVE to a pid that is alive until teardown, so each fixture
# session can have a pid of its own.
live_pid() {
  sleep 300 >/dev/null 2>&1 </dev/null 3>&- &
  LIVE=$!
  printf '%s\n' "$LIVE" >> "$BATS_TEST_TMPDIR/sleepers"
}

teardown() {
  # a file, not a variable: label_place calls live_pid inside $(...)
  [ ! -f "$BATS_TEST_TMPDIR/sleepers" ] || xargs kill < "$BATS_TEST_TMPDIR/sleepers" 2>/dev/null || true
}

# A pid that certainly was, and no longer is.
dead_pid() {
  sh -c 'exit 0' &
  d=$!
  wait "$d"
  printf '%s\n' "$d"
}

# col <n> : column n of every line of $output.
col() { printf '%s\n' "$output" | cut -f"$1"; }

@test "list finds a session in every mapped profile" {
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; pa=$LIVE; live_pid; pb=$LIVE
  make_session "$HOME/.claude" "$pa" "$a"
  make_session "$HOME/.claude-personal" "$pb" "$b"
  run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "$(col 1,2,3 | head -1)" = "$(printf '%s\tdefault\talpha' "$pa")" ]
  [ "$(col 1,2,3 | tail -1)" = "$(printf '%s\tpersonal\tbeta' "$pb")" ]
}

@test "list reads \$HOME/.claude with nothing mapped" {
  : > "$GIT_CONFIG_GLOBAL"
  a=$(make_repo alpha)
  live_pid
  make_session "$HOME/.claude" "$LIVE" "$a" one busy
  run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "$(col 2,3,5,6)" = "$(printf 'default\talpha\tbusy\tone')" ]
}

@test "a dead pid is dropped; junk files are ignored silently" {
  a=$(make_repo alpha)
  live_pid
  make_session "$HOME/.claude" "$LIVE" "$a"
  make_session "$HOME/.claude" "$(dead_pid)" "$a"
  printf 'not json' > "$HOME/.claude/sessions/9999.json"
  printf '{"pid":%s}' "$LIVE" > "$HOME/.claude/sessions/x.json"
  run --separate-stderr sh "$CT" list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ -z "$stderr" ]
}

# label_place <cwd> : "label<TAB>place" of one session standing in cwd.
label_place() {
  rm -rf "$HOME/.claude/sessions"
  live_pid
  make_session "$HOME/.claude" "$LIVE" "$1"
  run sh "$CT" list
  [ "$status" -eq 0 ]
  col 3,4
}

@test "labels come from tabname: toplevel, subdir, worktree, subdir of a worktree" {
  a=$(make_repo alpha); make_worktree "$a" wt-one
  mkdir -p "$a/src" "$a/.claude/worktrees/wt-one/src"
  [ "$(label_place "$a")" = "$(printf 'alpha\t-')" ]
  [ "$(label_place "$a/src")" = "$(printf 'alpha\tsubdir=src')" ]
  [ "$(label_place "$a/.claude/worktrees/wt-one")" = "$(printf 'alpha@wt-one\t-')" ]
  [ "$(label_place "$a/.claude/worktrees/wt-one/src")" = "$(printf 'alpha@wt-one\tsubdir=src')" ]
}

@test "tabname's worktree format flows through untouched" {
  a=$(make_repo alpha); make_worktree "$a" wt-one
  git config --global tabname.worktree-format '{repo} ⎇ {worktree}'
  [ "$(label_place "$a/.claude/worktrees/wt-one")" = "$(printf 'alpha ⎇ wt-one\t-')" ]
}

@test "outside a work tree, or a vanished cwd, is nogit with the basename" {
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  [ "$(label_place "$BATS_TEST_TMPDIR/plain")" = "$(printf 'plain\tnogit')" ]
  gone=$(make_repo gone)
  rm -rf "$HOME/.claude/sessions"; live_pid
  make_session "$HOME/.claude" "$LIVE" "$gone"
  rm -rf "$gone"
  run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "$(col 3,4)" = "$(printf 'gone\tnogit')" ]
}

@test "tabname absent: basename label, place nolabel, one warning for two rows" {
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a"
  live_pid; make_session "$HOME/.claude" "$LIVE" "$b"
  CLAUDE_TAB_TABNAME="$BATS_TEST_TMPDIR/nowhere" run --separate-stderr sh "$CT" list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "$(col 3,4 | sort -u)" = "$(printf 'alpha\tnolabel\nbeta\tnolabel')" ]
  [ "$(printf '%s\n' "$stderr" | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$stderr" == "claude-tab: tabname not found at $BATS_TEST_TMPDIR/nowhere"* ]]
}

@test "tty: the claude process's own, the parent walk, and none at all" {
  a=$(make_repo alpha)
  live_pid; p1=$LIVE; make_session "$HOME/.claude" "$p1" "$a"
  live_pid; p2=$LIVE; make_session "$HOME/.claude" "$p2" "$a"
  live_pid; p3=$LIVE; make_session "$HOME/.claude" "$p3" "$a"
  cat > "$PS_TABLE" <<EOF_TABLE
$p1 500 ttys003
$p2 501 ??
501 502 ttys004
$p3 503 ??
503 504 ??
504 1 ??
EOF_TABLE
  FAKE_PROCS="" run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p1" '$1 == p { print $7 "|" $8 }')" = "/dev/ttys003|unknown" ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p2" '$1 == p { print $7 "|" $8 }')" = "/dev/ttys004|unknown" ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p3" '$1 == p { print $7 "|" $8 }')" = "-|headless" ]
}

@test "list sorts by label then pid, and the script parses" {
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude" "$LIVE" "$b"
  live_pid; pa2=$LIVE; make_session "$HOME/.claude" "$pa2" "$a"
  live_pid; pa1=$LIVE; make_session "$HOME/.claude" "$pa1" "$a"
  run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "$(col 3 | tr '\n' ' ')" = "alpha alpha beta " ]
  [ "$(col 1 | head -2 | tr '\n' ' ')" = "$(printf '%s\n%s\n' "$pa1" "$pa2" | sort -n | tr '\n' ' ')" ]
  run sh -n "$CT"
  [ "$status" -eq 0 ]
}

@test "tabs prints iTerm2's sessions; nothing when iTerm2 is not running or off macOS" {
  export FAKE_TABS=$'42\t/dev/ttys003\talpha\n43\t/dev/ttys004\t✳ Some topic (claude)'
  run sh "$CT" tabs
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TABS" ]
  FAKE_PROCS="" run sh "$CT" tabs
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  : > "$OSA_LOG"
  FAKE_OS=Linux run sh "$CT" tabs
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -s "$OSA_LOG" ]
}

@test "tabs reports a denied Automation grant" {
  FAKE_OSA_FAIL=1 run --separate-stderr sh "$CT" tabs
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"-1743"* ]]
}

@test "list joins on tty: iterm2, other, unknown; one listing for all rows" {
  a=$(make_repo alpha)
  live_pid; p1=$LIVE; make_session "$HOME/.claude" "$p1" "$a"
  live_pid; p2=$LIVE; make_session "$HOME/.claude" "$p2" "$a"
  live_pid; p3=$LIVE; make_session "$HOME/.claude" "$p3" "$a"
  cat > "$PS_TABLE" <<EOF_TABLE
$p1 500 ttys003
$p2 501 ttys009
$p3 502 ??
502 1 ??
EOF_TABLE
  export FAKE_TABS=$'42\t/dev/ttys003\t✳ Some topic (claude)'
  run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p1" '$1 == p { print $8 "|" $9 "|" $10 }')" = "iterm2|42|✳ Some topic (claude)" ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p2" '$1 == p { print $8 "|" $9 "|" $10 }')" = "other|-|-" ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p3" '$1 == p { print $8 }')" = headless ]
  [ "$(wc -l < "$OSA_LOG" | tr -d ' ')" -eq 1 ]
  FAKE_PROCS="" run sh "$CT" list
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p1" '$1 == p { print $8 }')" = unknown ]
  FAKE_OSA_FAIL=1 run sh "$CT" list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk -F'\t' -v p="$p1" '$1 == p { print $8 }')" = unknown ]
}

# focus_session <tty> : one live session on that tty; sets PID.
focus_session() {
  a=$(make_repo alpha)
  live_pid; PID=$LIVE
  make_session "$HOME/.claude" "$PID" "$a"
  printf '%s 500 %s\n' "$PID" "${1#/dev/}" > "$PS_TABLE"
}

@test "focus selects the session, tab and window, then activates" {
  focus_session /dev/ttys003
  run sh "$CT" focus "$PID"
  [ "$status" -eq 0 ]
  grep -q 'is "/dev/ttys003"' "$OSA_SCRIPT"
  grep -q 'select s' "$OSA_SCRIPT"
  grep -q 'select t' "$OSA_SCRIPT"
  grep -q 'select w' "$OSA_SCRIPT"
  grep -q 'activate' "$OSA_SCRIPT"
}

@test "focus failures name the cause and exit 1; misuse exits 2" {
  focus_session /dev/ttys003
  run --separate-stderr sh "$CT" focus "$(dead_pid)"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "claude-tab: no live session with pid "* ]]

  : > "$PS_TABLE"
  run --separate-stderr sh "$CT" focus "$PID"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: pid $PID has no terminal (headless)" ]

  printf '%s 500 ttys003\n' "$PID" > "$PS_TABLE"
  FAKE_FOCUS="" run --separate-stderr sh "$CT" focus "$PID"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: pid $PID is on /dev/ttys003, which is not an iTerm2 tab" ]

  FAKE_PROCS="" run --separate-stderr sh "$CT" focus "$PID"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: iTerm2 is not running" ]

  : > "$OSA_LOG"
  FAKE_OSA_FAIL=1 run --separate-stderr sh "$CT" focus "$PID"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"claude-tab: osascript could not drive iTerm2 — if macOS asked for Automation permission and was denied, grant it in System Settings > Privacy & Security > Automation" ]]
  [ "$(wc -l < "$OSA_LOG" | tr -d ' ')" -eq 3 ]

  run sh "$CT" focus
  [ "$status" -eq 2 ]
  FAKE_OS=Linux run sh "$CT" focus "$PID"
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs macOS"* ]]
}

@test "focus escapes the tty into the AppleScript" {
  focus_session '/dev/ttys"3'
  run sh "$CT" focus "$PID"
  [ "$status" -eq 0 ]
  grep -qF 'is "/dev/ttys\"3"' "$OSA_SCRIPT"
}

@test "unbuilt and unknown commands fail; no command is a usage error" {
  run sh "$CT"
  [ "$status" -eq 2 ]
  run sh "$CT" bogus
  [ "$status" -eq 1 ]
}

# --- save --------------------------------------------------------------------

# tty_of <pid> <tty> : the ps table row for a session's claude process.
tty_of() { printf '%s 500 %s\n' "$1" "$2" >> "$PS_TABLE"; }

# stub_peer : a claude-peer that answers `peers` with $FAKE_PEERS.
stub_peer() {
  printf '#!/bin/sh\nprintf "%%s\\n" "${FAKE_PEERS:-}"\n' > "$BATS_TEST_TMPDIR/claude-peer"
  chmod +x "$BATS_TEST_TMPDIR/claude-peer"
  export CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/claude-peer"
}

@test "save writes live sessions in iTerm2 tab order and leaves out what cannot be resumed" {
  a=$(make_repo alpha); b=$(make_repo beta); g=$(make_repo gamma); o=$(make_repo omega)
  peer=$(make_repo peerdir)
  stub_peer
  export FAKE_PEERS="$peer	123	$a"
  live_pid; pa=$LIVE; make_session "$HOME/.claude" "$pa" "$a" na idle sid-a; tty_of "$pa" ttys001
  live_pid; pb=$LIVE; make_session "$HOME/.claude" "$pb" "$b" nb idle sid-b; tty_of "$pb" ttys002
  live_pid; pg=$LIVE; make_session "$HOME/.claude-personal" "$pg" "$g" ng idle sid-g; tty_of "$pg" ttys003
  live_pid; po=$LIVE; make_session "$HOME/.claude" "$po" "$o" no idle sid-o; tty_of "$po" ttys009
  # left out: peer, headless, non-interactive, cwd gone, bad session id
  live_pid; make_session "$HOME/.claude" "$LIVE" "$peer" np idle sid-p; tty_of "$LIVE" ttys004
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" nh idle sid-h; tty_of "$LIVE" '??'
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" nk idle sid-k sdk; tty_of "$LIVE" ttys005
  live_pid; make_session "$HOME/.claude" "$LIVE" "$BATS_TEST_TMPDIR/gone" ng2 idle sid-x; tty_of "$LIVE" ttys006
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" ni idle 'bad id'; tty_of "$LIVE" ttys007
  export FAKE_TABS=$'8\t/dev/ttys003\tg\n7\t/dev/ttys002\tb\n7\t/dev/ttys001\ta'
  f="$BATS_TEST_TMPDIR/out/saved.tsv"
  run --separate-stderr sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-tab: saved 4 sessions to $f (left out: 1 peers, 1 headless, 3 other)" ]
  [[ "$(head -1 "$f")" =~ ^'# claude-tab save '[0-9T:Z-]+' 4 sessions'$ ]]
  [ "$(tail -n +2 "$f" | cut -f2,4,6,7,8 | tr '\t' ' ')" = "sid-g gamma /dev/ttys003 iterm2 8
sid-b beta /dev/ttys002 iterm2 7
sid-a alpha /dev/ttys001 iterm2 7
sid-o omega /dev/ttys009 other -" ]
  [ "$(sed -n 2p "$f" | cut -f1,3)" = "$(printf '%s\t%s' "$HOME/.claude-personal" "$g")" ]
}

@test "save: without claude-peer nothing is a peer, whatever the worktree is called" {
  a=$(make_repo alpha); mkdir -p "$a/.claude/worktrees/peer-2"
  export CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/nowhere"
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" n1 idle sid-1; tty_of "$LIVE" ttys001
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a/.claude/worktrees/peer-2" n2 idle sid-2; tty_of "$LIVE" ttys002
  f="$BATS_TEST_TMPDIR/saved.tsv"
  run --separate-stderr sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"saved 2 sessions"* && "$stderr" == *"0 peers"* ]]
  [ "$(tail -n +2 "$f" | cut -f2 | sort | paste -sd' ' -)" = "sid-1 sid-2" ]
}

@test "save defaults to the XDG state file, rotates the old one to .prev, and works off macOS" {
  a=$(make_repo alpha)
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" n1 idle sid-1; tty_of "$LIVE" ttys001
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  FAKE_OS=Linux FAKE_PROCS="" run sh "$CT" save
  [ "$status" -eq 0 ]
  f="$XDG_STATE_HOME/claude-tab/saved.tsv"
  [ "$(tail -n +2 "$f" | cut -f2,6,7,8 | tr '\t' ' ')" = "sid-1 /dev/ttys001 - -" ]
  cp "$f" "$BATS_TEST_TMPDIR/first"
  run sh "$CT" save
  [ "$status" -eq 0 ]
  [ "$(tail -n +2 "$f.prev")" = "$(tail -n +2 "$BATS_TEST_TMPDIR/first")" ]
}

@test "save with nothing to save exits 1 and leaves the existing file byte-identical" {
  f="$BATS_TEST_TMPDIR/saved.tsv"
  printf '# claude-tab save old 1 sessions\nrow\n' > "$f"
  cp "$f" "$BATS_TEST_TMPDIR/before"
  run --separate-stderr sh "$CT" save "$f"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no sessions to save"*"$f left untouched" ]]
  cmp "$f" "$BATS_TEST_TMPDIR/before"
  [ ! -e "$f.prev" ]
}

# stub_slots : a claude-peer that answers `slots` with $FAKE_SLOTS and `peers` with
# nothing.
stub_slots() {
  cat > "$BATS_TEST_TMPDIR/claude-peer" <<'STUB'
#!/bin/sh
[ "${1-}" = slots ] && printf '%s\n' "${FAKE_SLOTS:-}"
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/claude-peer"
  export CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/claude-peer"
}

@test "save: the ninth column is the session's status, - when the record has none" {
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" na busy sid-a; tty_of "$LIVE" ttys001
  live_pid; pb=$LIVE; tty_of "$pb" ttys002
  printf '{"pid":%s,"sessionId":"sid-b","cwd":"%s","kind":"interactive","name":"nb"}\n' "$pb" "$b" > "$HOME/.claude/sessions/$pb.json"
  export FAKE_TABS=$'7\t/dev/ttys001\ta\n7\t/dev/ttys002\tb'
  f="$BATS_TEST_TMPDIR/saved.tsv"
  run sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [ "$(tail -n +2 "$f" | cut -f2,9 | tr '\t' ' ')" = "sid-a busy
sid-b -" ]
  [ "$(tail -n +2 "$f" | awk -F'\t' '{ print NF }' | sort -u)" = 9 ]
}

@test "save: running slot peers of a saved tab are noted in .peers; waiting ones, other leaders' and a missing claude-peer are not" {
  a=$(make_repo alpha); b=$(make_repo beta)
  stub_slots
  export FAKE_SLOTS="Alpha	running	$a/.claude/worktrees/alpha	11	$a	x
Beta	waiting	$a/.claude/worktrees/beta	-	$a	-
Gamma	running	$b/.claude/worktrees/gamma	12	$b	y
Delta	running	/elsewhere/wt	13	/elsewhere/leader	z"
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" na idle sid-a; tty_of "$LIVE" ttys001
  f="$BATS_TEST_TMPDIR/saved.tsv"
  run --separate-stderr sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [ "$(cat "$f.peers")" = "$(printf '%s\tAlpha' "$a")" ]
  [[ "$stderr" == "claude-tab: saved 1 sessions"*$'\n'"claude-tab: noted 1 running peers in $f.peers" ]]
  rm -f "$f.peers"
  CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/nowhere" run sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [ ! -e "$f.peers" ]
}

@test "save: no running peer leaves no .peers file, and an old one rotates to .prev" {
  a=$(make_repo alpha)
  stub_slots
  export FAKE_SLOTS="Alpha	waiting	/wt	-	$a	-"
  live_pid; make_session "$HOME/.claude" "$LIVE" "$a" na idle sid-a; tty_of "$LIVE" ttys001
  f="$BATS_TEST_TMPDIR/saved.tsv"
  printf 'old\tpeer\n' > "$f.peers"
  run --separate-stderr sh "$CT" save "$f"
  [ "$status" -eq 0 ]
  [ ! -e "$f.peers" ]
  [ "$(cat "$f.peers.prev")" = "$(printf 'old\tpeer')" ]
  [[ "$stderr" != *noted* ]]
}

# --- restore -----------------------------------------------------------------

# saved_row <profile dir> <session id> <cwd> <label> [status] : one row of $SAVED
# (eight columns, nine with a status, as old and new files are).
saved_row() {
  printf '%s\t%s\t%s\t%s\tname\t/dev/ttys099\titerm2\t7' "$1" "$2" "$3" "$4" >> "$SAVED"
  if [ -n "${5-}" ]; then printf '\t%s\n' "$5" >> "$SAVED"; else printf '\n' >> "$SAVED"; fi
}

# idle_tty <tty> [extra "stat ucomm" row] : a tty sitting at a shell prompt.
idle_tty() {
  printf 'Ss+ -zsh\n' > "$PS_TTY_DIR/$1"
  [ -z "${2-}" ] || printf '%s\n' "$2" >> "$PS_TTY_DIR/$1"
}

# restore_world : window 7 (current) holds the caller (ttys001), two empty tabs
# (ttys002, ttys007), a tab running vim (ttys003) and a two-session tab
# (ttys004, ttys005); window 8 holds one more empty tab (ttys006). Each tab sits
# in a directory of its own, in no work tree; tab_at moves one.
restore_world() {
  SAVED="$BATS_TEST_TMPDIR/saved.tsv"
  printf '# claude-tab save fixture\n' > "$SAVED"
  export FAKE_OWN_TTY=ttys001
  mkdir -p "$BATS_TEST_TMPDIR/tabdir"
  FAKE_RESTORE_TABS=''
  for row in 7:1:1:ttys001:1 7:2:1:ttys002:1 7:3:1:ttys003:1 7:4:2:ttys004:1 7:4:2:ttys005:1 7:5:1:ttys007:1 8:1:1:ttys006:0; do
    IFS=: read -r rw rt rn rtty rc <<EOF_ROW
$row
EOF_ROW
    mkdir -p "$BATS_TEST_TMPDIR/tabdir/$rtty"
    FAKE_RESTORE_TABS="$FAKE_RESTORE_TABS$(printf '%s\t%s\t%s\t/dev/%s\t%s\t%s' "$rw" "$rt" "$rn" "$rtty" "$rc" "$BATS_TEST_TMPDIR/tabdir/$rtty")"$'\n'
  done
  FAKE_RESTORE_TABS=${FAKE_RESTORE_TABS%$'\n'}
  export FAKE_RESTORE_TABS
  for t in ttys001 ttys002 ttys004 ttys005 ttys006 ttys007; do idle_tty $t; done
  idle_tty ttys003 'S+ vim'
  mkdir -p "$HOME/.claude-personal"
}

# tab_at <tty> <dir> : the directory the listing gives that tab (- for none).
tab_at() {
  FAKE_RESTORE_TABS=$(printf '%s\n' "$FAKE_RESTORE_TABS" | D=$2 awk -F'\t' -v OFS='\t' -v t="/dev/$1" '$4 == t { $6 = ENVIRON["D"] } { print }')
  export FAKE_RESTORE_TABS
}

@test "restore --dry-run fills empty tabs of the current window first, then makes new tabs" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta); c=$(make_repo gamma)
  tab_at ttys002 "$a"; tab_at ttys007 "$b"
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  saved_row "$HOME/.claude-personal" sid-b "$b" beta
  saved_row "$HOME/.claude-personal" sid-c "$c" gamma
  run --separate-stderr sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,2,3 | tr '\t' ' ')" = "fill /dev/ttys002 alpha
fill /dev/ttys007 beta
new - gamma" ]
  [ "$(col 4 | head -1)" = "cd -- '$a' && CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal' claude --resume sid-a" ]
  # a dry run asks iTerm2 for its tabs once and nothing else
  [ "$(wc -l < "$OSA_LOG" | tr -d ' ')" -eq 1 ]
}

@test "restore never uses the caller's tab, a busy tab, a shared tab or another window's tab" {
  restore_world
  for i in 1 2 3 4 5; do
    r=$(make_repo "r$i"); saved_row "$HOME/.claude-personal" "sid-$i" "$r" "r$i"
    case $i in 1) tab_at ttys002 "$r";; 2) tab_at ttys007 "$r";; esac
  done
  # a busy tab, a shared tab and another window's tab sitting in a row's directory are no use either
  tab_at ttys003 "$r"; tab_at ttys004 "$r"; tab_at ttys006 "$r"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,2 | tr '\t' ' ')" = "fill /dev/ttys002
fill /dev/ttys007
new -
new -
new -" ]
}

@test "restore --window picks the window, and counts the empty tabs it leaves in others" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys006 "$a"
  run sh "$CT" restore --dry-run --window 8 "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,2 | tr '\t' ' ' | head -1)" = "fill /dev/ttys006" ]
  # no current window and no --window: refuse, never open one
  FAKE_RESTORE_TABS=$'7\t1\t1\t/dev/ttys002\t0' run --separate-stderr sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: no iTerm2 window to restore into (open one, or pass --window)" ]
}

@test "restore skips what is live (by session id or cwd), what is gone, and a missing profile" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta); c=$(make_repo gamma); d=$(make_repo delta)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n idle sid-a
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$b" n idle other-id
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  saved_row "$HOME/.claude-personal" sid-b "$b" beta
  saved_row "$HOME/.claude-personal" sid-c "$BATS_TEST_TMPDIR/gone" gone
  saved_row "$BATS_TEST_TMPDIR/no-profile" sid-d "$d" nodir
  # live in a different profile does not count: sessions are per profile
  live_pid; make_session "$HOME/.claude" "$LIVE" "$c" n idle sid-c2
  saved_row "$HOME/.claude-personal" sid-c2 "$c" gamma
  tab_at ttys002 "$c"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ')" = "skip:live alpha
skip:live beta
skip:cwd-gone gone
skip:profile-gone nodir
fill gamma
leave -" ]
}

@test "restore: a second session saved in a live session's directory is resumed; a live one with a new id stands for one row" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n idle sid-a1
  saved_row "$HOME/.claude-personal" sid-a2 "$a" alpha-two
  saved_row "$HOME/.claude-personal" sid-a1 "$a" alpha-one
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$b" n idle after-clear
  saved_row "$HOME/.claude-personal" sid-b1 "$b" beta-one
  saved_row "$HOME/.claude-personal" sid-b2 "$b" beta-two
  tab_at ttys002 "$a"; tab_at ttys007 "$b"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ')" = "fill alpha-two
skip:live alpha-one
skip:live beta-one
fill beta-two" ]
}

@test "restore: two live sessions with new ids stand for two of three rows, and a row with no usable id for none" {
  restore_world
  a=$(make_repo alpha)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n idle new-1
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n idle new-2
  saved_row "$HOME/.claude-personal" "bad id" "$a" bad
  saved_row "$HOME/.claude-personal" - "$a" none
  for n in 1 2 3; do saved_row "$HOME/.claude-personal" sid-$n "$a" row-$n; done
  # a hand-edited line with a leading tab counts as a row in both readings of the file
  { printf '\tsid-0\t/nowhere\tx\n'; cat "$SAVED"; } > "$SAVED.new"; mv "$SAVED.new" "$SAVED"
  tab_at ttys002 "$a"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ' | grep -v '^leave' | sed 1d)" = "skip:bad-id bad
skip:bad-id none
skip:live row-1
skip:live row-2
fill row-3" ]
}

@test "restore: a hand-edited row with a leading or a doubled tab is numbered as it is read" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta)
  P="$HOME/.claude-personal"
  # the live session's row carries the stray tab; its dead sibling in the same directory is the one to resume
  live_pid; make_session "$P" "$LIVE" "$a" n idle sid-a1
  printf '\t%s\tsid-a1\t%s\talpha-one\tname\t/dev/ttys099\titerm2\t7\n' "$P" "$a" >> "$SAVED"
  saved_row "$P" sid-a2 "$a" alpha-two
  live_pid; make_session "$P" "$LIVE" "$b" n idle sid-b1
  printf '%s\t\tsid-b1\t%s\tbeta-one\tname\t/dev/ttys099\titerm2\t7\n' "$P" "$b" >> "$SAVED"
  saved_row "$P" sid-b2 "$b" beta-two
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ' | grep -v '^leave')" = "skip:live alpha-one
new alpha-two
skip:live beta-one
new beta-two" ]
}

@test "restore: a row with a leading tab still has its profile's registry read" {
  restore_world
  a=$(make_repo alpha)
  # a profile no pin names, and this its only row: live there is still live
  U="$BATS_TEST_TMPDIR/unpinned-profile"
  live_pid; make_session "$U" "$LIVE" "$a" n idle sid-a1
  printf '\t%s\tsid-a1\t%s\talpha\tname\t/dev/ttys099\titerm2\t7\n' "$U" "$a" >> "$SAVED"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ' | grep -v '^leave')" = "skip:live alpha" ]
}

@test "restore --prompt-for: the live session is told and the second one saved in its directory is resumed" {
  restore_world
  a=$(make_repo alpha)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n busy sid-a1; tty_of "$LIVE" ttys020
  saved_row "$HOME/.claude-personal" sid-a1 "$a" alpha-one busy
  saved_row "$HOME/.claude-personal" sid-a2 "$a" alpha-two busy
  tab_at ttys002 "$a"
  run sh "$CT" restore --dry-run --prompt-for sid-a1 "hello" "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,2,3 | tr '\t' ' ' | grep -v '^leave')" = "tell /dev/ttys020 alpha-one
fill /dev/ttys002 alpha-two" ]
}

@test "the typed command survives a cwd with a space and a quote" {
  restore_world
  r=$(make_repo "it's here")
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "$PWD" "$*"\n' > "$BIN/claude"
  chmod +x "$BIN/claude"
  saved_row "$HOME/.claude-personal" sid-q "$r" quoted
  tab_at ttys002 "$r"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  cmd=$(col 4 | head -1)
  run sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$output" = "$r|--resume sid-q" ]
}

@test "restore types into fills and new tabs, delays between them, and never makes a window" {
  restore_world
  for i in 1 2 3; do
    r=$(make_repo "r$i"); saved_row "$HOME/.claude-personal" "sid-$i" "$r" "r$i"
  done
  r4=$(make_repo "r\"4"); saved_row "$HOME/.claude-personal" sid-4 "$r4" r4
  tab_at ttys002 "$BATS_TEST_TMPDIR/r1"; tab_at ttys007 "$BATS_TEST_TMPDIR/r2"
  run --separate-stderr sh "$CT" restore --delay 2 "$SAVED"
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-tab: restored 2 into empty tabs, 2 in new tabs, 0 skipped; 1 empty tabs in other windows left alone; 0 empty tabs here matched no session (0 with no directory)" ]
  [ "$(grep -c 'write text' "$OSA_ALL")" -eq 4 ]
  grep -qF "write text \"cd -- '$BATS_TEST_TMPDIR/r1' && CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal' claude --resume sid-1\"" "$OSA_ALL"
  grep -qF "typeWhenReady(sid, \"cd -- '$BATS_TEST_TMPDIR/r\\\"4' &&" "$OSA_ALL"
  ! grep -q activate "$OSA_ALL" || { echo "iTerm2 was activated"; false; }
  grep -qF 'is "/dev/ttys002"' "$OSA_ALL"
  grep -qF 'is "/dev/ttys007"' "$OSA_ALL"
  [ "$(grep -c 'create tab with default profile' "$OSA_ALL")" -eq 2 ]
  [ "$(grep -c 'whose id is 7' "$OSA_ALL")" -eq 4 ]
  ! grep -q 'create window' "$OSA_ALL" || { echo "a window was created"; false; }
  [ "$(grep -cx 2 "$SLEEP_LOG")" -eq 3 ]
}

@test "restore refuses cleanly: off macOS, no iTerm2, no file, Automation denied" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  FAKE_OS=Linux run sh "$CT" restore "$SAVED"
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs macOS"* ]]
  FAKE_PROCS="" run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: iTerm2 is not running" ]
  run --separate-stderr sh "$CT" restore "$BATS_TEST_TMPDIR/missing.tsv"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "claude-tab: no saved sessions at $BATS_TEST_TMPDIR/missing.tsv"* ]]
  FAKE_OSA_FAIL=1 run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"claude-tab: osascript could not drive iTerm2 — if macOS asked for Automation permission and was denied, grant it in System Settings > Privacy & Security > Automation" ]]
  run sh "$CT" restore --bogus
  [ "$status" -eq 2 ]
}

# stub_start : a claude-peer whose `start` logs "cwd|arguments" to $PEER_LOG and
# exits with the next code of $PEER_RCS (one per line), else $FAKE_PEER_RC.
stub_start() {
  export PEER_LOG="$BATS_TEST_TMPDIR/peer-log" PEER_RCS="$BATS_TEST_TMPDIR/peer-rcs"
  : > "$PEER_LOG"; : > "$PEER_RCS"
  cat > "$BATS_TEST_TMPDIR/claude-peer" <<'STUB'
#!/bin/sh
printf '%s|%s\n' "$PWD" "$*" >> "$PEER_LOG"
if [ -s "$PEER_RCS" ]; then
  rc=$(head -1 "$PEER_RCS"); tail -n +2 "$PEER_RCS" > "$PEER_RCS.n"; mv "$PEER_RCS.n" "$PEER_RCS"; exit "$rc"
fi
exit "${FAKE_PEER_RC:-0}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/claude-peer"
  export CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/claude-peer"
}

@test "restore --prompt: a session that was not idle resumes with the prompt as one quoted argument; an idle one resumes without" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta); c=$(make_repo gamma)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha idle
  saved_row "$HOME/.claude-personal" sid-b "$b" beta busy
  saved_row "$HOME/.claude-personal" sid-c "$c" gamma -
  run sh "$CT" restore --dry-run --prompt "carry on, it's fine" "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 4 | sed -n 1p)" = "cd -- '$a' && CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal' claude --resume sid-a" ]
  [ "$(col 4 | sed -n 2p)" = "cd -- '$b' && CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal' claude --resume sid-b 'carry on, it'\\''s fine'" ]
  [[ "$(col 4 | sed -n 3p)" == *"claude --resume sid-c 'carry on, it'\\''s fine'" ]]
}

@test "restore --prompt-for: the named session gets its own text, idle or not" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha idle
  saved_row "$HOME/.claude-personal" sid-b "$b" beta busy
  run sh "$CT" restore --dry-run --prompt-for sid-a "you started this" "$SAVED"
  [ "$status" -eq 0 ]
  [[ "$(col 4 | sed -n 1p)" == *"claude --resume sid-a 'you started this'" ]]
  [[ "$(col 4 | sed -n 2p)" == *"claude --resume sid-b" ]]
  run sh "$CT" restore --dry-run --prompt "everyone" --prompt-for sid-b "you started this" "$SAVED"
  [ "$status" -eq 0 ]
  [[ "$(col 4 | sed -n 1p)" == *"claude --resume sid-a" ]]
  [[ "$(col 4 | sed -n 2p)" == *"claude --resume sid-b 'you started this'" ]]
}

@test "restore: a file without the ninth column restores as before" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  [ "$(awk -F'\t' 'END { print NF }' "$SAVED")" -eq 8 ]
  tab_at ttys002 "$a"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ' | head -1)" = "fill alpha" ]
  [ "$(col 4 | head -1)" = "cd -- '$a' && CLAUDE_SECOND_SESSION=yes CLAUDE_PROFILE='$HOME/.claude-personal' claude --resume sid-a" ]
}

@test "restore --prompt: an empty prompt or one holding a newline or tab is a usage error" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha busy
  run sh "$CT" restore --dry-run --prompt '' "$SAVED"
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --prompt $'one\ntwo' "$SAVED"
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --prompt $'one\ttwo' "$SAVED"
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --prompt-for sid-a $'one\ntwo' "$SAVED"
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --prompt-for sid-a '' "$SAVED"
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --prompt
  [ "$status" -eq 2 ]
  run sh "$CT" restore --dry-run --peer-wait x "$SAVED"
  [ "$status" -eq 2 ]
}

@test "restore: a prompt holding an apostrophe and a double quote reaches osascript intact" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-1 "$a" alpha busy
  run sh "$CT" restore --prompt "don't \"quote\"" "$SAVED"
  [ "$status" -eq 0 ]
  grep -qF "claude --resume sid-1 'don'\\\\''t \\\"quote\\\"'\"" "$OSA_ALL"
}

@test "restore: each noted peer is started with --continue and the prompt, from the leader's directory" {
  restore_world; stub_start
  a=$(make_repo alpha); b=$(make_repo beta)
  printf '%s\tAlpha\n%s\tBeta\n' "$a" "$b" > "$SAVED.peers"
  run --separate-stderr sh "$CT" restore --prompt "pick up" "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(cat "$PEER_LOG")" = "$a|start Alpha --continue -- pick up
$b|start Beta --continue -- pick up" ]
  [[ "$stderr" == *"claude-tab: peers: 2 started, 0 already running, 0 not started" ]]
  : > "$PEER_LOG"
  run sh "$CT" restore "$SAVED"
  [ "$(head -1 "$PEER_LOG")" = "$a|start Alpha --continue" ]
}

@test "restore: a pane that is not waiting yet is tried again, then counted as not started" {
  restore_world; stub_start
  a=$(make_repo alpha)
  printf '%s\tAlpha\n' "$a" > "$SAVED.peers"
  printf '4\n4\n0\n' > "$PEER_RCS"
  run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PEER_LOG" | tr -d ' ')" -eq 3 ]
  [ "$(grep -cx 2 "$SLEEP_LOG")" -eq 2 ]
  [[ "$stderr" == *"peers: 1 started, 0 already running, 0 not started" ]]
  : > "$PEER_LOG"
  FAKE_PEER_RC=4 run --separate-stderr sh "$CT" restore --peer-wait 4 "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PEER_LOG" | tr -d ' ')" -eq 3 ]
  [[ "$stderr" == *"peers: 0 started, 0 already running, 1 not started" ]]
  FAKE_PEER_RC=1 run --separate-stderr sh "$CT" restore "$SAVED"
  [[ "$stderr" == *"peers: 0 started, 0 already running, 1 not started" ]]
}

@test "restore: a leader the workgroup renamed after the shim named it is named again by the shim" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  # The shim: `explain after` says the name it would set, `after` logs the session it was given.
  export CLAUDE_TAB_SHIM="$BATS_TEST_TMPDIR/shim" SHIM_LOG="$BATS_TEST_TMPDIR/shim-log"
  printf '#!/bin/sh\ncase "$1" in explain) echo name=alpha;; after) echo "$ITERM_SESSION_ID" >> "$SHIM_LOG";; esac\n' > "$CLAUDE_TAB_SHIM"
  export CLAUDE_TAB_IT2="$BATS_TEST_TMPDIR/it2"
  printf '#!/bin/sh\necho "\\"Lead (claude)\\""\n' > "$CLAUDE_TAB_IT2"
  chmod +x "$CLAUDE_TAB_SHIM" "$CLAUDE_TAB_IT2"
  # Claude is not up until the first poll sleeps: its registry row and environment appear then.
  cat > "$BIN/sleep" <<'STUB'
#!/bin/sh
case "${1:-0}" in 300) exec /bin/sleep 300;; esac
printf '%s\n' "$*" >> "$SLEEP_LOG"
mkdir -p "$HOME/.claude-personal/sessions"
printf '{"pid":%s,"sessionId":"sid-a","cwd":"%s","kind":"interactive"}\n' "$HEAL_PID" "$HEAL_CWD" > "$HOME/.claude-personal/sessions/$HEAL_PID.json"
echo "claude ITERM_SESSION_ID=w0t0p0:GUID-A" > "$PS_ENV_DIR/$HEAL_PID"
STUB
  chmod +x "$BIN/sleep"
  # Only now: a sleeper started from the old stub dies when a shell that reads its
  # script as it runs (bash as sh) finds the file rewritten under it.
  # Another session is live in the same directory: its name is not this one's to set.
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n idle sid-other
  echo "claude ITERM_SESSION_ID=w0t0p0:GUID-OTHER" > "$PS_ENV_DIR/$LIVE"
  saved_row "$HOME/.claude-personal" sid-other "$a" other
  live_pid
  export HEAL_PID=$LIVE HEAL_CWD=$a
  run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(cat "$SHIM_LOG")" = "w0t0p0:GUID-A" ]
  [[ "$stderr" == *'claude-tab: renamed alpha back from "Lead (claude)"' ]]
}

@test "restore --no-peers and --dry-run start no peer; --dry-run lists them" {
  restore_world; stub_start
  a=$(make_repo alpha)
  printf '%s\tAlpha\n' "$a" > "$SAVED.peers"
  run --separate-stderr sh "$CT" restore --no-peers "$SAVED"
  [ "$status" -eq 0 ]
  [ ! -s "$PEER_LOG" ]
  [[ "$stderr" != *peers:* ]]
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ ! -s "$PEER_LOG" ]
  [ "$(printf '%s\n' "$output" | grep -c '^peer')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "$(printf 'peer\t-\tAlpha\t%s' "$a")" ]
  run sh "$CT" restore --dry-run --no-peers "$SAVED"
  [ "$(printf '%s\n' "$output" | grep -vc '^leave')" -eq 0 ]
}

@test "restore: a session that is still alive is not resumed, by id or by directory, and gets no prompt" {
  restore_world; stub_start
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n busy sid-a; tty_of "$LIVE" ttys020
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$b" n busy other-id; tty_of "$LIVE" ttys021
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha busy
  saved_row "$HOME/.claude-personal" sid-b "$b" beta busy
  run --separate-stderr sh "$CT" restore --prompt "carry on" "$SAVED"
  [ "$status" -eq 0 ]
  [ "$stderr" = "claude-tab: restored 0 into empty tabs, 0 in new tabs, 2 skipped; 1 empty tabs in other windows left alone; 2 empty tabs here matched no session (0 with no directory)" ]
  ! grep -q 'write text' "$OSA_ALL" || { echo "unexpected: write text"; false; }
  ! grep -q 'create tab' "$OSA_ALL" || { echo "unexpected: create tab"; false; }
}

@test "restore: a session live in a profile no pin or variable names is still not resumed, because the saved file names its directory" {
  restore_world
  a=$(make_repo alpha)
  mkdir -p "$HOME/.claude-unpinned"
  live_pid; make_session "$HOME/.claude-unpinned" "$LIVE" "$a" n busy sid-a
  saved_row "$HOME/.claude-unpinned" sid-a "$a" alpha busy
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(col 1,3 | tr '\t' ' ')" = "skip:live alpha
leave -
leave -" ]
}

@test "restore --prompt-for: a live session is told in its own tab, in whichever window, and nothing is resumed" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n busy sid-a; tty_of "$LIVE" ttys020
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$b" n busy other-id; tty_of "$LIVE" ttys021
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha busy
  saved_row "$HOME/.claude-personal" sid-b "$b" beta busy
  run --separate-stderr sh "$CT" restore --prompt-for sid-a "the run is over" "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'write text' "$OSA_ALL")" -eq 1 ]
  grep -qF 'write text "the run is over"' "$OSA_ALL"
  grep -qF 'is "/dev/ttys020"' "$OSA_ALL"
  ! grep -q 'whose id is' "$OSA_ALL" || { echo "unexpected: whose id is"; false; }
  ! grep -q 'create tab' "$OSA_ALL" || { echo "unexpected: create tab"; false; }
  [[ "$stderr" == *"claude-tab: told the live session alpha in its tab"* ]]
  [[ "$stderr" == *"2 skipped"* ]]
}

@test "restore: a peer whose slot is already running is counted as already running and not started again" {
  restore_world; stub_start
  a=$(make_repo alpha)
  printf '%s\tAlpha\n' "$a" > "$SAVED.peers"
  FAKE_PEER_RC=3 run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PEER_LOG" | tr -d ' ')" -eq 1 ]
  [[ "$stderr" == *"peers: 0 started, 1 already running, 0 not started" ]]
}

# pp <dir> : the physical path, as restore compares it.
pp() { (cd -- "$1" && pwd -P); }

# rows : the dry run's session rows (no leave, no peer) as "action tty label".
rows() { printf '%s\n' "$output" | grep -v '^leave' | cut -f1-3 | tr '\t' ' '; }

@test "restore: a session goes to the tab of its own directory, not the first empty one (issue 258)" {
  restore_world
  a=$(make_repo alpha); b=$(make_repo beta)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  saved_row "$HOME/.claude-personal" sid-b "$b" beta
  tab_at ttys002 "$b"; tab_at ttys007 "$a"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(rows)" = "fill /dev/ttys007 alpha
fill /dev/ttys002 beta" ]
}

@test "restore: a session with no tab of its work tree gets a new tab, and the empty tabs are listed as left alone" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(rows)" = "new - alpha" ]
  [ "$(printf '%s\n' "$output" | grep '^leave' | cut -f1,2,4 | tr '\t' ' ')" = "leave /dev/ttys002 unmatched $(pp "$BATS_TEST_TMPDIR/tabdir/ttys002")
leave /dev/ttys007 unmatched $(pp "$BATS_TEST_TMPDIR/tabdir/ttys007")" ]
}

@test "restore: a tab in a slot worktree does not take the Lead's row, nor the reverse" {
  restore_world
  a=$(make_repo alpha); make_worktree "$a" ideas
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$a/.claude/worktrees/ideas"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(rows)" = "new - alpha" ]
  [[ "$output" == *"leave"*"/dev/ttys002"*"unmatched $(pp "$a/.claude/worktrees/ideas")"* ]]
  # a row in the linked worktree, one empty tab in the main checkout
  : > "$SAVED"
  saved_row "$HOME/.claude-personal" sid-w "$a/.claude/worktrees/ideas" alpha@ideas
  tab_at ttys002 "$a"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "new - alpha@ideas" ]
  [[ "$output" == *"leave"*"/dev/ttys002"*"unmatched $(pp "$a")"* ]]
}

@test "restore: a tab whose terminal runs claude-peer is not empty, in a row's directory or not (issue 262)" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$a"
  idle_tty ttys002 'Ss+ login -pfl user -c claude-peer start ideas'
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(rows)" = "new - alpha" ]
  [[ "$output" != *"/dev/ttys002"* ]]
}

@test "restore: a tab in a subdirectory of the row's work tree is filled when no tab is at the row's directory" {
  restore_world
  a=$(make_repo alpha); make_worktree "$a" ideas
  mkdir -p "$a/sub" "$a/.claude/worktrees/ideas/sub"
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$a/sub"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 alpha" ]
  : > "$SAVED"
  saved_row "$HOME/.claude-personal" sid-w "$a/.claude/worktrees/ideas" alpha@ideas
  tab_at ttys002 "$a/.claude/worktrees/ideas/sub"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 alpha@ideas" ]
}

@test "restore: the exact directory is settled first, whatever the order of the rows" {
  restore_world
  a=$(make_repo alpha); mkdir -p "$a/sub"
  saved_row "$HOME/.claude-personal" sid-top "$a" top
  saved_row "$HOME/.claude-personal" sid-sub "$a/sub" sub
  tab_at ttys002 "$a/sub"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "new - top
fill /dev/ttys002 sub" ]
}

@test "restore: a tab reached through a symlink to the row's directory is filled" {
  restore_world
  a=$(make_repo alpha)
  ln -s "$a" "$BATS_TEST_TMPDIR/link"
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$BATS_TEST_TMPDIR/link"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 alpha" ]
}

@test "restore: a directory with a space and an apostrophe matches, exactly and by work tree, and a trailing slash too" {
  restore_world
  r=$(make_repo "it's here"); mkdir -p "$r/my sub"
  saved_row "$HOME/.claude-personal" sid-q "$r" quoted
  tab_at ttys002 "$r/"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 quoted" ]
  tab_at ttys002 "$r/my sub"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 quoted" ]
}

@test "restore: a row outside every work tree fills only a tab in exactly its directory, and a tab outside every work tree is never filled for a row elsewhere" {
  restore_world
  mkdir -p "$BATS_TEST_TMPDIR/plain/sub"
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-p "$BATS_TEST_TMPDIR/plain" plain
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$BATS_TEST_TMPDIR/plain/sub"
  tab_at ttys007 "$HOME"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "new - plain
new - alpha" ]
  tab_at ttys002 "$BATS_TEST_TMPDIR/plain"
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(rows)" = "fill /dev/ttys002 plain
new - alpha" ]
}

@test "restore: a tab whose directory is gone is left alone as no-directory, with one listing and no sleep" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 "$BATS_TEST_TMPDIR/gone-dir"
  run --separate-stderr sh "$CT" restore --delay 2 "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^-- restore:' "$OSA_ALL")" -eq 1 ]
  [ ! -s "$SLEEP_LOG" ]
  [ "$stderr" = "claude-tab: restored 0 into empty tabs, 1 in new tabs, 0 skipped; 1 empty tabs in other windows left alone; 2 empty tabs here matched no session (1 with no directory)" ]
}

@test "restore: a real run lists the tabs again while an empty tab has no directory, three listings at most" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys002 -
  export FAKE_RESTORE_TABS_1=$FAKE_RESTORE_TABS
  tab_at ttys002 "$a"
  export FAKE_RESTORE_TABS_2=$FAKE_RESTORE_TABS
  run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^-- restore:' "$OSA_ALL")" -eq 2 ]
  [ "$(grep -cx 1 "$SLEEP_LOG")" -eq 1 ]
  grep -qF 'is "/dev/ttys002"' "$OSA_ALL"
  [[ "$stderr" == *"claude-tab: 1 empty tabs had no directory at first; listed 2 times, 0 still have none"* ]]
  # never a path: three listings, two sleeps, the tab is no-directory and counted
  unset FAKE_RESTORE_TABS_1 FAKE_RESTORE_TABS_2
  tab_at ttys002 -
  rm -f "$RESTORE_N"; : > "$OSA_ALL"; : > "$SLEEP_LOG"
  run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^-- restore:' "$OSA_ALL")" -eq 3 ]
  [ "$(grep -cx 1 "$SLEEP_LOG")" -eq 2 ]
  [[ "$stderr" == *"listed 3 times, 1 still have none"* ]]
  [[ "$stderr" == *"2 empty tabs here matched no session (1 with no directory)" ]]
  # a dry run lists once and never waits
  rm -f "$RESTORE_N"; : > "$OSA_ALL"; : > "$SLEEP_LOG"
  run --separate-stderr sh "$CT" restore --dry-run "$SAVED"
  [ "$(grep -c '^-- restore:' "$OSA_ALL")" -eq 1 ]
  [ ! -s "$SLEEP_LOG" ]
  [[ "$output" == *"leave"*"/dev/ttys002"*"no-directory"* ]]
}

@test "restore: a listing without the path column fills nothing" {
  restore_world
  a=$(make_repo alpha)
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  FAKE_RESTORE_TABS=$(printf '%s\n' "$FAKE_RESTORE_TABS" | cut -f1-5)
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$status" -eq 0 ]
  [ "$(rows)" = "new - alpha" ]
}

@test "restore: a live row takes no tab, and a tab in its directory is left alone" {
  restore_world
  a=$(make_repo alpha)
  live_pid; make_session "$HOME/.claude-personal" "$LIVE" "$a" n busy sid-a; tty_of "$LIVE" ttys020
  saved_row "$HOME/.claude-personal" sid-a "$a" alpha busy
  tab_at ttys002 "$a"
  run sh "$CT" restore --dry-run --prompt-for sid-a "hello" "$SAVED"
  [ "$(rows)" = "tell /dev/ttys020 alpha" ]
  [[ "$output" == *"leave"*"/dev/ttys002"*"unmatched $(pp "$a")"* ]]
}

@test "restore: the listing script reads the path variable and still starts with the restore marker" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  run sh "$CT" restore --dry-run "$SAVED"
  [ "$(head -1 "$OSA_SCRIPT")" = "-- restore: window, tab, sessions in tab, tty, current, path" ]
  grep -qF 'variable named "path"' "$OSA_SCRIPT"
}

@test "restore: a real run types into the matched tabs only and prints the summary" {
  restore_world
  a=$(make_repo alpha); saved_row "$HOME/.claude-personal" sid-a "$a" alpha
  tab_at ttys007 "$a"
  run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  grep -qF 'is "/dev/ttys007"' "$OSA_ALL"
  ! grep -qF 'is "/dev/ttys002"' "$OSA_ALL" || { echo "typed into an unmatched tab"; false; }
  [ "$stderr" = "claude-tab: restored 1 into empty tabs, 0 in new tabs, 0 skipped; 1 empty tabs in other windows left alone; 1 empty tabs here matched no session (0 with no directory)" ]
}

@test "AppleScript separators are a real tab character, never the tab keyword" {
  # Inside `tell application "iTerm2"`, `tab` is iTerm2's tab class: the
  # listing came back with the literal word, and restore found no window.
  # The stubbed osascript in these tests cannot see that, so pin the source.
  ! grep -n '& tab &' "$BATS_TEST_DIRNAME/../bin/executable_claude-tab" "$BATS_TEST_DIRNAME/../bin/executable_worktabs" || { echo "the source contains a '& tab &' concatenation"; false; }
  grep -q 'set sep to (character id 9)' "$BATS_TEST_DIRNAME/../bin/executable_claude-tab"
}

@test "attention lists waiting sessions only, longest wait first, with the nine columns" {
  a=$(make_repo alpha); b=$(make_repo beta)
  live_pid; pa=$LIVE; live_pid; pb=$LIVE; live_pid; pi=$LIVE; live_pid; pu=$LIVE
  now=$(date +%s)
  make_waiting "$HOME/.claude" "$pa" "$a" $(( (now - 30) * 1000 )) "permission prompt"
  make_waiting "$HOME/.claude-personal" "$pb" "$b" $(( (now - 600) * 1000 )) "permission prompt"
  make_session "$HOME/.claude" "$pi" "$a" one idle
  make_session "$HOME/.claude" "$pu" "$a" two busy
  dead=$(dead_pid); make_waiting "$HOME/.claude" "$dead" "$a" 1 x
  printf '%s 1 ttys003\n%s 1 ttys004\n' "$pa" "$pb" > "$PS_TABLE"
  export FAKE_TABS=$'42\t/dev/ttys003\talpha'
  run sh "$CT" attention
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "$(printf '%s\n' "${lines[0]}" | awk -F'\t' '{ print NF }')" -eq 9 ]
  [ "$(col 1,2,3,5,6,7 | head -1)" = "$(printf '%s\tpersonal\tbeta\tpermission prompt\t/dev/ttys004\tother' "$pb")" ]
  [ "$(col 1,2,3,5,6,7 | tail -1)" = "$(printf '%s\tdefault\talpha\tpermission prompt\t/dev/ttys003\titerm2' "$pa")" ]
  [ "$(col 4 | head -1)" -ge 600 ]
  [ "$(col 4 | tail -1)" -ge 30 ]
  [ "$(col 4 | tail -1)" -lt 600 ]
  [ "$(col 9 | head -1)" = "$b" ]
}

@test "attention: nobody waiting is empty and exit 0; a missing time is 0 and a missing reason -" {
  a=$(make_repo alpha)
  live_pid
  make_session "$HOME/.claude" "$LIVE" "$a" one idle
  run sh "$CT" attention
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  live_pid
  make_waiting "$HOME/.claude" "$LIVE" "$a" "" ""
  run sh "$CT" attention
  [ "$status" -eq 0 ]
  [ "$(col 4)" = 0 ]
  [ "$(col 5)" = - ]
}

@test "attention takes the guid from the environment line, - without one, and keeps it for a buried peer" {
  a=$(make_repo alpha)
  live_pid; pa=$LIVE; live_pid; pb=$LIVE
  make_waiting "$HOME/.claude" "$pa" "$a" 5000 "permission prompt"
  make_waiting "$HOME/.claude" "$pb" "$a" 9000 "permission prompt"
  printf '%s 1 ttys003\n%s 1 ttys004\n' "$pa" "$pb" > "$PS_TABLE"
  printf 'claude --flag HOME=/x ITERM_SESSION_ID=w0t1p0:ABCD-1234:5 TERM=xterm\n' > "$PS_ENV_DIR/$pa"
  export FAKE_TABS=$'42\t/dev/ttys999\telsewhere'
  run sh "$CT" attention
  [ "$status" -eq 0 ]
  [ "$(col 7 | sort -u)" = other ]
  [ "$(col 1,8 | grep "^$pa")" = "$(printf '%s\tABCD-1234:5' "$pa")" ]
  [ "$(col 1,8 | grep "^$pb")" = "$(printf '%s\t-' "$pb")" ]
}

@test "attention works off macOS: where is unknown and guid -" {
  a=$(make_repo alpha)
  live_pid
  make_waiting "$HOME/.claude" "$LIVE" "$a" 5000 "permission prompt"
  printf '%s 1 ttys003\n' "$LIVE" > "$PS_TABLE"
  FAKE_OS=Linux run sh "$CT" attention
  [ "$status" -eq 0 ]
  [ "$(col 7,8)" = "$(printf 'unknown\t-')" ]
}

# stub_it2 <exit status> : an `it2` that logs its arguments and the cookie it was given.
stub_it2() {
  export CLAUDE_TAB_IT2="$BATS_TEST_TMPDIR/it2" IT2_LOG="$BATS_TEST_TMPDIR/it2-log"
  : > "$IT2_LOG"
  printf '#!/bin/sh\nprintf "%%s|%%s:%%s\\n" "$*" "${ITERM2_COOKIE-}" "${ITERM2_KEY-}" >> "$IT2_LOG"\nexit %s\n' "$1" > "$CLAUDE_TAB_IT2"
  chmod +x "$CLAUDE_TAB_IT2"
}

# stub_group_peer <leader dir> <member dir>... : a claude-peer that answers `claim`
# with that leader and `peers` with those members.
stub_group_peer() {
  export CLAUDE_TAB_PEER="$BATS_TEST_TMPDIR/claude-peer"
  {
    printf '#!/bin/sh\ncase "$1" in\n'
    printf '  claim) printf "pid\\t1\\nleader\\t%s\\n";;\n' "$1"
    shift
    printf '  peers) '
    for m in "$@"; do printf 'printf "%%s\\t1\\tL\\tAlpha\\n" "%s"; ' "$m"; done
    printf ';;\nesac\n'
  } > "$CLAUDE_TAB_PEER"
  chmod +x "$CLAUDE_TAB_PEER"
}

# buried_peer : a lead (tty ttys003) and its waiting peer (ttys004) in two repos;
# sets LEAD, PEERDIR, PL, PB. Only the lead's tty is in iTerm2's listing.
buried_peer() {
  LEAD=$(make_repo lead); PEERDIR=$(make_repo peerdir)
  live_pid; PL=$LIVE; live_pid; PB=$LIVE
  make_session "$HOME/.claude" "$PL" "$LEAD" lead busy
  make_waiting "$HOME/.claude" "$PB" "$PEERDIR" $(( ($(date +%s) - 90) * 1000 )) "permission prompt"
  printf '%s 1 ttys003\n%s 1 ttys004\n' "$PL" "$PB" > "$PS_TABLE"
  printf 'claude ITERM_SESSION_ID=w0t0p1:GUID-PEER\n' > "$PS_ENV_DIR/$PB"
  export FAKE_TABS=$'42\t/dev/ttys003\tlead'
}

@test "next: a visible session is focused by its tab, never through it2" {
  a=$(make_repo alpha); live_pid
  make_waiting "$HOME/.claude" "$LIVE" "$a" $(( ($(date +%s) - 90) * 1000 )) "permission prompt"
  printf '%s 1 ttys003\n' "$LIVE" > "$PS_TABLE"
  export FAKE_TABS=$'42\t/dev/ttys003\talpha'
  stub_it2 0
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^"alpha: permission prompt, waiting "[0-9]+[smhd]$ ]]
  grep -q 'is "/dev/ttys003"' "$OSA_SCRIPT"
  [ ! -s "$IT2_LOG" ]
}

@test "next --dry-run prints label, where and guid and focuses nothing" {
  buried_peer; stub_it2 0
  : > "$OSA_ALL"
  run sh "$CT" next --dry-run
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'peerdir\tother\tGUID-PEER')" ]
  [ "$(grep -c 'select w' "$OSA_ALL")" -eq 0 ]
  [ ! -s "$IT2_LOG" ]
}

@test "next: a buried peer is swapped in when it2 takes it" {
  buried_peer; stub_it2 0
  : > "$OSA_ALL"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^"peerdir: permission prompt, waiting "[0-9]+[smhd]$ ]]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|:" ]]
  [ "$(grep -c 'select w' "$OSA_ALL")" -eq 0 ]
}

@test "next: when it2 refuses, a visible member of the workgroup comes forward and is named" {
  buried_peer; stub_it2 1; stub_group_peer "$LEAD" "$PEERDIR"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^"peerdir: permission prompt, waiting "[0-9]+[smhd]" (its tab is in front; pick it in the peer bar)"$ ]]
  [ "$(wc -l < "$IT2_LOG" | tr -d ' ')" -eq 1 ]
  grep -q 'is "/dev/ttys003"' "$OSA_SCRIPT"
}

@test "next: without it2 the group route still works; with no visible member it is exit 1 and one line" {
  buried_peer; stub_group_peer "$LEAD" "$PEERDIR"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$output" == *"(its tab is in front; pick it in the peer bar)" ]]
  export FAKE_TABS=$'42\t/dev/ttys999\telsewhere'
  stub_it2 1
  run --separate-stderr sh "$CT" next
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "$stderr" == "claude-tab: pid $PB is on /dev/ttys004, a buried peer, and no tab of its workgroup is in front" ]]
}

@test "next: nobody waiting is exit 3 with one line; off macOS it is exit 2" {
  a=$(make_repo alpha); live_pid
  make_session "$HOME/.claude" "$LIVE" "$a" one idle
  run --separate-stderr sh "$CT" next
  [ "$status" -eq 3 ]
  [ "$stderr" = "claude-tab: nobody is waiting" ]
  FAKE_OS=Linux run sh "$CT" next
  [ "$status" -eq 2 ]
  run sh "$CT" next --bogus
  [ "$status" -eq 2 ]
}

@test "it2 gets the API cookie only when it is newer than iTerm2's socket" {
  buried_peer; stub_it2 0
  mkdir -p "$HOME/.local/state/iterm2" "$HOME/Library/Application Support/iTerm2/private"
  ck=$HOME/.local/state/iterm2/api-cookie sock="$HOME/Library/Application Support/iTerm2/private/socket"
  printf 'COOKIE KEY\n' > "$ck"; : > "$sock"
  touch -t 202001010000 "$sock"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|COOKIE:KEY" ]]
  : > "$IT2_LOG"
  touch -t 202001010000 "$ck"; touch "$sock"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|:" ]]
}

@test "focus works for a buried peer: it2 swaps it in" {
  buried_peer; stub_it2 0
  FAKE_FOCUS="" run sh "$CT" focus "$PB"
  [ "$status" -eq 0 ]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|:" ]]
}

@test "focus: a buried peer takes the reveal URL when it brings that tty to the front, and it2 never runs" {
  buried_peer; stub_it2 0
  printf '/dev/ttys004\n' > "$FAKE_FRONT"
  FAKE_FOCUS="" run sh "$CT" focus "$PB"
  [ "$status" -eq 0 ]
  [ "$(cat "$OPEN_LOG")" = "iterm2:reveal?sessionid=x:GUID-PEER" ]
  [ ! -s "$IT2_LOG" ]
}

@test "focus: a reveal the front tty does not confirm falls to swap, then group" {
  buried_peer; stub_it2 0
  printf '/dev/ttys999\n' > "$FAKE_FRONT"
  FAKE_FOCUS="" run sh "$CT" focus "$PB"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$OPEN_LOG" | tr -d ' ')" -eq 1 ]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|:" ]]
  stub_it2 1; stub_group_peer "$LEAD" "$PEERDIR"
  run sh "$CT" next
  [ "$status" -eq 0 ]
  [[ "$output" == *"(its tab is in front; pick it in the peer bar)" ]]
  [ "$(grep -c . "$OPEN_LOG")" -eq 2 ]
}

@test "focus: an opener that fails falls through, and a visible session takes its tab without it" {
  buried_peer; stub_it2 0
  printf '/dev/ttys004\n' > "$FAKE_FRONT"
  FAKE_FOCUS="" FAKE_OPEN_EXIT=1 run sh "$CT" focus "$PB"
  [ "$status" -eq 0 ]
  [[ "$(cat "$IT2_LOG")" == "session focus GUID-PEER|:" ]]
  : > "$OPEN_LOG"
  run sh "$CT" focus "$PL"
  [ "$status" -eq 0 ]
  grep -q 'is "/dev/ttys003"' "$OSA_SCRIPT"
  [ ! -s "$OPEN_LOG" ]
}

@test "focus: a session with no guid skips the reveal URL" {
  buried_peer; stub_it2 0
  printf 'claude\n' > "$PS_ENV_DIR/$PB"
  printf '/dev/ttys004\n' > "$FAKE_FRONT"
  FAKE_FOCUS="" run sh "$CT" focus "$PB"
  [ ! -s "$OPEN_LOG" ]
}

@test "alfred: one Script Filter item per waiting session, longest first; none waiting is one invalid item" {
  a=$(make_repo alpha); b=$(make_repo beta)
  run sh "$CT" alfred
  [ "$status" -eq 0 ]
  [[ "$output" == '{"items": [{"title": "Nobody is waiting", "valid": false}]}' ]]
  live_pid; pa=$LIVE; live_pid; pb=$LIVE
  now=$(date +%s)
  make_waiting "$HOME/.claude" "$pa" "$a" $(( (now - 30) * 1000 )) "permission prompt"
  make_waiting "$HOME/.claude-personal" "$pb" "$b" $(( (now - 600) * 1000 )) "permission prompt"
  printf '%s 1 ttys003\n%s 1 ttys004\n' "$pa" "$pb" > "$PS_TABLE"
  run sh "$CT" alfred
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["items"]
assert [i["title"] for i in d] == ["beta", "alpha"], d
assert [i["uid"] for i in d] == [i["arg"] for i in d] == [sys.argv[2], sys.argv[1]], d
assert d[0]["subtitle"] == "permission prompt · waiting 10m · personal", d[0]
assert d[1]["subtitle"].startswith("permission prompt · waiting ") and d[1]["subtitle"].endswith(" · default"), d[1]
assert all(i["valid"] for i in d)
' "$pa" "$pb"
  run sh "$CT" alfred extra
  [ "$status" -eq 2 ]
}

@test "the Alfred workflow calls ~/bin/claude-tab by absolute path, wires the filter to focus and an unassigned hotkey to next" {
  run python3 -I - "$BATS_TEST_DIRNAME/../alfred/claude-tab/info.plist" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
assert p["bundleid"] == "local.claude-tab.alfred", p["bundleid"]
o = {x["uid"]: x for x in p["objects"]}
def kind(t): return [x for x in p["objects"] if x["type"] == t]
sf, = kind("alfred.workflow.input.scriptfilter")
hk, = kind("alfred.workflow.trigger.hotkey")
note, = kind("alfred.workflow.output.notification")
focus, nxt = sorted(kind("alfred.workflow.action.script"), key=lambda x: x["config"]["script"])
assert sf["config"]["script"] == '"$HOME/bin/claude-tab" alfred\n'
assert sf["config"]["keyword"] == "cn" and sf["config"]["alfredfiltersresults"] is True
assert focus["config"]["script"] == '"$HOME/bin/claude-tab" focus "$1"\n'
assert nxt["config"]["script"] == '"$HOME/bin/claude-tab" next\n'
assert sf["config"]["scriptargtype"] == focus["config"]["scriptargtype"] == 1
assert hk["config"]["hotkey"] == 0 and hk["config"]["hotmod"] == 0 and hk["config"]["hotstring"] == ""
def to(a): return {c["destinationuid"] for c in p["connections"].get(a["uid"], [])}
assert to(sf) == {focus["uid"]} and to(hk) == {nxt["uid"]} and to(nxt) == {note["uid"]}
assert set(p["connections"]) <= set(o) and set(p["uidata"]) == set(o) and len(o) == 5
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

# --- tabs that never take focus, and `reopen` ---------------------------------

# newtab_text <window id|new> <text> : the script the real code would feed
# osascript, printed without running anything.
newtab_text() {
  sed -n '/^as_string()/p; /^osa_handlers()/,/^}/p; /^newtab_script()/,/^}/p' "$CT" > "$BATS_TEST_TMPDIR/newtab-fns.sh"
  sh -c '. "$1"; newtab_script "$2" "$3"' _ "$BATS_TEST_TMPDIR/newtab-fns.sh" "$@"
}

@test "a new tab never activates iTerm2: the operator's session is remembered, then selected again right after the create" {
  run newtab_text 7 "echo hi"
  [ "$status" -eq 0 ]
  [[ "$output" != *activate* ]]
  body=$(printf '%s\n' "$output" | sed -n '/^tell application "iTerm2"$/,$p')
  line() { printf '%s\n' "$body" | grep -n -m1 -- "$1" | cut -d: -f1; }
  remember=$(line 'my frontSession()'); create=$(line 'create tab'); reselect=$(line 'my reselectSession(frontId)'); typed=$(line 'my typeWhenReady(')
  [ "$remember" -lt "$create" ]
  [ "$create" -lt "$reselect" ]
  [ "$reselect" -lt "$typed" ]
  # session, then tab, then window, as focus_script does, and nothing else is selected
  [ "$(printf '%s\n' "$output" | grep '^ *select ' | tr -d ' ' | tr '\n' ,)" = "selects,selectt,selectw," ]
}

@test "a new tab is typed into only after the session can take input, and a timeout types nothing" {
  run newtab_text 7 "echo hi"
  [ "$status" -eq 0 ]
  # the only write is inside typeWhenReady, after shell integration's check and the tty fallback
  [ "$(printf '%s\n' "$output" | grep -c 'write text')" -eq 1 ]
  p=$(printf '%s\n' "$output" | grep -n 'is at shell prompt' | cut -d: -f1)
  f=$(printf '%s\n' "$output" | grep -n 'ps -t' | cut -d: -f1)
  g=$(printf '%s\n' "$output" | grep -n 'if ready then' | cut -d: -f1)
  w=$(printf '%s\n' "$output" | grep -n 'write text' | cut -d: -f1)
  [ "$p" -lt "$f" ] && [ "$f" -lt "$g" ] && [ "$g" -lt "$w" ]
  # 50 tries of 0.2 s, and a false answer returns before the script says ok
  [[ "$output" == *"delay 0.2"* ]]
  [[ "$output" == *'if not (my typeWhenReady(sid, "echo hi", 50)) then return "notready"'* ]]
  [[ "$output" == *"set sid to (id of current session of t)"* ]]
}

@test "the tty fallback accepts the padding macOS ps puts after the shell name" {
  run newtab_text 7 "echo hi"
  pat=$(printf '%s\n' "$output" | sed -n "s/.*grep -Eq '\\(.*\\)'\"\$/\\1/p")
  [ -n "$pat" ]
  printf 'Ss+  zsh             \n' | grep -Eq "$pat"
  printf 'S+   -zsh\n' | grep -Eq "$pat"
  ! printf 'S    zsh             \n' | grep -Eq "$pat" || { echo "accepted a shell not in the foreground"; false; }
  ! printf 'S+   vim             \n' | grep -Eq "$pat" || { echo "accepted a non-shell"; false; }
}

@test "restore: a new tab whose shell never came up is said so on stderr, counted skipped, and nothing is typed into it" {
  restore_world
  r=$(make_repo r1); saved_row "$HOME/.claude-personal" sid-1 "$r" r1
  FAKE_WRITE=notready run --separate-stderr sh "$CT" restore "$SAVED"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"claude-tab: the new tab for r1 never reached a shell prompt in 10 s; typed nothing"* ]]
  [[ "$stderr" == *"restored 0 into empty tabs, 0 in new tabs, 1 skipped"* ]]
}

# reopen_world : window 7 current, one live session (with a tty) in "alive",
# and a repo "fresh" with none.
reopen_world() {
  restore_world
  alive=$(make_repo alive); fresh=$(make_repo fresh)
  live_pid
  make_session "$HOME/.claude" "$LIVE" "$alive"
  printf '%s 1 ttys010\n' "$LIVE" > "$PS_TABLE"
}

@test "reopen: a directory with a live session is skipped, the rest get a tab typed with cd and claude --continue" {
  reopen_world
  alive=$(cd "$alive" && pwd -P); fresh=$(cd "$fresh" && pwd -P)
  run --separate-stderr sh "$CT" reopen "$alive" "$fresh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s: already running\n%s: reopened' "$alive" "$fresh")" ]
  [ "$(grep -c 'create tab with default profile' "$OSA_ALL")" -eq 1 ]
  grep -qF "typeWhenReady(sid, \"cd -- '$fresh' && claude --continue\", 50)" "$OSA_ALL"
  ! grep -q activate "$OSA_ALL" || { echo "iTerm2 was activated"; false; }
  ! grep -q 'create window' "$OSA_ALL" || { echo "a window was created"; false; }
  [ "$(grep -c 'whose id is 7' "$OSA_ALL")" -eq 1 ]
}

@test "reopen: a directory reached through a symlink is the same directory, and a session with no tty does not count as running" {
  reopen_world
  ln -s "$alive" "$BATS_TEST_TMPDIR/alias"
  run sh "$CT" reopen "$BATS_TEST_TMPDIR/alias"
  [ "$status" -eq 0 ]
  [ "$output" = "$(cd "$alive" && pwd -P): already running" ]
  : > "$PS_TABLE"
  run sh "$CT" reopen "$alive"
  [ "$status" -eq 0 ]
  [ "$output" = "$(cd "$alive" && pwd -P): reopened" ]
}

@test "reopen: asking for the same directory twice opens one tab" {
  reopen_world
  p=$(cd "$fresh" && pwd -P)
  run sh "$CT" reopen "$fresh" "$fresh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s: reopened\n%s: already running' "$p" "$p")" ]
  [ "$(grep -c 'create tab with default profile' "$OSA_ALL")" -eq 1 ]
}

@test "reopen: every failure is its own line and the exit is 1, while the others still open" {
  reopen_world
  p=$(cd "$fresh" && pwd -P)
  run sh "$CT" reopen "$BATS_TEST_TMPDIR/nowhere" "$fresh"
  [ "$status" -eq 1 ]
  [ "$output" = "$(printf '%s: failed: not a directory\n%s: reopened' "$BATS_TEST_TMPDIR/nowhere" "$p")" ]
  FAKE_WRITE=notready run sh "$CT" reopen "$fresh"
  [ "$status" -eq 1 ]
  [ "$output" = "$p: failed: the new tab never reached a shell prompt in 10 s; typed nothing" ]
  FAKE_WRITE='' run sh "$CT" reopen "$fresh"
  [ "$status" -eq 1 ]
  [ "$output" = "$p: failed: iTerm2 opened no tab" ]
  FAKE_RESTORE_TABS='' run sh "$CT" reopen "$fresh"
  [ "$status" -eq 1 ]
  [[ "$output" == "$p: failed: no current iTerm2 window"* ]]
}

@test "reopen: everything already running exits 0 and opens nothing" {
  reopen_world
  run sh "$CT" reopen "$alive"
  [ "$status" -eq 0 ]
  ! grep -q 'create tab' "$OSA_ALL" || { echo "unexpected: create tab"; false; }
}

@test "reopen --window new: one new window, never activated, and the later directories go to a tab of it" {
  reopen_world
  r2=$(make_repo second)
  FAKE_WRITE="ok 9" run sh "$CT" reopen --window new "$fresh" "$r2"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'create window with default profile' "$OSA_ALL")" -eq 1 ]
  [ "$(grep -c 'create tab with default profile' "$OSA_ALL")" -eq 1 ]
  grep -q 'whose id is 9' "$OSA_ALL"
  ! grep -q activate "$OSA_ALL" || { echo "iTerm2 was activated"; false; }
}

@test "reopen --window new: a first directory whose shell never came up leaves its window for the next one" {
  reopen_world
  r2=$(make_repo second)
  FAKE_WRITE_1="notready 9" FAKE_WRITE_2="ok" run sh "$CT" reopen --window new "$fresh" "$r2"
  [ "$status" -eq 1 ]
  [[ "$output" == *"never reached a shell prompt"* ]]
  [[ "$output" == *"second: reopened"* ]]
  [ "$(grep -c 'create window with default profile' "$OSA_ALL")" -eq 1 ]
  [ "$(grep -c 'create tab with default profile' "$OSA_ALL")" -eq 1 ]
  grep -q 'whose id is 9' "$OSA_ALL"
}

@test "reopen refuses cleanly: usage, off macOS, no iTerm2" {
  reopen_world
  run sh "$CT" reopen
  [ "$status" -eq 2 ]
  run sh "$CT" reopen --window sideways "$fresh"
  [ "$status" -eq 2 ]
  run sh "$CT" reopen --bogus "$fresh"
  [ "$status" -eq 2 ]
  FAKE_OS=Linux run sh "$CT" reopen "$fresh"
  [ "$status" -eq 2 ]
  FAKE_PROCS="" run --separate-stderr sh "$CT" reopen "$fresh"
  [ "$status" -eq 1 ]
  [ "$stderr" = "claude-tab: iTerm2 is not running" ]
}
