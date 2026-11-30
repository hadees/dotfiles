#!/usr/bin/env bats

# `discussions post --plan` (bin/executable_discussions): the whole plan goes onto
# its Discussion as a summary comment and part comments the command writes. No
# test reaches GitHub: a stand-in `gh` (written in setup) keeps each Discussion
# as a file, appends and rewrites its comments as the mutations ask, pages the
# comments GHSTUB_PAGE at a time, and logs every request body. The fixtures in
# tests/fixtures/discussions/plan/ are what posting plan.md with a part limit of
# 400 characters must leave there, written from the contract and not from the
# program's output. Every name is made up (`octo` owns the repositories;
# `octo/private` and `octo/other` are private, `octo/demo` is public).

bats_require_minimum_version 1.5.0

setup() {
  # Pin python3 while HOME is still real: an asdf shim exits 126 under a fake HOME.
  PY="$(python3 -c 'import sys; print(sys.executable)')"
  mkdir -p "$BATS_TEST_TMPDIR/pybin" && ln -s "$PY" "$BATS_TEST_TMPDIR/pybin/python3"
  export PATH="$BATS_TEST_TMPDIR/pybin:$PATH"
  ROOT="$BATS_TEST_DIRNAME/.."
  D="$ROOT/bin/executable_discussions"
  T="$BATS_TEST_TMPDIR"
  FX="$ROOT/tests/fixtures/discussions/plan"
  TAB=$'\t'
  export HOME="$T/home"
  mkdir -p "$HOME" "$T/ghs"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1
  export GHSTUB="$T/ghs" GHFIX="$ROOT/tests/fixtures/discussions" DISCUSSIONS_PLANS="$T/plans"
  export DISCUSSIONS_GH="$T/gh" DISCUSSIONS_PACE=0 DISCUSSIONS_PART_MAX=400
  export DISCUSSIONS_PUBLICGUARD="$ROOT/tests/helpers/publicguard-stub"
  export DISCUSSIONS_ISSUE_PRACTICE="$ROOT/bin/executable_issue-practice"
  export ISSUE_PRACTICE_HOME="$ROOT/dot_local/share/issue-practice"
  export PUBLICGUARD_STUB_LOG="$T/pg.log"
  unset CLAUDECODE PUBLICGUARD_STUB_EXIT GHSTUB_FAIL_NTH GHSTUB_PAGE
  git config --global gh.octo.discussions true
  git config --global gh.octo.private-issues octo/private
  mkdir "$T/work"
  git -C "$T/work" init -q
  git -C "$T/work" remote add origin https://github.com/octo/demo.git
  cd "$T/work"
  printf 'octo/private private\nocto/demo public\nocto/other private\n' > "$GHSTUB/vis"
  write_stub_gh
  cat > "$T/mk" <<'EOF'
import json, os, sys
owner, repo, number = sys.argv[1:4]
spec = json.loads(sys.argv[4]) if len(sys.argv) > 4 else {}
n = {"id": "D_%s_%s_%s" % (owner, repo, number), "number": int(number), "title": "T%s" % number,
     "url": "https://example.invalid/%s/%s/%s" % (owner, repo, number), "body": "",
     "updatedAt": "2026-11-20T09:00:00Z", "closed": False, "stateReason": None,
     "author": {"login": "octo", "__typename": "User"}, "authorAssociation": "OWNER",
     "category": {"slug": "ideas", "name": "Ideas"}}
n.update(spec)
n["labels"] = {"nodes": [{"name": x} for x in n.get("labels", [])]}
cs = [{"id": "DC_%d" % i, "url": "https://example.invalid/old/%d" % i, "body": c["body"],
       "createdAt": "2026-11-21T09:00:00Z", "editor": {"login": c["editor"]} if c.get("editor") else None,
       "author": {"login": c.get("by", "octo"), "__typename": "User"},
       "authorAssociation": "OWNER" if c.get("by", "octo") == "octo" else "NONE"}
      for i, c in enumerate(n.get("comments", []))]
n["comments"] = {"totalCount": len(cs), "nodes": cs}
doc = {"data": {"viewer": {"login": "octo"}, "repository": {"discussion": n}}}
json.dump(doc, open(os.path.join(os.environ["GHSTUB"], "disc-%s-%s-%s.json" % (owner, repo, number)), "w"))
EOF
  # the module under test, for the reader's unit cases: the program minus its sh wrapper and its last line
  sed -e '1,/^exec python3/d' -e '/^PY$/,$d' -e '/^main(sys.argv/d' "$D" > "$T/disc.py"
}

