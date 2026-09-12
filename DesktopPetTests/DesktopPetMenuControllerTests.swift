import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class DesktopPetMenuControllerTests: XCTestCase {
    func testRootUsesConversationOrAttentionAndConditionalReconnect() throws {
        let current = SnapshotBox(Self.snapshot())
        let controller = DesktopPetMenuController(
            snapshotProvider: { current.value },
            commandHandler: { _ in }
        )

        controller.menuNeedsUpdate(controller.menu)
        XCTAssertNotNil(controller.menu.items.first { $0.title == "Open Conversation" })
        XCTAssertNil(controller.menu.items.first { $0.title == "Reconnect" })

        current.value = Self.snapshot(
            pendingRequestCount: 2,
            reconnectVisible: true,
            reconnectEnabled: false
        )
        controller.menuNeedsUpdate(controller.menu)

        XCTAssertNotNil(controller.menu.items.first {
            $0.title == "Attention Required (2)…"
        })
        XCTAssertFalse(try item("Reconnect", in: controller.menu).isEnabled)
    }

    func testDancingKeepsRequestedCheckButDisablesUnderReducedMotion() throws {
        let state = DesktopPetMenuSnapshot.CharacterSection(
            avatar: .male,
            scale: .large,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: false,
            dancing: true,
            effectiveReducedMotion: true,
            canRetry: true
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(character: state) },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let character = try submenu("Character", in: controller.menu)
        XCTAssertEqual(try item("Dancing", in: character).state, .on)
        XCTAssertFalse(try item("Dancing", in: character).isEnabled)
        XCTAssertNotNil(character.items.first { $0.title == "Retry Character" })
    }

    func testActionItemsEmitTypedCommands() throws {
        var commands: [DesktopPetMenuCommand] = []
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot() },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        let task = try submenu("Task", in: controller.menu)
        let recent = try submenu("Recent Tasks", in: task)
        let model = try submenu("Model", in: task)
        let reviewer = try submenu("Approval Reviewer", in: task)

        let cases: [(NSMenuItem, DesktopPetMenuCommand)] = [
            (try item("Open Conversation", in: controller.menu), .openConversation),
            (try item("Choose Folder…", in: task), .chooseFolder),
            (try item("Recent task", in: recent), .resumeRecentThread(id: "thread-1")),
            (try item("New Task", in: task), .newTask),
            (try item("Codex Default", in: model), .selectModel(nil)),
            (try item("Ask me", in: reviewer), .selectReviewer(.user)),
            (
                try item("Keep Latest Reply Visible", in: task),
                .setKeepsLatestReplyVisible(false)
            ),
            (
                try item("Copy Diagnostics", in: try submenu("Status", in: controller.menu)),
                .copyDiagnostics
            ),
            (try item("Quit", in: controller.menu), .quit),
        ]

        for (menuItem, expected) in cases {
            commands.removeAll()
            XCTAssertTrue(
                NSApp.sendAction(
                    try XCTUnwrap(menuItem.action),
                    to: menuItem.target,
                    from: menuItem
                )
            )
            XCTAssertEqual(commands, [expected])
        }
    }

    func testAttentionAndReconnectEmitTheirDistinctCommands() throws {
        var commands: [DesktopPetMenuCommand] = []
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                Self.snapshot(
                    pendingRequestCount: 1,
                    reconnectVisible: true,
                    reconnectEnabled: true
                )
            },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        for (title, expected) in [
            ("Attention Required (1)…", DesktopPetMenuCommand.showAttention),
            ("Reconnect", .reconnect),
        ] {
            commands.removeAll()
            let menuItem = try item(title, in: controller.menu)
            XCTAssertTrue(
                NSApp.sendAction(
                    try XCTUnwrap(menuItem.action),
                    to: menuItem.target,
                    from: menuItem
                )
            )
            XCTAssertEqual(commands, [expected])
        }
    }

    func testVoiceControlsUseSharedLabelsAndEmitTypedActions() throws {
        var commands: [DesktopPetMenuCommand] = []
        let controls = [
            ConversationLiveVoiceControl(
                action: .mute,
                label: "Mute",
                systemImage: "mic.slash.fill",
                isEnabled: true,
                help: "Mute your microphone."
            ),
            ConversationLiveVoiceControl(
                action: .end,
                label: "Stop Voice",
                systemImage: "stop.circle.fill",
                isEnabled: false,
                help: "Live Voice is stopping."
            ),
        ]
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(voiceControls: controls) },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        let mute = try item("Mute", in: controller.menu)
        XCTAssertTrue(
            NSApp.sendAction(
                try XCTUnwrap(mute.action),
                to: mute.target,
                from: mute
            )
        )
        XCTAssertEqual(commands, [.voice(.mute)])
        XCTAssertFalse(try item("Stop Voice", in: controller.menu).isEnabled)
    }

    func testEmptyDynamicOptionsRetainUsefulDefaultsAndExplanations() throws {
        let task = DesktopPetMenuSnapshot.TaskSection(
            chooseFolderEnabled: true,
            recentTasks: [],
            recentTasksEnabled: true,
            newTaskEnabled: true,
            models: [],
            selectedModelID: nil,
            modelSelectionEnabled: true,
            selectedReviewer: nil,
            reviewerSelectionEnabled: true,
            keepsLatestReplyVisible: false
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(task: task) },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let taskMenu = try submenu("Task", in: controller.menu)
        let recent = try submenu("Recent Tasks", in: taskMenu)
        XCTAssertEqual(recent.items.map(\.title), ["No Recent Tasks"])
        XCTAssertFalse(try item("No Recent Tasks", in: recent).isEnabled)

        let model = try submenu("Model", in: taskMenu)
        XCTAssertEqual(try item("Codex Default", in: model).state, .on)
        XCTAssertFalse(try item("No Models Available", in: model).isEnabled)
    }

    func testExplicitModelAndReviewerSelectionsMoveTheCheckmarkOffDefaults() throws {
        let task = DesktopPetMenuSnapshot.TaskSection(
            chooseFolderEnabled: true,
            recentTasks: [],
            recentTasksEnabled: true,
            newTaskEnabled: true,
            models: [
                .init(id: "gpt-5", title: "GPT-5"),
                .init(id: "gpt-5-mini", title: "GPT-5 mini"),
            ],
            selectedModelID: "gpt-5-mini",
            modelSelectionEnabled: true,
            selectedReviewer: .autoReview,
            reviewerSelectionEnabled: true,
            keepsLatestReplyVisible: true
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(task: task) },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let taskMenu = try submenu("Task", in: controller.menu)
        let model = try submenu("Model", in: taskMenu)
        XCTAssertEqual(try item("Codex Default", in: model).state, .off)
        XCTAssertEqual(try item("GPT-5", in: model).state, .off)
        XCTAssertEqual(try item("GPT-5 mini", in: model).state, .on)

        let reviewer = try submenu("Approval Reviewer", in: taskMenu)
        XCTAssertEqual(try item("Codex Default", in: reviewer).state, .off)
        XCTAssertEqual(try item("Ask me", in: reviewer).state, .off)
        XCTAssertEqual(try item("Auto-review", in: reviewer).state, .on)
    }

    func testDisabledTaskFlagsAffectOnlyTheirSpecifiedControls() throws {
        let task = DesktopPetMenuSnapshot.TaskSection(
            chooseFolderEnabled: false,
            recentTasks: [.init(id: "thread-1", title: "Recent task")],
            recentTasksEnabled: false,
            newTaskEnabled: false,
            models: [.init(id: "gpt-5", title: "GPT-5")],
            selectedModelID: nil,
            modelSelectionEnabled: false,
            selectedReviewer: nil,
            reviewerSelectionEnabled: false,
            keepsLatestReplyVisible: true
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(task: task) },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let taskMenu = try submenu("Task", in: controller.menu)
        XCTAssertFalse(try item("Choose Folder…", in: taskMenu).isEnabled)
        XCTAssertFalse(try item("Recent task", in: try submenu("Recent Tasks", in: taskMenu)).isEnabled)
        XCTAssertFalse(try item("New Task", in: taskMenu).isEnabled)
        XCTAssertFalse(try item("Codex Default", in: try submenu("Model", in: taskMenu)).isEnabled)
        XCTAssertFalse(try item("Ask me", in: try submenu("Approval Reviewer", in: taskMenu)).isEnabled)

        XCTAssertTrue(try item("Keep Latest Reply Visible", in: taskMenu).isEnabled)
        XCTAssertTrue(try item("Open Conversation", in: controller.menu).isEnabled)
        XCTAssertTrue(
            try item(
                "Click Through",
                in: try submenu("Character", in: controller.menu)
            ).isEnabled
        )
        XCTAssertTrue(
            try item(
                "Copy Diagnostics",
                in: try submenu("Status", in: controller.menu)
            ).isEnabled
        )
    }

    func testAvatarAndSizeHaveExactlyOneSelectedOption() throws {
        let character = DesktopPetMenuSnapshot.CharacterSection(
            avatar: .male,
            scale: .small,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            dancing: false,
            effectiveReducedMotion: false,
            canRetry: false
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(character: character) },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let characterMenu = try submenu("Character", in: controller.menu)
        let avatar = try submenu("Avatar", in: characterMenu)
        XCTAssertEqual(avatar.items.filter { $0.state == .on }.map(\.title), ["Male"])

        let size = try submenu("Size", in: characterMenu)
        XCTAssertEqual(size.items.filter { $0.state == .on }.map(\.title), ["Small"])
    }

    func testBooleanSettingsMirrorSnapshotAndEmitInverseValues() throws {
        var commands: [DesktopPetMenuCommand] = []
        let character = DesktopPetMenuSnapshot.CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: true,
            pausedAnimations: false,
            forceReducedMotion: true,
            dancing: false,
            effectiveReducedMotion: false,
            canRetry: false
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                Self.snapshot(
                    task: .init(
                        chooseFolderEnabled: true,
                        recentTasks: [],
                        recentTasksEnabled: true,
                        newTaskEnabled: true,
                        models: [],
                        selectedModelID: nil,
                        modelSelectionEnabled: true,
                        selectedReviewer: nil,
                        reviewerSelectionEnabled: true,
                        keepsLatestReplyVisible: false
                    ),
                    character: character
                )
            },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        let task = try submenu("Task", in: controller.menu)
        let characterMenu = try submenu("Character", in: controller.menu)
        let cases: [(NSMenuItem, NSControl.StateValue, DesktopPetMenuCommand)] = [
            (
                try item("Keep Latest Reply Visible", in: task),
                .off,
                .setKeepsLatestReplyVisible(true)
            ),
            (try item("Click Through", in: characterMenu), .on, .setClickThrough(false)),
            (
                try item("Pause Animations", in: characterMenu),
                .off,
                .setPausedAnimations(true)
            ),
            (try item("Reduce Motion", in: characterMenu), .on, .setReducedMotion(false)),
            (try item("Dancing", in: characterMenu), .off, .setDancing(true)),
        ]

        for (menuItem, expectedState, expectedCommand) in cases {
            XCTAssertEqual(menuItem.state, expectedState)
            commands.removeAll()
            XCTAssertTrue(
                NSApp.sendAction(
                    try XCTUnwrap(menuItem.action),
                    to: menuItem.target,
                    from: menuItem
                )
            )
            XCTAssertEqual(commands, [expectedCommand])
        }
    }

    func testCharacterSelectionsAndActionsEmitTypedCommands() throws {
        var commands: [DesktopPetMenuCommand] = []
        let character = DesktopPetMenuSnapshot.CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            dancing: false,
            effectiveReducedMotion: false,
            canRetry: true
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot(character: character) },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        let characterMenu = try submenu("Character", in: controller.menu)
        let cases: [(NSMenuItem, DesktopPetMenuCommand)] = [
            (
                try item("Male", in: try submenu("Avatar", in: characterMenu)),
                .selectAvatar(.male)
            ),
            (
                try item("Large", in: try submenu("Size", in: characterMenu)),
                .selectScale(.large)
            ),
            (try item("Reset Position", in: characterMenu), .resetPosition),
            (try item("Retry Character", in: characterMenu), .retryCharacter),
        ]

        for (menuItem, expected) in cases {
            commands.removeAll()
            XCTAssertTrue(
                NSApp.sendAction(
                    try XCTUnwrap(menuItem.action),
                    to: menuItem.target,
                    from: menuItem
                )
            )
            XCTAssertEqual(commands, [expected])
        }
    }

    func testRetryExistsOnlyWhenSnapshotAllowsIt() throws {
        let current = SnapshotBox(Self.snapshot())
        let controller = DesktopPetMenuController(
            snapshotProvider: { current.value },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)
        XCTAssertNil(
            try submenu("Character", in: controller.menu)
                .items.first { $0.title == "Retry Character" }
        )

        current.value = Self.snapshot(
            character: .init(
                avatar: .female,
                scale: .medium,
                clickThrough: false,
                pausedAnimations: false,
                forceReducedMotion: false,
                dancing: false,
                effectiveReducedMotion: false,
                canRetry: true
            )
        )
        controller.menuNeedsUpdate(controller.menu)
        XCTAssertNotNil(
            try submenu("Character", in: controller.menu)
                .items.first { $0.title == "Retry Character" }
        )
    }

    func testDisabledActionDoesNotDispatchEvenWhenInvokedDirectly() throws {
        var commands: [DesktopPetMenuCommand] = []
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                Self.snapshot(reconnectVisible: true, reconnectEnabled: false)
            },
            commandHandler: { commands.append($0) }
        )
        controller.menuNeedsUpdate(controller.menu)

        let reconnect = try item("Reconnect", in: controller.menu)
        XCTAssertTrue(
            NSApp.sendAction(
                try XCTUnwrap(reconnect.action),
                to: reconnect.target,
                from: reconnect
            )
        )
        XCTAssertEqual(commands, [])
    }

    func testStatusRowsAreDisabledAndCopyDiagnosticsRemainsEnabled() throws {
        let controller = DesktopPetMenuController(
            snapshotProvider: { Self.snapshot() },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let status = try submenu("Status", in: controller.menu)
        XCTAssertEqual(
            status.items.filter { !$0.isSeparatorItem }.map(\.title),
            [
                "Connection: Connected",
                "Codex: v0.144.4",
                "Workspace: /tmp/project",
                "Model: gpt-5",
                "Sandbox: workspace-write",
                "Approval: on-request",
                "Reviewer: Auto-review",
                "Copy Diagnostics",
            ]
        )
        for informationItem in status.items.prefix(7) {
            XCTAssertFalse(informationItem.isEnabled)
            XCTAssertNil(informationItem.action)
        }
        XCTAssertTrue(try item("Copy Diagnostics", in: status).isEnabled)
        XCTAssertFalse(status.autoenablesItems)
        XCTAssertFalse(controller.menu.autoenablesItems)
    }

    func testInitializationDefersSnapshotAndItemsUntilMenuNeedsUpdate() {
        let current = SnapshotBox(Self.snapshot(pendingRequestCount: 1))
        let original = current.value
        var providerCallCount = 0
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                providerCallCount += 1
                return current.value
            },
            commandHandler: { _ in }
        )

        XCTAssertEqual(providerCallCount, 0)
        XCTAssertTrue(controller.menu.items.isEmpty)
        XCTAssertEqual(current.value, original)

        current.value = Self.snapshot(pendingRequestCount: 3)
        XCTAssertEqual(providerCallCount, 0)
        controller.menuNeedsUpdate(controller.menu)

        XCTAssertEqual(providerCallCount, 1)
        XCTAssertNotNil(controller.menu.items.first {
            $0.title == "Attention Required (3)…"
        })
        XCTAssertEqual(current.value, Self.snapshot(pendingRequestCount: 3))
    }

    func testMissingSnapshotClearsStaleMenuItems() {
        let current = SnapshotBox(Self.snapshot())
        let controller = DesktopPetMenuController(
            snapshotProvider: { current.value },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)
        XCTAssertFalse(controller.menu.items.isEmpty)

        current.value = nil
        controller.menuNeedsUpdate(controller.menu)

        XCTAssertTrue(controller.menu.items.isEmpty)
    }

    func testDynamicMenuTextIsSingleLineAndBounded() {
        let value = String(repeating: "a", count: 100) + "\nsecret\u{0000}"
        let display = DesktopPetMenuText.display(value, fallback: "Fallback")

        XCTAssertEqual(display.count, DesktopPetMenuText.maximumDisplayLength)
        XCTAssertFalse(display.contains("\n"))
        XCTAssertFalse(display.unicodeScalars.contains("\u{0000}"))
        XCTAssertTrue(display.hasSuffix("…"))
    }

    func testDynamicTitlesAndStatusRowsAreSanitizedBeforeDisplay() throws {
        let longTitle = String(repeating: "t", count: 100) + "\nprivate"
        let task = DesktopPetMenuSnapshot.TaskSection(
            chooseFolderEnabled: true,
            recentTasks: [.init(id: "thread-1", title: longTitle)],
            recentTasksEnabled: true,
            newTaskEnabled: true,
            models: [.init(id: "gpt-5", title: "Model\nName")],
            selectedModelID: nil,
            modelSelectionEnabled: true,
            selectedReviewer: nil,
            reviewerSelectionEnabled: true,
            keepsLatestReplyVisible: true
        )
        let diagnostics = DesktopPetMenuSnapshot.Diagnostics(
            connection: "Connected",
            codexVersion: nil,
            codexHome: nil,
            workspace: "/tmp/" + String(repeating: "long/", count: 30),
            effectiveModel: "gpt-5",
            sandbox: nil,
            approvalPolicy: nil,
            effectiveReviewer: nil,
            connectionWarning: nil,
            discoveryWarning: nil,
            error: nil
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                DesktopPetMenuSnapshot(
                    pendingRequestCount: 0,
                    reconnectVisible: false,
                    reconnectEnabled: false,
                    voiceControls: [],
                    task: task,
                    character: Self.snapshot().character,
                    diagnostics: diagnostics
                )
            },
            commandHandler: { _ in }
        )
        controller.menuNeedsUpdate(controller.menu)

        let taskMenu = try submenu("Task", in: controller.menu)
        let displayedRecent = try XCTUnwrap(try submenu("Recent Tasks", in: taskMenu).items.first)
        XCTAssertEqual(displayedRecent.title.count, 80)
        XCTAssertTrue(displayedRecent.title.hasSuffix("…"))
        XCTAssertFalse(displayedRecent.title.contains("\n"))
        XCTAssertEqual(
            try submenu("Model", in: taskMenu).items.map(\.title),
            ["Codex Default", "Model Name"]
        )

        let status = try submenu("Status", in: controller.menu)
        XCTAssertTrue(status.items.allSatisfy { $0.isSeparatorItem || $0.title.count <= 80 })
        XCTAssertNotNil(status.items.first { $0.title == "Codex: —" })
        XCTAssertNotNil(status.items.first { $0.title == "Sandbox: —" })
        XCTAssertNotNil(status.items.first { $0.title == "Approval: —" })
        XCTAssertNotNil(status.items.first { $0.title == "Reviewer: Codex Default" })
    }

    func testDiagnosticsTextUsesStableCompleteOrderingAndOmitsMissingValues() {
        let diagnostics = DesktopPetMenuSnapshot.Diagnostics(
            connection: "Connected",
            codexVersion: "0.144.4",
            codexHome: "/Users/pet/" + String(repeating: "long/", count: 20),
            workspace: "/tmp/project",
            effectiveModel: "gpt-5",
            sandbox: "workspace-write",
            approvalPolicy: "on-request",
            effectiveReviewer: "Auto-review",
            connectionWarning: "Version warning",
            discoveryWarning: nil,
            error: "Line one\nLine two"
        )

        XCTAssertEqual(
            diagnostics.text,
            """
            Connection: Connected
            Codex Version: 0.144.4
            Codex Home: /Users/pet/\(String(repeating: "long/", count: 20))
            Workspace: /tmp/project
            Model: gpt-5
            Sandbox: workspace-write
            Approval: on-request
            Reviewer: Auto-review
            Connection Warning: Codex version compatibility is unverified.
            Error: A Codex operation failed.
            """
        )
    }

    func testDiagnosticsBoundaryExcludesRawWarningsAndErrorsFromStatusAndCopiedText() throws {
        let connectionSentinel = "RAW_CONNECTION_CREDENTIAL=connection-secret"
        let discoverySentinel = "RAW_DISCOVERY_RESPONSE=private-response"
        let errorSentinel = "RAW_STDERR_TOOL=rm -rf /private/workspace"
        let diagnostics = DesktopPetMenuSnapshot.Diagnostics(
            connection: "Disconnected",
            codexVersion: "0.144.4",
            codexHome: "/Users/pet/.codex",
            workspace: "/tmp/project",
            effectiveModel: "gpt-5",
            sandbox: "workspace-write",
            approvalPolicy: "on-request",
            effectiveReviewer: "Auto-review",
            connectionWarning: connectionSentinel,
            discoveryWarning: discoverySentinel,
            error: errorSentinel
        )
        let controller = DesktopPetMenuController(
            snapshotProvider: {
                DesktopPetMenuSnapshot(
                    pendingRequestCount: 0,
                    reconnectVisible: true,
                    reconnectEnabled: true,
                    voiceControls: [],
                    task: Self.snapshot().task,
                    character: Self.snapshot().character,
                    diagnostics: diagnostics
                )
            },
            commandHandler: { _ in }
        )

        controller.menuNeedsUpdate(controller.menu)

        let visibleStatus = try submenu("Status", in: controller.menu)
            .items
            .map(\.title)
            .joined(separator: "\n")
        for sentinel in [connectionSentinel, discoverySentinel, errorSentinel] {
            XCTAssertFalse(visibleStatus.contains(sentinel))
            XCTAssertFalse(diagnostics.text.contains(sentinel))
        }
        XCTAssertTrue(
            visibleStatus.contains(
                "Connection Warning: Codex version compatibility is unverified."
            )
        )
        XCTAssertTrue(
            visibleStatus.contains(
                "Discovery Warning: Recent task or model discovery is unavailable."
            )
        )
        XCTAssertTrue(visibleStatus.contains("Error: A Codex operation failed."))
        XCTAssertTrue(
            diagnostics.text.contains(
                "Connection Warning: Codex version compatibility is unverified."
            )
        )
        XCTAssertTrue(
            diagnostics.text.contains(
                "Discovery Warning: Recent task or model discovery is unavailable."
            )
        )
        XCTAssertTrue(diagnostics.text.contains("Error: A Codex operation failed."))
    }

    func testControllerDoesNotRetainItselfThroughMenuTargets() {
        weak var weakController: DesktopPetMenuController?

        autoreleasepool {
            let controller = DesktopPetMenuController(
                snapshotProvider: { Self.snapshot() },
                commandHandler: { _ in }
            )
            controller.menuNeedsUpdate(controller.menu)
            weakController = controller
        }

        XCTAssertNil(weakController)
    }

    private static func snapshot(
        pendingRequestCount: Int = 0,
        reconnectVisible: Bool = false,
        reconnectEnabled: Bool = false,
        voiceControls: [ConversationLiveVoiceControl] = [],
        task: DesktopPetMenuSnapshot.TaskSection? = nil,
        character: DesktopPetMenuSnapshot.CharacterSection? = nil
    ) -> DesktopPetMenuSnapshot {
        DesktopPetMenuSnapshot(
            pendingRequestCount: pendingRequestCount,
            reconnectVisible: reconnectVisible,
            reconnectEnabled: reconnectEnabled,
            voiceControls: voiceControls,
            task: task ?? .init(
                chooseFolderEnabled: true,
                recentTasks: [.init(id: "thread-1", title: "Recent task")],
                recentTasksEnabled: true,
                newTaskEnabled: true,
                models: [.init(id: "gpt-5", title: "GPT-5")],
                selectedModelID: nil,
                modelSelectionEnabled: true,
                selectedReviewer: nil,
                reviewerSelectionEnabled: true,
                keepsLatestReplyVisible: true
            ),
            character: character ?? .init(
                avatar: .female,
                scale: .medium,
                clickThrough: false,
                pausedAnimations: false,
                forceReducedMotion: false,
                dancing: false,
                effectiveReducedMotion: false,
                canRetry: false
            ),
            diagnostics: .init(
                connection: "Connected",
                codexVersion: "0.144.4",
                codexHome: "/Users/pet/.codex",
                workspace: "/tmp/project",
                effectiveModel: "gpt-5",
                sandbox: "workspace-write",
                approvalPolicy: "on-request",
                effectiveReviewer: "Auto-review",
                connectionWarning: nil,
                discoveryWarning: nil,
                error: nil
            )
        )
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title })
    }

    private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
        try XCTUnwrap(try item(title, in: menu).submenu)
    }
}

@MainActor
private final class SnapshotBox {
    var value: DesktopPetMenuSnapshot?

    init(_ value: DesktopPetMenuSnapshot?) {
        self.value = value
    }
}
