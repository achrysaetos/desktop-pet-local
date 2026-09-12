import Foundation

enum LiveVoiceDisclosure {
    static let currentID = "codex-0.145.0-sqlite-v1"
}

enum LiveVoicePersona: String, Equatable, Sendable {
    case cove
    case maple
}

enum LiveVoiceAvailability: Equatable, Sendable {
    case available
    case unavailable(LiveVoiceUnavailableReason)
}

enum LiveVoiceUnavailableReason: Equatable, Sendable {
    case notConnected
    case unsupportedCodexVersion(expected: String, detected: String)
    case versionCheckUnavailable(expected: String)
    case launchVersionDisagreement(
        expected: String,
        preflight: String,
        initialized: String
    )

    var message: String {
        switch self {
        case .notConnected:
            "Connect to Codex to use Live Voice."
        case let .unsupportedCodexVersion(expected, detected):
            "Live Voice requires Codex \(expected); detected \(detected)."
        case let .versionCheckUnavailable(expected):
            "Live Voice requires a successful Codex \(expected) version check. Text mode is still available."
        case let .launchVersionDisagreement(expected, preflight, initialized):
            "Live Voice is disabled because Codex version checks disagreed (expected \(expected), preflight \(preflight), initialized \(initialized))."
        }
    }
}

enum VoiceRetryGate: Equatable, Sendable {
    case allowed
    case reconnectRequired
}

struct VoiceFailure: Equatable, Sendable {
    let message: String
    let retryGate: VoiceRetryGate
}

enum LiveVoiceEndReason: Equatable, Sendable {
    case user
    case selectionChange
    case disconnect
    case reconnect
    case systemSleep
    case sessionLock
    case mediaProcessTermination
    case applicationTermination
    case failure(VoiceFailure)
}

struct LiveVoiceCaption: Equatable, Sendable {
    let role: RealtimeTranscriptRole
    let text: String
    let isFinal: Bool
    let wasTruncated: Bool
    let revision: UInt64
}

struct LiveVoicePresentation: Equatable, Sendable {
    let state: LiveVoiceState
    let userCaption: LiveVoiceCaption?
    let assistantCaption: LiveVoiceCaption?

    var blocksTyping: Bool {
        switch state {
        case .requestingPermission, .connecting, .listening, .speaking, .stopping:
            true
        case .unavailable, .idle, .failed:
            false
        }
    }

    var assistantIsSpeaking: Bool {
        if case .speaking = state { return true }
        return false
    }

    var canRetry: Bool {
        guard case let .failed(failure) = state else { return false }
        return failure.retryGate == .allowed
    }
}

enum LiveVoiceState: Equatable, Sendable {
    case unavailable(LiveVoiceUnavailableReason)
    case idle
    case requestingPermission
    case connecting
    case listening(muted: Bool)
    case speaking(muted: Bool)
    case stopping
    case failed(VoiceFailure)

    var isTranscriptActive: Bool {
        switch self {
        case .listening, .speaking:
            true
        case .unavailable, .idle, .requestingPermission, .connecting,
            .stopping, .failed:
            false
        }
    }
}

enum VoiceStartEligibility: Equatable, Sendable {
    case eligible(threadID: String)
    case unavailable(LiveVoiceUnavailableReason)
    case blocked(String)
}

protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession
}

protocol LiveVoiceRemoteSession: Sendable {
    func waitUntilStarted() async throws
    func admitStop() async throws
}

protocol LiveVoiceSleeping: Sendable {
    func sleep(for duration: Duration) async throws
}

struct ContinuousLiveVoiceSleeper: LiveVoiceSleeping {
    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

enum RealtimeRequestError: Error, Equatable, LocalizedError, Sendable {
    case unavailable
    case offerSDPTooLarge(maximumBytes: Int)
    case invalidStartResponse

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Live Voice is unavailable."
        case let .offerSDPTooLarge(maximumBytes):
            "Live Voice offer SDP exceeds \(maximumBytes) bytes."
        case .invalidStartResponse:
            "Codex returned an invalid realtime start response."
        }
    }
}
