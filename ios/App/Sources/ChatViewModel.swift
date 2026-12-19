// ChatViewModel — bridges the Rust streaming core to SwiftUI state.

import Foundation
import SwiftUI

struct ChatRow: Identifiable, Equatable {
    let id: String
    var role: String
    var text: String
    var isStreaming: Bool = false

    static func == (lhs: ChatRow, rhs: ChatRow) -> Bool {
        lhs.id == rhs.id && lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming
    }
}

struct SidebarConversation: Identifiable, Equatable {
    let id: String
    var title: String
    var createdAt: Double
    var updatedAt: Double
    var pinned: Bool
    var messageCount: Int

    static func == (lhs: SidebarConversation, rhs: SidebarConversation) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.pinned == rhs.pinned
            && lhs.updatedAt == rhs.updatedAt && lhs.messageCount == rhs.messageCount
    }
}

/// A conversation staged for deletion; restored in full on Undo.
struct PendingDeletion: Identifiable {
    let id: String
    let summary: SidebarConversation
    let messages: [(role: String, content: String)]
    var expires: Task<Void, Never>?
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var rows: [ChatRow] = []
    @Published var conversationID: String?
    @Published var isGenerating = false
    @Published var errorText: String?
    @Published var conversations: [SidebarConversation] = []
    @Published var sidebarOpen = false
    @Published var pendingDeletion: PendingDeletion?

    private var streamHandle: UInt64?
    /// Coalesces high-frequency deltas into ~30ms UI updates while the raw
    /// text stays authoritative for persistence.
    private var pendingFlush = false
    private var lastHapticAt = Date.distantPast

    var conversationTitle: String {
        conversations.first { $0.id == conversationID }?.title ?? "Chat"
    }

    func load(conversationID: String?) {
        self.conversationID = conversationID
        rows = []
        guard let id = conversationID else { return }
        Task {
            let msgs = try? YoaCoreService.shared.core.getMessages(conversationId: id)
            rows = (msgs ?? []).compactMap { m in
                guard m.role == "user" || m.role == "assistant" else { return nil }
                return ChatRow(id: m.id, role: m.role, text: m.content)
            }
        }
    }

    func startNewChat() {
        streamHandle = nil
        conversationID = nil
        rows = []
        errorText = nil
        isGenerating = false
        sidebarOpen = false
    }

    // MARK: - conversation management (M2)

    func loadConversations() {
        Task {
            let list = try? YoaCoreService.shared.core.listConversations()
            conversations = (list ?? []).map { s in
                SidebarConversation(
                    id: s.id, title: s.title, createdAt: s.createdAt,
                    updatedAt: s.updatedAt, pinned: s.pinned, messageCount: Int(s.messageCount)
                )
            }
        }
    }

    func selectConversation(_ id: String) {
        load(conversationID: id)
        sidebarOpen = false
    }

    func renameConversation(_ id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let core = YoaCoreService.shared.core
        Task {
            try? core.renameConversation(id: id, title: trimmed)
            loadConversations()
        }
    }

    func setPinned(_ id: String, pinned: Bool) {
        let core = YoaCoreService.shared.core
        Task {
            try? core.setConversationPinned(id: id, pinned: pinned)
            loadConversations()
        }
    }

    func deleteConversation(_ id: String) {
        let core = YoaCoreService.shared.core
        Task {
            var stash: [(role: String, content: String)] = []
            if let msgs = try? core.getMessages(conversationId: id) {
                stash = msgs.map { ($0.role, $0.content) }
            }
            guard let summary = conversations.first(where: { $0.id == id }) else { return }
            try? core.deleteConversation(id: id)
            if conversationID == id {
                startNewChat()
            }
            loadConversations()
            armUndo(PendingDeletion(id: id, summary: summary, messages: stash))
            Haptics.notify(.warning)
        }
    }

