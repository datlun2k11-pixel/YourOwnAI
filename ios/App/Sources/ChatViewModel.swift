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

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var rows: [ChatRow] = []
    @Published var conversationID: String?
    @Published var isGenerating = false
    @Published var errorText: String?

    private var streamHandle: UInt64?
    /// Coalesces high-frequency deltas into ~30ms UI updates while the raw
    /// text stays authoritative for persistence.
    private var pendingFlush = false
    private var lastHapticAt = Date.distantPast

    var conversationTitle: String {
        nil // resolved by the sidebar in M2; the nav title falls back to "Chat"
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
            profile: ProfileStore.shared.ffiProfile(profile),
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
