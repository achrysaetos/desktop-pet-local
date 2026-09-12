import AppKit

enum DesktopPetMenuCommand: Equatable, Sendable {
    case openConversation
    case showAttention
    case reconnect
    case chooseFolder
    case resumeRecentThread(id: String)
    case newTask
    case selectModel(String?)
    case selectReviewer(ApprovalsReviewer?)
    case setKeepsLatestReplyVisible(Bool)
    case selectAvatar(CharacterAvatar)
    case selectScale(CharacterScale)
    case setClickThrough(Bool)
    case setPausedAnimations(Bool)
    case setReducedMotion(Bool)
    case setDancing(Bool)
    case resetPosition
    case retryCharacter
    case voice(ConversationLiveVoiceAction)
    case copyDiagnostics
    case quit
}

struct DesktopPetMenuSnapshot: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let id: String
        let title: String
    }

    struct TaskSection: Equatable, Sendable {
        let chooseFolderEnabled: Bool
        let recentTasks: [Option]
        let recentTasksEnabled: Bool
        let newTaskEnabled: Bool
        let models: [Option]
        let selectedModelID: String?
        let modelSelectionEnabled: Bool
        let selectedReviewer: ApprovalsReviewer?
        let reviewerSelectionEnabled: Bool
        let keepsLatestReplyVisible: Bool
    }

    struct CharacterSection: Equatable, Sendable {
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let clickThrough: Bool
        let pausedAnimations: Bool
        let forceReducedMotion: Bool
        let dancing: Bool
        let effectiveReducedMotion: Bool
        let canRetry: Bool
    }

    struct Diagnostics: Equatable, Sendable {
        enum Issue: String, Equatable, Sendable {
            case unverifiedCodexVersion = "Codex version compatibility is unverified."
            case discoveryUnavailable = "Recent task or model discovery is unavailable."
            case operationFailed = "A Codex operation failed."
        }

        let connection: String
        let codexVersion: String?
        let codexHome: String?
        let workspace: String?
        let effectiveModel: String
        let sandbox: String?
        let approvalPolicy: String?
        let effectiveReviewer: String?
        let connectionWarning: Issue?
        let discoveryWarning: Issue?
        let error: Issue?

        init(
            connection: String,
            codexVersion: String?,
            codexHome: String?,
            workspace: String?,
            effectiveModel: String,
            sandbox: String?,
            approvalPolicy: String?,
            effectiveReviewer: String?,
            connectionWarning: String?,
            discoveryWarning: String?,
            error: String?
        ) {
            self.connection = connection
            self.codexVersion = codexVersion
            self.codexHome = codexHome
            self.workspace = workspace
            self.effectiveModel = effectiveModel
            self.sandbox = sandbox
            self.approvalPolicy = approvalPolicy
            self.effectiveReviewer = effectiveReviewer
            self.connectionWarning = connectionWarning == nil ? nil : .unverifiedCodexVersion
            self.discoveryWarning = discoveryWarning == nil ? nil : .discoveryUnavailable
            self.error = error == nil ? nil : .operationFailed
        }

        var text: String {
            [
                ("Connection", Optional(connection)),
                ("Codex Version", codexVersion),
                ("Codex Home", codexHome),
                ("Workspace", workspace),
                ("Model", Optional(effectiveModel)),
                ("Sandbox", sandbox),
                ("Approval", approvalPolicy),
                ("Reviewer", effectiveReviewer),
                ("Connection Warning", connectionWarning?.rawValue),
                ("Discovery Warning", discoveryWarning?.rawValue),
                ("Error", error?.rawValue),
            ]
            .compactMap { label, value in
                value.map { "\(label): \(DesktopPetMenuText.complete($0))" }
            }
            .joined(separator: "\n")
        }
    }

    let pendingRequestCount: Int
    let reconnectVisible: Bool
    let reconnectEnabled: Bool
    let voiceControls: [ConversationLiveVoiceControl]
    let task: TaskSection
    let character: CharacterSection
    let diagnostics: Diagnostics
}

enum DesktopPetMenuText {
    static let maximumDisplayLength = 80

    static func display(_ value: String?, fallback: String) -> String {
        let normalized = complete(value ?? "")
        let resolved = normalized.isEmpty ? fallback : normalized
        guard resolved.count > maximumDisplayLength else { return resolved }
        return String(resolved.prefix(maximumDisplayLength - 1)) + "…"
    }

    static func complete(_ value: String) -> String {
        let withoutControls = value.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
        }
        .joined()
        return withoutControls
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

@MainActor
final class DesktopPetMenuController: NSObject, NSMenuDelegate {
    typealias SnapshotProvider = @MainActor () -> DesktopPetMenuSnapshot?
    typealias CommandHandler = @MainActor (DesktopPetMenuCommand) -> Void

