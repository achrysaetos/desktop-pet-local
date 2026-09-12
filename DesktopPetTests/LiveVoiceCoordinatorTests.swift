import AppKit
import Combine
import XCTest
@testable import DesktopPet

@MainActor
final class LiveVoiceCoordinatorTests: XCTestCase {
    func testInitialPresentationAndDerivedPresentationBehavior() {
        let harness = VoiceCoordinatorHarness(initialAvailability: nil)

        XCTAssertEqual(
            harness.coordinator.presentation,
            LiveVoicePresentation(
                state: .unavailable(.notConnected),
                userCaption: nil,
                assistantCaption: nil
            )
        )
        XCTAssertFalse(harness.coordinator.presentation.blocksTyping)
        XCTAssertFalse(harness.coordinator.presentation.assistantIsSpeaking)
        XCTAssertFalse(harness.coordinator.presentation.canRetry)

        for (state, assistantIsSpeaking) in [
            (LiveVoiceState.listening(muted: false), false),
            (LiveVoiceState.listening(muted: true), false),
            (LiveVoiceState.speaking(muted: false), true),
            (LiveVoiceState.speaking(muted: true), true),
        ] {
            let active = LiveVoicePresentation(
                state: state,
                userCaption: nil,
                assistantCaption: nil
            )
            XCTAssertTrue(active.blocksTyping)
            XCTAssertEqual(
                active.assistantIsSpeaking,
                assistantIsSpeaking
            )
            XCTAssertFalse(active.canRetry)
        }

        let retryable = LiveVoicePresentation(
            state: .failed(VoiceFailure(message: "retry", retryGate: .allowed)),
            userCaption: nil,
            assistantCaption: nil
        )
        XCTAssertFalse(retryable.blocksTyping)
        XCTAssertFalse(retryable.assistantIsSpeaking)
        XCTAssertTrue(retryable.canRetry)
    }

    func testEligibleStartSynchronouslyOwnsOneGenerationHostAndOfferEffect() async {
        let harness = VoiceCoordinatorHarness()

        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )

        XCTAssertEqual(harness.coordinator.state, .requestingPermission)
        XCTAssertEqual(harness.hosts.map(\.generation), [1])
        XCTAssertEqual(harness.mount.mountedViews.count, 1)
        XCTAssertEqual(harness.remote.startRequests.count, 0)
        XCTAssertEqual(harness.sleeper.activeDurations, [])

