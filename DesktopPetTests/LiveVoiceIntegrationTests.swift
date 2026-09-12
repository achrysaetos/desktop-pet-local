import AppKit
import Combine
import XCTest
@testable import DesktopPet


private actor IntegrationCompletionProbe {
    private var completed = false

    var isCompleted: Bool {
        completed
    }

    func markCompleted() {
        completed = true
    }
}

private struct IntegrationDeadlineScheduler: Sendable {
    func deadline(after timeout: TimeInterval) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
            &+ UInt64(timeout * 1_000_000_000)
    }

    func isExpired(_ deadline: UInt64) -> Bool {
        DispatchTime.now().uptimeNanoseconds >= deadline
    }

    func advance() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}

@MainActor
final class LiveVoiceIntegrationTests: XCTestCase {
    func testAsynchronousLifecycleRequiresEveryMilestoneAndRequestedClose() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()

        XCTAssertTrue(fixture.session.startVoice())
        let host = try XCTUnwrap(fixture.voice.hosts.last)
        XCTAssertEqual(fixture.session.liveVoice.state, .requestingPermission)
        host.emit(.captureStarted(generation: host.generation))
        host.resolveOffer(.success(LiveVoiceIntegrationFixture.offerSDP))

        let start = try await fixture.nextRequest("thread/realtime/start")
        XCTAssertEqual(
            start.params,
            .object([
                "threadId": .string(fixture.threadID),
                "version": .string("v3"),
                "outputModality": .string("audio"),
                "voice": .string("cove"),
                "transport": .object([
                    "type": .string("webrtc"),
                    "sdp": .string(LiveVoiceIntegrationFixture.offerSDP),
                ]),
            ])
        )
        try await fixture.notify(
            "thread/realtime/started",
            [
                "threadId": .string(fixture.threadID),
                "realtimeSessionId": .string(fixture.threadID),
                "version": .string("v3"),
            ]
        )
        await fixture.eventually {
            fixture.session.liveVoice.state == .connecting
        }
        try await fixture.respond(id: start.id)
        XCTAssertEqual(fixture.session.liveVoice.state, .connecting)

        try await fixture.notify(
            "thread/realtime/sdp",
            [
                "threadId": .string(fixture.threadID),
                "sdp": .string(LiveVoiceIntegrationFixture.answerSDP),
            ]
        )
        await fixture.eventually {
            host.applyAnswerCount == 1
                && host.inFlightAnswerSDP
                    == LiveVoiceIntegrationFixture.answerSDP
        }
        host.resolveAnswer(.success(()))
        await fixture.eventually {
            host.inFlightAnswerSDP == nil
        }
        await fixture.eventually {
            fixture.session.liveVoice.state == .connecting
        }
        host.emit(
            .peerState(
                generation: host.generation,
                state: .connected
            )
        )
        await fixture.eventually {
            fixture.session.liveVoice.state == .listening(muted: false)
        }

        let overLimitCaption = String(
            repeating: "🔐é",
            count: RealtimeLimits.captionBytes
        )
        try await fixture.notify(
            "thread/realtime/transcript/delta",
            [
                "threadId": .string(fixture.threadID),
                "role": .string("user"),
                "delta": .string(overLimitCaption),
            ]
        )
        try await fixture.notify(
            "thread/realtime/transcript/done",
            [
                "threadId": .string(fixture.threadID),
                "role": .string("assistant"),
                "text": .string(overLimitCaption),
            ]
        )
        await fixture.eventually {
            fixture.session.liveVoice.presentation.assistantCaption?
                .wasTruncated == true
        }
        let userCaption = try XCTUnwrap(
            fixture.session.liveVoice.presentation.userCaption
        )
        let assistantCaption = try XCTUnwrap(
            fixture.session.liveVoice.presentation.assistantCaption
        )
        XCTAssertTrue(userCaption.wasTruncated)
        XCTAssertTrue(assistantCaption.wasTruncated)
        XCTAssertTrue(userCaption.text.hasSuffix("…"))
        XCTAssertTrue(assistantCaption.text.hasSuffix("…"))
        XCTAssertNotNil(userCaption.text.data(using: .utf8))
        XCTAssertNotNil(assistantCaption.text.data(using: .utf8))
        XCTAssertLessThanOrEqual(
            userCaption.text.utf8.count,
            RealtimeLimits.captionBytes
        )
        XCTAssertLessThanOrEqual(
            assistantCaption.text.utf8.count,
            RealtimeLimits.captionBytes
        )

