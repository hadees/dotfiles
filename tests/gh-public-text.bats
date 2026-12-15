#!/usr/bin/env bats

# gh()'s text check (dot_functions, gh_public_text): a session's issue, pull
# request or discussion create, edit or comment in a pinned owner's repository
# pipes its title and body to `publicguard check` (frozen contract C2), with the
# stand-in tests/helpers/publicguard-stub behind $GH_PUBLICGUARD. Same sandbox
# as tests/gh-issue-stamp.bats. All names are fixtures.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  # The pin helper gh() calls, deployed where gh() looks for it.
  mkdir -p "$HOME/.local/libexec/gh-pin"
  cp "$BATS_TEST_DIRNAME/../dot_local/libexec/gh-pin/executable_gh-pin-token" "$HOME/.local/libexec/gh-pin/gh-pin-token"
  chmod +x "$HOME/.local/libexec/gh-pin/gh-pin-token"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null
  export GIT_CONFIG_NOSYSTEM=1
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  unset GH_TOKEN GH_REPO GH_ISSUE_STAMP GH_PRIVATE_CHECK PUBLICGUARD_STUB_EXIT
  export CLAUDECODE=1
  export CLAUDE_CODE_SESSION_ID=test-session
  TALLY="$XDG_STATE_HOME/gh-issue-stamp"

  git config --file "$GIT_CONFIG_GLOBAL" credential.https://github.com/octo-personal.username personal-acct
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

  export GH_STUB_LOG="$BATS_TEST_TMPDIR/calls"
  export GH_STUB_STDIN="$BATS_TEST_TMPDIR/stdin"
  : > "$GH_STUB_LOG"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'STUB'
#!/bin/sh
if [ "$1" = auth ] && [ "$2" = token ] && [ "$3" = --user ]; then
  echo "tok-$4"
  exit 0
fi
echo "TOKEN=${GH_TOKEN-UNSET} $*" | tr '\n' ' ' >> "$GH_STUB_LOG"
echo >> "$GH_STUB_LOG"
if [ "$1" = api ]; then
  echo public
  exit 0
fi
case " $* " in *" -F - "*|*" --body-file - "*) cat > "$GH_STUB_STDIN" ;; esac
echo created
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  export GH_PUBLICGUARD="$BATS_TEST_DIRNAME/helpers/publicguard-stub"
  export PUBLICGUARD_STUB_LOG="$BATS_TEST_TMPDIR/guard"
  : > "$PUBLICGUARD_STUB_LOG"

  DOTFUNCTIONS="$BATS_TEST_DIRNAME/../dot_functions"
  PERSONAL=$(make_repo 'git@github.com:octo-personal/proj-one.git')
  CLOSED=$'a body\n\n_Filed by a Claude session._\n<!-- workboard:filed-by-session v1 -->'
}

make_repo() {
  local repo="$BATS_TEST_TMPDIR/repo-$(echo "$1" | tr -c 'A-Za-z0-9\n' _)"
  rm -rf "$repo"
  git init -q "$repo"
  git -C "$repo" remote add origin "$1"
  echo "$repo"
}

gh_in() {
  local repo="$1"
  shift
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; gh \"\$@\"" zsh "$@"
}

gh_in_stdin() {
  local repo="$1" input="$2"
  shift 2
  run zsh -c "source '$DOTFUNCTIONS'; cd '$repo'; gh \"\$@\"" zsh "$@" <<<"$input"
}

count() {
  if [ -f "$TALLY/$1.count" ]; then wc -c < "$TALLY/$1.count" | tr -d ' '; else echo 0; fi
}

creates() { grep -vc ' api ' "$GH_STUB_LOG" || true; }
asked() { grep -c '^call: ' "$PUBLICGUARD_STUB_LOG" || true; }

private_on() {
  git config --file "$GIT_CONFIG_GLOBAL" gh.octo-personal.private-issues octo-personal/proj-private
}

@test "text: a clean create runs gh, and publicguard was asked for the target and the kind" {
  gh_in "$PERSONAL" issue create --title t --body x
  [ "$status" -eq 0 ]
  [ "$output" = created ]
  grep -q 'TOKEN=tok-personal-acct issue create' "$GH_STUB_LOG"
  grep -qx 'call: check --repo octo-personal/proj-one --kind issue' "$PUBLICGUARD_STUB_LOG"
}

@test "text: a 66 stops each noun and each verb, and gh never runs" {
  export PUBLICGUARD_STUB_EXIT=66
  for noun in issue pr discussion; do
    for verb in create edit comment; do
      gh_in "$PERSONAL" $noun $verb 3 --title t --body x
      [ "$status" -eq 66 ] || { echo "$noun $verb: $status"; false; }
      [[ "$output" == *"publicguard: not posted."* ]]
    done
  done
  [ "$(creates)" -eq 0 ]
  [ "$(asked)" -eq 9 ]
}

