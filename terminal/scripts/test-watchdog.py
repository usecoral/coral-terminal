#!/usr/bin/env python3
"""Hung-test watchdog (T0.11).

Usage: python3 -I terminal/scripts/test-watchdog.py [--silence SECS] [--no-kill] [--report FILE] -- COMMAND [ARGS...]

Runs COMMAND under a pseudo-terminal and streams its output unchanged. Tracks tests that have
started and not yet passed, failed or skipped (XCTest and Swift Testing lines). If no output
arrives for --silence seconds, prints a banner naming the stuck test(s) and how long they have run,
then (unless --no-kill) sends SIGINT, SIGTERM and SIGKILL to the child's process group, with a wait
between, and exits 124. Otherwise exits with the child's status (128+N if it died on signal N).
It only ever signals the process group it started.
"""
import argparse
import errno
import fcntl
import os
import re
import select
import signal
import subprocess
import sys
import termios
import time

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07")
STARTED = [
    re.compile(r"Test [Cc]ase '(?P<n>.+?)' started\."),
    re.compile(r"Test case '(?P<n>.+?)' started\."),
    re.compile(r"^\W*Test \"(?P<n>.+?)\" started\."),
    re.compile(r"^\W*Test (?P<n>[\w.]+\(.*?\)) started\."),
]
ENDED = [
    re.compile(r"Test [Cc]ase '(?P<n>.+?)' (passed|failed|skipped)"),
    re.compile(r"^\W*Test \"(?P<n>.+?)\" (passed|failed|skipped)"),
    re.compile(r"^\W*Test (?P<n>[\w.]+\(.*?\)) (passed|failed|skipped)"),
]


class Tracker:
    def __init__(self):
        self.running = {}  # name -> start time (monotonic)
        self.buf = ""

    def feed(self, text, now):
        self.buf += text
        *lines, self.buf = re.split(r"\r\n|\n|\r", self.buf)
        for line in lines:
            self.line(ANSI.sub("", line).strip(), now)

    def line(self, line, now):
        for pat in STARTED:
            m = pat.search(line)
            if m:
                self.running.setdefault(m.group("n"), now)
                return
        for pat in ENDED:
            m = pat.search(line)
            if m:
                self.running.pop(m.group("n"), None)
                return

    def stuck(self, now):
        return sorted(((n, now - t) for n, t in self.running.items()), key=lambda x: -x[1])


def spawn(cmd):
    master, slave = os.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, b"\x00\x32\x00\xc8\x00\x00\x00\x00")  # 50 rows, 200 cols
    except OSError:
        pass

    def child_setup():
        os.setsid()  # own session and process group: the only group we ever signal
        try:
            fcntl.ioctl(0, termios.TIOCSCTTY, 0)
        except OSError:
            pass

    proc = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, preexec_fn=child_setup, close_fds=True)
    os.close(slave)
    return proc, master


def wait_exit(proc, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if proc.poll() is not None:
            return True
        time.sleep(0.05)
    return proc.poll() is not None


def kill_group(proc, grace):
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)  # proc.pid is the group id because of setsid in the child
        except ProcessLookupError:
            break
        except PermissionError:
            break
        if sig == signal.SIGKILL:
            wait_exit(proc, 2)
            break
        if wait_exit(proc, grace):
            # The leader is gone; sweep stragglers in the group.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass
            break


def run(cmd, silence, kill=True, report=None, grace=10.0, out=None):
    out = out or sys.stdout.buffer
    proc, master = spawn(cmd)
    tracker = Tracker()
    last = time.monotonic()
    hung = False
    eof = False
    try:
        while True:
            now = time.monotonic()
            wait = max(0.05, min(1.0, last + silence - now))
            r, _, _ = select.select([master], [], [], wait)
            if r:
                try:
                    data = os.read(master, 65536)
                except OSError as e:
                    data = b"" if e.errno == errno.EIO else None
                    if data is None:
                        raise
                if not data:
                    eof = True
                else:
                    out.write(data)
                    out.flush()
                    last = time.monotonic()
                    tracker.feed(data.decode("utf-8", "replace"), last)
                    continue
            if eof or proc.poll() is not None:
                # Child gone: drain what is left, briefly.
                end = time.monotonic() + 0.5
                while time.monotonic() < end:
                    r, _, _ = select.select([master], [], [], 0.1)
                    if not r:
                        if proc.poll() is not None:
                            break
                        continue
                    try:
                        data = os.read(master, 65536)
                    except OSError:
                        break
                    if not data:
                        break
                    out.write(data)
                    out.flush()
                    tracker.feed(data.decode("utf-8", "replace"), time.monotonic())
                break
            if time.monotonic() - last >= silence:
                hung = True
                now = time.monotonic()
                stuck = tracker.stuck(now)
                lines = ["", "=" * 72, f"TEST WATCHDOG: no output for {int(now - last)} s (limit {silence:g} s)."]
                if stuck:
                    lines.append("Stuck test(s):")
                    lines += [f"  {n}  (running {d:.0f} s)" for n, d in stuck]
                else:
                    lines.append("No test was running (stuck before the first test or between tests).")
                lines.append("Killing the test process group." if kill else "Not killing (--no-kill). Still waiting.")
                lines += ["=" * 72, ""]
                banner = "\n".join(lines)
                out.write(banner.encode())
                out.flush()
                if report:
                    with open(report, "w") as f:
                        f.write("".join(n + "\n" for n, _ in stuck))
                if not kill:
                    last = time.monotonic()  # warn again after another silence period
                    hung = False
                    continue
                kill_group(proc, grace)
                break
    finally:
        try:
            os.close(master)
        except OSError:
            pass
    code = proc.wait()
    if hung:
        return 124
    return code if code >= 0 else 128 - code


def main(argv):
    ap = argparse.ArgumentParser(prog="test-watchdog.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--silence", type=float, default=120, help="seconds without output before acting (default 120)")
    ap.add_argument("--no-kill", action="store_true", help="only print the banner")
    ap.add_argument("--report", metavar="FILE", help="write the stuck test names here, one per line")
    ap.add_argument("--grace", type=float, default=10, help=argparse.SUPPRESS)
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args(argv)
    cmd = a.cmd[1:] if a.cmd and a.cmd[0] == "--" else a.cmd
    if not cmd:
        ap.error("missing command after --")
    return run(cmd, a.silence, kill=not a.no_kill, report=a.report, grace=a.grace)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
