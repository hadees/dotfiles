#!/usr/bin/env bats

# disk-room (bin/executable_disk-room, dot_local/libexec/disk-room/watch.py): the
# free-space watch. Free and total space come from DISK_ROOM_FREE_KB and
# DISK_ROOM_TOTAL_KB, the notifier and launchctl are recording stand-ins, and
# nothing here loads a real agent. All names are fixtures (see CLAUDE.md).

bats_require_minimum_version 1.5.0

setup() {
  # The real python3 is pinned before HOME is faked: an asdf shim resolves
  # relative to $HOME and exits 126 under a fake one (CLAUDE.md, "Running tests").
  REAL_PY="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || skip "python3 not installed"
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  DR="$ROOT/bin/executable_disk-room"
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  STATE="$XDG_STATE_HOME/disk-room"
  mkdir -p "$HOME" "$BATS_TEST_TMPDIR/bin"
  cd "$BATS_TEST_TMPDIR"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  : > "$GIT_CONFIG_GLOBAL"
  unset UV_CACHE_DIR XDG_CACHE_HOME DISK_ROOM_FREE_KB DISK_ROOM_TOTAL_KB
  export DISK_ROOM_PYTHON="$REAL_PY"
  export DISK_ROOM_LIBEXEC="$ROOT/dot_local/libexec/disk-room"
  NOTIFIED="$BATS_TEST_TMPDIR/notified"
  CALLS="$BATS_TEST_TMPDIR/calls"
  : > "$CALLS"
  # The notifier records its arguments, and whether samples.tsv existed when it ran.
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s"\nif [ -e "%s/samples.tsv" ]; then echo present > "%s.order"; else echo absent > "%s.order"; fi\n' \
    "$NOTIFIED" "$STATE" "$NOTIFIED" "$NOTIFIED" > "$BATS_TEST_TMPDIR/bin/notifier"
  chmod +x "$BATS_TEST_TMPDIR/bin/notifier"
  export DISK_ROOM_NOTIFIER="$BATS_TEST_TMPDIR/bin/notifier"
  printf '#!/bin/sh\necho "$*" >> "%s"\n[ "$1" = print ] && exit 1\nexit 0\n' "$CALLS" > "$BATS_TEST_TMPDIR/bin/launchctl-stub"
  chmod +x "$BATS_TEST_TMPDIR/bin/launchctl-stub"
  export DISK_ROOM_LAUNCHCTL="$BATS_TEST_TMPDIR/bin/launchctl-stub"
  printf '#!/bin/sh\necho "${UNAME_OUT:-Darwin}"\n' > "$BATS_TEST_TMPDIR/bin/uname"
  chmod +x "$BATS_TEST_TMPDIR/bin/uname"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  T0=1700000000
}

# kb <gigabytes>: that many GB in KB, the unit DISK_ROOM_FREE_KB takes.
kb() { echo $(($1 * 1048576)); }

# tick <epoch> <free GB> [total GB, default 1000]
tick() {
  DISK_ROOM_FREE_KB="$(kb "$2")" DISK_ROOM_TOTAL_KB="$(kb "${3:-1000}")" "$DR" tick --at "$1"
}

notices() { wc -l < "$NOTIFIED" | tr -d ' '; }

@test "first tick: one sample row of three fields, empty stdout, exit 0" {
  run -0 tick "$T0" 500
  [ -z "$output" ]
  [ "$(wc -l < "$STATE/samples.tsv" | tr -d ' ')" = 1 ]
  [ "$(awk -F'\t' '{print NF}' "$STATE/samples.tsv")" = 3 ]
  [ "$(cut -f1,2 "$STATE/samples.tsv")" = "$T0	$(kb 500)" ]
  [ ! -e "$NOTIFIED" ]
}

@test "under the floor is low: the notifier runs once with title Disk space, one sent row" {
  run -0 tick "$T0" 40
  [ "$output" = "40 GB free, under the 50 GB floor." ]
  [ "$(cat "$NOTIFIED")" = "Disk space|40 GB free, under the 50 GB floor." ]
  [ "$(cat "$STATE/notices.tsv")" = "$T0	low	sent" ]
}

