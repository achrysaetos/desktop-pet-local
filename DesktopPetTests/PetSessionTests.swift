import AppKit
import Combine
import XCTest
@testable import DesktopPet

@MainActor
final class PetSessionTests: XCTestCase {
    func testVoiceStartEligibilityIsTheSinglePolicyAuthority() async {
        let disconnectedSession = makeConnectedSession(
            service: FakeCodexService(liveVoiceAvailability: .available),
            liveVoice: SessionVoiceHarness().coordinator
        )

        let noTaskService = FakeCodexService(liveVoiceAvailability: .available)
        let noTaskSession = PetSession(
            serviceFactory: { noTaskService },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "",
            liveVoice: SessionVoiceHarness().coordinator
        )
        await noTaskSession.connect()

        let switchingGate = ResponseGate()
        let switchingService = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread"],
            gatedStartRequestNumber: 2,
            startGate: switchingGate,
            liveVoiceAvailability: .available
        )
        let switchingSession = makeConnectedSession(
            service: switchingService,
            liveVoice: SessionVoiceHarness().coordinator
        )
        await switchingSession.connect()
        let replacement = Task { await switchingSession.newTask() }
        await switchingGate.waitUntilEntered()

        let submissionGate = ResponseGate()
        let submittingService = FakeCodexService(
            firstTurnGate: submissionGate,
            liveVoiceAvailability: .available
        )
        let submittingSession = makeConnectedSession(
            service: submittingService,
            liveVoice: SessionVoiceHarness().coordinator
        )
        await submittingSession.connect()
        submittingSession.composerText = "ordinary prompt"
        let submission = Task { await submittingSession.send() }
        await submissionGate.waitUntilEntered()

        let activeService = FakeCodexService(liveVoiceAvailability: .available)
        let activeSession = makeConnectedSession(
            service: activeService,
            liveVoice: SessionVoiceHarness().coordinator
        )
        await activeSession.connect()
        activeSession.receive(
            .turnStarted(threadId: "live-thread", turnId: "ordinary-turn")
        )

        let eligibleService = FakeCodexService(liveVoiceAvailability: .available)
        let eligibleSession = makeConnectedSession(
            service: eligibleService,
            liveVoice: SessionVoiceHarness().coordinator
        )
        await eligibleSession.connect()

        let cases: [(String, PetSession, VoiceStartEligibility, String)] = [
            (
                "disconnected",
                disconnectedSession,
                .unavailable(.notConnected),
                "Connect to Codex to use Live Voice."
            ),
            (
                "no task",
                noTaskSession,
                .blocked("Choose a task before starting Live Voice."),
                "Choose a task before starting Live Voice."
            ),
            (
                "switching",
                switchingSession,
                .blocked("Wait for the task switch to finish before starting Live Voice."),
                "Wait for the task switch to finish before starting Live Voice."
            ),
            (
                "submitting",
                submittingSession,
                .blocked("Wait for Desktop Pet to finish preparing before starting Live Voice."),
                "Wait for Desktop Pet to finish preparing before starting Live Voice."
            ),
            (
                "active ordinary turn",
                activeSession,
                .blocked("Wait for the active task to finish before starting Live Voice."),
                "Wait for the active task to finish before starting Live Voice."
            ),
            (
                "eligible",
                eligibleSession,
                .eligible(threadID: "live-thread"),
                "Start a live voice conversation."
            ),
        ]

        for (name, session, expectedEligibility, expectedHelp) in cases {
            let eligibility = session.voiceStartEligibility
            XCTAssertEqual(eligibility, expectedEligibility, name)
            let control = ConversationLiveVoiceControlPolicy.microphone(
                presentation: session.liveVoice.presentation,
                eligibility: eligibility
            )
            XCTAssertEqual(control.help, expectedHelp, name)
            XCTAssertEqual(
                control.isEnabled,
                expectedEligibility == .eligible(threadID: "live-thread"),
                name
            )
        }

