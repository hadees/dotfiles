#!/usr/bin/env bats

# dot_local/libexec/publicguard/executable_git-scan: the engine behind the
# push door and the audit. It checks what is being pushed (the tree at each
# pushed sha, the ref names, and the messages and added lines of the commits
# the remote lacks), never the checkout it runs in. That distinction is the
# whole test: a leak on a worktree's branch, with the main checkout clean,
# must not reach the remote.
#
# Every term comes from tests/fixtures/publicguard-git/deny.bash and is
# invented. octo/crawler is the repository with the date family and a lockfile
# exclude; octo/dots has the home-path and personal families and checks
# identities; octo/silent has no opinion.

bats_require_minimum_version 1.5.0

ENGINE="$BATS_TEST_DIRNAME/../dot_local/libexec/publicguard/executable_git-scan"
FIXTURE="$BATS_TEST_DIRNAME/fixtures/publicguard-git/deny.bash"
ZERO=0000000000000000000000000000000000000000
BAD='2031-04-05'

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL PUBLICGUARD_LABEL PUBLICGUARD_SCAN_COUNT
  git config --file "$GIT_CONFIG_GLOBAL" user.name Fixture
  git config --file "$GIT_CONFIG_GLOBAL" user.email fixture@example.org
  git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
  export PUBLICGUARD_REPO=octo/crawler

  # A remote, a clone with a clean main pushed, and a worktree the way
  # Claude Code makes them (<repo>/.claude/worktrees/<name>).
  BARE="$BATS_TEST_TMPDIR/bare.git"; git init -q --bare "$BARE"
  REPO="$BATS_TEST_TMPDIR/repo"
  git clone -q "$BARE" "$REPO" 2>/dev/null
  echo clean > "$REPO/README"; git -C "$REPO" add README; git -C "$REPO" commit -qm init
  git -C "$REPO" push -q origin main 2>/dev/null
  WT="$REPO/.claude/worktrees/task"
  git -C "$REPO" worktree add -q "$WT" -b feat/task

  # A copy of the fixture the canary tests may break.
  DENY="$BATS_TEST_TMPDIR/deny.bash"; cp "$FIXTURE" "$DENY"

  # The engine wired as a pre-push hook, the way git will call it.
  HOOKS="$BATS_TEST_TMPDIR/hooks"; mkdir -p "$HOOKS"
  printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$ENGINE" "$DENY" > "$HOOKS/pre-push"; chmod +x "$HOOKS/pre-push"
  git -C "$REPO" config core.hooksPath "$HOOKS"
}

teardown() { git -C "$REPO" worktree remove --force "$WT" 2>/dev/null || true; }

commit_in() { # commit_in <dir> <file> <content> [message]
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "$3" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -qm "${4:-change $2}"
}

push_refs() { # push_refs <local sha> [<remote sha>]: the engine as a hook, one ref line
  run "$ENGINE" "$DENY" origin <<< "refs/heads/feat/task $1 refs/heads/feat/task ${2:-$ZERO}"
}

@test "a worktree push is refused when its branch carries a forbidden string the main checkout does not" {
  commit_in "$WT" docs/service.md "measured on $BAD"
  grep -q clean "$REPO/README"; [ ! -e "$REPO/docs" ]       # main checkout: nothing to find
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"publicguard[scan]: forbidden strings in the tree at refs/heads/feat/task"* ]]
  [[ "$output" == *"docs/service.md:1:"* ]]
  run git -C "$REPO" ls-remote --heads origin feat/task
  [ -z "$output" ]                                          # nothing reached the remote
}

@test "a clean worktree push passes" {
  commit_in "$WT" notes.md 'nothing to see'
  run git -C "$WT" push -q origin feat/task
  [ "$status" -eq 0 ]
  run git -C "$REPO" ls-remote --heads origin feat/task
  [[ "$output" == *"refs/heads/feat/task" ]]
}

@test "the main checkout being dirty does not condemn a clean push from a worktree" {
  mkdir -p "$REPO/docs"; echo "draft $BAD" > "$REPO/docs/scratch.md"   # untracked, unpushed
  commit_in "$WT" notes.md 'nothing to see'
  run git -C "$WT" push -q origin feat/task
  [ "$status" -eq 0 ]
}

@test "the deny source's excludes apply: a lockfile is not scanned in octo/crawler" {
  commit_in "$WT" uv.lock "upload-time = \"${BAD}T00:00:00Z\""
  run git -C "$WT" push -q origin feat/task
  [ "$status" -eq 0 ]
}

