import Foundation
import Testing
@testable import DesktopPetLocal

private func catalogEntry(_ id: String, _ name: String) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: id,
        displayName: name,
        fileName: "\(id).gguf",
        url: URL(string: "https://example.com/\(id).gguf")!,
        sha256: String(repeating: "a", count: 64),
        byteCount: 1,
        contextLength: 8192,
        minimumMemoryGB: 8
    )
}

@Test func serverLabelReflectsAvailability() {
    #expect(MenuSnapshotBuilder.serverLabel(.ready) == "ready")
    #expect(MenuSnapshotBuilder.serverLabel(.connecting) == "starting")
    #expect(MenuSnapshotBuilder.serverLabel(.needsModel) == "needs a model")
    #expect(MenuSnapshotBuilder.serverLabel(.failed("boom")) == "failed: boom")
}

@Test func snapshotDiagnosticsNameServerModelAndFolder() {
    let snapshot = MenuSnapshotBuilder.make(
        availability: .ready,
        selectedModelID: "b",
        models: [catalogEntry("a", "Alpha"), catalogEntry("b", "Beta")],
        installedModelIDs: ["a"],
        conversations: [],
        selectedConversationID: nil,
        keepsLatestReplyVisible: true,
        character: MenuSnapshot.CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            effectiveReducedMotion: false,
            dancing: false,
            canRetryCharacter: false
        ),
        modelsDirectory: "/tmp/models"
    )
    #expect(snapshot.diagnostics.contains("Server: ready"))
    #expect(snapshot.diagnostics.contains("Model: Beta"))
    #expect(snapshot.diagnostics.contains("/tmp/models"))
    #expect(snapshot.installedModelIDs == ["a"])
    #expect(snapshot.keepsLatestReplyVisible == true)
}

@Test func snapshotCarriesCheckmarkInputs() {
    let snapshot = MenuSnapshotBuilder.make(
        availability: .needsModel,
        selectedModelID: nil,
        models: [catalogEntry("a", "Alpha")],
        installedModelIDs: [],
        conversations: [
            ConversationSummary(id: "c1", title: "First", updatedAt: Date())
        ],
        selectedConversationID: "c1",
        keepsLatestReplyVisible: false,
        character: MenuSnapshot.CharacterSection(
            avatar: .male,
            scale: .small,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            effectiveReducedMotion: true,
            dancing: false,
            canRetryCharacter: true
        ),
        modelsDirectory: "/tmp/models"
    )
    #expect(snapshot.selectedConversationID == "c1")
    #expect(snapshot.keepsLatestReplyVisible == false)
    #expect(snapshot.character.avatar == .male)
    #expect(snapshot.character.canRetryCharacter == true)
    #expect(snapshot.diagnostics.contains("Model: none selected"))
}
