import XCTest
@testable import DesktopPet

final class CharacterProtocolTests: XCTestCase {
    func testVoiceSemanticsDoNotExpandCharacterProtocolV3() throws {
        XCTAssertEqual(CharacterProtocol.version, 3)
        let snapshot = CharacterSnapshot(
            revision: 1,
            contextEpoch: 2,
            mode: .ready,
            isStreaming: true,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium
        )
        let event = CharacterEvent(
            sequence: 1,
            contextEpoch: 2,
            kind: .turnCompleted
        )
        let forbiddenKeys = [
            "audio",
            "sdp",
            "caption",
            "voiceState",
            "threadID",
            "realtimeSessionID",
        ]

        let snapshotObject = try jsonObject(snapshot)
        let eventObject = try jsonObject(event)
        for key in forbiddenKeys {
            XCTAssertNil(snapshotObject[key], "snapshot exposed \(key)")
            XCTAssertNil(eventObject[key], "event exposed \(key)")
        }
    }

    func testSnapshotAndEventsEncodeExactCanonicalWireShape() throws {
        let snapshot = CharacterSnapshot(
            revision: UInt64.max,
            contextEpoch: 7,
            mode: .needsApproval,
            isStreaming: true,
            hasActiveTool: true,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            dancing: true
        )
        XCTAssertEqual(
            try jsonObject(snapshot),
            [
                "protocolVersion": 3,
                "revision": "18446744073709551615",
                "contextEpoch": "7",
                "mode": "needsApproval",
                "isStreaming": true,
                "hasActiveTool": true,
                "reducedMotion": false,
                "renderPolicy": "active",
                "avatar": "female",
                "scale": "medium",
                "dancing": true,
            ] as NSDictionary
        )

        let values: [(CharacterEvent, NSDictionary)] = [
            (.init(sequence: 7, contextEpoch: 7, kind: .turnCompleted), [
                "protocolVersion": 3, "sequence": "7", "contextEpoch": "7",
                "kind": "turnCompleted",
            ]),
            (.init(sequence: 8, contextEpoch: 7, kind: .turnFailed), [
                "protocolVersion": 3, "sequence": "8", "contextEpoch": "7",
                "kind": "turnFailed",
            ]),
            (.init(sequence: 9, contextEpoch: 7, kind: .turnInterrupted), [
                "protocolVersion": 3, "sequence": "9", "contextEpoch": "7",
                "kind": "turnInterrupted",
            ]),
            (.init(sequence: 10, contextEpoch: 7, kind: .requestArrived), [
                "protocolVersion": 3, "sequence": "10", "contextEpoch": "7",
                "kind": "requestArrived",
            ]),
            (.init(sequence: UInt64.max, contextEpoch: 7, kind: .exceptionalSuccess), [
                "protocolVersion": 3,
                "sequence": "18446744073709551615",
                "contextEpoch": "7",
                "kind": "exceptionalSuccess",
            ]),
        ]
        for (event, expected) in values {
            XCTAssertEqual(try jsonObject(event), expected)
        }
    }

    func testCanonicalDecimalAndPointerDecodingAreStrict() throws {
        let decoder = JSONDecoder()
        for invalid in ["01", "+1", "-1", " 1", "1.0", "18446744073709551616"] {
            let data = Data("\"\(invalid)\"".utf8)
            XCTAssertThrowsError(try decoder.decode(CanonicalUInt64.self, from: data))
        }
        XCTAssertEqual(
            try decoder.decode(CanonicalUInt64.self, from: Data("\"0\"".utf8)).value,
            0
        )

        XCTAssertEqual(CharacterPointer(x: 0, y: 1), CharacterPointer(x: 0, y: 1))
        XCTAssertNil(CharacterPointer(x: -0.01, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: 1.01))
        XCTAssertNil(CharacterPointer(x: .nan, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: .infinity))
    }

