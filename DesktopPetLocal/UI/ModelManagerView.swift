import AppKit
import Combine
import SwiftUI

@MainActor
final class ModelManagerModel: ObservableObject {
    @Published private(set) var installedModelIDs: Set<String> = []

    let catalog: [ModelCatalogEntry]
    let installer: ModelInstaller

    private let store: ModelStore

    init(installer: ModelInstaller, store: ModelStore) {
        self.installer = installer
        self.store = store
        self.catalog = installer.catalog
        refresh()
    }

    func refresh() {
        installedModelIDs = Set(catalog.filter(store.isInstalled).map(\.id))
    }

    func download(_ entry: ModelCatalogEntry) {
        installer.download(entry)
    }

    func cancel(_ entry: ModelCatalogEntry) {
        installer.cancel(entry)
    }

    func delete(_ entry: ModelCatalogEntry) {
        try? installer.delete(entry)
        refresh()
    }
}

struct ModelManagerView: View {
    @ObservedObject var model: ModelManagerModel
    var onUse: (ModelCatalogEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Models")
                .font(.title3.bold())
            ForEach(model.catalog) { entry in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.displayName)
                        Text("\(entry.byteCount / 1_000_000) MB · context \(entry.contextLength) · needs \(entry.minimumMemoryGB) GB RAM")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    controls(for: entry)
                }
            }
            if !model.installedModelIDs.isEmpty {
                Text("Models are stored in Application Support and never leave this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 480)
    }

    @ViewBuilder
    private func controls(for entry: ModelCatalogEntry) -> some View {
        let installed = model.installedModelIDs.contains(entry.id)
        switch model.installer.phase(for: entry) {
        case .downloading(let progress):
            ProgressView(value: progress)
                .frame(width: 100)
            Button("Cancel") { model.cancel(entry) }
        case .installing:
            ProgressView()
                .controlSize(.small)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
            Button("Retry") { model.download(entry) }
        case .idle where installed:
            Button("Use") { onUse(entry) }
            Button("Delete") { model.delete(entry) }
        case .idle where entry.isLocal == true:
            Text("Local model")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .idle:
            Button("Download") { model.download(entry) }
        }
    }
}

@MainActor
final class ModelManagerWindowController: NSObject {
    private let window: NSWindow
    private let model: ModelManagerModel
    private var cancellables: Set<AnyCancellable> = []

    init(
        installer: ModelInstaller,
        store: ModelStore,
        onUse: @escaping (ModelCatalogEntry) -> Void
    ) {
        model = ModelManagerModel(installer: installer, store: store)
        let hosting = NSHostingController(rootView: ModelManagerView(
            model: model,
            onUse: onUse
        ))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Models"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        super.init()

        installer.$phases
            .sink { [weak self] _ in
                self?.model.refresh()
            }
            .store(in: &cancellables)
    }

    func show() {
        model.refresh()
        window.center()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func dispose() {
        cancellables.removeAll()
        window.close()
    }
}
