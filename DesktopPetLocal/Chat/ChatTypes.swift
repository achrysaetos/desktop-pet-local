import Foundation

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    let id: UUID
    var role: Role
    var text: String
    var createdAt: Date
    var isFailed: Bool

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        isFailed: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.isFailed = isFailed
    }
}

struct WireMessage: Codable, Equatable, Sendable {
    let role: String
    let content: String
}

struct ChatRequest: Equatable, Sendable {
    var baseURL: URL
    var model: String
    var messages: [WireMessage]
    var maxTokens: Int = 1024
    var temperature: Double = 0.7
}

enum ChatEngineError: Error, Equatable {
    case invalidResponse
    case httpStatus(Int)
}

enum ChatEvent: Equatable, Sendable {
    case delta(String)
    case completed
}
