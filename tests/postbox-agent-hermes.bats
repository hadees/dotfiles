#!/usr/bin/env bats

# The postbox-wake Hermes plugin, imported by a small driver with a stand-in for
# Hermes' plugin context: no Hermes, no profile, no store. postbox-agent and
# postbox are the stubs of tests/fixtures/agent-peers.

load helpers/agent-peers

setup() {
  # Pin python3 while HOME is still real: an asdf shim first on PATH finds no
  # version under the fake HOME and exits 126 instead of running.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/bin"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  agent_peers_stubs
  ln -s "$AGENT_PEERS_BIN/postbox-agent" "$HOME/bin/postbox-agent"
  STUB="$BATS_TEST_TMPDIR/stub"
  export CLAUDE_PEER_AGENT=hermes POSTBOX_AGENT_TICK=0.1
  export PLUGIN="$BATS_TEST_DIRNAME/../dot_local/share/postbox-agent/hermes/postbox-wake/__init__.py"

  cat > "$BATS_TEST_TMPDIR/driver.py" <<'PY'
import importlib.util, json, os, re, sys, threading, time, types

spec = importlib.util.spec_from_file_location("postbox_wake", os.environ["PLUGIN"])
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)
plugin.START_WAIT = 0
stub = os.environ["BATS_TEST_TMPDIR"] + "/stub"


def put(name, text=""):
    with open(f"{stub}/{name}", "w") as f:
        f.write(text + "\n")


def calls(prefix="", tool="postbox-agent"):
    try:
        with open(f"{stub}/{tool}.calls") as f:
            return [line for line in f.read().splitlines() if line.startswith(prefix)]
    except FileNotFoundError:
        return []


def until(test, seconds=10):
    end = time.time() + seconds
    while not test():
        assert time.time() < end, f"timed out; calls: {calls()}"
        time.sleep(0.02)


def passes(n=3):
    """Wait for n whole passes of the thread from now."""
    seen = len(calls("due QuietFox --peek"))
    until(lambda: len(calls("due QuietFox --peek")) > seen + n)


def log(event=""):
    try:
        with open(os.environ["BATS_TEST_TMPDIR"] + "/state/logs/courier.log") as f:
            return [line for line in f.read().splitlines() if event in line]
    except FileNotFoundError:
        return []


class Cli:
    _agent_running = False


class Ctx:
    def __init__(self, cli):
        self._manager = types.SimpleNamespace(_cli_ref=cli)
        self.hooks, self.injected, self.accept = {}, [], True

    def register_hook(self, name, callback):
        self.hooks[name] = callback

    def inject_message(self, content):
        self.injected.append(content)
        return self.accept


def start(cli=None):
    ctx = Ctx(cli)
    plugin.register(ctx)
    return ctx


exec(sys.stdin.read())
PY
}

# Runs the scenario on stdin against the plugin; -B keeps __pycache__ out of
# the source tree, where chezmoi would deploy it.
drive() {
  python3 -I -B "$BATS_TEST_TMPDIR/driver.py"
}

mail() { # newest senders
  mkdir -p "$STUB"
  printf '1\t%s\t%s\n' "$1" "$2" > "$STUB/due.QuietFox"
}

@test "outside the Hermes pane, or without postbox-agent, the plugin does nothing" {
  CLAUDE_PEER_AGENT=codex drive <<'PY'
ctx = start(Cli())
assert not ctx.hooks and threading.active_count() == 1
PY
  rm "$HOME/bin/postbox-agent"
  drive <<'PY'
ctx = start(Cli())
assert not ctx.hooks and threading.active_count() == 1
PY
  [ ! -e "$STUB/postbox-agent.calls" ]
}

