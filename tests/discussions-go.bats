#!/usr/bin/env bats

# `discussions go` (bin/executable_discussions): the plan a Discussion holds
# (the comments of tests/fixtures/discussions/plan/) becomes a parent issue and
# one sub-issue a step, and the Discussion is closed last. No test reaches
# GitHub: a stand-in `gh` (written in setup) keeps every issue it is asked to
# create as a file, so a rerun can read them back, and logs each call in order.
# `plan-ready` is a stand-in too, except in the one test that runs the real
# `--steps`. The current directory is a checkout of `octo/demo` throughout, to
# show that `go` never looks at it. Every name is made up (`octo` owns the
# repositories; `octo/private` and `octo/other` are private, `octo/demo` is
# public).

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real: an asdf shim exits 126 under a fake HOME.
  PY="$(python3 -c 'import sys; print(sys.executable)')"
  mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$PY" "$BATS_TEST_TMPDIR/pybin/python3"
  export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  ROOT="$BATS_TEST_DIRNAME/.."
  D="$ROOT/bin/executable_discussions"
  T="$BATS_TEST_TMPDIR"
  TAB=$'\t'
  export HOME="$T/home"
  mkdir -p "$HOME" "$T/ghs"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1
  export GHSTUB="$T/ghs" GHFIX="$ROOT/tests/fixtures/discussions" DISCUSSIONS_PLANS="$T/plans"
  export DISCUSSIONS_GH="$T/gh" DISCUSSIONS_PACE=0
  export DISCUSSIONS_PUBLICGUARD="$ROOT/tests/helpers/publicguard-stub"
  export DISCUSSIONS_ISSUE_PRACTICE="$ROOT/bin/executable_issue-practice"
  export DISCUSSIONS_PLAN_READY="$T/plan-ready"
  export ISSUE_PRACTICE_HOME="$ROOT/dot_local/share/issue-practice"
  export PUBLICGUARD_STUB_LOG="$T/pg.log"
  unset CLAUDECODE PUBLICGUARD_STUB_EXIT GHSTUB_FAIL_CREATE_AT
  git config --global gh.octo.discussions true
  git config --global gh.octo.private-issues octo/private
  # the checkout the command is run in: a public repository of the same owner
  mkdir -p "$T/work"
  git -C "$T/work" init -q
  git -C "$T/work" remote add origin https://github.com/octo/demo.git
  cd "$T/work"
  printf 'octo/private private\nocto/demo public\nocto/other private\n' > "$GHSTUB/vis"
  # four steps: none; an outside need; two steps; a step and an outside event
  printf '1\tFirst step\t-\t-\n2\tSecond step\t-\tthe trim lands\n3\tThird step\t1,2\t-\n4\tFourth step\t3\tthe operator'"'"'s go\n' > "$T/steps.tsv"
  printf '#!/bin/sh\n[ "$2" = --steps ] || exit 2\ncat "%s/steps.tsv"\n' "$T" > "$T/plan-ready"
  chmod +x "$T/plan-ready"
  write_stub_gh
  mk 7 octo private
}