        await eventually {
            harness.hosts.first?.requestOfferCount == 1
        }
        XCTAssertEqual(harness.hosts[0].stopLocalMediaCount, 0)
        XCTAssertEqual(harness.hosts[0].closeTransportCount, 0)
        XCTAssertEqual(harness.hosts[0].disposeCount, 0)
        XCTAssertEqual(harness.remote.stopRequests, [])
        harness.hosts[0].resolveOffer(.failure(.javascript(operation: "denied")))
        await eventually {
            harness.hosts[0].stopLocalMediaCount == 1
        }
        harness.hosts[0].resolveLocalStop(.success(()))
        await eventually {
            if case .failed = harness.coordinator.state { return true }
            return false
        }
    }

    func testPersonaChangeAfterStartAppliesOnlyToTheNextSession() async {
        let harness = VoiceCoordinatorHarness()
        harness.coordinator.setPreferredPersona(.maple)

        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        let firstHost = harness.hosts[0]
        await eventually { firstHost.requestOfferCount == 1 }
        harness.coordinator.setPreferredPersona(.cove)
        firstHost.resolveOffer(.success("first-offer"))
        await eventually { harness.remote.startRequests.count == 1 }

        XCTAssertEqual(harness.remote.startRequests[0].voice, .maple)

        harness.remote.resolveStart(.failure(.unavailable))
        await eventually { firstHost.stopLocalMediaCount == 1 }
        firstHost.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        harness.remote.resolveStop(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually { harness.coordinator.presentation.canRetry }

        let secondRemote = FakeLiveVoiceRemote()
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: secondRemote
            )
        )
        let secondHost = harness.hosts[1]
        await eventually { secondHost.requestOfferCount == 1 }
        secondHost.resolveOffer(.success("second-offer"))
        await eventually { secondRemote.startRequests.count == 1 }

        XCTAssertEqual(secondRemote.startRequests[0].voice, .cove)

        secondRemote.resolveStart(.failure(.unavailable))
        await eventually { secondHost.stopLocalMediaCount == 1 }
        secondHost.resolveLocalStop(.success(()))
        await eventually { secondRemote.stopRequests == ["thread-1"] }
        secondRemote.resolveStop(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually { harness.coordinator.presentation.canRetry }
    }

    func testStartRejectsMissingMediaMountWithoutCreatingEffects() {
        let harness = VoiceCoordinatorHarness(installMount: false)

        XCTAssertFalse(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        XCTAssertEqual(harness.coordinator.state, .idle)
        XCTAssertEqual(harness.hosts.count, 0)
        XCTAssertEqual(harness.mount.mountedViews.count, 0)
        XCTAssertEqual(harness.remote.startRequests.count, 0)
        XCTAssertEqual(harness.sleeper.activeDurations, [])
    }

    func testHostFactoryFailureMapsToRetryableResourceUnavailable() {
        let mount = FakeVoiceMediaMount()
        let remote = FakeLiveVoiceRemote()
        var factoryCalls = 0
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { _, _, _ in
                factoryCalls += 1
                throw VoiceMediaHostError.resourceUnavailable
            }
        )
        coordinator.installMediaMount(mount)
        coordinator.connectionDidReset(availability: .available)

        XCTAssertTrue(
            coordinator.start(
                threadID: "thread-1",
                remote: remote
            )
        )
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertEqual(
            coordinator.state,
            .failed(
                VoiceFailure(
                    message: "Voice media resources are unavailable.",
                    retryGate: .allowed
                )
            )
        )
        XCTAssertEqual(mount.mountedViews.count, 0)
        XCTAssertEqual(remote.startRequests.count, 0)
    }

    func testRepeatedStartIsRejectedAcrossRequestingConnectingListeningAndStopping() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        XCTAssertFalse(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        XCTAssertEqual(harness.hosts.count, 1)

        let host = harness.hosts[0]
        harness.coordinator.consumeMediaEvent(.captureStarted(generation: 1))
        XCTAssertEqual(harness.coordinator.state, .connecting)
        XCTAssertFalse(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))

        await eventually { host.requestOfferCount == 1 }
        host.resolveOffer(.success("offer-secret"))
        await eventually { harness.remote.startRequests.count == 1 }
        harness.remote.resolveStart(.success(()))
        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer-secret"),
            selectedThreadID: "thread-1"
        )
        await eventually { host.applyAnswerRequests.count == 1 }
        host.resolveAnswer(.success(()))
        harness.coordinator.consumeMediaEvent(
            .peerState(generation: 1, state: .connected)
        )
        await eventually {
            harness.coordinator.state == .listening(muted: false)
        }
        XCTAssertFalse(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))

        harness.coordinator.consumeMediaEvent(
            .peerState(generation: 1, state: .failed)
        )
        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertFalse(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        XCTAssertEqual(harness.hosts.count, 1)

        await eventually { host.stopLocalMediaCount == 1 }
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests.count == 1 }
        harness.remote.resolveStop(.success(()))
    }


    func testRetryableTerminalFailureAcceptsOnlyExplicitNewStartAndClearsCaptions() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let firstHost = harness.hosts[0]
        await eventually { firstHost.requestOfferCount == 1 }
        firstHost.resolveOffer(.failure(.invalidOffer))
        await eventually { firstHost.stopLocalMediaCount == 1 }
        firstHost.resolveLocalStop(.success(()))
        await eventually {
            harness.coordinator.presentation.canRetry
        }

        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        XCTAssertEqual(harness.coordinator.state, .requestingPermission)
        XCTAssertNil(harness.coordinator.presentation.userCaption)
        XCTAssertNil(harness.coordinator.presentation.assistantCaption)
        XCTAssertEqual(harness.hosts.map(\.generation), [1, 3])

        let secondHost = harness.hosts[1]
        await eventually { secondHost.requestOfferCount == 1 }
        secondHost.resolveOffer(.failure(.invalidOffer))
        await eventually { secondHost.stopLocalMediaCount == 1 }
        secondHost.resolveLocalStop(.success(()))
    }


    func testRepresentativeOutOfOrderStartupWaitsForEveryMilestone() async {
        let order: [StartupAction] = [
            .peerConnected,
            .answerApplied,
            .started,
            .requestAccepted,
        ]
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)

        for (index, action) in order.enumerated() {
            await perform(action, harness: harness, host: host)
            if index < order.count - 1 {
                XCTAssertEqual(harness.coordinator.state, .connecting)
            }
        }

        await eventually {
            harness.coordinator.state == .listening(muted: false)
                && harness.sleeper.activeDurations.isEmpty
        }
    }

    func testDuplicateMatchingNotificationsDoNotRepeatAnswerOrRegressState() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)

        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer-secret"),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(host.applyAnswerRequests, [])
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer-secret"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .connected))
        harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .connected))

        await eventually { host.applyAnswerRequests.count == 1 }
        host.resolveAnswer(.success(()))
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.coordinator.state == .listening(muted: false)
        }

        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "duplicate-answer"),
            selectedThreadID: "thread-1"
        )
        await Task.yield()
        XCTAssertEqual(host.applyAnswerRequests, ["answer-secret"])
        XCTAssertEqual(harness.coordinator.state, .listening(muted: false))
    }

    func testMismatchedSelectedOrEventThreadCannotAdvanceStartup() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))

        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-2"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-2", value: "foreign-answer"),
            selectedThreadID: "thread-2"
        )
        harness.coordinator.consume(
            .started(threadID: "thread-2", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consumeMediaEvent(.peerState(generation: 99, state: .connected))
        await Task.yield()

        XCTAssertEqual(harness.coordinator.state, .connecting)
        XCTAssertEqual(host.applyAnswerRequests, [])

        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer-secret"),
            selectedThreadID: "thread-1"
        )
        await eventually { host.applyAnswerRequests.count == 1 }
        host.resolveAnswer(.success(()))
        harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .connected))
        await eventually {
            harness.coordinator.state == .listening(muted: false)
        }
    }

    func testStartedRequiresExactV3AndMatchingOptionalSessionID() async {
        let invalidEvents: [(String, CodexRealtimeEvent)] = [
            (
                "v1",
                .started(
                    threadID: "thread-1",
                    sessionID: nil,
                    version: .unsupported("v1")
                )
            ),
            (
                "v2",
                .started(
                    threadID: "thread-1",
                    sessionID: nil,
                    version: .unsupported("v2")
                )
            ),
            (
                "future",
                .started(
                    threadID: "thread-1",
                    sessionID: nil,
                    version: .unsupported("v99")
                )
            ),
            (
                "session mismatch",
                .started(
                    threadID: "thread-1",
                    sessionID: "realtime-secret",
                    version: .v3
                )
            ),
        ]

        for (name, event) in invalidEvents {
            let harness = VoiceCoordinatorHarness()
            XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
            let host = harness.hosts[0]
            harness.coordinator.consume(event, selectedThreadID: "thread-1")

            XCTAssertEqual(harness.coordinator.state, .stopping, name)
            await eventually { host.stopLocalMediaCount == 1 }
            host.resolveLocalStop(.success(()))
            await eventually {
                guard case let .failed(failure) = harness.coordinator.state else {
                    return false
                }
                return failure.retryGate == .reconnectRequired
                    && !failure.message.contains("realtime-secret")
            }
            XCTAssertFalse(
                harness.coordinator.start(
                    threadID: "thread-1",
                    remote: harness.remote
                ),
                name
            )
            XCTAssertEqual(harness.hosts.count, 1, name)
        }

        for sessionID in [nil, "thread-1"] as [String?] {
            let harness = VoiceCoordinatorHarness()
            let host = await beginRemoteRequest(harness)
            harness.remote.resolveStart(.success(()))
            harness.coordinator.consume(
                .started(
                    threadID: "thread-1",
                    sessionID: sessionID,
                    version: .v3
                ),
                selectedThreadID: "thread-1"
            )
            harness.coordinator.consume(
                .sdp(threadID: "thread-1", value: "answer"),
                selectedThreadID: "thread-1"
            )
            await eventually { host.applyAnswerRequests.count == 1 }
            host.resolveAnswer(.success(()))
            harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .connected))
            await eventually {
                harness.coordinator.state == .listening(muted: false)
            }
        }
    }

    func testNegotiationDeadlineStartsAtCaptureAndCancelsAtMediaReady() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let host = harness.hosts[0]
        await eventually { host.requestOfferCount == 1 }
        XCTAssertEqual(harness.sleeper.activeDurations, [])

        harness.coordinator.consumeMediaEvent(.captureStarted(generation: 1))
        await eventually {
            harness.sleeper.activeDurations == [.seconds(20)]
        }

        host.resolveOffer(.success("offer"))
        await eventually { harness.remote.startRequests.count == 1 }
        harness.remote.resolveStart(.success(()))
        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer"),
            selectedThreadID: "thread-1"
        )
        await eventually { host.applyAnswerRequests.count == 1 }
        host.resolveAnswer(.success(()))
        harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .connected))
        await eventually {
            harness.coordinator.state == .listening(muted: false)
                && harness.sleeper.activeDurations.isEmpty
        }
    }

    func testNegotiationDeadlineFailsWhenAnyMilestoneIsMissing() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let host = harness.hosts[0]
        harness.coordinator.consumeMediaEvent(.captureStarted(generation: 1))
        await eventually {
            harness.sleeper.activeDurations == [.seconds(20)]
        }

        harness.sleeper.fireFirst(duration: .seconds(20))
        await eventually { host.stopLocalMediaCount == 1 }
        XCTAssertEqual(harness.coordinator.state, .stopping)
        host.resolveLocalStop(.success(()))
        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.retryGate == .allowed
        }
    }


    func testOfferAnswerAndPeerFailuresStopLocalMediaWithoutRestart() async {
        enum FailureCase: CaseIterable {
            case offer
            case answer
            case disconnected
            case failed
            case closed
        }

        for failureCase in FailureCase.allCases {
            let harness = VoiceCoordinatorHarness()
            XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
            let host = harness.hosts[0]
            await eventually { host.requestOfferCount == 1 }

            switch failureCase {
            case .offer:
                host.resolveOffer(.failure(.javascript(operation: "capture")))
            case .answer:
                harness.coordinator.consume(
                    .sdp(threadID: "thread-1", value: "answer"),
                    selectedThreadID: "thread-1"
                )
                await eventually { host.applyAnswerRequests.count == 1 }
                host.resolveAnswer(.failure(.invalidAnswer))
                host.resolveOffer(.failure(.staleGeneration))
            case .disconnected:
                harness.coordinator.consumeMediaEvent(
                    .peerState(generation: 1, state: .disconnected)
                )
                host.resolveOffer(.failure(.staleGeneration))
            case .failed:
                harness.coordinator.consumeMediaEvent(
                    .peerState(generation: 1, state: .failed)
                )
                host.resolveOffer(.failure(.staleGeneration))
            case .closed:
                harness.coordinator.consumeMediaEvent(
                    .peerState(generation: 1, state: .closed)
                )
                host.resolveOffer(.failure(.staleGeneration))
            }

            await eventually { host.stopLocalMediaCount == 1 }
            XCTAssertEqual(harness.coordinator.state, .stopping)
            host.resolveLocalStop(.success(()))
            await eventually {
                if case .failed = harness.coordinator.state { return true }
                return false
            }
            XCTAssertEqual(harness.hosts.count, 1)
            XCTAssertEqual(harness.remote.startRequests.count, 0)
        }
    }

    func testStartResponseFailureReleasesLocalMediaAndStopsRemote() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.failure(.unavailable))
        await eventually { host.stopLocalMediaCount == 1 }
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        harness.remote.resolveStop(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually {
            if case .failed = harness.coordinator.state { return true }
            return false
        }
    }

    func testCaptureFailureReleasesLocalMediaWithoutStartingRemote() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        host.emit(
            .failure(
                generation: host.generation,
                message: "Capture failed."
            )
        )
        await eventually { host.stopLocalMediaCount == 1 }
        host.resolveOffer(.failure(.staleGeneration))
        host.resolveLocalStop(.success(()))
        await eventually {
            if case .failed = harness.coordinator.state { return true }
            return false
        }
        XCTAssertTrue(harness.remote.startRequests.isEmpty)
    }

    func testRealtimeErrorsBeforeAndAfterRequestResponseAreVoiceLocal() async {
        for resolveResponseFirst in [false, true] {
            let harness = VoiceCoordinatorHarness()
            let host = await beginRemoteRequest(harness)
            if resolveResponseFirst {
                harness.remote.resolveStart(.success(()))
                await Task.yield()
            }

            harness.coordinator.consume(
                .error(
                    threadID: "thread-1",
                    message: BoundedRealtimeText(
                        value: "server voice failure",
                        wasTruncated: false
                    )
                ),
                selectedThreadID: "thread-1"
            )

            XCTAssertEqual(harness.coordinator.state, .stopping)
            await eventually {
                host.stopLocalMediaCount == 1
            }
            XCTAssertEqual(harness.remote.stopRequests, [])
            host.resolveLocalStop(.success(()))
            if !resolveResponseFirst {
                harness.remote.resolveStart(.success(()))
            }
            await eventually {
                harness.remote.stopRequests.count == 1
            }
            harness.remote.resolveStop(.success(()))
            XCTAssertEqual(harness.hosts.count, 1)
        }
    }

    func testConfigurationProtocolErrorsRequireReconnectAndSanitizeText() async {
        let messages = [
            "configured voice is incompatible\u{0000}",
            "configured mode is nonconversational\u{202E}",
        ]

        for message in messages {
            let harness = VoiceCoordinatorHarness()
            XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
            let host = harness.hosts[0]

            harness.coordinator.consume(
                .error(
                    threadID: "thread-1",
                    message: BoundedRealtimeText(
                        value: message,
                        wasTruncated: false
                    )
                ),
                selectedThreadID: "thread-1"
            )
            await eventually { host.stopLocalMediaCount == 1 }
            host.resolveOffer(.failure(.staleGeneration))
            host.resolveLocalStop(.success(()))
            await eventually {
                guard case let .failed(failure) = harness.coordinator.state else {
                    return false
                }
                return failure.retryGate == .reconnectRequired
                    && !failure.message.contains("\u{0000}")
                    && !failure.message.contains("\u{202E}")
            }
        }
    }

    func testLocalStopFailurePreservesReconnectAndCleansUpWithoutUnsentStopRPC() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        await eventually { host.requestOfferCount == 1 }

        harness.coordinator.consumeProtocolError(
            threadID: "thread-1",
            message: "configured voice is incompatible"
        )
        await eventually { host.stopLocalMediaCount == 1 }
        XCTAssertEqual(harness.remote.startRequests.count, 0)
        XCTAssertEqual(harness.remote.stopRequests, [])

        host.resolveOffer(.failure(.staleGeneration))
        host.resolveLocalStop(.failure(.captureDidNotRelease))
        await eventually {
            guard case .failed = harness.coordinator.state else {
                return false
            }
            return true
        }

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected terminal voice failure")
        }
        XCTAssertEqual(failure.retryGate, .reconnectRequired)
        XCTAssertEqual(host.disposeCount, 1)
        XCTAssertEqual(host.closeTransportCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, [])
    }

    func testMalformedRealtimeNotificationUsesActiveThreadProvenance() async {
        for threadID in ["thread-1", nil] as [String?] {
            let harness = VoiceCoordinatorHarness()
            XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
            let host = harness.hosts[0]

            harness.coordinator.consumeProtocolError(
                threadID: threadID,
                message: "malformed\u{0000} realtime payload"
            )
            await eventually { host.stopLocalMediaCount == 1 }
            host.resolveOffer(.failure(.staleGeneration))
            host.resolveLocalStop(.success(()))
            await eventually {
                guard case let .failed(failure) = harness.coordinator.state else {
                    return false
                }
                return failure.retryGate == .reconnectRequired
                    && !failure.message.contains("\u{0000}")
            }
        }

        let foreign = VoiceCoordinatorHarness()
        XCTAssertTrue(foreign.coordinator.start(threadID: "thread-1", remote: foreign.remote))
        let host = foreign.hosts[0]
        foreign.coordinator.consumeProtocolError(
            threadID: "thread-2",
            message: "foreign malformed payload"
        )
        await Task.yield()
        XCTAssertEqual(foreign.coordinator.state, .requestingPermission)
        XCTAssertEqual(host.stopLocalMediaCount, 0)
        host.resolveOffer(.failure(.invalidOffer))
        await eventually { host.stopLocalMediaCount == 1 }
        host.resolveLocalStop(.success(()))
    }

    func testStaleGenerationCompletionsCannotAffectRetryGeneration() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let firstHost = harness.hosts[0]
        await eventually { firstHost.requestOfferCount == 1 }
        firstHost.resolveOffer(.failure(.invalidOffer))
        await eventually { firstHost.stopLocalMediaCount == 1 }
        firstHost.resolveLocalStop(.success(()))
        await eventually { harness.coordinator.presentation.canRetry }

        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let secondHost = harness.hosts[1]
        harness.coordinator.consumeMediaEvent(.captureStarted(generation: 1))
        harness.coordinator.consumeMediaEvent(.peerState(generation: 1, state: .failed))
        harness.coordinator.consume(
            .started(threadID: "old-thread", sessionID: nil, version: .v3),
            selectedThreadID: "old-thread"
        )
        await Task.yield()

        XCTAssertEqual(harness.coordinator.state, .requestingPermission)
        XCTAssertEqual(secondHost.stopLocalMediaCount, 0)
        await eventually { secondHost.requestOfferCount == 1 }
        secondHost.resolveOffer(.failure(.invalidOffer))
        await eventually { secondHost.stopLocalMediaCount == 1 }
        secondHost.resolveLocalStop(.success(()))
    }


    func testCoordinatorAndHostDeallocateWhileOfferPermissionIsPending() async {
        let mount = FakeVoiceMediaMount()
        let remote = FakeLiveVoiceRemote()
        weak var weakCoordinator: LiveVoiceCoordinator?
        weak var weakHost: FakeVoiceMediaHost?
        var retainedHost: FakeVoiceMediaHost?
        var coordinator: LiveVoiceCoordinator? = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = FakeVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler,
                    cancelsPendingOfferOnTaskCancellation: true
                )
                weakHost = host
                return host
            }
        )
        coordinator?.installMediaMount(mount)
        coordinator?.connectionDidReset(availability: .available)
        weakCoordinator = coordinator

        XCTAssertTrue(
            coordinator?.start(
                threadID: "thread-1",
                remote: remote
            ) == true
        )
        await eventually { weakHost?.requestOfferCount == 1 }
        retainedHost = weakHost

        coordinator = nil

        await eventually {
            weakCoordinator == nil
                && retainedHost?.stopLocalMediaInvocationCount == 1
        }
        XCTAssertEqual(retainedHost?.stopLocalMediaEffectiveCount, 1)
        XCTAssertEqual(retainedHost?.disposeInvocationCount, 0)
        XCTAssertEqual(retainedHost?.disposeEffectiveCount, 0)
        XCTAssertEqual(retainedHost?.closeTransportInvocationCount, 0)
        XCTAssertEqual(retainedHost?.closeTransportEffectiveCount, 0)
        XCTAssertEqual(mount.unmountedViews.count, 0)
        XCTAssertEqual(remote.startRequests.count, 0)
        XCTAssertEqual(remote.stopRequests, [])

        retainedHost?.resolveLocalStop(.success(()))
        await eventually {
            retainedHost?.disposeInvocationCount == 1
                && mount.unmountedViews.count == 1
        }
        XCTAssertEqual(retainedHost?.disposeEffectiveCount, 1)
        XCTAssertEqual(retainedHost?.closeTransportInvocationCount, 2)
        XCTAssertEqual(retainedHost?.closeTransportEffectiveCount, 1)

        retainedHost = nil
        await eventually { weakHost == nil }
        XCTAssertEqual(mount.unmountedViews.count, 1)
        XCTAssertEqual(remote.startRequests.count, 0)
        XCTAssertEqual(remote.stopRequests, [])
    }

    func testDeinitAfterRemoteStartWasObservedStopsLocalBeforeExactlyOneRemoteStop() async {
        var effects: [VoiceCleanupEffect] = []
        let mount = FakeVoiceMediaMount()
        let remote = FakeLiveVoiceRemote {
            effects.append($0)
        }
        weak var weakCoordinator: LiveVoiceCoordinator?
        weak var weakHost: FakeVoiceMediaHost?
        var retainedHost: FakeVoiceMediaHost?
        var coordinator: LiveVoiceCoordinator? = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = FakeVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler,
                    recordEffect: {
                        effects.append($0)
                    }
                )
                weakHost = host
                return host
            }
        )
        coordinator?.installMediaMount(mount)
        coordinator?.connectionDidReset(availability: .available)
        weakCoordinator = coordinator

        XCTAssertTrue(
            coordinator?.start(
                threadID: "thread-1",
                remote: remote
            ) == true
        )
        await eventually { weakHost?.requestOfferCount == 1 }
        retainedHost = weakHost
        retainedHost?.resolveOffer(.success("offer-secret"))
        await eventually { remote.startRequests.count == 1 }
        XCTAssertEqual(effects, [.remoteStart])

        coordinator = nil

        await eventually {
            weakCoordinator == nil
                && retainedHost?.stopLocalMediaInvocationCount == 1
        }
        XCTAssertEqual(remote.stopRequests, [])
        retainedHost?.resolveLocalStop(.success(()))
        remote.resolveStart(.success(()))
        await eventually { remote.stopRequests == ["thread-1"] }
        XCTAssertEqual(
            effects,
            [.remoteStart, .localStop, .remoteStop]
        )
        XCTAssertEqual(retainedHost?.stopLocalMediaEffectiveCount, 1)
        XCTAssertEqual(remote.stopRequests, ["thread-1"])

        remote.resolveStop(.success(()))
        await eventually {
            retainedHost?.disposeInvocationCount == 1
                && mount.unmountedViews.count == 1
        }
        XCTAssertEqual(retainedHost?.disposeEffectiveCount, 1)
        XCTAssertEqual(retainedHost?.closeTransportInvocationCount, 2)
        XCTAssertEqual(retainedHost?.closeTransportEffectiveCount, 1)

        retainedHost = nil
        await eventually { weakHost == nil }
    }


    func testCoordinatorDeallocatesWhileOwnedStopAdmissionIsSuspendedAndCleanupOutlivesIt() async {
        let mount = FakeVoiceMediaMount()
        let remote = FakeLiveVoiceRemote()
        weak var weakCoordinator: LiveVoiceCoordinator?
        var retainedHost: FakeVoiceMediaHost?
        var coordinator: LiveVoiceCoordinator? = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = FakeVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler
                )
                retainedHost = host
                return host
            }
        )
        coordinator?.installMediaMount(mount)
        coordinator?.connectionDidReset(availability: .available)
        weakCoordinator = coordinator

        XCTAssertTrue(
            coordinator?.start(
                threadID: "thread-1",
                remote: remote
            ) == true
        )
        await eventually { retainedHost?.requestOfferCount == 1 }
        retainedHost?.resolveOffer(.success("offer-secret"))
        await eventually { remote.startRequests.count == 1 }
        remote.admitStart()
        await eventually {
            remote.session.startedWaitCount == 1
        }
        remote.session.resolveStarted(.success(()))

        coordinator?.end(reason: .applicationTermination)
        retainedHost?.resolveLocalStop(.success(()))
        await eventually {
            remote.session.stopAdmissionCount == 1
        }
        coordinator?.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )

        coordinator = nil
        await eventually { weakCoordinator == nil }

        remote.session.resolveStopAdmission(.success(()))
        await eventually {
            retainedHost?.disposeEffectiveCount == 1
                && mount.unmountedViews.count == 1
        }
        XCTAssertEqual(remote.session.stopAdmissionCount, 1)
        XCTAssertEqual(remote.stopRequests, ["thread-1"])
        XCTAssertEqual(retainedHost?.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(retainedHost?.disposeInvocationCount, 1)
        XCTAssertEqual(retainedHost?.disposeEffectiveCount, 1)
        XCTAssertEqual(retainedHost?.closeTransportEffectiveCount, 1)
    }


    func testDeinitDisposesHostWhileStartAdmissionRemainsSuspended() async {
        let mount = FakeVoiceMediaMount()
        let remote = FakeLiveVoiceRemote()
        weak var weakCoordinator: LiveVoiceCoordinator?
        weak var weakHost: FakeVoiceMediaHost?
        var retainedHost: FakeVoiceMediaHost?
        var coordinator: LiveVoiceCoordinator? = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = FakeVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler
                )
                retainedHost = host
                weakHost = host
                return host
            }
        )
        coordinator?.installMediaMount(mount)
        coordinator?.connectionDidReset(availability: .available)
        weakCoordinator = coordinator

        XCTAssertTrue(
            coordinator?.start(
                threadID: "thread-1",
                remote: remote
            ) == true
        )
        await eventually { retainedHost?.requestOfferCount == 1 }
        retainedHost?.resolveOffer(.success("offer-secret"))
        await eventually { remote.startRequests.count == 1 }

        coordinator = nil
        await eventually {
            weakCoordinator == nil
                && retainedHost?.stopLocalMediaInvocationCount == 1
        }
        retainedHost?.resolveLocalStop(.success(()))
        await eventually {
            retainedHost?.disposeEffectiveCount == 1
                && mount.unmountedViews.count == 1
        }
        XCTAssertEqual(retainedHost?.closeTransportEffectiveCount, 1)
        retainedHost = nil
        await eventually { weakHost == nil }
        XCTAssertNil(weakHost, "Suspended Start retained the disposed host")

        remote.resolveStart(.success(()))
        await eventually {
            remote.stopRequests == ["thread-1"]
        }
        XCTAssertEqual(remote.stopRequests, ["thread-1"])
        remote.resolveStop(.success(()))
        await Task.yield()
        XCTAssertEqual(remote.session.stopAdmissionCount, 1)
        XCTAssertNil(weakHost)
    }

    func testTranscriptDeltasAreRoleBoundThreadBoundAndActiveStateBound() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )

        harness.coordinator.consume(
            transcriptDelta(
                threadID: "thread-1",
                role: .user,
                text: "ignored while connecting"
            ),
            selectedThreadID: "thread-1"
        )
        XCTAssertNil(harness.coordinator.presentation.userCaption)

        _ = await enterListening(harness, alreadyStarted: true)
        harness.coordinator.consume(
            transcriptDelta(
                threadID: "other-thread",
                role: .user,
                text: "wrong event thread"
            ),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDelta(
                threadID: "thread-1",
                role: .assistant,
                text: "wrong selected thread"
            ),
            selectedThreadID: "other-thread"
        )
        XCTAssertNil(harness.coordinator.presentation.userCaption)
        XCTAssertNil(harness.coordinator.presentation.assistantCaption)

        harness.coordinator.consume(
            transcriptDelta(role: .user, text: "latest user"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "latest assistant"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(100))
        }
        harness.sleeper.fireFirst(duration: .milliseconds(100))
        await eventually {
            harness.coordinator.presentation.userCaption?.text
                == "latest user"
                && harness.coordinator.presentation.assistantCaption?.text
                == "latest assistant"
        }

        XCTAssertEqual(
            harness.coordinator.presentation.userCaption?.text,
            "latest user"
        )
        XCTAssertEqual(
            harness.coordinator.presentation.assistantCaption?.text,
            "latest assistant"
        )
    }

    func testCaptionAccumulatorBoundsCumulativeUTF8AndPropagatesTruncation() async {
        let harness = VoiceCoordinatorHarness()
        _ = await enterListening(harness)

        let first = String(repeating: "a", count: RealtimeLimits.captionBytes - 2)
        harness.coordinator.consume(
            transcriptDelta(role: .user, text: first),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDelta(role: .user, text: "🦊tail"),
            selectedThreadID: "thread-1"
        )
        for _ in 0..<20 {
            harness.coordinator.consume(
                transcriptDelta(
                    role: .user,
                    text: String(repeating: "z", count: RealtimeLimits.captionBytes)
                ),
                selectedThreadID: "thread-1"
            )
        }
        harness.coordinator.consume(
            .transcriptDelta(
                threadID: "thread-1",
                role: .assistant,
                delta: BoundedRealtimeText(
                    value: "upstream partial…",
                    wasTruncated: true
                )
            ),
            selectedThreadID: "thread-1"
        )

        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(100))
        }
        harness.sleeper.fireFirst(duration: .milliseconds(100))
        await eventually {
            harness.coordinator.presentation.userCaption != nil
                && harness.coordinator.presentation.assistantCaption != nil
        }

        let user = try? XCTUnwrap(
            harness.coordinator.presentation.userCaption
        )
        XCTAssertLessThanOrEqual(
            user?.text.utf8.count ?? .max,
            RealtimeLimits.captionBytes
        )
        XCTAssertTrue(user?.text.hasSuffix("…") == true)
        XCTAssertTrue(user?.wasTruncated == true)
        XCTAssertNotNil(user?.text.data(using: .utf8))
        XCTAssertTrue(
            harness.coordinator.presentation.assistantCaption?.wasTruncated
                == true
        )
    }

    func testDoneReplacesAccumulationAndNextDeltaStartsFreshUtterance() async {
        let harness = VoiceCoordinatorHarness()
        _ = await enterListening(harness)

        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "draft "),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "words"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDone(role: .assistant, text: "final answer"),
            selectedThreadID: "thread-1"
        )

        XCTAssertEqual(
            harness.coordinator.presentation.assistantCaption?.text,
            "final answer"
        )
        XCTAssertTrue(
            harness.coordinator.presentation.assistantCaption?.isFinal == true
        )
        let finalRevision =
            harness.coordinator.presentation.assistantCaption?.revision

        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "new utterance"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(100))
        }
        harness.sleeper.fireFirst(duration: .milliseconds(100))
        await eventually {
            harness.coordinator.presentation.assistantCaption?.text
                == "new utterance"
        }

        XCTAssertEqual(
            harness.coordinator.presentation.assistantCaption?.text,
            "new utterance"
        )
        XCTAssertFalse(
            harness.coordinator.presentation.assistantCaption?.isFinal ?? true
        )
        XCTAssertNotEqual(
            harness.coordinator.presentation.assistantCaption?.revision,
            finalRevision
        )
    }

    func testCaptionPublicationCoalescesDeltasAndFinalCancelsPendingPublication() async {
        let harness = VoiceCoordinatorHarness()
        _ = await enterListening(harness)
        var publications: [LiveVoicePresentation] = []
        let subscription = harness.coordinator.$presentation
            .dropFirst()
            .sink { publications.append($0) }

        for index in 0..<10 {
            harness.coordinator.consume(
                transcriptDelta(role: .user, text: "\(index)"),
                selectedThreadID: "thread-1"
            )
        }
        XCTAssertEqual(publications.count, 0)
        await eventually {
            harness.sleeper.activeDurations.filter {
                $0 == .milliseconds(100)
            }.count == 1
        }

        harness.sleeper.fireFirst(duration: .milliseconds(100))
        await eventually { publications.count == 1 }
        XCTAssertEqual(publications.count, 1)
        XCTAssertEqual(publications.last?.userCaption?.text, "0123456789")

        harness.coordinator.consume(
            transcriptDelta(role: .user, text: " pending"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(100))
        }
        harness.coordinator.consume(
            transcriptDone(role: .user, text: "final"),
            selectedThreadID: "thread-1"
        )
        await Task.yield()

        XCTAssertEqual(publications.count, 2)
        XCTAssertEqual(publications.last?.userCaption?.text, "final")
        XCTAssertTrue(publications.last?.userCaption?.isFinal == true)
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.milliseconds(100))
        )
        withExtendedLifetime(subscription) {}
    }

    func testAssistantSemanticsDriveSpeakingAndInjectedTailOnly() async {
        let harness = VoiceCoordinatorHarness()
        _ = await enterListening(harness)

        harness.coordinator.consume(
            transcriptDelta(role: .user, text: "hello"),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(harness.coordinator.state, .listening(muted: false))

        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "hi"),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(harness.coordinator.state, .speaking(muted: false))

        harness.coordinator.consume(
            transcriptDone(role: .assistant, text: "hi there"),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(harness.coordinator.state, .speaking(muted: false))
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        }
        harness.sleeper.fireFirst(duration: .milliseconds(300))
        await eventually {
            harness.coordinator.state == .listening(muted: false)
        }
        XCTAssertEqual(harness.coordinator.state, .listening(muted: false))
    }

    func testNewAssistantDeltaReplacesOldTailAndTailPreservesMute() async {
        let harness = VoiceCoordinatorHarness()
        let host = await enterListening(harness)
        XCTAssertTrue(harness.coordinator.setMuted(true))
        await eventually { host.muteRequests == [true] }
        host.resolveMute(.success(()))
        await eventually {
            harness.coordinator.state == .listening(muted: true)
        }

        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "one"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDone(role: .assistant, text: "one"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        }
        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "two"),
            selectedThreadID: "thread-1"
        )
        await Task.yield()
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        )
        XCTAssertEqual(harness.coordinator.state, .speaking(muted: true))

        harness.coordinator.consume(
            transcriptDone(role: .assistant, text: "two done"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        }
        harness.sleeper.fireFirst(duration: .milliseconds(300))
        await eventually {
            harness.coordinator.state == .listening(muted: true)
        }
        XCTAssertEqual(harness.coordinator.state, .listening(muted: true))
    }

    func testFailureCancelsSpeechTailAndClearsCaptions() async {
        let harness = VoiceCoordinatorHarness()
        let host = await enterListening(harness)
        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "speaking"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            transcriptDone(role: .assistant, text: "done"),
            selectedThreadID: "thread-1"
        )
        await eventually {
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        }

        harness.coordinator.consume(
            .error(
                threadID: "thread-1",
                message: BoundedRealtimeText(
                    value: "late sideband error",
                    wasTruncated: false
                )
            ),
            selectedThreadID: "thread-1"
        )

        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertNil(harness.coordinator.presentation.userCaption)
        XCTAssertNil(harness.coordinator.presentation.assistantCaption)
        await Task.yield()
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.milliseconds(300))
        )
        await eventually { host.stopLocalMediaCount == 1 }
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests.count == 1 }
        harness.remote.resolveStop(.success(()))
    }

    func testMuteDelegatesToCurrentTrackAndChangesStateOnlyAfterSuccess() async {
        let harness = VoiceCoordinatorHarness()
        let host = await enterListening(harness)

        XCTAssertTrue(harness.coordinator.toggleMute())
        XCTAssertEqual(harness.coordinator.state, .listening(muted: false))
        await eventually { host.muteRequests == [true] }
        XCTAssertFalse(harness.coordinator.setMuted(true))
        host.resolveMute(.success(()))
        await eventually {
            harness.coordinator.state == .listening(muted: true)
        }

        harness.coordinator.consume(
            transcriptDelta(role: .assistant, text: "voice"),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(harness.coordinator.state, .speaking(muted: true))
        XCTAssertTrue(harness.coordinator.setMuted(false))
        await eventually { host.muteRequests == [true, false] }
        XCTAssertEqual(harness.coordinator.state, .speaking(muted: true))
        host.resolveMute(.success(()))
        await eventually {
            harness.coordinator.state == .speaking(muted: false)
        }
        XCTAssertFalse(harness.coordinator.setMuted(false))
        XCTAssertEqual(host.muteRequests, [true, false])
    }



    func testEndBeforeStartIsDefinitelyUnsentReleasesLocalOnceWithoutStopRPC() async {
        let harness = VoiceCoordinatorHarness()
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        await eventually { host.requestOfferCount == 1 }

        harness.coordinator.end(reason: .user)
        harness.coordinator.end(reason: .selectionChange)

        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(host.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(host.stopLocalMediaEffectiveCount, 1)
        XCTAssertEqual(harness.remote.startRequests.count, 0)
        XCTAssertEqual(harness.remote.stopRequests, [])
        XCTAssertNil(harness.coordinator.presentation.userCaption)
        XCTAssertNil(harness.coordinator.presentation.assistantCaption)

        var localWaitFinished = false
        var remoteWaitFinished = false
        Task { @MainActor in
            await harness.coordinator.waitForLocalMediaStop()
            localWaitFinished = true
        }
        Task { @MainActor in
            await harness.coordinator.waitForRemoteTeardown()
            remoteWaitFinished = true
        }
        await Task.yield()
        XCTAssertFalse(localWaitFinished)
        XCTAssertTrue(remoteWaitFinished)

        host.resolveLocalStop(.success(()))
        await eventually {
            localWaitFinished
                && harness.coordinator.state == .idle
                && host.disposeEffectiveCount == 1
        }
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, [])
    }

    func testEndDuringStartAdmissionPreservesStartBeforeStop() async {
        var effects: [VoiceCleanupEffect] = []
        let harness = VoiceCoordinatorHarness(
            recordEffect: { effects.append($0) }
        )
        let host = await beginRemoteRequest(harness)
        await eventually {
            effects == [.remoteStart]
        }

        harness.coordinator.end(reason: .user)
        host.resolveLocalStop(.success(()))
        await Task.yield()
        XCTAssertEqual(effects, [.remoteStart, .localStop])

        harness.remote.admitStart()
        await eventually {
            effects == [.remoteStart, .localStop, .remoteStop]
                && harness.remote.session.startedWaitCount == 1
        }
        harness.remote.session.resolveStarted(.success(()))
        harness.remote.session.resolveStopAdmission(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )

        await eventually {
            harness.coordinator.state == .idle
        }
    }

    func testOwnedCloseCanArriveWhileStopAdmissionIsSuspended() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.admitStart()
        await eventually {
            harness.remote.session.startedWaitCount == 1
        }
        harness.remote.session.resolveStarted(.success(()))

        harness.coordinator.end(reason: .user)
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.session.stopAdmissionCount == 1
        }

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await Task.yield()
        XCTAssertEqual(harness.coordinator.state, .stopping)

        harness.remote.session.resolveStopAdmission(.success(()))

        await eventually {
            harness.coordinator.state == .idle
        }
    }

    func testEndAfterStartInvocationIsLocalFirstExactlyOnceAndWaitsForRequestedClose() async {
        var effects: [VoiceCleanupEffect] = []
        let harness = VoiceCoordinatorHarness {
            effects.append($0)
        }
        let host = await beginRemoteRequest(harness)

        harness.coordinator.end(reason: .user)
        harness.coordinator.end(reason: .user)

        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(host.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(
            Array(effects.prefix(2)),
            [.remoteStart, .localStop]
        )
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        harness.remote.resolveStart(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        XCTAssertEqual(
            effects,
            [.remoteStart, .localStop, .remoteStop]
        )
        harness.remote.resolveStop(.success(()))
        await Task.yield()
        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(host.closeTransportEffectiveCount, 0)
        XCTAssertEqual(host.disposeEffectiveCount, 0)

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .error),
            selectedThreadID: "thread-1"
        )
        await Task.yield()
        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(host.closeTransportEffectiveCount, 0)

        harness.coordinator.consume(
            .closed(threadID: "other-thread", reason: .requested),
            selectedThreadID: "other-thread"
        )
        XCTAssertEqual(harness.coordinator.state, .stopping)

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "new-selected-thread"
        )
        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.retryGate == .allowed
                && host.closeTransportEffectiveCount == 1
                && host.disposeEffectiveCount == 1
        }

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.end(reason: .user)
        await Task.yield()
        XCTAssertEqual(host.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
        XCTAssertEqual(host.disposeEffectiveCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])
    }

    func testRequestedCloseWinsStopFailureAndCompletesRemoteWaiterExactlyOnce() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await Task.yield()
        harness.coordinator.end(reason: .user)
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }

        var remoteWaitCompletions = 0
        Task { @MainActor in
            await harness.coordinator.waitForRemoteTeardown()
            remoteWaitCompletions += 1
        }
        await Task.yield()
        XCTAssertEqual(remoteWaitCompletions, 0)
        harness.remote.resolveStop(.failure(.unavailable))
        await Task.yield()
        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(remoteWaitCompletions, 0)

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually {
            remoteWaitCompletions == 1
                && harness.coordinator.state == .idle
        }
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
        XCTAssertEqual(host.disposeEffectiveCount, 1)
    }


    func testTransportCloseAndDisposeWaitForBothBarriersAndCloseCompletion() async {
        let harness = VoiceCoordinatorHarness(
            defersTransportClose: true
        )
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await Task.yield()

        harness.coordinator.end(reason: .user)
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await Task.yield()
        XCTAssertEqual(host.closeTransportEffectiveCount, 0)
        XCTAssertEqual(host.disposeEffectiveCount, 0)
        harness.remote.resolveStop(.success(()))
        await eventually {
            host.closeTransportEffectiveCount == 1
        }

        XCTAssertEqual(harness.coordinator.state, .stopping)
        XCTAssertEqual(host.disposeEffectiveCount, 0)
        var terminalDisposalFinished = false
        Task { @MainActor in
            await harness.coordinator.waitForTerminalHostDisposal()
            terminalDisposalFinished = true
        }
        await Task.yield()
        XCTAssertFalse(terminalDisposalFinished)

        host.resolveTransportClose()
        await eventually {
            harness.coordinator.state == .idle
                && host.disposeEffectiveCount == 1
                && terminalDisposalFinished
        }
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
    }

    func testEndWhileStartResponseIsStalledUsesLocalFirstDeadlinesAndDiscardsLateEvents() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        XCTAssertTrue(
            harness.sleeper.activeDurations.contains(.seconds(20))
        )

        harness.coordinator.end(reason: .selectionChange)
        XCTAssertEqual(host.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, [])
        await eventually {
            !harness.sleeper.activeDurations.contains(.seconds(20))
        }
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.seconds(2))
        )

        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "late-answer-secret"),
            selectedThreadID: "thread-1"
        )
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(20))
        }
        harness.remote.resolveStart(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        await eventually {
            !harness.sleeper.activeDurations.contains(.seconds(20))
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        XCTAssertEqual(host.applyAnswerRequests, [])
        XCTAssertEqual(harness.coordinator.state, .stopping)
        harness.remote.resolveStop(.success(()))
        await eventually {
            harness.remote.session.stopAdmissionCompletionCount == 1
        }
        harness.sleeper.fireFirst(duration: .seconds(2))
        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.retryGate == .reconnectRequired
        }
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
        XCTAssertEqual(host.disposeEffectiveCount, 1)
    }


    func testStopAdmissionSuspendedPastDeadlineReleasesMediaHost() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }

        harness.coordinator.end(reason: .user)
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        guard
            harness.sleeper.activeDurations.contains(.seconds(2))
        else {
            harness.remote.resolveStop(.success(()))
            return
        }

        harness.sleeper.fireFirst(duration: .seconds(2))
        await eventually {
            guard case let .failed(failure) =
                harness.coordinator.state
            else {
                return false
            }
            return failure.retryGate == .reconnectRequired
                && host.closeTransportEffectiveCount == 1
                && host.disposeEffectiveCount == 1
        }
        XCTAssertEqual(harness.remote.session.stopAdmissionCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])

        harness.remote.resolveStop(.success(()))
        await Task.yield()
        XCTAssertEqual(harness.remote.session.stopAdmissionCount, 1)
        XCTAssertEqual(host.disposeEffectiveCount, 1)
    }

    func testLateStartAdmissionAfterDeadlineSendsOneStopWithoutChangingTerminalPresentation() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)

        harness.coordinator.end(reason: .selectionChange)
        await eventually {
            !harness.sleeper.activeDurations.contains(.seconds(20))
        }
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(20))
        }
        harness.sleeper.fireFirst(duration: .seconds(20))
        await eventually {
            guard case let .failed(failure) =
                harness.coordinator.state
            else {
                return false
            }
            return failure.retryGate == .reconnectRequired
                && host.disposeEffectiveCount == 1
        }
        let terminalPresentation = harness.coordinator.presentation

        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])
        XCTAssertEqual(harness.remote.session.stopAdmissionCount, 1)
        XCTAssertEqual(harness.coordinator.presentation, terminalPresentation)

        harness.remote.resolveStop(.success(()))
        await Task.yield()
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])
        XCTAssertEqual(harness.coordinator.presentation, terminalPresentation)
    }

    func testOwnedTransportClosedSettlesWithoutDeadlineOrReconnect() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }

        harness.coordinator.end(reason: .user)
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        harness.remote.resolveStop(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .transportClosed),
            selectedThreadID: "thread-1"
        )

        await eventually {
            harness.coordinator.state == .idle
        }
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.seconds(20))
        )
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
    }

    func testRealtimeErrorWithoutTerminalCloseIsUpgradedAtDeadline() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }
        await Task.yield()
        harness.coordinator.end(reason: .user)
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.seconds(2))
        )
        XCTAssertEqual(harness.remote.stopRequests, [])

        harness.coordinator.consume(
            .error(
                threadID: "thread-1",
                message: BoundedRealtimeText(
                    value: "sideband error without close",
                    wasTruncated: false
                )
            ),
            selectedThreadID: "thread-1"
        )

        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        harness.remote.resolveStop(.success(()))
        await eventually {
            harness.remote.session.stopAdmissionCompletionCount == 1
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        harness.sleeper.fireFirst(duration: .seconds(2))
        await eventually {
            guard case let .failed(failure) =
                harness.coordinator.state
            else {
                return false
            }
            return failure.message == "sideband error without close"
                && failure.retryGate == .reconnectRequired
        }
    }

    func testStopAdmissionFailureTakesPrecedenceOverGenericDeadline() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }

        harness.coordinator.end(reason: .user)
        host.resolveLocalStop(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        harness.remote.resolveStop(.failure(.unavailable))
        await eventually {
            harness.remote.session.stopAdmissionCompletionCount == 1
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        harness.sleeper.fireFirst(duration: .seconds(2))

        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.message == "Live Voice is unavailable."
                && failure.retryGate == .reconnectRequired
        }
    }


    func testLocalReleaseFailureCannotDowngradeRemoteDeadline() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }
        await Task.yield()
        harness.coordinator.end(reason: .user)
        XCTAssertFalse(
            harness.sleeper.activeDurations.contains(.seconds(2))
        )
        XCTAssertEqual(harness.remote.stopRequests, [])

        host.resolveLocalStop(.failure(.captureDidNotRelease))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        harness.remote.resolveStop(.success(()))
        await eventually {
            harness.remote.session.stopAdmissionCompletionCount == 1
        }
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
                && host.disposeEffectiveCount == 1
        }
        XCTAssertEqual(harness.coordinator.state, .stopping)
        harness.sleeper.fireFirst(duration: .seconds(2))

        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.message.contains("did not release")
                && failure.retryGate == .reconnectRequired
        }
        XCTAssertFalse(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        XCTAssertEqual(harness.hosts.count, 1)
    }

    func testConnectionResetSealsOutLateRemoteDiagnostics() async {
        enum LateDiagnostic: CaseIterable {
            case stopFailure
            case close
            case error
        }

        for diagnostic in LateDiagnostic.allCases {
            let harness = VoiceCoordinatorHarness(
                defersTransportClose: true
            )
            let host = await beginRemoteRequest(harness)
            harness.remote.resolveStart(.success(()))
            await eventually {
                harness.remote.startCompletionCount == 1
            }
            await Task.yield()
            harness.coordinator.end(reason: .user)
            XCTAssertEqual(harness.remote.stopRequests, [])
            host.resolveLocalStop(.success(()))
            await eventually { harness.remote.stopRequests == ["thread-1"] }

            harness.coordinator.connectionDidReset(
                availability: .unavailable(.notConnected)
            )
            await eventually { host.closeTransportEffectiveCount == 1 }

            switch diagnostic {
            case .stopFailure:
                harness.remote.resolveStop(.failure(.unavailable))
            case .close:
                harness.coordinator.consume(
                    .closed(
                        threadID: "thread-1",
                        reason: .other("late reset close")
                    ),
                    selectedThreadID: "thread-1"
                )
            case .error:
                harness.coordinator.consume(
                    .error(
                        threadID: "thread-1",
                        message: BoundedRealtimeText(
                            value: "late reset error",
                            wasTruncated: false
                        )
                    ),
                    selectedThreadID: "thread-1"
                )
            }
            await Task.yield()
            host.resolveTransportClose()

            await eventually {
                harness.coordinator.state
                    == .unavailable(.notConnected)
            }
        }
    }

    func testConnectionResetDoesNotOverwriteLocalReleaseFailure() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)

        harness.coordinator.end(reason: .user)
        host.resolveLocalStop(.failure(.captureDidNotRelease))
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.stopRequests == ["thread-1"]
        }
        harness.coordinator.connectionDidReset(
            availability: .unavailable(.notConnected)
        )

        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.message.contains("did not release")
                && failure.retryGate == .allowed
        }
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])
        XCTAssertEqual(host.disposeEffectiveCount, 1)
    }


    func testAbnormalCloseBlocksRetryUntilSolicitedRequestedClose() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await Task.yield()

        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .other("mystery")),
            selectedThreadID: "thread-1"
        )
        var remoteTeardownCompleted = false
        Task { @MainActor in
            await harness.coordinator.waitForRemoteTeardown()
            remoteTeardownCompleted = true
        }
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        harness.remote.resolveStop(.success(()))
        await Task.yield()

        XCTAssertFalse(remoteTeardownCompleted)
        XCTAssertFalse(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.retryGate == .allowed
        }
        XCTAssertTrue(remoteTeardownCompleted)
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
    }

    func testPreIntentRequestedAndTransportClosedKeepRetryFencedUntilOwnedPostIntentClose() async {
        let cases: [(String, RealtimeCloseReason)] = [
            ("requested", .requested),
            ("transport closed", .transportClosed),
        ]

        for (name, reason) in cases {
            let harness = VoiceCoordinatorHarness()
            let host = await beginRemoteRequest(harness)
            harness.remote.resolveStart(.success(()))
            await eventually {
                harness.remote.startCompletionCount == 1
            }

            harness.coordinator.consume(
                .closed(threadID: "thread-1", reason: reason),
                selectedThreadID: "thread-1"
            )
            host.resolveLocalStop(.success(()))
            await eventually {
                harness.remote.stopRequests == ["thread-1"]
            }
            harness.remote.resolveStop(.success(()))
            await Task.yield()

            XCTAssertFalse(
                harness.coordinator.start(
                    threadID: "thread-1",
                    remote: harness.remote
                ),
                name
            )
            harness.coordinator.consume(
                .closed(threadID: "thread-1", reason: .requested),
                selectedThreadID: "thread-1"
            )
            await eventually {
                guard case let .failed(failure) =
                    harness.coordinator.state
                else {
                    return false
                }
                return failure.retryGate == .allowed
            }
            XCTAssertTrue(
                harness.coordinator.start(
                    threadID: "thread-1",
                    remote: harness.remote
                ),
                name
            )
        }
    }


    func testConnectionResetSettlesRemoteUnknownWithoutRestarting() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await eventually {
            harness.remote.startCompletionCount == 1
        }
        await Task.yield()
        harness.coordinator.end(reason: .disconnect)
        XCTAssertEqual(harness.remote.stopRequests, [])
        host.resolveLocalStop(.success(()))
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        harness.remote.resolveStop(.success(()))
        await eventually {
            harness.sleeper.activeDurations.contains(.seconds(2))
        }
        harness.sleeper.fireFirst(duration: .seconds(2))
        await eventually {
            guard case let .failed(failure) = harness.coordinator.state else {
                return false
            }
            return failure.retryGate == .reconnectRequired
        }

        harness.coordinator.connectionDidReset(availability: .available)

        await eventually { harness.coordinator.state == .idle }
        XCTAssertEqual(host.closeTransportEffectiveCount, 1)
        XCTAssertEqual(host.disposeEffectiveCount, 1)
        XCTAssertEqual(harness.hosts.count, 1)
        XCTAssertEqual(harness.remote.startRequests.count, 1)
        XCTAssertTrue(
            harness.coordinator.start(
                threadID: "thread-1",
                remote: harness.remote
            )
        )
        XCTAssertEqual(harness.hosts.count, 2)
        harness.coordinator.end(reason: .user)
        harness.hosts[1].resolveLocalStop(.success(()))
        await eventually { harness.coordinator.state == .idle }
    }



    func testSimultaneousWaitersShareOneLocalAndRemoteBarrier() async {
        let harness = VoiceCoordinatorHarness()
        let host = await beginRemoteRequest(harness)
        harness.remote.resolveStart(.success(()))
        await Task.yield()
        harness.coordinator.end(reason: .user)

        var localCompletions = 0
        var remoteCompletions = 0
        for _ in 0..<3 {
            Task { @MainActor in
                await harness.coordinator.waitForLocalMediaStop()
                localCompletions += 1
            }
            Task { @MainActor in
                await harness.coordinator.waitForRemoteTeardown()
                remoteCompletions += 1
            }
        }
        await Task.yield()
        XCTAssertEqual(localCompletions, 0)
        XCTAssertEqual(remoteCompletions, 0)

        host.resolveLocalStop(.success(()))
        await eventually { localCompletions == 3 }
        await eventually { harness.remote.stopRequests == ["thread-1"] }
        XCTAssertEqual(remoteCompletions, 0)
        harness.remote.resolveStop(.success(()))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await eventually {
            remoteCompletions == 3
                && harness.coordinator.state == .idle
        }
        XCTAssertEqual(host.stopLocalMediaInvocationCount, 1)
        XCTAssertEqual(harness.remote.stopRequests, ["thread-1"])
    }


    func testPendingCaptionCoalescerCannotPublishAcrossTeardown() async {
        enum Action: CaseIterable {
            case end
            case selectionChange
            case connectionReset
        }

        for action in Action.allCases {
            let harness = VoiceCoordinatorHarness()
            let host = await enterListening(harness)
            harness.coordinator.consume(
                transcriptDelta(role: .user, text: "pending user"),
                selectedThreadID: "thread-1"
            )
            harness.coordinator.consume(
                transcriptDelta(
                    role: .assistant,
                    text: "pending assistant"
                ),
                selectedThreadID: "thread-1"
            )
            await eventually {
                harness.sleeper.activeDurations.contains(
                    .milliseconds(100)
                )
            }

            switch action {
            case .end:
                harness.coordinator.end(reason: .user)
            case .selectionChange:
                harness.coordinator.end(reason: .selectionChange)
            case .connectionReset:
                harness.coordinator.connectionDidReset(
                    availability: .available
                )
            }

            XCTAssertNil(harness.coordinator.presentation.userCaption)
            XCTAssertNil(
                harness.coordinator.presentation.assistantCaption
            )
            XCTAssertFalse(
                harness.coordinator.presentation.assistantIsSpeaking
            )
            harness.sleeper.fireFirst(duration: .milliseconds(100))
            await Task.yield()
            XCTAssertNil(harness.coordinator.presentation.userCaption)
            XCTAssertNil(
                harness.coordinator.presentation.assistantCaption
            )
            XCTAssertFalse(
                harness.coordinator.presentation.assistantIsSpeaking
            )

            host.resolveLocalStop(.success(()))
            if action == .connectionReset {
                await eventually {
                    harness.coordinator.state == .idle
                }
            } else {
                await eventually {
                    harness.remote.stopRequests == ["thread-1"]
                }
                harness.remote.resolveStop(.success(()))
                harness.coordinator.consume(
                    .closed(
                        threadID: "thread-1",
                        reason: .requested
                    ),
                    selectedThreadID: "thread-1"
                )
                await eventually {
                    harness.coordinator.state == .idle
                }
            }
        }
    }


    private func beginRemoteRequest(
        _ harness: VoiceCoordinatorHarness
    ) async -> FakeVoiceMediaHost {
        XCTAssertTrue(harness.coordinator.start(threadID: "thread-1", remote: harness.remote))
        let host = harness.hosts[0]
        harness.coordinator.consumeMediaEvent(.captureStarted(generation: host.generation))
        await eventually { host.requestOfferCount == 1 }
        host.resolveOffer(.success("offer-secret"))
        await eventually { harness.remote.startRequests.count == 1 }
        XCTAssertEqual(harness.coordinator.state, .connecting)
        return host
    }

    private func enterListening(
        _ harness: VoiceCoordinatorHarness,
        alreadyStarted: Bool = false
    ) async -> FakeVoiceMediaHost {
        let host: FakeVoiceMediaHost
        if alreadyStarted {
            host = harness.hosts[0]
            await eventually { host.requestOfferCount == 1 }
            host.resolveOffer(.success("offer-secret"))
            await eventually { harness.remote.startRequests.count == 1 }
        } else {
            host = await beginRemoteRequest(harness)
        }
        harness.remote.resolveStart(.success(()))
        harness.coordinator.consume(
            .started(threadID: "thread-1", sessionID: nil, version: .v3),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer-secret"),
            selectedThreadID: "thread-1"
        )
        await eventually { host.applyAnswerRequests.count == 1 }
        host.resolveAnswer(.success(()))
        harness.coordinator.consumeMediaEvent(
            .peerState(generation: host.generation, state: .connected)
        )
        await eventually {
            harness.coordinator.state == .listening(muted: false)
        }
        return host
    }

    private func perform(
        _ action: StartupAction,
        harness: VoiceCoordinatorHarness,
        host: FakeVoiceMediaHost
    ) async {
        switch action {
        case .requestAccepted:
            harness.remote.resolveStart(.success(()))
            await Task.yield()
        case .started:
            harness.coordinator.consume(
                .started(threadID: "thread-1", sessionID: nil, version: .v3),
                selectedThreadID: "thread-1"
            )
        case .answerApplied:
            harness.coordinator.consume(
                .sdp(threadID: "thread-1", value: "answer-secret"),
                selectedThreadID: "thread-1"
            )
            await eventually { host.applyAnswerRequests.count == 1 }
            host.resolveAnswer(.success(()))
            await Task.yield()
        case .peerConnected:
            harness.coordinator.consumeMediaEvent(
                .peerState(generation: host.generation, state: .connected)
            )
        }
        await Task.yield()
    }
}

