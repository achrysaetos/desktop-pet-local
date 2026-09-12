import AppKit
import SwiftUI

enum ConversationSurfaceAnimation {
    static let messageTransitionDuration = 0.25
}

struct ConversationMessageAnimationState: Equatable {
    private struct Entry: Equatable {
        let id: UUID
        let opacity: Double
    }

    private let entries: [Entry]

    init(messages: [ConversationDisplayMessage]) {
        entries = messages.map { Entry(id: $0.id, opacity: $0.opacity) }
    }
}

enum ConversationSurfaceMetrics {
    static let maximumReplyHeight: CGFloat = 120
    static let overflowTolerance: CGFloat = 0.5
}

enum ConversationSurfaceSection: Hashable {
    case replies
    case interaction
    case tail
}

private struct ConversationReplyTailID: Hashable {
    let messageID: UUID
}

enum ConversationSurfaceLayout {
    static func tailDiameters(for side: CharacterConversationSide) -> [CGFloat] {
        switch side {
        case .above:
            [8, 5]
        case .below:
            [5, 8]
        }
    }

    static func sections(
        for side: CharacterConversationSide,
        hasBubbleContent: Bool
    ) -> [ConversationSurfaceSection] {
        switch side {
        case .above:
            [.replies, .interaction] + (hasBubbleContent ? [.tail] : [])
        case .below:
            (hasBubbleContent ? [.tail] : []) + [.interaction, .replies]
        }
    }
}

@MainActor
final class ConversationPanelViewState: ObservableObject {
    @Published var side: CharacterConversationSide = .above
    @Published var focusRequest = 0
    @Published var canFocusComposer = false
}

