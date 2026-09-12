import AppKit
import Combine
import SwiftUI
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSurfaceModelTests: XCTestCase {
    func testActivationAndCollapseMoveBetweenHiddenPassiveAndComposing() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 5_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        XCTAssertEqual(model.state, .hidden)

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            responseText: { "A quiet thought." }
        )
        XCTAssertEqual(model.state, .passive)

        model.activate()
        XCTAssertEqual(model.state, .composing)
        model.activate()
        XCTAssertEqual(model.state, .composing)

        model.collapse()
        XCTAssertEqual(model.state, .passive)
    }

    func testDismissAndRestoreManageOneCancellableTransition() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_100)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "Done." }
        )

        model.dismissLatestReply()
        XCTAssertEqual(scheduler.activeCount, 1)
        model.restoreLatestReply()
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.cancelCount, 1)
        XCTAssertEqual(model.messages.first?.opacity, 1)
    }

    func testLateRestoreAfterDismissalExpiryPurgesReplyAndCancelsTransition() {
        let start = Date(timeIntervalSinceReferenceDate: 9_200)
        let scheduler = TestConversationScheduler(now: start)
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "Done." }
        )

        model.dismissLatestReply()
        XCTAssertEqual(scheduler.activeCount, 1)

        scheduler.now = start.addingTimeInterval(30)
        model.restoreLatestReply()

        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertNil(model.liveStatus)
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.cancelCount, 1)
    }

    func testDisposePreventsLaterConsumptionFromRepublishingContent() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_300)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "Before disposal." }
        )

        model.dispose()
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 2,
                turnStatus: .completed
            ),
            responseText: { "After disposal." }
        )
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertNil(model.liveStatus)

        model.consume(
            presentation(health: .needsApproval, turnID: nil, responseRevision: 2),
            responseText: { "" }
        )
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertNil(model.liveStatus)
        XCTAssertEqual(model.state, .hidden)
    }

    func testTerminalFirstResponseDoesNotScheduleExpiration() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 7_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "A terminal response." }
        )

        XCTAssertEqual(scheduler.activeCount, 0)
    }

    func testWaitingPersistsAcrossProjectionRefreshAndResumesNarrowly() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 8_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.activate()
        model.beginWaiting()
        XCTAssertEqual(model.state, .waiting)

        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 0),
            responseText: { "" }
        )
        XCTAssertEqual(model.state, .waiting)

        XCTAssertTrue(model.resumeFromWaiting())
        XCTAssertEqual(model.state, .composing)
        XCTAssertFalse(model.resumeFromWaiting())
    }

    func testActivationWhileWaitingPreservesStopStateAndInterruptLatch() {
        let model = ConversationSurfaceModel()
        model.activate()
        XCTAssertEqual(model.state, .composing)
        model.beginWaiting()
        model.setStopAvailable(true)

        model.activate()

        XCTAssertEqual(model.state, .waiting)
        XCTAssertTrue(model.isStopEnabled)

        model.markStopSubmitted()
        model.activate()

        XCTAssertEqual(model.state, .waiting)
        XCTAssertFalse(model.isStopEnabled)
        model.restoreStopAfterFailure()
        XCTAssertTrue(model.isStopEnabled)
    }

    func testCollapseWhileWaitingSuppressesLaterResume() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        model.collapse()

        XCTAssertFalse(model.resumeFromWaiting())
        XCTAssertEqual(model.state, .hidden)
    }

    func testStopAvailabilityTracksOwnershipSubmissionAndFailureOnlyWhileWaiting() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        model.setStopAvailable(true)
        XCTAssertTrue(model.isStopEnabled)

        model.markStopSubmitted()
        XCTAssertFalse(model.isStopEnabled)

        model.restoreStopAfterFailure()
        XCTAssertTrue(model.isStopEnabled)

        XCTAssertTrue(model.resumeFromWaiting())
        XCTAssertFalse(model.isStopEnabled)
    }

    func testWaitingAlwaysUsesStatusInteractionRegardlessOfStopOwnership() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        XCTAssertEqual(model.state, .waiting)
        XCTAssertFalse(
            model.showsComposerInteraction,
            "Turn-start-pending waiting must remain status-only."
        )

        model.setStopAvailable(true)
        XCTAssertFalse(
            model.showsComposerInteraction,
            "An established turn must replace the composer with status and Stop."
        )

        model.markStopSubmitted()
        XCTAssertFalse(model.isStopEnabled)
        XCTAssertFalse(
            model.showsComposerInteraction,
            "Submitting Stop must not restore the composer."
        )

        model.restoreStopAfterFailure()
        XCTAssertTrue(model.isStopEnabled)
        XCTAssertFalse(model.showsComposerInteraction)

        XCTAssertTrue(model.resumeFromWaiting())
        XCTAssertTrue(model.showsComposerInteraction)
        model.beginWaiting()
        XCTAssertFalse(model.showsComposerInteraction)

        model.collapse()
        XCTAssertFalse(model.showsComposerInteraction)
    }

    func testWaitingStatusTracksThinkingAndWorkingProjection() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        XCTAssertEqual(model.waitingStatusText, "Thinking…")

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.waitingStatusText, "Thinking…")

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1,
                activeToolCount: 1
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.waitingStatusText, "Working…")
    }

    func testStatusRetainsLatestReplyUntilNewResponseContentReplacesIt() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(health: .working, turnID: "a", responseRevision: 1),
            responseText: { "Response A." }
        )
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "" }
        )

        model.consume(
            presentation(health: .working, turnID: "b", responseRevision: 2),
            responseText: { "" }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response A."])
        XCTAssertEqual(model.liveStatus?.text, "Thinking…")

        model.consume(
            presentation(health: .working, turnID: "b", responseRevision: 3),
            responseText: { "Response B." }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response B."])
        XCTAssertNil(model.liveStatus)

        model.consume(
            presentation(
                health: .needsApproval,
                turnID: nil,
                responseRevision: 3
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response B."])
        XCTAssertEqual(
            model.liveStatus?.text,
            "Approval needed in the attention panel."
        )
    }

    func testLongReplyUsesACompactBoundedSurfaceHeight() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_500)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { String(repeating: "A reply line that must scroll.\n", count: 200) }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        var hasOverflow = false
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                liveVoice: session.liveVoice,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { hasOverflow = $0 }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 420)
        hostingView.layoutSubtreeIfNeeded()

        guard let scrollView = firstDescendant(of: NSScrollView.self, in: hostingView) else {
            return XCTFail("A long reply must use a native vertical scroller.")
        }

        XCTAssertLessThanOrEqual(hostingView.fittingSize.height, 180)
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertTrue(hasOverflow)

        hostingView.frame.size.height = hostingView.fittingSize.height
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(
            scrollView.contentView.bounds.height,
            ConversationSurfaceMetrics.maximumReplyHeight,
            "The native scroll viewport itself must be capped, not merely clipped by an outer frame."
        )
    }

    func testStreamedTextReplyAlwaysReturnsToDocumentEndWithoutIndicators() throws {
        let model = ConversationSurfaceModel()
        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            responseText: {
                String(repeating: "Initial streamed line.\n", count: 80)
            }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                liveVoice: session.liveVoice,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { _ in }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 180)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        settleReplyLayout(hostingView)

        let scrollView = try XCTUnwrap(
            firstDescendant(of: NSScrollView.self, in: hostingView)
        )
        scrollToTop(scrollView)
        XCTAssertFalse(replyIsAtDocumentEnd(scrollView))

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 2
            ),
            responseText: {
                String(repeating: "Updated streamed line.\n", count: 120)
            }
        )
        settleReplyLayout(hostingView)

        XCTAssertTrue(replyIsAtDocumentEnd(scrollView))
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
    }

    func testStreamedVoiceReplyUsesTheSameDocumentEndFollowing() throws {
        let model = ConversationSurfaceModel()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: String(repeating: "Initial voice line.\n", count: 80),
                    isFinal: false,
                    wasTruncated: false,
                    revision: 1
                )
            )
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                liveVoice: session.liveVoice,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { _ in }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 180)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        settleReplyLayout(hostingView)

        let scrollView = try XCTUnwrap(
            firstDescendant(of: NSScrollView.self, in: hostingView)
        )
        scrollToTop(scrollView)
        XCTAssertFalse(replyIsAtDocumentEnd(scrollView))

        model.consumeVoice(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: String(repeating: "Updated voice line.\n", count: 120),
                    isFinal: false,
                    wasTruncated: false,
                    revision: 2
                )
            )
        )
        settleReplyLayout(hostingView)

        XCTAssertTrue(replyIsAtDocumentEnd(scrollView))
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
    }

    func testShortReplyRetainsIntrinsicHeightWithoutIndicator() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_600)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "A short reply." }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        var hasOverflow = false
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                liveVoice: session.liveVoice,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { hasOverflow = $0 }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 420)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertLessThan(hostingView.fittingSize.height, 100)
        XCTAssertEqual(
            firstDescendant(of: NSScrollView.self, in: hostingView)?.hasVerticalScroller,
            false
        )
        XCTAssertFalse(hasOverflow)
    }

    func testCompactMultilineReplyRetainsIntrinsicHeightWithoutOverflow() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_650)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "First\nSecond\nThird\nFourth" }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        var hasOverflow = false
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                liveVoice: session.liveVoice,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { hasOverflow = $0 }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertFalse(hasOverflow)
        XCTAssertLessThan(
            hostingView.fittingSize.height,
            ConversationSurfaceMetrics.maximumReplyHeight + 40,
            "A reply below the cap must keep its intrinsic height rather than reserve scroll space."
        )

        hostingView.frame.size.height = hostingView.fittingSize.height
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertFalse(hasOverflow)
    }

    func testMessageAnimationStateIgnoresStreamedTextButTracksVisualChanges() {
        let id = UUID()
        var message = ConversationDisplayMessage(
            id: id,
            text: "Partial",
            createdAt: Date(timeIntervalSinceReferenceDate: 9_700),
            finalizedAt: nil,
            opacity: 1
        )
        let initial = ConversationMessageAnimationState(messages: [message])

        message.text = "Partial response with another streamed delta"
        XCTAssertEqual(
            ConversationMessageAnimationState(messages: [message]),
            initial
        )

        message.opacity = 0.55
        XCTAssertNotEqual(
            ConversationMessageAnimationState(messages: [message]),
            initial
        )

        let replacement = ConversationDisplayMessage(
            id: UUID(),
            text: message.text,
            createdAt: message.createdAt,
            finalizedAt: nil,
            opacity: 1
        )
        XCTAssertNotEqual(
            ConversationMessageAnimationState(messages: [replacement]),
            initial
        )
    }

    func testVoiceContentReplacesLatestReplyAndStopRetainsFinalVoiceReply() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "Old text reply." }
        )
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: LiveVoiceCaption(
                    role: .user,
                    text: "Question",
                    isFinal: true,
                    wasTruncated: false,
                    revision: 1
                ),
                assistantCaption: nil
            )
        )
        XCTAssertEqual(model.messages.map(\.text), ["Old text reply."])
        XCTAssertEqual(
            model.voiceComposer,
            .voice(text: "Question")
        )

        model.consumeVoice(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: "New voice reply.",
                    isFinal: true,
                    wasTruncated: false,
                    revision: 1
                )
            )
        )
        XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])

        model.consumeVoice(
            LiveVoicePresentation(
                state: .idle,
                userCaption: nil,
                assistantCaption: nil
            )
        )
        XCTAssertEqual(model.voiceComposer, .text(failureHint: nil))
        XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])

        model.consume(
            presentation(
                health: .working,
                turnID: "text-turn",
                responseRevision: 2
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])

        model.consume(
            presentation(
                health: .working,
                turnID: "text-turn",
                responseRevision: 3
            ),
            responseText: { "Newest text reply." }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Newest text reply."])
    }

    func testActiveVoiceRoutesTaskStatusIntoComposerWithoutReplyStatus() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_500)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: nil,
                assistantCaption: nil
            )
        )
        model.consume(
            presentation(
                health: .working,
                turnID: "voice-turn",
                responseRevision: 1
            ),
            responseText: { "" }
        )

        XCTAssertEqual(model.liveStatus?.text, "Thinking…")
        XCTAssertEqual(model.voiceComposerDisplayText, "Thinking…")
        XCTAssertNil(model.displayedLiveStatus)
    }

    func testCollapsedActiveVoiceStaysHiddenUntilTaskStatusShowsComposerInteraction() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_550)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: nil,
                assistantCaption: nil
            )
        )
        model.collapse()

        XCTAssertEqual(model.state, .hidden)
        XCTAssertFalse(model.showsComposerInteraction)

        model.consume(
            presentation(
                health: .working,
                turnID: "voice-turn",
                responseRevision: 1
            ),
            responseText: { "" }
        )

        XCTAssertEqual(model.state, .passive)
        XCTAssertTrue(model.showsComposerInteraction)
        XCTAssertEqual(model.voiceComposerDisplayText, "Thinking…")
        XCTAssertNil(model.displayedLiveStatus)
    }

    func testActiveVoiceTaskStatusComposerUsesTaskStatusAccessibilityLabel() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_560)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: nil,
                assistantCaption: nil
            )
        )
        model.consume(
            presentation(
                health: .working,
                turnID: "voice-turn",
                responseRevision: 1
            ),
            responseText: { "" }
        )

        XCTAssertEqual(
            model.voiceComposerAccessibilityLabel,
            "Desktop Pet task status"
        )
    }

    func testActiveVoiceTranscriptComposerUsesTranscriptAccessibilityLabel() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: LiveVoiceCaption(
                    role: .user,
                    text: "Recognized question",
                    isFinal: false,
                    wasTruncated: false,
                    revision: 1
                ),
                assistantCaption: nil
            )
        )

        XCTAssertEqual(model.voiceComposerDisplayText, "Recognized question")
        XCTAssertEqual(
            model.voiceComposerAccessibilityLabel,
            "Live Voice transcript"
        )
    }

    func testEmptyActiveVoiceComposerKeepsTranscriptLabelWithoutVisibleText() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: nil,
                assistantCaption: nil
            )
        )

        XCTAssertEqual(model.voiceComposerDisplayText, "")
        XCTAssertEqual(
            model.voiceComposerAccessibilityLabel,
            "Live Voice transcript"
        )
    }

    func testVoiceTranscriptPrecedesTaskStatusAndTextModeKeepsStatusBubble() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_600)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        model.activate()
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: LiveVoiceCaption(
                    role: .user,
                    text: "Recognized question",
                    isFinal: false,
                    wasTruncated: false,
                    revision: 1
                ),
                assistantCaption: nil
            )
        )
        model.consume(
            presentation(
                health: .working,
                turnID: "voice-turn",
                responseRevision: 1
            ),
            responseText: { "" }
        )

        XCTAssertEqual(
            model.voiceComposerDisplayText,
            "Recognized question"
        )
        XCTAssertNil(model.displayedLiveStatus)

        model.consumeVoice(
            LiveVoicePresentation(
                state: .idle,
                userCaption: nil,
                assistantCaption: nil
            )
        )

        XCTAssertEqual(model.voiceComposerDisplayText, "")
        XCTAssertEqual(model.displayedLiveStatus?.text, "Thinking…")
    }

    func testTaskReplacementDuringVoiceStoppingKeepsOnlyEmptyReadOnlyComposerUntilTerminalState() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_100)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(
                taskID: "first-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        model.consumeVoice(
            LiveVoicePresentation(
                state: .listening(muted: false),
                userCaption: LiveVoiceCaption(
                    role: .user,
                    text: "Old private utterance",
                    isFinal: true,
                    wasTruncated: false,
                    revision: 1
                ),
                assistantCaption: nil
            )
        )
        XCTAssertEqual(
            model.voiceComposer,
            .voice(text: "Old private utterance")
        )

        model.consumeVoice(
            LiveVoicePresentation(
                state: .stopping,
                userCaption: nil,
                assistantCaption: nil
            )
        )
        XCTAssertEqual(
            model.voiceComposer,
            .voice(text: "")
        )

        model.consume(
            presentation(
                taskID: "replacement-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )

        XCTAssertEqual(
            model.voiceComposer,
            .voice(text: "")
        )

        model.consumeVoice(
            LiveVoicePresentation(
                state: .idle,
                userCaption: nil,
                assistantCaption: nil
            )
        )
        XCTAssertEqual(model.voiceComposer, .text(failureHint: nil))
    }

    func testTaskReplacementResetsNonblockingVoiceComposerState() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_200)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(
                taskID: "first-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        model.consumeVoice(
            LiveVoicePresentation(
                state: .failed(
                    VoiceFailure(
                        message: "private failure",
                        retryGate: .allowed
                    )
                ),
                userCaption: nil,
                assistantCaption: nil
            )
        )
        XCTAssertNotNil(model.voiceComposer.failureHint)

        model.consume(
            presentation(
                taskID: "replacement-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )

        XCTAssertEqual(model.voiceComposer, .text(failureHint: nil))
    }

    func testIdleAndFailureFinalizePartialVoiceReplyForDismissalAndExpiry() throws {
        let terminalCases: [
            (
                name: String,
                state: LiveVoiceState,
                composer: ConversationVoiceComposerPresentation
            )
        ] = [
            (
                "idle",
                .idle,
                .text(failureHint: nil)
            ),
            (
                "failure",
                .failed(
                    VoiceFailure(
                        message: "private transport failure",
                        retryGate: .allowed
                    )
                ),
                .text(
                    failureHint:
                        "Live Voice ended. Continue typing or retry."
                )
            ),
        ]

        for terminalCase in terminalCases {
            let start = Date(timeIntervalSinceReferenceDate: 12_300)
            let scheduler = TestConversationScheduler(now: start)
            let model = ConversationSurfaceModel(scheduler: scheduler)
            model.consumeVoice(
                LiveVoicePresentation(
                    state: .speaking(muted: false),
                    userCaption: nil,
                    assistantCaption: LiveVoiceCaption(
                        role: .assistant,
                        text: "Retained partial",
                        isFinal: false,
                        wasTruncated: false,
                        revision: 1
                    )
                )
            )
            let partial = try XCTUnwrap(
                model.messages.first,
                terminalCase.name
            )
            XCTAssertNil(partial.finalizedAt, terminalCase.name)

            let terminalTime = start.addingTimeInterval(1)
            scheduler.now = terminalTime
            model.consumeVoice(
                LiveVoicePresentation(
                    state: terminalCase.state,
                    userCaption: nil,
                    assistantCaption: nil
                )
            )

            let finalized = try XCTUnwrap(
                model.messages.first,
                terminalCase.name
            )
            XCTAssertEqual(finalized.id, partial.id, terminalCase.name)
            XCTAssertEqual(
                finalized.finalizedAt,
                terminalTime,
                terminalCase.name
            )
            XCTAssertEqual(
                model.voiceComposer,
                terminalCase.composer,
                terminalCase.name
            )
            model.dismissLatestReply()
            XCTAssertEqual(scheduler.activeCount, 1, terminalCase.name)

            scheduler.now = terminalTime.addingTimeInterval(
                ConversationHistoryProjection.dismissalDuration
            )
            model.restoreLatestReply()
            XCTAssertTrue(model.messages.isEmpty, terminalCase.name)
            XCTAssertEqual(scheduler.activeCount, 0, terminalCase.name)
        }
    }

    func testTaskReplacementDuringStoppingDoesNotRepublishOldPartialAtTerminalState() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 12_400)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(
                taskID: "first-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        model.consumeVoice(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: "Old task partial",
                    isFinal: false,
                    wasTruncated: false,
                    revision: 1
                )
            )
        )
        model.consumeVoice(
            LiveVoicePresentation(
                state: .stopping,
                userCaption: nil,
                assistantCaption: nil
            )
        )

        model.consume(
            presentation(
                taskID: "replacement-task",
                health: .ready,
                turnID: nil,
                responseRevision: 0
            ),
            responseText: { "" }
        )
        XCTAssertTrue(model.messages.isEmpty)

        model.consumeVoice(
            LiveVoicePresentation(
                state: .idle,
                userCaption: nil,
                assistantCaption: nil
            )
        )

        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(model.voiceComposer, .text(failureHint: nil))
    }

    private func presentation(
        taskID: String = "task",
        health: PetPresentationHealth,
        turnID: String?,
        responseRevision: UInt64,
        turnStatus: PetPresentationTurnStatus? = nil,
        activeToolCount: Int = 0
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: taskID,
            turnID: turnID,
            petOwnsTurn: turnID != nil,
            turnStatus: turnStatus,
            responseRevision: responseRevision,
            activeToolCount: activeToolCount,
            pendingAttentionRequests: []
        )
    }
}

