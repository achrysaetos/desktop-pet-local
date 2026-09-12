import Testing
@testable import DesktopPetLocal

@Test func renderPolicyFollowsPauseAndActivity() {
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: true, phase: .streaming)
            == .suspended
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .streaming)
            == .active
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .working)
            == .active
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .ready)
            == .idle
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .connecting)
            == .idle
    )
}
