import Darwin
import XCTest
@testable import DesktopPet

final class ProcessTransportSupportTests: XCTestCase {
    func testLoginShellEnvironmentUsesExactFramedSnapshot() async throws {
        let shell = try TemporaryExecutable(
            body: """
            #!/bin/sh
            unset REMOVE_ME
            export SHELL_ONLY='from fake shell'
            /usr/bin/printf 'ordinary prefix noise\\n'
            /bin/sh -c "$2"
            /usr/bin/printf 'TRAILING=poison\\0'
            """
        )
        defer { shell.remove() }

        let environment = try await LoginShellEnvironment.resolve(
            shellURL: shell.url,
            inherited: ["REMOVE_ME": "resurrected"]
        )

        XCTAssertEqual(environment["SHELL_ONLY"], "from fake shell")
        XCTAssertNil(environment["REMOVE_ME"])
        XCTAssertNil(environment["TRAILING"])
    }

    func testLoginShellEnvironmentParserReadsOnlyCompleteFramedRecords() throws {
        let start = Data("\0START\0".utf8)
        let end = Data("\0END\0".utf8)
        let data = Data("profile noise\n".utf8)
            + start
            + Data("EMPTY=\0NEWLINE=first\nsecond\0EQUALS=one=two=three\0UNICODE=café ☃️\0".utf8)
            + end
            + Data("suffix noise\nTRAILING=poison\0".utf8)

        XCTAssertEqual(
            try LoginShellEnvironment.parse(
                data,
                startSentinel: start,
                endSentinel: end
            ),
            [
                "EMPTY": "",
                "NEWLINE": "first\nsecond",
                "EQUALS": "one=two=three",
                "UNICODE": "café ☃️",
            ]
        )
    }