@test "an idle CLI is opened once with inject, woken once per newest mail and closed at exit" {
  mail 7 BoldOwl,RedPond
  drive <<'PY'
ctx = start(Cli())
assert sorted(ctx.hooks) == ["post_tool_call", "pre_llm_call"]
until(lambda: ctx.injected)
passes()
assert ctx.injected == ["stub wake for QuietFox from BoldOwl,RedPond"]
assert calls("open") == [f"open hermes --dir {os.getcwd()} --pid {os.getpid()} --wake inject"]
assert calls("told") == ["told QuietFox 7 --wake BoldOwl"]
put("due.QuietFox", "1\t8\tRedPond")
until(lambda: len(ctx.injected) == 2)
passes()
assert calls("told")[1:] == ["told QuietFox 8 --wake RedPond"]
assert len(ctx.injected) == 2 and not calls("notice")
put("pid", str(os.getpid()))
PY
  grep -qxF "close QuietFox --pid $(cat "$STUB/pid")" "$STUB/postbox-agent.calls"
}

@test "no CLI reference, or the switch off, opens with notice and never injects" {
  mail 7 BoldOwl
  drive <<'PY'
ctx = start(None)
until(lambda: calls("notice"))
passes()
assert calls("open")[0].endswith("--wake notice")
assert calls("notice") == ["notice QuietFox 7 BoldOwl"]
assert not ctx.injected and calls().count("due QuietFox") == 1
# `notice` left the mail untold: its line waits for the model, and the model
# call marks it told
context = ctx.hooks["pre_llm_call"]()["context"]
assert context.endswith("stub unread for QuietFox from BoldOwl"), context
until(lambda: calls("told"))
assert calls("told") == ["told QuietFox 7"]
passes()
assert len(calls("notice")) == 1 and calls().count("due QuietFox") == 1
PY
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  rm -f "$STUB/postbox-agent.calls" "$STUB/told.QuietFox" "$STUB/noticed.QuietFox"
  drive <<'PY'
ctx = start(Cli())
until(lambda: calls("notice"))
passes()
assert calls("open")[0].endswith("--wake notice")
assert not ctx.injected
PY
}

@test "a noticed mail that is read before any model call leaves no line" {
  mail 7 BoldOwl
  drive <<'PY'
ctx = start(None)
until(lambda: calls("notice"))
os.remove(stub + "/due.QuietFox")
passes()
context = ctx.hooks["pre_llm_call"]()["context"]
assert context == "stub note for QuietFox", context
PY
}

@test "a CLI reference that comes after a notice still wakes for that mail" {
  mail 7 BoldOwl
  drive <<'PY'
ctx = start(None)
until(lambda: calls("notice"))
ctx._manager._cli_ref = Cli()
until(lambda: ctx.injected)
passes()
assert ctx.injected == ["stub wake for QuietFox from BoldOwl"]
assert calls("told") == ["told QuietFox 7 --wake BoldOwl"]
assert len(calls("notice")) == 1
PY
}

@test "the notice waits out a running turn and is not sent for a mail a gate declines" {
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  mail 7 BoldOwl
  drive <<'PY'
cli = Cli()
cli._agent_running = True
ctx = start(cli)
passes()
assert not calls("notice") and "due QuietFox" not in calls()
put("due.QuietFox.rc", "3")  # postbox.agent.wake false, or past a cap
cli._agent_running = False
passes()
assert not calls("notice") and calls().count("due QuietFox") == 1
assert ctx.hooks["pre_llm_call"]()["context"].endswith("stub unread for QuietFox from BoldOwl")
os.remove(stub + "/due.QuietFox.rc")
put("due.QuietFox", "1\t8\tBoldOwl")
until(lambda: calls("notice"))
assert calls("notice") == ["notice QuietFox 8 BoldOwl"]
PY
}

@test "a model call during the gated ask holds the notice back" {
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  drive <<'PY'
ctx = start(Cli())
passes()
real = plugin.subprocess.run

def run(argv, **kwargs):
    done = real(argv, **kwargs)
    if argv[1] == "due" and argv[-1] != "--peek":
        ctx.hooks["pre_llm_call"]()
    return done

plugin.subprocess.run = run
put("due.QuietFox", "1\t7\tBoldOwl")
until(lambda: calls("told"))
passes()
assert calls("told") == ["told QuietFox 7"]
assert not calls("notice")
PY
}

