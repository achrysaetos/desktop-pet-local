import Foundation

struct ConnectionInfo: Equatable, Sendable {
    let codexVersion: String
    let codexHome: String?
    let userAgent: String?
    let warning: String?
    let liveVoiceAvailability: LiveVoiceAvailability
}

struct ThreadSummary: Equatable, Identifiable, Sendable {
    let id: String
    let name: String?
    let preview: String
    let cwd: String
    let recencyDate: Date
}

struct ModelOption: Equatable, Identifiable, Sendable {
    let id: String
    let model: String
    let displayName: String
    let description: String
    let isDefault: Bool
}

enum ThreadRuntimeStatus: Equatable, Sendable {
    case notLoaded
    case idle
    case active
    case systemError
    case unknown(String)

    init(_ rawValue: String) {
        switch rawValue {
        case "notLoaded": self = .notLoaded
        case "idle": self = .idle
        case "active": self = .active
        case "systemError": self = .systemError
        default: self = .unknown(rawValue)
        }
    }
}

enum ApprovalsReviewer: String, Equatable, Sendable {
    case user
    case autoReview = "auto_review"
}

struct TurnOverrides: Equatable, Sendable {
    var model: String?
    var approvalsReviewer: ApprovalsReviewer?

    init(model: String? = nil, approvalsReviewer: ApprovalsReviewer? = nil) {
        self.model = model
        self.approvalsReviewer = approvalsReviewer
    }

    static let inherited = TurnOverrides()
}

enum PetHealthState: Equatable, Sendable {
    case offline
    case connecting
    case needsFolder
    case ready
    case working
    case needsApproval
    case needsInput
    case needsAttention
    case unknown
    case error(String)
}

struct ThreadInfo: Equatable, Sendable {
    let id: String
    let name: String?
    let preview: String
    let cwd: String
    let recencyDate: Date
    let runtimeStatus: ThreadRuntimeStatus
    let activeTurnID: String?
    let effectiveModel: String?
    let sandbox: String?
    let approvalPolicy: String?
    let effectiveReviewer: ApprovalsReviewer?

    var model: String? { effectiveModel }
    var approvalsReviewer: String? { effectiveReviewer?.rawValue }

    init(
        id: String,
        name: String? = nil,
        preview: String = "",
        cwd: String,
        recencyDate: Date = .distantPast,
        runtimeStatus: ThreadRuntimeStatus = .notLoaded,
        activeTurnID: String? = nil,
        model: String?,
        sandbox: String?,
        approvalPolicy: String?,
        approvalsReviewer: String? = nil
    ) {
        self.id = id
        self.name = name
        self.preview = preview
        self.cwd = cwd
        self.recencyDate = recencyDate
        self.runtimeStatus = runtimeStatus
        self.activeTurnID = runtimeStatus == .active ? activeTurnID : nil
        effectiveModel = model
        self.sandbox = sandbox
        self.approvalPolicy = approvalPolicy
        effectiveReviewer = approvalsReviewer.flatMap(ApprovalsReviewer.init(rawValue:))
    }

    func updating(runtimeStatus: ThreadRuntimeStatus) -> ThreadInfo {
        ThreadInfo(
            id: id,
            name: name,
            preview: preview,
            cwd: cwd,
            recencyDate: recencyDate,
            runtimeStatus: runtimeStatus,
            activeTurnID: runtimeStatus == .active ? activeTurnID : nil,
            model: effectiveModel,
            sandbox: sandbox,
            approvalPolicy: approvalPolicy,
            approvalsReviewer: effectiveReviewer?.rawValue
        )
    }
}

struct TurnInfo: Equatable, Sendable {
    let id: String
}

enum TurnStatus: Equatable, Sendable {
    case completed
    case interrupted
    case failed
    case unknown(String)

    init(_ rawValue: String) {
        switch rawValue {
        case "completed": self = .completed
        case "interrupted": self = .interrupted
        case "failed": self = .failed
        default: self = .unknown(rawValue)
        }
    }
}

enum CodexEvent: Equatable, Sendable {
    case connected(ConnectionInfo)
    case threadReady(ThreadInfo)
    case turnStarted(threadId: String, turnId: String)
    case agentDelta(threadId: String, turnId: String, itemId: String, delta: String)
    case itemStarted(threadId: String, turnId: String, item: JSONValue)
    case itemCompleted(threadId: String, turnId: String, item: JSONValue)
    case turnCompleted(
        threadId: String,
        turnId: String,
        status: TurnStatus,
        message: String?
    )
    case retryingError(
        threadId: String,
        turnId: String,
        message: String,
        willRetry: Bool
    )
    case threadStatusChanged(threadId: String, status: ThreadRuntimeStatus)
    case pendingRequest(PendingServerRequest)
    case requestResolved(threadId: String, requestId: RPCID)
    case compatibilityError(threadId: String?, turnId: String?, message: String)
    case realtime(CodexRealtimeEvent)
    case realtimeProtocolError(threadID: String?, message: String)
    case disconnected(String)
}

