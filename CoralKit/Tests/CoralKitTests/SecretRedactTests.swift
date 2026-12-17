import CoralKit
import Foundation
import Testing

@Suite("SecretRedact and ProjectRoot")
struct SecretRedactTests {
    @Test("Redacts known token prefixes across vendors")
    func redactsVendorTokens() {
        // Deliberate fake fixtures matching common token formats.
        let samples: [(label: String, input: String, expected: String)] = [
            ("Anthropic", "my key is sk-ant-abcdef123456 ok", "my key is … ok"),
            ("OpenAI", "use sk-proj-AbCdEf1234567890XyZ", "use …"),
            ("GitHub PAT", "token ghp_1234567890abcdefABCDEF", "token …"),
            ("GitHub fine-grained", "pat github_pat_11ABCDEF0123456789_xyz", "pat …"),
            ("GitLab", "glpat-1234567890abcdefghij", "…"),
            ("Google", "AIzaSyA1234567890abcdefghijklmnopqrs", "…"),
            ("xAI", "xai-1234567890abcdefghijklmn", "…"),
            ("AWS key ID", "AKIAIOSFODNN7EXAMPLE", "…"),
            ("Stripe", "sk_test_51AbCdEfGhIjKlMnOp", "…"),
            ("Supabase", "sbp_0123456789abcdef01234567", "…"),
            ("Slack", "xoxb-123456-abcdef", "…"),
            ("npm", "npm_1234567890abcdefghijklmnopqrstuv", "…"),
            ("HuggingFace", "hf_1234567890abcdefghijklmnopqrstuv", "…"),
            ("JWT", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c", "…"),
            ("Private key", "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----", "…"),
        ]
        for sample in samples {
            #expect(SecretRedact.redact(sample.input) == sample.expected, "Failed on \(sample.label)")
            #expect(SecretRedact.containsSecret(sample.input), "containsSecret false on \(sample.label)")
        }
    }

    @Test("Redacts env vars, JSON/YAML keys, headers, CLI flags, and URL passwords while preserving variable names")
    func redactsAssignmentsAndHeaders() {
        #expect(SecretRedact.redact("STRIPE_SECRET_KEY=hunter2_val") == "STRIPE_SECRET_KEY=…")
        #expect(SecretRedact.redact(#"API_TOKEN="my-quoted-token" next"#) == "API_TOKEN=… next")
        #expect(SecretRedact.redact("Authorization: Bearer tok_987654321") == "Authorization: Bearer …")
        #expect(SecretRedact.redact("Authorization: Bearer my_lowercase_secret_token") == "Authorization: Bearer …")
        #expect(SecretRedact.redact("Authorization: Basic dXNlcjpwYXNzd29yZA==") == "Authorization: Basic …")
        #expect(SecretRedact.redact("curl --api-key supersecret123 https://example.com") == "curl --api-key … https://example.com")
        #expect(SecretRedact.redact(#"cli --token "secret123" --password "correct horse""#) == "cli --token … --password …")
        #expect(SecretRedact.redact(#"{"password": "MyPassword123!", "api_key": "9f8e7d6c5b4a3f2e1d0c9b8a7f6e5d4c"}"#)
                == #"{"password": …, "api_key": …}"#)
        #expect(SecretRedact.redact("password: correct-horse-battery-staple") == "password: …")
        #expect(SecretRedact.redact(#"api_key: "s3cr3t-value""#) == "api_key: …")
        #expect(SecretRedact.redact("-----BEGIN PGP PRIVATE KEY BLOCK-----\nabc\n-----END PGP PRIVATE KEY BLOCK-----") == "…")
        #expect(SecretRedact.redact("postgres://admin:s3cr3tPass@db.internal:5432/app") == "postgres://admin:…@db.internal:5432/app")
    }

    @Test("Leaves ordinary prose, PWD paths, basic prose, git SHAs, file paths, and low-entropy test strings untouched")
    func preservesNonSecrets() {
        let safe = [
            "Prices are integer cents; floats broke rounding.",
            "Landed in commit 1df2d7e3abcdef0123456789abcdef0123456789 on main.",
            "07" + String(repeating: "x", count: 120),
            "/Users/maya/projects/my-long-feature-branch-directory/Package.swift",
            "The token bucket refreshes every 60 seconds with basic arithmetic.",
            "Run basic postgres16 and basic base64url checks.",
            "PWD=/Users/maya/repo OLDPWD=/Users/maya",
            #"{"password": null, "token": "short"}"#,
        ]
        for line in safe {
            #expect(SecretRedact.redact(line) == line, "Unexpectedly redacted: \(line)")
            #expect(!SecretRedact.containsSecret(line))
        }
    }

    @Test("Resolves git repository roots and verifies real worktree back-pointers on disk")
    func resolvesProjectRoot() throws {
        let files: Set<String> = [
            "/work/repo/.git",
            "/work/wt-step1/.git",
        ]
        let contents: [String: String] = [
            "/work/wt-step1/.git": "gitdir: /work/repo/.git/worktrees/wt-step1\n",
        ]
        let root1 = ProjectRoot.resolve(
            for: "/work/repo/Sources/App",
            fileExists: { files.contains($0) },
            readFile: { contents[$0] }
        )
        #expect(root1 == "/work/repo")

        let root2 = ProjectRoot.resolve(
            for: "/work/wt-step1/api/routes",
            fileExists: { files.contains($0) },
            readFile: { contents[$0] }
        )
        #expect(root2 == "/work/repo")

        // Real filesystem test: valid back-pointer resolves to main repo; spoofed worktree pointer stays isolated.
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("projroot-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let mainRepo = base.appendingPathComponent("main-repo", isDirectory: true)
        let realWT = base.appendingPathComponent("real-wt", isDirectory: true)
        let spoofWT = base.appendingPathComponent("spoof-wt", isDirectory: true)
        let wtGitDir = mainRepo.appendingPathComponent(".git/worktrees/real-wt", isDirectory: true)
        for dir in [wtGitDir, realWT, spoofWT] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("gitdir: \(wtGitDir.path)\n".utf8).write(to: realWT.appendingPathComponent(".git"))
        try Data("\(realWT.appendingPathComponent(".git").path)\n".utf8).write(to: wtGitDir.appendingPathComponent("gitdir"))
        #expect(ProjectRoot.resolve(for: realWT.path) == mainRepo.standardizedFileURL.path
                || URL(fileURLWithPath: ProjectRoot.resolve(for: realWT.path)).resolvingSymlinksInPath() == mainRepo.resolvingSymlinksInPath())

        // Spoofed worktree pointing at mainRepo without a matching back-pointer must NOT resolve to mainRepo.
        try Data("gitdir: \(wtGitDir.path)\n".utf8).write(to: spoofWT.appendingPathComponent(".git"))
        #expect(ProjectRoot.resolve(for: spoofWT.path) == spoofWT.path)
    }
}
