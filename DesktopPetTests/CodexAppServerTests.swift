import XCTest
@testable import DesktopPet

final class CodexAppServerTests: XCTestCase {
    func testNullResultCompletesRequestAndKeepsConnectionUsable() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let interrupt = Task {
            try await server.interrupt(threadId: "thread-1", turnId: "turn-1")
        }
        let interruptValue = await outgoing.next()
        let interruptData = try XCTUnwrap(interruptValue)
        guard case let .request(interruptID, interruptMethod, _) = try RPCMessageCodec.decode(interruptData) else {
            return XCTFail("Expected interrupt request")
        }
        XCTAssertEqual(interruptMethod, "turn/interrupt")
        await transport.receive(try RPCWireEncoder.response(id: interruptID, result: .null))
        try await interrupt.value

        let nextInterrupt = Task {
            try await server.interrupt(threadId: "thread-1", turnId: "turn-2")
        }
        let nextValue = await outgoing.next()
        let nextData = try XCTUnwrap(nextValue)
        guard case let .request(nextID, nextMethod, _) = try RPCMessageCodec.decode(nextData) else {
            return XCTFail("Expected follow-up interrupt request")
        }
        XCTAssertEqual(nextMethod, "turn/interrupt")
        await transport.receive(try RPCWireEncoder.response(id: nextID, result: .object([:])))
        try await nextInterrupt.value
    }

    func testConnectUsesRealtimeInitializeOnlyForVerifiedRealtimeLaunch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)

        let connect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        let initialize = try RPCMessageCodec.decode(initializeData)
        guard case let .request(initializeID, method, params) = initialize else {
            return XCTFail("Expected initialize request")
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(params, CodexRequestFactory.initializeParams(realtimeEnabled: true))

        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.145.0"),
                ])
            )
        )

        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        let info = try await connect.value
        XCTAssertEqual(info.codexVersion, "0.145.0")
        XCTAssertEqual(info.codexHome, "/Users/test/.codex")
        XCTAssertNil(info.warning)
        XCTAssertEqual(info.liveVoiceAvailability, .available)
    }

    func testConnectKeepsVoiceUnavailableAfterTextOnlyLaunchEvenWithExactInitializedVersion() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .textOnly,
                preflight: .unsupported(version: "0.144.4")
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: "codex-app-server/0.145.0"
        )

        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .unsupportedCodexVersion(expected: "0.145.0", detected: "0.145.0")
            )
        )
    }

    func testConnectRejectsSuffixedInitializedVersionsForRealtimeLaunch() async throws {
        for version in ["0.145.0-alpha", "0.145.0-dev", "0.145.0+local"] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .realtimeV3,
                    preflight: .verified
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/\(version)",
                expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
            )

            XCTAssertEqual(info.codexVersion, version)
            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(
                    .launchVersionDisagreement(
                        expected: "0.145.0",
                        preflight: "0.145.0",
                        initialized: version
                    )
                )
            )
            XCTAssertNotNil(info.warning)
        }
    }

    func testConnectKeepsTextConnectionUsableForVerifiedLaunchAndInitializedMismatch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: "codex-app-server/0.144.4",
            expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )

        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .launchVersionDisagreement(
                    expected: "0.145.0",
                    preflight: "0.145.0",
                    initialized: "0.144.4"
                )
            )
        )
        XCTAssertNotNil(info.warning)
    }

    func testConnectRejectsMissingInitializedVersionForVerifiedRealtimeLaunch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: nil,
            expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )

        XCTAssertEqual(info.codexVersion, "unknown")
        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .launchVersionDisagreement(
                    expected: "0.145.0",
                    preflight: "0.145.0",
                    initialized: "unknown"
                )
            )
        )
        XCTAssertNotNil(info.warning)
    }

    func testConnectUsesTextCapabilitiesForFailedAndUnparseablePreflight() async throws {
        for preflight in [CodexVersionPreflight.unavailable, .unsupported(version: nil)] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .textOnly,
                    preflight: preflight
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/0.144.4",
                expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: false)
            )

            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(.versionCheckUnavailable(expected: "0.145.0"))
            )
        }
    }

    func testConnectWarnsWhenUnavailablePreflightDisagreesWithExactInitializedVersion() async throws {
        for preflight in [CodexVersionPreflight.unavailable, .unsupported(version: nil)] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .textOnly,
                    preflight: preflight
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/0.145.0"
            )

            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(.versionCheckUnavailable(expected: "0.145.0"))
            )
            XCTAssertNotNil(info.warning)
        }
    }

    func testRealtimeStartAndStopUseExactV3RequestsAndAcceptEmptyResponses() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let open = Task {
            try await server.openRealtime(
                threadID: "thread-voice",
                offerSDP: "v=0\r\no=desktop-pet",
                voice: .maple
            )
        }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, startParams) =
            try RPCMessageCodec.decode(startData)
        else {
            return XCTFail("Expected realtime start request")
        }
        XCTAssertEqual(startMethod, "thread/realtime/start")
        XCTAssertEqual(
            startParams,
            .object([
                "threadId": .string("thread-voice"),
                "version": .string("v3"),
                "outputModality": .string("audio"),
                "voice": .string("maple"),
                "transport": .object([
                    "type": .string("webrtc"),
                    "sdp": .string("v=0\r\no=desktop-pet"),
                ]),
            ])
        )
        await transport.receive(
            try RPCWireEncoder.response(id: startID, result: .object([:]))
        )
        let session = try await open.value
        try await session.waitUntilStarted()

        let stop = Task {
            try await session.admitStop()
        }
        let stopValue = await outgoing.next()
        let stopData = try XCTUnwrap(stopValue)
        guard case let .request(stopID, stopMethod, stopParams) =
            try RPCMessageCodec.decode(stopData)
        else {
            return XCTFail("Expected realtime stop request")
        }
        XCTAssertEqual(stopMethod, "thread/realtime/stop")
        XCTAssertEqual(stopParams, .object(["threadId": .string("thread-voice")]))
        await transport.receive(
            try RPCWireEncoder.response(id: stopID, result: .object([:]))
        )
        try await stop.value
        await server.disconnect()
    }

    func testRealtimeStartRejectsEveryResponseExceptExactEmptyObjectWithoutDisconnecting() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        for invalidResult in [
            JSONValue.array([]),
            .object(["accepted": .bool(true)]),
        ] {
            let open = Task {
                try await server.openRealtime(
                    threadID: "thread-invalid",
                    offerSDP: "offer",
                    voice: .cove
                )
            }
            let value = await outgoing.next()
            let data = try XCTUnwrap(value)
            guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
                return XCTFail("Expected realtime start request")
            }
            XCTAssertEqual(method, "thread/realtime/start")
            await transport.receive(
                try RPCWireEncoder.response(id: id, result: invalidResult)
            )
            let session = try await open.value
            do {
                try await session.waitUntilStarted()
                XCTFail("Expected invalid realtime start response")
            } catch let error as RealtimeRequestError {
                XCTAssertEqual(error, .invalidStartResponse)
            }
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testRealtimeStartTimeoutIsRequestLocalAndLeavesTextRequestsUsable() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(20)
        )
        let events = CodexEventRecorder()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let realtime = Task {
            let session = try await server.openRealtime(
                threadID: "thread-realtime",
                offerSDP: "offer",
                voice: .cove
            )
            try await session.waitUntilStarted()
        }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(_, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected realtime request")
        }
        XCTAssertEqual(method, "thread/realtime/start")

        do {
            try await realtime.value
            XCTFail("Expected realtime timeout")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(
                error,
                .requestTimedOut("thread/realtime/start")
            )
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testRealtimeStartWaiterCancellationDoesNotDiscardAdmittedRequest() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let open = Task {
            try await server.openRealtime(
                threadID: "thread-realtime",
                offerSDP: "offer",
                voice: .cove
            )
        }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected realtime request")
        }
        XCTAssertEqual(method, "thread/realtime/start")
        let session = try await open.value
        let waiter = Task {
            try await session.waitUntilStarted()
        }
        waiter.cancel()

        await transport.receive(
            try RPCWireEncoder.response(id: id, result: .object([:]))
        )
        try await waiter.value

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testRealtimeHandleWaitsForStartWriteAdmission() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(
            startInfo: Self.realtimeStartInfo,
            sendController: sendController
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        await sendController.suspendNextSend()
        let completion = CompletionState()
        let open = Task {
            let session = try await server.openRealtime(
                threadID: "thread-stalled",
                offerSDP: "offer",
                voice: .cove
            )
            await completion.markComplete()
            return session
        }
        let data = await sendController.waitForSuspendedData()
        guard case let .request(id, method, _) =
            try RPCMessageCodec.decode(data)
        else {
            return XCTFail("Expected suspended realtime start request")
        }
        XCTAssertEqual(method, "thread/realtime/start")
        let completedBeforeAdmission = await completion.isComplete
        XCTAssertFalse(completedBeforeAdmission)

        await sendController.resumeSuspendedSends()
        let session = try await open.value
        let completedAfterAdmission = await completion.isComplete
        XCTAssertTrue(completedAfterAdmission)
        await transport.receive(
            try RPCWireEncoder.response(id: id, result: .object([:]))
        )
        try await session.waitUntilStarted()
        await server.disconnect()
    }

    func testRealtimeWriteAdmissionTimeoutFencesConnectionEpoch() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(
            startInfo: Self.realtimeStartInfo,
            sendController: sendController
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(20)
        )
        let events = CodexEventRecorder()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await sendController.suspendNextSend()
        let openFinished = expectation(
            description: "stalled realtime admission finishes"
        )
        let open = Task {
            defer { openFinished.fulfill() }
            _ = try await server.openRealtime(
                threadID: "thread-stalled",
                offerSDP: "offer",
                voice: .cove
            )
        }
        let data = await sendController.waitForSuspendedData()
        guard case let .request(id, method, _) =
            try RPCMessageCodec.decode(data)
        else {
            return XCTFail("Expected suspended realtime Start")
        }
        XCTAssertEqual(method, "thread/realtime/start")

        await fulfillment(of: [openFinished], timeout: 0.2)
        await sendController.resumeSuspendedSends()
        do {
            _ = try await open.value
            XCTFail("Expected admission timeout to retire the connection")
            await server.disconnect()
            return
        } catch let error as CodexBridgeError {
            XCTAssertEqual(
                error,
                .transportClosed(
                    "Codex request 'thread/realtime/start' timed out."
                )
            )
        }

        guard case .disconnected = await events.next() else {
            return XCTFail("Expected timed-out admission to disconnect")
        }
        let stopCallCount = await transport.stopCallCount
        XCTAssertEqual(stopCallCount, 1)

        await transport.receive(
            try RPCWireEncoder.response(id: id, result: .object([:])),
            handlerAt: 0
        )
        do {
            _ = try await server.listModels()
            XCTFail("Expected retired epoch to remain disconnected")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .notConnected)
        }
    }


    func testEarlyServerRequestReplyCompletesBeforeInitializeAfterTransportStartReturns() async throws {
        let startController = TestStartController()
        await startController.suspendNextStart()
        let sendController = TestSendController()
        await sendController.suspendNextSend()
        let transport = TestRPCTransport(
            startController: startController,
            sendController: sendController
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let connect = Task { try await server.connect { _ in } }
        await startController.waitUntilStartIsSuspended()

        let earlyCallback = Task {
            await transport.receive(
                try! RPCWireEncoder.request(
                    id: .string("early-server-request"),
                    method: "future/request",
                    params: .object([:])
                )
            )
        }
        let suspendedReplyData = await sendController.waitForSuspendedData()
        guard case let .failure(suspendedReplyID, suspendedReplyError) =
            try RPCMessageCodec.decode(suspendedReplyData)
        else {
            return XCTFail("Expected the suspended method-not-supported reply")
        }
        XCTAssertEqual(suspendedReplyID, .string("early-server-request"))
        XCTAssertEqual(suspendedReplyError.code, -32601)

        await startController.releaseSuspendedStart()
        await sendController.resumeSuspendedSends()

        let completedReplyValue = await outgoing.next()
        let completedReplyData = try XCTUnwrap(completedReplyValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(completedReplyData),
            try RPCMessageCodec.decode(suspendedReplyData)
        )
        await earlyCallback.value

        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected initialize after the early reply")
        }
        XCTAssertEqual(initializeMethod, "initialize")
        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.144.4"),
                ])
            )
        )
        let initializedValue = await outgoing.next()
        XCTAssertEqual(
            try RPCMessageCodec.decode(try XCTUnwrap(initializedValue)),
            .notification(method: "initialized", params: .object([:]))
        )
        _ = try await connect.value
        await server.disconnect()
    }

    func testReconnectWaitsForOldWriterAndFencesItsQueuedBytesFromTheNewGeneration() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(
            startInfo: Self.realtimeStartInfo,
            sendController: sendController
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        await sendController.suspendNextSend(holdFailureAfterStop: true)
        let oldFirst = Task { try await server.listModels() }
        let suspendedData = await sendController.waitForSuspendedData()
        guard case let .request(_, oldFirstMethod, _) =
            try RPCMessageCodec.decode(suspendedData)
        else {
            return XCTFail("Expected stalled old-generation request")
        }
        XCTAssertEqual(oldFirstMethod, "model/list")
        let oldSecond = Task { try await server.startThread(cwd: "/tmp/old") }
        oldSecond.cancel()
        do {
            _ = try await oldSecond.value
            XCTFail("Expected queued old-generation cancellation")
        } catch is CancellationError {
        }

        let disconnectState = CompletionState()
        let disconnect = Task {
            await server.disconnect()
            await disconnectState.markComplete()
        }
        await sendController.waitUntilFailureIsHeld()
        let completedWhileWriterHeld = await disconnectState.isComplete
        XCTAssertFalse(completedWhileWriterHeld)
        await sendController.releaseHeldFailure()
        await disconnect.value
        let completedAfterWriterReleased = await disconnectState.isComplete
        XCTAssertTrue(completedAfterWriterReleased)

        await assertTransportClosed(oldFirst)

        let reconnect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, initializeParams) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected new-generation initialize")
        }
        XCTAssertEqual(initializeMethod, "initialize")
        XCTAssertEqual(
            initializeParams,
            CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: Self.realtimeInitializeResult
            )
        )
        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        _ = try await reconnect.value

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let attemptedMessages = await transport.attemptedMessages
        let attemptedMethods = attemptedMessages.map(\.methodName)
        XCTAssertEqual(
            attemptedMethods,
            [
                "initialize",
                "initialized",
                "model/list",
                "initialize",
                "initialized",
                "model/list",
            ]
        )
        await server.disconnect()
    }

    func testStartReturningAfterShutdownCannotInitializeOrPoisonTheReplacementConnection() async throws {
        let startController = TestStartController()
        await startController.suspendNextStart()
        let transport = TestRPCTransport(startController: startController)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let retiredConnectFinished = expectation(description: "retired connect finished")
        let retiredConnectState = CompletionState()
        let retiredConnect = Task {
            do {
                let info = try await server.connect { _ in }
                await retiredConnectState.markComplete()
                retiredConnectFinished.fulfill()
                return info
            } catch {
                await retiredConnectState.markComplete()
                retiredConnectFinished.fulfill()
                throw error
            }
        }
        await startController.waitUntilStartIsSuspended()

        await server.disconnect()

        let replacementConnect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected replacement initialize request")
        }
        XCTAssertEqual(initializeMethod, "initialize")
        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.144.4"),
                ])
            )
        )
        _ = await outgoing.next()
        _ = try await replacementConnect.value

        await startController.releaseSuspendedStart()
        await fulfillment(of: [retiredConnectFinished], timeout: 0.2)
        let retiredConnectCompleted = await retiredConnectState.isComplete
        if !retiredConnectCompleted {
            retiredConnect.cancel()
        }
        do {
            _ = try await retiredConnect.value
            XCTFail("Expected the retired startup to fail")
        } catch let error as CodexBridgeError {
            guard case .transportClosed = error else {
                return XCTFail("Expected transport-closed startup failure, got \(error)")
            }
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        await server.disconnect()
    }

    func testStaleTransportDataCallbackCannotPublishIntoAReplacementConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()
        await server.disconnect()

        let reconnect = Task {
            try await server.connect { await events.record($0) }
        }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected replacement initialize request")
        }
        XCTAssertEqual(initializeMethod, "initialize")
        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.144.4"),
                ])
            )
        )
        _ = await outgoing.next()
        _ = try await reconnect.value
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("stale"),
                ])
            ),
            handlerAt: 0
        )
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("current"),
                ])
            ),
            handlerAt: 1
        )

        let delivered = await events.next()
        XCTAssertEqual(delivered.deltaText, "current")
        await server.disconnect()
    }

    func testStaleTransportTerminationCallbackCannotShutDownAReplacementConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        await server.disconnect()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        await transport.terminate(
            exitCode: 9,
            stderr: "retired process",
            handlerAt: 0
        )

        do {
            _ = try await server.openRealtime(
                threadID: "thread",
                offerSDP: "offer",
                voice: .cove
            )
            XCTFail("Expected text-only realtime unavailability")
        } catch let error as RealtimeRequestError {
            XCTAssertEqual(error, .unavailable)
        }
        await server.disconnect()
    }

    func testRealtimeStartUnavailableDoesNotAllocateAnIDOrEnqueueAWrite() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        do {
            _ = try await server.openRealtime(
                threadID: "thread",
                offerSDP: "offer",
                voice: .cove
            )
            XCTFail("Expected unavailable realtime start")
        } catch let error as RealtimeRequestError {
            XCTAssertEqual(error, .unavailable)
        }

        let models = Task { try await server.listModels() }
        let value = await outgoing.next()
        let data = try XCTUnwrap(value)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(id, .integer(2))
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["data": .array([])])
            )
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])

        let turn = Task {
            try await server.startTurn(
                threadId: "thread-1",
                text: "Text still works",
                overrides: .inherited
            )
        }
        let turnValue = await outgoing.next()
        let turnData = try XCTUnwrap(turnValue)
        guard case let .request(turnID, turnMethod, _) =
            try RPCMessageCodec.decode(turnData)
        else {
            return XCTFail("Expected turn/start request")
        }
        XCTAssertEqual(turnMethod, "turn/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: turnID,
                result: .object([
                    "turn": .object(["id": .string("ordinary-turn")]),
                ])
            )
        )
        let receivedTurn = try await turn.value
        XCTAssertEqual(receivedTurn.id, "ordinary-turn")
        await server.disconnect()
    }

    func testRealtimeHandleAdmitsStopBehindStartBeforeStartResponse() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let open = Task {
            try await server.openRealtime(
                threadID: "thread",
                offerSDP: "offer",
                voice: .cove
            )
        }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        let session = try await open.value

        let stop = Task {
            try await session.admitStop()
        }
        let stopValue = await outgoing.next()
        let stopData = try XCTUnwrap(stopValue)

        guard
            case let .request(startID, startMethod, _) =
                try RPCMessageCodec.decode(startData),
            case let .request(stopID, stopMethod, _) =
                try RPCMessageCodec.decode(stopData)
        else {
            return XCTFail("Expected realtime Start and Stop requests")
        }
        XCTAssertEqual(
            [startMethod, stopMethod],
            ["thread/realtime/start", "thread/realtime/stop"]
        )

        try await stop.value
        await transport.receive(
            try RPCWireEncoder.response(id: startID, result: .object([:]))
        )
        try await session.waitUntilStarted()
        await transport.receive(
            try RPCWireEncoder.response(id: stopID, result: .object([:]))
        )
        await server.disconnect()
    }

    func testRealtimeHandleCannotStopAReplacementConnection() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let open = Task {
            try await server.openRealtime(
                threadID: "old-thread",
                offerSDP: "offer",
                voice: .cove
            )
        }
        let startValue = await outgoing.next()
        _ = try XCTUnwrap(startValue)
        let staleSession = try await open.value

        await server.disconnect()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let staleStop = Task {
            try await staleSession.admitStop()
        }
        await assertTransportClosed(staleStop)

        let attemptedMethods = await transport.attemptedMessages
            .map(\.methodName)
        XCTAssertFalse(
            attemptedMethods.contains("thread/realtime/stop")
        )
        await server.disconnect()
    }

    func testTransportCallbackWaitsForApplicationReduction() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let gate = AsyncEventGate()
        let completion = CompletionState()

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                if case .agentDelta = event {
                    await gate.wait()
                }
            }
        )

        let delivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
            await completion.markComplete()
        }
        await gate.waitUntilEntered()
        let completedWhileBlocked = await completion.isComplete
        XCTAssertFalse(completedWhileBlocked)

        await gate.open()
        await delivery.value
        let completedAfterOpening = await completion.isComplete
        XCTAssertTrue(completedAfterOpening)
        await server.disconnect()
    }


    func testShutdownDrainsOverlappingApplicationReductionsAndRejectsLateEvents() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let olderGate = AsyncEventGate()
        let newerGate = AsyncEventGate()
        let trace = ApplicationDeliveryTrace()
        let disconnectedEntered = expectation(
            description: "disconnected entered while older reduction was blocked"
        )
        disconnectedEntered.isInverted = true

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                switch event.deltaText {
                case "older":
                    await trace.record("older-entered")
                    await olderGate.wait()
                    await trace.record("older-completed")
                case "newer":
                    await trace.record("newer-entered")
                    await newerGate.wait()
                    await trace.record("newer-completed")
                case "late":
                    await trace.record("late-entered")
                default:
                    if case .disconnected = event {
                        await trace.record("disconnected")
                        disconnectedEntered.fulfill()
                    }
                }
            }
        )

        let olderDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("older-item"),
                        "delta": .string("older"),
                    ])
                )
            )
        }
        await olderGate.waitUntilEntered()

        let newerDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("newer-item"),
                        "delta": .string("newer"),
                    ])
                )
            )
        }
        await newerGate.waitUntilEntered()
        await newerGate.open()
        await newerDelivery.value

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await stopGate.waitUntilEntered()
        let lateDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("late-item"),
                        "delta": .string("late"),
                    ])
                ),
                handlerAt: 0
            )
        }
        await lateDelivery.value
        await stopGate.open()
        await fulfillment(of: [disconnectedEntered], timeout: 0.1)

        await olderGate.open()
        await olderDelivery.value
        await termination.value

        let entries = await trace.entries
        XCTAssertEqual(entries, [
            "older-entered",
            "newer-entered",
            "newer-completed",
            "older-completed",
            "disconnected",
        ])
    }

    func testReentrantDisconnectReturnsInsideTerminalHandler() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let handlerGate = AsyncEventGate()
        let disconnectReturned = expectation(
            description: "same-server reentrant disconnect returned"
        )

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                guard case .disconnected = event else { return }
                Task {
                    await server.disconnect()
                    disconnectReturned.fulfill()
                }
                await handlerGate.wait()
            }
        )

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await handlerGate.waitUntilEntered()
        await fulfillment(of: [disconnectReturned], timeout: 0.2)
        await handlerGate.open()
        await termination.value
    }

    func testCrossServerDisconnectWaitsForThatServersShutdown() async throws {
        let firstTransport = TestRPCTransport()
        let secondStopGate = AsyncStopGate()
        let secondTransport = TestRPCTransport(stopGate: secondStopGate)
        var firstOutgoing = firstTransport.outgoing.makeAsyncIterator()
        var secondOutgoing = secondTransport.outgoing.makeAsyncIterator()
        let firstServer = CodexAppServer(transport: firstTransport)
        let secondServer = CodexAppServer(transport: secondTransport)
        let disconnectReturned = expectation(
            description: "cross-server disconnect returned"
        )
        disconnectReturned.isInverted = true
        let handlerFinished = AsyncEventGate()

        try await completeHandshake(
            server: secondServer,
            transport: secondTransport,
            outgoing: &secondOutgoing
        )
        try await completeHandshake(
            server: firstServer,
            transport: firstTransport,
            outgoing: &firstOutgoing,
            eventHandler: { event in
                guard case .agentDelta = event else { return }
                await secondServer.disconnect()
                disconnectReturned.fulfill()
                await handlerFinished.signalEntry()
            }
        )

        let delivery = Task {
            await firstTransport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
        }
        await secondStopGate.waitUntilEntered()
        await fulfillment(of: [disconnectReturned], timeout: 0.1)

        await secondStopGate.open()
        await handlerFinished.waitUntilEntered()
        await delivery.value
        await firstServer.disconnect()
    }






    func testExplicitResumeLeavesUnavailableFallbackToTheCaller() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.resumeThread(
                threadId: "stale-thread",
                cwd: "/tmp/project"
            )
        }

        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, resumeMethod, resumeParams) = try RPCMessageCodec.decode(resumeData) else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(resumeMethod, "thread/resume")
        XCTAssertEqual(
            resumeParams,
            CodexRequestFactory.resumeThreadParams(
                threadID: "stale-thread",
                cwd: "/tmp/project"
            )
        )
        await transport.receive(
            try RPCWireEncoder.failure(
                id: resumeID,
                error: RPCError(code: -32600, message: "invalid resume request", data: nil)
            )
        )

        do {
            _ = try await resume.value
            XCTFail("Expected unavailable resume error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, -32600)
        }

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, startParams) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start request")
        }
        XCTAssertEqual(startMethod, "thread/start")
        XCTAssertEqual(startParams, CodexRequestFactory.startThreadParams(cwd: "/tmp/project"))
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: threadResult(id: "fresh-thread")
            )
        )

        let info = try await start.value
        XCTAssertEqual(info.id, "fresh-thread")
        XCTAssertEqual(info.cwd, "/tmp/project")
        XCTAssertEqual(info.model, "gpt-5-codex")
        XCTAssertEqual(info.sandbox, "workspace-write")
        XCTAssertEqual(info.approvalPolicy, "on-request")
    }

    func testStartRejectsMismatchedEffectiveCWDWithoutPublishingOrDisconnecting() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        guard case .connected = await events.next() else {
            return XCTFail("Expected connected event")
        }

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, method, params) =
            try RPCMessageCodec.decode(startData)
        else {
            return XCTFail("Expected thread/start request")
        }
        XCTAssertEqual(method, "thread/start")
        XCTAssertEqual(params, .object(["cwd": .string("/tmp/project")]))
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: threadResult(
                    id: "started-thread",
                    effectiveCWD: .string("/tmp/other")
                )
            )
        )

        do {
            _ = try await start.value
            XCTFail("Expected mismatched effective cwd to be rejected")
        } catch let error as CodexBridgeError {
            guard case .malformedResponse = error else {
                return XCTFail("Expected malformed response, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertTrue(publishedEvents.isEmpty)
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testStartUsesRequestedCWDFallbackWhenTopLevelCWDOmittedDespiteNestedMetadata() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, method, _) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start request")
        }
        XCTAssertEqual(method, "thread/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: threadResult(
                    id: "started-thread",
                    effectiveCWD: nil,
                    nestedCWD: "/tmp/other"
                )
            )
        )

        let info = try await start.value
        XCTAssertEqual(info.id, "started-thread")
        XCTAssertEqual(info.cwd, "/tmp/project")
        await server.disconnect()
    }

    func testStartRejectsPresentNonStringEffectiveCWDInsteadOfUsingFallback() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, method, _) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start request")
        }
        XCTAssertEqual(method, "thread/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: threadResult(
                    id: "started-thread",
                    effectiveCWD: .number(7)
                )
            )
        )

        do {
            _ = try await start.value
            XCTFail("Expected present non-string cwd to be rejected")
        } catch let error as CodexBridgeError {
            guard case .malformedResponse = error else {
                return XCTFail("Expected malformed response, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await server.disconnect()
    }

    func testResumeRejectsMismatchedThreadIdentityWithoutPublishingOrDisconnecting() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        guard case .connected = await events.next() else {
            return XCTFail("Expected connected event")
        }

        let resume = Task {
            try await server.resumeThread(
                threadId: "requested-thread",
                cwd: "/tmp/project"
            )
        }
        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, resumeMethod, resumeParams) =
            try RPCMessageCodec.decode(resumeData)
        else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(resumeMethod, "thread/resume")
        XCTAssertEqual(
            resumeParams,
            .object([
                "threadId": .string("requested-thread"),
                "cwd": .string("/tmp/project"),
            ])
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: resumeID,
                result: .object([
                    "thread": .object([
                        "id": .string("different-thread"),
                        "cwd": .string("/tmp/project"),
                        "name": .string("Different thread"),
                        "preview": .string("Different preview"),
                        "recencyAt": .number(1_700_000_000),
                        "updatedAt": .number(1_700_000_000),
                        "status": .object(["type": .string("active")]),
                        "turns": .array([
                            .object([
                                "id": .string("active-turn"),
                                "status": .string("inProgress"),
                            ]),
                        ]),
                    ]),
                    "cwd": .string("/tmp/project"),
                    "model": .string("gpt-5-codex"),
                    "modelProvider": .string("openai"),
                    "sandbox": .string("workspace-write"),
                    "approvalPolicy": .string("on-request"),
                    "approvalsReviewer": .string("user"),
                ])
            )
        )

        do {
            _ = try await resume.value
            XCTFail("Expected mismatched thread identity to be rejected")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(
                error,
                .malformedResponse(
                    "thread/resume returned an unexpected thread.id"
                )
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertTrue(publishedEvents.isEmpty)
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testResumeRejectsMismatchedEffectiveCWDWithoutPublishingOrDisconnecting() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        guard case .connected = await events.next() else {
            return XCTFail("Expected connected event")
        }

        let resume = Task {
            try await server.resumeThread(
                threadId: "resumed-thread",
                cwd: "/tmp/project"
            )
        }
        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, method, params) =
            try RPCMessageCodec.decode(resumeData)
        else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(method, "thread/resume")
        XCTAssertEqual(
            params,
            .object([
                "threadId": .string("resumed-thread"),
                "cwd": .string("/tmp/project"),
            ])
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: resumeID,
                result: threadResult(
                    id: "resumed-thread",
                    effectiveCWD: .string("/tmp/other")
                )
            )
        )

        do {
            _ = try await resume.value
            XCTFail("Expected mismatched effective cwd to be rejected")
        } catch let error as CodexBridgeError {
            guard case .malformedResponse = error else {
                return XCTFail("Expected malformed response, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertTrue(publishedEvents.isEmpty)
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testResumeRecoversOnlyTheActiveTailTurnIdentity() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.resumeThread(threadId: "resumed-thread", cwd: "/tmp/project")
        }
        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, _, _) = try RPCMessageCodec.decode(resumeData) else {
            return XCTFail("Expected thread/resume request")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: resumeID,
                result: .object([
                    "thread": .object([
                        "id": .string("resumed-thread"),
                        "preview": .string("Thread preview"),
                        "recencyAt": .number(1_700_000_000),
                        "status": .object(["type": .string("active")]),
                        "turns": .array([
                            .object([
                                "id": .string("stale-in-progress"),
                                "status": .string("inProgress"),
                            ]),
                            .object([
                                "id": .string("completed-turn"),
                                "status": .string("completed"),
                            ]),
                            .object([
                                "id": .string(" resumed-live-turn "),
                                "status": .string("inProgress"),
                            ]),
                        ]),
                    ]),
                ])
            )
        )
        let resumedInfo = try await resume.value
        XCTAssertEqual(resumedInfo.activeTurnID, " resumed-live-turn ")

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, _, _) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start request")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: .object([
                    "thread": .object([
                        "id": .string("fresh-thread"),
                        "preview": .string("Thread preview"),
                        "recencyAt": .number(1_700_000_000),
                        "status": .object(["type": .string("active")]),
                        "turns": .array([
                            .object([
                                "id": .string("fabricated-tail"),
                                "status": .string("inProgress"),
                            ]),
                        ]),
                    ]),
                ])
            )
        )
        let startedInfo = try await start.value
        XCTAssertNil(startedInfo.activeTurnID)

        let malformedResume = Task {
            try await server.resumeThread(threadId: "malformed-thread", cwd: "/tmp/project")
        }
        let malformedValue = await outgoing.next()
        let malformedData = try XCTUnwrap(malformedValue)
        guard case let .request(malformedID, _, _) = try RPCMessageCodec.decode(malformedData) else {
            return XCTFail("Expected thread/resume request")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: malformedID,
                result: .object([
                    "thread": .object([
                        "id": .string("malformed-thread"),
                        "preview": .string("Thread preview"),
                        "recencyAt": .number(1_700_000_000),
                        "status": .object(["type": .string("active")]),
                        "turns": .array([
                            .object([
                                "id": .string("nonblank-but-not-current"),
                                "status": .string("completed"),
                            ]),
                        ]),
                    ]),
                ])
            )
        )
        let malformedInfo = try await malformedResume.value
        XCTAssertNil(malformedInfo.activeTurnID)
        await server.disconnect()
    }

    func testListsExactRecentThreadsAndParsesSummaryMetadata() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task {
            try await server.listRecentThreads(cwd: "/tmp/project", limit: 10)
        }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, params) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected thread/list request")
        }
        XCTAssertEqual(method, "thread/list")
        XCTAssertEqual(params, CodexRequestFactory.listThreadsParams(cwd: "/tmp/project", limit: 10))

        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object([
                    "data": .array([
                        threadObject(
                            id: "thread-1",
                            name: "Parser cleanup",
                            preview: "Simplify the parser",
                            recencyAt: 1_700_000_000
                        ),
                        threadObject(
                            id: "foreign",
                            cwd: "/tmp/other",
                            preview: "Ignore me",
                            recencyAt: 1_800_000_000
                        ),
                    ]),
                    "nextCursor": .null,
                ])
            )
        )

        let summaries = try await listing.value
        XCTAssertEqual(
            summaries,
            [
                ThreadSummary(
                    id: "thread-1",
                    name: "Parser cleanup",
                    preview: "Simplify the parser",
                    cwd: "/tmp/project",
                    recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
                ),
            ]
        )
        await server.disconnect()
    }

    func testListsAllVisibleModelPages() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task { try await server.listModels() }
        let firstValue = await outgoing.next()
        let firstData = try XCTUnwrap(firstValue)
        guard case let .request(firstID, firstMethod, firstParams) = try RPCMessageCodec.decode(firstData) else {
            return XCTFail("Expected first model/list request")
        }
        XCTAssertEqual(firstMethod, "model/list")
        XCTAssertEqual(firstParams, CodexRequestFactory.listModelsParams(cursor: nil))
        await transport.receive(
            try RPCWireEncoder.response(
                id: firstID,
                result: .object([
                    "data": .array([modelObject(id: "default", model: "gpt-5.2-codex", isDefault: true)]),
                    "nextCursor": .string("page-2"),
                ])
            )
        )

        let secondValue = await outgoing.next()
        let secondData = try XCTUnwrap(secondValue)
        guard case let .request(secondID, secondMethod, secondParams) = try RPCMessageCodec.decode(secondData) else {
            return XCTFail("Expected second model/list request")
        }
        XCTAssertEqual(secondMethod, "model/list")
        XCTAssertEqual(secondParams, CodexRequestFactory.listModelsParams(cursor: "page-2"))
        await transport.receive(
            try RPCWireEncoder.response(
                id: secondID,
                result: .object([
                    "data": .array([modelObject(id: "mini", model: "gpt-5.2-codex-mini", isDefault: false)]),
                    "nextCursor": .null,
                ])
            )
        )

        let models = try await listing.value
        XCTAssertEqual(
            models,
            [
                ModelOption(
                    id: "default",
                    model: "gpt-5.2-codex",
                    displayName: "gpt-5.2-codex",
                    description: "Model gpt-5.2-codex",
                    isDefault: true
                ),
                ModelOption(
                    id: "mini",
                    model: "gpt-5.2-codex-mini",
                    displayName: "gpt-5.2-codex-mini",
                    description: "Model gpt-5.2-codex-mini",
                    isDefault: false
                ),
            ]
        )
        await server.disconnect()
    }

    func testRepeatedModelCursorFailsWithoutCorruptingConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task { try await server.listModels() }
        for _ in 0..<2 {
            let requestValue = await outgoing.next()
            let requestData = try XCTUnwrap(requestValue)
            guard case let .request(id, _, _) = try RPCMessageCodec.decode(requestData) else {
                return XCTFail("Expected model/list request")
            }
            await transport.receive(
                try RPCWireEncoder.response(
                    id: id,
                    result: .object([
                        "data": .array([]),
                        "nextCursor": .string("loop"),
                    ])
                )
            )
        }

        do {
            _ = try await listing.value
            XCTFail("Expected repeated cursor failure")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .repeatedCursor(method: "model/list", cursor: "loop"))
        }

        let turn = Task {
            try await server.startTurn(
                threadId: "thread",
                text: "still connected",
                overrides: .inherited
            )
        }
        let turnValue = await outgoing.next()
        let turnData = try XCTUnwrap(turnValue)
        guard case let .request(turnID, method, _) = try RPCMessageCodec.decode(turnData) else {
            return XCTFail("Expected turn/start after discovery failure")
        }
        XCTAssertEqual(method, "turn/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: turnID,
                result: .object(["turn": .object(["id": .string("turn-1")])])
            )
        )
        let turnInfo = try await turn.value
        XCTAssertEqual(turnInfo.id, "turn-1")
        await server.disconnect()
    }

    func testExplicitThreadTurnAndUnsubscribeAPIsUseTypedRequests() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, _) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start")
        }
        XCTAssertEqual(startMethod, "thread/start")
        await transport.receive(try RPCWireEncoder.response(id: startID, result: threadResult(id: "thread-1")))
        let info = try await start.value
        XCTAssertEqual(info.effectiveReviewer, .user)

        let steer = Task {
            try await server.steerTurn(
                threadId: "thread-1",
                expectedTurnId: "turn-1",
                text: "Narrow the scope"
            )
        }
        let steerValue = await outgoing.next()
        let steerData = try XCTUnwrap(steerValue)
        guard case let .request(steerID, steerMethod, steerParams) = try RPCMessageCodec.decode(steerData) else {
            return XCTFail("Expected turn/steer")
        }
        XCTAssertEqual(steerMethod, "turn/steer")
        XCTAssertEqual(
            steerParams,
            CodexRequestFactory.steerTurnParams(
                threadID: "thread-1",
                expectedTurnID: "turn-1",
                text: "Narrow the scope"
            )
        )
        await transport.receive(
            try RPCWireEncoder.response(id: steerID, result: .object(["turnId": .string("turn-1")]))
        )
        try await steer.value

        let unsubscribe = Task { try await server.unsubscribeThread(threadId: "thread-1") }
        let unsubscribeValue = await outgoing.next()
        let unsubscribeData = try XCTUnwrap(unsubscribeValue)
        guard case let .request(unsubscribeID, unsubscribeMethod, _) = try RPCMessageCodec.decode(unsubscribeData) else {
            return XCTFail("Expected thread/unsubscribe")
        }
        XCTAssertEqual(unsubscribeMethod, "thread/unsubscribe")
        await transport.receive(try RPCWireEncoder.response(id: unsubscribeID, result: .object([:])))
        try await unsubscribe.value
        await server.disconnect()
    }

    func testResumeDoesNotFallBackForOtherServerErrors() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.resumeThread(
                threadId: "unavailable-thread",
                cwd: "/tmp/project"
            )
        }
        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, method, _) = try RPCMessageCodec.decode(resumeData) else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(method, "thread/resume")
        await transport.receive(
            try RPCWireEncoder.failure(
                id: resumeID,
                error: RPCError(code: -32000, message: "backend unavailable", data: nil)
            )
        )

        do {
            _ = try await resume.value
            XCTFail("Expected resume error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, -32000)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await server.disconnect()
    }

    func testResumeTimeoutIsPropagatedWithoutFallback() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.resumeThread(
                threadId: "slow-thread",
                cwd: "/tmp/project"
            )
        }
        _ = await outgoing.next()

        do {
            _ = try await resume.value
            XCTFail("Expected resume timeout")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .requestTimedOut("thread/resume"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testResponsesAreCorrelatedWhenTheyArriveOutOfOrder() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let first = Task {
            try await server.startTurn(threadId: "thread-a", text: "A", overrides: .inherited)
        }
        let firstValue = await outgoing.next()
        let firstRequest = try XCTUnwrap(firstValue)
        let second = Task {
            try await server.startTurn(threadId: "thread-b", text: "B", overrides: .inherited)
        }
        let secondValue = await outgoing.next()
        let secondRequest = try XCTUnwrap(secondValue)

        guard
            case let .request(firstID, _, _) = try RPCMessageCodec.decode(firstRequest),
            case let .request(secondID, _, _) = try RPCMessageCodec.decode(secondRequest)
        else { return XCTFail("Expected two requests") }

        await transport.receive(
            try RPCWireEncoder.response(
                id: secondID,
                result: .object(["turn": .object(["id": .string("turn-b")])])
            )
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: firstID,
                result: .object(["turn": .object(["id": .string("turn-a")])])
            )
        )

        let firstInfo = try await first.value
        let secondInfo = try await second.value
        XCTAssertEqual(firstInfo.id, "turn-a")
        XCTAssertEqual(secondInfo.id, "turn-b")
    }

    func testUnknownServerRequestGetsMethodNotSupportedAndCompatibilityEvent() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("future-1"),
                method: "future/request",
                params: .object(["new": .bool(true)])
            )
        )

        let failureData = await outgoing.next()
        guard let failureData else { return XCTFail("Expected method-not-supported response") }
        guard case let .failure(id, error) = try RPCMessageCodec.decode(failureData) else {
            return XCTFail("Expected JSON-RPC failure")
        }
        XCTAssertEqual(id, .string("future-1"))
        XCTAssertEqual(error.code, -32601)

        let compatibility = await events.next()
        XCTAssertEqual(
            compatibility,
            .compatibilityError(
                threadId: nil,
                turnId: nil,
                message: "Unsupported app-server request 'future/request' from Codex 0.144.4."
            )
        )
    }

    func testInvalidKnownServerRequestGetsInvalidParamsWithoutCreatingCard() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("invalid-approval"),
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1),
                    "cwd": .string("/tmp"),
                    "reason": .string("No command context"),
                ])
            )
        )

        let failureValue = await outgoing.next()
        let failureData = try XCTUnwrap(failureValue)
        guard case let .failure(id, error) = try RPCMessageCodec.decode(failureData) else {
            return XCTFail("Expected invalid-params response")
        }
        XCTAssertEqual(id, .string("invalid-approval"))
        XCTAssertEqual(error.code, -32602)
        guard case let .compatibilityError(threadID, turnID, message) = await events.next() else {
            return XCTFail("Expected compatibility error instead of a request card")
        }
        XCTAssertEqual(threadID, "thread")
        XCTAssertEqual(turnID, "turn")
        XCTAssertTrue(message.contains("item/commandExecution/requestApproval"))

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("valid-approval"),
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(2),
                    "command": .string("git status"),
                    "cwd": .string("/tmp"),
                ])
            )
        )
        guard case let .pendingRequest(request) = await events.next() else {
            return XCTFail("Expected connection to remain usable")
        }
        XCTAssertEqual(request.id, .string("valid-approval"))
        await server.disconnect()
    }

    func testChildExitFailsPendingRequestAndPublishesDisconnected() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let turn = Task {
            try await server.startTurn(
                threadId: "thread-1",
                text: "hello",
                overrides: .inherited
            )
        }
        _ = await outgoing.next()
        await transport.terminate(exitCode: 9, stderr: "bounded diagnostic")

        do {
            _ = try await turn.value
            XCTFail("Expected pending turn request to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("status 9"))
        }
        let disconnected = await events.next()
        guard case let .disconnected(message) = disconnected else {
            return XCTFail("Expected disconnected event")
        }
        XCTAssertTrue(message.contains("bounded diagnostic"))
    }

    func testRequestTimeoutFailsAndDisconnects() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let turn = Task {
            try await server.startTurn(threadId: "thread", text: "hello", overrides: .inherited)
        }
        _ = await outgoing.next()

        do {
            _ = try await turn.value
            XCTFail("Expected timeout")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .requestTimedOut("turn/start"))
        }
        guard case .disconnected = await events.next() else {
            return XCTFail("Expected timeout to disconnect the uncertain session")
        }
        let stopCallCount = await transport.stopCallCount
        XCTAssertEqual(stopCallCount, 1)
    }

    func testCancellingQueuedOrdinaryRequestPreventsGhostSend() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(sendController: sendController)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(1)
        )
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        await sendController.suspendNextSend()
        let blocker = Task { try await server.listModels() }
        let suspendedData = await sendController.waitForSuspendedData()
        guard case let .request(blockerID, blockerMethod, _) =
            try RPCMessageCodec.decode(suspendedData)
        else {
            return XCTFail("Expected suspended model/list request")
        }
        guard case let .integer(blockerIntegerID) = blockerID else {
            return XCTFail("Expected integer blocker request ID")
        }
        XCTAssertEqual(blockerMethod, "model/list")

        let requestStarted = expectation(description: "queued request task started")
        let cancelledTurn = Task {
            requestStarted.fulfill()
            return try await server.startTurn(
                threadId: "thread",
                text: "must never be sent",
                overrides: .inherited
            )
        }
        await fulfillment(of: [requestStarted], timeout: 0.2)
        await Task.yield()
        cancelledTurn.cancel()
        do {
            _ = try await cancelledTurn.value
            XCTFail("Expected queued turn cancellation")
        } catch is CancellationError {
        }

        await sendController.resumeSuspendedSends()
        let blockerValue = await outgoing.next()
        let blockerData = try XCTUnwrap(blockerValue)
        XCTAssertEqual(blockerData, suspendedData)
        await transport.receive(
            try RPCWireEncoder.response(
                id: blockerID,
                result: .object(["data": .array([])])
            )
        )
        let blockerModels = try await blocker.value
        XCTAssertEqual(blockerModels, [])

        let probe = Task { try await server.listModels() }
        var outgoingMethods = [blockerMethod]
        var probeID: RPCID?
        for _ in 0..<2 where probeID == nil {
            let value = await outgoing.next()
            let data = try XCTUnwrap(value)
            guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
                return XCTFail("Expected ordinary request after suspended writer resumed")
            }
            outgoingMethods.append(method)
            if method == "model/list" {
                probeID = id
            }
        }
        let receivedProbeID = try XCTUnwrap(probeID)
        XCTAssertEqual(receivedProbeID, .integer(blockerIntegerID + 2))
        await transport.receive(
            try RPCWireEncoder.response(
                id: receivedProbeID,
                result: .object(["data": .array([])])
            )
        )
        let probeModels = try await probe.value
        XCTAssertEqual(probeModels, [])

        let attemptedMessages = await transport.attemptedMessages
        XCTAssertEqual(
            attemptedMessages.map(\.methodName),
            ["initialize", "initialized", "model/list", "model/list"]
        )
        XCTAssertEqual(outgoingMethods, ["model/list", "model/list"])
        let stopCallCount = await transport.stopCallCount
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testCancellingInFlightOrdinaryRequestPreservesSingleAdmittedWrite() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(sendController: sendController)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(1)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        await sendController.suspendNextSend()
        let cancelledTurn = Task {
            try await server.startTurn(
                threadId: "thread",
                text: "cancel me",
                overrides: .inherited
            )
        }
        let suspendedData = await sendController.waitForSuspendedData()
        guard case let .request(cancelledID, cancelledMethod, _) =
            try RPCMessageCodec.decode(suspendedData)
        else {
            return XCTFail("Expected suspended turn/start")
        }
        XCTAssertEqual(cancelledMethod, "turn/start")

        cancelledTurn.cancel()
        do {
            _ = try await cancelledTurn.value
            XCTFail("Expected in-flight cancellation")
        } catch is CancellationError {
        }

        await sendController.resumeSuspendedSends()
        let admittedValue = await outgoing.next()
        let admittedData = try XCTUnwrap(admittedValue)
        XCTAssertEqual(admittedData, suspendedData)
        await transport.receive(
            try RPCWireEncoder.response(
                id: cancelledID,
                result: .object(["turn": .object(["id": .string("late")])])
            )
        )

        let probe = Task { try await server.listModels() }
        var outgoingMethods = [cancelledMethod]
        var probeID: RPCID?
        for _ in 0..<2 where probeID == nil {
            let value = await outgoing.next()
            let data = try XCTUnwrap(value)
            guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
                return XCTFail("Expected ordinary probe after canceled in-flight write")
            }
            outgoingMethods.append(method)
            if method == "model/list" {
                probeID = id
            }
        }
        let receivedProbeID = try XCTUnwrap(probeID)
        await transport.receive(
            try RPCWireEncoder.response(
                id: receivedProbeID,
                result: .object(["data": .array([])])
            )
        )
        let probeModels = try await probe.value
        XCTAssertEqual(probeModels, [])

        let attemptedMessages = await transport.attemptedMessages
        XCTAssertEqual(
            attemptedMessages.map(\.methodName),
            ["initialize", "initialized", "turn/start", "model/list"]
        )
        XCTAssertEqual(
            attemptedMessages.filter { message in
                guard case let .request(id, _, _) = message else { return false }
                return id == cancelledID
            }.count,
            1
        )
        XCTAssertEqual(outgoingMethods, ["turn/start", "model/list"])
        let stopCallCount = await transport.stopCallCount
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testMalformedMessageFailsPendingRequestAndDisconnects() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(1)
        )
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let turn = Task {
            try await server.startTurn(threadId: "thread", text: "hello", overrides: .inherited)
        }
        _ = await outgoing.next()
        await transport.receive(Data("not-json".utf8))

        do {
            _ = try await turn.value
            XCTFail("Expected malformed transport to fail pending work")
        } catch let error as CodexBridgeError {
            guard case let .transportClosed(message) = error else {
                return XCTFail("Expected transport-closed error")
            }
            XCTAssertTrue(message.contains("Malformed app-server message"))
        }
        guard case let .disconnected(message) = await events.next() else {
            return XCTFail("Expected malformed transport to disconnect")
        }
        XCTAssertTrue(message.contains("Malformed app-server message"))
    }

    func testMalformedKnownNotificationDisconnectsWhileUnknownNotificationIsIgnored() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "future/notification",
                params: .object(["ignored": .bool(true)])
            )
        )
        let ignoredEvents = await events.values
        XCTAssertTrue(ignoredEvents.isEmpty)

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "turn/started",
                params: .object([:])
            )
        )
        guard case let .disconnected(message) = await events.next() else {
            return XCTFail("Expected malformed known notification to disconnect")
        }
        XCTAssertTrue(message.contains("Malformed app-server message"))
    }

    func testMalformedRealtimeNotificationPublishesLocalErrorAndKeepsConnectionUsable() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "thread/realtime/sdp",
                params: .object([
                    "threadId": .string("thread-1"),
                    "sdp": .string(String(repeating: "a", count: RealtimeLimits.sdpBytes + 1)),
                ])
            )
        )
        guard case let .realtimeProtocolError(threadID, message) = await events.next() else {
            return XCTFail("Expected local realtime protocol error")
        }
        XCTAssertEqual(threadID, "thread-1")
        XCTAssertTrue(message.contains("thread/realtime/sdp"))

        let models = Task { try await server.listModels() }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(id: id, result: .object(["data": .array([])]))
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])
        await server.disconnect()
    }

    func testEventsAreIgnoredOnceShutdownBegins() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let disconnect = Task { await server.disconnect() }
        await stopGate.waitUntilEntered()
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object(["delta": .string("late")])
            )
        )

        let lateEvents = await events.values
        XCTAssertFalse(
            lateEvents.contains(
                .agentDelta(
                    threadId: "thread",
                    turnId: "turn",
                    itemId: "item",
                    delta: "late"
                )
            )
        )

        await stopGate.open()
        await disconnect.value
    }

    func testEventStreamPreservesLargeOrderedBurst() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )

        for index in 0..<750 {
            await transport.receive(
                try RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("\(index)"),
                    ])
                )
            )
        }
        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("barrier"),
                method: "future/barrier",
                params: .object([:])
            )
        )
        let barrierValue = await outgoing.next()
        let barrierData = try XCTUnwrap(barrierValue)
        guard case let .failure(id, _) = try RPCMessageCodec.decode(barrierData) else {
            return XCTFail("Expected barrier response")
        }
        XCTAssertEqual(id, .string("barrier"))

        var recordedEvents: [CodexEvent] = []
        for _ in 0..<752 {
            recordedEvents.append(await events.next())
        }
        let deltas = recordedEvents.compactMap { event -> String? in
            guard case let .agentDelta(_, _, _, delta) = event else { return nil }
            return delta
        }
        await server.disconnect()
        XCTAssertEqual(deltas, (0..<750).map(String.init))
    }

    private static let realtimeStartInfo = RPCTransportStartInfo(
        launchMode: .realtimeV3,
        preflight: .verified
    )

    private static let realtimeInitializeResult = JSONValue.object([
        "codexHome": .string("/Users/test/.codex"),
        "platformFamily": .string("unix"),
        "platformOs": .string("macos"),
        "userAgent": .string("codex-app-server/0.145.0"),
    ])

    private func completeRealtimeHandshake(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator,
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void = { _ in }
    ) async throws {
        let connect = Task { try await server.connect(eventHandler: eventHandler) }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(id, method, params) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected initialize request")
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(
            params,
            CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: Self.realtimeInitializeResult
            )
        )
        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        let info = try await connect.value
        XCTAssertEqual(info.liveVoiceAvailability, .available)
    }

    private func assertModelListStillWorks(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator
    ) async throws {
        let models = Task { try await server.listModels() }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["data": .array([])])
            )
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])
    }

    private func assertTransportClosed<Success>(
        _ task: Task<Success, any Error>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await task.value
            XCTFail("Expected old-generation request to close", file: file, line: line)
        } catch let error as CodexBridgeError {
            guard case .transportClosed = error else {
                return XCTFail(
                    "Expected transport-closed failure, got \(error)",
                    file: file,
                    line: line
                )
            }
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    private func connect(
        transport: TestRPCTransport,
        initializedUserAgent: String?,
        expectedInitializeParams: JSONValue? = nil
    ) async throws -> ConnectionInfo {
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let connection = Task { try await server.connect { _ in } }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, params) = try RPCMessageCodec.decode(requestData) else {
            XCTFail("Expected initialize request")
            throw NSError(domain: "CodexAppServerTests", code: 1)
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(
            params,
            expectedInitializeParams ?? CodexRequestFactory.initializeParams(realtimeEnabled: false)
        )
        var initializeResult: [String: JSONValue] = [:]
        if let initializedUserAgent {
            initializeResult["userAgent"] = .string(initializedUserAgent)
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(initializeResult)
            )
        )
        _ = await outgoing.next()
        return try await connection.value
    }

    private func completeHandshake(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator,
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void = { _ in }
    ) async throws {
        let connect = Task { try await server.connect(eventHandler: eventHandler) }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(id, _, _) = try RPCMessageCodec.decode(initializeData) else {
            return XCTFail("Expected initialize request")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.144.4"),
                ])
            )
        )
        _ = await outgoing.next()
        _ = try await connect.value
    }

    private func threadResult(
        id: String,
        effectiveCWD: JSONValue? = .string("/tmp/project"),
        nestedCWD: String = "/tmp/project"
    ) -> JSONValue {
        var result: [String: JSONValue] = [
            "thread": threadObject(
                id: id,
                cwd: nestedCWD,
                name: "Thread name",
                preview: "Thread preview",
                recencyAt: 1_700_000_000
            ),
            "model": .string("gpt-5-codex"),
            "modelProvider": .string("openai"),
            "sandbox": .string("workspace-write"),
            "approvalPolicy": .string("on-request"),
            "approvalsReviewer": .string("user"),
        ]
        if let effectiveCWD {
            result["cwd"] = effectiveCWD
        }
        return .object(result)
    }

    private func threadObject(
        id: String,
        cwd: String = "/tmp/project",
        name: String? = nil,
        preview: String,
        recencyAt: Int64
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "cwd": .string(cwd),
            "preview": .string(preview),
            "recencyAt": .number(Double(recencyAt)),
            "updatedAt": .number(Double(recencyAt)),
            "status": .object(["type": .string("idle")]),
        ]
        object["name"] = name.map(JSONValue.string) ?? .null
        return .object(object)
    }

    private func modelObject(id: String, model: String, isDefault: Bool) -> JSONValue {
        .object([
            "id": .string(id),
            "model": .string(model),
            "displayName": .string(model),
            "description": .string("Model \(model)"),
            "isDefault": .bool(isDefault),
        ])
    }
}