@test "the notice names what the gated ask returned" {
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  drive <<'PY'
ctx = start(Cli())
passes()
real = plugin.subprocess.run

def run(argv, **kwargs):
    if argv[1] == "due" and argv[-1] != "--peek":
        put("due.QuietFox", "1\t8\tRedPond")
    return real(argv, **kwargs)

plugin.subprocess.run = run
put("due.QuietFox", "1\t7\tBoldOwl")
until(lambda: calls("notice"))
passes()
assert calls("notice") == ["notice QuietFox 8 RedPond"]
PY
}

@test "a model call while the thread is looking or waking does not get the mail twice" {
  drive <<'PY'
class Wakes(Ctx):
    def inject_message(self, content):
        self.during = self.hooks["pre_llm_call"]()  # the turn the wake starts
        return super().inject_message(content)

cli = Cli()
cli._agent_running = True
ctx = Wakes(cli)
plugin.register(ctx)
hook = ctx.hooks["pre_llm_call"]
passes()
hook()  # the note
real, raced, after = plugin.subprocess.run, [], []

def run(argv, **kwargs):
    done = real(argv, **kwargs)
    # a model call that takes the line while a `due --peek` runs, and one at
    # the start of the next pass
    if ctx.racing and argv[-1] == "--peek" and not raced:
        context = hook()
        if context:
            raced.append(context)
    elif ctx.racing and argv[1] == "told" and not after:
        after.append(hook())
    return done

ctx.racing = False
plugin.subprocess.run = run
put("due.QuietFox", "1\t7\tBoldOwl")
until(lambda: calls("text QuietFox unread"))
passes()
ctx.racing = True
until(lambda: after)
assert after == [None], after
ctx.racing = False
put("due.QuietFox", "1\t8\tBoldOwl")
cli._agent_running = False
until(lambda: ctx.injected)
assert ctx.during is None, ctx.during
PY
}

@test "the pane waits for the CLI reference and opens the moment it appears" {
  drive <<'PY'
plugin.START_WAIT = 600
ctx = start(None)
time.sleep(1.2)
assert not calls("open")
ctx._manager._cli_ref = Cli()
until(lambda: log("opened:"), seconds=5)
assert len(calls("open")) == 1 and calls("open")[0].endswith("--wake inject")
line = log("opened:")[0].split(" ", 1)[1]
assert re.fullmatch(r"agent: QuietFox \(hermes\): opened: wake inject after [1-9]\d* s", line), line
PY
}

@test "with no reference in time the pane opens as notice, and a late one moves it to inject once" {
  drive <<'PY'
plugin.START_WAIT = 1
ctx = start(None)
until(lambda: log("opened: wake notice after "))
assert calls("open")[0].endswith("--wake notice")
put("due.QuietFox", "1\t7\tBoldOwl")
until(lambda: calls("notice"))
ctx._manager._cli_ref = Cli()
until(lambda: log("wake is now inject: the CLI reference came after "))
put("due.QuietFox", "1\t8\tBoldOwl")
until(lambda: ctx.injected)
passes()
assert [c.rsplit(" ", 1)[1] for c in calls("open")] == ["notice", "inject"]
assert len(log("wake is now inject")) == 1 and not calls("close")
PY
}

@test "a second open that fails is tried again at the next pass" {
  drive <<'PY'
ctx = start(None)
passes()
put("open.rc", "1")
ctx._manager._cli_ref = Cli()
until(lambda: len(calls("open")) > 2)
assert not log("wake is now inject")
os.remove(stub + "/open.rc")
until(lambda: log("wake is now inject"))
seen = len(calls("open"))
passes()
assert len(calls("open")) == seen
PY
}

@test "with the switch off a late reference changes nothing" {
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  drive <<'PY'
ctx = start(None)
passes()
ctx._manager._cli_ref = Cli()
passes()
assert len(calls("open")) == 1 and calls("open")[0].endswith("--wake notice")
PY
}

@test "a running turn is never injected into, nor is the gated check asked" {
  mail 7 BoldOwl
  drive <<'PY'
cli = Cli()
cli._agent_running = True
ctx = start(cli)
passes()
assert not ctx.injected and "due QuietFox" not in calls()
cli._agent_running = False
until(lambda: ctx.injected)
PY
}

