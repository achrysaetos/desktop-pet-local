import XCTest
@testable import DesktopPet

final class CodexRealtimeMapperTests: XCTestCase {
    func testMapsStartedVersionsAndOptionalSessionID() throws {
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/started",
                params: .object([
                    "threadId": .string("thread-1"),
                    "realtimeSessionId": .string("session-1"),
                    "version": .string("v3"),
                ])
            ),
            .event(.realtime(.started(
                threadID: "thread-1",
                sessionID: "session-1",
                version: .v3
            )))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/started",
                params: .object([
                    "threadId": .string("thread-1"),
                    "realtimeSessionId": .null,
                    "version": .string("v2"),
                ])
            ),
            .event(.realtime(.started(
                threadID: "thread-1",
                sessionID: nil,
                version: .unsupported("v2")
            )))
        )

        for version in ["v1", "future"] {
            XCTAssertEqual(
                try CodexEventMapper.map(
                    method: "thread/realtime/started",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "realtimeSessionId": .null,
                        "version": .string(version),
                    ])
                ),
                .event(.realtime(.started(
                    threadID: "thread-1",
                    sessionID: nil,
                    version: .unsupported(version)
                )))
            )
        }
    }

    func testMapsTranscriptSDPErrorAndCloseEvents() throws {
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("user"),
                    "delta": .string("hello"),
                ])
            ),
            .event(.realtime(.transcriptDelta(
                threadID: "thread-1",
                role: .user,
                delta: BoundedRealtimeText(value: "hello", wasTruncated: false)
            )))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/done",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("assistant"),
                    "text": .string("done"),
                ])
            ),
            .event(.realtime(.transcriptDone(
                threadID: "thread-1",
                role: .assistant,
                text: BoundedRealtimeText(value: "done", wasTruncated: false)
            )))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("assistant"),
                    "delta": .string("reply"),
                ])
            ),
            .event(.realtime(.transcriptDelta(
                threadID: "thread-1",
                role: .assistant,
                delta: BoundedRealtimeText(value: "reply", wasTruncated: false)
            )))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/done",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("user"),
                    "text": .string("final"),
                ])
            ),
            .event(.realtime(.transcriptDone(
                threadID: "thread-1",
                role: .user,
                text: BoundedRealtimeText(value: "final", wasTruncated: false)
            )))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/sdp",
                params: .object(["threadId": .string("thread-1"), "sdp": .string("answer")])
            ),
            .event(.realtime(.sdp(threadID: "thread-1", value: "answer")))
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/error",
                params: .object([
                    "threadId": .string("thread-1"),
                    "message": .string("bad\u{0000} error"),
                ])
            ),
            .event(.realtime(.error(
                threadID: "thread-1",
                message: BoundedRealtimeText(value: "bad error", wasTruncated: false)
            )))
        )

        let expected: [(JSONValue, RealtimeCloseReason)] = [
            (.string("requested"), .requested),
            (.string("transport_closed"), .transportClosed),
            (.string("error"), .error),
            (.null, .other(nil)),
            (.string("future\u{202E}"), .other("future")),
        ]
        for (rawReason, reason) in expected {
            XCTAssertEqual(
                try CodexEventMapper.map(
                    method: "thread/realtime/closed",
                    params: .object(["threadId": .string("thread-1"), "reason": rawReason])
                ),
                .event(.realtime(.closed(threadID: "thread-1", reason: reason)))
            )
        }
    }

    func testIgnoresUnusedUnknownAndUnknownRoleEventsWithoutLeakingParams() throws {
        let methods = [
            "thread/realtime/itemAdded",
            "thread/realtime/outputAudio/delta",
            "thread/realtime/futureEvent",
        ]
        for method in methods {
            XCTAssertEqual(
                try CodexEventMapper.map(
                    method: method,
                    params: .object(["raw": .string("secret item content")])
                ),
                .ignored
            )
        }
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("tool"),
                    "delta": .string("secret item content"),
                ])
            ),
            .ignored
        )
    }

    func testRecognizedMalformedRealtimeEventsAreLocalProtocolErrors() throws {
        let oversizedSDP = String(repeating: "a", count: RealtimeLimits.sdpBytes + 1)
        let oversizedSession = String(repeating: "a", count: RealtimeLimits.sessionIDBytes + 1)
        let oversizedRole = String(repeating: "a", count: RealtimeLimits.roleBytes + 1)
        let cases: [(String, JSONValue)] = [
            ("thread/realtime/started", .object(["version": .string("v3")])),
            ("thread/realtime/started", .object(["threadId": .number(1), "version": .string("v3")])),
            ("thread/realtime/started", .object(["threadId": .null, "version": .string("v3")])),
            ("thread/realtime/started", .object(["threadId": .string("thread"), "version": .number(3)])),
            ("thread/realtime/started", .object(["threadId": .string("thread"), "version": .string("v3"), "realtimeSessionId": .number(1)])),
            ("thread/realtime/started", .object(["threadId": .string("thread"), "version": .string("v3"), "realtimeSessionId": .string(oversizedSession)])),
            ("thread/realtime/transcript/delta", .object(["threadId": .string("thread"), "role": .string(oversizedRole), "delta": .string("x")])),
            ("thread/realtime/transcript/delta", .object(["threadId": .string("thread"), "role": .string("user")])),
            ("thread/realtime/transcript/delta", .object(["threadId": .string("thread"), "role": .string("user"), "delta": .number(1)])),
            ("thread/realtime/transcript/done", .object(["threadId": .string("thread"), "role": .string("user")])),
            ("thread/realtime/transcript/done", .object(["threadId": .string("thread"), "role": .string("user"), "text": .number(1)])),
            ("thread/realtime/sdp", .object(["threadId": .string("thread")])),
            ("thread/realtime/sdp", .object(["threadId": .string("thread"), "sdp": .number(1)])),
            ("thread/realtime/sdp", .object(["threadId": .string("thread"), "sdp": .string(oversizedSDP)])),
            ("thread/realtime/error", .object(["threadId": .string("thread")])),
            ("thread/realtime/error", .object(["threadId": .string("thread"), "message": .number(1)])),
            ("thread/realtime/closed", .object(["threadId": .string("thread")])),
            ("thread/realtime/closed", .object(["threadId": .string("thread"), "reason": .number(1)])),
        ]

        for (method, params) in cases {
            let result = try CodexEventMapper.map(method: method, params: params)
            guard case let .realtimeInvalid(threadID, message) = result else {
                return XCTFail("Expected local realtime error for \(method): \(result)")
            }
            XCTAssertLessThanOrEqual(message.utf8.count, RealtimeLimits.errorBytes)
            XCTAssertTrue(message.contains("Notification '\(method)' has invalid parameters:"))
            if method == "thread/realtime/started", params["threadId"]?.stringValue == nil {
                XCTAssertNil(threadID)
            } else {
                XCTAssertEqual(threadID, "thread")
            }
        }
    }

    func testSanitizedRealtimeTextPreservesUTF8BoundariesAndOrdinaryUnicode() {
        let bounded = RealtimeLimits.sanitizedDisplayText(
            String(repeating: "🙂", count: 3),
            byteLimit: 9,
            truncationMarker: "…"
        )
        XCTAssertEqual(bounded.value, "🙂…")
        XCTAssertTrue(bounded.wasTruncated)
        XCTAssertLessThanOrEqual(bounded.value.utf8.count, 9)
        XCTAssertNotNil(bounded.value.data(using: .utf8))

        let sanitized = RealtimeLimits.sanitizedDisplayText(
            "a\u{0001}b\n\u{0085}c\u{061C}d\u{200E}e\u{202E}f\u{2069}g👩‍💻️",
            byteLimit: RealtimeLimits.captionBytes,
            truncationMarker: "…"
        )
        XCTAssertEqual(sanitized.value, "ab\ncdefg👩‍💻️")
        XCTAssertFalse(sanitized.wasTruncated)

        let delSanitized = RealtimeLimits.sanitizedDisplayText(
            "left\u{007F}right",
            byteLimit: RealtimeLimits.captionBytes,
            truncationMarker: "…"
        )
        XCTAssertEqual(delSanitized.value, "leftright")
        XCTAssertFalse(delSanitized.wasTruncated)
    }

    func testTruncatesDisplayFieldsButRejectsOversizedSDP() throws {
        let oversizedCaption = String(repeating: "x", count: RealtimeLimits.captionBytes + 1)
        let expectedCaption = String(repeating: "x", count: RealtimeLimits.captionBytes - 3) + "…"
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/transcript/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "role": .string("user"),
                    "delta": .string(oversizedCaption),
                ])
            ),
            .event(.realtime(.transcriptDelta(
                threadID: "thread-1",
                role: .user,
                delta: BoundedRealtimeText(value: expectedCaption, wasTruncated: true)
            )))
        )

        let oversizedReason = String(repeating: "r", count: RealtimeLimits.closeReasonBytes + 1)
        let expectedReason = String(repeating: "r", count: RealtimeLimits.closeReasonBytes - 3) + "…"
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/closed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "reason": .string(oversizedReason),
                ])
            ),
            .event(.realtime(.closed(threadID: "thread-1", reason: .other(expectedReason))))
        )

        let oversizedError = String(repeating: "e", count: RealtimeLimits.errorBytes + 1)
        let expectedError = String(repeating: "e", count: RealtimeLimits.errorBytes - 3) + "…"
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "thread/realtime/error",
                params: .object(["threadId": .string("thread-1"), "message": .string(oversizedError)])
            ),
            .event(.realtime(.error(
                threadID: "thread-1",
                message: BoundedRealtimeText(value: expectedError, wasTruncated: true)
            )))
        )
    }
}
