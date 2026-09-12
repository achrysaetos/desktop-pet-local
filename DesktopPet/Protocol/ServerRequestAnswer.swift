import Foundation

enum ApprovalDecision: String, CaseIterable, Equatable, Identifiable, Sendable {
    case accept
    case acceptForSession
    case decline
    case cancel

    var id: String { rawValue }
}

enum PermissionScope: String, Equatable, Sendable {
    case turn
    case session
}

enum MCPElicitationAction: String, Equatable, Sendable {
    case accept
    case decline
    case cancel
}

enum ServerRequestAnswer: Equatable, Sendable {
    case approval(ApprovalDecision)
    case grantPermissions(JSONValue, scope: PermissionScope)
    case denyPermissions
    case userInput([String: [String]])
    case mcp(action: MCPElicitationAction, content: JSONValue?)

    var result: JSONValue {
        switch self {
        case let .approval(decision):
            return .object(["decision": .string(decision.rawValue)])
        case let .grantPermissions(permissions, scope):
            return .object([
                "permissions": permissions,
                "scope": .string(scope.rawValue),
            ])
        case .denyPermissions:
            return .object([
                "permissions": .object([:]),
                "scope": .string(PermissionScope.turn.rawValue),
            ])
        case let .userInput(answers):
            let mapped = answers.mapValues { values in
                JSONValue.object(["answers": .array(values.map(JSONValue.string))])
            }
            return .object(["answers": .object(mapped)])
        case let .mcp(action, content):
            return .object([
                "action": .string(action.rawValue),
                "content": content ?? .null,
            ])
        }
    }
}

extension PendingServerRequest {
    var availableApprovalDecisions: [ApprovalDecision] {
        guard let restriction = params["availableDecisions"] else {
            return ApprovalDecision.allCases
        }
        if restriction == .null { return ApprovalDecision.allCases }
        guard let values = restriction.arrayValue else { return [] }
        return values.compactMap { value in
            value.stringValue.flatMap(ApprovalDecision.init(rawValue:))
        }
    }

    var requestedPermissions: JSONValue {
        params["permissions"] ?? .object([:])
    }

    var autoResolutionMilliseconds: Int? {
        params["autoResolutionMs"]?.integerValue
    }

    var autoResolvedUserInput: ServerRequestAnswer {
        let questions = params["questions"]?.arrayValue ?? []
        var answers: [String: [String]] = [:]

        for question in questions {
            guard
                let id = question["id"]?.stringValue,
                let firstOption = question["options"]?.arrayValue?.first,
                let label = firstOption["label"]?.stringValue
            else { continue }
            answers[id] = [label]
        }

        return .userInput(answers)
    }
}
