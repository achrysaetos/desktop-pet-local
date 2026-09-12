import Foundation

struct ConversationDisplayMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
    var finalizedAt: Date?
    var dismissedAt: Date? = nil
    var opacity: Double
}

struct ConversationHistoryProjection {
    static let dismissalDuration: TimeInterval = 30
    static let transitionInterval: TimeInterval = 0.25

    private var taskID: String?
    private var responseRevision: UInt64?
    private var responseMessageID: UUID?
    private var trackedTurnID: String?
    private var messages: [ConversationDisplayMessage] = []
    private(set) var liveStatus: ConversationDisplayMessage?

    mutating func consume(
        _ state: PetPresentationState,
        responseText: () -> String,
        now: Date
    ) {
        if taskID != state.taskID {
            taskID = state.taskID
            responseMessageID = nil
            trackedTurnID = nil
            messages.removeAll()
            liveStatus = nil
        }

        let isTerminal = !state.petOwnsTurn
            && state.turnStatus != nil
        let isTrackedTurnTerminal = isTerminal && trackedTurnID != nil
        var materializedNonemptyResponse = false

        if state.petOwnsTurn, let turnID = state.turnID {
            trackedTurnID = turnID
        }

        if responseRevision != state.responseRevision {
            responseRevision = state.responseRevision
            let response = responseText()
            if response.isEmpty {
                responseMessageID = nil
            } else {
                materializedNonemptyResponse = true
                if
                    let responseMessageID,
                    let index = messages.firstIndex(where: { $0.id == responseMessageID })
                {
                    messages[index].text = response
                } else {
                    let message = ConversationDisplayMessage(
                        id: UUID(),
                        text: response,
                        createdAt: now,
                        finalizedAt: nil,
                        opacity: 1
                    )
                    responseMessageID = message.id
                    messages = [message]
                }
            }
        }

        if isTrackedTurnTerminal || (isTerminal && materializedNonemptyResponse) {
            if
                let responseMessageID,
                let index = messages.firstIndex(where: { $0.id == responseMessageID }),
                messages[index].finalizedAt == nil
            {
                messages[index].finalizedAt = now
            }
            trackedTurnID = nil
            responseMessageID = nil
        }

        updateStatus(for: state, now: now)
    }

    mutating func visibleMessages(at now: Date) -> [ConversationDisplayMessage] {
        purgeExpiredResponses(at: now)
        return messages.map { stored in
            var visible = stored
            if let dismissedAt = stored.dismissedAt {
                let age = max(0, now.timeIntervalSince(dismissedAt))
                visible.opacity = max(0, 1 - age / Self.dismissalDuration)
            }
            return visible
        }
    }

    mutating func presentLatest(_ message: ConversationDisplayMessage) {
        responseMessageID = nil
        messages = [message]
    }

    mutating func nextTransition(after now: Date) -> Date? {
        purgeExpiredResponses(at: now)
        return messages.compactMap { message -> Date? in
            guard let dismissedAt = message.dismissedAt else { return nil }
            return min(
                now.addingTimeInterval(Self.transitionInterval),
                dismissedAt.addingTimeInterval(Self.dismissalDuration)
            )
        }.min()
    }

    mutating func requestLatestDismissal(at now: Date) -> Bool {
        guard
            liveStatus == nil,
            let index = messages.indices.last,
            messages[index].finalizedAt != nil,
            messages[index].dismissedAt == nil
        else { return false }
        messages[index].dismissedAt = now
        return true
    }

    mutating func cancelLatestDismissal() -> Bool {
        guard
            let index = messages.indices.last,
            messages[index].dismissedAt != nil
        else { return false }
        messages[index].dismissedAt = nil
        return true
    }

    private mutating func updateStatus(for state: PetPresentationState, now: Date) {
        let text: String?
        switch state.health {
        case .connecting:
            text = "Connecting…"
        case .working where responseMessageID == nil:
            text = state.activeToolCount > 0 ? "Working…" : "Thinking…"
        case .needsApproval:
            text = "Approval needed in the attention panel."
        case .needsInput:
            text = "Input needed in the attention panel."
        case .needsAttention:
            text = "Multiple responses needed in the attention panel."
        case .error:
            text = "Attention needed — open Status from the menu."
        case .offline, .needsFolder, .ready, .working, .unknown:
            text = nil
        }

        guard let text else {
            liveStatus = nil
            return
        }
        if liveStatus != nil {
            liveStatus?.text = text
        } else {
            liveStatus = ConversationDisplayMessage(
                id: UUID(),
                text: text,
                createdAt: now,
                finalizedAt: nil,
                opacity: 1
            )
        }
    }

    private mutating func purgeExpiredResponses(at now: Date) {
        messages.removeAll { message in
            guard let dismissedAt = message.dismissedAt else { return false }
            return now.timeIntervalSince(dismissedAt) >= Self.dismissalDuration
        }
    }
}
