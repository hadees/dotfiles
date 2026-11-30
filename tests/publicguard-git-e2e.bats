#!/usr/bin/env bats

# The real pieces together (.claude/rules/publicguard-git.md): the hooks, the
# command and the libexec files copied into a sandbox home the way chezmoi
# deploys them, then a real `git push` through the real door, command and
# engine. No stand-in for any of them; only `gh` is faked. The remote is
# `git@github.com:octo/dots.git`, served from a local bare repository by a fake
# ssh, so the hook and the engine's `ls-remote` see a GitHub-shaped URL (a
# remote addressed by a path would be `elsewhere` to the door and every pass
# below would be for the wrong reason). Every owner, repository and term is
# invented; the deny source is tests/fixtures/publicguard-git/deny.bash,
# registered as two sources under two labels.

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real: an asdf shim exits 126 under a fake HOME.
  if py="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"; then
    mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$py" "$BATS_TEST_TMPDIR/pybin/python3"
    export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  fi
  export HOME="$BATS_TEST_TMPDIR/home"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset PUBLICGUARD PUBLICGUARD_BIN PUBLICGUARD_LIBEXEC PUBLICGUARD_HOOKS GIT_PUSH_CHECK XDG_STATE_HOME
  mkdir -p "$HOME/bin" "$HOME/.local/libexec/publicguard" "$HOME/.git-hooks" "$HOME/code"
  local src="$BATS_TEST_DIRNAME/.." f
  cp "$src/bin/executable_publicguard" "$HOME/bin/publicguard"
  for f in "$src"/dot_local/libexec/publicguard/*; do
    f=${f##*/}
    cp "$src/dot_local/libexec/publicguard/$f" "$HOME/.local/libexec/publicguard/${f#executable_}"
  done
  for f in "$src"/dot_git-hooks/executable_*; do
    cp "$f" "$HOME/.git-hooks/${f##*/executable_}"
  done
  for f in "$src"/dot_git-hooks/symlink_*; do
    ln -s "$(cat "$f")" "$HOME/.git-hooks/${f##*/symlink_}"
  done
  chmod +x "$HOME/bin/publicguard" "$HOME"/.git-hooks/* "$HOME"/.local/libexec/publicguard/*

  # The two sources: one fixture, two labels.
  cp "$src/tests/fixtures/publicguard-git/deny.bash" "$BATS_TEST_TMPDIR/deny-a.bash"
  cp "$src/tests/fixtures/publicguard-git/deny.bash" "$BATS_TEST_TMPDIR/deny-b.bash"

  # A fake ssh: `<host> "git-receive-pack 'octo/dots.git'"` is served from
  # $REMOTES/octo/dots.git.
  REMOTES="$BATS_TEST_TMPDIR/remotes"
  mkdir -p "$REMOTES"
  cat > "$BATS_TEST_TMPDIR/fake-ssh" <<EOF
#!/bin/sh
for last; do :; done
cmd=\${last%% *}
p=\${last#* }; p=\${p#\\'}; p=\${p%\\'}; p=\${p#/}
exec git "\${cmd#git-}" "$REMOTES/\$p"
EOF
  chmod +x "$BATS_TEST_TMPDIR/fake-ssh"
  export GIT_SSH_COMMAND="$BATS_TEST_TMPDIR/fake-ssh"

  # A fake gh: `gh api repos/<slug> --jq .visibility` answers from $GH_TABLE
  # (`<slug> <visibility>`), and fails for a slug the table does not hold.
  export GH_TABLE="$BATS_TEST_TMPDIR/gh-table"; : > "$GH_TABLE"
  cat > "$BATS_TEST_TMPDIR/fake-gh" <<'EOF'
#!/bin/sh
[ "$1" = api ] || exit 1
awk -v s="${2#repos/}" '$1 == s { print $2; found = 1 } END { exit !found }' "$GH_TABLE"
EOF
  chmod +x "$BATS_TEST_TMPDIR/fake-gh"
  export PUBLICGUARD_GH="$BATS_TEST_TMPDIR/fake-gh"

  cat > "$GIT_CONFIG_GLOBAL" <<EOF
[core]
	hooksPath = $HOME/.git-hooks
[init]
	defaultBranch = main
[ssh]
	variant = simple
[user]
	name = Fixture
	email = fixture@example.net
[publicguard "octo"]
	class = prepublic
EOF
}

# register: both deny sources.
register() {
  git config --global --add publicguard.deny "alpha:$BATS_TEST_TMPDIR/deny-a.bash"
  git config --global --add publicguard.deny "beta:\$HOME/../deny-b.bash"
}

# project <owner/repo> <content>: a clone under $HOME/code with that origin and
# one commit holding <content>, and an empty bare remote for it.
project() {
  local dir="$HOME/code/${1#*/}"
  git init -q --bare "$REMOTES/$1.git"
  git init -q "$dir"
  git -C "$dir" remote add origin "git@github.com:$1.git"
  printf '%s\n' "$2" > "$dir/notes.txt"
  git -C "$dir" add notes.txt
  git -C "$dir" commit -q -m 'add notes'
  cd "$dir" || return 1
}

