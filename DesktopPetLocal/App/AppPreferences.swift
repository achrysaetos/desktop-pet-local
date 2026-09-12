import Foundation

struct AppPreferences: Equatable, Sendable {
    var selectedModelID: String?
    var selectedConversationID: String?
    var keepsLatestReplyVisible: Bool = true
}

protocol AppPreferencesStoring: Sendable {
    func load() -> AppPreferences
    func save(_ preferences: AppPreferences)
}

struct UserDefaultsAppPreferencesStore: AppPreferencesStoring {
    private enum Key {
        static let selectedModelID = "local.selectedModelID"
        static let selectedConversationID = "local.selectedConversationID"
        static let keepsLatestReplyVisible = "local.keepsLatestReplyVisible"
    }

    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppPreferences {
        var preferences = AppPreferences()
        preferences.selectedModelID = defaults.string(forKey: Key.selectedModelID)
        preferences.selectedConversationID = defaults.string(forKey: Key.selectedConversationID)
        if defaults.object(forKey: Key.keepsLatestReplyVisible) != nil {
            preferences.keepsLatestReplyVisible = defaults.bool(
                forKey: Key.keepsLatestReplyVisible
            )
        }
        return preferences
    }

    func save(_ preferences: AppPreferences) {
        set(preferences.selectedModelID, forKey: Key.selectedModelID)
        set(preferences.selectedConversationID, forKey: Key.selectedConversationID)
        defaults.set(
            preferences.keepsLatestReplyVisible,
            forKey: Key.keepsLatestReplyVisible
        )
    }

    private func set(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
