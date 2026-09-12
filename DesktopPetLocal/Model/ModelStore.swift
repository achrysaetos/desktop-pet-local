import Foundation

struct InstalledModel: Identifiable, Equatable, Sendable {
    let entry: ModelCatalogEntry
    let fileURL: URL

    var id: String { entry.id }
}

struct ModelStore {
    let modelsDirectory: URL

    init(modelsDirectory: URL) throws {
        self.modelsDirectory = modelsDirectory
        try FileManager.default.createDirectory(
            at: modelsDirectory,
            withIntermediateDirectories: true
        )
    }

    static func applicationDefault() throws -> ModelStore {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "DesktopPetLocal/Models")
        return try ModelStore(modelsDirectory: base)
    }

    func fileURL(for entry: ModelCatalogEntry) -> URL {
        modelsDirectory.appending(path: entry.fileName)
    }

    func isInstalled(_ entry: ModelCatalogEntry) -> Bool {
        guard
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: fileURL(for: entry).path
            ),
            let size = attributes[.size] as? Int64
        else { return false }
        return size == entry.byteCount
    }

    func installedModels(from catalog: [ModelCatalogEntry]) -> [InstalledModel] {
        catalog.filter(isInstalled).map {
            InstalledModel(entry: $0, fileURL: fileURL(for: $0))
        }
    }
}