        let approvalID = RPCID.string("native-approval")
        try await fixture.notify(
            "turn/started",
            [
                "threadId": .string(fixture.threadID),
                "turn": .object(["id": .string("delegated-turn")]),
            ]
        )
        try await fixture.receive(
            .request(
                id: approvalID,
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string(fixture.threadID),
                    "turnId": .string("delegated-turn"),
                    "itemId": .string("delegated-command"),
                    "startedAtMs": .number(1_700_000_000_000),
                    "command": .string("git status"),
                ])
            )
        )
        await fixture.eventually {
            fixture.session.pendingRequests.map(\.id) == [approvalID]
        }
        XCTAssertNil(fixture.session.petOwnedTurnID)
        XCTAssertTrue(fixture.session.isExternallyActive)
        let approval = try XCTUnwrap(fixture.session.pendingRequests.first)
        let answer = Task {
            await fixture.session.answer(
                approval,
                with: .approval(.accept)
            )
        }
        let approvalResponse = try await fixture.nextMessage()
        XCTAssertEqual(
            approvalResponse,
            .response(
                id: approvalID,
                result: .object(["decision": .string("accept")])
            )
        )
        await answer.value
        try await fixture.notify(
            "serverRequest/resolved",
            [
                "threadId": .string(fixture.threadID),
                "requestId": .string("native-approval"),
            ]
        )
        try await fixture.notify(
            "turn/completed",
            [
                "threadId": .string(fixture.threadID),
                "turn": .object([
                    "id": .string("delegated-turn"),
                    "status": .string("completed"),
                ]),
            ]
        )
        await fixture.eventually {
            !fixture.session.isTurnActive
        }

        fixture.session.endVoice()
        try await fixture.notify(
            "thread/realtime/closed",
            [
                "threadId": .string(fixture.threadID),
                "reason": .string("transport_closed"),
            ]
        )
        host.resolveLocalStop(.success(()))
        let stop = try await fixture.nextRequest("thread/realtime/stop")
        XCTAssertEqual(
            stop.params,
            .object(["threadId": .string(fixture.threadID)])
        )
        XCTAssertEqual(
            fixture.observedWireMethods.filter {
                $0 == "thread/realtime/start" || $0 == "thread/realtime/stop"
            },
            ["thread/realtime/start", "thread/realtime/stop"]
        )
        try await fixture.respond(id: stop.id)
        await fixture.eventually {
            fixture.session.liveVoice.state == .stopping
        }
        XCTAssertFalse(fixture.session.startVoice())

        try await fixture.notify(
            "thread/realtime/closed",
            [
                "threadId": .string(fixture.threadID),
                "reason": .string("requested"),
            ]
        )
        await fixture.eventually {
            guard case let .failed(failure) =
                fixture.session.liveVoice.state
            else { return false }
            return failure.retryGate == .allowed
        }
        XCTAssertNil(fixture.session.liveVoice.presentation.userCaption)
        XCTAssertNil(fixture.session.liveVoice.presentation.assistantCaption)
        XCTAssertTrue(fixture.session.startVoice())
        let retryHost = try XCTUnwrap(fixture.voice.hosts.last)
        fixture.session.endVoice()
        retryHost.resolveOffer(.failure(.staleGeneration))
        retryHost.resolveLocalStop(.success(()))
        await fixture.eventually {
            fixture.session.liveVoice.state == .idle
        }

        XCTAssertFalse(
            fixture.observedWireMethods.contains(
                "thread/realtime/outputAudio/delta"
            )
        )
        try await fixture.shutdown()
    }

    func testTeardownCancelsSuspendedAnswerAndClearsPrivateSDP() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()
        let (host, start) = try await fixture.beginRemoteVoice()
        try await fixture.respond(id: start.id)
        try await fixture.notify(
            "thread/realtime/started",
            [
                "threadId": .string(fixture.threadID),
                "realtimeSessionId": .string(fixture.threadID),
                "version": .string("v3"),
            ]
        )
        try await fixture.notify(
            "thread/realtime/sdp",
            [
                "threadId": .string(fixture.threadID),
                "sdp": .string(LiveVoiceIntegrationFixture.answerSDP),
            ]
        )
        await fixture.eventually {
            host.inFlightAnswerSDP
                == LiveVoiceIntegrationFixture.answerSDP
        }

        fixture.session.endVoice()
        host.resolveLocalStop(.success(()))
        let stop = try await fixture.nextRequest("thread/realtime/stop")
        await fixture.eventually {
            host.inFlightAnswerSDP == nil
        }
        XCTAssertNil(host.inFlightAnswerSDP)

        try await fixture.respond(id: stop.id)
        try await fixture.notify(
            "thread/realtime/closed",
            [
                "threadId": .string(fixture.threadID),
                "reason": .string("requested"),
            ]
        )
        await fixture.eventually {
            fixture.session.liveVoice.state == .idle
                && host.disposeCount == 1
        }
        XCTAssertNil(host.inFlightAnswerSDP)
        try await fixture.shutdown()
    }



    func testMalformedRealtimeFaultIsNonBlockingAndTextBridgeSurvives() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()
        let (host, start) = try await fixture.beginRemoteVoice()
        try await fixture.respond(id: start.id)

        let oversizedSDP = String(
            repeating: "s",
            count: RealtimeLimits.sdpBytes + 1
        )
        await fixture.transport.holdInboundCompletion()
        let callbackProbe = IntegrationCompletionProbe()
        let callbackReturned = Task {
            try await fixture.notify(
                "thread/realtime/sdp",
                [
                    "threadId": .string(fixture.threadID),
                    "sdp": .string(oversizedSDP),
                ]
            )
            await callbackProbe.markCompleted()
        }

        host.resolveLocalStop(.success(()))
        let stop = try await fixture.nextRequest("thread/realtime/stop")
        await fixture.eventually {
            await fixture.transport.isInboundCompletionBlocked()
        }
        let completedBeforeStopResponse = await callbackProbe.isCompleted
        XCTAssertFalse(completedBeforeStopResponse)
        XCTAssertEqual(host.localStopCount, 1)
        XCTAssertEqual(fixture.session.connectionState, .connected)
        XCTAssertEqual(fixture.session.liveVoice.state, .stopping)
        try await fixture.respond(id: stop.id)
        let completedAfterStopResponse = await callbackProbe.isCompleted
        XCTAssertFalse(completedAfterStopResponse)

        await fixture.transport.releaseInboundCompletion()
        try await callbackReturned.value
        let completedBeforeSettlement = await callbackProbe.isCompleted
        XCTAssertTrue(completedBeforeSettlement)
        XCTAssertEqual(fixture.session.liveVoice.state, .stopping)
        XCTAssertEqual(host.localStopCount, 1)

        let models = Task { try await fixture.server.listModels() }
        let modelList = try await fixture.nextRequest("model/list")
        try await fixture.respond(
            id: modelList.id,
            result: .object(["data": .array([]), "nextCursor": .null])
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])

        try await fixture.notify(
            "thread/realtime/closed",
            [
                "threadId": .string(fixture.threadID),
                "reason": .string("requested"),
            ]
        )
        await fixture.eventually {
            guard case let .failed(failure) =
                fixture.session.liveVoice.state
            else { return false }
            return failure.retryGate == .reconnectRequired
        }
        XCTAssertEqual(fixture.voice.publishedFailureCount, 1)
        XCTAssertTrue(
            fixture.voice.lastPublishedFailure?.message.contains(
                "thread/realtime/sdp"
            ) == true
        )
        XCTAssertEqual(
            fixture.voice.lastPublishedFailure?.retryGate,
            .reconnectRequired
        )
        try await fixture.exercisePetOwnedTextTurn(label: "protocol-survival")
        try await fixture.shutdown()
    }



    func testRemoteUnknownBlocksOnlyVoiceUntilReconnect() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()
        let (host, start) = try await fixture.beginRemoteVoice()
        try await fixture.respond(id: start.id)
        fixture.session.endVoice()
        host.resolveLocalStop(.success(()))
        let stop = try await fixture.nextRequest("thread/realtime/stop")
        try await fixture.respond(id: stop.id)
        await fixture.eventually {
            fixture.voice.sleeper.activeDurations.contains(.seconds(2))
        }
        fixture.voice.sleeper.fireFirst(duration: .seconds(2))
        await fixture.eventually {
            guard case let .failed(failure) =
                fixture.session.liveVoice.state
            else { return false }
            return failure.retryGate == .reconnectRequired
        }

        XCTAssertFalse(fixture.session.startVoice())
        try await fixture.exercisePetOwnedTextTurn(label: "remote-unknown")
        try await fixture.reconnect()
        XCTAssertEqual(fixture.session.liveVoice.state, .idle)
        XCTAssertTrue(fixture.voice.hosts.count == 1)
        try await fixture.shutdown()
    }

    func testNativeApprovalAndNewResumeSelectionSurviveVoiceFailure() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()
        XCTAssertTrue(fixture.session.startVoice())
        let host = try XCTUnwrap(fixture.voice.hosts.last)
        host.emit(
            .failure(
                generation: host.generation,
                message: "Microphone permission denied."
            )
        )
        host.resolveLocalStop(.success(()))
        await fixture.eventually {
            if case .failed = fixture.session.liveVoice.state { return true }
            return false
        }
        try await fixture.exerciseNativeApproval(label: "post-voice")
        try await fixture.exerciseNewAndResumeSelection()
        try await fixture.shutdown()
    }

    func testVoiceCaptionsStayBoundedToConversationPresentationAndSecretsStayPrivate() async throws {
        let fixture = try await LiveVoiceIntegrationFixture.connected()
        let (host, start) = try await fixture.beginRemoteVoice()
        let realtimeID = "valid-private-realtime-session"
        let userCaptionSource =
            "user-private-caption-" + String(
                repeating: "🔐é",
                count: RealtimeLimits.captionBytes
            )
        let assistantCaptionSource =
            "assistant-private-caption-" + String(
                repeating: "🛡️ø",
                count: RealtimeLimits.captionBytes
            )
        let rawOAIEvent = "private-raw-oai-event"
        let outputAudio = "private-output-audio"
        let transportSecrets = [
            LiveVoiceIntegrationFixture.offerSDP,
            LiveVoiceIntegrationFixture.answerSDP,
            realtimeID,
            rawOAIEvent,
            outputAudio,
            "voice-private-error",
        ]
        let surface = ConversationSurfaceModel()
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        try await fixture.respond(id: start.id)
        try await fixture.notify(
            "thread/realtime/started",
            [
                "threadId": .string(fixture.threadID),
                "realtimeSessionId": .string(fixture.threadID),
                "version": .string("v3"),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            [fixture.threadID] + transportSecrets,
            surface: surface
        )
        try await fixture.notify(
            "thread/realtime/sdp",
            [
                "threadId": .string(fixture.threadID),
                "sdp": .string(LiveVoiceIntegrationFixture.answerSDP),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        await fixture.eventually { host.applyAnswerCount == 1 }
        host.resolveAnswer(.success(()))
        await fixture.eventually { host.inFlightAnswerSDP == nil }
        host.emit(.peerState(generation: host.generation, state: .connected))
        await fixture.eventually {
            fixture.session.liveVoice.state == .listening(muted: false)
        }
        try await fixture.notify(
            "thread/realtime/transcript/delta",
            [
                "threadId": .string(fixture.threadID),
                "role": .string("user"),
                "delta": .string(userCaptionSource),
            ]
        )
        await fixture.eventually {
            fixture.voice.sleeper.activeDurations.contains(.milliseconds(100))
        }
        fixture.voice.sleeper.fireFirst(duration: .milliseconds(100))
        await fixture.eventually {
            fixture.session.liveVoice.presentation.userCaption != nil
        }
        let publishedUserCaption = try XCTUnwrap(
            fixture.session.liveVoice.presentation.userCaption
        )
        let publishedUserPrefix = String(
            publishedUserCaption.text.prefix(24)
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        XCTAssertEqual(
            surface.voiceComposer.displayText,
            publishedUserCaption.text
        )
        XCTAssertEqual(fixture.session.composerText, "")
        XCTAssertEqual(fixture.session.responseText, "")

        try await fixture.notify(
            "thread/realtime/transcript/done",
            [
                "threadId": .string(fixture.threadID),
                "role": .string("assistant"),
                "text": .string(assistantCaptionSource),
            ]
        )
        await fixture.eventually {
            fixture.session.liveVoice.presentation.assistantCaption != nil
        }
        let publishedAssistantCaption = try XCTUnwrap(
            fixture.session.liveVoice.presentation.assistantCaption
        )
        let publishedAssistantPrefix = String(
            publishedAssistantCaption.text.prefix(24)
        )
        XCTAssertLessThanOrEqual(
            publishedUserCaption.text.utf8.count,
            RealtimeLimits.captionBytes
        )
        XCTAssertLessThanOrEqual(
            publishedAssistantCaption.text.utf8.count,
            RealtimeLimits.captionBytes
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        XCTAssertEqual(
            surface.messages.map(\.text),
            [publishedAssistantCaption.text]
        )
        XCTAssertEqual(surface.voiceComposer.displayText, "")
        XCTAssertEqual(fixture.session.composerText, "")
        XCTAssertEqual(fixture.session.responseText, "")

        // This is a protocol-valid started event for a different task. It
        // supplies a real private session identifier without corrupting the
        // active task's lifecycle.
        try await fixture.notify(
            "thread/realtime/started",
            [
                "threadId": .string(realtimeID),
                "realtimeSessionId": .string(realtimeID),
                "version": .string("v3"),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        try await fixture.notify(
            "thread/realtime/oai-events",
            [
                "threadId": .string(fixture.threadID),
                "event": .string(rawOAIEvent),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        try await fixture.notify(
            "thread/realtime/outputAudio/delta",
            [
                "threadId": .string(fixture.threadID),
                "delta": .string(outputAudio),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )

        let delegatedTurnID = "ordinary-delegated-turn"
        let delegatedItemID = "ordinary-delegated-command"
        let approvalID = RPCID.string("ordinary-delegated-approval")
        try await fixture.notify(
            "turn/started",
            [
                "threadId": .string(fixture.threadID),
                "turn": .object(["id": .string(delegatedTurnID)]),
            ]
        )
        try await fixture.notify(
            "item/started",
            [
                "threadId": .string(fixture.threadID),
                "turnId": .string(delegatedTurnID),
                "startedAtMs": .number(1_700_000_000_010),
                "item": .object([
                    "id": .string(delegatedItemID),
                    "type": .string("commandExecution"),
                    "command": .string("git status"),
                ]),
            ]
        )
        try await fixture.receive(
            .request(
                id: approvalID,
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string(fixture.threadID),
                    "turnId": .string(delegatedTurnID),
                    "itemId": .string(delegatedItemID),
                    "startedAtMs": .number(1_700_000_000_011),
                    "command": .string("git status"),
                ])
            )
        )
        await fixture.eventually {
            fixture.session.pendingRequests.map(\.id) == [approvalID]
                && fixture.session.presentationState.activeToolCount == 1
        }
        XCTAssertEqual(fixture.session.activeTurnID, delegatedTurnID)
        XCTAssertNil(fixture.session.petOwnedTurnID)
        XCTAssertTrue(fixture.session.isExternallyActive)
        XCTAssertEqual(
            fixture.session.presentationState.turnID,
            delegatedTurnID
        )
        XCTAssertEqual(
            fixture.session.presentationState.pendingAttentionRequests,
            [
                PetPresentationRequest(
                    id: approvalID,
                    kind: .commandApproval
                ),
            ]
        )
        let delegatedApproval = try XCTUnwrap(
            fixture.session.pendingRequests.first
        )
        XCTAssertTrue(
            fixture.session.approvalDetails(for: delegatedApproval).contains {
                $0.value == "git status"
            }
        )

        fixture.session.composerText = "ordinary composer"
        var persistentProjections =
            try persistentDesktopPetProjections(fixture)
        let persistentCaptionSecrets = [
            userCaptionSource,
            assistantCaptionSource,
            publishedUserPrefix,
            publishedAssistantPrefix,
        ]
        assertSecretsAbsent(
            persistentCaptionSecrets,
            from: persistentProjections
        )
        assertSecretsAbsent(transportSecrets, from: persistentProjections)
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )

        let answer = Task { @MainActor in
            await fixture.session.answer(
                delegatedApproval,
                with: .approval(.decline)
            )
        }
        let approvalResponse = try await fixture.nextMessage()
        XCTAssertEqual(
            approvalResponse,
            .response(
                id: approvalID,
                result: .object(["decision": .string("decline")])
            )
        )
        await answer.value
        try await fixture.notify(
            "serverRequest/resolved",
            [
                "threadId": .string(fixture.threadID),
                "requestId": .string("ordinary-delegated-approval"),
            ]
        )
        try await fixture.notify(
            "item/completed",
            [
                "threadId": .string(fixture.threadID),
                "turnId": .string(delegatedTurnID),
                "completedAtMs": .number(1_700_000_000_012),
                "item": .object([
                    "id": .string(delegatedItemID),
                    "type": .string("commandExecution"),
                    "command": .string("git status"),
                ]),
            ]
        )
        try await fixture.notify(
            "turn/completed",
            [
                "threadId": .string(fixture.threadID),
                "turn": .object([
                    "id": .string(delegatedTurnID),
                    "status": .string("completed"),
                ]),
            ]
        )
        await fixture.eventually {
            !fixture.session.isTurnActive
                && fixture.session.pendingRequests.isEmpty
                && fixture.session.presentationState.activeToolCount == 0
        }

        try await fixture.notify(
            "thread/realtime/error",
            [
                "threadId": .string(fixture.threadID),
                "message": .string("voice-private-error"),
            ]
        )
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        host.resolveLocalStop(.success(()))
        let stop = try await fixture.nextRequest("thread/realtime/stop")
        try await fixture.respond(id: stop.id)
        try await fixture.notify(
            "thread/realtime/closed",
            [
                "threadId": .string(fixture.threadID),
                "reason": .string("requested"),
            ]
        )
        await fixture.eventually {
            if case .failed = fixture.session.liveVoice.state { return true }
            return false
        }
        XCTAssertNil(fixture.session.liveVoice.presentation.userCaption)
        XCTAssertNil(fixture.session.liveVoice.presentation.assistantCaption)
        consumeCurrentPresentation(on: surface, from: fixture)
        assertSecretsAbsentFromConversationSurface(
            transportSecrets,
            surface: surface
        )
        XCTAssertEqual(
            surface.voiceComposer.failureHint,
            "Live Voice ended. Continue typing or retry."
        )
        XCTAssertEqual(
            surface.messages.map(\.text),
            [publishedAssistantCaption.text]
        )
        persistentProjections +=
            try persistentDesktopPetProjections(fixture)
        assertSecretsAbsent(
            persistentCaptionSecrets,
            from: persistentProjections
        )
        assertSecretsAbsent(transportSecrets, from: persistentProjections)
        try await fixture.shutdown()
    }

    private func consumeCurrentPresentation(
        on surface: ConversationSurfaceModel,
        from fixture: LiveVoiceIntegrationFixture
    ) {
        surface.consume(
            fixture.session.presentationState,
            responseText: { fixture.session.responseText }
        )
        surface.consumeVoice(fixture.session.liveVoice.presentation)
    }

    private func assertSecretsAbsentFromConversationSurface(
        _ secrets: [String],
        surface: ConversationSurfaceModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertSecretsAbsent(
            secrets,
            from: [
                String(describing: surface.voiceComposer),
                String(describing: surface.messages),
                String(describing: surface.liveStatus),
            ],
            file: file,
            line: line
        )
    }

    private func persistentDesktopPetProjections(
        _ fixture: LiveVoiceIntegrationFixture
    ) throws -> [String] {
        var snapshots: [CharacterSnapshot] = []
        let character = CharacterStateAdapter(
            onSnapshot: { snapshots.append($0) },
            onEvent: { _ in }
        )
        character.hydrate(
            presentation: fixture.session.presentationState,
            configuration: .default
        )
        let projectionData: [Data] = [
            try JSONEncoder().encode(fixture.preferences.load()),
            try JSONEncoder().encode(snapshots),
        ]
        return [
            fixture.session.composerText,
            fixture.session.responseText,
            String(describing: fixture.session.presentationState),
            String(describing: fixture.session.pendingRequests),
            String(describing: fixture.session.recentThreads),
            String(describing: fixture.session.lastError),
            String(describing: fixture.session.operationalError),
        ] + projectionData.compactMap {
            String(data: $0, encoding: .utf8)
        }
    }

    private func assertSecretsAbsent(
        _ secrets: [String],
        from projections: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for projection in projections {
            for secret in secrets {
                XCTAssertFalse(
                    projection.contains(secret),
                    "Desktop Pet projection leaked \(secret.prefix(32))",
                    file: file,
                    line: line
                )
            }
        }
    }
}

@MainActor
private final class LiveVoiceIntegrationFixture {
    static let offerSDP = "v=0\r\no=desktop-pet-offer"
    static let answerSDP = "v=0\r\no=codex-answer"
    static let exactRealtimeStartInfo = RPCTransportStartInfo(
        launchMode: .realtimeV3,
        preflight: .verified
    )

    let transport: ScriptedRPCTransport
    let server: CodexAppServer
    let session: PetSession
    let preferences: IntegrationPreferencesStore
    let voice: IntegrationVoiceHarness
    let folder = "/tmp"
    private(set) var threadID = "voice-thread"
    private(set) var observedWireMethods: [String] = []
    private let expectsRealtime: Bool
    private let initializedVersion: String
    private let scheduler: IntegrationDeadlineScheduler

    private init(
        startInfo: RPCTransportStartInfo,
        initialThreadID: String,
        initializedVersion: String,
        scheduler: IntegrationDeadlineScheduler
    ) {
        threadID = initialThreadID
        expectsRealtime = startInfo == Self.exactRealtimeStartInfo
        self.initializedVersion = initializedVersion
        self.scheduler = scheduler
        transport = ScriptedRPCTransport(startInfo: startInfo)
        server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(2)
        )
        preferences = IntegrationPreferencesStore(
            PetPreferences(
                selectedFolderPath: "/tmp",
                threadID: nil,
                keepsLatestReplyVisible: true,
                voiceDisclosureID: LiveVoiceDisclosure.currentID
            )
        )
        voice = IntegrationVoiceHarness()
        session = PetSession(
            serviceFactory: { [server] in server },
            preferencesStore: preferences,
            cwd: "/tmp",
            liveVoice: voice.coordinator
        )
    }

    static func connected(
        startInfo: RPCTransportStartInfo = exactRealtimeStartInfo,
        threadID: String = "voice-thread"
    ) async throws -> LiveVoiceIntegrationFixture {
        let fixture = LiveVoiceIntegrationFixture(
            startInfo: startInfo,
            initialThreadID: threadID,
            initializedVersion: {
                if case let .unsupported(version) = startInfo.preflight {
                    return version ?? "0.144.0"
                }
                return CodexVersionPolicy.verifiedVersion
            }(),
            scheduler: IntegrationDeadlineScheduler()
        )
        try await fixture.connect()
        return fixture
    }

    func connect() async throws {
        let connection = Task { @MainActor in
            await session.connect()
        }

        let initialize = try await nextRequest("initialize")
        let baseCapabilities: [String: JSONValue] = [
            "mcpServerOpenaiFormElicitation": .bool(true),
        ]
        let expectedCapabilities: [String: JSONValue]
        if expectsRealtime {
            expectedCapabilities = baseCapabilities.merging([
                "experimentalApi": .bool(true),
                "optOutNotificationMethods": .array([
                    .string("thread/realtime/outputAudio/delta"),
                ]),
            ]) { _, replacement in replacement }
        } else {
            expectedCapabilities = baseCapabilities
        }
        XCTAssertEqual(
            initialize.params,
            .object([
                "clientInfo": .object([
                    "name": .string("macos_pet"),
                    "title": .string("macOS Pet"),
                    "version": .string("0.1.0"),
                ]),
                "capabilities": .object(expectedCapabilities),
            ])
        )
        if expectsRealtime {
            XCTAssertEqual(
                initialize.params["capabilities"]?["optOutNotificationMethods"],
                .array([.string("thread/realtime/outputAudio/delta")])
            )
        }
        try await receive(
            .response(
                id: initialize.id,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string(
                        "codex-app-server/\(initializedVersion)"
                    ),
                ])
            )
        )
        let initialized = try await nextMessage()
        XCTAssertEqual(
            initialized,
            .notification(method: "initialized", params: .object([:]))
        )

        let startThread = try await nextRequest("thread/start")
        XCTAssertEqual(
            startThread.params,
            .object(["cwd": .string(folder)])
        )
        try await receive(
            .response(
                id: startThread.id,
                result: threadResult(id: threadID, cwd: folder)
            )
        )
        try await answerDiscovery()
        await connection.value
        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.threadInfo?.id, threadID)
        if expectsRealtime {
            XCTAssertEqual(
                session.connectionInfo?.liveVoiceAvailability,
                .available
            )
        } else {
            let reason = LiveVoiceUnavailableReason.unsupportedCodexVersion(
                expected: CodexVersionPolicy.verifiedVersion,
                detected: initializedVersion
            )
            XCTAssertEqual(
                session.connectionInfo?.liveVoiceAvailability,
                .unavailable(reason)
            )
            XCTAssertEqual(
                session.liveVoice.state,
                .unavailable(reason)
            )
        }
    }

    func nextMessage() async throws -> RPCMessage {
        let message = try await transport.nextOutgoing()
        observedWireMethods.append(message.methodName)
        return message
    }

    func nextRequest(
        _ method: String
    ) async throws -> (id: RPCID, params: JSONValue) {
        let message = try await nextMessage()
        guard case let .request(id, actualMethod, params) = message else {
            XCTFail("Expected \(method) request, got \(message)")
            throw LiveVoiceIntegrationTestError.unexpectedOutgoing
        }
        XCTAssertEqual(actualMethod, method)
        return (id, params)
    }

    func receive(_ message: RPCMessage) async throws {
        try await transport.receive(message)
    }

    func respond(id: RPCID, result: JSONValue = .object([:])) async throws {
        try await receive(.response(id: id, result: result))
    }

    func notify(
        _ method: String,
        _ params: [String: JSONValue]
    ) async throws {
        try await receive(
            .notification(method: method, params: .object(params))
        )
    }

    func answerDiscovery() async throws {
        let list = try await nextRequest("thread/list")
        try await respond(
            id: list.id,
            result: .object([
                "data": .array([
                    threadSummary(
                        id: threadID,
                        preview: "Ordinary current task",
                        recencyAt: 1_700_000_002
                    ),
                    threadSummary(
                        id: "recent-thread",
                        preview: "Ordinary recent task",
                        recencyAt: 1_700_000_001
                    ),
                ]),
            ])
        )
        let models = try await nextRequest("model/list")
        try await respond(
            id: models.id,
            result: .object([
                "data": .array([
                    .object([
                        "id": .string("gpt-5-codex"),
                        "model": .string("gpt-5-codex"),
                        "displayName": .string("GPT-5 Codex"),
                        "description": .string("Integration model"),
                        "isDefault": .bool(true),
                    ]),
                ]),
                "nextCursor": .null,
            ])
        )
    }

    func beginRemoteVoice()
        async throws
        -> (
            host: IntegrationVoiceHost,
            start: (id: RPCID, params: JSONValue)
        )
    {
        XCTAssertTrue(session.startVoice())
        let host = try XCTUnwrap(voice.hosts.last)
        host.emit(.captureStarted(generation: host.generation))
        host.resolveOffer(.success(Self.offerSDP))
        return (host, try await nextRequest("thread/realtime/start"))
    }

    func exercisePetOwnedTextTurn(label: String) async throws {
        session.composerText = "send-\(label)"
        let send = Task { @MainActor in await self.session.send() }
        let start = try await nextRequest("turn/start")
        XCTAssertEqual(start.params["threadId"], .string(threadID))
        XCTAssertEqual(
            start.params["input"],
            .array([
                .object([
                    "type": .string("text"),
                    "text": .string("send-\(label)"),
                ]),
            ])
        )
        let turnID = "text-\(label)"
        try await respond(
            id: start.id,
            result: .object([
                "turn": .object(["id": .string(turnID)]),
            ])
        )
        let didSend = await send.value
        XCTAssertTrue(didSend)

        session.composerText = "steer-\(label)"
        let steer = Task { @MainActor in await self.session.steer() }
        let steerRequest = try await nextRequest("turn/steer")
        XCTAssertEqual(steerRequest.params["threadId"], .string(threadID))
        XCTAssertEqual(steerRequest.params["expectedTurnId"], .string(turnID))
        try await respond(id: steerRequest.id)
        await steer.value

        let interrupt = Task { @MainActor in await self.session.stop() }
        let interruptRequest = try await nextRequest("turn/interrupt")
        XCTAssertEqual(interruptRequest.params["threadId"], .string(threadID))
        XCTAssertEqual(interruptRequest.params["turnId"], .string(turnID))
        try await respond(id: interruptRequest.id)
        let didInterrupt = await interrupt.value
        XCTAssertTrue(didInterrupt)
        try await notify(
            "turn/completed",
            [
                "threadId": .string(threadID),
                "turn": .object([
                    "id": .string(turnID),
                    "status": .string("interrupted"),
                ]),
            ]
        )
        await eventually { !self.session.isTurnActive }
    }

    func exerciseNativeApproval(label: String) async throws {
        let requestID = RPCID.string("approval-\(label)")
        try await receive(
            .request(
                id: requestID,
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string(threadID),
                    "turnId": .string("delegated-\(label)"),
                    "itemId": .string("command-\(label)"),
                    "startedAtMs": .number(1_700_000_000_001),
                    "command": .string("git status"),
                ])
            )
        )
        await eventually {
            self.session.pendingRequests.map(\.id) == [requestID]
        }
        let request = try XCTUnwrap(session.pendingRequests.first)
        let answer = Task { @MainActor in
            await self.session.answer(request, with: .approval(.decline))
        }
        let response = try await nextMessage()
        XCTAssertEqual(
            response,
            .response(
                id: requestID,
                result: .object(["decision": .string("decline")])
            )
        )
        await answer.value
        try await notify(
            "serverRequest/resolved",
            [
                "threadId": .string(threadID),
                "requestId": .string("approval-\(label)"),
            ]
        )
        await eventually { self.session.pendingRequests.isEmpty }
    }

    func exerciseNewAndResumeSelection() async throws {
        let previousID = threadID
        let newID = "new-text-thread"
        let newTask = Task { @MainActor in await self.session.newTask() }
        let start = try await nextRequest("thread/start")
        try await respond(
            id: start.id,
            result: threadResult(id: newID, cwd: folder)
        )
        let unsubscribeOld = try await nextRequest("thread/unsubscribe")
        XCTAssertEqual(
            unsubscribeOld.params,
            .object(["threadId": .string(previousID)])
        )
        try await respond(id: unsubscribeOld.id)
        threadID = newID
        try await answerDiscovery()
        await newTask.value
        XCTAssertEqual(session.threadInfo?.id, newID)

        let recent = try XCTUnwrap(
            session.recentThreads.first(where: { $0.id == "recent-thread" })
        )
        let resume = Task { @MainActor in
            await self.session.resumeRecentThread(recent)
        }
        let resumeRequest = try await nextRequest("thread/resume")
        XCTAssertEqual(
            resumeRequest.params["threadId"],
            .string("recent-thread")
        )
        try await respond(
            id: resumeRequest.id,
            result: threadResult(id: "recent-thread", cwd: folder)
        )
        let unsubscribeNew = try await nextRequest("thread/unsubscribe")
        XCTAssertEqual(
            unsubscribeNew.params,
            .object(["threadId": .string(newID)])
        )
        try await respond(id: unsubscribeNew.id)
        threadID = "recent-thread"
        try await answerDiscovery()
        await resume.value
        XCTAssertEqual(session.threadInfo?.id, "recent-thread")
    }


    func reconnect() async throws {
        let previousStartGeneration =
            await transport.currentStartGeneration()
        let reconnect = Task { @MainActor in
            await self.session.reconnect()
        }
        try await transport.waitForStart(
            after: previousStartGeneration
        )
        let initialize = try await nextRequest("initialize")
        if expectsRealtime {
            XCTAssertEqual(
                initialize.params["capabilities"]?[
                    "optOutNotificationMethods"
                ],
                .array([.string("thread/realtime/outputAudio/delta")])
            )
        } else {
            XCTAssertNil(
                initialize.params["capabilities"]?[
                    "optOutNotificationMethods"
                ]
            )
            XCTAssertNil(
                initialize.params["capabilities"]?["experimentalApi"]
            )
        }
        try await respond(
            id: initialize.id,
            result: .object([
                "codexHome": .string("/Users/test/.codex"),
                "platformFamily": .string("unix"),
                "platformOs": .string("macos"),
                "userAgent": .string(
                    "codex-app-server/\(initializedVersion)"
                ),
            ])
        )
        let initialized = try await nextMessage()
        XCTAssertEqual(
            initialized,
            .notification(method: "initialized", params: .object([:]))
        )
        let resume = try await nextRequest("thread/resume")
        XCTAssertEqual(resume.params["threadId"], .string(threadID))
        try await respond(
            id: resume.id,
            result: threadResult(id: threadID, cwd: folder)
        )
        try await answerDiscovery()
        await reconnect.value
        XCTAssertEqual(session.connectionState, .connected)
        if expectsRealtime {
            XCTAssertEqual(
                session.connectionInfo?.liveVoiceAvailability,
                .available
            )
            XCTAssertEqual(session.liveVoice.state, .idle)
        } else {
            let reason = LiveVoiceUnavailableReason.unsupportedCodexVersion(
                expected: CodexVersionPolicy.verifiedVersion,
                detected: initializedVersion
            )
            XCTAssertEqual(
                session.connectionInfo?.liveVoiceAvailability,
                .unavailable(reason)
            )
            XCTAssertEqual(session.liveVoice.state, .unavailable(reason))
            XCTAssertFalse(session.startVoice())
        }
    }

    func endVoiceNormally() async throws {
        guard let host = voice.hosts.last else {
            throw LiveVoiceIntegrationTestError.missingHost
        }
        session.endVoice()
        host.resolveLocalStop(.success(()))
        let stop = try await nextRequest("thread/realtime/stop")
        try await respond(id: stop.id)
        try await notify(
            "thread/realtime/closed",
            [
                "threadId": .string(threadID),
                "reason": .string("requested"),
            ]
        )
        await eventually {
            self.session.liveVoice.state == .idle
        }
    }

    func shutdown() async throws {
        await session.shutdown()
        XCTAssertEqual(session.connectionState, .disconnected)
    }

    func eventually(
        timeout: TimeInterval = 1,
        message: String = "Condition did not become true",
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping @MainActor () async -> Bool
    ) async {
        let deadline = scheduler.deadline(after: timeout)
        while !scheduler.isExpired(deadline) {
            if await condition() { return }
            await scheduler.advance()
        }
        XCTFail(message, file: file, line: line)
    }

    private func threadResult(id: String, cwd: String) -> JSONValue {
        .object([
            "thread": .object([
                "id": .string(id),
                "name": .string("Task \(id)"),
                "preview": .string("Ordinary current task"),
                "recencyAt": .number(1_700_000_002),
                "status": .object(["type": .string("idle")]),
            ]),
            "cwd": .string(cwd),
            "model": .string("gpt-5-codex"),
            "sandbox": .string("workspace-write"),
            "approvalPolicy": .string("on-request"),
            "approvalsReviewer": .string("user"),
        ])
    }

    private func threadSummary(
        id: String,
        preview: String,
        recencyAt: Int
    ) -> JSONValue {
        .object([
            "id": .string(id),
            "name": .string("Task \(id)"),
            "preview": .string(preview),
            "cwd": .string(folder),
            "recencyAt": .number(Double(recencyAt)),
        ])
    }
}