struct ConversationSurfaceView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var liveVoice: LiveVoiceCoordinator
    @ObservedObject var model: ConversationSurfaceModel
    @ObservedObject var panelState: ConversationPanelViewState

    let onSubmit: (ConversationSurfaceAction) -> Void
    let onStop: () -> Void
    let onCollapse: () -> Void
    let onContentSizeChange: () -> Void
    let onScrollableContentChange: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerHeight = ConversationBubbleMetrics.appKitLineHeight
    @State private var showsVoiceDisclosure = false

    var body: some View {
        VStack(spacing: 7) {
            ForEach(
                ConversationSurfaceLayout.sections(
                    for: panelState.side,
                    hasBubbleContent: model.hasBubbleContent
                ),
                id: \.self
            ) { section in
                surfaceSection(section)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: PetSurfaceMetrics.width)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.state)
        .animation(
            reduceMotion
                ? nil
                : .linear(duration: ConversationSurfaceAnimation.messageTransitionDuration),
            value: ConversationMessageAnimationState(messages: model.messages)
        )
        .onChange(of: composerHeight) { _, _ in onContentSizeChange() }
        .onChange(of: model.messages) { _, _ in onContentSizeChange() }
        .onChange(of: model.liveStatus) { _, _ in onContentSizeChange() }
        .onChange(of: model.state) { _, _ in onContentSizeChange() }
        .onChange(of: model.voiceComposer) { _, _ in onContentSizeChange() }
        .alert(
            "Before Live Voice Starts",
            isPresented: $showsVoiceDisclosure
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                session.acceptVoiceDisclosure()
                _ = session.startVoice()
            }
        } message: {
            Text(
                "Desktop Pet keeps live media and captions in memory. Stock Codex 0.145.0 may save SDP, transcripts, and realtime/output payloads in its diagnostic SQLite database. Delegated turns keep their normal Codex persistence. Cancel does not request microphone access."
            )
        }
        .onPreferenceChange(ConversationReplyHeightPreferenceKey.self) { heights in
            let responseIDs = Set(model.messages.map(\.id))
            let hasOverflow = heights.contains { id, height in
                responseIDs.contains(id)
                    && height > ConversationSurfaceMetrics.maximumReplyHeight
                        + ConversationSurfaceMetrics.overflowTolerance
            }
            onScrollableContentChange(hasOverflow)
        }
    }

    @ViewBuilder
    private func surfaceSection(_ section: ConversationSurfaceSection) -> some View {
        switch section {
        case .replies:
            ForEach(model.messages) { message in
                thought(message)
            }

            if
                model.state != .waiting,
                let liveStatus = model.displayedLiveStatus
            {
                thought(liveStatus)
            }

        case .interaction:
            if model.showsComposerInteraction {
                composer
            } else if model.state == .waiting {
                waiting
            }

        case .tail:
            thoughtTail
        }
    }

    private func thought(_ message: ConversationDisplayMessage) -> some View {
        HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        replyText(message.text)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(
                                        key: ConversationReplyHeightPreferenceKey.self,
                                        value: [message.id: geometry.size.height]
                                    )
                                }
                            }

                        Color.clear
                            .frame(height: 0)
                            .id(ConversationReplyTailID(messageID: message.id))
                    }
                }
                .frame(
                    maxHeight: ConversationSurfaceMetrics.maximumReplyHeight,
                    alignment: .top
                )
                .fixedSize(horizontal: false, vertical: true)
                .onAppear {
                    scrollReplyToEnd(proxy, messageID: message.id)
                }
                .onChange(of: message.text) { _, _ in
                    scrollReplyToEnd(proxy, messageID: message.id)
                }
            }
        }
            .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
            .padding(.vertical, ConversationBubbleMetrics.verticalInset)
            .conversationBubble()
            .opacity(message.opacity)
            .accessibilityLabel("Desktop Pet says")
            .accessibilityValue(message.text)
    }

    private func scrollReplyToEnd(
        _ proxy: ScrollViewProxy,
        messageID: UUID
    ) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(
                ConversationReplyTailID(messageID: messageID),
                anchor: .bottom
            )
        }
    }

    private func replyText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(ConversationBubbleMetrics.swiftUIFont)
            .foregroundStyle(.primary)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thoughtTail: some View {
        VStack(spacing: 3) {
            ForEach(ConversationSurfaceLayout.tailDiameters(for: panelState.side), id: \.self) { diameter in
                Circle().frame(width: diameter, height: diameter)
            }
        }
        .foregroundStyle(.primary.opacity(0.1))
        .accessibilityHidden(true)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: ConversationBubbleMetrics.controlSpacing) {
            if
                let failureHint = model.voiceComposer.failureHint,
                trimmedDraft.isEmpty
            {
                Text(failureHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.voiceComposer.isVoiceActive {
                HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                    ConversationComposerTextView(
                        text: voiceComposerText,
                        height: $composerHeight,
                        focusRequest: panelState.focusRequest,
                        canFocus: false,
                        isEditable: false,
                        accessibilityLabel:
                            model.voiceComposerAccessibilityLabel,
                        onSubmit: {},
                        onCancel: onCollapse
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: composerHeight)

                    ForEach(composerVoiceControls, id: \.label) { control in
                        voiceControlButton(control)
                    }
                }
            } else {
                inactiveComposer
            }
        }
        .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
        .padding(.vertical, ConversationBubbleMetrics.verticalInset)
        .conversationBubble()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var inactiveComposer: some View {
        switch composerAvailability {
        case let .enabled(action):
            HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                ConversationComposerTextView(
                    text: $session.composerText,
                    height: $composerHeight,
                    focusRequest: panelState.focusRequest,
                    canFocus: panelState.canFocusComposer,
                    onSubmit: { submit(action) },
                    onCancel: onCollapse
                )
                .frame(maxWidth: .infinity)
                .frame(height: composerHeight)

                Button {
                    submit(action)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(
                            width: ConversationBubbleMetrics.iconSize,
                            height: ConversationBubbleMetrics.iconSize
                        )
                }
                .buttonStyle(.plain)
                .disabled(trimmedDraft.isEmpty)
                .accessibilityLabel("Send message")

                ForEach(composerVoiceControls, id: \.label) { control in
                    voiceControlButton(control)
                }
            }

        case let .unavailable(explanation):
            HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                Label(explanation, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(composerVoiceControls, id: \.label) { control in
                    voiceControlButton(control)
                }
            }
        }
    }

    private var voiceComposerText: Binding<String> {
        Binding(
            get: { model.voiceComposerDisplayText },
            set: { _ in }
        )
    }

    private func voiceControlButton(_ control: ConversationLiveVoiceControl) -> some View {
        Button { perform(control.action) } label: {
            Label(control.label, systemImage: control.systemImage)
                .labelStyle(.iconOnly)
                .frame(
                    width: ConversationBubbleMetrics.iconSize,
                    height: ConversationBubbleMetrics.iconSize
                )
        }
        .buttonStyle(.plain)
        .disabled(!control.isEnabled)
        .help(control.help)
        .accessibilityLabel(control.label)
        .accessibilityHint(control.help)
    }

    private var waiting: some View {
        HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
            Text(model.waitingStatusText)
                .font(ConversationBubbleMetrics.swiftUIFont)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onStop) {
                Image(systemName: "stop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: ConversationBubbleMetrics.iconSize,
                        height: ConversationBubbleMetrics.iconSize
                    )
            }
            .buttonStyle(.plain)
            .disabled(!model.isStopEnabled)
            .accessibilityLabel("Stop current turn")
        }
            .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
            .padding(.vertical, ConversationBubbleMetrics.verticalInset)
            .conversationBubble()
            .accessibilityElement(children: .contain)
    }

    private var composerAvailability: ConversationComposerAvailability {
        ConversationComposerInputs(
            isConnected: session.connectionState == .connected,
            hasTask: session.threadInfo != nil,
            isSwitchingTask: session.isSwitchingThread,
            isSubmitting: session.isSubmittingInput,
            isTurnActive: session.isTurnActive
        ).availability
    }

    private var composerVoiceControls: [ConversationLiveVoiceControl] {
        ConversationLiveVoiceControlPolicy.composerControls(
            presentation: liveVoice.presentation,
            eligibility: session.voiceStartEligibility
        )
    }

    private var trimmedDraft: String {
        session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit(_ action: ConversationSurfaceAction) {
        guard !trimmedDraft.isEmpty else { return }
        onSubmit(action)
    }

    private func perform(_ action: ConversationLiveVoiceAction) {
        switch action {
        case .start, .retry:
            if session.needsVoiceDisclosure {
                showsVoiceDisclosure = true
            } else {
                _ = session.startVoice()
            }
        case .mute, .unmute:
            session.toggleVoiceMute()
        case .end:
            session.endVoice()
        }
    }
}

private struct ConversationReplyHeightPreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]

    static func reduce(
        value: inout [UUID: CGFloat],
        nextValue: () -> [UUID: CGFloat]
    ) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

private struct ConversationBubbleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
    }
}

private extension View {
    func conversationBubble() -> some View {
        modifier(ConversationBubbleModifier())
    }
}
