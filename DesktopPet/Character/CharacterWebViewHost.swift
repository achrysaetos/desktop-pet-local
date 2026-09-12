import AppKit
import CoreFoundation
import Foundation
import WebKit

@MainActor
enum CharacterWebViewTransparency {
    private static let drawsBackgroundGetter = NSSelectorFromString("_drawsBackground")
    private static let drawsBackgroundSetter = NSSelectorFromString("_setDrawsBackground:")

    static func disableBackgroundDrawing(on webView: WKWebView) -> Bool {
        guard
            webView.responds(to: drawsBackgroundGetter),
            webView.responds(to: drawsBackgroundSetter)
        else { return false }
        webView.setValue(false, forKey: "drawsBackground")
        return webView.value(forKey: "drawsBackground") as? Bool == false
    }
}

enum CharacterWebViewHostStatus: Equatable, Sendable {
    case loading
    case ready
    case fallback
}

@MainActor
protocol CharacterWebViewHostDelegate: AnyObject {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    )
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    )
}

extension CharacterWebViewHostDelegate {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    ) {}

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {}
}

struct CharacterCallbackSource: Equatable, Sendable {
    var webViewMatches: Bool
    var handlerMatches: Bool
    var isMainFrame: Bool
    var isPageWorld: Bool
    var pageURLMatches: Bool
    var documentGenerationMatches: Bool
    var navigationMatches: Bool
    var hasCurrentRuntime: Bool

    func isTrusted(for message: CharacterRendererMessage) -> Bool {
        let isBootstrapMessage: Bool
        switch message {
        case .ready, .loadFailed:
            isBootstrapMessage = true
        case .contextLost, .contextRestored:
            isBootstrapMessage = false
        }
        return webViewMatches
            && handlerMatches
            && isMainFrame
            && isPageWorld
            && pageURLMatches
            && documentGenerationMatches
            && navigationMatches
            && (hasCurrentRuntime || isBootstrapMessage)
    }
}

struct CharacterNavigationSource: Equatable, Sendable {
    var webViewMatches: Bool
    var documentGenerationMatches: Bool
    var navigationMatches: Bool

    var isCurrent: Bool {
        webViewMatches && documentGenerationMatches && navigationMatches
    }
}

enum CharacterBridgeResult {
    static func outcome(_ result: Any?) -> CharacterBridgeOutcome {
        guard
            let envelope = result as? [String: Any],
            let kind = envelope["kind"] as? String
        else { return .rejected }

        if kind == "timeout" {
            guard envelope.count == 1 else { return .rejected }
            return .timedOut
        }
        guard
            kind == "value",
            envelope.count == 2,
            let value = envelope["value"]
        else { return .rejected }
        return isAccepted(value) ? .accepted : .rejected
    }

    static func isAccepted(_ result: Any?) -> Bool {
        guard
            let number = result as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }
}

enum CharacterBridgeOutcome: Equatable, Sendable {
    case accepted
    case rejected
    case timedOut
}

@MainActor
struct CharacterBridgeInvocation {
    let body: String
    let arguments: [String: Any]

    static func command(
        _ command: CharacterBridgeCommand,
        timeoutMilliseconds: Int
    ) -> CharacterBridgeInvocation {
        switch command {
        case let .snapshot(snapshot, _):
            CharacterBridgeInvocation(
                body: boundedBody(
                    call: "globalThis.desktopPetCharacter.setSnapshot(snapshot)"
                ),
                arguments: [
                    "snapshot": snapshot.propertyList,
                    "timeoutMilliseconds": timeoutMilliseconds
                ]
            )
        case let .event(event):
            CharacterBridgeInvocation(
                body: boundedBody(
                    call: "globalThis.desktopPetCharacter.dispatchEvent(event)"
                ),
                arguments: [
                    "event": event.propertyList,
                    "timeoutMilliseconds": timeoutMilliseconds
                ]
            )
        case let .pointer(pointer):
            CharacterBridgeInvocation(
                body: boundedBody(
                    call: "globalThis.desktopPetCharacter.setPointer(pointer)"
                ),
                arguments: [
                    "pointer": pointer?.propertyList ?? NSNull(),
                    "timeoutMilliseconds": timeoutMilliseconds
                ]
            )
        }
    }

    private static func boundedBody(call: String) -> String {
        """
        let timeoutID;
        try {
          return await Promise.race([
            Promise.resolve()
              .then(() => \(call))
              .then((value) => ({ kind: "value", value })),
            new Promise((resolve) => {
              timeoutID = setTimeout(
                () => resolve({ kind: "timeout" }),
                timeoutMilliseconds
              );
            })
          ]);
        } finally {
          if (timeoutID !== undefined) {
            clearTimeout(timeoutID);
          }
        }
        """
    }