# The stand-in gh: `auth token`, `api repos/<slug> --jq .visibility`, `api graphql
# --input -` (the Discussion from disc-<owner>-<repo>-<n>.json, the repository
# from the fixtures, every mutation answers {}), and `issue create|edit|comment|
# view`, which keep each issue as issues/<n>.json (numbers from 201). Every call
# that writes goes on seq.log in order.
write_stub_gh() {
  cat > "$T/gh" <<EOF
#!$PY
EOF
  cat >> "$T/gh" <<'EOF'
import json, os, re, sys
S = os.environ["GHSTUB"]
a = sys.argv[1:]
def log(name, text):
    with open(os.path.join(S, name), "a") as f:
        f.write(text + "\n")
log("argv.log", " ".join(a))
if a[:2] == ["auth", "token"]:
    print("tok-" + a[3]); sys.exit(0)
if a[:1] == ["api"] and a[1].startswith("repos/"):
    for line in open(os.path.join(S, "vis")):
        slug, word = line.split()
        if slug == a[1][6:]:
            print(word); sys.exit(0)
    sys.exit(1)
if a[:3] == ["api", "graphql", "--input"]:
    req = json.load(sys.stdin)
    log("in.log", json.dumps(req))
    q, v = req["query"], req["variables"]
    if q.startswith("mutation"):
        log("seq.log", re.search(r"\{(\w+)\(input", q).group(1))
        print(json.dumps({"data": {"m": {"clientMutationId": None}}})); sys.exit(0)
    if "discussionCategories" in q:
        got = json.load(open(os.path.join(os.environ["GHFIX"], "categories.json")))
        got["data"]["repository"]["id"] = "R_%s_%s" % (v["o"], v["n"])
        got["data"]["repository"]["labels"]["nodes"] = [{"id": "L_" + x, "name": x, "color": "000000", "description": ""} for x in ("needs-human", "parked")]
        print(json.dumps(got)); sys.exit(0)
    if "discussion(number" in q:
        p = os.path.join(S, "disc-%s-%s-%d.json" % (v["o"], v["n"], v["d"]))
        print(open(p).read()); sys.exit(0)
    sys.exit(65)
if a[:1] == ["issue"]:
    cmd, issues = a[1], os.path.join(S, "issues")
    os.makedirs(issues, exist_ok=True)
    def flag(name, many=False):
        got = [a[i + 1] for i, x in enumerate(a) if x == name]
        return got if many else (got[0] if got else None)
    def path(n):
        return os.path.join(issues, "%s.json" % n)
    if cmd != "view":
        log("seq.log", "issue " + cmd)
    if cmd == "create":
        count = len(os.listdir(issues)) + 1
        if os.environ.get("GHSTUB_FAIL_CREATE_AT") == str(count):
            sys.stderr.write("SECRET words from gh\n"); sys.exit(1)
        n = 200 + count
        rec = {"number": n, "url": "https://example.invalid/%s/issues/%d" % (flag("-R"), n), "title": flag("--title"),
               "body": sys.stdin.read(), "labels": flag("--label", True), "parent": flag("--parent"),
               "type": flag("--type"), "blockedBy": []}
        json.dump(rec, open(path(n), "w"))
        print(rec["url"]); sys.exit(0)
    rec = json.load(open(path(a[2]))) if os.path.exists(path(a[2])) else None
    if cmd == "view":
        if rec is None:
            sys.exit(1)
        subs = [json.load(open(os.path.join(issues, f))) for f in sorted(os.listdir(issues))]
        out = {"url": rec["url"], "body": rec["body"], "labels": [{"name": x} for x in rec["labels"]],
               "blockedBy": [{"number": x} for x in rec["blockedBy"]],
               "subIssues": [{"number": s["number"], "url": s["url"], "title": s["title"]} for s in subs if s["parent"] == a[2]]}
        print(json.dumps(out)); sys.exit(0)
    if cmd == "edit":
        for m in flag("--add-blocked-by", True):
            rec["blockedBy"].append(int(m))
        rec["labels"] += flag("--add-label", True)
        json.dump(rec, open(path(a[2]), "w"))
        sys.exit(0)
    if cmd == "comment":
        log("comments.log", "%s\t%s" % (a[2], sys.stdin.read()))
        sys.exit(0)
if a[:1] in (["repo"], ["label"]):
    sys.exit(0)
sys.exit(64)
EOF
  chmod +x "$T/gh"
}

