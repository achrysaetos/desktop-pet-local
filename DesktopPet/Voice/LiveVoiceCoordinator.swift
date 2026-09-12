import Combine
import Foundation

@MainActor
final class LiveVoiceCoordinator: ObservableObject {
    typealias HostFactory = @MainActor (
        _ generation: UInt64,
        _ mount: any VoiceMediaViewMounting,
        _ eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) throws -> any VoiceMediaHosting

    @Published private(set) var presentation: LiveVoicePresentation

    private(set) var preferredPersona: LiveVoicePersona

    var state: LiveVoiceState {
        presentation.state
    }

    var retainsRemoteOwnership: Bool {
        session != nil
    }

    private enum RemotePhase {
        case none
        case admitting(
            Task<Result<any LiveVoiceRemoteSession, any Error>, Never>
        )
        case admitted(any LiveVoiceRemoteSession)
        case stopping(any LiveVoiceRemoteSession)
        case settled
        case uncertain
    }

    private struct RealtimeStartedNotification {
        let sessionID: String?
        let version: RealtimeConversationVersion
    }

    @MainActor
    private final class Session {
        struct CaptionAccumulator {
            var text = ""
            var wasTruncated = false
            var revision: UInt64 = 0
            var isFinal = false

            mutating func append(_ fragment: BoundedRealtimeText) {
                if isFinal {
                    text = ""
                    wasTruncated = false
                    isFinal = false
                }
                guard !wasTruncated else { return }

                let boundedFragment = Self.bounded(fragment)
                let combined = text + boundedFragment.value
                let boundedCombined = RealtimeLimits.sanitizedDisplayText(
                    combined,
                    byteLimit: RealtimeLimits.captionBytes,
                    truncationMarker: "…"
                )
                text = boundedCombined.value
                wasTruncated = boundedFragment.wasTruncated
                    || boundedCombined.wasTruncated
                if wasTruncated, !text.hasSuffix("…") {
                    text = Self.addTruncationMarker(to: text)
                }
                revision &+= 1
            }

            mutating func replace(with final: BoundedRealtimeText) {
                let boundedFinal = Self.bounded(final)
                text = boundedFinal.value
                wasTruncated = boundedFinal.wasTruncated
                if wasTruncated, !text.hasSuffix("…") {
                    text = Self.addTruncationMarker(to: text)
                }
                isFinal = true
                revision &+= 1
            }

            mutating func clear() {
                guard !text.isEmpty || wasTruncated || isFinal else { return }
                text = ""
                wasTruncated = false
                isFinal = false
                revision &+= 1
            }

            func caption(role: RealtimeTranscriptRole) -> LiveVoiceCaption? {
                guard !text.isEmpty else { return nil }
                return LiveVoiceCaption(
                    role: role,
                    text: text,
                    isFinal: isFinal,
                    wasTruncated: wasTruncated,
                    revision: revision
                )
            }

            private static func bounded(
                _ source: BoundedRealtimeText
            ) -> BoundedRealtimeText {
                let sanitized = RealtimeLimits.sanitizedDisplayText(
                    source.value,
                    byteLimit: RealtimeLimits.captionBytes,
                    truncationMarker: "…"
                )
                return BoundedRealtimeText(
                    value: sanitized.value,
                    wasTruncated: source.wasTruncated || sanitized.wasTruncated
                )
            }

            private static func addTruncationMarker(to value: String) -> String {
                let marker = "…"
                return RealtimeLimits.utf8Prefix(
                    value,
                    byteLimit: RealtimeLimits.captionBytes - marker.utf8.count
                ) + marker
            }
        }

        let generation: UInt64
        let threadID: String
        let voice: LiveVoicePersona
        let remote: any LiveVoiceRemoteServing
        var host: (any VoiceMediaHosting)?

        var remotePhase: RemotePhase = .none
        var startResponseAccepted = false
        var startedNotification: RealtimeStartedNotification?
        var answerEnqueued = false
        var answerApplied = false
        var peerConnected = false
        var ownedCloseSeen = false

        var userCaption = CaptionAccumulator()
        var assistantCaption = CaptionAccumulator()

        var startupTask: Task<Void, Never>?
        var answerApplicationTask: Task<Void, Never>?
        var negotiationDeadlineTask: Task<Void, Never>?
        var localStopTask:
            Task<Result<Void, VoiceMediaHostError>, Never>?
        var remoteStopTask: Task<Void, Never>?
        var remoteDeadlineTask: Task<Void, Never>?
        var remoteDeadlineDuration: Duration?
        var remoteSettlementTask: Task<Void, Never>?
        var teardownTask: Task<Void, Never>?
        var captionPublicationTask: Task<Void, Never>?
        var speakingTailTask: Task<Void, Never>?
        var muteTask: Task<Void, Never>?
        var pendingMutedValue: Bool?

        var explicitEndFailure: VoiceFailure?
        var localTeardownFailure: VoiceFailure?
        var observedAbnormalClose: VoiceFailure?
        var nonCloseFailure: VoiceFailure?
        var terminalFailure: VoiceFailure?
        var resetAvailability: LiveVoiceAvailability?

        var remoteSettlementContinuation:
            CheckedContinuation<Void, Never>?
        var hostDisposed = false

        init(
            generation: UInt64,
            threadID: String,
            voice: LiveVoicePersona,
            remote: any LiveVoiceRemoteServing,
            host: any VoiceMediaHosting
        ) {
            self.generation = generation
            self.threadID = threadID
            self.voice = voice
            self.remote = remote
            self.host = host
        }

        var isMediaReady: Bool {
            startResponseAccepted
                && startedNotification != nil
                && answerApplied
                && peerConnected
        }

