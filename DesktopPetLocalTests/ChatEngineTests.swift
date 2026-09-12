import Foundation
import Testing
@testable import DesktopPetLocal

private struct ScriptedTransport: ChatStreamingTransport {
    let chunks: [Data]

    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }
}

private func sse(_ text: String) -> Data { Data(text.utf8) }

private func sampleRequest() -> ChatRequest {
    ChatRequest(
        baseURL: URL(string: "http://127.0.0.1:1")!,
        model: "local",
        messages: [WireMessage(role: "user", content: "hi")]
    )
}

@Test func sseParserExtractsPayloadsAcrossChunks() throws {
    var parser = SSEParser()
    var payloads = try parser.append(sse("data: {\"a\":1}\n"))
    payloads += try parser.append(sse("data: [DONE]\n"))
    #expect(payloads == ["{\"a\":1}", "[DONE]"])
}

@Test func sseParserHandlesCRLFAndIgnoresOtherLines() throws {
    var parser = SSEParser()
    let payloads = try parser.append(sse(": comment\r\nevent: x\r\ndata: hello\r\n\r\n"))
    #expect(payloads == ["hello"])
}

@Test func sseParserRejectsOversizedBuffer() {
    var parser = SSEParser()
    #expect(throws: SSEParserError.bufferOverflow) {
        _ = try parser.append(Data(repeating: 0x41, count: SSEParser.maximumBufferBytes + 1))
    }
}

@Test func engineStreamsDeltasThenCompletion() async throws {
    let engine = OpenAIChatEngine(transport: ScriptedTransport(chunks: [
        sse("data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n"),
        sse("data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n"),
        sse("data: [DONE]\n\n")
    ]))
    var events: [ChatEvent] = []
    for try await event in engine.stream(sampleRequest()) { events.append(event) }
    #expect(events == [.delta("Hel"), .delta("lo"), .completed])
}

@Test func engineIgnoresChunksWithoutContent() async throws {
    let engine = OpenAIChatEngine(transport: ScriptedTransport(chunks: [
        sse("data: {\"choices\":[{\"delta\":{}}]}\ndata: [DONE]\n")
    ]))
    var events: [ChatEvent] = []
    for try await event in engine.stream(sampleRequest()) { events.append(event) }
    #expect(events == [.completed])
}

@Test func enginePropagatesTransportErrors() async {
    struct FailingTransport: ChatStreamingTransport {
        func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
            AsyncThrowingStream { $0.finish(throwing: ChatEngineError.httpStatus(500)) }
        }
    }
    let engine = OpenAIChatEngine(transport: FailingTransport())
    await #expect(throws: ChatEngineError.httpStatus(500)) {
        for try await _ in engine.stream(sampleRequest()) {}
    }
}

@Test func makeRequestBuildsStreamingChatBody() throws {
    let request = try OpenAIChatEngine.makeRequest(sampleRequest())
    #expect(request.url?.absoluteString == "http://127.0.0.1:1/v1/chat/completions")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let body = try #require(request.httpBody)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(json["stream"] as? Bool == true)
    #expect(json["max_tokens"] as? Int == 1024)
    #expect(json["temperature"] as? Double == 0.7)
    #expect(json["model"] as? String == "local")
}