enum CodexEventMappingError: Error, Equatable, LocalizedError, Sendable {
    case invalidNotification(method: String, detail: String)

    var errorDescription: String? {
        switch self {
        case let .invalidNotification(method, detail):
            "Notification '\(method)' has invalid parameters: \(detail)."
        }
    }
}

enum CodexEventMapper {
    static func map(method: String, params: JSONValue) throws -> CodexEventMappingOutcome {
        if method.hasPrefix("thread/realtime/") {
            return mapRealtime(method: method, params: params)
        }

        switch method {
        case "turn/started":
            let threadID = try requireString("threadId", in: params, method: method)
            guard let id = params["turn"]?.objectValue?["id"]?.stringValue else {
                throw invalid(method, "turn.id must be a string")
            }
            return .event(.turnStarted(threadId: threadID, turnId: id))

        case "item/agentMessage/delta":
            let threadID = try requireString("threadId", in: params, method: method)
            let turnID = try requireString("turnId", in: params, method: method)
            let itemID = try requireString("itemId", in: params, method: method)
            guard let delta = params["delta"]?.stringValue else {
                throw invalid(method, "delta must be a string")
            }
            return .event(.agentDelta(
                threadId: threadID,
                turnId: turnID,
                itemId: itemID,
                delta: delta
            ))

        case "item/started":
            let threadID = try requireString("threadId", in: params, method: method)
            let turnID = try requireString("turnId", in: params, method: method)
            guard params["startedAtMs"]?.int64Value != nil else {
                throw invalid(method, "startedAtMs must be an exact 64-bit integer")
            }
            guard let item = params["item"], item.objectValue != nil else {
                throw invalid(method, "item must be an object")
            }
            return .event(.itemStarted(threadId: threadID, turnId: turnID, item: item))

        case "item/completed":
            let threadID = try requireString("threadId", in: params, method: method)
            let turnID = try requireString("turnId", in: params, method: method)
            guard params["completedAtMs"]?.int64Value != nil else {
                throw invalid(method, "completedAtMs must be an exact 64-bit integer")
            }
            guard let item = params["item"], item.objectValue != nil else {
                throw invalid(method, "item must be an object")
            }
            return .event(.itemCompleted(threadId: threadID, turnId: turnID, item: item))

        case "turn/completed":
            let threadID = try requireString("threadId", in: params, method: method)
            guard
                let turn = params["turn"], turn.objectValue != nil,
                let id = turn["id"]?.stringValue,
                let rawStatus = turn["status"]?.stringValue
            else { throw invalid(method, "turn.id and turn.status must be strings") }
            let message = turn["error"]?["message"]?.stringValue
            return .event(.turnCompleted(
                threadId: threadID,
                turnId: id,
                status: TurnStatus(rawStatus),
                message: message
            ))

        case "error":
            let threadID = try requireString("threadId", in: params, method: method)
            let turnID = try requireString("turnId", in: params, method: method)
            guard
                let message = params["error"]?.objectValue?["message"]?.stringValue,
                let willRetry = params["willRetry"]?.boolValue
            else {
                throw invalid(method, "error.message and willRetry are required")
            }
            return .event(.retryingError(
                threadId: threadID,
                turnId: turnID,
                message: message,
                willRetry: willRetry
            ))

        case "thread/status/changed":
            let threadID = try requireString("threadId", in: params, method: method)
            guard
                params["status"]?.objectValue != nil,
                let rawStatus = params["status"]?["type"]?.stringValue
            else { throw invalid(method, "status.type must be a string") }
            return .event(.threadStatusChanged(
                threadId: threadID,
                status: ThreadRuntimeStatus(rawStatus)
            ))

        case "serverRequest/resolved":
            let threadID = try requireString("threadId", in: params, method: method)
            guard let id = params["requestId"]?.rpcIDValue else {
                throw invalid(method, "requestId must be a string or exact 64-bit integer")
            }
            return .event(.requestResolved(threadId: threadID, requestId: id))

        default:
            return .ignored
        }
    }

