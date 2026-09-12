import Darwin
import Dispatch
import Foundation

typealias CodexVersionProbing = @Sendable (
    URL,
    [String: String]
) async throws -> CodexVersionPreflight

enum ProcessTransportError: Error, LocalizedError, Sendable {
    case alreadyRunning
    case notRunning
    case missingExecutable(String)
    case invalidWorkingDirectory(String)
    case loginShellFailed(Int32)
    case malformedLoginShellEnvironment

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "codex app-server is already running."
        case .notRunning:
            "codex app-server is not running."
        case let .missingExecutable(path):
            "Codex was not found at \(path)."
        case let .invalidWorkingDirectory(path):
            "The Codex working directory is unavailable: \(path)."
        case let .loginShellFailed(status):
            "The login shell exited with status \(status)."
        case .malformedLoginShellEnvironment:
            "The login shell environment was malformed."
        }
    }
}

enum LoginShellEnvironment {
    static func resolve(
        shellURL: URL = URL(fileURLWithPath: "/bin/zsh"),
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> [String: String] {
        let token = UUID().uuidString
        let startSentinel = Data("\0__CODEX_ENV_START_\(token)__\0".utf8)
        let endSentinel = Data("\0__CODEX_ENV_END_\(token)__\0".utf8)
        let command = "/usr/bin/printf '\\0__CODEX_ENV_START_\(token)__\\0' && "
            + "/usr/bin/env -0 && "
            + "/usr/bin/printf '\\0__CODEX_ENV_END_\(token)__\\0'"
        let output = try await Subprocess.run(
            executableURL: shellURL,
            arguments: [
                "-lic",
                command,
            ],
            environment: inherited,
            timeout: .seconds(10)
        )
        guard output.status == 0 else {
            throw ProcessTransportError.loginShellFailed(output.status)
        }

        return try parse(
            output.stdout,
            startSentinel: startSentinel,
            endSentinel: endSentinel
        )
    }

    static func parse(
        _ data: Data,
        startSentinel: Data,
        endSentinel: Data
    ) throws -> [String: String] {
        guard
            !startSentinel.isEmpty,
            !endSentinel.isEmpty,
            let startRange = data.range(of: startSentinel),
            let endRange = data.range(
                of: endSentinel,
                in: startRange.upperBound..<data.endIndex
            )
        else {
            throw ProcessTransportError.malformedLoginShellEnvironment
        }

        let payload = data[startRange.upperBound..<endRange.lowerBound]
        guard !payload.isEmpty, payload.last == 0 else {
            throw ProcessTransportError.malformedLoginShellEnvironment
        }

        var result: [String: String] = [:]

        for field in payload.dropLast().split(separator: 0, omittingEmptySubsequences: false) {
            guard
                !field.isEmpty,
                let separator = field.firstIndex(of: 0x3D),
                separator != field.startIndex,
                let key = String(data: field[..<separator], encoding: .utf8),
                let value = String(data: field[field.index(after: separator)...], encoding: .utf8),
                result[key] == nil
            else {
                throw ProcessTransportError.malformedLoginShellEnvironment
            }
            result[key] = value
        }

        guard !result.isEmpty else {
            throw ProcessTransportError.malformedLoginShellEnvironment
        }
        return result
    }
}

struct BoundedDataTail: Sendable {
    let limit: Int
    private(set) var data = Data()

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    mutating func append(_ newData: Data) {
        guard limit > 0 else {
            data.removeAll(keepingCapacity: false)
            return
        }
        data.append(newData)
        if data.count > limit {
            data.removeFirst(data.count - limit)
        }
    }

