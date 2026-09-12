import Foundation

protocol ChatEngine: Sendable {
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error>
}

protocol ChatStreamingTransport: Sendable {
    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error>
}

enum SSEParserError: Error, Equatable {
    case bufferOverflow
}

struct SSEParser: Sendable {
    static let maximumBufferBytes = 1024 * 1024

    private var buffer = Data()

    mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        guard buffer.count <= Self.maximumBufferBytes else {
            buffer.removeAll()
            throw SSEParserError.bufferOverflow
        }
        var payloads: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            var line = String(decoding: lineData, as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            guard line.hasPrefix("data:") else { continue }
            payloads.append(
                String(line.dropFirst("data:".count))
                    .trimmingCharacters(in: .whitespaces)
            )
        }
        return payloads
    }

    mutating func reset() {
        buffer.removeAll()
    }
}

struct OpenAIChatEngine: ChatEngine {
    static let systemPrompt = "You are a friendly desktop pet assistant. Keep replies concise."

    let transport: any ChatStreamingTransport

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try Self.makeRequest(request)
                    var parser = SSEParser()
                    for try await data in transport.stream(urlRequest) {
                        for payload in try parser.append(data) {
                            if payload == "[DONE]" {
                                continuation.yield(.completed)
                                continuation.finish()
                                return
                            }
                            if let delta = try Self.decodeDelta(payload) {
                                continuation.yield(.delta(delta))
                            }
                        }
                    }
                    continuation.yield(.completed)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        var urlRequest = URLRequest(
            url: request.baseURL.appending(path: "v1/chat/completions")
        )
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(RequestBody(
            model: request.model,
            messages: request.messages,
            stream: true,
            maxTokens: request.maxTokens,
            temperature: request.temperature
        ))
        return urlRequest
    }

    private static func decodeDelta(_ payload: String) throws -> String? {
        guard let data = payload.data(using: .utf8) else { return nil }
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        let chunk = try JSONDecoder().decode(StreamChunk.self, from: data)
        return chunk.choices.first?.delta?.content
    }

    private struct RequestBody: Encodable {
        let model: String
        let messages: [WireMessage]
        let stream: Bool
        let maxTokens: Int
        let temperature: Double

        enum CodingKeys: String, CodingKey {
            case model, messages, stream, temperature
            case maxTokens = "max_tokens"
        }
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        let choices: [Choice]
    }
}

struct URLSessionChatTransport: ChatStreamingTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse,
                       !(200..<300).contains(http.statusCode) {
                        throw ChatEngineError.httpStatus(http.statusCode)
                    }
                    var buffer = Data()
                    for try await byte in bytes {
                        buffer.append(byte)
                        if buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