private enum StartupAction {
    case requestAccepted
    case started
    case answerApplied
    case peerConnected
}


private enum VoiceCleanupEffect: Equatable {
    case remoteStart
    case localStop
    case remoteStop
}

@MainActor
private final class VoiceCoordinatorHarness {
    let mount = FakeVoiceMediaMount()
    let remote: FakeLiveVoiceRemote
    let sleeper = ManualLiveVoiceSleeper()
    private let installMount: Bool
    private let initialAvailability: LiveVoiceAvailability?
    private let recordEffect: ((VoiceCleanupEffect) -> Void)?
    private let defersTransportClose: Bool
    private(set) var hosts: [FakeVoiceMediaHost] = []

    init(
        installMount: Bool = true,
        initialAvailability: LiveVoiceAvailability? = .available,
        defersTransportClose: Bool = false,
        recordEffect: ((VoiceCleanupEffect) -> Void)? = nil
    ) {
        self.installMount = installMount
        self.initialAvailability = initialAvailability
        self.defersTransportClose = defersTransportClose
        self.recordEffect = recordEffect
        remote = FakeLiveVoiceRemote(recordEffect: recordEffect)
    }

    lazy var coordinator: LiveVoiceCoordinator = {
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { [unowned self] generation, mount, eventHandler in
                let host = FakeVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler,
                    defersTransportClose: self.defersTransportClose,
                    recordEffect: self.recordEffect
                )
                self.hosts.append(host)
                return host
            },
            sleeper: sleeper
        )
        if installMount {
            coordinator.installMediaMount(mount)
        }
        if let initialAvailability {
            coordinator.connectionDidReset(availability: initialAvailability)
        }
        return coordinator
    }()
}