    static let dispose = CharacterBridgeInvocation(
        body: """
        return await Promise.race([
          Promise.resolve().then(() => globalThis.desktopPetCharacter?.dispose?.()),
          new Promise((resolve) => setTimeout(() => resolve(false), 500))
        ]);
        """,
        arguments: [:]
    )
}

@MainActor
final class CharacterWebViewHost: NSObject {
    static let resourceSubdirectory = "Character"
    static let resourceName = "production"
    static let resourceExtension = "html"

    let view: NSView
    private(set) var webView: WKWebView
    let pagePolicy: CharacterPagePolicy
    weak var delegate: (any CharacterWebViewHostDelegate)?

    private(set) var status: CharacterWebViewHostStatus = .loading

    private var scriptMessageHandler: CharacterWeakScriptMessageHandler
    private let assetSchemeHandler: CharacterRuntimeAssetSchemeHandler
    private let now: @MainActor () -> TimeInterval
    private let commandTimeoutMilliseconds: Int
    private var queue = CharacterCommandQueue()
    private var recovery: CharacterRecoveryStateMachine
    private var currentRuntimeID: String?
    private var timeoutTask: Task<Void, Never>?
    private var bridgeTask: Task<Void, Never>?
    private var activeBridgeGeneration: UInt64?
    private var disposeTask: Task<Void, Never>?
    private var disposeTimeoutTask: Task<Void, Never>?
    private var bridgeGeneration: UInt64 = 0
    private var documentGeneration: UInt64 = 1
    private var currentNavigation: WKNavigation?
    private var navigationAuthorization = CharacterTopLevelNavigationAuthorization()
    private var webViewGenerations: [ObjectIdentifier: UInt64] = [:]
    private var disposed = false

    private static let disposeTimeout: Duration = .seconds(1)
    private static let defaultCommandTimeoutMilliseconds = 10_000

    var hasPendingDisposeTask: Bool { disposeTask != nil }
    var hasPendingBridgeTask: Bool { bridgeTask != nil }
    var hasActiveBridgeGeneration: Bool { activeBridgeGeneration != nil }

    func retainsDocumentIdentity(for webView: WKWebView) -> Bool {
        webViewGenerations[ObjectIdentifier(webView)] != nil
    }

    private var isInTerminalFallback: Bool {
        recovery.phase == .fallback
    }

    convenience init?(
        frame: NSRect = .zero,
        bundle: Bundle = .main,
        delegate: (any CharacterWebViewHostDelegate)? = nil
    ) {
        guard let pageURL = Self.resourceURL(in: bundle) else { return nil }
        self.init(
            frame: frame,
            pagePolicy: CharacterPagePolicy(
                pageURL: pageURL,
                readAccessURL: pageURL.deletingLastPathComponent()
            ),
            delegate: delegate
        )
    }

    init?(
        frame: NSRect,
        pagePolicy: CharacterPagePolicy,
        delegate: (any CharacterWebViewHostDelegate)? = nil,
        commandTimeoutMilliseconds: Int = CharacterWebViewHost
            .defaultCommandTimeoutMilliseconds,
        now: @escaping @MainActor () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        let assetSchemeHandler = CharacterRuntimeAssetSchemeHandler(
            rootURL: pagePolicy.readAccessURL
        )
        let configuration = Self.makeConfiguration(
            assetSchemeHandler: assetSchemeHandler
        )
        let scriptMessageHandler = CharacterWeakScriptMessageHandler(documentGeneration: 1)
        configuration.userContentController.add(
            scriptMessageHandler,
            contentWorld: .page,
            name: CharacterProtocol.handlerName
        )
        let container = NSView(frame: frame)
        guard let webView = Self.makeWebView(
            frame: container.bounds,
            configuration: configuration
        ) else { return nil }
        view = container
        self.webView = webView
        self.pagePolicy = pagePolicy
        self.delegate = delegate
        self.scriptMessageHandler = scriptMessageHandler
        self.assetSchemeHandler = assetSchemeHandler
        self.commandTimeoutMilliseconds = max(commandTimeoutMilliseconds, 1)
        self.now = now
        recovery = CharacterRecoveryStateMachine(startedAt: now())
        super.init()

        scriptMessageHandler.owner = self
        webViewGenerations[ObjectIdentifier(webView)] = documentGeneration
        configure(webView)
        install(webView)

        loadExpectedPage()
        scheduleRecoveryDeadline()
    }

