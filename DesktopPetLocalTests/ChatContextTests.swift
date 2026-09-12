import Foundation
import Testing
@testable import DesktopPetLocal

private func message(_ role: ChatMessage.Role, _ text: String) -> ChatMessage {
    ChatMessage(role: role, text: text)
}

@Test func estimatedTokensRoundsUpByBytes() {
    #expect(ChatContext.estimatedTokens("abcd") == 2)
    #expect(ChatContext.estimatedTokens("") == 1)
}

@Test func wireMessagesKeepSystemAndHistoryWithinBudget() throws {
    let history = [
        message(.user, "one"),
        message(.assistant, "two"),
        message(.user, "three")
    ]
    let wire = try ChatContext.wireMessages(
        systemPrompt: "sys",
        history: history,
        contextLength: 8192
    )
    #expect(wire.map(\.role) == ["system", "user", "assistant", "user"])
    #expect(wire.map(\.content) == ["sys", "one", "two", "three"])
}

@Test func wireMessagesDropOldestWhenOverBudget() throws {
    let long = String(repeating: "x", count: 400)
    let history = [
        message(.user, long),
        message(.assistant, long),
        message(.user, long),
        message(.assistant, long),
        message(.user, "latest")
    ]
    let wire = try ChatContext.wireMessages(
        systemPrompt: "sys",
        history: history,
        contextLength: 1024 + 256 + 220
    )
    #expect(wire.first?.role == "system")
    #expect(wire.dropFirst().map(\.content) == [long, "latest"])
}

@Test func wireMessagesRejectOversizeLatestMessage() {
    let huge = String(repeating: "x", count: 20_000)
    #expect(throws: ChatContextError.messageTooLong) {
        _ = try ChatContext.wireMessages(
            systemPrompt: "sys",
            history: [message(.user, huge)],
            contextLength: 4096
        )
    }
}

@Test func wireMessagesRejectWhenSystemPromptExceedsBudget() {
    #expect(throws: ChatContextError.messageTooLong) {
        _ = try ChatContext.wireMessages(
            systemPrompt: String(repeating: "s", count: 100),
            history: [],
            contextLength: 1100
        )
    }
}
