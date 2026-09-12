import AppKit
import CoreFoundation
import Foundation
import WebKit

enum VoicePeerState: String, Equatable, Sendable {
    case connecting
    case connected
    case disconnected
    case failed
    case closed
}

enum VoiceMediaEvent: Equatable, Sendable {
    case captureStarted(generation: UInt64)
    case peerState(generation: UInt64, state: VoicePeerState)
    case captureStopped(generation: UInt64)
    case failure(generation: UInt64, message: String)
    case contentProcessTerminated(generation: UInt64)
}

enum VoiceMediaHostError: Error, Equatable, LocalizedError, Sendable {
    case resourceUnavailable
    case pageUnavailable
    case invalidBridgeMessage
    case oversizedBridgeMessage
    case invalidOffer
    case invalidAnswer
    case staleGeneration
    case javascript(operation: String)
    case captureDidNotRelease

    var errorDescription: String? {
        switch self {
        case .resourceUnavailable:
            "Voice media resources are unavailable."
        case .pageUnavailable:
            "The voice media page is unavailable."
        case .invalidBridgeMessage:
            "The voice media bridge returned an invalid message."
        case .oversizedBridgeMessage:
            "The voice media bridge message exceeded its size limit."
        case .invalidOffer:
            "The voice media page returned an invalid offer."
        case .invalidAnswer:
            "The voice media answer is invalid."
        case .staleGeneration:
            "The voice media generation is stale."
        case let .javascript(operation):
            "The voice media operation failed (\(operation))."
        case .captureDidNotRelease:
            "Microphone capture did not release before the cleanup deadline."
        }
    }
}

@MainActor
protocol VoiceMediaHosting: AnyObject {
    var generation: UInt64 { get }
    func requestOffer() async throws -> String
    func applyAnswer(_ sdp: String) async throws
    func setMuted(_ muted: Bool) async throws
    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never>
    func closeTransport() -> Task<Void, Never>
    func dispose()
}

@MainActor
protocol VoiceMediaViewMounting: AnyObject {
    func mountVoiceMediaView(_ view: NSView)
    func unmountVoiceMediaView(_ view: NSView)
}

@MainActor
protocol VoiceWebViewOperating: AnyObject {
    var microphoneCaptureState: WKMediaCaptureState { get }
    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async
    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any?
}

typealias VoiceHostSleeping = @Sendable (Duration) async throws -> Void
typealias VoiceWebViewOperationsFactory = @MainActor (
    WKWebView
) -> any VoiceWebViewOperating

private final class VoiceJavaScriptCallbackOutcome: @unchecked Sendable {
    private enum Value {
        case success(Any?)
        case failure(any Error)
    }

    private let value: Value

    init(result: Result<Any?, any Error>) {
        switch result {
        case let .success(value):
            self.value = .success(value)
        case let .failure(error):
            self.value = .failure(error)
        }
    }

    func get() throws -> Any? {
        switch value {
        case let .success(value):
            return value
        case let .failure(error):
            throw error
        }
    }
}

@MainActor
final class VoiceWebViewOperations: VoiceWebViewOperating {
    private weak var webView: WKWebView?

    init(webView: WKWebView) {
        self.webView = webView
    }

    var microphoneCaptureState: WKMediaCaptureState {
        webView?.microphoneCaptureState ?? .none
    }

    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
        await withCheckedContinuation { continuation in
            guard let webView else {
                continuation.resume()
                return
            }
            webView.setMicrophoneCaptureState(
                state,
                completionHandler: {
                    continuation.resume()
                }
            )
        }
    }

    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any? {
        let outcome = await withCheckedContinuation { continuation in
            guard let webView else {
                continuation.resume(
                    returning: VoiceJavaScriptCallbackOutcome(
                        result: .failure(
                            VoiceMediaHostError.pageUnavailable
                        )
                    )
                )
                return
            }
            webView.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: frame,
                in: contentWorld
            ) { result in
                continuation.resume(
                    returning: VoiceJavaScriptCallbackOutcome(
                        result: result.map(Optional.some)
                    )
                )
            }
        }
        return try outcome.get()
    }
}

