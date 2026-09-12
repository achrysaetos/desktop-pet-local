import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class AppMenuBehaviorTests: XCTestCase {
    func testApplicationMenuDoesNotExposeSettingsShortcut() throws {
        let applicationMenu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let settingsCommand = applicationMenu.items.first {
            $0.isEnabled
                && $0.keyEquivalent == ","
                && $0.keyEquivalentModifierMask.contains(.command)
        }

        XCTAssertNil(settingsCommand)
    }
}