@test "deleting a remote ref (all-zero local sha) has nothing to check and passes" {
  commit_in "$WT" notes.md 'nothing to see'
  git -C "$WT" push -q origin feat/task
  run git -C "$WT" push -q origin :feat/task
  [ "$status" -eq 0 ]
  # And directly, with a sha whose tree would be refused if it were checked.
  commit_in "$WT" bad.md "x $BAD"
  sha=$(git -C "$WT" rev-parse HEAD)
  cd "$WT"
  run "$ENGINE" "$DENY" origin <<< "refs/heads/feat/task $ZERO refs/heads/feat/task $sha"
  [ "$status" -eq 0 ]
  run "$ENGINE" "$DENY" origin <<< "refs/heads/feat/task $sha refs/heads/feat/task $ZERO"
  [ "$status" -eq 1 ]
}

@test "ref names are checked, local and remote" {
  commit_in "$WT" notes.md 'nothing to see'
  sha=$(git -C "$WT" rev-parse HEAD)
  cd "$WT"
  run "$ENGINE" "$DENY" origin <<< "refs/heads/feat/task $sha refs/heads/fixed-$BAD $ZERO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ref name (refs/heads/fixed-$BAD)"* ]]
  git -C "$WT" branch -m feat/task "feat/$BAD"
  run git -C "$WT" push -q origin "feat/$BAD"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ref name (refs/heads/feat/$BAD)"* ]]
}

@test "a commit message, or a line added then scrubbed, is refused even when the tip tree is clean" {
  commit_in "$WT" notes.md 'nothing to see' "note taken $BAD"
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"commit messages (refs/heads/feat/task)"* ]]
  git -C "$WT" commit -q --amend -m 'note taken'
  commit_in "$WT" temp.md "x $BAD"
  git -C "$WT" rm -q temp.md; git -C "$WT" commit -qm 'scrub'
  run git -C "$WT" grep -c 2031 HEAD; [ "$status" -ne 0 ]  # tip is clean
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"lines added by commits (refs/heads/feat/task)"* ]]
  [[ "$output" == *":temp.md: x $BAD"* ]]
}

@test "only the commits the remote lacks are checked, so history already published is not re-litigated" {
  # main gains a commit whose message would be refused, pushed with the
  # scan off; a clean feature branch built on top of it must still push.
  # (Only history is forgiven this way: the tree at the pushed sha is
  # checked whole, so a leak already in main's files blocks every push.)
  git -C "$REPO" config --unset core.hooksPath
  git -C "$REPO" commit -q --allow-empty -m "published $BAD"
  git -C "$REPO" push -q origin main
  git -C "$REPO" config core.hooksPath "$HOOKS"
  git -C "$WT" rebase -q main
  commit_in "$WT" notes.md 'nothing to see'
  run git -C "$WT" push -q origin feat/task
  [ "$status" -eq 0 ]
}

@test "an absolute home path is refused in octo/dots, passes in octo/crawler, and the tilde spelling passes" {
  # The value is private because it is the machine's, not because it is on a
  # list: it spells an account name and pins the file to one person's disk.
  # ~ is the published spelling, so the remedy is a rewrite, never an exception.
  cd "$WT"
  u="/Us""ers/someone"
  commit_in "$WT" prefs.md "$u/Library/Application Support/x"
  sha=$(git -C "$WT" rev-parse HEAD)
  PUBLICGUARD_REPO=octo/dots push_refs "$sha"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the tree at refs/heads/feat/task"* ]]
  PUBLICGUARD_REPO=octo/crawler push_refs "$sha"
  [ "$status" -eq 0 ]

  printf '%s\n' '~/Library/Application Support/x' > "$WT/prefs.md"
  git -C "$WT" add prefs.md
  git -C "$WT" commit -q --amend -m 'prefs'
  sha=$(git -C "$WT" rev-parse HEAD)
  PUBLICGUARD_REPO=octo/dots push_refs "$sha"
  [ "$status" -eq 0 ]
}

@test "--worktree skips a path with a clean filter, because the filter decides what is added" {
  # git grep reads working-tree files raw, so a file its owning application
  # rewrites on every save is a permanent false positive. The committed blob
  # is what gets published, and --all still checks that.
  export PUBLICGUARD_REPO=octo/dots
  cd "$WT"
  printf 'jane.roe@example.test\n' > "$WT/owned.conf"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]                                  # unfiltered: flagged
  printf 'owned.conf filter=owner\n' > "$WT/.gitattributes"
  git -C "$WT" add .gitattributes
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 0 ]                                  # filtered: left to the filter
  # and the exclusion is scoped to this mode, not to the repo
  printf 'unowned.conf\n' > "$WT/unowned.conf"
  printf 'jane.roe@example.test\n' >> "$WT/unowned.conf"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]
}