struct VoiceCapturePermissionContext: Equatable {
    let armedGeneration: UInt64?
    let currentGeneration: UInt64
    let isCurrentWebView: Bool
    let isMainFrame: Bool
    let frameURL: URL?
    let documentURL: URL
    let originProtocol: String
    let captureType: WKMediaCaptureType
}

enum VoiceCapturePermissionPolicy {
    static func decision(
        for context: VoiceCapturePermissionContext
    ) -> WKPermissionDecision {
        guard
            context.isCurrentWebView,
            context.armedGeneration == context.currentGeneration,
            context.isMainFrame,
            context.originProtocol == "file",
            context.captureType == .microphone,
            context.frameURL?.standardizedFileURL
                == context.documentURL.standardizedFileURL
        else { return .deny }
        return .grant
    }
}

struct VoiceCapturePermissionGate {
    let generation: UInt64
    let documentURL: URL
    private(set) var armedGeneration: UInt64?

    mutating func arm() {
        armedGeneration = generation
    }

    mutating func disarm() {
        armedGeneration = nil
    }

    mutating func consumeDecision(
        isCurrentWebView: Bool,
        isMainFrame: Bool,
        frameURL: URL?,
        originProtocol: String,
        captureType: WKMediaCaptureType
    ) -> WKPermissionDecision {
        let context = VoiceCapturePermissionContext(
            armedGeneration: armedGeneration,
            currentGeneration: generation,
            isCurrentWebView: isCurrentWebView,
            isMainFrame: isMainFrame,
            frameURL: frameURL,
            documentURL: documentURL,
            originProtocol: originProtocol,
            captureType: captureType
        )
        armedGeneration = nil
        return VoiceCapturePermissionPolicy.decision(for: context)
    }
}

enum VoiceBridgeMessageDecodeResult: Equatable {
    case event(VoiceMediaEvent)
    case stale
    case invalid
    case oversized
}

enum VoiceBridgeMessageDecoder {
    static let maximumBridgeMessageBytes = 16 * 1024
    private static let maximumControlTextBytes = 8 * 1024

    static func decode(
        _ body: Any,
        currentGeneration: UInt64
    ) -> VoiceBridgeMessageDecodeResult {
        guard let dictionary = body as? [String: Any] else { return .invalid }
        let fieldByteLimits: [String: Int] = [
            "generation": 20,
            "type": 128,
            "state": 128,
            "message": maximumControlTextBytes,
            "operation": 128,
            "name": 128
        ]
        guard
            Set(dictionary.keys).isSubset(of: Set(fieldByteLimits.keys)),
            dictionary.count <= 5
        else { return .invalid }
        for (key, value) in dictionary {
            guard
                let text = value as? String,
                let limit = fieldByteLimits[key]
            else { return .invalid }
            guard text.utf8.count <= limit else { return .oversized }
        }
        guard
            JSONSerialization.isValidJSONObject(dictionary),
            let encoded = try? JSONSerialization.data(withJSONObject: dictionary)
        else { return .invalid }
        guard encoded.count <= maximumBridgeMessageBytes else {
            return .oversized
        }
        guard
            let generationString = dictionary["generation"] as? String,
            isCanonicalGeneration(generationString),
            let generation = UInt64(generationString)
        else { return .invalid }
        guard generation == currentGeneration else { return .stale }
        guard let type = dictionary["type"] as? String else { return .invalid }

        switch type {
        case "captureStarted":
            guard hasExactKeys(dictionary, ["generation", "type"]) else {
                return .invalid
            }
            return .event(.captureStarted(generation: generation))
        case "peerState":
            guard
                hasExactKeys(dictionary, ["generation", "state", "type"]),
                let rawState = dictionary["state"] as? String,
                let state = VoicePeerState(rawValue: rawState)
            else { return .invalid }
            return .event(.peerState(generation: generation, state: state))
        case "captureStopped":
            guard hasExactKeys(dictionary, ["generation", "type"]) else {
                return .invalid
            }
            return .event(.captureStopped(generation: generation))
        case "failure":
            let keys = Set(dictionary.keys)
            guard
                keys == ["generation", "message", "operation", "type"]
                    || keys == ["generation", "message", "name", "operation", "type"],
                let operation = dictionary["operation"] as? String,
                isSafeIdentifier(operation),
                let rawMessage = dictionary["message"] as? String
            else { return .invalid }
            if let name = dictionary["name"] {
                guard let name = name as? String, isSafeIdentifier(name) else {
                    return .invalid
                }
            }
            return .event(
                .failure(
                    generation: generation,
                    message: sanitizedControlText(rawMessage)
                )
            )
        default:
            return .invalid
        }
    }

