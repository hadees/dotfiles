# disk-room's one program: `tick`, `status`, `install`, `uninstall`. Standard
# library only, clean on 3.9, run as `python3 -I -B` by bin/executable_disk-room.
#
# A tick measures, decides, notifies, and only then writes: the case it exists
# for is a full disk, where the first write raises. Every write is its own
# try/except OSError and the tick goes on. The state holds only times, counts and
# state words: no path, command line or name. 1 GB is 2**30 bytes, as `df -h`.
import errno
import os
import shutil
import subprocess
import sys
import time

LABEL = "local.disk-room"
GB = 1024 * 1024  # in KB
KEEP = 300  # rows kept in samples.tsv and notices.tsv
STALE_S = 20 * 60
USAGE = "usage: disk-room tick [--at <epoch>] | status | install | uninstall"


def _home():
    return os.path.expanduser("~")


def _state_dir():
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(_home(), ".local", "state")
    return os.path.join(base, "disk-room")


def _config():
    """`disk-room.*` from git config, last value winning, keys without the prefix."""
    try:
        out = subprocess.run(["git", "config", "--get-regexp", r"^disk-room\."], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, universal_newlines=True).stdout
    except OSError:
        return {}
    cfg = {}
    for line in out.splitlines():
        key, _, val = line.partition(" ")
        cfg[key[len("disk-room."):]] = val.strip()
    return cfg


def _num(value, default):
    """A positive integer, else the default."""
    return int(value) if isinstance(value, str) and value.isdigit() and int(value) > 0 else default


def _env_kb(name):
    v = os.environ.get(name, "")
    return int(v) if v.isdigit() else None


def _measure(cfg):
    """(free_kb, total_kb, uv_envs, why) with nothing written; uv_envs is '-' without a cache.

    `why` is None for a reading a disk can give. Otherwise it says, with no path in it, why this is not
    one: statvfs failed (free or total is then None), or the volume has no size or more free space than
    size, which is what an automount point with nothing mounted on it answers. A disk with a size and
    0 KB free is a reading: that is the full disk."""
    free, total, why = _env_kb("DISK_ROOM_FREE_KB"), _env_kb("DISK_ROOM_TOTAL_KB"), None
    if free is None or total is None:
        try:
            st = os.statvfs(cfg.get("path") or _home())
        except OSError as e:
            why = errno.errorcode.get(e.errno or 0, "EIO")
        else:
            free = st.f_bavail * st.f_frsize // 1024 if free is None else free
            total = st.f_blocks * st.f_frsize // 1024 if total is None else total
    if why is None and (total <= 0 or free > total):
        why = "%d KB free of %d KB" % (free, total)
    cache = os.environ.get("UV_CACHE_DIR") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(_home(), ".cache"), "uv")
    try:
        envs = str(len(os.listdir(os.path.join(cache, "environments-v2"))))
    except OSError:
        envs = "-"
    return free, total, envs, why


