import XCTest
@testable import DesktopPet

final class CodexLaunchPolicyTests: XCTestCase {
    func testUserAgentParserExtractsVersionFromCodexInitializeResponse() {
        XCTAssertEqual(
            CodexVersionPolicy.userAgentVersion(
                in: "macos_pet/0.145.0 (Mac OS 27.0.0; arm64) ghostty/1.2.3 (macos_pet; 0.1.0)"
            ),
            "0.145.0"
        )
    }

    func testAnchoredVersionParsersPreserveSuffixesWithoutScanningArbitraryText() {
        XCTAssertEqual(
            CodexVersionPolicy.preflightVersion(in: "codex-cli 0.145.0\n"),
            "0.145.0"
        )
        XCTAssertEqual(
            CodexVersionPolicy.userAgentVersion(
                in: "codex-app-server/0.145.0-alpha.1"
            ),
            "0.145.0-alpha.1"
        )
        XCTAssertEqual(
            CodexVersionPolicy.userAgentVersion(
                in: "codex-app-server/0.145.0+local"
            ),
            "0.145.0+local"
        )
        XCTAssertNil(
            CodexVersionPolicy.preflightVersion(
                in: "warning 0.145.0\ncodex-cli 0.144.4"
            )
        )
        XCTAssertNil(CodexVersionPolicy.userAgentVersion(in: "prefix 0.145.0 suffix"))
        XCTAssertNil(
            CodexVersionPolicy.userAgentVersion(
                in: "codex-app-server/0.145.0+" + String(repeating: "a", count: 1_024)
            )
        )
        XCTAssertNil(
            CodexVersionPolicy.userAgentVersion(
                in: "codex-app-server/0.145.0 (" + String(repeating: "é", count: 300) + ")"
            )
        )
    }

    func testOnlyExactStableVerifiedReleasePassesVoiceGate() {
        for rejected in [
            nil, "0.144.4", "0.146.0", "0.145.0-alpha",
            "0.145.0-dev", "0.145.0+local",
        ] {
            XCTAssertFalse(CodexVersionPolicy.isExactVerifiedRelease(rejected))
        }
        XCTAssertTrue(CodexVersionPolicy.isExactVerifiedRelease("0.145.0"))
    }

    func testVerifiedPreflightSelectsFlagBeforeSubcommandAndWarnLogFilter() {
        let selection = CodexLaunchPolicy.select(
            preflight: .verified,
            environment: ["PATH": "/bin", "RUST_LOG": "trace"]
        )
        XCTAssertEqual(
            selection.arguments,
            ["--enable", "realtime_conversation", "app-server", "--stdio"]
        )
        XCTAssertEqual(selection.environment["RUST_LOG"], "warn")
        XCTAssertEqual(selection.startInfo.launchMode, .realtimeV3)
    }

    func testEveryNonverifiedPreflightPreservesTextLaunchAndEnvironment() {
        for result in [
            CodexVersionPreflight.unsupported(version: "0.144.4"),
            .unsupported(version: nil),
            .unavailable,
        ] {
            let selection = CodexLaunchPolicy.select(
                preflight: result,
                environment: ["RUST_LOG": "debug"]
            )
            XCTAssertEqual(selection.arguments, ["app-server", "--stdio"])
            XCTAssertEqual(selection.environment["RUST_LOG"], "debug")
            XCTAssertEqual(selection.startInfo.launchMode, .textOnly)
        }
    }

    func testVersionProbeClassifiesStablePrereleaseMalformedAndNonzeroOutput() async throws {
        let stable = try LaunchPolicyExecutable(body: "#!/bin/sh\nprintf 'codex-cli 0.145.0\\n'\n")
        let prerelease = try LaunchPolicyExecutable(body: "#!/bin/sh\nprintf 'codex-cli 0.145.0-alpha.1\\n'\n")
        let malformed = try LaunchPolicyExecutable(body: "#!/bin/sh\nprintf 'warning: codex-cli 0.145.0\\n'\n")
        let nonzero = try LaunchPolicyExecutable(body: "#!/bin/sh\nprintf 'codex-cli 0.145.0\\n'\nexit 1\n")
        defer {
            stable.remove()
            prerelease.remove()
            malformed.remove()
            nonzero.remove()
        }

        let environment = ProcessInfo.processInfo.environment
        let stableResult = try await CodexVersionProbe.run(
            executableURL: stable.url,
            environment: environment
        )
        let prereleaseResult = try await CodexVersionProbe.run(
            executableURL: prerelease.url,
            environment: environment
        )
        let malformedResult = try await CodexVersionProbe.run(
            executableURL: malformed.url,
            environment: environment
        )
        let nonzeroResult = try await CodexVersionProbe.run(
            executableURL: nonzero.url,
            environment: environment
        )

        XCTAssertEqual(stableResult, .verified)
        XCTAssertEqual(prereleaseResult, .unsupported(version: "0.145.0-alpha.1"))
        XCTAssertEqual(malformedResult, .unsupported(version: nil))
        XCTAssertEqual(nonzeroResult, .unavailable)
    }

    func testVersionProbeClassifiesBuildSuffixAndMalformedUTF8Output() async throws {
        let build = try LaunchPolicyExecutable(
            body: "#!/bin/sh\nprintf 'codex-cli 0.145.0+local\\n'\n"
        )
        let invalidUTF8 = try LaunchPolicyExecutable(
            body: "#!/bin/sh\nprintf '\\377'\n"
        )
        defer {
            build.remove()
            invalidUTF8.remove()
        }

        let environment = ProcessInfo.processInfo.environment
        let buildResult = try await CodexVersionProbe.run(
            executableURL: build.url,
            environment: environment
        )
        let invalidUTF8Result = try await CodexVersionProbe.run(
            executableURL: invalidUTF8.url,
            environment: environment
        )

        XCTAssertEqual(buildResult, .unsupported(version: "0.145.0+local"))
        XCTAssertEqual(invalidUTF8Result, .unsupported(version: nil))
    }

    func testVersionProbeUsesInjectedTimeoutAndRethrowsCancellation() async throws {
        let sleeping = try LaunchPolicyExecutable(body: "#!/bin/sh\n/bin/sleep 10\n")
        defer { sleeping.remove() }
        let environment = ProcessInfo.processInfo.environment

        let timeoutResult = try await CodexVersionProbe.run(
            executableURL: sleeping.url,
            environment: environment,
            timeout: .milliseconds(10)
        )
        XCTAssertEqual(timeoutResult, .unavailable)

        let probe = Task {
            try await CodexVersionProbe.run(
                executableURL: sleeping.url,
                environment: environment,
                timeout: .seconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(10))
        probe.cancel()
        do {
            _ = try await probe.value
            XCTFail("Expected cancellation to propagate")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private struct LaunchPolicyExecutable {
    let url: URL

    init(body: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-version-test-\(UUID().uuidString)")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