private extension CodexEvent {
    var isDisconnected: Bool {
        if case .disconnected = self { return true }
        return false
    }

    var deltaText: String? {
        guard case let .agentDelta(_, _, _, delta) = self else { return nil }
        return delta
    }
}

private extension RPCMessage {
    var methodName: String {
        switch self {
        case let .request(_, method, _), let .notification(method, _):
            method
        case .response:
            "response"
        case .failure:
            "failure"
        }
    }
}

private actor TestRPCTransport: RPCTransport {
    nonisolated let outgoing: AsyncStream<Data>

    private let outgoingContinuation: AsyncStream<Data>.Continuation
    private let stopGate: AsyncStopGate?
    private let startInfo: RPCTransportStartInfo
    private let startController: TestStartController?
    private let sendController: TestSendController?
    private let attemptedMessageObserver: (@Sendable (RPCMessage) -> Void)?
    private var eventHandler: (@Sendable (RPCTransportEvent) async -> Void)?
    private var eventHandlers: [(@Sendable (RPCTransportEvent) async -> Void)] = []
    private(set) var attemptedMessages: [RPCMessage] = []
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(
        stopGate: AsyncStopGate? = nil,
        startInfo: RPCTransportStartInfo = RPCTransportStartInfo(
            launchMode: .textOnly,
            preflight: .unsupported(version: "test")
        ),
        startController: TestStartController? = nil,
        sendController: TestSendController? = nil,
        attemptedMessageObserver: (@Sendable (RPCMessage) -> Void)? = nil
    ) {
        self.stopGate = stopGate
        self.startInfo = startInfo
        self.startController = startController
        self.sendController = sendController
        self.attemptedMessageObserver = attemptedMessageObserver
        var outgoingContinuation: AsyncStream<Data>.Continuation!
        outgoing = AsyncStream { outgoingContinuation = $0 }
        self.outgoingContinuation = outgoingContinuation
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        startCallCount += 1
        self.eventHandler = eventHandler
        eventHandlers.append(eventHandler)
        await startController?.waitBeforeReturning()
        return startInfo
    }

    func send(_ data: Data) async throws {
        if let message = try? RPCMessageCodec.decode(data) {
            attemptedMessages.append(message)
            attemptedMessageObserver?(message)
        }
        try await sendController?.waitBeforeSending(data)
        outgoingContinuation.yield(data)
    }

    func stop() async {
        stopCallCount += 1
        await sendController?.failSuspendedSends()
        await stopGate?.stop()
        eventHandler = nil
    }

    func receive(_ data: Data) async {
        await eventHandler?(.line(data))
    }

    func receive(_ data: Data, handlerAt index: Int) async {
        await eventHandlers[index](.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) async {
        await eventHandler?(.terminated(exitCode: exitCode, stderrTail: stderr))
    }

    func terminate(exitCode: Int32, stderr: String, handlerAt index: Int) async {
        await eventHandlers[index](
            .terminated(exitCode: exitCode, stderrTail: stderr)
        )
    }
}

private enum TestRPCTransportError: Error {
    case stopped
}

private actor TestStartController {
    private var shouldSuspendNextStart = false
    private var isStartSuspended = false
    private var suspensionContinuation: CheckedContinuation<Void, Never>?
    private var startSuspendedWaiters: [CheckedContinuation<Void, Never>] = []

    func suspendNextStart() {
        shouldSuspendNextStart = true
    }

    func waitBeforeReturning() async {
        guard shouldSuspendNextStart else { return }
        shouldSuspendNextStart = false
        isStartSuspended = true
        let waiters = startSuspendedWaiters
        startSuspendedWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        await withCheckedContinuation { suspensionContinuation = $0 }
    }

    func waitUntilStartIsSuspended() async {
        guard !isStartSuspended else { return }
        await withCheckedContinuation { startSuspendedWaiters.append($0) }
    }

    func releaseSuspendedStart() {
        isStartSuspended = false
        suspensionContinuation?.resume()
        suspensionContinuation = nil
    }
}

private actor TestSendController {
    private var sendsToSuspend = 0
    private var holdNextFailure = false
    private var suspended: [CheckedContinuation<Void, any Error>] = []
    private var latestSuspendedData: Data?
    private var suspendedDataWaiters: [CheckedContinuation<Data, Never>] = []
    private var failureIsHeld = false
    private var failureHeldWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseHeldFailureWaiters: [CheckedContinuation<Void, Never>] = []
    private var heldFailureIsReleased = true

    var suspendedSendCount: Int { suspended.count }

    func suspendNextSend(holdFailureAfterStop: Bool = false) {
        sendsToSuspend += 1
        holdNextFailure = holdFailureAfterStop
        if holdFailureAfterStop {
            heldFailureIsReleased = false
        }
    }

    func waitBeforeSending(_ data: Data) async throws {
        guard sendsToSuspend > 0 else { return }
        sendsToSuspend -= 1
        let shouldHoldFailure = holdNextFailure
        holdNextFailure = false
        latestSuspendedData = data
        let dataWaiters = suspendedDataWaiters
        suspendedDataWaiters.removeAll()
        for waiter in dataWaiters {
            waiter.resume(returning: data)
        }

        do {
            try await withCheckedThrowingContinuation { continuation in
                suspended.append(continuation)
            }
        } catch {
            if shouldHoldFailure, !heldFailureIsReleased {
                failureIsHeld = true
                let heldWaiters = failureHeldWaiters
                failureHeldWaiters.removeAll()
                for waiter in heldWaiters {
                    waiter.resume()
                }
                await withCheckedContinuation { continuation in
                    releaseHeldFailureWaiters.append(continuation)
                }
            }
            throw error
        }
    }

    func waitForSuspendedData() async -> Data {
        if let latestSuspendedData {
            return latestSuspendedData
        }
        return await withCheckedContinuation { continuation in
            suspendedDataWaiters.append(continuation)
        }
    }

    func failSuspendedSends() {
        let continuations = suspended
        suspended.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: TestRPCTransportError.stopped)
        }
    }

    func resumeSuspendedSends() {
        let continuations = suspended
        suspended.removeAll()
        for continuation in continuations {
            continuation.resume(returning: ())
        }
    }

    func waitUntilFailureIsHeld() async {
        guard !failureIsHeld else { return }
        await withCheckedContinuation { continuation in
            failureHeldWaiters.append(continuation)
        }
    }

    func releaseHeldFailure() {
        heldFailureIsReleased = true
        let waiters = releaseHeldFailureWaiters
        releaseHeldFailureWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor CompletionState {
    private(set) var isComplete = false

    func markComplete() {
        isComplete = true
    }
}

private actor ApplicationDeliveryTrace {
    private(set) var entries: [String] = []
    private(set) var disconnectedCount = 0

    func record(_ entry: String) {
        entries.append(entry)
        if entry == "disconnected" {
            disconnectedCount += 1
        }
    }
}

private actor AsyncEventGate {
    private var isEntered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !isEntered else { return }
        await withCheckedContinuation { continuation in
            entryWaiters.append(continuation)
        }
    }

    func wait() async {
        signalEntry()
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func signalEntry() {
        isEntered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor AsyncStopGate {
    private var isEntered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopContinuation: CheckedContinuation<Void, Never>?

    func stop() async {
        isEntered = true
        entryWaiters.forEach { $0.resume() }
        entryWaiters.removeAll()
        guard !isOpen else { return }
        await withCheckedContinuation { stopContinuation = $0 }
    }

    func waitUntilEntered() async {
        guard !isEntered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func open() {
        isOpen = true
        stopContinuation?.resume()
        stopContinuation = nil
    }
}

private actor CodexEventRecorder {
    private var buffered: [CodexEvent] = []
    private var waiters: [CheckedContinuation<CodexEvent, Never>] = []

    var values: [CodexEvent] { buffered }

    func record(_ event: CodexEvent) {
        if waiters.isEmpty {
            buffered.append(event)
        } else {
            waiters.removeFirst().resume(returning: event)
        }
    }

    func next() async -> CodexEvent {
        if !buffered.isEmpty {
            return buffered.removeFirst()
        }
        return await withCheckedContinuation { waiters.append($0) }
    }
}
