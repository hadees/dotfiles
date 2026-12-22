#!/usr/bin/env bats

# peer-console types into a tab's Console pane and reads the result back through
# iTerm2's prompt marks. These tests drive the real script under a sandboxed HOME
# against a fake `iterm2` package: it answers variable gets, GetPrompt, ListPrompts,
# GetBuffer and SendText from a file of scripted prompt states (frames, chosen by how
# many sends there have been and how many GetPrompt calls since), logs every send,
# and records any other call in $FAKE_DIR/bad, which teardown fails on. ps, uname and
# defaults are stubs. Nothing here reaches a real iTerm2. Every session id, owner and
# directory is a fixture.

bats_require_minimum_version 1.5.0

LEAD=11111111-1111-1111-1111-111111111111
CONSOLE=22222222-2222-2222-2222-222222222222
IDEAS=33333333-3333-3333-3333-333333333333
OTHER=44444444-4444-4444-4444-444444444444

# frames: an editing prompt with nothing typed; a command running; it finished
# (exit 0, output rows 1 and 2) with a new empty prompt after it
ED='{"last":"P1","prompts":{"P1":{"state":0,"out":[0,0]}},"ids":["P1"],"screen":[]}'
RUNNING='{"last":"P1","prompts":{"P1":{"state":1,"command":"echo hi","out":[1,1]}},"ids":["P1"],"screen":["working"]}'
DONE='{"last":"P2","prompts":{"P1":{"state":2,"command":"echo hi","exit":0,"out":[1,3]},"P2":{"state":0,"out":[3,3],"pstart":3}},"ids":["P1","P2"],"screen":[]}'
FAILED='{"last":"P2","prompts":{"P1":{"state":2,"command":"false","exit":3,"out":[1,1]},"P2":{"state":0,"out":[1,1],"pstart":1}},"ids":["P1","P2"],"screen":[]}'
TYPED='{"last":"P1","prompts":{"P1":{"state":0,"command":"ls","out":[0,0]}},"ids":["P1"],"screen":[]}'

setup() {
  REAL_PYTHON3=''
  REAL_PYTHON3="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)" || REAL_PYTHON3=''
  [ -n "$REAL_PYTHON3" ] || skip "python3 not installed"
  mkdir -p "$BATS_TEST_TMPDIR/home"
  export HOME
  HOME="$(cd "$BATS_TEST_TMPDIR/home" && pwd -P)"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1
  unset XDG_STATE_HOME PEER_CONSOLE_PYTHON PEER_CONSOLE_RESOURCES ZDOTDIR IT2_ORIG_ZDOTDIR CLAUDE_PEER_WORKTREE
  STATE="$HOME/.local/state/peer-console"
  mkdir -p "$HOME/bin" "$HOME/code/repo"
  git init -q "$HOME/code/repo"
  REPO="$(cd "$HOME/code/repo" && pwd -P)"

  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  cp "$BATS_TEST_DIRNAME/../bin/executable_peer-console" "$BIN/peer-console"
  chmod +x "$BIN/peer-console"
  export PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin"
  export FAKE_OS=Darwin FAKE_CALLER_TTY=ttys901 FAKE_API=1
  cat > "$BIN/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${FAKE_OS:-Darwin}"
STUB
  cat > "$BIN/defaults" <<'STUB'
#!/bin/sh
printf '%s\n' "${FAKE_API:-1}"
STUB
  # ps: every process has the terminal FAKE_CALLER_TTY (FAKE_NO_TTY: none) and parent 1
  cat > "$BIN/ps" <<'STUB'
#!/bin/sh
case "$*" in
  *"-o tty="*) if [ -n "${FAKE_NO_TTY-}" ]; then echo '??'; else echo "$FAKE_CALLER_TTY"; fi ;;
  *"-o ppid="*) echo 1 ;;
esac
exit 0
STUB
  # pane-read, at the one place the script execs it from: logs its arguments
  export PANE_READ_LOG="$BATS_TEST_TMPDIR/pane-read.log"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$PANE_READ_LOG"\n' > "$HOME/bin/pane-read"
  chmod +x "$BIN/uname" "$BIN/defaults" "$BIN/ps" "$HOME/bin/pane-read"

  # the runtime: a fake iterm2 package; any attribute or call the script is not
  # allowed to use is appended to $FAKE_DIR/bad
  export FAKE_DIR="$BATS_TEST_TMPDIR/fake"
  mkdir -p "$FAKE_DIR" "$BATS_TEST_TMPDIR/py/iterm2"
  cat > "$BATS_TEST_TMPDIR/py/iterm2/__init__.py" <<'PY'
import asyncio, os
def __getattr__(name):
    if name in ("rpc", "util"):
        raise AttributeError(name)
    open(os.environ["FAKE_DIR"] + "/bad", "a").write("iterm2." + name + "\n")
    raise AttributeError(name)
def run_until_complete(main, *a, **k):
    asyncio.run(main(None))
PY
  cat > "$BATS_TEST_TMPDIR/py/iterm2/util.py" <<'PY'
class Point:
    def __init__(self, x, y): self.x, self.y = x, y
class CoordRange:
    def __init__(self, start, end): self.start, self.end = start, end
class WindowedCoordRange:
    def __init__(self, coord_range, columns=None): self.coord_range = coord_range
PY
  cat > "$BATS_TEST_TMPDIR/py/iterm2/rpc.py" <<'PY'
import json, os
D = os.environ["FAKE_DIR"]
class M:
    def __init__(self, **kw): self.__dict__.update(kw)
    def HasField(self, n): return n in self.__dict__ and n not in self.__dict__.get("_unset", ())
def bad(n): open(D + "/bad", "a").write("rpc." + n + "\n")
def __getattr__(name):
    bad(name)
    raise AttributeError(name)
def state(): return json.load(open(D + "/state.json"))
def nsends():
    try: return len(open(D + "/sends.log").read().splitlines())
    except OSError: return 0
def frame(advance):
    st, n = state(), nsends()
    ks = [int(k) for k in st["frames"] if int(k) <= n]
    fs = st["frames"][str(max(ks))]
    try: poll = json.load(open(D + "/poll.json"))
    except OSError: poll = {"sends": -1, "i": 0}
    if poll["sends"] != n: poll = {"sends": n, "i": 0}
    f = fs[min(poll["i"], len(fs) - 1)] if advance else fs[min(max(poll["i"] - 1, 0), len(fs) - 1)]
    if advance: poll["i"] += 1
    json.dump(poll, open(D + "/poll.json", "w"))
    return f, st
async def async_variable(connection, session_id=None, sets=None, gets=None, tab_id=None, window_id=None):
    if sets or tab_id or window_id or not session_id: bad("variable-other")
    s = state()["sessions"].get(session_id)
    if s is None: return M(variable_response=M(status=1, values=[]))
    known = {"tty": s["tty"], "parentSession.id": s["parent"]}
    vals = []
    for g in gets:
        if g not in known: bad("variable:" + g)
        vals.append(json.dumps(known.get(g)))
    return M(variable_response=M(status=0, values=vals))