    private func armUndo(_ deletion: PendingDeletion) {
        pendingDeletion?.expires?.cancel()
        let id = deletion.id
        let expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled, self?.pendingDeletion?.id == id {
                self?.pendingDeletion = nil
            }
        }
        pendingDeletion = PendingDeletion(
            id: deletion.id, summary: deletion.summary,
            messages: deletion.messages, expires: expiry
        )
    }

    func undoDelete() {
        guard let deletion = pendingDeletion else { return }
        pendingDeletion?.expires?.cancel()
        pendingDeletion = nil
        let core = YoaCoreService.shared.core
        Task {
            if let newID = try? core.createConversation(title: deletion.summary.title),
               let first = deletion.messages.first {
                // Recreate in order; appendMessage touches updated_at per row.
                _ = try? core.appendMessage(
                    conversationId: newID, role: first.role, content: first.content
                )
                for msg in deletion.messages.dropFirst() {
                    _ = try? core.appendMessage(conversationId: newID, role: msg.role, content: msg.content)
                }
                loadConversations()
            }
        }
    }

    func deleteConversations(_ ids: [String]) {
        for id in ids { deleteConversation(id) }
    }

    /// Markdown export of a conversation for the share sheet.
    func exportText(for id: String) -> String? {
        guard let summary = conversations.first(where: { $0.id == id }) else { return nil }
        let core = YoaCoreService.shared.core
        guard let msgs = try? core.getMessages(conversationId: id) else { return nil }
        var out = "# \(summary.title)\n\n"
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        for m in msgs where m.role == "user" || m.role == "assistant" {
            let who = m.role == "user" ? "You" : "Assistant"
            out += "**\(who)** — \(df.string(from: Date(timeIntervalSince1970: m.createdAt)))\n\n\(m.content)\n\n---\n\n"
        }
        return out
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGenerating else { return }

        Haptics.impact(.medium)
        rows.append(ChatRow(id: UUID().uuidString, role: "user", text: text))
        let placeholder = ChatRow(id: "streaming", role: "assistant", text: "", isStreaming: true)
        rows.append(placeholder)
        isGenerating = true
        errorText = nil

        guard let profile = ProfileStore.shared.activeProfile else {
            fail("No provider profile configured — open Settings.")
            return
        }

        let callbacks = StreamCallbacksBridge(
            onDelta: { [weak self] text in self?.appendDelta(text) },
            onDone: { [weak self] payload in self?.finishStream(payload) },
            onError: { [weak self] message in self?.fail(message) },
            onToolEvent: { [weak self] kind, payload in
                self?.toolEvent(kind: kind, payload: payload)
            }
        )

        let core = YoaCoreService.shared.core
        streamHandle = core.chatStream(
            profile: ProfileStore.shared.ffiComposedProfile(profile),
            conversationId: conversationID,
            userText: text,
            callbacks: callbacks
        )
    }

    func stop() {
        if let handle = streamHandle {
            YoaCoreService.shared.core.cancelStream(handleId: handle)
        }
        streamHandle = nil
        isGenerating = false
        Haptics.notify(.warning)
    }

    // MARK: - stream event handling

    private func appendDelta(_ text: String) {
        guard let idx = rows.indices.last, rows[idx].isStreaming else { return }
        rows[idx].text += text
        flushThrottled()
    }

    /// Re-render at most ~30 times/second; keeps long streams smooth.
    private func flushThrottled() {
        guard !pendingFlush else { return }
        pendingFlush = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 33_000_000)
            pendingFlush = false
            objectWillChange.send()
        }
    }

    private func finishStream(_ payloadJSON: String) {
        defer {
            isGenerating = false
            streamHandle = nil
        }
        guard let data = payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = payload["content"] as? String
        else {
            fail("Malformed completion payload.")
            return
        }
        if conversationID == nil {
            conversationID = payload["conversation_id"] as? String
        }
        let messageID = payload["message_id"] as? String ?? UUID().uuidString
        if let idx = rows.indices.last, rows[idx].isStreaming {
            rows[idx] = ChatRow(id: messageID, role: "assistant", text: content, isStreaming: false)
        } else {
            rows.append(ChatRow(id: messageID, role: "assistant", text: content))
        }
        // finish haptic, throttled so rapid regenerations don't buzz-spam
        if Date().timeIntervalSince(lastHapticAt) > 0.8 {
            Haptics.notify(.success)
            lastHapticAt = Date()
        }
        loadConversations()
    }

    private func fail(_ message: String) {
        isGenerating = false
        streamHandle = nil
        errorText = message
        // Drop the empty streaming placeholder if it never got content.
        if let idx = rows.indices.last, rows[idx].isStreaming, rows[idx].text.isEmpty {
            rows.remove(at: idx)
        }
        Haptics.notify(.error)
    }

    private func toolEvent(kind: String, payload: String) {
        // Tool-call cards arrive in M5; surfaces as a plain row for now.
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        let summary = obj["command"] as? String ?? payload
        rows.append(ChatRow(
            id: UUID().uuidString,
            role: "tool",
            text: "\(kind): \(summary)"
        ))
    }
}

/// Rust→Swift callback adapter; hops every event to the main actor.
private final class StreamCallbacksBridge: StreamCallbacks {
    private let onDelta: (String) -> Void
    private let onDone: (String) -> Void
    private let onError: (String) -> Void
    private let onToolEvent: (String, String) -> Void

    init(
        onDelta: @escaping (String) -> Void,
        onDone: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onToolEvent: @escaping (String, String) -> Void
    ) {
        self.onDelta = onDelta
        self.onDone = onDone
        self.onError = onError
        self.onToolEvent = onToolEvent
    }

    func onDelta(text: String) {
        Task { @MainActor in onDelta(text) }
    }

    func onToolEvent(kind: String, payloadJson: String) {
        Task { @MainActor in onToolEvent(kind, payloadJson) }
    }

    func onDone(payloadJson: String) {
        Task { @MainActor in onDone(payloadJson) }
    }

    func onError(message: String) {
        Task { @MainActor in onError(message) }
    }
}
