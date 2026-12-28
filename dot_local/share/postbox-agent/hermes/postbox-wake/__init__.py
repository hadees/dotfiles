"""Postbox mail for the Hermes pane of the Claude Peers tab.

Nothing outside a running Hermes can reach its session, so this runs inside it:
a thread that asks ~/bin/postbox-agent whether the pane has mail, and two hooks.
An idle classic CLI gets the mail as a new turn; a running turn reads one line
at its next model call. Inert outside the pane. Standard library only, and no
error of its own ever reaches Hermes.
"""

import atexit
import json
import logging
import os
import subprocess
import threading
import time

log = logging.getLogger(__name__)

# How long the CLI may take to hand the plugin manager its reference: with -w it
# first fetches, under a 30 s limit, and only then starts the CLI.
START_WAIT = 60
SENDS = ("mcp__postbox__send_message", "mcp__postbox__reply_message")


def register(ctx):
    agent = os.path.expanduser("~/bin/postbox-agent")
    if os.environ.get("CLAUDE_PEER_AGENT") != "hermes" or not os.access(agent, os.X_OK):
        return
    pane = Pane(ctx, agent)
    ctx.register_hook("pre_llm_call", pane.pre_llm_call)
    ctx.register_hook("post_tool_call", pane.post_tool_call)
    threading.Thread(target=pane.watch, name="postbox-wake", daemon=True).start()


def decoded(value):
    """What a JSON string holds, None if it is not one; anything else as it is."""
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            return None
    return value


def mail_answer(envelope):
    """The mail server's answer inside Hermes' {"result": ...} envelope, or None."""
    if isinstance(envelope, dict):
        for key in ("structuredContent", "result"):
            inner = decoded(envelope.get(key))
            if isinstance(inner, dict) and ("deliveries" in inner or "to" in inner):
                return inner
    return None