    var string: String {
        String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private actor ProcessInputWriter {
    private let channel: DispatchIO
    private let queue = DispatchQueue(label: "DesktopPet.ProcessInputWriter")
    private var isClosed = false

    init(duplicating handle: FileHandle) throws {
        let descriptor = Darwin.fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        do {
            try handle.close()
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }

        channel = DispatchIO(
            type: .stream,
            fileDescriptor: descriptor,
            queue: queue
        ) { _ in
            _ = Darwin.close(descriptor)
        }
    }

    func write(_ data: Data) async throws {
        guard !isClosed else { throw POSIXError(.ECANCELED) }
        guard !data.isEmpty else { return }
        let bytes = data.withUnsafeBytes { DispatchData(bytes: $0) }

        try await withCheckedThrowingContinuation { continuation in
            channel.write(offset: 0, data: bytes, queue: queue) { done, _, error in
                guard done else { return }
                if error == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
                    )
                }
            }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        channel.close(flags: .stop)
    }
}

private actor TransportEventDelivery {
    private let handler: @Sendable (RPCTransportEvent) async -> Void
    private var isCancelled = false
    private var stdoutFinished = false
    private var pendingTermination: RPCTransportEvent?

    init(handler: @escaping @Sendable (RPCTransportEvent) async -> Void) {
        self.handler = handler
    }

    func deliver(_ event: RPCTransportEvent) async {
        guard !isCancelled else { return }
        await handler(event)
    }

    func stdoutDidFinish() async {
        guard !isCancelled else { return }
        stdoutFinished = true
        guard let event = pendingTermination else { return }
        pendingTermination = nil
        await handler(event)
    }

    func processDidTerminate(_ event: RPCTransportEvent) async {
        guard !isCancelled else { return }
        guard stdoutFinished else {
            pendingTermination = event
            return
        }
        await handler(event)
    }

    func cancel() {
        isCancelled = true
        pendingTermination = nil
    }
}

actor ProcessRPCTransport: RPCTransport {
    private enum Lifecycle: Equatable {
        case idle
        case starting(Int)
        case running(Int)
    }

    private let executableURL: URL
    private let workingDirectoryURL: URL
    private let environmentProvider: @Sendable () async throws -> [String: String]
    private let versionProbe: CodexVersionProbing
    private let postRunInitialization: @Sendable () throws -> Void

    private var eventDelivery: TransportEventDelivery?
    private var process: Process?
    private var ownedProcessGroupID: pid_t?
    private var stdinWriter: ProcessInputWriter?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutReader: Subprocess.Reader?
    private var stderrReader: Subprocess.Reader?
    private var stdoutFramer = JSONLineFramer()
    private var stdoutFramingFailed = false
    private var stderrTail: BoundedDataTail
    private var generation = 0
    private var lifecycle: Lifecycle = .idle

    init(
        executableURL: URL,
        workingDirectoryURL: URL,
        maxStderrBytes: Int = 64 * 1024,
        environmentProvider: @escaping @Sendable () async throws -> [String: String] = {
            try await LoginShellEnvironment.resolve()
        },
        versionProbe: @escaping CodexVersionProbing = { executableURL, environment in
            try await CodexVersionProbe.run(
                executableURL: executableURL,
                environment: environment
            )
        },
        postRunInitialization: @escaping @Sendable () throws -> Void = {}
    ) {
        self.executableURL = executableURL
        self.workingDirectoryURL = workingDirectoryURL
        self.environmentProvider = environmentProvider
        self.versionProbe = versionProbe
        self.postRunInitialization = postRunInitialization
        stderrTail = BoundedDataTail(limit: maxStderrBytes)
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        guard lifecycle == .idle else { throw ProcessTransportError.alreadyRunning }
        generation += 1
        let activeGeneration = generation
        lifecycle = .starting(activeGeneration)
        let launchExecutableURL = executableURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        var started = false
        defer {
            if !started, activeGeneration == generation {
                resetProcessState()
                lifecycle = .idle
            }
        }

        guard FileManager.default.isExecutableFile(atPath: launchExecutableURL.path) else {
            throw ProcessTransportError.missingExecutable(launchExecutableURL.path)
        }
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: workingDirectoryURL.path,
                isDirectory: &isDirectory
            ),
            isDirectory.boolValue
        else {
            throw ProcessTransportError.invalidWorkingDirectory(workingDirectoryURL.path)
        }

        stdoutFramer = JSONLineFramer()
        stdoutFramingFailed = false
        stderrTail = BoundedDataTail(limit: stderrTail.limit)

        let environment = try await environmentProvider()
        try Task.checkCancellation()
        guard activeGeneration == generation else { throw CancellationError() }
        let preflight = try await versionProbe(launchExecutableURL, environment)
        try Task.checkCancellation()
        guard activeGeneration == generation else { throw CancellationError() }
        let selection = CodexLaunchPolicy.select(
            preflight: preflight,
            environment: environment
        )

        let child = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        child.executableURL = launchExecutableURL
        child.arguments = selection.arguments
        child.currentDirectoryURL = workingDirectoryURL
        let delivery = TransportEventDelivery(handler: eventHandler)
        eventDelivery = delivery
        child.environment = selection.environment
        child.standardInput = stdinPipe
        child.standardOutput = stdoutPipe
        child.standardError = stderrPipe

        child.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            Task { await self?.processTerminated(status: status, generation: activeGeneration) }
        }

        process = child
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        var childProcessGroupID: pid_t?

