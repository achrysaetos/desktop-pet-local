import XCTest
@testable import DesktopPet

final class JSONRPCMessageTests: XCTestCase {
    func testLineFramerRetainsPartialLineAndEmitsCompleteMessages() throws {
        var framer = JSONLineFramer()

        XCTAssertEqual(try framer.append(Data("{\"id\":1".utf8)), [])
        XCTAssertEqual(
            try framer.append(Data("}\n\n{\"method\":\"ready\"}\npartial".utf8)),
            [Data("{\"id\":1}".utf8), Data("{\"method\":\"ready\"}".utf8)]
        )
        XCTAssertEqual(try framer.append(Data(" line\n".utf8)), [Data("partial line".utf8)])
        try framer.finish()
    }

    func testLineFramerPreservesInvalidUTF8ForJSONDecoding() throws {
        var framer = JSONLineFramer()
        let frames = try framer.append(Data([0xFF, 0x0A]))

        XCTAssertEqual(frames, [Data([0xFF])])
        XCTAssertThrowsError(try RPCMessageCodec.decode(try XCTUnwrap(frames.first)))
    }

    func testLineFramerRejectsOversizedAndUnterminatedFramesButIgnoresJSONWhitespace() throws {
        var oversized = JSONLineFramer(maxFrameBytes: 8)
        XCTAssertThrowsError(try oversized.append(Data("123456789\n".utf8))) { error in
            XCTAssertEqual(error as? JSONLineFramer.Error, .frameTooLarge(limit: 8))
        }

        var unterminated = JSONLineFramer()
        XCTAssertEqual(try unterminated.append(Data("{\"id\":1}".utf8)), [])
        XCTAssertThrowsError(try unterminated.finish()) { error in
            XCTAssertEqual(error as? JSONLineFramer.Error, .unterminatedFrame)
        }

        var whitespace = JSONLineFramer(maxFrameBytes: 4)
        XCTAssertEqual(try whitespace.append(Data(" \t\r     ".utf8)), [])
        try whitespace.finish()
    }

    func testLineFramerCannotHideAnOversizedFrameBehindChunkedWhitespace() throws {
        var framer = JSONLineFramer(maxFrameBytes: 8)

        XCTAssertEqual(try framer.append(Data(repeating: 0x20, count: 9)), [])
        XCTAssertThrowsError(try framer.append(Data("{}\n".utf8))) { error in
            XCTAssertEqual(error as? JSONLineFramer.Error, .frameTooLarge(limit: 8))
        }

        var whitespaceOnly = JSONLineFramer(maxFrameBytes: 8)
        XCTAssertEqual(try whitespaceOnly.append(Data(repeating: 0x20, count: 9)), [])
        XCTAssertEqual(try whitespaceOnly.append(Data("\n{}\n".utf8)), [Data("{}".utf8)])
    }

    func testClassifierDistinguishesResponseNotificationAndServerRequest() throws {
        let response = try IncomingRPCMessage.decode(line: "{\"id\":7,\"result\":{\"ok\":true},\"future\":1}")
        let notification = try IncomingRPCMessage.decode(line: "{\"method\":\"turn/started\",\"params\":{\"turn\":{\"id\":\"turn-1\"}}}")
        let request = try IncomingRPCMessage.decode(line: "{\"id\":\"approval-1\",\"method\":\"item/fileChange/requestApproval\",\"params\":{\"itemId\":\"item-1\"}}")

        XCTAssertEqual(response, .response(id: .integer(7), result: .object(["ok": .bool(true)]), error: nil))
        XCTAssertEqual(notification, .notification(method: "turn/started", params: .object(["turn": .object(["id": .string("turn-1")])])) )
        XCTAssertEqual(request, .request(id: .string("approval-1"), method: "item/fileChange/requestApproval", params: .object(["itemId": .string("item-1")])))
    }

