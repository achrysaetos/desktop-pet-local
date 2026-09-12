import Foundation

enum CodexBridgeError: Error, Equatable, LocalizedError, Sendable {
    case notConnected
    case alreadyConnected
    case malformedResponse(String)
    case repeatedCursor(method: String, cursor: String)
    case requestTimedOut(String)
    case transportClosed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Codex is not connected."
        case .alreadyConnected:
            "Codex is already connected."
        case let .malformedResponse(message):
            "Codex returned an incompatible response: \(message)"
        case let .repeatedCursor(method, cursor):
            "Codex discovery request '\(method)' repeated cursor '\(cursor)'."
        case let .requestTimedOut(method):
            "Codex request '\(method)' timed out."
        case let .transportClosed(message):
            message
        }
    }
}

actor CodexAppServer {
    @TaskLocal private static var applicationDeliveryOrigin: ApplicationDeliveryOrigin?

    fileprivate struct AdmittedRequest: Sendable {
        let id: RPCID
        let connectionEpoch: UInt64
        let result: AsyncOneShot<JSONValue>
    }

    private let transport: any RPCTransport
    private let requestTimeout: Duration
    private let applicationServerID = UUID()

    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private var eventHandlerEpoch: UInt64?
    private var eventDeliveryDrain: EventDeliveryDrain?
    private var activeApplicationDeliveryInvocations: Set<UUID> = []
    private var pending: [RPCID: PendingRequest] = [:]
    private var nextRequestID: Int64 = 1
    private var connectionPhase: ConnectionPhase = .idle
    private var nextConnectionEpoch: UInt64 = 1
    private var realtimeAvailable = false
    private var detectedVersion = "unknown"
    private var shutdownTask: Task<Void, Never>?
    private var writerGeneration: UInt64 = 0
    private var writeDrainTask: Task<Void, Never>?
    private var queuedWrites: ArraySlice<QueuedWrite> = []
    private var inFlightWrite: QueuedWrite?

    init(
        transport: any RPCTransport,
        requestTimeout: Duration = .seconds(30)
    ) {
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        guard connectionPhase == .idle, shutdownTask == nil else {
            throw CodexBridgeError.alreadyConnected
        }
        let connectionEpoch = nextConnectionEpoch
        nextConnectionEpoch &+= 1
        connectionPhase = .starting(connectionEpoch)
        writerGeneration &+= 1
        realtimeAvailable = false
        self.eventHandler = eventHandler
        eventHandlerEpoch = connectionEpoch
        eventDeliveryDrain = EventDeliveryDrain(
            connectionEpoch: connectionEpoch,
            isAdmitting: true,
            activeCount: 0,
            completion: EventDeliveryCompletion()
        )
        do {
            let startInfo = try await transport.start { [weak self] event in
                await self?.handle(event, connectionEpoch: connectionEpoch)
            }
            guard connectionPhase == .starting(connectionEpoch), shutdownTask == nil else {
                throw CodexBridgeError.transportClosed(
                    "Codex connection startup was superseded."
                )
            }
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams(
                    realtimeEnabled: startInfo.launchMode == .realtimeV3
                ),
                connectionEpoch: connectionEpoch
            )
            try await sendQueued(
                RPCWireEncoder.notification(method: "initialized"),
                connectionEpoch: connectionEpoch
            )

            let userAgent = result["userAgent"]?.stringValue
            detectedVersion = CodexVersionPolicy.userAgentVersion(in: userAgent ?? "") ?? "unknown"
            let liveVoiceAvailability = Self.liveVoiceAvailability(
                startInfo: startInfo,
                initializedVersion: detectedVersion
            )
            realtimeAvailable = liveVoiceAvailability == .available
            let warning = Self.compatibilityWarning(
                startInfo: startInfo,
                initializedVersion: detectedVersion
            )
            let info = ConnectionInfo(
                codexVersion: detectedVersion,
                codexHome: result["codexHome"]?.stringValue,
                userAgent: userAgent,
                warning: warning,
                liveVoiceAvailability: liveVoiceAvailability
            )
            guard connectionPhase == .starting(connectionEpoch), shutdownTask == nil else {
                throw CodexBridgeError.transportClosed(
                    "Codex connection startup was superseded."
                )
            }
            connectionPhase = .connected(connectionEpoch)
            await publish(.connected(info), connectionEpoch: connectionEpoch)
            return info
        } catch {
            if connectionPhase.epoch == connectionEpoch {
                await shutDown(
                    message: error.localizedDescription,
                    publish: false,
                    connectionEpoch: connectionEpoch
                )
            }
            throw error
        }
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/list",
            params: CodexRequestFactory.listThreadsParams(cwd: cwd, limit: limit),
            connectionEpoch: connectionEpoch
        )
        guard let values = result["data"]?.arrayValue else {
            throw CodexBridgeError.malformedResponse("thread/list omitted data")
        }
        let summaries = try values.map(Self.parseThreadSummary)
        return Array(summaries.lazy.filter { $0.cwd == cwd }.prefix(max(0, limit)))
    }

    func listModels() async throws -> [ModelOption] {
        let connectionEpoch = try requireConnection()
        var cursor: String?
        var requestedCursors: Set<String> = []
        var models: [ModelOption] = []

        while true {
            if let cursor, !requestedCursors.insert(cursor).inserted {
                throw CodexBridgeError.repeatedCursor(method: "model/list", cursor: cursor)
            }
            let result = try await request(
                method: "model/list",
                params: CodexRequestFactory.listModelsParams(cursor: cursor),
                connectionEpoch: connectionEpoch
            )
            guard let values = result["data"]?.arrayValue else {
                throw CodexBridgeError.malformedResponse("model/list omitted data")
            }
            models.append(contentsOf: try values.map(Self.parseModel))
            cursor = result["nextCursor"]?.stringValue
            guard cursor != nil else { return models }
        }
    }

    func startThread(cwd: String) async throws -> ThreadInfo {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/start",
            params: CodexRequestFactory.startThreadParams(cwd: cwd),
            connectionEpoch: connectionEpoch
        )
        let info = try Self.parseThread(result, fallbackCWD: cwd)
        try Self.validateEffectiveCWD(info, expectedCWD: cwd)
        await publish(.threadReady(info), connectionEpoch: connectionEpoch)
        return info
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/resume",
            params: CodexRequestFactory.resumeThreadParams(threadID: threadId, cwd: cwd),
            connectionEpoch: connectionEpoch
        )
        let info = try Self.parseThread(
            result,
            fallbackCWD: cwd,
            recoveringActiveTurnID: true
        )
        try Self.validateEffectiveCWD(info, expectedCWD: cwd)
        guard info.id == threadId else {
            throw CodexBridgeError.malformedResponse(
                "thread/resume returned an unexpected thread.id"
            )
        }
        await publish(.threadReady(info), connectionEpoch: connectionEpoch)
        return info
    }

    func unsubscribeThread(threadId: String) async throws {
        let connectionEpoch = try requireConnection()
        _ = try await request(
            method: "thread/unsubscribe",
            params: CodexRequestFactory.unsubscribeThreadParams(threadID: threadId),
            connectionEpoch: connectionEpoch
        )
    }

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "turn/start",
            params: CodexRequestFactory.startTurnParams(
                threadID: threadId,
                text: text,
                overrides: overrides
            ),
            connectionEpoch: connectionEpoch
        )
        guard let id = result["turn"]?["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/start omitted turn.id")
        }
        return TurnInfo(id: id)
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "turn/steer",
            params: CodexRequestFactory.steerTurnParams(
                threadID: threadId,
                expectedTurnID: expectedTurnId,
                text: text
            ),
            connectionEpoch: connectionEpoch
        )
        guard let turnID = result["turnId"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/steer omitted turnId")
        }
        guard turnID == expectedTurnId else {
            throw CodexBridgeError.malformedResponse(
                "turn/steer returned unexpected turnId '\(turnID)'"
            )
        }
    }

    func interrupt(threadId: String, turnId: String) async throws {
        let connectionEpoch = try requireConnection()
        _ = try await request(
            method: "turn/interrupt",
            params: CodexRequestFactory.interruptParams(
                threadID: threadId,
                turnID: turnId
            ),
            connectionEpoch: connectionEpoch
        )
    }

    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        let connectionEpoch = try requireConnection()
        guard realtimeAvailable else {
            throw RealtimeRequestError.unavailable
        }
        let request = try await admitRealtimeRequest(
            method: "thread/realtime/start",
            params: try CodexRequestFactory.startRealtimeParams(
                threadID: threadID,
                offerSDP: offerSDP,
                voice: voice
            ),
            connectionEpoch: connectionEpoch
        )
        return RealtimeRemoteSession(
            server: self,
            threadID: threadID,
            startRequest: request
        )
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        let connectionEpoch = try requireConnection()
        try await sendQueued(
            RPCWireEncoder.response(id: requestId, result: result),
            connectionEpoch: connectionEpoch
        )
    }

    func disconnect() async {
        if
            let origin = Self.applicationDeliveryOrigin,
            origin.serverID == applicationServerID,
            connectionPhase.epoch == origin.connectionEpoch,
            activeApplicationDeliveryInvocations.contains(origin.invocationID)
        {
            scheduleShutdown(
                message: "Disconnected",
                publish: false,
                connectionEpoch: origin.connectionEpoch
            )
            return
        }
        await shutDown(message: "Disconnected", publish: false)
    }

    private func request(
        method: String,
        params: JSONValue,
        connectionEpoch: UInt64,
        timeoutPolicy: RequestTimeoutPolicy = .disconnect
    ) async throws -> JSONValue {
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        try Task.checkCancellation()
        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let requestWriterGeneration = writerGeneration
        let result = AsyncOneShot<JSONValue>()
        let data = try RPCWireEncoder.request(id: id, method: method, params: params)
        installPendingRequest(
            id: id,
            method: method,
            result: result,
            timeoutPolicy: timeoutPolicy,
            connectionEpoch: connectionEpoch
        )
        enqueueWrite(
            QueuedWrite(
                writerGeneration: requestWriterGeneration,
                requestID: id,
                data: data,
                completion: nil
            )
        )

        let value = try await withTaskCancellationHandler {
            try await result.wait()
        } onCancel: {
            Task { [weak self] in
                await self?.cancelOrdinaryRequest(
                    id: id,
                    connectionEpoch: connectionEpoch,
                    writerGeneration: requestWriterGeneration
                )
            }
        }
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        return value
    }

    private func cancelOrdinaryRequest(
        id: RPCID,
        connectionEpoch: UInt64,
        writerGeneration: UInt64
    ) async {
        guard
            let request = pending[id],
            request.connectionEpoch == connectionEpoch
        else {
            return
        }
        if let index = queuedWrites.firstIndex(where: {
            $0.requestID == id && $0.writerGeneration == writerGeneration
        }) {
            queuedWrites.remove(at: index)
        }
        await finishRequest(
            id: id,
            connectionEpoch: connectionEpoch,
            with: .failure(CancellationError())
        )
    }

    private func installPendingRequest(
        id: RPCID,
        method: String,
        result: AsyncOneShot<JSONValue>,
        timeoutPolicy: RequestTimeoutPolicy,
        connectionEpoch: UInt64
    ) {
        let timeout = requestTimeout
        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.timeOutRequest(
                id: id,
                method: method,
                connectionEpoch: connectionEpoch
            )
        }
        pending[id] = PendingRequest(
            result: result,
            timeoutTask: timeoutTask,
            timeoutPolicy: timeoutPolicy,
            connectionEpoch: connectionEpoch
        )
    }

    private func admitRealtimeRequest(
        method: String,
        params: JSONValue,
        connectionEpoch: UInt64
    ) async throws -> AdmittedRequest {
        try requireRequestAdmission(connectionEpoch: connectionEpoch)

        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let result = AsyncOneShot<JSONValue>()
        let writeCompletion = AsyncOneShot<Void>()
        let data = try RPCWireEncoder.request(
            id: id,
            method: method,
            params: params
        )

        installPendingRequest(
            id: id,
            method: method,
            result: result,
            timeoutPolicy: .realtime,
            connectionEpoch: connectionEpoch
        )
        enqueueWrite(
            QueuedWrite(
                writerGeneration: writerGeneration,
                requestID: id,
                data: data,
                completion: writeCompletion
            )
        )

        try await writeCompletion.wait()
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        return AdmittedRequest(
            id: id,
            connectionEpoch: connectionEpoch,
            result: result
        )
    }

    fileprivate func waitUntilRealtimeStarted(
        _ request: AdmittedRequest
    ) async throws {
        let result = try await request.result.wait()
        try requireRequestAdmission(connectionEpoch: request.connectionEpoch)
        guard result == .object([:]) else {
            throw RealtimeRequestError.invalidStartResponse
        }
    }

    fileprivate func admitRealtimeStop(
        threadID: String,
        connectionEpoch: UInt64
    ) async throws {
        guard connectionPhase.epoch == connectionEpoch else {
            throw CodexBridgeError.transportClosed(
                "Realtime session connection was replaced."
            )
        }
        _ = try await admitRealtimeRequest(
            method: "thread/realtime/stop",
            params: CodexRequestFactory.stopRealtimeParams(threadID: threadID),
            connectionEpoch: connectionEpoch
        )
    }

    private func sendQueued(
        _ data: Data,
        connectionEpoch: UInt64
    ) async throws {
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        let completion = AsyncOneShot<Void>()
        enqueueWrite(
            QueuedWrite(
                writerGeneration: writerGeneration,
                requestID: nil,
                data: data,
                completion: completion
            )
        )
        try await completion.wait()
    }

    private func enqueueWrite(_ write: QueuedWrite) {
        queuedWrites.append(write)
        ensureWriteDrain()
    }

    private func realtimeWriteAdmissionIsPending(
        id: RPCID,
        connectionEpoch: UInt64
    ) -> Bool {
        guard connectionPhase.epoch == connectionEpoch else { return false }
        if
            let inFlightWrite,
            inFlightWrite.writerGeneration == writerGeneration,
            inFlightWrite.requestID == id
        {
            return true
        }
        return queuedWrites.contains {
            $0.writerGeneration == writerGeneration && $0.requestID == id
        }
    }

    private func ensureWriteDrain() {
        guard writeDrainTask == nil, !queuedWrites.isEmpty else { return }
        let generation = writerGeneration
        writeDrainTask = Task { [weak self] in
            await self?.drainWrites(generation: generation)
        }
    }

    private func drainWrites(generation: UInt64) async {
        while generation == writerGeneration {
            guard let write = queuedWrites.popFirst() else {
                guard generation == writerGeneration else { return }
                writeDrainTask = nil
                if !queuedWrites.isEmpty {
                    ensureWriteDrain()
                }
                return
            }

            guard write.writerGeneration == generation else { continue }
            inFlightWrite = write
            let sendResult: Result<Void, any Error>
            do {
                try await transport.send(write.data)
                sendResult = .success(())
            } catch {
                sendResult = .failure(error)
            }

            guard generation == writerGeneration else { return }
            inFlightWrite = nil
            switch sendResult {
            case .success:
                if let completion = write.completion {
                    await completion.succeed(())
                }
            case let .failure(error):
                if let requestID = write.requestID {
                    await finishRequest(id: requestID, with: .failure(error))
                }
                if let completion = write.completion {
                    await completion.fail(error)
                }
            }
        }
    }

    private func handle(
        _ event: RPCTransportEvent,
        connectionEpoch: UInt64
    ) async {
        guard isTransportCallbackEpochActive(connectionEpoch) else { return }
        switch event {
        case let .line(data):
            do {
                let message = try RPCMessageCodec.decode(data)
                guard isTransportCallbackEpochActive(connectionEpoch) else { return }
                try await handle(message, connectionEpoch: connectionEpoch)
            } catch {
                guard isTransportCallbackEpochActive(connectionEpoch) else { return }
                scheduleShutdown(
                    message: "Malformed app-server message from Codex \(detectedVersion): \(error.localizedDescription)",
                    publish: true,
                    connectionEpoch: connectionEpoch
                )
            }

        case let .failed(message):
            scheduleShutdown(
                message: message,
                publish: true,
                connectionEpoch: connectionEpoch
            )

        case let .terminated(exitCode, stderrTail):
            let suffix = stderrTail.isEmpty ? "" : "\n\(stderrTail)"
            await shutDown(
                message: "codex app-server exited with status \(exitCode).\(suffix)",
                publish: true,
                connectionEpoch: connectionEpoch
            )
        }
    }

    private func handle(
        _ message: RPCMessage,
        connectionEpoch: UInt64
    ) async throws {
        guard isTransportCallbackEpochActive(connectionEpoch) else { return }
        switch message {
        case let .response(id, result):
            await finishRequest(
                id: id,
                connectionEpoch: connectionEpoch,
                with: .success(result)
            )

        case let .failure(id, error):
            await finishRequest(
                id: id,
                connectionEpoch: connectionEpoch,
                with: .failure(error)
            )

        case let .notification(method, params):
            switch try CodexEventMapper.map(method: method, params: params) {
            case let .event(event):
                await publish(event, connectionEpoch: connectionEpoch)
            case .ignored:
                break
            case let .realtimeInvalid(threadID, message):
                await publish(
                    .realtimeProtocolError(threadID: threadID, message: message),
                    connectionEpoch: connectionEpoch
                )
            }

        case let .request(id, method, params):
            let request = PendingServerRequest(id: id, method: method, params: params)
            if request.kind == .unsupported {
                try requireCallbackAdmission(connectionEpoch: connectionEpoch)
                try await sendQueued(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32601,
                            message: "Method not supported by DesktopPet: \(method)",
                            data: nil
                        )
                    ),
                    connectionEpoch: connectionEpoch
                )
                guard isTransportCallbackEpochActive(connectionEpoch) else { return }
                await publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
                    ),
                    connectionEpoch: connectionEpoch
                )
            } else if let validationError = request.validationError {
                try requireCallbackAdmission(connectionEpoch: connectionEpoch)
                try await sendQueued(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32602,
                            message: "Invalid params for DesktopPet: \(validationError)",
                            data: nil
                        )
                    ),
                    connectionEpoch: connectionEpoch
                )
                guard isTransportCallbackEpochActive(connectionEpoch) else { return }
                await publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Invalid parameters for app-server request '\(method)' from Codex \(detectedVersion): \(validationError)."
                    ),
                    connectionEpoch: connectionEpoch
                )
            } else {
                await publish(
                    .pendingRequest(request),
                    connectionEpoch: connectionEpoch
                )
            }
        }
    }

    private func finishRequest(
        id: RPCID,
        connectionEpoch: UInt64? = nil,
        with completion: RequestCompletion
    ) async {
        guard
            let request = pending[id],
            connectionEpoch == nil || request.connectionEpoch == connectionEpoch
        else {
            return
        }
        pending.removeValue(forKey: id)
        request.timeoutTask.cancel()
        switch completion {
        case let .success(value):
            await request.result.succeed(value)
        case let .failure(error):
            await request.result.fail(error)
        }
    }

    private func timeOutRequest(
        id: RPCID,
        method: String,
        connectionEpoch: UInt64
    ) async {
        guard
            let request = pending[id],
            request.connectionEpoch == connectionEpoch
        else {
            return
        }
        let error = CodexBridgeError.requestTimedOut(method)
        let realtimeAdmissionTimedOut: Bool
        switch request.timeoutPolicy {
        case .disconnect:
            realtimeAdmissionTimedOut = false
        case .realtime:
            realtimeAdmissionTimedOut = realtimeWriteAdmissionIsPending(
                id: id,
                connectionEpoch: connectionEpoch
            )
        }
        await finishRequest(
            id: id,
            connectionEpoch: connectionEpoch,
            with: .failure(error)
        )
        switch request.timeoutPolicy {
        case .disconnect:
            await shutDown(
                message: error.localizedDescription,
                publish: true,
                connectionEpoch: connectionEpoch
            )
        case .realtime:
            if realtimeAdmissionTimedOut {
                await shutDown(
                    message: error.localizedDescription,
                    publish: true,
                    connectionEpoch: connectionEpoch
                )
            }
        }
    }

    private func shutDown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64? = nil
    ) async {
        guard
            let activeEpoch = self.connectionPhase.epoch,
            connectionEpoch == nil || connectionEpoch == activeEpoch
        else {
            return
        }
        let task = beginShutdown(
            message: message,
            publish: publish,
            connectionEpoch: activeEpoch
        )
        await task.value
    }

    private func scheduleShutdown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64? = nil
    ) {
        guard
            let activeEpoch = self.connectionPhase.epoch,
            connectionEpoch == nil || connectionEpoch == activeEpoch
        else {
            return
        }
        _ = beginShutdown(
            message: message,
            publish: publish,
            connectionEpoch: activeEpoch
        )
    }

    private func beginShutdown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64
    ) -> Task<Void, Never> {
        if let shutdownTask { return shutdownTask }
        guard self.connectionPhase.epoch == connectionEpoch else {
            return Task {}
        }
        self.connectionPhase = .shuttingDown(connectionEpoch)
        if
            var drain = eventDeliveryDrain,
            drain.connectionEpoch == connectionEpoch
        {
            drain.isAdmitting = false
            eventDeliveryDrain = drain
        }
        realtimeAvailable = false
        let oldGeneration = writerGeneration
        writerGeneration &+= 1
        let oldWriter = writeDrainTask
        oldWriter?.cancel()
        writeDrainTask = nil

        let queuedReceipts = queuedWrites.filter {
            $0.writerGeneration == oldGeneration
        }
        queuedWrites.removeAll {
            $0.writerGeneration == oldGeneration
        }
        let inFlightReceipt = inFlightWrite
        inFlightWrite = nil
        let requests = Array(
            pending.values.filter {
                $0.connectionEpoch == connectionEpoch
            }
        )
        pending = pending.filter {
            $0.value.connectionEpoch != connectionEpoch
        }
        let shutdownState = WriterShutdownState(
            connectionEpoch: connectionEpoch,
            worker: oldWriter,
            queuedReceipts: queuedReceipts,
            inFlightReceipt: inFlightReceipt,
            requests: requests
        )
        let task = Task { [weak self] in
            guard let self else { return }
            await self.completeShutdown(
                message: message,
                publish: publish,
                state: shutdownState
            )
        }
        shutdownTask = task
        return task
    }

    private func completeShutdown(
        message: String,
        publish: Bool,
        state: WriterShutdownState
    ) async {
        let error = CodexBridgeError.transportClosed(message)
        for request in state.requests {
            request.timeoutTask.cancel()
            await request.result.fail(error)
        }
        for write in state.queuedReceipts {
            await write.completion?.fail(error)
        }
        await state.inFlightReceipt?.completion?.fail(error)
        await transport.stop()
        await state.worker?.value
        await waitForEventDeliveryDrain(connectionEpoch: state.connectionEpoch)
        if
            publish,
            eventHandlerEpoch == state.connectionEpoch,
            let eventHandler
        {
            await deliverToApplicationHandler(
                .disconnected(message),
                connectionEpoch: state.connectionEpoch,
                eventHandler: eventHandler
            )
        }
        if eventHandlerEpoch == state.connectionEpoch {
            eventHandler = nil
            eventHandlerEpoch = nil
        }
        if eventDeliveryDrain?.connectionEpoch == state.connectionEpoch {
            eventDeliveryDrain = nil
        }
        if connectionPhase == .shuttingDown(state.connectionEpoch) {
            connectionPhase = .idle
        }
        shutdownTask = nil
    }

    private func publish(
        _ event: CodexEvent,
        connectionEpoch: UInt64
    ) async {
        guard
            eventHandlerEpoch == connectionEpoch,
            isCallbackEpochActive(connectionEpoch),
            let eventHandler,
            var drain = eventDeliveryDrain,
            drain.connectionEpoch == connectionEpoch,
            drain.isAdmitting
        else { return }

        drain.activeCount += 1
        eventDeliveryDrain = drain
        await deliverToApplicationHandler(
            event,
            connectionEpoch: connectionEpoch,
            eventHandler: eventHandler
        )
        await finishEventDelivery(connectionEpoch: connectionEpoch)
    }

    private func deliverToApplicationHandler(
        _ event: CodexEvent,
        connectionEpoch: UInt64,
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async {
        let invocationID = UUID()
        activeApplicationDeliveryInvocations.insert(invocationID)
        let origin = ApplicationDeliveryOrigin(
            serverID: applicationServerID,
            connectionEpoch: connectionEpoch,
            invocationID: invocationID
        )
        await Self.$applicationDeliveryOrigin.withValue(origin) {
            await eventHandler(event)
        }
        activeApplicationDeliveryInvocations.remove(invocationID)
    }

    private func finishEventDelivery(connectionEpoch: UInt64) async {
        guard
            var drain = eventDeliveryDrain,
            drain.connectionEpoch == connectionEpoch,
            drain.activeCount > 0
        else { return }
        drain.activeCount -= 1
        let didFinishClosedDrain = !drain.isAdmitting && drain.activeCount == 0
        eventDeliveryDrain = drain
        if didFinishClosedDrain {
            await drain.completion.complete()
        }
    }

    private func waitForEventDeliveryDrain(connectionEpoch: UInt64) async {
        guard
            let drain = eventDeliveryDrain,
            drain.connectionEpoch == connectionEpoch,
            drain.activeCount > 0
        else { return }
        await drain.completion.wait()
    }

    private func requireConnection() throws -> UInt64 {
        guard case let .connected(connectionEpoch) = connectionPhase else {
            throw CodexBridgeError.notConnected
        }
        return connectionEpoch
    }

    private func requireRequestAdmission(connectionEpoch: UInt64) throws {
        switch connectionPhase {
        case let .starting(activeEpoch) where activeEpoch == connectionEpoch:
            break
        case let .connected(activeEpoch) where activeEpoch == connectionEpoch:
            break
        case .idle, .starting, .connected, .shuttingDown:
            throw CodexBridgeError.notConnected
        }
    }

    private func requireCallbackAdmission(connectionEpoch: UInt64) throws {
        guard isTransportCallbackEpochActive(connectionEpoch) else {
            throw CodexBridgeError.notConnected
        }
    }

    private func isCallbackEpochActive(_ connectionEpoch: UInt64) -> Bool {
        connectionPhase.epoch == connectionEpoch
    }

    private func isTransportCallbackEpochActive(_ connectionEpoch: UInt64) -> Bool {
        switch connectionPhase {
        case let .starting(activeEpoch), let .connected(activeEpoch):
            activeEpoch == connectionEpoch
        case .idle, .shuttingDown:
            false
        }
    }

    private static func parseThread(
        _ value: JSONValue,
        fallbackCWD: String,
        recoveringActiveTurnID: Bool = false
    ) throws -> ThreadInfo {
        guard let thread = value["thread"], let id = thread["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("thread response omitted thread.id")
        }
        let recency = thread["recencyAt"]?.int64Value
            ?? thread["updatedAt"]?.int64Value
            ?? 0
        let runtimeStatus = try parseThreadStatus(thread["status"])
        let effectiveCWD: String
        if let responseCWD = value["cwd"] {
            guard let responseCWD = responseCWD.stringValue else {
                throw CodexBridgeError.malformedResponse(
                    "thread response cwd was not a string"
                )
            }
            effectiveCWD = responseCWD
        } else {
            effectiveCWD = fallbackCWD
        }
        return ThreadInfo(
            id: id,
            name: thread["name"]?.stringValue,
            preview: thread["preview"]?.stringValue ?? "",
            cwd: effectiveCWD,
            recencyDate: Date(timeIntervalSince1970: TimeInterval(recency)),
            runtimeStatus: runtimeStatus,
            activeTurnID: recoveringActiveTurnID
                ? activeTurnID(in: thread, runtimeStatus: runtimeStatus)
                : nil,
            model: value["model"]?.stringValue,
            sandbox: value["sandbox"]?.displayString,
            approvalPolicy: value["approvalPolicy"]?.displayString,
            approvalsReviewer: value["approvalsReviewer"]?.displayString
        )
    }

    private static func validateEffectiveCWD(
        _ info: ThreadInfo,
        expectedCWD: String
    ) throws {
        guard info.cwd == expectedCWD else {
            throw CodexBridgeError.malformedResponse(
                "thread response returned an unexpected cwd"
            )
        }
    }

    private static func activeTurnID(
        in thread: JSONValue,
        runtimeStatus: ThreadRuntimeStatus
    ) -> String? {
        guard runtimeStatus == .active,
              let tail = thread["turns"]?.arrayValue?.last?.objectValue,
              tail["status"]?.stringValue == "inProgress",
              let id = tail["id"]?.stringValue,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return id
    }

    private static func parseThreadSummary(_ value: JSONValue) throws -> ThreadSummary {
        guard
            let id = value["id"]?.stringValue,
            let preview = value["preview"]?.stringValue,
            let cwd = value["cwd"]?.stringValue,
            let recency = value["recencyAt"]?.int64Value ?? value["updatedAt"]?.int64Value
        else {
            throw CodexBridgeError.malformedResponse(
                "thread/list item omitted id, preview, cwd, or recency timestamp"
            )
        }
        return ThreadSummary(
            id: id,
            name: value["name"]?.stringValue,
            preview: preview,
            cwd: cwd,
            recencyDate: Date(timeIntervalSince1970: TimeInterval(recency))
        )
    }

    private static func parseModel(_ value: JSONValue) throws -> ModelOption {
        guard
            let id = value["id"]?.stringValue,
            let model = value["model"]?.stringValue,
            let displayName = value["displayName"]?.stringValue,
            let description = value["description"]?.stringValue,
            let isDefault = value["isDefault"]?.boolValue
        else {
            throw CodexBridgeError.malformedResponse(
                "model/list item omitted id, model, displayName, description, or isDefault"
            )
        }
        return ModelOption(
            id: id,
            model: model,
            displayName: displayName,
            description: description,
            isDefault: isDefault
        )
    }

    private static func parseThreadStatus(_ value: JSONValue?) throws -> ThreadRuntimeStatus {
        guard let value else { return .notLoaded }
        guard value.objectValue != nil, let rawValue = value["type"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("thread status omitted type")
        }
        return ThreadRuntimeStatus(rawValue)
    }

    private static func liveVoiceAvailability(
        startInfo: RPCTransportStartInfo,
        initializedVersion: String
    ) -> LiveVoiceAvailability {
        switch startInfo.preflight {
        case .verified where startInfo.launchMode == .realtimeV3:
            guard CodexVersionPolicy.isExactVerifiedRelease(initializedVersion) else {
                return .unavailable(
                    .launchVersionDisagreement(
                        expected: CodexVersionPolicy.verifiedVersion,
                        preflight: CodexVersionPolicy.verifiedVersion,
                        initialized: initializedVersion
                    )
                )
            }
            return .available
        case let .unsupported(version):
            if version != nil {
                return .unavailable(
                    .unsupportedCodexVersion(
                        expected: CodexVersionPolicy.verifiedVersion,
                        detected: initializedVersion
                    )
                )
            }
            return .unavailable(
                .versionCheckUnavailable(expected: CodexVersionPolicy.verifiedVersion)
            )
        case .unavailable, .verified:
            return .unavailable(
                .versionCheckUnavailable(expected: CodexVersionPolicy.verifiedVersion)
            )
        }
    }

    private static func compatibilityWarning(
        startInfo: RPCTransportStartInfo,
        initializedVersion: String
    ) -> String? {
        let expected = CodexVersionPolicy.verifiedVersion
        let launchAndInitializeAgree: Bool
        switch startInfo.preflight {
        case .verified:
            launchAndInitializeAgree = initializedVersion == expected
        case let .unsupported(version):
            launchAndInitializeAgree = version == initializedVersion
        case .unavailable:
            launchAndInitializeAgree = false
        }
        guard initializedVersion != expected || !launchAndInitializeAgree else { return nil }
        return "Verified with Codex \(expected); detected \(initializedVersion)."
    }
}