@test "text: a 67 is relayed as 67" {
  PUBLICGUARD_STUB_EXIT=67 gh_in "$PERSONAL" pr edit 3 --body x
  [ "$status" -eq 67 ]
  [[ "$output" == *"could not be checked"* ]]
  [ "$(creates)" -eq 0 ]
}

@test "text: any other status from publicguard refuses as 67" {
  PUBLICGUARD_STUB_EXIT=9 gh_in "$PERSONAL" pr edit 3 --body x
  [ "$status" -eq 67 ]
  [[ "$output" == *"publicguard failed (status 9)"* ]]
  [ "$(creates)" -eq 0 ]
}

@test "text: the kind is comment for a comment and the noun otherwise" {
  gh_in "$PERSONAL" issue comment 3 --body x
  gh_in "$PERSONAL" pr edit 3 --body x
  gh_in "$PERSONAL" discussion create --title t --body x
  grep -qx 'call: check --repo octo-personal/proj-one --kind comment' "$PUBLICGUARD_STUB_LOG"
  grep -qx 'call: check --repo octo-personal/proj-one --kind pr' "$PUBLICGUARD_STUB_LOG"
  grep -qx 'call: check --repo octo-personal/proj-one --kind discussion' "$PUBLICGUARD_STUB_LOG"
}

@test "text: the stand-in receives the title and the body, for --body, --body-file and --body-file -" {
  printf 'from a file\n' > "$BATS_TEST_TMPDIR/body.md"
  gh_in "$PERSONAL" issue edit 3 --title "Title 1" --body "inline body"
  gh_in "$PERSONAL" issue edit 3 -t "Title 2" --body-file "$BATS_TEST_TMPDIR/body.md"
  gh_in_stdin "$PERSONAL" "from stdin" issue edit 3 --title=Title3 --body-file -
  [ "$status" -eq 0 ]
  run cat "$PUBLICGUARD_STUB_LOG"
  [[ "$output" == *$'Title 1\ninline body\n----'* ]]
  [[ "$output" == *$'Title 2\nfrom a file\n----'* ]]
  [[ "$output" == *$'Title3\nfrom stdin\n----'* ]]
}

@test "text: standard input reaches gh whole after a pass, by -F - and by --body-file -" {
  gh_in_stdin "$PERSONAL" "$CLOSED" issue create --title t -F -
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_STDIN")" = "$CLOSED" ]
  rm "$GH_STUB_STDIN"
  gh_in_stdin "$PERSONAL" "$CLOSED" pr create --title t --body-file -
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_STDIN")" = "$CLOSED" ]
  [ "$(creates)" -eq 2 ]
  [ "$(asked)" -eq 2 ]
}

@test "text: with the stamp guard on too, standard input is read once and checked by both" {
  git config --file "$GIT_CONFIG_GLOBAL" gh.octo-personal.issue-stamp true
  gh_in_stdin "$PERSONAL" "$CLOSED" issue create --title t -F -
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_STDIN")" = "$CLOSED" ]
  [ "$(asked)" -eq 1 ]
  [ "$(count stamped)" -eq 1 ]
  [ "$(creates)" -eq 1 ]
}

@test "text: gh's own status is kept after a body read from standard input" {
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'STUB'
#!/bin/sh
[ "$1" = auth ] && { echo tok; exit 0; }
cat >/dev/null
exit 7
STUB
  gh_in_stdin "$PERSONAL" "$CLOSED" issue create --title t -F -
  [ "$status" -eq 7 ]
}

@test "text: no title and no body option is counted public-unseen and runs; a title alone is checked" {
  gh_in "$PERSONAL" issue create --web
  [ "$status" -eq 0 ]
  [ "$(count public-unseen)" -eq 1 ]
  [ "$(asked)" -eq 0 ]
  gh_in "$PERSONAL" issue create --title only
  [ "$status" -eq 0 ]
  [ "$(count public-unseen)" -eq 1 ]
  [ "$(asked)" -eq 1 ]
}

@test "text: an edit of options only posts no text, runs gh and is not counted; a bare edit is" {
  gh_in "$PERSONAL" pr edit 12 --add-label x
  [ "$status" -eq 0 ]
  [ "$(count public-unseen)" -eq 0 ]
  [ "$(creates)" -eq 1 ]
  gh_in "$PERSONAL" issue edit 12 -R octo-personal/proj-one
  [ "$status" -eq 0 ]
  [ "$(count public-unseen)" -eq 1 ]
  gh_in "$PERSONAL" issue edit 12
  [ "$(count public-unseen)" -eq 2 ]
  [ "$(asked)" -eq 0 ]
}

