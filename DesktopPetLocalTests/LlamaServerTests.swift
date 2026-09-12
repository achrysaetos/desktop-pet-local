import Foundation
import Testing
@testable import DesktopPetLocal

private func executableFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "llama-server-\(UUID().uuidString)")
    try Data().write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private func installedModel(contextLength: Int = 8192) -> InstalledModel {
    InstalledModel(
        entry: ModelCatalogEntry(
            id: "test-model",
            displayName: "Test",
            fileName: "test.gguf",
            url: URL(string: "https://example.com/test.gguf")!,
            sha256: String(repeating: "a", count: 64),
            byteCount: 1,
            contextLength: contextLength,
            minimumMemoryGB: 8
        ),
        fileURL: URL(fileURLWithPath: "/tmp/test.gguf")
    )
}

private final class LaunchRecorder: @unchecked Sendable {
    private(set) var executable: URL?
    private(set) var arguments: [String] = []
    func record(executable: URL, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

private final class FakeProcess: LaunchedProcess, @unchecked Sendable {
    let stdoutLines = AsyncStream<String> { $0.finish() }
    let stderrLines = AsyncStream<String> { $0.finish() }
    var isRunning: Bool
    let processIdentifier: Int32 = 4242
    private(set) var terminateCount = 0
    private(set) var forceKillCount = 0

    init(isRunning: Bool = true) {
        self.isRunning = isRunning
    }

    func simulateExit() {
        isRunning = false
    }

    func terminate() {
        terminateCount += 1
        isRunning = false
    }

    func forceKill() {
        forceKillCount += 1
        isRunning = false
    }

    func waitForExit() async -> Int32 { 0 }
}

private struct FakeLauncher: ProcessLaunching {
    let process: any LaunchedProcess
    let recorder: LaunchRecorder

    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        recorder.record(executable: executable, arguments: arguments)
        return process
    }
}

private final class StubbornProcess: LaunchedProcess, @unchecked Sendable {
    let stdoutLines = AsyncStream<String> { $0.finish() }
    let stderrLines = AsyncStream<String> { $0.finish() }
    let processIdentifier: Int32 = 5252

    private let lock = NSLock()
    private var running = true
    private var terminations = 0
    private var forceKills = 0

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    var terminateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return terminations
    }

    var forceKillCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return forceKills
    }

    func terminate() {
        lock.lock()
        terminations += 1
        lock.unlock()
    }

    func forceKill() {
        lock.lock()
        forceKills += 1
        running = false
        lock.unlock()
    }

    func waitForExit() async -> Int32 {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return 0
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        signaled = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if signaled {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

private final class ProcessLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [any LaunchedProcess] = []

    var processes: [any LaunchedProcess] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ process: any LaunchedProcess) {
        lock.lock()
        storage.append(process)
        lock.unlock()
    }
}

private struct VendLauncher: ProcessLaunching {
    let log: ProcessLog
    let signal: AsyncSignal
    let make: @Sendable () -> any LaunchedProcess

    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        let process = make()
        log.append(process)
        signal.signal()
        return process
    }
}

private final class BlockingHealth: HealthProbing, @unchecked Sendable {
    private let entered: AsyncSignal
    private let gate: AsyncSignal
    private let ready: Bool

    init(entered: AsyncSignal, gate: AsyncSignal, ready: Bool) {
        self.entered = entered
        self.gate = gate
        self.ready = ready
    }

    func isReady(at baseURL: URL) async -> Bool {
        entered.signal()
        await gate.wait()
        return ready
    }

    func contextLength(at baseURL: URL) async -> Int? { 8192 }
}

private final class FakeHealth: HealthProbing, @unchecked Sendable {
    private let ready: Bool
    private(set) var isReadyCalls = 0

    init(ready: Bool) {
        self.ready = ready
    }

    func isReady(at baseURL: URL) async -> Bool {
        isReadyCalls += 1
        return ready
    }

    func contextLength(at baseURL: URL) async -> Int? { 8192 }
}

private final class FakePorts: PortAllocating, @unchecked Sendable {
    private var results: [Result<Int, Error>]

    init(results: [Result<Int, Error>]) {
        self.results = results
    }

    func allocate() throws -> Int {
        guard !results.isEmpty else { return 18080 }
        return try results.removeFirst().get()
    }
}

private func configuration(executable: URL, pidFile: URL) -> LlamaServer.Configuration {
    LlamaServer.Configuration(
        executableURL: executable,
        pidFileURL: pidFile,
        readinessTimeout: .milliseconds(200),
        pollInterval: .milliseconds(10),
        terminationGrace: .milliseconds(50),
        launchAttempts: 3
    )
}

@Test func serverErrorsExposeLocalizedMessages() {
    let missing: any Error = LlamaServerError.executableMissing
    #expect(
        missing.localizedDescription
            == "llama-server is missing. Run ./scripts/fetch-llama.sh"
    )
    let launchFailure: any Error = LlamaServerError.launchFailed("boom")
    #expect(launchFailure.localizedDescription == "boom")
}

