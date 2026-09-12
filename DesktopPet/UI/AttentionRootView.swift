import SwiftUI

private struct AttentionContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct AttentionRootView: View {
    @ObservedObject var session: PetSession
    let onContentHeightChange: (CGFloat) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label(
                        "Attention Required",
                        systemImage: "exclamationmark.bubble.fill"
                    )
                    .font(.subheadline.weight(.semibold))

                    Spacer(minLength: 8)

                    Text(
                        session.pendingRequests.count == 1
                            ? "1 request"
                            : "\(session.pendingRequests.count) requests"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(12)

                Divider().opacity(0.55)

                VStack(spacing: 10) {
                    ForEach(session.pendingRequests) { request in
                        PendingRequestCard(session: session, request: request)
                    }
                }
                .padding(12)
                .accessibilityLabel("Attention required")
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: AttentionContentHeightPreferenceKey.self,
                        value: proxy.size.height
                    )
                }
            }
        }
        .frame(width: PetSurfaceMetrics.width)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.primary.opacity(0.1), lineWidth: 0.5)
        }
        .onPreferenceChange(AttentionContentHeightPreferenceKey.self) { height in
            guard height.isFinite, height > 0 else { return }
            onContentHeightChange(height)
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(
                reduceTransparency
                    ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                    : AnyShapeStyle(.ultraThickMaterial)
            )
    }
}