        var remoteIsSettled: Bool {
            switch remotePhase {
            case .settled, .uncertain:
                true
            case .none, .admitting, .admitted, .stopping:
                false
            }
        }
    }

    private enum AsyncResult<Value> {
        case success(Value)
        case failure(any Error)
    }

    private let hostFactory: HostFactory
    private let sleeper: any LiveVoiceSleeping
    private let negotiationTimeout: Duration
    private let stopTimeout: Duration
    private let captionPublishInterval: Duration
    private let speechTail: Duration

    private var generation: UInt64 = 0
    private var session: Session?
    private weak var mediaMount: (any VoiceMediaViewMounting)?

    init(
        hostFactory: @escaping HostFactory,
        sleeper: any LiveVoiceSleeping = ContinuousLiveVoiceSleeper(),
        negotiationTimeout: Duration = .seconds(20),
        stopTimeout: Duration = .seconds(2),
        captionPublishInterval: Duration = .milliseconds(100),
        speechTail: Duration = .milliseconds(300),
        preferredPersona: LiveVoicePersona = .cove
    ) {
        self.hostFactory = hostFactory
        self.sleeper = sleeper
        self.negotiationTimeout = negotiationTimeout
        self.stopTimeout = stopTimeout
        self.captionPublishInterval = captionPublishInterval
        self.speechTail = speechTail
        self.preferredPersona = preferredPersona
        presentation = LiveVoicePresentation(
            state: .unavailable(.notConnected),
            userCaption: nil,
            assistantCaption: nil
        )
    }

    func setPreferredPersona(_ persona: LiveVoicePersona) {
        preferredPersona = persona
    }

    deinit {
        let endingSession = session
        Task { @MainActor in
            guard let endingSession else { return }
            endingSession.startupTask?.cancel()
            endingSession.answerApplicationTask?.cancel()
            endingSession.negotiationDeadlineTask?.cancel()
            endingSession.remoteDeadlineTask?.cancel()
            endingSession.captionPublicationTask?.cancel()
            endingSession.speakingTailTask?.cancel()
            endingSession.muteTask?.cancel()

            let localStopTask = Self.ensureOutlivingLocalStopTask(
                for: endingSession
            )
            _ = await localStopTask.value

            _ = Self.beginOutlivingRemoteTeardown(for: endingSession)
            Self.completeRemoteSettlement(
                endingSession,
                as: .settled
            )

            if let teardownTask = endingSession.teardownTask {
                await teardownTask.value
            } else {
                await Self.closeAndDisposeHost(for: endingSession)
            }
        }
    }