@test "a turn that starts while the gated check runs gets no inject" {
  mail 7 BoldOwl
  drive <<'PY'
class Starts(Cli):
    @property
    def _agent_running(self):
        return "due QuietFox" in calls()

ctx = start(Starts())
until(lambda: "due QuietFox" in calls())
passes()
assert not ctx.injected and not calls("told")
assert "stub unread" in ctx.hooks["pre_llm_call"]()["context"]
PY
}

@test "a CLI that no longer says whether it is busy is declined, and counted once" {
  mail 7 BoldOwl
  drive <<'PY'
ctx = start(types.SimpleNamespace())
passes()
ctx._manager._cli_ref._agent_running = None
passes()
assert not ctx.injected and "due QuietFox" not in calls()
PY
  [ "$(grep -c 'agent: QuietFox (hermes): declined: cannot see whether Hermes is busy$' \
    "$BATS_TEST_TMPDIR/state/logs/courier.log")" -eq 1 ]
}

@test "a declined mail is asked once: again for a larger id, or after a failed peek" {
  mail 7 BoldOwl
  echo 3 > "$STUB/due.QuietFox.rc"
  drive <<'PY'
real, down, failed = plugin.subprocess.run, [], []

def run(argv, **kwargs):
    if down and argv[-1] == "--peek":
        failed.append(argv)
        return plugin.subprocess.CompletedProcess(argv, 3, "", "")
    return real(argv, **kwargs)

def asked():
    return calls().count("due QuietFox")

plugin.subprocess.run = run
ctx = start(Cli())
until(asked)
passes()
assert asked() == 1
put("due.QuietFox", "1\t8\tBoldOwl")
passes()
assert asked() == 2
down.append(True)
until(lambda: len(failed) > 1)
down.clear()
passes()
assert asked() == 3
assert not ctx.injected and not calls("told")
PY
}

@test "while exposed the next model call gets the exposed line and nothing is injected" {
  mail 7 BoldOwl
  echo 4 > "$STUB/due.QuietFox.rc"
  drive <<'PY'
ctx = start(Cli())
until(lambda: calls("text QuietFox exposed"))
passes()
context = ctx.hooks["pre_llm_call"]()["context"]
assert context == "stub note for QuietFox\n\nstub exposed for QuietFox from -", context
assert not ctx.injected and "due QuietFox" not in calls() and not calls("notice")
PY
}

@test "a model call gets the note once and the unread line, starting no process" {
  drive <<'PY'
cli = Cli()
cli._agent_running = True
ctx = start(cli)
passes()
ran = []
real = plugin.subprocess.run, plugin.subprocess.Popen

def watched(real):
    def run(*args, **kwargs):
        if threading.current_thread() is threading.main_thread():
            ran.append(args)
        return real(*args, **kwargs)
    return run

plugin.subprocess.run, plugin.subprocess.Popen = map(watched, real)
hook = ctx.hooks["pre_llm_call"]
assert hook(session_id="s") == {"context": "stub note for QuietFox"}
assert hook(session_id="s") is None
put("due.QuietFox", "1\t7\tBoldOwl")
until(lambda: calls("text QuietFox unread"))
passes()
assert hook(session_id="s") == {"context": "stub unread for QuietFox from BoldOwl"}
until(lambda: calls("told"))
assert calls("told")[0] == "told QuietFox 7"
assert not ran and not ctx.injected
PY
}

@test "the courier's nudge is seen without waiting for the tick" {
  export POSTBOX_AGENT_TICK=600
  drive <<'PY'
ctx = start(Cli())
until(lambda: calls("due QuietFox --peek"))
put("due.QuietFox", "1\t7\tBoldOwl")
agents = os.environ["BATS_TEST_TMPDIR"] + "/state/agents"
os.makedirs(agents)
open(agents + "/QuietFox.nudge", "w").close()
until(lambda: ctx.injected, seconds=5)
PY
}

