import Foundation

enum CharacterRecoveryPhase: Equatable, Sendable {
    case awaitingHandshake
    case synchronizing
    case ready
    case restoringContext
    case fallback
}

enum CharacterRecoveryAction: Equatable, Sendable {
    case reloadPage
    case replaceWebProcess
    case resyncSnapshot
    case resetReplacementBudget
    case enterFallback
}

struct CharacterRecoveryStateMachine: Sendable {
    static let handshakeTimeout: TimeInterval = 20
    static let contextRestoreTimeout: TimeInterval = 10
    static let stableReadyResetInterval: TimeInterval = 30

    private(set) var phase: CharacterRecoveryPhase
    private(set) var deadline: TimeInterval?
    private(set) var epoch: UInt64 = 0

    private var usedAutomaticReplacement = false
    private var bridgeRejectionCount = 0
    private var readySince: TimeInterval?
    private var resetRecordedForReadyPeriod = false

    init(startedAt: TimeInterval) {
        phase = .awaitingHandshake
        deadline = startedAt + Self.handshakeTimeout
    }

    mutating func tick(at time: TimeInterval) -> [CharacterRecoveryAction] {
        switch phase {
        case .awaitingHandshake, .synchronizing, .restoringContext:
            guard let deadline, time >= deadline else { return [] }
            return recover(at: time)
        case .ready:
            guard let deadline, time >= deadline else { return [] }
            self.deadline = nil
            guard
                usedAutomaticReplacement,
                !resetRecordedForReadyPeriod,
                let readySince,
                time - readySince >= Self.stableReadyResetInterval
            else { return [] }
            usedAutomaticReplacement = false
            resetRecordedForReadyPeriod = true
            return [.resetReplacementBudget]
        case .fallback:
            return []
        }
    }

    mutating func receivedReady(at time: TimeInterval) {
        guard phase != .fallback else { return }
        phase = .synchronizing
        deadline = time + Self.handshakeTimeout
        readySince = nil
        resetRecordedForReadyPeriod = false
    }

    mutating func snapshotSynchronized(at time: TimeInterval) {
        guard phase == .synchronizing else { return }
        phase = .ready
        deadline = time + Self.stableReadyResetInterval
        readySince = time
        resetRecordedForReadyPeriod = false
    }

    mutating func contextLost(at time: TimeInterval) {
        guard phase == .ready || phase == .synchronizing else { return }
        phase = .restoringContext
        deadline = time + Self.contextRestoreTimeout
        readySince = nil
    }

    mutating func contextRestored(at time: TimeInterval) -> [CharacterRecoveryAction] {
        guard phase == .restoringContext else { return [] }
        phase = .synchronizing
        deadline = time + Self.handshakeTimeout
        readySince = nil
        return [.resyncSnapshot]
    }

    mutating func bridgeRejected(at time: TimeInterval) -> [CharacterRecoveryAction] {
        guard phase != .fallback else { return [] }
        bridgeRejectionCount += 1
        if bridgeRejectionCount == 1 {
            phase = .synchronizing
            deadline = time + Self.handshakeTimeout
            readySince = nil
            return [.resyncSnapshot]
        }
        enterFallback()
        return [.enterFallback]
    }

    mutating func webProcessTerminated(at time: TimeInterval) -> [CharacterRecoveryAction] {
        guard phase != .fallback else { return [] }
        return recover(at: time)
    }

    mutating func retry(at time: TimeInterval) -> [CharacterRecoveryAction] {
        epoch &+= 1
        usedAutomaticReplacement = false
        bridgeRejectionCount = 0
        readySince = nil
        resetRecordedForReadyPeriod = false
        phase = .awaitingHandshake
        deadline = time + Self.handshakeTimeout
        return [.reloadPage]
    }

    private mutating func recover(at time: TimeInterval) -> [CharacterRecoveryAction] {
        if !usedAutomaticReplacement {
            usedAutomaticReplacement = true
            epoch &+= 1
            bridgeRejectionCount = 0
            readySince = nil
            resetRecordedForReadyPeriod = false
            phase = .awaitingHandshake
            deadline = time + Self.handshakeTimeout
            return [.replaceWebProcess]
        }
        enterFallback()
        return [.enterFallback]
    }

    private mutating func enterFallback() {
        phase = .fallback
        deadline = nil
        readySince = nil
    }
}

struct CharacterPagePolicy: Equatable, Sendable {
    let pageURL: URL
    let readAccessURL: URL

    init(pageURL: URL, readAccessURL: URL) {
        self.pageURL = pageURL.standardizedFileURL
        self.readAccessURL = readAccessURL.standardizedFileURL
    }

    func allowsNavigation(to url: URL?, targetFrameIsMain: Bool) -> Bool {
        guard targetFrameIsMain, let url, url.isFileURL else { return false }
        return url.standardizedFileURL == pageURL
    }
}

struct CharacterTopLevelNavigationAuthorization: Equatable, Sendable {
    private var isPrepared = false

    mutating func prepare() {
        isPrepared = true
    }

    mutating func consume(isExpectedPage: Bool) -> Bool {
        defer { isPrepared = false }
        return isPrepared && isExpectedPage
    }

    mutating func invalidate() {
        isPrepared = false
    }
}
