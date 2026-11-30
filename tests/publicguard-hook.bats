#!/usr/bin/env bats

# bin/publicguard hook: the writes the gh() wrapper cannot see. Every checker,
# account and repository here is invented; the fake gh answers $FAKE_VIS.

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real (see publicguard.bats).
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  ME="$(id -un)"
  export HOME="$BATS_TEST_TMPDIR/home" USER="$ME" LOGNAME="$ME"
  mkdir -p "$HOME"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
  : > "$GIT_CONFIG_GLOBAL"
  unset PUBLICGUARD
  PG="$BATS_TEST_DIRNAME/../bin/executable_publicguard"
  GHLOG="$BATS_TEST_TMPDIR/gh.log"
  cat > "$BATS_TEST_TMPDIR/gh" <<'SH'
#!/bin/sh
echo "$*" >> "$GHLOG"
case $1 in
  api) [ -n "$FAKE_VIS" ] || exit 1; echo "$FAKE_VIS" ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/gh"
  export PUBLICGUARD_GH="$BATS_TEST_TMPDIR/gh" GHLOG FAKE_VIS=public
  git config --global --add publicguard.check 'acme:! grep -q SECRET'
}

tally() { wc -c < "$XDG_STATE_HOME/publicguard/$1.count" 2>/dev/null | tr -d ' ' || echo 0; }

# bash_hook <command> [cwd]: one Bash payload through the hook.
bash_hook() {
  local p
  p=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[2],"tool_input":{"command":sys.argv[1]}}))' "$1" "${2:-$HOME}")
  run --separate-stderr "$PG" hook <<< "$p"
}

# mcp_hook <tool name> <tool input JSON>
mcp_hook() {
  local p
  p=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":sys.argv[1],"cwd":"/","tool_input":json.loads(sys.argv[2])}))' "$1" "$2")
  run --separate-stderr "$PG" hook <<< "$p"
}