    private static func isCanonicalGeneration(_ value: String) -> Bool {
        guard
            !value.isEmpty,
            value == "0" || (
                value.first.map { ("1"..."9").contains($0) } == true
                    && value.dropFirst().allSatisfy(\.isNumber)
            ),
            let generation = UInt64(value)
        else { return false }
        return String(generation) == value
    }

    private static func hasExactKeys(
        _ dictionary: [String: Any],
        _ keys: Set<String>
    ) -> Bool {
        Set(dictionary.keys) == keys
    }

    private static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128 else { return false }
        return value.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57)
                || ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122)
                || $0 == "."
                || $0 == "-"
                || $0 == "_"
        }
    }

    private static func sanitizedControlText(_ value: String) -> String {
        var result = ""
        var byteCount = 0
        for scalar in value.unicodeScalars {
            let safeScalar: Unicode.Scalar
            if scalar.value < 0x20 || scalar.value == 0x7f {
                safeScalar = " "
            } else {
                safeScalar = scalar
            }
            let bytes = String(safeScalar).utf8.count
            guard byteCount + bytes <= maximumControlTextBytes else { break }
            result.unicodeScalars.append(safeScalar)
            byteCount += bytes
        }
        return result.isEmpty ? "Voice media operation failed." : result
    }
}

struct VoiceJavaScriptInvocation {
    let body: String
    let arguments: [String: Any]
}

enum VoiceJavaScriptCommand {
    case bootstrap
    case start(generation: UInt64)
    case applyAnswer(generation: UInt64, sdp: String)
    case setMuted(generation: UInt64, muted: Bool)
    case stopMedia(generation: UInt64)
    case closeTransport(generation: UInt64)

    var invocation: VoiceJavaScriptInvocation {
        switch self {
        case .bootstrap:
            VoiceJavaScriptInvocation(
                body: """
                const voice = globalThis.desktopPetVoice;
                return !!voice
                  && typeof voice.start === "function"
                  && typeof voice.applyAnswer === "function"
                  && typeof voice.setMuted === "function"
                  && typeof voice.stopMedia === "function"
                  && typeof voice.closeTransport === "function";
                """,
                arguments: [:]
            )
        case let .start(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.start(generation)",
                arguments: ["generation": String(generation)]
            )
        case let .applyAnswer(generation, sdp):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.applyAnswer(generation, sdp)",
                arguments: ["generation": String(generation), "sdp": sdp]
            )
        case let .setMuted(generation, muted):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.setMuted(generation, muted)",
                arguments: ["generation": String(generation), "muted": muted]
            )
        case let .stopMedia(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.stopMedia(generation)",
                arguments: ["generation": String(generation)]
            )
        case let .closeTransport(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.closeTransport(generation)",
                arguments: ["generation": String(generation)]
            )
        }
    }
}

@MainActor
final class VoiceWebViewHost: NSObject, VoiceMediaHosting {
    typealias EventHandler = @MainActor (VoiceMediaEvent) -> Void

    static let handlerName = "desktopPetVoice"
    private static let maximumSDPBytes = 256 * 1024
    private static let requiredResourceNames: Set<String> = [
        "voice.html",
        "voice-runtime.mjs",
    ]

