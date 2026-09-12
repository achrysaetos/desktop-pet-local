import AppKit
import SwiftUI
import XCTest
@testable import DesktopPet

final class ConversationComposerTests: XCTestCase {
    @MainActor
    func testReadOnlyComposerDisplaysVoiceTextWithoutAcceptingEdits() throws {
        let view = ConversationComposerTextView(
            text: .constant("Recognized speech"),
            height: .constant(ConversationBubbleMetrics.appKitLineHeight),
            focusRequest: 0,
            canFocus: false,
            isEditable: false,
            accessibilityLabel: "Live Voice transcript",
            onSubmit: { XCTFail("Read-only voice text must not submit.") },
            onCancel: {}
        )
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(
            firstDescendant(of: NSTextView.self, in: host)
        )

        XCTAssertEqual(textView.string, "Recognized speech")
        XCTAssertFalse(textView.isEditable)
        XCTAssertFalse(textView.isSelectable)
        XCTAssertEqual(
            textView.accessibilityLabel(),
            "Live Voice transcript"
        )
    }

    func testReturnLineFeedAndKeypadEnterSubmit() {
        for characters in ["\r", "\n", "\u{3}"] {
            XCTAssertEqual(
                ConversationComposerKeyAction.resolve(
                    characters: characters,
                    modifiers: [],
                    hasMarkedText: false
                ),
                .submit
            )
        }
    }

    func testShiftReturnStillSubmits() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [.shift],
                hasMarkedText: false
            ),
            .submit
        )
    }

    func testCommandReturnSubmits() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [.command],
                hasMarkedText: false
            ),
            .submit
        )
    }

    func testEscapeCancels() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\u{1b}",
                modifiers: [],
                hasMarkedText: false
            ),
            .cancel
        )
    }

    func testMarkedTextPassesThrough() {
        XCTAssertNil(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [],
                hasMarkedText: true
            )
        )
    }

    func testRenderedContentHeightStartsAtOneLineAndUsesMeasuredHeight() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(
                contentHeight: 0,
                lineHeight: 18
            ),
            18
        )
        XCTAssertEqual(
            ConversationComposerHeight.resolve(
                contentHeight: 63,
                lineHeight: 18
            ),
            63
        )
    }

    func testRenderedContentHeightCapsAt100Points() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(
                contentHeight: 240,
                lineHeight: 18
            ),
            100
        )
    }

    func testBubbleMetricsShareExactTypographyAndInsets() {
        XCTAssertEqual(ConversationBubbleMetrics.fontSize, 13.5)
        XCTAssertEqual(ConversationBubbleMetrics.horizontalInset, 13)
        XCTAssertEqual(ConversationBubbleMetrics.verticalInset, 10)
        XCTAssertEqual(ConversationBubbleMetrics.appKitFont.pointSize, 13.5)
        XCTAssertTrue(
            ConversationBubbleMetrics.appKitFont.familyName?.contains("Rounded") == true
        )
    }

    func testTrailingIconDoesNotIncreaseOneLineContentHeight() {
        XCTAssertLessThanOrEqual(
            ConversationBubbleMetrics.iconSize,
            ConversationBubbleMetrics.appKitLineHeight
        )
    }

    func testFocusExecutionRequiresFreshRequestAndCurrentEligibility() {
        XCTAssertTrue(
            ConversationComposerFocusPolicy.shouldFocus(
                focusRequest: 2,
                handledFocusRequest: 1,
                canFocus: true,
                windowIsKey: true
            )
        )

        for inputs in [
            (2, 2, true, true),
            (2, 1, false, true),
            (2, 1, true, false),
        ] {
            XCTAssertFalse(
                ConversationComposerFocusPolicy.shouldFocus(
                    focusRequest: inputs.0,
                    handledFocusRequest: inputs.1,
                    canFocus: inputs.2,
                    windowIsKey: inputs.3
                )
            )
        }
    }

    func testAvailabilityExplainsCurrentMenuBasedRecovery() {
        XCTAssertEqual(
            ConversationComposerInputs(
                isConnected: false,
                hasTask: false,
                isSwitchingTask: false,
                isSubmitting: false,
                isTurnActive: false
            ).availability,
            .unavailable("Desktop Pet is not connected.")
        )

        XCTAssertEqual(
            ConversationComposerInputs(
                isConnected: true,
                hasTask: false,
                isSwitchingTask: false,
                isSubmitting: false,
                isTurnActive: false
            ).availability,
            .unavailable("Choose a workspace from the Task menu.")
        )

        let ready = ConversationComposerInputs(
            isConnected: true,
            hasTask: true,
            isSwitchingTask: false,
            isSubmitting: false,
            isTurnActive: false
        )
        XCTAssertEqual(ready.availability, .enabled(.send))

        var ownedActive = ready
        ownedActive.isTurnActive = true
        XCTAssertEqual(
            ownedActive.availability,
            .unavailable("This task is active elsewhere.")
        )

        var submittingOwned = ownedActive
        submittingOwned.isSubmitting = true
        XCTAssertEqual(
            submittingOwned.availability,
            .unavailable("Desktop Pet is getting ready…")
        )

        var switchingOwned = ownedActive
        switchingOwned.isSwitchingTask = true
        XCTAssertEqual(
            switchingOwned.availability,
            .unavailable("Desktop Pet is getting ready…")
        )
    }

}