@test "the default floor is 5% of the total on a small volume and 50 GB on a large one" {
  run -0 tick "$T0" 3 40
  [ -z "$output" ]
  run -0 tick "$((T0 + 300))" 1 40
  [ "$output" = "1.0 GB free, under the 2.0 GB floor." ]
  run -0 tick "$((T0 + 600))" 51 1000
  [ -z "$output" ]
  run -0 tick "$((T0 + 900))" 49 1000
  [ "$output" = "49 GB free, under the 50 GB floor." ]
}

@test "a volume under 20 GB reads in tenths, not 0 GB: 10 GB total, 0.5 GB floor" {
  run -0 tick "$T0" 3 10
  [ -z "$output" ]
  DISK_ROOM_FREE_KB=$((300 * 1024)) DISK_ROOM_TOTAL_KB="$(kb 10)" run -0 "$DR" tick --at "$((T0 + 300))"
  [ "$output" = "0.3 GB free, under the 0.5 GB floor." ]
  [ "$(tail -n1 "$NOTIFIED")" = "Disk space|0.3 GB free, under the 0.5 GB floor." ]
  DISK_ROOM_TOTAL_KB="$(kb 10)" run -0 "$DR" status
  [[ "${lines[0]}" == "disk: STALE: 0.3 GB free of 10 GB, LOW (floor 0.5 GB), last tick"* ]]
}

@test "disk-room.floor-gb sets the floor" {
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.floor-gb 200
  run -0 tick "$T0" 150
  [ "$output" = "150 GB free, under the 200 GB floor." ]
}

@test "a second low tick inside 120 minutes sends nothing, and after it sends again" {
  tick "$T0" 40 > /dev/null
  run -0 tick "$((T0 + 3600))" 40
  [ "$(notices)" = 1 ]
  run -0 tick "$((T0 + 7200))" 40
  [ "$(notices)" = 1 ]
  run -0 tick "$((T0 + 7201))" 40
  [ "$(notices)" = 2 ]
  [ "$(wc -l < "$STATE/notices.tsv" | tr -d ' ')" = 2 ]
}

@test "a low that recovers and goes low again inside 120 minutes sends at once" {
  tick "$T0" 40 > /dev/null
  run -0 tick "$((T0 + 300))" 500
  [ -z "$output" ]
  run -0 tick "$((T0 + 600))" 40
  [ "$(notices)" = 2 ]
  run -0 tick "$((T0 + 900))" 40
  [ "$(notices)" = 2 ]
}

@test "a disk hovering at the floor sends one notice in twelve ticks" {
  for i in 0 1 2 3 4 5 6 7 8 9 10 11; do
    if [ $((i % 2)) = 0 ]; then free=$(($(kb 50) - 100)); else free=$(($(kb 50) + 100)); fi
    DISK_ROOM_FREE_KB=$free DISK_ROOM_TOTAL_KB="$(kb 1000)" "$DR" tick --at "$((T0 + i * 600))" > /dev/null
  done
  [ "$(notices)" = 1 ]
}

@test "a fall that flips between falling and ok for two hours sends one notice" {
  for i in 0 1 2 3 4 5 6 7 8 9 10 11; do
    if [ $((i % 2)) = 0 ]; then free=120; else free=108; fi
    tick "$((T0 + i * 600))" "$free" > /dev/null
  done
  [ "$(notices)" = 1 ]
  [ "$(cut -f2 "$STATE/state")" = falling ]
}

