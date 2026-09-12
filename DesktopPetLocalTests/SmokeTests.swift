import Testing
@testable import DesktopPetLocal

@Test func sharedCharacterProtocolIsCompiledIntoTheNewTarget() {
    #expect(CharacterProtocol.version == 3)
}