# The stand-in gh: `auth token`, `api repos/<slug> --jq .visibility`, and `api
# graphql --input -`, where a Discussion is the file disc-<owner>-<repo>-<n>.json
# and repo-<owner>-<repo>.json, when there is one, is the repository's answer.
# Comments added get ids DCX_<k> and urls https://example.invalid/c/<k>; an update
# sets the body and an editor (the author). GHSTUB_FAIL_NTH fails the nth comment
# mutation since nmut was last removed.
write_stub_gh() {
  cat > "$T/gh" <<EOF
#!$PY
EOF
  cat >> "$T/gh" <<'EOF'
import glob, json, os, sys
S = os.environ["GHSTUB"]
a = sys.argv[1:]
def path(name): return os.path.join(S, name)
def log(name, text):
    with open(path(name), "a") as f:
        f.write(text + "\n")
def bump(name):
    log(name, "x")
    return len(open(path(name)).read()) // 2
def load(name):
    return json.load(open(path(name))) if os.path.exists(path(name)) else None
def find(pred):
    for f in sorted(glob.glob(path("disc-*.json"))):
        doc = json.load(open(f))
        node = doc["data"]["repository"]["discussion"]
        if pred(node):
            return f, doc, node
    sys.exit(1)
def out(data):
    print(json.dumps(data)); sys.exit(0)
log("argv.log", " ".join(a))
if a[:2] == ["auth", "token"]:
    print("tok-" + a[3]); sys.exit(0)
if a[:1] == ["api"] and a[1].startswith("repos/"):
    for line in open(path("vis")):
        slug, word = line.split()
        if slug == a[1][6:]:
            print(word); sys.exit(0)
    sys.exit(1)
if a[:3] == ["api", "graphql", "--input"]:
    req = json.load(sys.stdin)
    log("in.log", json.dumps(req))
    q, v = req["query"], req["variables"]
    if q.startswith("mutation"):
        i = v["i"]
        if "CommentInput" in q:
            if os.environ.get("GHSTUB_FAIL_NTH") == str(bump("nmut")):
                sys.stderr.write("SECRET words from gh\n"); sys.exit(1)
        if "addDiscussionComment(input" in q:
            f, doc, node = find(lambda nd: nd["id"] == i["discussionId"])
            k = bump("ncomment")
            c = {"id": "DCX_%d" % k, "url": "https://example.invalid/c/%d" % k, "body": i["body"],
                 "createdAt": "2026-11-30T09:00:00Z", "editor": None,
                 "author": {"login": "octo", "__typename": "User"}, "authorAssociation": "OWNER"}
            node["comments"]["nodes"].append(c)
            node["comments"]["totalCount"] = len(node["comments"]["nodes"])
            json.dump(doc, open(f, "w"))
            out({"data": {"addDiscussionComment": {"comment": {"id": c["id"], "url": c["url"]}}}})
        if "updateDiscussionComment(input" in q:
            f, doc, node = find(lambda nd: any(c["id"] == i["commentId"] for c in nd["comments"]["nodes"]))
            for c in node["comments"]["nodes"]:
                if c["id"] == i["commentId"]:
                    c["body"], c["editor"] = i["body"], {"login": "octo"}
            json.dump(doc, open(f, "w"))
            out({"data": {"updateDiscussionComment": {"comment": {"id": i["commentId"]}}}})
        if "createDiscussion(input" in q:
            _, o, n = i["repositoryId"].split("_", 2)
            num = 100 + bump("created")
            cat = i["categoryId"][4:]
            node = {"id": "D_new%d" % num, "number": num, "title": i["title"], "body": i["body"],
                    "url": "https://example.invalid/new/%d" % num, "updatedAt": "2026-11-30T09:00:00Z",
                    "closed": False, "stateReason": None, "author": {"login": "octo", "__typename": "User"},
                    "authorAssociation": "OWNER", "category": {"slug": cat, "name": cat.capitalize()},
                    "labels": {"nodes": []}, "comments": {"totalCount": 0, "nodes": []}}
            json.dump({"data": {"viewer": {"login": "octo"}, "repository": {"discussion": node}}},
                      open(path("disc-%s-%s-%d.json" % (o, n, num)), "w"))
            out({"data": {"createDiscussion": {"discussion": {"id": node["id"], "number": num, "url": node["url"]}}}})
        if "addLabelsToLabelable(input" in q:
            f, doc, node = find(lambda nd: nd["id"] == i["labelableId"])
            node["labels"]["nodes"] += [{"name": x[2:]} for x in i["labelIds"]]
            json.dump(doc, open(f, "w"))
        if "updateDiscussion(input" in q:
            f, doc, node = find(lambda nd: nd["id"] == i["discussionId"])
            node.update({k: i[k] for k in ("title", "body") if k in i})
            if "categoryId" in i:
                node["category"] = {"slug": i["categoryId"][4:], "name": i["categoryId"][4:].capitalize()}
            json.dump(doc, open(f, "w"))
        out({"data": {"m": {"clientMutationId": None}}})
    o, n = v["o"], v["n"]
    if "discussionCategories" in q:
        got = load("repo-%s-%s.json" % (o, n))
        if got is None:
            got = json.load(open(os.path.join(os.environ["GHFIX"], "categories.json")))
            got["data"]["repository"]["id"] = "R_%s_%s" % (o, n)
            got["data"]["repository"]["labels"]["nodes"] = [{"id": "L_" + x, "name": x, "color": "000000", "description": ""} for x in ("needs-human", "parked")]
        out(got)
    if "discussion(number" in q:
        got = load("disc-%s-%s-%d.json" % (o, n, v["d"]))
        if got is None:
            out({"data": {"repository": {"discussion": None}}, "errors": [{"type": "NOT_FOUND"}]})
        block = got["data"]["repository"]["discussion"]["comments"]
        size, off = int(os.environ.get("GHSTUB_PAGE") or 100), int(v.get("c") or 0)
        nodes = block["nodes"]
        block["nodes"] = nodes[off:off + size]
        block["pageInfo"] = {"hasNextPage": off + size < len(nodes), "endCursor": str(off + size)}
        out(got)
    sys.exit(65)
sys.exit(64)
EOF
  chmod +x "$T/gh"
}