@test "recovery needs the floor plus disk-room.recover-gb: 0 is the floor, a non-number is 5" {
  tick "$T0" 40 > /dev/null
  tick "$((T0 + 300))" 54 > /dev/null
  run -0 tick "$((T0 + 600))" 40
  [ "$(notices)" = 1 ]
  tick "$((T0 + 900))" 56 > /dev/null
  run -0 tick "$((T0 + 1200))" 40
  [ "$(notices)" = 2 ]
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.recover-gb 0
  tick "$((T0 + 1500))" 51 > /dev/null
  tick "$((T0 + 1800))" 40 > /dev/null
  [ "$(notices)" = 3 ]
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.recover-gb abc
  tick "$((T0 + 2100))" 54 > /dev/null
  tick "$((T0 + 2400))" 40 > /dev/null
  [ "$(notices)" = 3 ]
}

@test "a different state sends at once" {
  tick "$T0" 120 > /dev/null
  run -0 tick "$((T0 + 1800))" 108
  [[ "$output" == "Fell 12 GB in 30 min"* ]]
  [ "$(notices)" = 1 ]
  run -0 tick "$((T0 + 2100))" 40
  [ "$(notices)" = 2 ]
  [ "$(tail -n1 "$NOTIFIED")" = "Disk space|40 GB free, under the 50 GB floor." ]
}

@test "100 GB then 88 GB thirty minutes later is falling" {
  tick "$T0" 100 > /dev/null
  run -0 tick "$((T0 + 1800))" 88
  [ "$output" = "Fell 12 GB in 30 min: full in about 4 h at this rate. 88 GB free." ]
  [ "$(cat "$NOTIFIED")" = "Disk space|$output" ]
  [ "$(cut -f2 "$STATE/state")" = falling ]
}

@test "the same fall at 500 GB free is ok, and so is a fall under 10 GB" {
  tick "$T0" 500 > /dev/null
  run -0 tick "$((T0 + 1800))" 488
  [ -z "$output" ]
  tick "$((T0 + 7200))" 100 > /dev/null
  run -0 tick "$((T0 + 9000))" 92
  [ -z "$output" ]
  [ ! -e "$NOTIFIED" ]
}

@test "a fall is measured from the window's peak, seen after an earlier rise" {
  tick "$T0" 80 > /dev/null
  tick "$((T0 + 600))" 100 > /dev/null
  run -0 tick "$((T0 + 1800))" 88
  [[ "$output" == "Fell 12 GB in 20 min: full in about 2 h at this rate."* ]]
}

@test "samples older than the window are ignored" {
  tick "$T0" 100 > /dev/null
  run -0 tick "$((T0 + 7200))" 88
  [ -z "$output" ]
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.window-minutes 180
  tick "$((T0 + 7200))" 100 > /dev/null
  run -0 tick "$((T0 + 9000))" 88
  [[ "$output" == "Fell 12 GB in 30 min"* ]]
}

@test "samples.tsv stops at 300 rows" {
  mkdir -p "$STATE"
  seq 1 310 | awk -v t="$T0" -v f="$(kb 500)" '{print (t - 100000 + $1) "\t" f "\t3"}' > "$STATE/samples.tsv"
  run -0 tick "$T0" 500
  [ "$(wc -l < "$STATE/samples.tsv" | tr -d ' ')" = 300 ]
  [ "$(tail -n1 "$STATE/samples.tsv" | cut -f1)" = "$T0" ]
}

@test "disk-room.notify false writes silenced and never runs the notifier, in every spelling git reads as false" {
  for v in false False OFF off no 0 00 ''; do
    rm -rf "$STATE"
    git config --file "$GIT_CONFIG_GLOBAL" disk-room.notify "$v"
    run -0 tick "$T0" 40
    [ "$output" = "40 GB free, under the 50 GB floor." ]
    [ ! -e "$NOTIFIED" ]
    [ "$(cat "$STATE/notices.tsv")" = "$T0	low	silenced" ]
  done
}

