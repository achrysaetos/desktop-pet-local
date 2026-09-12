import Foundation

struct Conversation: Identifiable, Codable, Equatable, Sendable {
    static let untitled = "New Conversation"
    static let titleLimit = 60

    let id: String
    var title: String
    var updatedAt: Date
    var messages: [ChatMessage]

    init(
        id: String = UUID().uuidString,
        title: String = Conversation.untitled,
        updatedAt: Date = Date(),
        messages: [ChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.messages = messages
    }

    static func title(from text: String) -> String {
        let normalized = text
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return untitled }
        guard normalized.count > titleLimit else { return normalized }
        return String(normalized.prefix(titleLimit))
            .trimmingCharacters(in: .whitespaces) + "…"
    }
}

struct ConversationSummary: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let updatedAt: Date
}