@Test func argumentsIncludeModelPortContextAndGpuLayers() {
    let configuration = LlamaServerConfiguration(
        executableURL: URL(fileURLWithPath: "/tmp/llama-server"),
        modelURL: URL(fileURLWithPath: "/tmp/model.gguf"),
        port: 18080,
        contextLength: 8192
    )
    let arguments = configuration.arguments
    #expect(arguments.contains("/tmp/model.gguf"))
    #expect(arguments.contains("18080"))
    #expect(arguments.contains("8192"))
    #expect(arguments.contains("99"))
    #expect(arguments.contains("--no-webui"))
    #expect(arguments.contains("127.0.0.1"))
}

@Test func serverBecomesReadyAndWritesPidFile() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )

    let baseURL = try await server.ensureRunning(model: installedModel())
    #expect(baseURL.absoluteString == "http://127.0.0.1:18080")
    #expect(try String(contentsOf: pidFile, encoding: .utf8) == "4242")

    var states: [LlamaServerState] = []
    for await state in await server.stateStream() { states.append(state); break }
    #expect(states.first == .ready(baseURL: baseURL, contextLength: 8192))
}

@Test func postReadyExitMovesToFailed() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )
    _ = try await server.ensureRunning(model: installedModel())
    #expect(FileManager.default.fileExists(atPath: pidFile.path))

    process.simulateExit()

    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    var finalState: LlamaServerState?
    while ContinuousClock.now < deadline {
        for await state in await server.stateStream() {
            finalState = state
            break
        }
        if case .failed? = finalState { break }
        try? await Task.sleep(for: .milliseconds(50))
    }
    guard case .failed(let message)? = finalState else {
        Issue.record("expected failed state, got \(String(describing: finalState))")
        return
    }
    #expect(message.contains("exited"))
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
}

@Test func serverFailsWhenProcessExits() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: FakeProcess(isRunning: false), recorder: LaunchRecorder()),
        health: FakeHealth(ready: false),
        ports: FakePorts(results: [.success(18080)])
    )

    await #expect(throws: LlamaServerError.self) {
        try await server.ensureRunning(model: installedModel())
    }
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    if case .failed(let message) = finalState {
        #expect(message.contains("exited"))
    } else {
        Issue.record("expected failed state, got \(String(describing: finalState))")
    }
}

@Test func serverRetriesPorts() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: FakeProcess(), recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [
            .failure(POSIXError(.EADDRINUSE)),
            .success(18181)
        ])
    )

    let baseURL = try await server.ensureRunning(model: installedModel())
    #expect(baseURL.absoluteString == "http://127.0.0.1:18181")
}

@Test func pidFileIgnoresUnrelatedProcesses() throws {
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer { try? FileManager.default.removeItem(at: pidFile) }
    let pid = ProcessInfo.processInfo.processIdentifier
    try "\(pid)".write(to: pidFile, atomically: true, encoding: .utf8)

    ServerPidFile(url: pidFile).terminateOrphan(
        ifExecutableIs: URL(fileURLWithPath: "/tmp/llama-server")
    )
    #expect(kill(pid, 0) == 0)
}

@Test func stopTerminatesProcessAndClearsPidFile() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )
    _ = try await server.ensureRunning(model: installedModel())
    await server.stop()
    try? await Task.sleep(for: .milliseconds(700))

    #expect(process.terminateCount == 1)
    #expect(process.forceKillCount == 0)
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    #expect(finalState == .stopped)
}

@Test func stopForceKillsAStubbornProcess() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = StubbornProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )
    _ = try await server.ensureRunning(model: installedModel())
    let clock = ContinuousClock()
    let stopStart = clock.now
    await server.stop()
    #expect(clock.now - stopStart < .seconds(1))

    #expect(process.terminateCount == 1)
    #expect(process.forceKillCount == 1)
    #expect(!process.isRunning)
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    #expect(finalState == .stopped)
}

@Test func cancelledReadinessStopsPromptly() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let launched = AsyncSignal()
    let server = LlamaServer(
        configuration: LlamaServer.Configuration(
            executableURL: executable,
            pidFileURL: pidFile,
            readinessTimeout: .seconds(10),
            pollInterval: .seconds(5),
            terminationGrace: .milliseconds(50),
            launchAttempts: 1
        ),
        launcher: VendLauncher(log: ProcessLog(), signal: launched, make: { process }),
        health: FakeHealth(ready: false),
        ports: FakePorts(results: [.success(18080)])
    )

    let clock = ContinuousClock()
    let start = clock.now
    let task = Task { try await server.ensureRunning(model: installedModel()) }
    await launched.wait()
    task.cancel()

    do {
        _ = try await task.value
        Issue.record("expected ensureRunning to throw CancellationError")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
    #expect(clock.now - start < .seconds(3))
    #expect(!process.isRunning)
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    #expect(finalState == .failed("Llama server start was cancelled."))
}

@Test func stopWhileStartingSupersedesEnsureRunning() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let log = ProcessLog()
    let entered = AsyncSignal()
    let gate = AsyncSignal()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: VendLauncher(log: log, signal: AsyncSignal(), make: { process }),
        health: BlockingHealth(entered: entered, gate: gate, ready: true),
        ports: FakePorts(results: [.success(18080)])
    )

    let task = Task { try await server.ensureRunning(model: installedModel()) }
    await entered.wait()
    #expect(log.processes.count == 1)
    #expect(process.isRunning)

    await server.stop()
    gate.signal()

    await #expect(throws: LlamaServerError.self) {
        try await task.value
    }
    #expect(log.processes.count == 1)
    #expect(!process.isRunning)
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    #expect(finalState == .stopped)
}