mk() { "$PY" "$T/mk" "$@"; }
idea() { printf '# %s\n\n%s\n' "$1" "$2" > "$T/idea.md"; }
d() { run --separate-stderr sh "$D" "$@"; }
absent() { ! "$@"; }
sent() { [ -f "$GHSTUB/in.log" ] && grep -qF -- "$1" "$GHSTUB/in.log"; }

# seq: the comment mutations in the order they were sent, `add` or `update <id>`.
seq() {
  "$PY" -c '
import json, sys
for line in open(sys.argv[1]):
    r = json.loads(line)
    if "addDiscussionComment(input" in r["query"]: print("add")
    elif "updateDiscussionComment(input" in r["query"]: print("update " + r["variables"]["i"]["commentId"])
' "$GHSTUB/in.log"
}

# cbody <index> [<n>]: that comment's body of octo/private#d<n> (7), and a newline.
cbody() {
  "$PY" -c '
import json, sys
doc = json.load(open(sys.argv[1]))
sys.stdout.write(doc["data"]["repository"]["discussion"]["comments"]["nodes"][int(sys.argv[2])]["body"] + "\n")
' "$GHSTUB/disc-octo-private-${2:-7}.json" "$1"
}

# held [<n>]: the plan the part comments of octo/private#d<n> (7) hold, joined.
held() {
  "$PY" -c '
import json, re, sys
nodes = json.load(open(sys.argv[1]))["data"]["repository"]["discussion"]["comments"]["nodes"]
parts = {}
for c in nodes:
    m = re.match(r"<!-- discussions:plan-part v1 (\d+)/(\d+) -->\n", c["body"])
    if m: parts[int(m.group(1))] = "\n".join(c["body"].split("\n")[3:])
sys.stdout.write("\n\n".join(parts[i] for i in sorted(parts)) + "\n")
' "$GHSTUB/disc-octo-private-${1:-7}.json"
}

ncomments() {
  "$PY" -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["data"]["repository"]["discussion"]["comments"]["nodes"]))' "$GHSTUB/disc-octo-private-${1:-7}.json"
}

# key7: the first 6 hex of the sha256 of the slug (python, since shasum is not on every Linux)
key7() { "$PY" -c 'import hashlib; print(hashlib.sha256(b"octo/private").hexdigest()[:6])'; }

# cp7 <rev> [<n>]: where the copy of that revision of octo/private#d<n> (7) goes (the key is the first 6 hex of the sha256 of the slug)
cp7() { printf '%s/private/plan-%s-d%s-r%s.md' "$T/plans" "$(key7)" "${2:-7}" "$1"; }