@test "the composed pattern is proven on every family's canary before a result is trusted" {
  commit_in "$WT" notes.md 'nothing to see'
  sha=$(git -C "$WT" rev-parse HEAD)
  cd "$WT"
  push_refs "$sha"
  [ "$status" -eq 0 ]
  sed -i.bak "s/^DATE_CANARY=.*/DATE_CANARY='on nothing'/" "$DENY"
  push_refs "$sha"
  [ "$status" -eq 2 ]
  [[ "$output" == *"publicguard[scan]: self-test failed: the DATE canary does not fire"* ]]
  sed -i.bak "s/^DATE_DENY=.*/DATE_DENY=''/" "$DENY"
  push_refs "$sha"
  [ "$status" -eq 2 ]
  [[ "$output" == *"family DATE has no pattern"* ]]
}

@test "word-bounded terms fire on the word and not inside another" {
  cd "$WT"
  commit_in "$WT" a.md 'unquxed'                  # contains the word unbounded: fine
  sha=$(git -C "$WT" rev-parse HEAD)
  push_refs "$sha"
  [ "$status" -eq 0 ]
  commit_in "$WT" b.md 'the qux team'
  sha=$(git -C "$WT" rev-parse HEAD)
  push_refs "$sha"
  [ "$status" -eq 1 ]
  [[ "$output" == *"b.md:1:the qux team"* ]]
}

@test "stdin of /dev/null fails closed; an empty ref list passes" {
  cd "$WT"
  run "$ENGINE" "$DENY" origin </dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"stdin is /dev/null"* ]]
  run "$ENGINE" "$DENY" origin < <(true)
  [ "$status" -eq 0 ]
}

@test "IDENTITIES=1 refuses a denied committer email on a pushed commit, and IDENTITIES=0 does not" {
  cd "$WT"
  commit_in "$WT" notes.md 'nothing to see'
  sha=$(git -C "$WT" rev-parse HEAD)
  PUBLICGUARD_REPO=octo/dots push_refs "$sha"
  [ "$status" -eq 0 ]
  GIT_COMMITTER_EMAIL=ghost@fixture.invalid git -C "$WT" commit -q --allow-empty -m 'as someone else'
  sha=$(git -C "$WT" rev-parse HEAD)
  PUBLICGUARD_REPO=octo/dots push_refs "$sha"
  [ "$status" -eq 1 ]
  [[ "$output" == *"commit author/committer emails"* ]]
  PUBLICGUARD_REPO=octo/crawler push_refs "$sha"
  [ "$status" -eq 0 ]
}

@test "--all audits every branch and tag — tree, name, history — and not the stash or remote-tracking refs" {
  cd "$REPO"
  run "$ENGINE" "$DENY" --all
  [ "$status" -eq 0 ]
  commit_in "$WT" temp.md "x $BAD"
  git -C "$WT" rm -q temp.md; git -C "$WT" commit -qm scrub
  run "$ENGINE" "$DENY" --all
  [ "$status" -eq 1 ]
  [[ "$output" == *"lines added by commits (all history)"* ]]
  git -C "$WT" branch "feat/$BAD"
  run "$ENGINE" "$DENY" --all
  [[ "$output" == *"ref name (refs/heads/feat/$BAD)"* ]]
  # A clean repo whose stash holds the term: the stash is never pushed.
  git -C "$WT" branch -D "feat/$BAD"
  git -C "$WT" reset -q --hard main
  echo "x $BAD" > "$WT/scratch.md"; git -C "$WT" stash push -q -u -m "noted $BAD"
  run "$ENGINE" "$DENY" --all
  [ "$status" -eq 0 ]
}

@test "the remote is asked what it holds; a stale remote-tracking ref cannot vouch for a scrubbed leak" {
  # Push feat with the leak (scan off), scrub it, then delete the branch
  # on the server without pruning: origin/feat still points at the leak
  # commit locally, and a range built from remote-tracking refs would
  # exclude it. The engine asks the server instead.
  git -C "$REPO" config --unset core.hooksPath
  commit_in "$WT" temp.md "x $BAD"
  git -C "$WT" push -q origin feat/task
  git -C "$REPO" config core.hooksPath "$HOOKS"
  git -C "$WT" rm -q temp.md; git -C "$WT" commit -qm scrub
  git --git-dir="$BARE" branch -D feat/task >/dev/null
  git -C "$WT" rev-parse --verify -q origin/feat/task >/dev/null   # stale, still there
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"lines added by commits (refs/heads/feat/task)"* ]]
}

