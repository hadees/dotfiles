# TEST STAND-IN for dot_local/libexec/workboard/pane_iterm.py, the child that
# speaks `workboard-pane/1` (step 4b builds the real one). It touches no iTerm2:
# it checks every server message against the protocol and answers from a
# scripted world. Not product code; never deployed. A step that finds it wrong
# hands back; it does not patch it.
#
# Run as `python3 -I -B pane_iterm.py` with private pipes. The world comes from
# $WORKBOARD_PANE_SCENARIO, else the first line of `pane_iterm.scenario` beside
# this file as it is invoked (not its realpath), else `happy`. Worlds:
#   happy                        every phase succeeds
#   not-shown no-tab no-answer unsupported     fail at resolve with that word
#   permission-denied timeout    fail at prepare (approval denied / not answered)
#   parent-lost                  fail at prepare as stale-binding
#   focus-change                 fail at navigate as stale-binding
#   hang                         read everything, answer nothing, end at EOF
#   die-after-ready              exit 1 without an event on the navigate message
# bad-url and protocol-error come from the messages, not the world. Exit 0 after
# done, failed, abort or EOF; a line is a message only once its newline arrives.
import json
import os
import re
import signal
import sys

LINE_CAP = 16384
FAIL_AT = {
    "not-shown": ("resolve", "not-shown"),
    "no-tab": ("resolve", "no-tab"),
    "no-answer": ("resolve", "no-answer"),
    "unsupported": ("resolve", "unsupported"),
    "permission-denied": ("prepare", "permission-denied"),
    "timeout": ("prepare", "timeout"),
    "parent-lost": ("prepare", "stale-binding"),
    "focus-change": ("navigate", "stale-binding"),
}
CANDIDATE = {
    "v": 1,
    "event": "candidate",
    "session": "00000000-0000-4000-8000-0000000000a1",
    "lead": "00000000-0000-4000-8000-0000000000a2",
    "dir": "/wb-fixture/code/proj-one",
}
URL = re.compile(r"http://127\.0\.0\.1:([0-9]+)/enter/[A-Za-z0-9_-]+(#[grs]=[A-Za-z0-9_.~%-]+)?")


def say(**event):
    print(json.dumps(dict(v=1, **event), separators=(",", ":")), flush=True)


def fail(why):
    say(event="failed", why=why)
    sys.exit(0)


def world():
    name = os.environ.get("WORKBOARD_PANE_SCENARIO")
    if not name:
        try:
            with open(os.path.splitext(os.path.abspath(__file__))[0] + ".scenario", encoding="utf-8") as f:
                name = f.readline().strip()
        except OSError:
            name = ""
    return name or "happy"


def read():
    """The next message as a dict; None at EOF; protocol-error on anything else."""
    raw = sys.stdin.buffer.readline(LINE_CAP + 2)
    if not raw.endswith(b"\n") and len(raw) <= LINE_CAP + 1:
        return None
    if len(raw) > LINE_CAP + 1:
        fail("protocol-error")
    try:
        msg = json.loads(raw[:-1].decode("utf-8"))
    except ValueError:
        fail("protocol-error")
    if not isinstance(msg, dict) or type(msg.get("v")) is not int or msg["v"] != 1:
        fail("protocol-error")
    return msg


def want(msg, **fields):
    """msg has exactly v, op and these fields, each passing its check."""
    if set(msg) != {"v", "op"} | set(fields):
        fail("protocol-error")
    for key, ok in fields.items():
        if not ok(msg[key]):
            fail("protocol-error")


def is_str(x):
    return type(x) is str and x != ""


def is_port(x):
    return type(x) is int and 1 <= x <= 65535


def main():
    signal.alarm(60)  # a test that forgets to close the pipe cannot leak a child
    kind = world()
    if kind != "happy" and kind not in FAIL_AT and kind not in ("hang", "die-after-ready"):
        sys.exit("pane_iterm stand-in: unknown scenario " + kind)
    at, why = FAIL_AT.get(kind, (None, None))

    if kind == "hang":
        while read() is not None:
            pass
        return

    msg = read()
    if msg is None:
        return
    if msg.get("op") != "resolve":
        fail("protocol-error")
    want(msg, port=is_port)
    port = msg["port"]
    if at == "resolve":
        fail(why)
    say(**{k: v for k, v in CANDIDATE.items() if k != "v"})

    msg = read()
    if msg is None:
        return
    if msg.get("op") == "abort":
        want(msg)
        return
    if msg.get("op") != "prepare":
        fail("protocol-error")
    want(msg, repo=is_str)
    if at == "prepare":
        fail(why)
    say(event="ready")

    msg = read()
    if msg is None:
        return
    if msg.get("op") == "abort":
        want(msg)
        return
    if msg.get("op") != "navigate":
        fail("protocol-error")
    want(msg, url=is_str)
    if kind == "die-after-ready":
        sys.exit(1)
    hit = URL.fullmatch(msg["url"])
    if not hit or hit.group(1) != str(port):
        fail("bad-url")
    if at == "navigate":
        fail(why)
    say(event="done")


if __name__ == "__main__":
    main()
