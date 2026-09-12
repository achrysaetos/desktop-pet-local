import XCTest
@testable import DesktopPet

final class PetPreferencesTests: XCTestCase {
    func testUserDefaultsStorePersistsFolderAndThreadAsOnePreferenceSnapshot() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        let expected = PetPreferences(
            selectedFolderPath: "/tmp/project",
            threadID: "thread-1"
        )

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }

    func testLatestReplyPersistenceDefaultsOnAndRoundTripsOff() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)

        XCTAssertTrue(store.load().keepsLatestReplyVisible)
        var preferences = store.load()
        preferences.keepsLatestReplyVisible = false
        store.save(preferences)
        XCTAssertFalse(store.load().keepsLatestReplyVisible)
    }

    func testVoiceDisclosureIdentifierDefaultsNilAndRoundTrips() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        XCTAssertNil(store.load().voiceDisclosureID)

        var preferences = store.load()
        preferences.voiceDisclosureID = LiveVoiceDisclosure.currentID
        store.save(preferences)

        XCTAssertEqual(
            store.load().voiceDisclosureID,
            "codex-0.145.0-sqlite-v1"
        )
    }
}