@test "a side branch that added and scrubbed a line before merging is still seen through the merge" {
  commit_in "$WT" temp.md "x $BAD"
  git -C "$WT" rm -q temp.md; git -C "$WT" commit -qm scrub
  commit_in "$REPO" other.md 'main moved on'
  git -C "$REPO" merge -q --no-ff -m 'merge task' feat/task
  git -C "$REPO" worktree remove --force "$WT"; git -C "$REPO" branch -qD feat/task
  run git -C "$REPO" push -q origin main
  [ "$status" -ne 0 ]
  [[ "$output" == *":temp.md: x $BAD"* ]]
}

@test "an evil merge is refused; an ordinary merge of published work is not re-litigated" {
  git -C "$REPO" config --unset core.hooksPath
  git -C "$REPO" commit -q --allow-empty -m "published $BAD"   # history the server already has
  git -C "$REPO" push -q origin main
  git -C "$REPO" config core.hooksPath "$HOOKS"
  commit_in "$WT" notes.md 'nothing to see'
  git -C "$WT" merge -q main                                          # brings the published commit under feat
  run git -C "$WT" push -q origin feat/task
  [ "$status" -eq 0 ]
  commit_in "$REPO" side.md 'side work'
  git -C "$WT" merge -q --no-commit --no-ff main
  echo "x $BAD" > "$WT/evil.md"; git -C "$WT" add evil.md; git -C "$WT" commit -qm 'merge main'
  git -C "$WT" rm -q evil.md; git -C "$WT" commit -qm scrub
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *":evil.md: x $BAD"* ]]
}

@test "record headers cannot be spoofed: a message line starting with 'commit ', an added line starting with '++ '" {
  git -C "$WT" commit -q --allow-empty -m fix -m "commit abc1234 measured on $BAD"
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"commit messages (refs/heads/feat/task)"* ]]
  git -C "$WT" reset -q --hard main
  commit_in "$WT" pp.md "++ x $BAD"
  git -C "$WT" rm -q pp.md; git -C "$WT" commit -qm scrub
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *":pp.md: ++ x $BAD"* ]]
}

@test "a denied term in a path is reported as a path, never as the line beside it" {
  commit_in "$WT" "logs-$BAD/readme.md" 'innocent line'
  run git -C "$WT" push -q origin feat/task
  [ "$status" -ne 0 ]
  [[ "$output" == *"paths at refs/heads/feat/task"* ]]
  [[ "$output" == *"paths touched by commits"* ]]
  [[ "$output" != *"lines added by commits"* ]]
  [[ "$output" != *"the tree at"* ]]
}

@test "a git error inside a check is a scan failure, not a clean result" {
  cd "$WT"
  push_refs deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
  [ "$status" -eq 2 ]
  [[ "$output" == *"is not a commit here"* ]]
}

@test "--worktree sweeps the checkout, untracked files and paths included, with the same engine" {
  cd "$WT"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 0 ]
  echo "x $BAD" > "$WT/draft.md"                                        # untracked
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]
  [[ "$output" == *"draft.md:1:x $BAD"* ]]
  rm "$WT/draft.md"; mkdir -p "$WT/out-$BAD"; echo ok > "$WT/out-$BAD/x"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]
  [[ "$output" == *"tracked or new paths"* ]]
  rm -r "$WT/out-$BAD"
  echo 'the qux team' > "$WT/w.md"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]                                                    # \b honoured on an untracked file
}

# What the engine does on its own account, beyond the carried-over behaviour.

@test "NO_OPINION=1 exits 0, says so, writes skip and scans nothing" {
  export PUBLICGUARD_REPO=octo/silent PUBLICGUARD_LABEL=mine PUBLICGUARD_SCAN_COUNT="$BATS_TEST_TMPDIR/count"
  cd "$WT"
  echo "x $BAD" > "$WT/draft.md"                             # would be a hit under any other repository
  run --separate-stderr "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$stderr" = "publicguard[mine]: no opinion on octo/silent; not scanned." ]
  [ "$(cat "$BATS_TEST_TMPDIR/count")" = skip ]
}

