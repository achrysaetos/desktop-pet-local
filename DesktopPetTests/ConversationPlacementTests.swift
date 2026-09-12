import AppKit
import XCTest
@testable import DesktopPet

final class ConversationPlacementTests: XCTestCase {
    func testResetPositionPlacesConversationAboveWithEighteenPercentOverlap() {
        let visible = NSRect(x: 0, y: 0, width: 1_600, height: 1_000)
        let characterSize = CharacterScale.medium.windowSize
        let characterFrame = NSRect(
            origin: CharacterPlacement.resetOrigin(size: characterSize, in: visible),
            size: characterSize
        )

        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 80),
            characterFrame: characterFrame,
            visibleFrame: visible
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame.origin.x, 1_288, accuracy: 0.001)
        XCTAssertEqual(placement.frame.origin.y, 888.64, accuracy: 0.001)
        XCTAssertEqual(placement.frame.size, NSSize(width: 300, height: 80))
    }

    func testPrefersCenteredPlacementAboveThenUsesMirroredBelowCandidate() {
        let visible = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let surface = NSSize(width: 300, height: 100)

        let above = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: NSRect(x: 500, y: 300, width: 220, height: 352),
            visibleFrame: visible
        )
        XCTAssertEqual(above.side, .above)
        XCTAssertEqual(above.frame.origin.x, 460, accuracy: 0.001)
        XCTAssertEqual(above.frame.origin.y, 588.64, accuracy: 0.001)
        XCTAssertEqual(above.frame.size, surface)

        let below = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: NSRect(x: 500, y: 650, width: 220, height: 240),
            visibleFrame: visible
        )
        XCTAssertEqual(below.side, .below)
        XCTAssertEqual(below.frame, NSRect(x: 460, y: 593.2, width: 300, height: 100))
    }

    func testAboveAndBelowCandidatesUseEqualCharacterOverlap() {
        let visible = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let surface = NSSize(width: 300, height: 100)
        let lowerCharacter = NSRect(x: 500, y: 20, width: 220, height: 200)
        let upperCharacter = NSRect(x: 500, y: 680, width: 220, height: 200)
        let expectedOverlap = lowerCharacter.height
            * CharacterPlacement.conversationOverlapRatio

        let above = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: lowerCharacter,
            visibleFrame: visible
        )
        let below = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: upperCharacter,
            visibleFrame: visible
        )

        XCTAssertEqual(above.side, .above)
        XCTAssertEqual(below.side, .below)
        XCTAssertEqual(
            lowerCharacter.maxY - above.frame.minY,
            expectedOverlap,
            accuracy: 0.001
        )
        XCTAssertEqual(
            below.frame.maxY - upperCharacter.minY,
            expectedOverlap,
            accuracy: 0.001
        )
        XCTAssertEqual(above.frame.minY + below.frame.maxY, 900, accuracy: 0.001)
    }

    func testClampsSurfaceSizeAndChoosesMirroredRoomOnAnUnusuallySmallScreen() {
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 200),
            characterFrame: NSRect(x: 100, y: 70, width: 50, height: 50),
            visibleFrame: NSRect(x: 0, y: 0, width: 250, height: 180)
        )

        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(placement.frame, NSRect(x: 12, y: 12, width: 226, height: 156))
    }
}
