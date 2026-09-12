import Darwin
import XCTest
@testable import DesktopPet

final class SubprocessTests: XCTestCase {
    func testRunDrainsOutputWhileChildIsRunning() async throws {
        let output = try await Subprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/head"),
            arguments: ["-c", "131072", "/dev/zero"],
            timeout: .seconds(2),
            terminationGracePeriod: .milliseconds(50)
        )

        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.stdout.count, 131_072)
        XCTAssertTrue(output.stderr.isEmpty)
    }

    func testRunTimesOutAndForceKillsTermIgnoringChild() async {
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await Subprocess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM; while :; do :; done"],
                timeout: .milliseconds(50),
                terminationGracePeriod: .milliseconds(50)
            )
            XCTFail("Expected timeout")
        } catch let error as Subprocess.Error {
            XCTAssertEqual(error, .timedOut("/bin/sh"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }

    func testRunTimeoutForceKillsTermIgnoringDescendantAfterLeaderExits() async throws {
        let pidFileURL = temporaryPIDFileURL()
        var descendantPID: pid_t?
        defer {
            if let cleanupPID = descendantPID ?? readPID(from: pidFileURL) {
                _ = Darwin.kill(cleanupPID, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFileURL)
        }

        do {
            _ = try await Subprocess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: [
                    "-c",
                    """
                    trap 'exit 0' TERM
                    /bin/sh -c 'trap "" TERM; while :; do /bin/sleep 1; done' &
                    /bin/echo $! > '\(pidFileURL.path)'
                    while :; do /bin/sleep 1; done
                    """,
                ],
                timeout: .milliseconds(250),
                terminationGracePeriod: .milliseconds(50)
            )
            XCTFail("Expected timeout")
        } catch let error as Subprocess.Error {
            XCTAssertEqual(error, .timedOut("/bin/sh"))
        }

        let pid = try await waitForPID(in: pidFileURL, for: .seconds(1))
        descendantPID = pid
        let exited = await waitForPIDToExit(pid, for: .seconds(1))
        XCTAssertTrue(exited, "Expected timeout cleanup to kill the remaining descendant")
    }

    func testGroupTerminationDoesNotReprobeOrEscalateAfterGroupDisappears() async {
        let processGroupID: pid_t = 4_242
        let probe = ProcessGroupTerminationProbe(
            existenceObservations: [true, false, true]
        )

        await Subprocess.terminateProcessGroup(
            processGroupID,
            gracePeriod: .seconds(1),
            killWaitPeriod: .seconds(1),
            signalProcessGroup: { probe.recordSignal(processGroupID: $0, signal: $1) },
            processGroupExists: { probe.groupExists(processGroupID: $0) }
        )

        XCTAssertEqual(probe.signals, [SIGTERM])
        XCTAssertEqual(probe.probeCount, 2)
        XCTAssertEqual(probe.signalProcessGroupIDs, [processGroupID])
        XCTAssertEqual(probe.probedProcessGroupIDs, [processGroupID, processGroupID])
    }

    func testRunReturnsAfterDirectChildExitsWhenDescendantKeepsPipesOpen() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        let output = try await Subprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "(/bin/sleep 2) & exit 0"],
            timeout: .seconds(1)
        )

        XCTAssertEqual(output.status, 0)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(1))
    }

    func testRunRejectsOutputBeyondCaptureBudgetWithoutBlockingChild() async {
        let clock = ContinuousClock()
        let start = clock.now

        do {
            _ = try await Subprocess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: [
                    "-c",
                    "/usr/bin/head -c 1048577 /dev/zero; /usr/bin/head -c 1048577 /dev/zero >&2",
                ],
                timeout: .seconds(3)
            )
            XCTFail("Expected output limit failure")
        } catch let error as Subprocess.Error {
            XCTAssertEqual(error, .outputLimitExceeded("stdout"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }
}

private enum PIDPollingError: Error {
    case pidFileNotReady(String)
}

private final class ProcessGroupTerminationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var existenceObservations: [Bool]
    private var recordedSignals: [Int32] = []
    private var recordedSignalProcessGroupIDs: [pid_t] = []
    private var recordedProbedProcessGroupIDs: [pid_t] = []
    private var recordedProbeCount = 0

    init(existenceObservations: [Bool]) {
        self.existenceObservations = existenceObservations
    }

    func recordSignal(processGroupID: pid_t, signal: Int32) {
        lock.lock()
        defer { lock.unlock() }
        recordedSignalProcessGroupIDs.append(processGroupID)
        recordedSignals.append(signal)
    }

    func groupExists(processGroupID: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        recordedProbedProcessGroupIDs.append(processGroupID)
        recordedProbeCount += 1
        return existenceObservations.removeFirst()
    }

    var signals: [Int32] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSignals
    }

    var probeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedProbeCount
    }

    var signalProcessGroupIDs: [pid_t] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSignalProcessGroupIDs
    }

    var probedProcessGroupIDs: [pid_t] {
        lock.lock()
        defer { lock.unlock() }
        return recordedProbedProcessGroupIDs
    }
}

private func temporaryPIDFileURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("desktop-pet-pid-\(UUID().uuidString)")
}

private func waitForPID(in url: URL, for duration: Duration) async throws -> pid_t {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if let pid = readPID(from: url) { return pid }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw PIDPollingError.pidFileNotReady(url.path)
}

private func readPID(from url: URL) -> pid_t? {
    guard
        let contents = try? String(contentsOf: url, encoding: .utf8),
        let pid = pid_t(contents.trimmingCharacters(in: .whitespacesAndNewlines)),
        pid > 1
    else { return nil }
    return pid
}

private func waitForPIDToExit(_ pid: pid_t, for duration: Duration) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if Darwin.kill(pid, 0) == -1, errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return Darwin.kill(pid, 0) == -1 && errno == ESRCH
}
