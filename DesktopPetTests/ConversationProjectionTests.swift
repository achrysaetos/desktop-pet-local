import XCTest
@testable import DesktopPet

final class ConversationProjectionTests: XCTestCase {
    func testStreamingRevisionsUpdateOneStableMessage() throws {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        var reads = 0

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "The first part"
            },
            now: now
        )
        let initial = try XCTUnwrap(projection.visibleMessages(at: now).first)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "The first part is complete."
            },
            now: now.addingTimeInterval(0.25)
        )
        let updated = try XCTUnwrap(
            projection.visibleMessages(at: now.addingTimeInterval(0.25)).first
        )

        XCTAssertEqual(updated.id, initial.id)
        XCTAssertEqual(updated.text, "The first part is complete.")
        XCTAssertEqual(projection.visibleMessages(at: now).count, 1)
        XCTAssertEqual(reads, 2)
    }

    func testLoneLatestResponseRemainsOpaqueWithoutTransitionBeyondThirtySeconds() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_000)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { "A completed response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(
            try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(31)).first).opacity,
            1,
            accuracy: 0.001
        )
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(31)))
    }

    func testTerminalFirstResponseMaterializesAndRemainsLatest() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_250)

        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "The completed response arrived all at once." },
            now: start
        )

        let message = try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(31)).first)
        XCTAssertEqual(message.text, "The completed response arrived all at once.")
        XCTAssertEqual(message.finalizedAt, start)
        XCTAssertNil(message.dismissedAt)
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(31)))
    }

    func testEachNewResponseImmediatelyReplacesThePreviousResponse() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_500)

        projection.consume(
            state(taskID: "task", turnID: "a", revision: 1),
            responseText: { "Response A." },
            now: start
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2),
            responseText: { "Response B." },
            now: start.addingTimeInterval(2)
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 2, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(3)
        )
        projection.consume(
            state(taskID: "task", turnID: "c", revision: 3),
            responseText: { "Response C." },
            now: start.addingTimeInterval(4)
        )

        XCTAssertEqual(projection.visibleMessages(at: start.addingTimeInterval(4)).map(\.text), ["Response C."])
    }

    func testFinalizedReplyDismissesLinearlyAndExpiresAtThirtySeconds() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_550)
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "Done." },
            now: start
        )

        XCTAssertTrue(projection.requestLatestDismissal(at: start))
        XCTAssertEqual(
            try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(15)).first).opacity,
            0.5,
            accuracy: 0.001
        )
        XCTAssertEqual(
            projection.nextTransition(after: start),
            start.addingTimeInterval(0.25)
        )
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
    }

    func testDismissalIsQualifiedIdempotentAndCancelable() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_600)
        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { "Streaming." },
            now: start
        )
        XCTAssertFalse(projection.requestLatestDismissal(at: start))

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        let dismissedAt = start.addingTimeInterval(2)
        XCTAssertTrue(projection.requestLatestDismissal(at: dismissedAt))
        XCTAssertFalse(projection.requestLatestDismissal(at: dismissedAt.addingTimeInterval(5)))
        XCTAssertTrue(projection.cancelLatestDismissal())
        XCTAssertEqual(
            try XCTUnwrap(projection.visibleMessages(at: dismissedAt.addingTimeInterval(20)).first).opacity,
            1,
            accuracy: 0.001
        )
        XCTAssertNil(projection.nextTransition(after: dismissedAt.addingTimeInterval(20)))
    }

    func testExpiredDismissedReplyCannotReappearWhenTimeMovesBackward() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_650)
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "Done." },
            now: start
        )
        XCTAssertTrue(projection.requestLatestDismissal(at: start))
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(10)).isEmpty)
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(10)))
    }

    func testEmptyChangedTerminalResponseDoesNotFinalizeAnOlderUntrackedResponse() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_700)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1),
            responseText: { "An older untracked response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 2,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(projection.nextTransition(after: start.addingTimeInterval(2)), nil)
        XCTAssertEqual(
            projection.visibleMessages(at: start.addingTimeInterval(31)).map(\.text),
            ["An older untracked response."]
        )
    }

    func testUnchangedTerminalSnapshotDoesNotFinalizeAnOlderUntrackedResponse() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_800)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1),
            responseText: { "An older untracked response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(projection.nextTransition(after: start.addingTimeInterval(2)), nil)
        XCTAssertEqual(
            projection.visibleMessages(at: start.addingTimeInterval(31)).map(\.text),
            ["An older untracked response."]
        )
    }

    func testLiveStatusIsReplacedWithoutEnteringResponseHistory() throws {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 4_000)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .connecting),
            responseText: { "" },
            now: now
        )
        let connecting = try XCTUnwrap(projection.liveStatus)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .needsApproval),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: now.addingTimeInterval(1)
        )
        let attention = try XCTUnwrap(projection.liveStatus)

        XCTAssertEqual(attention.id, connecting.id)
        XCTAssertEqual(
            attention.text,
            "Approval needed in the attention panel."
        )
        XCTAssertTrue(projection.visibleMessages(at: now).isEmpty)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(2)
        )
        XCTAssertNil(projection.liveStatus)
    }

    func testTaskReplacementClearsThoughtsAfterShowingVerbatimStructuredReply() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 7_000)
        let response = "https://example.com/private\n\n`let token = value`\n/path/to/report"

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: { response },
            now: now
        )
        XCTAssertEqual(
            projection.visibleMessages(at: now).map(\.text),
            [response]
        )

        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(1)
        )
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(1)).isEmpty)
    }

    func testResponseLongerThanExcerptBudgetIsPreservedVerbatim() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 7_500)
        let response = String(repeating: "long reply paragraph ", count: 40)
            + "\n\nfinal line with \u{1F9D1}\u{1F3FD}\u{200D}\u{1F4BB}"

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { response },
            now: now
        )

        let message = projection.visibleMessages(at: now).first
        XCTAssertEqual(message?.text, response)
        XCTAssertGreaterThan(response.utf8.count, 512)
        XCTAssertGreaterThan(response.count, 180)
    }

    func testTaskReplacementWithUnchangedRevisionDoesNotRereadResponse() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_000)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )

        XCTAssertEqual(reads, 1)
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(1)).isEmpty)
    }

    func testTaskLossAndRestorationWithUnchangedRevisionDoesNotRereadResponse() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_100)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: nil, turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "first", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(2)
        )
        projection.consume(
            state(taskID: nil, turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(3)
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(4)
        )

        XCTAssertEqual(reads, 1)
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(4)).isEmpty)
    }

    func testChangedRevisionAfterTaskReplacementIsReadExactlyOnce() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_200)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "second", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "Second task response."
            },
            now: now.addingTimeInterval(2)
        )
        projection.consume(
            state(taskID: "second", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "Second task response."
            },
            now: now.addingTimeInterval(3)
        )

        XCTAssertEqual(reads, 2)
        XCTAssertEqual(
            projection.visibleMessages(at: now.addingTimeInterval(3)).map(\.text),
            ["Second task response."]
        )
    }

    func testPresentedVoiceReplyUsesExistingDismissalAndTextReplacementLifecycle() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 11_000)
        let voice = ConversationDisplayMessage(
            id: UUID(),
            text: "Voice reply.",
            createdAt: start,
            finalizedAt: start,
            opacity: 1
        )

        projection.presentLatest(voice)
        XCTAssertEqual(
            projection.visibleMessages(at: start).map(\.text),
            ["Voice reply."]
        )
        XCTAssertTrue(projection.requestLatestDismissal(at: start))
        XCTAssertNotNil(
            projection.nextTransition(after: start)
        )
        XCTAssertTrue(projection.cancelLatestDismissal())

        projection.consume(
            state(
                taskID: "task",
                turnID: "text-turn",
                revision: 1
            ),
            responseText: { "New text reply." },
            now: start.addingTimeInterval(1)
        )
        XCTAssertEqual(
            projection.visibleMessages(
                at: start.addingTimeInterval(1)
            ).map(\.text),
            ["New text reply."]
        )
    }

    private func state(
        taskID: String?,
        turnID: String?,
        revision: UInt64,
        health: PetPresentationHealth = .working,
        turnStatus: PetPresentationTurnStatus? = nil
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: taskID,
            turnID: turnID,
            petOwnsTurn: turnID != nil,
            turnStatus: turnStatus,
            responseRevision: revision,
            activeToolCount: 0,
            pendingAttentionRequests: []
        )
    }
}