private actor RealtimeRemoteSession: LiveVoiceRemoteSession {
    private let server: CodexAppServer
    private let threadID: String
    private let startRequest: CodexAppServer.AdmittedRequest
    private var stopAttempted = false

    init(
        server: CodexAppServer,
        threadID: String,
        startRequest: CodexAppServer.AdmittedRequest
    ) {
        self.server = server
        self.threadID = threadID
        self.startRequest = startRequest
    }

    func waitUntilStarted() async throws {
        try await server.waitUntilRealtimeStarted(startRequest)
    }

    func admitStop() async throws {
        guard !stopAttempted else { return }
        stopAttempted = true
        try await server.admitRealtimeStop(
            threadID: threadID,
            connectionEpoch: startRequest.connectionEpoch
        )
    }
}

private enum ConnectionPhase: Equatable, Sendable {
    case idle
    case starting(UInt64)
    case connected(UInt64)
    case shuttingDown(UInt64)

    var epoch: UInt64? {
        switch self {
        case .idle:
            nil
        case let .starting(epoch), let .connected(epoch), let .shuttingDown(epoch):
            epoch
        }
    }
}

private enum RequestTimeoutPolicy: Sendable {
    case disconnect
    case realtime
}

private struct PendingRequest: Sendable {
    let result: AsyncOneShot<JSONValue>
    let timeoutTask: Task<Void, Never>
    let timeoutPolicy: RequestTimeoutPolicy
    let connectionEpoch: UInt64
}

