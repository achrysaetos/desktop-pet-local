import XCTest
@testable import DesktopPet

@MainActor
final class CharacterStateAdapterTests: XCTestCase {
    func testHydrationAndNewRuntimeAreSilentWhileNewRequestsEmitOnce() {
        let scheduler = ManualCharacterDebounceScheduler()
        var events: [CharacterEvent] = []
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        let approval = PetPresentationRequest(id: .integer(1), kind: .commandApproval)
        let input = PetPresentationRequest(id: .string("question"), kind: .userInput)

        adapter.hydrate(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        adapter.update(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        adapter.runtimeBecameReady(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(snapshots.last?.mode, .needsApproval)

        adapter.update(
            presentation: state(health: .needsAttention, requests: [approval, input]),
            configuration: .default
        )
        adapter.update(
            presentation: state(health: .needsAttention, requests: [approval, input]),
            configuration: .default
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].sequence, 0)
        XCTAssertEqual(events[0].contextEpoch, snapshots.last?.contextEpoch)
        XCTAssertEqual(events[0].kind, .requestArrived)
    }

    func testContextEpochAdvancesForTaskAndTurnAndCompletionIsAlwaysOrdinary() {
        var snapshots: [CharacterSnapshot] = []
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)
        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", petOwnsTurn: true),
            configuration: .default
        )
        let turnEpoch = snapshots.last!.contextEpoch
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted)
        XCTAssertEqual(events.last?.contextEpoch, turnEpoch)

