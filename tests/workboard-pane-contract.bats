#!/usr/bin/env bats

# The `workboard-pane/1` contract between the work board's server and the helper
# that navigates a Board pane: the fixture (tests/fixtures/workboard/
# pane-bridge.json) and the stand-in child (tests/workboard-stubs/pane_iterm.py)
# that both implementations are built against. The fixture holds the frozen
# messages and one scenario per path through them; the stand-in speaks them.
# Nothing here reads product code, iTerm2 or the board server. The words, caps
# and bounds below are written out again from the plan, not read from the
# fixture, so a fixture that drifts from the plan fails here. All names are
# fixtures (see CLAUDE.md).

bats_require_minimum_version 1.5.0

load helpers/workboard

setup() {
  wb_setup
  T="$BATS_TEST_TMPDIR"
  STAND_IN="$WB_STUBS/pane_iterm.py"
  FIXTURE="$WB_FIXTURES/pane-bridge.json"
  export STAND_IN FIXTURE

  # What each test shares: the fixture, an independent copy of the protocol's
  # grammar, and a runner for the stand-in.
  cat > "$T/pre.py" <<'PY'
import json, os, re, subprocess, sys

FIX = json.load(open(os.environ["FIXTURE"], encoding="utf-8"))
STAND_IN = os.environ["STAND_IN"]
UUID = re.compile(r"^00000000-0000-4000-8000-0000000000[0-9a-f]{2}$")
HELPER_WORDS = ["not-shown", "no-tab", "no-answer", "unsupported", "permission-denied", "timeout",
                "stale-binding", "bad-url", "protocol-error"]
SERVER_ONLY = ["runtime-missing", "not-on-board", "link-failed", "busy", "art-failed", "refused"]
CAP = 16384

# server -> helper: the extra fields each op carries, and what may follow it.
FIELDS = {"resolve": {"port"}, "prepare": {"repo"}, "navigate": {"url"}, "abort": set()}
NEXT = {"start": {"resolve": "candidate"}, "candidate": {"prepare": "ready", "abort": "end"},
        "ready": {"navigate": "end", "abort": "end"}}


def first_bad(lines):
    """Index of the first line the helper must refuse, or None when all are well formed and in order."""
    state = "start"
    for i, line in enumerate(lines):
        try:
            msg = json.loads(line) if isinstance(line, str) else line
        except ValueError:
            return i
        if not isinstance(msg, dict) or type(msg.get("v")) is not int or msg["v"] != 1:
            return i
        op = msg.get("op")
        if state not in NEXT or op not in NEXT[state] or set(msg) != {"v", "op"} | FIELDS[op]:
            return i
        if op == "resolve" and not (type(msg["port"]) is int and 1 <= msg["port"] <= 65535):
            return i
        if op in ("prepare", "navigate") and not (type(msg[min(FIELDS[op])]) is str and msg[min(FIELDS[op])]):
            return i
        state = NEXT[state][op]
    return None


def events_ok(events):
    """helper -> server: each event's exact keys, in order, `failed` only last."""
    order = ["candidate", "ready", "done"]
    seen = -1
    for n, e in enumerate(events):
        if not isinstance(e, dict) or e.get("v") != 1 or type(e.get("v")) is not int:
            return False
        kind = e.get("event")
        if kind == "failed":
            if set(e) != {"v", "event", "why"} or e["why"] not in HELPER_WORDS or n != len(events) - 1:
                return False
        elif kind in order:
            want = {"v", "event"} | ({"session", "lead", "dir"} if kind == "candidate" else set())
            if set(e) != want or order.index(kind) != seen + 1:
                return False
            if kind == "candidate" and not (UUID.match(e["session"]) and UUID.match(e["lead"]) and e["dir"].startswith("/wb-fixture/")):
                return False
            seen += 1
        else:
            return False
    return True


def wire(lines, unterminated=False):
    """The bytes the server would write: each message compact on its own line."""
    out = []
    for line in lines:
        out.append((line if isinstance(line, str) else json.dumps(line, separators=(",", ":"))).encode("utf-8"))
    body = b"\n".join(out)
    return body if unterminated or not out else body + b"\n"


def run(data, scenario=None, env_extra=None, timeout=20):
    env = {"PATH": os.environ["PATH"]}
    if scenario:
        env["WORKBOARD_PANE_SCENARIO"] = scenario
    env.update(env_extra or {})
    p = subprocess.run([sys.executable, "-I", "-B", STAND_IN], input=data, env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    events = [json.loads(l) for l in p.stdout.decode("utf-8").splitlines()]
    return p, events
PY
}

teardown() {
  wb_teardown
}

# The python snippets below run under the same -I -B as the product code.
py() {
  { cat "$T/pre.py"; cat; } > "$T/snippet.py"
  $WB_PY "$T/snippet.py"
}

@test "fixture: the document has the frozen shape" {
  run py <<'PY'
assert FIX["protocol"] == "workboard-pane/1" and FIX["v"] == 1
assert FIX["line_cap_bytes"] == CAP
assert FIX["bounds_s"] == {"read": 5, "approval": 600, "navigate": 5, "parent_budget": 620}
assert FIX["helper_failure_words"] == HELPER_WORDS
assert FIX["server_only_words"] == SERVER_ONLY
assert set(FIX["server_to_helper"]) == set(FIELDS)
assert {k: set(v) for k, v in FIX["server_to_helper"].items()} == FIELDS
assert set(FIX["helper_to_server"]) == {"candidate", "ready", "done", "failed"}
t = FIX["tuple"]
assert UUID.match(t["session"]) and UUID.match(t["lead"]) and t["session"] != t["lead"]
assert t["dir"].startswith("/wb-fixture/") and 1 <= t["port"] <= 65535
names = [s["name"] for s in FIX["scenarios"]]
assert len(names) == len(set(names)), "duplicate scenario names"
for s in FIX["scenarios"]:
    extra = set(s) - {"name", "world", "send", "expect", "exit", "note", "unterminated"}
    assert not extra and {"name", "world", "send", "expect", "exit"} <= set(s), (s["name"], extra)
# Every helper failure word has a scenario that produces it.
produced = {e["why"] for s in FIX["scenarios"] for e in s["expect"] if e.get("event") == "failed"}
assert produced == set(HELPER_WORDS), set(HELPER_WORDS) ^ produced
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "fixture: each scenario's messages obey the grammar, and the protocol-error ones break it" {
  run py <<'PY'
for s in FIX["scenarios"]:
    sent = s["send"][:-1] if s.get("unterminated") else s["send"]
    bad = first_bad(sent)
    refused = s["expect"][-1:] == [{"v": 1, "event": "failed", "why": "protocol-error"}]
    if s["name"].startswith("pe-"):
        assert refused and bad == len(sent) - 1, (s["name"], bad, len(sent))
    else:
        assert not refused and bad is None, (s["name"], bad)
    assert events_ok(s["expect"]), s["name"]
    # An exit other than 0 is the helper dying, which sends no event of its own.
    assert s["exit"] in (0, 1) and (s["exit"] == 0 or s["world"] == "die-after-ready"), s["name"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "fixture: the link cases hold the valid shapes and each way a link is wrong" {
  run py <<'PY'
from urllib.parse import urlsplit
c = FIX["url_cases"]
port = c["port"]

def valid(url):
    """The plan's rule, spelled with urllib rather than the stand-in's pattern."""
    if url != url.strip() or any(ord(ch) <= 32 for ch in url):
        return False
    u = urlsplit(url)
    if u.scheme != "http" or u.hostname != "127.0.0.1" or u.username or u.password or u.query:
        return False
    if u.netloc != "127.0.0.1:%d" % port:
        return False
    nonce = u.path[len("/enter/"):]
    if not u.path.startswith("/enter/") or not nonce or "/" in nonce:
        return False
    if u.fragment:
        key, _, val = u.fragment.partition("=")
        if key not in ("g", "r", "s") or not val or "#" in val or "/" in val:
            return False
    elif url.endswith("#"):
        return False
    return True

assert len(c["valid"]) >= 4 and len(c["invalid"]) >= 10
for url in c["valid"]:
    assert valid(url), url
for case in c["invalid"]:
    assert set(case) == {"url", "why"} and case["why"], case
    assert not valid(case["url"]), case
assert any("#g=" in u for u in c["valid"]) and any("#r=" in u for u in c["valid"]) and any("#s=" in u for u in c["valid"])
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: every scenario produces the fixture's events and exit status" {
  run py <<'PY'
bad = []
for s in FIX["scenarios"]:
    p, events = run(wire(s["send"], s.get("unterminated", False)), s["world"])
    if events != s["expect"] or p.returncode != s["exit"] or p.stderr:
        bad.append((s["name"], events, p.returncode, p.stderr[:200]))
assert not bad, bad
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: a link is navigated to only when the fixture calls it valid" {
  run py <<'PY'
c = FIX["url_cases"]
t = FIX["tuple"]
start = [{"v": 1, "op": "resolve", "port": c["port"]}, {"v": 1, "op": "prepare", "repo": t["repo"]}]
ok = [{"v": 1, "event": "candidate", "session": t["session"], "lead": t["lead"], "dir": t["dir"]},
      {"v": 1, "event": "ready"}]
bad = []
for url in c["valid"] + [i["url"] for i in c["invalid"]]:
    good = url in c["valid"]
    p, events = run(wire(start + [{"v": 1, "op": "navigate", "url": url}]), "happy")
    want = ok + [{"v": 1, "event": "done"} if good else {"v": 1, "event": "failed", "why": "bad-url"}]
    if events != want or p.returncode != 0:
        bad.append((url, events))
assert not bad, bad
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: a line of the capped size is read and one byte more is protocol-error" {
  run py <<'PY'
resolve = json.dumps({"v": 1, "op": "resolve", "port": FIX["tuple"]["port"]}, separators=(",", ":")).encode()
for pad, first in ((CAP - len(resolve), "candidate"), (CAP + 1 - len(resolve), "failed")):
    line = resolve + b" " * pad + b"\n"
    assert len(line) - 1 == CAP + (first == "failed")
    p, events = run(line, "happy")
    assert [e["event"] for e in events] == [first], (pad, events)
    if first == "failed":
        assert events[0]["why"] == "protocol-error" and p.returncode == 0
# Far over the cap: refused without reading the rest of the line.
p, events = run(b"x" * (10 * CAP) + b"\n", "happy")
assert events == [{"v": 1, "event": "failed", "why": "protocol-error"}] and p.returncode == 0
# Not UTF-8.
p, events = run(b'{"v":1,"op":"resolve","port":\xff}\n', "happy")
assert events == [{"v": 1, "event": "failed", "why": "protocol-error"}] and p.returncode == 0
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: the hang world answers nothing and waits for EOF" {
  run py <<'PY'
import time
t = time.time()
p = subprocess.Popen([sys.executable, "-I", "-B", STAND_IN], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     env={"PATH": os.environ["PATH"], "WORKBOARD_PANE_SCENARIO": "hang"})
p.stdin.write(wire([{"v": 1, "op": "resolve", "port": 47601}]))
p.stdin.flush()
time.sleep(1)
assert p.poll() is None, "it ended before EOF"
p.stdin.close()
out = p.stdout.read()
p.wait(timeout=10)
assert out == b"" and p.returncode == 0 and time.time() - t >= 1
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: the world comes from the environment, else the file beside it, else happy" {
  mkdir "$T/mods"
  ln -s "$STAND_IN" "$T/mods/pane_iterm.py"
  run py <<'PY'
mods = os.path.join(os.environ["BATS_TEST_TMPDIR"], "mods")
data = wire([{"v": 1, "op": "resolve", "port": 47601}])

def via_link(env):
    p = subprocess.run([sys.executable, "-I", "-B", os.path.join(mods, "pane_iterm.py")], input=data,
                       env=dict({"PATH": os.environ["PATH"]}, **env), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    return [e.get("why", e["event"]) for e in map(json.loads, p.stdout.decode().splitlines())]

assert via_link({}) == ["candidate"]
open(os.path.join(mods, "pane_iterm.scenario"), "w").write("not-shown\n")
assert via_link({}) == ["not-shown"]
assert via_link({"WORKBOARD_PANE_SCENARIO": "happy"}) == ["candidate"]
p = subprocess.run([sys.executable, "-I", "-B", STAND_IN], input=data, env={"PATH": os.environ["PATH"], "WORKBOARD_PANE_SCENARIO": "no-such-world"},
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
assert p.returncode == 1 and p.stdout == b"" and b"unknown scenario" in p.stderr
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "stand-in: parses under -I -B, is headed as a stand-in and imports nothing that reaches iTerm2 or the network" {
  [[ "$(head -n 1 "$STAND_IN")" == "# TEST STAND-IN"* ]]
  run $WB_PY - "$STAND_IN" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])
mods = {a.name.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.Import) for a in n.names}
mods |= {n.module.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.ImportFrom)}
assert mods <= {"json", "os", "re", "signal", "sys"}, mods
assert not [n for n in ast.walk(tree) if isinstance(n, ast.Attribute) and n.attr == "argv"], "argv is not read"
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "fixture and stand-in hold only synthetic UUIDs, paths and labels" {
  run $WB_PY - "$FIXTURE" "$STAND_IN" <<'PY'
import re, sys
bad = []
for path in sys.argv[1:]:
    text = open(path, encoding="utf-8").read()
    for u in re.findall(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", text):
        if not re.match(r"^00000000-0000-4000-8000-0000000000[0-9a-f]{2}$", u): bad.append((path, u))
    if re.search(r"github\.com|@[A-Za-z][\w-]*\.[A-Za-z]+|/(Users|home|private|var|tmp|opt|etc)/", text): bad.append((path, "a real-looking name or path"))
assert not bad, bad
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "nothing in this file wrote a __pycache__ beside the stand-in" {
  wb_no_pycache
  [ ! -e "$WB_STUBS/__pycache__" ]
}
