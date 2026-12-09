import XCTest
@testable import CoralTerminal

/// T2.11 (Figma K4): a pasted Git link is checked strictly before it is typed into the shell as `git clone`.
final class GitLinkTests: XCTestCase {
    private func link(_ text: String) -> GitLink? { try? GitLink.parse(text).get() }

    func testHttpsSshAndShortLinksParse() {
        XCTAssertEqual(link("https://github.com/maya-dev/web-app.git"),
                       GitLink(url: "https://github.com/maya-dev/web-app.git", name: "web-app",
                               shown: "maya-dev/web-app"))
        XCTAssertEqual(link("  https://github.com/maya-dev/web-app/  ")?.url,
                       "https://github.com/maya-dev/web-app", "trimmed, the end slash dropped")
        XCTAssertEqual(link("https://gitlab.com/group/sub/app")?.shown, "sub/app")
        XCTAssertEqual(link("git@github.com:maya-dev/web-app.git")?.name, "web-app")
        XCTAssertEqual(link("ssh://git@github.com:22/maya-dev/x.y")?.name, "x.y")
        XCTAssertEqual(link("maya-dev/web-app")?.url, "https://github.com/maya-dev/web-app.git")
    }

    func testAnythingThatCouldRunInTheShellIsRefused() {
        for bad in ["https://github.com/a/b;rm -rf ~", "https://github.com/a/b'x", "https://github.com/a/$(id)",
                    "https://github.com/a/b`id`", "https://github.com/a/b c", "https://github.com/a/b?x=1",
                    "https://github.com/a/b#x", "https://github.com/a/../..", "https://github.com/a/-b",
                    "https://github.com/a/.git", "file:///etc", "ext::sh -c id", "http://github.com/a/b",
                    "--upload-pack=x/y", "-oProxyCommand@host:a/b", "ssh://-x@host/a/b", "a/b\nc", "https://github.com/a", "", String(repeating: "a/", count: 300)] {
            XCTAssertNil(link(bad), bad)
        }
    }

    func testALoginInTheLinkIsNamed() {
        XCTAssertEqual(try? GitLink.parse("https://token@github.com/a/b").get(), nil)
        if case .failure(let problem) = GitLink.parse("https://ghp_x@github.com/a/b") {
            XCTAssertEqual(problem, .hasLogin)
        } else {
            XCTFail("a login in an https link is refused")
        }
    }

    func testTheCommandQuotesBothParts() {
        XCTAssertEqual(link("maya-dev/web-app")?.command,
                       "git clone -- 'https://github.com/maya-dev/web-app.git' 'web-app'")
    }

    func testFolderNames() {
        XCTAssertTrue(GitLink.isFolderName("web-app"))
        XCTAssertTrue(GitLink.isFolderName("my.app_2-x"))
        XCTAssertFalse(GitLink.isFolderName(".."))
        XCTAssertFalse(GitLink.isFolderName("-x"))
        XCTAssertFalse(GitLink.isFolderName("a b"))
        XCTAssertFalse(GitLink.isFolderName("ünï"))
    }
}
