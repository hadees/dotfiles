#!/usr/bin/env bats

# The work board's page (dot_local/share/workboard/board.html), as text: no
# resource from outside, no way to put markup on the page but textContent, and
# every name of the frozen board document and of the panel's colours that the
# page is meant to read is in the file (so a field it never reads is noticed
# here). Where it draws is looked at by hand: Lead serves it with the demo
# board. All names here are fixtures (see CLAUDE.md).

bats_require_minimum_version 1.5.0

load helpers/workboard

setup() {
  # node is resolved to its real binary before wb_setup sandboxes HOME: an asdf shim exits 126 without it
  NODE_REAL="$(node -p process.execPath 2>/dev/null)" || NODE_REAL=''
  wb_setup
  PAGE="$WB_ROOT/dot_local/share/workboard/board.html"
}

teardown() { wb_teardown; }

has() {
  grep -qF -- "$1" "$PAGE"
}

@test "the page is one file that exists" {
  [ -f "$PAGE" ]
}

@test "the page refers to no resource by http:, https: or a // address" {
  run grep -nE 'https?:|(^|[^<*])//' "$PAGE"
  [ "$status" -eq 1 ]
}

@test "the page uses no way to put markup or code on the page but textContent" {
  has textContent
  run grep -nE 'innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval' "$PAGE"
  [ "$status" -eq 1 ]
}

@test "the page holds no private-use code point (U+E000 to U+F8FF)" {
  run $WB_PY - "$PAGE" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
bad = [hex(ord(c)) for c in text if 0xE000 <= ord(c) <= 0xF8FF]
sys.exit(1 if bad else 0)
PY
  [ "$status" -eq 0 ]
}

@test "the page names board.json, go, open and X-Workboard, by absolute path" {
  has '"/b/board.json"'
  has '"/b/go"'
  has '"/b/open"'
  has 'X-Workboard'
}

@test "the page holds the token marker exactly once, on a line of its own inside head" {
  [ "$(grep -cF '<!--workboard:token-->' "$PAGE")" -eq 1 ]
  [ "$(grep -cxF '<!--workboard:token-->' "$PAGE")" -eq 1 ]
  local m h e
  m="$(grep -nF '<!--workboard:token-->' "$PAGE" | cut -d: -f1)"
  h="$(grep -n '<head>' "$PAGE" | head -1 | cut -d: -f1)"
  e="$(grep -n '</head>' "$PAGE" | head -1 | cut -d: -f1)"
  [ "$m" -gt "$h" ]
  [ "$m" -lt "$e" ]
}

@test "the page takes its key from the response and keeps it in sessionStorage, not an address" {
  local w
  for w in workboard-token wb-token replaceState Authorization sessionStorage; do
    has "$w"
  done
  run grep -nE 'fetch\("board\.json"|localStorage|document\.cookie' "$PAGE"
  [ "$status" -eq 1 ]
}

@test "the page says what it is missing when it has no key" {
  has 'This page has no key.'
  has 'Run workboard open.'
}

@test "the page has all six column titles, in the signed order" {
  local t last=0 at
  for t in 'Needs you' 'Ideas' 'Inbox' 'Building' 'In review / CI' 'Merged · trial'; do
    at="$(grep -nF -- "title: \"$t\"" "$PAGE" | head -1 | cut -d: -f1)"
    [ -n "$at" ]
    [ "$at" -gt "$last" ]
    last="$at"
  done
}

@test "the page names all five stage words and both source words" {
  local w
  for w in ideas inbox building review landed session job; do
    has "\"$w\""
  done
}

@test "the page has every session colour of the panel" {
  local c
  for c in '"blocked": "#5f87ff"' '"asked": "#ffd75f"' '"failed": "#ff5f5f"' '"quiet": "#af8700"' \
    '"finished": "#00d75f"' '"finished-bg": "#00d75f"' '"#888888"' '#00d75f'; do
    has "$c"
  done
}

@test "the page reads the card and health fields of the board document" {
  local f
  for f in queue seat stale in_needs unattended takeable trial_day holders log \
    panel panel_age jobs inbox_errors; do
    grep -qE "\.$f\b" "$PAGE"
  done
}

