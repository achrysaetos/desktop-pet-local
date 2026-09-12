import Foundation
@testable import DesktopPet

actor ScriptedRPCTransport: RPCTransport {
    nonisolated let outgoing: AsyncStream<RPCMessage>

    private let inboundCompletionGate: ScriptedInboundCompletionGate
    private let outgoingMailbox: ScriptedOutgoingMailbox
    private let startInfo: RPCTransportStartInfo
    private var eventHandler: (@Sendable (RPCTransportEvent) async -> Void)?
    private var startGeneration: UInt64 = 0
    private var startWaiter: (
        id: UUID,
        afterGeneration: UInt64,
        continuation: CheckedContinuation<Void, any Error>
    )?

    init(startInfo: RPCTransportStartInfo) {
        self.startInfo = startInfo
        let mailbox = ScriptedOutgoingMailbox()
        inboundCompletionGate = ScriptedInboundCompletionGate()
        outgoingMailbox = mailbox
        outgoing = AsyncStream(unfolding: {
            switch await mailbox.next() {
            case let .message(message):
                return message
            case .finished, .timedOut:
                return nil
            }
        })
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        await outgoingMailbox.restart()
        self.eventHandler = eventHandler
        startGeneration &+= 1
        if
            let startWaiter,
            startGeneration > startWaiter.afterGeneration
        {
            self.startWaiter = nil
            startWaiter.continuation.resume()
        }
        return startInfo
    }

    func send(_ data: Data) async throws {
        try await outgoingMailbox.waitForDemand()
        let message = try RPCMessageCodec.decode(data)
        try await outgoingMailbox.deliverDemanded(message)
    }

    func stop() async {
        eventHandler = nil
        await outgoingMailbox.finish()
        await inboundCompletionGate.release()
    }

    func nextOutgoing(
        timeout: TimeInterval = 1
    ) async throws -> RPCMessage {
        switch await outgoingMailbox.next(
            deadline: .now() + timeout
        ) {
        case let .message(message):
            return message
        case .finished:
            throw ScriptedRPCTransportError.outgoingStreamTerminated
        case .timedOut:
            throw ScriptedRPCTransportError.outgoingDeliveryTimedOut
        }
    }

    func receive(_ message: RPCMessage) async throws {
        let data: Data
        switch message {
        case let .response(id, result):
            data = try RPCWireEncoder.response(id: id, result: result)
        case let .failure(id, error):
            data = try RPCWireEncoder.failure(id: id, error: error)
        case let .request(id, method, params):
            data = try RPCWireEncoder.request(id: id, method: method, params: params)
        case let .notification(method, params):
            data = try RPCWireEncoder.notification(method: method, params: params)
        }
        await eventHandler?(.line(data))
        await inboundCompletionGate.waitIfHeld()
    }

    func holdInboundCompletion() async {
        await inboundCompletionGate.hold()
    }

    func releaseInboundCompletion() async {
        await inboundCompletionGate.release()
    }

    func isInboundCompletionBlocked() async -> Bool {
        await inboundCompletionGate.isBlocking
    }

    func hasPendingOutgoingConsumer() async -> Bool {
        await outgoingMailbox.hasPendingConsumer
    }

    func hasPendingOutgoingProducer() async -> Bool {
        await outgoingMailbox.hasPendingProducer
    }

    func currentStartGeneration() -> UInt64 {
        startGeneration
    }

    func waitForStart(
        after generation: UInt64,
        timeout: TimeInterval = 1
    ) async throws {
        guard startGeneration <= generation else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (
                    continuation:
                        CheckedContinuation<Void, any Error>
                ) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard startGeneration <= generation else {
                    continuation.resume()
                    return
                }
                guard startWaiter == nil else {
                    continuation.resume(
                        throwing:
                            ScriptedRPCTransportError.concurrentStartWait
                    )
                    return
                }
                startWaiter = (id, generation, continuation)
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + timeout
                ) {
                    Task {
                        await self.expireStartWaiter(id: id)
                    }
                }
            }
        } onCancel: {
            Task {
                await self.cancelStartWaiter(id: id)
            }
        }
    }

    func terminate(exitCode: Int32, stderr: String) async {
        await eventHandler?(
            .terminated(exitCode: exitCode, stderrTail: stderr)
        )
    }

    private func cancelStartWaiter(id: UUID) {
        guard startWaiter?.id == id else { return }
        startWaiter?.continuation.resume(throwing: CancellationError())
        startWaiter = nil
    }

    private func expireStartWaiter(id: UUID) {
        guard startWaiter?.id == id else { return }
        startWaiter?.continuation.resume(
            throwing: ScriptedRPCTransportError.startTimedOut
        )
        startWaiter = nil
    }
}