@MainActor
private final class FakeVoiceMediaMount: VoiceMediaViewMounting {
    private(set) var mountedViews: [NSView] = []
    private(set) var unmountedViews: [NSView] = []

    func mountVoiceMediaView(_ view: NSView) {
        mountedViews.append(view)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        unmountedViews.append(view)
    }
}

@MainActor
private final class FakeVoiceMediaHost: VoiceMediaHosting {
    let generation: UInt64
    private let eventHandler: VoiceWebViewHost.EventHandler
    private weak var mount: (any VoiceMediaViewMounting)?
    private let mediaView = NSView()
    private let cancelsPendingOfferOnTaskCancellation: Bool
    private let defersTransportClose: Bool
    private let recordEffect: ((VoiceCleanupEffect) -> Void)?

    private(set) var requestOfferCount = 0
    private(set) var applyAnswerRequests: [String] = []
    private(set) var answerCompletionCancellationStates: [Bool] = []
    private(set) var muteRequests: [Bool] = []
    private(set) var stopLocalMediaInvocationCount = 0
    private(set) var stopLocalMediaEffectiveCount = 0
    private(set) var closeTransportInvocationCount = 0
    private(set) var closeTransportEffectiveCount = 0
    private(set) var disposeInvocationCount = 0
    private(set) var disposeEffectiveCount = 0