@test "the page marks the origin and the waiting labels, and reads origin without assuming the key" {
  local w
  for w in 'filed by a session' "a colleague's" 'from outside' 'from a bot' 'written by hand' \
    'needs the operator' 'blockers closed' '"Origin"'; do
    has "$w"
  done
  run grep -nE 'c\.origin\.|c\.blockers\.' "$PAGE"
  [ "$status" -eq 1 ]
}

@test "the page caps a bot card's pull request marks and words its link" {
  has '" more"'
  has '"dashboard"'
  has '"open pull requests"'
  has 'c.form === "bot"'
}

@test "the page words an idea card: its kind, the wait for the operator, and the parked dimming" {
  has 'c.form === "idea"'
  has 'c.kind === "plan"'
  has '"plan"'
  has '"waits for you"'
  has 'c.parked === true'
  has '.card.parked'
}

@test "the page has a light scheme and keeps the look's base colours" {
  has 'prefers-color-scheme: light'
  has 'prefers-reduced-motion'
  has '#1a1a1a'
  has '#d3d0c8'
  has '#747369'
  has '#2d2d2d'
  has '#393939'
  has 'max-width: 719px'
}

@test "the page's script is valid JavaScript" {
  command -v node >/dev/null 2>&1 && node --version >/dev/null 2>&1 || skip "node not installed"
  $WB_PY - "$PAGE" "$BATS_TEST_TMPDIR/page.js" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w").write(re.search(r"<script>(.*?)</script>", text, re.S).group(1))
PY
  run node --check "$BATS_TEST_TMPDIR/page.js"
  [ "$status" -eq 0 ]
}

@test "a Board pane's way back: the page returns to the sleeper once, then shows a Retry, and clears the mark on data" {
  has 'store.get("wb-pane") === "1"'
  has 'store.get("wb-pane-retry")'
  has 'location.replace("/here")'
  has 'id="retry" href="/here" hidden'
  has 'store.set("wb-pane-retry", "")'
}

@test "the sleeper page: one file, no resource from outside, textContent only, the art marker once, a bare wake-up" {
  local sleeper="$WB_ROOT/dot_local/share/workboard/pane.html"
  [ -f "$sleeper" ]
  run grep -nE 'https?:|(^|[^<*])//' "$sleeper"
  [ "$status" -eq 1 ]
  run grep -nE 'innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval' "$sleeper"
  [ "$status" -eq 1 ]
  grep -qF textContent "$sleeper"
  [ "$(grep -cF '<!--workboard:art-->' "$sleeper")" -eq 1 ]
  [ "$(grep -cF 'workboard:token' "$sleeper")" -eq 0 ]
  grep -qF '"/here/claim"' "$sleeper"
  grep -qF 'body: "{}"' "$sleeper"
  grep -qF '"X-Workboard": "1"' "$sleeper"
  grep -qF 'sessionStorage.setItem' "$sleeper"
  grep -qF '"wb-pane", "1"' "$sleeper"
  grep -qF "Finding this tab's board" "$sleeper"
  grep -qF 'Check iTerm2 for an approval; click to retry.' "$sleeper"
  # no timer polls the server: the only repeating call there could be is setInterval
  run grep -nF 'setInterval' "$sleeper"
  [ "$status" -eq 1 ]
}

@test "the sleeper page's script is valid JavaScript" {
  command -v node >/dev/null 2>&1 && node --version >/dev/null 2>&1 || skip "node not installed"
  $WB_PY - "$WB_ROOT/dot_local/share/workboard/pane.html" "$BATS_TEST_TMPDIR/pane.js" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w").write(re.search(r"<script>(.*?)</script>", text, re.S).group(1))
PY
  run node --check "$BATS_TEST_TMPDIR/pane.js"
  [ "$status" -eq 0 ]
}

