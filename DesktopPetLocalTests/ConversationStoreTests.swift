import Foundation
import Testing
@testable import DesktopPetLocal

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}

@Test func titleUsesFirstLineCollapsedAndTruncated() {
    #expect(Conversation.title(from: "  hello \n world  ") == "hello world")
    #expect(Conversation.title(from: "   ") == Conversation.untitled)
    let long = String(repeating: "a", count: 80)
    #expect(Conversation.title(from: long).count == 61)
}

@Test func storeRoundTripsAndSortsByRecency() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)

    let older = Conversation(
        id: "a",
        title: "older",
        updatedAt: Date(timeIntervalSince1970: 100),
        messages: [ChatMessage(role: .user, text: "hi")]
    )
    let newer = Conversation(
        id: "b",
        title: "newer",
        updatedAt: Date(timeIntervalSince1970: 200),
        messages: []
    )
    try store.save(older)
    try store.save(newer)

    let loaded = try store.loadAll()
    #expect(loaded.map(\.id) == ["b", "a"])
    #expect(loaded.last?.messages.first?.text == "hi")
}

@Test func storeSkipsCorruptFiles() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)
    try store.save(Conversation(id: "good", title: "Good", updatedAt: Date(), messages: []))
    try Data("not json".utf8).write(to: directory.appending(path: "bad.json"))

    #expect(try store.loadAll().map(\.id) == ["good"])
}

@Test func storeDeletesConversation() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)
    try store.save(Conversation(id: "x", title: "X", updatedAt: Date(), messages: []))
    try store.delete(id: "x")
    #expect(try store.loadAll().isEmpty)
    try store.delete(id: "missing")
}