    var stopLocalMediaCount: Int {
        stopLocalMediaInvocationCount
    }

    var closeTransportCount: Int {
        closeTransportInvocationCount
    }

    var disposeCount: Int {
        disposeInvocationCount
    }

    private var offerContinuation:
        CheckedContinuation<String, any Error>?
    private var answerContinuation:
        CheckedContinuation<Void, any Error>?
    private var muteContinuations:
        [CheckedContinuation<Void, any Error>] = []
    private var localStopContinuation:
        CheckedContinuation<Result<Void, VoiceMediaHostError>, Never>?
    private var pendingLocalStopResult:
        Result<Void, VoiceMediaHostError>?
    private var localStopTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?
    private var closeTransportTask: Task<Void, Never>?
    private var closeTransportContinuation:
        CheckedContinuation<Void, Never>?
    private var pendingTransportCloseResolution = false

    init(
        generation: UInt64,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping VoiceWebViewHost.EventHandler,
        cancelsPendingOfferOnTaskCancellation: Bool = false,
        defersTransportClose: Bool = false,
        recordEffect: ((VoiceCleanupEffect) -> Void)? = nil
    ) {
        self.generation = generation
        self.mount = mount
        self.eventHandler = eventHandler
        self.cancelsPendingOfferOnTaskCancellation =
            cancelsPendingOfferOnTaskCancellation
        self.defersTransportClose = defersTransportClose
        self.recordEffect = recordEffect
        mount.mountVoiceMediaView(mediaView)
    }