        await switchingGate.open()
        await replacement.value
        await submissionGate.open()
        _ = await submission.value
    }

    func testVoiceStartRequiresVersionedDisclosure() async {
        let unacceptedDisclosureIDs: [String?] = [
            nil,
            "codex-0.144.0-sqlite-v1",
        ]
        var staleSession: PetSession?
        var staleStore: InMemoryPetPreferencesStore?

        for disclosureID in unacceptedDisclosureIDs {
            let fixture = await makeConnectedVoiceDisclosureSession(
                disclosureID: disclosureID
            )

            XCTAssertTrue(fixture.session.needsVoiceDisclosure)
            XCTAssertFalse(fixture.session.startVoice())
            XCTAssertTrue(fixture.harness.hosts.isEmpty)

            if disclosureID != nil {
                staleSession = fixture.session
                staleStore = fixture.store
            }
        }

        guard let session = staleSession, let store = staleStore else {
            XCTFail("Missing stale-disclosure fixture")
            return
        }

        session.acceptVoiceDisclosure()

        XCTAssertEqual(
            store.load().voiceDisclosureID,
            LiveVoiceDisclosure.currentID
        )

        let reloadedService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let reloadedHarness = SessionVoiceHarness()
        let reloadedSession = PetSession(
            serviceFactory: { reloadedService },
            preferencesStore: store,
            cwd: "/tmp",
            liveVoice: reloadedHarness.coordinator
        )
        await reloadedSession.connect()

        XCTAssertFalse(session.needsVoiceDisclosure)
        XCTAssertFalse(reloadedSession.needsVoiceDisclosure)
        XCTAssertTrue(reloadedSession.startVoice())
        XCTAssertEqual(reloadedHarness.hosts.count, 1)
    }

    func testVoiceStartUsesExactConnectionSelectionAndOrdinaryTurnAuthority() async {
        let availableService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let availableHarness = SessionVoiceHarness()
        let availableSession = makeConnectedSession(
            service: availableService,
            liveVoice: availableHarness.coordinator
        )

        XCTAssertFalse(availableSession.startVoice())
        XCTAssertEqual(
            availableSession.liveVoice.state,
            .unavailable(.notConnected)
        )
        await availableSession.connect()
        XCTAssertEqual(availableSession.liveVoice.state, .idle)
        XCTAssertTrue(availableSession.startVoice())
        XCTAssertEqual(availableHarness.hosts.count, 1)
        XCTAssertFalse(availableSession.startVoice())

        let unavailable = LiveVoiceAvailability.unavailable(
            .unsupportedCodexVersion(expected: "0.145.0", detected: "0.144.4")
        )
        let unavailableService = FakeCodexService(
            liveVoiceAvailability: unavailable
        )
        let unavailableHarness = SessionVoiceHarness()
        let unavailableSession = makeConnectedSession(
            service: unavailableService,
            liveVoice: unavailableHarness.coordinator
        )
        await unavailableSession.connect()

        XCTAssertFalse(unavailableSession.startVoice())
        XCTAssertEqual(
            unavailableSession.liveVoice.state,
            .unavailable(
                .unsupportedCodexVersion(
                    expected: "0.145.0",
                    detected: "0.144.4"
                )
            )
        )

        let noTaskService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let noTaskHarness = SessionVoiceHarness()
        let noTaskSession = PetSession(
            serviceFactory: { noTaskService },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "",
            liveVoice: noTaskHarness.coordinator
        )
        await noTaskSession.connect()
        XCTAssertFalse(noTaskSession.startVoice())
        XCTAssertTrue(noTaskHarness.hosts.isEmpty)

        let petTurnService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let petTurnHarness = SessionVoiceHarness()
        let petTurnSession = makeConnectedSession(
            service: petTurnService,
            liveVoice: petTurnHarness.coordinator
        )
        await petTurnSession.connect()
        petTurnSession.composerText = "ordinary text turn"
        let petTurnDidSend = await petTurnSession.send()
        XCTAssertTrue(petTurnDidSend)
        XCTAssertNotNil(petTurnSession.petOwnedTurnID)
        XCTAssertFalse(petTurnSession.startVoice())
        XCTAssertTrue(petTurnHarness.hosts.isEmpty)

        let externalTurnService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let externalTurnHarness = SessionVoiceHarness()
        let externalTurnSession = makeConnectedSession(
            service: externalTurnService,
            liveVoice: externalTurnHarness.coordinator
        )
        await externalTurnSession.connect()
        externalTurnSession.receive(
            .turnStarted(threadId: "live-thread", turnId: "delegated-turn")
        )
        XCTAssertNil(externalTurnSession.petOwnedTurnID)
        XCTAssertTrue(externalTurnSession.isTurnActive)
        XCTAssertFalse(externalTurnSession.startVoice())
        XCTAssertTrue(externalTurnHarness.hosts.isEmpty)
    }

    func testVoiceStartRejectsSwitchingAndSubmittingAndHonorsRetryGate() async {
        let selectionGate = ResponseGate()
        let selectionService = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread"],
            gatedStartRequestNumber: 2,
            startGate: selectionGate,
            liveVoiceAvailability: .available
        )
        let selectionHarness = SessionVoiceHarness()
        let selectionSession = makeConnectedSession(
            service: selectionService,
            liveVoice: selectionHarness.coordinator
        )
        await selectionSession.connect()

        let replacement = Task { await selectionSession.newTask() }
        await selectionGate.waitUntilEntered()
        XCTAssertTrue(selectionSession.isSwitchingThread)
        XCTAssertFalse(selectionSession.startVoice())
        await selectionGate.open()
        await replacement.value
        XCTAssertTrue(selectionHarness.hosts.isEmpty)

        let turnGate = ResponseGate()
        let submittingService = FakeCodexService(
            firstTurnGate: turnGate,
            liveVoiceAvailability: .available
        )
        let submittingHarness = SessionVoiceHarness()
        let submittingSession = makeConnectedSession(
            service: submittingService,
            liveVoice: submittingHarness.coordinator
        )
        await submittingSession.connect()
        submittingSession.composerText = "ordinary prompt"
        let submission = Task { await submittingSession.send() }
        await turnGate.waitUntilEntered()
        XCTAssertTrue(submittingSession.isSubmittingInput)
        XCTAssertFalse(submittingSession.startVoice())
        await turnGate.open()
        _ = await submission.value
        XCTAssertTrue(submittingHarness.hosts.isEmpty)

        let retryService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let retryHarness = SessionVoiceHarness()
        let retrySession = makeConnectedSession(
            service: retryService,
            liveVoice: retryHarness.coordinator
        )
        await retrySession.connect()
        XCTAssertTrue(retrySession.startVoice())
        let firstHost = retryHarness.hosts[0]
        firstHost.emit(
            .failure(
                generation: firstHost.generation,
                message: "Retryable media failure"
            )
        )
        await eventually {
            retrySession.liveVoice.presentation.canRetry
        }
        XCTAssertTrue(retrySession.startVoice())
        XCTAssertEqual(retryHarness.hosts.count, 2)

        let reconnectService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let reconnectHarness = SessionVoiceHarness()
        let reconnectSession = makeConnectedSession(
            service: reconnectService,
            liveVoice: reconnectHarness.coordinator
        )
        await reconnectSession.connect()
        XCTAssertTrue(reconnectSession.startVoice())
        reconnectSession.receive(
            .realtimeProtocolError(
                threadID: "live-thread",
                message: "Protocol ownership is uncertain"
            )
        )
        await eventually {
            if case let .failed(failure) = reconnectSession.liveVoice.state {
                return failure.retryGate == .reconnectRequired
            }
            return false
        }
        XCTAssertFalse(reconnectSession.startVoice())
        XCTAssertEqual(reconnectHarness.hosts.count, 1)
    }

    func testRealtimeRoutingReturnsBeforeHostAndRemoteContinuations() async {
        let answerGate = ResponseGate()
        let stopGate = ResponseGate()
        let service = FakeCodexService(
            liveVoiceAvailability: .available,
            stopRealtimeGate: stopGate
        )
        let harness = SessionVoiceHarness(answerGate: answerGate)
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        XCTAssertTrue(session.startVoice())
        await eventually {
            await service.realtimeStartRequests.count == 1
        }
        let realtimeStartRequest = await service.realtimeStartRequests.first
        XCTAssertEqual(realtimeStartRequest?.voice, .cove)

        let answerEmission = Task {
            await service.emit(
                .realtime(
                    .sdp(threadID: "live-thread", value: "answer-sdp")
                )
            )
        }
        await answerEmission.value
        await answerGate.waitUntilEntered()
        XCTAssertEqual(
            harness.hosts[0].applyAnswerRequests,
            ["answer-sdp"]
        )

        let errorEmission = Task {
            await service.emit(
                .realtimeProtocolError(
                    threadID: "live-thread",
                    message: "bad realtime payload"
                )
            )
        }
        await errorEmission.value
        XCTAssertEqual(session.liveVoice.state, .stopping)
        await stopGate.waitUntilEntered()
        let realtimeStopRequests = await service.realtimeStopRequests
        XCTAssertEqual(realtimeStopRequests, ["live-thread"])

        await answerGate.open()
        await stopGate.open()
        await service.emit(
            .realtime(
                .closed(
                    threadID: "live-thread",
                    reason: .requested
                )
            )
        )
    }

    func testStaleServiceCallbacksCannotCrossReconnectOrShutdownGeneration() async {
        let oldService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let newService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let serviceFactory = SequentialCodexServiceFactory(
            services: [oldService, newService]
        )
        let answerGate = ResponseGate()
        let harness = SessionVoiceHarness(answerGate: answerGate)
        let session = PetSession(
            serviceFactory: { serviceFactory.makeService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp",
            liveVoice: harness.coordinator
        )
        await session.connect()
        XCTAssertEqual(session.threadInfo?.id, "live-thread")

        let staleSDPGate = ResponseGate()
        let staleCaptionGate = ResponseGate()
        let staleCloseGate = ResponseGate()
        let staleProtocolGate = ResponseGate()
        let staleDisconnectGate = ResponseGate()
        let staleSDP = Task {
            await oldService.emit(
                .realtime(
                    .sdp(
                        threadID: "live-thread",
                        value: "stale-answer-sdp"
                    )
                ),
                after: staleSDPGate
            )
        }
        let staleCaption = Task {
            await oldService.emit(
                .realtime(
                    .transcriptDone(
                        threadID: "live-thread",
                        role: .assistant,
                        text: BoundedRealtimeText(
                            value: "stale private caption",
                            wasTruncated: false
                        )
                    )
                ),
                after: staleCaptionGate
            )
        }
        let staleClose = Task {
            await oldService.emit(
                .realtime(
                    .closed(
                        threadID: "live-thread",
                        reason: .requested
                    )
                ),
                after: staleCloseGate
            )
        }
        let staleProtocol = Task {
            await oldService.emit(
                .realtimeProtocolError(
                    threadID: nil,
                    message: "stale threadless protocol error"
                ),
                after: staleProtocolGate
            )
        }
        let staleDisconnect = Task {
            await oldService.emit(
                .disconnected("stale old service disconnect"),
                after: staleDisconnectGate
            )
        }
        await staleSDPGate.waitUntilEntered()
        await staleCaptionGate.waitUntilEntered()
        await staleCloseGate.waitUntilEntered()
        await staleProtocolGate.waitUntilEntered()
        await staleDisconnectGate.waitUntilEntered()

        await session.reconnect()
        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        let currentConnectionInfo = ConnectionInfo(
            codexVersion: "current",
            codexHome: "/current",
            userAgent: "current",
            warning: nil,
            liveVoiceAvailability: .available
        )
        await newService.emit(.connected(currentConnectionInfo))
        XCTAssertEqual(session.connectionInfo, currentConnectionInfo)
        XCTAssertTrue(session.startVoice())
        await eventually {
            await newService.realtimeStartRequests.count == 1
        }
        await newService.emit(
            .realtime(
                .started(
                    threadID: "live-thread",
                    sessionID: "live-thread",
                    version: .v3
                )
            )
        )

        await staleSDPGate.open()
        await staleSDP.value
        await newService.emit(
            .realtime(
                .sdp(
                    threadID: "live-thread",
                    value: "current-answer-sdp"
                )
            )
        )
        await eventually {
            harness.hosts[0].applyAnswerRequests.isEmpty == false
        }
        XCTAssertEqual(
            harness.hosts[0].applyAnswerRequests,
            ["current-answer-sdp"]
        )
        await answerGate.open()

        let host = harness.hosts[0]
        host.emit(.captureStarted(generation: host.generation))
        host.emit(
            .peerState(
                generation: host.generation,
                state: .connected
            )
        )
        await eventually {
            session.liveVoice.state == .listening(muted: false)
        }

        await staleCaptionGate.open()
        await staleCaption.value
        XCTAssertNil(session.liveVoice.presentation.assistantCaption)

        await staleCloseGate.open()
        await staleClose.value
        XCTAssertEqual(
            session.liveVoice.state,
            .listening(muted: false)
        )

        await staleProtocolGate.open()
        await staleProtocol.value
        XCTAssertEqual(
            session.liveVoice.state,
            .listening(muted: false)
        )
        XCTAssertNil(session.lastError)
        XCTAssertNil(session.operationalError)

        await staleDisconnectGate.open()
        await staleDisconnect.value
        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        XCTAssertNil(session.lastError)

        await newService.emit(
            .realtime(
                .transcriptDone(
                    threadID: "live-thread",
                    role: .assistant,
                    text: BoundedRealtimeText(
                        value: "current caption",
                        wasTruncated: false
                    )
                )
            )
        )
        XCTAssertEqual(
            session.liveVoice.presentation.assistantCaption?.text,
            "current caption"
        )

        let afterShutdownGate = ResponseGate()
        let afterShutdown = Task {
            await newService.emit(
                .connected(
                    ConnectionInfo(
                        codexVersion: "stale",
                        codexHome: "/stale",
                        userAgent: "stale",
                        warning: "stale callback",
                        liveVoiceAvailability: .available
                    )
                ),
                after: afterShutdownGate
            )
        }
        await afterShutdownGate.waitUntilEntered()
        await session.shutdown()

        await afterShutdownGate.open()
        await afterShutdown.value
        XCTAssertEqual(session.connectionState, .disconnected)
        XCTAssertNil(session.connectionInfo)
        XCTAssertNil(session.threadInfo)
        XCTAssertEqual(
            session.liveVoice.state,
            .unavailable(.notConnected)
        )
    }

    func testConnectClaimsTransitionBeforeLocalStopAndRejectsSecondConnect() async {
        let localStopGate = ResponseGate()
        let initialService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let acceptedService = FakeCodexService(
            resumeBehavior: .unavailable,
            startedThreadIDs: ["accepted-thread"],
            liveVoiceAvailability: .available
        )
        let rejectedService = FakeCodexService(
            resumeBehavior: .unavailable,
            startedThreadIDs: ["rejected-thread"],
            liveVoiceAvailability: .available
        )
        let serviceFactory = SequentialCodexServiceFactory(
            services: [initialService, acceptedService, rejectedService]
        )
        let harness = SessionVoiceHarness(localStopGate: localStopGate)
        let session = PetSession(
            serviceFactory: { serviceFactory.makeService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp",
            liveVoice: harness.coordinator
        )
        await session.connect()
        await startListening(
            session: session,
            service: initialService,
            harness: harness
        )

        let firstConnect = Task { await session.connect() }
        await localStopGate.waitUntilEntered()
        XCTAssertEqual(session.connectionState, .connecting)

        let secondConnect = Task { await session.connect() }
        await Task.yield()
        await localStopGate.open()
        await firstConnect.value
        await secondConnect.value

        let acceptedConnects = await acceptedService.connectRequests
        let rejectedConnects = await rejectedService.connectRequests
        XCTAssertEqual(acceptedConnects, 1)
        XCTAssertEqual(rejectedConnects, 0)
        XCTAssertEqual(session.threadInfo?.id, "accepted-thread")
    }

    func testShutdownSealsGatedConnectAgainstStaleSuccess() async {
        let connectGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["stale-success-thread"],
            liveVoiceAvailability: .available,
            connectGate: connectGate
        )
        let session = makeConnectedSession(service: service)

        let connection = Task { await session.connect() }
        await connectGate.waitUntilEntered()
        await session.shutdown()
        await connectGate.open()
        await connection.value

        XCTAssertEqual(session.connectionState, .disconnected)
        XCTAssertNil(session.connectionInfo)
        XCTAssertNil(session.threadInfo)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(
            session.liveVoice.state,
            .unavailable(.notConnected)
        )
    }

    func testShutdownSealsGatedConnectAgainstStaleFailure() async {
        let connectGate = ResponseGate()
        let service = FakeCodexService(
            liveVoiceAvailability: .available,
            connectGate: connectGate,
            connectError: .connectFailed
        )
        let session = makeConnectedSession(service: service)

        let connection = Task { await session.connect() }
        await connectGate.waitUntilEntered()
        await session.shutdown()
        await connectGate.open()
        await connection.value

        XCTAssertEqual(session.connectionState, .disconnected)
        XCTAssertNil(session.connectionInfo)
        XCTAssertNil(session.threadInfo)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(
            session.liveVoice.state,
            .unavailable(.notConnected)
        )
    }

    func testCurrentGatedConnectStillCommits() async {
        let connectGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["current-thread"],
            liveVoiceAvailability: .available,
            connectGate: connectGate
        )
        let session = makeConnectedSession(service: service)

        let connection = Task { await session.connect() }
        await connectGate.waitUntilEntered()
        XCTAssertEqual(session.connectionState, .connecting)
        await connectGate.open()
        await connection.value

        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.threadInfo?.id, "current-thread")
        XCTAssertNotNil(session.connectionInfo)
        XCTAssertNil(session.lastError)
    }

    func testRealtimeCaptionsAndVoiceFailureStayOutOfSessionAndPreferences() async {
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(
                selectedFolderPath: "/tmp",
                threadID: nil,
                keepsLatestReplyVisible: false,
                voiceDisclosureID: LiveVoiceDisclosure.currentID
            )
        )
        let service = FakeCodexService(
            recentThreads: [
                ThreadSummary(
                    id: "live-thread",
                    name: "Task",
                    preview: "Visible ordinary history",
                    cwd: "/tmp",
                    recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
                ),
            ],
            liveVoiceAvailability: .available
        )
        let harness = SessionVoiceHarness()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: "/tmp",
            liveVoice: harness.coordinator
        )
        await session.connect()
        session.composerText = "draft survives voice"
        await startListening(
            session: session,
            service: service,
            harness: harness
        )

        let response = session.responseText
        let revision = session.presentationState.responseRevision
        let recent = session.recentThreads
        let preferences = store.load()
        let lastError = session.lastError
        let operationalError = session.operationalError

        session.receive(
            .realtime(
                .transcriptDelta(
                    threadID: "live-thread",
                    role: .user,
                    delta: BoundedRealtimeText(
                        value: "private user caption",
                        wasTruncated: false
                    )
                )
            )
        )
        session.receive(
            .realtime(
                .transcriptDone(
                    threadID: "live-thread",
                    role: .assistant,
                    text: BoundedRealtimeText(
                        value: "private assistant caption",
                        wasTruncated: false
                    )
                )
            )
        )
        XCTAssertEqual(
            session.liveVoice.presentation.userCaption?.text,
            "private user caption"
        )
        XCTAssertEqual(
            session.liveVoice.presentation.assistantCaption?.text,
            "private assistant caption"
        )
        session.receive(
            .realtime(
                .error(
                    threadID: "live-thread",
                    message: BoundedRealtimeText(
                        value: "voice-local failure",
                        wasTruncated: false
                    )
                )
            )
        )

        XCTAssertEqual(session.composerText, "draft survives voice")
        XCTAssertEqual(session.responseText, response)
        XCTAssertEqual(session.presentationState.responseRevision, revision)
        XCTAssertEqual(session.recentThreads, recent)
        XCTAssertEqual(store.load(), preferences)
        XCTAssertEqual(session.lastError, lastError)
        XCTAssertEqual(session.operationalError, operationalError)
    }

    func testVoiceBlocksProgrammaticSendAcrossActiveStatesButNotTerminalStates() async {
        let localStopGate = ResponseGate()
        let service = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let harness = SessionVoiceHarness(localStopGate: localStopGate)
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        session.composerText = "programmatic draft"
        XCTAssertTrue(session.startVoice())

        XCTAssertEqual(session.liveVoice.state, .requestingPermission)
        let permissionDidSend = await session.send()
        XCTAssertFalse(permissionDidSend)
        XCTAssertEqual(session.composerText, "programmatic draft")

        let host = harness.hosts[0]
        host.emit(.captureStarted(generation: host.generation))
        XCTAssertEqual(session.liveVoice.state, .connecting)
        let connectingDidSend = await session.send()
        XCTAssertFalse(connectingDidSend)
        XCTAssertEqual(session.composerText, "programmatic draft")

        await finishListeningStartup(
            session: session,
            service: service,
            harness: harness
        )
        XCTAssertEqual(session.liveVoice.state, .listening(muted: false))
        let listeningDidSend = await session.send()
        XCTAssertFalse(listeningDidSend)

        session.receive(
            .realtime(
                .transcriptDelta(
                    threadID: "live-thread",
                    role: .assistant,
                    delta: BoundedRealtimeText(
                        value: "speaking",
                        wasTruncated: false
                    )
                )
            )
        )
        XCTAssertEqual(session.liveVoice.state, .speaking(muted: false))
        let speakingDidSend = await session.send()
        XCTAssertFalse(speakingDidSend)

        session.toggleVoiceMute()
        await eventually {
            session.liveVoice.state == .speaking(muted: true)
        }
        let mutedDidSend = await session.send()
        XCTAssertFalse(mutedDidSend)

        session.endVoice()
        XCTAssertEqual(session.liveVoice.state, .stopping)
        let stoppingDidSend = await session.send()
        XCTAssertFalse(stoppingDidSend)
        XCTAssertEqual(session.composerText, "programmatic draft")
        let blockedTurnRequests = await service.turnRequests
        XCTAssertTrue(blockedTurnRequests.isEmpty)

        await localStopGate.open()
        await eventually {
            await service.realtimeStopRequests == ["live-thread"]
        }
        session.receive(
            .realtime(
                .closed(threadID: "live-thread", reason: .requested)
            )
        )
        await eventually {
            session.liveVoice.state == .idle
        }
        let terminalDidSend = await session.send()
        XCTAssertTrue(terminalDidSend)
        let terminalTurnRequests = await service.turnRequests
        XCTAssertEqual(terminalTurnRequests.count, 1)

        let unavailableService = FakeCodexService(
            liveVoiceAvailability: .unavailable(.notConnected)
        )
        let unavailableHarness = SessionVoiceHarness()
        let unavailableSession = makeConnectedSession(
            service: unavailableService,
            liveVoice: unavailableHarness.coordinator
        )
        await unavailableSession.connect()
        unavailableSession.composerText = "text remains available"
        XCTAssertFalse(unavailableSession.startVoice())
        let unavailableDidSend = await unavailableSession.send()
        XCTAssertTrue(unavailableDidSend)

        let failedService = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let failedHarness = SessionVoiceHarness()
        let failedSession = makeConnectedSession(
            service: failedService,
            liveVoice: failedHarness.coordinator
        )
        await failedSession.connect()
        XCTAssertTrue(failedSession.startVoice())
        let failedHost = failedHarness.hosts[0]
        failedHost.emit(
            .failure(
                generation: failedHost.generation,
                message: "Retryable permission failure"
            )
        )
        await eventually {
            failedSession.liveVoice.presentation.canRetry
        }
        failedSession.composerText = "failed voice permits text"
        let failedDidSend = await failedSession.send()
        XCTAssertTrue(failedDidSend)
    }

    func testSelectionWaitsForVoiceTeardownAndFailureDoesNotRestartVoice() async throws {
        let log = SessionVoiceActionLog()
        let localStopGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "new-thread"],
            failingStartRequestNumbers: [2],
            liveVoiceAvailability: .available,
            actionLog: log
        )
        let harness = SessionVoiceHarness(
            localStopGate: localStopGate,
            actionLog: log
        )
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        await startListening(
            session: session,
            service: service,
            harness: harness
        )
        log.clear()

        let replacement = Task { await session.newTask() }
        await eventually {
            log.entries.contains("local.stop")
        }
        XCTAssertFalse(log.entries.contains("remote.stop"))
        XCTAssertEqual(
            Array(log.entries.prefix(1)),
            ["local.stop"]
        )
        XCTAssertFalse(log.entries.contains("service.startThread.2"))
        XCTAssertEqual(session.threadInfo?.id, "live-thread")

        await localStopGate.open()
        await eventually {
            log.entries.contains("remote.stop")
        }
        await replacement.value

        XCTAssertEqual(
            session.voiceStartEligibility,
            .blocked("Live Voice is stopping.")
        )
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        XCTAssertNotNil(session.lastError)
        XCTAssertEqual(harness.hosts.count, 1)
        XCTAssertEqual(session.liveVoice.state, .stopping)

        session.receive(
            .realtime(
                .closed(threadID: "live-thread", reason: .requested)
            )
        )
        await eventually {
            session.liveVoice.state == .idle
        }

        let localStopIndex = try XCTUnwrap(
            log.entries.firstIndex(of: "local.stop")
        )
        let startIndex = try XCTUnwrap(
            log.entries.firstIndex(of: "service.startThread.2")
        )
        XCTAssertLessThan(localStopIndex, startIndex)
    }

    func testFolderAndRecentSelectionInvalidateVoiceBeforeServiceOperation() async throws {
        let firstFolder = try makeTemporaryDirectory()
        let secondFolder = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }

        let folderLog = SessionVoiceActionLog()
        let folderLocalStopGate = ResponseGate()
        let folderService = FakeCodexService(
            startedThreadIDs: ["live-thread", "folder-thread"],
            liveVoiceAvailability: .available,
            actionLog: folderLog
        )
        let folderHarness = SessionVoiceHarness(
            localStopGate: folderLocalStopGate,
            actionLog: folderLog
        )
        let folderSession = PetSession(
            serviceFactory: { folderService },
            preferencesStore: InMemoryPetPreferencesStore(
                preferences: PetPreferences(
                    selectedFolderPath: firstFolder.path,
                    voiceDisclosureID: LiveVoiceDisclosure.currentID
                )
            ),
            cwd: "",
            liveVoice: folderHarness.coordinator
        )
        await folderSession.connect()
        await startListening(
            session: folderSession,
            service: folderService,
            harness: folderHarness
        )
        let folderGeneration = folderHarness.hosts[0].generation
        folderLog.clear()

        let folderChange = Task {
            await folderSession.selectFolder(secondFolder)
        }
        await eventually {
            folderLog.entries.contains("local.stop")
        }
        XCTAssertFalse(folderLog.entries.contains("remote.stop"))
        XCTAssertEqual(folderSession.liveVoice.state, .stopping)
        XCTAssertFalse(
            folderLog.entries.contains("service.startThread.2")
        )
        await folderLocalStopGate.open()
        await eventually {
            folderLog.entries.contains("remote.stop")
        }
        await eventually {
            folderLog.entries.contains("service.startThread.2")
                && folderSession.threadInfo?.id == "folder-thread"
                && !folderSession.isSwitchingThread
        }
        XCTAssertEqual(folderSession.threadInfo?.id, "folder-thread")
        XCTAssertEqual(
            folderSession.voiceStartEligibility,
            .blocked("Live Voice is stopping.")
        )
        folderHarness.hosts[0].emit(
            .peerState(
                generation: folderGeneration,
                state: .connected
            )
        )
        XCTAssertEqual(folderSession.liveVoice.state, .stopping)
        await folderService.emit(
            .realtime(
                .closed(
                    threadID: "live-thread",
                    reason: .requested
                )
            )
        )
        await folderChange.value

        XCTAssertEqual(folderSession.threadInfo?.id, "folder-thread")
        XCTAssertEqual(folderHarness.hosts.count, 1)
        await eventually {
            folderSession.liveVoice.state == .idle
        }
        XCTAssertEqual(folderSession.liveVoice.state, .idle)
        let folderLocalStopIndex = try XCTUnwrap(
            folderLog.entries.firstIndex(of: "local.stop")
        )
        let folderStartIndex = try XCTUnwrap(
            folderLog.entries.firstIndex(of: "service.startThread.2")
        )
        XCTAssertLessThan(folderLocalStopIndex, folderStartIndex)

        let recentSummary = ThreadSummary(
            id: "recent-thread",
            name: "Recent task",
            preview: "Resume this",
            cwd: "/tmp",
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let recentLog = SessionVoiceActionLog()
        let recentLocalStopGate = ResponseGate()
        let recentService = FakeCodexService(
            recentThreads: [recentSummary],
            liveVoiceAvailability: .available,
            actionLog: recentLog
        )
        let recentHarness = SessionVoiceHarness(
            localStopGate: recentLocalStopGate,
            actionLog: recentLog
        )
        let recentSession = makeConnectedSession(
            service: recentService,
            liveVoice: recentHarness.coordinator
        )
        await recentSession.connect()
        await startListening(
            session: recentSession,
            service: recentService,
            harness: recentHarness
        )
        let recentGeneration = recentHarness.hosts[0].generation
        recentLog.clear()

        let recentChange = Task {
            await recentSession.resumeRecentThread(recentSummary)
        }
        await eventually {
            recentLog.entries.contains("local.stop")
        }
        XCTAssertFalse(recentLog.entries.contains("remote.stop"))
        XCTAssertEqual(recentSession.liveVoice.state, .stopping)
        XCTAssertFalse(
            recentLog.entries.contains("service.resumeThread.1")
        )
        await recentLocalStopGate.open()
        await eventually {
            recentLog.entries.contains("remote.stop")
        }
        await eventually {
            recentLog.entries.contains("service.resumeThread.1")
                && recentSession.threadInfo?.id == "recent-thread"
                && !recentSession.isSwitchingThread
        }
        XCTAssertEqual(recentSession.threadInfo?.id, "recent-thread")
        XCTAssertEqual(
            recentSession.voiceStartEligibility,
            .blocked("Live Voice is stopping.")
        )
        recentHarness.hosts[0].emit(
            .captureStarted(generation: recentGeneration)
        )
        XCTAssertEqual(recentSession.liveVoice.state, .stopping)
        await recentService.emit(
            .realtime(
                .closed(
                    threadID: "live-thread",
                    reason: .requested
                )
            )
        )
        await recentChange.value

        XCTAssertEqual(recentSession.threadInfo?.id, "recent-thread")
        XCTAssertEqual(recentHarness.hosts.count, 1)
        await eventually {
            recentSession.liveVoice.state == .idle
        }
        XCTAssertEqual(recentSession.liveVoice.state, .idle)
        let recentLocalStopIndex = try XCTUnwrap(
            recentLog.entries.firstIndex(of: "local.stop")
        )
        let recentResumeIndex = try XCTUnwrap(
            recentLog.entries.firstIndex(of: "service.resumeThread.1")
        )
        XCTAssertLessThan(recentLocalStopIndex, recentResumeIndex)
    }

    func testShutdownAndReconnectStopLocallyBeforeDisconnectAndNeverRestartVoice() async throws {
        let shutdownLog = SessionVoiceActionLog()
        let shutdownLocalGate = ResponseGate()
        let shutdownService = FakeCodexService(
            liveVoiceAvailability: .available,
            actionLog: shutdownLog
        )
        let shutdownHarness = SessionVoiceHarness(
            localStopGate: shutdownLocalGate,
            actionLog: shutdownLog
        )
        let shutdownSession = makeConnectedSession(
            service: shutdownService,
            liveVoice: shutdownHarness.coordinator
        )
        await shutdownSession.connect()
        await startListening(
            session: shutdownSession,
            service: shutdownService,
            harness: shutdownHarness
        )
        shutdownLog.clear()

        let shutdown = Task { await shutdownSession.shutdown() }
        await eventually {
            shutdownLog.entries.contains("local.stop")
        }
        XCTAssertFalse(shutdownLog.entries.contains("service.disconnect"))
        await shutdownLocalGate.open()
        await shutdown.value

        let localStopIndex = try XCTUnwrap(
            shutdownLog.entries.firstIndex(of: "local.stop")
        )
        let remoteStopIndex = try XCTUnwrap(
            shutdownLog.entries.firstIndex(of: "remote.stop")
        )
        let disconnectIndex = try XCTUnwrap(
            shutdownLog.entries.firstIndex(of: "service.disconnect")
        )
        XCTAssertLessThan(localStopIndex, remoteStopIndex)
        XCTAssertLessThan(remoteStopIndex, disconnectIndex)
        XCTAssertEqual(
            shutdownSession.liveVoice.state,
            .unavailable(.notConnected)
        )
        XCTAssertEqual(shutdownHarness.hosts.count, 1)

        let reconnectLog = SessionVoiceActionLog()
        let reconnectService = FakeCodexService(
            startedThreadIDs: ["live-thread", "reconnected-thread"],
            liveVoiceAvailability: .available,
            actionLog: reconnectLog
        )
        let reconnectHarness = SessionVoiceHarness(actionLog: reconnectLog)
        let reconnectSession = makeConnectedSession(
            service: reconnectService,
            liveVoice: reconnectHarness.coordinator
        )
        await reconnectSession.connect()
        await startListening(
            session: reconnectSession,
            service: reconnectService,
            harness: reconnectHarness
        )
        reconnectLog.clear()

        await reconnectSession.reconnect()

        XCTAssertEqual(reconnectHarness.hosts.count, 1)
        XCTAssertEqual(reconnectSession.liveVoice.state, .idle)
        XCTAssertEqual(reconnectSession.threadInfo?.id, "live-thread")
        let reconnectLocalIndex = try XCTUnwrap(
            reconnectLog.entries.firstIndex(of: "local.stop")
        )
        let reconnectRemoteIndex = try XCTUnwrap(
            reconnectLog.entries.firstIndex(of: "remote.stop")
        )
        let reconnectDisconnectIndex = try XCTUnwrap(
            reconnectLog.entries.firstIndex(of: "service.disconnect")
        )
        XCTAssertLessThan(reconnectLocalIndex, reconnectRemoteIndex)
        XCTAssertLessThan(reconnectRemoteIndex, reconnectDisconnectIndex)
    }

    func testShutdownWaitsForTerminalHostDisposalBeforeReturning() async throws {
        let actionLog = SessionVoiceActionLog()
        let transportCloseGate = ResponseGate()
        let service = FakeCodexService(
            liveVoiceAvailability: .available,
            actionLog: actionLog
        )
        let harness = SessionVoiceHarness(
            transportCloseGate: transportCloseGate,
            actionLog: actionLog
        )
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        await startListening(
            session: session,
            service: service,
            harness: harness
        )
        actionLog.clear()

        let shutdown = Task {
            await session.shutdown()
            actionLog.record("session.shutdown.returned")
        }
        await eventually {
            actionLog.entries.contains("host.close")
        }

        XCTAssertFalse(actionLog.entries.contains("host.dispose"))
        XCTAssertFalse(actionLog.entries.contains("session.shutdown.returned"))

        await transportCloseGate.open()
        await shutdown.value

        let closeIndex = try XCTUnwrap(actionLog.entries.firstIndex(of: "host.close"))
        let disposeIndex = try XCTUnwrap(actionLog.entries.firstIndex(of: "host.dispose"))
        let returnIndex = try XCTUnwrap(
            actionLog.entries.firstIndex(of: "session.shutdown.returned")
        )
        XCTAssertLessThan(closeIndex, disposeIndex)
        XCTAssertLessThan(disposeIndex, returnIndex)
    }

    func testSleepAndLockLifecycleEndDoNotRestartVoiceOnTheirOwn() async {
        let service = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let harness = SessionVoiceHarness()
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()

        for (reason, expectedHostCount) in [
            (LiveVoiceEndReason.systemSleep, 1),
            (.sessionLock, 2),
        ] {
            await startListening(
                session: session,
                service: service,
                harness: harness
            )
            let expectedStopCount =
                await service.realtimeStopRequests.count + 1
            session.liveVoice.end(reason: reason)

            XCTAssertEqual(session.liveVoice.state, .stopping)
            await eventually {
                await service.realtimeStopRequests.count
                    == expectedStopCount
            }
            await service.emit(
                .realtime(
                    .closed(
                        threadID: "live-thread",
                        reason: .requested
                    )
                )
            )
            await eventually {
                session.liveVoice.state == .idle
            }
            await Task.yield()
            await Task.yield()

            XCTAssertEqual(harness.hosts.count, expectedHostCount)
        }
    }

    func testDisconnectEventClearsRemoteUncertaintyWithoutDeadlockingEmitter() async {
        let service = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let harness = SessionVoiceHarness()
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        await startListening(
            session: session,
            service: service,
            harness: harness
        )

        let emission = Task {
            await service.emit(.disconnected("process exited"))
        }
        await emission.value

        XCTAssertEqual(session.connectionState, .disconnected)
        await eventually {
            session.liveVoice.state == .unavailable(.notConnected)
        }
        XCTAssertEqual(
            session.liveVoice.state,
            .unavailable(.notConnected)
        )
        let realtimeStopRequests = await service.realtimeStopRequests
        XCTAssertEqual(realtimeStopRequests, [])
    }

    func testDelegatedTurnAndApprovalRetainOrdinaryAuthorityDuringVoice() async {
        let service = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let harness = SessionVoiceHarness()
        let session = makeConnectedSession(
            service: service,
            liveVoice: harness.coordinator
        )
        await session.connect()
        await startListening(
            session: session,
            service: service,
            harness: harness
        )
        let request = PendingServerRequest(
            id: .integer(700),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "threadId": .string("live-thread"),
                "turnId": .string("delegated-turn"),
                "command": .string("git status"),
            ])
        )
        let externalTool: JSONValue = .object([
            "id": .string("external-tool"),
            "type": .string("commandExecution"),
            "command": .string("git status"),
        ])

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "delegated-turn")
        )
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "delegated-turn",
                item: externalTool
            )
        )
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "delegated-turn",
                itemId: "external-message",
                delta: "delegated private output"
            )
        )
        session.receive(.pendingRequest(request))

        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertEqual(session.presentationState.turnID, "delegated-turn")
        XCTAssertEqual(session.presentationState.activeToolCount, 1)
        XCTAssertEqual(session.healthState, .needsApproval)
        XCTAssertTrue(session.responseText.isEmpty)
        XCTAssertEqual(session.pendingRequests, [request])

        await session.answer(request, with: .approval(.accept))
        let responses = await service.responses
        XCTAssertEqual(responses.count, 1)
        let didStop = await session.stop()
        XCTAssertFalse(didStop)
        let interruptsAfterStop = await service.interruptRequests
        XCTAssertTrue(interruptsAfterStop.isEmpty)

        session.composerText = "ordinary draft"
        session.receive(
            .realtime(
                .transcriptDelta(
                    threadID: "live-thread",
                    role: .user,
                    delta: BoundedRealtimeText(
                        value: "unfinished utterance",
                        wasTruncated: false
                    )
                )
            )
        )
        session.endVoice()

        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "delegated-turn")
        XCTAssertEqual(session.composerText, "ordinary draft")
        XCTAssertTrue(session.responseText.isEmpty)
        XCTAssertFalse(
            String(describing: session.presentationState)
                .contains("unfinished utterance")
        )
        let turnRequests = await service.turnRequests
        let interruptsAfterEnd = await service.interruptRequests
        XCTAssertTrue(turnRequests.isEmpty)
        XCTAssertTrue(interruptsAfterEnd.isEmpty)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "delegated-turn",
                status: .completed,
                message: nil
            )
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.turnStatus, .completed)
    }

    func testLatestReplyPersistencePublishesAndSavesImmediately() {
        let store = InMemoryPetPreferencesStore()
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: store
        )

        XCTAssertTrue(session.keepsLatestReplyVisible)
        session.setKeepsLatestReplyVisible(false)
        XCTAssertFalse(session.keepsLatestReplyVisible)
        XCTAssertFalse(store.load().keepsLatestReplyVisible)
    }

    func testHealthStatePrecedenceTable() {
        struct HealthCase {
            let name: String
            let connection: PetConnectionState
            let isSwitching: Bool
            let isStartingTurn: Bool
            let hasFolder: Bool
            let threadStatus: ThreadRuntimeStatus?
            let hasApproval: Bool
            let hasInput: Bool
            let operationalError: String?
            let expected: PetHealthState
        }

        let cases = [
            HealthCase(name: "bridge error", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .idle, hasApproval: true, hasInput: true, operationalError: "Protocol failed", expected: .error("Protocol failed")),
            HealthCase(name: "connection error", connection: .failed("Launch failed"), isSwitching: false, isStartingTurn: false, hasFolder: false, threadStatus: nil, hasApproval: false, hasInput: false, operationalError: nil, expected: .error("Launch failed")),
            HealthCase(name: "thread error", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .systemError, hasApproval: false, hasInput: false, operationalError: nil, expected: .error("Codex reported a system error.")),
            HealthCase(name: "offline", connection: .disconnected, isSwitching: true, isStartingTurn: true, hasFolder: true, threadStatus: .active, hasApproval: true, hasInput: true, operationalError: nil, expected: .offline),
            HealthCase(name: "connecting", connection: .connecting, isSwitching: false, isStartingTurn: false, hasFolder: false, threadStatus: nil, hasApproval: false, hasInput: false, operationalError: nil, expected: .connecting),
            HealthCase(name: "switching", connection: .connected, isSwitching: true, isStartingTurn: false, hasFolder: true, threadStatus: .idle, hasApproval: false, hasInput: false, operationalError: nil, expected: .connecting),
            HealthCase(name: "starting turn", connection: .connected, isSwitching: false, isStartingTurn: true, hasFolder: true, threadStatus: .idle, hasApproval: false, hasInput: false, operationalError: nil, expected: .connecting),
            HealthCase(name: "needs folder", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: false, threadStatus: nil, hasApproval: false, hasInput: false, operationalError: nil, expected: .needsFolder),
            HealthCase(name: "needs thread", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: nil, hasApproval: false, hasInput: false, operationalError: nil, expected: .needsFolder),
            HealthCase(name: "attention", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .active, hasApproval: true, hasInput: true, operationalError: nil, expected: .needsAttention),
            HealthCase(name: "approval", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .active, hasApproval: true, hasInput: false, operationalError: nil, expected: .needsApproval),
            HealthCase(name: "input", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .active, hasApproval: false, hasInput: true, operationalError: nil, expected: .needsInput),
            HealthCase(name: "working", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .active, hasApproval: false, hasInput: false, operationalError: nil, expected: .working),
            HealthCase(name: "ready", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .idle, hasApproval: false, hasInput: false, operationalError: nil, expected: .ready),
            HealthCase(name: "unknown future", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .unknown("future"), hasApproval: false, hasInput: false, operationalError: nil, expected: .unknown),
            HealthCase(name: "not loaded", connection: .connected, isSwitching: false, isStartingTurn: false, hasFolder: true, threadStatus: .notLoaded, hasApproval: false, hasInput: false, operationalError: nil, expected: .unknown),
        ]

        for item in cases {
            XCTAssertEqual(
                PetSession.deriveHealthState(
                    connectionState: item.connection,
                    isSwitchingThread: item.isSwitching,
                    isStartingTurn: item.isStartingTurn,
                    hasFolder: item.hasFolder,
                    threadStatus: item.threadStatus,
                    hasActionableApproval: item.hasApproval,
                    hasActionableInput: item.hasInput,
                    operationalError: item.operationalError
                ),
                item.expected,
                item.name
            )
        }
    }

    func testConnectNormalizesSavedFolderResumesThreadAndRefreshesDiscovery() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
        defer { try? FileManager.default.removeItem(at: link) }
        let exact = ThreadSummary(
            id: "saved-thread",
            name: "Saved task",
            preview: "Continue the saved work",
            cwd: directory.path,
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let foreign = ThreadSummary(
            id: "foreign-thread",
            name: nil,
            preview: "Wrong folder",
            cwd: directory.deletingLastPathComponent().path,
            recencyDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let service = FakeCodexService(recentThreads: [foreign, exact])
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(
                selectedFolderPath: link.path,
                threadID: "saved-thread"
            )
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: "/tmp/fallback"
        )

        await session.connect()

        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.presentationState.health, .ready)
        XCTAssertEqual(session.threadInfo?.id, "saved-thread")
        XCTAssertEqual(session.selectedFolderPath, directory.path)
        XCTAssertEqual(session.recentThreads, [exact])
        XCTAssertEqual(session.modelOptions.map(\.model), ["gpt-5-codex"])
        XCTAssertEqual(session.threadInfo?.preview, "Continue the saved work")
        XCTAssertEqual(store.load().selectedFolderPath, directory.path)
        XCTAssertEqual(store.load().threadID, "saved-thread")
        let resume = await service.resumeRequests.last
        XCTAssertEqual(resume?.cwd, directory.path)
        XCTAssertEqual(resume?.threadID, "saved-thread")
        let list = await service.listRequests.last
        XCTAssertEqual(list?.cwd, directory.path)
        XCTAssertEqual(list?.limit, 10)
    }

    func testConnectWithoutSavedFolderStopsAfterConnection() async {
        let service = FakeCodexService()
        let store = InMemoryPetPreferencesStore(preferences: PetPreferences())
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: ""
        )

        await session.connect()

        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertNil(session.selectedFolderPath)
        XCTAssertNil(session.threadInfo)
        let starts = await service.startRequests
        let resumes = await service.resumeRequests
        XCTAssertTrue(starts.isEmpty)
        XCTAssertTrue(resumes.isEmpty)
    }

    func testUnavailableSavedThreadFallsBackButOtherResumeErrorsDoNot() async {
        let unavailable = FakeCodexService(resumeBehavior: .unavailable)
        let unavailableStore = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp", threadID: "stale")
        )
        let unavailableSession = PetSession(
            serviceFactory: { unavailable },
            preferencesStore: unavailableStore,
            cwd: ""
        )

        await unavailableSession.connect()

        XCTAssertEqual(unavailableSession.connectionState, .connected)
        XCTAssertEqual(unavailableSession.threadInfo?.id, "live-thread")
        let fallbackStarts = await unavailable.startRequests
        XCTAssertEqual(fallbackStarts.count, 1)

        let failed = FakeCodexService(resumeBehavior: .failed)
        let failedStore = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp", threadID: "saved")
        )
        let failedSession = PetSession(
            serviceFactory: { failed },
            preferencesStore: failedStore,
            cwd: ""
        )

        await failedSession.connect()

        guard case .failed = failedSession.connectionState else {
            return XCTFail("Expected non-stale resume failure to fail startup")
        }
        let unexpectedStarts = await failed.startRequests
        XCTAssertTrue(unexpectedStarts.isEmpty)
        XCTAssertEqual(failedStore.load().threadID, "saved")
    }

    func testFolderChangeCommitsOnlyAfterStartAndBestEffortUnsubscribesOldThread() async throws {
        let firstFolder = try makeTemporaryDirectory()
        let secondFolder = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "folder-thread"],
            unsubscribeFails: true
        )
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: firstFolder.path)
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: ""
        )
        await session.connect()

        await session.selectFolder(secondFolder)

        XCTAssertEqual(session.threadInfo?.id, "folder-thread")
        XCTAssertEqual(session.selectedFolderPath, secondFolder.path)
        XCTAssertEqual(store.load().selectedFolderPath, secondFolder.path)
        XCTAssertEqual(store.load().threadID, "folder-thread")
        let unsubscribeRequests = await service.unsubscribeRequests
        XCTAssertEqual(unsubscribeRequests, ["live-thread"])
        XCTAssertEqual(session.connectionState, .connected)
    }

    func testFailedFolderChangeRetainsPreviousFolderAndThread() async throws {
        let firstFolder = try makeTemporaryDirectory()
        let secondFolder = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }
        let service = FakeCodexService(failingStartRequestNumbers: [2])
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: firstFolder.path)
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: ""
        )
        await session.connect()

        await session.selectFolder(secondFolder)

        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        XCTAssertEqual(session.selectedFolderPath, firstFolder.path)
        XCTAssertEqual(store.load().selectedFolderPath, firstFolder.path)
        XCTAssertEqual(store.load().threadID, "live-thread")
        XCTAssertNotNil(session.lastError)
        let unsubscribeRequests = await service.unsubscribeRequests
        XCTAssertTrue(unsubscribeRequests.isEmpty)
    }

    func testNewAndRecentThreadReplacementPersistImmediatelyAndIgnoreForeignEvents() async {
        let recent = ThreadSummary(
            id: "recent-thread",
            name: "Recent task",
            preview: "Resume this",
            cwd: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path,
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "new-thread"],
            recentThreads: [recent]
        )
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp")
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: ""
        )
        await session.connect()

        await session.newTask()
        XCTAssertEqual(store.load().threadID, "new-thread")

        await session.resumeRecentThread(recent)
        XCTAssertEqual(session.threadInfo?.id, "recent-thread")
        XCTAssertEqual(store.load().threadID, "recent-thread")
        XCTAssertEqual(session.threadInfo?.name, "Recent task")

        await service.emit(
            .agentDelta(
                threadId: "new-thread",
                turnId: "foreign-turn",
                itemId: "foreign-item",
                delta: "foreign"
            )
        )
        XCTAssertTrue(session.responseText.isEmpty)
        await service.emit(
            .agentDelta(
                threadId: "recent-thread",
                turnId: "selected-turn",
                itemId: "selected-item",
                delta: "selected"
            )
        )
        XCTAssertTrue(session.responseText.isEmpty)
    }

    func testDuplicateThreadReplacementIsSuppressedWhileSwitching() async {
        let startGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread", "duplicate-thread"],
            gatedStartRequestNumber: 2,
            startGate: startGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()

        let firstReplacement = Task { await session.newTask() }
        await startGate.waitUntilEntered()
        await session.newTask()
        await startGate.open()
        await firstReplacement.value

        let starts = await service.startRequests
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(session.threadInfo?.id, "replacement-thread")
    }

    func testSelectionAPIsAreRejectedWhileTurnStartIsGated() async {
        let turnGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "new-thread", "folder-thread"],
            firstTurnGate: turnGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        let recent = ThreadSummary(
            id: "recent-thread",
            name: "Recent task",
            preview: "Resume this",
            cwd: "/tmp",
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        session.composerText = "Start"

        let submission = Task { await session.send() }
        await turnGate.waitUntilEntered()
        defer { Task { await turnGate.open() } }
        await session.newTask()
        await session.selectFolder(URL(fileURLWithPath: "/tmp", isDirectory: true))
        await session.resumeRecentThread(recent)
        await turnGate.open()
        _ = await submission.value

        let starts = await service.startRequests
        let resumes = await service.resumeRequests
        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(resumes.isEmpty)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
    }

    func testReconnectIsRejectedWhileTurnStartIsGated() async {
        let turnGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "reconnected-thread"],
            firstTurnGate: turnGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"

        let submission = Task { await session.send() }
        await turnGate.waitUntilEntered()
        defer { Task { await turnGate.open() } }
        await session.reconnect()
        await turnGate.open()
        _ = await submission.value

        let starts = await service.startRequests
        let resumes = await service.resumeRequests
        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(resumes.isEmpty)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
    }

    func testCandidateRequestBeforeStartResponseIsAppliedAfterCommit() async {
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread"],
            pendingRequestBeforeStartResponseNumber: 2
        )
        let session = makeConnectedSession(service: service)
        await session.connect()

        await session.newTask()

        XCTAssertEqual(session.threadInfo?.id, "replacement-thread")
        XCTAssertEqual(session.pendingRequests.map(\.id), [.integer(90)])
        XCTAssertEqual(session.healthState, .needsApproval)
    }

    func testCandidateErrorBeforeStartResponseSurvivesCommit() async {
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread"],
            compatibilityErrorBeforeStartResponseNumber: 2
        )
        let session = makeConnectedSession(service: service)
        await session.connect()

        await session.newTask()

        XCTAssertEqual(session.threadInfo?.id, "replacement-thread")
        XCTAssertEqual(session.operationalError, "Candidate error")
        XCTAssertEqual(session.healthState, .error("Candidate error"))
    }

    func testStaleDiscoveryCannotOverwriteReplacementFolderResults() async throws {
        let firstFolder = try makeTemporaryDirectory()
        let secondFolder = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }
        let firstSummary = ThreadSummary(
            id: "first-recent",
            name: nil,
            preview: "First folder",
            cwd: firstFolder.path,
            recencyDate: Date(timeIntervalSince1970: 1)
        )
        let secondSummary = ThreadSummary(
            id: "second-recent",
            name: nil,
            preview: "Second folder",
            cwd: secondFolder.path,
            recencyDate: Date(timeIntervalSince1970: 2)
        )
        let listGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["first-thread", "second-thread"],
            recentThreadResults: [[firstSummary], [secondSummary]],
            firstListGate: listGate
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(
                preferences: PetPreferences(selectedFolderPath: firstFolder.path)
            )
        )

        let initialConnection = Task { await session.connect() }
        await listGate.waitUntilEntered()
        await session.selectFolder(secondFolder)
        await listGate.open()
        await initialConnection.value

        XCTAssertEqual(session.selectedFolderPath, secondFolder.path)
        XCTAssertEqual(session.threadInfo?.id, "second-thread")
        XCTAssertEqual(session.recentThreads.map(\.id), ["second-recent"])
    }

    func testTurnOverridesAreOmittedThenPromotedOnceAfterSuccessfulStart() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()

        XCTAssertEqual(session.effectiveModel, "gpt-5-codex")
        XCTAssertEqual(session.effectiveReviewer, .user)
        session.selectModel("gpt-5.2-codex")
        session.selectReviewer(.autoReview)
        session.selectModel("gpt-5-codex")
        session.selectReviewer(.user)
        XCTAssertEqual(session.pendingOverrides, .inherited)
        session.composerText = "Inherited settings"
        await session.send()

        var turns = await service.turnRequests
        XCTAssertEqual(turns.first?.overrides, .inherited)
        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )

        session.selectModel("gpt-5.2-codex")
        session.selectReviewer(.autoReview)
        XCTAssertEqual(
            session.pendingOverrides,
            TurnOverrides(model: "gpt-5.2-codex", approvalsReviewer: .autoReview)
        )
        session.composerText = "Override once"
        await session.send()

        turns = await service.turnRequests
        XCTAssertEqual(
            turns.last?.overrides,
            TurnOverrides(model: "gpt-5.2-codex", approvalsReviewer: .autoReview)
        )
        XCTAssertEqual(session.effectiveModel, "gpt-5.2-codex")
        XCTAssertEqual(session.effectiveReviewer, .autoReview)
        XCTAssertEqual(session.pendingOverrides, .inherited)

        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-2",
                status: .completed,
                message: nil
            )
        )
        session.composerText = "Inherited again"
        await session.send()
        turns = await service.turnRequests
        XCTAssertEqual(turns.last?.overrides, .inherited)
    }

    func testFailedTurnStartRetainsPromptAndOverrides() async {
        let service = FakeCodexService(failingTurnRequestNumbers: [1])
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.selectModel("gpt-5.2-codex")
        session.composerText = "Retry me"

        let accepted = await session.send()

        XCTAssertFalse(accepted)
        XCTAssertEqual(session.composerText, "Retry me")
        XCTAssertEqual(session.pendingOverrides.model, "gpt-5.2-codex")
        XCTAssertEqual(session.effectiveModel, "gpt-5-codex")
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertFalse(session.isSubmittingInput)
    }

    func testSendGuardRejectionReturnsFalseAndPreservesDraft() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        session.composerText = "Keep this draft"

        let accepted = await session.send()

        XCTAssertFalse(accepted)
        XCTAssertEqual(session.composerText, "Keep this draft")
        let requests = await service.turnRequests
        XCTAssertTrue(requests.isEmpty)
    }

    func testReviewerOverrideIsDisabledWhenApprovalPolicyIsNever() async {
        let service = FakeCodexService(approvalPolicy: "never")
        let session = makeConnectedSession(service: service)
        await session.connect()

        session.selectReviewer(.autoReview)

        XCTAssertFalse(session.canOverrideReviewer)
        XCTAssertNil(session.pendingOverrides.approvalsReviewer)
    }

    func testPetOwnedSteeringUsesExpectedTurnAndRestoresFailedTextWithoutOverwrite() async {
        let steerGate = ResponseGate()
        let service = FakeCodexService(
            failingSteerRequestNumbers: [1],
            firstSteerGate: steerGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")

        session.composerText = "Steer this"
        let steering = Task { await session.steer() }
        await steerGate.waitUntilEntered()
        session.composerText = "Typed while resolving"
        await steerGate.open()
        await steering.value

        let requests = await service.steerRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].threadID, "live-thread")
        XCTAssertEqual(requests[0].expectedTurnID, "turn-1")
        XCTAssertEqual(requests[0].text, "Steer this")
        XCTAssertEqual(session.composerText, "Steer this\nTyped while resolving")
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        XCTAssertFalse(session.isSubmittingInput)
    }

    func testTerminalTurnEventDoesNotPermitSelectionDuringGatedSteer() async {
        let steerGate = ResponseGate()
        let service = FakeCodexService(
            startedThreadIDs: ["live-thread", "new-thread", "folder-thread"],
            firstSteerGate: steerGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        session.composerText = "Steer"
        let recent = ThreadSummary(
            id: "recent-thread",
            name: "Recent task",
            preview: "Resume this",
            cwd: "/tmp",
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let steering = Task { await session.steer() }
        await steerGate.waitUntilEntered()
        defer { Task { await steerGate.open() } }
        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )
        await session.newTask()
        await session.selectFolder(URL(fileURLWithPath: "/tmp", isDirectory: true))
        await session.resumeRecentThread(recent)
        await steerGate.open()
        await steering.value

        let starts = await service.startRequests
        let resumes = await service.resumeRequests
        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(resumes.isEmpty)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
    }

    func testStaleTurnStartCannotClaimOrClearNewSubmissionAfterSameThreadReconnect() async {
        let firstTurnGate = ResponseGate()
        let secondTurnGate = ResponseGate()
        let service = FakeCodexService(
            firstTurnGate: firstTurnGate,
            secondTurnGate: secondTurnGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Stale submission"

        let staleSubmission = Task { await session.send() }
        await firstTurnGate.waitUntilEntered()
        defer {
            Task {
                await firstTurnGate.open()
                await secondTurnGate.open()
            }
        }
        session.receive(.disconnected("Connection lost."))
        await session.reconnect()
        XCTAssertEqual(session.threadInfo?.id, "live-thread")

        session.composerText = "Current submission"
        let currentSubmission = Task { await session.send() }
        await secondTurnGate.waitUntilEntered()
        await firstTurnGate.open()
        _ = await staleSubmission.value

        XCTAssertTrue(session.isSubmittingInput)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertFalse(session.isTurnActive)

        await secondTurnGate.open()
        _ = await currentSubmission.value
        XCTAssertFalse(session.isSubmittingInput)
        XCTAssertEqual(session.petOwnedTurnID, "turn-2")
        XCTAssertTrue(session.isTurnActive)
    }

    func testStaleSteerFailureCannotRestoreTextOrErrorAfterSameThreadReconnect() async {
        let steerGate = ResponseGate()
        let service = FakeCodexService(
            failingSteerRequestNumbers: [1],
            firstSteerGate: steerGate
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        session.composerText = "Stale steering"

        let staleSteering = Task { await session.steer() }
        await steerGate.waitUntilEntered()
        defer { Task { await steerGate.open() } }
        session.receive(.disconnected("Connection lost."))
        await session.reconnect()
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        session.composerText = "Fresh draft"
        await steerGate.open()
        await staleSteering.value

        XCTAssertEqual(session.composerText, "Fresh draft")
        XCTAssertNil(session.lastError)
        XCTAssertFalse(session.isSubmittingInput)
    }

    func testSuccessfulPetOwnedSteeringClearsCapturedTextAndKeepsOwnership() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()

        session.composerText = "Refine this"
        await session.steer()

        let requests = await service.steerRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].threadID, "live-thread")
        XCTAssertEqual(requests[0].expectedTurnID, "turn-1")
        XCTAssertEqual(requests[0].text, "Refine this")
        XCTAssertTrue(session.composerText.isEmpty)
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.healthState, .working)
    }

    func testDuplicateTurnSubmissionIsSuppressed() async {
        let turnGate = ResponseGate()
        let service = FakeCodexService(firstTurnGate: turnGate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Once"

        let first = Task { await session.send() }
        await turnGate.waitUntilEntered()
        session.composerText = "Duplicate"
        await session.send()
        await turnGate.open()
        _ = await first.value

        let requests = await service.turnRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(session.composerText, "Duplicate")
    }

    func testCompletionBeforeTurnStartResponseDoesNotLeaveTurnActive() async {
        let service = FakeCodexService(completingTurnRequestNumbers: [1])
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.selectModel("gpt-5.2-codex")
        session.composerText = "Finish immediately"

        let accepted = await session.send()

        XCTAssertTrue(accepted)
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertEqual(session.turnStatus, .completed)
        XCTAssertEqual(session.responseText, "Early output")
        XCTAssertEqual(session.effectiveModel, "gpt-5.2-codex")
        XCTAssertEqual(session.pendingOverrides, .inherited)
        XCTAssertEqual(session.healthState, .ready)
    }

    func testFreshSendAfterIdleSupersedesRetainedTurnBeforeEarlyCompletion()
        async
    {
        let service = FakeCodexService(completingTurnRequestNumbers: [2])
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "First turn"
        let firstAccepted = await session.send()
        XCTAssertTrue(firstAccepted)

        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .idle)
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")

        session.composerText = "Replacement turn"
        let accepted = await session.send()

        XCTAssertTrue(accepted)
        XCTAssertEqual(session.responseText, "Early output")
        XCTAssertEqual(session.turnStatus, .completed)
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertEqual(session.healthState, .ready)
    }

    func testFailedFreshSendAfterIdleDoesNotRestoreSupersededTurnIDs() async {
        let service = FakeCodexService(failingTurnRequestNumbers: [2])
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "First turn"
        let firstAccepted = await session.send()
        XCTAssertTrue(firstAccepted)
        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .idle)
        )

        session.composerText = "Retry replacement"
        let accepted = await session.send()

        XCTAssertFalse(accepted)
        XCTAssertEqual(session.composerText, "Retry replacement")
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
    }

    func testMismatchedProvisionalTurnOutputIsNotPromoted() async {
        let service = FakeCodexService(provisionalTurnIDBeforeResponse: "external-turn")
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start mine"

        await session.send()

        XCTAssertTrue(session.responseText.isEmpty)
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertTrue(session.isTurnActive)
    }

    func testFailedStartDoesNotRenderProvisionalExternalOutput() async {
        let service = FakeCodexService(
            failingTurnRequestNumbers: [1],
            provisionalTurnIDBeforeResponse: "external-turn"
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Retry mine"

        await session.send()

        XCTAssertTrue(session.responseText.isEmpty)
        XCTAssertEqual(session.composerText, "Retry mine")
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertEqual(session.activeTurnID, "external-turn")
        XCTAssertTrue(session.isExternallyActive)
    }

    func testExternallyActiveThreadCannotSendSteerOrStop() async {
        let service = FakeCodexService(initialThreadStatus: .active)
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Do not send"

        await session.send()
        await session.steer()
        let stopped = await session.stop()
        XCTAssertFalse(stopped)

        XCTAssertTrue(session.isExternallyActive)
        XCTAssertNil(session.petOwnedTurnID)
        let turns = await service.turnRequests
        let steers = await service.steerRequests
        let interrupts = await service.interruptRequests
        XCTAssertTrue(turns.isEmpty)
        XCTAssertTrue(steers.isEmpty)
        XCTAssertTrue(interrupts.isEmpty)
    }

    func testExternalActiveStatusSupersedesRetainedOwnedTurnIdentity() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start owned turn"
        let accepted = await session.send()
        XCTAssertTrue(accepted)
        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .idle)
        )
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")

        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .active)
        )

        XCTAssertTrue(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertFalse(session.canSteer)
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertNil(session.presentationState.turnID)
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "stale-message",
                delta: "Stale response"
            )
        )
        session.receive(
            .retryingError(
                threadId: "live-thread",
                turnId: "turn-1",
                message: "Stale retry",
                willRetry: false
            )
        )
        XCTAssertTrue(session.responseText.isEmpty)
        XCTAssertNil(session.lastError)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .failed,
                message: "Stale completion before external identity"
            )
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertNil(session.turnStatus)
        XCTAssertNil(session.lastError)

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "turn-1")
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertFalse(session.canSteer)
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.composerText = "Must remain a draft"
        await session.steer()
        let stopped = await session.stop()
        XCTAssertFalse(stopped)
        XCTAssertEqual(session.composerText, "Must remain a draft")
        var steers = await service.steerRequests
        var interrupts = await service.interruptRequests
        XCTAssertTrue(steers.isEmpty)
        XCTAssertTrue(interrupts.isEmpty)

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-turn")
        )
        XCTAssertNil(session.petOwnedTurnID)
        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .failed,
                message: "Stale completion"
            )
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "external-turn")
        XCTAssertNil(session.turnStatus)
        XCTAssertNil(session.lastError)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "external-turn",
                status: .completed,
                message: nil
            )
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertEqual(session.turnStatus, .completed)
        steers = await service.steerRequests
        interrupts = await service.interruptRequests
        XCTAssertTrue(steers.isEmpty)
        XCTAssertTrue(interrupts.isEmpty)
    }

    func testForeignTurnStartSupersedesRetainedOwnedTurnIdentity() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start owned turn"
        let accepted = await session.send()
        XCTAssertTrue(accepted)
        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .idle)
        )
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "turn-1")
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        XCTAssertFalse(session.canSteer)
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-turn")
        )

        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "external-turn")
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertFalse(session.canSteer)
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertEqual(session.presentationState.turnID, "external-turn")
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.composerText = "Must remain a draft"
        await session.steer()
        let stopped = await session.stop()
        XCTAssertFalse(stopped)
        XCTAssertEqual(session.composerText, "Must remain a draft")
        let steers = await service.steerRequests
        let interrupts = await service.interruptRequests
        XCTAssertTrue(steers.isEmpty)
        XCTAssertTrue(interrupts.isEmpty)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .failed,
                message: "Stale completion"
            )
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "external-turn")
        XCTAssertNil(session.turnStatus)
        XCTAssertNil(session.lastError)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "external-turn",
                status: .completed,
                message: nil
            )
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertEqual(session.turnStatus, .completed)
    }

    func testExternalActiveEpochRejectsRetiredExternalTurnIdentity() async {
        let service = FakeCodexService(
            initialThreadStatus: .active,
            initialActiveTurnID: "external-a"
        )
        let session = makeConnectedSession(service: service)
        await session.connect()
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertEqual(session.activeTurnID, "external-a")

        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .idle)
        )
        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-a")
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "external-a")
        XCTAssertNil(session.petOwnedTurnID)

        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .active)
        )
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.petOwnedTurnID)
        XCTAssertNil(session.presentationState.turnID)
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-a")
        )
        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "external-a",
                status: .failed,
                message: "Stale external completion"
            )
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertNil(session.turnStatus)
        XCTAssertNil(session.lastError)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "external-b",
                status: .completed,
                message: nil
            )
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.turnStatus, .completed)

        session.receive(
            .threadStatusChanged(threadId: "live-thread", status: .active)
        )
        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-c")
        )
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "external-c")
        XCTAssertTrue(session.isExternallyActive)
        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "external-c",
                status: .completed,
                message: nil
            )
        )
        XCTAssertFalse(session.isTurnActive)
        XCTAssertEqual(session.turnStatus, .completed)
    }

    func testRetiringTurnRemovesOnlyItsPendingRequestLifecycle() async {
        let responseGate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: responseGate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start owned turn"
        let accepted = await session.send()
        XCTAssertTrue(accepted)

        let retiredApproval = PendingServerRequest(
            id: .integer(91),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams([
                "turnId": .string("turn-1"),
                "itemId": .string("approval-a"),
                "startedAtMs": .number(1),
                "command": .string("pwd"),
            ])
        )
        let retiredTimedInput = PendingServerRequest(
            id: .integer(92),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams([
                "turnId": .string("turn-1"),
                "itemId": .string("input-a"),
                "autoResolutionMs": .number(60_000),
                "questions": .array([]),
            ])
        )
        let preArrivedNextTurnApproval = PendingServerRequest(
            id: .integer(93),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams([
                "turnId": .string("external-b"),
                "itemId": .string("approval-b"),
                "startedAtMs": .number(2),
                "command": .string("git status"),
            ])
        )
        let threadScopedMCPInput = PendingServerRequest(
            id: .integer(94),
            method: "mcpServer/elicitation/request",
            params: selectedRequestParams([
                "turnId": .null,
                "serverName": .string("test-server"),
                "mode": .string("form"),
                "message": .string("Choose an option"),
                "requestedSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:]),
                ]),
            ])
        )
        let requests = [
            retiredApproval,
            retiredTimedInput,
            preArrivedNextTurnApproval,
            threadScopedMCPInput,
        ]
        for request in requests {
            XCTAssertNil(request.validationError)
            session.receive(.pendingRequest(request))
        }

        let response = Task {
            await session.answer(retiredApproval, with: .approval(.decline))
        }
        await responseGate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, requests)
        XCTAssertEqual(session.respondingRequestIDs, [retiredApproval.id])

        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-b")
        )

        XCTAssertEqual(
            session.pendingRequests,
            [preArrivedNextTurnApproval, threadScopedMCPInput]
        )
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
        XCTAssertEqual(session.healthState, .needsAttention)
        XCTAssertEqual(
            session.presentationState.pendingAttentionRequests,
            [
                PetPresentationRequest(
                    id: preArrivedNextTurnApproval.id,
                    kind: .commandApproval
                ),
                PetPresentationRequest(
                    id: threadScopedMCPInput.id,
                    kind: .mcpElicitation
                ),
            ]
        )

        await responseGate.open()
        await response.value
        let responses = await service.responses
        XCTAssertEqual(responses.map(\.id), [retiredApproval.id])
    }

    func testRetiredTurnRejectsLateRequestAndCompatibilityError() async {
        let session = makeConnectedSession(service: FakeCodexService())
        await session.connect()
        session.composerText = "Start owned turn"
        let accepted = await session.send()
        XCTAssertTrue(accepted)
        session.receive(
            .turnStarted(threadId: "live-thread", turnId: "external-b")
        )

        let staleApproval = PendingServerRequest(
            id: .integer(95),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams([
                "turnId": .string("turn-1"),
                "itemId": .string("late-approval-a"),
                "startedAtMs": .number(3),
                "command": .string("rm obsolete"),
            ])
        )
        let currentApproval = PendingServerRequest(
            id: .integer(96),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams([
                "turnId": .string("external-b"),
                "itemId": .string("approval-b"),
                "startedAtMs": .number(4),
                "command": .string("pwd"),
            ])
        )
        let threadScopedMCPInput = PendingServerRequest(
            id: .integer(97),
            method: "mcpServer/elicitation/request",
            params: selectedRequestParams([
                "turnId": .null,
                "serverName": .string("test-server"),
                "mode": .string("form"),
                "message": .string("Choose an option"),
                "requestedSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:]),
                ]),
            ])
        )
        for request in [staleApproval, currentApproval, threadScopedMCPInput] {
            XCTAssertNil(request.validationError)
            session.receive(.pendingRequest(request))
        }

        XCTAssertEqual(
            session.pendingRequests,
            [currentApproval, threadScopedMCPInput]
        )
        XCTAssertEqual(session.healthState, .needsAttention)

        session.receive(
            .compatibilityError(
                threadId: "live-thread",
                turnId: "external-b",
                message: "Current turn warning"
            )
        )
        XCTAssertEqual(session.operationalError, "Current turn warning")
        session.receive(
            .compatibilityError(
                threadId: "live-thread",
                turnId: "turn-1",
                message: "Stale retired-turn error"
            )
        )
        XCTAssertEqual(session.lastError, "Current turn warning")
        XCTAssertEqual(session.operationalError, "Current turn warning")
        XCTAssertEqual(session.healthState, .error("Current turn warning"))

        session.receive(
            .compatibilityError(
                threadId: "live-thread",
                turnId: nil,
                message: "Thread-scoped warning"
            )
        )
        XCTAssertEqual(session.lastError, "Thread-scoped warning")
        XCTAssertEqual(session.operationalError, "Thread-scoped warning")
    }

    func testResumedExternalTurnUsesExactIdentityAcrossTerminalStatus() async {
        let summary = ThreadSummary(
            id: "resumed-thread",
            name: "Resumed task",
            preview: "Continue",
            cwd: "/tmp",
            recencyDate: .distantPast
        )
        let service = FakeCodexService(
            recentThreads: [summary],
            initialThreadStatus: .active,
            initialActiveTurnID: "resumed-turn"
        )
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp", threadID: "resumed-thread")
        )
        let session = PetSession(serviceFactory: { service }, preferencesStore: store)

        await session.connect()
        XCTAssertEqual(session.activeTurnID, "resumed-turn")
        XCTAssertTrue(session.isExternallyActive)
        XCTAssertEqual(session.presentationState.turnID, "resumed-turn")

        let request = PendingServerRequest(
            id: .integer(90),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(threadID: "resumed-thread")
        )
        session.receive(.itemStarted(
            threadId: "resumed-thread",
            turnId: "resumed-turn",
            item: .object(["id": .string("tool-1"), "type": .string("commandExecution")])
        ))
        session.receive(.pendingRequest(request))
        XCTAssertEqual(session.presentationState.activeToolCount, 1)
        session.receive(.turnCompleted(
            threadId: "resumed-thread",
            turnId: "foreign-turn",
            status: .completed,
            message: nil
        ))
        XCTAssertEqual(session.activeTurnID, "resumed-turn")
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertEqual(session.presentationState.activeToolCount, 1)
        XCTAssertNil(session.turnStatus)

        session.receive(.threadStatusChanged(threadId: "resumed-thread", status: .idle))
        XCTAssertNil(session.threadInfo?.activeTurnID)
        XCTAssertEqual(session.activeTurnID, "resumed-turn")
        XCTAssertEqual(session.pendingRequests, [request])

        session.receive(.turnCompleted(
            threadId: "resumed-thread",
            turnId: "resumed-turn",
            status: .failed,
            message: "Exact failure"
        ))
        XCTAssertEqual(session.turnStatus, .failed)
        XCTAssertEqual(session.lastError, "Exact failure")
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        XCTAssertTrue(session.pendingRequests.isEmpty)
        XCTAssertEqual(session.threadInfo?.runtimeStatus, .idle)
    }

    func testResumedExternalTerminalFailurePreservesSystemErrorStatus() async {
        let service = FakeCodexService(
            initialThreadStatus: .active,
            initialActiveTurnID: "resumed-turn"
        )
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp", threadID: "resumed-thread")
        )
        let session = PetSession(serviceFactory: { service }, preferencesStore: store)

        await session.connect()
        session.receive(.threadStatusChanged(threadId: "resumed-thread", status: .systemError))
        session.receive(.turnCompleted(
            threadId: "resumed-thread",
            turnId: "resumed-turn",
            status: .failed,
            message: "Fatal failure"
        ))

        XCTAssertEqual(session.turnStatus, .failed)
        XCTAssertEqual(session.threadInfo?.runtimeStatus, .systemError)
        XCTAssertEqual(session.healthState, .error("Fatal failure"))
        XCTAssertNil(session.activeTurnID)
    }

    func testStopReturnsWhetherInterruptSubmissionSucceeded() async {
        let service = FakeCodexService(failingInterruptRequestNumbers: [2])
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()

        let firstStop = await session.stop()
        let secondStop = await session.stop()
        XCTAssertTrue(firstStop)
        XCTAssertFalse(secondStop)
        XCTAssertEqual(session.lastError, "Interrupt failed.")

        let interrupts = await service.interruptRequests
        XCTAssertEqual(interrupts.count, 2)
    }

    func testForeignTurnCompletionCannotClearPetOwnership() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()

        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "other-turn",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.petOwnedTurnID, "turn-1")
        XCTAssertTrue(session.isTurnActive)
    }

    func testStreamingTurnIsAssembledAndTerminalStatusStopsTurn() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        session.composerText = "Hello"

        await session.send()
        await service.emit(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "Hello"
            )
        )
        await service.emit(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: " there"
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.responseText, "Hello there")
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        let turns = await service.turnRequests
        XCTAssertEqual(turns.map(\.text), ["Hello"])
    }

    func testReconnectNeverAutomaticallyResendsInterruptedText() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        session.composerText = "Do this once"
        await session.send()

        session.receive(.disconnected("child exited"))
        await session.reconnect()

        let turns = await service.turnRequests
        XCTAssertEqual(turns.map(\.text), ["Do this once"])
        XCTAssertFalse(session.isTurnActive)
    }

    func testPendingRequestsQueueResolveAndUserInputAutoResolves() async throws {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        let approval = PendingServerRequest(
            id: .integer(7),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(["command": .string("pwd")])
        )
        session.receive(.pendingRequest(approval))
        XCTAssertEqual(session.pendingRequests, [approval])

        await session.answer(approval, with: .approval(.decline))
        XCTAssertEqual(session.pendingRequests, [approval])
        XCTAssertEqual(session.respondingRequestIDs, [approval.id])
        session.receive(.requestResolved(threadId: "live-thread", requestId: approval.id))
        XCTAssertTrue(session.pendingRequests.isEmpty)

        let input = PendingServerRequest(
            id: .string("question-1"),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams([
                "autoResolutionMs": .number(5),
                "questions": .array([
                    .object([
                        "id": .string("choice"),
                        "options": .array([
                            .object(["label": .string("Recommended")]),
                            .object(["label": .string("Alternative")]),
                        ]),
                    ]),
                ]),
            ])
        )
        session.receive(.pendingRequest(input))
        try await Task.sleep(for: .milliseconds(30))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(responses[0].id, .integer(7))
        XCTAssertEqual(
            responses[1].result,
            ServerRequestAnswer.userInput(["choice": ["Recommended"]]).result
        )
        XCTAssertEqual(session.pendingRequests, [input])
        XCTAssertEqual(session.respondingRequestIDs, [input.id])
        session.receive(.requestResolved(threadId: "live-thread", requestId: input.id))
        XCTAssertTrue(session.pendingRequests.isEmpty)
    }

    func testRapidManualAnswersSendOnlyFirstResponse() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(20),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(request))

        let first = Task { await session.answer(request, with: .approval(.decline)) }
        await gate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertEqual(session.respondingRequestIDs, [request.id])

        await session.answer(request, with: .approval(.cancel))
        let responsesWhileBlocked = await service.responses
        XCTAssertEqual(responsesWhileBlocked.count, 1)

        await gate.open()
        await first.value
        let finalResponses = await service.responses
        XCTAssertEqual(finalResponses.count, 1)
    }

    func testSuccessfulResponseIgnoresDuplicateRequestUntilResolution() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(21),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(request))

        await session.answer(request, with: .approval(.decline))
        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))

        let responsesBeforeResolution = await service.responses
        XCTAssertEqual(responsesBeforeResolution.count, 1)
        XCTAssertEqual(session.pendingRequests, [request])

        session.receive(.requestResolved(threadId: "live-thread", requestId: request.id))
        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))

        let responsesAfterResolution = await service.responses
        XCTAssertEqual(responsesAfterResolution.count, 2)
    }

    func testSameIDRequestReplacementPublishesOnceWithoutEmptyingOrReordering() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()

        let original = PendingServerRequest(
            id: .integer(70),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(["command": .string("pwd")])
        )
        let second = PendingServerRequest(
            id: .integer(71),
            method: "item/fileChange/requestApproval",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(original))
        session.receive(.pendingRequest(second))

        var emissions: [[PendingServerRequest]] = []
        let cancellable = session.$pendingRequests
            .dropFirst()
            .sink { emissions.append($0) }

        let replacement = PendingServerRequest(
            id: original.id,
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(["command": .string("git status")])
        )
        session.receive(.pendingRequest(replacement))

        XCTAssertEqual(emissions, [[replacement, second]])
        XCTAssertFalse(emissions.contains(where: \.isEmpty))
        withExtendedLifetime(cancellable) {}
    }

    func testReplacingTimedInputWithNonTimedSameIDCancelsOldTimer() async throws {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()

        let timed = PendingServerRequest(
            id: .string("replacement"),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams([
                "autoResolutionMs": .number(40),
                "questions": .array([
                    .object([
                        "id": .string("choice"),
                        "options": .array([
                            .object(["label": .string("Recommended")]),
                        ]),
                    ]),
                ]),
            ])
        )
        let replacement = PendingServerRequest(
            id: timed.id,
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(["command": .string("pwd")])
        )

        session.receive(.pendingRequest(timed))
        session.receive(.pendingRequest(replacement))
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(session.pendingRequests, [replacement])
        let responses = await service.responses
        XCTAssertTrue(responses.isEmpty)
    }

    func testAutoResolutionAndManualAnswerSendExactlyOneResponse() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .string("timed-question"),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams([
                "autoResolutionMs": .number(1),
                "questions": .array([
                    .object([
                        "id": .string("choice"),
                        "options": .array([
                            .object(["label": .string("Recommended")]),
                        ]),
                    ]),
                ]),
            ])
        )
        session.receive(.pendingRequest(request))

        await gate.waitUntilEntered()
        await session.answer(request, with: .userInput(["choice": ["Manual"]]))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses[0].result, request.autoResolvedUserInput.result)
        await gate.open()
    }

    func testFailedResponseRestoresCardAtOriginalPositionAndAllowsRetry() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let requests = (0..<3).map { index in
            PendingServerRequest(
                id: .integer(Int64(30 + index)),
                method: "item/commandExecution/requestApproval",
                params: selectedRequestParams()
            )
        }
        for request in requests { session.receive(.pendingRequest(request)) }

        let response = Task {
            await session.answer(requests[1], with: .approval(.decline))
        }
        await gate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, requests)
        XCTAssertEqual(session.respondingRequestIDs, [requests[1].id])

        await gate.open()
        await response.value
        XCTAssertEqual(session.pendingRequests, requests)
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
        XCTAssertEqual(session.lastError, "Response failed.")

        await session.answer(requests[1], with: .approval(.cancel))
        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(session.pendingRequests, requests)
        XCTAssertEqual(session.respondingRequestIDs, [requests[1].id])
    }

    func testFailedManualResponseDoesNotRestartAutoResolutionTimer() async throws {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .string("failed-timed-question"),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams([
                "autoResolutionMs": .number(50),
                "questions": .array([]),
            ])
        )
        session.receive(.pendingRequest(request))

        let response = Task { await session.answer(request, with: .userInput([:])) }
        await gate.waitUntilEntered()
        await gate.open()
        await response.value
        try await Task.sleep(for: .milliseconds(80))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
    }

    func testResolvedDuringFailedResponseDoesNotRestoreCardAndClearsClaim() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(40),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(request))

        let response = Task { await session.answer(request, with: .approval(.decline)) }
        await gate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertEqual(session.respondingRequestIDs, [request.id])
        session.receive(.requestResolved(threadId: "live-thread", requestId: request.id))
        await gate.open()
        await response.value
        XCTAssertTrue(session.pendingRequests.isEmpty)

        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))
        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(session.pendingRequests, [request])
        XCTAssertEqual(session.respondingRequestIDs, [request.id])
    }

    func testPendingRequestIdentityAndResolutionAreFilteredBySelectedThread() async {
        let session = makeConnectedSession(service: FakeCodexService())
        await session.connect()
        let foreign = PendingServerRequest(
            id: .integer(80),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams(threadID: "foreign-thread")
        )
        let selected = PendingServerRequest(
            id: .integer(81),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams(["questions": .array([])])
        )

        session.receive(.pendingRequest(foreign))
        session.receive(.pendingRequest(selected))
        XCTAssertEqual(session.pendingRequests, [selected])
        XCTAssertEqual(session.healthState, .needsInput)

        session.receive(.requestResolved(threadId: "foreign-thread", requestId: selected.id))
        XCTAssertEqual(session.pendingRequests, [selected])
        session.receive(.requestResolved(threadId: "live-thread", requestId: selected.id))
        XCTAssertTrue(session.pendingRequests.isEmpty)
    }

    func testCompatibilityErrorsAreFilteredBySelectedThread() async {
        let session = makeConnectedSession(service: FakeCodexService())
        await session.connect()

        session.receive(
            .compatibilityError(
                threadId: "foreign-thread",
                turnId: "foreign-turn",
                message: "Foreign error"
            )
        )
        XCTAssertNil(session.operationalError)

        session.receive(
            .compatibilityError(
                threadId: "live-thread",
                turnId: "turn",
                message: "Selected error"
            )
        )
        XCTAssertEqual(session.operationalError, "Selected error")
        XCTAssertEqual(session.healthState, .error("Selected error"))
    }

    func testRespondingRequestStaysVisibleUntilResolutionAndIsNotActionable() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let approval = PendingServerRequest(
            id: .integer(82),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        let input = PendingServerRequest(
            id: .integer(83),
            method: "mcpServer/elicitation/request",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(approval))
        session.receive(.pendingRequest(input))
        XCTAssertEqual(session.healthState, .needsAttention)

        let response = Task { await session.answer(approval, with: .approval(.decline)) }
        await gate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, [approval, input])
        XCTAssertEqual(session.respondingRequestIDs, [approval.id])
        XCTAssertEqual(session.healthState, .needsInput)

        await gate.open()
        await response.value
        XCTAssertEqual(session.pendingRequests, [approval, input])
        XCTAssertEqual(session.respondingRequestIDs, [approval.id])
        session.receive(.requestResolved(threadId: "live-thread", requestId: approval.id))
        XCTAssertEqual(session.pendingRequests, [input])
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
    }

    func testDisconnectDefensivelyClearsPendingAndRespondingRequests() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(84),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        session.receive(.pendingRequest(request))
        let response = Task { await session.answer(request, with: .approval(.decline)) }
        await gate.waitUntilEntered()

        session.receive(.disconnected("child exited"))
        XCTAssertTrue(session.pendingRequests.isEmpty)
        XCTAssertTrue(session.respondingRequestIDs.isEmpty)
        XCTAssertEqual(session.healthState, .offline)
        XCTAssertNil(session.threadInfo)
        XCTAssertNil(session.effectiveModel)
        XCTAssertNil(session.effectiveReviewer)

        await gate.open()
        await response.value
    }

    func testTurnCompletionAndThreadReplacementClearRequestLifecycle() async {
        let completionService = FakeCodexService()
        let completionSession = makeConnectedSession(service: completionService)
        await completionSession.connect()
        completionSession.composerText = "Start"
        await completionSession.send()
        let turnRequest = PendingServerRequest(
            id: .integer(85),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        completionSession.receive(.pendingRequest(turnRequest))
        await completionSession.answer(turnRequest, with: .approval(.decline))
        completionSession.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .interrupted,
                message: nil
            )
        )
        XCTAssertTrue(completionSession.pendingRequests.isEmpty)
        XCTAssertTrue(completionSession.respondingRequestIDs.isEmpty)

        let replacementService = FakeCodexService(
            startedThreadIDs: ["live-thread", "replacement-thread"]
        )
        let replacementSession = makeConnectedSession(service: replacementService)
        await replacementSession.connect()
        let replacementRequest = PendingServerRequest(
            id: .integer(86),
            method: "item/tool/requestUserInput",
            params: selectedRequestParams(["questions": .array([])])
        )
        replacementSession.receive(.pendingRequest(replacementRequest))
        await replacementSession.answer(replacementRequest, with: .userInput([:]))
        await replacementSession.newTask()
        XCTAssertEqual(replacementSession.threadInfo?.id, "replacement-thread")
        XCTAssertTrue(replacementSession.pendingRequests.isEmpty)
        XCTAssertTrue(replacementSession.respondingRequestIDs.isEmpty)
    }

    func testResponseTextCapPreservesUTF8BoundaryAndMarksOnce() async {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        session.composerText = "Start"
        await session.send()
        let contentBudget = PetSession.responseTextByteLimit
            - PetSession.responseTruncationMarker.utf8.count
        let prefix = String(repeating: "a", count: contentBudget - 1)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: prefix
            )
        )
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "💥" + String(
                    repeating: "b",
                    count: PetSession.responseTruncationMarker.utf8.count
                )
            )
        )
        let truncated = session.responseText
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "ignored"
            )
        )

        XCTAssertTrue(truncated.hasPrefix(prefix))
        XCTAssertTrue(truncated.hasSuffix(PetSession.responseTruncationMarker))
        XCTAssertEqual(session.responseText.utf8.count, truncated.utf8.count)
        XCTAssertLessThanOrEqual(truncated.utf8.count, PetSession.responseTextByteLimit)
        XCTAssertFalse(truncated.contains("�"))
        XCTAssertFalse(truncated.contains("💥"))
        XCTAssertFalse(truncated.contains("b"))
        XCTAssertEqual(
            truncated.components(separatedBy: PetSession.responseTruncationMarker).count - 1,
            1
        )
    }

    func testConcurrentRequestsRemainQueuedUntilMatchingResolution() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        let command = PendingServerRequest(
            id: .integer(1),
            method: "item/commandExecution/requestApproval",
            params: selectedRequestParams()
        )
        let file = PendingServerRequest(
            id: .integer(2),
            method: "item/fileChange/requestApproval",
            params: selectedRequestParams()
        )

        session.receive(.pendingRequest(command))
        session.receive(.pendingRequest(file))
        XCTAssertEqual(session.pendingRequests, [command, file])

        session.receive(.requestResolved(threadId: "live-thread", requestId: .integer(1)))
        XCTAssertEqual(session.pendingRequests, [file])
    }

    func testApprovalDetailsIncludeReasonAndCachedFileChanges() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        session.composerText = "Start"
        await session.send()
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: .object([
                    "id": .string("change-1"),
                    "type": .string("fileChange"),
                    "changes": .array([
                        .object(["path": .string("Sources/App.swift")]),
                    ]),
                ])
            )
        )
        let request = PendingServerRequest(
            id: .integer(1),
            method: "item/fileChange/requestApproval",
            params: .object([
                "itemId": .string("change-1"),
                "reason": .string("Needs generated output"),
                "grantRoot": .string("/tmp/project/Generated"),
            ])
        )

        let details = session.approvalDetails(for: request)
        XCTAssertEqual(
            details.map(\.label),
            ["Reason", "Requested changes", "Granted write root"]
        )
        XCTAssertEqual(details[0].value, "Needs generated output")
        XCTAssertTrue(details[1].value.contains("Sources/App.swift"))
        XCTAssertEqual(details[2].value, "/tmp/project/Generated")
    }

    func testMissingFileContextExplainsAndRestrictsApprovalDecisions() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        let request = fileApproval(id: 50, itemID: "missing")

        XCTAssertEqual(
            session.approvalDecisions(for: request),
            [.decline, .cancel]
        )
        let detail = session.approvalDetails(for: request).first {
            $0.label == "Requested changes unavailable"
        }
        XCTAssertNotNil(detail)
        XCTAssertTrue(detail?.value.contains("Allowing this request is disabled") == true)
    }

    func testFileChangeContextCountAndAggregateByteLimitsRejectExcess() async {
        let countSession = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await countSession.connect()
        countSession.composerText = "Start"
        await countSession.send()
        for index in 0..<33 {
            countSession.receive(
                .itemStarted(
                    threadId: "live-thread",
                    turnId: "turn-1",
                    item: fileChangeItem(id: "change-\(index)", text: "x")
                )
            )
        }
        XCTAssertEqual(
            countSession.approvalDecisions(for: fileApproval(id: 51, itemID: "change-0")),
            ApprovalDecision.allCases
        )
        XCTAssertEqual(
            countSession.approvalDecisions(for: fileApproval(id: 52, itemID: "change-32")),
            [.decline, .cancel]
        )

        let byteSession = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await byteSession.connect()
        byteSession.composerText = "Start"
        await byteSession.send()
        let largeText = String(repeating: "x", count: 4 * 1024 * 1024)
        byteSession.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: fileChangeItem(id: "large-1", text: largeText)
            )
        )
        byteSession.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: fileChangeItem(id: "large-2", text: largeText)
            )
        )
        XCTAssertEqual(
            byteSession.approvalDecisions(for: fileApproval(id: 53, itemID: "large-1")),
            ApprovalDecision.allCases
        )
        XCTAssertEqual(
            byteSession.approvalDecisions(for: fileApproval(id: 54, itemID: "large-2")),
            [.decline, .cancel]
        )
    }

    func testTurnBoundaryClearsFileChangeContexts() async {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        await session.connect()
        session.composerText = "Start"
        await session.send()
        let request = fileApproval(id: 55, itemID: "change")
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: fileChangeItem(id: "change", text: "visible")
            )
        )
        XCTAssertEqual(session.approvalDecisions(for: request), ApprovalDecision.allCases)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.approvalDecisions(for: request), [.decline, .cancel])
    }

    func testApprovalDetailsIncludeCommandNetworkAndPolicyContext() {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        let request = PendingServerRequest(
            id: .integer(2),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "command": .string("curl https://example.com"),
                "cwd": .string("/tmp/project"),
                "networkApprovalContext": .object([
                    "host": .string("example.com"),
                    "protocol": .string("https"),
                ]),
                "additionalPermissions": .object([
                    "network": .object(["enabled": .bool(true)]),
                ]),
                "proposedExecpolicyAmendment": .array([.string("curl")]),
                "proposedNetworkPolicyAmendments": .array([
                    .object([
                        "action": .string("allow"),
                        "host": .string("example.com"),
                    ]),
                ]),
            ])
        )

        XCTAssertEqual(
            session.approvalDetails(for: request).map(\.label),
            [
                "Command",
                "Working directory",
                "Network access",
                "Additional permissions",
                "Execution policy amendment",
                "Network policy amendments",
            ]
        )
    }

    func testCommandApprovalDisplaysActionsWhenCommandIsAbsent() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
        let request = PendingServerRequest(
            id: .integer(3),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "commandActions": .array([
                    .object([
                        "type": .string("read"),
                        "command": .string("cat README.md"),
                    ]),
                ]),
            ])
        )

        let details = session.approvalDetails(for: request)
        XCTAssertEqual(details.map(\.label), ["Command actions"])
        XCTAssertTrue(details[0].value.contains("cat README.md"))
    }

    func testPresentationStatePublishesOnlySafeSemanticData() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "secret prompt"
        await session.send()
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "secret response /Users/test/private"
            )
        )
        session.receive(
            .pendingRequest(
                PendingServerRequest(
                    id: .integer(42),
                    method: "item/commandExecution/requestApproval",
                    params: selectedRequestParams([
                        "turnId": .string("turn-1"),
                        "command": .string("printenv SECRET_TOKEN"),
                    ])
                )
            )
        )

        let state = session.presentationState
        XCTAssertEqual(state.health, .needsApproval)
        XCTAssertEqual(state.taskID, "live-thread")
        XCTAssertEqual(state.turnID, "turn-1")
        XCTAssertTrue(state.petOwnsTurn)
        XCTAssertEqual(state.turnStatus, nil)
        XCTAssertEqual(state.responseRevision, 1)
        XCTAssertEqual(
            state.pendingAttentionRequests,
            [PetPresentationRequest(id: .integer(42), kind: .commandApproval)]
        )
        let reflected = String(reflecting: state)
        XCTAssertFalse(reflected.contains("secret prompt"))
        XCTAssertFalse(reflected.contains("secret response"))
        XCTAssertFalse(reflected.contains("/Users/test/private"))
        XCTAssertFalse(reflected.contains("printenv"))
        XCTAssertFalse(reflected.contains("SECRET_TOKEN"))
    }

    func testPresentationStateTracksUniqueActiveToolsAndResetsAtBoundaries() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        let tool: JSONValue = .object([
            "id": .string("tool-1"),
            "type": .string("commandExecution"),
            "command": .string("private command"),
        ])
        let message: JSONValue = .object([
            "id": .string("message-1"),
            "type": .string("agentMessage"),
        ])

        session.receive(.itemStarted(threadId: "live-thread", turnId: "turn-1", item: tool))
        session.receive(.itemStarted(threadId: "live-thread", turnId: "turn-1", item: tool))
        session.receive(.itemStarted(threadId: "live-thread", turnId: "turn-1", item: message))
        XCTAssertEqual(session.presentationState.activeToolCount, 1)

        session.receive(.itemCompleted(threadId: "live-thread", turnId: "turn-1", item: tool))
        XCTAssertEqual(session.presentationState.activeToolCount, 0)

        session.receive(.itemStarted(threadId: "live-thread", turnId: "turn-1", item: tool))
        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )
        XCTAssertEqual(session.presentationState.activeToolCount, 0)
        XCTAssertEqual(session.presentationState.turnStatus, .completed)
        XCTAssertFalse(session.presentationState.petOwnsTurn)

        session.receive(.disconnected("private raw error"))
        XCTAssertEqual(session.presentationState.activeToolCount, 0)
        XCTAssertEqual(session.presentationState.health, .offline)
        XCTAssertFalse(String(reflecting: session.presentationState).contains("private raw error"))
    }

    func testShutdownPublishesClearedActiveAndTerminalPresentationWithoutDisconnectEvent() async {
        let activeService = FakeCodexService()
        let activeSession = makeConnectedSession(service: activeService)
        await activeSession.connect()
        activeSession.composerText = "Start"
        await activeSession.send()
        activeSession.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: .object([
                    "id": .string("tool-1"),
                    "type": .string("commandExecution"),
                ])
            )
        )
        XCTAssertEqual(activeSession.presentationState.activeToolCount, 1)

        await activeSession.shutdown()

        XCTAssertEqual(activeSession.presentationState.health, .offline)
        XCTAssertNil(activeSession.presentationState.taskID)
        XCTAssertNil(activeSession.presentationState.turnID)
        XCTAssertFalse(activeSession.presentationState.petOwnsTurn)
        XCTAssertNil(activeSession.presentationState.turnStatus)
        XCTAssertEqual(activeSession.presentationState.activeToolCount, 0)

        let terminalService = FakeCodexService()
        let terminalSession = makeConnectedSession(service: terminalService)
        await terminalSession.connect()
        terminalSession.composerText = "Finish"
        await terminalSession.send()
        terminalSession.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )
        XCTAssertEqual(terminalSession.presentationState.turnStatus, .completed)

        await terminalSession.shutdown()

        XCTAssertNil(terminalSession.presentationState.turnStatus)
        XCTAssertEqual(terminalSession.presentationState.health, .offline)
    }

    func testExternalSelectedTurnTracksToolsWithoutRenderingResponseContent() async {
        let service = FakeCodexService(initialThreadStatus: .active)
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.receive(.turnStarted(threadId: "live-thread", turnId: "external-turn"))
        let tool: JSONValue = .object([
            "id": .string("external-tool"),
            "type": .string("commandExecution"),
        ])

        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "foreign-turn",
                item: tool
            )
        )
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "external-turn",
                item: tool
            )
        )
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "external-turn",
                item: .object([
                    "id": .string("external-message"),
                    "type": .string("agentMessage"),
                ])
            )
        )
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "external-turn",
                itemId: "external-message",
                delta: "must remain private to the external task"
            )
        )

        XCTAssertEqual(session.presentationState.turnID, "external-turn")
        XCTAssertFalse(session.presentationState.petOwnsTurn)
        XCTAssertEqual(session.presentationState.activeToolCount, 1)
        XCTAssertEqual(session.presentationState.responseRevision, 0)
        XCTAssertTrue(session.responseText.isEmpty)

        session.receive(
            .itemCompleted(
                threadId: "live-thread",
                turnId: "external-turn",
                item: tool
            )
        )
        XCTAssertEqual(session.presentationState.activeToolCount, 0)
    }

    func testResponseRevisionChangesOnlyWhenVisibleResponseChanges() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        XCTAssertEqual(session.presentationState.responseRevision, 0)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: ""
            )
        )
        XCTAssertEqual(session.presentationState.responseRevision, 0)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "Hello"
            )
        )
        XCTAssertEqual(session.presentationState.responseRevision, 1)

        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: .object(["id": .string("tool-1"), "type": .string("commandExecution")])
            )
        )
        XCTAssertEqual(session.presentationState.responseRevision, 1)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: " world"
            )
        )
        XCTAssertEqual(session.presentationState.responseRevision, 2)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )
        XCTAssertEqual(session.presentationState.responseRevision, 2)

        session.composerText = "Next"
        await session.send()
        XCTAssertEqual(session.presentationState.responseRevision, 3)
    }

    private func makeConnectedSession(
        service: FakeCodexService,
        liveVoice: LiveVoiceCoordinator
    ) -> PetSession {
        PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp",
            liveVoice: liveVoice
        )
    }

    private func makeConnectedVoiceDisclosureSession(
        disclosureID: String?
    ) async -> (
        session: PetSession,
        store: InMemoryPetPreferencesStore,
        harness: SessionVoiceHarness
    ) {
        let service = FakeCodexService(
            liveVoiceAvailability: .available
        )
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(
                voiceDisclosureID: disclosureID
            )
        )
        let harness = SessionVoiceHarness()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: "/tmp",
            liveVoice: harness.coordinator
        )
        await session.connect()
        return (session, store, harness)
    }

    private func startListening(
        session: PetSession,
        service: FakeCodexService,
        harness: SessionVoiceHarness
    ) async {
        let expectedStartCount = await service.realtimeStartRequests.count + 1
        XCTAssertTrue(session.startVoice())
        await finishListeningStartup(
            session: session,
            service: service,
            harness: harness,
            expectedStartCount: expectedStartCount
        )
    }

    private func finishListeningStartup(
        session: PetSession,
        service: FakeCodexService,
        harness: SessionVoiceHarness,
        expectedStartCount: Int = 1
    ) async {
        await eventually {
            await service.realtimeStartRequests.count == expectedStartCount
        }
        session.receive(
            .realtime(
                .started(
                    threadID: "live-thread",
                    sessionID: "live-thread",
                    version: .v3
                )
            )
        )
        session.receive(
            .realtime(
                .sdp(threadID: "live-thread", value: "answer-sdp")
            )
        )
        guard let host = harness.hosts.last else {
            return XCTFail("Expected a media host")
        }
        host.emit(.captureStarted(generation: host.generation))
        host.emit(
            .peerState(
                generation: host.generation,
                state: .connected
            )
        )
        await eventually {
            session.liveVoice.state == .listening(muted: false)
        }
    }

    private func eventually(
        attempts: Int = 200,
        _ condition: () async -> Bool
    ) async {
        for _ in 0..<attempts {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("Condition did not become true")
    }

    private func makeConnectedSession(service: FakeCodexService) -> PetSession {
        PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp"
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func selectedRequestParams(
        _ fields: [String: JSONValue] = [:],
        threadID: String = "live-thread"
    ) -> JSONValue {
        var fields = fields
        fields["threadId"] = .string(threadID)
        return .object(fields)
    }

    private func fileApproval(id: Int64, itemID: String) -> PendingServerRequest {
        PendingServerRequest(
            id: .integer(id),
            method: "item/fileChange/requestApproval",
            params: .object(["itemId": .string(itemID)])
        )
    }

    private func fileChangeItem(id: String, text: String) -> JSONValue {
        .object([
            "id": .string(id),
            "type": .string("fileChange"),
            "changes": .array([.object(["diff": .string(text)])]),
        ])
    }
}

@MainActor
private final class SessionVoiceActionLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }

    func clear() {
        entries.removeAll()
    }
}