@MainActor
private final class IntegrationVoiceHarness {
    let mount = IntegrationVoiceMount()
    let sleeper = IntegrationVoiceSleeper()
    private(set) var hosts: [IntegrationVoiceHost] = []
    private(set) var publishedFailureCount = 0
    private(set) var lastPublishedFailure: VoiceFailure?
    private var presentationObserver: AnyCancellable?

    lazy var coordinator: LiveVoiceCoordinator = {
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { [unowned self] generation, _, eventHandler in
                let host = IntegrationVoiceHost(
                    generation: generation,
                    eventHandler: eventHandler
                )
                self.hosts.append(host)
                return host
            },
            sleeper: sleeper
        )
        coordinator.installMediaMount(mount)
        presentationObserver = coordinator.$presentation.sink {
            [weak self] presentation in
            guard case let .failed(failure) = presentation.state else {
                return
            }
            self?.publishedFailureCount += 1
            self?.lastPublishedFailure = failure
        }
        return coordinator
    }()
}

@MainActor
private final class IntegrationVoiceMount: VoiceMediaViewMounting {
    func mountVoiceMediaView(_: NSView) {}
    func unmountVoiceMediaView(_: NSView) {}
}

@MainActor
private final class IntegrationVoiceHost: VoiceMediaHosting {
    let generation: UInt64
    private let eventHandler: VoiceWebViewHost.EventHandler
    private var offerContinuation:
        CheckedContinuation<String, any Error>?
    private var pendingOfferResult:
        Result<String, VoiceMediaHostError>?
    private var answerContinuation:
        CheckedContinuation<Void, any Error>?
    private var pendingAnswerResult:
        Result<Void, VoiceMediaHostError>?
    private var localStopContinuation:
        CheckedContinuation<Result<Void, VoiceMediaHostError>, Never>?
    private var pendingLocalStopResult:
        Result<Void, VoiceMediaHostError>?
    private var localStopTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?
    private var closeTask: Task<Void, Never>?

