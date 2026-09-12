import XCTest
@testable import DesktopPet

final class MCPFormDescriptorTests: XCTestCase {
    func testPrimitiveObjectSchemaBuildsTypedContent() throws {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object(["type": .string("string"), "default": .string("Ada")]),
                "count": .object(["type": .string("integer")]),
                "enabled": .object(["type": .string("boolean"), "default": .bool(true)]),
            ]),
        ])
        let descriptor = MCPFormDescriptor(schema: schema)

        XCTAssertFalse(descriptor.requiresRawJSON)
        XCTAssertEqual(descriptor.fields.map(\.name), ["count", "enabled", "name"])
        XCTAssertEqual(
            try descriptor.content(from: [
                "name": "Grace",
                "count": "3",
                "enabled": "false",
            ]),
            .object([
                "name": .string("Grace"),
                "count": .number(3),
                "enabled": .bool(false),
            ])
        )
    }

    func testNestedSchemaUsesValidatedRawJSONFallback() throws {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "nested": .object([
                    "type": .string("object"),
                    "properties": .object(["value": .object(["type": .string("string")])]),
                ]),
            ]),
        ])
        let descriptor = MCPFormDescriptor(schema: schema)

        XCTAssertTrue(descriptor.requiresRawJSON)
        XCTAssertEqual(
            try descriptor.rawContent(from: "{\"nested\":{\"value\":\"ok\"}}"),
            .object(["nested": .object(["value": .string("ok")])])
        )
        XCTAssertThrowsError(try descriptor.rawContent(from: "not json"))
    }

    func testIntegerSubmissionRejectsValuesThatLoseJSONNumberPrecision() {
        let descriptor = MCPFormDescriptor(
            schema: .object([
                "type": .string("object"),
                "properties": .object([
                    "count": .object(["type": .string("integer")]),
                ]),
            ])
        )

        XCTAssertThrowsError(
            try descriptor.content(from: ["count": "9007199254740993"])
        ) { error in
            XCTAssertEqual(error as? MCPFormError, .invalidInteger("count"))
        }
    }
}
