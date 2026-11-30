#!/usr/bin/env bats

# The push door, dot_local/libexec/publicguard/executable_push, run directly
# (frozen contract C7). `publicguard target` and `count` are tests/helpers/
# publicguard-stub, the engine is tests/helpers/publicguard-git-scan-stub, so
# nothing here reads GitHub or scans a tree. Every repository, label and path
# is invented. The hook that calls the door is in git-hooks.bats; the real
# pieces together are in publicguard-git-e2e.bats.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  : > "$GIT_CONFIG_GLOBAL"
  unset PUBLICGUARD PUBLICGUARD_BIN PUBLICGUARD_LIBEXEC
  DOOR="$BATS_TEST_DIRNAME/../dot_local/libexec/publicguard/executable_push"
  export PUBLICGUARD_LIBEXEC="$BATS_TEST_TMPDIR/libexec"
  mkdir -p "$PUBLICGUARD_LIBEXEC"
  cp "$BATS_TEST_DIRNAME/helpers/publicguard-git-scan-stub" "$PUBLICGUARD_LIBEXEC/git-scan"
  export PUBLICGUARD_BIN="$BATS_TEST_DIRNAME/helpers/publicguard-stub"
  export PUBLICGUARD_STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  export PUBLICGUARD_STUB_TARGETS="$BATS_TEST_TMPDIR/targets"
  export GIT_SCAN_STUB_LOG="$BATS_TEST_TMPDIR/scan.log"
  export GIT_SCAN_STUB_RULES="$BATS_TEST_TMPDIR/rules"
  : > "$PUBLICGUARD_STUB_TARGETS"; : > "$GIT_SCAN_STUB_RULES"
  REPO="$BATS_TEST_TMPDIR/repo"
  git init -q "$REPO"
  cd "$REPO" || return 1
  REFS=$'refs/heads/main aaa refs/heads/main bbb\nrefs/heads/topic ccc refs/heads/topic ddd'
  URL='git@github.com:octo/dots.git'
  : > "$BATS_TEST_TMPDIR/deny-a" ; : > "$BATS_TEST_TMPDIR/deny-b"
}

# source <label> <path>: register a deny source.
source_() { git config --add publicguard.deny "$1:$2"; }
# target <slug> <verdict> <class> <source> <visibility>: what `target` answers.
target() { printf '%s\t%s\t%s\t%s\t-\t%s\n' "$2" "$1" "$3" "$4" "$5" >> "$PUBLICGUARD_STUB_TARGETS"; }
# door [<args>]: run the door with $REFS on standard input.
door() { run --separate-stderr "$DOOR" "${@:-origin}" "$URL" <<< "$REFS"; }
counts() { grep '^count:' "$PUBLICGUARD_STUB_LOG" 2>/dev/null | tr '\n' ' '; }
scans() { grep -c '^scan:' "$GIT_SCAN_STUB_LOG" 2>/dev/null || true; }

bats_require_minimum_version 1.5.0

@test "the door is valid sh" {
  sh -n "$DOOR"
}