    func requestOffer() async throws -> String {
        requestOfferCount += 1
        try Task.checkCancellation()
        if cancelsPendingOfferOnTaskCancellation {
            return try await withTaskCancellationHandler {
                try await waitForOfferResolution()
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelPendingOffer()
                }
            }
        }
        return try await waitForOfferResolution()
    }

    func applyAnswer(_ sdp: String) async throws {
        applyAnswerRequests.append(sdp)
        try await withCheckedThrowingContinuation { continuation in
            answerContinuation = continuation
        }
        answerCompletionCancellationStates.append(Task.isCancelled)
    }

    func setMuted(_ muted: Bool) async throws {
        muteRequests.append(muted)
        try await withCheckedThrowingContinuation { continuation in
            muteContinuations.append(continuation)
        }
    }

    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        stopLocalMediaInvocationCount += 1
        recordEffect?(.localStop)
        if let localStopTask { return localStopTask }
        stopLocalMediaEffectiveCount += 1
        let task = Task { @MainActor in
            await withCheckedContinuation { continuation in
                if let pendingLocalStopResult {
                    self.pendingLocalStopResult = nil
                    continuation.resume(returning: pendingLocalStopResult)
                } else {
                    localStopContinuation = continuation
                }
            }
        }
        localStopTask = task
        return task
    }

    func closeTransport() -> Task<Void, Never> {
        closeTransportInvocationCount += 1
        if let closeTransportTask { return closeTransportTask }
        closeTransportEffectiveCount += 1
        let task = Task { @MainActor in
            guard defersTransportClose else { return }
            await withCheckedContinuation { continuation in
                if pendingTransportCloseResolution {
                    pendingTransportCloseResolution = false
                    continuation.resume()
                } else {
                    closeTransportContinuation = continuation
                }
            }
        }
        closeTransportTask = task
        return task
    }

    func dispose() {
        disposeInvocationCount += 1
        guard disposeEffectiveCount == 0 else { return }
        disposeEffectiveCount += 1
        _ = closeTransport()
        mount?.unmountVoiceMediaView(mediaView)
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }

    func resolveOffer(_ result: Result<String, VoiceMediaHostError>) {
        guard let continuation = offerContinuation else { return }
        offerContinuation = nil
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    func resolveAnswer(_ result: Result<Void, VoiceMediaHostError>) {
        guard let continuation = answerContinuation else { return }
        answerContinuation = nil
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    func resolveMute(_ result: Result<Void, VoiceMediaHostError>) {
        guard !muteContinuations.isEmpty else { return }
        let continuation = muteContinuations.removeFirst()
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    func resolveLocalStop(_ result: Result<Void, VoiceMediaHostError>) {
        guard let continuation = localStopContinuation else {
            pendingLocalStopResult = result
            return
        }
        localStopContinuation = nil
        continuation.resume(returning: result)
    }

    func resolveTransportClose() {
        if let continuation = closeTransportContinuation {
            closeTransportContinuation = nil
            continuation.resume()
        } else {
            pendingTransportCloseResolution = true
        }
    }

    private func waitForOfferResolution() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            offerContinuation = continuation
        }
    }

    private func cancelPendingOffer() {
        guard let continuation = offerContinuation else { return }
        offerContinuation = nil
        continuation.resume(throwing: CancellationError())
    }
}