private actor AsyncOneShot<Value: Sendable> {
    private enum State {
        case pending
        case waiting(CheckedContinuation<Value, any Error>)
        case resolved(Result<Value, any Error>)
    }

    private var state: State = .pending

    func wait() async throws -> Value {
        switch state {
        case .pending:
            return try await withCheckedThrowingContinuation {
                state = .waiting($0)
            }
        case let .resolved(result):
            return try result.get()
        case .waiting:
            preconditionFailure("AsyncOneShot supports one waiter")
        }
    }

    func succeed(_ value: Value) {
        resolve(.success(value))
    }

    func fail(_ error: any Error) {
        resolve(.failure(error))
    }

    private func resolve(_ result: Result<Value, any Error>) {
        switch state {
        case .pending:
            state = .resolved(result)
        case let .waiting(continuation):
            state = .resolved(result)
            continuation.resume(with: result)
        case .resolved:
            break
        }
    }
}

private struct QueuedWrite: Sendable {
    let writerGeneration: UInt64
    let requestID: RPCID?
    let data: Data
    let completion: AsyncOneShot<Void>?
}

private struct WriterShutdownState: Sendable {
    let connectionEpoch: UInt64
    let worker: Task<Void, Never>?
    let queuedReceipts: [QueuedWrite]
    let inFlightReceipt: QueuedWrite?
    let requests: [PendingRequest]
}

private struct EventDeliveryDrain: Sendable {
    let connectionEpoch: UInt64
    var isAdmitting: Bool
    var activeCount: Int
    let completion: EventDeliveryCompletion
}

private struct ApplicationDeliveryOrigin: Sendable {
    let serverID: UUID
    let connectionEpoch: UInt64
    let invocationID: UUID
}

private actor EventDeliveryCompletion {
    private var isComplete = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isComplete else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func complete() {
        guard !isComplete else { return }
        isComplete = true
        let waiters = waiters
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private enum RequestCompletion {
    case success(JSONValue)
    case failure(any Error)
}

extension JSONValue {
    var displayString: String {
        switch self {
        case .null: "null"
        case let .bool(value): value ? "true" : "false"
        case let .number(value):
            Int64(exactly: value).map(String.init) ?? String(value)
        case let .string(value): value
        case .array, .object:
            (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "unknown"
        }
    }

    var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(data: encoder.encode(self), encoding: .utf8)) ?? displayString
    }
}