@test "no source registered: exit 0, nothing printed, nothing counted, nothing run" {
  door
  [ "$status" -eq 0 ]
  [ -z "$output" ] && [ -z "$stderr" ]
  [ ! -e "$PUBLICGUARD_STUB_LOG" ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "a private target passes and counts push-private; no engine runs" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots pass private repo private
  door
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(counts)" = "count: push-private " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "a target that is not on GitHub passes and counts push-elsewhere" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots elsewhere none - -
  door
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(counts)" = "count: push-elsewhere " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "an unreadable visibility refuses the push for an owner with no class key" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots unknown none - '?'
  door
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "publicguard: push refused. octo/dots's visibility could not be read, so it cannot be told from a public repository. Try again." ]
  [ "$(counts)" = "count: push-unknown " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "an unreadable visibility refuses the push for a repository pinned private, too" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots unknown private repo '?'
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. octo/dots's visibility could not be read, so it cannot be told from a public repository. Try again." ]
  [ "$(counts)" = "count: push-unknown " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "a target command that fails any other way refuses with push-broken" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  printf '#!/bin/sh\nif [ "$1" = count ]; then echo "count: $2" >> "$PUBLICGUARD_STUB_LOG"; exit 0; fi\nexit 2\n' > "$BATS_TEST_TMPDIR/bin-fails"
  chmod +x "$BATS_TEST_TMPDIR/bin-fails"
  PUBLICGUARD_BIN="$BATS_TEST_TMPDIR/bin-fails" door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. publicguard could not classify the target." ]
  [ "$(counts)" = "count: push-broken " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "an exit 0 with a verdict outside the contract is push-broken, never a pass" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots unread none - -
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. publicguard could not classify the target." ]
  [ "$(counts)" = "count: push-broken " ]
}

@test "a guarded target with a clean scan passes, silent, and counts push-passed" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  door
  [ "$status" -eq 0 ]
  [ -z "$output" ] && [ -z "$stderr" ]
  [ "$(counts)" = "count: push-passed " ]
  grep -qx "scan: $BATS_TEST_TMPDIR/deny-a origin $URL repo=octo/dots label=acme stdin=2" "$GIT_SCAN_STUB_LOG"
}

@test "a hit in a public repository is refused, naming the label; no pin hint for a repository pin" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  echo 'acme push octo/dots 1 2' > "$GIT_SCAN_STUB_RULES"
  door
  [ "$status" -eq 1 ]
  # The engine's two hit lines come first, then the door's one line.
  [ "${#stderr_lines[@]}" -eq 3 ]
  [ "${stderr_lines[2]}" = "publicguard: push refused. octo/dots is public and acme found text kept private (listed above)." ]
  [ "$(counts)" = "count: push-refused " ]
}

@test "a hit in a prepublic repository by owner default adds the pin line" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard prepublic owner -
  echo 'acme push octo/dots 1 1' > "$GIT_SCAN_STUB_RULES"
  door
  [ "$status" -eq 1 ]
  [ "${#stderr_lines[@]}" -eq 3 ]
  [ "${stderr_lines[1]}" = "publicguard: push refused. octo/dots is marked prepublic and acme found text kept private (listed above)." ]
  [ "${stderr_lines[2]}" = 'publicguard: a repository that will never be public is pinned in the overlay that owns octo: [publicguard "octo/dots"] class = private' ]
}

@test "the pin line is absent for a repository pin and for a public repository under an owner default" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  echo 'acme push octo/dots 1 1' > "$GIT_SCAN_STUB_RULES"
  target octo/dots guard prepublic repo -
  door
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"is marked prepublic and acme found"* ]]
  [[ "$stderr" != *"will never be public"* ]]
  : > "$PUBLICGUARD_STUB_TARGETS"
  target octo/dots guard prepublic owner public
  door
  [[ "$stderr" == *"is public and acme found"* ]]
  [[ "$stderr" != *"will never be public"* ]]
}

@test "two sources, one clean and one hit: only the hitting label is named, and both see the whole ref list" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  source_ beta "$BATS_TEST_TMPDIR/deny-b"
  target octo/dots guard none - public
  echo 'beta push octo/dots 1 1' > "$GIT_SCAN_STUB_RULES"
  door
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"octo/dots is public and beta found text kept private"* ]]
  [[ "$stderr" != *acme* ]]
  grep -qx "scan: $BATS_TEST_TMPDIR/deny-a origin $URL repo=octo/dots label=acme stdin=2" "$GIT_SCAN_STUB_LOG"
  grep -qx "scan: $BATS_TEST_TMPDIR/deny-b origin $URL repo=octo/dots label=beta stdin=2" "$GIT_SCAN_STUB_LOG"
  [ "$(counts)" = "count: push-refused " ]
}

@test "two sources that both hit are both named" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  source_ beta "$BATS_TEST_TMPDIR/deny-b"
  target octo/dots guard none - public
  echo '* push * 1 1' > "$GIT_SCAN_STUB_RULES"
  door
  [[ "$stderr" == *"octo/dots is public and acme, beta found text kept private"* ]]
}

