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

START_SECONDS = 2  # for the CLI to hand the plugin manager its reference
SENDS = ("mcp__postbox__send_message", "mcp__postbox__reply_message")


def register(ctx):
    agent = os.path.expanduser("~/bin/postbox-agent")
    if os.environ.get("CLAUDE_PEER_AGENT") != "hermes" or not os.access(agent, os.X_OK):
        return
    pane = Pane(ctx, agent)
    ctx.register_hook("pre_llm_call", pane.pre_llm_call)
    ctx.register_hook("post_tool_call", pane.post_tool_call)
    threading.Thread(target=pane.watch, name="postbox-wake", daemon=True).start()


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
        self.name = None  # set once `open` has succeeded
        self.state = None  # postbox's state directory
        self.note = None  # until a model call has had it
        self.pending = None  # (newest, line) for the next model call
        self.shown = None  # the newest a model call read, not yet `told`
        self.line = (None, "")  # the line for one (newest, due status)
        self.woke = None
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

    def idle(self):
        """Asked every time, never remembered. Unreadable is not idle."""
        busy = getattr(self.cli(), "_agent_running", None)
        if isinstance(busy, bool):
            return not busy
        if not self.blind:
            self.blind = True
            logs = os.path.join(self.state, "logs")
            os.makedirs(logs, exist_ok=True)
            with open(os.path.join(logs, "courier.log"), "a", encoding="utf-8") as f:
                f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} agent: {self.name} (hermes): "
                        "declined: cannot see whether Hermes is busy\n")
        return False

    def nudge_time(self):
        try:
            return os.stat(os.path.join(self.state, "agents", self.name + ".nudge")).st_mtime_ns
        except OSError:
            return None

    def open(self):
        switch = self.run("config", "--get", "postbox.agent.hermes-inject", program="git")
        if self.cli() is not None and switch.stdout.strip() != "false":
            self.method = "inject"
        done = self.run("open", "hermes", "--dir", os.getcwd(), "--pid", str(os.getpid()),
                        "--wake", self.method)
        if done.returncode:
            return False
        self.name = dict(row.split("\t", 1) for row in done.stdout.splitlines() if "\t" in row)["name"]
        atexit.register(self.close)  # not on_session_end: one process, several sessions
        self.state = self.run("dir", program=self.postbox).stdout.strip()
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
            time.sleep(START_SECONDS)
            if not self.open():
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
        if self.shown:
            newest, self.shown = self.shown, None
            self.run("told", self.name, newest)
        peek = self.run("due", self.name, "--peek")
        if peek.returncode not in (0, 4):
            self.pending = None
            return
        newest, senders = peek.stdout.strip().split("\t")[1:3]
        if newest == self.woke:
            self.pending = None
            return
        exposed = peek.returncode == 4
        if self.line[0] != (newest, exposed):
            what = ("exposed",) if exposed else ("unread", senders)
            self.line = ((newest, exposed), self.run("text", self.name, *what).stdout.strip())
        self.pending = (newest, self.line[1]) if self.line[1] else None
        if exposed:
            return
        if self.method == "inject":
            if self.idle():
                self.wake()
        elif newest != self.noticed:
            self.noticed = newest
            self.run("notice", self.name, newest, senders)

    def wake(self):
        due = self.run("due", self.name)
        if due.returncode:
            return
        newest, senders = due.stdout.strip().split("\t")[1:3]
        text = self.run("text", self.name, "wake", senders).stdout.strip()
        # Those two forks take time. On a running turn inject_message
        # interrupts it, so ask again with nothing between this and the call.
        if not text or not self.idle():
            return
        if self.ctx.inject_message(text):
            self.woke = newest
            self.pending = None
            self.run("told", self.name, newest, "--wake", senders.split(",")[0])

    def pre_llm_call(self, **_):
        """No subprocess here: the thread has the lines ready."""
        try:
            parts = []
            if self.note:
                parts.append(self.note)
                self.note = None
            pending, self.pending = self.pending, None
            if pending:
                self.shown = pending[0]
                parts.append(pending[1])
            return {"context": "\n\n".join(parts)} if parts else None
        except Exception:
            log.warning("postbox-wake: pre_llm_call failed", exc_info=True)

    def post_tool_call(self, tool_name="", args=None, result=None, **_):
        """Hand a send to the courier, which wakes whoever it was for."""
        if tool_name not in SENDS or not self.name:
            return
        try:
            courier = subprocess.Popen(
                [self.postbox, "courier"],
                stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                start_new_session=True, encoding="utf-8",
                env={**os.environ, "POSTBOX_SENDER": self.name},
            )
            courier.stdin.write(json.dumps({
                "tool_name": tool_name, "cwd": os.getcwd(),
                "tool_input": args, "tool_response": result,
            }))
            courier.stdin.close()
        except Exception:
            log.warning("postbox-wake: courier not started", exc_info=True)
