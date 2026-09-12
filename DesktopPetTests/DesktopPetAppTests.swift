import XCTest
@testable import DesktopPet

@MainActor
final class DesktopPetAppTests: XCTestCase {
    func testTerminationSequenceShutsDownSessionBeforeDisposingUI() async {
        var actions: [String] = []

        await DesktopPetTerminationSequence.run(
            shutdownSession: {
                actions.append("session-shutdown")
            },
            disposeUI: {
                actions.append("ui-dispose")
            }
        )

        XCTAssertEqual(actions, ["session-shutdown", "ui-dispose"])
    }
}
