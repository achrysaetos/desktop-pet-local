import Foundation

struct RPCError: Error, Codable, Equatable, Sendable, LocalizedError {
    let code: Int
    let message: String
    let data: JSONValue?

    var errorDescription: String? { message }
}

enum IncomingRPCMessage: Equatable, Sendable {
    case response(id: RPCID, result: JSONValue, error: RPCError?)
    case request(id: RPCID, method: String, params: JSONValue)
    case notification(method: String, params: JSONValue)

    static func decode(line: String) throws -> IncomingRPCMessage {
        try decode(data: Data(line.utf8))
    }

    static func decode(data: Data) throws -> IncomingRPCMessage {
        let envelope = try JSONDecoder().decode(RPCEnvelope.self, from: data)

        if let id = envelope.id, let method = envelope.method {
            guard envelope.result == nil, envelope.error == nil else {
                throw RPCMessageDecodingError.ambiguousEnvelope
            }
            return .request(id: id, method: method, params: envelope.params ?? .object([:]))
        }

        if let method = envelope.method, envelope.id == nil {
            guard envelope.result == nil, envelope.error == nil else {
                throw RPCMessageDecodingError.ambiguousEnvelope
            }
            return .notification(method: method, params: envelope.params ?? .object([:]))
        }

        if let id = envelope.id, envelope.method == nil,
           envelope.result != nil || envelope.error != nil {
            return .response(
                id: id,
                result: envelope.result ?? .null,
                error: envelope.error
            )
        }

        throw RPCMessageDecodingError.unrecognizedEnvelope
    }
}

enum RPCMessage: Equatable, Sendable {
    case response(id: RPCID, result: JSONValue)
    case failure(id: RPCID, error: RPCError)
    case request(id: RPCID, method: String, params: JSONValue)
    case notification(method: String, params: JSONValue)
}

enum RPCMessageCodec {
    static func decode(_ data: Data) throws -> RPCMessage {
        switch try IncomingRPCMessage.decode(data: data) {
        case let .response(id, result, error):
            if let error {
                return .failure(id: id, error: error)
            }
            return .response(id: id, result: result)
        case let .request(id, method, params):
            return .request(id: id, method: method, params: params)
        case let .notification(method, params):
            return .notification(method: method, params: params)
        }
    }
}

enum RPCMessageDecodingError: Error, Equatable {
    case ambiguousEnvelope
    case unrecognizedEnvelope
}

private struct RPCEnvelope: Decodable {
    let id: RPCID?
    let method: String?
    let params: JSONValue?
    let result: JSONValue?
    let error: RPCError?

    private enum CodingKeys: String, CodingKey {
        case id
        case method
        case params
        case result
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.contains(.id) ? try container.decode(RPCID.self, forKey: .id) : nil
        method = try container.decodeIfPresent(String.self, forKey: .method)
        params = try container.decodeIfPresent(JSONValue.self, forKey: .params)

        let hasResult = container.contains(.result)
        let hasError = container.contains(.error)
        guard !(hasResult && hasError) else {
            throw RPCMessageDecodingError.ambiguousEnvelope
        }

        result = hasResult ? try container.decode(JSONValue.self, forKey: .result) : nil
        error = hasError ? try container.decode(RPCError.self, forKey: .error) : nil
    }
}

struct JSONLineFramer: Sendable {
    enum Error: Swift.Error, Equatable, LocalizedError, Sendable {
        case frameTooLarge(limit: Int)
        case unterminatedFrame

        var errorDescription: String? {
            switch self {
            case let .frameTooLarge(limit):
                "JSONL frame exceeds the \(limit)-byte limit."
            case .unterminatedFrame:
                "JSONL stream ended with an unterminated frame."
            }
        }
    }

    static let defaultMaxFrameBytes = 8 * 1024 * 1024

    private let maxFrameBytes: Int
    private var buffer = Data()
    private var discardedOversizedWhitespacePrefix = false

    init(maxFrameBytes: Int = defaultMaxFrameBytes) {
        self.maxFrameBytes = max(0, maxFrameBytes)
    }

