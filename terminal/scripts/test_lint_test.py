import importlib.util
import os
import unittest

spec = importlib.util.spec_from_file_location("lint", os.path.join(os.path.dirname(os.path.abspath(__file__)), "test-lint.py"))
lint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lint)


def rules(src):
    return [h[2] for h in lint.lint_text("T.swift", src)]


def body(*lines):
    return "final class T: XCTestCase {\n    func testX() throws {\n" + "\n".join("        " + l for l in lines) + "\n    }\n}\n"


class LintTests(unittest.TestCase):
    def test_sleep_then_assert_hits(self):
        self.assertEqual(rules(body("usleep(300_000)", "XCTAssertEqual(a, b)")), ["sleep-then-assert"])
        self.assertEqual(rules(body("try await Task.sleep(for: .milliseconds(50))", "XCTAssertTrue(x)")), ["sleep-then-assert"])
        self.assertEqual(rules(body("Thread.sleep(forTimeInterval: 0.3)", "#expect(x)")), ["sleep-then-assert"])
        # An await that isn't a wait (reading a value) doesn't stand in for one.
        self.assertEqual(rules(body("try await Task.sleep(for: .milliseconds(100))", "let rows = try await db.rows()",
                                    "XCTAssertEqual(rows.count, 1)")), ["sleep-then-assert"])

    def test_polling_loop_does_not_hit(self):
        self.assertEqual(rules(body("while !done, Date() < deadline {", "    usleep(20_000)", "}", "XCTAssertTrue(done)")), [])
        self.assertEqual(rules(body("for _ in 0..<100 where !ready { usleep(30_000) }", "XCTAssertTrue(ready)")), [])
        self.assertEqual(rules(body("repeat {", "    usleep(10_000)", "} while !ok", "XCTAssertTrue(ok)")), [])

    def test_wait_between_sleep_and_assert_does_not_hit(self):
        self.assertEqual(rules(body("usleep(1000)", "waitUntil(\"x\") { ready }", "XCTAssertTrue(ready)")), [])

    def test_sleep_in_other_function_does_not_hit(self):
        src = "class T {\n func a() {\n  usleep(1)\n }\n func b() {\n  XCTAssertTrue(x)\n }\n}\n"
        self.assertEqual(rules(src), [])

    def test_sleep_inside_a_string_or_comment_does_not_hit(self):
        self.assertEqual(rules(body('let s = "usleep(5)"', "XCTAssertTrue(x)", "// usleep(5)", "XCTAssertTrue(y)")), [])

    def test_duration_assert(self):
        self.assertEqual(rules(body("XCTAssertLessThan(Date().timeIntervalSince(start), 2)")), ["duration-assert"])
        self.assertEqual(rules(body("XCTAssertLessThan(run.elapsed, 1)")), ["duration-assert"])
        self.assertEqual(rules(body("XCTAssertEqual(info.startedAt, Date().timeIntervalSince1970, accuracy: 60)")), [])
        self.assertEqual(rules(body("XCTAssertEqual(fade?.duration, 0.2)")), [])

    def test_fixed_port(self):
        self.assertEqual(rules(body('let url = "http://localhost:3000/x"')), ["fixed-port"])
        self.assertEqual(rules(body("addr.sin_port = htons(8080)")), ["fixed-port"])
        self.assertEqual(rules(body("addr.sin_port = htons(0)")), [])
        self.assertEqual(rules(body("let l = NWListener(using: .tcp, on: 8080)", "let p = Port(port: 8080)")), ["fixed-port"])
        # plain data, no networking nearby
        self.assertEqual(rules(body("let r = ServerRecord(port: 3000)")), [])

    def test_live_host(self):
        self.assertEqual(rules(body("let p = HostSocket.defaultPath()")), ["live-host"])
        self.assertEqual(rules(body("let p = HostSocket.runFolder()")), ["live-host"])
        self.assertEqual(rules(body("let p = HostSocket.runFolder(home: home)")), [])
        self.assertEqual(rules(body("let f = AgentGuard.appSupportFolder")), ["live-host"])
        self.assertEqual(rules(body("let h = NSHomeDirectory()")), ["live-host"])
        self.assertEqual(rules(body("XCTAssertFalse(home.hasPrefix(NSHomeDirectory()))")), [])
        self.assertEqual(rules(body('let r = try await URLSession.shared.data(from: URL(string: "https://api.github.com/x")!)')), ["live-host"])
        self.assertEqual(rules(body('let r = URLRequest(url: URL(string: "https://example.com/x")!)')), [])
        self.assertEqual(rules(body('let json = "{\\"url\\": \\"https://mcp.linear.app/mcp\\"}"')), [])

    def test_exemption_same_line_and_line_above(self):
        self.assertEqual(rules(body("let p = HostSocket.defaultPath() // lint: allow live-host: only builds the string")), [])
        self.assertEqual(rules(body("// lint: allow live-host: only builds the string", "let p = HostSocket.defaultPath()")), [])
        self.assertEqual(rules(body("usleep(10)", "XCTAssertTrue(x) // lint: allow sleep-then-assert: x")), ["sleep-then-assert"])  # reported on the sleep line
        self.assertEqual(rules(body("// lint: allow sleep-then-assert: nothing must happen", "usleep(10)", "XCTAssertTrue(x)")), [])

    def test_exemption_needs_a_reason_and_the_right_rule(self):
        self.assertEqual(sorted(rules(body("let p = HostSocket.defaultPath() // lint: allow live-host"))), ["bad-exemption", "live-host"])
        self.assertEqual(sorted(rules(body("let p = HostSocket.defaultPath() // lint: allow live-host:"))), ["bad-exemption", "live-host"])
        self.assertEqual(rules(body("let p = HostSocket.defaultPath() // lint: allow fixed-port: wrong rule")), ["live-host"])

    def test_exit_codes(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            ok = os.path.join(d, "Ok.swift")
            bad = os.path.join(d, "Bad.swift")
            with open(ok, "w") as f:
                f.write(body("XCTAssertTrue(true)"))
            with open(bad, "w") as f:
                f.write(body("let p = HostSocket.defaultPath()"))
            self.assertEqual(lint.main([ok]), 0)
            self.assertEqual(lint.main([bad]), 1)


if __name__ == "__main__":
    unittest.main()