        adapter.update(
            presentation: state(health: .working, taskID: "task-2", turnID: "turn-2"),
            configuration: .default
        )
        XCTAssertGreaterThan(snapshots.last!.contextEpoch, turnEpoch)
        XCTAssertEqual(snapshots.last!.contextEpoch, turnEpoch + 1)
    }

    func testExceptionalSuccessIsExplicitAndUsesCurrentContext() {
        var snapshots: [CharacterSnapshot] = []
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        adapter.exceptionalSuccess()

        XCTAssertEqual(events, [
            CharacterEvent(
                sequence: 0,
                contextEpoch: snapshots.last!.contextEpoch,
                kind: .exceptionalSuccess
            ),
        ])
    }

    func testRequestAndTerminalDedupeResetWithinEachNewTurnEpoch() {
        var events: [CharacterEvent] = []
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        let approval = PetPresentationRequest(id: .integer(9), kind: .fileApproval)
        adapter.hydrate(presentation: state(), configuration: .default)

        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", requests: [approval]),
            configuration: .default
        )
        let firstEpoch = snapshots.last!.contextEpoch
        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", requests: [approval]),
            configuration: .default
        )
        adapter.update(
            presentation: state(turnStatus: .failed, requests: [approval]),
            configuration: .default
        )
        adapter.update(
            presentation: state(turnStatus: .failed, requests: [approval]),
            configuration: .default
        )

        adapter.update(
            presentation: state(health: .working, turnID: "turn-2", requests: [approval]),
            configuration: .default
        )
        let secondEpoch = snapshots.last!.contextEpoch
        adapter.update(
            presentation: state(turnStatus: .failed, requests: [approval]),
            configuration: .default
        )

        XCTAssertGreaterThan(secondEpoch, firstEpoch)
        XCTAssertEqual(events.map(\.kind), [
            .requestArrived, .turnFailed, .requestArrived, .turnFailed,
        ])
        XCTAssertEqual(events.map(\.contextEpoch), [
            firstEpoch, firstEpoch, secondEpoch, secondEpoch,
        ])
    }

    func testTerminalEventIsPublishedAfterItsAuthoritativeSnapshotConfiguration() {
        var callbacks: [String] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            onSnapshot: { snapshot in
                callbacks.append("snapshot:\(snapshot.contextEpoch):\(snapshot.dancing)")
            },
            onEvent: { event in
                callbacks.append("event:\(event.contextEpoch):\(event.kind.rawValue)")
            }
        )
        adapter.hydrate(presentation: state(), configuration: .default)
        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", petOwnsTurn: true),
            configuration: .default
        )
        callbacks.removeAll()

        adapter.update(
            presentation: state(
                health: .needsAttention,
                turnStatus: .completed,
                requests: [PetPresentationRequest(id: .integer(1), kind: .fileApproval)]
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: false,
                renderPolicy: .active,
                avatar: .female,
                scale: .medium,
                dancing: true
            )
        )

        let epoch = adapter.snapshot!.contextEpoch
        XCTAssertEqual(callbacks, [
            "snapshot:\(epoch):true",
            "event:\(epoch):turnCompleted",
            "event:\(epoch):requestArrived",
        ])
    }

    func testTerminalKindsRemainDistinct() {
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        for (turnID, status) in [
            ("turn-1", PetPresentationTurnStatus.completed),
            ("turn-2", .interrupted),
            ("turn-3", .failed),
        ] {
            adapter.update(
                presentation: state(health: .working, turnID: turnID),
                configuration: .default
            )
            adapter.update(presentation: state(turnStatus: status), configuration: .default)
        }

        XCTAssertEqual(events.map(\.kind), [.turnCompleted, .turnInterrupted, .turnFailed])
    }

    func testStreamingDebounceIsGenerationSafeAndReducedMotionIsOnlyAModifier() {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { _ in }
        )
        adapter.hydrate(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 0
            ),
            configuration: .default
        )

        let modified = CharacterSnapshotConfiguration(
            reducedMotion: true,
            renderPolicy: .idle,
            avatar: .male,
            scale: .large
        )
        adapter.update(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 1
            ),
            configuration: modified
        )
        adapter.update(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 2
            ),
            configuration: modified
        )

        XCTAssertEqual(scheduler.delays, [0.7, 0.7])
        XCTAssertTrue(snapshots.last?.isStreaming == true)
        XCTAssertEqual(snapshots.last?.reducedMotion, true)
        XCTAssertEqual(snapshots.last?.renderPolicy, .idle)
        scheduler.fire(at: 0)
        XCTAssertTrue(snapshots.last?.isStreaming == true)
        scheduler.fire(at: 1)
        XCTAssertFalse(snapshots.last?.isStreaming == true)
    }

    func testSnapshotStreamingIsOrdinaryStreamingOrLiveAssistantSpeaking() {
        let cases: [(ordinaryStreaming: Bool, liveAssistantSpeaking: Bool, expected: Bool)] = [
            (false, false, false),
            (true, false, true),
            (false, true, true),
            (true, true, true),
        ]

        for testCase in cases {
            let adapter = CharacterStateAdapter(
                scheduler: ManualCharacterDebounceScheduler(),
                onSnapshot: { _ in },
                onEvent: { _ in }
            )
            adapter.hydrate(
                presentation: state(
                    health: .working,
                    turnID: "turn-1",
                    petOwnsTurn: true,
                    responseRevision: 0
                ),
                liveAssistantSpeaking: false,
                configuration: .default
            )
            adapter.update(
                presentation: state(
                    health: .working,
                    turnID: "turn-1",
                    petOwnsTurn: true,
                    responseRevision: testCase.ordinaryStreaming ? 1 : 0
                ),
                liveAssistantSpeaking: testCase.liveAssistantSpeaking,
                configuration: .default
            )

            XCTAssertEqual(
                adapter.snapshot?.isStreaming,
                testCase.expected,
                "ordinary=\(testCase.ordinaryStreaming), live=\(testCase.liveAssistantSpeaking)"
            )
        }
    }

    func testLiveAssistantSpeakingAppliesImmediatelyWithoutOrdinaryDebounce() {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { _ in }
        )
        adapter.hydrate(
            presentation: state(),
            liveAssistantSpeaking: false,
            configuration: .default
        )

        adapter.update(
            presentation: state(),
            liveAssistantSpeaking: true,
            configuration: .default
        )
        XCTAssertTrue(snapshots.last?.isStreaming == true)
        XCTAssertTrue(scheduler.delays.isEmpty)

        adapter.update(
            presentation: state(),
            liveAssistantSpeaking: false,
            configuration: .default
        )
        XCTAssertFalse(snapshots.last?.isStreaming == true)
        XCTAssertTrue(scheduler.delays.isEmpty)
    }

    func testNonSpeakingVoiceStatesDoNotSetStreamingOrPublishSemanticNoise() {
        let states: [LiveVoiceState] = [
            .idle,
            .unavailable(.notConnected),
            .requestingPermission,
            .connecting,
            .listening(muted: false),
            .listening(muted: true),
            .stopping,
            .failed(VoiceFailure(message: "Closed", retryGate: .allowed)),
        ]

        for voiceState in states {
            var snapshots: [CharacterSnapshot] = []
            var events: [CharacterEvent] = []
            let adapter = CharacterStateAdapter(
                scheduler: ManualCharacterDebounceScheduler(),
                onSnapshot: { snapshots.append($0) },
                onEvent: { events.append($0) }
            )
            let configuration = CharacterSnapshotConfiguration(
                reducedMotion: false,
                renderPolicy: .active,
                avatar: .female,
                scale: .medium,
                dancing: true
            )
            let presentation = state(
                health: .ready,
                taskID: "task-1",
                activeToolCount: 2
            )
            adapter.hydrate(
                presentation: presentation,
                liveAssistantSpeaking: false,
                configuration: configuration
            )
            let initialSnapshotCount = snapshots.count
            let initialEpoch = adapter.snapshot?.contextEpoch

            let voicePresentation = LiveVoicePresentation(
                state: voiceState,
                userCaption: nil,
                assistantCaption: nil
            )
            adapter.update(
                presentation: presentation,
                liveAssistantSpeaking: voicePresentation.assistantIsSpeaking,
                configuration: configuration
            )

            XCTAssertFalse(adapter.snapshot?.isStreaming == true, "\(voiceState)")
            XCTAssertEqual(adapter.snapshot?.contextEpoch, initialEpoch)
            XCTAssertEqual(adapter.snapshot?.hasActiveTool, true)
            XCTAssertEqual(adapter.snapshot?.dancing, true)
            XCTAssertEqual(snapshots.count, initialSnapshotCount)
            XCTAssertTrue(events.isEmpty)
        }
    }

    private func state(
        health: PetPresentationHealth = .ready,
        taskID: String? = "task-1",
        turnID: String? = nil,
        petOwnsTurn: Bool = false,
        turnStatus: PetPresentationTurnStatus? = nil,
        responseRevision: UInt64 = 0,
        activeToolCount: Int = 0,
        requests: [PetPresentationRequest] = []
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: taskID,
            turnID: turnID,
            petOwnsTurn: petOwnsTurn,
            turnStatus: turnStatus,
            responseRevision: responseRevision,
            activeToolCount: activeToolCount,
            pendingAttentionRequests: requests
        )
    }
}

@MainActor
private final class ManualCharacterDebounceScheduler: CharacterDebounceScheduling {
    private var actions: [@MainActor () -> Void] = []
    private(set) var delays: [TimeInterval] = []

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation {
        delays.append(delay)
        actions.append(action)
        return ManualCharacterDebounceCancellation()
    }

    func fire(at index: Int) {
        actions[index]()
    }
}

private final class ManualCharacterDebounceCancellation: CharacterDebounceCancellation {
    func cancel() {}
}
