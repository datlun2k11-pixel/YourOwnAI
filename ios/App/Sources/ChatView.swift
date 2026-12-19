// ChatView — streaming chat, markdown rendering, and the M2 conversation UI.

import MarkdownUI
import SwiftUI

struct ChatView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject private var store = ProfileStore.shared
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            messageList
            errorBanner
            inputBar
        }
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        model.sidebarOpen = true
                    }
                } label: {
                    Image(systemName: "line.3.horizontal")
                }
                .accessibilityLabel("Conversations")
            }
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                personaMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.startNewChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New chat")
            }
        }
        .background(Color(.systemBackground))
    }

    private var navTitle: String {
        model.conversationTitle == "Chat"
            ? (store.activeProfile.map { "\($0.model)" } ?? "YourOwnAI")
            : model.conversationTitle
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.rows.isEmpty {
                        emptyState
                    }
                    ForEach(model.rows) { row in
                        MessageBubble(row: row)
                            .id(row.id)
                    }
                    Color.clear.frame(height: 4).id("bottom-anchor")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .onChange(of: model.rows) { new in
                if let last = new.last {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What can I do for you?")
                .font(.largeTitle.bold())
            Text("Connect a provider in Settings, then just start typing. Everything stays on this device.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 48)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let error = model.errorText {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                Text(error)
                    .font(.footnote)
                Spacer()
                Button {
                    model.errorText = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
            }
            .padding(10)
            .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .accessibilityLabel("Error: \(error)")
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(.secondarySystemBackground))
                )
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { submit() }

            if model.isGenerating {
                Button(action: model.stop) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("Stop generating")
                .transition(.scale.combined(with: .opacity))
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.isGenerating)
    }

    private var personaMenu: some View {
        Menu {
            ForEach(PersonaStore.shared.personas) { persona in
                Button {
                    PersonaStore.shared.activePersonaID = persona.id
                    Haptics.impact(.light)
                } label: {
                    Label(
                        persona.name,
                        systemImage: persona.id == PersonaStore.shared.activePersonaID
                            ? "checkmark" : persona.icon
                    )
                }
            }
        } label: {
            Image(systemName: PersonaStore.shared.activePersona?.icon ?? "sparkles")
        }
        .accessibilityLabel("Switch persona")
    }

    private func submit() {
        let text = draft
        draft = ""
        model.send(text)
    }
}

struct MessageBubble: View {
    let row: ChatRow

    var body: some View {
        if row.role == "user" {
            HStack {
                Spacer(minLength: 48)
                Text(row.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 18))
            }
        } else if row.role == "tool" {
            Text(row.text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Markdown(row.text + (row.isStreaming ? " ▍" : ""))
                        .markdownTheme(.chat)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Assistant: \(row.text)")
        }
    }
}

#Preview {
    NavigationStack { ChatView(model: ChatViewModel()) }
}