    func testLoginShellEnvironmentParserRejectsMalformedFramedData() {
        let start = Data("\0START\0".utf8)
        let end = Data("\0END\0".utf8)
        let validRecord = Data("KEY=value\0".utf8)
        let missingStart = validRecord + end
        let missingEnd = start + validRecord
        let endBeforeStart = end + start + validRecord
        let missingTerminalNUL = start + Data("KEY=value".utf8) + end
        let emptyRecord = start + validRecord + Data([0]) + end
        let missingSeparator = start + Data("BROKEN\0".utf8) + end
        let emptyKey = start + Data("=value\0".utf8) + end
        let invalidUTF8Key = start + Data([0xFF, 0x3D, 0x76, 0]) + end
        let invalidUTF8Value = start + Data([0x4B, 0x3D, 0xFF, 0]) + end
        let duplicateKey = start + Data("DUP=one\0DUP=two\0".utf8) + end
        let emptyDictionary = start + end
        let malformedInputs = [
            missingStart,
            missingEnd,
            endBeforeStart,
            missingTerminalNUL,
            emptyRecord,
            missingSeparator,
            emptyKey,
            invalidUTF8Key,
            invalidUTF8Value,
            duplicateKey,
            emptyDictionary,
        ]

        for data in malformedInputs {
            XCTAssertThrowsError(
                try LoginShellEnvironment.parse(
                    data,
                    startSentinel: start,
                    endSentinel: end
                )
            ) { error in
                guard case ProcessTransportError.malformedLoginShellEnvironment = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testLoginShellEnvironmentPreservesShellFailureStatus() async throws {
        let shell = try TemporaryExecutable(
            body: """
            #!/bin/sh
            exit 23
            """
        )
        defer { shell.remove() }

        do {
            _ = try await LoginShellEnvironment.resolve(shellURL: shell.url, inherited: [:])
            XCTFail("Expected login shell failure")
        } catch ProcessTransportError.loginShellFailed(23) {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBoundedStderrTailKeepsOnlyNewestBytes() {
        var tail = BoundedDataTail(limit: 8)
        tail.append(Data("12345".utf8))
        tail.append(Data("67890".utf8))

        XCTAssertEqual(tail.string, "34567890")
    }

    func testVerifiedPreflightLaunchesFeatureFlagAndReturnsRealtimeMetadata() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /usr/bin/printf '{"arguments":"%s","rustLog":"%s"}\\n' "$*" "$RUST_LOG"
            while :; do /bin/sleep 1; done
            """
        )
        defer { script.remove() }
        let received = expectation(description: "launch invocation")
        let recorder = LaunchInvocationRecorder()
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ["RUST_LOG": "trace"] },
            versionProbe: { _, _ in .verified }
        )

        let startInfo = try await transport.start { event in
            guard
                case let .line(data) = event,
                let invocation = try? JSONDecoder().decode(LaunchInvocation.self, from: data)
            else { return }
            await recorder.record(invocation)
            received.fulfill()
        }

        await fulfillment(of: [received], timeout: 1)
        await transport.stop()
        let invocation = await recorder.value
        XCTAssertEqual(startInfo, RPCTransportStartInfo(
            launchMode: .realtimeV3,
            preflight: .verified
        ))
        XCTAssertEqual(
            invocation,
            LaunchInvocation(
                arguments: "--enable realtime_conversation app-server --stdio",
                rustLog: "warn"
            )
        )
    }

    func testNonverifiedPreflightLaunchesTextOnlyAndPreservesRustLog() async throws {
        for preflight in [
            CodexVersionPreflight.unsupported(version: "0.144.4"),
            .unsupported(version: nil),
            .unavailable,
        ] {
            let script = try TemporaryExecutable(
                body: """
                #!/bin/sh
                /usr/bin/printf '{"arguments":"%s","rustLog":"%s"}\\n' "$*" "$RUST_LOG"
                while :; do /bin/sleep 1; done
                """
            )
            defer { script.remove() }
            let received = expectation(description: "text launch invocation")
            let recorder = LaunchInvocationRecorder()
            let transport = ProcessRPCTransport(
                executableURL: script.url,
                workingDirectoryURL: script.url.deletingLastPathComponent(),
                environmentProvider: { ["RUST_LOG": "trace"] },
                versionProbe: { _, _ in preflight }
            )

            let startInfo = try await transport.start { event in
                guard
                    case let .line(data) = event,
                    let invocation = try? JSONDecoder().decode(LaunchInvocation.self, from: data)
                else { return }
                await recorder.record(invocation)
                received.fulfill()
            }

            await fulfillment(of: [received], timeout: 1)
            await transport.stop()
            let invocation = await recorder.value
            XCTAssertEqual(startInfo, RPCTransportStartInfo(
                launchMode: .textOnly,
                preflight: preflight
            ))
            XCTAssertEqual(
                invocation,
                LaunchInvocation(arguments: "app-server --stdio", rustLog: "trace")
            )
        }
    }

    func testProbeAndLaunchUseTheSameResolvedExecutable() async throws {
        let target = try TemporaryExecutable(
            body: """
            #!/bin/sh
            printf '{"executable":"%s"}\\n' "$0"
            while :; do /bin/sleep 1; done
            """
        )
        defer { target.remove() }
        let link = try TemporarySymlink(target: target.url)
        defer { link.remove() }
        let probeRecorder = URLRecorder()
        let launchRecorder = URLRecorder()
        let launched = expectation(description: "resolved executable launched")
        let transport = ProcessRPCTransport(
            executableURL: link.url,
            workingDirectoryURL: target.url.deletingLastPathComponent(),
            environmentProvider: { [:] },
            versionProbe: { url, _ in
                await probeRecorder.record(url)
                return .verified
            }
        )
        addTeardownBlock {
            await transport.stop()
        }

        _ = try await transport.start { event in
            guard
                case let .line(data) = event,
                let identity = try? JSONDecoder().decode(ExecutableIdentity.self, from: data)
            else { return }
            await launchRecorder.record(URL(fileURLWithPath: identity.executable))
            launched.fulfill()
        }
        await fulfillment(of: [launched], timeout: 1)

        let expectedURL = target.url.resolvingSymlinksInPath().standardizedFileURL
        let probeURL = await probeRecorder.value
        let launchURL = await launchRecorder.value
        XCTAssertEqual(probeURL, expectedURL)
        XCTAssertEqual(launchURL, expectedURL)
        XCTAssertEqual(probeURL, launchURL)
    }

    func testProcessTransportPreservesLargeOrderedBurst() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            i=0
            while [ "$i" -lt 750 ]; do
              printf '{"index":%s}\\n' "$i"
              i=$((i + 1))
            done
            while :; do :; done
            """
        )
        defer { script.remove() }
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )
        let received = expectation(description: "all ordered lines")
        let recorder = EventCounter()
        _ = try await transport.start { event in
            guard case let .line(data) = event else { return }
            let value = try? JSONDecoder().decode([String: Int].self, from: data)
            if let index = value?["index"] {
                let count = await recorder.record(index)
                if count == 750 {
                    received.fulfill()
                }
            }
        }

        await fulfillment(of: [received], timeout: 2)
        await transport.stop()
        let indexes = await recorder.values
        XCTAssertEqual(indexes, Array(0..<750))
    }

    func testProcessTransportWaitsForEventHandlerBeforeReadingNextLine() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            printf '{"index":0}\\n'
            printf '{"index":1}\\n'
            while :; do :; done
            """
        )
        defer { script.remove() }
        let gate = AsyncGate()
        let received = EventCounter()
        let firstDelivery = expectation(description: "first line entered handler")
        let secondDelivery = expectation(description: "second line entered handler")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )

        _ = try await transport.start { event in
            guard case let .line(data) = event else { return }
            let value = try? JSONDecoder().decode([String: Int].self, from: data)
            guard let index = value?["index"] else { return }
            await received.record(index)
            if index == 0 {
                firstDelivery.fulfill()
                await gate.wait()
            } else if index == 1 {
                secondDelivery.fulfill()
            }
        }

        await fulfillment(of: [firstDelivery], timeout: 1)
        try await Task.sleep(for: .milliseconds(100))
        let blockedValues = await received.values
        XCTAssertEqual(blockedValues, [0])

        await gate.open()
        await fulfillment(of: [secondDelivery], timeout: 1)
        await transport.stop()
        let finalValues = await received.values
        XCTAssertEqual(finalValues, [0, 1])
    }

    func testStopWhileEnvironmentResolvesPreventsLateProcessLaunch() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            while :; do :; done
            """
        )
        defer { script.remove() }
        let gate = EnvironmentGate()
        let resolving = expectation(description: "environment resolution started")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: {
                resolving.fulfill()
                return await gate.wait()
            },
            versionProbe: testVersionProbe
        )
        let start = Task { try await transport.start { _ in } }
        await fulfillment(of: [resolving], timeout: 1)

