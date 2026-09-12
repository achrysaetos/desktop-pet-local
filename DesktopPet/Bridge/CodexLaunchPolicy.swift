import Foundation

enum CodexVersionPreflight: Equatable, Sendable {
    case verified
    case unsupported(version: String?)
    case unavailable
}

enum CodexLaunchMode: Equatable, Sendable {
    case textOnly
    case realtimeV3
}

struct RPCTransportStartInfo: Equatable, Sendable {
    let launchMode: CodexLaunchMode
    let preflight: CodexVersionPreflight
}

enum CodexVersionPolicy {
    static let verifiedVersion = "0.145.0"
    static let maximumEnvelopeBytes = 1024

    private static let versionPattern =
        #"[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?(?:\+[A-Za-z0-9.-]+)?"#

    static func preflightVersion(in value: String) -> String? {
        capture(
            pattern: #"^codex-cli ("# + versionPattern + #")$"#,
            in: value
        )
    }

    static func userAgentVersion(in value: String) -> String? {
        return capture(
            pattern: #"^[A-Za-z0-9._-]{1,128}/("#
                + versionPattern
                + #")(?: [\x20-\x7E]*)?$"#,
            in: value
        )
    }

    static func isExactVerifiedRelease(_ value: String?) -> Bool {
        value == verifiedVersion
    }

    private static func capture(pattern: String, in value: String) -> String? {
        guard value.lengthOfBytes(using: .utf8) <= maximumEnvelopeBytes else {
            return nil
        }
        let envelope = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(envelope.startIndex..., in: envelope)
        guard
            let match = expression.firstMatch(in: envelope, range: range),
            match.range == range,
            let versionRange = Range(match.range(at: 1), in: envelope)
        else { return nil }
        return String(envelope[versionRange])
    }
}

struct CodexLaunchSelection: Equatable, Sendable {
    let arguments: [String]
    let environment: [String: String]
    let startInfo: RPCTransportStartInfo
}

enum CodexLaunchPolicy {
    static func select(
        preflight: CodexVersionPreflight,
        environment: [String: String]
    ) -> CodexLaunchSelection {
        let startInfo: RPCTransportStartInfo
        let arguments: [String]
        var selectedEnvironment = environment

        switch preflight {
        case .verified:
            arguments = ["--enable", "realtime_conversation", "app-server", "--stdio"]
            selectedEnvironment["RUST_LOG"] = "warn"
            startInfo = RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: preflight
            )
        case .unsupported, .unavailable:
            arguments = ["app-server", "--stdio"]
            startInfo = RPCTransportStartInfo(
                launchMode: .textOnly,
                preflight: preflight
            )
        }

        return CodexLaunchSelection(
            arguments: arguments,
            environment: selectedEnvironment,
            startInfo: startInfo
        )
    }
}

enum CodexVersionProbe {
    static func run(
        executableURL: URL,
        environment: [String: String],
        timeout: Duration = .seconds(5)
    ) async throws -> CodexVersionPreflight {
        let output: Subprocess.Output
        do {
            output = try await Subprocess.run(
                executableURL: executableURL,
                arguments: ["--version"],
                environment: environment,
                timeout: timeout
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unavailable
        }

        guard output.status == 0 else { return .unavailable }
        guard let value = String(data: output.stdout, encoding: .utf8) else {
            return .unsupported(version: nil)
        }
        guard let version = CodexVersionPolicy.preflightVersion(in: value) else {
            return .unsupported(version: nil)
        }
        return CodexVersionPolicy.isExactVerifiedRelease(version)
            ? .verified
            : .unsupported(version: version)
    }
}
