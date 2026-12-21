// ChatViewModel — bridges the Rust streaming core to SwiftUI state, drives
// the run_shell agent loop (M5) and conversation management (M2).

import Foundation
import SwiftUI

struct ChatRow: Identifiable, Equatable {
    let id: String
    var role: String
    var text: String
    /// Chain-of-thought text the model emitted for this turn (pass 4c). Never
    /// sent back to the model in history.
    var reasoning: String = ""
    var isStreaming: Bool = false
    /// When the first reasoning delta of the current stream arrived.
    var reasoningStarted: Date? = nil
    /// Image attachments shipped with a user message (pass 4d).
    var attachments: [ChatAttachment] = []

    static func == (lhs: ChatRow, rhs: ChatRow) -> Bool {
        lhs.id == rhs.id && lhs.text == rhs.text && lhs.reasoning == rhs.reasoning
            && lhs.isStreaming == rhs.isStreaming && lhs.attachments == rhs.attachments
    }
}

/// Diagnostic ring of chat-loop events (tool queue transitions, stream
/// starts, completions, watchdog) surfaced in Sandbox diagnostics. A turn
/// that dies silently leaves its last line here naming the stuck stage.
enum VMLog {
    static let lock = NSLock()
    static var events: [String] = []
    static var lastProgressAt = Date()
    static var watchdogGeneration = 0

    static func log(_ line: String) {
        let stamp = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        events.append(String(format: "@%.2f %@", stamp, line))
        if events.count > 64 { events.removeFirst(events.count - 64) }
    }

    static func touch() {
        lock.lock(); defer { lock.unlock() }
        lastProgressAt = Date()
    }
}

extension ChatViewModel {
    static func recentEvents() -> [String] {
        VMLog.lock.lock(); defer { VMLog.lock.unlock() }
        return VMLog.events
    }
}

/// Live state of one `run_shell` tool call shown as a collapsible card.
struct ToolCardState: Identifiable, Equatable {
    let id: String
    var command: String
    var output: String = ""
    var isRunning = true
    var exitCode: Int?
    var pid: Int32 = 0
    var collapsed = true
}

/// A tool call awaiting user approval (ask-before-run).
struct ToolApproval: Identifiable {
    let id: String
    let command: String
}

struct SidebarConversation: Identifiable, Equatable {
    let id: String
    var title: String
    var createdAt: Double
    var updatedAt: Double
    var pinned: Bool
    var messageCount: Int
    var profileID: String?
    var model: String?
    /// Per-conversation thinking effort (nil/"low"/"medium"/"high", pass 4c).
    var thinking: String?

    static func == (lhs: SidebarConversation, rhs: SidebarConversation) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.pinned == rhs.pinned
            && lhs.updatedAt == rhs.updatedAt && lhs.messageCount == rhs.messageCount
            && lhs.profileID == rhs.profileID && lhs.model == rhs.model && lhs.thinking == rhs.thinking
    }
}

/// Per-conversation model pin (pass 4 switcher).
struct ModelOverride: Equatable {
    let profileID: String
    let model: String
}

/// What the composer model pill displays.
struct EffectiveModelPill: Equatable {
    let profileID: String
    let profileName: String
    let model: String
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
    @Published var toolCards: [String: ToolCardState] = [:]
    @Published var toolAwaitingApproval: ToolApproval?
    /// Model pin of the loaded conversation (nil → follow app default).
    @Published var conversationModelOverride: ModelOverride?
    /// Override chosen before the conversation exists (new chat); applied on
    /// first send and persisted once the conversation id is known.
    @Published var pendingModelOverride: ModelOverride?
    /// Non-fatal notice (e.g. "tool calls disabled for this model").
    @Published var infoText: String?
    /// Per-conversation thinking effort: nil/"low"/"medium"/"high" (pass 4c).
    @Published var thinkingEffort: String?
    /// Images staged in the composer, not yet sent (pass 4d).
    @Published var pendingAttachments: [PendingAttachment] = []