@test "the sleeper page: a focus that gets busy after a stall keeps retry mode, so the next click carries X-Workboard-Retry" {
  [ -n "$NODE_REAL" ] || skip "node not installed"
  $WB_PY - "$WB_ROOT/dot_local/share/workboard/pane.html" "$BATS_TEST_TMPDIR/pane.js" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w").write(re.search(r"<script>(.*?)</script>", text, re.S).group(1))
PY
  cat > "$BATS_TEST_TMPDIR/drive.js" <<'JS'
const vm = require("vm"), fs = require("fs");
const timers = [], calls = [], on = {};
const el = () => ({ textContent: "" });
const ctx = {
  location: { hash: "#r=fixture-repo" },
  sessionStorage: { setItem() {} },
  document: { getElementById: el, addEventListener: (t, f) => { on["document." + t] = f; } },
  window: { addEventListener: (t, f) => { on["window." + t] = f; } },
  setTimeout: (f) => timers.push(f),
  clearTimeout() {},
  fetch: (url, opts) => {
    calls.push(opts.headers);
    return Promise.resolve({ ok: true, json: () => Promise.resolve({ state: calls.length === 1 ? "busy" : "queued" }) });
  },
};
const settle = () => new Promise((r) => setImmediate(r));
(async () => {
  vm.runInNewContext(fs.readFileSync(process.argv[2], "utf8"), ctx);
  timers[0]();                      // the 15-second wait runs out: "click to retry"
  on["window.focus"](); await settle(); // a focus meets the server's backoff: busy
  on["document.click"](); await settle();
  console.log(JSON.stringify(calls));
})();
JS
  run "$NODE_REAL" "$BATS_TEST_TMPDIR/drive.js" "$BATS_TEST_TMPDIR/pane.js"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"X-Workboard":"1"},{"X-Workboard":"1","X-Workboard-Retry":"1"}]' ]
}

@test "the sleeper page: with no label, a busy answer to its own queued job keeps the wait and its approval hint" {
  [ -n "$NODE_REAL" ] || skip "node not installed"
  $WB_PY - "$WB_ROOT/dot_local/share/workboard/pane.html" "$BATS_TEST_TMPDIR/pane.js" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w").write(re.search(r"<script>(.*?)</script>", text, re.S).group(1))
PY
  cat > "$BATS_TEST_TMPDIR/drive.js" <<'JS'
const vm = require("vm"), fs = require("fs");
const timers = [], on = {}, els = {};
let n = 0;
const ctx = {
  location: { hash: "" },
  sessionStorage: { setItem() {} },
  document: { getElementById: (id) => (els[id] = els[id] || { textContent: "" }), addEventListener: (t, f) => { on["document." + t] = f; } },
  window: { addEventListener: (t, f) => { on["window." + t] = f; } },
  setTimeout: (f) => timers.push(f),
  clearTimeout: (id) => { if (id) timers[id - 1] = null; },
  fetch: () => { n++; return Promise.resolve({ ok: true, json: () => Promise.resolve({ state: n === 1 ? "queued" : "busy" }) }); },
};
const settle = () => new Promise((r) => setImmediate(r));
(async () => {
  vm.runInNewContext(fs.readFileSync(process.argv[2], "utf8"), ctx);
  await settle();                       // the load's wake: queued
  on["window.focus"](); await settle(); // a focus during its own job: busy
  timers.forEach((f) => f && f());      // every wait still armed runs out
  console.log(els.sub.textContent);
})();
JS
  run "$NODE_REAL" "$BATS_TEST_TMPDIR/drive.js" "$BATS_TEST_TMPDIR/pane.js"
  [ "$status" -eq 0 ]
  [ "$output" = "Check iTerm2 for an approval; click to retry." ]
}

@test "the page styles the hint line under a dead board by type, so the Retry link after it does not unstyle it" {
  grep -qF '#dead div:last-of-type' "$PAGE"
  ! grep -qF '#dead div:last-child' "$PAGE"
}

@test "the sleeper page reads its label again when the address's fragment changes" {
  grep -qF 'addEventListener("hashchange"' "$WB_ROOT/dot_local/share/workboard/pane.html"
}

@test "the page is not an executable, and nothing in this file wrote a __pycache__" {
  # the mode git records, not the filesystem's: WSL's drvfs marks every file executable
  [[ "$(git -C "$WB_ROOT" ls-files -s -- dot_local/share/workboard/board.html)" == 100644* ]]
  [[ "$(git -C "$WB_ROOT" ls-files -s -- dot_local/share/workboard/pane.html)" == 100644* ]]
  wb_no_pycache
}