# post a plan to octo/private#d7 with no idea file
post7() { d post --ref octo/private#d7 --plan "${1:-$FX/plan.md}"; }

@test "a first post writes the summary, then the parts in order, then the summary again, and holds the fixture files byte for byte" {
  mk octo private 7
  post7
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'octo/private#d7\thttps://example.invalid/octo/private/7\tupdated\nplan\tr1\t3\tposted\t%s' "$(cp7 1)")" ]
  [ "$(seq)" = "$(printf 'add\nadd\nadd\nadd\nupdate DCX_1')" ]
  for pair in 0:summary 1:part-1 2:part-2 3:part-3; do
    cbody "${pair%%:*}" > "$T/got"
    cmp "$T/got" "$FX/${pair#*:}.md"
  done
  # the no-idea-file form moves the Discussion to Plans and labels it, and never touches title or body
  r="$(grep -F 'updateDiscussion(input' "$GHSTUB/in.log")"
  [ "$(printf '%s' "$r" | "$PY" -c 'import json,sys; print(sorted(json.load(sys.stdin)["variables"]["i"]))')" = "['categoryId', 'discussionId']" ]
  sent addLabelsToLabelable
  absent grep -q 'alpha' "$GHSTUB/argv.log"
}

@test "the parts join back to the canonical plan, and a cut falls before a heading" {
  mk octo private 7
  post7
  held > "$T/held"
  cmp "$T/held" "$FX/plan.md"
  sed -n 4p "$FX/part-2.md" | grep -q '^## Step 1'
  sed -n 4p "$FX/part-3.md" | grep -q '^## Step 3'
}

@test "a cut never falls inside a code fence, and no cut in reach is exit 2 with nothing sent" {
  mk octo private 7
  "$PY" -c '
import sys
words = "word " * 20
print("# Plan: fence\n\n## Sign-off\n\n1. Yes.\n\n" + words.strip() + "\n\n```\ncode\n\nmore code\n\nand more\n```\n\n" + words.strip() + "\n\n" + words.strip())
' > "$T/fence.md"
  DISCUSSIONS_PART_MAX=120 post7 "$T/fence.md"
  [ "$status" -eq 0 ]
  for i in 1 2 3 4 5; do
    cbody "$i" > "$T/c$i" 2>/dev/null || break
    [ "$(( $(grep -c '^```' "$T/c$i") % 2 ))" -eq 0 ]
  done
  DISCUSSIONS_PART_MAX=120 held > "$T/held"
  "$PY" -c 'import sys; sys.stdout.write(sys.stdin.read().strip("\n") + "\n")' < "$T/fence.md" | cmp - "$T/held"
  mk octo private 8
  printf '# Plan: x\n\n## Sign-off\n\n1. Yes.\n\n' > "$T/long.md"
  "$PY" -c 'print("x" * 500)' >> "$T/long.md"
  rm -f "$GHSTUB/in.log"
  d post --ref octo/private#d8 --plan "$T/long.md"
  [ "$status" -eq 2 ]
  [ "$stderr" = "discussions: the plan has no empty line to cut at within 400 characters; nothing sent" ]
  absent sent Comment
}

@test "a second post of the same plan sends nothing and says unchanged" {
  mk octo private 7
  post7
  rm -f "$GHSTUB/in.log"
  post7
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'octo/private#d7\thttps://example.invalid/octo/private/7\tunchanged\nplan\tr1\t3\tunchanged\t%s' "$(cp7 1)")" ]
  absent sent mutation
}