@test "disk-room.notify true in git's spellings, a bare key, or a value that is no boolean still notifies" {
  for v in true Yes on 1 maybe; do
    rm -rf "$STATE" "$NOTIFIED"
    git config --file "$GIT_CONFIG_GLOBAL" disk-room.notify "$v"
    run -0 tick "$T0" 40
    [ "$(cat "$STATE/notices.tsv")" = "$T0	low	sent" ]
    [ "$(notices)" = 1 ]
  done
  rm -rf "$STATE" "$NOTIFIED"
  printf '[disk-room]\n\tnotify\n' > "$GIT_CONFIG_GLOBAL"
  run -0 tick "$T0" 40
  [ "$(notices)" = 1 ]
}

@test "no notifier at all writes no-notifier, exit 0" {
  unset DISK_ROOM_NOTIFIER
  mkdir -p "$BATS_TEST_TMPDIR/nobin"
  ln -s "$(command -v git)" "$BATS_TEST_TMPDIR/nobin/git"
  PATH="$BATS_TEST_TMPDIR/nobin" run -0 tick "$T0" 40
  [ "$(cat "$STATE/notices.tsv")" = "$T0	low	no-notifier" ]
}

@test "a full disk: the notifier still runs, one could-not-write line per file, exit 0" {
  : > "$BATS_TEST_TMPDIR/blocker"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/blocker/x"
  run -0 --separate-stderr tick "$T0" 40
  [ "$(cat "$NOTIFIED")" = "Disk space|40 GB free, under the 50 GB floor." ]
  [ "$(grep -c 'disk-room: could not write' <<< "$stderr")" = 3 ]
  for f in samples.tsv notices.tsv state; do grep -q "could not write $f: ENOTDIR" <<< "$stderr"; done
}

@test "a full disk with nothing to say: one could-not-write line for samples.tsv and one for state" {
  : > "$BATS_TEST_TMPDIR/blocker"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/blocker/x"
  run -0 --separate-stderr tick "$T0" 500
  [ -z "$output" ]
  [ "$(grep -c 'could not write' <<< "$stderr")" = 2 ]
}

@test "a path that cannot be measured is no sample, no notice and no fall: one stderr line, state untouched" {
  tick "$T0" 500 > /dev/null
  cp "$STATE/state" "$BATS_TEST_TMPDIR/state.before"
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.path "$BATS_TEST_TMPDIR/not-mounted"
  run -0 --separate-stderr "$DR" tick --at "$((T0 + 600))"
  [ -z "$output" ]
  [ "$stderr" = "disk-room: could not measure: ENOENT" ]
  [ ! -e "$NOTIFIED" ]
  [ "$(wc -l < "$STATE/samples.tsv" | tr -d ' ')" = 1 ]
  cmp "$STATE/state" "$BATS_TEST_TMPDIR/state.before"
}

@test "a volume with no size, or more free than size, is not a reading; a sized disk with 0 KB free is one" {
  tick "$T0" 500 > /dev/null
  DISK_ROOM_FREE_KB=0 DISK_ROOM_TOTAL_KB=0 run -0 --separate-stderr "$DR" tick --at "$((T0 + 600))"
  [ -z "$output" ]
  [ "$stderr" = "disk-room: could not measure: 0 KB free of 0 KB" ]
  DISK_ROOM_FREE_KB="$(kb 20)" DISK_ROOM_TOTAL_KB="$(kb 10)" run -0 --separate-stderr "$DR" tick --at "$((T0 + 900))"
  [ -z "$output" ]
  [ "$stderr" = "disk-room: could not measure: $(kb 20) KB free of $(kb 10) KB" ]
  [ ! -e "$NOTIFIED" ]
  [ "$(wc -l < "$STATE/samples.tsv" | tr -d ' ')" = 1 ]
  DISK_ROOM_FREE_KB=0 DISK_ROOM_TOTAL_KB="$(kb 1000)" run -0 "$DR" tick --at "$((T0 + 1200))"
  [ "$output" = "0.0 GB free, under the 50 GB floor." ]
  [ "$(notices)" = 1 ]
  [ "$(tail -n1 "$STATE/samples.tsv" | cut -f2)" = 0 ]
}

