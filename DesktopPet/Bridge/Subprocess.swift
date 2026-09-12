import Darwin
import Foundation

enum Subprocess {
    static let outputLimit = 1024 * 1024
    static let readerDrainPeriod: Duration = .milliseconds(250)
    static let readerFinalPeriod: Duration = .milliseconds(250)

    struct Output: Equatable, Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    enum Error: Swift.Error, Equatable, LocalizedError, Sendable {
        case timedOut(String)
        case outputLimitExceeded(String)

        var errorDescription: String? {
            switch self {
            case let .timedOut(command):
                "\(command) timed out."
            case let .outputLimitExceeded(stream):
                "Subprocess \(stream) exceeded the 1 MiB capture limit."
            }
        }
    }

    struct Reader: Sendable {
        fileprivate let handle: FileHandle
        fileprivate let task: Task<Void, Never>
        fileprivate let state: ReaderState

        func cancelAndClose() {
            task.cancel()
            try? handle.close()
        }
    }

    final class BoundedCapture: @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var data = Data()
        private var exceeded = false

        init(limit: Int) {
            self.limit = max(0, limit)
        }

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }

            let remaining = max(0, limit - data.count)
            if remaining > 0 {
                data.append(chunk.prefix(remaining))
            }
            if chunk.count > remaining {
                exceeded = true
            }
        }

        func snapshot() -> (data: Data, exceeded: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (data, exceeded)
        }
    }

    static func startReader(
        handle: FileHandle,
        onData: @escaping @Sendable (Data) async -> Void,
        onFinish: @escaping @Sendable () async -> Void = {}
    ) -> Reader {
        let state = ReaderState()
        let task = Task.detached {
            while !Task.isCancelled {
                let data = handle.availableData
                guard !data.isEmpty else { break }
                await onData(data)
            }
            await onFinish()
            state.finish()
        }
        return Reader(handle: handle, task: task, state: state)
    }

    static func finishReaders(
        _ readers: [Reader],
        drainPeriod: Duration = readerDrainPeriod,
        finalPeriod: Duration = readerFinalPeriod
    ) async {
        await observe(readers, for: drainPeriod)
        for reader in readers {
            reader.cancelAndClose()
        }
        await observe(readers, for: finalPeriod)
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectoryURL: URL? = nil,
        timeout: Duration,
        terminationGracePeriod: Duration = .seconds(1)
    ) async throws -> Output {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        if let environment { process.environment = environment }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let ownedProcessGroupID = ownedProcessGroupID(for: process)
        let stdoutCapture = BoundedCapture(limit: outputLimit)
        let stderrCapture = BoundedCapture(limit: outputLimit)
        let stdoutReader = startReader(handle: stdoutPipe.fileHandleForReading) {
            stdoutCapture.append($0)
        }
        let stderrReader = startReader(handle: stderrPipe.fileHandleForReading) {
            stderrCapture.append($0)
        }
        let readers = [stdoutReader, stderrReader]

        let completed: Bool
        do {
            completed = try await waitForExit(process, timeout: timeout)
        } catch {
            await terminate(
                process,
                ownedProcessGroupID: ownedProcessGroupID,
                gracePeriod: terminationGracePeriod
            )
            await finishReaders(readers)
            throw error
        }

        if !completed {
            await terminate(
                process,
                ownedProcessGroupID: ownedProcessGroupID,
                gracePeriod: terminationGracePeriod
            )
        }
        await finishReaders(readers)
        guard completed else { throw Error.timedOut(executableURL.path) }

        let stdout = stdoutCapture.snapshot()
        let stderr = stderrCapture.snapshot()
        if stdout.exceeded { throw Error.outputLimitExceeded("stdout") }
        if stderr.exceeded { throw Error.outputLimitExceeded("stderr") }
        return Output(
            status: process.terminationStatus,
            stdout: stdout.data,
            stderr: stderr.data
        )
    }

    static func terminate(
        _ process: Process,
        ownedProcessGroupID: pid_t? = nil,
        gracePeriod: Duration = .seconds(1),
        killWaitPeriod: Duration = .seconds(1)
    ) async {
        if
            let ownedProcessGroupID,
            ownedProcessGroupID > 1,
            ownedProcessGroupID == process.processIdentifier,
            ownedProcessGroupID != Darwin.getpgrp()
        {
            await terminateProcessGroup(
                ownedProcessGroupID,
                gracePeriod: gracePeriod,
                killWaitPeriod: killWaitPeriod
            )
            return
        }

        guard process.isRunning else { return }
        process.terminate()
        await waitUntilStopped(process, for: gracePeriod)
        guard process.isRunning else { return }

        let pid = process.processIdentifier
        guard pid > 1, pid != Darwin.getpid() else { return }
        _ = Darwin.kill(pid, SIGKILL)
        await waitUntilStopped(process, for: killWaitPeriod)
    }

    static func ownedProcessGroupID(for process: Process) -> pid_t? {
        let pid = process.processIdentifier
        guard pid > 1, pid != Darwin.getpid() else { return nil }
        let processGroupID = Darwin.getpgid(pid)
        guard
            processGroupID == pid,
            processGroupID != Darwin.getpgrp()
        else { return nil }
        return processGroupID
    }

    private static func waitForExit(
        _ process: Process,
        timeout: Duration
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while process.isRunning, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return !process.isRunning
    }

    private static func waitUntilStopped(_ process: Process, for duration: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: duration)
        while process.isRunning, clock.now < deadline {
            await pause()
        }
    }

    private static func terminateProcessGroup(
        _ processGroupID: pid_t,
        gracePeriod: Duration,
        killWaitPeriod: Duration
    ) async {
        await terminateProcessGroup(
            processGroupID,
            gracePeriod: gracePeriod,
            killWaitPeriod: killWaitPeriod,
            signalProcessGroup: { processGroupID, signal in
                _ = Darwin.killpg(processGroupID, signal)
            },
            processGroupExists: { Self.processGroupExists($0) }
        )
    }

    static func terminateProcessGroup(
        _ processGroupID: pid_t,
        gracePeriod: Duration,
        killWaitPeriod: Duration,
        signalProcessGroup: @escaping @Sendable (pid_t, Int32) -> Void,
        processGroupExists: @escaping @Sendable (pid_t) -> Bool
    ) async {
        signalProcessGroup(processGroupID, SIGTERM)
        let groupExited = await waitUntilGroupExited(
            processGroupID,
            for: gracePeriod,
            processGroupExists: processGroupExists
        )
        guard !groupExited else { return }

        signalProcessGroup(processGroupID, SIGKILL)
        _ = await waitUntilGroupExited(
            processGroupID,
            for: killWaitPeriod,
            processGroupExists: processGroupExists
        )
    }

    private static func waitUntilGroupExited(
        _ processGroupID: pid_t,
        for duration: Duration,
        processGroupExists: @escaping @Sendable (pid_t) -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: duration)
        while processGroupExists(processGroupID) {
            guard clock.now < deadline else { return false }
            await pause()
        }
        return true
    }

    private static func processGroupExists(_ processGroupID: pid_t) -> Bool {
        if Darwin.killpg(processGroupID, 0) == 0 { return true }
        return errno != ESRCH
    }

    private static func observe(_ readers: [Reader], for duration: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: duration)
        while readers.contains(where: { !$0.state.isFinished }), clock.now < deadline {
            await pause()
        }
    }

    private static func pause() async {
        await Task.detached {
            try? await Task.sleep(for: .milliseconds(10))
        }.value
    }
}

private final class ReaderState: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func finish() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }
}