    let generation: UInt64
    let documentURL: URL
    private(set) var webView: WKWebView?
    private(set) var currentNavigation: WKNavigation?

    private weak var mount: (any VoiceMediaViewMounting)?
    private var eventHandler: EventHandler?
    private let operations: any VoiceWebViewOperating
    private let sleep: VoiceHostSleeping
    private let cleanupTimeout: Duration
    private let readiness = VoicePageReadiness()
    private var permissionGate: VoiceCapturePermissionGate
    private var scriptMessageHandler: VoiceWeakScriptMessageHandler?
    private var navigationAuthorizationAvailable = true
    private var pendingOperations: [
        ObjectIdentifier: VoicePendingOperation
    ] = [:]
    private var localReleaseAttempt: VoiceLocalReleaseAttempt?
    private var localStopTask: Task<Result<Void, VoiceMediaHostError>, Never>?
    private var closeTask: Task<Void, Never>?
    private var disposeTask: Task<Void, Never>?
    private var startInvoked = false
    private var disposeRequested = false

    init?(
        generation: UInt64,
        bundle: Bundle,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping EventHandler,
        operationsFactory: @escaping VoiceWebViewOperationsFactory,
        sleep: @escaping VoiceHostSleeping,
        cleanupTimeout: Duration = .seconds(1)
    ) {
        guard let documentURL = Self.resourceURL(in: bundle) else { return nil }
        let controller = WKUserContentController()
        let handler = VoiceWeakScriptMessageHandler(generation: generation)
        controller.add(
            handler,
            contentWorld: .page,
            name: Self.handlerName
        )
        let configuration = Self.makeConfiguration(
            userContentController: controller
        )
        let mediaView = VoiceMediaWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        Self.configureSurface(mediaView)
        let operations = operationsFactory(mediaView)

        self.generation = generation
        self.documentURL = documentURL.standardizedFileURL
        self.webView = mediaView
        self.mount = mount
        self.eventHandler = eventHandler
        self.operations = operations
        self.sleep = sleep
        self.cleanupTimeout = cleanupTimeout
        permissionGate = VoiceCapturePermissionGate(
            generation: generation,
            documentURL: documentURL
        )
        scriptMessageHandler = handler
        super.init()

        handler.owner = self
        mediaView.navigationDelegate = self
        mediaView.uiDelegate = self
        mediaView.isInspectable = false
        mount.mountVoiceMediaView(mediaView)
        currentNavigation = mediaView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )
    }

    isolated deinit {
        localStopTask?.cancel()
        closeTask?.cancel()
        disposeTask?.cancel()
        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        localReleaseAttempt?.contentProcessReleased()
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
        eventHandler = nil
    }

    static func makeConfiguration(
        userContentController: WKUserContentController
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isTextInteractionEnabled = false
        configuration.preferences.isElementFullscreenEnabled = false
        return configuration
    }

    static func resourceURL(in bundle: Bundle) -> URL? {
        guard
            let resourceURL = bundle.resourceURL,
            resourceURL.isFileURL
        else { return nil }

        let voiceDirectory = resourceURL
            .appendingPathComponent("Voice", isDirectory: true)
            .standardizedFileURL
        guard
            let directoryValues = try? voiceDirectory.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ]
            ),
            directoryValues.isDirectory == true,
            directoryValues.isSymbolicLink != true
        else { return nil }

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        guard
            let resources = try? FileManager.default.contentsOfDirectory(
                at: voiceDirectory,
                includingPropertiesForKeys: Array(resourceKeys),
                options: []
            ),
            resources.count == requiredResourceNames.count,
            Set(resources.map(\.lastPathComponent))
                == requiredResourceNames
        else { return nil }

        for url in resources {
            guard
                url.deletingLastPathComponent().standardizedFileURL
                    == voiceDirectory,
                let values = try? url.resourceValues(
                    forKeys: resourceKeys
                ),
                values.isRegularFile == true,
                values.isSymbolicLink != true
            else { return nil }
        }

        let documentURL = voiceDirectory
            .appendingPathComponent("voice.html")
            .standardizedFileURL
        guard
            documentURL.deletingLastPathComponent() == voiceDirectory
        else { return nil }
        return documentURL
    }

    func requestOffer() async throws -> String {
        try ensureMayStart()
        try await readiness.wait()
        try ensureMayStart()

        let bootstrap = VoiceJavaScriptCommand.bootstrap.invocation
        let bootstrapResult: Any?
        do {
            bootstrapResult = try await execute(bootstrap)
        } catch is CancellationError {
            throw VoiceMediaHostError.pageUnavailable
        } catch let error as VoiceMediaHostError {
            throw error
        } catch {
            throw VoiceMediaHostError.javascript(operation: "bootstrap")
        }
        guard Self.isTrue(bootstrapResult) else {
            throw VoiceMediaHostError.javascript(operation: "bootstrap")
        }
        try ensureMayStart()

        permissionGate.arm()
        startInvoked = true
        let start = VoiceJavaScriptCommand.start(generation: generation).invocation
        let result: Any?
        do {
            result = try await execute(start)
        } catch {
            permissionGate.disarm()
            if localStopTask != nil || webView == nil || disposeRequested {
                throw VoiceMediaHostError.pageUnavailable
            }
            throw VoiceMediaHostError.javascript(operation: "start")
        }
        permissionGate.disarm()
        guard localStopTask == nil, webView != nil, !disposeRequested else {
            throw VoiceMediaHostError.staleGeneration
        }
        guard
            let offer = result as? [String: Any],
            Set(offer.keys) == ["sdp"],
            let sdp = offer["sdp"] as? String,
            !sdp.isEmpty,
            sdp.utf8.count <= Self.maximumSDPBytes
        else { throw VoiceMediaHostError.invalidOffer }
        return sdp
    }

    func applyAnswer(_ sdp: String) async throws {
        guard
            !sdp.isEmpty,
            sdp.utf8.count <= Self.maximumSDPBytes
        else { throw VoiceMediaHostError.invalidAnswer }
        try ensureActive()
        let invocation = VoiceJavaScriptCommand.applyAnswer(
            generation: generation,
            sdp: sdp
        ).invocation
        do {
            _ = try await execute(invocation)
        } catch {
            if localStopTask != nil || webView == nil || disposeRequested {
                throw VoiceMediaHostError.staleGeneration
            }
            throw VoiceMediaHostError.javascript(operation: "applyAnswer")
        }
        try ensureActive()
    }

    func setMuted(_ muted: Bool) async throws {
        try ensureActive()
        let invocation = VoiceJavaScriptCommand.setMuted(
            generation: generation,
            muted: muted
        ).invocation
        do {
            _ = try await execute(invocation)
        } catch {
            if localStopTask != nil || webView == nil || disposeRequested {
                throw VoiceMediaHostError.staleGeneration
            }
            throw VoiceMediaHostError.javascript(operation: "setMuted")
        }
        try ensureActive()
    }

    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        if let localStopTask { return localStopTask }

        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        cancelPendingOperations(with: .pageUnavailable)
        let requiresScriptAcknowledgement = startInvoked && webView != nil
        let task: Task<Result<Void, VoiceMediaHostError>, Never> = Task {
            @MainActor [weak self] in
            guard let self else {
                return Result.failure(.resourceUnavailable)
            }
            return await self.performLocalRelease(
                requiresScriptAcknowledgement: requiresScriptAcknowledgement
            )
        }
        localStopTask = task
        return task
    }

    func closeTransport() -> Task<Void, Never> {
        if let closeTask { return closeTask }
        guard startInvoked, webView != nil else {
            let task = Task<Void, Never> {}
            closeTask = task
            return task
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let invocation = VoiceJavaScriptCommand.closeTransport(
                generation: self.generation
            ).invocation
            let operation = self.begin(invocation)
            let deadline = Task { @MainActor [sleep = self.sleep, cleanupTimeout = self.cleanupTimeout, weak operation] in
                try? await sleep(cleanupTimeout)
                guard !Task.isCancelled else { return }
                operation?.settle(
                    .failure(
                        VoiceMediaHostError.javascript(
                            operation: "closeTransport"
                        )
                    )
                )
            }
            _ = try? await operation.value()
            deadline.cancel()
            self.pendingOperations.removeValue(
                forKey: ObjectIdentifier(operation)
            )
            if self.disposeRequested {
                self.finishDisposal()
            }
        }
        closeTask = task
        return task
    }

    func dispose() {
        guard !disposeRequested else { return }
        disposeRequested = true
        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        let close = closeTransport()
        if !startInvoked || webView == nil {
            finishDisposal()
            return
        }
        disposeTask = Task { @MainActor [weak self] in
            await close.value
            self?.finishDisposal()
        }
    }

    private func performLocalRelease(
        requiresScriptAcknowledgement: Bool
    ) async -> Result<Void, VoiceMediaHostError> {
        guard webView != nil else { return .success(()) }
        let attempt = VoiceLocalReleaseAttempt(
            operations: operations,
            requiresScriptAcknowledgement: requiresScriptAcknowledgement
        )
        localReleaseAttempt = attempt

        Task { @MainActor [weak operations, weak attempt] in
            guard let operations, let attempt else { return }
            await operations.setMicrophoneCaptureState(.none)
            attempt.nativeMutationFinished()
        }

        if requiresScriptAcknowledgement {
            let invocation = VoiceJavaScriptCommand.stopMedia(
                generation: generation
            ).invocation
            Task { @MainActor [weak self, weak attempt] in
                guard let self, let attempt else { return }
                do {
                    _ = try await self.execute(invocation)
                    attempt.scriptAcknowledged()
                } catch {
                    attempt.scriptFailed()
                }
            }
        } else {
            attempt.scriptAcknowledged()
        }

        let deadline = Task { @MainActor [sleep, cleanupTimeout, weak attempt] in
            try? await sleep(cleanupTimeout)
            guard !Task.isCancelled else { return }
            attempt?.deadlineReached()
        }
        let result = await attempt.value()
        deadline.cancel()
        localReleaseAttempt = nil
        if case .failure = result {
            forceDestroyWebView()
        }
        return result
    }

    private func execute(
        _ invocation: VoiceJavaScriptInvocation
    ) async throws -> Any? {
        guard webView != nil else {
            throw VoiceMediaHostError.pageUnavailable
        }
        let operation = begin(invocation)
        defer {
            pendingOperations.removeValue(
                forKey: ObjectIdentifier(operation)
            )
        }
        return try await operation.value()
    }

    private func begin(
        _ invocation: VoiceJavaScriptInvocation
    ) -> VoicePendingOperation {
        let operation = VoicePendingOperation()
        pendingOperations[ObjectIdentifier(operation)] = operation
        Task { @MainActor [weak operations, weak operation] in
            guard let operation else { return }
            guard let operations else {
                operation.settle(
                    .failure(VoiceMediaHostError.pageUnavailable)
                )
                return
            }
            do {
                let value = try await operations.callAsyncJavaScript(
                    invocation.body,
                    arguments: invocation.arguments,
                    in: nil,
                    contentWorld: .page
                )
                operation.settle(.success(value))
            } catch {
                operation.settle(.failure(error))
            }
        }
        return operation
    }

    private func cancelPendingOperations(with error: VoiceMediaHostError) {
        for operation in pendingOperations.values {
            operation.settle(.failure(error))
        }
        pendingOperations.removeAll()
    }

    private func ensureMayStart() throws {
        guard
            !startInvoked,
            localStopTask == nil,
            !disposeRequested,
            webView != nil
        else { throw VoiceMediaHostError.staleGeneration }
    }

    private func ensureActive() throws {
        guard
            startInvoked,
            localStopTask == nil,
            !disposeRequested,
            webView != nil
        else { throw VoiceMediaHostError.staleGeneration }
    }

    private func finishDisposal() {
        disposeTask?.cancel()
        disposeTask = nil
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
        eventHandler = nil
    }

    private func forceDestroyWebView() {
        guard webView != nil else { return }
        localReleaseAttempt?.contentProcessReleased()
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
    }

    private func finishWebViewTeardown() {
        guard let webView else {
            return
        }
        self.webView = nil
        currentNavigation = nil
        navigationAuthorizationAvailable = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.handlerName,
            contentWorld: .page
        )
        scriptMessageHandler?.owner = nil
        scriptMessageHandler = nil
        mount?.unmountVoiceMediaView(webView)
    }

    func receive(
        _ message: WKScriptMessage,
        generation callbackGeneration: UInt64
    ) {
        guard
            localStopTask == nil,
            webView != nil,
            !disposeRequested,
            callbackGeneration == generation,
            message.webView === webView,
            message.name == Self.handlerName,
            message.frameInfo.isMainFrame,
            message.world === WKContentWorld.page,
            message.frameInfo.request.url?.standardizedFileURL == documentURL
        else { return }
        switch VoiceBridgeMessageDecoder.decode(
            message.body,
            currentGeneration: generation
        ) {
        case let .event(event):
            eventHandler?(event)
        case .stale, .invalid, .oversized:
            break
        }
    }

    private static func configureSurface(_ webView: WKWebView) {
        webView.underPageBackgroundColor = .clear
        webView.wantsLayer = true
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        webView.layer?.isOpaque = false
        webView.setAccessibilityElement(false)
        webView.setAccessibilityChildren([])
    }

    private static func isTrue(_ value: Any?) -> Bool {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }
}

