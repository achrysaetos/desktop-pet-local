import Foundation

struct ModelCatalogEntry: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let displayName: String
    let fileName: String
    let url: URL
    let sha256: String
    let byteCount: Int64
    let contextLength: Int
    let minimumMemoryGB: Int
    let isLocal: Bool?

    init(
        id: String,
        displayName: String,
        fileName: String,
        url: URL,
        sha256: String,
        byteCount: Int64,
        contextLength: Int,
        minimumMemoryGB: Int,
        isLocal: Bool? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.fileName = fileName
        self.url = url
        self.sha256 = sha256
        self.byteCount = byteCount
        self.contextLength = contextLength
        self.minimumMemoryGB = minimumMemoryGB
        self.isLocal = isLocal
    }
}

enum ModelCatalogError: Error, Equatable {
    case missingResource
}

enum ModelCatalog {
    static func load(from bundle: Bundle = .main) throws -> [ModelCatalogEntry] {
        guard let url = bundle.url(forResource: "catalog", withExtension: "json") else {
            throw ModelCatalogError.missingResource
        }
        return try decode(try Data(contentsOf: url))
    }

    static func decode(_ data: Data) throws -> [ModelCatalogEntry] {
        try JSONDecoder().decode([ModelCatalogEntry].self, from: data)
    }
}