private final class ConversationSurfaceTestPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    func load() -> PetPreferences { PetPreferences() }
    func save(_ preferences: PetPreferences) {}
}

@MainActor
private func firstDescendant<View: NSView>(of type: View.Type, in root: NSView) -> View? {
    if let match = root as? View { return match }
    for subview in root.subviews {
        if let match = firstDescendant(of: type, in: subview) { return match }
    }
    return nil
}

@MainActor
private func scrollToTop(_ scrollView: NSScrollView) {
    scrollView.contentView.scroll(to: .zero)
    scrollView.reflectScrolledClipView(scrollView.contentView)
}

@MainActor
private func replyIsAtDocumentEnd(_ scrollView: NSScrollView) -> Bool {
    guard let documentView = scrollView.documentView else { return false }
    return scrollView.contentView.documentVisibleRect.maxY
        >= documentView.bounds.maxY - 1
}

@MainActor
private func settleReplyLayout(_ hostingView: NSHostingView<ConversationSurfaceView>) {
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    hostingView.layoutSubtreeIfNeeded()
}

@MainActor
private final class TestConversationScheduler: ConversationScheduling {
    var now: Date
    private(set) var activeCount = 0
    private(set) var cancelCount = 0

    init(now: Date) {
        self.now = now
    }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        activeCount += 1
        return TestConversationCancellation { [weak self] in
            guard let self else { return }
            activeCount -= 1
            cancelCount += 1
        }
    }
}

@MainActor
private final class TestConversationCancellation: ConversationScheduleCancellation {
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        onCancel?()
        onCancel = nil
    }
}
