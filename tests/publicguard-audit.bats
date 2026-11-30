#!/usr/bin/env bats

# publicguard audit (dot_local/libexec/publicguard/audit.py), contract C8 in
# .claude/rules/publicguard-git.md. The command and the engine are the
# stand-ins in tests/helpers; every owner, repository and label is invented.
# Fixture clones live under $HOME/code and are never committed to.

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real: an asdf shim first on PATH finds no
  # version under a fake HOME and exits 126 instead of running.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  export HOME="$BATS_TEST_TMPDIR/home" GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
  mkdir -p "$HOME/code" "$HOME/.git-hooks" "$BATS_TEST_TMPDIR/libexec"
  AUDIT="$BATS_TEST_DIRNAME/../dot_local/libexec/publicguard/audit.py"

  # A hook with the door in it, the hooks directory every clone is expected to use.
  printf '#!/bin/sh\n"$HOME/bin/publicguard" push "$@"\n' > "$HOME/.git-hooks/pre-push"
  chmod +x "$HOME/.git-hooks/pre-push"
  git config --global core.hooksPath "$HOME/.git-hooks"

  export PUBLICGUARD_BIN="$BATS_TEST_DIRNAME/helpers/publicguard-stub"
  export PUBLICGUARD_LIBEXEC="$BATS_TEST_TMPDIR/libexec"
  export PUBLICGUARD_HOOKS="$HOME/.git-hooks"
  ln -s "$BATS_TEST_DIRNAME/helpers/publicguard-git-scan-stub" "$PUBLICGUARD_LIBEXEC/git-scan"
  export PUBLICGUARD_STUB_TARGETS="$BATS_TEST_TMPDIR/targets"
  export GIT_SCAN_STUB_LOG="$BATS_TEST_TMPDIR/scan.log" GIT_SCAN_STUB_RULES="$BATS_TEST_TMPDIR/rules"
  : > "$PUBLICGUARD_STUB_TARGETS"
  : > "$GIT_SCAN_STUB_RULES"
  : > "$BATS_TEST_TMPDIR/alpha.deny"
  : > "$BATS_TEST_TMPDIR/beta.deny"
  git config --global --add publicguard.deny 'alpha:$HOME/../alpha.deny'
  unset PUBLICGUARD
}

# clone <dir under $HOME/code> <origin url>: a repository with an origin.
clone() {
  mkdir -p "$HOME/code/$1"
  git init -q "$HOME/code/$1"
  git -C "$HOME/code/$1" remote add origin "$2"
}

# class <verdict> <slug> <class> <source> <scope> <visibility>: what the
# command's `target` answers for that slug.
class() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$PUBLICGUARD_STUB_TARGETS"; }

audit() { python3 -I "$AUDIT" "$@"; }
tsv() { run --separate-stderr audit --tsv "$HOME/code" "$@"; }

@test "one row for each class and visibility pairing" {
  clone a git@github.com:octo/a.git;   class guard octo/a prepublic owner global public
  clone b git@github.com:octo/b.git;   class guard octo/b prepublic repo global private
  clone c git@github.com:octo/c.git;   class pass octo/c private repo global private
  clone d git@github.com:octo/d.git;   class pass octo/d private repo global internal
  clone e git@github.com:octo/e.git;   class guard octo/e private repo global public
  tsv
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'a\tprepublic\tpublic\ton\tclean\tok')" ]
  [ "${lines[1]}" = "$(printf 'b\tprepublic*\tprivate\ton\tclean\tok')" ]
  [ "${lines[2]}" = "$(printf 'c\tprivate*\tprivate\ton\t-\tok')" ]
  [ "${lines[3]}" = "$(printf 'd\tprivate*\tinternal\ton\t-\tok')" ]
  [ "${lines[4]}" = "$(printf 'e\tprivate*\tpublic\ton\tclean\tFAIL:private-but-public')" ]
  [ "${#lines[@]}" -eq 5 ]
}

@test "an audit with every row ok exits 0" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  tsv
  [ "$status" -eq 0 ]
}

@test "an unmanaged clone and a clone with no origin are counted and nothing runs in them" {
  clone a git@github.com:octo/a.git;       class guard octo/a prepublic owner global public
  clone u git@github.com:octo/u.git                  # no class: unmanaged
  clone v git@example.test:somebody/v.git            # another host, class none
  mkdir -p "$HOME/code/n" && git init -q "$HOME/code/n"   # no origin
  run --separate-stderr audit "$HOME/code"
  [ "$status" -eq 0 ]
  [ "$stderr" = "publicguard audit: 1 managed, 2 unmanaged, 1 without an origin; sources: alpha" ]
  [ "$(grep -c . "$GIT_SCAN_STUB_LOG")" -eq 1 ]
  grep -q 'repo=octo/a ' "$GIT_SCAN_STUB_LOG"
  ! grep -q 'octo/u\|somebody/v' "$GIT_SCAN_STUB_LOG" || { echo "the engine ran in an unmanaged clone"; false; }
}