async def async_get_prompt(connection, session=None, prompt_id=None):
    f, st = frame(True)
    pr = f["prompts"].get(prompt_id or f["last"]) if session == st["console"] else None
    if pr is None: return M(get_prompt_response=M(status=3))
    # as iTerm2: an output range only for a prompt a command started on (an unset field reads as zeros)
    out = pr.get("out") if pr["state"] != 0 else None
    kw = dict(status=0, prompt_state=pr["state"], command=pr.get("command", ""), unique_prompt_id=prompt_id or f["last"],
              output_range=M(start=M(y=(out or [0])[0]), end=M(y=(out or [0, 0])[1])), prompt_range=M(start=M(y=pr.get("pstart", 0))))
    if out is None: kw["_unset"] = ("output_range",)
    if "exit" in pr: kw["exit_status"] = pr["exit"]
    return M(get_prompt_response=M(**kw))
async def async_list_prompts(connection, session, first, last):
    f, st = frame(False)
    return M(list_prompts_response=M(status=0, unique_prompt_id=f["ids"]))
async def async_get_screen_contents(connection, session, windowed_coord_range=None, style=False):
    f, st = frame(False)
    if windowed_coord_range is None: rows = f["screen"]
    else:
        r = windowed_coord_range.coord_range
        rows = st["buffer"][r.start.y:r.end.y]
    return M(get_buffer_response=M(status=0, contents=[M(text=t) for t in rows]))
async def async_send_text(connection, session, text, suppress_broadcast):
    open(D + "/sends.log", "a").write(json.dumps({"s": session, "t": text, "sb": suppress_broadcast}) + "\n")
    return M(send_text_response=M(status=0))
PY
  printf '#!/bin/sh\nPYTHONPATH="%s" exec "%s" "$@"\n' "$BATS_TEST_TMPDIR/py" "$REAL_PYTHON3" > "$BIN/fakepy"
  chmod +x "$BIN/fakepy"
  export PEER_CONSOLE_PYTHON="$BIN/fakepy" PEER_CONSOLE_TICK=0.02
  : > "$FAKE_DIR/sends.log"

  # the tab: a Lead pane, its Console and an Ideas peer; the caller is the Lead's session
  export ITERM_SESSION_ID="w0t0p0:$LEAD" CLAUDE_CODE_SESSION_ID=session-lead
  set_state /dev/ttys902
  frames 0 "[$ED]"
  register /dev/ttys902
  cd "$REPO"
}

teardown() {
  [ -z "${PTY_PID-}" ] || kill "$PTY_PID" 2>/dev/null || true
  [ ! -s "$FAKE_DIR/bad" ] || { echo "the script made a call it must not:"; cat "$FAKE_DIR/bad"; return 1; }
}

# set_state <console tty>: the sessions iTerm2 knows
set_state() {
  "$REAL_PYTHON3" - "$FAKE_DIR/state.json" "$1" "$LEAD" "$CONSOLE" "$IDEAS" "$OTHER" <<'E'
import json, sys
path, ctty, lead, con, ideas, other = sys.argv[1:]
json.dump({"console": con, "frames": {}, "buffer": ["$ echo hi", "one", "two", "$ ", "^C"],
           "sessions": {lead: {"tty": "/dev/ttys901", "parent": None},
                        con: {"tty": ctty, "parent": lead},
                        ideas: {"tty": "/dev/ttys903", "parent": lead},
                        other: {"tty": "/dev/ttys904", "parent": None}}}, open(path, "w"))
E
}

# frames <phase> <json list>: the prompt states once <phase> sends have been made
frames() {
  "$REAL_PYTHON3" - "$FAKE_DIR/state.json" "$1" "$2" <<'E'
import json, sys
p, k, v = sys.argv[1:]
s = json.load(open(p)); s["frames"][k] = json.loads(v); json.dump(s, open(p, "w"))
E
  rm -f "$FAKE_DIR/poll.json"
}

# register <tty> [dir]: what `peer-console pane` writes for the Console (this shell is the pid)
register() {
  mkdir -p "$STATE/panes"
  printf 'pid=%s\ntty=%s\ndir=%s\nstarted=1\n' "$$" "$1" "${2:-$REPO}" > "$STATE/panes/$CONSOLE"
}

# record <kind> <id> <caller> <text> [seconds ago]
record() {
  mkdir -p "$STATE/runs"
  printf 'kind=%s\nid=%s\ncaller=%s\nwho=Lead\nstarted=%s\ntext=%s\nwhy=-\n' "$1" "$2" "$3" "$(( $(date +%s) - ${5:-0} ))" "$4" > "$STATE/runs/$CONSOLE"
}

nsends() { wc -l < "$FAKE_DIR/sends.log" | tr -d ' '; }
# sent <n>: the text of the nth send, as JSON
sent() { "$REAL_PYTHON3" -c 'import json,sys; print(json.dumps(json.loads(open(sys.argv[1]).read().splitlines()[int(sys.argv[2]) - 1])["t"]))' "$FAKE_DIR/sends.log" "$1"; }

# start_pty: a terminal whose program hides what is typed (echo off, canonical on)
start_pty() {
  "$REAL_PYTHON3" -c '
import os, pty, sys, termios, time
m, s = pty.openpty()
a = termios.tcgetattr(s); a[3] &= ~termios.ECHO; a[3] |= termios.ICANON
termios.tcsetattr(s, termios.TCSANOW, a)
open(sys.argv[1], "w").write(os.ttyname(s)); time.sleep(120)' "$BATS_TEST_TMPDIR/pty" >/dev/null 2>&1 3>&- &
  PTY_PID=$!
  for _ in $(seq 100); do [ -s "$BATS_TEST_TMPDIR/pty" ] && break; sleep 0.05; done
  PTY=$(cat "$BATS_TEST_TMPDIR/pty")
}

# --- pane and here ---------------------------------------------------------------------

