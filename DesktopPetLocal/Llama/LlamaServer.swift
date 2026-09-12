import Darwin
import Foundation

enum LlamaServerState: Equatable, Sendable {
    case stopped
    case starting
    case ready(baseURL: URL, contextLength: Int)
    case stopping
    case failed(String)
}

enum LlamaServerError: Error, Equatable, LocalizedError {
    case executableMissing
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .executableMissing:
            return "llama-server is missing. Run ./scripts/fetch-llama.sh"
        case let .launchFailed(message):
            return message
        }
    }
}

protocol ServerRunning: Sendable {
    func stateStream() async -> AsyncStream<LlamaServerState>
    @discardableResult
    func ensureRunning(model: InstalledModel) async throws -> URL
    func stop() async
}

protocol LaunchedProcess: AnyObject, Sendable {
    var stdoutLines: AsyncStream<String> { get }
    var stderrLines: AsyncStream<String> { get }
    var isRunning: Bool { get }
    var processIdentifier: Int32 { get }
    func terminate()
    func forceKill()
    func waitForExit() async -> Int32
}

protocol ProcessLaunching: Sendable {
    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess
}

protocol HealthProbing: Sendable {
    func isReady(at baseURL: URL) async -> Bool
    func contextLength(at baseURL: URL) async -> Int?
}

protocol PortAllocating: Sendable {
    func allocate() throws -> Int
}

struct ServerPidFile {
    let url: URL

