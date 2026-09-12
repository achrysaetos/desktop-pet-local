import XCTest
@testable import DesktopPet

final class ConversationVoiceProjectionTests: XCTestCase {
    func testVoiceLifecycleStatesNeverProduceComposerStatusText() {
        let states: [LiveVoiceState] = [
            .requestingPermission,
            .connecting,
            .listening(muted: false),
            .listening(muted: true),
            .speaking(muted: false),
            .speaking(muted: true),
            .stopping,
        ]

        for (offset, state) in states.enumerated() {
            var projection = ConversationVoiceProjection()

            XCTAssertNil(
                projection.consume(
                    presentation(state),
                    now: Date(
                        timeIntervalSinceReferenceDate:
                            60_000 + Double(offset)
                    )
                )
            )
            XCTAssertEqual(
                projection.composer,
                .voice(text: ""),
                String(describing: state)
            )
        }
    }

    func testProjectsAlternatingVoiceTurnsIntoComposerAndStableReplyUpdates() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 10_000)

        XCTAssertNil(
            projection.consume(presentation(.requestingPermission), now: start)
        )
        XCTAssertEqual(projection.composer, .voice(text: ""))

        let userDelta = caption(.user, "Can you", revision: 1)
        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: userDelta
                ),
                now: start.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Can you")
        )

        let assistantDelta = caption(.assistant, "Yes", revision: 1)
        let firstReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(
                        .user,
                        "Can you help?",
                        isFinal: true,
                        revision: 2
                    ),
                    assistant: assistantDelta
                ),
                now: start.addingTimeInterval(2)
            )
        )
        XCTAssertEqual(projection.composer, .voice(text: ""))
        XCTAssertEqual(firstReply.text, "Yes")
        XCTAssertNil(firstReply.finalizedAt)

        let finalizedReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(
                        .user,
                        "Can you help?",
                        isFinal: true,
                        revision: 2
                    ),
                    assistant: caption(
                        .assistant,
                        "Yes, I can.",
                        isFinal: true,
                        revision: 2
                    )
                ),
                now: start.addingTimeInterval(3)
            )
        )
        XCTAssertEqual(finalizedReply.id, firstReply.id)
        XCTAssertEqual(finalizedReply.text, "Yes, I can.")
        XCTAssertEqual(
            finalizedReply.finalizedAt,
            start.addingTimeInterval(3)
        )

        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: caption(.user, "Next", revision: 3),
                    assistant: caption(
                        .assistant,
                        "Yes, I can.",
                        isFinal: true,
                        revision: 2
                    )
                ),
                now: start.addingTimeInterval(4)
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Next")
        )

        let secondReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "Next", revision: 3),
                    assistant: caption(
                        .assistant,
                        "Another answer",
                        revision: 3
                    )
                ),
                now: start.addingTimeInterval(5)
            )
        )
        XCTAssertNotEqual(secondReply.id, firstReply.id)
        XCTAssertEqual(secondReply.text, "Another answer")

        let terminalizedReply = try XCTUnwrap(
            projection.consume(
                presentation(.idle),
                now: start.addingTimeInterval(6)
            )
        )
        XCTAssertEqual(terminalizedReply.id, secondReply.id)
        XCTAssertEqual(
            terminalizedReply.finalizedAt,
            start.addingTimeInterval(6)
        )
        XCTAssertEqual(projection.composer, .text(failureHint: nil))
    }

    func testFailureUsesGenericHintAndNeverProjectsRawError() {
        var projection = ConversationVoiceProjection()
        let raw = "private transport failure 123"

        XCTAssertNil(
            projection.consume(
                presentation(
                    .failed(
                        VoiceFailure(
                            message: raw,
                            retryGate: .allowed
                        )
                    )
                ),
                now: Date()
            )
        )

        XCTAssertEqual(
            projection.composer,
            .text(
                failureHint: "Live Voice ended. Continue typing or retry."
            )
        )
        XCTAssertFalse(String(describing: projection.composer).contains(raw))
    }

    func testStoppingWithoutCaptionsClearsUserTranscriptUntilTerminalState() {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 15_000)

        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: caption(
                        .user,
                        "Old private utterance",
                        isFinal: true,
                        revision: 1
                    )
                ),
                now: start
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Old private utterance")
        )

        XCTAssertNil(
            projection.consume(
                presentation(.stopping),
                now: start.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(projection.composer, .voice(text: ""))

        XCTAssertNil(
            projection.consume(
                presentation(.idle),
                now: start.addingTimeInterval(2)
            )
        )
        XCTAssertEqual(projection.composer, .text(failureHint: nil))
    }

    func testCoalescedNewUserAndAssistantCaptionsStartReplyWithNewIdentity() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 20_000)
        let priorReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "First question", revision: 1),
                    assistant: caption(
                        .assistant,
                        "First answer",
                        isFinal: true,
                        revision: 1
                    )
                ),
                now: start
            )
        )

        let nextReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "Second question", revision: 2),
                    assistant: caption(.assistant, "Second answer", revision: 2)
                ),
                now: start.addingTimeInterval(1)
            )
        )

        XCTAssertNotEqual(nextReply.id, priorReply.id)
        XCTAssertEqual(nextReply.text, "Second answer")
    }

    func testEmptyCoalescedAssistantRevisionRetainsPriorReplyUntilNewContentArrives() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 30_000)
        let priorReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "First question", revision: 1),
                    assistant: caption(
                        .assistant,
                        "First answer",
                        isFinal: true,
                        revision: 1
                    )
                ),
                now: start
            )
        )

        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: caption(.user, "Second question", revision: 2),
                    assistant: caption(.assistant, "", revision: 2)
                ),
                now: start.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Second question")
        )

        let nextReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "Second question", revision: 2),
                    assistant: caption(.assistant, "Second answer", revision: 3)
                ),
                now: start.addingTimeInterval(2)
            )
        )

        XCTAssertNotEqual(nextReply.id, priorReply.id)
        XCTAssertEqual(nextReply.text, "Second answer")
    }

    func testCaptionTextIsProjectedWithoutRoleOrTruncationFormatting() throws {
        var projection = ConversationVoiceProjection()
        let boundedText = "Bounded caption…"
        let message = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: LiveVoiceCaption(
                        role: .assistant,
                        text: boundedText,
                        isFinal: true,
                        wasTruncated: true,
                        revision: 1
                    )
                ),
                now: Date()
            )
        )

        XCTAssertEqual(message.text, boundedText)
        XCTAssertFalse(message.text.contains("Desktop Pet"))
        XCTAssertFalse(message.text.contains("(truncated)"))
    }

    func testFreshAssistantRevisionAfterFinalStartsNewStableMessageIdentity() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 40_000)
        let firstFinal = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: caption(
                        .assistant,
                        "First answer.",
                        isFinal: true,
                        revision: 1
                    )
                ),
                now: start
            )
        )

        let secondStreaming = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: caption(
                        .assistant,
                        "Second",
                        revision: 2
                    )
                ),
                now: start.addingTimeInterval(1)
            )
        )
        let secondFinal = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: caption(
                        .assistant,
                        "Second answer.",
                        isFinal: true,
                        revision: 3
                    )
                ),
                now: start.addingTimeInterval(2)
            )
        )

        XCTAssertNotEqual(secondStreaming.id, firstFinal.id)
        XCTAssertEqual(secondFinal.id, secondStreaming.id)
    }

    func testIdleExitFinalizesRetainedPartialAssistantReply() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 50_000)
        let partial = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: caption(
                        .assistant,
                        "Retained partial",
                        revision: 1
                    )
                ),
                now: start
            )
        )
        let terminalTime = start.addingTimeInterval(1)

        let finalized = try XCTUnwrap(
            projection.consume(
                presentation(.idle),
                now: terminalTime
            )
        )

        XCTAssertEqual(finalized.id, partial.id)
        XCTAssertEqual(finalized.text, partial.text)
        XCTAssertEqual(finalized.finalizedAt, terminalTime)
        XCTAssertEqual(projection.composer, .text(failureHint: nil))
    }

    func testFailureExitFinalizesRetainedPartialAssistantReplyWithGenericHint() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 50_100)
        let partial = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: caption(
                        .assistant,
                        "Retained partial",
                        revision: 1
                    )
                ),
                now: start
            )
        )
        let terminalTime = start.addingTimeInterval(1)

        let finalized = try XCTUnwrap(
            projection.consume(
                presentation(
                    .failed(
                        VoiceFailure(
                            message: "private transport failure",
                            retryGate: .allowed
                        )
                    )
                ),
                now: terminalTime
            )
        )

        XCTAssertEqual(finalized.id, partial.id)
        XCTAssertEqual(finalized.text, partial.text)
        XCTAssertEqual(finalized.finalizedAt, terminalTime)
        XCTAssertEqual(
            projection.composer,
            .text(
                failureHint: "Live Voice ended. Continue typing or retry."
            )
        )
    }

    private func presentation(
        _ state: LiveVoiceState,
        user: LiveVoiceCaption? = nil,
        assistant: LiveVoiceCaption? = nil
    ) -> LiveVoicePresentation {
        LiveVoicePresentation(
            state: state,
            userCaption: user,
            assistantCaption: assistant
        )
    }

    private func caption(
        _ role: RealtimeTranscriptRole,
        _ text: String,
        isFinal: Bool = false,
        revision: UInt64
    ) -> LiveVoiceCaption {
        LiveVoiceCaption(
            role: role,
            text: text,
            isFinal: isFinal,
            wasTruncated: false,
            revision: revision
        )
    }
}