@test "status with a total nobody can measure reads ? GB, and the floor too unless disk-room.floor-gb sets it" {
  tick "$T0" 40 > /dev/null
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.path "$BATS_TEST_TMPDIR/not-mounted"
  run -0 "$DR" status
  [[ "${lines[0]}" == "disk: STALE: 40 GB free of ? GB, LOW (floor ? GB), last tick"* ]]
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.floor-gb 200
  run -0 "$DR" status
  [[ "${lines[0]}" == "disk: STALE: 40 GB free of ? GB, LOW (floor 200 GB), last tick"* ]]
}

@test "order: on the first low tick the notifier runs before samples.tsv exists" {
  run -0 tick "$T0" 40
  [ "$(cat "$NOTIFIED.order")" = absent ]
  [ -e "$STATE/samples.tsv" ]
}

@test "a state file of garbage is read as no history" {
  mkdir -p "$STATE"
  printf 'garbage \001\002 not a state\n' > "$STATE/state"
  printf 'also\tnot\ta sample\n12\n' > "$STATE/samples.tsv"
  run -0 tick "$T0" 40
  [ "$(notices)" = 1 ]
  [ "$(awk -F'\t' '{print NF}' "$STATE/state")" = 7 ]
}

@test "the uv count: three entries record 3, and UV_CACHE_DIR beats XDG_CACHE_HOME" {
  mkdir -p "$BATS_TEST_TMPDIR/uvA/environments-v2" "$BATS_TEST_TMPDIR/xdg/uv/environments-v2"
  for n in 1 2 3; do mkdir "$BATS_TEST_TMPDIR/uvA/environments-v2/alpha-0123456789abcde$n"; done
  mkdir "$BATS_TEST_TMPDIR/xdg/uv/environments-v2/beta-0123456789abcdef"
  XDG_CACHE_HOME="$BATS_TEST_TMPDIR/xdg" tick "$T0" 500
  [ "$(cut -f3 "$STATE/samples.tsv")" = 1 ]
  UV_CACHE_DIR="$BATS_TEST_TMPDIR/uvA" XDG_CACHE_HOME="$BATS_TEST_TMPDIR/xdg" tick "$((T0 + 300))" 500
  [ "$(tail -n1 "$STATE/samples.tsv" | cut -f3)" = 3 ]
}

@test "the uv count: the default is ~/.cache/uv, and an absent cache records - and status says no uv cache" {
  run -0 tick "$T0" 500
  [ "$(cut -f3 "$STATE/samples.tsv")" = "-" ]
  run -0 "$DR" status
  [ "${lines[1]}" = "uv:   no uv cache" ]
  mkdir -p "$HOME/.cache/uv/environments-v2/alpha-0123456789abcdef"
  run -0 tick "$((T0 + 300))" 500
  [ "$(tail -n1 "$STATE/samples.tsv" | cut -f3)" = 1 ]
}

@test "status with no sample says never ticked" {
  run -0 "$DR" status
  [ "${lines[0]}" = "disk: never ticked (disk-room install)" ]
  [ "${lines[1]}" = "uv:   no uv cache" ]
  [ "${#lines[@]}" = 2 ]
}

@test "status phrases: steady, LOW, FALLING, and STALE" {
  now="$(date +%s)"
  export DISK_ROOM_TOTAL_KB="$(kb 1000)"
  tick "$((now - 120))" 500 > /dev/null
  run -0 "$DR" status
  [ "${lines[0]}" = "disk: 500 GB free of 1000 GB, steady, last tick 2 min ago" ]
  [ "${#lines[@]}" = 2 ]

  tick "$((now - 60))" 40 > /dev/null
  run -0 "$DR" status
  [ "${lines[0]}" = "disk: 40 GB free of 1000 GB, LOW (floor 50 GB), last tick 1 min ago" ]

  rm -rf "$STATE"
  tick "$((now - 2400))" 100 > /dev/null
  tick "$((now - 600))" 88 > /dev/null
  run -0 "$DR" status
  [ "${lines[0]}" = "disk: 88 GB free of 1000 GB, FALLING 12 GB in 30 min, full in about 4 h, last tick 10 min ago" ]

  rm -rf "$STATE"
  tick "$((now - 1800))" 500 > /dev/null
  run -0 "$DR" status
  [ "${lines[0]}" = "disk: STALE: 500 GB free of 1000 GB, steady, last tick 30 min ago" ]
}