    mutating func append(_ data: Data) throws -> [Data] {
        var incoming = data
        if discardedOversizedWhitespacePrefix {
            if let newline = incoming.firstIndex(of: 0x0A) {
                let prefix = incoming[..<newline]
                guard prefix.allSatisfy(\.isJSONWhitespace) else {
                    discardedOversizedWhitespacePrefix = false
                    throw Error.frameTooLarge(limit: maxFrameBytes)
                }
                discardedOversizedWhitespacePrefix = false
                incoming.removeSubrange(...newline)
            } else {
                guard incoming.allSatisfy(\.isJSONWhitespace) else {
                    discardedOversizedWhitespacePrefix = false
                    throw Error.frameTooLarge(limit: maxFrameBytes)
                }
                return []
            }
        }

        buffer.append(incoming)
        var frames: [Data] = []

        while let newline = buffer.firstIndex(of: 0x0A) {
            let frame = Data(buffer[..<newline])
            buffer.removeSubrange(...newline)
            guard frame.contains(where: { !$0.isJSONWhitespace }) else { continue }
            guard frame.count <= maxFrameBytes else {
                buffer.removeAll(keepingCapacity: false)
                throw Error.frameTooLarge(limit: maxFrameBytes)
            }
            frames.append(frame)
        }

        if buffer.count > maxFrameBytes {
            if buffer.allSatisfy(\.isJSONWhitespace) {
                buffer.removeAll(keepingCapacity: false)
                discardedOversizedWhitespacePrefix = true
            } else {
                buffer.removeAll(keepingCapacity: false)
                throw Error.frameTooLarge(limit: maxFrameBytes)
            }
        }

        return frames
    }

    mutating func finish() throws {
        defer {
            buffer.removeAll(keepingCapacity: false)
            discardedOversizedWhitespacePrefix = false
        }
        guard buffer.allSatisfy(\.isJSONWhitespace) else {
            throw Error.unterminatedFrame
        }
    }
}

private extension UInt8 {
    var isJSONWhitespace: Bool {
        self == 0x20 || self == 0x09 || self == 0x0A || self == 0x0D
    }
}