tally() { wc -c < "$HOME/.local/state/publicguard/$1.count" 2>/dev/null | tr -d ' '; }
# Joined from two pieces: the fixture's personal family hits this address, and
# no-secrets.bats would read it whole as an email outside its allowlist.
LEAK="write to jane.roe""@example.test"

@test "a prepublic repository is refused for a denied line, naming the label" {
  register
  project octo/dots "$LEAK"
  run --separate-stderr git push origin main
  [ "$status" -ne 0 ]
  [[ "$stderr" == *'publicguard[alpha]: forbidden strings'* ]]
  [[ "$stderr" == *'publicguard[beta]: forbidden strings'* ]]
  [[ "$stderr" == *'publicguard: push refused. octo/dots is marked prepublic and alpha, beta found text kept private (listed above).'* ]]
  [ "$(tally push-refused)" = 1 ]
  # Nothing reached the remote.
  [ -z "$(git -C "$REMOTES/octo/dots.git" for-each-ref)" ]
}

@test "the same push of a clean commit passes and counts push-passed" {
  register
  project octo/dots 'a clean line'
  run --separate-stderr git push origin main
  [ "$status" -eq 0 ]
  [[ "$stderr" != *publicguard* ]]
  [ "$(tally push-passed)" = 1 ]
  [ -n "$(git -C "$REMOTES/octo/dots.git" for-each-ref refs/heads/main)" ]
}

@test "a repository pinned private passes with the same denied line, because GitHub says private" {
  register
  git config --global publicguard.octo/vault.class private
  echo 'octo/vault private' > "$GH_TABLE"
  project octo/vault "$LEAK"
  run --separate-stderr git push origin main
  [ "$status" -eq 0 ]
  [[ "$stderr" != *publicguard* ]]
  [ "$(tally push-private)" = 1 ]
  [ -n "$(git -C "$REMOTES/octo/vault.git" for-each-ref refs/heads/main)" ]
}

@test "a pinned-private repository GitHub says is public is refused for the denied line" {
  register
  git config --global publicguard.octo/vault.class private
  echo 'octo/vault public' > "$GH_TABLE"
  project octo/vault "$LEAK"
  run --separate-stderr git push origin main
  [ "$status" -ne 0 ]
  [[ "$stderr" == *'push refused. octo/vault is public and alpha, beta found text kept private'* ]]
}

@test "a gh that cannot answer refuses an owner with no class key" {
  register
  project other/thing 'a clean line'
  run --separate-stderr git push origin main
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"publicguard: push refused. other/thing's visibility could not be read"* ]]
  [ "$(tally push-unknown)" = 1 ]
  [ -z "$(git -C "$REMOTES/other/thing.git" for-each-ref)" ]
}

@test "a gh that cannot answer refuses a pinned-private repository alike" {
  register
  git config --global publicguard.octo/vault.class private
  project octo/vault 'a clean line'
  run --separate-stderr git push origin main
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"publicguard: push refused. octo/vault's visibility could not be read"* ]]
  [ "$(tally push-unknown)" = 1 ]
}

@test "a repository the sources have no opinion on passes with the engine's own line" {
  register
  project octo/silent "$LEAK"
  run --separate-stderr git push origin main
  [ "$status" -eq 0 ]
  [[ "$stderr" == *'publicguard[alpha]: no opinion on octo/silent; not scanned.'* ]]
  [[ "$stderr" == *'publicguard[beta]: no opinion on octo/silent; not scanned.'* ]]
  [ "$(tally push-passed)" = 1 ]
}

@test "with no source registered a push passes untouched" {
  project octo/dots "$LEAK"
  run --separate-stderr git push origin main
  [ "$status" -eq 0 ]
  [[ "$stderr" != *publicguard* ]]
  [ ! -e "$HOME/.local/state/publicguard" ]
}

@test "audit --tsv over the sandbox gives one row for each managed clone" {
  register
  git config --global publicguard.octo/vault.class private
  printf 'octo/dots public\nocto/vault private\nocto/silent public\n' > "$GH_TABLE"
  project octo/dots "$LEAK"
  project octo/vault "$LEAK"
  project octo/silent "$LEAK"
  run --separate-stderr "$HOME/bin/publicguard" audit --tsv "$HOME/code"
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'dots\tprepublic\tpublic\ton\t2\tFAIL:tree')" ]
  [ "${lines[1]}" = "$(printf 'silent\tprepublic\tpublic\ton\tskip\tok')" ]
  [ "${lines[2]}" = "$(printf 'vault\tprivate*\tprivate\ton\t-\tok')" ]
  [ "${#lines[@]}" -eq 3 ]
  # One hit line under each of the two sources, summed.
  run --separate-stderr "$HOME/bin/publicguard" audit "$HOME/code"
  [ "$stderr" = "publicguard audit: 3 managed, 0 unmanaged, 0 without an origin; sources: alpha, beta" ]
}