private actor ScriptedInboundCompletionGate {
    private var isHeld = false
    private var waiter: CheckedContinuation<Void, Never>?

    func hold() {
        isHeld = true
    }

    func waitIfHeld() async {
        guard isHeld else { return }
        isHeld = false
        await withCheckedContinuation { continuation in
            guard waiter == nil else {
                continuation.resume()
                return
            }
            waiter = continuation
        }
    }

    var isBlocking: Bool {
        waiter != nil
    }

    func release() {
        isHeld = false
        waiter?.resume()
        waiter = nil
    }
}

private actor ScriptedOutgoingMailbox {
    enum NextResult {
        case message(RPCMessage)
        case finished
        case timedOut
    }

    private typealias Consumer = (
        id: UUID,
        continuation: CheckedContinuation<NextResult, Never>
    )
    private typealias Producer = (
        id: UUID,
        continuation: CheckedContinuation<Void, any Error>
    )

    private var producer: Producer?
    private var consumer: Consumer?
    private var isFinished = false

    var hasPendingConsumer: Bool {
        consumer != nil
    }

    var hasPendingProducer: Bool {
        producer != nil
    }

    func waitForDemand() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (
                    continuation:
                        CheckedContinuation<Void, any Error>
                ) in
                guard !isFinished else {
                    continuation.resume(
                        throwing: ScriptedRPCTransportError.outgoingStreamTerminated
                    )
                    return
                }
                if consumer != nil {
                    continuation.resume()
                    return
                }
                guard producer == nil else {
                    continuation.resume(
                        throwing: ScriptedRPCTransportError.concurrentOutgoingSend
                    )
                    return
                }
                producer = (id, continuation)
            }
        } onCancel: {
            Task {
                await self.cancelProducer(id: id)
            }
        }
    }

    func deliverDemanded(_ message: RPCMessage) throws {
        guard !isFinished, let consumer else {
            throw ScriptedRPCTransportError.outgoingStreamTerminated
        }
        self.consumer = nil
        consumer.continuation.resume(returning: .message(message))
    }

    func next(
        deadline: DispatchTime? = nil
    ) async -> NextResult {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                (continuation: CheckedContinuation<NextResult, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .finished)
                    return
                }
                if isFinished {
                    continuation.resume(returning: .finished)
                    return
                }
                guard consumer == nil else {
                    continuation.resume(returning: .finished)
                    return
                }
                consumer = (id, continuation)
                if let producer {
                    self.producer = nil
                    producer.continuation.resume()
                }
                if let deadline {
                    DispatchQueue.global().asyncAfter(deadline: deadline) {
                        Task {
                            await self.expireConsumer(id: id)
                        }
                    }
                }
            }
        } onCancel: {
            Task {
                await self.cancelConsumer(id: id)
            }
        }
    }

    func finish() {
        guard !isFinished else { return }
        isFinished = true
        consumer?.continuation.resume(returning: .finished)
        consumer = nil
        producer?.continuation.resume(
            throwing: ScriptedRPCTransportError.outgoingStreamTerminated
        )
        producer = nil
    }

    func restart() {
        guard isFinished else { return }
        isFinished = false
    }

    private func cancelConsumer(id: UUID) {
        guard consumer?.id == id else { return }
        consumer?.continuation.resume(returning: .finished)
        consumer = nil
    }

    private func cancelProducer(id: UUID) {
        guard producer?.id == id else { return }
        producer?.continuation.resume(throwing: CancellationError())
        producer = nil
    }

    private func expireConsumer(id: UUID) {
        guard consumer?.id == id else { return }
        consumer?.continuation.resume(returning: .timedOut)
        consumer = nil
    }
}

private enum ScriptedRPCTransportError: Error {
    case concurrentOutgoingSend
    case concurrentStartWait
    case outgoingDeliveryTimedOut
    case outgoingStreamTerminated
    case startTimedOut
}