@test "a postbox send goes to the courier under the pane's name; other tools do not" {
  drive <<'PY'
ctx = start(Cli())
passes()
hook = ctx.hooks["post_tool_call"]
hook(tool_name="terminal", args={"command": "ls"}, result="x")
path = stub + "/courier.stdin"
inner = {"deliveries": [{"payload": {"to": ["BoldOwl"]}}]}
reply = {"to": ["RedPond"], "subject": "s"}

def handed(result, args={"message_id": 1}):
    """The payload the courier got for one reply_message."""
    if os.path.exists(path):
        os.remove(path)
    hook(tool_name="mcp__postbox__reply_message", args=args, result=result, status="ok", session_id="s")
    until(lambda: os.path.exists(path) and os.path.getsize(path))
    with open(path) as f:
        return json.load(f)

assert handed(json.dumps({"result": json.dumps(inner)})) == {
    "tool_name": "mcp__postbox__reply_message",
    "cwd": os.environ["BATS_TEST_TMPDIR"] + "/state/agents",
    "tool_input": {"message_id": 1}, "tool_response": inner,
}
assert handed(json.dumps({"result": "sent", "structuredContent": inner}))["tool_response"] == inner
assert handed(json.dumps({"result": reply}))["tool_response"] == reply
assert not log("recipients")
assert handed("not json", args={"to": ["BoldOwl"]})["tool_response"] is None
assert not log("recipients")
assert handed("not json")["tool_response"] is None
assert len(log("agent: QuietFox (hermes): sent, recipients not in the result")) == 1
assert calls("courier", "postbox") == ["courier"] * 5
PY
  [ "$(cat "$STUB/courier.sender")" = QuietFox ]
}

@test "a send Hermes reports as failed starts no courier" {
  drive <<'PY'
ctx = start(Cli())
passes()
started, real = [], plugin.subprocess.Popen

def popen(argv, *args, **kwargs):
    if argv[-1] == "courier":
        started.append(argv)
    return real(argv, *args, **kwargs)

plugin.subprocess.Popen = popen
hook = ctx.hooks["post_tool_call"]
hook(tool_name="mcp__postbox__send_message", args={"to": ["BoldOwl"]}, result='{"result": "x"}',
     status="error")
hook(tool_name="mcp__postbox__send_message", args={"to": ["BoldOwl"]},
     result=json.dumps({"error": "no such agent"}))
assert not started
hook(tool_name="mcp__postbox__send_message", args={"to": ["BoldOwl"]}, result='{"result": "x"}')
assert len(started) == 1
PY
}

@test "with postbox down the pane stays quiet" {
  echo 3 > "$BATS_TEST_TMPDIR/stub/open.rc"
  drive <<'PY'
ctx = start(Cli())
until(lambda: threading.active_count() == 1)
assert ctx.hooks["pre_llm_call"]() is None
assert ctx.hooks["post_tool_call"](tool_name="mcp__postbox__send_message", args={}) is None
assert not ctx.injected and not calls("close") and not calls("", "postbox")
PY
}

@test "a failing stub or a raising Hermes call never gets out of the plugin" {
  mail 7 BoldOwl
  drive <<'PY'
class Breaks(Ctx):
    def inject_message(self, content):
        self.injected.append(content)
        raise RuntimeError("boom")

ctx = Breaks(Cli())
plugin.register(ctx)
until(lambda: len(ctx.injected) > 1)  # the thread outlived the first one
put("due.QuietFox", "garbled")
passes()

def broken(*args, **kwargs):
    raise OSError("boom")

plugin.subprocess.Popen = broken
assert ctx.hooks["post_tool_call"](tool_name="mcp__postbox__send_message", args={}) is None
PY
  export POSTBOX_AGENT_POSTBOX="$BATS_TEST_TMPDIR/nothing-here"
  drive <<'PY'
ctx = start(Cli())
until(lambda: threading.active_count() == 1)  # no state directory: the thread ends
assert ctx.hooks["post_tool_call"](tool_name="mcp__postbox__send_message", args={}) is None
assert ctx.hooks["pre_llm_call"]() is None
PY
}
