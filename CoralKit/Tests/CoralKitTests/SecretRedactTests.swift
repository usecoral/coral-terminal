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

    @Test("Redacts env vars, headers, CLI flags, and URL passwords while preserving variable names")
    func redactsAssignmentsAndHeaders() {
        #expect(SecretRedact.redact("STRIPE_SECRET_KEY=hunter2_val") == "STRIPE_SECRET_KEY=…")
        #expect(SecretRedact.redact(#"API_TOKEN="my-quoted-token" next"#) == "API_TOKEN=… next")
        #expect(SecretRedact.redact("Authorization: Bearer tok_987654321") == "Authorization: Bearer …")
        #expect(SecretRedact.redact("curl --api-key supersecret123 https://example.com") == "curl --api-key … https://example.com")
        #expect(SecretRedact.redact("postgres://admin:s3cr3tPass@db.internal:5432/app") == "postgres://admin:…@db.internal:5432/app")
    }

    @Test("Leaves ordinary prose, git SHAs, file paths, and low-entropy test strings untouched")
    func preservesNonSecrets() {
        let safe = [
            "Prices are integer cents; floats broke rounding.",
            "Landed in commit 1df2d7e3abcdef0123456789abcdef0123456789 on main.",
            "07" + String(repeating: "x", count: 120),
            "/Users/maya/projects/my-long-feature-branch-directory/Package.swift",
            "The token bucket refreshes every 60 seconds with basic arithmetic.",
        ]
        for line in safe {
            #expect(SecretRedact.redact(line) == line, "Unexpectedly redacted: \(line)")
            #expect(!SecretRedact.containsSecret(line))
        }
    }

    @Test("Resolves git repository roots and linked worktrees")
    func resolvesProjectRoot() {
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
    }
}