    deinit {
        timeoutTask?.cancel()
        bridgeTask?.cancel()
        disposeTask?.cancel()
        disposeTimeoutTask?.cancel()
    }

    static func resourceURL(in bundle: Bundle) -> URL? {
        bundle.url(
            forResource: resourceName,
            withExtension: resourceExtension,
            subdirectory: resourceSubdirectory
        )
    }

    static func makeConfiguration(
        assetSchemeHandler: CharacterRuntimeAssetSchemeHandler
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.setURLSchemeHandler(
            assetSchemeHandler,
            forURLScheme: CharacterRuntimeAssetResolver.scheme
        )
        return configuration
    }

    func replaceSnapshot(_ snapshot: CharacterSnapshot) {
        guard !disposed else { return }
        queue.replaceSnapshot(snapshot)
        drainQueue()
    }

    func replacePointer(_ pointer: CharacterPointer?) {
        guard !disposed else { return }
        queue.replacePointer(pointer)
        drainQueue()
    }

    func enqueue(_ event: CharacterEvent) {
        guard !disposed else { return }
        queue.enqueue(event)
        drainQueue()
    }

    func retry() {
        guard !disposed else { return }
        queue.rendererBecameUnavailable()
        currentRuntimeID = nil
        perform(recovery.retry(at: now()))
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        invalidateBridgeAttempt()
        timeoutTask?.cancel()
        timeoutTask = nil
        queue.dispose()

        let invocation = CharacterBridgeInvocation.dispose
        let disposingWebView = webView
        disposeTask = Task { @MainActor [weak self, weak disposingWebView] in
            guard let disposingWebView else { return }
            _ = try? await disposingWebView.callAsyncJavaScript(
                invocation.body,
                arguments: invocation.arguments,
                in: nil,
                contentWorld: .page
            )
            guard !Task.isCancelled, let self else { return }
            self.disposeTimeoutTask?.cancel()
            self.disposeTimeoutTask = nil
            self.disposeTask = nil
        }
        disposeTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.disposeTimeout)
            guard let self, !Task.isCancelled else { return }
            self.disposeTask?.cancel()
            self.disposeTask = nil
            self.disposeTimeoutTask = nil
        }
        tearDown(webView, handler: scriptMessageHandler, removeFromContainer: false)
        delegate = nil
    }

    private func loadExpectedPage(replacingWebView: Bool = false) {
        guard !disposed else { return }
        invalidateBridgeAttempt()
        queue.rendererBecameUnavailable()
        currentRuntimeID = nil
        setStatus(.loading)
        if replacingWebView {
            guard replaceWebView() else {
                enterTerminalFallback()
                return
            }
        }
        navigationAuthorization.prepare()
        currentNavigation = webView.loadFileURL(
            pagePolicy.pageURL,
            allowingReadAccessTo: pagePolicy.readAccessURL
        )
    }

    private func replaceWebView() -> Bool {
        let nextDocumentGeneration = documentGeneration &+ 1
        let handler = CharacterWeakScriptMessageHandler(
            documentGeneration: nextDocumentGeneration
        )
        let configuration = Self.makeConfiguration(
            assetSchemeHandler: assetSchemeHandler
        )
        configuration.userContentController.add(
            handler,
            contentWorld: .page,
            name: CharacterProtocol.handlerName
        )
        guard let replacement = Self.makeWebView(
            frame: view.bounds,
            configuration: configuration
        ) else { return false }

        let previousWebView = webView
        let previousHandler = scriptMessageHandler
        tearDown(previousWebView, handler: previousHandler, removeFromContainer: true)

        documentGeneration = nextDocumentGeneration
        handler.owner = self
        scriptMessageHandler = handler
        webView = replacement
        webViewGenerations[ObjectIdentifier(replacement)] = documentGeneration
        configure(replacement)
        install(replacement)
        return true
    }

    private static func makeWebView(
        frame: NSRect,
        configuration: WKWebViewConfiguration
    ) -> WKWebView? {
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.underPageBackgroundColor = .clear
        webView.wantsLayer = true
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        webView.layer?.isOpaque = false
        guard CharacterWebViewTransparency.disableBackgroundDrawing(on: webView) else {
            return nil
        }
        return webView
    }

    private func configure(_ webView: WKWebView) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if DEBUG
        webView.isInspectable = true
        #else
        webView.isInspectable = false
        #endif
    }

    private func install(_ webView: WKWebView) {
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
    }

    private func tearDown(
        _ webView: WKWebView,
        handler: CharacterWeakScriptMessageHandler,
        removeFromContainer: Bool
    ) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: CharacterProtocol.handlerName,
            contentWorld: .page
        )
        handler.owner = nil
        webViewGenerations.removeValue(forKey: ObjectIdentifier(webView))
        if removeFromContainer {
            webView.removeFromSuperview()
        }
    }

    fileprivate func receive(
        _ message: WKScriptMessage,
        documentGeneration callbackGeneration: UInt64
    ) {
        guard !disposed, !isInTerminalFallback else { return }
        let result = CharacterRendererMessageValidator.validate(message.body)
        guard case let .success(rendererMessage) = result else { return }
        let source = CharacterCallbackSource(
            webViewMatches: message.webView === webView,
            handlerMatches: message.name == CharacterProtocol.handlerName,
            isMainFrame: message.frameInfo.isMainFrame,
            isPageWorld: message.world.name == WKContentWorld.page.name,
            pageURLMatches: pagePolicy.allowsNavigation(
                to: message.frameInfo.request.url,
                targetFrameIsMain: message.frameInfo.isMainFrame
            ),
            documentGenerationMatches: callbackGeneration == documentGeneration,
            navigationMatches: currentNavigation != nil,
            hasCurrentRuntime: currentRuntimeID != nil
        )
        guard source.isTrusted(for: rendererMessage) else { return }

        handleTrustedRendererMessage(rendererMessage)
    }

    func handleTrustedRendererMessage(_ rendererMessage: CharacterRendererMessage) {
        guard !disposed, !isInTerminalFallback else { return }
        switch rendererMessage {
        case let .ready(runtimeID):
            guard currentRuntimeID == nil else { return }
            currentRuntimeID = runtimeID
            recovery.receivedReady(at: now())
            queue.rendererBecameReady()
            scheduleRecoveryDeadline()
            delegate?.characterWebViewHost(self, didReceive: rendererMessage)
            drainQueue()
        case .loadFailed:
            delegate?.characterWebViewHost(self, didReceive: rendererMessage)
            perform(recovery.webProcessTerminated(at: now()))
        case .contextLost:
            invalidateBridgeAttempt(preservingBarrier: true)
            queue.rendererBecameUnavailable()
            recovery.contextLost(at: now())
            setStatus(.loading)
            scheduleRecoveryDeadline()
            delegate?.characterWebViewHost(self, didReceive: rendererMessage)
        case .contextRestored:
            let actions = recovery.contextRestored(at: now())
            guard !actions.isEmpty else { return }
            queue.rendererBecameReady()
            delegate?.characterWebViewHost(self, didReceive: rendererMessage)
            perform(actions)
        }
    }

    private func drainQueue() {
        guard
            !disposed,
            !isInTerminalFallback,
            bridgeTask == nil,
            let command = queue.nextCommand()
        else { return }
        let generation = bridgeGeneration
        let invocation = CharacterBridgeInvocation.command(
            command,
            timeoutMilliseconds: commandTimeoutMilliseconds
        )
        let commandWebView = webView
        activeBridgeGeneration = generation
        bridgeTask = Task { @MainActor [weak self, weak commandWebView] in
            guard let commandWebView else { return }
            let outcome: CharacterBridgeOutcome
            do {
                let result = try await commandWebView.callAsyncJavaScript(
                    invocation.body,
                    arguments: invocation.arguments,
                    in: nil,
                    contentWorld: .page
                )
                outcome = CharacterBridgeResult.outcome(result)
            } catch {
                outcome = .rejected
            }
            guard let self else { return }
            self.finishBridgeAttempt(
                command,
                generation: generation,
                outcome: outcome,
                wasCancelled: Task.isCancelled
            )
        }
    }

    private func finishBridgeAttempt(
        _ command: CharacterBridgeCommand,
        generation: UInt64,
        outcome: CharacterBridgeOutcome,
        wasCancelled: Bool
    ) {
        guard activeBridgeGeneration == generation else { return }
        bridgeTask = nil
        activeBridgeGeneration = nil
        if !wasCancelled, outcome == .timedOut {
            bridgeTimedOut()
            return
        }
        guard !wasCancelled, bridgeGeneration == generation else {
            drainQueue()
            return
        }
        complete(
            command,
            generation: generation,
            succeeded: outcome == .accepted
        )
    }

    private func bridgeTimedOut() {
        guard !disposed, !isInTerminalFallback else { return }
        queue.commandCompleted(succeeded: false)
        perform(recovery.webProcessTerminated(at: now()))
    }

    private func complete(
        _ command: CharacterBridgeCommand,
        generation: UInt64,
        succeeded: Bool
    ) {
        guard
            !disposed,
            !isInTerminalFallback,
            bridgeGeneration == generation
        else { return }
        queue.commandCompleted(succeeded: succeeded)
        guard succeeded else {
            perform(recovery.bridgeRejected(at: now()))
            return
        }
        if case .snapshot = command, recovery.phase == .synchronizing {
            recovery.snapshotSynchronized(at: now())
            scheduleRecoveryDeadline()
        }
        if queue.isUsable, recovery.phase == .ready {
            setStatus(.ready)
        }
        drainQueue()
    }

    private func scheduleRecoveryDeadline() {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard !disposed, let deadline = recovery.deadline else { return }
        let epoch = recovery.epoch
        let delay = max(deadline - now(), 0)
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.recovery.epoch == epoch else { return }
            self.timeoutTask = nil
            self.perform(self.recovery.tick(at: self.now()))
        }
    }

    private func perform(_ actions: [CharacterRecoveryAction]) {
        for action in actions {
            switch action {
            case .reloadPage, .replaceWebProcess:
                loadExpectedPage(replacingWebView: true)
            case .resyncSnapshot:
                queue.requestSnapshotResync()
                drainQueue()
            case .resetReplacementBudget:
                break
            case .enterFallback:
                enterTerminalFallback()
            }
        }
        scheduleRecoveryDeadline()
    }

    private func enterTerminalFallback() {
        guard !disposed else { return }
        invalidateBridgeAttempt()
        timeoutTask?.cancel()
        timeoutTask = nil
        queue.rendererBecameUnavailable()
        currentRuntimeID = nil
        currentNavigation = nil
        navigationAuthorization.invalidate()
        documentGeneration &+= 1
        tearDown(webView, handler: scriptMessageHandler, removeFromContainer: true)
        setStatus(.fallback)
    }

    private func setStatus(_ status: CharacterWebViewHostStatus) {
        guard self.status != status else { return }
        self.status = status
        delegate?.characterWebViewHost(self, didChangeStatus: status)
    }

    private func invalidateBridgeAttempt(preservingBarrier: Bool = false) {
        bridgeGeneration &+= 1
        guard !preservingBarrier else { return }
        bridgeTask?.cancel()
        bridgeTask = nil
        activeBridgeGeneration = nil
    }
}

