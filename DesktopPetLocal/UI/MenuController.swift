import AppKit
import Foundation

struct MenuSnapshot: Equatable {
    struct CharacterSection: Equatable {
        var avatar: CharacterAvatar
        var scale: CharacterScale
        var clickThrough: Bool
        var pausedAnimations: Bool
        var forceReducedMotion: Bool
        var effectiveReducedMotion: Bool
        var dancing: Bool
        var canRetryCharacter: Bool
    }

    var availability: ChatAvailability
    var selectedModelID: String?
    var models: [ModelCatalogEntry]
    var installedModelIDs: Set<String>
    var conversations: [ConversationSummary]
    var selectedConversationID: String?
    var keepsLatestReplyVisible: Bool
    var character: CharacterSection
    var diagnostics: String

    static let placeholder = MenuSnapshot(
        availability: .needsModel,
        selectedModelID: nil,
        models: [],
        installedModelIDs: [],
        conversations: [],
        selectedConversationID: nil,
        keepsLatestReplyVisible: true,
        character: CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            effectiveReducedMotion: false,
            dancing: false,
            canRetryCharacter: false
        ),
        diagnostics: "Server: unavailable"
    )
}

enum MenuSnapshotBuilder {
    static func make(
        availability: ChatAvailability,
        selectedModelID: String?,
        models: [ModelCatalogEntry],
        installedModelIDs: Set<String>,
        conversations: [ConversationSummary],
        selectedConversationID: String?,
        keepsLatestReplyVisible: Bool,
        character: MenuSnapshot.CharacterSection,
        modelsDirectory: String
    ) -> MenuSnapshot {
        var lines = ["Server: \(serverLabel(availability))"]
        if let selectedModelID {
            let name = models.first(where: { $0.id == selectedModelID })?.displayName
            lines.append("Model: \(name ?? selectedModelID)")
        } else {
            lines.append("Model: none selected")
        }
        lines.append("Models folder: \(modelsDirectory)")
        return MenuSnapshot(
            availability: availability,
            selectedModelID: selectedModelID,
            models: models,
            installedModelIDs: installedModelIDs,
            conversations: conversations,
            selectedConversationID: selectedConversationID,
            keepsLatestReplyVisible: keepsLatestReplyVisible,
            character: character,
            diagnostics: lines.joined(separator: "\n")
        )
    }

    static func serverLabel(_ availability: ChatAvailability) -> String {
        switch availability {
        case .needsModel: "needs a model"
        case .connecting: "starting"
        case .ready: "ready"
        case .failed(let message): "failed: \(message)"
        }
    }
}

enum MenuCommand: Equatable {
    case openConversation
    case newConversation
    case selectConversation(String)
    case deleteConversation
    case setKeepsLatestReplyVisible(Bool)
    case selectModel(String)
    case openModelManager
    case restartServer
    case stopServer
    case selectAvatar(CharacterAvatar)
    case selectScale(CharacterScale)
    case setClickThrough(Bool)
    case setPausedAnimations(Bool)
    case setReducedMotion(Bool)
    case setDancing(Bool)
    case resetPosition
    case retryCharacter
    case copyDiagnostics
    case quit
}

@MainActor
final class MenuController: NSObject {
    typealias SnapshotProvider = @MainActor () -> MenuSnapshot
    typealias CommandHandler = @MainActor (MenuCommand) -> Void

    let menu = NSMenu()

    private let snapshotProvider: SnapshotProvider
    private let commandHandler: CommandHandler
    private var snapshot = MenuSnapshot.placeholder

    init(
        snapshotProvider: @escaping SnapshotProvider,
        commandHandler: @escaping CommandHandler
    ) {
        self.snapshotProvider = snapshotProvider
        self.commandHandler = commandHandler
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        rebuild()
    }

    func presentContextMenu(for event: NSEvent, in view: NSView) {
        rebuild()
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func rebuild() {
        snapshot = snapshotProvider()
        menu.removeAllItems()

        menu.addItem(item("Open Conversation", .openConversation))
        menu.addItem(.separator())

        let chat = NSMenu()
        chat.autoenablesItems = false
        chat.addItem(item("New Conversation", .newConversation, enabled: snapshot.availability != .connecting))
        if !snapshot.conversations.isEmpty {
            chat.addItem(.separator())
            for conversation in snapshot.conversations.prefix(10) {
                chat.addItem(item(
                    conversation.title,
                    .selectConversation(conversation.id),
                    enabled: snapshot.availability != .connecting,
                    checked: conversation.id == snapshot.selectedConversationID
                ))
            }
        }
        chat.addItem(.separator())
        chat.addItem(item("Delete Current Conversation", .deleteConversation))
        chat.addItem(item(
            "Keep Latest Reply Visible",
            .setKeepsLatestReplyVisible(!snapshot.keepsLatestReplyVisible),
            checked: snapshot.keepsLatestReplyVisible
        ))
        menu.addItem(submenu("Chat", chat))

        let model = NSMenu()
        model.autoenablesItems = false
        for entry in snapshot.models {
            model.addItem(item(
                entry.displayName,
                .selectModel(entry.id),
                enabled: snapshot.installedModelIDs.contains(entry.id),
                checked: entry.id == snapshot.selectedModelID
            ))
        }
        if !snapshot.models.isEmpty { model.addItem(.separator()) }
        model.addItem(item("Download Models…", .openModelManager))
        model.addItem(item("Restart Server", .restartServer))
        model.addItem(item("Stop Server", .stopServer))
        menu.addItem(submenu("Model", model))

        let character = snapshot.character
        let characterMenu = NSMenu()
        characterMenu.autoenablesItems = false
        characterMenu.addItem(item("Female", .selectAvatar(.female), checked: character.avatar == .female))
        characterMenu.addItem(item("Male", .selectAvatar(.male), checked: character.avatar == .male))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Small", .selectScale(.small), checked: character.scale == .small))
        characterMenu.addItem(item("Medium", .selectScale(.medium), checked: character.scale == .medium))
        characterMenu.addItem(item("Large", .selectScale(.large), checked: character.scale == .large))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Click Through", .setClickThrough(!character.clickThrough), checked: character.clickThrough))
        characterMenu.addItem(item("Pause Animations", .setPausedAnimations(!character.pausedAnimations), checked: character.pausedAnimations))
        characterMenu.addItem(item("Reduce Motion", .setReducedMotion(!character.forceReducedMotion), checked: character.forceReducedMotion))
        characterMenu.addItem(item("Dancing", .setDancing(!character.dancing), enabled: !character.effectiveReducedMotion, checked: character.dancing))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Reset Position", .resetPosition))
        if character.canRetryCharacter {
            characterMenu.addItem(item("Retry Character", .retryCharacter))
        }
        menu.addItem(submenu("Character", characterMenu))

        let status = NSMenu()
        for line in snapshot.diagnostics.components(separatedBy: "\n") {
            let info = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            info.isEnabled = false
            status.addItem(info)
        }
        status.addItem(.separator())
        status.addItem(item("Copy Diagnostics", .copyDiagnostics))
        menu.addItem(submenu("Status", status))

        menu.addItem(.separator())
        menu.addItem(item("Quit", .quit))
    }

    private func submenu(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func item(
        _ title: String,
        _ command: MenuCommand,
        enabled: Bool = true,
        checked: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = CommandBox(command)
        item.isEnabled = enabled
        item.state = checked ? .on : .off
        return item
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        commandHandler(box.command)
    }
}

extension MenuController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }
}

private final class CommandBox: NSObject {
    let command: MenuCommand

    init(_ command: MenuCommand) {
        self.command = command
    }
}
