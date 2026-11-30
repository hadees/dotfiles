"""publicguard audit - is every clone an overlay manages guarded, and is its tree clean?

    publicguard audit [--owner <owner>]... [--verbose] [--tsv] [<root>...]

Run by `publicguard audit` as `python3 -I audit.py <args>`; python 3.9, standard
library only. The contract is C8 in .claude/rules/publicguard-git.md. The roots
are the arguments, else the git config `routes.root`, else $HOME/code, walked
two levels deep. A clone is managed when `publicguard target --live never`
gives it a class; nothing is run in any other clone beyond reading its origin.
The tree is the engine's `--worktree` mode under every registered deny source;
history is never read.

Environment: PUBLICGUARD_BIN (the command, default $HOME/bin/publicguard),
PUBLICGUARD_LIBEXEC (the engine's directory, default
$HOME/.local/libexec/publicguard), PUBLICGUARD_HOOKS (the hooks directory a
guarded clone must use, default $HOME/.git-hooks).

Exit 0 with no FAIL, 1 otherwise, 2 for usage.
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

LABEL = re.compile(r"^[A-Za-z0-9-]+$")
HEADER = ("project", "class", "github", "gate", "tree", "verdict")
HOME = os.environ.get("HOME", "")
BIN = os.environ.get("PUBLICGUARD_BIN") or os.path.join(HOME, "bin", "publicguard")
LIBEXEC = os.environ.get("PUBLICGUARD_LIBEXEC") or os.path.join(HOME, ".local", "libexec", "publicguard")
HOOKS = os.environ.get("PUBLICGUARD_HOOKS") or os.path.join(HOME, ".git-hooks")
ENGINE = os.path.join(LIBEXEC, "git-scan")


def out(cmd, cwd=None, env=None):
    """(exit status, standard output, standard error) of a command."""
    p = subprocess.run(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                       text=True, errors="replace")
    return p.returncode, p.stdout, p.stderr


def git_lines(*args, cwd=None):
    rc, o, _ = out(["git"] + list(args), cwd=cwd)
    return [x for x in o.splitlines() if x] if rc == 0 else []


def sources():
    """[(label, deny-file path)] from publicguard.deny; a malformed value has label or path None."""
    found = []
    for v in git_lines("config", "--get-all", "publicguard.deny"):
        label, _, path = v.partition(":")
        if not LABEL.match(label) or not path:
            found.append((label if LABEL.match(label) else None, None))
            continue
        if path.startswith("~/"):
            path = HOME + path[1:]
        found.append((label, path.replace("$HOME", HOME)))
    return found


def roots_from(args):
    if args:
        return args
    cfg = [r.replace("~", HOME, 1) if r.startswith("~") else r
           for r in git_lines("config", "--get-all", "routes.root")]
    return cfg or [os.path.join(HOME, "code")]


def walk(root, depth=2):
    """Clones at or below root, stopping at the first repository on each branch."""
    if not os.path.isdir(root):
        return
    if os.path.exists(os.path.join(root, ".git")):
        yield root
        return
    if depth == 0:
        return
    for name in sorted(os.listdir(root)):
        d = os.path.join(root, name)
        if not name.startswith(".") and name != "node_modules" and os.path.isdir(d):
            yield from walk(d, depth - 1)


def target(url, clone, live):
    """The six C4 fields of `publicguard target`, or None when it printed no such line."""
    _, o, _ = out([BIN, "target", "--url", url, "--dir", clone, "--live", live])
    f = o.split("\n", 1)[0].split("\t")
    return f if len(f) == 6 else None


def gate(clone):
    """C8's gate column for a clone."""
    rc, o, _ = out(["git", "config", "--type=path", "--get", "core.hooksPath"], cwd=clone)
    want = os.path.realpath(HOOKS)
    if rc != 0 or os.path.realpath(os.path.join(clone, o.strip())) != want:
        return "off:hookspath"
    hook = os.path.join(want, "pre-push")
    if not (os.path.isfile(hook) and os.access(hook, os.X_OK)):
        return "off:no-hook"
    with open(hook, errors="replace") as fh:
        if "publicguard" not in fh.read():
            return "off:no-door"
    return "on"