    /// Sequential execution of the tool calls of one assistant turn.
    private var toolQueue: [String] = []
    private var toolResults: [(id: String, exitCode: Int, output: String)] = []
    /// Agent-loop depth guard: consecutive tool rounds in this turn.
    private var toolRounds = 0

    private var streamHandle: UInt64?
    /// Coalesces high-frequency deltas into ~30ms UI updates while the raw
    /// text stays authoritative for persistence.
    private var pendingFlush = false
    private var lastHapticAt = Date.distantPast

    var conversationTitle: String {
        conversations.first { $0.id == conversationID }?.title ?? "Chat"
    }

    /// Effective capabilities of the current conversation's model (pass 4c).
    var effectiveCaps: ModelCaps {
        guard let profile = ProfileStore.shared.activeProfile else {
            return ModelCaps(vision: false, thinking: false, tools: true, contextWindow: 0)
        }
        let modelID = conversationModelOverride?.model ?? profile.model
        return (try? YoaCoreService.shared.core.modelCapabilities(profileId: profile.id, model: modelID))
            ?? ModelCaps(vision: false, thinking: false, tools: true, contextWindow: 0)
    }

    /// Set the per-conversation thinking mode and persist it (pass 4c).
    func setThinkingEffort(_ effort: String?) {
        thinkingEffort = effort
        guard let id = conversationID else { return }
        let core = YoaCoreService.shared.core
        Task { try? core.setConversationThinking(conversationId: id, thinking: effort) }
    }

    func load(conversationID: String?) {
        self.conversationID = conversationID
        rows = []
        toolCards = [:]
        toolQueue = []
        toolResults = []
        toolRounds = 0
        conversationModelOverride = nil
        pendingModelOverride = nil
        guard let id = conversationID else { return }
        Task {
            let core = YoaCoreService.shared.core
            let msgs = try? core.getMessages(conversationId: id)
            var newRows: [ChatRow] = []
            for m in msgs ?? [] {
                if m.role == "toolcall-placeholder" { continue }
                if let tj = m.toolCallsJson {
                    for call in toolCalls(fromJSON: tj) {
                        newRows.append(ChatRow(id: call.id, role: "toolcall", text: call.command))
                        toolCards[call.id] = ToolCardState(
                            id: call.id, command: call.command, isRunning: false, exitCode: nil
                        )
                    }
                }
                let atts = AttachmentCodec.parse(m.attachmentsJson)
                if m.role == "user" || m.role == "assistant",
                   !m.content.isEmpty || !atts.isEmpty {
                    newRows.append(
                        ChatRow(id: m.id, role: m.role, text: m.content, attachments: atts)
                    )
                }
                if m.role == "tool" {
                    // Tool result text is visible inside its card; skip row.
                    continue
                }
            }
            rows = newRows
                if let summary = try? core.listConversations().first(where: { $0.id == id }) {
                    if let pid = summary.profileId, let model = summary.model {
                        conversationModelOverride = ModelOverride(profileID: pid, model: model)
                    }
                    thinkingEffort = summary.thinking
                }
        }
    }

    private struct ParsedToolCall {
        let id: String
        let command: String
    }

