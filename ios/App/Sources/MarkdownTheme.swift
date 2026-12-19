// Markdown rendering: GitHub-style theme with copyable code blocks.
// Streaming re-renders are handled by MarkdownUI re-parsing per update.

import MarkdownUI
import SwiftUI

extension Theme {
    static let chat: Theme = {
        var theme = Theme.gitHub
        theme.codeBlock = BlockStyle { configuration in
            YOACodeBlock(configuration: configuration)
        }
        return theme
    }()
}

struct YOACodeBlock: View {
    let configuration: CodeBlockConfiguration
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(configuration.language ?? "code")
                    .font(.caption2.monospaced().bold())
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .lineLimit(1)
                Spacer()
                Button {
                    UIPasteboard.general.string = configuration.content
                    Haptics.impact(.light)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                        copied = true
                    }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        withAnimation { copied = false }
                    }
                } label: {
                    Label("Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.borderless)
                .tint(copied ? .green : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.systemGray5).opacity(0.55))

            configuration.label
                .textSelection(.enabled)
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(.systemGray4).opacity(0.5), lineWidth: 0.5)
        )
    }
}
