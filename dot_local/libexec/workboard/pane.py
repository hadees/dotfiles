"""The Board pane's server half: the sleeper page and a wake-up that carries no capability.

    GET  /here         the sleeper page (open: no key, no data)
    POST /here/claim   a wake-up with an empty JSON object; the answer is a state word, never a link

A wake-up starts at most one helper (`pane_iterm.py`, protocol `workboard-pane/1`, line-delimited
JSON on private pipes) that finds the showing Board pane through iTerm2 and navigates that exact pane.
The link goes down the helper's stdin only. This file imports no `iterm2`, spawns nothing when it is
loaded (the CLI loads plug-ins too) and keeps no state on disk. The rule is in `workboard-pane.md`.
"""
import glob
import html
import json
import os
import re
import select
import subprocess
import threading
import time

_HERE = os.path.dirname(os.path.abspath(__file__))
# board.py's CSP, written again because a plug-in cannot import its host; a test compares the two
CSP = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
       "connect-src 'self'")
MARKER = "<!--workboard:art-->"
LINE_CAP = 16384
ART_CAP = 65536
ART_AGE = 60
HELPER_WORDS = ("not-shown", "no-tab", "no-answer", "unsupported", "permission-denied", "timeout",
                "stale-binding", "bad-url", "protocol-error")
SERVER_WORDS = ("runtime-missing", "not-on-board", "link-failed", "busy", "art-failed", "refused")
UUID = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
SGR = re.compile(r"\x1b\[([0-9;]*)m")
GLYPHS = frozenset(" Zz▀▄▬")  # the art's own: space, Z, z, upper and lower half block, eye

# The `pane` status; a process-lifetime tally of fixed names (ctx.count keeps them in the tally too).
_counts = dict.fromkeys(("claims", "resolved", "prepared", "paired") + HELPER_WORDS + SERVER_WORDS, 0)
_lock = threading.Lock()
_job = {"running": False, "last": 0.0, "backoff": 0.0}
_art = {"at": None, "html": None}


def _bump(ctx, name):
    with _lock:
        _counts[name] += 1
    ctx.count("pane_" + name)


def _env_float(name, default):
    try:
        return float(os.environ.get(name) or default)
    except ValueError:
        return float(default)


# --- the sleeper's art: `claude-peer art`, as spans --------------------------------------

