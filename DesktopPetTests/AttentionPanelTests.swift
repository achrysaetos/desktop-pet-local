import AppKit
import SwiftUI
import XCTest
@testable import DesktopPet

@MainActor
final class AttentionPanelTests: XCTestCase {
    func testGeometryClampsToSharedSurfaceBounds() {
        let visible = NSRect(x: 0, y: 0, width: 800, height: 700)

        XCTAssertEqual(
            AttentionPanelGeometry.size(contentHeight: 188, visibleFrame: visible),
            NSSize(width: 300, height: 188)
        )
        XCTAssertEqual(
            AttentionPanelGeometry.size(contentHeight: 900, visibleFrame: visible),
            NSSize(width: 300, height: 300)
        )
    }

    func testGeometryHonorsMinimumHeightAndSmallScreenInsets() {
        XCTAssertEqual(
            AttentionPanelGeometry.size(
                contentHeight: 0,
                visibleFrame: NSRect(x: 0, y: 0, width: 240, height: 200)
            ),
            NSSize(width: 216, height: 44)
        )
        XCTAssertEqual(
            AttentionPanelGeometry.size(
                contentHeight: 900,
                visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 300)
            ),
            NSSize(width: 300, height: 276)
        )
    }

    func testReportedContentHeightOverridesAnOlderFittingEstimate() {
        var measurement = AttentionPanelContentMeasurement()

        XCTAssertEqual(measurement.heightForPresentation(fittingHeight: 188), 188)
        XCTAssertNil(measurement.reportedHeight)

        XCTAssertTrue(measurement.report(236))
        XCTAssertEqual(measurement.heightForPresentation(fittingHeight: 188), 236)
        XCTAssertEqual(measurement.reportedHeight, 236)
    }

    func testRefitPolicySkipsAFrameAlreadyClampedToTheMaximumHeight() {
        let visible = NSRect(x: 0, y: 0, width: 800, height: 700)
        let character = NSRect(x: 100, y: 300, width: 220, height: 352)
        let currentFrame = NSRect(
            x: 60,
            y: character.minY
                + character.height * CharacterPlacement.conversationOverlapRatio
                - 300,
            width: 300,
            height: 300
        )

        XCTAssertNil(
            AttentionPanelRefitPolicy.frameToApply(
                contentHeight: 900,
                currentFrame: currentFrame,
                characterFrame: character,
                visibleFrame: visible
            )
        )
    }

    func testPanelStartsHiddenAndAutomaticPresentationDoesNotMakeItKey() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }

        XCTAssertFalse(controller.isVisible)

        session.receive(.pendingRequest(attentionRequest(id: .integer(1))))

        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.panel.isKeyWindow)
    }

    func testPanelShowsForRawRequestAndHidesOnlyAfterResolution() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        XCTAssertFalse(controller.isVisible)

        let request = attentionRequest(id: .integer(2))
        session.receive(.pendingRequest(request))
        XCTAssertTrue(controller.isVisible)

        await session.answer(request, with: .approval(.decline))
        XCTAssertTrue(session.presentationState.pendingAttentionRequests.isEmpty)
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertTrue(controller.isVisible)

        session.receive(
            .requestResolved(threadId: "attention-thread", requestId: request.id)
        )
        XCTAssertFalse(controller.isVisible)
    }

    func testPanelRemainsVisibleAcrossReplacementAndFocusLoss() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }

        let original = attentionRequest(id: .integer(3), command: "pwd")
        let replacement = attentionRequest(id: .integer(3), command: "git status")
        session.receive(.pendingRequest(original))
        session.receive(.pendingRequest(replacement))

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: controller.panel
        )

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(session.pendingRequests, [replacement])
    }

    func testMultipleRequestsReuseOnePanelUntilTheFinalResolution() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        let originalPanel = controller.panel
        let first = attentionRequest(id: .integer(4))
        let second = attentionRequest(id: .integer(5), command: "git diff")

        session.receive(.pendingRequest(first))
        session.receive(.pendingRequest(second))
        XCTAssertTrue(controller.panel === originalPanel)
        XCTAssertTrue(controller.isVisible)

        session.receive(
            .requestResolved(threadId: "attention-thread", requestId: first.id)
        )
        XCTAssertTrue(controller.isVisible)

        session.receive(
            .requestResolved(threadId: "attention-thread", requestId: second.id)
        )
        XCTAssertFalse(controller.isVisible)
    }

    func testFailedResponseLeavesRequestVisibleAndActionable() async {
        let session = makeAttentionSession(
            service: AttentionTestService(responseError: AttentionTestError.responseFailed)
        )
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        let request = attentionRequest(id: .integer(6))
        session.receive(.pendingRequest(request))

        await session.answer(request, with: .approval(.decline))

        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
        XCTAssertEqual(
            session.presentationState.pendingAttentionRequests.map(\.id),
            [request.id]
        )
        XCTAssertTrue(controller.isVisible)
    }

    func testFocusPendingRequestDoesNothingForAnEmptyQueue() {
        let controller = AttentionPanelController(session: makeAttentionSession())
        defer { controller.dispose() }
        let initialFrame = controller.panel.frame

        controller.focusPendingRequest()

        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.panel.isKeyWindow)
        XCTAssertEqual(controller.panel.frame, initialFrame)
    }

    func testFocusPendingRequestMakesTheExistingAttentionPanelKey() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        session.receive(.pendingRequest(attentionRequest(id: .integer(7))))
        XCTAssertFalse(controller.panel.isKeyWindow)
        let becameKey = expectation(
            forNotification: NSWindow.didBecomeKeyNotification,
            object: controller.panel
        )

        controller.focusPendingRequest()

        await fulfillment(of: [becameKey], timeout: 1)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.panel.isKeyWindow)
    }

    func testHiddenPanelStoresLatestAnchorWithoutRefittingUntilNextPresentation() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        let hiddenFrame = controller.panel.frame

        controller.setAnchor(
            characterFrame: NSRect(x: 100, y: 300, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_200, height: 900)
        )
        controller.setAnchor(
            characterFrame: NSRect(x: 1_500, y: 300, width: 220, height: 352),
            visibleFrame: NSRect(x: 1_000, y: 0, width: 1_200, height: 900)
        )

        XCTAssertEqual(controller.panel.frame, hiddenFrame)

        session.receive(.pendingRequest(attentionRequest(id: .integer(8))))

        XCTAssertEqual(controller.panel.frame.origin.x, 1_460, accuracy: 0.001)
        XCTAssertTrue(controller.isVisible)
    }

    func testVisiblePanelRefitsImmediatelyWhenAnchorChanges() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        defer { controller.dispose() }
        session.receive(.pendingRequest(attentionRequest(id: .integer(9))))

        controller.setAnchor(
            characterFrame: NSRect(x: 1_500, y: 300, width: 220, height: 352),
            visibleFrame: NSRect(x: 1_000, y: 0, width: 1_200, height: 900)
        )

        XCTAssertEqual(controller.panel.frame.origin.x, 1_460, accuracy: 0.001)
    }

    func testDisposeHidesPanelAndPreventsLaterRequestsFromReopeningIt() async {
        let session = makeAttentionSession()
        await session.connect()
        let controller = AttentionPanelController(session: session)
        session.receive(.pendingRequest(attentionRequest(id: .integer(10))))
        XCTAssertTrue(controller.isVisible)

        controller.dispose()
        controller.dispose()
        session.receive(.pendingRequest(attentionRequest(id: .integer(11))))

        XCTAssertFalse(controller.isVisible)
    }

    func testPendingRequestObservationDoesNotRetainController() {
        let session = makeAttentionSession()
        weak var controller: AttentionPanelController?

        do {
            let retainedController = AttentionPanelController(session: session)
            controller = retainedController
        }

        XCTAssertNil(controller)
    }
}

