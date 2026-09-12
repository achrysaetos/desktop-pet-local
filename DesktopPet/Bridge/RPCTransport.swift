import Foundation

enum RPCTransportEvent: Equatable, Sendable {
    case line(Data)
    case failed(String)
    case terminated(exitCode: Int32, stderrTail: String)
}

protocol RPCTransport: Sendable {
    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo
    func send(_ data: Data) async throws
    func stop() async
}