denied() { [ "$status" -eq 0 ] && [[ "$output" == *'"permissionDecision": "deny"'* ]] && [ -z "$stderr" ]; }
passed() { [ "$status" -eq 0 ] && [ -z "$output" ] && [ -z "$stderr" ]; }
reason() { printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecisionReason"])'; }

@test "what is not a write prints nothing, reads no visibility and counts nothing" {
  for c in \
    'ls -la' \
    'gh pr list' \
    'gh issue view 3 --json body' \
    'gh issue create --body SECRET' \
    'gh api repos/octo/demo/issues' \
    'gh api -X GET search/issues -f q=SECRET' \
    "gh api graphql -f query='query{viewer{login}}' -f owner=SECRET" \
    'command gh issue list' \
    'command gh pr view 3 --body SECRET'; do
    bash_hook "$c"
    passed
  done
  [ ! -e "$GHLOG" ]
  [ ! -d "$XDG_STATE_HOME/publicguard" ]
}

@test "each write shape reaches the checkers and is refused with the label only" {
  git config --global gh.octo.private-issues octo/private
  n=0
  for c in \
    "GH_REPO=octo/demo gh api graphql -f query='mutation{x}' -f body=SECRET" \
    'gh api -X POST repos/octo/demo/issues -f body=SECRET' \
    'gh api repos/octo/demo/issues -f body=SECRET' \
    'gh api --method=PATCH repos/octo/demo/issues/1 --raw-field body=SECRET' \
    'gh api -XPOST repos/octo/demo/issues -fbody=SECRET' \
    'command gh issue create --title t --body SECRET -R octo/demo' \
    '/opt/bin/gh pr comment 1 -b SECRET -R octo/demo' \
    'ls && command gh discussion create --repo octo/demo --body SECRET' \
    'echo "gh api -X POST repos/octo/demo/issues -f body=SECRET"'; do
    bash_hook "$c"
    denied
    n=$((n + 1))
  done
  [ "$(reason | head -1)" = "publicguard: not posted. octo/demo is public and this text names something acme keeps private." ]
  [[ "$(reason)" != *SECRET* ]]
  [ "$(tally hook-refused)" -eq "$n" ]
}

@test "clean text on those shapes passes and is counted passed" {
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body=fine'
  passed
  bash_hook "GH_REPO=octo/demo gh api graphql -f query='mutation{x}' -f body=fine"
  passed
  bash_hook 'command gh issue edit 1 --body fine -R octo/demo'
  passed
  [ "$(tally passed)" -eq 3 ]
}

@test "a GitHub MCP write is checked, from its owner and repo; a read is not" {
  mcp_hook mcp__github__create_issue '{"owner":"octo","repo":"demo","title":"t","body":"SECRET"}'
  denied
  mcp_hook mcp__plugin_x_github__add_issue_comment '{"owner":"octo","repo":"demo","body":"fine"}'
  passed
  FAKE_VIS=private mcp_hook mcp__github__update_issue '{"owner":"octo","repo":"private","body":"SECRET"}'
  passed
  [ "$(tally private)" -eq 1 ]
  mcp_hook mcp__github__get_issue '{"owner":"octo","repo":"demo","body":"SECRET"}'
  passed
  mcp_hook mcp__github__create_issue '{"title":"SECRET"}'
  denied
  [[ "$(reason)" == *"GH_REPO=<owner>/<repo>"* ]]
}

@test "the target: the endpoint, GH_REPO, -R, the origin of the cwd; a private one passes unread" {
  mkdir -p "$BATS_TEST_TMPDIR/co"
  git -C "$BATS_TEST_TMPDIR/co" init -q
  git -C "$BATS_TEST_TMPDIR/co" remote add origin git@github-alias:octo/private.git
  export FAKE_VIS=private
  bash_hook 'gh api -X POST repos/octo/private/issues -f body=SECRET'
  passed
  bash_hook 'GH_REPO=octo/private gh api -X POST user/x -f body=SECRET'
  passed
  bash_hook 'command gh issue create --body SECRET -R octo/private'
  passed
  bash_hook 'command gh issue create --body SECRET' "$BATS_TEST_TMPDIR/co"
  passed
  bash_hook 'gh api -X POST repos/{owner}/{repo}/issues -f body=SECRET' "$BATS_TEST_TMPDIR/co"
  passed
  [ "$(tally private)" -eq 5 ]
  [ "$(grep -c . "$GHLOG")" -eq 5 ]
  # The same text with a public origin is refused.
  git -C "$BATS_TEST_TMPDIR/co" remote set-url origin https://github.com/octo/demo
  FAKE_VIS=public bash_hook 'command gh issue create --body SECRET' "$BATS_TEST_TMPDIR/co"
  denied
  [[ "$(reason)" == "publicguard: not posted. octo/demo is public"* ]]
}

@test "a mutation never takes its target from the cwd: from a private checkout it is unknown" {
  mkdir -p "$BATS_TEST_TMPDIR/co"
  git -C "$BATS_TEST_TMPDIR/co" init -q
  git -C "$BATS_TEST_TMPDIR/co" remote add origin git@github.com:octo/private.git
  export FAKE_VIS=private
  bash_hook "gh api graphql -f query='mutation{x}' -f body=SECRET" "$BATS_TEST_TMPDIR/co"
  denied
  [[ "$(reason)" == *"the target repository is unknown"* && "$(reason)" == *"GH_REPO=<owner>/<repo>"* ]]
  [ ! -e "$GHLOG" ]
  [ "$(tally hook-refused)" -eq 1 ]
  bash_hook "GH_REPO=octo/private gh api graphql -f query='mutation{x}' -f body=SECRET" "$BATS_TEST_TMPDIR/co"
  passed
  # A write that no checker objects to passes whatever its target.
  bash_hook "gh api graphql -f query='mutation{x}' -f body=fine" "$BATS_TEST_TMPDIR/co"
  passed
}

@test "files: --input, @file and --body-file are read, relative to the cwd; a missing file is skipped" {
  mkdir -p "$BATS_TEST_TMPDIR/w"
  printf 'has SECRET in it' > "$BATS_TEST_TMPDIR/w/in.json"
  printf 'fine' > "$BATS_TEST_TMPDIR/w/ok.md"
  bash_hook 'gh api -X POST repos/octo/demo/issues --input in.json' "$BATS_TEST_TMPDIR/w"
  denied
  bash_hook 'gh api repos/octo/demo/issues -F body=@in.json' "$BATS_TEST_TMPDIR/w"
  denied
  bash_hook 'command gh issue create -R octo/demo --body-file in.json' "$BATS_TEST_TMPDIR/w"
  denied
  bash_hook 'command gh issue create -R octo/demo --body-file ok.md' "$BATS_TEST_TMPDIR/w"
  passed
  bash_hook 'command gh issue create -R octo/demo --body-file gone.md' "$BATS_TEST_TMPDIR/w"
  passed
  bash_hook 'gh api repos/octo/demo/issues -F body=@gone.md' "$BATS_TEST_TMPDIR/w"
  passed
}

@test "a mutation whose query file sits under the home directory is judged on the file's text, not its path" {
  git config --global --type=bool publicguard.home true
  mkdir -p "$HOME/q"
  printf 'mutation { x }' > "$HOME/q/m.graphql"
  bash_hook "GH_REPO=octo/demo gh api graphql -F query=@$HOME/q/m.graphql -f body=fine"
  passed
  printf 'mutation { x } SECRET' > "$HOME/q/m.graphql"
  bash_hook "GH_REPO=octo/demo gh api graphql -F query=@$HOME/q/m.graphql -f body=fine"
  denied
}

@test "the home rule reads \$HOME in a value as the home directory; the literal path is refused too" {
  git config --global --type=bool publicguard.home true
  bash_hook 'command gh issue create -R octo/demo --body "see $HOME/x"'
  denied
  [[ "$(reason)" == *"holds a path under a home directory"* ]]
  bash_hook 'command gh issue create -R octo/demo --body "see ~/x"'
  passed
  bash_hook 'command gh issue create -R octo/demo --body "see ~/x" -F ~/none.md'
  passed
  bash_hook "command gh issue create -R octo/demo --body 'see /Users/$ME/x'"
  denied
}

@test "a value the shell would still expand is unseen: refused on a public or unknown target, passed on a private one" {
  for c in \
    'command gh issue create -R octo/demo --body "$BODY"' \
    'command gh issue create -R octo/demo --body "${BODY}"' \
    'command gh issue create -R octo/demo --body "$(cat f)"' \
    'command gh issue create -R octo/demo --body $(cat f)' \
    'command gh issue create -R octo/demo --body `cat f`' \
    'command gh issue create -R octo/demo --body-file -' \
    'gh api repos/octo/demo/issues -F body=@-' \
    'gh api repos/octo/demo/issues --input "$F"'; do
    bash_hook "$c"
    denied
    [ "$(reason)" = "publicguard: this write's text is in a variable the check cannot read; pass it as a file (--body-file, --input, -F name=@file) or use the discussions command" ]
  done
  [ "$(tally hook-unseen)" -eq 8 ]
  bash_hook 'gh api -X POST user/things -f body="$BODY"'
  denied
  [ "$(tally hook-unseen)" -eq 9 ]
  FAKE_VIS=private bash_hook 'command gh issue create -R octo/demo --body "$BODY"'
  passed
  [ "$(tally private)" -eq 1 ]
}

@test "a command that cannot be split is checked whole" {
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body="SECRET'
  denied
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body="fine'
  passed
}

@test "with no checker and no home rule a write passes unread; PUBLICGUARD=0 is counted bypassed" {
  : > "$GIT_CONFIG_GLOBAL"
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body="$BODY"'
  passed
  [ ! -e "$GHLOG" ]
  [ "$(tally passed)" -eq 1 ]
  git config --global --add publicguard.check 'acme:! grep -q SECRET'
  PUBLICGUARD=0 bash_hook 'gh api -X POST repos/octo/demo/issues -f body=SECRET'
  passed
  [ "$(tally bypassed)" -eq 1 ]
}

@test "a visibility that cannot be read, and a checker that fails, are refused" {
  FAKE_VIS= bash_hook 'gh api -X POST repos/octo/demo/issues -f body=fine'
  denied
  [ "$(reason)" = "publicguard: not posted. octo/demo could not be checked (visibility)." ]
  [ "$(tally unknown)" -eq 1 ]
  : > "$GIT_CONFIG_GLOBAL"
  git config --global --add publicguard.check 'acme:exit 3'
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body=fine'
  denied
  [ "$(reason)" = "publicguard: not posted. octo/demo could not be checked (acme)." ]
  [ "$(tally broken)" -eq 1 ]
}

@test "an error after the call matched is a refusal, counted broken" {
  p='{"tool_name":"Bash","cwd":5,"tool_input":{"command":"command gh issue create -R octo/demo --body-file x.md"}}'
  run --separate-stderr "$PG" hook <<< "$p"
  denied
  [ "$(reason)" = "publicguard could not check this" ]
  [ "$(tally broken)" -eq 1 ]
}

@test "bad input is silent and exits 0: not JSON, not an object, no python3, a payload without gh" {
  run --separate-stderr "$PG" hook <<< 'gh api -X POST'
  passed
  run --separate-stderr "$PG" hook <<< '[1,"gh"]'
  passed
  run --separate-stderr "$PG" hook <<< '{"tool_name":"Bash","tool_input":{"command":7}} gh'
  passed
  run --separate-stderr "$PG" hook <<< ''
  passed
  mkdir -p "$BATS_TEST_TMPDIR/none"
  run --separate-stderr /usr/bin/env PATH="$BATS_TEST_TMPDIR/none" "$PG" hook <<< '{"tool_name":"Bash","tool_input":{"command":"gh api -X POST"}}'
  passed
  run --separate-stderr "$PG" hook <<< '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
  passed
  [ ! -d "$XDG_STATE_HOME/publicguard" ]
}

@test "status counts what the hook did" {
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body=SECRET'
  bash_hook 'gh api -X POST repos/octo/demo/issues -f body="$X"'
  run "$PG" status
  [[ "$output" == *"hook refused 1 · hook unseen 1" ]]
}
