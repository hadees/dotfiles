#!/usr/bin/env bats

# The Board pane's server half (dot_local/libexec/workboard/pane.py): the sleeper
# page at /here, the wake-up at /here/claim that answers a state word and never
# a link, and the helper job it starts. Real board.py and pane.py over the stub
# modules; the helper is step 0's stand-in (tests/workboard-stubs/pane_iterm.py)
# behind a small relay this file writes, which logs what the server sends it and
# puts a real fixture directory where the stand-in's fixed one is. No iTerm2, no
# live board. Every wait polls. Fixture data only (see CLAUDE.md).

bats_require_minimum_version 1.5.0

load helpers/workboard

setup() {
  wb_setup
  wb_demo >/dev/null
  wb_modules board pane >/dev/null
  WB="$WB_ROOT/bin/executable_workboard"
  PORT="$(wb_free_port)"
  git config --file "$GIT_CONFIG_GLOBAL" workboard.port "$PORT"
  git config --file "$GIT_CONFIG_GLOBAL" workboard.panel-url "http://127.0.0.1:$(wb_free_port)"
  export WORKBOARD_TICK=0.1 WORKBOARD_LAUNCHCTL=false
  export WORKBOARD_HTML="$BATS_TEST_TMPDIR/board.html"
  printf '<!doctype html>\n<head>\n<!--workboard:token-->\n<title>fixture</title>\n</head>\n<p>board</p>\n' > "$WORKBOARD_HTML"
  export WORKBOARD_PANE_HTML="$WB_ROOT/dot_local/share/workboard/pane.html"
  export WORKBOARD_CLAUDE_PEER="$WB_ROOT/bin/executable_claude-peer"
  export WORKBOARD_PANE_PYTHON="$BATS_TEST_TMPDIR/bin/python3"
  export WORKBOARD_PANE_COOLDOWN=0 WORKBOARD_PANE_SCALE=1
  STATE="$HOME/.local/state/workboard"
  SERVE_PID=""

  # profiles the board knows (the who stub's), the demo's two repositories as real git
  $WB_PY - "$WORKBOARD_DEMO/local.json" "$HOME" <<'PY'
import json, sys
path, home = sys.argv[1:]
doc = json.load(open(path))
for r in doc["repos"]:
    r["profile"] = home + (r["name"] == "proj-one" and "/.claude" or "/.claude-personal")
json.dump(doc, open(path, "w"))
PY
  for r in proj-one proj-two; do git -C "$WORKBOARD_DEMO/code/$r" init -q; done
  PROJ="$WORKBOARD_DEMO/code/proj-one"

  # local: the stub's documents with the real two git questions the link's default view asks
  rm "$WORKBOARD_LIBEXEC/local.py"
  cat > "$WORKBOARD_LIBEXEC/local.py" <<'PY'
import importlib.util, os
def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod
_stub = _load(os.environ["WB_STUBS"] + "/local.py", "stub_local")
_real = _load(os.environ["WB_SRC"] + "/local.py", "real_local")
read, profile_of, slug_of, sets = _stub.read, _stub.profile_of, _stub.slug_of, _stub.sets
_main_checkout, _config = _real._main_checkout, _real._config
PY

  # the relay: logs the server's lines, sends them to the stand-in, and puts a real directory in its candidate
  cat > "$WORKBOARD_LIBEXEC/pane_iterm.py" <<'PY'
import json, os, subprocess, sys, threading, time
child = subprocess.Popen([sys.executable, "-I", "-B", os.environ["WB_STUBS"] + "/pane_iterm.py"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE)
with open(os.environ["WB_RELAY_LOG"] + ".pid", "a") as f:
    f.write("%d\n" % os.getpid())
def pump():
    for line in child.stdout:
        msg = json.loads(line)
        if msg.get("event") == "candidate":
            msg["dir"] = os.environ.get("WB_RELAY_DIR") or msg["dir"].replace("/wb-fixture", os.environ["WORKBOARD_DEMO"])
        if msg.get("event") == "ready":
            time.sleep(float(os.environ.get("WB_RELAY_READY_DELAY") or 0))
        sys.stdout.write(json.dumps(msg) + "\n")
        sys.stdout.flush()
    os._exit(0)
threading.Thread(target=pump, daemon=True).start()
for line in sys.stdin.buffer:
    with open(os.environ["WB_RELAY_LOG"], "ab") as f:
        f.write(line)
    child.stdin.write(line)
    child.stdin.flush()
child.stdin.close()
child.wait()
PY
  export WB_RELAY_LOG="$BATS_TEST_TMPDIR/relay.log"
  : > "$WB_RELAY_LOG"
}

teardown() {
  export WORKBOARD_LAUNCHCTL=false
  "$WB" stop >/dev/null 2>&1 || true
  [ -z "$SERVE_PID" ] || kill "$SERVE_PID" 2>/dev/null || true
  wb_teardown
  return 0
}

# hreq [--local] METHOD PATH [-H 'Name: value']... [-d body]: sets STATUS, HEADERS
# (lower-cased names), BODY. Call it plainly, not in $( ).
hreq() {
  local sock=""
  if [ "$1" = --local ]; then sock="$WORKBOARD_RUNTIME/workboard/$PORT.sock"; shift; fi
  rm -f "$BATS_TEST_TMPDIR"/resp.*
  $WB_PY - "$PORT" "$sock" "$@" <<'PY' || return 1
import http.client, os, socket, sys
port, sock, method, path, rest = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
headers, body = {}, None
while rest:
    if rest[0] == "-H":
        k, v = rest[1].split(": ", 1)
        headers[k] = v
    else:
        body = rest[1].encode()
    rest = rest[2:]
d = os.environ["BATS_TEST_TMPDIR"]
class Unix(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(10)
        self.sock.connect(sock)
c = Unix("localhost", timeout=10) if sock else http.client.HTTPConnection("127.0.0.1", port, timeout=10)
c.request(method, path, body=body, headers=headers)
r = c.getresponse()
data = r.read()
open(d + "/resp.status", "w").write(str(r.status))
open(d + "/resp.headers", "w").write("".join("%s: %s\n" % (k.lower(), v) for k, v in r.getheaders()))
open(d + "/resp.body", "wb").write(data)
PY
  STATUS="$(cat "$BATS_TEST_TMPDIR/resp.status")"
  HEADERS="$(cat "$BATS_TEST_TMPDIR/resp.headers")"
  BODY="$(cat "$BATS_TEST_TMPDIR/resp.body")"
}

jget() {
  $WB_PY -c 'import json, sys; d = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"
}

wait_for() {
  local i
  for i in $(seq 1 $((100 * ${TESTS_WAIT_SCALE:-1}))); do
    "$@" && return 0
    sleep 0.1
  done
  return 1
}

up() { hreq GET /health 2>/dev/null && [ "$STATUS" = 200 ]; }
start_board() {
  run "$WB" start
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  wait_for up
}

# claim [extra -H ...]: the wake-up as the page sends it.
claim() { hreq POST /here/claim -H "X-Workboard: 1" -d '{}' "$@"; }

# pane_count <name>: the `pane` status counter.
pane_count() {
  hreq --local GET /status.json || return 1
  jget "$BATS_TEST_TMPDIR/resp.body" "d['pane']['$1']"
}
# counted <name> <n>: the counter has reached n.
counted() { [ "$(pane_count "$1")" -ge "$2" ]; }
relay_ops() { grep -c "\"op\":\"$1\"" "$WB_RELAY_LOG" || true; }
# nav_url: the link the server sent the helper, from the relay's log.
nav_url() { $WB_PY -c 'import json, sys
for line in open(sys.argv[1]):
    m = json.loads(line)
    if m.get("op") == "navigate": print(m["url"])' "$WB_RELAY_LOG"; }

# --- /here ----------------------------------------------------------------------------------

@test "/here is the sleeper: 200, the board's own CSP, no-store, no referrer, no key, no data" {
  start_board
  hreq GET /here
  [ "$STATUS" = 200 ]
  [[ "$HEADERS" == *"content-type: text/html; charset=utf-8"* ]]
  [[ "$HEADERS" == *"cache-control: no-store"* ]]
  [[ "$HEADERS" == *"referrer-policy: no-referrer"* ]]
  csp="$(sed -n 's/^content-security-policy: //p' <<< "$HEADERS")"
  hreq GET "/enter/$(basename "$("$WB" url)")"
  [ "$csp" = "$(sed -n 's/^content-security-policy: //p' <<< "$HEADERS")" ]
  hreq GET /here
  [[ "$BODY" != *workboard-token* && "$BODY" != *"workboard:token"* && "$BODY" != *"workboard:art"* ]]
  # nothing of the board in it: no repository, no key
  [[ "$BODY" != *proj-one* && "$BODY" != *proj-two* && "$BODY" != *octo-* ]]
  [[ "$BODY" == *'<span style="'* && "$BODY" == *"Board"* ]]
}

@test "/here draws the figure claude-peer art prints, cell for cell and colour for colour" {
  start_board
  hreq GET /here
  printf '%s' "$BODY" > "$BATS_TEST_TMPDIR/here.html"
  sh "$WORKBOARD_CLAUDE_PEER" art --slot board --frame asleep --z all --truecolor > "$BATS_TEST_TMPDIR/art.txt"
  run $WB_PY - "$BATS_TEST_TMPDIR/here.html" "$BATS_TEST_TMPDIR/art.txt" <<'PY'
import html, re, sys
page = open(sys.argv[1], encoding="utf-8").read()
art = open(sys.argv[2], encoding="utf-8").read()
fig = re.search(r'<pre id="figure">(.*?)</pre>', page, re.S).group(1)
text = html.unescape(re.sub(r"<[^>]+>", "", fig))
want = re.sub(r"\x1b\[[0-9;]*m", "", art).rstrip("\n")
assert text == want, (text, want)
cols = set(tuple(map(int, m)) for m in re.findall(r"rgb\((\d+),(\d+),(\d+)\)", fig))
ref = set()
for params in re.findall(r"\x1b\[([0-9;]*)m", art):
    n = [int(x) for x in params.split(";") if x]
    for i, v in enumerate(n):
        if v in (38, 48) and n[i + 1] == 2:
            ref.add(tuple(n[i + 2:i + 5]))
        if v in (38, 48) and n[i + 1] == 5:
            g = 8 + 10 * (n[i + 2] - 232)
            ref.add((g, g, g))
assert cols == ref, (cols, ref)
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "the art is drawn once a minute at most, and again when the last one is older" {
  printf '#!/bin/sh\necho x >> "%s"\nexec sh "%s" "$@"\n' "$BATS_TEST_TMPDIR/art.calls" "$WB_ROOT/bin/executable_claude-peer" > "$BATS_TEST_TMPDIR/peer2"
  chmod +x "$BATS_TEST_TMPDIR/peer2"
  export WORKBOARD_CLAUDE_PEER="$BATS_TEST_TMPDIR/peer2"
  start_board
  hreq GET /here
  hreq GET /here
  [ "$(wc -l < "$BATS_TEST_TMPDIR/art.calls" | tr -d ' ')" = 1 ]
  run wb_driver "$WORKBOARD_LIBEXEC" <<'PY'
import os, pane, app
ctx = app.App().ctx
pane._art["at"] = None
pane._figure(ctx)
pane._figure(ctx)
assert len(open(os.environ["BATS_TEST_TMPDIR"] + "/art.calls").read().split()) == 2  # one from the server, one here
pane.ART_AGE = 0
pane._figure(ctx)
assert len(open(os.environ["BATS_TEST_TMPDIR"] + "/art.calls").read().split()) == 3
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "art that cannot be drawn leaves the header and one fixed sentence, and is counted" {
  export WORKBOARD_CLAUDE_PEER="$BATS_TEST_TMPDIR/none/claude-peer"
  start_board
  hreq GET /here
  [ "$STATUS" = 200 ]
  [[ "$BODY" == *"The sleeping figure could not be drawn."* && "$BODY" == *"Board"* ]]
  [ "$(pane_count art-failed)" = 1 ]
  hreq GET /here
  [ "$(pane_count art-failed)" = 1 ]
}

@test "art_html takes the art's glyphs and its colours and refuses everything else" {
  run wb_driver "$WORKBOARD_LIBEXEC" <<'PY'
import pane
ok = "\x1b[1mZ\x1b[0m  \x1b[38;2;1;2;3m▄\x1b[0m\x1b[38;5;250mz\x1b[0m\x1b[2mz\x1b[0m\x1b[38;2;1;2;3;48;2;4;5;6m▀\x1b[0m\x1b[1;38;2;15;15;15;48;2;217;119;87m▬\x1b[0m\n"
out = pane.art_html(ok)
assert "<" not in out.replace("<span", "").replace("</span>", ""), out
assert "rgb(188,188,188)" in out
bad = ["A", "<script>", "&", "\x1b[31mZ", "\x1b[2J", "\x1b]0;x\x07", "\x1b[38;2;300;0;0mZ", "\x1b[38;2;1;2mZ",
       "\x1b[38;5;300mZ", "\x1b[38;5;3mZ", "\x1b[4mZ", "Z\x07", "Z\x00", "‮", "\x1b[Z", "", "\n"]
for b in bad:
    try:
        pane.art_html(b)
    except ValueError:
        continue
    raise SystemExit("accepted %r" % b)
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

# --- /here/claim: what the wake-up takes and what it answers -----------------------------------

@test "a wake-up is 202 queued and nothing in any answer is a link, a key, a session or a repository" {
  export WORKBOARD_PANE_COOLDOWN=30
  start_board
  claim
  [ "$STATUS" = 202 ]
  [ "$BODY" = '{"state":"queued"}' ]
  [[ "$HEADERS" != *location* && "$HEADERS" != *"access-control"* && "$HEADERS" != *set-cookie* ]]
  wait_for counted paired 1
  # the busy answer is as bare, and so is every refusal
  claim
  [ "$STATUS" = 202 ] && [ "$BODY" = '{"state":"busy"}' ]
  hreq POST /here/claim -d '{}'
  [ "$STATUS" = 403 ]
  hreq POST /here/claim -H "X-Workboard: 1" -d '{"repo":"proj-one"}'
  [ "$STATUS" = 400 ]
  run grep -rEi 'enter/|127\.0\.0\.1|proj-|octo-|0000000' "$BATS_TEST_TMPDIR"/resp.body
  [ "$status" -ne 0 ]
}

@test "the body must be exactly an empty JSON object: every named or malformed one is 400, and no helper starts" {
  start_board
  local b
  for b in '{"repo":"proj-one"}' '{"r":"proj-one"}' '{"profile":"x"}' '{"session":"s"}' '{"url":"http://127.0.0.1/"}' \
           '{"proof":"x"}' '{"x":null}' '[]' '{}x' 'null' '"{}"' '' '{'; do
    hreq POST /here/claim -H "X-Workboard: 1" -d "$b"
    [ "$STATUS" = 400 ] || { echo "$b -> $STATUS"; false; }
    [ "$BODY" = '{"error":"the body must be an empty object"}' ]
  done
  sleep 0.3
  [ "$(relay_ops resolve)" = 0 ]
  [ "$(pane_count refused)" = 13 ]
}

@test "the header, Host and Origin gates are the board's; OPTIONS stays unsupported with no CORS headers" {
  start_board
  hreq POST /here/claim -d '{}'
  [ "$STATUS" = 403 ]
  hreq POST /here/claim -H "X-Workboard: 1" -H "Host: evil.example" -d '{}'
  [ "$STATUS" = 403 ]
  hreq POST /here/claim -H "X-Workboard: 1" -H "Origin: http://evil.example" -d '{}'
  [ "$STATUS" = 403 ]
  hreq OPTIONS /here/claim -H "Origin: http://127.0.0.1:$PORT"
  [ "$STATUS" = 501 ]
  [[ "$HEADERS" != *"access-control"* ]]
  hreq OPTIONS /here
  [ "$STATUS" = 501 ]
  claim -H "Origin: http://127.0.0.1:$PORT"
  [ "$STATUS" = 202 ]
}

@test "the wake-up and the page cost nothing at load: no helper, no process, until a valid request" {
  start_board
  hreq GET /here
  sleep 0.5
  [ ! -s "$WB_RELAY_LOG.pid" ]
  run wb_driver "$WORKBOARD_LIBEXEC" <<'PY'
import threading, app, pane
a = app.App()
before = threading.active_count()
pane.register(a)
assert threading.active_count() == before
assert sorted((m, p, o) for m, p, f, o in a.routes) == [("GET", "/here", True), ("POST", "/here/claim", True)]
assert [n for n, f in a.statuses] == ["pane"]
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

# --- the happy path ------------------------------------------------------------------------------

@test "a wake-up runs resolve, prepare, then navigate with a link minted after ready, which opens the tab's repository once" {
  start_board
  claim
  [ "$STATUS" = 202 ]
  wait_for counted paired 1
  [ "$(grep -o '"op":"[a-z]*"' "$WB_RELAY_LOG" | tr '\n' ' ')" = '"op":"resolve" "op":"prepare" "op":"navigate" ' ]
  grep -qx "{\"v\":1,\"op\":\"resolve\",\"port\":$PORT}" "$WB_RELAY_LOG"
  grep -qx '{"v":1,"op":"prepare","repo":"proj-one"}' "$WB_RELAY_LOG"
  [ "$(pane_count claims)" = 1 ] && [ "$(pane_count resolved)" = 1 ] && [ "$(pane_count prepared)" = 1 ]
  local url
  url="$(nav_url)"
  [[ "$url" == "http://127.0.0.1:$PORT/enter/"*"#r=proj-one" ]]
  # the link is that profile's, not the whole board's, and works once
  local path="${url#http://127.0.0.1:$PORT}"
  hreq GET "${path%%#*}"
  [ "$STATUS" = 200 ]
  tok="$(sed -n 's|.*<meta name="workboard-token" content="\([0-9a-f]*\)">.*|\1|p' <<< "$BODY")"
  [ "${#tok}" = 32 ]
  hreq GET /b/board.json -H "Authorization: Bearer $tok"
  [ "$(jget "$BATS_TEST_TMPDIR/resp.body" 'd["scope"]')" = "$HOME/.claude" ]
  hreq GET "${path%%#*}"
  [ "$STATUS" = 403 ]
}

@test "a repository whose view is all gets the wider view in its Board pane" {
  git config --file "$GIT_CONFIG_GLOBAL" "workboard.octo-work-org/proj-one.view" all
  start_board
  claim
  wait_for counted paired 1
  [ "$(nav_url | sed -n 's|.*/enter/[^#]*||p')" = "" ]
  [[ "$(nav_url)" != *"#"* ]]
}

@test "the approval may outlast a link's life: the link is made after ready, so it is fresh" {
  export WORKBOARD_NONCE_TTL=1 WB_RELAY_READY_DELAY=2.5
  start_board
  claim
  wait_for counted paired 1
  local url path
  url="$(nav_url)"
  path="${url#http://127.0.0.1:$PORT}"
  hreq GET "${path%%#*}"
  [ "$STATUS" = 200 ]
}

# --- one job at a time, the cooldown, the backoff ------------------------------------------------------

@test "one job and no backlog: a burst of wake-ups starts one helper and counts the rest busy" {
  export WORKBOARD_PANE_COOLDOWN=30
  start_board
  local i
  for i in 1 2 3 4 5; do claim; [ "$STATUS" = 202 ]; done
  wait_for counted paired 1
  [ "$(relay_ops resolve)" = 1 ]
  [ "$(wc -l < "$WB_RELAY_LOG.pid" | tr -d ' ')" = 1 ]
  [ "$(pane_count claims)" = 1 ]
  [ "$(pane_count busy)" = 4 ]
}

@test "a second wake-up inside the cooldown is busy, one after it starts a job" {
  export WORKBOARD_PANE_COOLDOWN=1
  start_board
  claim
  [ "$BODY" = '{"state":"queued"}' ]
  wait_for counted paired 1
  claim
  [ "$BODY" = '{"state":"busy"}' ]
  sleep 1.1
  claim
  [ "$BODY" = '{"state":"queued"}' ]
  wait_for counted paired 2
}

@test "a denied approval mints nothing and backs off until the operator's Retry; a focus cannot lift it" {
  export WORKBOARD_PANE_SCENARIO=permission-denied WORKBOARD_PANE_BACKOFF=600
  start_board
  claim
  wait_for counted permission-denied 1
  [ "$(relay_ops navigate)" = 0 ]
  claim
  [ "$BODY" = '{"state":"busy"}' ]
  claim
  [ "$BODY" = '{"state":"busy"}' ]
  [ "$(relay_ops resolve)" = 1 ]
  claim -H "X-Workboard-Retry: 1"
  [ "$BODY" = '{"state":"queued"}' ]
  wait_for counted permission-denied 2
  [ "$(relay_ops resolve)" = 2 ]
}

@test "an approval nobody answers backs off the same way; a failure that is not an approval does not" {
  export WORKBOARD_PANE_SCENARIO=timeout
  start_board
  claim
  wait_for counted timeout 1
  claim
  [ "$BODY" = '{"state":"busy"}' ]
  "$WB" stop >/dev/null
  export WORKBOARD_PANE_SCENARIO=parent-lost
  start_board
  claim
  wait_for counted stale-binding 1
  claim
  [ "$BODY" = '{"state":"queued"}' ]
  wait_for counted stale-binding 2
}

@test "the backoff ends by itself" {
  export WORKBOARD_PANE_SCENARIO=permission-denied WORKBOARD_PANE_BACKOFF=1
  start_board
  claim
  wait_for counted permission-denied 1
  sleep 1.1
  claim
  [ "$BODY" = '{"state":"queued"}' ]
}

# --- every failure is a fixed word, counted, and the helper is gone ------------------------------------

@test "each helper failure word the stand-in can say is counted once and nothing is navigated" {
  local w s
  for w in not-shown no-tab no-answer unsupported permission-denied timeout; do
    export WORKBOARD_PANE_SCENARIO=$w WORKBOARD_PANE_BACKOFF=0
    "$WB" stop >/dev/null 2>&1 || true
    : > "$WB_RELAY_LOG"
    start_board
    claim
    wait_for counted "$w" 1 || { echo "$w not counted"; false; }
    [ "$(pane_count "$w")" = 1 ]
    [ "$(relay_ops navigate)" = 0 ]
  done
}

@test "a helper that ends with no event, or never answers, is counted and its process is reaped" {
  export WORKBOARD_PANE_SCENARIO=die-after-ready
  start_board
  claim
  wait_for counted protocol-error 1
  "$WB" stop >/dev/null
  export WORKBOARD_PANE_SCENARIO=hang WORKBOARD_PANE_SCALE=0.05
  start_board
  claim
  wait_for counted timeout 1
  local pid
  pid="$(tail -n1 "$WB_RELAY_LOG.pid")"
  gone() { ! kill -0 "$pid" 2>/dev/null; }
  wait_for gone
}

@test "a directory on no known worktree is not-on-board: the helper is told to abort and no link is made" {
  export WB_RELAY_DIR="$BATS_TEST_TMPDIR"
  start_board
  claim
  wait_for counted not-on-board 1
  [ "$(relay_ops abort)" = 1 ]
  [ "$(relay_ops prepare)" = 0 ] && [ "$(relay_ops navigate)" = 0 ]
}

@test "the longest worktree holding the directory is the one matched, by whole path components" {
  mkdir -p "$PROJ/.claude/worktrees/alpha/sub" "$PROJ-two-not"
  export WB_RELAY_DIR="$PROJ/.claude/worktrees/alpha/sub"
  start_board
  claim
  wait_for counted paired 1
  run wb_driver "$WORKBOARD_LIBEXEC" <<PY
import os, pane
class C:
    def local(self):
        return {"worktrees": [{"path": "$PROJ", "slug": "a/b"}, {"path": "$PROJ-two", "slug": "a/c"}],
                "repos": [{"slug": "a/b", "name": "b", "profile": "/p"}, {"slug": "a/c", "name": "c", "profile": "/p"}]}
print(pane._board_of(C(), "$PROJ-two-not"))
print(pane._board_of(C(), "$PROJ-two/x")[0]["name"])
print(pane._board_of(C(), "$PROJ/y")[0]["name"])
PY
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = None ] && [ "${lines[1]}" = c ] && [ "${lines[2]}" = b ]
}

@test "a repository with no profile is not-on-board" {
  $WB_PY - "$WORKBOARD_DEMO/local.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
for r in doc["repos"]:
    r["profile"] = ""
json.dump(doc, open(sys.argv[1], "w"))
PY
  start_board
  claim
  wait_for counted not-on-board 1
}

@test "a link the board will not make is link-failed and the helper is told to abort" {
  $WB_PY - "$WORKBOARD_DEMO/local.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
for r in doc["repos"]:
    r["profile"] = "/not/a/profile"
json.dump(doc, open(sys.argv[1], "w"))
PY
  start_board
  claim
  wait_for counted link-failed 1
  [ "$(relay_ops abort)" = 1 ] && [ "$(relay_ops navigate)" = 0 ]
}

@test "no runtime is runtime-missing: nothing is installed or downloaded and no helper runs" {
  export WORKBOARD_PANE_PYTHON="$BATS_TEST_TMPDIR/none/python3"
  start_board
  claim
  [ "$STATUS" = 202 ]
  wait_for counted runtime-missing 1
  [ ! -s "$WB_RELAY_LOG.pid" ]
  unset WORKBOARD_PANE_PYTHON
  "$WB" stop >/dev/null
  start_board
  claim
  wait_for counted runtime-missing 1
  [ ! -s "$WB_RELAY_LOG.pid" ] && [ ! -e "$HOME/Library" ]
}

@test "the runtime lookup takes iTerm2's newest Python by version, not by text (3.10 after 3.9)" {
  local base="$BATS_TEST_TMPDIR/fakeh/Library/Application Support/iTerm2/iterm2env/versions" v
  for v in 3.9.6 3.10.4; do
    mkdir -p "$base/$v/bin" && printf '#!/bin/sh\n' >"$base/$v/bin/python3" && chmod +x "$base/$v/bin/python3"
  done
  run env -u WORKBOARD_PANE_PYTHON HOME="$BATS_TEST_TMPDIR/fakeh" $WB_PY -c \
    'import sys; sys.path.insert(0, sys.argv[1]); import pane; print(pane._runtime())' "$WORKBOARD_LIBEXEC"
  [ "$status" -eq 0 ]
  [ "$output" = "$base/3.10.4/bin/python3" ]
}

@test "a helper file that is not there is runtime-missing too, never a link in the answer" {
  rm "$WORKBOARD_LIBEXEC/pane_iterm.py"
  start_board
  claim
  [ "$BODY" = '{"state":"queued"}' ]
  wait_for counted runtime-missing 1
}

@test "helper output the protocol does not allow ends the job as protocol-error before another message" {
  local body n=0
  rm "$WORKBOARD_LIBEXEC/pane_iterm.py"
  cat > "$WORKBOARD_LIBEXEC/pane_iterm.py" <<'PY'
import os, sys
sys.stdin.buffer.readline()
sys.stdout.buffer.write(open(os.environ["WB_FAKE"], "rb").read())
sys.stdout.flush()
sys.stdin.buffer.readline()
PY
  export WB_FAKE="$BATS_TEST_TMPDIR/fake"
  start_board
  local good='{"v":1,"event":"candidate","session":"00000000-0000-4000-8000-0000000000a1","lead":"00000000-0000-4000-8000-0000000000a2","dir":"'$PROJ'"}'
  for body in 'not json' '[]' '{"v":2,"event":"candidate"}' '{"v":1,"event":"ready"}' \
      '{"v":1,"event":"candidate","session":"x","lead":"y","dir":"/x"}' \
      '{"v":1,"event":"candidate","session":"00000000-0000-4000-8000-0000000000a1","lead":"00000000-0000-4000-8000-0000000000a2","dir":"x"}' \
      '{"v":1,"event":"candidate","session":"00000000-0000-4000-8000-0000000000a1","lead":"00000000-0000-4000-8000-0000000000a2","dir":"/x","extra":1}' \
      '{"v":1,"event":"failed","why":"because"}' '{"v":1,"event":"failed","why":"timeout","extra":1}' \
      "$good"$'\n''{"v":1,"event":"done"}'; do
    printf '%s\n' "$body" > "$WB_FAKE"
    n=$((n + 1))
    claim
    [ "$STATUS" = 202 ]
    wait_for counted protocol-error "$n" || { echo "not counted: $body"; false; }
  done
  # a line over 16 KiB
  $WB_PY -c 'print("x" * 20000)' > "$WB_FAKE"
  claim
  wait_for counted protocol-error $((n + 1))
  [ "$(pane_count paired)" = 0 ]
}

@test "the helper is started without the page's data in argv or the environment" {
  start_board
  claim
  wait_for counted paired 1
  run ! grep -rl 'proj-one' "$STATE"
  hreq --local GET /status.json
  [[ "$BODY" != *proj-* && "$BODY" != *"$WORKBOARD_DEMO"* && "$BODY" != *"/enter/"* ]]
  [ "$(jget "$BATS_TEST_TMPDIR/resp.body" 'sorted(d["pane"])' | tr -d "[]' ")" = "art-failed,bad-url,busy,claims,link-failed,no-answer,no-tab,not-on-board,not-shown,paired,permission-denied,prepared,protocol-error,refused,resolved,runtime-missing,stale-binding,timeout,unsupported" ]
}

@test "workboard status prints the pane line, numbers only" {
  start_board
  claim
  wait_for counted paired 1
  run "$WB" status
  [[ "$output" == *"pane: "*"paired 1"* ]]
  [[ "$output" != *proj-* ]]
}

# --- the rest of the board is as it was ----------------------------------------------------------------

@test "a spent link is the same 403 and sentence to a plain client, a page with the Board's way back to a browser" {
  start_board
  hreq GET /enter/nope
  [ "$STATUS" = 403 ]
  [ "$BODY" = "This link has been used or has expired. Run workboard open again." ]
  [[ "$HEADERS" == *"content-type: text/plain"* ]]
  hreq GET /enter/nope -H "Accept: text/html,application/xhtml+xml"
  [ "$STATUS" = 403 ]
  [[ "$HEADERS" == *"content-type: text/html"* && "$HEADERS" == *"content-security-policy: default-src 'none'"* ]]
  [[ "$BODY" == *"This link has been used or has expired. Run workboard open again."* ]]
  [[ "$BODY" == *"wb-pane"* && "$BODY" == *"wb-pane-retry"* && "$BODY" == *'href="/here"'* ]]
  [ "$(pane_count refused)" = 0 ]
  hreq --local GET /status.json
  [ "$(jget "$BATS_TEST_TMPDIR/resp.body" 'd["tally"]["enter_rejects"]')" = 2 ]
}

@test "an ordinary keyless /b/ is as it was" {
  start_board
  hreq GET /b/
  [ "$STATUS" = 200 ]
  [[ "$BODY" == *"<p>board</p>"* && "$BODY" != *wb-pane* ]]
}

@test "the sources leave no __pycache__ and parse as plain Python" {
  start_board
  claim
  wait_for counted paired 1
  $WB_PY -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$WB_SRC/pane.py"
  wb_no_pycache
}