    private(set) var applyAnswerCount = 0
    private(set) var inFlightAnswerSDP: String?
    private(set) var muteRequests: [Bool] = []
    private(set) var localStopCount = 0
    private(set) var closeCount = 0
    private(set) var disposeCount = 0

    init(
        generation: UInt64,
        eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) {
        self.generation = generation
        self.eventHandler = eventHandler
    }

    func requestOffer() async throws -> String {
        if let pendingOfferResult {
            self.pendingOfferResult = nil
            return try pendingOfferResult.get()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                offerContinuation = $0
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelOffer()
            }
        }
    }

    func applyAnswer(_ sdp: String) async throws {
        applyAnswerCount += 1
        inFlightAnswerSDP = sdp
        defer {
            inFlightAnswerSDP = nil
        }
        if let pendingAnswerResult {
            self.pendingAnswerResult = nil
            return try pendingAnswerResult.get()
        }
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
                answerContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelAnswer()
            }
        }
    }

    func setMuted(_ muted: Bool) async throws {
        muteRequests.append(muted)
    }

    func stopLocalMedia()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        localStopCount += 1
        if let localStopTask { return localStopTask }
        let task = Task { @MainActor in
            if let pendingLocalStopResult {
                self.pendingLocalStopResult = nil
                return pendingLocalStopResult
            }
            return await withCheckedContinuation {
                localStopContinuation = $0
            }
        }
        localStopTask = task
        return task
    }

    func closeTransport() -> Task<Void, Never> {
        closeCount += 1
        if let closeTask { return closeTask }
        let task = Task { @MainActor in }
        closeTask = task
        return task
    }

    func dispose() {
        disposeCount += 1
        pendingAnswerResult = nil
        cancelAnswer()
        inFlightAnswerSDP = nil
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }

    func resolveOffer(_ result: Result<String, VoiceMediaHostError>) {
        guard let offerContinuation else {
            pendingOfferResult = result
            return
        }
        self.offerContinuation = nil
        offerContinuation.resume(with: result.mapError { $0 as any Error })
    }

    func resolveAnswer(_ result: Result<Void, VoiceMediaHostError>) {
        guard let answerContinuation else {
            pendingAnswerResult = result
            return
        }
        self.answerContinuation = nil
        answerContinuation.resume(with: result.mapError { $0 as any Error })
    }

    func resolveLocalStop(
        _ result: Result<Void, VoiceMediaHostError>
    ) {
        guard let localStopContinuation else {
            pendingLocalStopResult = result
            return
        }
        self.localStopContinuation = nil
        localStopContinuation.resume(returning: result)
    }

    private func cancelOffer() {
        guard let offerContinuation else { return }
        self.offerContinuation = nil
        offerContinuation.resume(throwing: CancellationError())
    }

    private func cancelAnswer() {
        inFlightAnswerSDP = nil
        guard let answerContinuation else { return }
        self.answerContinuation = nil
        answerContinuation.resume(throwing: CancellationError())
    }
}

