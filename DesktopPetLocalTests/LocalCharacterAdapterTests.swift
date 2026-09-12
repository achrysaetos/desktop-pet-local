import Foundation
import Testing
@testable import DesktopPetLocal

@MainActor
private final class Recorder {
    var snapshots: [CharacterSnapshot] = []
    var events: [CharacterEvent] = []
}

@MainActor
private func makeAdapter() -> (LocalCharacterAdapter, Recorder) {
    let recorder = Recorder()
    let adapter = LocalCharacterAdapter(
        onSnapshot: { recorder.snapshots.append($0) },
        onEvent: { recorder.events.append($0) }
    )
    return (adapter, recorder)
}

private func presentation(
    _ phase: LocalChatPresentation.Phase,
    conversationID: String? = "chat-1"
) -> LocalChatPresentation {
    LocalChatPresentation(conversationID: conversationID, phase: phase, errorMessage: nil)
}

@MainActor
@Test func hydratePublishesReadySnapshot() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)

    #expect(recorder.snapshots.count == 1)
    #expect(recorder.snapshots.first?.mode == .ready)
    #expect(recorder.snapshots.first?.isStreaming == false)
    #expect(recorder.snapshots.first?.hasActiveTool == false)
    #expect(recorder.events.isEmpty)
}

@MainActor
@Test func streamingMapsToWorkingMode() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)

    #expect(recorder.snapshots.last?.mode == .working)
    #expect(recorder.snapshots.last?.isStreaming == true)
}

@MainActor
@Test func completionEmitsSingleTurnCompletedEvent() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.working), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)
    adapter.update(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.ready), configuration: .default)

    #expect(recorder.events.map(\.kind) == [.turnCompleted])
}

@MainActor
@Test func failureEmitsTurnFailedEvent() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)
    adapter.update(presentation: presentation(.failed), configuration: .default)

    #expect(recorder.events.map(\.kind) == [.turnFailed])
    #expect(recorder.snapshots.last?.mode == .error)
}

@MainActor
@Test func conversationChangeAdvancesContextEpoch() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.ready, conversationID: "chat-2"), configuration: .default)

    let epochs = recorder.snapshots.map(\.contextEpoch)
    #expect(epochs == [0, 1])
}
