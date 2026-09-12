import Foundation

enum ConversationLiveVoiceAction: Equatable, Sendable {
    case start
    case retry
    case mute
    case unmute
    case end
}

struct ConversationLiveVoiceControl: Equatable, Sendable {
    let action: ConversationLiveVoiceAction
    let label: String
    let systemImage: String
    let isEnabled: Bool
    let help: String
}

enum ConversationLiveVoiceControlPolicy {
    static func composerControls(
        presentation: LiveVoicePresentation,
        eligibility: VoiceStartEligibility
    ) -> [ConversationLiveVoiceControl] {
        presentation.blocksTyping
            ? activeControls(
                presentation: presentation,
                eligibility: eligibility
            )
            : [
                microphone(
                    presentation: presentation,
                    eligibility: eligibility
                ),
            ]
    }

    static func microphone(
        presentation: LiveVoicePresentation,
        eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        switch presentation.state {
        case .unavailable:
            return startControl(for: eligibility)
        case .idle:
            return startControl(for: eligibility)
        case .requestingPermission:
            return pendingMicrophoneControl(
                help: "Waiting for microphone permission."
            )
        case .connecting:
            return pendingMicrophoneControl(
                help: "Live Voice is connecting."
            )
        case let .listening(muted), let .speaking(muted):
            return muted ? unmuteControl() : muteControl()
        case .stopping:
            return pendingMicrophoneControl(
                help: "Live Voice is stopping."
            )
        case let .failed(failure):
            guard failure.retryGate == .allowed else {
                return retryControl(
                    enabled: false,
                    help: "Reconnect to Codex before starting Live Voice again."
                )
            }
            return retryControl(for: eligibility)
        }
    }

    static func activeControls(
        presentation: LiveVoicePresentation,
        eligibility: VoiceStartEligibility
    ) -> [ConversationLiveVoiceControl] {
        switch presentation.state {
        case .requestingPermission:
            return [
                pendingMicrophoneControl(
                    help: "Waiting for microphone permission."
                ),
                stopControl(enabled: true),
            ]
        case .connecting:
            return [
                pendingMicrophoneControl(
                    help: "Live Voice is connecting."
                ),
                stopControl(enabled: true),
            ]
        case let .listening(muted), let .speaking(muted):
            return [
                muted ? unmuteControl() : muteControl(),
                stopControl(enabled: true),
            ]
        case .stopping:
            return [
                pendingMicrophoneControl(
                    help: "Live Voice is stopping."
                ),
                stopControl(enabled: false),
            ]
        case .failed:
            return [
                microphone(
                    presentation: presentation,
                    eligibility: eligibility
                ),
            ]
        case .unavailable, .idle:
            return []
        }
    }

    private static func startControl(
        for eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        let result = eligibilityResult(
            eligibility,
            eligibleHelp: "Start a live voice conversation."
        )
        return startControl(enabled: result.isEnabled, help: result.help)
    }

    private static func startControl(enabled: Bool, help: String) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .start,
            label: "Start Voice",
            systemImage: "mic.fill",
            isEnabled: enabled,
            help: help
        )
    }

    private static func retryControl(
        for eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        let result = eligibilityResult(
            eligibility,
            eligibleHelp: "Retry the live voice connection."
        )
        return retryControl(enabled: result.isEnabled, help: result.help)
    }

    private static func retryControl(
        enabled: Bool,
        help: String
    ) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .retry,
            label: "Retry Voice",
            systemImage: "arrow.clockwise",
            isEnabled: enabled,
            help: help
        )
    }

    private static func eligibilityResult(
        _ eligibility: VoiceStartEligibility,
        eligibleHelp: String
    ) -> (isEnabled: Bool, help: String) {
        switch eligibility {
        case .eligible:
            (true, eligibleHelp)
        case let .unavailable(reason):
            (false, reason.message)
        case let .blocked(message):
            (false, message)
        }
    }

    private static func muteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .mute,
            label: "Mute",
            systemImage: "mic.slash.fill",
            isEnabled: true,
            help: "Mute your microphone."
        )
    }

    private static func unmuteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .unmute,
            label: "Unmute",
            systemImage: "mic.fill",
            isEnabled: true,
            help: "Unmute your microphone."
        )
    }

    private static func pendingMicrophoneControl(
        help: String
    ) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .mute,
            label: "Microphone",
            systemImage: "mic.fill",
            isEnabled: false,
            help: help
        )
    }

    private static func stopControl(enabled: Bool) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .end,
            label: "Stop Voice",
            systemImage: "stop.circle.fill",
            isEnabled: enabled,
            help: enabled ? "Stop the live voice conversation." : "Live Voice is stopping."
        )
    }
}
