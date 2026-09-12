import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterPanelTests: XCTestCase {
    func testCoordinatorSynchronizesLoadedAndSelectedAvatarVoicePersona() throws {
        let fixture = CharacterPanelCoordinatorFixture(
            preferences: CharacterPreferences(avatar: .male)
        )
        defer { fixture.dispose() }

        XCTAssertEqual(fixture.voice.preferredPersona, .cove)

        let menu = try statusMenu(of: fixture.coordinator)
        menu.delegate?.menuNeedsUpdate?(menu)
        let characterMenu = try XCTUnwrap(
            menuItem("Character", in: menu).submenu
        )
        let avatarMenu = try XCTUnwrap(
            menuItem("Avatar", in: characterMenu).submenu
        )
        avatarMenu.performActionForItem(
            at: try XCTUnwrap(
                avatarMenu.items.firstIndex { $0.title == "Female" }
            )
        )

        XCTAssertEqual(fixture.voice.preferredPersona, .maple)
    }

    func testStatusMenuStartsEmptyAndPopulatesOnlyWhenDelegateRequestsUpdate() throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let menu = try statusMenu(of: fixture.coordinator)

        XCTAssertEqual(menu.numberOfItems, 0)

        menu.delegate?.menuNeedsUpdate?(menu)

        XCTAssertNotNil(menu.items.first { $0.title == "Open Conversation" })
        XCTAssertNil(menu.items.first { $0.title == "Stop Voice" })
    }

    func testStatusMenuRendersAndPerformsLiveVoiceActionsDirectly() async throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let menu = try statusMenu(of: fixture.coordinator)
        let remote = CharacterPanelVoiceRemote()

        XCTAssertTrue(fixture.voice.start(threadID: "task", remote: remote))
        let host = try XCTUnwrap(fixture.hosts.first)

        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(fixture.voice.state, .requestingPermission)
        XCTAssertTrue(try menuItem("Stop Voice", in: menu).isEnabled)

        host.emit(.captureStarted(generation: host.generation))
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(fixture.voice.state, .connecting)
        XCTAssertTrue(try menuItem("Stop Voice", in: menu).isEnabled)

        fixture.voice.consume(
            .started(threadID: "task", sessionID: "task", version: .v3),
            selectedThreadID: "task"
        )
        fixture.voice.consume(
            .sdp(threadID: "task", value: "answer"),
            selectedThreadID: "task"
        )
        host.emit(.peerState(generation: host.generation, state: .connected))
        await eventually {
            fixture.voice.state == .listening(muted: false)
        }

        menu.delegate?.menuNeedsUpdate?(menu)
        menu.performActionForItem(
            at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Mute" })
        )
        await eventually {
            fixture.voice.state == .listening(muted: true)
        }

        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertNotNil(menu.items.first { $0.title == "Unmute" })
        menu.performActionForItem(
            at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Stop Voice" })
        )
        XCTAssertEqual(fixture.voice.state, .stopping)

        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertFalse(try menuItem("Stop Voice", in: menu).isEnabled)

        fixture.voice.consume(
            .closed(threadID: "task", reason: .requested),
            selectedThreadID: "task"
        )
        await fixture.voice.waitForTerminalHostDisposal()
    }

    func testWorkspaceSleepAndSessionLockEndVoiceWithoutWakeRestart() async {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let notifications = NSWorkspace.shared.notificationCenter

        for endNotification in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            XCTAssertTrue(
                fixture.voice.start(
                    threadID: "task",
                    remote: CharacterPanelVoiceRemote()
                )
            )
            notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
            XCTAssertEqual(fixture.voice.state, .requestingPermission)

            notifications.post(name: endNotification, object: nil)
            XCTAssertEqual(fixture.voice.state, .stopping)
            await fixture.voice.waitForTerminalHostDisposal()
            XCTAssertEqual(fixture.voice.state, .idle)
        }
    }

    func testAccessibilityDisplayOptionsRefreshesOnlyWhenPostedToWorkspaceCenter() throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let adapter = try stateAdapter(of: fixture.coordinator)
        let systemReducedMotion =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let snapshot = try XCTUnwrap(adapter.snapshot)
        let poisonedConfiguration = CharacterSnapshotConfiguration(
            reducedMotion: !systemReducedMotion,
            renderPolicy: snapshot.renderPolicy,
            avatar: snapshot.avatar,
            scale: snapshot.scale,
            dancing: snapshot.dancing
        )

        adapter.update(
            presentation: fixture.session.presentationState,
            liveAssistantSpeaking: fixture.voice.presentation.assistantIsSpeaking,
            configuration: poisonedConfiguration
        )
        XCTAssertEqual(adapter.snapshot?.reducedMotion, !systemReducedMotion)

        NotificationCenter.default.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertEqual(adapter.snapshot?.reducedMotion, !systemReducedMotion)

        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertEqual(adapter.snapshot?.reducedMotion, systemReducedMotion)
    }

    func testCoordinatorMediaMountSurvivesConversationActivation() async throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        XCTAssertTrue(
            fixture.voice.start(
                threadID: "task",
                remote: CharacterPanelVoiceRemote()
            )
        )
        let host = try XCTUnwrap(fixture.hosts.first)
        let mountedSuperview = try XCTUnwrap(host.mediaView.superview)
        XCTAssertTrue(host.mediaView.window is CharacterPanel)

        fixture.coordinator.characterInteractionOverlayDidRequestConversation(
            CharacterInteractionOverlay(frame: .zero)
        )
        XCTAssertTrue(host.mediaView.superview === mountedSuperview)
        XCTAssertTrue(host.mediaView.window is CharacterPanel)

        fixture.voice.end(reason: .user)
        await fixture.voice.waitForTerminalHostDisposal()
    }

    func testVoiceMediaMountIsOnePointTransparentInertAndBelowRenderer() throws {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()

        panel.mountVoiceMediaView(mediaView)
        panel.contentView?.layoutSubtreeIfNeeded()

        let contentView = try XCTUnwrap(panel.contentView)
        XCTAssertTrue(mediaView.superview === contentView)
        XCTAssertEqual(mediaView.frame.size, NSSize(width: 1, height: 1))
        XCTAssertEqual(mediaView.alphaValue, 0)
        XCTAssertTrue(mediaView.isAccessibilityHidden())
        XCTAssertLessThan(
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === mediaView }),
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === panel.rendererView })
        )
        XCTAssertTrue(
            contentView.hitTest(NSPoint(x: contentView.bounds.maxX - 0.5, y: 0.5))
                === panel.rendererView
        )

        let constraints = contentView.constraints + mediaView.constraints
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .width
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .height
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .trailing
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .trailing
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .bottom
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .bottom
        })
    }

    func testVoiceMediaMountSurvivesRendererReplacementAndPanelVisibilityChanges() {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.installRendererView(NSView())
        panel.orderOut(nil)
        panel.orderFrontRegardless()

        XCTAssertTrue(mediaView.superview === panel.contentView)
        XCTAssertTrue(panel.contentView?.subviews.contains { $0 === mediaView } == true)
    }

    func testSecondMountReplacesFirstByIdentityAndUnmountIsIdempotent() {
        let panel = makePanel()
        defer { panel.close() }
        let first = NSView()
        let second = NSView()

        panel.mountVoiceMediaView(first)
        panel.mountVoiceMediaView(second)

        XCTAssertNil(first.superview)
        XCTAssertTrue(second.superview === panel.contentView)

        panel.unmountVoiceMediaView(first)
        XCTAssertTrue(second.superview === panel.contentView)
        panel.unmountVoiceMediaView(second)
        panel.unmountVoiceMediaView(second)
        XCTAssertNil(second.superview)
    }

    func testPanelTeardownRemovesMountedMediaView() {
        let panel = makePanel()
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.close()

        XCTAssertNil(mediaView.superview)
    }

    private func makePanel() -> CharacterPanel {
        CharacterPanel(
            frame: NSRect(x: 0, y: 0, width: 120, height: 120),
            rendererView: NSView()
        )
    }

    private func statusMenu(of coordinator: CharacterCoordinator) throws -> NSMenu {
        let statusItem = try XCTUnwrap(
            Mirror(reflecting: coordinator).children.first {
                $0.label == "statusItem"
            }?.value as? NSStatusItem
        )
        return try XCTUnwrap(statusItem.menu)
    }

    private func stateAdapter(
        of coordinator: CharacterCoordinator
    ) throws -> CharacterStateAdapter {
        try XCTUnwrap(
            Mirror(reflecting: coordinator).children.first {
                $0.label == "stateAdapter"
            }?.value as? CharacterStateAdapter
        )
    }

    private func menuItem(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title })
    }

    private func eventually(
        attempts: Int = 200,
        _ condition: () -> Bool
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Condition did not become true")
    }
}