    private func toolCalls(fromJSON json: String) -> [ParsedToolCall] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { call in
            guard let id = call["id"] as? String,
                  let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String, name == "run_shell",
                  let args = function["arguments"] as? String,
                  let argObj = try? JSONSerialization.jsonObject(with: Data(args.utf8))
                  as? [String: Any],
                  let command = argObj["command"] as? String
            else { return nil }
            return ParsedToolCall(id: id, command: command)
        }
    }

    func startNewChat() {
        streamHandle = nil
        conversationID = nil
        rows = []
        errorText = nil
        isGenerating = false
        sidebarOpen = false
        toolCards = [:]
        toolQueue = []
        toolResults = []
        toolRounds = 0
        toolAwaitingApproval = nil
        conversationModelOverride = nil
        pendingModelOverride = nil
    }

    // MARK: - conversation management (M2)

    func loadConversations() {
        Task {
            let list = try? YoaCoreService.shared.core.listConversations()
                conversations = (list ?? []).map { s in
                    SidebarConversation(
                        id: s.id, title: s.title, createdAt: s.createdAt,
                        updatedAt: s.updatedAt, pinned: s.pinned, messageCount: Int(s.messageCount),
                        profileID: s.profileId, model: s.model, thinking: s.thinking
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
                stash = msgs
                    .filter { $0.role == "user" || $0.role == "assistant" }
                    .map { ($0.role, $0.content) }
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
            if let newID = try? core.createConversation(title: deletion.summary.title) {
                for msg in deletion.messages {
                    _ = try? core.appendMessage(
                        conversationId: newID, role: msg.role,
                        content: msg.content, toolCallId: nil,
                        attachmentsJson: nil
                    )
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

    /// Ask the model to distill a conversation into memory facts (M4).
    func summarizeToMemory(_ id: String) {
        guard let profile = ProfileStore.shared.activeProfile else {
            errorText = "No provider profile configured."
            return
        }
        let core = YoaCoreService.shared.core
        Task {
            guard let summary = try? core.summarizeConversation(
                profile: ProfileStore.shared.ffiProfile(profile),
                conversationId: id
            ) else {
                errorText = "Summarization failed."
                return
            }
            let facts = summary
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("-") || (!$0.isEmpty && !$0.contains("\n")) }
            for fact in facts where !fact.isEmpty {
                let line = fact.hasPrefix("-") ? String(fact.dropFirst()).trimmingCharacters(in: .whitespaces) : fact
                if !line.isEmpty {
                    _ = try? core.addMemory(content: line, sourceConversationId: id)
                }
            }
            Haptics.notify(.success)
        }
    }

    // MARK: - sending

    /// The provider profile + model the next turn uses, honoring the
    /// per-conversation pin (or the pending pin chosen on a new chat).
    func resolveEffectiveProfile() -> (profile: YoaProfile, modelOverride: String?) {
        let store = ProfileStore.shared
        let override = pendingModelOverride ?? conversationModelOverride
        if let override, let profile = store.profiles.first(where: { $0.id == override.profileID }) {
            return (profile, override.model)
        }
        return (store.activeProfile ?? .makeDefault(), nil)
    }

    var effectiveModelPill: EffectiveModelPill {
        let (profile, modelOverride) = resolveEffectiveProfile()
        return EffectiveModelPill(
            profileID: profile.id,
            profileName: profile.name,
            model: modelOverride ?? profile.model
        )
    }

    /// Pin the current conversation (or the next new chat) to a model.
    func setConversationModel(profileID: String, modelID: String) {
        let override = ModelOverride(profileID: profileID, model: modelID)
        pendingModelOverride = nil
        let core = YoaCoreService.shared.core
        // Capability gate: models without tool support get their tool calls
        // stripped for this conversation (warned via the info banner).
        if let caps = try? core.modelCapabilities(profileId: profileID, model: modelID), !caps.tools {
            infoText = "Tool calls are disabled for \(modelID) (no tool support)."
        } else {
            infoText = nil
        }
        guard let id = conversationID else {
            pendingModelOverride = override
            return
        }
        conversationModelOverride = override
        if let idx = conversations.firstIndex(where: { $0.id == id }) {
            conversations[idx].profileID = profileID
            conversations[idx].model = modelID
        }
        Task {
            try? core.setConversationModel(
                conversationId: id, profileId: profileID, model: modelID
            )
        }
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || hasReadyAttachments, !isGenerating, !isEncodingAttachments
        else { return }

        let ready = pendingAttachments
        pendingAttachments = []

        Haptics.impact(.medium)
        rows.append(
            ChatRow(
                id: UUID().uuidString, role: "user", text: text,
                attachments: ready.map {
                    ChatAttachment(
                        id: $0.id, kind: $0.kind, dataUrl: $0.dataUrl ?? "",
                        name: $0.name, text: $0.text
                    )
                }
            )
        )
        appendStreamPlaceholder()
        isGenerating = true
        errorText = nil
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        VMLog.log("send: stream started")
        VMLog.touch()
        startTurnWatchdog()

        let (profile, modelOverride) = resolveEffectiveProfile()
        let callbacks = makeCallbacks()
        let core = YoaCoreService.shared.core
        let modelID = modelOverride ?? profile.model
        let caps = (try? core.modelCapabilities(profileId: profile.id, model: modelID))
            ?? ModelCaps(vision: false, thinking: false, tools: true, contextWindow: 0)
        infoText = nil
        let tools = AppSettings.sandboxToolsEnabled && caps.tools
        toolRounds = 0
        streamHandle = core.chatStream(
            profile: ProfileStore.shared.ffiComposedProfile(profile, modelOverride: modelOverride),
            conversationId: conversationID,
            userText: text,
            toolsEnabled: tools,
            thinking: thinkingEffort,
            attachmentsJson: AttachmentCodec.json(ready),
            callbacks: callbacks
        )
    }

    // MARK: - attachments (pass 4d)

    var hasReadyAttachments: Bool {
        pendingAttachments.contains { $0.dataUrl != nil }
    }

    var isEncodingAttachments: Bool {
        pendingAttachments.contains { $0.isEncoding }
    }

    /// Downscale + encode in the background; the staged placeholder shows a
    /// spinner and drops itself if the source cannot be decoded.
    func stageImage(_ data: Data) {
        let id = UUID().uuidString
        let thumb = AttachmentCodec.thumbnail(from: data)
        pendingAttachments.append(
            PendingAttachment(id: id, dataUrl: nil, thumb: thumb, isEncoding: true)
        )
        Task.detached(priority: .userInitiated) {
            let url = AttachmentCodec.imageDataUrl(from: data)
            await MainActor.run {
                guard let idx = self.pendingAttachments.firstIndex(where: { $0.id == id })
                else { return }
                if let url {
                    self.pendingAttachments[idx].dataUrl = url
                    self.pendingAttachments[idx].isEncoding = false
                } else {
                    self.pendingAttachments.remove(at: idx)
                }
            }
        }
    }

    func removePendingAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// Stages an extracted-text document (PDF text layer). Scanned PDFs are
    /// rejected here with an info notice when the model has no vision cap.
    func stageDocument(name: String, text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let trimmed = text.count > FileAttachment.maxPdfChars
            ? String(text.prefix(FileAttachment.maxPdfChars)) + "\n…(truncated)"
            : text
        pendingAttachments.append(
            PendingAttachment(
                id: UUID().uuidString, kind: "document", name: name,
                text: trimmed, isEncoding: false
            )
        )
    }

    /// Handles one picked/attached file URL (security-scoped): images reuse
    /// the image pipeline, PDFs take text or page images, videos become
    /// keyframes. `visionAllowed` is false for models without the vision cap.
    func stageFile(at url: URL, visionAllowed: Bool) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "webp", "gif", "bmp", "tiff":
            if let data = try? Data(contentsOf: url) { stageImage(data) }
        case "pdf":
            let result = FileAttachment.pdf(at: url, visionAllowed: visionAllowed)
            if let text = result.text {
                stageDocument(name: url.lastPathComponent, text: text)
            } else if result.isScanned {
                if visionAllowed {
                    for data in result.pageImages { stageImage(data) }
                    infoText = "Scanned PDF attached as page images."
                } else {
                    infoText = "Scanned PDF needs a vision model — switch model to attach it."
                }
            } else {
                infoText = "Could not read text from that PDF."
            }
        case "mov", "mp4", "m4v", "avi", "webm":
            let frames = FileAttachment.videoKeyframesData(at: url)
            if frames.isEmpty {
                infoText = "Could not read frames from that video."
            } else {
                for data in frames { stageImage(data) }
                infoText = "Attached \(frames.count) video keyframes."
            }
        default:
            infoText = "Unsupported file type: \(url.pathExtension)."
        }
    }

    func pasteImageFromClipboard() {
        guard let image = UIPasteboard.general.image else { return }
        let data = image.jpegData(compressionQuality: 0.95)
            ?? image.pngData()
        if let data { stageImage(data) }
    }

    private func appendStreamPlaceholder() {
        rows.append(ChatRow(id: "streaming", role: "assistant", text: "", isStreaming: true))
    }

    private func makeCallbacks() -> StreamCallbacksBridge {
        StreamCallbacksBridge(
            onDelta: { [weak self] text in self?.appendDelta(text) },
            onReasoning: { [weak self] text in self?.appendReasoning(text) },
            onDone: { [weak self] payload in self?.finishStream(payload) },
            onError: { [weak self] message in self?.fail(message) },
            onToolEvent: { [weak self] kind, payload in
                self?.toolEvent(kind: kind, payload: payload)
            }
        )
    }

    func stop() {
        if let handle = streamHandle {
            YoaCoreService.shared.core.cancelStream(handleId: handle)
        }
        streamHandle = nil
        for (id, card) in toolCards where card.isRunning && card.pid != 0 {
            YOASandbox.killProcess(card.pid)
            toolCards[id]?.isRunning = false
        }
        toolQueue = []
        toolAwaitingApproval = nil
        isGenerating = false
        Haptics.notify(.warning)
    }

    // MARK: - stream event handling

    /// The in-flight streaming row, wherever it sits in the list. Tool-call
    /// cards are appended mid-stream, so the streaming row is not always the
    /// last one.
    private var streamingRowIndex: Int? {
        rows.lastIndex(where: { $0.isStreaming })
    }

    private func appendDelta(_ text: String) {
        guard let idx = streamingRowIndex else { return }
        rows[idx].text += text
        VMLog.touch()
        flushThrottled()
    }

    private func appendReasoning(_ text: String) {
        guard let idx = streamingRowIndex else { return }
        if rows[idx].reasoningStarted == nil {
            rows[idx].reasoningStarted = Date()
            VMLog.log("stream: first reasoning delta")
        }
        rows[idx].reasoning += text
        VMLog.touch()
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
            if let id = conversationID, let pending = pendingModelOverride {
                // Persist the pre-send model pin to the fresh conversation.
                conversationModelOverride = pending
                pendingModelOverride = nil
                let core = YoaCoreService.shared.core
                Task {
                    try? core.setConversationModel(
                        conversationId: id, profileId: pending.profileID, model: pending.model
                    )
                }
            }
        }
        let reasoning = payload["reasoning"] as? String ?? ""
        let messageID = payload["message_id"] as? String ?? UUID().uuidString
        if let idx = streamingRowIndex {
            rows[idx] = ChatRow(
                id: messageID, role: "assistant", text: content, reasoning: reasoning,
                isStreaming: false
            )
        } else if !content.isEmpty, !rows.contains(where: { $0.id == messageID }) {
            rows.append(ChatRow(id: messageID, role: "assistant", text: content, reasoning: reasoning))
        }
        VMLog.log("stream done: finish=\(payload["finish_reason"] as? String ?? "stop") len=\(content.count)")
        // finish haptic, throttled so rapid regenerations don't buzz-spam
        if Date().timeIntervalSince(lastHapticAt) > 0.8 {
            Haptics.notify(.success)
            lastHapticAt = Date()
        }
        loadConversations()

        if payload["finish_reason"] as? String == "tool_calls",
           let calls = payload["tool_calls"] as? [[String: Any]] {
            for call in calls {
                guard let id = call["id"] as? String, toolCards[id] != nil else { continue }
                toolQueue.append(id)
            }
            toolResults = []
            advanceToolQueue()
        }
    }

    private func fail(_ message: String) {
        isGenerating = false
        streamHandle = nil
        errorText = message
        VMLog.log("fail: \(message)")
        // Drop the empty streaming placeholder if it never got content.
        if let idx = rows.indices.last, rows[idx].isStreaming, rows[idx].text.isEmpty {
            rows.remove(at: idx)
        }
        Haptics.notify(.error)
    }

    private func toolEvent(kind: String, payload: String) {
        guard kind == "requested",
              let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String,
              let name = obj["name"] as? String
        else { return }
        guard name == "run_shell" else {
            rows.append(ChatRow(id: id, role: "tool", text: "unsupported tool: \(name)"))
            return
        }
        let command = (obj["arguments"] as? String).flatMap { args -> String? in
            (try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any])?["command"]
                as? String
        } ?? ""
        rows.append(ChatRow(id: id, role: "toolcall", text: id))
        toolCards[id] = ToolCardState(id: id, command: command)
        VMLog.log("tool requested \(id) cmd=\(command.prefix(48))")
    }

    // MARK: - agent loop (M5)

    private func advanceToolQueue() {
        guard toolAwaitingApproval == nil else {
            VMLog.log("queue: waiting for approval, \(toolQueue.count) queued")
            return
        }
        guard !toolQueue.isEmpty else {
            VMLog.log("queue: empty -> continue conversation")
            continueConversationWithResults()
            return
        }
        let next = toolQueue.removeFirst()
        VMLog.log("queue: running tool \(next)")
        if AppSettings.askBeforeRun {
            toolAwaitingApproval = ToolApproval(
                id: next, command: toolCards[next]?.command ?? ""
            )
            Haptics.notify(.warning)
        } else {
            runToolCard(next)
        }
    }

    func approveTool() {
        guard let approval = toolAwaitingApproval else { return }
        toolAwaitingApproval = nil
        runToolCard(approval.id)
    }

    func denyTool() {
        guard let approval = toolAwaitingApproval else { return }
        toolAwaitingApproval = nil
        var card = toolCards[approval.id] ?? ToolCardState(id: approval.id, command: approval.command)
        card.isRunning = false
        card.exitCode = -2
        card.output = "Denied by user."
        toolCards[approval.id] = card
        toolResults.append((approval.id, -2, "User denied the command."))
        advanceToolQueue()
    }

    /// Executes one approved run_shell card in the sandbox.
    func runToolCard(_ id: String) {
        guard var card = toolCards[id] else {
            advanceToolQueue()
            return
        }
        guard YOASandbox.state != .disabled else {
            card.isRunning = false
            card.exitCode = -1
            card.output = "Sandbox is disabled in Settings."
            toolCards[id] = card
            toolResults.append((id, -1, "Sandbox disabled."))
            advanceToolQueue()
            return
        }
        Haptics.impact(.light)
        YOASandbox.boot(progress: nil) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    VMLog.log("tool \(id): boot failed: \(error.localizedDescription)")
                    self.toolFinished(id: id, exitCode: -1, output: "Boot failed: \(error.localizedDescription)")
                    return
                }
                VMLog.log("tool \(id): boot ok, dispatching command")
                _ = YOASandbox.runCommand(
                    card.command,
                    timeout: 60,
                    lineHandler: { [weak self] line, isErr in
                        Task { @MainActor in
                            guard var c = self?.toolCards[id] else { return }
                            if !c.output.isEmpty { c.output += "\n" }
                            c.output += (isErr ? "[stderr] " : "") + line
                            self?.toolCards[id] = c
                        }
                    },
                    onStart: { [weak self] pid in
                        Task { @MainActor in
                            guard let self else { return }
                            if var c = self.toolCards[id] {
                                c.pid = pid
                                self.toolCards[id] = c
                            }
                        }
                    },
                    completion: { [weak self] exitCode, cmdError in
                        Task { @MainActor in
                            guard let self else { return }
                            VMLog.log("tool \(id): completion exit=\(exitCode) err=\(cmdError?.localizedDescription ?? "nil")")
                            var c = self.toolCards[id] ?? card
                            c.isRunning = false
                            if let cmdError, c.output.isEmpty {
                                c.output = cmdError.localizedDescription
                            }
                            self.toolCards[id] = c
                            self.toolFinished(id: id, exitCode: Int(exitCode), output: c.output)
                        }
                    }
                )
                self.toolCards[id] = card
            }
        }
    }

    private func toolFinished(id: String, exitCode: Int, output: String) {
        Haptics.notify(exitCode == 0 ? .success : .warning)
        toolResults.append((id, exitCode, output))
        advanceToolQueue()
    }

    /// All tool calls of the turn resolved: persist results, stream again.
    private func continueConversationWithResults() {
        guard let convID = conversationID else { return }
        toolRounds += 1
        let roundLimit = AppSettings.toolRoundLimit
        guard roundLimit == 0 || toolRounds <= roundLimit else {
            errorText = "Stopped after \(roundLimit) consecutive tool rounds (adjust in Settings; 0 = unlimited)."
            return
        }
        guard ProfileStore.shared.activeProfile != nil else {
            fail("No provider profile configured.")
            return
        }
        let core = YoaCoreService.shared.core
        for result in toolResults {
            let content = "exit code: \(result.exitCode)\n\n\(result.output)"
            _ = try? core.appendMessage(
                conversationId: convID, role: "tool",
                content: content, toolCallId: result.id,
                attachmentsJson: nil
            )
        }
        toolResults = []
        appendStreamPlaceholder()
        isGenerating = true
        errorText = nil
        VMLog.log("continue: round \(toolRounds) streaming again")
        VMLog.touch()
        startTurnWatchdog()
        let (profile, modelOverride) = resolveEffectiveProfile()
        let modelID = modelOverride ?? profile.model
        let caps = (try? core.modelCapabilities(profileId: profile.id, model: modelID))
            ?? ModelCaps(vision: false, thinking: false, tools: true, contextWindow: 0)
        streamHandle = core.continueStream(
            profile: ProfileStore.shared.ffiComposedProfile(profile, modelOverride: modelOverride),
            conversationId: convID,
            toolsEnabled: AppSettings.sandboxToolsEnabled && caps.tools,
            thinking: thinkingEffort,
            callbacks: makeCallbacks()
        )
    }
}