struct PendingServerRequest: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case commandApproval
        case fileApproval
        case permissionApproval
        case userInput
        case mcpElicitation
        case unsupported
    }

    let id: RPCID
    let method: String
    let params: JSONValue

    var threadID: String? { params["threadId"]?.stringValue }
    var turnID: String? { params["turnId"]?.stringValue }

    var isApproval: Bool {
        switch kind {
        case .commandApproval, .fileApproval, .permissionApproval: true
        case .userInput, .mcpElicitation, .unsupported: false
        }
    }

    var isInput: Bool {
        switch kind {
        case .userInput, .mcpElicitation: true
        case .commandApproval, .fileApproval, .permissionApproval, .unsupported: false
        }
    }

    var kind: Kind {
        switch method {
        case "item/commandExecution/requestApproval": .commandApproval
        case "item/fileChange/requestApproval": .fileApproval
        case "item/permissions/requestApproval": .permissionApproval
        case "item/tool/requestUserInput": .userInput
        case "mcpServer/elicitation/request": .mcpElicitation
        default: .unsupported
        }
    }

    var validationError: String? {
        guard kind != .unsupported else { return nil }
        guard let object = params.objectValue else {
            return "params must be an object"
        }

        switch kind {
        case .commandApproval:
            if let error = Self.approvalContextError(in: object) { return error }
            return Self.commandContextError(in: object)

        case .fileApproval:
            return Self.approvalContextError(in: object)

        case .permissionApproval:
            if let error = Self.approvalContextError(in: object) { return error }
            guard object["cwd"]?.stringValue != nil else {
                return "cwd must be a string"
            }
            guard object["permissions"]?.objectValue != nil else {
                return "permissions must be an object"
            }
            return nil

        case .userInput:
            for key in ["threadId", "turnId", "itemId"] where object[key]?.stringValue == nil {
                return "\(key) must be a string"
            }
            guard let questions = object["questions"]?.arrayValue else {
                return "questions must be an array"
            }
            var questionIDs: Set<String> = []
            for question in questions {
                guard let questionObject = question.objectValue else {
                    return "each question must be an object"
                }
                for key in ["id", "header", "question"]
                where questionObject[key]?.stringValue == nil {
                    return "question.\(key) must be a string"
                }
                if
                    let questionID = questionObject["id"]?.stringValue,
                    !questionIDs.insert(questionID).inserted
                {
                    return "question IDs must be unique"
                }
                for key in ["isOther", "isSecret"] {
                    if let value = questionObject[key], value.boolValue == nil {
                        return "question.\(key) must be a boolean"
                    }
                }
                if let error = Self.optionsError(questionObject["options"]) { return error }
            }
            if let value = object["autoResolutionMs"], value != .null {
                guard let milliseconds = value.integerValue, milliseconds >= 0 else {
                    return "autoResolutionMs must be a nonnegative integer"
                }
            }
            return nil

        case .mcpElicitation:
            for key in ["threadId", "serverName"] where object[key]?.stringValue == nil {
                return "\(key) must be a string"
            }
            guard let turnID = object["turnId"] else {
                return "turnId is required"
            }
            if turnID != .null, turnID.stringValue == nil {
                return "turnId must be a string or null"
            }
            guard let mode = object["mode"]?.stringValue else {
                return "mode must be a string"
            }
            guard object["message"]?.stringValue != nil else {
                return "message must be a string"
            }
            switch mode {
            case "form":
                guard
                    let schema = object["requestedSchema"]?.objectValue,
                    schema["type"]?.stringValue == "object",
                    schema["properties"]?.objectValue != nil
                else {
                    return "requestedSchema must be an object schema with properties for form mode"
                }
            case "openai/form":
                guard object.keys.contains("requestedSchema") else {
                    return "requestedSchema is required for openai/form mode"
                }
            case "url":
                for key in ["url", "elicitationId"] where object[key]?.stringValue == nil {
                    return "\(key) must be a string for url mode"
                }
            default:
                return "unsupported MCP elicitation mode '\(mode)'"
            }
            return nil

        case .unsupported:
            return nil
        }
    }

    private static func approvalContextError(in object: [String: JSONValue]) -> String? {
        for key in ["threadId", "turnId", "itemId"] where object[key]?.stringValue == nil {
            return "\(key) must be a string"
        }
        guard object["startedAtMs"]?.int64Value != nil else {
            return "startedAtMs must be an exact 64-bit integer"
        }
        return nil
    }

    private static func commandContextError(in object: [String: JSONValue]) -> String? {
        var hasActionableContext = false
        if let value = object["command"], value != .null {
            guard let command = value.stringValue else { return "command must be a string" }
            hasActionableContext = !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let value = object["commandActions"], value != .null {
            guard let actions = value.arrayValue else { return "commandActions must be an array" }
            for action in actions {
                guard
                    let actionObject = action.objectValue,
                    actionObject["type"]?.stringValue != nil,
                    let command = actionObject["command"]?.stringValue,
                    !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    return "each command action must contain type and command strings"
                }
            }
            hasActionableContext = hasActionableContext || !actions.isEmpty
        }
        if let value = object["networkApprovalContext"], value != .null {
            let protocols = Set(["http", "https", "socks5Tcp", "socks5Udp"])
            guard
                let context = value.objectValue,
                let host = context["host"]?.stringValue,
                !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let protocolName = context["protocol"]?.stringValue,
                protocols.contains(protocolName)
            else {
                return "networkApprovalContext must contain host and protocol"
            }
            hasActionableContext = true
        }
        return hasActionableContext ? nil : "command approval has no displayable action"
    }

    private static func optionsError(_ value: JSONValue?) -> String? {
        guard let value, value != .null else { return nil }
        guard let options = value.arrayValue else { return "question.options must be an array or null" }
        for option in options {
            guard
                let object = option.objectValue,
                object["label"]?.stringValue != nil,
                object["description"]?.stringValue != nil
            else {
                return "each question option must contain label and description strings"
            }
        }
        return nil
    }
}
