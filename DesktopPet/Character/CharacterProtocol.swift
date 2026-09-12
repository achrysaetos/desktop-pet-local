import CoreFoundation
import Foundation

enum CharacterProtocol {
    static let version = 3
    static let handlerName = "desktopPetCharacter"
}

struct CanonicalUInt64: Codable, Equatable, Sendable {
    let value: UInt64

    init(_ value: UInt64) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected a canonical unsigned decimal string."
            )
        }
        self.value = value
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(value))
    }

    static func parse(_ value: String) -> UInt64? {
        guard !value.isEmpty else { return nil }
        if value == "0" { return 0 }
        guard value.first.map({ $0 >= "1" && $0 <= "9" }) == true else { return nil }
        guard value.dropFirst().allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return UInt64(value)
    }
}

enum CharacterMode: String, Codable, CaseIterable, Equatable, Sendable {
    case offline
    case connecting
    case needsFolder
    case ready
    case working
    case needsApproval
    case needsInput
    case needsAttention
    case unknown
    case error
}

enum CharacterRenderPolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case active
    case idle
    case suspended
}

enum CharacterAvatar: String, Codable, CaseIterable, Equatable, Sendable {
    case female
    case male
}

enum CharacterScale: String, Codable, CaseIterable, Equatable, Sendable {
    case small
    case medium
    case large
}

struct CharacterSnapshot: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let revision: UInt64
    let contextEpoch: UInt64
    let mode: CharacterMode
    let isStreaming: Bool
    let hasActiveTool: Bool
    let reducedMotion: Bool
    let renderPolicy: CharacterRenderPolicy
    let avatar: CharacterAvatar
    let scale: CharacterScale
    let dancing: Bool

    init(
        revision: UInt64,
        contextEpoch: UInt64,
        mode: CharacterMode,
        isStreaming: Bool,
        hasActiveTool: Bool,
        reducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        avatar: CharacterAvatar,
        scale: CharacterScale,
        dancing: Bool = false
    ) {
        protocolVersion = CharacterProtocol.version
        self.revision = revision
        self.contextEpoch = contextEpoch
        self.mode = mode
        self.isStreaming = isStreaming
        self.hasActiveTool = hasActiveTool
        self.reducedMotion = reducedMotion
        self.renderPolicy = renderPolicy
        self.avatar = avatar
        self.scale = scale
        self.dancing = dancing
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case protocolVersion
        case revision
        case contextEpoch
        case mode
        case isStreaming
        case hasActiveTool
        case reducedMotion
        case renderPolicy
        case avatar
        case scale
        case dancing
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .protocolVersion)
        guard version == CharacterProtocol.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .protocolVersion,
                in: container,
                debugDescription: "Unsupported protocol version."
            )
        }
        protocolVersion = version
        revision = try container.decode(CanonicalUInt64.self, forKey: .revision).value
        contextEpoch = try container.decode(CanonicalUInt64.self, forKey: .contextEpoch).value
        mode = try container.decode(CharacterMode.self, forKey: .mode)
        isStreaming = try container.decode(Bool.self, forKey: .isStreaming)
        hasActiveTool = try container.decode(Bool.self, forKey: .hasActiveTool)
        reducedMotion = try container.decode(Bool.self, forKey: .reducedMotion)
        renderPolicy = try container.decode(CharacterRenderPolicy.self, forKey: .renderPolicy)
        avatar = try container.decode(CharacterAvatar.self, forKey: .avatar)
        scale = try container.decode(CharacterScale.self, forKey: .scale)
        dancing = try container.decode(Bool.self, forKey: .dancing)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(CanonicalUInt64(revision), forKey: .revision)
        try container.encode(CanonicalUInt64(contextEpoch), forKey: .contextEpoch)
        try container.encode(mode, forKey: .mode)
        try container.encode(isStreaming, forKey: .isStreaming)
        try container.encode(hasActiveTool, forKey: .hasActiveTool)
        try container.encode(reducedMotion, forKey: .reducedMotion)
        try container.encode(renderPolicy, forKey: .renderPolicy)
        try container.encode(avatar, forKey: .avatar)
        try container.encode(scale, forKey: .scale)
        try container.encode(dancing, forKey: .dancing)
    }

    var propertyList: [String: Any] {
        [
            "protocolVersion": protocolVersion,
            "revision": String(revision),
            "contextEpoch": String(contextEpoch),
            "mode": mode.rawValue,
            "isStreaming": isStreaming,
            "hasActiveTool": hasActiveTool,
            "reducedMotion": reducedMotion,
            "renderPolicy": renderPolicy.rawValue,
            "avatar": avatar.rawValue,
            "scale": scale.rawValue,
            "dancing": dancing,
        ]
    }
}