    static func live(bundle: Bundle = .main) -> LiveVoiceCoordinator {
        LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                guard let host = VoiceWebViewHost(
                    generation: generation,
                    bundle: bundle,
                    mount: mount,
                    eventHandler: eventHandler,
                    operationsFactory: { VoiceWebViewOperations(webView: $0) },
                    sleep: { try await Task.sleep(for: $0) }
                ) else {
                    throw VoiceMediaHostError.resourceUnavailable
                }
                return host
            }
        )
    }

    func installMediaMount(_ mount: (any VoiceMediaViewMounting)?) {
        mediaMount = mount
    }

    @discardableResult
    func toggleMute() -> Bool {
        switch state {
        case let .listening(muted), let .speaking(muted):
            setMuted(!muted)
        default:
            false
        }
    }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        let currentMuted: Bool
        switch state {
        case let .listening(value), let .speaking(value):
            currentMuted = value
        default:
            return false
        }
        guard
            currentMuted != muted,
            let session,
            session.muteTask == nil,
            session.host?.generation == session.generation
        else { return false }

        session.pendingMutedValue = muted
        session.muteTask = Task {
            @MainActor [weak self, weak session] in
            guard let session else { return }
            let result = await Self.applyMute(muted, to: session.host)
            self?.reduceMuteResult(
                result,
                muted: muted,
                for: session
            )
        }
        return true
    }

    @discardableResult
    func start(
        threadID: String,
        remote: any LiveVoiceRemoteServing
    ) -> Bool {
        guard mayEvaluateStart, mayStartFromCurrentState, let mediaMount else {
            return false
        }

        resetTransientPresentation(session)
        generation &+= 1
        let acceptedGeneration = generation
        publish(
            state: .requestingPermission,
            userCaption: nil,
            assistantCaption: nil
        )

        let createdHost: any VoiceMediaHosting
        do {
            createdHost = try hostFactory(
                acceptedGeneration,
                mediaMount,
                { [weak self] event in
                    self?.consumeMediaEvent(event)
                }
            )
        } catch {
            finishFailureWithoutHost(
                message: displayMessage(
                    for: error,
                    fallback: "Voice media resources are unavailable."
                ),
                retryGate: .allowed
            )
            return true
        }

        let createdSession = Session(
            generation: acceptedGeneration,
            threadID: threadID,
            voice: preferredPersona,
            remote: remote,
            host: createdHost
        )
        session = createdSession

        createdSession.startupTask = Task {
            @MainActor [
                weak self,
                weak createdSession,
                weak createdHost
            ] in
            guard let createdSession else { return }
            let offerResult = await Self.requestOffer(from: createdHost)
            guard let admission = self?.reduceOfferResult(
                offerResult,
                for: createdSession
            ) else { return }
            let admissionResult = await admission.value
            guard let remoteSession = self?.reduceRemoteAdmissionResult(
                admissionResult,
                for: createdSession
            ) else { return }
            let startResult = await Self.waitUntilStarted(remoteSession)
            self?.reduceRemoteStartResult(
                startResult,
                for: createdSession
            )
        }
        return true
    }

    func end(reason: LiveVoiceEndReason) {
        beginAuthoritativeTeardown(
            reason: reason,
            resetAvailability: nil
        )
    }

    func waitForLocalMediaStop() async {
        guard let task = session?.localStopTask else { return }
        _ = await task.value
    }

    func waitForRemoteTeardown() async {
        guard let task = session?.remoteSettlementTask else { return }
        await task.value
    }

    func waitForTerminalHostDisposal() async {
        guard let task = session?.teardownTask else { return }
        await task.value
    }

    func connectionDidReset(availability: LiveVoiceAvailability) {
        if let session {
            beginAuthoritativeTeardown(
                reason: .disconnect,
                resetAvailability: availability
            )
            settleRemoteAfterConnectionReset(session)
            return
        }

        switch availability {
        case .available:
            publish(state: .idle)
        case let .unavailable(reason):
            publish(state: .unavailable(reason))
        }
    }

    private var mayEvaluateStart: Bool {
        switch state {
        case .unavailable, .idle, .failed:
            true
        case .requestingPermission, .connecting, .listening, .speaking, .stopping:
            false
        }
    }

    func consume(
        _ event: CodexRealtimeEvent,
        selectedThreadID: String?
    ) {
        switch event {
        case let .started(threadID, sessionID, version):
            let activeSession = resolveActiveSession(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            )
            guard
                let ownedSession = activeSession
                    ?? resolveRetainedSession(threadID: threadID)
            else { return }
            guard version == .v3 else {
                recordRemoteErrorAndTeardown(
                    message: "Codex reported an incompatible Live Voice protocol version.",
                    retryGate: .reconnectRequired
                )
                return
            }
            guard sessionID == nil || sessionID == threadID else {
                recordRemoteErrorAndTeardown(
                    message: "Codex reported an incompatible Live Voice session.",
                    retryGate: .reconnectRequired
                )
                return
            }
            if activeSession != nil || ownedSession.teardownTask != nil {
                ownedSession.startedNotification = RealtimeStartedNotification(
                    sessionID: sessionID,
                    version: version
                )
            }
            if activeSession != nil {
                publishListeningIfReady(ownedSession)
            } else {
                promoteRemoteDeadlineIfNeeded()
            }

        case let .sdp(threadID, answerSDP):
            guard
                let session = resolveActiveSession(
                    eventThreadID: threadID,
                    selectedThreadID: selectedThreadID
                ),
                !session.answerEnqueued
            else { return }
            session.answerEnqueued = true
            enqueueAnswerApplication(answerSDP, for: session)

        case let .error(threadID, message):
            guard
                resolveActiveSession(
                    eventThreadID: threadID,
                    selectedThreadID: selectedThreadID
                ) != nil || resolveRetainedSession(threadID: threadID) != nil
            else { return }
            let retryGate: VoiceRetryGate = isConfigurationIncompatibility(
                message.value
            ) ? .reconnectRequired : .allowed
            recordRemoteErrorAndTeardown(
                message: message.value,
                retryGate: retryGate
            )

        case let .closed(threadID, reason):
            guard resolveRetainedSession(threadID: threadID) != nil else {
                return
            }
            reduceRemoteClose(reason, threadID: threadID)

        case let .transcriptDelta(threadID, role, delta):
            guard acceptsTranscript(
                threadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            reduceTranscriptDelta(delta, role: role)

        case let .transcriptDone(threadID, role, text):
            guard acceptsTranscript(
                threadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            reduceTranscriptDone(text, role: role)
        }
    }

    func consumeProtocolError(threadID: String?, message: String) {
        guard
            let session,
            threadID == nil || threadID == session.threadID
        else { return }
        recordRemoteErrorAndTeardown(
            message: message,
            retryGate: .reconnectRequired
        )
    }

    func consumeMediaEvent(_ event: VoiceMediaEvent) {
        switch event {
        case let .captureStarted(eventGeneration):
            guard let session = resolveActiveSession(
                generation: eventGeneration
            ) else { return }
            if state == .requestingPermission {
                publish(state: .connecting)
            }
            scheduleNegotiationDeadlineIfNeeded(for: session)

        case let .peerState(eventGeneration, peerState):
            guard let session = resolveActiveSession(
                generation: eventGeneration
            ) else { return }
            switch peerState {
            case .connecting:
                if state == .requestingPermission {
                    publish(state: .connecting)
                }
            case .connected:
                session.peerConnected = true
                publishListeningIfReady(session)
            case .disconnected:
                failActiveStartup(
                    message: "The Live Voice peer disconnected.",
                    retryGate: .allowed
                )
            case .failed:
                failActiveStartup(
                    message: "The Live Voice peer connection failed.",
                    retryGate: .allowed
                )
            case .closed:
                failActiveStartup(
                    message: "The Live Voice peer connection closed.",
                    retryGate: .allowed
                )
            }

        case let .captureStopped(eventGeneration):
            guard resolveActiveSession(
                generation: eventGeneration
            ) != nil else { return }
            failActiveStartup(
                message: "Microphone capture stopped unexpectedly.",
                retryGate: .allowed
            )

        case let .failure(eventGeneration, message):
            guard resolveActiveSession(
                generation: eventGeneration
            ) != nil else { return }
            failActiveStartup(message: message, retryGate: .allowed)

        case let .contentProcessTerminated(eventGeneration):
            guard resolveActiveSession(
                generation: eventGeneration
            ) != nil else { return }
            failActiveStartup(
                message: "The Live Voice media process stopped.",
                retryGate: .allowed
            )
        }
    }

    private func acceptsTranscript(
        threadID: String,
        selectedThreadID: String?
    ) -> Bool {
        guard
            state.isTranscriptActive,
            resolveActiveSession(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ) != nil
        else { return false }
        return true
    }

    private func reduceTranscriptDelta(
        _ delta: BoundedRealtimeText,
        role: RealtimeTranscriptRole
    ) {
        guard let session, session.teardownTask == nil else { return }
        switch role {
        case .user:
            session.userCaption.append(delta)
        case .assistant:
            session.assistantCaption.append(delta)
            cancelSpeakingTailTask(session)
            if case let .listening(muted) = state {
                publishPreservingCaptions(state: .speaking(muted: muted))
            }
        }
        scheduleCaptionPublicationIfNeeded(for: session)
    }

    private func reduceTranscriptDone(
        _ text: BoundedRealtimeText,
        role: RealtimeTranscriptRole
    ) {
        guard let session, session.teardownTask == nil else { return }
        cancelCaptionPublicationTask(session)
        var stateToPublish = state
        switch role {
        case .user:
            session.userCaption.replace(with: text)
        case .assistant:
            session.assistantCaption.replace(with: text)
            if case let .listening(muted) = stateToPublish {
                stateToPublish = .speaking(muted: muted)
            }
            scheduleSpeakingTail(for: session)
        }
        publishAccumulatedCaptions(
            state: stateToPublish,
            session: session
        )
    }

    private func scheduleCaptionPublicationIfNeeded(for session: Session) {
        guard session.captionPublicationTask == nil else { return }
        let publicationSleeper = sleeper
        let interval = captionPublishInterval
        session.captionPublicationTask = Task {
            @MainActor [
                weak self,
                weak session,
                publicationSleeper
            ] in
            let shouldPublish: Bool
            do {
                try await publicationSleeper.sleep(for: interval)
                shouldPublish = true
            } catch {
                shouldPublish = false
            }
            guard
                let self,
                let session,
                shouldPublish,
                !Task.isCancelled,
                self.session === session,
                session.teardownTask == nil,
                self.state.isTranscriptActive
            else { return }
            session.captionPublicationTask = nil
            self.publishAccumulatedCaptions(
                state: self.state,
                session: session
            )
        }
    }

    private func scheduleSpeakingTail(for session: Session) {
        cancelSpeakingTailTask(session)
        let tailSleeper = sleeper
        let duration = speechTail
        session.speakingTailTask = Task {
            @MainActor [weak self, weak session, tailSleeper] in
            let didExpire: Bool
            do {
                try await tailSleeper.sleep(for: duration)
                didExpire = true
            } catch {
                didExpire = false
            }
            guard
                let self,
                let session,
                didExpire,
                !Task.isCancelled,
                self.session === session,
                session.teardownTask == nil,
                case let .speaking(muted) = self.state
            else { return }
            session.speakingTailTask = nil
            self.publishPreservingCaptions(
                state: .listening(muted: muted)
            )
        }
    }

    private static func applyMute(
        _ muted: Bool,
        to muteHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<Void> {
        guard let muteHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            try await muteHost.setMuted(muted)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceMuteResult(
        _ result: AsyncResult<Void>,
        muted: Bool,
        for session: Session
    ) {
        guard
            !Task.isCancelled,
            self.session === session,
            session.teardownTask == nil,
            session.pendingMutedValue == muted
        else {
            return
        }
        session.muteTask = nil
        session.pendingMutedValue = nil

        switch result {
        case .success:
            switch state {
            case .listening:
                publishPreservingCaptions(
                    state: .listening(muted: muted)
                )
            case .speaking:
                publishPreservingCaptions(
                    state: .speaking(muted: muted)
                )
            default:
                break
            }
        case let .failure(error):
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "The microphone mute state could not be changed."
                ),
                retryGate: .allowed
            )
        }
    }

    private var mayStartFromCurrentState: Bool {
        switch state {
        case .idle:
            return session == nil
        case let .failed(failure):
            return failure.retryGate == .allowed
                && session == nil
        default:
            return false
        }
    }

    private static func requestOffer(
        from startupHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<String> {
        guard let startupHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            return .success(try await startupHost.requestOffer())
        } catch {
            return .failure(error)
        }
    }

    private func reduceOfferResult(
        _ result: AsyncResult<String>,
        for session: Session
    ) -> Task<Result<any LiveVoiceRemoteSession, any Error>, Never>? {
        switch result {
        case let .failure(error):
            if retainedRemoteIsMutable(session), state == .stopping {
                session.terminalFailure = sanitizedFailure(
                    message: displayMessage(
                        for: error,
                        fallback: "Codex could not start Live Voice."
                    ),
                    retryGate: .allowed
                )
            }
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                _ = ensureLocalStopTask(for: session)
                session.startupTask = nil
                return nil
            }
            session.startupTask = nil
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Microphone capture could not start."
                ),
                retryGate: .allowed
            )
            return nil
        case let .success(offerSDP):
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                _ = ensureLocalStopTask(for: session)
                session.startupTask = nil
                return nil
            }
            let admission = Task {
                () -> Result<any LiveVoiceRemoteSession, any Error> in
                do {
                    let admitted = try await session.remote.openRealtime(
                        threadID: session.threadID,
                        offerSDP: offerSDP,
                        voice: session.voice
                    )
                    return .success(admitted)
                } catch {
                    return .failure(error)
                }
            }
            session.remotePhase = .admitting(admission)
            return admission
        }
    }

    private func reduceRemoteAdmissionResult(
        _ result: Result<any LiveVoiceRemoteSession, any Error>,
        for session: Session
    ) -> (any LiveVoiceRemoteSession)? {
        switch result {
        case let .success(remoteSession):
            if self.session === session, !session.remoteIsSettled {
                switch session.remotePhase {
                case .none, .admitting:
                    session.remotePhase = .admitted(remoteSession)
                case .admitted, .stopping, .settled, .uncertain:
                    break
                }
            }
            return remoteSession
        case let .failure(error):
            reduceRemoteStartResult(
                .failure(error),
                for: session
            )
            return nil
        }
    }

    private static func waitUntilStarted(
        _ remoteSession: any LiveVoiceRemoteSession
    ) async -> AsyncResult<Void> {
        do {
            try await remoteSession.waitUntilStarted()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceRemoteStartResult(
        _ result: AsyncResult<Void>,
        for session: Session
    ) {
        switch result {
        case let .failure(error):
            if retainedRemoteIsMutable(session) {
                session.nonCloseFailure = sanitizedFailure(
                    message: displayMessage(
                        for: error,
                        fallback: "Codex could not start Live Voice."
                    ),
                    retryGate: .allowed
                )
            }
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                session.startupTask = nil
                return
            }
            session.startupTask = nil
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Codex could not start Live Voice."
                ),
                retryGate: .allowed
            )
        case .success:
            if retainedRemoteIsMutable(session) {
                session.startResponseAccepted = true
                promoteRemoteDeadlineIfNeeded()
            }
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                session.startupTask = nil
                return
            }
            session.startupTask = nil
            session.startResponseAccepted = true
            publishListeningIfReady(session)
        }
    }

    private func enqueueAnswerApplication(
        _ answerSDP: String,
        for session: Session
    ) {
        session.answerApplicationTask = Task {
            @MainActor [weak self, weak session] in
            guard let session else { return }
            let result = await Self.applyAnswer(
                answerSDP,
                to: session.host
            )
            self?.reduceAnswerResult(
                result,
                for: session
            )
        }
    }

    private static func applyAnswer(
        _ answerSDP: String,
        to answerHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<Void> {
        guard let answerHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            try await answerHost.applyAnswer(answerSDP)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceAnswerResult(
        _ result: AsyncResult<Void>,
        for session: Session
    ) {
        switch result {
        case let .failure(error):
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                return
            }
            session.answerApplicationTask = nil
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "The Live Voice answer could not be applied."
                ),
                retryGate: .allowed
            )
        case .success:
            guard
                self.session === session,
                session.teardownTask == nil,
                !Task.isCancelled
            else {
                return
            }
            session.answerApplicationTask = nil
            session.answerApplied = true
            publishListeningIfReady(session)
        }
    }

    private func scheduleNegotiationDeadlineIfNeeded(for session: Session) {
        guard
            session.negotiationDeadlineTask == nil,
            !session.isMediaReady,
            state == .requestingPermission || state == .connecting
        else { return }
        let duration = negotiationTimeout
        let deadlineSleeper = sleeper
        session.negotiationDeadlineTask = Task {
            @MainActor [weak self, weak session, deadlineSleeper] in
            let didReachDeadline: Bool
            do {
                try await deadlineSleeper.sleep(for: duration)
                didReachDeadline = true
            } catch {
                didReachDeadline = false
            }
            guard
                let self,
                let session,
                self.session === session
            else { return }
            session.negotiationDeadlineTask = nil
            guard didReachDeadline, !Task.isCancelled else { return }
            if self.state == .stopping {
                self.reduceRemoteDeadline(for: session)
                return
            }
            guard
                session.teardownTask == nil,
                !session.isMediaReady
            else { return }
            self.failActiveStartup(
                message: "Live Voice negotiation timed out.",
                retryGate: .allowed
            )
        }
    }

    private func publishListeningIfReady(_ session: Session) {
        guard
            session.isMediaReady,
            self.session === session,
            session.teardownTask == nil,
            state == .requestingPermission || state == .connecting
        else { return }
        cancelNegotiationDeadlineTask(session)
        publish(state: .listening(muted: false))
    }

    private func failActiveStartup(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        beginAuthoritativeTeardown(
            reason: .failure(failure),
            resetAvailability: nil
        )
    }

    private func beginAuthoritativeTeardown(
        reason: LiveVoiceEndReason,
        resetAvailability requestedResetAvailability: LiveVoiceAvailability?
    ) {
        guard let session else { return }
        if let requestedResetAvailability {
            session.resetAvailability = requestedResetAvailability
        }
        if
            case let .failure(failure) = reason,
            session.explicitEndFailure == nil
        {
            session.explicitEndFailure = failure
        }

        guard session.teardownTask == nil else { return }
        resetTransientPresentation(session)
        generation &+= 1
        cancelStartupTask(session)
        cancelAnswerApplicationTask(session)
        cancelNegotiationDeadlineTask(session)
        cancelRemoteDeadlineTask(session)
        publish(
            state: .stopping,
            userCaption: nil,
            assistantCaption: nil
        )

        _ = ensureLocalStopTask(for: session)
        _ = ensureRemoteSettlementTask(for: session)
        if case .none = session.remotePhase {
            settleRemote(session, as: .settled)
        }
        _ = ensureTeardown(for: session, reason: reason)
    }

    private func ensureLocalStopTask(
        for session: Session
    ) -> Task<Result<Void, VoiceMediaHostError>, Never> {
        Self.ensureOutlivingLocalStopTask(for: session)
    }

    private static func ensureOutlivingLocalStopTask(
        for session: Session
    ) -> Task<Result<Void, VoiceMediaHostError>, Never> {
        if let task = session.localStopTask {
            return task
        }
        guard let host = session.host else {
            let task = Task {
                Result<Void, VoiceMediaHostError>.success(())
            }
            session.localStopTask = task
            return task
        }
        let task = host.stopLocalMedia()
        session.localStopTask = task
        return task
    }

    private func ensureRemoteSettlementTask(
        for session: Session
    ) -> Task<Void, Never> {
        if let task = session.remoteSettlementTask {
            return task
        }
        let task = Task { @MainActor [weak session] in
            guard let session else { return }
            await withCheckedContinuation { continuation in
                if session.remoteIsSettled {
                    continuation.resume()
                } else {
                    session.remoteSettlementContinuation = continuation
                }
            }
        }
        session.remoteSettlementTask = task
        return task
    }

    private func ensureTeardown(
        for session: Session,
        reason: LiveVoiceEndReason
    ) -> Task<Void, Never> {
        if let task = session.teardownTask {
            return task
        }
        let localStopTask = ensureLocalStopTask(for: session)
        let remoteSettlementTask = ensureRemoteSettlementTask(for: session)
        let task = Task { @MainActor [weak self, session] in
            let localResult = await localStopTask.value
            Self.resumeTeardownAfterLocalRelease(
                localResult,
                session: session,
                coordinator: self
            )

            await remoteSettlementTask.value
            await Self.closeAndDisposeHost(for: session)
            self?.finishTerminalPresentation(
                for: session,
                reason: reason
            )
            session.teardownTask = nil
        }
        session.teardownTask = task
        return task
    }

    private static func resumeTeardownAfterLocalRelease(
        _ result: Result<Void, VoiceMediaHostError>,
        session: Session,
        coordinator: LiveVoiceCoordinator?
    ) {
        guard
            let coordinator,
            coordinator.session === session
        else {
            _ = beginOutlivingRemoteTeardown(for: session)
            return
        }
        coordinator.retainLocalStopFailure(result, in: session)
        coordinator.beginRemoteTeardown(for: session)
    }

    private static func closeAndDisposeHost(for session: Session) async {
        guard !session.hostDisposed, let host = session.host else { return }
        await host.closeTransport().value
        guard !session.hostDisposed else {
            session.host = nil
            return
        }
        host.dispose()
        session.hostDisposed = true
        session.host = nil
    }

    private func retainLocalStopFailure(
        _ result: Result<Void, VoiceMediaHostError>,
        in session: Session
    ) {
        guard case let .failure(error) = result else { return }
        let retryGate = session.explicitEndFailure?.retryGate
            ?? session.observedAbnormalClose?.retryGate
            ?? .allowed
        session.localTeardownFailure = sanitizedFailure(
            message: displayMessage(
                for: error,
                fallback: "Microphone capture did not release."
            ),
            retryGate: retryGate
        )
        if !session.hostDisposed, let host = session.host {
            host.dispose()
            session.hostDisposed = true
            session.host = nil
        }
    }

    private func beginRemoteTeardown(for session: Session) {
        guard self.session === session, !session.remoteIsSettled else {
            return
        }
        switch session.remotePhase {
        case .none:
            settleRemote(session, as: .settled)
        case .admitting:
            scheduleRemoteDeadline(
                duration: negotiationTimeout,
                for: session
            )
            _ = Self.enqueueRemoteStopIfNeeded(
                for: session,
                coordinator: self
            )
        case .admitted:
            _ = Self.enqueueRemoteStopIfNeeded(
                for: session,
                coordinator: self
            )
        case .stopping:
            break
        case .settled, .uncertain:
            break
        }
    }

    private static func beginOutlivingRemoteTeardown(
        for session: Session
    ) -> Task<Void, Never>? {
        guard !session.remoteIsSettled else { return nil }
        switch session.remotePhase {
        case .none:
            completeRemoteSettlement(session, as: .settled)
            return nil
        case .admitting, .admitted:
            return enqueueRemoteStopIfNeeded(
                for: session,
                coordinator: nil
            )
        case .stopping:
            if let task = session.remoteStopTask {
                return task
            }
            completeRemoteSettlement(session, as: .settled)
            return nil
        case .settled, .uncertain:
            return nil
        }
    }

    private static func enqueueRemoteStopIfNeeded(
        for session: Session,
        coordinator: LiveVoiceCoordinator?
    ) -> Task<Void, Never>? {
        guard
            session.remoteStopTask == nil,
            !session.remoteIsSettled
        else { return session.remoteStopTask }

        let admission: Task<
            Result<any LiveVoiceRemoteSession, any Error>,
            Never
        >
        switch session.remotePhase {
        case let .admitting(task):
            admission = task
        case let .admitted(remoteSession):
            admission = Task { .success(remoteSession) }
        case .none, .stopping, .settled, .uncertain:
            return nil
        }

        let task = Task {
            @MainActor [weak coordinator, weak session] in
            let admissionResult = await admission.value
            guard !Task.isCancelled else { return }

            switch admissionResult {
            case let .failure(error):
                guard let retainedSession = session else { return }
                retainedSession.remoteStopTask = nil
                if
                    let coordinator,
                    coordinator.session === retainedSession
                {
                    coordinator.reduceStartAdmissionFailure(
                        error,
                        for: retainedSession
                    )
                } else {
                    completeRemoteSettlement(
                        retainedSession,
                        as: .settled
                    )
                }

            case let .success(remoteSession):
                if
                    let retainedSession = session,
                    !retainedSession.remoteIsSettled
                {
                    cancelRemoteDeadlineTaskForOutlivingCleanup(
                        retainedSession
                    )
                    retainedSession.remotePhase = .stopping(remoteSession)
                    if
                        let coordinator,
                        coordinator.session === retainedSession
                    {
                        coordinator.scheduleRemoteDeadline(
                            duration: coordinator.stopTimeout,
                            for: retainedSession
                        )
                    }
                }
                let result: AsyncResult<Void>
                do {
                    try await remoteSession.admitStop()
                    result = .success(())
                } catch {
                    result = .failure(error)
                }
                guard let retainedSession = session else { return }
                retainedSession.remoteStopTask = nil
                guard
                    !Task.isCancelled,
                    !retainedSession.remoteIsSettled
                else { return }
                if
                    let coordinator,
                    coordinator.session === retainedSession
                {
                    coordinator.reduceStopAdmission(
                        result,
                        for: retainedSession
                    )
                } else {
                    completeRemoteSettlement(
                        retainedSession,
                        as: .settled
                    )
                }
            }
        }
        session.remoteStopTask = task
        return task
    }

    private func reduceStartAdmissionFailure(
        _ error: any Error,
        for session: Session
    ) {
        guard retainedRemoteIsMutable(session) else { return }
        session.nonCloseFailure = sanitizedFailure(
            message: displayMessage(
                for: error,
                fallback: "Codex could not start Live Voice."
            ),
            retryGate: .allowed
        )
    }

    private func reduceStopAdmission(
        _ result: AsyncResult<Void>,
        for session: Session
    ) {
        guard self.session === session else { return }
        if
            case let .failure(error) = result,
            retainedRemoteIsMutable(session),
            !session.ownedCloseSeen,
            session.observedAbnormalClose == nil
        {
            session.terminalFailure = sanitizedFailure(
                message: displayMessage(
                    for: error,
                    fallback: "Codex could not stop Live Voice."
                ),
                retryGate: .allowed
            )
        }
        if session.ownedCloseSeen {
            settleRemote(session, as: .settled)
        } else if !session.remoteIsSettled {
            scheduleRemoteDeadline(duration: stopTimeout, for: session)
        }
    }

    private func recordRemoteErrorAndTeardown(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        guard let session, !session.remoteIsSettled else { return }
        session.nonCloseFailure = failure
        if state != .stopping {
            beginAuthoritativeTeardown(
                reason: .failure(failure),
                resetAvailability: nil
            )
        }
    }

    private func reduceRemoteClose(
        _ reason: RealtimeCloseReason,
        threadID: String
    ) {
        guard
            let session,
            session.threadID == threadID,
            !session.remoteIsSettled
        else { return }
        if
            (reason == .requested || reason == .transportClosed),
            case .stopping = session.remotePhase
        {
            session.ownedCloseSeen = true
            if session.observedAbnormalClose == nil {
                session.terminalFailure = nil
            }
            if session.remoteStopTask == nil {
                settleRemote(session, as: .settled)
            }
            return
        }

        let failure = sanitizedFailure(
            message: closeFailureMessage(reason),
            retryGate: .allowed
        )
        session.observedAbnormalClose = failure
        if state != .stopping {
            beginAuthoritativeTeardown(
                reason: .failure(failure),
                resetAvailability: nil
            )
        }
    }

    private func promoteRemoteDeadlineIfNeeded() {
        guard
            state == .stopping,
            let session,
            case .stopping = session.remotePhase,
            session.remoteStopTask == nil,
            !session.remoteIsSettled,
            session.remoteDeadlineDuration != stopTimeout
        else { return }
        cancelNegotiationDeadlineTask(session)
        cancelRemoteDeadlineTask(session)
        scheduleRemoteDeadline(duration: stopTimeout, for: session)
    }

    private func scheduleRemoteDeadline(
        duration: Duration,
        for session: Session
    ) {
        guard session.remoteDeadlineTask == nil else { return }
        let deadlineSleeper = sleeper
        session.remoteDeadlineDuration = duration
        session.remoteDeadlineTask = Task {
            @MainActor [weak self, weak session, deadlineSleeper] in
            let didReachDeadline: Bool
            do {
                try await deadlineSleeper.sleep(for: duration)
                didReachDeadline = true
            } catch {
                didReachDeadline = false
            }
            guard
                let self,
                let session,
                didReachDeadline,
                !Task.isCancelled,
                self.session === session
            else { return }
            session.remoteDeadlineTask = nil
            session.remoteDeadlineDuration = nil
            self.reduceRemoteDeadline(for: session)
        }
    }

    private func reduceRemoteDeadline(for session: Session) {
        guard
            self.session === session,
            !session.remoteIsSettled
        else { return }
        let deadlineFailure: VoiceFailure
        if
            let existing = session.explicitEndFailure
                ?? session.nonCloseFailure
                ?? session.terminalFailure
        {
            deadlineFailure = VoiceFailure(
                message: existing.message,
                retryGate: .reconnectRequired
            )
            session.explicitEndFailure = nil
        } else {
            deadlineFailure = sanitizedFailure(
                message: "Live Voice remote state is unknown; reconnect before retrying.",
                retryGate: .reconnectRequired
            )
        }
        session.terminalFailure = deadlineFailure
        if session.observedAbnormalClose != nil {
            session.observedAbnormalClose = deadlineFailure
        }
        settleRemote(session, as: .uncertain)
    }

    private func settleRemoteAfterConnectionReset(_ session: Session) {
        guard self.session === session else { return }
        session.remoteStopTask?.cancel()
        cancelNegotiationDeadlineTask(session)
        cancelRemoteDeadlineTask(session)
        settleRemote(session, as: .settled)
    }

    private func settleRemote(
        _ session: Session,
        as phase: RemotePhase
    ) {
        guard self.session === session else { return }
        Self.completeRemoteSettlement(session, as: phase)
    }

    private static func completeRemoteSettlement(
        _ session: Session,
        as phase: RemotePhase
    ) {
        session.remotePhase = phase
        session.negotiationDeadlineTask?.cancel()
        session.negotiationDeadlineTask = nil
        cancelRemoteDeadlineTaskForOutlivingCleanup(session)
        let continuation = session.remoteSettlementContinuation
        session.remoteSettlementContinuation = nil
        continuation?.resume()
    }

    private func finishTerminalPresentation(
        for session: Session,
        reason _: LiveVoiceEndReason
    ) {
        guard self.session === session else { return }
        let remoteFailure = session.explicitEndFailure
            ?? session.observedAbnormalClose
            ?? session.terminalFailure
            ?? session.nonCloseFailure

        self.session = nil
        if let localTeardownFailure = session.localTeardownFailure {
            let failure = VoiceFailure(
                message: localTeardownFailure.message,
                retryGate: remoteFailure?.retryGate == .reconnectRequired
                    ? .reconnectRequired
                    : localTeardownFailure.retryGate
            )
            publish(state: .failed(failure))
        } else if let resetAvailability = session.resetAvailability {
            switch resetAvailability {
            case .available:
                publish(state: .idle)
            case let .unavailable(reason):
                publish(state: .unavailable(reason))
            }
        } else if let remoteFailure {
            publish(state: .failed(remoteFailure))
        } else {
            publish(state: .idle)
        }
    }

    private func finishFailureWithoutHost(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        generation &+= 1
        session = nil
        publish(
            state: .failed(
                sanitizedFailure(
                    message: message,
                    retryGate: retryGate
                )
            )
        )
    }

    private func cancelStartupTask(_ session: Session) {
        session.startupTask?.cancel()
        session.startupTask = nil
    }

    private func cancelAnswerApplicationTask(_ session: Session) {
        session.answerApplicationTask?.cancel()
        session.answerApplicationTask = nil
    }

    private func cancelNegotiationDeadlineTask(_ session: Session) {
        session.negotiationDeadlineTask?.cancel()
        session.negotiationDeadlineTask = nil
    }

    private func cancelRemoteDeadlineTask(_ session: Session) {
        Self.cancelRemoteDeadlineTaskForOutlivingCleanup(session)
    }

    private static func cancelRemoteDeadlineTaskForOutlivingCleanup(
        _ session: Session
    ) {
        session.remoteDeadlineTask?.cancel()
        session.remoteDeadlineTask = nil
        session.remoteDeadlineDuration = nil
    }

    private func cancelCaptionPublicationTask(_ session: Session) {
        session.captionPublicationTask?.cancel()
        session.captionPublicationTask = nil
    }

    private func cancelSpeakingTailTask(_ session: Session) {
        session.speakingTailTask?.cancel()
        session.speakingTailTask = nil
    }

    private func cancelMuteTask(_ session: Session) {
        session.muteTask?.cancel()
        session.muteTask = nil
        session.pendingMutedValue = nil
    }

    private func resetTransientPresentation(_ session: Session?) {
        guard let session else { return }
        cancelCaptionPublicationTask(session)
        cancelSpeakingTailTask(session)
        cancelMuteTask(session)
        session.userCaption.clear()
        session.assistantCaption.clear()
    }

    private func resolveActiveSession(
        eventThreadID: String,
        selectedThreadID: String?
    ) -> Session? {
        guard
            let session,
            session.teardownTask == nil,
            session.threadID == eventThreadID,
            selectedThreadID == session.threadID
        else { return nil }
        return session
    }

    private func resolveRetainedSession(threadID: String) -> Session? {
        guard let session, session.threadID == threadID else { return nil }
        return session
    }

    private func retainedRemoteIsMutable(_ session: Session) -> Bool {
        self.session === session && !session.remoteIsSettled
    }

    private func resolveActiveSession(
        generation eventGeneration: UInt64
    ) -> Session? {
        guard
            let session,
            session.teardownTask == nil,
            session.generation == eventGeneration,
            session.host?.generation == eventGeneration
        else { return nil }
        return session
    }

    private func sanitizedFailure(
        message: String,
        retryGate: VoiceRetryGate
    ) -> VoiceFailure {
        let bounded = RealtimeLimits.sanitizedDisplayText(
            message,
            byteLimit: RealtimeLimits.errorBytes,
            truncationMarker: "…"
        )
        return VoiceFailure(
            message: bounded.value.isEmpty
                ? "Live Voice failed."
                : bounded.value,
            retryGate: retryGate
        )
    }

    private func displayMessage(
        for error: any Error,
        fallback: String
    ) -> String {
        if let localized = error as? any LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return fallback
    }

    private func isConfigurationIncompatibility(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return normalized.contains("configured voice")
            || normalized.contains("configured mode")
            || normalized.contains("nonconversational")
    }

    private func closeFailureMessage(_ reason: RealtimeCloseReason) -> String {
        switch reason {
        case .requested:
            "Live Voice closed unexpectedly."
        case .transportClosed:
            "The Live Voice transport closed."
        case .error:
            "Codex closed Live Voice because of an error."
        case .other:
            "Codex closed Live Voice unexpectedly."
        }
    }

    private func publish(
        state: LiveVoiceState,
        userCaption: LiveVoiceCaption? = nil,
        assistantCaption: LiveVoiceCaption? = nil
    ) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: userCaption,
            assistantCaption: assistantCaption
        )
    }

    private func publishPreservingCaptions(state: LiveVoiceState) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: presentation.userCaption,
            assistantCaption: presentation.assistantCaption
        )
    }

    private func publishAccumulatedCaptions(
        state: LiveVoiceState,
        session: Session
    ) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: session.userCaption.caption(role: .user),
            assistantCaption: session.assistantCaption.caption(role: .assistant)
        )
    }
}