        await transport.stop()
        await gate.open(with: ProcessInfo.processInfo.environment)

        do {
            _ = try await start.value
            XCTFail("Expected stopped startup to be cancelled")
            await transport.stop()
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationDuringVersionProbePreventsTextFallbackLaunch() async throws {
        let launchFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /usr/bin/touch '\(launchFileURL.path)'
            while :; do /bin/sleep 1; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: launchFileURL)
            script.remove()
        }
        let gate = AsyncGate()
        let probeStarted = expectation(description: "version probe started")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: { _, _ in
                probeStarted.fulfill()
                await gate.wait()
                try Task.checkCancellation()
                return .unsupported(version: "0.144.4")
            }
        )
        let start = Task { try await transport.start { _ in } }
        await fulfillment(of: [probeStarted], timeout: 1)

        start.cancel()
        await gate.open()

        do {
            _ = try await start.value
            XCTFail("Expected cancelled probe to cancel startup")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchFileURL.path))
    }

    func testStopDuringVersionProbePreventsLateProcessLaunch() async throws {
        let launchFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /usr/bin/touch '\(launchFileURL.path)'
            while :; do /bin/sleep 1; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: launchFileURL)
            script.remove()
        }
        let gate = AsyncGate()
        let probeStarted = expectation(description: "version probe started")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: { _, _ in
                probeStarted.fulfill()
                await gate.wait()
                return .unsupported(version: "0.144.4")
            }
        )
        let start = Task { try await transport.start { _ in } }
        await fulfillment(of: [probeStarted], timeout: 1)

        await transport.stop()
        await gate.open()

        do {
            _ = try await start.value
            XCTFail("Expected stopped startup to be cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchFileURL.path))
    }

    func testConcurrentStartsDuringVersionProbeLaunchOnlyOneChild() async throws {
        let launchFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /usr/bin/printf 'launched\\n' >> '\(launchFileURL.path)'
            while :; do /bin/sleep 1; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: launchFileURL)
            script.remove()
        }
        let gate = AsyncGate()
        let probeStarted = expectation(description: "version probe started")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: { _, _ in
                probeStarted.fulfill()
                await gate.wait()
                return .verified
            }
        )
        addTeardownBlock {
            await transport.stop()
        }
        let firstStart = Task { try await transport.start { _ in } }
        await fulfillment(of: [probeStarted], timeout: 1)

        do {
            _ = try await transport.start { _ in }
            XCTFail("Expected concurrent start to fail")
        } catch ProcessTransportError.alreadyRunning {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await gate.open()
        _ = try await firstStart.value
        try await waitForTransportLineCount(1, in: launchFileURL, for: .seconds(1))
        await transport.stop()
        let launches = try String(contentsOf: launchFileURL, encoding: .utf8)
        XCTAssertEqual(launches.split(whereSeparator: { $0.isNewline }).count, 1)
    }

    func testFailedStartCleanupDoesNotResetRestartedProcess() async throws {
        let pidFileURL = temporaryTransportPIDFileURL()
        let readyFileURL = temporaryTransportPIDFileURL()
        let termFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            trap "/bin/echo term >> '\(termFileURL.path)'" TERM
            /bin/echo $$ >> '\(pidFileURL.path)'
            /bin/echo ready > '\(readyFileURL.path)'
            while :; do :; done
            """
        )
        let failpoint = OneShotStartFailure()
        let failedInitialization = expectation(description: "post-run initialization failed")
        defer {
            for pid in readTransportPIDs(from: pidFileURL) {
                _ = Darwin.killpg(pid, SIGKILL)
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFileURL)
            try? FileManager.default.removeItem(at: readyFileURL)
            try? FileManager.default.removeItem(at: termFileURL)
            script.remove()
        }
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe,
            postRunInitialization: {
                guard failpoint.take() else { return }
                guard waitForTransportFile(at: readyFileURL, for: .seconds(1)) else {
                    throw TestStartFailure.childNotReady
                }
                failedInitialization.fulfill()
                throw TestStartFailure.injected
            }
        )
        let firstStart = Task { try await transport.start { _ in } }
        await fulfillment(of: [failedInitialization], timeout: 2)
        try await waitForTransportFile(at: termFileURL, for: .seconds(1))

        let stopping = Task { await transport.stop() }
        try await waitForTransportLineCount(2, in: termFileURL, for: .seconds(1))
        _ = try await transport.start { _ in }

        do {
            _ = try await firstStart.value
            XCTFail("Expected injected start failure")
        } catch TestStartFailure.injected {
        } catch {
            XCTFail("Unexpected first start error: \(error)")
        }
        await stopping.value

        try await transport.send(Data("still running\n".utf8))
        await transport.stop()
    }

    func testStopInterruptsBlockedWriteWhenChildDoesNotReadStdin() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /bin/sleep 4
            /bin/cat >/dev/null
            """
        )
        defer { script.remove() }
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )
        _ = try await transport.start { _ in }

        let write = Task {
            try await transport.send(Data(repeating: 0x41, count: 8 * 1024 * 1024))
        }
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let start = clock.now

        await transport.stop()
        _ = try? await write.value

        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }

    func testStopKillsDescendantAfterStdinEOFMakesLeaderExit() async throws {
        let pidFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /bin/sh -c 'trap "" TERM; /bin/echo $$ > "\(pidFileURL.path)"; while :; do /bin/sleep 1; done' &
            /bin/cat >/dev/null
            """
        )
        var descendantPID: pid_t?
        defer {
            if let cleanupPID = descendantPID ?? readTransportPID(from: pidFileURL) {
                _ = Darwin.kill(cleanupPID, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFileURL)
            script.remove()
        }
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )
        _ = try await transport.start { _ in }
        let pid = try await waitForTransportPID(in: pidFileURL, for: .seconds(1))
        descendantPID = pid

        await transport.stop()

        let exited = await waitForTransportPIDToExit(pid, for: .seconds(1))
        XCTAssertTrue(exited, "Expected stop cleanup to kill the remaining descendant")
    }

    func testConcurrentLargeWritesRemainWholeAndOrdered() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /usr/bin/awk '
            /^A+$/ { print "{\\"value\\":\\"A\\"}"; fflush(); next }
            /^B+$/ { print "{\\"value\\":\\"B\\"}"; fflush(); next }
            { print "{\\"value\\":\\"mixed\\"}"; fflush() }
            NR == 2 { exit }
            '
            """
        )
        defer { script.remove() }
        let recorder = StringEventRecorder()
        let received = expectation(description: "two complete lines")
        received.expectedFulfillmentCount = 2
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )
        _ = try await transport.start { event in
            guard
                case let .line(data) = event,
                let object = try? JSONDecoder().decode([String: String].self, from: data),
                let value = object["value"]
            else { return }
            await recorder.record(value)
            received.fulfill()
        }

        let first = Data(repeating: 0x41, count: 256 * 1024) + Data([0x0A])
        let second = Data(repeating: 0x42, count: 256 * 1024) + Data([0x0A])
        async let firstWrite: Void = transport.send(first)
        async let secondWrite: Void = transport.send(second)
        _ = try await (firstWrite, secondWrite)

        await fulfillment(of: [received], timeout: 2)
        await transport.stop()
        let values = await recorder.values
        XCTAssertEqual(Set(values), Set(["A", "B"]))
        XCTAssertEqual(values.count, 2)
    }

    func testNaturalTerminationWaitsForInFlightLineDelivery() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            printf '{"value":"line"}\\n'
            """
        )
        defer { script.remove() }
        let gate = AsyncGate()
        let recorder = DeliveryOverlapRecorder()
        let lineStarted = expectation(description: "line handler started")
        let terminated = expectation(description: "termination delivered")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )

        _ = try await transport.start { event in
            switch event {
            case .line:
                await recorder.beginLine()
                lineStarted.fulfill()
                await gate.wait()
                await recorder.endLine()
            case .terminated:
                await recorder.recordTermination()
                terminated.fulfill()
            case .failed:
                break
            }
        }

        await fulfillment(of: [lineStarted], timeout: 1)
        try await Task.sleep(for: .milliseconds(700))
        let earlyTerminationCount = await recorder.terminationCount
        let earlyOverlap = await recorder.didOverlap
        XCTAssertEqual(earlyTerminationCount, 0)
        XCTAssertFalse(earlyOverlap)

        await gate.open()
        await fulfillment(of: [terminated], timeout: 1)
        let finalOverlap = await recorder.didOverlap
        XCTAssertFalse(finalOverlap)
        await transport.stop()
    }

    func testUnexpectedLeaderTerminationKillsRemainingDescendant() async throws {
        let pidFileURL = temporaryTransportPIDFileURL()
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            /bin/sh -c 'trap "" TERM; /bin/echo $$ > "\(pidFileURL.path)"; while :; do /bin/sleep 1; done' &
            IFS= read -r line
            exit 7
            """
        )
        var descendantPID: pid_t?
        defer {
            if let cleanupPID = descendantPID ?? readTransportPID(from: pidFileURL) {
                _ = Darwin.kill(cleanupPID, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFileURL)
            script.remove()
        }
        let terminated = expectation(description: "unexpected termination delivered")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )
        _ = try await transport.start { event in
            guard case let .terminated(exitCode, _) = event, exitCode == 7 else { return }
            terminated.fulfill()
        }
        let pid = try await waitForTransportPID(in: pidFileURL, for: .seconds(1))
        descendantPID = pid

        try await transport.send(Data("exit\n".utf8))
        // Cleanup may use the 1 s TERM, 1 s KILL, and 0.5 s reader-drain bounds.
        await fulfillment(of: [terminated], timeout: 3)

        let exited = await waitForTransportPIDToExit(pid, for: .seconds(1))
        XCTAssertTrue(exited, "Expected termination cleanup to kill the remaining descendant")
        await transport.stop()
    }

    func testProcessTransportReportsUnterminatedFrameOnExit() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            printf '{"id":1}'
            """
        )
        defer { script.remove() }
        let recorder = StringEventRecorder()
        let failed = expectation(description: "framing failure delivered")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment },
            versionProbe: testVersionProbe
        )

        _ = try await transport.start { event in
            guard case let .failed(message) = event else { return }
            await recorder.record(message)
            failed.fulfill()
        }

        await fulfillment(of: [failed], timeout: 1)
        let messages = await recorder.values
        XCTAssertTrue(messages[0].contains("unterminated"))
        await transport.stop()
    }
}

private struct TemporarySymlink {
    let url: URL

    init(target: URL) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-test-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(
            at: url,
            withDestinationURL: target
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private struct TemporaryExecutable {
    let url: URL

    init(body: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-test-\(UUID().uuidString)")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private let testVersionProbe: CodexVersionProbing = { _, _ in
    .unsupported(version: "test")
}

private struct LaunchInvocation: Decodable, Equatable, Sendable {
    let arguments: String
    let rustLog: String
}

private struct ExecutableIdentity: Decodable, Sendable {
    let executable: String
}

private actor LaunchInvocationRecorder {
    private(set) var value: LaunchInvocation?

    func record(_ value: LaunchInvocation) {
        self.value = value
    }
}

private actor URLRecorder {
    private(set) var value: URL?

    func record(_ value: URL) {
        self.value = value
    }
}

private enum TransportPIDPollingError: Error {
    case pidFileNotReady(String)
}

private func temporaryTransportPIDFileURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("desktop-pet-transport-pid-\(UUID().uuidString)")
}

private func waitForTransportPID(in url: URL, for duration: Duration) async throws -> pid_t {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if let pid = readTransportPID(from: url) { return pid }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TransportPIDPollingError.pidFileNotReady(url.path)
}

private func readTransportPID(from url: URL) -> pid_t? {
    guard
        let contents = try? String(contentsOf: url, encoding: .utf8),
        let pid = pid_t(contents.trimmingCharacters(in: .whitespacesAndNewlines)),
        pid > 1
    else { return nil }
    return pid
}

private func readTransportPIDs(from url: URL) -> [pid_t] {
    guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return contents
        .split(whereSeparator: { $0.isWhitespace })
        .compactMap { pid_t($0) }
        .filter { $0 > 1 }
}

private func waitForTransportFile(at url: URL, for duration: Duration) -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        Darwin.usleep(10_000)
    }
    return FileManager.default.fileExists(atPath: url.path)
}

private func waitForTransportFile(at url: URL, for duration: Duration) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if FileManager.default.fileExists(atPath: url.path) { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TransportPIDPollingError.pidFileNotReady(url.path)
}

private func waitForTransportLineCount(
    _ expectedCount: Int,
    in url: URL,
    for duration: Duration
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if
            let contents = try? String(contentsOf: url, encoding: .utf8),
            contents.split(whereSeparator: { $0.isNewline }).count >= expectedCount
        {
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TransportPIDPollingError.pidFileNotReady(url.path)
}

private func waitForTransportPIDToExit(_ pid: pid_t, for duration: Duration) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
        if Darwin.kill(pid, 0) == -1, errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return Darwin.kill(pid, 0) == -1 && errno == ESRCH
}

private actor EnvironmentGate {
    private var environment: [String: String]?
    private var continuation: CheckedContinuation<[String: String], Never>?

    func wait() async -> [String: String] {
        if let environment { return environment }
        return await withCheckedContinuation { continuation = $0 }
    }

    func open(with environment: [String: String]) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: environment)
        } else {
            self.environment = environment
        }
    }
}

private enum TestStartFailure: Error {
    case childNotReady
    case injected
}

private final class OneShotStartFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var isPending = true

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isPending else { return false }
        isPending = false
        return true
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor EventCounter {
    private(set) var values: [Int] = []

    @discardableResult
    func record(_ value: Int) -> Int {
        values.append(value)
        return values.count
    }
}

private actor StringEventRecorder {
    private(set) var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }
}

private actor DeliveryOverlapRecorder {
    private var lineIsActive = false
    private(set) var terminationCount = 0
    private(set) var didOverlap = false

    func beginLine() {
        lineIsActive = true
    }

    func endLine() {
        lineIsActive = false
    }

    func recordTermination() {
        terminationCount += 1
        didOverlap = didOverlap || lineIsActive
    }
}