@MainActor
private final class FakeLiveVoiceRemoteSession:
    LiveVoiceRemoteSession
{
    private let recordEffect: ((VoiceCleanupEffect) -> Void)?
    private var threadID: String?
    private var startedContinuation:
        CheckedContinuation<Void, any Error>?
    private var stopContinuation:
        CheckedContinuation<Void, any Error>?
    private var pendingStartedResult:
        Result<Void, RealtimeRequestError>?
    private var pendingStopResult:
        Result<Void, RealtimeRequestError>?
    private(set) var startedWaitCount = 0
    private(set) var startedCompletionCount = 0
    private(set) var stopAdmissionCount = 0
    private(set) var stopAdmissionCompletionCount = 0
    private(set) var stopRequests: [String] = []

    init(
        recordEffect: ((VoiceCleanupEffect) -> Void)?
    ) {
        self.recordEffect = recordEffect
    }

    func waitUntilStarted() async throws {
        startedWaitCount += 1
        defer { startedCompletionCount += 1 }
        if let pendingStartedResult {
            self.pendingStartedResult = nil
            return try pendingStartedResult.get()
        }
        try await withCheckedThrowingContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func admitStop() async throws {
        stopAdmissionCount += 1
        defer { stopAdmissionCompletionCount += 1 }
        if let threadID {
            stopRequests.append(threadID)
        }
        recordEffect?(.remoteStop)
        if let pendingStopResult {
            self.pendingStopResult = nil
            return try pendingStopResult.get()
        }
        try await withCheckedThrowingContinuation { continuation in
            stopContinuation = continuation
        }
    }

    func bind(threadID: String) {
        self.threadID = threadID
    }

    func resolveStarted(
        _ result: Result<Void, RealtimeRequestError>
    ) {
        guard let continuation = startedContinuation else {
            pendingStartedResult = result
            return
        }
        startedContinuation = nil
        continuation.resume(
            with: result.mapError { $0 as any Error }
        )
    }

    func resolveStopAdmission(
        _ result: Result<Void, RealtimeRequestError>
    ) {
        guard let continuation = stopContinuation else {
            pendingStopResult = result
            return
        }
        stopContinuation = nil
        continuation.resume(
            with: result.mapError { $0 as any Error }
        )
    }
}

@MainActor
private final class FakeLiveVoiceRemote: LiveVoiceRemoteServing {
    private let recordEffect: ((VoiceCleanupEffect) -> Void)?
    let session: FakeLiveVoiceRemoteSession
    private(set) var startRequests:
        [(threadID: String, offerSDP: String, voice: LiveVoicePersona)] = []
    private var admissionContinuation:
        CheckedContinuation<any LiveVoiceRemoteSession, any Error>?

    var startCompletionCount: Int {
        session.startedCompletionCount
    }

    var stopRequests: [String] {
        session.stopRequests
    }

    init(recordEffect: ((VoiceCleanupEffect) -> Void)? = nil) {
        self.recordEffect = recordEffect
        session = FakeLiveVoiceRemoteSession(
            recordEffect: recordEffect
        )
    }

    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        recordEffect?(.remoteStart)
        startRequests.append((threadID, offerSDP, voice))
        session.bind(threadID: threadID)
        return try await withCheckedThrowingContinuation {
            admissionContinuation = $0
        }
    }

    func admitStart() {
        let continuation = admissionContinuation
        admissionContinuation = nil
        continuation?.resume(returning: session)
    }

    func resolveStart(_ result: Result<Void, RealtimeRequestError>) {
        admitStart()
        session.resolveStarted(result)
    }

    func resolveStop(_ result: Result<Void, RealtimeRequestError>) {
        session.resolveStopAdmission(result)
    }
}

