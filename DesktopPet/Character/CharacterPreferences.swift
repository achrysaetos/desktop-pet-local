import AppKit
import Foundation

struct CharacterNormalizedPosition: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    init?(x: Double, y: Double) {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            return nil
        }
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x
        case y
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard let value = CharacterNormalizedPosition(x: x, y: y) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "Position must be finite and normalized."
            )
        }
        self = value
    }
}

struct CharacterPreferences: Codable, Equatable, Sendable {
    static let version = 1

    var position: CharacterNormalizedPosition?
    var screenNumber: UInt32?
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var clickThrough: Bool
    var pausedAnimations: Bool
    var forceReducedMotion: Bool

    init(
        position: CharacterNormalizedPosition? = nil,
        screenNumber: UInt32? = nil,
        avatar: CharacterAvatar = .female,
        scale: CharacterScale = .medium,
        clickThrough: Bool = false,
        pausedAnimations: Bool = false,
        forceReducedMotion: Bool = false
    ) {
        self.position = position
        self.screenNumber = screenNumber
        self.avatar = avatar
        self.scale = scale
        self.clickThrough = clickThrough
        self.pausedAnimations = pausedAnimations
        self.forceReducedMotion = forceReducedMotion
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case position
        case screenNumber
        case avatar
        case scale
        case clickThrough
        case pausedAnimations
        case forceReducedMotion
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported character preferences version."
            )
        }
        position = try container.decodeIfPresent(CharacterNormalizedPosition.self, forKey: .position)
        screenNumber = try container.decodeIfPresent(UInt32.self, forKey: .screenNumber)
        avatar = try container.decode(CharacterAvatar.self, forKey: .avatar)
        scale = try container.decode(CharacterScale.self, forKey: .scale)
        clickThrough = try container.decode(Bool.self, forKey: .clickThrough)
        pausedAnimations = try container.decode(Bool.self, forKey: .pausedAnimations)
        forceReducedMotion = try container.decode(Bool.self, forKey: .forceReducedMotion)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(position, forKey: .position)
        try container.encode(screenNumber, forKey: .screenNumber)
        try container.encode(avatar, forKey: .avatar)
        try container.encode(scale, forKey: .scale)
        try container.encode(clickThrough, forKey: .clickThrough)
        try container.encode(pausedAnimations, forKey: .pausedAnimations)
        try container.encode(forceReducedMotion, forKey: .forceReducedMotion)
    }

    @discardableResult
    mutating func resetLaunchControls() -> Bool {
        guard clickThrough || pausedAnimations || forceReducedMotion else { return false }
        clickThrough = false
        pausedAnimations = false
        forceReducedMotion = false
        return true
    }
}

protocol CharacterPreferencesStoring: AnyObject {
    func load() -> CharacterPreferences
    @discardableResult func save(_ preferences: CharacterPreferences) -> Bool
}

final class UserDefaultsCharacterPreferencesStore: CharacterPreferencesStoring {
    static let key = "pet.character.preferences.v1"

    private let defaults: UserDefaults
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        encoder = JSONEncoder()
        decoder = JSONDecoder()
    }

    func load() -> CharacterPreferences {
        guard
            let data = defaults.data(forKey: Self.key),
            let preferences = try? decoder.decode(CharacterPreferences.self, from: data)
        else { return CharacterPreferences() }
        return preferences
    }

    @discardableResult
    func save(_ preferences: CharacterPreferences) -> Bool {
        guard let data = try? encoder.encode(preferences) else { return false }
        defaults.set(data, forKey: Self.key)
        return defaults.data(forKey: Self.key) == data
    }
}

protocol CharacterLegacyPositionStoring: AnyObject {
    func loadOrigin() -> NSPoint?
    func clearOrigin()
}

final class UserDefaultsCharacterLegacyPositionStore: CharacterLegacyPositionStoring {
    private enum Key {
        static let x = "pet.windowX"
        static let y = "pet.windowY"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadOrigin() -> NSPoint? {
        guard
            let x = defaults.object(forKey: Key.x) as? Double,
            let y = defaults.object(forKey: Key.y) as? Double,
            x.isFinite,
            y.isFinite
        else { return nil }
        return NSPoint(x: x, y: y)
    }

    func clearOrigin() {
        defaults.removeObject(forKey: Key.x)
        defaults.removeObject(forKey: Key.y)
    }
}