def _rgb256(n):
    if n < 16 or n > 255:
        raise ValueError("colour")
    if n >= 232:
        v = 8 + 10 * (n - 232)
        return v, v, v
    n -= 16
    step = lambda i: 0 if i == 0 else 55 + 40 * i  # noqa: E731
    return step(n // 36), step(n // 6 % 6), step(n % 6)


def _sgr(params, st):
    """Apply one SGR sequence to st; anything outside bold, dim, reset and 8-bit or 24-bit colour raises."""
    nums = [int(p) if p else 0 for p in params.split(";")] if params else [0]
    i = 0
    while i < len(nums):
        n = nums[i]
        if n == 0:
            st.update(bold=False, dim=False, fg=None, bg=None)
        elif n == 1:
            st["bold"] = True
        elif n == 2:
            st["dim"] = True
        elif n in (38, 48):
            kind = nums[i + 1] if i + 1 < len(nums) else None
            if kind == 2 and i + 4 < len(nums):
                rgb = tuple(nums[i + 2:i + 5])
                if not all(0 <= c <= 255 for c in rgb):
                    raise ValueError("colour")
                i += 4
            elif kind == 5 and i + 2 < len(nums):
                rgb = _rgb256(nums[i + 2])
                i += 2
            else:
                raise ValueError("colour")
            st["fg" if n == 38 else "bg"] = rgb
        else:
            raise ValueError("sgr")
        i += 1


def _style(st):
    parts = []
    if st["fg"]:
        parts.append("color:rgb(%d,%d,%d)" % st["fg"])
    if st["bg"]:
        parts.append("background:rgb(%d,%d,%d)" % st["bg"])
    if st["bold"]:
        parts.append("font-weight:700")
    if st["dim"]:
        parts.append("opacity:.55")
    return ";".join(parts)


def art_html(text):
    """The art's terminal text as escaped spans. Only the art's glyphs and its SGR vocabulary pass; ValueError otherwise."""
    st = {"bold": False, "dim": False, "fg": None, "bg": None}
    lines = []
    for line in text.rstrip("\n").split("\n"):
        out, pos = [], 0

        def put(seg):
            if not all(c in GLYPHS for c in seg):
                raise ValueError("glyph")
            if seg:
                css = _style(st)
                out.append((css, seg))
        for m in SGR.finditer(line):
            put(line[pos:m.start()])
            _sgr(m.group(1), st)
            pos = m.end()
        put(line[pos:])
        merged = []
        for css, seg in out:
            if merged and merged[-1][0] == css:
                merged[-1] = (css, merged[-1][1] + seg)
            else:
                merged.append((css, seg))
        lines.append("".join('<span style="%s">%s</span>' % (css, html.escape(seg)) if css else html.escape(seg)
                             for css, seg in merged))
    if not any(lines):
        raise ValueError("empty")
    return "\n".join(lines)


def _tool():
    path = os.environ.get("WORKBOARD_CLAUDE_PEER") or os.path.expanduser("~/bin/claude-peer")
    return path if os.path.isfile(path) and os.access(path, os.X_OK) else None


def _make_art():
    tool = _tool()
    if tool is None:
        raise ValueError("tool")
    out = subprocess.run([tool, "art", "--slot", "board", "--frame", "asleep", "--z", "all", "--truecolor"],
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3)
    if out.returncode != 0 or len(out.stdout) > ART_CAP:
        raise ValueError("art")
    return art_html(out.stdout.decode("utf-8"))


def _figure(ctx):
    """The art block for the page, drawn again once the last one is a minute old; a failure is a fixed sentence."""
    with _lock:
        fresh = _art["at"] is not None and time.time() - _art["at"] < ART_AGE
        if fresh:
            return _art["html"]
    try:
        got = _make_art()
    except (ValueError, OSError, subprocess.SubprocessError):
        got = None
        _bump(ctx, "art-failed")
    if got is None:
        got = "The sleeping figure could not be drawn."
    with _lock:
        _art["at"], _art["html"] = time.time(), got
    return got


def _page(ctx):
    path = os.environ.get("WORKBOARD_PANE_HTML") or os.path.expanduser("~/.local/share/workboard/pane.html")
    with open(path, "rb") as f:
        page = f.read().decode("utf-8")
    return page.replace(MARKER, _figure(ctx)).encode("utf-8")


# --- the helper ----------------------------------------------------------------------------

class _Fail(Exception):
    def __init__(self, word):
        Exception.__init__(self, word)
        self.word = word


class _Pipe:
    def __init__(self, proc):
        self.proc, self.buf = proc, b""

    def send(self, **msg):
        line = json.dumps(dict(v=1, **msg), separators=(",", ":")).encode("utf-8") + b"\n"
        try:
            self.proc.stdin.write(line)
            self.proc.stdin.flush()
        except OSError:
            raise _Fail("protocol-error")

    def read(self, until, kinds, keys=()):
        """The next event, which must be one of kinds with exactly these keys; `failed` raises its word."""
        fd = self.proc.stdout.fileno()
        while b"\n" not in self.buf:
            if len(self.buf) > LINE_CAP:
                raise _Fail("protocol-error")
            left = until - time.time()
            if left <= 0 or not select.select([fd], [], [], left)[0]:
                raise _Fail("timeout")
            chunk = os.read(fd, 65536)
            if not chunk:
                raise _Fail("protocol-error")  # the helper ended without an event
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        try:
            msg = json.loads(line.decode("utf-8")) if len(line) <= LINE_CAP else None
        except ValueError:
            msg = None
        if not isinstance(msg, dict) or type(msg.get("v")) is not int or msg["v"] != 1:
            raise _Fail("protocol-error")
        if msg.get("event") == "failed":
            if set(msg) != {"v", "event", "why"} or msg["why"] not in HELPER_WORDS:
                raise _Fail("protocol-error")
            raise _Fail(msg["why"])
        if msg.get("event") not in kinds or set(msg) != {"v", "event"} | set(keys):
            raise _Fail("protocol-error")
        return msg


def _by_version(paths):
    """Oldest first by the directory name's numbers, so 3.10 sorts after 3.9."""
    def key(p):
        name = os.path.basename(os.path.dirname(os.path.dirname(p)))
        return [int(x) if x.isdigit() else -1 for x in re.split(r"[.\-]", name)], name
    return sorted(paths, key=key)


def _runtime():
    py = os.environ.get("WORKBOARD_PANE_PYTHON")
    if not py:
        support = os.path.expanduser("~/Library/Application Support/iTerm2")
        for p in _by_version(glob.glob(support + "/iterm2env/versions/*/bin/python3")) + \
                _by_version(glob.glob(support + "/uv/venvs/*/bin/python3")):
            if os.access(p, os.X_OK):
                py = p  # the last one wins: uv/venvs over iterm2env
    return py if py and os.access(py, os.X_OK) else None


def _within(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")


def _board_of(ctx, directory):
    """(repository row, worktree path) of the longest known worktree holding directory, else None."""
    doc = ctx.local() or {}
    here, best = os.path.realpath(directory), None
    for w in doc.get("worktrees", []):
        real = os.path.realpath(w["path"])
        if _within(here, real) and (best is None or len(real) > len(best[0])):
            best = (real, w)
    if best is None:
        return None
    for r in doc.get("repos", []):
        if r["slug"] == best[1]["slug"] and r.get("profile") and r.get("name"):
            return r, best[1]["path"]
    return None


def _valid_candidate(msg):
    return (UUID.fullmatch(str(msg["session"])) and UUID.fullmatch(str(msg["lead"]))
            and isinstance(msg["dir"], str) and msg["dir"].startswith("/")
            and not any(ord(c) < 32 or ord(c) == 127 for c in msg["dir"]))


def _run(ctx, state):
    """One helper job. -> None when the final navigation was accepted, else the failure word."""
    py, helper = _runtime(), os.path.join(_HERE, "pane_iterm.py")
    if py is None or not os.path.isfile(helper):
        return "runtime-missing"
    scale = _env_float("WORKBOARD_PANE_SCALE", 1)
    total = time.time() + 620 * scale
    cap = lambda s: min(total, time.time() + s * scale)  # noqa: E731
    try:
        proc = subprocess.Popen([py, "-I", "-B", helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, close_fds=True, env=dict(os.environ))
    except OSError:
        return "runtime-missing"
    try:
        pipe = _Pipe(proc)
        state["phase"] = "resolve"
        pipe.send(op="resolve", port=ctx.port)
        cand = pipe.read(cap(20), ("candidate",), ("session", "lead", "dir"))
        if not _valid_candidate(cand):
            raise _Fail("protocol-error")
        _bump(ctx, "resolved")
        hit = _board_of(ctx, cand["dir"])
        if hit is None or not os.path.isdir(hit[1]):
            pipe.send(op="abort")
            return "not-on-board"
        repo, worktree = hit
        state["phase"] = "prepare"
        pipe.send(op="prepare", repo=repo["name"])
        pipe.read(cap(610), ("ready",))
        _bump(ctx, "prepared")
        state["phase"] = "navigate"
        # minted only now: the approval may have taken longer than a link lives
        code, link = ctx.ask("url", {"cwd": worktree}, profile=repo["profile"])
        if code != 0 or not link.startswith("http://127.0.0.1:%d/enter/" % ctx.port):
            pipe.send(op="abort")
            return "link-failed"
        pipe.send(op="navigate", url=link)
        pipe.read(cap(10), ("done",))
        _bump(ctx, "paired")
        return None
    except _Fail as err:
        return err.word
    finally:
        try:
            proc.stdin.close()
        except OSError:
            pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        proc.stdout.close()


def _work(ctx):
    state = {"phase": "resolve"}
    try:
        why = _run(ctx, state)
    except Exception:
        why = "protocol-error"
    if why:
        _bump(ctx, why)
    with _lock:
        _job["running"] = False
        if why in ("permission-denied", "timeout") and state["phase"] == "prepare":
            _job["backoff"] = time.time() + _env_float("WORKBOARD_PANE_BACKOFF", 600)


# --- the routes ------------------------------------------------------------------------------

JSON = {"Content-Type": "application/json"}


def _reply(code, **doc):
    return code, JSON, json.dumps(doc, separators=(",", ":"))


def register(app):
    ctx = app.ctx

    def here(req):
        try:
            return 200, {"Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": CSP,
                         "Referrer-Policy": "no-referrer"}, _page(ctx)
        except OSError:
            return 500, {"Content-Type": "text/plain; charset=utf-8"}, "workboard: pane page missing\n"

    def claim(req):
        if req.header("X-Workboard") != "1":
            _bump(ctx, "refused")
            return _reply(403, error="missing header")
        try:
            body = json.loads(req.body.decode("utf-8"))
        except ValueError:
            body = None
        if body != {}:  # no field is read: a named repository, session or URL is refused
            _bump(ctx, "refused")
            return _reply(400, error="the body must be an empty object")
        now = time.time()
        with _lock:
            if req.header("X-Workboard-Retry") == "1":
                _job["backoff"] = 0.0  # the operator's click: the one thing that lifts a backoff
            if _job["running"] or now < _job["backoff"] or now - _job["last"] < _env_float("WORKBOARD_PANE_COOLDOWN", 5):
                held = True
            else:
                held = False
                _job["running"], _job["last"] = True, now
        if held:
            _bump(ctx, "busy")
            return _reply(202, state="busy")
        _bump(ctx, "claims")
        threading.Thread(target=_work, args=(ctx,), daemon=True).start()
        return _reply(202, state="queued")

    app.route("GET", "/here", here, open=True)
    app.route("POST", "/here/claim", claim, open=True)
    app.status("pane", lambda: dict(_counts))