def scan(clone, slug, label, path, tmp):
    """(exit status, hit count or 'skip' or None, engine's standard error) for one source."""
    if path is None or not os.access(path, os.R_OK) or not os.access(ENGINE, os.X_OK):
        return 2, None, "no usable deny source or engine\n"
    count = os.path.join(tmp, "count")
    if os.path.exists(count):
        os.unlink(count)
    env = dict(os.environ, PUBLICGUARD_REPO=slug, PUBLICGUARD_LABEL=label or "scan",
               PUBLICGUARD_SCAN_COUNT=count)
    rc, _, err = out([ENGINE, path, "--worktree"], cwd=clone, env=env)
    try:
        with open(count) as fh:
            n = fh.read().strip()
    except OSError:
        return 2, None, err
    n = n if n == "skip" else (int(n) if n.isdigit() else None)
    ok = (rc == 0 and n in (0, "skip")) or (rc == 1 and isinstance(n, int) and n > 0)
    return (rc, n, err) if ok else (2, None, err)


def tree(clone, slug, srcs, tmp, noise):
    """C8's tree column: clean, a hit count, skip or broken."""
    total, seen, broken = 0, False, False
    for label, path in srcs:
        rc, n, err = scan(clone, slug, label, path, tmp)
        if rc != 0:
            noise.append("%s [%s]\n%s" % (os.path.basename(clone), label, err))
        if n is None:
            broken = True
        elif n != "skip":
            seen, total = True, total + n
    if broken:
        return "broken"
    if not seen:
        return "skip"
    return str(total) if total else "clean"


def table(rows):
    w = [max(len(r[i]) for r in [HEADER] + rows) for i in range(6)]
    return ["  ".join(c.ljust(w[i]) for i, c in enumerate(r)).rstrip() for r in [HEADER] + rows]


def main(argv):
    ap = argparse.ArgumentParser(prog="publicguard audit", add_help=True)
    ap.add_argument("--owner", action="append", default=[])
    ap.add_argument("--verbose", action="store_true")
    ap.add_argument("--tsv", action="store_true")
    ap.add_argument("root", nargs="*")
    a = ap.parse_args(argv)
    owners = [o.lower() for o in a.owner]

    srcs = sources()
    if not srcs:
        print("publicguard audit: no deny source is registered; nothing to audit.")
        return 0
    if not os.access(BIN, os.X_OK):
        print("publicguard audit: %s is not executable; clones cannot be classified." % BIN, file=sys.stderr)
        return 1

    rows, noise = [], []
    managed = unmanaged = no_origin = 0
    with tempfile.TemporaryDirectory() as tmp:
        for root in roots_from(a.root):
            for clone in walk(root):
                project = os.path.relpath(clone, root) if clone != root else os.path.basename(root)
                url = (git_lines("config", "--get", "remote.origin.url", cwd=clone) or [""])[0]
                if not url:
                    no_origin += 1
                    continue
                t = target(url, clone, "never")
                if t is None:
                    print("publicguard audit: could not classify %s." % project, file=sys.stderr)
                    return 1
                _, slug, cls, source, scope, _ = t
                if cls not in ("prepublic", "private", "invalid") or (owners and slug.split("/")[0] not in owners):
                    unmanaged += 1
                    continue
                managed += 1
                live = target(url, clone, "always")
                if live is None:
                    print("publicguard audit: could not classify %s." % project, file=sys.stderr)
                    return 1
                verdict, vis = live[0], live[5]
                guarded = verdict == "guard"
                g = gate(clone)
                tr = tree(clone, slug, srcs, tmp, noise) if guarded else "-"
                fails = []
                if tr.isdigit():
                    fails.append("tree")
                if g != "on":
                    fails.append("gate")
                if cls == "private" and guarded:
                    fails.append("private-but-public")
                if verdict == "unknown":
                    fails.append("unknown-visibility")
                if tr == "broken":
                    fails.append("broken")
                if cls == "invalid":
                    fails.append("invalid-class")
                if cls == "private" and scope not in ("global", "-"):
                    fails.append("local-pin")
                label = cls + ("*" if source == "repo" else "") + ("!" if scope not in ("global", "-") else "")
                rows.append((project, label, vis if vis in ("public", "private", "internal") else "?", g, tr,
                             "FAIL:" + ",".join(fails) if fails else "ok"))

    if a.tsv:
        for r in rows:
            print("\t".join(r))
    else:
        print("\n".join(table(rows)))
        print("publicguard audit: %d managed, %d unmanaged, %d without an origin; sources: %s"
              % (managed, unmanaged, no_origin, ", ".join(l or "?" for l, _ in srcs)), file=sys.stderr)
    if a.verbose and noise:
        print("".join(noise), end="", file=sys.stderr)
    return 1 if any(r[5] != "ok" for r in rows) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