    private static func mapRealtime(method: String, params: JSONValue) -> CodexEventMappingOutcome {
        do {
            switch method {
            case "thread/realtime/itemAdded", "thread/realtime/outputAudio/delta":
                return .ignored

            case "thread/realtime/started":
                let threadID = try requireRealtimeString("threadId", in: params)
                let version = try requireRealtimeString("version", in: params)
                let sessionID = try optionalRealtimeString(
                    "realtimeSessionId",
                    in: params,
                    byteLimit: RealtimeLimits.sessionIDBytes
                )
                let mappedVersion: RealtimeConversationVersion = version == "v3"
                    ? .v3
                    : .unsupported(version)
                return .event(.realtime(.started(
                    threadID: threadID,
                    sessionID: sessionID,
                    version: mappedVersion
                )))

            case "thread/realtime/transcript/delta":
                let threadID = try requireRealtimeString("threadId", in: params)
                guard let role = try realtimeRole(in: params) else { return .ignored }
                let delta = try requireRealtimeString("delta", in: params)
                return .event(.realtime(.transcriptDelta(
                    threadID: threadID,
                    role: role,
                    delta: RealtimeLimits.sanitizedDisplayText(
                        delta,
                        byteLimit: RealtimeLimits.captionBytes,
                        truncationMarker: "…"
                    )
                )))

            case "thread/realtime/transcript/done":
                let threadID = try requireRealtimeString("threadId", in: params)
                guard let role = try realtimeRole(in: params) else { return .ignored }
                let text = try requireRealtimeString("text", in: params)
                return .event(.realtime(.transcriptDone(
                    threadID: threadID,
                    role: role,
                    text: RealtimeLimits.sanitizedDisplayText(
                        text,
                        byteLimit: RealtimeLimits.captionBytes,
                        truncationMarker: "…"
                    )
                )))

            case "thread/realtime/sdp":
                let threadID = try requireRealtimeString("threadId", in: params)
                let value = try requireRealtimeString("sdp", in: params)
                guard RealtimeLimits.isWithin(value, byteLimit: RealtimeLimits.sdpBytes) else {
                    throw RealtimeValidationError("sdp exceeds \(RealtimeLimits.sdpBytes) bytes")
                }
                return .event(.realtime(.sdp(threadID: threadID, value: value)))

            case "thread/realtime/error":
                let threadID = try requireRealtimeString("threadId", in: params)
                let message = try requireRealtimeString("message", in: params)
                return .event(.realtime(.error(
                    threadID: threadID,
                    message: RealtimeLimits.sanitizedDisplayText(
                        message,
                        byteLimit: RealtimeLimits.errorBytes,
                        truncationMarker: "…"
                    )
                )))

            case "thread/realtime/closed":
                let threadID = try requireRealtimeString("threadId", in: params)
                let rawReason = try optionalRealtimeString(
                    "reason",
                    in: params
                )
                let reason: RealtimeCloseReason
                switch rawReason {
                case "requested": reason = .requested
                case "transport_closed": reason = .transportClosed
                case "error": reason = .error
                default:
                    reason = .other(rawReason.map {
                        RealtimeLimits.sanitizedDisplayText(
                            $0,
                            byteLimit: RealtimeLimits.closeReasonBytes,
                            truncationMarker: "…"
                        ).value
                    })
                }
                return .event(.realtime(.closed(threadID: threadID, reason: reason)))

            default:
                return .ignored
            }
        } catch let error as RealtimeValidationError {
            return realtimeInvalid(method: method, params: params, detail: error.detail)
        } catch {
            return realtimeInvalid(method: method, params: params, detail: error.localizedDescription)
        }
    }

    private static func requireRealtimeString(_ key: String, in params: JSONValue) throws -> String {
        guard params.objectValue != nil, let value = params[key]?.stringValue else {
            throw RealtimeValidationError("\(key) must be a string")
        }
        return value
    }

    private static func optionalRealtimeString(
        _ key: String,
        in params: JSONValue,
        byteLimit: Int? = nil
    ) throws -> String? {
        guard let value = params[key] else {
            throw RealtimeValidationError("\(key) must be a string or null")
        }
        if case .null = value { return nil }
        guard let string = value.stringValue else {
            throw RealtimeValidationError("\(key) must be a string or null")
        }
        if let byteLimit, !RealtimeLimits.isWithin(string, byteLimit: byteLimit) {
            throw RealtimeValidationError("\(key) exceeds \(byteLimit) bytes")
        }
        return string
    }

    private static func realtimeRole(in params: JSONValue) throws -> RealtimeTranscriptRole? {
        let rawRole = try requireRealtimeString("role", in: params)
        guard RealtimeLimits.isWithin(rawRole, byteLimit: RealtimeLimits.roleBytes) else {
            throw RealtimeValidationError("role exceeds \(RealtimeLimits.roleBytes) bytes")
        }
        switch rawRole {
        case "user": return .user
        case "assistant": return .assistant
        default: return nil
        }
    }

    private static func realtimeInvalid(
        method: String,
        params: JSONValue,
        detail: String
    ) -> CodexEventMappingOutcome {
        .realtimeInvalid(
            threadID: params["threadId"]?.stringValue,
            message: RealtimeLimits.sanitizedDisplayText(
                "Notification '\(method)' has invalid parameters: \(detail).",
                byteLimit: RealtimeLimits.errorBytes,
                truncationMarker: "…"
            ).value
        )
    }

    private static func requireString(
        _ key: String,
        in params: JSONValue,
        method: String
    ) throws -> String {
        guard params.objectValue != nil, let value = params[key]?.stringValue else {
            throw invalid(method, "\(key) must be a string")
        }
        return value
    }

    private static func invalid(_ method: String, _ detail: String) -> CodexEventMappingError {
        .invalidNotification(method: method, detail: detail)
    }

    private struct RealtimeValidationError: Error {
        let detail: String

        init(_ detail: String) {
            self.detail = detail
        }
    }
}

extension JSONValue {
    var rpcIDValue: RPCID? {
        switch self {
        case let .string(value): .string(value)
        case let .number(value): Int64(exactly: value).map(RPCID.integer)
        default: nil
        }
    }
}