# mk <n> [<owner> <repo> [<json>]]: the Discussion the stand-in answers for (default octo/demo),
# holding the fixture plan as the comments octo wrote, unless the json gives "comments".
mk() {
  "$PY" - "$@" <<'EOF'
import json, os, sys
n, owner, repo, spec = int(sys.argv[1]), *(sys.argv[2:4] or ["octo", "demo"]), json.loads((sys.argv[4:] or ["{}"])[0])
fx = os.path.join(os.environ["GHFIX"], "plan")
plan = spec.pop("comments", None)
if plan is None:
    plan = [open(os.path.join(fx, f)).read() for f in ("summary.md", "part-1.md", "part-2.md", "part-3.md")]
comments = [{"id": "DC_%d" % i, "url": "https://example.invalid/c/%d" % i, "body": b, "createdAt": "2026-11-30T09:00:00Z",
             "editor": None, "author": {"login": "octo", "__typename": "User"}, "authorAssociation": "OWNER"}
            for i, b in enumerate(plan, 1)]
node = {"id": "D_%s_%s_%d" % (owner, repo, n), "number": n, "title": "An idea", "body": "", "updatedAt": "2026-11-20T09:00:00Z",
        "url": "https://example.invalid/%s/%s/discussions/%d" % (owner, repo, n), "closed": False, "stateReason": None,
        "author": {"login": "octo", "__typename": "User"}, "authorAssociation": "OWNER",
        "category": {"slug": "plans", "name": "Plans"}, "comments": {"totalCount": len(comments), "nodes": comments}}
node.update(spec)
node["labels"] = {"nodes": [{"name": x} for x in spec.get("labels", [])]}
data = {"viewer": {"login": "octo"}, "repository": {"discussion": node}}
json.dump({"data": data}, open(os.path.join(os.environ["GHSTUB"], "disc-%s-%s-%d.json" % (owner, repo, n)), "w"))
EOF
}

go() { run --separate-stderr sh "$D" go "$@"; }

# issue <n> <python expression over the kept issue `r`>
issue() { "$PY" -c 'import json,sys; r=json.load(open(sys.argv[1])); v=eval(sys.argv[2]); print(*v) if isinstance(v, tuple) else print(v)' "$GHSTUB/issues/$1.json" "$2"; }

# calls <pattern>: how many logged gh calls start with it.
calls() { cat "$GHSTUB/argv.log" 2>/dev/null | awk -v p="$1" '$0 ~ p {n++} END {print n + 0}'; }

absent() { ! "$@"; }