extension VoiceWebViewHost: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationActionPolicy
        ) -> Void
    ) {
        let isExpectedInitialDocument =
            self.webView === webView
            && navigationAuthorizationAvailable
            && navigationAction.targetFrame?.isMainFrame == true
            && navigationAction.request.url?.standardizedFileURL == documentURL
        navigationAuthorizationAvailable = false
        decisionHandler(isExpectedInitialDocument ? .allow : .cancel)
        if !isExpectedInitialDocument {
            readiness.fail(VoiceMediaHostError.pageUnavailable)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationResponsePolicy
        ) -> Void
    ) {
        let allowed =
            self.webView === webView
            && navigationResponse.isForMainFrame
            && navigationResponse.canShowMIMEType
            && navigationResponse.response.url?.standardizedFileURL
                == documentURL
        decisionHandler(allowed ? .allow : .cancel)
        if !allowed {
            readiness.fail(VoiceMediaHostError.pageUnavailable)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        guard
            self.webView === webView,
            navigation === currentNavigation,
            webView.url?.standardizedFileURL == documentURL,
            !disposeRequested
        else { return }
        readiness.succeed()
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(webView, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(webView, navigation: navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        eventHandler?(.contentProcessTerminated(generation: generation))
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        localReleaseAttempt?.contentProcessReleased()
        forceDestroyWebView()
    }

    private func handleNavigationFailure(
        _ webView: WKWebView,
        navigation: WKNavigation?
    ) {
        guard
            self.webView === webView,
            navigation === currentNavigation
        else { return }
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        permissionGate.disarm()
        forceDestroyWebView()
    }
}

extension VoiceWebViewHost: WKUIDelegate {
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
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (
            WKPermissionDecision
        ) -> Void
    ) {
        decisionHandler(
            permissionGate.consumeDecision(
                isCurrentWebView: self.webView === webView,
                isMainFrame: frame.isMainFrame,
                frameURL: frame.request.url,
                originProtocol: origin.protocol,
                captureType: type
            )
        )
    }
}

@MainActor
private final class VoiceMediaWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var acceptsFirstResponder: Bool {
        false
    }
}

