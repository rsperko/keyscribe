import SwiftUI
import KeyScribeKit

// Pure token mapping lives in `KeyDescriptor.keycapTokens`; a descriptor with no tokens (a mouse
// button) falls back to plain text.
struct KeycapView: View {
    let descriptor: KeyDescriptor
    var compact = false

    var body: some View {
        let tokens = descriptor.keycapTokens
        Group {
            if tokens.isEmpty {
                Text(descriptor.displayString)
            } else {
                HStack(spacing: 3) {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                        cap(token)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(descriptor.displayString)
    }

    @ViewBuilder private func cap(_ token: String) -> some View {
        HStack(spacing: 2) {
            if isFn(token) {
                Image(systemName: "globe").font(.caption)
            }
            Text(token)
        }
        .font(compact ? .system(size: 10, weight: .medium) : .callout.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, compact ? 4 : 6)
        .padding(.vertical, compact ? 1 : 2)
        .background(
            RoundedRectangle(cornerRadius: compact ? 4 : 5)
                .fill(compact ? Color.primary.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 4 : 5)
                        .strokeBorder(compact ? Color.primary.opacity(0.3) : Color(nsColor: .separatorColor)))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(compact ? Color.primary.opacity(0.3) : Color(nsColor: .separatorColor)).frame(height: 1)
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 4 : 5))
                })
    }

    // "fn" is emitted by exactly one thing — an Fn member of a modifier-only trigger — so the token is
    // enough; no descriptor shape to re-check.
    private func isFn(_ token: String) -> Bool { token == "fn" }
}