@test "the footer counts add up to every clone found" {
  clone a git@github.com:octo/a.git; class pass octo/a private repo global private
  clone b git@github.com:octo/b.git; class pass octo/b private repo global private
  clone u git@github.com:octo/u.git
  mkdir -p "$HOME/code/n" && git init -q "$HOME/code/n"
  run --separate-stderr audit "$HOME/code"
  [ "$stderr" = "publicguard audit: 2 managed, 1 unmanaged, 1 without an origin; sources: alpha" ]
}

@test "--owner keeps the listed owners only, and may be repeated" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone b git@github.com:inc/b.git;  class guard inc/b prepublic owner global public
  clone c git@github.com:zed/c.git;  class guard zed/c prepublic owner global public
  tsv --owner octo
  [ "$output" = "$(printf 'a\tprepublic\tpublic\ton\tclean\tok')" ]
  tsv --owner OCTO --owner inc
  [ "${#lines[@]}" -eq 2 ]
}

@test "the gate column: hookspath, no-hook, no-door" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  git -C "$HOME/code/a" config core.hooksPath "$BATS_TEST_TMPDIR/elsewhere"
  tsv
  [ "$status" -eq 1 ]
  [ "$output" = "$(printf 'a\tprepublic\tpublic\toff:hookspath\tclean\tFAIL:gate')" ]
  git -C "$HOME/code/a" config --unset core.hooksPath
  chmod -x "$HOME/.git-hooks/pre-push"
  tsv
  [[ "$output" == *$'\toff:no-hook\t'* ]]
  chmod +x "$HOME/.git-hooks/pre-push"
  printf '#!/bin/sh\nexit 0\n' > "$HOME/.git-hooks/pre-push"
  tsv
  [[ "$output" == *$'\toff:no-door\t'* ]]
}

@test "an unset hooks path is off:hookspath" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  git config --global --unset core.hooksPath
  tsv
  [[ "$output" == *$'\toff:hookspath\t'* ]]
}

@test "a command that is not executable stops the audit with one line" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  PUBLICGUARD_BIN="$BATS_TEST_TMPDIR/missing" run --separate-stderr audit --tsv "$HOME/code"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "publicguard audit: $BATS_TEST_TMPDIR/missing is not executable; clones cannot be classified." ]
}

@test "a tree count fails and skip does not" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone s git@github.com:octo/s.git; class guard octo/s prepublic owner global public
  printf '%s\n' 'alpha worktree octo/a 1 3' 'alpha worktree octo/s 0 skip' > "$GIT_SCAN_STUB_RULES"
  tsv
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'a\tprepublic\tpublic\ton\t3\tFAIL:tree')" ]
  [ "${lines[1]}" = "$(printf 's\tprepublic\tpublic\ton\tskip\tok')" ]
}

@test "counts are summed over two sources, and an engine that cannot scan is broken" {
  git config --global --add publicguard.deny "beta:$BATS_TEST_TMPDIR/beta.deny"
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone b git@github.com:octo/b.git; class guard octo/b prepublic owner global public
  printf '%s\n' 'alpha worktree octo/a 1 2' 'beta worktree octo/a 1 5' \
    'alpha worktree octo/b 0 0' 'beta worktree octo/b 2 0' > "$GIT_SCAN_STUB_RULES"
  tsv
  [ "${lines[0]}" = "$(printf 'a\tprepublic\tpublic\ton\t7\tFAIL:tree')" ]
  [ "${lines[1]}" = "$(printf 'b\tprepublic\tpublic\ton\tbroken\tFAIL:broken')" ]
}

@test "a malformed source value or a deny file that cannot be read is broken" {
  git config --global --add publicguard.deny "no-colon-here"
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  tsv
  [ "$output" = "$(printf 'a\tprepublic\tpublic\ton\tbroken\tFAIL:broken')" ]
  git config --global --unset-all publicguard.deny
  git config --global publicguard.deny "alpha:$BATS_TEST_TMPDIR/absent.deny"
  tsv
  [[ "$output" == *$'\tbroken\t'* ]]
}

@test "a pin from the repository's own config is local-pin, and is marked with !" {
  clone a git@github.com:octo/a.git; class pass octo/a private repo local private
  tsv
  [ "$status" -eq 1 ]
  [ "$output" = "$(printf 'a\tprivate*!\tprivate\ton\t-\tFAIL:local-pin')" ]
}

@test "a visibility that cannot be read is unknown-visibility" {
  clone a git@github.com:octo/a.git; class unknown octo/a private repo global '?'
  tsv
  [ "$status" -eq 1 ]
  [ "$output" = "$(printf 'a\tprivate*\t?\ton\t-\tFAIL:unknown-visibility')" ]
}