class Pane:
    def __init__(self, ctx, agent):
        self.ctx = ctx
        self.agent = agent
        self.postbox = os.environ.get("POSTBOX_AGENT_POSTBOX") or os.path.expanduser("~/bin/postbox")
        try:
            self.tick = float(os.environ.get("POSTBOX_AGENT_TICK") or 30)
        except ValueError:
            self.tick = 30.0
        self.method = "notice"
        self.may_inject = True  # the hermes-inject switch, read at the start
        self.begun = 0.0
        self.name = None  # set once `open` has succeeded
        self.state = None  # postbox's state directory
        self.note = None  # until a model call has had it
        self.pending = None  # (newest, line) for the next model call
        self.shown = None  # the newest a model call read, not yet `told`
        self.lock = threading.Lock()  # pending and shown: two threads
        self.line = (None, "")  # the line for one (newest, due status)
        self.woke = None
        self.declined = None  # the newest a gate turned down
        self.noticed = None
        self.nudged = None
        self.blind = False

    def run(self, *args, program=None):
        return subprocess.run(
            [program or self.agent, *args],
            stdin=subprocess.DEVNULL, capture_output=True, encoding="utf-8", timeout=60,
        )

    def cli(self):
        return getattr(getattr(self.ctx, "_manager", None), "_cli_ref", None)

    def record(self, event):
        """One courier.log line, as postbox-agent writes them."""
        logs = os.path.join(self.state, "logs")
        os.makedirs(logs, exist_ok=True)
        with open(os.path.join(logs, "courier.log"), "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} agent: {self.name} (hermes): {event}\n")

    def waited(self):
        return int(time.monotonic() - self.begun)

    def idle(self):
        """Asked every time, never remembered. Unreadable is not idle."""
        busy = getattr(self.cli(), "_agent_running", None)
        if isinstance(busy, bool):
            return not busy
        if not self.blind:
            self.blind = True
            self.record("declined: cannot see whether Hermes is busy")
        return False

    def running(self):
        """Known to be in a turn. A pane with no CLI reference is not."""
        return getattr(self.cli(), "_agent_running", None) is True

    def nudge_time(self):
        try:
            return os.stat(os.path.join(self.state, "agents", self.name + ".nudge")).st_mtime_ns
        except OSError:
            return None

    def open(self, method):
        done = self.run("open", "hermes", "--dir", os.getcwd(), "--pid", str(os.getpid()),
                        "--wake", method)
        if done.returncode:
            return False
        self.name = dict(row.split("\t", 1) for row in done.stdout.splitlines() if "\t" in row)["name"]
        self.method = method
        return True

    def start(self):
        """Open the pane's record once the CLI is there, or as `notice` without it."""
        self.begun = time.monotonic()
        while self.cli() is None and time.monotonic() - self.begun < START_WAIT:
            time.sleep(0.5)
        switch = self.run("config", "--get", "postbox.agent.hermes-inject", program="git")
        self.may_inject = switch.stdout.strip() != "false"
        if not self.open("inject" if self.may_inject and self.cli() is not None else "notice"):
            return False
        atexit.register(self.close)  # not on_session_end: one process, several sessions
        state = self.run("dir", program=self.postbox)
        state.check_returncode()
        self.state = state.stdout.strip()
        self.record(f"opened: wake {self.method} after {self.waited()} s")
        self.nudged = self.nudge_time()
        self.note = self.run("note", self.name).stdout.strip() or None
        return True

    def close(self):
        try:
            self.run("close", self.name, "--pid", str(os.getpid()))
        except Exception:
            log.warning("postbox-wake: close failed", exc_info=True)

    def watch(self):
        try:
            if not self.start():
                return
        except Exception:
            log.warning("postbox-wake: not started", exc_info=True)
            return
        while True:
            try:
                self.look()
            except Exception:
                log.warning("postbox-wake: a pass failed", exc_info=True)
            self.wait()

    def wait(self):
        """One tick, cut short by the courier's nudge or a line to mark told."""
        end = time.monotonic() + self.tick
        while time.monotonic() < end and not self.shown:
            time.sleep(min(1, self.tick))
            nudged = self.nudge_time()
            if nudged != self.nudged:
                self.nudged = nudged
                return

    def look(self):
        # A reference that came after START_WAIT: `open` rewrites our own record.
        if self.method == "notice" and self.may_inject and self.cli() is not None:
            if self.open("inject"):
                self.record(f"wake is now inject: the CLI reference came after {self.waited()} s")
        with self.lock:
            shown, self.shown = self.shown, None
        if shown:
            self.run("told", self.name, shown)
        peek = self.run("due", self.name, "--peek")
        if peek.returncode not in (0, 4):
            with self.lock:
                self.pending = None
            self.declined = None  # `due` also exits 3 when the daemon is down
            return
        newest, senders = peek.stdout.strip().split("\t")[1:3]
        exposed = peek.returncode == 4
        if self.line[0] != (newest, exposed):
            what = ("exposed",) if exposed else ("unread", senders)
            self.line = ((newest, exposed), self.run("text", self.name, *what).stdout.strip())
        with self.lock:
            # A model call or a wake may have had it, one while `due` ran.
            had = newest in (self.woke, self.shown)
            self.pending = (newest, self.line[1]) if self.line[1] and not had else None
        if had or exposed:
            return
        if self.method == "inject":
            if newest != self.declined and self.idle():
                self.wake(newest)
        # A turn known to be running holds the notice back.
        elif newest not in (self.noticed, self.declined) and not self.running():
            answer = self.gated(newest)
            if not answer:
                return
            newest, senders = answer
            with self.lock:
                if newest == self.shown:
                    return  # a model call had it while `due` ran
            # Those forks take time: a turn begun meanwhile gets the line.
            if not self.running():
                self.noticed = newest
                self.run("notice", self.name, newest, senders)

    def gated(self, asked):
        """The gated `due`: (newest, senders), or None; a decline is remembered."""
        due = self.run("due", self.name)
        if due.returncode == 3:
            self.declined = asked  # once per mail, not once per tick
        return None if due.returncode else due.stdout.strip().split("\t")[1:3]

    def wake(self, asked):
        answer = self.gated(asked)
        if not answer:
            return
        newest, senders = answer
        text = self.run("text", self.name, "wake", senders).stdout.strip()
        if not text:
            return
        # Taken off the next model call before the wake can start one.
        with self.lock:
            if newest == self.shown:
                return  # a model call had it meanwhile
            held, self.pending = self.pending, None
        # Those forks take time. On a running turn inject_message
        # interrupts it, so ask again with nothing between this and the call.
        if self.idle() and self.ctx.inject_message(text):
            self.woke = newest
            self.run("told", self.name, newest, "--wake", senders.split(",")[0])
        else:
            with self.lock:
                self.pending = held

    def pre_llm_call(self, **_):
        """No subprocess here: the thread has the lines ready."""
        try:
            parts = []
            if self.note:
                parts.append(self.note)
                self.note = None
            with self.lock:
                pending, self.pending = self.pending, None
                if pending:
                    self.shown = pending[0]
            if pending:
                parts.append(pending[1])
            return {"context": "\n\n".join(parts)} if parts else None
        except Exception:
            log.warning("postbox-wake: pre_llm_call failed", exc_info=True)

    def post_tool_call(self, tool_name="", args=None, result=None, status=None, **_):
        """Hand a send to the courier, which wakes whoever it was for."""
        if tool_name not in SENDS or not self.state or status == "error":
            return
        try:
            envelope = decoded(result)
            if isinstance(envelope, dict) and envelope.get("error"):
                return  # nothing was sent
            answer = mail_answer(envelope)
            if answer is None and not any((args or {}).get(k) for k in ("to", "cc", "bcc")):
                self.record("sent, recipients not in the result")
            courier = subprocess.Popen(
                [self.postbox, "courier"],
                stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                start_new_session=True, encoding="utf-8",
                env={**os.environ, "POSTBOX_SENDER": self.name},
            )
            # cwd: the courier passes over a session standing in it, and this
            # process may stand in Lead's checkout. No session works in here.
            courier.stdin.write(json.dumps({
                "tool_name": tool_name, "cwd": os.path.join(self.state, "agents"),
                "tool_input": args, "tool_response": answer,
            }))
            courier.stdin.close()
        except Exception:
            log.warning("postbox-wake: courier not started", exc_info=True)