enum CharacterEventKind: String, Codable, CaseIterable, Equatable, Sendable {
    case turnCompleted
    case turnFailed
    case turnInterrupted
    case requestArrived
    case exceptionalSuccess
}

struct CharacterEvent: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let sequence: UInt64
    let contextEpoch: UInt64
    let kind: CharacterEventKind

    init(
        sequence: UInt64,
        contextEpoch: UInt64,
        kind: CharacterEventKind
    ) {
        protocolVersion = CharacterProtocol.version
        self.sequence = sequence
        self.contextEpoch = contextEpoch
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case protocolVersion
        case sequence
        case contextEpoch
        case kind
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .protocolVersion)
        guard version == CharacterProtocol.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .protocolVersion,
                in: container,
                debugDescription: "Unsupported protocol version."
            )
        }
        protocolVersion = version
        sequence = try container.decode(CanonicalUInt64.self, forKey: .sequence).value
        contextEpoch = try container.decode(CanonicalUInt64.self, forKey: .contextEpoch).value
        kind = try container.decode(CharacterEventKind.self, forKey: .kind)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(CanonicalUInt64(sequence), forKey: .sequence)
        try container.encode(CanonicalUInt64(contextEpoch), forKey: .contextEpoch)
        try container.encode(kind, forKey: .kind)
    }

    var propertyList: [String: Any] {
        [
            "protocolVersion": protocolVersion,
            "sequence": String(sequence),
            "contextEpoch": String(contextEpoch),
            "kind": kind.rawValue,
        ]
    }
}

struct CharacterPointer: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    init?(x: Double, y: Double) {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            return nil
        }
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case x
        case y
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard let value = CharacterPointer(x: x, y: y) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "Pointer coordinates must be finite and normalized."
            )
        }
        self = value
    }

    var propertyList: [String: Any] { ["x": x, "y": y] }
}

enum CharacterLoadFailureCategory: String, CaseIterable, Equatable, Sendable {
    case asset
    case bootstrap
    case `protocol`
    case runtime
    case webgl
    case unknown
}

enum CharacterRendererMessage: Equatable, Sendable {
    case ready(runtimeID: String)
    case loadFailed(category: CharacterLoadFailureCategory, diagnostic: String)
    case contextLost
    case contextRestored
}

enum CharacterRendererMessageValidationError: Error, Equatable, Sendable {
    case invalid
}

enum CharacterRendererMessageValidator {
    static let maximumDiagnosticUTF8Bytes = 128
    static let maximumRuntimeIDUTF8Bytes = 128

    static func validate(
        _ body: Any
    ) -> Result<CharacterRendererMessage, CharacterRendererMessageValidationError> {
        guard let object = body as? [String: Any], let kind = object["kind"] as? String else {
            return .failure(.invalid)
        }
        switch kind {
        case "ready":
            guard
                hasExactKeys(object, ["kind", "runtimeID", "protocolVersion"]),
                exactInteger(object["protocolVersion"]) == CharacterProtocol.version,
                let runtimeID = object["runtimeID"] as? String,
                !runtimeID.isEmpty,
                runtimeID.utf8.count <= maximumRuntimeIDUTF8Bytes
            else { return .failure(.invalid) }
            return .success(.ready(runtimeID: runtimeID))

        case "loadFailed":
            guard
                hasExactKeys(object, ["kind", "category", "diagnostic"]),
                let rawCategory = object["category"] as? String,
                let category = CharacterLoadFailureCategory(rawValue: rawCategory),
                let diagnostic = object["diagnostic"] as? String,
                diagnostic.utf8.count <= maximumDiagnosticUTF8Bytes
            else { return .failure(.invalid) }
            return .success(.loadFailed(category: category, diagnostic: diagnostic))

        case "contextLost":
            guard hasExactKeys(object, ["kind"]) else { return .failure(.invalid) }
            return .success(.contextLost)

        case "contextRestored":
            guard hasExactKeys(object, ["kind"]) else { return .failure(.invalid) }
            return .success(.contextRestored)

        default:
            return .failure(.invalid)
        }
    }

    private static func hasExactKeys(_ object: [String: Any], _ keys: Set<String>) -> Bool {
        Set(object.keys) == keys
    }

    private static func exactInteger(_ value: Any?) -> Int? {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double, let result = Int(exactly: double) else {
            return nil
        }
        return result
    }
}

private struct ArbitraryCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

private func requireExactKeys(_ expected: [String], from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: ArbitraryCodingKey.self)
    guard Set(container.allKeys.map(\.stringValue)) == Set(expected) else {
        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Object keys did not match the protocol schema."
            )
        )
    }
}
