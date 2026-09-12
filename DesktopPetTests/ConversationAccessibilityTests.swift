import XCTest
@testable import DesktopPet

final class ConversationAccessibilityTests: XCTestCase {
    func testLatestFinalizedMessageAnnouncesOnceAcrossControllerReplays() {
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 8_000)
        let firstID = UUID()
        var latest = ConversationDisplayMessage(
            id: firstID,
            text: "Still streaming",
            createdAt: now,
            finalizedAt: nil,
            opacity: 1
        )

        XCTAssertTrue(tracker.newAnnouncements(in: [latest]).isEmpty)
        latest.text = "Reply complete."
        latest.finalizedAt = now
        XCTAssertEqual(
            tracker.newAnnouncements(in: [latest]),
            ["Reply complete."]
        )

        latest.opacity = 0.5
        XCTAssertTrue(tracker.newAnnouncements(in: [latest]).isEmpty)
        XCTAssertTrue(tracker.newAnnouncements(in: []).isEmpty)
        XCTAssertTrue(tracker.newAnnouncements(in: [latest]).isEmpty)

        let nextLatest = ConversationDisplayMessage(
            id: UUID(),
            text: "Next reply.",
            createdAt: now,
            finalizedAt: now,
            opacity: 1
        )
        XCTAssertEqual(
            tracker.newAnnouncements(in: [nextLatest]),
            ["Next reply."]
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [nextLatest]).isEmpty)
    }

    func testTrackerReturnsACompletedLongReplyVerbatim() {
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 8_100)
        let reply = String(repeating: "long reply ", count: 100)
        let completed = ConversationDisplayMessage(
            id: UUID(),
            text: reply,
            createdAt: now,
            finalizedAt: now,
            opacity: 1
        )

        XCTAssertEqual(tracker.newAnnouncements(in: [completed]), [reply])
    }

    func testSystemAnnouncementPrefixesAShortReply() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(for: "Reply complete."),
            "Desktop Pet says: Reply complete."
        )
    }

    func testSystemAnnouncementKeepsA512ByteASCIIReply() {
        let reply = String(repeating: "A", count: 512)

        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(for: reply),
            "Desktop Pet says: \(reply)"
        )
    }

    func testSystemAnnouncementSummarizesA513ByteASCIIReply() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(
                for: String(repeating: "A", count: 513)
            ),
            "Desktop Pet completed a long reply."
        )
    }

    func testSystemAnnouncementSummarizesAMultibyteReplyBeyondBudget() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(
                for: String(repeating: "é", count: 257)
            ),
            "Desktop Pet completed a long reply."
        )
    }

    func testFinalVoiceReplyUsesOrdinaryMessageAnnouncementExactlyOnce() throws {
        var voice = ConversationVoiceProjection()
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 13_000)

        let streaming = try XCTUnwrap(
            voice.consume(
                LiveVoicePresentation(
                    state: .speaking(muted: false),
                    userCaption: nil,
                    assistantCaption: LiveVoiceCaption(
                        role: .assistant,
                        text: "Streaming",
                        isFinal: false,
                        wasTruncated: false,
                        revision: 1
                    )
                ),
                now: now
            )
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [streaming]).isEmpty)

        let final = try XCTUnwrap(
            voice.consume(
                LiveVoicePresentation(
                    state: .speaking(muted: false),
                    userCaption: nil,
                    assistantCaption: LiveVoiceCaption(
                        role: .assistant,
                        text: "Streaming complete.",
                        isFinal: true,
                        wasTruncated: false,
                        revision: 2
                    )
                ),
                now: now.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(
            tracker.newAnnouncements(in: [final]),
            ["Streaming complete."]
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [final]).isEmpty)
    }

    func testConsecutiveFinalVoiceUtterancesEachAnnounceExactlyOnce() throws {
        var voice = ConversationVoiceProjection()
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let start = Date(timeIntervalSinceReferenceDate: 13_100)

        let firstFinal = try XCTUnwrap(
            voice.consume(
                voicePresentation(
                    text: "First answer.",
                    isFinal: true,
                    revision: 1
                ),
                now: start
            )
        )
        XCTAssertEqual(
            tracker.newAnnouncements(in: [firstFinal]),
            ["First answer."]
        )

        let secondStreaming = try XCTUnwrap(
            voice.consume(
                voicePresentation(
                    text: "Second",
                    isFinal: false,
                    revision: 2
                ),
                now: start.addingTimeInterval(1)
            )
        )
        XCTAssertTrue(
            tracker.newAnnouncements(in: [secondStreaming]).isEmpty
        )

        let secondFinal = try XCTUnwrap(
            voice.consume(
                voicePresentation(
                    text: "Second answer.",
                    isFinal: true,
                    revision: 3
                ),
                now: start.addingTimeInterval(2)
            )
        )
        XCTAssertEqual(
            tracker.newAnnouncements(in: [secondFinal]),
            ["Second answer."]
        )
        XCTAssertTrue(
            tracker.newAnnouncements(in: [secondFinal]).isEmpty
        )
    }

    func testTerminalizedPartialVoiceReplyAnnouncesExactlyOnce() throws {
        var voice = ConversationVoiceProjection()
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let start = Date(timeIntervalSinceReferenceDate: 13_200)
        let partial = try XCTUnwrap(
            voice.consume(
                voicePresentation(
                    text: "Audible partial",
                    isFinal: false,
                    revision: 1
                ),
                now: start
            )
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [partial]).isEmpty)

        let finalized = try XCTUnwrap(
            voice.consume(
                LiveVoicePresentation(
                    state: .idle,
                    userCaption: nil,
                    assistantCaption: nil
                ),
                now: start.addingTimeInterval(1)
            )
        )

        XCTAssertEqual(
            tracker.newAnnouncements(in: [finalized]),
            ["Audible partial"]
        )
        XCTAssertTrue(
            tracker.newAnnouncements(in: [finalized]).isEmpty
        )
    }

    private func voicePresentation(
        text: String,
        isFinal: Bool,
        revision: UInt64
    ) -> LiveVoicePresentation {
        LiveVoicePresentation(
            state: .speaking(muted: false),
            userCaption: nil,
            assistantCaption: LiveVoiceCaption(
                role: .assistant,
                text: text,
                isFinal: isFinal,
                wasTruncated: false,
                revision: revision
            )
        )
    }
}