@MainActor
private final class CharacterPanelCoordinatorFixture {
    let recorder = CharacterPanelVoiceHostRecorder()
    let voice: LiveVoiceCoordinator
    let session: PetSession
    let attentionPanelController: AttentionPanelController
    let coordinator: CharacterCoordinator
    private var disposed = false

    var hosts: [CharacterPanelVoiceHost] {
        recorder.hosts
    }

    init(preferences: CharacterPreferences = CharacterPreferences()) {
        let recorder = recorder
        voice = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = CharacterPanelVoiceHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler
                )
                recorder.hosts.append(host)
                return host
            }
        )
        voice.connectionDidReset(availability: .available)
        session = PetSession(
            serviceFactory: { fatalError("Unused service factory") },
            preferencesStore: CharacterPanelPetPreferencesStore(),
            liveVoice: voice
        )
        attentionPanelController = AttentionPanelController(session: session)
        coordinator = CharacterCoordinator(
            session: session,
            attentionPanelController: attentionPanelController,
            preferencesStore: CharacterPanelPreferencesStore(
                preferences: preferences
            ),
            legacyPositionStore: CharacterPanelLegacyPositionStore(),
            bundle: Bundle(for: CharacterPanelTests.self)
        )
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        coordinator.dispose()
        attentionPanelController.panel.orderOut(nil)
    }
}