@test "text: a body file that cannot be read is counted public-unseen, and its title is still checked" {
  gh_in "$PERSONAL" pr create --title seen --body-file "$BATS_TEST_TMPDIR/missing.md"
  [ "$status" -eq 0 ]
  [ "$(count public-unseen)" -eq 1 ]
  grep -qx seen "$PUBLICGUARD_STUB_LOG"
}

@test "text: outside a session, for an unpinned owner, and without publicguard nothing is asked" {
  unset CLAUDECODE
  gh_in "$PERSONAL" issue create --title t --body x
  [ "$status" -eq 0 ]
  export CLAUDECODE=1
  other=$(make_repo 'git@github.com:octo-stranger/proj.git')
  PUBLICGUARD_STUB_EXIT=66 gh_in "$other" issue create --title t --body x
  [ "$status" -eq 0 ]
  GH_PUBLICGUARD="$BATS_TEST_TMPDIR/not-there" PUBLICGUARD_STUB_EXIT=66 gh_in "$PERSONAL" issue create --web
  [ "$status" -eq 0 ]
  [ "$(asked)" -eq 0 ]
  [ ! -e "$TALLY" ]
}

@test "text: an edit or a comment on a URL asks about the URL's repository, not the cwd's" {
  gh_in "$PERSONAL" issue comment https://github.com/octo-personal/proj-two/issues/3 --body x
  grep -qx 'call: check --repo octo-personal/proj-two --kind comment' "$PUBLICGUARD_STUB_LOG"
}

@test "text: the stamp's refusal outranks 66, which outranks 65; every refusal prints" {
  private_on
  export PUBLICGUARD_STUB_EXIT=66
  git config --file "$GIT_CONFIG_GLOBAL" gh.octo-personal.issue-stamp true
  public=$(make_repo 'git@github.com:octo-personal/proj-two.git')
  gh_in "$public" issue create --title t --body x
  [ "$status" -eq 64 ]
  [[ "$output" == *"gh: not run yet. octo-personal/proj-two is public."* ]]
  [[ "$output" == *"gh: not created. In this repository"* ]]
  [[ "$output" == *"publicguard: not posted."* ]]
  rm -rf "$TALLY/asked"
  gh_in "$public" issue create --title t --body "$CLOSED"
  [ "$status" -eq 66 ]
  [[ "$output" == *"gh: not run yet."* ]]
  [[ "$output" == *"publicguard: not posted."* ]]
  rm -rf "$TALLY/asked"
  unset PUBLICGUARD_STUB_EXIT
  gh_in "$public" issue create --title t --body "$CLOSED"
  [ "$status" -eq 65 ]
  [ "$(creates)" -eq 0 ]
}

@test "text: discussion create meets the once-a-session question; edit and comment do not" {
  private_on
  public=$(make_repo 'git@github.com:octo-personal/proj-two.git')
  gh_in "$public" discussion create --title t --body x
  [ "$status" -eq 65 ]
  gh_in "$public" discussion create --title t --body x
  [ "$status" -eq 0 ]
  rm -rf "$TALLY/asked"
  gh_in "$public" discussion edit 3 --body x
  gh_in "$public" discussion comment 3 --body x
  gh_in "$public" issue comment 3 --body x
  [ "$status" -eq 0 ]
  [ ! -e "$TALLY/asked" ]
}

@test "text: gh-doctor prints a public: line, publicguard's status or not deployed" {
  run zsh -c "source '$DOTFUNCTIONS'; cd '$PERSONAL'; GH_PUBLICGUARD=$BATS_TEST_TMPDIR/not-there gh-doctor"
  [[ "$output" == *$'\npublic:  publicguard not deployed'* ]]
  cat > "$BATS_TEST_TMPDIR/pg-status" <<'STUB'
#!/bin/sh
[ "$1" = status ] && echo "publicguard: 1 checkers (x) · home rule off"
STUB
  chmod +x "$BATS_TEST_TMPDIR/pg-status"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$PERSONAL'; GH_PUBLICGUARD=$BATS_TEST_TMPDIR/pg-status gh-doctor"
  [[ "$output" == *$'\npublic:  publicguard: 1 checkers (x) · home rule off'* ]]
}

@test "text: gh-doctor's public: line ends with the wrapper's unseen count" {
  gh_in "$PERSONAL" issue create --web
  printf '#!/bin/sh\n[ "$1" = status ] && echo "publicguard: status line"\n' > "$BATS_TEST_TMPDIR/pg-status"
  chmod +x "$BATS_TEST_TMPDIR/pg-status"
  run zsh -c "source '$DOTFUNCTIONS'; cd '$PERSONAL'; GH_PUBLICGUARD=$BATS_TEST_TMPDIR/pg-status gh-doctor"
  [[ "$output" == *$'\npublic:  publicguard: status line · wrapper unseen 1\n'* ]]
}