extension CharacterWebViewHost: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let webViewMatches = self.webView === webView
        let targetsMainFrame = navigationAction.targetFrame?.isMainFrame == true
        let pageMatches = pagePolicy.allowsNavigation(
            to: navigationAction.request.url,
            targetFrameIsMain: targetsMainFrame
        )
        let allowed = webViewMatches
            && navigationAuthorization.consume(isExpectedPage: pageMatches)
        decisionHandler(allowed ? .allow : .cancel)
        if webViewMatches, targetsMainFrame, !allowed {
            Task { @MainActor [weak self, weak webView] in
                guard
                    let self,
                    let webView,
                    self.webView === webView,
                    !self.disposed,
                    !self.isInTerminalFallback
                else { return }
                self.perform(self.recovery.webProcessTerminated(at: self.now()))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let allowed = self.webView === webView
            && navigationResponse.canShowMIMEType
            && pagePolicy.allowsNavigation(
                to: navigationResponse.response.url,
                targetFrameIsMain: navigationResponse.isForMainFrame
            )
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (
            URLSession.AuthChallengeDisposition,
            URLCredential?
        ) -> Void
    ) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard
            self.webView === webView,
            !disposed,
            !isInTerminalFallback
        else { return }
        queue.rendererBecameUnavailable()
        currentRuntimeID = nil
        perform(recovery.webProcessTerminated(at: now()))
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(from: webView, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(from: webView, navigation: navigation)
    }

    private func handleNavigationFailure(
        from webView: WKWebView,
        navigation: WKNavigation?
    ) {
        let source = CharacterNavigationSource(
            webViewMatches: self.webView === webView,
            documentGenerationMatches:
                webViewGenerations[ObjectIdentifier(webView)] == documentGeneration,
            navigationMatches: navigation === currentNavigation
        )
        guard source.isCurrent, !disposed, !isInTerminalFallback else { return }
        queue.rendererBecameUnavailable()
        currentRuntimeID = nil
        perform(recovery.webProcessTerminated(at: now()))
    }
}

extension CharacterWebViewHost: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        completionHandler(nil)
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
private final class CharacterWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: CharacterWebViewHost?
    let documentGeneration: UInt64

    init(documentGeneration: UInt64) {
        self.documentGeneration = documentGeneration
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        owner?.receive(message, documentGeneration: documentGeneration)
    }
}