def _floor_kb(cfg, total):
    """The floor in KB; None when it hangs on a total nobody could measure."""
    n = _num(cfg.get("floor-gb"), 0)
    if n:
        return n * GB
    return min(50 * GB, total // 20) if total else None


def _recover_gb(cfg):
    """Margin above the floor that counts as a recovery: GB, default 5; not a number is the default."""
    v = cfg.get("recover-gb")
    return int(v) if isinstance(v, str) and v.isdigit() else 5


def _rows(name):
    """The tab-separated rows of a state file; a missing or unreadable file is no rows."""
    try:
        with open(os.path.join(_state_dir(), name), encoding="utf-8") as f:
            return [line.rstrip("\n").split("\t") for line in f if line.strip()]
    except (OSError, ValueError):
        return []


def _samples():
    out = []
    for r in _rows("samples.tsv"):
        if len(r) == 3 and r[0].isdigit() and r[1].isdigit():
            out.append((int(r[0]), int(r[1]), r[2]))
    return out


def _last_state():
    """(epoch, state, free_kb, fell_kb, window_s, notice_epoch, notice_state), or None."""
    rows = _rows("state")
    if len(rows) != 1 or len(rows[0]) != 7:
        return None
    r = rows[0]
    if not all(r[i].isdigit() for i in (0, 2, 3, 4, 5)) or r[1] not in ("ok", "low", "falling"):
        return None
    return int(r[0]), r[1], int(r[2]), int(r[3]), int(r[4]), int(r[5]), r[6]


def _gb(kb):
    """GB for a message: one decimal under 10 GB, so a small volume does not read as 0 GB; `?` unmeasured."""
    if kb is None:
        return "?"
    return "%.1f" % (kb / GB) if kb < 10 * GB else "%d" % (kb // GB)


def _hours(free, fell, window):
    return free / (fell / window) / 3600.0


def _decide(cfg, free, total, now, samples):
    """(state, fell_kb, window_s, floor_kb); window_s is the age of the window's peak sample."""
    floor = _floor_kb(cfg, total)
    if free < floor:
        return "low", 0, 0, floor
    window = _num(cfg.get("window-minutes"), 60) * 60
    inside = [s for s in samples if 0 <= now - s[0] <= window]
    if inside:
        peak = max(inside, key=lambda s: (s[1], s[0]))
        fell, t = peak[1] - free, now - peak[0]
        if t > 0 and fell >= _num(cfg.get("fall-gb"), 10) * GB \
                and _hours(free, fell, t) < _num(cfg.get("full-hours"), 12):
            return "falling", fell, t, floor
    return "ok", 0, 0, floor


def _message(state, free, floor, fell, window):
    if state == "low":
        return "%s GB free, under the %s GB floor." % (_gb(free), _gb(floor))
    return "Fell %d GB in %d min: full in about %d h at this rate. %s GB free." % (
        round(fell / GB), round(window / 60), max(1, round(_hours(free, fell, window))), _gb(free))


def _silenced():
    """Whether `disk-room.notify` is false as git reads a boolean: false, no, off, 0 or empty, in any case.

    git does the reading. Unset, or a value git calls no boolean, is not silenced."""
    try:
        out = subprocess.run(["git", "config", "--type=bool", "--get", "disk-room.notify"], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, universal_newlines=True).stdout
    except OSError:
        return False
    return out.strip() == "false"


def _notify(title, message):
    """'silenced', 'no-notifier' or 'sent'; never raises."""
    if _silenced():
        return "silenced"
    custom = os.environ.get("DISK_ROOM_NOTIFIER")
    if custom:
        argv = [custom, title, message]
    elif shutil.which("terminal-notifier"):
        argv = ["terminal-notifier", "-title", title, "-message", message, "-group", "disk-room"]
    elif shutil.which("notify-send"):
        argv = ["notify-send", title, message]
    else:
        return "no-notifier"
    try:
        subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=30)
    except (OSError, subprocess.SubprocessError):
        pass
    return "sent"


def _write(name, rows):
    """Replace a state file through a temporary one, so a failed write leaves the old file whole."""
    d = _state_dir()
    path = os.path.join(d, name)
    try:
        os.makedirs(d, exist_ok=True)
        with open(path + ".tmp", "w", encoding="utf-8") as f:
            f.write("".join("\t".join(str(c) for c in r) + "\n" for r in rows))
        os.replace(path + ".tmp", path)
    except OSError as e:
        try:
            os.unlink(path + ".tmp")
        except OSError:
            pass
        print("disk-room: could not write %s: %s" % (name, errno.errorcode.get(e.errno or 0, "EIO")), file=sys.stderr)


def tick(argv):
    now = int(time.time())
    if argv:
        if len(argv) != 2 or argv[0] != "--at" or not argv[1].isdigit():
            print(USAGE, file=sys.stderr)
            return 2
        now = int(argv[1])
    cfg = _config()
    free, total, envs, why = _measure(cfg)
    if why:
        # Not a reading, so not a sample, a fall or a notice, and the repeat timer stays as it is.
        # Nothing is written: `status` turns STALE, which is how a watch that cannot see shows.
        print("disk-room: could not measure: %s" % why, file=sys.stderr)
        return 0
    samples = _samples()
    last = _last_state()
    state, fell, window, floor = _decide(cfg, free, total, now, samples)
    notice_epoch, notice_state = (last[5], last[6]) if last else (0, "-")
    notice = None
    if state == "ok":
        # A recovery from low, once free space is back above the floor plus a margin: the next low is
        # news again. Short of the margin a disk hovering at the floor keeps its repeat timer. A
        # falling notice's timer is not cleared here: a fill near the fall threshold flips between
        # falling and ok, and clearing it would send a notice at every flip.
        if notice_state == "low" and free >= floor + _recover_gb(cfg) * GB:
            notice_epoch, notice_state = 0, "-"
    else:
        message = _message(state, free, floor, fell, window)
        print(message)
        if state != notice_state or now - notice_epoch > _num(cfg.get("renotify-minutes"), 120) * 60:
            notice = _notify("Disk space", message)
            notice_epoch, notice_state = now, state
    _write("samples.tsv", [list(s) for s in samples][-(KEEP - 1):] + [[now, free, envs]])
    if notice:
        _write("notices.tsv", _rows("notices.tsv")[-(KEEP - 1):] + [[now, state, notice]])
    _write("state", [[now, state, free, fell, window, notice_epoch, notice_state]])
    return 0


def _age(seconds):
    seconds = max(0, seconds)
    if seconds < 3600:
        return "%d min" % (seconds // 60)
    if seconds < 86400:
        return "%d h" % (seconds // 3600)
    return "%d d" % (seconds // 86400)


def status(argv):
    if argv:
        print(USAGE, file=sys.stderr)
        return 2
    now = int(time.time())
    cfg = _config()
    _, total, envs_now, _ = _measure(cfg)
    total = total or None  # no size is no total: the line reads `of ? GB`
    samples = _samples()
    if not samples:
        print("disk: never ticked (disk-room install)")
        print("uv:   " + ("no uv cache" if envs_now == "-" else "%s cached environments" % envs_now))
        return 0
    newest, oldest = samples[-1], samples[0]
    last = _last_state()
    phrase = "steady"
    if last and last[1] == "low":
        phrase = "LOW (floor %s GB)" % _gb(_floor_kb(cfg, total))
    elif last and last[1] == "falling" and last[3] > 0 and last[4] > 0:
        phrase = "FALLING %d GB in %d min, full in about %d h" % (
            round(last[3] / GB), round(last[4] / 60), max(1, round(_hours(last[2], last[3], last[4]))))
    stale = "STALE: " if now - newest[0] > STALE_S else ""
    print("disk: %s%s GB free of %s GB, %s, last tick %s ago" % (
        stale, _gb(newest[1]), _gb(total), phrase, _age(now - newest[0])))
    if newest[2] == "-":
        print("uv:   no uv cache")
    elif oldest is newest or not oldest[2].isdigit():
        print("uv:   %s cached environments" % newest[2])
    else:
        print("uv:   %s cached environments (%+d since %s ago)" % (
            newest[2], int(newest[2]) - int(oldest[2]), _age(now - oldest[0])))
    return 0


def _launchctl():
    return os.environ.get("DISK_ROOM_LAUNCHCTL") or "launchctl"


def _run(*args):
    return subprocess.run(list(args), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode


def _on_mac():
    try:
        out = subprocess.run(["uname", "-s"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             universal_newlines=True).stdout
    except OSError:
        return False
    return out.strip() == "Darwin"


def _agent(verb, argv):
    """The checks install and uninstall share: usage, then macOS. An exit code, or None to go on."""
    if argv:
        print("usage: disk-room %s" % verb, file=sys.stderr)
        return 2
    if not _on_mac():
        print("disk-room: the agent is macOS only; run 'disk-room tick' from your own scheduler")
        return 1
    return None


def install(argv):
    rc = _agent("install", argv)
    if rc is not None:
        return rc
    plist = os.path.join(_home(), "Library", "LaunchAgents", LABEL + ".plist")
    if not os.path.isfile(plist):
        print("disk-room install: no %s; the dotfiles deploy it on the mac class" % plist)
        return 1
    target = "gui/%d/%s" % (os.getuid(), LABEL)
    _run(_launchctl(), "enable", target)
    _run(_launchctl(), "bootout", target)  # not loaded yet is fine
    # bootout returns before launchd has torn the job down; a bootstrap in that
    # window fails "5: Input/output error".
    end = time.time() + 10
    while _run(_launchctl(), "print", target) == 0 and time.time() < end:
        time.sleep(0.1)
    for line in ([_launchctl(), "bootstrap", "gui/%d" % os.getuid(), plist],
                 [_launchctl(), "kickstart", "-k", target]):
        if _run(*line) != 0:
            print("disk-room install: `%s` failed" % " ".join(line), file=sys.stderr)
            return 1
    print("disk-room: loaded; a tick every five minutes, the first now")
    return 0


def uninstall(argv):
    rc = _agent("uninstall", argv)
    if rc is not None:
        return rc
    target = "gui/%d/%s" % (os.getuid(), LABEL)
    _run(_launchctl(), "bootout", target)
    return 0 if _run(_launchctl(), "disable", target) == 0 else 1


VERBS = {"tick": tick, "status": status, "install": install, "uninstall": uninstall}

if __name__ == "__main__":
    verb = sys.argv[1] if len(sys.argv) > 1 else ""
    if verb not in VERBS:
        print(USAGE, file=sys.stderr)
        sys.exit(2)
    sys.exit(VERBS[verb](sys.argv[2:]))