extension ChatViewModel {
    /// Fails the turn with a visible error if no stream/tool progress happens
    /// for 120s — a silent death (dropped callback, wedged provider) should
    /// never leave a spinner forever again.
    fileprivate func startTurnWatchdog() {
        VMLog.lock.lock()
        VMLog.watchdogGeneration += 1
        let generation = VMLog.watchdogGeneration
        VMLog.lock.unlock()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            guard let self, self.isGenerating else { return }
            VMLog.lock.lock()
            let idle = Date().timeIntervalSince(VMLog.lastProgressAt)
            let stale = VMLog.watchdogGeneration == generation
            VMLog.lock.unlock()
            guard stale, idle > 110 else { return }
            VMLog.log("watchdog: no progress for \(Int(idle))s — failing turn")
            self.fail("Turn stalled: no response for 2 minutes. Try again or check the provider status.")
        }
    }
}

/// Rust→Swift callback adapter; hops every event to the main actor.
private final class StreamCallbacksBridge: StreamCallbacks {
    private let onDelta: (String) -> Void
    private let onReasoning: (String) -> Void
    private let onDone: (String) -> Void
    private let onError: (String) -> Void
    private let onToolEvent: (String, String) -> Void

    init(
        onDelta: @escaping (String) -> Void,
        onReasoning: @escaping (String) -> Void,
        onDone: @escaping (String) -> Void,
        onError: @escaping (String) -> Void,
        onToolEvent: @escaping (String, String) -> Void
    ) {
        self.onDelta = onDelta
        self.onReasoning = onReasoning
        self.onDone = onDone
        self.onError = onError
        self.onToolEvent = onToolEvent
    }

    func onDelta(text: String) {
        Task { @MainActor in onDelta(text) }
    }

    func onReasoning(text: String) {
        Task { @MainActor in onReasoning(text) }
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