@MainActor
private final class VoiceWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: VoiceWebViewHost?
    let generation: UInt64

    init(generation: UInt64) {
        self.generation = generation
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        owner?.receive(message, generation: generation)
    }
}

@MainActor
private final class VoicePendingOperation {
    private enum Outcome: @unchecked Sendable {
        case value(Any?)
        case failure(any Error)
    }

    private var continuation: CheckedContinuation<Outcome, Never>?
    private var outcome: Outcome?

    func value() async throws -> Any? {
        if let outcome {
            return try value(from: outcome)
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.settle(.failure(CancellationError()))
            }
        }
        return try value(from: outcome)
    }

    func settle(_ result: Result<Any?, any Error>) {
        guard outcome == nil else { return }
        let outcome: Outcome
        switch result {
        case let .success(value):
            outcome = .value(value)
        case let .failure(error):
            outcome = .failure(error)
        }
        self.outcome = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    private func value(from outcome: Outcome) throws -> Any? {
        switch outcome {
        case let .value(value):
            return value
        case let .failure(error):
            throw error
        }
    }
}

@MainActor
private final class VoicePageReadiness {
    private enum State {
        case pending
        case ready
        case failed(VoiceMediaHostError)
    }

    private var state = State.pending
    private var continuation: CheckedContinuation<Void, any Error>?

