import AppKit
import SwiftUI

@main
struct LocalPetApp: App {
    @NSApplicationDelegateAdaptor(LocalPetAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

@MainActor
final class LocalPetAppDelegate: NSObject, NSApplicationDelegate {
    private var session: ChatSession?
    private var characterController: CharacterController?
    private var chatPanelController: ChatPanelController?
    private var menuController: MenuController?
    private var statusItem: NSStatusItem?
    private var modelInstaller: ModelInstaller?
    private var modelStore: ModelStore?
    private var modelManagerController: ModelManagerWindowController?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        do {
            let preferencesStore = UserDefaultsAppPreferencesStore()
            let catalog = try ModelCatalog.load()
            let conversationStore = try FileConversationStore.applicationDefault()
            let modelStore = try ModelStore.applicationDefault()
            let installer = ModelInstaller(catalog: catalog, store: modelStore)
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "DesktopPetLocal")
            let server = LlamaServer(configuration: LlamaServer.Configuration(
                executableURL: LlamaServerConfiguration.bundledExecutable()
                    ?? URL(fileURLWithPath: "/nonexistent/llama-server"),
                pidFileURL: base.appending(path: "server.pid")
            ))
            let session = ChatSession(
                engine: OpenAIChatEngine(transport: URLSessionChatTransport()),
                server: server,
                store: conversationStore,
                modelStore: modelStore,
                catalog: catalog,
                preferencesStore: preferencesStore
            )
            let character = CharacterController(chat: session)
            let chatPanel = ChatPanelController(
                session: session,
                onOpenModelManager: { [weak self] in self?.showModelManager() }
            )
            character.onOpenConversation = { [weak chatPanel] in
                chatPanel?.activateFromCharacter()
            }
            character.onCharacterFrameChanged = { [weak chatPanel] frame, visible in
                chatPanel?.setAnchor(characterFrame: frame, visibleFrame: visible)
            }
            let menu = MenuController(
                snapshotProvider: { [weak self] in self?.makeSnapshot() ?? .placeholder },
                commandHandler: { [weak self] command in self?.handle(command) }
            )
            character.onRequestMenu = { [weak menu] event, view in
                menu?.presentContextMenu(for: event, in: view)
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(
                systemSymbolName: "pawprint.fill",
                accessibilityDescription: "Desktop Pet"
            )
            item.button?.toolTip = "Desktop Pet"
            item.menu = menu.menu

            self.session = session
            self.characterController = character
            self.chatPanelController = chatPanel
            self.menuController = menu
            self.statusItem = item
            self.modelInstaller = installer
            self.modelStore = modelStore

            Task { await session.load() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        Task {
            await session?.shutdown()
            modelInstaller?.cancelAll()
            characterController?.dispose()
            chatPanelController?.dispose()
            modelManagerController?.dispose()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func showModelManager() {
        guard let installer = modelInstaller, let modelStore, let session else { return }
        if modelManagerController == nil {
            modelManagerController = ModelManagerWindowController(
                installer: installer,
                store: modelStore,
                onUse: { [weak session] entry in
                    session?.selectModel(id: entry.id)
                }
            )
        }
        modelManagerController?.show()
    }

    private func makeSnapshot() -> MenuSnapshot {
        guard let session, let character = characterController, let modelStore else {
            return .placeholder
        }
        let installed = Set(
            session.catalog
                .filter(modelStore.isInstalled)
                .map(\.id)
        )
        return MenuSnapshotBuilder.make(
            availability: session.availability,
            selectedModelID: session.selectedModelID,
            models: session.catalog,
            installedModelIDs: installed,
            conversations: session.conversations,
            selectedConversationID: session.conversation.id,
            keepsLatestReplyVisible: session.keepsLatestReplyVisible,
            character: MenuSnapshot.CharacterSection(
                avatar: character.avatar,
                scale: character.scale,
                clickThrough: character.clickThrough,
                pausedAnimations: character.pausedAnimations,
                forceReducedMotion: character.forceReducedMotion,
                effectiveReducedMotion: character.effectiveReducedMotion,
                dancing: character.dancing,
                canRetryCharacter: character.canRetryCharacter
            ),
            modelsDirectory: modelStore.modelsDirectory.path
        )
    }

    private func handle(_ command: MenuCommand) {
        guard let session, let character = characterController else { return }
        switch command {
        case .openConversation:
            chatPanelController?.activateFromCharacter()
        case .newConversation:
            session.newConversation()
        case .selectConversation(let id):
            session.selectConversation(id: id)
        case .deleteConversation:
            session.deleteCurrentConversation()
        case .setKeepsLatestReplyVisible(let enabled):
            session.setKeepsLatestReplyVisible(enabled)
        case .selectModel(let id):
            session.selectModel(id: id)
        case .openModelManager:
            showModelManager()
        case .restartServer:
            session.restartServer()
        case .stopServer:
            session.stopServer()
        case .selectAvatar(let avatar):
            character.selectAvatar(avatar)
        case .selectScale(let scale):
            character.selectScale(scale)
        case .setClickThrough(let enabled):
            character.setClickThrough(enabled)
        case .setPausedAnimations(let enabled):
            character.setPausedAnimations(enabled)
        case .setReducedMotion(let enabled):
            character.setReducedMotion(enabled)
        case .setDancing(let enabled):
            character.setDancing(enabled)
        case .resetPosition:
            character.resetPosition()
        case .retryCharacter:
            character.retryCharacter()
        case .copyDiagnostics:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(makeSnapshot().diagnostics, forType: .string)
        case .quit:
            NSApplication.shared.terminate(nil)
        }
    }
}