@test "an empty FAMILIES is exit 2, and so is a malformed source" {
  cd "$WT"
  printf 'FAMILIES=\n' > "$BATS_TEST_TMPDIR/empty.bash"
  run "$ENGINE" "$BATS_TEST_TMPDIR/empty.bash" --worktree
  [ "$status" -eq 2 ]
  [[ "$output" == *"names no families"* ]]
  printf 'FAMILIES="\n' > "$BATS_TEST_TMPDIR/broken.bash"
  run "$ENGINE" "$BATS_TEST_TMPDIR/broken.bash" --worktree
  [ "$status" -eq 2 ]
  run "$ENGINE" "$BATS_TEST_TMPDIR/missing.bash" --worktree
  [ "$status" -eq 2 ]
}

@test "an ACCEPTED_COMMITS word that is not 7 hex characters is exit 2" {
  cd "$WT"
  for w in abc123 abc12345 zzzzzzz; do
    { cat "$FIXTURE"; echo "ACCEPTED_COMMITS='$w'"; } > "$BATS_TEST_TMPDIR/acc.bash"
    run "$ENGINE" "$BATS_TEST_TMPDIR/acc.bash" --worktree
    [ "$status" -eq 2 ]
    [[ "$output" == *"ACCEPTED_COMMITS"* ]]
  done
}

@test "an accepted commit's added lines pass, and its message does not" {
  commit_in "$WT" old.md "x $BAD" 'plain message'
  short=$(git -C "$WT" rev-parse --short=7 HEAD)
  cd "$WT"
  { cat "$FIXTURE"; echo "ACCEPTED_COMMITS='$short'"; } > "$BATS_TEST_TMPDIR/acc.bash"
  git -C "$WT" rm -q old.md; git -C "$WT" commit -qm scrub   # the tip tree is clean
  sha=$(git -C "$WT" rev-parse HEAD)
  run "$ENGINE" "$DENY" origin <<< "refs/heads/feat/task $sha refs/heads/feat/task $ZERO"
  [ "$status" -eq 1 ]                                         # not accepted: refused
  run "$ENGINE" "$BATS_TEST_TMPDIR/acc.bash" origin <<< "refs/heads/feat/task $sha refs/heads/feat/task $ZERO"
  [ "$status" -eq 0 ]                                         # accepted: its added line passes
  git -C "$WT" reset -q --hard "$short"
  git -C "$WT" commit -q --amend -m "message $BAD"
  git -C "$WT" rm -q old.md; git -C "$WT" commit -qm scrub
  short=$(git -C "$WT" rev-parse --short=7 "HEAD~1")
  { cat "$FIXTURE"; echo "ACCEPTED_COMMITS='$short'"; } > "$BATS_TEST_TMPDIR/acc.bash"
  sha=$(git -C "$WT" rev-parse HEAD)
  run "$ENGINE" "$BATS_TEST_TMPDIR/acc.bash" origin <<< "refs/heads/feat/task $sha refs/heads/feat/task $ZERO"
  [ "$status" -eq 1 ]                                         # accepted, but its message is not
  [[ "$output" == *"commit messages"* ]]
}

@test "the placeholder date passes while another date is refused" {
  cd "$WT"
  commit_in "$WT" a.md 'on 2000-01-01 it began'
  sha=$(git -C "$WT" rev-parse HEAD)
  push_refs "$sha"
  [ "$status" -eq 0 ]
  commit_in "$WT" b.md "on $BAD it ended"
  sha=$(git -C "$WT" rev-parse HEAD)
  push_refs "$sha"
  [ "$status" -eq 1 ]
}

@test "messages carry the label, the last line counts the hits, and PUBLICGUARD_SCAN_COUNT holds the number" {
  export PUBLICGUARD_LABEL=mine PUBLICGUARD_SCAN_COUNT="$BATS_TEST_TMPDIR/count"
  cd "$WT"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/count")" = 0 ]
  printf 'x %s\ny %s\n' "$BAD" "$BAD" > "$WT/draft.md"
  run "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]
  [[ "$output" == *"publicguard[mine]: forbidden strings in the working tree"* ]]
  lines=("${lines[@]}")
  [ "${lines[$((${#lines[@]} - 1))]}" = "publicguard[mine]: refusing: 2 hit lines." ]
  [ "$(cat "$BATS_TEST_TMPDIR/count")" = 2 ]
}

@test "nothing goes to standard output and no pattern is printed" {
  cd "$WT"
  echo "x $BAD" > "$WT/draft.md"
  run --separate-stderr "$ENGINE" "$DENY" --worktree
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" != *'[0-9]{4}'* ]]
}