@test "a source value with no colon is push-broken, and the others still run" {
  git config --add publicguard.deny "nocolon"
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. a deny source could not scan octo/dots." ]
  [ "$(counts)" = "count: push-broken " ]
  [ "$(scans)" -eq 1 ]
}

@test "a label with a character outside the set is malformed" {
  git config --add publicguard.deny "ac me:$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. a deny source could not scan octo/dots." ]
}

@test "a deny file that cannot be read is push-broken, named by its label" {
  source_ acme "$BATS_TEST_TMPDIR/missing"
  target octo/dots guard none - public
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. acme could not scan octo/dots." ]
  [ "$(counts)" = "count: push-broken " ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "an engine that is not executable is push-broken for every source" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  rm "$PUBLICGUARD_LIBEXEC/git-scan"
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. acme could not scan octo/dots." ]
  [ "$(counts)" = "count: push-broken " ]
}

@test "an engine that exits 2 with no hit elsewhere is push-broken" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  echo 'acme push octo/dots 2 0' > "$GIT_SCAN_STUB_RULES"
  door
  [ "$status" -eq 1 ]
  [ "$stderr" = "publicguard: push refused. acme could not scan octo/dots." ]
  [ "$(counts)" = "count: push-broken " ]
}

@test "a hit wins over a broken source: refused, not broken" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  source_ beta "$BATS_TEST_TMPDIR/deny-b"
  target octo/dots guard none - public
  printf 'acme push octo/dots 2 0\nbeta push octo/dots 1 1\n' > "$GIT_SCAN_STUB_RULES"
  door
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"is public and beta found text"* ]]
  [ "$(counts)" = "count: push-refused " ]
}

@test "the target URL is the second argument, else the push URL, else the URL, else the remote name" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  for r in given pushed fetched bare; do target "octo/$r" guard none - public; done
  git remote add origin 'git@github.com:octo/fetched.git'
  git config remote.origin.pushurl 'git@github.com:octo/pushed.git'
  run --separate-stderr "$DOOR" origin 'git@github.com:octo/given.git' <<< "$REFS"
  grep -q 'repo=octo/given ' "$GIT_SCAN_STUB_LOG"
  run --separate-stderr "$DOOR" origin <<< "$REFS"
  grep -q 'repo=octo/pushed ' "$GIT_SCAN_STUB_LOG"
  git config --unset remote.origin.pushurl
  run --separate-stderr "$DOOR" origin <<< "$REFS"
  grep -q 'repo=octo/fetched ' "$GIT_SCAN_STUB_LOG"
  run --separate-stderr "$DOOR" 'git@github.com:octo/bare.git' <<< "$REFS"
  grep -q 'repo=octo/bare ' "$GIT_SCAN_STUB_LOG"
}

@test "a leading ~/ and the literal \$HOME in a deny path are expanded" {
  mkdir -p "$HOME/lists"
  : > "$HOME/lists/one"; : > "$HOME/lists/two"
  git config --add publicguard.deny 'acme:~/lists/one'
  git config --add publicguard.deny 'beta:$HOME/lists/two'
  target octo/dots guard none - public
  door
  [ "$status" -eq 0 ]
  grep -qx "scan: $HOME/lists/one origin $URL repo=octo/dots label=acme stdin=2" "$GIT_SCAN_STUB_LOG"
  grep -qx "scan: $HOME/lists/two origin $URL repo=octo/dots label=beta stdin=2" "$GIT_SCAN_STUB_LOG"
}

@test "the door never prints the URL, and leaves no ref list behind" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"; mkdir -p "$TMPDIR"
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  echo 'acme push octo/dots 1 1' > "$GIT_SCAN_STUB_RULES"
  door
  [[ "$stderr" != *"git@github.com"* ]]
  [ -z "$(ls "$TMPDIR")" ]
}

@test "PUBLICGUARD=0 is not read" {
  source_ acme "$BATS_TEST_TMPDIR/deny-a"
  target octo/dots guard none - public
  echo 'acme push octo/dots 1 1' > "$GIT_SCAN_STUB_RULES"
  PUBLICGUARD=0 door
  [ "$status" -eq 1 ]
}
