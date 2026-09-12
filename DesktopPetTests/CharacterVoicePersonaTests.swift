import XCTest
@testable import DesktopPet

final class CharacterVoicePersonaTests: XCTestCase {
    func testAvatarMapsToItsLiveVoicePersona() {
        XCTAssertEqual(CharacterAvatar.female.liveVoicePersona, .maple)
        XCTAssertEqual(CharacterAvatar.male.liveVoicePersona, .cove)
    }
}
