import os
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
WD = os.path.join(HERE, "test-watchdog.py")


def watchdog(script, *args, timeout=60):
    with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as f:
        f.write(script)
    try:
        t = time.monotonic()
        p = subprocess.run([sys.executable, "-I", WD, *args, "--", sys.executable, "-u", f.name],
                           capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, time.monotonic() - t
    finally:
        os.unlink(f.name)


GOOD = """
print("Test Case '-[S testA]' started.", flush=True)
print("Test Case '-[S testA]' passed (0.001 seconds).", flush=True)
print("Test Case '-[S testB]' started.", flush=True)
print("Test Case '-[S testB]' failed (0.002 seconds).", flush=True)
"""
HANG = """
import time
print("Test Case '-[S testA]' started.", flush=True)
print("Test Case '-[S testA]' passed (0.001 seconds).", flush=True)
print("Test Case '-[Suite testStuck]' started.", flush=True)
time.sleep(60)
"""


class WatchdogTests(unittest.TestCase):
    def test_output_is_streamed_and_exit_zero(self):
        code, out, _ = watchdog(GOOD, "--silence", "5")
        self.assertEqual(code, 0)
        self.assertIn("Test Case '-[S testB]' failed", out)
        self.assertNotIn("WATCHDOG", out)

    def test_child_exit_status_passes_through(self):
        code, _, _ = watchdog("import sys\nprint('hi')\nsys.exit(3)\n", "--silence", "5")
        self.assertEqual(code, 3)

    def test_hang_names_the_stuck_test_and_exits_124(self):
        with tempfile.TemporaryDirectory() as d:
            report = os.path.join(d, "stuck.txt")
            code, out, took = watchdog(HANG, "--silence", "2", "--report", report, "--grace", "2")
            self.assertEqual(code, 124)
            self.assertIn("TEST WATCHDOG", out)
            self.assertIn("-[Suite testStuck]", out)
            self.assertNotIn("stuck:  -[S testA]", out)
            self.assertLess(took, 20)
            with open(report) as f:
                self.assertEqual(f.read(), "-[Suite testStuck]\n")

    def test_swift_testing_lines_are_tracked(self):
        script = 'import time\nprint("\\u25c7 Test thing() started.", flush=True)\nprint("Test \\"named\\" started.", flush=True)\ntime.sleep(60)\n'
        code, out, _ = watchdog(script, "--silence", "2", "--grace", "2")
        self.assertEqual(code, 124)
        self.assertIn("thing()", out)
        self.assertIn("named", out)

    def test_no_kill_only_warns(self):
        script = 'import time\nprint("Test Case \'-[S t]\' started.", flush=True)\ntime.sleep(4)\nprint("done")\n'
        code, out, _ = watchdog(script, "--silence", "2", "--no-kill")
        self.assertEqual(code, 0)
        self.assertIn("-[S t]", out)
        self.assertIn("done", out)

    def test_child_ignoring_sigint_and_sigterm_is_killed_and_group_swept(self):
        script = ('import signal, time, os\n'
                  'signal.signal(signal.SIGINT, signal.SIG_IGN)\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\n'
                  'print("Test Case \'-[S t]\' started.", flush=True)\ntime.sleep(60)\n')
        code, out, took = watchdog(script, "--silence", "1", "--grace", "1")
        self.assertEqual(code, 124)
        self.assertLess(took, 15)


if __name__ == "__main__":
    unittest.main()
