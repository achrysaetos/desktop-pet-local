import AppKit
import CoreFoundation
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class VoiceWebViewHostTests: XCTestCase {
    func testConfigurationIsDedicatedEphemeralAndDeniesAmbientMediaFeatures() {
        let controller = WKUserContentController()
        let configuration = VoiceWebViewHost.makeConfiguration(
            userContentController: controller
        )

        XCTAssertTrue(configuration.userContentController === controller)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, [])
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertFalse(configuration.preferences.isTextInteractionEnabled)
        XCTAssertFalse(configuration.preferences.isElementFullscreenEnabled)

        XCTAssertTrue(controller.userScripts.isEmpty)
    }

    func testInvalidResourceReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(
            at: fixture.voiceDirectory.appendingPathComponent("voice.html")
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testMissingRuntimeReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(
            at: fixture.voiceDirectory.appendingPathComponent(
                "voice-runtime.mjs"
            )
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )
        defer { host?.dispose() }

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testExtraVisibleVoiceResourceReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        try "unexpected".write(
            to: fixture.voiceDirectory.appendingPathComponent("extra.txt"),
            atomically: true,
            encoding: .utf8
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )
        defer { host?.dispose() }

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testHiddenExtraVoiceResourceReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        try "unexpected".write(
            to: fixture.voiceDirectory.appendingPathComponent(
                ".payload.js"
            ),
            atomically: true,
            encoding: .utf8
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )
        defer { host?.dispose() }

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testSymlinkedVoiceDirectoryReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let externalDirectory = fixture.root.appendingPathComponent(
            "ExternalVoice",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.voiceDirectory,
            to: externalDirectory
        )
        try FileManager.default.createSymbolicLink(
            at: fixture.voiceDirectory,
            withDestinationURL: externalDirectory
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )
        defer { host?.dispose() }

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testSymlinkedCanonicalVoiceResourcesReturnNilBeforeMounting() throws {
        for name in ["voice.html", "voice-runtime.mjs"] {
            let fixture = try VoiceBundleFixture()
            defer { fixture.remove() }
            let target = fixture.root.appendingPathComponent("target-\(name)")
            try "safe fixture".write(
                to: target,
                atomically: true,
                encoding: .utf8
            )
            let canonical = fixture.voiceDirectory
                .appendingPathComponent(name)
            try FileManager.default.removeItem(at: canonical)
            try FileManager.default.createSymbolicLink(
                at: canonical,
                withDestinationURL: target
            )
            let mount = VoiceMountSpy()

            let host = VoiceWebViewHost(
                generation: 1,
                bundle: fixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in VoiceOperationsFake() },
                sleep: { _ in }
            )
            host?.dispose()

            XCTAssertNil(host, name)
            XCTAssertTrue(mount.mountedViews.isEmpty, name)
        }
    }

    func testMountedMediaSurfaceIsOnePointTransparentInertAndInaccessible() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        let host = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 7,
                bundle: fixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        defer { host.dispose() }

        let view = try XCTUnwrap(mount.mountedViews.first)
        let webView = try XCTUnwrap(view as? WKWebView)
        XCTAssertEqual(mount.mountedViews.count, 1)
        XCTAssertEqual(webView.frame.size, NSSize(width: 1, height: 1))
        XCTAssertNil(webView.hitTest(NSPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(webView.isAccessibilityElement())
        XCTAssertEqual(webView.accessibilityChildren()?.count, 0)
        XCTAssertEqual(webView.underPageBackgroundColor?.alphaComponent, 0)
    }

    func testCapturePolicyGrantsOnlyExactCurrentOneShotMicrophoneContext() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let documentURL = fixture.voiceDirectory.appendingPathComponent("voice.html")
        let valid = VoiceCapturePermissionContext(
            armedGeneration: 91,
            currentGeneration: 91,
            isCurrentWebView: true,
            isMainFrame: true,
            frameURL: documentURL,
            documentURL: documentURL,
            originProtocol: "file",
            captureType: .microphone
        )

        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: valid), .grant)

        let displayCapture = try XCTUnwrap(
            WKMediaCaptureType(rawValue: 3)
        )
        let deniedContexts = [
            replacing(valid, captureType: .camera),
            replacing(valid, captureType: .cameraAndMicrophone),
            replacing(valid, captureType: displayCapture),
            replacing(valid, isMainFrame: false),
            replacing(valid, armedGeneration: 90),
            replacing(
                valid,
                frameURL: documentURL.deletingLastPathComponent()
                    .appendingPathComponent("foreign.html")
            ),
            replacing(valid, originProtocol: "https"),
            replacing(valid, armedGeneration: .some(nil)),
            replacing(valid, isCurrentWebView: false)
        ]
        for context in deniedContexts {
            XCTAssertEqual(
                VoiceCapturePermissionPolicy.decision(for: context),
                .deny
            )
        }
    }

    func testHostMediaCaptureDelegateEnforcesOneShotAndWebViewProvenance() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        defer { bundleFixture.remove() }
        let fixture = try makeHost(bundleFixture: bundleFixture)
        defer { fixture.host.dispose() }
        let probe = try await captureWebKitProbe(at: fixture.host.documentURL)
        fixture.operations.results = [.success(true), .pending]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        let offer = Task { try? await fixture.host.requestOffer() }
        await waitUntil { fixture.operations.calls.count == 2 }

        var firstDecision: WKPermissionDecision?
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            firstDecision = $0
        }
        var repeatedDecision: WKPermissionDecision?
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            repeatedDecision = $0
        }

        XCTAssertEqual(firstDecision, .grant)
        XCTAssertEqual(repeatedDecision, .deny)
        fixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await offer.value

        let foreignFixture = try makeHost(bundleFixture: bundleFixture)
        defer { foreignFixture.host.dispose() }
        foreignFixture.operations.results = [.success(true), .pending]
        foreignFixture.host.webView(
            try XCTUnwrap(foreignFixture.host.webView),
            didFinish: foreignFixture.host.currentNavigation
        )
        let foreignOffer = Task { try? await foreignFixture.host.requestOffer() }
        await waitUntil { foreignFixture.operations.calls.count == 2 }
        var foreignDecision: WKPermissionDecision?
        foreignFixture.host.webView(
            probe.webView,
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            foreignDecision = $0
        }
        var validAfterForeignDecision: WKPermissionDecision?
        foreignFixture.host.webView(
            try XCTUnwrap(foreignFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            validAfterForeignDecision = $0
        }

        XCTAssertEqual(foreignDecision, .deny)
        XCTAssertEqual(validAfterForeignDecision, .deny)
        foreignFixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await foreignOffer.value

        let cameraFixture = try makeHost(bundleFixture: bundleFixture)
        defer { cameraFixture.host.dispose() }
        cameraFixture.operations.results = [.success(true), .pending]
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            didFinish: cameraFixture.host.currentNavigation
        )
        let cameraOffer = Task { try? await cameraFixture.host.requestOffer() }
        await waitUntil { cameraFixture.operations.calls.count == 2 }
        var cameraDecision: WKPermissionDecision?
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .camera
        ) {
            cameraDecision = $0
        }
        var validAfterCameraDecision: WKPermissionDecision?
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            validAfterCameraDecision = $0
        }

        XCTAssertEqual(cameraDecision, .deny)
        XCTAssertEqual(validAfterCameraDecision, .deny)
        cameraFixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await cameraOffer.value
    }

    func testBridgeDecoderAcceptsOnlyCanonicalGenerationAndDeclaredEvents() {
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .event(.captureStarted(generation: 42))
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                [
                    "generation": "42",
                    "type": "peerState",
                    "state": "connected"
                ],
                currentGeneration: 42
            ),
            .event(.peerState(generation: 42, state: .connected))
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "captureStopped"],
                currentGeneration: 42
            ),
            .event(.captureStopped(generation: 42))
        )

        for generation: Any in [
            42,
            "-1",
            "+1",
            "01",
            " 1",
            "18446744073709551616"
        ] {
            XCTAssertEqual(
                VoiceBridgeMessageDecoder.decode(
                    ["generation": generation, "type": "captureStarted"],
                    currentGeneration: 42
                ),
                .invalid
            )
        }
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "41", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .stale
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "future"],
                currentGeneration: 42
            ),
            .invalid
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                [
                    "generation": "42",
                    "type": "peerState",
                    "state": "future"
                ],
                currentGeneration: 42
            ),
            .invalid
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode("not a dictionary", currentGeneration: 42),
            .invalid
        )
    }

    func testBridgeDecoderBoundsAndSanitizesFailureWithoutEchoingPayload() {
        let unsafe = String(repeating: "é", count: 3_000) + "\u{0000}secret"
        let result = VoiceBridgeMessageDecoder.decode(
            [
                "generation": "9",
                "type": "failure",
                "operation": "media",
                "message": unsafe
            ],
            currentGeneration: 9
        )
        guard case let .event(.failure(_, message)) = result else {
            return XCTFail("Expected a bounded failure event")
        }
        XCTAssertLessThanOrEqual(message.utf8.count, 8 * 1024)
        XCTAssertFalse(message.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f })

        let oversized = [
            "generation": "9",
            "type": "failure",
            "operation": "media",
            "message": String(repeating: "x", count: 16 * 1024)
        ]
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(oversized, currentGeneration: 9),
            .oversized
        )

        let escapeHeavyEnvelope: [String: Any] = [
            "generation": "9",
            "type": "failure",
            "operation": "media",
            "message": String(repeating: "\n", count: 8 * 1024)
        ]
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                escapeHeavyEnvelope,
                currentGeneration: 9
            ),
            .oversized
        )
    }

    func testCommandsUseFixedBodiesAndArgumentDataOnly() {
        let invocation = VoiceJavaScriptCommand.applyAnswer(
            generation: 7,
            sdp: "answer"
        ).invocation

        XCTAssertEqual(invocation.arguments["generation"] as? String, "7")
        XCTAssertEqual(invocation.arguments["sdp"] as? String, "answer")
        XCTAssertFalse(invocation.body.contains("answer"))
    }

    func testHostReceiveDirectlyRejectsWrongMessageProvenance() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let webView = try XCTUnwrap(fixture.host.webView)
        await waitUntilLoaded(webView, at: fixture.host.documentURL)
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(
            forName: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )

        let exactMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )
        fixture.host.receive(exactMessage, generation: 5)
        XCTAssertEqual(
            fixture.receivedEvents,
            [.captureStarted(generation: 5)]
        )

        fixture.host.receive(exactMessage, generation: 6)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let malformedMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .page,
            body: "\"malformed\""
        )
        fixture.host.receive(malformedMessage, generation: 5)
        fixture.host.receive(malformedMessage, generation: 6)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let wrongNameMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: "unexpectedVoiceHandler",
            contentWorld: .page
        )
        fixture.host.receive(wrongNameMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let wrongWorldMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .defaultClient
        )
        fixture.host.receive(wrongWorldMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let foreignProbe = try await captureWebKitProbe(
            at: fixture.host.documentURL
        )
        fixture.host.receive(foreignProbe.message, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let foreignPage = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-foreign-\(UUID().uuidString)")
            .appendingPathExtension("html")
        try "<html></html>".write(
            to: foreignPage,
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: foreignPage) }
        let foreignLoad = VoiceAnyLoadDelegate()
        webView.navigationDelegate = foreignLoad
        webView.loadFileURL(
            foreignPage,
            allowingReadAccessTo: foreignPage.deletingLastPathComponent()
        )
        await fulfillment(of: [foreignLoad.finished], timeout: 5)
        let wrongURLMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .page,
            body: "\"malformed\""
        )
        fixture.host.receive(wrongURLMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)
    }

    func testNavigationDelegatesDirectlyEnforceInitialDocumentPolicies() async throws {
        let exactFixture = try VoiceBundleFixture(copyProductionResources: true)
        defer { exactFixture.remove() }
        let exactURL = exactFixture.voiceDirectory
            .appendingPathComponent("voice.html")
        let exactProbe = try await captureWebKitProbe(at: exactURL)
        let foreignURL = exactFixture.root.appendingPathComponent("foreign.html")
        try "<html></html>".write(
            to: foreignURL,
            atomically: true,
            encoding: .utf8
        )
        let foreignProbe = try await captureWebKitProbe(at: foreignURL)

        let exactHost = try makeHost(bundleFixture: exactFixture)
        defer { exactHost.host.dispose() }
        var firstActionPolicy: WKNavigationActionPolicy?
        exactHost.host.webView(
            try XCTUnwrap(exactHost.host.webView),
            decidePolicyFor: exactProbe.action
        ) {
            firstActionPolicy = $0
        }
        var repeatedActionPolicy: WKNavigationActionPolicy?
        exactHost.host.webView(
            try XCTUnwrap(exactHost.host.webView),
            decidePolicyFor: exactProbe.action
        ) {
            repeatedActionPolicy = $0
        }
        XCTAssertEqual(firstActionPolicy, .allow)
        XCTAssertEqual(repeatedActionPolicy, .cancel)

        let wrongActionHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongActionHost.host.dispose() }
        var wrongActionPolicy: WKNavigationActionPolicy?
        wrongActionHost.host.webView(
            try XCTUnwrap(wrongActionHost.host.webView),
            decidePolicyFor: foreignProbe.action
        ) {
            wrongActionPolicy = $0
        }
        XCTAssertEqual(wrongActionPolicy, .cancel)

        let wrongWebViewHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongWebViewHost.host.dispose() }
        var wrongWebViewActionPolicy: WKNavigationActionPolicy?
        wrongWebViewHost.host.webView(
            foreignProbe.webView,
            decidePolicyFor: exactProbe.action
        ) {
            wrongWebViewActionPolicy = $0
        }
        XCTAssertEqual(wrongWebViewActionPolicy, .cancel)

        let exactResponseHost = try makeHost(bundleFixture: exactFixture)
        defer { exactResponseHost.host.dispose() }
        var exactResponsePolicy: WKNavigationResponsePolicy?
        exactResponseHost.host.webView(
            try XCTUnwrap(exactResponseHost.host.webView),
            decidePolicyFor: exactProbe.response
        ) {
            exactResponsePolicy = $0
        }
        XCTAssertEqual(exactResponsePolicy, .allow)

        let wrongResponseHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongResponseHost.host.dispose() }
        var wrongResponsePolicy: WKNavigationResponsePolicy?
        wrongResponseHost.host.webView(
            try XCTUnwrap(wrongResponseHost.host.webView),
            decidePolicyFor: foreignProbe.response
        ) {
            wrongResponsePolicy = $0
        }
        XCTAssertEqual(wrongResponsePolicy, .cancel)

        let wrongResponseWebViewHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongResponseWebViewHost.host.dispose() }
        var wrongResponseWebViewPolicy: WKNavigationResponsePolicy?
        wrongResponseWebViewHost.host.webView(
            foreignProbe.webView,
            decidePolicyFor: exactProbe.response
        ) {
            wrongResponseWebViewPolicy = $0
        }
        XCTAssertEqual(wrongResponseWebViewPolicy, .cancel)
    }

    func testPopupCreationIsDenied() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let probe = try await captureWebKitProbe(at: fixture.host.documentURL)
        let webView = try XCTUnwrap(fixture.host.webView)

        XCTAssertNil(
            fixture.host.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: probe.action,
                windowFeatures: WKWindowFeatures()
            )
        )
    }

    func testOfferAnswerAndMuteUseStructuredCommandsAndEnforceSDPLimits() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "v=0\r\no=offer"])
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )

        let offer = try await fixture.host.requestOffer()
        XCTAssertEqual(offer, "v=0\r\no=offer")
        try await fixture.host.applyAnswer("v=0\r\no=answer")
        try await fixture.host.setMuted(true)

        XCTAssertEqual(
            fixture.operations.calls.map(\.body),
            [
                VoiceJavaScriptCommand.bootstrap.invocation.body,
                VoiceJavaScriptCommand.start(generation: 5).invocation.body,
                VoiceJavaScriptCommand.applyAnswer(
                    generation: 5,
                    sdp: ""
                ).invocation.body,
                VoiceJavaScriptCommand.setMuted(
                    generation: 5,
                    muted: true
                ).invocation.body
            ]
        )
        XCTAssertEqual(
            fixture.operations.calls[2].arguments["sdp"] as? String,
            "v=0\r\no=answer"
        )
        let callCount = fixture.operations.calls.count
        do {
            try await fixture.host.applyAnswer(
                String(repeating: "x", count: 256 * 1024 + 1)
            )
            XCTFail("Expected oversized answer rejection")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .invalidAnswer)
        }
        XCTAssertEqual(fixture.operations.calls.count, callCount)

        let invalidOffers: [Any] = [
            ["sdp": String(repeating: "s", count: 256 * 1024 + 1)],
            ["sdp": 7]
        ]
        for invalidOffer in invalidOffers {
            let invalidFixture = try makeHost()
            defer { invalidFixture.remove() }
            invalidFixture.operations.results = [
                .success(true),
                .success(invalidOffer)
            ]
            invalidFixture.host.webView(
                try XCTUnwrap(invalidFixture.host.webView),
                didFinish: invalidFixture.host.currentNavigation
            )

            do {
                _ = try await invalidFixture.host.requestOffer()
                XCTFail("Expected invalid offer rejection")
            } catch {
                XCTAssertEqual(error as? VoiceMediaHostError, .invalidOffer)
                XCTAssertFalse(String(describing: error).contains("ssss"))
            }
        }
    }

    func testStopStartsScriptReleaseEvenWhenNativeMutationIsHungAndTimesOut() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active
        fixture.operations.setCaptureBehavior = .pending

        let stop = fixture.host.stopLocalMedia()
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body == VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            }
        }
        XCTAssertEqual(
            fixture.operations.captureStateRequests.first,
            WKMediaCaptureState.none
        )

        await sleeper.resumeAll()
        assertFailure(await stop.value, equals: .captureDidNotRelease)
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)
        XCTAssertNil(fixture.host.webView)
        fixture.operations.resolveCaptureRequests()
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testRepeatedStopIsIdempotentAndSuccessfulReleaseRetainsTransport() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .success(true),
            .success(true)
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active

        let first = fixture.host.stopLocalMedia()
        let second = fixture.host.stopLocalMedia()
        assertSuccess(await first.value)
        assertSuccess(await second.value)
        XCTAssertNotNil(fixture.host.webView)
        XCTAssertTrue(fixture.mount.unmountedViews.isEmpty)
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body == VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            }.count,
            1
        )

        await fixture.host.closeTransport().value
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body
                    == VoiceJavaScriptCommand.closeTransport(
                        generation: 5
                    ).invocation.body
            }.count,
            1
        )
    }

    func testStopDuringPendingStartBeginsReleaseAndSuppressesLateOffer() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .pending,
            .success(true)
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.start(
                        generation: 5
                    ).invocation.body
            }
        }
        fixture.operations.captureState = .active

        assertSuccess(await fixture.host.stopLocalMedia().value)
        XCTAssertEqual(fixture.operations.captureStateRequests, [.none])
        XCTAssertEqual(
            fixture.operations.calls.map(\.body),
            [
                VoiceJavaScriptCommand.bootstrap.invocation.body,
                VoiceJavaScriptCommand.start(generation: 5).invocation.body,
                VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            ]
        )
        do {
            _ = try await offer.value
            XCTFail("Expected pending start cancellation")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }

        fixture.operations.resolvePendingCalls(
            with: .success(["sdp": "late-secret-offer"])
        )
        await Task.yield()
        XCTAssertTrue(fixture.receivedEvents.isEmpty)
        XCTAssertEqual(fixture.operations.calls.count, 3)
        XCTAssertEqual(fixture.operations.captureStateRequests, [.none])
    }

    func testNavigationFailureSettlesPendingReadiness() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await Task.yield()

        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFailProvisionalNavigation: fixture.host.currentNavigation,
            withError: URLError(.cannotOpenFile)
        )

        do {
            _ = try await offer.value
            XCTFail("Expected navigation failure")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }
    }

    func testStopCancelsPendingAnswerAtHostBoundary() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"])
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.results = [.pending, .success(true)]
        let answer = Task { @MainActor in
            try await fixture.host.applyAnswer("answer")
        }
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.applyAnswer(
                        generation: 5,
                        sdp: ""
                    ).invocation.body
            }
        }

        assertSuccess(await fixture.host.stopLocalMedia().value)
        do {
            try await answer.value
            XCTFail("Expected pending answer cancellation")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .staleGeneration)
        }
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testCloseTimeoutPermitsDisposalWhenWebKitNeverCompletes() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .success(true),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        assertSuccess(await fixture.host.stopLocalMedia().value)
        let close = fixture.host.closeTransport()
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.closeTransport(
                        generation: 5
                    ).invocation.body
            }
        }
        fixture.host.dispose()

        await sleeper.waitUntilSleeping()
        await sleeper.resumeAll()
        await close.value
        await waitUntil { fixture.host.webView == nil }
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testProcessTerminationEmitsBoundedEventAndReleasesPendingStop() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active
        fixture.operations.setCaptureBehavior = .pending
        let stop = fixture.host.stopLocalMedia()
        await waitUntil { !fixture.operations.captureStateRequests.isEmpty }

        let webView = try XCTUnwrap(fixture.host.webView)
        fixture.host.webViewWebContentProcessDidTerminate(webView)

        assertSuccess(await stop.value)
        XCTAssertTrue(
            fixture.receivedEvents.contains(
                VoiceMediaEvent.contentProcessTerminated(generation: 5)
            )
        )
        fixture.operations.resolveCaptureRequests()
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testDisposeUnmountsOnceClearsDelegatesAndDoesNotRetainHost() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        var host: VoiceWebViewHost? = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        let webView = try XCTUnwrap(host?.webView)
        weak var weakHost: VoiceWebViewHost?
        weakHost = host

        host?.dispose()
        host = nil
        for _ in 0..<10 where weakHost != nil {
            await Task.yield()
        }

        XCTAssertNil(weakHost)
        XCTAssertNil(webView.navigationDelegate)
        XCTAssertNil(webView.uiDelegate)
        XCTAssertEqual(mount.unmountedViews.count, 1)
        bundleFixture.remove()
    }

    func testDeinitFailClosesActiveHostWithoutExplicitDispose() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        operations.results = [
            .success(true),
            .success(["sdp": "v=0\r\no=active-offer"])
        ]
        operations.captureState = .active
        var host: VoiceWebViewHost? = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        host?.webView(
            try XCTUnwrap(host?.webView),
            didFinish: host?.currentNavigation
        )
        let offer = try await host?.requestOffer()
        XCTAssertEqual(offer, "v=0\r\no=active-offer")
        let weakHost = VoiceWeakHostBox(host)
        let weakWebView = VoiceWeakWebViewBox(host?.webView)

        host = nil
        for _ in 0..<100 where weakHost.value != nil || weakWebView.value != nil {
            await Task.yield()
        }

        XCTAssertNil(weakHost.value)
        XCTAssertTrue(mount.mountedViews.isEmpty)
        XCTAssertEqual(mount.unmountedViews.count, 1)
        XCTAssertNil(
            weakWebView.value,
            "Unmounting and releasing the disposable WebView permits WebKit to stop capture."
        )
        bundleFixture.remove()
    }

    func testConcreteOperationsDoNotRetainWebViewAcrossHungJavaScript() async throws {
        var webView: WKWebView? = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: WKWebViewConfiguration()
        )
        let load = VoiceAnyLoadDelegate()
        webView?.navigationDelegate = load
        webView?.loadHTMLString("<html></html>", baseURL: nil)
        await fulfillment(of: [load.finished], timeout: 5)
        webView?.navigationDelegate = nil

        let weakWebView = VoiceWeakWebViewBox(webView)
        let operations = VoiceWebViewOperations(
            webView: try XCTUnwrap(webView)
        )
        await operations.setMicrophoneCaptureState(.none)
        let callStarted = expectation(description: "hung JavaScript began")
        let call = Task { @MainActor in
            callStarted.fulfill()
            _ = try? await operations.callAsyncJavaScript(
                "return await new Promise(() => {})",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        }
        await fulfillment(of: [callStarted], timeout: 1)
        for _ in 0..<10 {
            await Task.yield()
        }

        webView = nil
        for _ in 0..<100 where weakWebView.value != nil {
            await Task.yield()
        }

        XCTAssertNil(weakWebView.value)
        call.cancel()
    }

    func testConcreteCaptureMutationDoesNotRetainWebViewWhileCompletionIsPending() async throws {
        let controller = VoiceCaptureMutationController()
        var webView: VoiceHangingCaptureWebView? = VoiceHangingCaptureWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: WKWebViewConfiguration()
        )
        webView?.mutationController = controller
        let weakWebView = VoiceWeakWebViewBox(webView)
        let operations = VoiceWebViewOperations(
            webView: try XCTUnwrap(webView)
        )
        let mutation = Task { @MainActor in
            await operations.setMicrophoneCaptureState(.none)
        }
        await waitUntil { controller.states == [.none] }

        webView = nil
        for _ in 0..<100 where weakWebView.value != nil {
            await Task.yield()
        }

        XCTAssertNil(weakWebView.value)
        controller.resumeAll()
        await mutation.value
    }

    func testBuiltVoicePagePublishesAdapter() async throws {
        let documentURL = try XCTUnwrap(VoiceWebViewHost.resourceURL(in: .main))
        let controller = WKUserContentController()
        let bridge = VoiceMessageCapture()
        controller.add(
            bridge,
            contentWorld: .page,
            name: VoiceWebViewHost.handlerName
        )
        defer {
            controller.removeScriptMessageHandler(
                forName: VoiceWebViewHost.handlerName,
                contentWorld: .page
            )
        }
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: VoiceWebViewHost.makeConfiguration(
                userContentController: controller
            )
        )
        let load = VoiceLoadDelegate(documentURL: documentURL)
        webView.navigationDelegate = load
        webView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )

        await fulfillment(of: [load.finished], timeout: 5)
        let result = try await webView.callAsyncJavaScript(
            """
            const voice = globalThis.desktopPetVoice;
            return {
              handler: !!globalThis.webkit?.messageHandlers?.desktopPetVoice,
              audio: !!globalThis.document?.getElementById("remote-audio"),
              script: globalThis.document?.querySelector(
                'script[src="voice-runtime.mjs"]'
              ) !== null,
              adapter: !!voice
                && typeof voice.start === "function"
                && typeof voice.applyAnswer === "function"
                && typeof voice.setMuted === "function"
                && typeof voice.stopMedia === "function"
                && typeof voice.closeTransport === "function"
            };
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let status = try XCTUnwrap(result as? [String: Any])
        XCTAssertTrue(isTrue(status["handler"]))
        XCTAssertTrue(isTrue(status["audio"]))
        XCTAssertTrue(isTrue(status["script"]))
        XCTAssertTrue(isTrue(status["adapter"]))
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func testBootstrapRejectsMissingAdapterWithoutWaiting() async throws {
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: VoiceWebViewHost.makeConfiguration(
                userContentController: WKUserContentController()
            )
        )
        let load = VoiceAnyLoadDelegate()
        webView.navigationDelegate = load
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
        await fulfillment(of: [load.finished], timeout: 5)

        let settled = XCTestExpectation(
            description: "bootstrap settles without browser adapter"
        )
        var bootstrapValue: Bool?
        let bootstrap = Task { @MainActor in
            let result = try? await webView.callAsyncJavaScript(
                VoiceJavaScriptCommand.bootstrap.invocation.body,
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            bootstrapValue = result as? Bool
            settled.fulfill()
        }

        await fulfillment(of: [settled], timeout: 1.0)
        _ = try? await webView.callAsyncJavaScript(
            "globalThis.dispatchEvent(new Event(\"desktopPetVoiceReady\"));",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        await bootstrap.value

        XCTAssertEqual(bootstrapValue, false)
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    private func makeHost(
        sleeper: VoiceManualSleeper? = nil,
        bundleFixture: VoiceBundleFixture? = nil
    ) throws -> VoiceHostFixture {
        let bundleFixture = try bundleFixture
            ?? VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        var receivedEvents: [VoiceMediaEvent] = []
        let host = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { receivedEvents.append($0) },
                operationsFactory: { _ in operations },
                sleep: { duration in
                    if let sleeper {
                        try await sleeper.sleep(duration)
                    } else {
                        try await Task.sleep(for: duration)
                    }
                }
            )
        )
        return VoiceHostFixture(
            host: host,
            bundleFixture: bundleFixture,
            mount: mount,
            operations: operations,
            events: { receivedEvents }
        )
    }

    private func captureWebKitProbe(
        at documentURL: URL
    ) async throws -> VoiceWebKitProbeFixture {
        let controller = WKUserContentController()
        let probe = VoiceWebKitProbe()
        controller.add(
            probe,
            contentWorld: .page,
            name: VoiceWebViewHost.handlerName
        )
        controller.addUserScript(
            WKUserScript(
                source: """
                webkit.messageHandlers.\(VoiceWebViewHost.handlerName)
                  .postMessage({ generation: "5", type: "captureStarted" });
                """,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: .page
            )
        )
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        webView.navigationDelegate = probe
        webView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )
        await fulfillment(
            of: [
                probe.actionCaptured,
                probe.responseCaptured,
                probe.messageCaptured,
                probe.finished
            ],
            timeout: 5
        )
        return VoiceWebKitProbeFixture(
            webView: webView,
            action: try XCTUnwrap(probe.action),
            response: try XCTUnwrap(probe.response),
            message: try XCTUnwrap(probe.message)
        )
    }

    private func captureMessage(
        on webView: WKWebView,
        controller: WKUserContentController,
        name: String,
        contentWorld: WKContentWorld,
        body: String = """
        { generation: "5", type: "captureStarted" }
        """
    ) async throws -> WKScriptMessage {
        let capture = VoiceMessageCapture()
        controller.add(capture, contentWorld: contentWorld, name: name)
        defer {
            controller.removeScriptMessageHandler(
                forName: name,
                contentWorld: contentWorld
            )
        }
        let pending = Task { @MainActor in
            await capture.nextMessage()
        }
        _ = try await webView.callAsyncJavaScript(
            """
            webkit.messageHandlers.\(name).postMessage(\(body));
            return true;
            """,
            arguments: [:],
            in: nil,
            contentWorld: contentWorld
        )
        return await pending.value
    }

    private func waitUntilLoaded(_ webView: WKWebView, at url: URL) async {
        for _ in 0..<500 {
            if
                !webView.isLoading,
                webView.url?.standardizedFileURL == url.standardizedFileURL
            {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("WebView did not finish the expected local document load")
    }

    private func replacing(
        _ context: VoiceCapturePermissionContext,
        armedGeneration: UInt64?? = nil,
        isCurrentWebView: Bool? = nil,
        isMainFrame: Bool? = nil,
        frameURL: URL?? = nil,
        originProtocol: String? = nil,
        captureType: WKMediaCaptureType? = nil
    ) -> VoiceCapturePermissionContext {
        VoiceCapturePermissionContext(
            armedGeneration: armedGeneration ?? context.armedGeneration,
            currentGeneration: context.currentGeneration,
            isCurrentWebView: isCurrentWebView ?? context.isCurrentWebView,
            isMainFrame: isMainFrame ?? context.isMainFrame,
            frameURL: frameURL ?? context.frameURL,
            documentURL: context.documentURL,
            originProtocol: originProtocol ?? context.originProtocol,
            captureType: captureType ?? context.captureType
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Condition did not become true")
    }

    private func assertSuccess(
        _ result: Result<Void, VoiceMediaHostError>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case .failure(let error) = result {
            XCTFail("Expected success, received \(error)", file: file, line: line)
        }
    }

    private func assertFailure(
        _ result: Result<Void, VoiceMediaHostError>,
        equals expected: VoiceMediaHostError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case let .failure(error) = result else {
            return XCTFail("Expected failure", file: file, line: line)
        }
        XCTAssertEqual(error, expected, file: file, line: line)
    }

    private func isTrue(_ value: Any?) -> Bool {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }
}

@MainActor
private final class VoiceMountSpy: VoiceMediaViewMounting {
    private(set) var mountedViews: [NSView] = []
    private(set) var unmountedViews: [ObjectIdentifier] = []

    func mountVoiceMediaView(_ view: NSView) {
        mountedViews.append(view)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        mountedViews.removeAll { $0 === view }
        unmountedViews.append(ObjectIdentifier(view))
    }
}

@MainActor
private final class VoiceCaptureMutationController {
    private(set) var states: [WKMediaCaptureState] = []
    private var completions: [@MainActor @Sendable () -> Void] = []

    func hold(
        state: WKMediaCaptureState,
        completion: (@MainActor @Sendable () -> Void)?
    ) {
        states.append(state)
        guard let completion else { return }
        completions.append(completion)
    }

    func resumeAll() {
        let completions = self.completions
        self.completions.removeAll()
        for completion in completions {
            completion()
        }
    }
}

@MainActor
private final class VoiceHangingCaptureWebView: WKWebView {
    var mutationController: VoiceCaptureMutationController?

    override func setMicrophoneCaptureState(
        _ state: WKMediaCaptureState,
        completionHandler: (@MainActor @Sendable () -> Void)? = nil
    ) {
        mutationController?.hold(
            state: state,
            completion: completionHandler
        )
    }
}

@MainActor
private final class VoiceOperationsFake: VoiceWebViewOperating {
    struct Call {
        let body: String
        let arguments: [String: Any]
        let frame: WKFrameInfo?
        let contentWorld: WKContentWorld
    }

    enum Response {
        case success(Any?)
        case failure(any Error)
        case pending
    }

    enum CaptureBehavior {
        case immediate
        case pending
    }

    private enum PendingOutcome: @unchecked Sendable {
        case value(Any?)
        case failure(any Error)
    }

    var captureState: WKMediaCaptureState = .none
    var microphoneCaptureState: WKMediaCaptureState { captureState }
    var results: [Response] = []
    var setCaptureBehavior: CaptureBehavior = .immediate
    private(set) var calls: [Call] = []
    private(set) var captureStateRequests: [WKMediaCaptureState] = []
    private var callContinuations: [
        CheckedContinuation<PendingOutcome, Never>
    ] = []
    private var captureContinuations: [CheckedContinuation<Void, Never>] = []

    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
        captureStateRequests.append(state)
        if setCaptureBehavior == .pending {
            await withCheckedContinuation {
                captureContinuations.append($0)
            }
        }
        captureState = state
    }

    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any? {
        calls.append(
            Call(
                body: body,
                arguments: arguments,
                frame: frame,
                contentWorld: contentWorld
            )
        )
        let response = results.isEmpty ? .success(true) : results.removeFirst()
        switch response {
        case let .success(value):
            return value
        case let .failure(error):
            throw error
        case .pending:
            let outcome = await withCheckedContinuation {
                callContinuations.append($0)
            }
            switch outcome {
            case let .value(value):
                return value
            case let .failure(error):
                throw error
            }
        }
    }

    func resolvePendingCalls(with result: Result<Any?, any Error>) {
        let outcome: PendingOutcome
        switch result {
        case let .success(value):
            outcome = .value(value)
        case let .failure(error):
            outcome = .failure(error)
        }
        let continuations = callContinuations
        callContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: outcome)
        }
    }

    func resolveCaptureRequests() {
        let continuations = captureContinuations
        captureContinuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }
}

private actor VoiceManualSleeper {
    private var continuations: [
        UUID: CheckedContinuation<Void, any Error>
    ] = [:]

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuations[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func waitUntilSleeping() async {
        while continuations.isEmpty {
            await Task.yield()
        }
    }

    func resumeAll() {
        let pending = continuations.values
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    private func cancel(_ id: UUID) {
        continuations.removeValue(forKey: id)?.resume(
            throwing: CancellationError()
        )
    }
}

@MainActor
private final class VoiceLoadDelegate: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "exact voice page loaded")
    private let documentURL: URL

    init(documentURL: URL) {
        self.documentURL = documentURL.standardizedFileURL
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        if webView.url?.standardizedFileURL == documentURL {
            finished.fulfill()
        }
    }
}

@MainActor
private final class VoiceAnyLoadDelegate: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "page loaded")

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        finished.fulfill()
    }
}

@MainActor
private final class VoiceWebKitProbe: NSObject, WKNavigationDelegate,
    WKScriptMessageHandler
{
    let actionCaptured = XCTestExpectation(description: "navigation action captured")
    let responseCaptured = XCTestExpectation(description: "navigation response captured")
    let messageCaptured = XCTestExpectation(description: "script message captured")
    let finished = XCTestExpectation(description: "probe document loaded")
    private(set) var action: WKNavigationAction?
    private(set) var response: WKNavigationResponse?
    private(set) var message: WKScriptMessage?

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationActionPolicy
        ) -> Void
    ) {
        if action == nil {
            action = navigationAction
            actionCaptured.fulfill()
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationResponsePolicy
        ) -> Void
    ) {
        if response == nil {
            response = navigationResponse
            responseCaptured.fulfill()
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        finished.fulfill()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard self.message == nil else { return }
        self.message = message
        messageCaptured.fulfill()
    }
}

@MainActor
private struct VoiceWebKitProbeFixture {
    let webView: WKWebView
    let action: WKNavigationAction
    let response: WKNavigationResponse
    let message: WKScriptMessage
}

@MainActor
private final class VoiceMessageCapture: NSObject, WKScriptMessageHandler {
    private var pendingMessage: WKScriptMessage?
    private var continuation: CheckedContinuation<WKScriptMessage, Never>?

    func nextMessage() async -> WKScriptMessage {
        if let pendingMessage {
            self.pendingMessage = nil
            return pendingMessage
        }
        return await withCheckedContinuation {
            continuation = $0
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: message)
        } else {
            pendingMessage = message
        }
    }
}

@MainActor
private final class VoiceHostFixture {
    let host: VoiceWebViewHost
    let bundleFixture: VoiceBundleFixture
    let mount: VoiceMountSpy
    let operations: VoiceOperationsFake
    private let events: () -> [VoiceMediaEvent]

    init(
        host: VoiceWebViewHost,
        bundleFixture: VoiceBundleFixture,
        mount: VoiceMountSpy,
        operations: VoiceOperationsFake,
        events: @escaping () -> [VoiceMediaEvent]
    ) {
        self.host = host
        self.bundleFixture = bundleFixture
        self.mount = mount
        self.operations = operations
        self.events = events
    }

    var receivedEvents: [VoiceMediaEvent] { events() }

    func remove() {
        host.dispose()
        bundleFixture.remove()
    }
}

private final class VoiceBundleFixture: @unchecked Sendable {
    let root: URL
    let bundle: Bundle
    let voiceDirectory: URL

    init(copyProductionResources: Bool = false) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceBundle-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        voiceDirectory = resources.appendingPathComponent("Voice", isDirectory: true)
        try FileManager.default.createDirectory(
            at: voiceDirectory,
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.desktop-pet.voice-fixture.\(UUID().uuidString)",
            "CFBundleName": "VoiceFixture",
            "CFBundlePackageType": "BNDL"
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))

        let htmlDestination = voiceDirectory
            .appendingPathComponent("voice.html")
        let runtimeDestination = voiceDirectory
            .appendingPathComponent("voice-runtime.mjs")
        if copyProductionResources {
            let htmlSource = try XCTUnwrap(
                Bundle.main.url(
                    forResource: "voice",
                    withExtension: "html",
                    subdirectory: "Voice"
                )
            )
            let runtimeSource = try XCTUnwrap(
                Bundle.main.url(
                    forResource: "voice-runtime",
                    withExtension: "mjs",
                    subdirectory: "Voice"
                )
            )
            try FileManager.default.copyItem(
                at: htmlSource,
                to: htmlDestination
            )
            try FileManager.default.copyItem(
                at: runtimeSource,
                to: runtimeDestination
            )
        } else {
            try "<html></html>".write(
                to: htmlDestination,
                atomically: true,
                encoding: .utf8
            )
            try "export {};".write(
                to: runtimeDestination,
                atomically: true,
                encoding: .utf8
            )
        }
        bundle = try XCTUnwrap(Bundle(url: bundleURL))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class VoiceWeakWebViewBox {
    weak var value: WKWebView?

    init(_ value: WKWebView?) {
        self.value = value
    }
}

@MainActor
private final class VoiceWeakHostBox {
    weak var value: VoiceWebViewHost?

    init(_ value: VoiceWebViewHost?) {
        self.value = value
    }
}
