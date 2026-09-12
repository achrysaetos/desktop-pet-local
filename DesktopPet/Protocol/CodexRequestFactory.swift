import Foundation

enum CodexRequestFactory {
    static func initializeParams(realtimeEnabled: Bool) -> JSONValue {
        var capabilities: [String: JSONValue] = [
            "mcpServerOpenaiFormElicitation": .bool(true),
        ]
        if realtimeEnabled {
            capabilities["experimentalApi"] = .bool(true)
            capabilities["optOutNotificationMethods"] = .array([
                .string("thread/realtime/outputAudio/delta"),
            ])
        }
        return .object([
            "clientInfo": .object([
                "name": .string("macos_pet"),
                "title": .string("macOS Pet"),
                "version": .string("0.1.0"),
            ]),
            "capabilities": .object(capabilities),
        ])
    }

    static func startRealtimeParams(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) throws -> JSONValue {
        guard RealtimeLimits.isWithin(offerSDP, byteLimit: RealtimeLimits.sdpBytes) else {
            throw RealtimeRequestError.offerSDPTooLarge(maximumBytes: RealtimeLimits.sdpBytes)
        }
        return .object([
            "threadId": .string(threadID),
            "version": .string("v3"),
            "outputModality": .string("audio"),
            "voice": .string(voice.rawValue),
            "transport": .object([
                "type": .string("webrtc"),
                "sdp": .string(offerSDP),
            ]),
        ])
    }

    static func stopRealtimeParams(threadID: String) -> JSONValue {
        .object(["threadId": .string(threadID)])
    }

    static func resumeThreadParams(threadID: String, cwd: String) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "cwd": .string(cwd),
        ])
    }

    static func startThreadParams(cwd: String) -> JSONValue {
        .object(["cwd": .string(cwd)])
    }

    static func listThreadsParams(cwd: String, limit: Int) -> JSONValue {
        .object([
            "cwd": .string(cwd),
            "archived": .bool(false),
            "limit": .number(Double(limit)),
            "sortKey": .string("recency_at"),
            "sortDirection": .string("desc"),
            "sourceKinds": .array([
                .string("cli"),
                .string("vscode"),
                .string("appServer"),
            ]),
        ])
    }

    static func unsubscribeThreadParams(threadID: String) -> JSONValue {
        .object(["threadId": .string(threadID)])
    }

    static func listModelsParams(cursor: String?) -> JSONValue {
        var params: [String: JSONValue] = ["includeHidden": .bool(false)]
        if let cursor { params["cursor"] = .string(cursor) }
        return .object(params)
    }

    static func startTurnParams(
        threadID: String,
        text: String,
        overrides: TurnOverrides = .inherited
    ) -> JSONValue {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "input": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text),
                ]),
            ]),
        ]
        if let model = overrides.model { params["model"] = .string(model) }
        if let reviewer = overrides.approvalsReviewer {
            params["approvalsReviewer"] = .string(reviewer.rawValue)
        }
        return .object(params)
    }

    static func steerTurnParams(
        threadID: String,
        expectedTurnID: String,
        text: String
    ) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "expectedTurnId": .string(expectedTurnID),
            "input": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text),
                ]),
            ]),
        ])
    }

    static func interruptParams(threadID: String, turnID: String) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "turnId": .string(turnID),
        ])
    }
}

enum RPCWireEncoder {
    static func request(id: RPCID, method: String, params: JSONValue) throws -> Data {
        try encode(WireRequest(id: id, method: method, params: params))
    }

    static func notification(method: String, params: JSONValue = .object([:])) throws -> Data {
        try encode(WireNotification(method: method, params: params))
    }

    static func response(id: RPCID, result: JSONValue) throws -> Data {
        try encode(WireResponse(id: id, result: result))
    }

    static func failure(id: RPCID, error: RPCError) throws -> Data {
        try encode(WireFailure(id: id, error: error))
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}

private struct WireRequest: Encodable {
    let id: RPCID
    let method: String
    let params: JSONValue
}

private struct WireNotification: Encodable {
    let method: String
    let params: JSONValue
}

private struct WireResponse: Encodable {
    let id: RPCID
    let result: JSONValue
}

private struct WireFailure: Encodable {
    let id: RPCID
    let error: RPCError
}
