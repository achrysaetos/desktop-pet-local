import SwiftUI

enum ChatSurfaceSection: Equatable, Sendable {
    case replies
    case composer
}

enum ChatSurfaceLayout {
    static func sections(for side: CharacterConversationSide) -> [ChatSurfaceSection] {
        switch side {
        case .above: return [.replies, .composer]
        case .below: return [.composer, .replies]
        }
    }
}

struct ChatView: View {
    @ObservedObject var session: ChatSession
    var side: CharacterConversationSide
    var onDismiss: () -> Void
    var onOpenModelManager: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ChatSurfaceLayout.sections(for: side), id: \.self) { section in
                switch section {
                case .replies:
                    replies
                case .composer:
                    composer
                }
            }
        }
        .padding(10)
        .frame(width: ChatPanel.surfaceWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var replies: some View {
        if let message = session.conversation.messages.last {
            ScrollView {
                    Text(replyDisplayText(for: message))
                    .font(.system(size: 13))
                    .foregroundStyle(message.isFailed ? .red : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .accessibilityLabel("Desktop Pet says")
            }
            .frame(maxHeight: 160)
        } else {
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var composer: some View {
        if session.availability == .needsModel {
            Button("Choose a Model…", action: onOpenModelManager)
        } else {
            HStack(spacing: 6) {
                TextField("Message…", text: $session.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .onSubmit(send)
                    .disabled(!session.canSend)
                if session.presentation.phase == .working || session.presentation.phase == .streaming {
                    Button("Stop") { session.stop() }
                } else {
                    if session.conversation.messages.last?.isFailed == true
                        || session.lastError != nil {
                        Button("Retry") {
                            Task { await session.retryLast() }
                        }
                    }
                    Button("Send", action: send)
                        .disabled(!session.canSend || trimmed.isEmpty)
                }
            }
            if let error = session.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    private func replyDisplayText(for message: ChatMessage) -> String {
        if !message.text.isEmpty { return message.text }
        return session.isStreaming ? "Thinking…" : "…"
    }

    private var trimmed: String {
        session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var statusText: String {
        switch session.availability {
        case .needsModel: "Download a model to start chatting."
        case .connecting: "Starting the model…"
        case .ready: "Say something."
        case .failed(let message): message
        }
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        Task { await session.send() }
    }
}
