import XCTest
@testable import DesktopPet

final class ProtocolTypesTests: XCTestCase {
    func testJSONValueRoundTripsNestedPayload() throws {
        let value: JSONValue = .object([
            "name": .string("pet"),
            "enabled": .bool(true),
            "count": .number(2),
            "items": .array([.null, .string("ok")]),
        ])

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)

        XCTAssertEqual(decoded, value)
    }

    func testRPCIDDecodesIntegerAndStringIDs() throws {
        XCTAssertEqual(try JSONDecoder().decode(RPCID.self, from: Data("42".utf8)), .integer(42))
        XCTAssertEqual(try JSONDecoder().decode(RPCID.self, from: Data("\"request-7\"".utf8)), .string("request-7"))
    }

    func testIntegerViewsRejectInexactOrOutOfRangeNumbers() {
        XCTAssertEqual(JSONValue.number(42).integerValue, 42)
        XCTAssertNil(JSONValue.number(1.5).integerValue)
        XCTAssertNil(JSONValue.number(Double(Int.max)).integerValue)
        XCTAssertNil(JSONValue.number(Double(Int64.max)).rpcIDValue)
    }
}
