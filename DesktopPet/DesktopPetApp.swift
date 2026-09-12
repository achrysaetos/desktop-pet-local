import AppKit
import SwiftUI

enum DesktopPetTerminationSequence {
    @MainActor
    static func run(
        shutdownSession: @escaping @MainActor () async -> Void,
        disposeUI: @escaping @MainActor () -> Void
    ) async {
        await shutdownSession()
        disposeUI()
    }
}

@main
struct DesktopPetApp: App {
    @NSApplicationDelegateAdaptor(DesktopPetAppDelegate.self) private var appDelegate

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
final class DesktopPetAppDelegate: NSObject, NSApplicationDelegate {
    private let session = PetSession()
    private var characterCoordinator: CharacterCoordinator?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let attentionPanelController = AttentionPanelController(session: session)
        characterCoordinator = CharacterCoordinator(
            session: session,
            attentionPanelController: attentionPanelController
        )
        Task { await session.connect() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        Task {
            await DesktopPetTerminationSequence.run(
                shutdownSession: { await self.session.shutdown() },
                disposeUI: {
                    self.characterCoordinator?.dispose()
                    self.characterCoordinator = nil
                }
            )
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
