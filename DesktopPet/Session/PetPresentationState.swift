import Foundation

enum PetPresentationHealth: Equatable, Sendable {
    case offline
    case connecting
    case needsFolder
    case ready
    case working
    case needsApproval
    case needsInput
    case needsAttention
    case unknown
    case error
}

enum PetPresentationTurnStatus: Equatable, Sendable {
    case completed
    case interrupted
    case failed
    case unknown
}

enum PetPresentationRequestKind: Equatable, Sendable {
    case commandApproval
    case fileApproval
    case permissionApproval
    case userInput
    case mcpElicitation
    case unsupported
}

struct PetPresentationRequest: Equatable, Sendable {
    let id: RPCID
    let kind: PetPresentationRequestKind
}

struct PetPresentationState: Equatable, Sendable {
    let health: PetPresentationHealth
    let taskID: String?
    let turnID: String?
    let petOwnsTurn: Bool
    let turnStatus: PetPresentationTurnStatus?
    let responseRevision: UInt64
    let activeToolCount: Int
    let pendingAttentionRequests: [PetPresentationRequest]

    static let offline = PetPresentationState(
        health: .offline,
        taskID: nil,
        turnID: nil,
        petOwnsTurn: false,
        turnStatus: nil,
        responseRevision: 0,
        activeToolCount: 0,
        pendingAttentionRequests: []
    )
}

extension PetPresentationHealth {
    init(_ health: PetHealthState) {
        switch health {
        case .offline: self = .offline
        case .connecting: self = .connecting
        case .needsFolder: self = .needsFolder
        case .ready: self = .ready
        case .working: self = .working
        case .needsApproval: self = .needsApproval
        case .needsInput: self = .needsInput
        case .needsAttention: self = .needsAttention
        case .unknown: self = .unknown
        case .error: self = .error
        }
    }
}

extension PetPresentationTurnStatus {
    init(_ status: TurnStatus) {
        switch status {
        case .completed: self = .completed
        case .interrupted: self = .interrupted
        case .failed: self = .failed
        case .unknown: self = .unknown
        }
    }
}

extension PetPresentationRequestKind {
    init(_ kind: PendingServerRequest.Kind) {
        switch kind {
        case .commandApproval: self = .commandApproval
        case .fileApproval: self = .fileApproval
        case .permissionApproval: self = .permissionApproval
        case .userInput: self = .userInput
        case .mcpElicitation: self = .mcpElicitation
        case .unsupported: self = .unsupported
        }
    }
}
