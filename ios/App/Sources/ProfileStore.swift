// App data layer: provider profiles (non-secret fields in UserDefaults,
// API keys in the Keychain) and the shared YoaCore instance.

import Foundation

/// Swift-side mirror of the Rust `ProviderProfile` minus the API key.
struct YoaProfile: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var baseURL: String
    var model: String
    var temperature: Double
    var topP: Double?
    var maxTokens: Int?
    var systemPrompt: String?
    var stream: Bool

    static func makeDefault() -> YoaProfile {
        YoaProfile(
            id: UUID().uuidString,
            name: "Default",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            temperature: 0.7,
            topP: nil,
            maxTokens: nil,
            systemPrompt: nil,
            stream: true
        )
    }
}

/// Persists profiles (never keys) and exposes the Rust core.
@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    private static let profilesKey = "yoa.profiles.v1"
    private static let activeKey = "yoa.activeProfile.v1"

    @Published var profiles: [YoaProfile] {
        didSet { persist() }
    }
    @Published var activeProfileID: String {
        didSet { UserDefaults.standard.set(activeProfileID, forKey: Self.activeKey) }
    }

    var activeProfile: YoaProfile? {
        profiles.first { $0.id == activeProfileID } ?? profiles.first
    }

    private init() {
        let defaults = UserDefaults.standard
        let loaded: [YoaProfile]
        if let data = defaults.data(forKey: Self.profilesKey),
           let decoded = try? JSONDecoder().decode([YoaProfile].self, from: data),
           !decoded.isEmpty {
            loaded = decoded
        } else {
            loaded = [.makeDefault()]
        }
        let active = defaults.string(forKey: Self.activeKey) ?? loaded[0].id
        profiles = loaded
        activeProfileID = active
    }

    func save(_ profile: YoaProfile, apiKey: String?) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if let apiKey, !apiKey.isEmpty {
            KeychainStore.setKey(apiKey, for: profile.id)
        }
        // Refresh this profile's model cache (pass 4: refresh on save).
        ModelSwitcherStore.shared.refresh(profile, announce: false)
    }

    func delete(_ profile: YoaProfile) {
        profiles.removeAll { $0.id == profile.id }
        KeychainStore.deleteKey(for: profile.id)
        if activeProfileID == profile.id {
            activeProfileID = profiles.first?.id ?? ""
        }
        if profiles.isEmpty {
            profiles = [.makeDefault()]
            activeProfileID = profiles[0].id
        }
    }

    func apiKey(for profile: YoaProfile) -> String {
        KeychainStore.key(for: profile.id) ?? ""
    }

    /// Removes every conversation (Data → Delete all chats).
    func deleteAllConversations() {
        let core = YoaCoreService.shared.core
        guard let all = try? core.listConversations() else { return }
        for c in all {
            try? core.deleteConversation(id: c.id)
        }
    }

    /// Convert to the UniFFI record, injecting the Keychain key.
    func ffiProfile(_ profile: YoaProfile) -> ProviderProfile {
        ProviderProfile(
            id: profile.id,
            name: profile.name,
            baseUrl: profile.baseURL,
            model: profile.model,
            apiKey: apiKey(for: profile),
            temperature: profile.temperature,
            topP: profile.topP,
            maxTokens: profile.maxTokens.map { UInt32($0) },
            systemPrompt: profile.systemPrompt,
            stream: profile.stream
        )
    }

    /// ffi profile with the active persona's instructions and (when enabled)
    /// memory facts composed into the system prompt. `modelOverride` swaps in
    /// the per-conversation model pin (pass 4).
    func ffiComposedProfile(_ profile: YoaProfile, modelOverride: String? = nil) -> ProviderProfile {
        var p = ffiProfile(profile)
        if let modelOverride, !modelOverride.isEmpty {
            p.model = modelOverride
        }
        var parts: [String] = []
        if let composed = PersonaStore.composeSystemPrompt(
            profile: profile, persona: PersonaStore.shared.activePersona
        ) {
            parts.append(composed)
        }
        if AppSettings.memoryEnabled,
           let memories = try? YoaCoreService.shared.core.listMemories() as? [MemoryEntry],
           !memories.isEmpty {
            let facts = memories.suffix(20)
                .map { "- " + $0.content.replacingOccurrences(of: "\n", with: " ") }
                .joined(separator: "\n")
            parts.append("Long-term memory about this user (from earlier chats):\n\(facts)")
        }
        if !parts.isEmpty {
            p.systemPrompt = parts.joined(separator: "\n\n")
        }
        return p
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }
}

/// Holds the single YoaCore instance (Rust runtime + SQLite).
@MainActor
final class YoaCoreService {
    static let shared = YoaCoreService()

    let core: YoaCore

    private init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("YourOwnAI", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("yoa.sqlite").path
        do {
            core = try YoaCore(dbPath: dbPath)
        } catch {
            // The core is essential; failing to open SQLite is unrecoverable.
            fatalError("YoaCore init failed: \(error)")
        }
    }
}