@MainActor
private final class SessionVoiceHarness {
    let mount = SessionVoiceMediaMount()
    let sleeper = SessionVoiceSleeper()
    private let answerGate: ResponseGate?
    private let localStopGate: ResponseGate?
    private let transportCloseGate: ResponseGate?
    private let actionLog: SessionVoiceActionLog?
    private(set) var hosts: [SessionVoiceMediaHost] = []

    init(
        answerGate: ResponseGate? = nil,
        localStopGate: ResponseGate? = nil,
        transportCloseGate: ResponseGate? = nil,
        actionLog: SessionVoiceActionLog? = nil
    ) {
        self.answerGate = answerGate
        self.localStopGate = localStopGate
        self.transportCloseGate = transportCloseGate
        self.actionLog = actionLog
    }

    lazy var coordinator: LiveVoiceCoordinator = {
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { [unowned self] generation, _, eventHandler in
                let host = SessionVoiceMediaHost(
                    generation: generation,
                    eventHandler: eventHandler,
                    answerGate: self.answerGate,
                    localStopGate: self.localStopGate,
                    transportCloseGate: self.transportCloseGate,
                    actionLog: self.actionLog
                )
                self.hosts.append(host)
                return host
            },
            sleeper: sleeper
        )
        coordinator.installMediaMount(mount)
        return coordinator
    }()
}