    func testSnapshotDecodingRequiresProtocolV3CanonicalContextEpochAndExactKeys() throws {
        let valid = validSnapshot()
        XCTAssertNoThrow(try decodeSnapshot(valid))

        var protocolV2 = valid
        protocolV2["protocolVersion"] = 2
        var missingEpoch = valid
        missingEpoch.removeValue(forKey: "contextEpoch")
        var noncanonicalEpoch = valid
        noncanonicalEpoch["contextEpoch"] = "01"
        var overflowEpoch = valid
        overflowEpoch["contextEpoch"] = "18446744073709551616"
        var removedPanelSide = valid
        removedPanelSide["panelSide"] = "left"
        var extraKey = valid
        extraKey["taskTitle"] = "secret"

        for value in [
            protocolV2, missingEpoch, noncanonicalEpoch, overflowEpoch,
            removedPanelSide, extraKey,
        ] {
            XCTAssertThrowsError(try decodeSnapshot(value))
        }
    }

    func testEventDecodingRequiresProtocolV3CanonicalContextEpochAndExactKeys() throws {
        let valid: [String: Any] = [
            "protocolVersion": 3,
            "sequence": "1",
            "contextEpoch": "7",
            "kind": "turnCompleted",
        ]
        XCTAssertNoThrow(try decodeEvent(valid))

        var protocolV2 = valid
        protocolV2["protocolVersion"] = 2
        var missingEpoch = valid
        missingEpoch.removeValue(forKey: "contextEpoch")
        var noncanonicalEpoch = valid
        noncanonicalEpoch["contextEpoch"] = "+1"
        var overflowEpoch = valid
        overflowEpoch["contextEpoch"] = "18446744073709551616"
        var removedImportance = valid
        removedImportance["importance"] = "normal"
        var removedCompletion = valid
        removedCompletion["completion"] = "standard"
        var removedDance = valid
        removedDance["dance"] = "arms"
        var secret = valid
        secret["prompt"] = "secret"

        for value in [
            protocolV2, missingEpoch, noncanonicalEpoch, overflowEpoch,
            removedImportance, removedCompletion, removedDance, secret,
        ] {
            XCTAssertThrowsError(try decodeEvent(value))
        }
    }

    func testRendererCallbackValidationUsesV3ExactKeysTypesAndBounds() {
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "ready",
                "runtimeID": "runtime-1",
                "protocolVersion": 3,
            ]),
            .success(.ready(runtimeID: "runtime-1"))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "ready",
                "runtimeID": "runtime-javascript",
                "protocolVersion": NSNumber(value: 3),
            ]),
            .success(.ready(runtimeID: "runtime-javascript"))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "loadFailed",
                "category": "asset",
                "diagnostic": String(repeating: "x", count: 128),
            ]),
            .success(.loadFailed(category: .asset, diagnostic: String(repeating: "x", count: 128)))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate(["kind": "contextLost"]),
            .success(.contextLost)
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate(["kind": "contextRestored"]),
            .success(.contextRestored)
        )

        let rejected: [Any] = [
            ["kind": "ready", "runtimeID": "runtime-1", "protocolVersion": 2],
            ["kind": "ready", "runtimeID": "runtime-1", "protocolVersion": NSNumber(value: true)],
            ["kind": "ready", "runtimeID": "", "protocolVersion": 3],
            ["kind": "contextLost", "extra": "secret"],
            ["kind": "loadFailed", "category": "rawError", "diagnostic": "x"],
            ["kind": "loadFailed", "category": "asset", "diagnostic": String(repeating: "x", count: 129)],
            ["kind": "reactionCompleted", "sequence": "18446744073709551615"],
            ["kind": "reactionCompleted", "sequence": "01"],
            ["kind": "reactionCompleted", "sequence": 1],
            ["kind": "unknown"],
            "ready",
        ]
        for body in rejected {
            XCTAssertEqual(CharacterRendererMessageValidator.validate(body), .failure(.invalid))
        }
    }

    private func validSnapshot() -> [String: Any] {
        [
            "protocolVersion": 3,
            "revision": "1",
            "contextEpoch": "7",
            "mode": "ready",
            "isStreaming": false,
            "hasActiveTool": false,
            "reducedMotion": false,
            "renderPolicy": "active",
            "avatar": "female",
            "scale": "medium",
            "dancing": true,
        ]
    }

    private func jsonObject<T: Encodable>(_ value: T) throws -> NSDictionary {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func decodeSnapshot(_ value: [String: Any]) throws -> CharacterSnapshot {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(CharacterSnapshot.self, from: data)
    }

    private func decodeEvent(_ value: [String: Any]) throws -> CharacterEvent {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(CharacterEvent.self, from: data)
    }
}
