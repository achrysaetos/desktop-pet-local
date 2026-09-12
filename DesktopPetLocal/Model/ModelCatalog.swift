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