    func wait() async throws {
        switch state {
        case .ready:
            return
        case let .failed(error):
            throw error
        case .pending:
            break
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                switch state {
                case .ready:
                    continuation.resume()
                case let .failed(error):
                    continuation.resume(throwing: error)
                case .pending:
                    guard self.continuation == nil else {
                        continuation.resume(
                            throwing: VoiceMediaHostError.staleGeneration
                        )
                        return
                    }
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    func succeed() {
        settle(.ready)
    }

    func fail(_ error: VoiceMediaHostError) {
        settle(.failed(error))
    }

    private func settle(_ state: State) {
        guard case .pending = self.state else { return }
        self.state = state
        let continuation = self.continuation
        self.continuation = nil
        switch state {
        case .ready:
            continuation?.resume()
        case let .failed(error):
            continuation?.resume(throwing: error)
        case .pending:
            break
        }
    }

    private func cancel() {
        continuation?.resume(
            throwing: CancellationError()
        )
        continuation = nil
    }
}

@MainActor
private final class VoiceLocalReleaseAttempt {
    private weak var operations: (any VoiceWebViewOperating)?
    private let requiresScriptAcknowledgement: Bool
    private var nativeFinished = false
    private var scriptFinished = false
    private var processReleased = false
    private var result: Result<Void, VoiceMediaHostError>?
    private var continuation: CheckedContinuation<
        Result<Void, VoiceMediaHostError>,
        Never
    >?

    init(
        operations: any VoiceWebViewOperating,
        requiresScriptAcknowledgement: Bool
    ) {
        self.operations = operations
        self.requiresScriptAcknowledgement = requiresScriptAcknowledgement
    }

    func value() async -> Result<Void, VoiceMediaHostError> {
        if let result { return result }
        return await withCheckedContinuation {
            continuation = $0
            reevaluate()
        }
    }

    func nativeMutationFinished() {
        nativeFinished = true
        reevaluate()
    }

    func scriptAcknowledged() {
        scriptFinished = true
        reevaluate()
    }

    func scriptFailed() {
        scriptFinished = false
    }

    func contentProcessReleased() {
        processReleased = true
        settle(.success(()))
    }

    func deadlineReached() {
        reevaluate()
        if result == nil {
            settle(.failure(.captureDidNotRelease))
        }
    }

    private func reevaluate() {
        if processReleased {
            settle(.success(()))
            return
        }
        guard
            nativeFinished,
            operations?.microphoneCaptureState == WKMediaCaptureState.none,
            !requiresScriptAcknowledgement || scriptFinished
        else { return }
        settle(.success(()))
    }

    private func settle(_ result: Result<Void, VoiceMediaHostError>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(returning: result)
        continuation = nil
    }
}
