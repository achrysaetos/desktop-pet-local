import Foundation

enum CharacterBridgeCommand: Equatable, Sendable {
    case snapshot(CharacterSnapshot, initial: Bool)
    case pointer(CharacterPointer?)
    case event(CharacterEvent)
}

struct CharacterCommandQueue: Sendable {
    private struct PendingEvent: Sendable {
        let event: CharacterEvent
        let contextEpoch: UInt64
    }

    private var latestSnapshot: CharacterSnapshot?
    private var latestPointer: CharacterPointer?
    private var hasLatestPointer = false
    private var snapshotPending = false
    private var pointerPending = false
    private var pendingEvent: PendingEvent?
    private var inFlight: CharacterBridgeCommand?
    private var rendererIsReady = false
    private var needsInitialSnapshot = true
    private var eventDispatchedSincePointer = false

    private(set) var isUsable = false
    private(set) var isDisposed = false

    mutating func replaceSnapshot(_ snapshot: CharacterSnapshot) {
        guard !isDisposed else { return }
        latestSnapshot = snapshot
        if let pendingEvent, snapshot.contextEpoch != pendingEvent.contextEpoch {
            self.pendingEvent = nil
        }
        if rendererIsReady {
            snapshotPending = true
        }
    }

    mutating func replacePointer(_ pointer: CharacterPointer?) {
        guard !isDisposed else { return }
        latestPointer = pointer
        hasLatestPointer = true
        pointerPending = true
    }

    mutating func enqueue(_ event: CharacterEvent) {
        guard
            !isDisposed,
            rendererIsReady,
            let latestSnapshot,
            event.contextEpoch == latestSnapshot.contextEpoch
        else { return }
        if let pendingEvent,
           event.kind.transportPriority < pendingEvent.event.kind.transportPriority {
            return
        }
        pendingEvent = PendingEvent(
            event: event,
            contextEpoch: latestSnapshot.contextEpoch
        )
    }

    mutating func rendererBecameReady() {
        guard !isDisposed else { return }
        rendererIsReady = true
        isUsable = false
        needsInitialSnapshot = true
        inFlight = nil
        pendingEvent = nil
        snapshotPending = latestSnapshot != nil
        pointerPending = hasLatestPointer
        eventDispatchedSincePointer = false
    }

    mutating func rendererBecameUnavailable() {
        guard !isDisposed else { return }
        rendererIsReady = false
        isUsable = false
        needsInitialSnapshot = true
        snapshotPending = false
        pendingEvent = nil
        inFlight = nil
        eventDispatchedSincePointer = false
    }

    mutating func nextCommand() -> CharacterBridgeCommand? {
        guard !isDisposed, rendererIsReady, inFlight == nil else { return nil }

        let command: CharacterBridgeCommand
        if snapshotPending, let latestSnapshot {
            snapshotPending = false
            command = .snapshot(latestSnapshot, initial: needsInitialSnapshot)
        } else if
            isUsable,
            let pendingEvent,
            !eventDispatchedSincePointer
        {
            self.pendingEvent = nil
            eventDispatchedSincePointer = true
            command = .event(pendingEvent.event)
        } else if isUsable, pointerPending {
            pointerPending = false
            eventDispatchedSincePointer = false
            command = .pointer(latestPointer)
        } else if isUsable, let pendingEvent {
            self.pendingEvent = nil
            eventDispatchedSincePointer = true
            command = .event(pendingEvent.event)
        } else {
            return nil
        }
        inFlight = command
        return command
    }

    mutating func commandCompleted(succeeded: Bool) {
        guard let command = inFlight else { return }
        inFlight = nil
        if case let .snapshot(_, initial) = command, initial, succeeded {
            needsInitialSnapshot = false
            isUsable = true
        }
    }

    mutating func requestSnapshotResync() {
        guard !isDisposed, rendererIsReady, latestSnapshot != nil else { return }
        snapshotPending = true
    }

    mutating func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        isUsable = false
        rendererIsReady = false
        snapshotPending = false
        pointerPending = false
        pendingEvent = nil
        inFlight = nil
        latestSnapshot = nil
        latestPointer = nil
        hasLatestPointer = false
        eventDispatchedSincePointer = false
    }
}

private extension CharacterEventKind {
    var transportPriority: Int {
        switch self {
        case .turnCompleted: 1
        case .exceptionalSuccess: 2
        case .requestArrived: 3
        case .turnFailed: 4
        case .turnInterrupted: 5
        }
    }
}