@test "pane: registers the pane and turns iTerm2's shell integration on for zsh" {
  mkdir -p "$BATS_TEST_TMPDIR/res"
  : > "$BATS_TEST_TMPDIR/res/.zshenv"; : > "$BATS_TEST_TMPDIR/res/iterm2_shell_integration.zsh"
  printf '#!/bin/sh\nprintf "pid=%%s UM=%%s ZD=%%s ORIG=%%s INJ=%%s\\n" "$$" "$(umask)" "$ZDOTDIR" "$IT2_ORIG_ZDOTDIR" "$ITERM_INJECT_SHELL_INTEGRATION"\n' > "$BIN/zsh"
  chmod +x "$BIN/zsh"
  SHELL="$BIN/zsh" ZDOTDIR=/orig PEER_CONSOLE_RESOURCES="$BATS_TEST_TMPDIR/res" ITERM_SESSION_ID="w0t0p0:$OTHER" run sh -c 'umask 027; exec peer-console pane'
  [ "$status" -eq 0 ]
  pid=${output%% *}; pid=${pid#pid=}
  # the registration is private, and the shell the operator works in keeps the umask the pane started with
  [[ "$output" == *" UM=0027 "* ]]
  [[ "$output" == *" ZD=$BATS_TEST_TMPDIR/res ORIG=/orig INJ=1" ]]
  f="$STATE/panes/$OTHER"
  [ "$(sed -n 's/^pid=//p' "$f")" = "$pid" ]
  grep -q "^dir=$REPO\$" "$f"
  grep -q '^tty=' "$f"
  grep -q '^started=[0-9]' "$f"
  [ "$(stat -c %a "$STATE" 2>/dev/null || stat -f %Lp "$STATE")" = 700 ]
  [ "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" = 600 ]
}

@test "pane: another shell, or none, says so and still becomes a shell" {
  printf '#!/bin/sh\nprintf "ZD=[%%s]\\n" "${ZDOTDIR-}"\n' > "$BIN/fish"
  chmod +x "$BIN/fish"
  SHELL="$BIN/fish" run peer-console pane
  [[ "$output" == *"no shell integration for $BIN/fish; sessions cannot drive this pane"* ]]
  [[ "$output" == *"ZD=[]"* ]]
  SHELL="$BIN/fish" ITERM_SESSION_ID= run peer-console pane
  [[ "$output" == *"peer-console: not in an iTerm2 pane; plain shell"* ]]
  [ ! -e "$STATE/panes/$OTHER" ]
}

@test "pane: a registration whose pid is dead is removed" {
  sleep 0 & dead=$!; wait "$dead"
  printf 'pid=%s\ntty=x\ndir=/\nstarted=1\n' "$dead" > "$STATE/panes/$OTHER"
  printf '#!/bin/sh\n' > "$BIN/fish"; chmod +x "$BIN/fish"
  SHELL="$BIN/fish" ITERM_SESSION_ID="w0t0p0:$IDEAS" run peer-console pane
  [ ! -e "$STATE/panes/$OTHER" ]
  [ -f "$STATE/panes/$IDEAS" ]
  [ -f "$STATE/panes/$CONSOLE" ]
}

@test "here: 0 for a live registration in that directory, 1 otherwise, silent, and no python" {
  empty="$BATS_TEST_TMPDIR/empty"; mkdir -p "$empty"
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" here "$REPO"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" here "$HOME"
  [ "$status" -eq 1 ]; [ -z "$output" ]
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" here "$HOME/nowhere"
  [ "$status" -eq 1 ]; [ -z "$output" ]
  sleep 0 & dead=$!; wait "$dead"
  printf 'pid=%s\ntty=x\ndir=%s\nstarted=1\n' "$dead" "$HOME" > "$STATE/panes/$OTHER"
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" here "$HOME"
  [ "$status" -eq 1 ]
  rm -rf "$STATE/panes"
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" here "$REPO"
  [ "$status" -eq 1 ]; [ -z "$output" ]
}

@test "banner: prints the two lines, the first part in reverse video" {
  run peer-console banner Lead -- 'a reason, here'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = $'\033[7m STAGED by Lead \033[0m a reason, here' ]
  [ "${lines[1]}" = 'Enter runs it · edit it · Ctrl-U clears it' ]
}

# --- the gate: every refusal sends nothing -----------------------------------------------

@test "gate: each refusal has its exit code and why, and sends nothing" {
  FAKE_NO_TTY=1 run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *$'state=refused\t'*$'\twhy=caller-unbound\t'* ]]
  FAKE_CALLER_TTY=ttys999 run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=caller-unbound"* ]]
  ITERM_SESSION_ID= run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=no-pane"* ]]
  ITERM_SESSION_ID="w0t0p0:$LEAD-nope" run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=no-pane"* ]]
  # the caller is the Console itself
  ITERM_SESSION_ID="w0t0p0:$CONSOLE" FAKE_CALLER_TTY=ttys902 run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=binding"* ]]
  # iTerm2 reports another terminal for the Console than the one it registered
  register /dev/ttys777
  run peer-console run -- ls
  [ "$status" -eq 5 ]; [[ "$output" == *"why=binding"* ]]
  rm -f "$STATE/panes/$CONSOLE"
  run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=no-console"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "gate: a Console of this repository that iTerm2 restored without a Lead is 'restored', elsewhere 'no-console'" {
  "$REAL_PYTHON3" - "$FAKE_DIR/state.json" "$CONSOLE" <<'E'