    func write(pid: Int32) {
        try? String(pid).data(using: .utf8)?.write(to: url, options: .atomic)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func terminateOrphan(ifExecutableIs executableURL: URL) {
        guard
            let data = try? Data(contentsOf: url),
            let pid = Int32(
                String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            pid > 1
        else { return }

        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return }
        let path = String(decoding: buffer[0..<Int(length)], as: UTF8.self)
        guard path.hasSuffix(executableURL.lastPathComponent) else { return }

        kill(pid, SIGTERM)
        for _ in 0..<20 {
            usleep(50_000)
            if kill(pid, 0) != 0 { return }
        }
        kill(pid, SIGKILL)
    }
}

actor LlamaServer: ServerRunning {
    struct Configuration: Sendable {
        var executableURL: URL
        var pidFileURL: URL
        var readinessTimeout: Duration = .seconds(90)
        var pollInterval: Duration = .milliseconds(250)
        var terminationGrace: Duration = .seconds(2)
        var launchAttempts = 3
    }

    private static let logTailLimit = 200

    private let configuration: Configuration
    private let launcher: any ProcessLaunching
    private let health: any HealthProbing
    private let ports: any PortAllocating
    private let pidFile: ServerPidFile

    private var process: (any LaunchedProcess)?
    private var currentModelID: String?
    private var runGeneration: UInt64 = 0
    private var state: LlamaServerState = .stopped
    private var continuations: [UUID: AsyncStream<LlamaServerState>.Continuation] = [:]
    private var logTail: [String] = []

    init(
        configuration: Configuration,
        launcher: any ProcessLaunching = FoundationProcessLauncher(),
        health: any HealthProbing = URLSessionHealthProbe(),
        ports: any PortAllocating = SystemPortAllocator()
    ) {
        self.configuration = configuration
        self.launcher = launcher
        self.health = health
        self.ports = ports
        self.pidFile = ServerPidFile(url: configuration.pidFileURL)
    }

    func stateStream() -> AsyncStream<LlamaServerState> {
        AsyncStream { continuation in
            continuation.yield(state)
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func setState(_ newState: LlamaServerState) {
        state = newState
        for continuation in continuations.values { continuation.yield(newState) }
    }

    @discardableResult
    func ensureRunning(model: InstalledModel) async throws -> URL {
        if case .ready(let baseURL, _) = state,
           currentModelID == model.id,
           process?.isRunning == true {
            return baseURL
        }
        if process != nil || state != .stopped {
            await stop()
        }
        runGeneration &+= 1
        let generation = runGeneration
        setState(.starting)
        pidFile.terminateOrphan(ifExecutableIs: configuration.executableURL)

        guard FileManager.default.isExecutableFile(atPath: configuration.executableURL.path) else {
            let message = "llama-server is missing. Run ./scripts/fetch-llama.sh"
            setState(.failed(message))
            throw LlamaServerError.executableMissing
        }

        var lastError = "llama-server failed to start."
        for _ in 0..<configuration.launchAttempts {
            let port: Int
            do {
                port = try ports.allocate()
            } catch {
                lastError = "No free port: \(error.localizedDescription)"
                continue
            }
            let baseURL = URL(string: "http://127.0.0.1:\(port)")!
            let serverConfiguration = LlamaServerConfiguration(
                executableURL: configuration.executableURL,
                modelURL: model.fileURL,
                port: port,
                contextLength: model.entry.contextLength
            )
            do {
                let launched = try launcher.launch(
                    executable: serverConfiguration.executableURL,
                    arguments: serverConfiguration.arguments
                )
                process = launched
                currentModelID = model.id
                observe(launched.stdoutLines)
                observe(launched.stderrLines)
                pidFile.write(pid: launched.processIdentifier)

                let deadline = ContinuousClock.now.advanced(by: configuration.readinessTimeout)
                var exited = false
                while ContinuousClock.now < deadline {
                    if !launched.isRunning {
                        lastError = "llama-server exited: \(logTail.suffix(4).joined(separator: " | "))"
                        exited = true
                        break
                    }
                    let isReady = await health.isReady(at: baseURL)
                    try await throwIfSuperseded(generation, launched: launched)
                    if isReady {
                        let context = await health.contextLength(at: baseURL)
                            ?? model.entry.contextLength
                        try await throwIfSuperseded(generation, launched: launched)
                        setState(.ready(baseURL: baseURL, contextLength: context))
                        beginExitMonitoring(launched, generation: generation)
                        return baseURL
                    }
                    do {
                        try await Task.sleep(for: configuration.pollInterval)
                    } catch {
                        await terminateWithGrace(launched)
                        if cleanUpIfCurrent(launched) {
                            setState(.failed("Llama server start was cancelled."))
                        }
                        throw error
                    }
                }
                if !exited {
                    lastError = "llama-server did not become ready in time."
                }
                await terminateWithGrace(launched)
                cleanUpIfCurrent(launched)
                try await throwIfSuperseded(generation, launched: launched)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as LlamaServerError {
                throw error
            } catch {
                lastError = error.localizedDescription
            }
        }
        setState(.failed(lastError))
        throw LlamaServerError.launchFailed(lastError)
    }

    func stop() async {
        runGeneration &+= 1
        let generation = runGeneration
        setState(.stopping)
        if let process {
            await terminateWithGrace(process)
        }
        guard generation == runGeneration else { return }
        process = nil
        currentModelID = nil
        logTail.removeAll()
        pidFile.remove()
        setState(.stopped)
    }

    private func terminateWithGrace(_ process: any LaunchedProcess) async {
        guard process.isRunning else {
            _ = await process.waitForExit()
            return
        }
        process.terminate()
        let graceDeadline = ContinuousClock.now.advanced(by: configuration.terminationGrace)
        while process.isRunning, ContinuousClock.now < graceDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if process.isRunning {
            process.forceKill()
            let killDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while process.isRunning, ContinuousClock.now < killDeadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        if process.isRunning {
            return
        }
        _ = await process.waitForExit()
    }

    private func throwIfSuperseded(
        _ generation: UInt64,
        launched: any LaunchedProcess
    ) async throws {
        guard generation != runGeneration else { return }
        await terminateWithGrace(launched)
        cleanUpIfCurrent(launched)
        if Task.isCancelled { throw CancellationError() }
        throw LlamaServerError.launchFailed("Superseded by a newer server operation.")
    }

    @discardableResult
    private func cleanUpIfCurrent(_ launched: any LaunchedProcess) -> Bool {
        guard process === launched else { return false }
        process = nil
        currentModelID = nil
        pidFile.remove()
        return true
    }

    private func observe(_ lines: AsyncStream<String>) {
        Task { [weak self] in
            for await line in lines {
                await self?.appendLog(line)
            }
        }
    }

    private func beginExitMonitoring(_ launched: any LaunchedProcess, generation: UInt64) {
        Task { [weak self] in
            while launched.isRunning {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            await self?.processDidExit(launched, generation: generation)
        }
    }

    private func processDidExit(_ launched: any LaunchedProcess, generation: UInt64) {
        guard generation == runGeneration, process === launched else { return }
        let tail = logTail.suffix(4).joined(separator: " | ")
        process = nil
        currentModelID = nil
        pidFile.remove()
        setState(.failed(tail.isEmpty ? "llama-server exited." : "llama-server exited: \(tail)"))
    }

    private func appendLog(_ line: String) {
        logTail.append(line)
        if logTail.count > Self.logTailLimit {
            logTail.removeFirst(logTail.count - Self.logTailLimit)
        }
    }
}

final class LineBufferBox: @unchecked Sendable {
    var buffer = LineBuffer()

    func consume(_ data: Data) -> [String] {
        buffer.consume(data)
    }
}

struct LineBuffer {
    private var buffer = Data()

    mutating func consume(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            lines.append(line)
        }
        return lines
    }
}

final class FoundationLaunchedProcess: LaunchedProcess, @unchecked Sendable {
    let stdoutLines: AsyncStream<String>
    let stderrLines: AsyncStream<String>

    private let process: Process
    private let stdoutContinuation: AsyncStream<String>.Continuation
    private let stderrContinuation: AsyncStream<String>.Continuation

    init(process: Process, stdout: FileHandle, stderr: FileHandle) {
        self.process = process
        var stdoutContinuation: AsyncStream<String>.Continuation!
        var stderrContinuation: AsyncStream<String>.Continuation!
        self.stdoutLines = AsyncStream { stdoutContinuation = $0 }
        self.stderrLines = AsyncStream { stderrContinuation = $0 }
        self.stdoutContinuation = stdoutContinuation
        self.stderrContinuation = stderrContinuation

        let stdoutStream = stdoutContinuation!
        let stderrStream = stderrContinuation!
        let stdoutBuffer = LineBufferBox()
        stdout.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                stdoutStream.finish()
                return
            }
            for line in stdoutBuffer.consume(data) {
                stdoutStream.yield(line)
            }
        }
        let stderrBuffer = LineBufferBox()
        stderr.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                stderrStream.finish()
                return
            }
            for line in stderrBuffer.consume(data) {
                stderrStream.yield(line)
            }
        }
    }

    var isRunning: Bool { process.isRunning }

    var processIdentifier: Int32 { process.processIdentifier }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    func forceKill() {
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
    }

    func waitForExit() async -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
        }
    }
}

struct FoundationProcessLauncher: ProcessLaunching {
    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        return FoundationLaunchedProcess(
            process: process,
            stdout: stdoutPipe.fileHandleForReading,
            stderr: stderrPipe.fileHandleForReading
        )
    }
}

struct URLSessionHealthProbe: HealthProbing {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func isReady(at baseURL: URL) async -> Bool {
        var request = URLRequest(url: baseURL.appending(path: "health"))
        request.timeoutInterval = 2
        guard
            let (_, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse
        else { return false }
        return (200..<300).contains(http.statusCode)
    }

    func contextLength(at baseURL: URL) async -> Int? {
        var request = URLRequest(url: baseURL.appending(path: "props"))
        request.timeoutInterval = 2
        guard
            let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let settings = object["default_generation_settings"] as? [String: Any],
            let context = settings["n_ctx"] as? Int
        else { return nil }
        return context
    }
}

struct SystemPortAllocator: PortAllocating {
    func allocate() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw POSIXError(.EADDRINUSE) }

        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard nameResult == 0 else { throw POSIXError(.EIO) }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