        do {
            try child.run()
            childProcessGroupID = Subprocess.ownedProcessGroupID(for: child)
            ownedProcessGroupID = childProcessGroupID
            try postRunInitialization()
            stdinWriter = try ProcessInputWriter(
                duplicating: stdinPipe.fileHandleForWriting
            )
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            await Subprocess.terminate(
                child,
                ownedProcessGroupID: childProcessGroupID
            )
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            if activeGeneration == generation, process === child {
                resetProcessState()
                lifecycle = .idle
            }
            await delivery.cancel()
            throw error
        }

        lifecycle = .running(activeGeneration)

        stdoutReader = Subprocess.startReader(
            handle: stdoutPipe.fileHandleForReading,
            onData: { [weak self] data in
                await self?.consumeStdout(data, generation: activeGeneration)
            },
            onFinish: { [weak self] in
                await self?.finishStdout(
                    generation: activeGeneration,
                    delivery: delivery
                )
            }
        )
        stderrReader = Subprocess.startReader(
            handle: stderrPipe.fileHandleForReading
        ) { [weak self] data in
            await self?.consumeStderr(data, generation: activeGeneration)
        }
        started = true
        return selection.startInfo
    }

    func send(_ data: Data) async throws {
        guard let stdinWriter, process?.isRunning == true else {
            throw ProcessTransportError.notRunning
        }
        try await stdinWriter.write(data)
    }

    func stop() async {
        generation += 1
        let child = process
        let processGroupID = ownedProcessGroupID
        let writer = stdinWriter
        let delivery = eventDelivery
        let readers = [stdoutReader, stderrReader].compactMap { $0 }
        let outputHandles = [stdoutHandle, stderrHandle].compactMap { $0 }
        resetProcessState()
        lifecycle = .idle

        await delivery?.cancel()
        await writer?.close()
        if let child {
            await Subprocess.terminate(
                child,
                ownedProcessGroupID: processGroupID,
                gracePeriod: .seconds(1)
            )
        }
        await Subprocess.finishReaders(readers)
        for handle in outputHandles { try? handle.close() }
    }

    private func consumeStdout(_ data: Data, generation: Int) async {
        guard generation == self.generation, !stdoutFramingFailed else { return }
        let frames: [Data]
        do {
            frames = try stdoutFramer.append(data)
        } catch {
            stdoutFramingFailed = true
            await eventDelivery?.deliver(.failed(Self.framingFailureMessage(error)))
            return
        }
        for frame in frames {
            guard
                generation == self.generation,
                let delivery = eventDelivery
            else { return }
            await delivery.deliver(.line(frame))
        }
    }

    private func finishStdout(
        generation: Int,
        delivery: TransportEventDelivery
    ) async {
        guard generation == self.generation else { return }
        if !stdoutFramingFailed {
            do {
                try stdoutFramer.finish()
            } catch {
                stdoutFramingFailed = true
                await delivery.deliver(.failed(Self.framingFailureMessage(error)))
            }
        }
        await delivery.stdoutDidFinish()
    }

    private func consumeStderr(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        stderrTail.append(data)
    }

    private func processTerminated(status: Int32, generation: Int) async {
        guard generation == self.generation, lifecycle == .running(generation) else { return }
        let child = process
        let processGroupID = ownedProcessGroupID
        let writer = stdinWriter
        let delivery = eventDelivery
        let readers = [stdoutReader, stderrReader].compactMap { $0 }
        let outputHandles = [stdoutHandle, stderrHandle].compactMap { $0 }
        await writer?.close()
        if let child {
            await Subprocess.terminate(
                child,
                ownedProcessGroupID: processGroupID
            )
        }
        await Subprocess.finishReaders(readers)
        guard generation == self.generation else { return }
        let tail = stderrTail.string
        resetProcessState()
        lifecycle = .idle
        for handle in outputHandles { try? handle.close() }
        await delivery?.processDidTerminate(
            .terminated(exitCode: status, stderrTail: tail)
        )
    }

    private func resetProcessState() {
        stdinWriter = nil
        ownedProcessGroupID = nil
        stdoutHandle = nil
        stderrHandle = nil
        stdoutReader = nil
        stderrReader = nil
        process = nil
        eventDelivery = nil
    }

    private static func framingFailureMessage(_ error: any Error) -> String {
        "Invalid JSONL from codex app-server: \(error.localizedDescription)"
    }
}

extension CodexAppServer {
    nonisolated static func live(
        executablePath: String = "/opt/homebrew/bin/codex",
        cwd: String? = nil
    ) -> CodexAppServer {
        let executableURL = URL(fileURLWithPath: executablePath)
        let workingDirectoryURL = cwd.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser
        return CodexAppServer(
            transport: ProcessRPCTransport(
                executableURL: executableURL,
                workingDirectoryURL: workingDirectoryURL
            )
        )
    }
}