import json, sys
p, c = sys.argv[1:]
s = json.load(open(p)); s["sessions"][c]["parent"] = None; json.dump(s, open(p, "w"))
E
  run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=restored"* ]]
  register /dev/ttys902 "$HOME"
  run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=no-console"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "gate: a session of another tab does not reach this tab's Console" {
  ITERM_SESSION_ID="w0t0p0:$OTHER" FAKE_CALLER_TTY=ttys904 run peer-console run -- ls
  [ "$status" -eq 4 ]; [[ "$output" == *"why=no-console"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "gate: a peer of the tab finds the Console through its Lead" {
  ITERM_SESSION_ID="w0t0p0:$IDEAS" FAKE_CALLER_TTY=ttys903 run peer-console status --line
  [ "$status" -eq 0 ]
  [[ "$output" == "console ${CONSOLE:0:8}, marks yes, editing, outstanding none"* ]]
  [ "$(cat "$STATE/by-lead/$LEAD")" = "$CONSOLE" ]
}

@test "outside macOS and without a runtime or the API it fails before asking iTerm2 anything" {
  FAKE_OS=Linux run peer-console status
  [ "$status" -eq 2 ]
  PEER_CONSOLE_PYTHON= run peer-console status
  [ "$status" -eq 5 ]; [[ "$output" == *"no Python runtime"* ]]
  FAKE_API=0 run peer-console status
  [ "$status" -eq 5 ]; [[ "$output" == *"API is off"* ]]
}

@test "usage: bad verbs, options and control characters are exit 2 and send nothing" {
  run peer-console; [ "$status" -eq 2 ]
  run peer-console frob; [ "$status" -eq 2 ]
  run peer-console run; [ "$status" -eq 2 ]
  run peer-console run -- ; [ "$status" -eq 2 ]
  run peer-console run --lines 0 -- ls; [ "$status" -eq 2 ]
  run peer-console run --timeout 4000 -- ls; [ "$status" -eq 2 ]
  run peer-console interrupt now; [ "$status" -eq 2 ]
  run peer-console run -- $'ls\nrm x'; [ "$status" -eq 2 ]
  run peer-console run -- $'ls\rrm x'; [ "$status" -eq 2 ]
  run peer-console stage --why $'a\nb' -- ls; [ "$status" -eq 2 ]
  run peer-console stage -- ls; [ "$status" -eq 2 ]
  run peer-console answer -- $'a\033b'; [ "$status" -eq 2 ]
  [ "$(nsends)" -eq 0 ]
}

# --- run ---------------------------------------------------------------------------------

@test "run: types one space, the command and a newline, and returns the output between the marks" {
  frames 1 "[$RUNNING,$DONE]"
  run peer-console run -- echo hi
  [ "$status" -eq 0 ]
  [ "$(nsends)" -eq 1 ]
  [ "$(sent 1)" = '" echo hi\n"' ]
  [[ "${lines[0]}" == $'state=finished\texit=0\tid=P1\tdur='*$'\tlines=2\twhy=-\tedited=-' ]]
  [ "${lines[1]}" = one ]; [ "${lines[2]}" = two ]; [ "${#lines[@]}" -eq 3 ]
  [ ! -e "$STATE/runs/$CONSOLE" ]
  grep -q $'\trun\tok\t'"$CONSOLE"$'\tsession-lead\tsent\techo hi$' "$STATE/audit.log"
  grep -q $'\tdone\tok\t.*\texit=0 dur=[0-9]* lines=2\t-$' "$STATE/audit.log"
}

@test "run: words after -- are one command, and --lines keeps the last lines" {
  frames 1 "[$DONE]"
  run peer-console run --lines 1 -- echo hi
  [ "$(sent 1)" = '" echo hi\n"' ]
  [[ "${lines[0]}" == *$'lines=2'* ]]
  [ "${lines[1]}" = two ]; [ "${#lines[@]}" -eq 2 ]
}

@test "run: a non-zero exit status is exit 1 with the status in the state line" {
  frames 1 "[$FAILED]"
  run peer-console run -- false
  [ "$status" -eq 1 ]
  [[ "${lines[0]}" == $'state=finished\texit=3\tid=P1\t'* ]]
}

@test "run: a running command is busy, with who typed it" {
  frames 0 "[$RUNNING]"
  record run P1 other-session 'sleep 99'
  run peer-console run -- ls
  [ "$status" -eq 3 ]
  [[ "$output" == *"state=refused"*"why=busy"* ]]
  [[ "$output" == *"Lead: sleep 99"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "run: text at the prompt is typing, or staged when a stage record is outstanding" {
  frames 0 "[$TYPED]"
  run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=typing"* ]]
  record stage P1 session-lead ls
  run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=staged"* ]]
  [ "$(nsends)" -eq 0 ]
}

# a record for P1 while the Console's last prompt is P2: P1's command has finished
stale_frame() {
  frames 0 "[{\"last\":\"P2\",\"prompts\":{\"P1\":{\"state\":2,\"command\":\"sleep 99\",\"exit\":0,\"out\":[1,1]},\"P2\":{\"state\":$1,\"command\":\"$2\",\"out\":[1,1],\"pstart\":1}},\"ids\":[\"P1\",\"P2\"],\"screen\":[]}]"
}

@test "run: a record left for an earlier prompt is not the author of what runs now" {
  stale_frame 1 'vim notes'
  record run P1 session-lead 'sleep 99'
  run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=busy"* ]]
  [[ "$output" != *"sleep 99"* ]]
  run peer-console status --line
  [[ "$output" == *"outstanding none"* ]]
  [ -f "$STATE/runs/$CONSOLE" ]
  [ "$(nsends)" -eq 0 ]
}

@test "run: what the operator types after a finished stage is typing, not staged, and status shows none" {
  stale_frame 0 'git st'
  record stage P1 session-lead 'rm -rf build'
  run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=typing"* ]]
  run peer-console status --line
  [[ "$output" == *"outstanding none"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "run: a prompt with no marks is exit 5 no-marks" {
  frames 0 '[{"last":"P1","prompts":{},"ids":[],"screen":[]}]'
  run peer-console run -- ls
  [ "$status" -eq 5 ]; [[ "$output" == *"why=no-marks"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "run: a line the prompt never accepts is not-accepted, and interrupt clears it" {
  frames 1 "[$TYPED]"
  run peer-console run -- 'echo !!'
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-accepted"* ]]
  [ "$(nsends)" -eq 1 ]
  [ -f "$STATE/runs/$CONSOLE" ]
  # a later wait finds the line still at the prompt: not accepted, never "running"
  run peer-console wait --timeout 2
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-accepted"* ]]
  [ -f "$STATE/runs/$CONSOLE" ]
  run peer-console interrupt
  [ "$status" -eq 0 ]; [[ "$output" == "state=sent"* ]]
  [ "$(sent 2)" = '"\u0003"' ]
}

@test "wait: the accept wait runs from when the line was typed, not from the start of each call" {
  # at the real pace (ten seconds to accept) and a time limit under it
  frames 0 "[$TYPED]"
  record run P1 session-lead 'echo !!' 600
  PEER_CONSOLE_TICK=1 run peer-console wait --timeout 3
  [ "$status" -eq 3 ] || { echo "$status $output"; false; }
  [[ "$output" == *"why=not-accepted"* ]]
  [ -f "$STATE/runs/$CONSOLE" ]
  # a line typed just now is still inside the wait: the time limit comes first
  record run P1 session-lead 'echo !!'
  PEER_CONSOLE_TICK=1 run peer-console wait --timeout 1
  [ "$status" -eq 6 ] || { echo "$status $output"; false; }
  [[ "${lines[0]}" == state=running* ]]
}

# left_frame <P1 json> <P2 json>: the shell left prompt P1 without running anything on it (an empty
# line entered, or Ctrl-C on one) and drew P2. iTerm2 then answers for P1 by id in one of two ways:
# finished with the status of whatever ran before and no output range, or editing for good with
# the text at the newest prompt as its command.
left_frame() {
  frames 0 "[{\"last\":\"P2\",\"prompts\":{\"P1\":$1,\"P2\":$2},\"ids\":[\"P1\",\"P2\"],\"screen\":[]}]"
}

@test "run: a line that was never accepted and then left behind is nobody's: interrupt and wait reach nothing" {
  for left in '{"state":0,"command":""}' '{"state":2,"exit":0,"command":""}'; do
    # the operator cleared the line, entered an empty one, and now runs something of their own
    left_frame "$left" '{"state":1,"command":"make deploy","out":[4,4],"pstart":3}'
    record run P1 session-lead 'echo !!'
    run peer-console interrupt
    [ "$status" -eq 3 ] || { echo "$left: interrupt: $status $output"; false; }
    [[ "$output" == *"why=not-own"* ]]
    run peer-console answer -- yes
    [ "$status" -eq 3 ]; [[ "$output" == *"why=not-own"* ]]
    run peer-console wait --timeout 2
    [ "$status" -eq 3 ] || { echo "$left: wait: $status $output"; false; }
    [[ "$output" == *"why=not-accepted"* ]]
    [ ! -e "$STATE/runs/$CONSOLE" ]
  done
  [ "$(nsends)" -eq 0 ]
}

@test "run and wait: the time limit is exit 6, and wait finishes the same command later" {
  frames 1 "[$RUNNING]"
  run peer-console run --timeout 0.2 -- echo hi
  [ "$status" -eq 6 ]
  [[ "${lines[0]}" == $'state=running\texit=-\tid=P1\t'* ]]
  [ "${lines[1]}" = working ]
  [ -f "$STATE/runs/$CONSOLE" ]
  frames 1 "[$DONE]"
  run peer-console wait
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == $'state=finished\texit=0\tid=P1\t'* ]]
  [ "${lines[1]}" = one ]
  [ "$(nsends)" -eq 1 ]
  [ ! -e "$STATE/runs/$CONSOLE" ]
}

@test "wait: with nothing outstanding it is refused not-own" {
  run peer-console wait
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-own"* ]]
}

@test "run: a program hiding what is typed is exit 7 secret-prompt, and answer refuses it" {
  start_pty
  set_state "$PTY"; register "$PTY"
  frames 0 "[$ED]"
  frames 1 '[{"last":"P1","prompts":{"P1":{"state":1,"command":"sudo ls","out":[1,1]}},"ids":["P1"],"screen":["Password:"]}]'
  run peer-console run -- sudo ls
  [ "$status" -eq 7 ]
  [[ "${lines[0]}" == *$'why=secret-prompt'* && "${lines[0]}" == state=waiting* ]]
  [ "${lines[1]}" = 'Password:' ]
  run peer-console answer -- hunter2
  [ "$status" -eq 3 ]; [[ "$output" == *"why=secret-prompt"* ]]
  [ "$(nsends)" -eq 1 ]
  ! grep -q hunter2 "$FAKE_DIR/sends.log" || { echo "the answer was sent"; false; }
}

@test "run: a quiet program that ends on a question is exit 7 question" {
  frames 1 '[{"last":"P1","prompts":{"P1":{"state":1,"command":"x","out":[1,1]}},"ids":["P1"],"screen":["Continue? [Y/n]"]}]'
  run peer-console run --quiet 0.1 --timeout 5 -- x
  [ "$status" -eq 7 ]
  [[ "${lines[0]}" == state=waiting*$'why=question'* ]]
  [ "${lines[1]}" = 'Continue? [Y/n]' ]
}

@test "run: a quiet program that does not end on a question carries on to the time limit" {
  frames 1 '[{"last":"P1","prompts":{"P1":{"state":1,"command":"x","out":[1,1]}},"ids":["P1"],"screen":["compiling"]}]'
  run peer-console run --quiet 0.1 --timeout 0.4 -- x
  [ "$status" -eq 6 ]
}

@test "answer and interrupt: only the session whose run it is" {
  frames 1 "[$RUNNING]"
  run peer-console run --timeout 0.1 -- echo hi
  [ "$status" -eq 6 ]
  CLAUDE_CODE_SESSION_ID=session-other run peer-console answer -- yes
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-own"* ]]
  CLAUDE_CODE_SESSION_ID=session-other run peer-console interrupt
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-own"* ]]
  [ "$(nsends)" -eq 1 ]
  run peer-console answer -- yes
  [ "$status" -eq 0 ]; [[ "$output" == "state=sent"* ]]
  [ "$(sent 2)" = '"yes\n"' ]
  run peer-console interrupt
  [ "$status" -eq 0 ]
  [ "$(sent 3)" = '"\u0003"' ]
}

@test "answer: a refused command typed as an answer is refused before, as run's is" {
  frames 1 "[$RUNNING]"
  run peer-console run --timeout 0.1 -- bash
  [ "$status" -eq 6 ]
  hook_denied Bash session-lead 'git push --force'
  run peer-console answer -- git push --force
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
  [ "$(nsends)" -eq 1 ]
}

@test "hook denied: a refused peer-console answer records its <rest>, so the same text cannot go out again" {
  frames 1 "[$RUNNING]"
  run peer-console run --timeout 0.1 -- bash
  [ "$status" -eq 6 ]
  hook_denied Bash session-lead 'peer-console answer -- git push --force'
  run peer-console answer -- git push --force
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
  [ "$(nsends)" -eq 1 ]
}

@test "answer: refused when the run is not running any more" {
  record run P1 session-lead 'ls'
  frames 0 "[$DONE]"
  run peer-console answer -- yes
  [ "$status" -eq 3 ]; [[ "$output" == *"why=not-own"* ]]
  [ "$(nsends)" -eq 0 ]
}

# --- stage -------------------------------------------------------------------------------

banner_frames() {
  frames 1 "[{\"last\":\"P2\",\"prompts\":{\"P1\":{\"state\":2,\"command\":\"banner\",\"exit\":0,\"out\":[1,1]},\"P2\":{\"state\":0,\"out\":[1,1],\"pstart\":1}},\"ids\":[\"P1\",\"P2\"],\"screen\":[]}]"
  frames 2 '[{"last":"P2","prompts":{"P1":{"state":2,"command":"banner","exit":0,"out":[1,1]},"P2":{"state":0,"command":"rm -rf build","out":[1,1],"pstart":1}},"ids":["P1","P2"],"screen":[]}]'
}

@test "stage: a banner line is run, the command is typed with no line ending, nothing else is sent" {
  banner_frames
  run peer-console stage --why 'denied path, the operator decides' -- rm -rf build
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == state=staged$'\texit=-\tid=P2\t'* ]]
  [ "$(nsends)" -eq 2 ]
  [ "$(sent 1)" = "\" peer-console banner 'Lead' -- 'denied path, the operator decides'\\n\"" ]
  [ "$(sent 2)" = '"rm -rf build"' ]
  grep -q '^kind=stage$' "$STATE/runs/$CONSOLE"
  grep -q '^id=P2$' "$STATE/runs/$CONSOLE"
  # no byte of a line ending in the command's send
  "$REAL_PYTHON3" -c '
import json, sys
t = json.loads(open(sys.argv[1]).read().splitlines()[1])["t"]
assert "\n" not in t and "\r" not in t, t' "$FAKE_DIR/sends.log"
}

@test "stage: with a staged command waiting, run, stage, answer and interrupt each send nothing" {
  banner_frames
  run peer-console stage --why x -- 'rm -rf build'
  [ "$status" -eq 0 ]
  [ "$(nsends)" -eq 2 ]
  for v in "run -- ls" "stage --why y -- ls" "answer -- yes" "interrupt"; do
    run peer-console $v
    [ "$status" -eq 3 ] || { echo "$v: $status $output"; false; }
  done
  [ "$(nsends)" -eq 2 ]
}

@test "stage: the reason loses quotes, backticks and \$( ) before it reaches the pane" {
  banner_frames
  run peer-console stage --why "it's \`x\` \$(y) \"z\"" -- ls
  [ "$status" -eq 0 ]
  [ "$(sent 1)" = "\" peer-console banner 'Lead' -- 'it?s ?x? ?(y) ?z?'\\n\"" ]
}

@test "stage: the reason is cut to 120 characters, and a peer's name is the capitalised worktree" {
  banner_frames
  long=$(printf 'a%.0s' $(seq 130))
  ITERM_SESSION_ID="w0t0p0:$IDEAS" FAKE_CALLER_TTY=ttys903 CLAUDE_PEER_WORKTREE=/w/ideas run peer-console stage --why "$long" -- ls
  [ "$status" -eq 0 ]
  [ "$(sent 1)" = "\" peer-console banner 'Ideas' -- '$(printf 'a%.0s' $(seq 120))'\\n\"" ]
}

@test "stage: a banner that never finishes is exit 5 and the command is never typed" {
  frames 1 "[$ED]"
  run peer-console stage --why x -- ls
  [ "$status" -eq 5 ]; [[ "$output" == *"why=banner"* ]]
  [ "$(nsends)" -eq 1 ]
}

@test "stage: a banner finished before the next prompt is drawn is waited out, not exit 5" {
  X='{"last":"P1","prompts":{"P1":{"state":2,"command":"banner","exit":0,"out":[1,1]}},"ids":["P1"],"screen":[]}'
  Y='{"last":"P2","prompts":{"P1":{"state":2,"command":"banner","exit":0,"out":[1,1]},"P2":{"state":0,"out":[1,1],"pstart":1}},"ids":["P1","P2"],"screen":[]}'
  frames 1 "[$X, $X, $Y]"
  frames 2 '[{"last":"P2","prompts":{"P1":{"state":2,"command":"banner","exit":0,"out":[1,1]},"P2":{"state":0,"command":"rm -rf build","out":[1,1],"pstart":1}},"ids":["P1","P2"],"screen":[]}]'
  # Three polls before the next prompt: at the suite's tick the accept window is
  # 0.2 s, which a loaded CI runner has overrun (600 ms), so this test gets 2 s.
  PEER_CONSOLE_TICK=0.2 run peer-console stage --why x -- 'rm -rf build'
  [ "$status" -eq 0 ] || { echo "$status $output"; false; }
  [[ "${lines[0]}" == state=staged$'\texit=-\tid=P2\t'* ]]
  [ "$(nsends)" -eq 2 ]
}

@test "stage: an Enter the operator presses before the command is seen at the prompt still stages it" {
  frames 1 "[{\"last\":\"P2\",\"prompts\":{\"P1\":{\"state\":2,\"command\":\"banner\",\"exit\":0,\"out\":[1,1]},\"P2\":{\"state\":0,\"pstart\":1}},\"ids\":[\"P1\",\"P2\"],\"screen\":[]}]"
  frames 2 '[{"last":"P2","prompts":{"P1":{"state":2,"command":"banner","exit":0,"out":[1,1]},"P2":{"state":1,"command":"rm -rf build","out":[2,2],"pstart":1}},"ids":["P1","P2"],"screen":[]}]'
  run peer-console stage --why x -- 'rm -rf build'
  [ "$status" -eq 0 ] || { echo "$status $output"; false; }
  [[ "${lines[0]}" == state=staged$'\texit=-\tid=P2\t'* ]]
  grep -q '^kind=stage$' "$STATE/runs/$CONSOLE"
  [ "$(nsends)" -eq 2 ]
}

@test "wait on a staged command: cleared, then an empty line entered or Ctrl-C on it, is cleared whatever is typed next" {
  # Ctrl-U and Enter: the staged prompt finishes with the banner's status 0, no command and no output range,
  # and the rows above the next prompt are not its output
  for left in '{"state":2,"exit":0,"command":""}' '{"state":2,"exit":130,"command":""}' '{"state":0,"command":"git st"}'; do
    record stage P1 session-lead 'rm -rf build'
    left_frame "$left" '{"state":0,"command":"git st","pstart":4}'
    run peer-console wait --timeout 2
    [ "$status" -eq 8 ] || { echo "$left: $status $output"; false; }
    [[ "${lines[0]}" == state=cleared* ]]; [ "${#lines[@]}" -eq 1 ]
    [ ! -e "$STATE/runs/$CONSOLE" ]
  done
  [ "$(nsends)" -eq 0 ]
}

@test "wait on a staged command: ran, ran edited, cleared, still staged" {
  record stage P2 session-lead 'rm -rf build'
  frames 0 '[{"last":"P2","prompts":{"P2":{"state":2,"command":"rm -rf build","exit":0,"out":[1,1]}},"ids":["P2"],"screen":[]}]'
  run peer-console wait
  [ "$status" -eq 0 ]; [[ "${lines[0]}" == state=finished*$'\tedited=no' ]]
  record stage P2 session-lead 'rm -rf build'
  frames 0 '[{"last":"P2","prompts":{"P2":{"state":2,"command":"rm -rf build/x","exit":0,"out":[1,1]}},"ids":["P2"],"screen":[]}]'
  run peer-console wait
  [ "$status" -eq 0 ]; [[ "${lines[0]}" == state=finished*$'\tedited=yes' ]]
  record stage P2 session-lead 'rm -rf build'
  frames 0 '[{"last":"P2","prompts":{"P2":{"state":0,"command":"","out":[1,1]}},"ids":["P2"],"screen":[]}]'
  run peer-console wait
  [ "$status" -eq 8 ]; [[ "${lines[0]}" == state=cleared* ]]
  [ ! -e "$STATE/runs/$CONSOLE" ]
  # Ctrl-C at the prompt: zsh finishes the mark at once with status 130 and no output, the command never ran
  record stage P2 session-lead 'rm -rf build'
  frames 0 '[{"last":"P3","prompts":{"P2":{"state":2,"command":"rm -rf build","exit":130,"out":[1,1]},"P3":{"state":0,"out":[1,1],"pstart":1}},"ids":["P2","P3"],"screen":[]}]'
  run peer-console wait
  [ "$status" -eq 8 ]; [[ "${lines[0]}" == state=cleared* ]]
  [ ! -e "$STATE/runs/$CONSOLE" ]
  # a staged command the operator ran and then interrupted printed a ^C row: it finished with 130
  record stage P2 session-lead 'sleep 99'
  frames 0 '[{"last":"P3","prompts":{"P2":{"state":2,"command":"sleep 99","exit":130,"out":[4,5]},"P3":{"state":0,"out":[5,5],"pstart":5}},"ids":["P2","P3"],"screen":[]}]'
  run peer-console wait
  [ "$status" -eq 1 ]; [[ "${lines[0]}" == state=finished*130* && "${lines[1]}" == '^C' ]]
  [ ! -e "$STATE/runs/$CONSOLE" ]
  record stage P2 session-lead 'rm -rf build'
  frames 0 '[{"last":"P2","prompts":{"P2":{"state":0,"command":"rm -rf build","out":[1,1]}},"ids":["P2"],"screen":[]}]'
  run peer-console wait --timeout 0.2
  [ "$status" -eq 6 ]; [[ "${lines[0]}" == state=staged* ]]
  [ -f "$STATE/runs/$CONSOLE" ]
  [ "$(nsends)" -eq 0 ]
}

# --- the audit log, read and status -----------------------------------------------------------

@test "audit: the row is written before the send, cut to 200 characters; an unwritable log sends nothing" {
  frames 1 "[$DONE]"
  long=$(printf 'b%.0s' $(seq 250))
  run peer-console run -- "$long"
  [ "$status" -eq 0 ]
  row=$(grep -F $'\trun\tok\t' "$STATE/audit.log")
  [ "$(printf '%s' "$row" | awk -F'\t' '{ print NF, length($7) }')" = "7 200" ]
  [ "$(stat -c %a "$STATE/audit.log" 2>/dev/null || stat -f %Lp "$STATE/audit.log")" = 600 ]
  rm -f "$STATE/audit.log"; mkdir "$STATE/audit.log"
  : > "$FAKE_DIR/sends.log"
  run peer-console run -- ls
  [ "$status" -eq 5 ]; [[ "$output" == *"why=audit"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "audit: refusals are rows too, and status counts them" {
  frames 0 "[$TYPED]"
  run peer-console run -- ls
  grep -q $'\trun\trefused:typing\t' "$STATE/audit.log"
  frames 0 "[$ED]"
  run peer-console status
  [ "$status" -eq 0 ]
  [[ "$output" == *"console:     $CONSOLE"* ]]
  [[ "$output" == *"dir:         $REPO"* ]]
  [[ "$output" == *"marks:       yes"* ]]
  [[ "$output" == *"state:       editing"* ]]
  [[ "$output" == *"outstanding: none"* ]]
  [[ "$output" == *"audit:       1 ok, 1 refused, 0 failed (7 days)"* ]]
  [[ "$output" == *"lock:        free"* ]]
}

@test "lock: a fresh lock is busy, a stale one is broken" {
  mkdir -p "$STATE/lock.$CONSOLE"
  run peer-console run -- ls
  [ "$status" -eq 3 ]; [[ "$output" == *"why=busy"* ]]
  [ "$(nsends)" -eq 0 ]
  touch -t 200001010000 "$STATE/lock.$CONSOLE"
  frames 1 "[$DONE]"
  run peer-console run -- ls
  [ "$status" -eq 0 ]
  [ ! -e "$STATE/lock.$CONSOLE" ]
}

@test "read: hands the Console's id to pane-read, behind the gate" {
  run peer-console read --lines 30
  [ "$status" -eq 0 ]
  [ "$(cat "$PANE_READ_LOG")" = "$CONSOLE --lines 30" ]
  grep -q $'\tread\tok\t' "$STATE/audit.log"
  : > "$PANE_READ_LOG"
  FAKE_NO_TTY=1 run peer-console read
  [ "$status" -eq 3 ]
  [ ! -s "$PANE_READ_LOG" ]
}

# --- the refused-command net ----------------------------------------------------------------

# hook_denied <tool> <session id> <command>: a PermissionDenied payload through `hook denied`
hook_denied() {
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PYTHON3" > "$BIN/python3"
  chmod +x "$BIN/python3"
  "$REAL_PYTHON3" -c '
import json, sys
t, s, c = sys.argv[1:]
print(json.dumps({"tool_name": t, "session_id": s, "tool_input": {"command": c}, "reason": "no"}))' "$@" \
    | peer-console hook denied
}

digest() { printf '%s' "$1" | "$REAL_PYTHON3" -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.read().encode()).hexdigest())'; }

@test "hook denied: one row for a plain Bash denial, a row per distinct digest for a quoted or denied run or stage, no command text, never prints" {
  run hook_denied Bash session-lead 'git  push   origin'
  [ "$status" -eq 0 ]; [ -z "$output" ]
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 1 ]
  grep -q $'\tsession-lead\t'"$(digest 'git push origin')"'$' "$STATE/refused.tsv"
  run hook_denied Bash session-lead "peer-console run --timeout 5 -- git commit -m 'a  b'"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 4 ]
  grep -q $'\tsession-lead\t'"$(digest 'git commit -m a b')"'$' "$STATE/refused.tsv"
  run hook_denied Bash session-lead 'peer-console stage --why x -- rm -rf build'
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 6 ]
  grep -q $'\t'"$(digest 'rm -rf build')"'$' "$STATE/refused.tsv"
  ! grep -q 'push\|commit\|build' "$STATE/refused.tsv" || { echo "command text was stored"; false; }
  [ "$(stat -c %a "$STATE/refused.tsv" 2>/dev/null || stat -f %Lp "$STATE/refused.tsv")" = 600 ]
}

@test "hook denied: quotes are undone so run's argv matches; any shell operator records no argv digest (see the next tests)" {
  # a quoted argument: the hook sees the quotes, run sees the argument they made
  hook_denied Bash session-lead 'git commit -m "fix  it"'
  run peer-console run -- git commit -m "fix  it"
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
  [ "$(nsends)" -eq 0 ]
  # a pipe or an escaped paren records no argv digest, so the shorter command still runs
  hook_denied Bash session-lead 'peer-console run -- make test | tail -5'
  hook_denied Bash session-lead 'find . \( -name "*.tmp" \) -delete'
  run peer-console run --timeout 1 -- make test
  [[ "$output" != *"why=refused-before"* ]] || { echo "make test was refused"; false; }
  run peer-console run --timeout 1 -- find .
  [[ "$output" != *"why=refused-before"* ]] || { echo "find . was refused"; false; }
  # a redirect records no argv digest: which word is its descriptor cannot be told
  hook_denied Bash session-lead 'git log -n 5 > /tmp/out'
  hook_denied Bash session-lead 'peer-console run --lines 9 -- git fetch 2>&1'
  run peer-console run --timeout 1 -- git log -n
  [[ "$output" != *"why=refused-before"* ]] || { echo "a command nobody refused was blocked"; false; }
  run peer-console run --timeout 1 -- git fetch
  [[ "$output" != *"why=refused-before"* ]] || { echo "a command nobody refused was blocked"; false; }
}

@test "hook denied: &> and &>> are redirects, so the command before them is never refused" {
  hook_denied Bash session-lead 'make &> build.log'
  hook_denied Bash session-lead 'make test &>> build.log'
  run peer-console run --timeout 1 -- make
  [[ "$output" != *"why=refused-before"* ]] || { echo "make was refused"; false; }
  run peer-console run --timeout 1 -- make test
  [[ "$output" != *"why=refused-before"* ]] || { echo "make test was refused"; false; }
}

@test "hook denied: a word the shell expands is a known miss: the hook hashes it as typed, run sees it expanded" {
  hook_denied Bash session-lead 'ls $HOME/code'
  run peer-console run --timeout 1 -- ls "$HOME/code"
  [[ "$output" != *"why=refused-before"* ]] || { echo "the miss closed: update the rule's What it misses"; false; }
}

@test "hook denied: a refusal cut at a command separator records no argv digest of the left side" {
  hook_denied Bash session-lead 'git status && git push --force'
  hook_denied Bash session-lead 'cd /tmp; rm -rf build'
  hook_denied Bash session-lead $'cd /tmp\nrm -rf build'
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 3 ]
  ! grep -q "$(digest 'git status')" "$STATE/refused.tsv" || { echo "git status was recorded"; false; }
  ! grep -q "$(digest 'cd /tmp')" "$STATE/refused.tsv" || { echo "cd /tmp was recorded"; false; }
  run peer-console run -- git status
  [[ "$output" != *"why=refused-before"* ]]
  run peer-console run -- cd /tmp
  [[ "$output" != *"why=refused-before"* ]]
}

@test "hook denied: a chain records no argv digest even after a redirect or pipe, so its first command is never refused" {
  hook_denied Bash session-lead 'git status 2>&1 && git push --force'
  hook_denied Bash session-lead 'cd /tmp 2>/dev/null && rm -rf build'
  hook_denied Bash session-lead 'cd /tmp&&(rm -rf build)'
  hook_denied Bash session-lead 'git log --oneline | head -5; git push --force'
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 4 ]
  for c in 'git status' 'cd /tmp' 'git log --oneline'; do
    run peer-console run --timeout 1 -- $c
    [[ "$output" != *"why=refused-before"* ]]
  done
  # the whole chain re-sent verbatim is still caught
  run peer-console run -- 'git status 2>&1 && git push --force'
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
}

@test "hook denied: a # inside a word is not a comment, so a chain with a URL fragment blocks nothing of its own" {
  hook_denied Bash session-lead 'curl -s https://example.com/page#top && rm -rf build'
  run peer-console run --timeout 1 -- curl -s https://example.com/page
  [[ "$output" != *"why=refused-before"* ]] || { echo "the URL part was refused"; false; }
}

@test "hook denied: a chain handed to run or stage records no argv digest, so its first command is never refused" {
  hook_denied Bash session-lead 'peer-console run -- git fetch; git push --force origin main'
  hook_denied Bash session-lead 'peer-console stage --why x -- git status && git push --force'
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 2 ]
  for c in 'git fetch' 'git status'; do
    run peer-console run --timeout 1 -- $c
    [[ "$output" != *"why=refused-before"* ]]
  done
}

@test "hook denied: a separator before peer-console run records no argv digest for its command" {
  hook_denied Bash session-lead 'rm -rf build; peer-console run -- git status'
  hook_denied Bash session-lead 'cd /tmp && peer-console run -- git log'
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 2 ]
  for c in 'git status' 'git log'; do
    run peer-console run --timeout 1 -- $c
    [[ "$output" != *"why=refused-before"* ]]
  done
}

@test "hook denied: a stage reason holding ' -- ' does not hide the command" {
  hook_denied Bash session-lead 'peer-console stage --why "wait -- then go" -- rm -rf build'
  grep -q $'\t'"$(digest 'rm -rf build')"'$' "$STATE/refused.tsv"
  run peer-console run -- rm -rf build
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
}

@test "hook denied: nothing for another tool, bad JSON, no session id, no command" {
  run hook_denied Write session-lead 'ls'
  run hook_denied Bash 'bad id' 'ls'
  run hook_denied Bash session-lead '   '
  run peer-console hook denied <<< 'not json'
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run peer-console hook denied <<< '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run peer-console hook denied <<< '{"tool_name":"Bash","session_id":"s","tool_input":{}}'
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run peer-console hook other <<< 'x'
  [ "$status" -eq 0 ]
  [ ! -e "$STATE/refused.tsv" ]
}

@test "hook denied: rows older than 14 days are dropped as it writes, and no python is exit 0" {
  mkdir -p "$STATE"
  printf '2000-01-01T00:00:00Z\told-session\tabc\n' > "$STATE/refused.tsv"
  run hook_denied Bash session-lead 'ls'
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$STATE/refused.tsv")" -eq 1 ]
  ! grep -q old-session "$STATE/refused.tsv" || { echo "an old row survived"; false; }
  empty="$BATS_TEST_TMPDIR/empty"; mkdir -p "$empty"
  run env -i PATH="$empty" HOME="$HOME" /bin/sh "$BIN/peer-console" hook denied <<< '{}'
  [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "settings: prints the one PermissionDenied entry and edits nothing" {
  run peer-console settings
  [ "$status" -eq 0 ]
  [[ "$output" == *'"PermissionDenied"'*'"matcher": "Bash"'*'"timeout": 5'*'[ -x ~/bin/peer-console ] && exec ~/bin/peer-console hook denied || true'* ]]
  [ ! -e "$HOME/.claude" ]
  run peer-console settings extra
  [ "$status" -eq 2 ]
}

@test "run: a command the hook recorded for this session sends nothing, exits 3 and names stage" {
  hook_denied Bash session-lead 'peer-console run -- git  push'
  run --separate-stderr peer-console run -- git push
  [ "$status" -eq 3 ]
  [[ "$output" == *"state=refused"*"why=refused-before"* ]]
  [[ "$stderr" == *'refused in this session: hand it over with peer-console stage --why "<reason>" -- <command>'* ]]
  [ "$(nsends)" -eq 0 ]
  grep -q $'\trun\trefused:refused-before\t' "$STATE/audit.log"
  # whitespace differences still match
  run peer-console run -- git     push
  [ "$status" -eq 3 ]; [[ "$output" == *"why=refused-before"* ]]
  [ "$(nsends)" -eq 0 ]
}

@test "run: the same command from another session runs, and a reworded one runs" {
  hook_denied Bash session-other 'git push'
  frames 1 "[$DONE]"
  run peer-console run -- git push
  [ "$status" -eq 0 ]
  [ "$(nsends)" -eq 1 ]
  hook_denied Bash session-lead 'git push'
  frames 2 "[$DONE]"
  run peer-console run --timeout 1 -- git push origin
  [ "$(nsends)" -eq 2 ]
  [[ "$output" != *"why=refused-before"* ]]
}

@test "stage: a command the hook recorded for this session is staged all the same" {
  hook_denied Bash session-lead 'git push'
  banner_frames
  run peer-console stage --why 'denied' -- git push
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == state=staged* ]]
}

@test "status: refused-net counts the digests recorded and the runs it refused" {
  run peer-console status
  [[ "$output" == *"refused-net: not wired"*"peer-console settings"* ]]
  hook_denied Bash session-lead 'git push'
  run peer-console run -- git push
  [ "$status" -eq 3 ]
  run peer-console status
  [[ "$output" == *"refused-net: 1 digests recorded, 1 refused"* ]]
}
