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
import importlib.util, json, os, sys, threading, time, types

spec = importlib.util.spec_from_file_location("postbox_wake", os.environ["PLUGIN"])
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)
plugin.START_SECONDS = 0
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
assert not ctx.injected and "due QuietFox" not in calls()
PY
  git config --file "$GIT_CONFIG_GLOBAL" postbox.agent.hermes-inject false
  rm "$STUB/postbox-agent.calls"
  drive <<'PY'
ctx = start(Cli())
until(lambda: calls("notice"))
passes()
assert calls("open")[0].endswith("--wake notice")
assert not ctx.injected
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

@test "a gate's decline injects nothing" {
  mail 7 BoldOwl
  echo 3 > "$STUB/due.QuietFox.rc"
  drive <<'PY'
ctx = start(Cli())
until(lambda: "due QuietFox" in calls())
passes()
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
hook(tool_name="mcp__postbox__send_message", args={"to": ["BoldOwl"]}, result='{"ok": true}',
     session_id="s")
path = stub + "/courier.stdin"
until(lambda: os.path.exists(path) and os.path.getsize(path))
with open(path) as f:
    assert json.load(f) == {
        "tool_name": "mcp__postbox__send_message", "cwd": os.getcwd(),
        "tool_input": {"to": ["BoldOwl"]}, "tool_response": '{"ok": true}',
    }
assert calls("courier", "postbox") == ["courier"]
PY
  [ "$(cat "$STUB/courier.sender")" = QuietFox ]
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
PY
  export POSTBOX_AGENT_POSTBOX="$BATS_TEST_TMPDIR/nothing-here"
  drive <<'PY'
ctx = start(Cli())
until(lambda: threading.active_count() == 1)  # no state directory: the thread ends
assert ctx.hooks["post_tool_call"](tool_name="mcp__postbox__send_message", args={}) is None
assert ctx.hooks["pre_llm_call"]() is None
PY
}