@MainActor
private final class SessionVoiceSleeper: LiveVoiceSleeping {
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
            try await withCheckedThrowingContinuation { continuation in
                requests.append(
                    Request(
                        id: id,
                        duration: duration,
                        continuation: continuation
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
        guard let index = requests.firstIndex(where: { $0.duration == duration }) else {
            return XCTFail("No sleeper request for \(duration)")
        }
        let request = requests.remove(at: index)
        request.continuation.resume()
    }

    private func cancel(id: UInt64) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else {
            return
        }
        let request = requests.remove(at: index)
        request.continuation.resume(throwing: CancellationError())
    }
}

@MainActor
private final class SessionVoiceMediaMount: VoiceMediaViewMounting {
    func mountVoiceMediaView(_: NSView) {}
    func unmountVoiceMediaView(_: NSView) {}
}

@MainActor
private final class SessionVoiceMediaHost: VoiceMediaHosting {
    let generation: UInt64
    private let eventHandler: VoiceWebViewHost.EventHandler
    private let answerGate: ResponseGate?
    private let localStopGate: ResponseGate?
    private let transportCloseGate: ResponseGate?
    private let actionLog: SessionVoiceActionLog?
    private(set) var applyAnswerRequests: [String] = []
    private(set) var muteRequests: [Bool] = []