@MainActor
private final class CharacterPanelVoiceHostRecorder {
    var hosts: [CharacterPanelVoiceHost] = []
}

private final class CharacterPanelPetPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences = PetPreferences()

    func load() -> PetPreferences {
        preferences
    }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}

private final class CharacterPanelPreferencesStore: CharacterPreferencesStoring {
    private let preferences: CharacterPreferences

    init(preferences: CharacterPreferences = CharacterPreferences()) {
        self.preferences = preferences
    }

    func load() -> CharacterPreferences {
        preferences
    }

    func save(_: CharacterPreferences) -> Bool {
        true
    }
}

private final class CharacterPanelLegacyPositionStore: CharacterLegacyPositionStoring {
    func loadOrigin() -> NSPoint? {
        nil
    }

    func clearOrigin() {}
}

private struct CharacterPanelVoiceRemote: LiveVoiceRemoteServing {
    func openRealtime(
        threadID _: String,
        offerSDP _: String,
        voice _: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        CharacterPanelVoiceRemoteSession()
    }
}

private struct CharacterPanelVoiceRemoteSession:
    LiveVoiceRemoteSession
{
    func waitUntilStarted() async throws {}
    func admitStop() async throws {}
}

@MainActor
private final class CharacterPanelVoiceHost: VoiceMediaHosting {
    let generation: UInt64
    let mediaView = NSView()
    private weak var mount: (any VoiceMediaViewMounting)?
    private let eventHandler: VoiceWebViewHost.EventHandler

    init(
        generation: UInt64,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) {
        self.generation = generation
        self.mount = mount
        self.eventHandler = eventHandler
        mount.mountVoiceMediaView(mediaView)
    }

    func requestOffer() async throws -> String {
        "offer"
    }

    func applyAnswer(_: String) async throws {}
    func setMuted(_: Bool) async throws {}

    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        Task { .success(()) }
    }

    func closeTransport() -> Task<Void, Never> {
        Task {}
    }

    func dispose() {
        mount?.unmountVoiceMediaView(mediaView)
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }
}