@MainActor
private func makeAttentionSession(
    service: AttentionTestService = AttentionTestService()
) -> PetSession {
    PetSession(
        serviceFactory: { service },
        preferencesStore: AttentionTestPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp")
        )
    )
}

private func attentionRequest(
    id: RPCID,
    command: String = "pwd"
) -> PendingServerRequest {
    PendingServerRequest(
        id: id,
        method: "item/commandExecution/requestApproval",
        params: .object([
            "threadId": .string("attention-thread"),
            "turnId": .string("attention-turn"),
            "command": .string(command),
        ])
    )
}

private enum AttentionTestError: Error {
    case responseFailed
}

private actor AttentionTestService: CodexServing {
    private let responseError: (any Error)?

    init(responseError: (any Error)? = nil) {
        self.responseError = responseError
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        ConnectionInfo(
            codexVersion: "test",
            codexHome: nil,
            userAgent: nil,
            warning: nil,
            liveVoiceAvailability: .unavailable(
                .unsupportedCodexVersion(
                    expected: CodexVersionPolicy.verifiedVersion,
                    detected: "test"
                )
            )
        )
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        []
    }

    func listModels() async throws -> [ModelOption] { [] }

    func startThread(cwd: String) async throws -> ThreadInfo {
        ThreadInfo(
            id: "attention-thread",
            cwd: cwd,
            runtimeStatus: .idle,
            model: nil,
            sandbox: nil,
            approvalPolicy: nil
        )
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try await startThread(cwd: cwd)
    }

    func unsubscribeThread(threadId: String) async throws {}

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        TurnInfo(id: "turn")
    }

    func steerTurn(
        threadId: String,
        expectedTurnId: String,
        text: String
    ) async throws {}

    func interrupt(threadId: String, turnId: String) async throws {}

    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        AttentionStubLiveVoiceRemoteSession()
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        if let responseError { throw responseError }
    }

    func disconnect() async {}
}

private struct AttentionStubLiveVoiceRemoteSession:
    LiveVoiceRemoteSession
{
    func waitUntilStarted() async throws {}
    func admitStop() async throws {}
}

private final class AttentionTestPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences: PetPreferences

    init(preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}
