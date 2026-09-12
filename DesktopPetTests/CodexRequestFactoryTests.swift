import XCTest
@testable import DesktopPet

final class CodexRequestFactoryTests: XCTestCase {
    func testInitializeUsesExactTextAndRealtimeCapabilities() {
        XCTAssertEqual(
            CodexRequestFactory.initializeParams(realtimeEnabled: false),
            .object([
                "clientInfo": .object([
                    "name": .string("macos_pet"),
                    "title": .string("macOS Pet"),
                    "version": .string("0.1.0"),
                ]),
                "capabilities": .object([
                    "mcpServerOpenaiFormElicitation": .bool(true),
                ]),
            ])
        )
        XCTAssertEqual(
            CodexRequestFactory.initializeParams(realtimeEnabled: true),
            .object([
                "clientInfo": .object([
                    "name": .string("macos_pet"),
                    "title": .string("macOS Pet"),
                    "version": .string("0.1.0"),
                ]),
                "capabilities": .object([
                    "experimentalApi": .bool(true),
                    "mcpServerOpenaiFormElicitation": .bool(true),
                    "optOutNotificationMethods": .array([
                        .string("thread/realtime/outputAudio/delta"),
                    ]),
                ]),
            ])
        )
    }

    func testRealtimeStartAndStopRequestsUseOnlyV3WebRTCFields() throws {
        let start = try CodexRequestFactory.startRealtimeParams(
            threadID: "thread-1",
            offerSDP: "v=0\r\n",
            voice: .cove
        )
        XCTAssertEqual(
            start,
            .object([
                "threadId": .string("thread-1"),
                "version": .string("v3"),
                "outputModality": .string("audio"),
                "voice": .string("cove"),
                "transport": .object([
                    "type": .string("webrtc"),
                    "sdp": .string("v=0\r\n"),
                ]),
            ])
        )
        [
            "model",
            "prompt",
            "realtimeSessionId",
            "includeStartupContext",
            "initialItems",
            "clientManagedHandoffs",
            "flushTranscriptTailOnSessionEnd",
            "codexResponsesAsItems",
            "codexResponseItemPrefix",
            "codexResponseHandoffMode",
        ].forEach { XCTAssertNil(start[$0]) }
        XCTAssertEqual(
            CodexRequestFactory.stopRealtimeParams(threadID: "thread-1"),
            .object(["threadId": .string("thread-1")])
        )
    }

    func testRealtimeStartIncludesExactRequestedVoice() throws {
        for (voice, rawValue) in [
            (LiveVoicePersona.cove, "cove"),
            (LiveVoicePersona.maple, "maple"),
        ] {
            let params = try CodexRequestFactory.startRealtimeParams(
                threadID: "thread-1",
                offerSDP: "v=0\r\n",
                voice: voice
            )

            XCTAssertEqual(params["voice"], .string(rawValue))
        }
    }

    func testRealtimeStartEnforcesTheExactSDPByteBoundary() throws {
        let maximumSDP = String(repeating: "s", count: 256 * 1024)
        XCTAssertNoThrow(
            try CodexRequestFactory.startRealtimeParams(
                threadID: "thread-1",
                offerSDP: maximumSDP,
                voice: .cove
            )
        )

        XCTAssertThrowsError(
            try CodexRequestFactory.startRealtimeParams(
                threadID: "thread-1",
                offerSDP: maximumSDP + "s",
                voice: .cove
            )
        ) { error in
            XCTAssertEqual(
                error as? RealtimeRequestError,
                .offerSDPTooLarge(maximumBytes: 262_144)
            )
            XCTAssertFalse(error.localizedDescription.contains(maximumSDP))
        }
    }

    func testThreadRequestsContainNoConfigurationOverrides() {
        XCTAssertEqual(
            CodexRequestFactory.resumeThreadParams(
                threadID: "thread-1",
                cwd: "/tmp/project"
            ),
            .object([
                "threadId": .string("thread-1"),
                "cwd": .string("/tmp/project"),
            ])
        )
        XCTAssertEqual(
            CodexRequestFactory.startThreadParams(cwd: "/tmp/project"),
            .object(["cwd": .string("/tmp/project")])
        )
    }

    func testRecentThreadRequestUsesExactWorkspaceAndAllInteractiveSources() {
        XCTAssertEqual(
            CodexRequestFactory.listThreadsParams(cwd: "/tmp/project", limit: 10),
            .object([
                "cwd": .string("/tmp/project"),
                "archived": .bool(false),
                "limit": .number(10),
                "sortKey": .string("recency_at"),
                "sortDirection": .string("desc"),
                "sourceKinds": .array([
                    .string("cli"),
                    .string("vscode"),
                    .string("appServer"),
                ]),
            ])
        )
    }

    func testModelPaginationAndThreadUnsubscribeParametersAreMinimal() {
        XCTAssertEqual(
            CodexRequestFactory.listModelsParams(cursor: nil),
            .object(["includeHidden": .bool(false)])
        )
        XCTAssertEqual(
            CodexRequestFactory.listModelsParams(cursor: "page-2"),
            .object([
                "includeHidden": .bool(false),
                "cursor": .string("page-2"),
            ])
        )
        XCTAssertEqual(
            CodexRequestFactory.unsubscribeThreadParams(threadID: "thread-1"),
            .object(["threadId": .string("thread-1")])
        )
    }

    func testTurnRequestContainsOnlyThreadAndTextInput() {
        XCTAssertEqual(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello, Codex"
            ),
            .object([
                "threadId": .string("thread-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Hello, Codex"),
                    ]),
                ]),
            ])
        )
    }

    func testTurnRequestAddsOnlyExplicitOverrides() {
        XCTAssertEqual(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello",
                overrides: .init(model: "gpt-5.2-codex", approvalsReviewer: .autoReview)
            ),
            .object([
                "threadId": .string("thread-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Hello"),
                    ]),
                ]),
                "model": .string("gpt-5.2-codex"),
                "approvalsReviewer": .string("auto_review"),
            ])
        )
        XCTAssertNil(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello",
                overrides: .inherited
            )["model"]
        )
    }

    func testSteerRequestCarriesExpectedTurnIdentity() {
        XCTAssertEqual(
            CodexRequestFactory.steerTurnParams(
                threadID: "thread-1",
                expectedTurnID: "turn-1",
                text: "Focus on the parser"
            ),
            .object([
                "threadId": .string("thread-1"),
                "expectedTurnId": .string("turn-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Focus on the parser"),
                    ]),
                ]),
            ])
        )
    }

    func testWireEncoderWritesOneCompactJSONLine() throws {
        let data = try RPCWireEncoder.request(
            id: .string("request-1"),
            method: "thread/start",
            params: .object(["cwd": .string("/tmp/project")])
        )
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 1)
        let decoded = try IncomingRPCMessage.decode(data: Data(text.dropLast().utf8))
        XCTAssertEqual(
            decoded,
            .request(
                id: .string("request-1"),
                method: "thread/start",
                params: .object(["cwd": .string("/tmp/project")])
            )
        )
    }
}
