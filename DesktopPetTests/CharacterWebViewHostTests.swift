import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterWebViewHostTests: XCTestCase {
    func testWebViewBackgroundDrawingIsDisabled() throws {
        let webView = WKWebView(frame: .zero)

        XCTAssertTrue(CharacterWebViewTransparency.disableBackgroundDrawing(on: webView))
        XCTAssertEqual(webView.value(forKey: "drawsBackground") as? Bool, false)
    }

    func testConfigurationIsEphemeralAndDisablesAmbientCapabilities() {
        let assetSchemeHandler = CharacterRuntimeAssetSchemeHandler(
            rootURL: FileManager.default.temporaryDirectory
        )
        let configuration = CharacterWebViewHost.makeConfiguration(
            assetSchemeHandler: assetSchemeHandler
        )

        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
        XCTAssertTrue(
            configuration.urlSchemeHandler(
                forURLScheme: CharacterRuntimeAssetResolver.scheme
            ) === assetSchemeHandler
        )
    }

    func testMediaCaptureDelegateDeniesEveryNativeCaptureType() async throws {
        let pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("character-capture-\(UUID().uuidString)")
            .appendingPathExtension("html")
        try "<html></html>".write(to: pageURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: pageURL) }
        let host = try XCTUnwrap(
            CharacterWebViewHost(
                frame: NSRect(x: 0, y: 0, width: 1, height: 1),
                pagePolicy: CharacterPagePolicy(
                    pageURL: pageURL,
                    readAccessURL: pageURL.deletingLastPathComponent()
                )
            )
        )
        defer { host.dispose() }

        let frameCapture = CharacterFrameInfoCapture()
        let controller = WKUserContentController()
        controller.add(frameCapture, name: "frameCapture")
        let probe = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: {
                let configuration = WKWebViewConfiguration()
                configuration.userContentController = controller
                return configuration
            }()
        )
        let messageTask = Task { @MainActor in
            await frameCapture.nextMessage()
        }
        probe.loadHTMLString(
            """
            <script>
              webkit.messageHandlers.frameCapture.postMessage("frame");
            </script>
            """,
            baseURL: nil
        )
        let message = await messageTask.value

        let unknownCaptureType = try XCTUnwrap(
            WKMediaCaptureType(rawValue: 3)
        )
        for captureType: WKMediaCaptureType in [
            .camera,
            .microphone,
            .cameraAndMicrophone,
            unknownCaptureType
        ] {
            var decision: WKPermissionDecision?
            host.webView(
                host.webView,
                requestMediaCapturePermissionFor: message.frameInfo.securityOrigin,
                initiatedByFrame: message.frameInfo,
                type: captureType
            ) {
                decision = $0
            }
            XCTAssertEqual(decision, .deny)
        }
        controller.removeScriptMessageHandler(forName: "frameCapture")
        probe.stopLoading()
    }

    func testProductionPageUsesBundleRelativeCharacterSubdirectory() {
        XCTAssertEqual(CharacterWebViewHost.resourceSubdirectory, "Character")
    }

    func testBridgeScriptsAreFixedAndCarryDataOnlyThroughArguments() throws {
        let snapshot = CharacterSnapshot(
            revision: 918_273,
            contextEpoch: 44,
            mode: .working,
            isStreaming: true,
            hasActiveTool: true,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .male,
            scale: .large
        )
        let event = CharacterEvent(
            sequence: 998_877,
            contextEpoch: 44,
            kind: .requestArrived
        )
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.2, y: 0.8))

        let snapshotInvocation = CharacterBridgeInvocation.command(
            .snapshot(snapshot, initial: false),
            timeoutMilliseconds: 1_234
        )
        let eventInvocation = CharacterBridgeInvocation.command(
            .event(event),
            timeoutMilliseconds: 1_234
        )
        let pointerInvocation = CharacterBridgeInvocation.command(
            .pointer(pointer),
            timeoutMilliseconds: 1_234
        )

        XCTAssertTrue(snapshotInvocation.body.contains(
            "globalThis.desktopPetCharacter.setSnapshot(snapshot)"
        ))
        XCTAssertTrue(eventInvocation.body.contains(
            "globalThis.desktopPetCharacter.dispatchEvent(event)"
        ))
        XCTAssertTrue(pointerInvocation.body.contains(
            "globalThis.desktopPetCharacter.setPointer(pointer)"
        ))
        for invocation in [snapshotInvocation, eventInvocation, pointerInvocation] {
            XCTAssertTrue(invocation.body.contains("return await Promise.race"))
            XCTAssertTrue(invocation.body.contains(#"{ kind: "value", value }"#))
            XCTAssertTrue(invocation.body.contains(#"{ kind: "timeout" }"#))
            XCTAssertTrue(invocation.body.contains("clearTimeout(timeoutID)"))
            XCTAssertEqual(invocation.arguments["timeoutMilliseconds"] as? Int, 1_234)
        }
        XCTAssertFalse(
            snapshotInvocation.body.contains("918273")
        )
        XCTAssertFalse(
            eventInvocation.body.contains("998877")
        )
        XCTAssertEqual(
            CharacterBridgeInvocation.dispose.body,
            """
            return await Promise.race([
              Promise.resolve().then(() => globalThis.desktopPetCharacter?.dispose?.()),
              new Promise((resolve) => setTimeout(() => resolve(false), 500))
            ]);
            """
        )
        XCTAssertTrue(CharacterBridgeInvocation.dispose.arguments.isEmpty)
    }

    func testCallbackSourceAllowsCurrentDocumentBootstrapOnlyForReadyAndLoadFailure() {
        var source = CharacterCallbackSource(
            webViewMatches: true,
            handlerMatches: true,
            isMainFrame: true,
            isPageWorld: true,
            pageURLMatches: true,
            documentGenerationMatches: true,
            navigationMatches: true,
            hasCurrentRuntime: true
        )
        XCTAssertTrue(source.isTrusted(for: .contextLost))

        source.isMainFrame = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        source.isMainFrame = true
        source.isPageWorld = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        source.isPageWorld = true
        source.hasCurrentRuntime = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        XCTAssertFalse(source.isTrusted(for: .contextRestored))
        XCTAssertTrue(source.isTrusted(for: .ready(runtimeID: "runtime")))
        XCTAssertTrue(
            source.isTrusted(for: .loadFailed(category: .asset, diagnostic: "missing"))
        )

        source.documentGenerationMatches = false
        XCTAssertFalse(
            source.isTrusted(for: .loadFailed(category: .asset, diagnostic: "stale"))
        )
    }

    func testNavigationSourceRequiresCurrentViewGenerationAndNavigation() {
        var source = CharacterNavigationSource(
            webViewMatches: true,
            documentGenerationMatches: true,
            navigationMatches: true
        )
        XCTAssertTrue(source.isCurrent)
        source.navigationMatches = false
        XCTAssertFalse(source.isCurrent)
        source.navigationMatches = true
        source.documentGenerationMatches = false
        XCTAssertFalse(source.isCurrent)
    }

    func testWebProcessRecoveryReplacesTheWebViewInsideStableContainer() throws {
        let pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("html")
        try "<html></html>".write(to: pageURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: pageURL) }
        let host = try XCTUnwrap(
            CharacterWebViewHost(
                frame: NSRect(x: 0, y: 0, width: 120, height: 160),
                pagePolicy: CharacterPagePolicy(
                    pageURL: pageURL,
                    readAccessURL: pageURL.deletingLastPathComponent()
                )
            )
        )
        let container = host.view
        let original = host.webView
        let originalAssetHandler = try XCTUnwrap(
            original.configuration.urlSchemeHandler(
                forURLScheme: "desktop-pet-asset"
            )
        )

        host.webViewWebContentProcessDidTerminate(original)

        XCTAssertTrue(container === host.view)
        XCTAssertFalse(original === host.webView)
        XCTAssertEqual(host.view.subviews.count, 1)
        XCTAssertTrue(host.view.subviews.first === host.webView)
        XCTAssertTrue(
            originalAssetHandler === host.webView.configuration.urlSchemeHandler(
                forURLScheme: "desktop-pet-asset"
            )
        )
        XCTAssertNil(original.navigationDelegate)
        XCTAssertNil(original.uiDelegate)
        host.dispose()
    }

    func testBridgeResultDecodingRequiresExactTaggedEnvelope() {
        XCTAssertTrue(CharacterBridgeResult.isAccepted(true))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(false))
        XCTAssertFalse(CharacterBridgeResult.isAccepted("true"))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(1))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(nil))

        XCTAssertEqual(
            CharacterBridgeResult.outcome(["kind": "value", "value": true]),
            .accepted
        )
        XCTAssertEqual(
            CharacterBridgeResult.outcome(["kind": "value", "value": false]),
            .rejected
        )
        XCTAssertEqual(
            CharacterBridgeResult.outcome(
                ["kind": "value", "value": "commandTimedOut"]
            ),
            .rejected
        )
        XCTAssertEqual(
            CharacterBridgeResult.outcome(["kind": "timeout"]),
            .timedOut
        )
        XCTAssertEqual(CharacterBridgeResult.outcome(true), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome("commandTimedOut"), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome(["kind": "value"]), .rejected)
        XCTAssertEqual(
            CharacterBridgeResult.outcome(
                ["kind": "value", "value": true, "extra": false]
            ),
            .rejected
        )
        XCTAssertEqual(
            CharacterBridgeResult.outcome(["kind": "timeout", "value": true]),
            .rejected
        )
        XCTAssertEqual(CharacterBridgeResult.outcome(["kind": "future"]), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome(["kind": 1]), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome(["value": true]), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome([true]), .rejected)
        XCTAssertEqual(CharacterBridgeResult.outcome(nil), .rejected)
    }

    func testContextLossStaysLoadingUntilRestoredSnapshotSynchronizes() async throws {
        let fixture = try makeBridgeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        host.replaceSnapshot(snapshot(revision: 1))

        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-1"))
        let initiallyReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(initiallyReady)

        host.handleTrustedRendererMessage(.contextLost)
        let becameLoading = await waitUntil { host.status == .loading }
        XCTAssertTrue(becameLoading)

        host.handleTrustedRendererMessage(.contextRestored)
        let restoredReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(restoredReady)
    }

    func testContextLossSerializesRestoredResyncBehindInvalidatedBridge() async throws {
        let fixture = try makeBridgeFixture(snapshotControlled: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        host.replaceSnapshot(snapshot(revision: 1))
        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-1"))
        let firstBridgePending = await waitUntil { host.hasPendingBridgeTask }
        XCTAssertTrue(firstBridgePending)
        let firstResolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: host) == 1
        }
        XCTAssertTrue(firstResolverRegistered)
        let firstResolverCount = await snapshotResolverCount(in: host)
        XCTAssertEqual(firstResolverCount, 1)

        host.handleTrustedRendererMessage(.contextLost)

        XCTAssertTrue(host.hasPendingBridgeTask)
        host.handleTrustedRendererMessage(.contextRestored)
        XCTAssertTrue(host.hasPendingBridgeTask)
        try? await Task.sleep(for: .milliseconds(50))
        let resolverCountBeforeOldCompletion = await snapshotResolverCount(in: host)
        XCTAssertEqual(resolverCountBeforeOldCompletion, 1)

        await resolveSnapshot(at: 0, in: host)
        let restoredResolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: host) == 2
        }
        XCTAssertTrue(restoredResolverRegistered)
        let restoredResolverCount = await snapshotResolverCount(in: host)
        XCTAssertEqual(restoredResolverCount, 2)
        XCTAssertEqual(host.status, .loading)
        XCTAssertTrue(host.hasPendingBridgeTask)

        await resolveSnapshot(at: 1, in: host)
        let becameReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(becameReady)
    }

    func testUnresolvedCommandTimeoutReplacesDocumentAndIgnoresLateCompletion()
        async throws
    {
        let fixture = try makeBridgeFixture(
            snapshotControlled: true,
            commandTimeoutMilliseconds: 200
        )
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        let timedOutWebView = host.webView
        host.replaceSnapshot(snapshot(revision: 50))
        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-timeout"))
        let resolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: timedOutWebView) == 1
        }
        XCTAssertTrue(resolverRegistered)

        let replaced = await waitUntil { host.webView !== timedOutWebView }
        XCTAssertTrue(replaced)
        let replacementWebView = host.webView
        XCTAssertFalse(host.hasPendingBridgeTask)
        XCTAssertFalse(host.hasActiveBridgeGeneration)
        XCTAssertFalse(host.retainsDocumentIdentity(for: timedOutWebView))
        XCTAssertFalse(host.view.subviews.contains { $0 === timedOutWebView })
        XCTAssertEqual(host.view.subviews.count, 1)
        XCTAssertTrue(host.view.subviews.first === replacementWebView)
        XCTAssertEqual(
            replacementWebView.value(forKey: "drawsBackground") as? Bool,
            false
        )
        XCTAssertNil(timedOutWebView.navigationDelegate)
        XCTAssertNil(timedOutWebView.uiDelegate)

        host.webViewWebContentProcessDidTerminate(timedOutWebView)
        XCTAssertTrue(host.webView === replacementWebView)
        await resolveSnapshot(at: 0, in: timedOutWebView)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(host.webView === replacementWebView)
        XCTAssertEqual(host.status, .loading)
        XCTAssertFalse(host.hasPendingBridgeTask)
    }

    func testRendererReturningTimeoutMarkerIsRejectedAndResyncedInSameDocument()
        async throws
    {
        let fixture = try makeBridgeFixture(snapshotReturnsTimeoutMarkerOnce: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        let originalWebView = host.webView
        host.replaceSnapshot(snapshot(revision: 55))
        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-marker-collision"))

        let becameReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(becameReady)
        XCTAssertTrue(host.webView === originalWebView)
        let callCount = await snapshotCallCount(in: host)
        XCTAssertEqual(callCount, 2)
    }

    func testContextLossBarrierTimeoutReplacesBeforeRestoredSnapshotCanOverlap()
        async throws
    {
        let fixture = try makeBridgeFixture(
            snapshotControlled: true,
            commandTimeoutMilliseconds: 250
        )
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        let timedOutWebView = host.webView
        host.replaceSnapshot(snapshot(revision: 60))
        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-context-timeout"))
        let resolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: timedOutWebView) == 1
        }
        XCTAssertTrue(resolverRegistered)

        host.handleTrustedRendererMessage(.contextLost)
        host.handleTrustedRendererMessage(.contextRestored)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(host.webView === timedOutWebView)
        let countBeforeTimeout = await snapshotResolverCount(in: timedOutWebView)
        XCTAssertEqual(countBeforeTimeout, 1)

        let replaced = await waitUntil { host.webView !== timedOutWebView }
        XCTAssertTrue(replaced)
        let finalOldDocumentCount = await snapshotResolverCount(in: timedOutWebView)
        XCTAssertEqual(finalOldDocumentCount, 1)
        XCTAssertFalse(host.hasPendingBridgeTask)
        XCTAssertFalse(host.hasActiveBridgeGeneration)
    }

    func testSamePageReloadIsDeniedAndRecoversWithFreshWebView() async throws {
        let fixture = try makeBridgeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let initialPageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(initialPageLoaded)
        let original = host.webView

        original.loadFileURL(
            fixture.pageURL,
            allowingReadAccessTo: fixture.pageURL.deletingLastPathComponent()
        )

        let replacedWebView = await waitUntil { host.webView !== original }
        XCTAssertTrue(replacedWebView)
        XCTAssertNil(original.navigationDelegate)
        let replacementPageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(replacementPageLoaded)
    }

    func testDisposeTaskCompletesWhenRendererNeverResolves() async throws {
        let fixture = try makeBridgeFixture(disposeNeverResolves: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)

        host.dispose()

        XCTAssertTrue(host.hasPendingDisposeTask)
        let completed = await waitUntil(timeoutIterations: 150) { !host.hasPendingDisposeTask }
        XCTAssertTrue(completed)
    }

    func testDisposeTaskDoesNotRetainHostWhileRendererNeverResolves() async throws {
        var fixture: (host: CharacterWebViewHost, pageURL: URL)? = try makeBridgeFixture(
            disposeNeverResolves: true
        )
        let pageURL = try XCTUnwrap(fixture?.pageURL)
        defer { try? FileManager.default.removeItem(at: pageURL) }
        var host: CharacterWebViewHost? = try XCTUnwrap(fixture?.host)
        fixture = nil
        let pageLoaded = await waitUntilPageLoaded(in: try XCTUnwrap(host))
        XCTAssertTrue(pageLoaded)
        weak let weakHost = host

        host?.dispose()
        host = nil

        let released = await waitUntil { weakHost == nil }
        XCTAssertTrue(released)
    }

    func testTerminalFallbackDetachesDocumentRejectsLateCallbacksAndRetriesFresh()
        async throws
    {
        let fixture = try makeBridgeFixture(snapshotNeverResolves: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let delegate = CharacterWebViewHostDelegateSpy()
        host.delegate = delegate

        host.webViewWebContentProcessDidTerminate(host.webView)
        let replacementLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(replacementLoaded)
        host.replaceSnapshot(snapshot(revision: 42))
        host.handleTrustedRendererMessage(.ready(runtimeID: "replacement-runtime"))
        let bridgeBecamePending = await waitUntil { host.hasPendingBridgeTask }
        XCTAssertTrue(bridgeBecamePending)
        let failedDocument = host.webView

        host.webViewWebContentProcessDidTerminate(failedDocument)

        XCTAssertEqual(host.status, .fallback)
        XCTAssertFalse(host.hasPendingBridgeTask)
        XCTAssertTrue(host.view.subviews.isEmpty)
        XCTAssertNil(failedDocument.navigationDelegate)
        XCTAssertNil(failedDocument.uiDelegate)
        let receivedBeforeLateCallbacks = delegate.messages

        host.handleTrustedRendererMessage(.ready(runtimeID: "late-runtime"))
        host.handleTrustedRendererMessage(.contextRestored)

        XCTAssertEqual(host.status, .fallback)
        XCTAssertEqual(delegate.messages, receivedBeforeLateCallbacks)
        XCTAssertTrue(host.view.subviews.isEmpty)

        host.retry()

        XCTAssertEqual(host.status, .loading)
        XCTAssertFalse(host.webView === failedDocument)
        XCTAssertEqual(host.view.subviews.count, 1)
        XCTAssertTrue(host.view.subviews.first === host.webView)
    }

    private func makeBridgeFixture(
        disposeNeverResolves: Bool = false,
        snapshotNeverResolves: Bool = false,
        snapshotControlled: Bool = false,
        snapshotReturnsTimeoutMarkerOnce: Bool = false,
        commandTimeoutMilliseconds: Int = 5_000
    ) throws -> (host: CharacterWebViewHost, pageURL: URL) {
        let disposeBody = disposeNeverResolves
            ? "return new Promise(() => {});"
            : "return true;"
        let snapshotBody: String
        if snapshotReturnsTimeoutMarkerOnce {
            snapshotBody = """
            snapshotCallCount += 1;
            return snapshotCallCount === 1 ? "commandTimedOut" : true;
            """
        } else if snapshotControlled {
            snapshotBody = "return new Promise((resolve) => snapshotResolvers.push(resolve));"
        } else if snapshotNeverResolves {
            snapshotBody = "return new Promise(() => {});"
        } else {
            snapshotBody = "return true;"
        }
        let html = """
        <html><body><script>
        globalThis.snapshotResolvers = [];
        globalThis.snapshotCallCount = 0;
        globalThis.desktopPetCharacter = {
          setSnapshot: async () => { \(snapshotBody) },
          setPointer: async () => true,
          dispatchEvent: async () => true,
          dispose: async () => { \(disposeBody) }
        };
        </script></body></html>
        """
        let pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("html")
        try html.write(to: pageURL, atomically: true, encoding: .utf8)
        return (
            try XCTUnwrap(
                CharacterWebViewHost(
                    frame: NSRect(x: 0, y: 0, width: 120, height: 160),
                    pagePolicy: CharacterPagePolicy(
                        pageURL: pageURL,
                        readAccessURL: pageURL.deletingLastPathComponent()
                    ),
                    commandTimeoutMilliseconds: commandTimeoutMilliseconds
                ),
                "WebKit does not support transparent character hosting."
            ),
            pageURL
        )
    }

    private func snapshotResolverCount(in host: CharacterWebViewHost) async -> Int? {
        await snapshotResolverCount(in: host.webView)
    }

    private func snapshotCallCount(in host: CharacterWebViewHost) async -> Int? {
        let result = try? await host.webView.callAsyncJavaScript(
            "return globalThis.snapshotCallCount;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return (result as? NSNumber)?.intValue
    }

    private func snapshotResolverCount(in webView: WKWebView) async -> Int? {
        let result = try? await webView.callAsyncJavaScript(
            "return globalThis.snapshotResolvers.length;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return (result as? NSNumber)?.intValue
    }

    private func resolveSnapshot(at index: Int, in host: CharacterWebViewHost) async {
        await resolveSnapshot(at: index, in: host.webView)
    }

    private func resolveSnapshot(at index: Int, in webView: WKWebView) async {
        _ = try? await webView.callAsyncJavaScript(
            "globalThis.snapshotResolvers[index](true); return true;",
            arguments: ["index": index],
            in: nil,
            contentWorld: .page
        )
    }

    private func waitUntilPageLoaded(in host: CharacterWebViewHost) async -> Bool {
        await waitUntil {
            let result = try? await host.webView.callAsyncJavaScript(
                "return document.readyState === 'complete' && !!globalThis.desktopPetCharacter;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            return CharacterBridgeResult.isAccepted(result)
        }
    }

    private func waitUntil(
        timeoutIterations: Int = 100,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func snapshot(revision: UInt64) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            contextEpoch: 1,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium
        )
    }
}

@MainActor
private final class CharacterFrameInfoCapture: NSObject, WKScriptMessageHandler {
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
private final class CharacterWebViewHostDelegateSpy: CharacterWebViewHostDelegate {
    private(set) var messages: [CharacterRendererMessage] = []

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        messages.append(message)
    }
}