    let menu = NSMenu()
    private let snapshotProvider: SnapshotProvider
    private let commandHandler: CommandHandler

    init(
        snapshotProvider: @escaping SnapshotProvider,
        commandHandler: @escaping CommandHandler
    ) {
        self.snapshotProvider = snapshotProvider
        self.commandHandler = commandHandler
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    func presentContextMenu(for event: NSEvent, in view: NSView) {
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func rebuild() {
        menu.removeAllItems()
        guard let snapshot = snapshotProvider() else { return }

        if snapshot.pendingRequestCount == 0 {
            menu.addItem(actionItem("Open Conversation", command: .openConversation))
        } else {
            menu.addItem(
                actionItem(
                    "Attention Required (\(snapshot.pendingRequestCount))…",
                    command: .showAttention
                )
            )
        }

        if snapshot.reconnectVisible {
            menu.addItem(
                actionItem(
                    "Reconnect",
                    command: .reconnect,
                    isEnabled: snapshot.reconnectEnabled
                )
            )
        }

        for control in snapshot.voiceControls {
            menu.addItem(
                actionItem(
                    control.label,
                    command: .voice(control.action),
                    isEnabled: control.isEnabled
                )
            )
        }

        menu.addItem(.separator())
        menu.addItem(submenuItem("Task", submenu: taskMenu(for: snapshot.task)))
        menu.addItem(submenuItem("Character", submenu: characterMenu(for: snapshot.character)))
        menu.addItem(submenuItem("Status", submenu: statusMenu(for: snapshot.diagnostics)))
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit", command: .quit))
    }

    private func taskMenu(for task: DesktopPetMenuSnapshot.TaskSection) -> NSMenu {
        let menu = nativeMenu()
        menu.addItem(
            actionItem(
                "Choose Folder…",
                command: .chooseFolder,
                isEnabled: task.chooseFolderEnabled
            )
        )

        let recentTasks = nativeMenu()
        if task.recentTasks.isEmpty {
            recentTasks.addItem(informationItem("No Recent Tasks"))
        } else {
            for option in task.recentTasks {
                recentTasks.addItem(
                    actionItem(
                        DesktopPetMenuText.display(option.title, fallback: "Untitled Task"),
                        command: .resumeRecentThread(id: option.id),
                        isEnabled: task.recentTasksEnabled
                    )
                )
            }
        }
        menu.addItem(submenuItem("Recent Tasks", submenu: recentTasks))
        menu.addItem(
            actionItem(
                "New Task",
                command: .newTask,
                isEnabled: task.newTaskEnabled
            )
        )

        menu.addItem(.separator())

        let models = nativeMenu()
        models.addItem(
            actionItem(
                "Codex Default",
                command: .selectModel(nil),
                isEnabled: task.modelSelectionEnabled,
                state: task.selectedModelID == nil ? .on : .off
            )
        )
        if task.models.isEmpty {
            models.addItem(informationItem("No Models Available"))
        } else {
            for option in task.models {
                models.addItem(
                    actionItem(
                        DesktopPetMenuText.display(option.title, fallback: "Unnamed Model"),
                        command: .selectModel(option.id),
                        isEnabled: task.modelSelectionEnabled,
                        state: option.id == task.selectedModelID ? .on : .off
                    )
                )
            }
        }
        menu.addItem(submenuItem("Model", submenu: models))

        let reviewers = nativeMenu()
        reviewers.addItem(
            actionItem(
                "Codex Default",
                command: .selectReviewer(nil),
                isEnabled: task.reviewerSelectionEnabled,
                state: task.selectedReviewer == nil ? .on : .off
            )
        )
        reviewers.addItem(
            actionItem(
                "Ask me",
                command: .selectReviewer(.user),
                isEnabled: task.reviewerSelectionEnabled,
                state: task.selectedReviewer == .user ? .on : .off
            )
        )
        reviewers.addItem(
            actionItem(
                "Auto-review",
                command: .selectReviewer(.autoReview),
                isEnabled: task.reviewerSelectionEnabled,
                state: task.selectedReviewer == .autoReview ? .on : .off
            )
        )
        menu.addItem(submenuItem("Approval Reviewer", submenu: reviewers))

        menu.addItem(.separator())
        menu.addItem(
            actionItem(
                "Keep Latest Reply Visible",
                command: .setKeepsLatestReplyVisible(!task.keepsLatestReplyVisible),
                state: task.keepsLatestReplyVisible ? .on : .off
            )
        )
        return menu
    }

    private func characterMenu(
        for character: DesktopPetMenuSnapshot.CharacterSection
    ) -> NSMenu {
        let menu = nativeMenu()

        let avatars = nativeMenu()
        avatars.addItem(
            actionItem(
                "Female",
                command: .selectAvatar(.female),
                state: character.avatar == .female ? .on : .off
            )
        )
        avatars.addItem(
            actionItem(
                "Male",
                command: .selectAvatar(.male),
                state: character.avatar == .male ? .on : .off
            )
        )
        menu.addItem(submenuItem("Avatar", submenu: avatars))

        let sizes = nativeMenu()
        sizes.addItem(
            actionItem(
                "Small",
                command: .selectScale(.small),
                state: character.scale == .small ? .on : .off
            )
        )
        sizes.addItem(
            actionItem(
                "Medium",
                command: .selectScale(.medium),
                state: character.scale == .medium ? .on : .off
            )
        )
        sizes.addItem(
            actionItem(
                "Large",
                command: .selectScale(.large),
                state: character.scale == .large ? .on : .off
            )
        )
        menu.addItem(submenuItem("Size", submenu: sizes))

        menu.addItem(.separator())
        menu.addItem(
            actionItem(
                "Click Through",
                command: .setClickThrough(!character.clickThrough),
                state: character.clickThrough ? .on : .off
            )
        )
        menu.addItem(
            actionItem(
                "Pause Animations",
                command: .setPausedAnimations(!character.pausedAnimations),
                state: character.pausedAnimations ? .on : .off
            )
        )
        menu.addItem(
            actionItem(
                "Reduce Motion",
                command: .setReducedMotion(!character.forceReducedMotion),
                state: character.forceReducedMotion ? .on : .off
            )
        )
        menu.addItem(
            actionItem(
                "Dancing",
                command: .setDancing(!character.dancing),
                isEnabled: !character.effectiveReducedMotion,
                state: character.dancing ? .on : .off
            )
        )

        menu.addItem(.separator())
        menu.addItem(actionItem("Reset Position", command: .resetPosition))
        if character.canRetry {
            menu.addItem(actionItem("Retry Character", command: .retryCharacter))
        }
        return menu
    }

    private func statusMenu(for diagnostics: DesktopPetMenuSnapshot.Diagnostics) -> NSMenu {
        let menu = nativeMenu()
        menu.addItem(statusItem(label: "Connection", value: diagnostics.connection))
        menu.addItem(
            statusItem(
                label: "Codex",
                value: diagnostics.codexVersion.map { "v\($0)" }
            )
        )
        menu.addItem(statusItem(label: "Workspace", value: diagnostics.workspace))
        menu.addItem(statusItem(label: "Model", value: diagnostics.effectiveModel))
        menu.addItem(statusItem(label: "Sandbox", value: diagnostics.sandbox))
        menu.addItem(statusItem(label: "Approval", value: diagnostics.approvalPolicy))
        menu.addItem(
            statusItem(
                label: "Reviewer",
                value: diagnostics.effectiveReviewer,
                fallback: "Codex Default"
            )
        )
        addStatusItem(
            label: "Connection Warning",
            value: diagnostics.connectionWarning?.rawValue,
            to: menu
        )
        addStatusItem(
            label: "Discovery Warning",
            value: diagnostics.discoveryWarning?.rawValue,
            to: menu
        )
        addStatusItem(label: "Error", value: diagnostics.error?.rawValue, to: menu)
        menu.addItem(.separator())
        menu.addItem(actionItem("Copy Diagnostics", command: .copyDiagnostics))
        return menu
    }

    private func statusItem(
        label: String,
        value: String?,
        fallback: String = "—"
    ) -> NSMenuItem {
        informationItem(
            DesktopPetMenuText.display(
                value.map { "\(label): \($0)" },
                fallback: "\(label): \(fallback)"
            )
        )
    }

    private func addStatusItem(label: String, value: String?, to menu: NSMenu) {
        guard let value else { return }
        menu.addItem(statusItem(label: label, value: value))
    }

    private func nativeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }

    private func submenuItem(_ title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func informationItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func actionItem(
        _ title: String,
        command: DesktopPetMenuCommand,
        isEnabled: Bool = true,
        state: NSControl.StateValue = .off
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: title,
            action: #selector(performCommand(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = CommandBox(command)
        item.isEnabled = isEnabled
        item.state = state
        return item
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard
            sender.isEnabled,
            let box = sender.representedObject as? CommandBox
        else { return }
        commandHandler(box.command)
    }
}

private final class CommandBox: NSObject {
    let command: DesktopPetMenuCommand

    init(_ command: DesktopPetMenuCommand) {
        self.command = command
    }
}
