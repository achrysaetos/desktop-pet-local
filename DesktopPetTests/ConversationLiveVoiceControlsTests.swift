import XCTest
@testable import DesktopPet

@MainActor
final class ConversationLiveVoiceControlsTests: XCTestCase {
    func testMicrophoneControlsCoverEveryLiveVoiceState() {
        XCTAssertEqual(
            microphone(.idle),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: true,
                help: "Start a live voice conversation."
            )
        )

        XCTAssertEqual(
            microphone(
                .unavailable(.notConnected),
                eligibility: .unavailable(.notConnected)
            ),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: false,
                help: "Connect to Codex to use Live Voice."
            )
        )

        let blockedCases: [(VoiceStartEligibility, String)] = [
            (.blocked("Choose a task before starting Live Voice."), "Choose a task before starting Live Voice."),
            (.blocked("Wait for the active task to finish before starting Live Voice."), "Wait for the active task to finish before starting Live Voice."),
            (.blocked("Wait for the task switch to finish before starting Live Voice."), "Wait for the task switch to finish before starting Live Voice."),
            (.blocked("Wait for Desktop Pet to finish preparing before starting Live Voice."), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
        ]
        for (eligibility, help) in blockedCases {
            let control = microphone(.idle, eligibility: eligibility)
            XCTAssertEqual(control.help, help)
            XCTAssertFalse(control.isEnabled)
        }

        XCTAssertEqual(
            microphone(.listening(muted: false)).label,
            "Mute"
        )
        XCTAssertEqual(
            microphone(.speaking(muted: true)).label,
            "Unmute"
        )
    }

    func testComposerControlsReplaceSendCompanionWithMicrophoneAndStopDuringVoice() {
        XCTAssertEqual(
            composerControls(.idle).map(\.action),
            [.start]
        )
        XCTAssertEqual(
            composerControls(.requestingPermission).map(\.action),
            [.mute, .end]
        )
        XCTAssertEqual(
            composerControls(.connecting).map(\.action),
            [.mute, .end]
        )
        XCTAssertEqual(
            composerControls(.listening(muted: false)).map(\.action),
            [.mute, .end]
        )
        XCTAssertEqual(
            composerControls(.speaking(muted: true)).map(\.action),
            [.unmute, .end]
        )
        XCTAssertEqual(
            composerControls(.stopping).map(\.action),
            [.mute, .end]
        )

        XCTAssertFalse(composerControls(.requestingPermission)[0].isEnabled)
        XCTAssertTrue(composerControls(.requestingPermission)[1].isEnabled)
        XCTAssertFalse(composerControls(.stopping)[0].isEnabled)
        XCTAssertFalse(composerControls(.stopping)[1].isEnabled)
    }

    func testFailedVoiceReturnsToSendAndRetryControls() {
        let failed = LiveVoiceState.failed(
            VoiceFailure(
                message: "private failure",
                retryGate: .allowed
            )
        )
        let controls = composerControls(failed)

        XCTAssertEqual(controls.map(\.action), [.retry])
        XCTAssertEqual(controls.map(\.label), ["Retry Voice"])
        XCTAssertTrue(controls[0].isEnabled)
    }

    func testDisabledRetryUsesTheSameContextualGateHelpAsStartVoice() {
        let retry = LiveVoiceState.failed(
            VoiceFailure(message: "Closed", retryGate: .allowed)
        )
        let cases: [(VoiceStartEligibility, String)] = [
            (.unavailable(.notConnected), "Connect to Codex to use Live Voice."),
            (.blocked("Choose a task before starting Live Voice."), "Choose a task before starting Live Voice."),
            (.blocked("Wait for the task switch to finish before starting Live Voice."), "Wait for the task switch to finish before starting Live Voice."),
            (.blocked("Wait for Desktop Pet to finish preparing before starting Live Voice."), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
            (.blocked("Wait for the active task to finish before starting Live Voice."), "Wait for the active task to finish before starting Live Voice."),
        ]

        for (eligibility, help) in cases {
            let microphone = microphone(retry, eligibility: eligibility)
            XCTAssertEqual(microphone.action, .retry)
            XCTAssertFalse(microphone.isEnabled)
            XCTAssertEqual(microphone.help, help)

            let retryButton = try! XCTUnwrap(
                composerControls(retry, eligibility: eligibility).first
            )
            XCTAssertEqual(retryButton, microphone)
        }
    }

    func testFailedVoiceProjectionShowsSanitizedErrorAndSafeRetry() {
        let presentation = LiveVoicePresentation(
            state: .failed(
                VoiceFailure(message: "Connection closed safely.", retryGate: .allowed)
            ),
            userCaption: nil,
            assistantCaption: nil
        )
        let controls = ConversationLiveVoiceControlPolicy.composerControls(
            presentation: presentation,
            eligibility: .eligible(threadID: "thread-1")
        )

        XCTAssertEqual(controls.map(\.action), [.retry])
        XCTAssertTrue(controls[0].isEnabled)
    }

    func testFailureProjectionKeepsOnlyOneRetryOwner() {
        let allowed = LiveVoiceState.failed(
            VoiceFailure(
                message: String(repeating: "line\n", count: 2_000),
                retryGate: .allowed
            )
        )
        let reconnect = LiveVoiceState.failed(
            VoiceFailure(
                message: String(repeating: "line\n", count: 2_000),
                retryGate: .reconnectRequired
            )
        )

        XCTAssertEqual(composerControls(allowed).map(\.action), [.retry])

        XCTAssertEqual(composerControls(reconnect).map(\.action), [.retry])
        XCTAssertEqual(
            microphone(
                reconnect,
                eligibility: .blocked(
                    "Reconnect to Codex before starting Live Voice again."
                )
            ),
            ConversationLiveVoiceControl(
                action: .retry,
                label: "Retry Voice",
                systemImage: "arrow.clockwise",
                isEnabled: false,
                help: "Reconnect to Codex before starting Live Voice again."
            )
        )
    }

    private func presentation(
        _ state: LiveVoiceState,
        userCaption: LiveVoiceCaption? = nil,
        assistantCaption: LiveVoiceCaption? = nil
    ) -> LiveVoicePresentation {
        LiveVoicePresentation(
            state: state,
            userCaption: userCaption,
            assistantCaption: assistantCaption
        )
    }

    private func microphone(
        _ state: LiveVoiceState,
        eligibility: VoiceStartEligibility = .eligible(threadID: "thread-1")
    ) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControlPolicy.microphone(
            presentation: presentation(state),
            eligibility: eligibility
        )
    }

    private func composerControls(
        _ state: LiveVoiceState,
        eligibility: VoiceStartEligibility = .eligible(
            threadID: "thread-1"
        )
    ) -> [ConversationLiveVoiceControl] {
        ConversationLiveVoiceControlPolicy.composerControls(
            presentation: presentation(state),
            eligibility: eligibility
        )
    }
}
