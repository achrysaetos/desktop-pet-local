import Foundation

enum ChatContextError: Error, Equatable {
    case messageTooLong
}

enum ChatContext {
    static let outputReserveTokens = 1024
    static let marginTokens = 256

    static func estimatedTokens(_ text: String) -> Int {
        max(1, Int((Double(text.utf8.count) / 3.5).rounded(.up)))
    }

    static func wireMessages(
        systemPrompt: String,
        history: [ChatMessage],
        contextLength: Int
    ) throws -> [WireMessage] {
        let budget = max(1, contextLength - outputReserveTokens - marginTokens)
        var remaining = budget - estimatedTokens(systemPrompt)
        guard remaining > 0 else { throw ChatContextError.messageTooLong }

        let system = WireMessage(role: "system", content: systemPrompt)
        guard let latest = history.last else { return [system] }
        guard estimatedTokens(latest.text) <= remaining else {
            throw ChatContextError.messageTooLong
        }

        var selected: [ChatMessage] = []
        for message in history.reversed() {
            let cost = estimatedTokens(message.text)
            guard cost <= remaining else { break }
            selected.append(message)
            remaining -= cost
        }
        return [system] + selected.reversed().map {
            WireMessage(role: $0.role.rawValue, content: $0.text)
        }
    }
}
