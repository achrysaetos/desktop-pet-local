import Foundation
import OSLog

protocol ConversationStoring: Sendable {
    func loadAll() throws -> [Conversation]
    func save(_ conversation: Conversation) throws
    func delete(id: String) throws
}

struct FileConversationStore: ConversationStoring {
    private static let logger = Logger(
        subsystem: "com.lecktang.DesktopPetLocal",
        category: "ConversationStore"
    )

    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    static func applicationDefault() throws -> FileConversationStore {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "DesktopPetLocal/conversations")
        return try FileConversationStore(directory: base)
    }

    func loadAll() throws -> [Conversation] {
        let urls = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        var conversations: [Conversation] = []
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                conversations.append(try JSONDecoder().decode(Conversation.self, from: data))
            } catch {
                Self.logger.error(
                    "Skipping unreadable conversation \(url.lastPathComponent, privacy: .public)"
                )
            }
        }
        return conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ conversation: Conversation) throws {
        let data = try JSONEncoder().encode(conversation)
        try data.write(to: fileURL(for: conversation.id), options: .atomic)
    }

    func delete(id: String) throws {
        let url = fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    func fileURL(for id: String) -> URL {
        directory.appending(path: "\(id).json")
    }
}