@test "a changed plan takes the next revision and sends only the parts that differ" {
  mk octo private 7
  post7
  sed 's/beta/gamma/' "$FX/plan.md" > "$T/plan2.md"
  rm -f "$GHSTUB/in.log"
  post7 "$T/plan2.md"
  [ "$status" -eq 0 ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r2${TAB}3${TAB}posted${TAB}$(cp7 2)" ]
  [ "$(seq)" = "$(printf 'update DCX_3\nupdate DCX_1')" ]
  cbody 0 | grep -q 'Revision 2: 759 characters in 3 parts'
  cbody 0 | grep -q 'rev=2 parts=3 chars=759'
  held | cmp - "$T/plan2.md"
}

@test "a shorter revision retires the surplus comments and a longer one reuses them" {
  mk octo private 7
  post7
  head -16 "$FX/plan.md" > "$T/short.md"
  post7 "$T/short.md"
  [ "$status" -eq 0 ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r2${TAB}1${TAB}posted${TAB}$(cp7 2)" ]
  for i in 2 3; do
    [ "$(cbody "$i")" = "$(printf '<!-- discussions:plan-part v1 retired -->\n_Not used by the plan'"'"'s current revision._')" ]
  done
  held | cmp - "$T/short.md"
  post7
  [ "$status" -eq 0 ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r3${TAB}3${TAB}posted${TAB}$(cp7 3)" ]
  [ "$(ncomments)" -eq 4 ]
  for pair in 1:part-1 2:part-2 3:part-3; do
    cbody "${pair%%:*}" > "$T/got"
    cmp "$T/got" "$FX/${pair#*:}.md"
  done
  held | cmp - "$FX/plan.md"
}

@test "a failure after the first write is exit 1 with the half-posted sentence, and the rerun finishes on the same revision" {
  mk octo private 7
  post7
  sed 's/beta/gamma/' "$FX/plan.md" > "$T/plan2.md"
  rm -f "$GHSTUB/nmut"
  GHSTUB_FAIL_NTH=2 post7 "$T/plan2.md"
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: the plan is half posted; run the same command again" ]
  cbody 0 | grep -q 'rev=1 '
  post7 "$T/plan2.md"
  [ "$status" -eq 0 ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r2${TAB}3${TAB}posted${TAB}$(cp7 2)" ]
  cbody 0 | grep -q 'rev=2 '
  held | cmp - "$T/plan2.md"
}

@test "publicguard is asked about every part and the summary before anything is sent, and a refusal is exit 5" {
  mk octo private 7
  post7
  [ "$(grep -c -- '--kind comment' "$PUBLICGUARD_STUB_LOG")" -eq 4 ]
  mk octo private 8
  rm -f "$GHSTUB/in.log"
  printf '#!/bin/sh\ngrep -q "part 2 of" && { echo "publicguard: refused" >&2; exit 66; }\nexit 0\n' > "$T/pg"
  chmod +x "$T/pg"
  DISCUSSIONS_PUBLICGUARD="$T/pg" d post --ref octo/private#d8 --plan "$FX/plan.md"
  [ "$status" -eq 5 ]
  absent sent Comment
  [ "$(ncomments 8)" -eq 0 ]
}

@test "a plan that quotes the summary mark, a part mark and a data line in a code fence still round-trips" {
  mk octo private 7
  {
    cat "$FX/plan.md"
    printf '\n```\n<!-- discussions:plan-summary v1 -->\n<!-- discussions:plan-part v1 1/1 -->\n'
    printf '<!-- discussions:plan v1 rev=9 parts=1 chars=1 sha256=%064d -->\n```\n' 0
  } > "$T/quote.md"
  post7 "$T/quote.md"
  [ "$status" -eq 0 ]
  held | cmp - "$T/quote.md"
  post7 "$T/quote.md"
  [ "$status" -eq 0 ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r1${TAB}$(sed -n 2p <<< "$output" | cut -f3)${TAB}unchanged${TAB}$(cp7 1)" ]
}

@test "read_plan: each way a plan fails to verify has its word" {
  cat > "$T/cases.py" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("disc", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
fx = sys.argv[2]
names = ("summary", "part-1", "part-2", "part-3")
raw = [open("%s/%s.md" % (fx, n)).read()[:-1] for n in names]
def c(body, mine=True, other=False):
    return {"id": "x", "url": "", "body": body, "mine": mine, "edited_by_other": other}
def run(label, comments):
    try:
        rev, n, text = m.read_plan({"comments": comments})
        print("%s: ok r%d %d %d" % (label, rev, n, len(text)))
    except m.NoPlan:
        print("%s: no plan" % label)
    except m.Damaged as e:
        print("%s: %s" % (label, e))
ok = [c(b) for b in raw]
run("all", ok)
run("crlf", [c(b.replace("\n", "\r\n")) for b in raw])
run("shuffled", [ok[2], ok[0], ok[3], ok[1], c("chatter")])
run("stranger part", ok[:2] + [c(raw[2], mine=False)] + ok[3:])
run("stranger editor", ok[:2] + [c(raw[2], other=True)] + ok[3:])
run("stranger editor of the summary", [c(raw[0], other=True)] + ok[1:])
run("twice", ok + [c(raw[2])])
run("altered", ok[:2] + [c(raw[2] + "x")] + ok[3:])
run("no summary", ok[1:])
run("summary without a plan", [c("\n".join(raw[0].split("\n")[:-1]))])
run("retired part", ok + [c("<!-- discussions:plan-part v1 retired -->\n_Not used by the plan's current revision._")])
EOF
  run "$PY" "$T/cases.py" "$T/disc.py" "$FX"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    'all: ok r1 3 758' \
    'crlf: ok r1 3 758' \
    'shuffled: ok r1 3 758' \
    'stranger part: a part is missing' \
    'stranger editor: a comment was last edited by another account' \
    'stranger editor of the summary: a comment was last edited by another account' \
    'twice: a part is there twice' \
    'altered: the text does not match its sha256' \
    'no summary: no plan' \
    'summary without a plan: no plan' \
    'retired part: ok r1 3 758')" ]
}

@test "a plan already posted by hand-made comments reads as unchanged, and every page of comments is read" {
  "$PY" -c '
import json, sys
fx = sys.argv[1]
bodies = [open("%s/%s.md" % (fx, n)).read()[:-1] for n in ("summary", "part-1", "part-2", "part-3")]
print(json.dumps({"comments": [{"body": b, "editor": "octo"} for b in bodies]}))' "$FX" > "$T/spec.json"
  mk octo private 7 "$(cat "$T/spec.json")"
  GHSTUB_PAGE=2 post7
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'octo/private#d7\thttps://example.invalid/octo/private/7\tupdated\nplan\tr1\t3\tunchanged\t%s' "$(cp7 1)")" ]
  absent sent Comment
  grep -q '"c": "2"' "$GHSTUB/in.log"
}

@test "a closed Discussion gets its plan comments and no label and no move" {
  mk octo private 7 '{"closed": true, "stateReason": "RESOLVED"}'
  post7
  [ "$status" -eq 0 ]
  absent sent addLabelsToLabelable
  absent sent updateDiscussion\(input
  [ "$(seq | head -1)" = "add" ]
  held | cmp - "$FX/plan.md"
}

@test "the form with no idea file needs both --ref and --plan" {
  d post --plan "$FX/plan.md"
  [ "$status" -eq 2 ]
  d post --ref octo/private#d7
  [ "$status" -eq 2 ]
  [ "$stderr" = "discussions: post needs an idea file unless it has both --ref and --plan" ]
  absent test -e "$GHSTUB/in.log"
}

@test "a public Discussion, or one whose visibility cannot be read, is refused with nothing sent; the same plan goes into octo/private" {
  mk octo demo 9
  idea "An idea" "Body."
  d post "$T/idea.md" --ref octo/demo#d9 --plan "$FX/plan.md"
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/demo#d9 is public; a plan is posted only where the public cannot read it: discussions post <idea> --plan <plan>" ]
  d post --ref octo/mystery#d3 --plan "$FX/plan.md"
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: could not read the visibility of octo/mystery; nothing sent" ]
  absent test -e "$GHSTUB/in.log"
  printf 'octo/private public\n' > "$GHSTUB/vis"
  d post "$T/idea.md" --plan "$FX/plan.md"
  [ "$status" -eq 1 ]
  absent test -e "$GHSTUB/in.log"
  printf 'octo/private private\n' > "$GHSTUB/vis"
  mk octo private 7
  post7
  [ "$status" -eq 0 ]
}

@test "with no --ref the plan creates its Discussion in the home, with the label, the summary and the parts" {
  idea "A plan" "Body."
  d post "$T/idea.md" --plan "$FX/plan.md"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(sed -n 1p <<< "$output")" = "octo/private#d101${TAB}https://example.invalid/new/101${TAB}created" ]
  [ "$(sed -n 2p <<< "$output")" = "plan${TAB}r1${TAB}3${TAB}posted${TAB}$T/plans/demo/plan-$(key7)-d101-r1.md" ]
  sent addLabelsToLabelable
  held 101 | cmp - "$FX/plan.md"
  [ "$(cbody 0 101 | head -1)" = "### Plan summary" ]
  cbody 0 101 | grep -q '`discussions plan octo/private#d101` reads it back'
}

@test "a plan that names the home is refused in another private repository, with nothing sent" {
  mk octo other 3
  printf '%s\n' '# Plan: x' '' '## Sign-off' '' '1. Yes, see octo/private.' > "$T/names.md"
  d post --ref octo/other#d3 --plan "$T/names.md"
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: the text names the private repository; take that out before it is posted in octo/other" ]
  absent test -e "$GHSTUB/in.log"
}

@test "post --plan --dry-run writes nothing and says which revision it would post" {
  mk octo private 7
  d post --ref octo/private#d7 --plan "$FX/plan.md" --dry-run
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'would update octo/private#d7: T7, plan r1 in 3 parts\npublicguard: ok')" ]
  absent sent mutation
  PUBLICGUARD_STUB_EXIT=66 d post --ref octo/private#d7 --plan "$FX/plan.md" --dry-run
  [ "$status" -eq 5 ]
}

@test "a plan with no Sign-off section, or an empty one, is exit 2" {
  mk octo private 7
  printf '# Plan: x\n\nWords.\n' > "$T/nosign.md"
  d post --ref octo/private#d7 --plan "$T/nosign.md"
  [ "$status" -eq 2 ]
  : > "$T/empty.md"
  d post --ref octo/private#d7 --plan "$T/empty.md"
  [ "$status" -eq 2 ]
  absent test -e "$GHSTUB/in.log"
}

# repo <categories json>: the repository's answer, with the categories given as [[slug, name], ...].
repo() {
  "$PY" -c '
import json, sys
cats = [{"id": "DIC_" + s, "slug": s, "name": n} for s, n in json.loads(sys.argv[1])]
labs = [{"id": "L_needs-human", "name": "needs-human", "color": "d93f0b", "description": "x"}]
json.dump({"data": {"repository": {"id": "R_octo_private", "hasDiscussionsEnabled": True,
           "discussionCategories": {"nodes": cats}, "labels": {"nodes": labs}}}}, open(sys.argv[2], "w"))
' "$1" "$GHSTUB/repo-octo-private.json"
}

catof() {
  "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["data"]["repository"]["discussion"]["category"]["slug"])' "$GHSTUB/disc-octo-private-$1.json"
}

@test "a category named Plans and proposals counts as Plans; with none the plan falls back to Ideas, then General, and says so" {
  idea "A plan" "Body."
  repo '[["ideas", "Ideas"], ["plans-and-proposals", "Plans and proposals"]]'
  d post "$T/idea.md" --plan "$FX/plan.md"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(catof 101)" = "plans-and-proposals" ]
  repo '[["ideas", "Ideas"], ["general", "General"]]'
  d post "$T/idea.md" --plan "$FX/plan.md"
  [ "$stderr" = "discussions: no Plans category in octo/private; posted in Ideas" ]
  [ "$(catof 102)" = "ideas" ]
  repo '[["general", "General"]]'
  d post "$T/idea.md" --plan "$FX/plan.md"
  [ "$stderr" = "discussions: no Plans category in octo/private; posted in General" ]
}

# ---- discussions plan: reading it back, and the local copy ----------------------

# fxspec <how>: the fixture plan's four comments as a Discussion spec for `mk`, spoiled one way.
fxspec() {
  "$PY" -c '
import json, sys
fx, how = sys.argv[1:3]
raw = [open("%s/%s.md" % (fx, n)).read()[:-1] for n in ("summary", "part-1", "part-2", "part-3")]
cs = [{"body": b, "editor": "octo"} for b in raw]
if how == "missing": del cs[2]
if how == "twice": cs.append(dict(cs[2]))
if how == "stranger": cs[2]["editor"] = "stranger"
if how == "altered": cs[2]["body"] += "x"
if how == "noplan": cs = [{"body": "\n".join(raw[0].split("\n")[:-1])}]
if how == "nosummary": cs = cs[1:]
spec = {"comments": cs}
if how == "concerns": spec["body"] = "Concerns: octo/Demo.Repo\n\nB"
if how == "traversal": spec["body"] = "Concerns: ../..\n\nB"
print(json.dumps(spec))' "$FX" "$1"
}



@test "plan: a verified read writes the copy named for its revision and prints only its path" {
  mk octo private 7 "$(fxspec ok)"
  d plan octo/private#d7
  [ "$status" -eq 0 ]
  [ "$output" = "$(cp7 1)" ]
  [ -z "$stderr" ]
  cmp "$(cp7 1)" "$FX/plan.md"
  [ "$(ls -A "$T/plans/private")" = "$(basename "$(cp7 1)")" ]
}

@test "plan: the directory follows the Concerns line, made safe, and falls back to the Discussion's repository" {
  mk octo private 7 "$(fxspec concerns)"
  d plan octo/private#d7
  [ "$status" -eq 0 ]
  [ "$output" = "$T/plans/demo.repo/plan-$(key7)-d7-r1.md" ]
  mk octo private 9 "$(fxspec traversal)"
  d plan octo/private#d9
  [ "$status" -eq 0 ]
  [ "$(dirname "$output")" = "$T/plans/-" ]
}

@test "plan: a second read writes nothing, and a copy that differs is replaced with one line" {
  mk octo private 7 "$(fxspec ok)"
  d plan octo/private#d7
  before="$(ls -i "$(cp7 1)")"
  d plan octo/private#d7
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(ls -i "$(cp7 1)")" = "$before" ]
  printf 'old\n' > "$(cp7 1)"
  d plan octo/private#d7
  [ "$status" -eq 0 ]
  [ "$output" = "$(cp7 1)" ]
  [ "$stderr" = "discussions: replaced a differing copy $(cp7 1)" ]
  cmp "$(cp7 1)" "$FX/plan.md"
}

@test "plan: GitHub not read prints the newest copy with exit 7 and one line; no copy is exit 1" {
  mkdir -p "$T/plans/private" "$T/plans/other"
  for f in "private/plan-$(key7)-d7-r1.md" "private/plan-$(key7)-d7-r2.md" "other/plan-$(key7)-d7-r10.md" "private/plan-$(key7)-d8-r11.md" "private/plan-ffffff-d7-r12.md"; do
    echo x > "$T/plans/$f"
  done
  DISCUSSIONS_GH=/nonexistent d plan octo/private#d7
  [ "$status" -eq 7 ]
  [ "$output" = "$T/plans/other/plan-$(key7)-d7-r10.md" ]
  [ "$stderr" = "discussions: could not read octo/private#d7; the copy is revision 10 and may be behind" ]
  DISCUSSIONS_GH=/nonexistent d plan octo/private#d9
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "discussions: could not read octo/private#d9 and this machine has no copy of its plan" ]
}

@test "plan: each way a plan fails to verify is exit 1, writes nothing, and names the copy to post again" {
  for how in "missing:a part is missing" "twice:a part is there twice" "stranger:a comment was last edited by another account" "altered:the text does not match its sha256"; do
    mk octo private 7 "$(fxspec "${how%%:*}")"
    d plan octo/private#d7
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [ "$stderr" = "discussions: the plan on octo/private#d7 does not verify (${how#*:}); this machine has no copy to post again" ]
    [ ! -e "$T/plans" ]
  done
  mkdir -p "$T/plans/private"
  echo x > "$T/plans/private/plan-$(key7)-d7-r3.md"
  d plan octo/private#d7
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: the plan on octo/private#d7 does not verify (the text does not match its sha256); post the newest local copy again: discussions post --ref octo/private#d7 --plan $T/plans/private/plan-$(key7)-d7-r3.md" ]
}

@test "plan: a Discussion with no plan, or a summary with none after it, is exit 1" {
  mk octo private 7 "$(fxspec noplan)"
  d plan octo/private#d7
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/private#d7 holds no plan" ]
  mk octo private 8 "$(fxspec nosummary)"
  d plan octo/private#d8
  [ "$status" -eq 1 ]
  [ "$stderr" = "discussions: octo/private#d8 holds no plan" ]
  [ ! -e "$T/plans" ]
}

@test "plan: reads for an owner that has not opted in" {
  git config --global --unset gh.octo.discussions
  mk octo private 7 "$(fxspec ok)"
  d plan octo/private#d7
  [ "$status" -eq 0 ]
  [ "$output" = "$(cp7 1)" ]
}

@test "show prints the plan line after the summary and no line of a part" {
  mk octo private 7 "$(fxspec ok)"
  d show octo/private#d7
  [ "$status" -eq 0 ]
  [ "$(grep -c '^comment by this account' <<< "$output")" -eq 1 ]
  [[ "$output" == *"plan: r1, 3 parts, 758 characters; read it with: discussions plan octo/private#d7"* ]]
  absent grep -q 'part 1 of' <<< "$output"
}

@test "post then plan gives the path post printed, and the copy is the canonical plan" {
  mk octo private 7
  post7
  printed="$(sed -n 2p <<< "$output" | cut -f5)"
  cmp "$printed" "$FX/plan.md"
  rm -rf "$T/plans"
  d plan octo/private#d7
  [ "$output" = "$printed" ]
  cmp "$printed" "$FX/plan.md"
}

@test "post --dry-run writes no copy, for a new revision or an unchanged one" {
  mk octo private 7
  d post --ref octo/private#d7 --plan "$FX/plan.md" --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$T/plans" ]
  post7
  rm -rf "$T/plans"
  d post --ref octo/private#d7 --plan "$FX/plan.md" --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$T/plans" ]
}