@test "status uv line: one sample, then the change against the oldest sample" {
  now="$(date +%s)"
  export UV_CACHE_DIR="$BATS_TEST_TMPDIR/uvB"
  mkdir -p "$UV_CACHE_DIR/environments-v2"
  for n in 1 2 3; do mkdir "$UV_CACHE_DIR/environments-v2/alpha-0123456789abcde$n"; done
  tick "$((now - 2400))" 500 > /dev/null
  run -0 "$DR" status
  [ "${lines[1]}" = "uv:   3 cached environments" ]
  for n in 4 5 6 7 8; do mkdir "$UV_CACHE_DIR/environments-v2/alpha-0123456789abcde$n"; done
  tick "$((now - 60))" 500 > /dev/null
  run -0 "$DR" status
  [ "${lines[1]}" = "uv:   8 cached environments (+5 since 40 min ago)" ]
  rm -rf "$UV_CACHE_DIR/environments-v2/alpha-0123456789abcde"[3-8]
  tick "$((now - 30))" 500 > /dev/null
  run -0 "$DR" status
  [ "${lines[1]}" = "uv:   2 cached environments (-1 since 40 min ago)" ]
}

@test "install calls enable, bootout, bootstrap, kickstart in order" {
  mkdir -p "$HOME/Library/LaunchAgents"
  : > "$HOME/Library/LaunchAgents/local.disk-room.plist"
  run -0 "$DR" install
  target="gui/$(id -u)/local.disk-room"
  [ "$(grep -v '^print' "$CALLS")" = "enable $target
bootout $target
bootstrap gui/$(id -u) $HOME/Library/LaunchAgents/local.disk-room.plist
kickstart -k $target" ]
}

@test "install with no deployed plist is exit 1 and calls no launchctl" {
  run -1 "$DR" install
  [[ "$output" == *"no $HOME/Library/LaunchAgents/local.disk-room.plist"* ]]
  [ ! -s "$CALLS" ]
}

@test "uninstall calls bootout, then disable" {
  run -0 "$DR" uninstall
  [ "$(cat "$CALLS")" = "bootout gui/$(id -u)/local.disk-room
disable gui/$(id -u)/local.disk-room" ]
}

@test "off macOS install and uninstall print one line, exit 1, and call no launchctl" {
  export UNAME_OUT=Linux
  mkdir -p "$HOME/Library/LaunchAgents"
  : > "$HOME/Library/LaunchAgents/local.disk-room.plist"
  for verb in install uninstall; do
    run -1 "$DR" "$verb"
    [ "$output" = "disk-room: the agent is macOS only; run 'disk-room tick' from your own scheduler" ]
  done
  [ ! -s "$CALLS" ]
}

@test "non-numeric config falls back to the default" {
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.floor-gb abc
  git config --file "$GIT_CONFIG_GLOBAL" disk-room.renotify-minutes -5
  run -0 tick "$T0" 40
  [ "$output" = "40 GB free, under the 50 GB floor." ]
  run -0 tick "$((T0 + 3600))" 40
  [ "$(notices)" = 1 ]
}

@test "a bad verb, no verb, or a bad argument is usage and exit 2" {
  run -2 "$DR" bogus
  run -2 "$DR"
  run -2 "$DR" tick --at soon
  run -2 "$DR" status extra
  run -2 "$DR" install extra
}

@test "no state file holds a slash, and the wrapper has no here-document" {
  tick "$T0" 40 > /dev/null
  tick "$((T0 + 1800))" 20 > /dev/null
  run -1 grep -r / "$STATE"
  run -1 grep -F '<<' "$DR"
}
