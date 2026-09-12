import Testing
@testable import DesktopPetLocal

@Test func mirroredLayoutPutsComposerNearestTheCharacter() {
    #expect(ChatSurfaceLayout.sections(for: .above) == [.replies, .composer])
    #expect(ChatSurfaceLayout.sections(for: .below) == [.composer, .replies])
}

@MainActor
@Test func panelUsesTheSharedSurfaceMetrics() {
    #expect(ChatPanel.surfaceWidth == 340)
    #expect(ChatPanel.minimumHeight == 120)
    #expect(ChatPanel.maximumHeight == 300)
}