    init(
        generation: UInt64,
        eventHandler: @escaping VoiceWebViewHost.EventHandler,
        answerGate: ResponseGate?,
        localStopGate: ResponseGate?,
        transportCloseGate: ResponseGate?,
        actionLog: SessionVoiceActionLog?
    ) {
        self.generation = generation
        self.eventHandler = eventHandler
        self.answerGate = answerGate
        self.localStopGate = localStopGate
        self.transportCloseGate = transportCloseGate
        self.actionLog = actionLog
    }

    func requestOffer() async throws -> String {
        "offer-sdp"
    }

    func applyAnswer(_ sdp: String) async throws {
        applyAnswerRequests.append(sdp)
        if let answerGate {
            await answerGate.wait()
        }
    }

    func setMuted(_ muted: Bool) async throws {
        muteRequests.append(muted)
    }

    func stopLocalMedia()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        actionLog?.record("local.stop")
        let gate = localStopGate
        return Task {
            if let gate {
                await gate.wait()
            }
            return .success(())
        }
    }

    func closeTransport() -> Task<Void, Never> {
        actionLog?.record("host.close")
        let gate = transportCloseGate
        return Task {
            if let gate {
                await gate.wait()
            }
        }
    }

    func dispose() {
        actionLog?.record("host.dispose")
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }
}

