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
    let process: FakeProcess
    let recorder: LaunchRecorder

    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        recorder.record(executable: executable, arguments: arguments)
        return process
    }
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

    #expect(process.terminateCount == 1)
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
}