@MainActor
private func firstDescendant<View: NSView>(
    of type: View.Type,
    in root: NSView
) -> View? {
    if let match = root as? View { return match }
    for subview in root.subviews {
        if let match = firstDescendant(of: type, in: subview) { return match }
    }
    return nil
}

@MainActor
private final class ConversationComposerProbe: ObservableObject {
    @Published var text: String
    @Published var height = ConversationBubbleMetrics.appKitLineHeight

    init(text: String) {
        self.text = text
    }
}

private struct ConversationComposerProbeView: View {
    @ObservedObject var probe: ConversationComposerProbe
    let isEditable: Bool

    var body: some View {
        ConversationComposerTextView(
            text: $probe.text,
            height: $probe.height,
            focusRequest: 0,
            canFocus: false,
            isEditable: isEditable,
            accessibilityLabel: isEditable
                ? "Message Desktop Pet"
                : "Live Voice transcript",
            onSubmit: {},
            onCancel: {}
        )
        .frame(width: 120, height: probe.height)
    }
}

@MainActor
private func layoutComposer(
    _ host: NSHostingView<ConversationComposerProbeView>
) {
    for _ in 0..<3 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

@MainActor
private func composerIsAtDocumentEnd(_ scrollView: NSScrollView) -> Bool {
    guard let documentView = scrollView.documentView else { return false }
    return scrollView.contentView.documentVisibleRect.maxY
        >= documentView.bounds.maxY - 1
}

@MainActor
private func scrollComposerToTop(_ scrollView: NSScrollView) {
    scrollView.contentView.scroll(to: .zero)
    scrollView.reflectScrolledClipView(scrollView.contentView)
}

extension ConversationComposerTests {
    @MainActor
    func testWrappedEditableTextGrowsTo100AndFollowsEndWithoutIndicators() throws {
        let probe = ConversationComposerProbe(text: "")
        let host = NSHostingView(
            rootView: ConversationComposerProbeView(
                probe: probe,
                isEditable: true
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 120, height: 100)
        layoutComposer(host)

        let scrollView = try XCTUnwrap(
            firstDescendant(of: NSScrollView.self, in: host)
        )
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)

        textView.string = "one two three four five"
        textView.didChangeText()
        layoutComposer(host)
        XCTAssertGreaterThan(
            probe.height,
            ConversationBubbleMetrics.appKitLineHeight
        )
        XCTAssertLessThan(probe.height, 100)

        textView.string = String(repeating: "wrapped editable input ", count: 80)
        textView.didChangeText()
        layoutComposer(host)
        XCTAssertEqual(probe.height, 100, accuracy: 0.5)

        scrollComposerToTop(scrollView)
        textView.string += "Newest typed tail."
        textView.didChangeText()
        layoutComposer(host)

        XCTAssertTrue(composerIsAtDocumentEnd(scrollView))
        XCTAssertEqual(probe.text, textView.string)
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
    }

    @MainActor
    func testProgrammaticVoiceTranscriptUsesSameHeightAndEndFollowing() throws {
        let probe = ConversationComposerProbe(text: "Short transcript")
        let host = NSHostingView(
            rootView: ConversationComposerProbeView(
                probe: probe,
                isEditable: false
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 120, height: 100)
        layoutComposer(host)

        probe.text = String(repeating: "recognized voice transcript ", count: 80)
        layoutComposer(host)

        let scrollView = try XCTUnwrap(
            firstDescendant(of: NSScrollView.self, in: host)
        )
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
        XCTAssertEqual(probe.height, 100, accuracy: 0.5)

        scrollComposerToTop(scrollView)
        probe.text += " Newest recognized tail."
        layoutComposer(host)

        XCTAssertTrue(composerIsAtDocumentEnd(scrollView))
        XCTAssertFalse(textView.isEditable)
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
    }

    @MainActor
    func testRapidProgrammaticVoiceUpdatesPublishTheLatestHeight() throws {
        let probe = ConversationComposerProbe(text: "Short transcript")
        let host = NSHostingView(
            rootView: ConversationComposerProbeView(
                probe: probe,
                isEditable: false
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 120, height: 100)
        layoutComposer(host)

        let longTranscript = String(
            repeating: "recognized voice transcript ",
            count: 80
        )
        probe.text = longTranscript
        host.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(
            firstDescendant(of: NSTextView.self, in: host)
        )
        XCTAssertEqual(textView.string, longTranscript)
        XCTAssertEqual(
            probe.height,
            ConversationBubbleMetrics.appKitLineHeight,
            accuracy: 0.5
        )

        probe.text = "Latest transcript"
        host.layoutSubtreeIfNeeded()
        layoutComposer(host)

        XCTAssertEqual(
            probe.height,
            ConversationBubbleMetrics.appKitLineHeight,
            accuracy: 0.5
        )
    }
}