@test "the parent comes first, then a Task per step in order, each with the labels and arguments of C5; the issues go beside the Discussion, not to the checkout's repository" {
  go octo/private#d7
  [ "$status" -eq 0 ]
  [ "$output" = "parent${TAB}201${TAB}https://example.invalid/octo/private/issues/201
step${TAB}1${TAB}202${TAB}https://example.invalid/octo/private/issues/202
step${TAB}2${TAB}203${TAB}https://example.invalid/octo/private/issues/203
step${TAB}3${TAB}204${TAB}https://example.invalid/octo/private/issues/204
step${TAB}4${TAB}205${TAB}https://example.invalid/octo/private/issues/205
discussion${TAB}octo/private#d7${TAB}resolved" ]
  [ "$(issue 201 'r["title"], r["type"], r["labels"], r["parent"]')" = "a made-up thing Feature [] None" ]
  [ "$(issue 202 'r["title"], r["type"], r["labels"], r["parent"]')" = "First step Task ['agent-ready'] 201" ]
  [ "$(issue 205 'r["title"], r["parent"]')" = "Fourth step 201" ]
  [ "$(calls '^issue create')" -eq 5 ]
  # no body ever reaches an argument vector
  absent grep -q 'Every sub-issue\|omega' "$GHSTUB/argv.log"
  [ "$(calls '^issue create .*-R octo/private ')" -eq 5 ]
  absent grep -q -- '-R octo/demo' "$GHSTUB/argv.log"
}

@test "--type sets the parent's type" {
  go octo/private#d7 --type Task
  [ "$status" -eq 0 ]
  [ "$(issue 201 'r["type"]')" = "Task" ]
  [ "$(issue 202 'r["type"]')" = "Task" ]
}

@test "the bodies hold the hidden lines and point into the Discussion without copying the plan" {
  go octo/private#d7
  [ "$(issue 201 'r["body"]')" = "### What and why

https://example.invalid/octo/private/discussions/7

### Where

https://example.invalid/octo/private/discussions/7

### Done when

Every sub-issue is closed.

<!-- discussions:plan r1 -->" ]
  [ "$(issue 203 'r["body"]')" = "### What and why

Step 2 of the plan at https://example.invalid/octo/private/discussions/7: Second step.

### Where

https://example.invalid/octo/private/discussions/7, section \"Step 2\": its files, interfaces, checks and what going wrong looks like. Its summary comment says which part holds the step.

### Done when

That section's checks pass.

### Not in scope

Anything outside that section. A step that cannot land as written goes back to the planner.

<!-- discussions:plan-step 2 -->" ]
  for n in 201 202 203 204 205; do
    [ "$(issue $n '"omega" in r["body"]')" = "False" ]
  done
}

@test "a step's needs that are steps become blocked-by edges; the outside needs get a comment and the label blocked" {
  go octo/private#d7
  [ "$status" -eq 0 ]
  [ "$(issue 202 'r["blockedBy"]')" = "[]" ]
  [ "$(issue 203 'r["blockedBy"]')" = "[]" ]
  [ "$(issue 204 'sorted(r["blockedBy"])')" = "[202, 203]" ]
  [ "$(issue 205 'r["blockedBy"]')" = "[204]" ]
  [ "$(calls '^issue edit .*--add-blocked-by')" -eq 3 ]
  [ "$(issue 203 'r["labels"]')" = "['agent-ready', 'blocked']" ]
  [ "$(issue 205 'r["labels"]')" = "['agent-ready', 'blocked']" ]
  [ "$(issue 202 'r["labels"]')" = "['agent-ready']" ]
  [ "$(issue 204 'r["labels"]')" = "['agent-ready']" ]
  [ "$(cat "$GHSTUB/comments.log")" = "203${TAB}Blocked by: the trim lands
205${TAB}Blocked by: the operator's go" ]
}

@test "--dry-run writes nothing and prints the same lines with dashes" {
  go octo/private#d7 --dry-run
  [ "$status" -eq 0 ]
  [ "$output" = "parent${TAB}-${TAB}-
step${TAB}1${TAB}-${TAB}-
step${TAB}2${TAB}-${TAB}-
step${TAB}3${TAB}-${TAB}-
step${TAB}4${TAB}-${TAB}-
discussion${TAB}octo/private#d7${TAB}resolved" ]
  [ "$(calls '^issue ')" -eq 0 ]
  absent grep -q mutation "$GHSTUB/in.log"
}

@test "a Discussion with no plan is exit 1 and nothing is made" {
  mk 7 octo private '{"comments": []}'
  go octo/private#d7
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/private#d7 holds no plan; nothing made" ]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "--plan is gone: exit 2 and nothing is made" {
  go octo/private#d7 --plan thing.md
  [ "$status" -eq 2 ]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "a plan that does not verify is exit 1 and nothing is made" {
  mk 7 octo private "$("$PY" -c 'import json,sys; fx=sys.argv[1]; print(json.dumps({"comments": [open(fx+"/"+f).read() for f in ("summary.md", "part-1.md", "part-3.md")]}))' "$GHFIX/plan")"
  go octo/private#d7
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: the plan on octo/private#d7 does not verify (a part is missing); nothing made" ]
  [ "$(calls '^issue ')" -eq 0 ]
  absent grep -q mutation "$GHSTUB/in.log"
}

@test "a gh that cannot read the Discussion is exit 1 and nothing is made, even with a copy on disk" {
  go octo/private#d7 --dry-run
  [ "$status" -eq 0 ]
  [ "$(find "$T/plans" -name 'plan-*-d7-r1.md' | wc -l)" -eq 1 ]
  rm "$GHSTUB/disc-octo-private-7.json"
  go octo/private#d7
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: could not read octo/private#d7" ]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "the plan's copy is written, named for the Discussion's revision" {
  go octo/private#d7 --dry-run
  [ "$(find "$T/plans" -name 'plan-*-d7-r1.md' | wc -l)" -eq 1 ]
  cmp "$(find "$T/plans" -name 'plan-*-d7-r1.md')" "$GHFIX/plan/plan.md"
}

@test "the Discussion is closed only after every step, edge and comment exists" {
  go octo/private#d7
  [ "$status" -eq 0 ]
  awk '/^issue/ {last = NR} /^closeDiscussion/ {shut = NR} END {exit !(shut > last)}' "$GHSTUB/seq.log"
  [ "$(tail -n 1 "$GHSTUB/seq.log")" = "closeDiscussion" ]
  grep -qF '"body": "Went to https://example.invalid/octo/private/issues/201"' "$GHSTUB/in.log"
}

@test "a gh that fails on the third create leaves two sub-issues; the rerun with --parent makes exactly the missing ones" {
  GHSTUB_FAIL_CREATE_AT=4 go octo/private#d7
  [ "$status" -eq 1 ]
  [ "$output" = "parent${TAB}201${TAB}https://example.invalid/octo/private/issues/201
step${TAB}1${TAB}202${TAB}https://example.invalid/octo/private/issues/202
step${TAB}2${TAB}203${TAB}https://example.invalid/octo/private/issues/203" ]
  [ "$stderr" = "discussions: could not create an issue in octo/private; run it again with --parent 201" ]
  [ "$(ls "$GHSTUB/issues" | wc -l)" -eq 3 ]
  absent grep -q closeDiscussion "$GHSTUB/seq.log"
  go octo/private#d7 --parent 201
  [ "$status" -eq 0 ]
  [ "$(ls "$GHSTUB/issues" | wc -l)" -eq 5 ]
  [ "$(issue 204 'r["title"], r["parent"]')" = "Third step 201" ]
  [ "$(echo "$output" | wc -l)" -eq 6 ]
  [ "$(calls '^issue edit .*--add-blocked-by')" -eq 3 ]
  grep -q closeDiscussion "$GHSTUB/seq.log"
  # a third run, the Discussion already closed, changes nothing
  mk 7 octo private '{"closed": true, "stateReason": "RESOLVED"}'
  before="$(wc -l < "$GHSTUB/seq.log")"
  go octo/private#d7 --parent 201
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$GHSTUB/seq.log")" -eq "$before" ]
}

@test "publicguard is asked about the parent, every step and each comment" {
  go octo/private#d7
  [ "$status" -eq 0 ]
  [ "$(grep -c 'call: check --repo octo/private --kind issue' "$PUBLICGUARD_STUB_LOG")" -eq 5 ]
  # the two outside needs, and the Went to comment of the close
  [ "$(grep -c 'call: check --repo octo/private --kind comment' "$PUBLICGUARD_STUB_LOG")" -eq 3 ]
  grep -q '^Blocked by: the trim lands$' "$PUBLICGUARD_STUB_LOG"
}

@test "a refusal by publicguard is exit 5, its lines relayed, and nothing is made" {
  PUBLICGUARD_STUB_EXIT=66 go octo/private#d7
  [ "$status" -eq 5 ]
  [[ "$stderr" == *"publicguard: not posted."* ]]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "with no executable publicguard a public repository is exit 5 and a private one goes ahead" {
  export DISCUSSIONS_PUBLICGUARD="$T/none"
  mk 9 octo demo
  go octo/demo#d9
  [ "$status" -eq 5 ]
  [ "$stderr" = "discussions: publicguard is not deployed; nothing is posted to a public repository without it" ]
  [ "$(calls '^issue ')" -eq 0 ]
  go octo/private#d7
  [ "$status" -eq 0 ]
}

@test "the two closing lines go on every body only with CLAUDECODE and the owner's issue-stamp key" {
  git config --global gh.octo.issue-stamp true
  go octo/private#d7
  [ "$(issue 201 '"filed-by-session" in r["body"]')" = "False" ]
  rm -rf "$GHSTUB/issues"
  CLAUDECODE=1 go octo/private#d7
  [ "$(issue 201 'r["body"].endswith("_Filed by a Claude session._\n<!-- workboard:filed-by-session v1 -->")')" = "True" ]
  [ "$(issue 203 'r["body"].endswith("<!-- workboard:filed-by-session v1 -->")')" = "True" ]
}

@test "an owner that has not opted in is exit 6 and calls nothing" {
  : > "$GIT_CONFIG_GLOBAL"
  go octo/private#d7
  [ "$status" -eq 6 ]
  [ "$stderr" = "discussions: octo has not opted in (gh.octo/private.discussions when that key is set, else gh.octo.discussions); use that repository's own way" ]
  [ ! -e "$GHSTUB/argv.log" ]
}

# --- C5's table: where the Discussion (D) and the issues' repository (W) are public or not

@test "D not public, W public: exit 1 with the fixed sentence and no create at all" {
  go octo/private#d7 -R octo/demo
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/private#d7 is not public and octo/demo is; for now a plan's issues are filed where its Discussion is" ]
  [ "$(calls '^issue ')" -eq 0 ]
  absent grep -q mutation "$GHSTUB/in.log"
}

@test "D public, W private: exit 1 with the fixed sentence and no create at all" {
  mk 9 octo demo
  go octo/demo#d9 -R octo/other
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/demo#d9 is public and this plan's repository is not; a public Discussion never names private work. Nothing was made. Run it again with --leave-discussion to make the issues and leave octo/demo#d9 as it is." ]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "D public, W private, --leave-discussion: the issues are made, the parent names the Discussion, the Discussion is not touched" {
  mk 9 octo demo
  go octo/demo#d9 -R octo/other --leave-discussion
  [ "$status" -eq 0 ]
  [ "$(calls '^issue create')" -eq 5 ]
  [ "$(issue 201 '"https://example.invalid/octo/demo/discussions/9" in r["body"]')" = "True" ]
  absent grep -q 'Discussion\|^close\|^add' "$GHSTUB/seq.log"
  [ "$(echo "$output" | tail -n 1)" = "discussion${TAB}octo/demo#d9${TAB}left" ]
}

@test "an unknown visibility is exit 1 and nothing is made" {
  printf 'octo/demo public\n' > "$GHSTUB/vis"
  go octo/private#d7 -R octo/demo
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: could not read the visibility of octo/private; nothing made" ]
  [ "$(calls '^issue ')" -eq 0 ]
}

@test "-R octo/other (private) files there, and the parent names the Discussion" {
  go octo/private#d7 -R octo/other
  [ "$status" -eq 0 ]
  [ "$(issue 201 'r["url"]')" = "https://example.invalid/octo/other/issues/201" ]
  [ "$(issue 201 '"https://example.invalid/octo/private/discussions/7" in r["body"]')" = "True" ]
  [ "$(echo "$output" | tail -n 1)" = "discussion${TAB}octo/private#d7${TAB}resolved" ]
}

@test "the parent carries the Concerns line when the issues' repository is the home, and only then" {
  mk 7 octo private '{"body": "Concerns: octo/demo\n\n## Goal\n\nWords."}'
  go octo/private#d7
  [ "$status" -eq 0 ]
  [ "$(issue 201 '"### Where\n\nConcerns: octo/demo\nhttps://example.invalid/octo/private/discussions/7\n" in r["body"]')" = "True" ]
  rm -rf "$GHSTUB/issues"
  go octo/private#d7 -R octo/other
  [ "$(issue 201 '"Concerns" in r["body"]')" = "False" ]
}

@test "with the real plan-ready --steps" {
  grep -q -- '--steps' "$ROOT/bin/executable_plan-ready" || skip "plan-ready has no --steps yet"
  export DISCUSSIONS_PLAN_READY="$ROOT/bin/executable_plan-ready"
  go octo/private#d7
  [ "$status" -eq 0 ]
  [ "$(issue 202 'r["title"]')" = "the first thing" ]
  [ "$(issue 203 'r["title"], r["blockedBy"]')" = "the second thing [202]" ]
  [ "$(issue 204 'r["title"], r["blockedBy"]')" = "the third thing [203]" ]
}

@test "no real account, organisation, repository or home path in this test" {
  absent grep -nE '/Use''rs/|/ho''me/[a-z]' "$BATS_TEST_FILENAME"
}