@MainActor
private final class IntegrationVoiceSleeper: LiveVoiceSleeping {
    private struct Request {
        let id: UInt64
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var nextID: UInt64 = 0
    private var requests: [Request] = []

    var activeDurations: [Duration] {
        requests.map(\.duration)
    }

    func sleep(for duration: Duration) async throws {
        nextID &+= 1
        let id = nextID
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                requests.append(
                    Request(
                        id: id,
                        duration: duration,
                        continuation: $0
                    )
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(id: id)
            }
        }
    }

    func fireFirst(duration: Duration) {
        guard let index = requests.firstIndex(where: {
            $0.duration == duration
        }) else {
            return XCTFail("No sleeper request for \(duration)")
        }
        requests.remove(at: index).continuation.resume()
    }

    private func cancel(id: UInt64) {
        guard let index = requests.firstIndex(where: {
            $0.id == id
        }) else { return }
        requests.remove(at: index).continuation.resume(
            throwing: CancellationError()
        )
    }
}

private final class IntegrationPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var value: PetPreferences

    init(_ value: PetPreferences) {
        self.value = value
    }

    func load() -> PetPreferences {
        lock.withLock { value }
    }

    func save(_ preferences: PetPreferences) {
        lock.withLock {
            value = preferences
        }
    }
}

private enum LiveVoiceIntegrationTestError: Error {
    case missingHost
    case outgoingEnded
    case unexpectedOutgoing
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