    func testPendingRequestClassifiesKnownAndUnknownMethods() {
        let params: JSONValue = .object(["reason": .string("Needed")])

        XCTAssertEqual(PendingServerRequest(id: .integer(1), method: "item/commandExecution/requestApproval", params: params).kind, .commandApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(2), method: "item/fileChange/requestApproval", params: params).kind, .fileApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(3), method: "item/permissions/requestApproval", params: params).kind, .permissionApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(4), method: "item/tool/requestUserInput", params: params).kind, .userInput)
        XCTAssertEqual(PendingServerRequest(id: .integer(5), method: "mcpServer/elicitation/request", params: params).kind, .mcpElicitation)
        XCTAssertEqual(PendingServerRequest(id: .integer(6), method: "future/request", params: params).kind, .unsupported)
    }

    func testKnownRequestValidationAcceptsPinnedProtocolShapes() {
        for (method, params) in validKnownRequests {
            let request = PendingServerRequest(id: .integer(1), method: method, params: params)
            XCTAssertNil(request.validationError, "Unexpected rejection for \(method)")
        }
    }

    func testKnownRequestValidationRejectsMalformedRequiredFieldsAndMissingCommandContext() {
        let invalidRequests: [(String, JSONValue)] = [
            ("item/commandExecution/requestApproval", .array([])),
            (
                "item/commandExecution/requestApproval",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1),
                    "cwd": .string("/tmp"),
                    "reason": .string("No visible action"),
                ])
            ),
            (
                "item/commandExecution/requestApproval",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1),
                    "networkApprovalContext": .object([:]),
                ])
            ),
            (
                "item/fileChange/requestApproval",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1.5),
                ])
            ),
            (
                "item/permissions/requestApproval",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1),
                    "cwd": .string("/tmp"),
                    "permissions": .string("network"),
                ])
            ),
            (
                "item/tool/requestUserInput",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "questions": .array([
                        .object([
                            "id": .string("choice"),
                            "header": .string("Choice"),
                            "question": .string("Choose"),
                            "options": .array([
                                .object(["label": .string("A")]),
                            ]),
                        ]),
                    ]),
                ])
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .null,
                    "serverName": .string("server"),
                    "mode": .string("url"),
                    "message": .string("Open"),
                    "url": .string("https://example.com"),
                ])
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "serverName": .string("server"),
                    "mode": .string("form"),
                    "message": .string("Fill this in"),
                    "requestedSchema": .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                    ]),
                ])
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .null,
                    "serverName": .string("server"),
                    "mode": .string("form"),
                    "message": .string("Fill this in"),
                    "requestedSchema": .object([:]),
                ])
            ),
        ]

        for (method, params) in invalidRequests {
            let request = PendingServerRequest(id: .integer(1), method: method, params: params)
            XCTAssertNotNil(request.validationError, "Unexpected acceptance for \(method)")
        }
    }

    private var validKnownRequests: [(String, JSONValue)] {
        let shared: [String: JSONValue] = [
            "threadId": .string("thread"),
            "turnId": .string("turn"),
            "itemId": .string("item"),
        ]
        return [
            (
                "item/commandExecution/requestApproval",
                .object(shared.merging([
                    "startedAtMs": .number(1),
                    "commandActions": .array([
                        .object([
                            "type": .string("read"),
                            "command": .string("cat README.md"),
                        ]),
                    ]),
                ]) { _, new in new })
            ),
            (
                "item/fileChange/requestApproval",
                .object(shared.merging(["startedAtMs": .number(2)]) { _, new in new })
            ),
            (
                "item/permissions/requestApproval",
                .object(shared.merging([
                    "startedAtMs": .number(3),
                    "cwd": .string("/tmp"),
                    "permissions": .object(["network": .object(["enabled": .bool(true)])]),
                ]) { _, new in new })
            ),
            (
                "item/tool/requestUserInput",
                .object(shared.merging([
                    "questions": .array([
                        .object([
                            "id": .string("choice"),
                            "header": .string("Choice"),
                            "question": .string("Choose"),
                            "options": .array([
                                .object([
                                    "label": .string("A"),
                                    "description": .string("First"),
                                ]),
                            ]),
                        ]),
                    ]),
                ]) { _, new in new })
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .null,
                    "serverName": .string("server"),
                    "mode": .string("form"),
                    "message": .string("Fill this in"),
                    "requestedSchema": .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                    ]),
                ])
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "serverName": .string("server"),
                    "mode": .string("openai/form"),
                    "message": .string("Fill this in"),
                    "requestedSchema": .string("opaque schema"),
                ])
            ),
            (
                "mcpServer/elicitation/request",
                .object([
                    "threadId": .string("thread"),
                    "turnId": .null,
                    "serverName": .string("server"),
                    "mode": .string("url"),
                    "message": .string("Open this URL"),
                    "url": .string("https://example.com"),
                    "elicitationId": .string("elicitation"),
                ])
            ),
        ]
    }
}
