// ChatView — streaming chat, markdown rendering, and the M2 conversation UI.

import MarkdownUI
import SwiftUI

struct ChatView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var switcher = ModelSwitcherStore.shared
    @State private var draft = ""
    @State private var showSettings = false
    @State private var showModelSwitcher = false

    var body: some View {
        VStack(spacing: 0) {
            messageList
            errorBanner
            infoBanner
            newModelsBanner
            ComposerView(
                model: model,
                draft: $draft,
                onSubmit: submit,
                onSwitchModel: { showModelSwitcher = true }
            )
        }
        .scaleEffect(showSettings ? 0.94 : 1)
        .clipShape(RoundedRectangle(cornerRadius: showSettings ? 24 : 0))
        .offset(y: showSettings ? -8 : 0)
        .animation(Motion.spring(response: 0.35, damping: 0.85), value: showSettings)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .settingsSheetChrome()
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showModelSwitcher) {
            ModelSwitcherSheet(model: model) {
                showModelSwitcher = false
                showSettings = true
            }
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
                Button {
                    Haptics.impact(.light)
                    showSettings = true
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
                        Group {
                            if row.role == "toolcall" {
                                ToolCallCardView(
                                    card: model.toolCards[row.id]
                                        ?? ToolCardState(id: row.id, command: row.text, isRunning: false),
                                    model: model
                                )
                            } else {
                                MessageBubble(row: row)
                            }
                        }
                        .id(row.id)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    Color.clear.frame(height: 4).id("bottom-anchor")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.rows)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.toolCards)
            .onChange(of: model.rows) { _ in scrollToBottom(proxy) }
            .onChange(of: model.toolCards) { _ in scrollToBottom(proxy) }
        }
    }

    /// LazyVStack needs a runloop tick to lay out a freshly appended row
    /// before scrollTo can reach it, and tool cards grow without touching
    /// `rows`, so both changes funnel through this delayed bottom-anchor jump.
    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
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

    @ViewBuilder
    private var infoBanner: some View {
        if let info = model.infoText {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text(info)
                    .font(.footnote)
                Spacer()
                Button {
                    model.infoText = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .accessibilityLabel("Info: \(info)")
        }
    }

    /// "3 new models on NVIDIA — View" (pass 4 auto-refresh diff).
    @ViewBuilder
    private var newModelsBanner: some View {
        if let announcement = switcher.announcement {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                Text(
                    "\(announcement.count) new model\(announcement.count == 1 ? "" : "s") on \(announcement.profileName)"
                )
                .font(.footnote)
                .lineLimit(1)
                Spacer()
                Button("View") {
                    switcher.announcement = nil
                    showModelSwitcher = true
                }
                .font(.footnote.bold())
                Button {
                    switcher.announcement = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(announcement.count) new models on \(announcement.profileName)")
        }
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
    @State private var showSelectText = false

    var body: some View {
        if row.role == "user" {
            HStack(alignment: .bottom) {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if !row.attachments.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(row.attachments, id: \.id) { attachment in
                                AttachmentThumbView(attachment: attachment)
                            }
                        }
                        .accessibilityLabel(
                            "\(row.attachments.count) attached file\(row.attachments.count == 1 ? "" : "s")"
                        )
                    }
                    if !row.text.isEmpty {
                        Text(row.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
        } else if !row.text.isEmpty || !row.reasoning.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    // Subviews take plain values so SwiftUI skips their body
                    // while only the other field is streaming (MarkdownUI
                    // re-parsing the same text 30×/s was the device lag).
                    MessageMarkdownView(text: row.text, streaming: row.isStreaming)
                    if !row.reasoning.isEmpty {
                        ReasoningBlock(
                            reasoning: row.reasoning,
                            isStreaming: row.isStreaming,
                            started: row.reasoningStarted
                        )
                    }
                    if !row.isStreaming, !row.text.isEmpty {
                        assistantActions
                    }
                }
            }
            .contextMenu {
                Button {
                    UIPasteboard.general.string = row.text
                    Haptics.impact(.light)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button {
                    showSelectText = true
                } label: {
                    Label("Select Text", systemImage: "text.cursor")
                }
            }
            .sheet(isPresented: $showSelectText) {
                selectTextSheet
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Assistant: \(row.text)")
        }
    }

    /// Copy appears once the model finished the turn; MarkdownUI does not
    /// support in-place text selection, so Select Text opens the raw reply
    /// in a native selectable view (long-press there selects/copies).
    private var assistantActions: some View {
        HStack(spacing: 16) {
            Button {
                UIPasteboard.general.string = row.text
                Haptics.impact(.light)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            Button {
                showSelectText = true
            } label: {
                Label("Select", systemImage: "text.cursor")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            Spacer()
        }
        .tint(.secondary)
    }

    private var selectTextSheet: some View {
        NavigationStack {
            ScrollView {
                Text(row.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("Select text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showSelectText = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The assistant bubble text. Input is a plain String so SwiftUI skips the
/// body (and MarkdownUI's parse) while reasoning deltas update the row.
private struct MessageMarkdownView: View, Equatable {
    let text: String
    let streaming: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.streaming == rhs.streaming
    }

    var body: some View {
        Markdown(text + (streaming ? " ▍" : ""))
            .markdownTheme(.chat)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// Collapsible reasoning trace (pass 4c/4e). Takes plain values so SwiftUI
/// skips the body while only the reply text streams. While the model is
/// still thinking only a bounded tail of the trace is laid out — laying out
/// thousands of monospaced chars 30×/s was the device lag.
struct ReasoningBlock: View, Equatable {
    let reasoning: String
    let isStreaming: Bool
    let started: Date?

    @State private var expanded = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isStreaming == rhs.isStreaming && lhs.started == rhs.started
            && lhs.reasoning.count == rhs.reasoning.count
            && lhs.displayReasoning == rhs.displayReasoning
    }

    /// Bounded tail while streaming; full trace once the turn is done.
    var displayReasoning: String {
        guard isStreaming, reasoning.count > tailLimit else { return reasoning }
        return String(reasoning.suffix(tailLimit))
    }

    private var tailLimit: Int { 1200 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.selection()
                withAnimation(Motion.spring(response: 0.25, damping: 0.85)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                ScrollView {
                    Text(displayReasoning)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
                .padding(8)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(title)
    }

    private var title: String {
        if isStreaming {
            if let started {
                return String(format: "Thinking… %.0fs", Date().timeIntervalSince(started))
            }
            return "Thinking…"
        }
        if let started {
            return String(format: "Thought for %.0fs", Date().timeIntervalSince(started))
        }
        return "Thinking"
    }
}

/// Collapsible card for one run_shell tool call (M5).
struct ToolCallCardView: View {
    let card: ToolCardState
    @ObservedObject var model: ChatViewModel
    @State private var copied = false

    /// The card opens itself while the command runs (when enabled), so live
    /// output is visible without tapping; the user's manual collapse wins.
    private var expanded: Bool {
        !card.collapsed || (card.isRunning && AppSettings.autoExpandRunning)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    model.toolCards[card.id]?.collapsed.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .foregroundStyle(.tint)
                    if card.isRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else if let exit = card.exitCode {
                        Image(systemName: exit == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(exit == 0 ? .green : .red)
                    }
                    Text(card.command)
                        .font(.footnote.monospaced())
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider()
                ScrollView {
                    Text(card.output.isEmpty && card.isRunning ? "…" : card.output)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
                .padding(10)
                HStack {
                    Spacer()
                    if !card.isRunning {
                        Button {
                            UIPasteboard.general.string = card.output
                            Haptics.impact(.light)
                            withAnimation { copied = true }
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                withAnimation { copied = false }
                            }
                        } label: {
                            Label("Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .tint(copied ? .green : .secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(.systemGray4).opacity(0.5), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tool ran command \(card.command), \(card.isRunning ? "running" : "exit \(card.exitCode ?? -1)")")
    }
}

#Preview {
    NavigationStack { ChatView(model: ChatViewModel()) }
}