@MainActor
private final class ManualLiveVoiceSleeper: LiveVoiceSleeping {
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
        nextID += 1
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

    func failFirst(duration: Duration, error: any Error) {
        guard let index = requests.firstIndex(where: { $0.duration == duration }) else {
            return XCTFail("No sleeper request for \(duration)")
        }
        let request = requests.remove(at: index)
        request.continuation.resume(throwing: error)
    }

    private func cancel(id: UInt64) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else {
            return
        }
        let request = requests.remove(at: index)
        request.continuation.resume(throwing: CancellationError())
    }
}

private func transcriptDelta(
    threadID: String = "thread-1",
    role: RealtimeTranscriptRole,
    text: String,
    wasTruncated: Bool = false
) -> CodexRealtimeEvent {
    .transcriptDelta(
        threadID: threadID,
        role: role,
        delta: BoundedRealtimeText(
            value: text,
            wasTruncated: wasTruncated
        )
    )
}

private func transcriptDone(
    threadID: String = "thread-1",
    role: RealtimeTranscriptRole,
    text: String,
    wasTruncated: Bool = false
) -> CodexRealtimeEvent {
    .transcriptDone(
        threadID: threadID,
        role: role,
        text: BoundedRealtimeText(
            value: text,
            wasTruncated: wasTruncated
        )
    )
}

@MainActor
private func eventually(
    attempts: Int = 100,
    _ condition: () -> Bool
) async {
    for _ in 0..<attempts {
        if condition() { return }
        await Task.yield()
    }
    XCTFail("Condition did not become true")
}