@test "an invalid class is guarded and fails" {
  clone a git@github.com:octo/a.git; class guard octo/a invalid owner global public
  tsv
  [ "$output" = "$(printf 'a\tinvalid\tpublic\ton\tclean\tFAIL:invalid-class')" ]
}

@test "one clone can carry several failures, in the contract's order" {
  clone a git@github.com:octo/a.git; class guard octo/a private repo local public
  git -C "$HOME/code/a" config core.hooksPath "$BATS_TEST_TMPDIR/elsewhere"
  printf '%s\n' 'alpha worktree octo/a 1 1' > "$GIT_SCAN_STUB_RULES"
  tsv
  [ "$output" = "$(printf 'a\tprivate*!\tpublic\toff:hookspath\t1\tFAIL:tree,gate,private-but-public,local-pin')" ]
}

@test "--tsv rows have six fields and no footer; the table has a header and a footer on standard error" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone b git@github.com:octo/b.git; class pass octo/b private repo global private
  tsv
  [ -z "$stderr" ]
  while IFS= read -r line; do
    [ "$(printf '%s' "$line" | awk -F'\t' '{print NF}')" -eq 6 ]
  done <<< "$output"
  run --separate-stderr audit "$HOME/code"
  [ "${lines[0]}" = "project  class      github   gate  tree   verdict" ]
  [ "${lines[1]}" = "a        prepublic  public   on    clean  ok" ]
  [ "${lines[2]}" = "b        private*   private  on    -      ok" ]
  [[ "$stderr" == "publicguard audit: 2 managed"* ]]
}

@test "the engine is only ever asked for --worktree" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone b git@github.com:octo/b.git; class guard octo/b private repo global public
  tsv
  [ "$(grep -c . "$GIT_SCAN_STUB_LOG")" -eq 2 ]
  ! grep -v -- ' --worktree repo=' "$GIT_SCAN_STUB_LOG" || { echo "the engine ran in a mode other than --worktree"; false; }
  ! grep -q -- '--all' "$GIT_SCAN_STUB_LOG" || { echo "the engine was asked for --all"; false; }
}

@test "only a guarded clone is scanned" {
  clone c git@github.com:octo/c.git; class pass octo/c private repo global private
  tsv
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "--verbose prints the engine's hit lines for a failing clone, and for no other" {
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  clone b git@github.com:octo/b.git; class guard octo/b prepublic owner global public
  printf '%s\n' 'alpha worktree octo/a 1 2' > "$GIT_SCAN_STUB_RULES"
  run --separate-stderr audit --verbose --tsv "$HOME/code"
  [ "$stderr" = "a [alpha]
  hit 1
  hit 2" ]
  run --separate-stderr audit --tsv "$HOME/code"
  [ -z "$stderr" ]
}

@test "no deny source registered is one line and exit 0" {
  git config --global --unset-all publicguard.deny
  clone a git@github.com:octo/a.git; class guard octo/a prepublic owner global public
  run --separate-stderr audit "$HOME/code"
  [ "$status" -eq 0 ]
  [ "$output" = "publicguard audit: no deny source is registered; nothing to audit." ]
  [ ! -e "$GIT_SCAN_STUB_LOG" ]
}

@test "roots: the arguments, else routes.root, else \$HOME/code; two levels deep, first repository wins" {
  clone a git@github.com:octo/a.git;  class guard octo/a prepublic owner global public
  clone o/b git@github.com:octo/b.git; class guard octo/b prepublic owner global public
  clone o/b/inner git@github.com:octo/i.git; class guard octo/i prepublic owner global public
  clone x/y/z git@github.com:octo/z.git;  class guard octo/z prepublic owner global public
  clone .hidden git@github.com:octo/h.git; class guard octo/h prepublic owner global public
  clone node_modules/m git@github.com:octo/m.git; class guard octo/m prepublic owner global public
  run --separate-stderr audit --tsv
  [ "$(printf '%s\n' "$output" | cut -f1 | tr '\n' ' ')" = "a o/b " ]
  mkdir -p "$BATS_TEST_TMPDIR/other"
  git init -q "$BATS_TEST_TMPDIR/other/q" && git -C "$BATS_TEST_TMPDIR/other/q" remote add origin git@github.com:octo/q.git
  class guard octo/q prepublic owner global public
  git config --global routes.root "$BATS_TEST_TMPDIR/other"
  run --separate-stderr audit --tsv
  [ "$(printf '%s\n' "$output" | cut -f1)" = "q" ]
  run --separate-stderr audit --tsv "$HOME/code/o"
  [ "$(printf '%s\n' "$output" | cut -f1)" = "b" ]
}

@test "an unknown option is usage, exit 2" {
  run --separate-stderr audit --nonsense
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"usage: publicguard audit"* ]]
}