private enum FakeCodexServiceError: Error, LocalizedError, Sendable {
    case connectFailed
    case responseFailed
    case resumeFailed
    case startFailed
    case unsubscribeFailed
    case turnFailed
    case steerFailed
    case interruptFailed
    case realtimeStartFailed
    case realtimeStopFailed

    var errorDescription: String? {
        switch self {
        case .connectFailed: "Connect failed."
        case .responseFailed: "Response failed."
        case .resumeFailed: "Resume failed."
        case .startFailed: "Start failed."
        case .unsubscribeFailed: "Unsubscribe failed."
        case .turnFailed: "Turn failed."
        case .steerFailed: "Steer failed."
        case .interruptFailed: "Interrupt failed."
        case .realtimeStartFailed: "Realtime start failed."
        case .realtimeStopFailed: "Realtime stop failed."
        }
    }
}

private actor ResponseGate {
    private var entered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func wait() async {
        entered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        guard !isOpen else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

private final class SequentialCodexServiceFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var services: [any CodexServing]

    init(services: [any CodexServing]) {
        self.services = services
    }

    func makeService() -> any CodexServing {
        lock.lock()
        defer { lock.unlock() }
        precondition(!services.isEmpty, "No fake service remains")
        return services.removeFirst()
    }
}

private actor FakeCodexService: CodexServing {
    enum ResumeBehavior: Sendable {
        case succeed
        case unavailable
        case failed
    }

    struct ResumeRequest: Sendable {
        let cwd: String
        let threadID: String
    }

    struct ListRequest: Sendable {
        let cwd: String
        let limit: Int
    }

    struct TurnRequest: Sendable {
        let threadID: String
        let text: String
        let overrides: TurnOverrides
    }

    struct SteerRequest: Sendable {
        let threadID: String
        let expectedTurnID: String
        let text: String
    }

    struct Response: Sendable {
        let id: RPCID
        let result: JSONValue
    }

    struct RealtimeStartRequest: Sendable, Equatable {
        let threadID: String
        let offerSDP: String
        let voice: LiveVoicePersona
    }

    private struct RemoteSession: LiveVoiceRemoteSession {
        let service: FakeCodexService
        let threadID: String

        func waitUntilStarted() async throws {
            try await service.waitForRealtimeStartResult()
        }

        func admitStop() async throws {
            try await service.admitRealtimeStopRequest(
                threadID: threadID
            )
        }
    }

    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private(set) var startRequests: [String] = []
    private(set) var resumeRequests: [ResumeRequest] = []
    private(set) var listRequests: [ListRequest] = []
    private(set) var unsubscribeRequests: [String] = []
    private(set) var turnRequests: [TurnRequest] = []
    private(set) var steerRequests: [SteerRequest] = []
    private(set) var interruptRequests: [(threadID: String, turnID: String)] = []
    private(set) var realtimeStartRequests: [RealtimeStartRequest] = []
    private(set) var realtimeStopRequests: [String] = []
    private(set) var responses: [Response] = []
    private(set) var connectRequests = 0
    private(set) var disconnectRequests = 0
    private let connectGate: ResponseGate?
    private let connectError: FakeCodexServiceError?
    private let firstResponseGate: ResponseGate?
    private let failFirstResponse: Bool
    private let resumeBehavior: ResumeBehavior
    private var startedThreadIDs: [String]
    private let recentThreads: [ThreadSummary]
    private let recentThreadResults: [[ThreadSummary]]
    private let firstListGate: ResponseGate?
    private let failingStartRequestNumbers: Set<Int>
    private let unsubscribeFails: Bool
    private let failingTurnRequestNumbers: Set<Int>
    private let failingSteerRequestNumbers: Set<Int>
    private let failingInterruptRequestNumbers: Set<Int>
    private let firstTurnGate: ResponseGate?
    private let secondTurnGate: ResponseGate?
    private let firstSteerGate: ResponseGate?
    private let gatedStartRequestNumber: Int?
    private let startGate: ResponseGate?
    private let pendingRequestBeforeStartResponseNumber: Int?
    private let compatibilityErrorBeforeStartResponseNumber: Int?
    private let completingTurnRequestNumbers: Set<Int>
    private let provisionalTurnIDBeforeResponse: String?
    private let initialThreadStatus: ThreadRuntimeStatus
    private let initialActiveTurnID: String?
    private let approvalPolicy: String
    private let liveVoiceAvailability: LiveVoiceAvailability
    private let actionLog: SessionVoiceActionLog?
    private let startRealtimeGate: ResponseGate?
    private let stopRealtimeGate: ResponseGate?
    private let startRealtimeError: FakeCodexServiceError?
    private let stopRealtimeError: FakeCodexServiceError?

    init(
        firstResponseGate: ResponseGate? = nil,
        failFirstResponse: Bool = false,
        resumeBehavior: ResumeBehavior = .succeed,
        startedThreadIDs: [String] = ["live-thread"],
        recentThreads: [ThreadSummary] = [],
        recentThreadResults: [[ThreadSummary]] = [],
        firstListGate: ResponseGate? = nil,
        failingStartRequestNumbers: Set<Int> = [],
        unsubscribeFails: Bool = false,
        failingTurnRequestNumbers: Set<Int> = [],
        failingSteerRequestNumbers: Set<Int> = [],
        failingInterruptRequestNumbers: Set<Int> = [],
        firstTurnGate: ResponseGate? = nil,
        secondTurnGate: ResponseGate? = nil,
        firstSteerGate: ResponseGate? = nil,
        gatedStartRequestNumber: Int? = nil,
        startGate: ResponseGate? = nil,
        pendingRequestBeforeStartResponseNumber: Int? = nil,
        compatibilityErrorBeforeStartResponseNumber: Int? = nil,
        completingTurnRequestNumbers: Set<Int> = [],
        provisionalTurnIDBeforeResponse: String? = nil,
        initialThreadStatus: ThreadRuntimeStatus = .idle,
        initialActiveTurnID: String? = nil,
        approvalPolicy: String = "on-request",
        liveVoiceAvailability: LiveVoiceAvailability = .unavailable(
            .unsupportedCodexVersion(expected: "0.145.0", detected: "test")
        ),
        actionLog: SessionVoiceActionLog? = nil,
        startRealtimeGate: ResponseGate? = nil,
        stopRealtimeGate: ResponseGate? = nil,
        startRealtimeError: FakeCodexServiceError? = nil,
        stopRealtimeError: FakeCodexServiceError? = nil,
        connectGate: ResponseGate? = nil,
        connectError: FakeCodexServiceError? = nil
    ) {
        self.firstResponseGate = firstResponseGate
        self.failFirstResponse = failFirstResponse
        self.resumeBehavior = resumeBehavior
        self.startedThreadIDs = startedThreadIDs
        self.recentThreads = recentThreads
        self.recentThreadResults = recentThreadResults
        self.firstListGate = firstListGate
        self.failingStartRequestNumbers = failingStartRequestNumbers
        self.unsubscribeFails = unsubscribeFails
        self.failingTurnRequestNumbers = failingTurnRequestNumbers
        self.failingSteerRequestNumbers = failingSteerRequestNumbers
        self.failingInterruptRequestNumbers = failingInterruptRequestNumbers
        self.firstTurnGate = firstTurnGate
        self.secondTurnGate = secondTurnGate
        self.firstSteerGate = firstSteerGate
        self.gatedStartRequestNumber = gatedStartRequestNumber
        self.startGate = startGate
        self.pendingRequestBeforeStartResponseNumber = pendingRequestBeforeStartResponseNumber
        self.compatibilityErrorBeforeStartResponseNumber =
            compatibilityErrorBeforeStartResponseNumber
        self.completingTurnRequestNumbers = completingTurnRequestNumbers
        self.provisionalTurnIDBeforeResponse = provisionalTurnIDBeforeResponse
        self.initialThreadStatus = initialThreadStatus
        self.initialActiveTurnID = initialActiveTurnID
        self.approvalPolicy = approvalPolicy
        self.liveVoiceAvailability = liveVoiceAvailability
        self.actionLog = actionLog
        self.startRealtimeGate = startRealtimeGate
        self.stopRealtimeGate = stopRealtimeGate
        self.startRealtimeError = startRealtimeError
        self.stopRealtimeError = stopRealtimeError
        self.connectGate = connectGate
        self.connectError = connectError
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        connectRequests += 1
        await actionLog?.record("service.connect")
        self.eventHandler = eventHandler
        if let connectGate {
            await connectGate.wait()
        }
        if let connectError {
            throw connectError
        }
        return ConnectionInfo(
            codexVersion: "0.144.4",
            codexHome: "/Users/test/.codex",
            userAgent: "test",
            warning: nil,
            liveVoiceAvailability: liveVoiceAvailability
        )
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        listRequests.append(ListRequest(cwd: cwd, limit: limit))
        let requestIndex = listRequests.count - 1
        if requestIndex == 0, let firstListGate { await firstListGate.wait() }
        if recentThreadResults.indices.contains(requestIndex) {
            return recentThreadResults[requestIndex]
        }
        return recentThreads
    }

    func listModels() async throws -> [ModelOption] {
        [
            ModelOption(
                id: "gpt-5-codex",
                model: "gpt-5-codex",
                displayName: "GPT-5 Codex",
                description: "Test model",
                isDefault: true
            ),
        ]
    }

    func startThread(cwd: String) async throws -> ThreadInfo {
        startRequests.append(cwd)
        await actionLog?.record("service.startThread.\(startRequests.count)")
        if startRequests.count == gatedStartRequestNumber, let startGate {
            await startGate.wait()
        }
        if failingStartRequestNumbers.contains(startRequests.count) {
            throw FakeCodexServiceError.startFailed
        }
        let id = startedThreadIDs.isEmpty ? "live-thread" : startedThreadIDs.removeFirst()
        if startRequests.count == pendingRequestBeforeStartResponseNumber {
            await eventHandler?(
                .pendingRequest(
                    PendingServerRequest(
                        id: .integer(90),
                        method: "item/commandExecution/requestApproval",
                        params: .object([
                            "threadId": .string(id),
                            "turnId": .string("external-turn"),
                            "command": .string("pwd"),
                        ])
                    )
                )
            )
        }
        if startRequests.count == compatibilityErrorBeforeStartResponseNumber {
            await eventHandler?(
                .compatibilityError(
                    threadId: id,
                    turnId: "candidate-turn",
                    message: "Candidate error"
                )
            )
        }
        return threadInfo(id: id, cwd: cwd)
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        resumeRequests.append(ResumeRequest(cwd: cwd, threadID: threadId))
        await actionLog?.record("service.resumeThread.\(resumeRequests.count)")
        switch resumeBehavior {
        case .succeed:
            if let summary = recentThreads.first(where: { $0.id == threadId }) {
                return ThreadInfo(
                    id: threadId,
                    name: summary.name,
                    preview: summary.preview,
                    cwd: cwd,
                    recencyDate: summary.recencyDate,
                    runtimeStatus: initialThreadStatus,
                    activeTurnID: initialActiveTurnID,
                    model: "gpt-5-codex",
                    sandbox: "workspace-write",
                    approvalPolicy: "on-request",
                    approvalsReviewer: "user"
                )
            }
            return threadInfo(id: threadId, cwd: cwd)
        case .unavailable:
            throw RPCError(code: -32600, message: "thread unavailable", data: nil)
        case .failed:
            throw FakeCodexServiceError.resumeFailed
        }
    }

    func unsubscribeThread(threadId: String) async throws {
        unsubscribeRequests.append(threadId)
        if unsubscribeFails { throw FakeCodexServiceError.unsubscribeFailed }
    }

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        turnRequests.append(
            TurnRequest(threadID: threadId, text: text, overrides: overrides)
        )
        let requestNumber = turnRequests.count
        if requestNumber == 1, let firstTurnGate { await firstTurnGate.wait() }
        if requestNumber == 2, let secondTurnGate { await secondTurnGate.wait() }
        if requestNumber == 1, let provisionalTurnIDBeforeResponse {
            await eventHandler?(
                .turnStarted(threadId: threadId, turnId: provisionalTurnIDBeforeResponse)
            )
            await eventHandler?(
                .agentDelta(
                    threadId: threadId,
                    turnId: provisionalTurnIDBeforeResponse,
                    itemId: "provisional-message",
                    delta: "External output"
                )
            )
        }
        if failingTurnRequestNumbers.contains(requestNumber) {
            throw FakeCodexServiceError.turnFailed
        }
        let turn = TurnInfo(id: "turn-\(requestNumber)")
        if completingTurnRequestNumbers.contains(requestNumber) {
            await eventHandler?(.turnStarted(threadId: threadId, turnId: turn.id))
            await eventHandler?(
                .agentDelta(
                    threadId: threadId,
                    turnId: turn.id,
                    itemId: "early-message",
                    delta: "Early output"
                )
            )
            await eventHandler?(
                .turnCompleted(
                    threadId: threadId,
                    turnId: turn.id,
                    status: .completed,
                    message: nil
                )
            )
        }
        return turn
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {
        steerRequests.append(
            SteerRequest(
                threadID: threadId,
                expectedTurnID: expectedTurnId,
                text: text
            )
        )
        let requestNumber = steerRequests.count
        if requestNumber == 1, let firstSteerGate { await firstSteerGate.wait() }
        if failingSteerRequestNumbers.contains(requestNumber) {
            throw FakeCodexServiceError.steerFailed
        }
    }

    func interrupt(threadId: String, turnId: String) async throws {
        interruptRequests.append((threadId, turnId))
        if failingInterruptRequestNumbers.contains(interruptRequests.count) {
            throw FakeCodexServiceError.interruptFailed
        }
    }

    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        await actionLog?.record("remote.start")
        realtimeStartRequests.append(
            RealtimeStartRequest(
                threadID: threadID,
                offerSDP: offerSDP,
                voice: voice
            )
        )
        return RemoteSession(service: self, threadID: threadID)
    }

    private func waitForRealtimeStartResult() async throws {
        if let startRealtimeGate {
            await startRealtimeGate.wait()
        }
        if let startRealtimeError {
            throw startRealtimeError
        }
    }

    private func admitRealtimeStopRequest(
        threadID: String
    ) async throws {
        await actionLog?.record("remote.stop")
        realtimeStopRequests.append(threadID)
        if let stopRealtimeGate {
            await stopRealtimeGate.wait()
        }
        if let stopRealtimeError {
            throw stopRealtimeError
        }
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        responses.append(Response(id: requestId, result: result))
        guard responses.count == 1 else { return }
        if let firstResponseGate { await firstResponseGate.wait() }
        if failFirstResponse { throw FakeCodexServiceError.responseFailed }
    }

    func emit(_ event: CodexEvent) async {
        await eventHandler?(event)
    }

    func emit(_ event: CodexEvent, after gate: ResponseGate) async {
        let retainedHandler = eventHandler
        await gate.wait()
        await retainedHandler?(event)
    }

    func disconnect() async {
        disconnectRequests += 1
        await actionLog?.record("service.disconnect")
        eventHandler = nil
    }

    private func threadInfo(id: String, cwd: String) -> ThreadInfo {
        ThreadInfo(
            id: id,
            name: id == "recent-thread" ? "Recent task" : "Task \(id)",
            preview: id == "recent-thread" ? "Resume this" : "Preview \(id)",
            cwd: cwd,
            recencyDate: Date(timeIntervalSince1970: 1_700_000_000),
            runtimeStatus: initialThreadStatus,
            activeTurnID: initialActiveTurnID,
            model: "gpt-5-codex",
            sandbox: "workspace-write",
            approvalPolicy: approvalPolicy,
            approvalsReviewer: "user"
        )
    }
}

private final class InMemoryPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(
        preferences: PetPreferences = PetPreferences(
            voiceDisclosureID: LiveVoiceDisclosure.currentID
        )
    ) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }

}
