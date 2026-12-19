// PersonaStore — named instruction presets (personas) composed with the
// profile's system prompt at send time. Built-ins are seeded once; custom
// personas are fully editable. All data lives in UserDefaults.

import Foundation
import SwiftUI

struct YoaPersona: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var icon: String
    var instructions: String
    var isBuiltIn: Bool

    static func == (lhs: YoaPersona, rhs: YoaPersona) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.instructions == rhs.instructions
            && lhs.icon == rhs.icon
    }
}

@MainActor
final class PersonaStore: ObservableObject {
    static let shared = PersonaStore()

    private static let personasKey = "yoa.personas.v1"
    private static let activeKey = "yoa.activePersona.v1"

    static let allowedIcons = [
        "sparkles", "chevron.left.forwardslash.chevron.right", "globe",
        "graduationcap", "terminal", "paintbrush", "book", "brain.head.profile",
        "scope", "hammer", "leaf", "flame",
    ]

    @Published var personas: [YoaPersona] {
        didSet { persist() }
    }
    @Published var activePersonaID: String {
        didSet { UserDefaults.standard.set(activePersonaID, forKey: Self.activeKey) }
    }

    var activePersona: YoaPersona? {
        personas.first { $0.id == activePersonaID } ?? personas.first
    }

    private init() {
        let defaults = UserDefaults.standard
        let loaded: [YoaPersona]
        if let data = defaults.data(forKey: Self.personasKey),
           let decoded = try? JSONDecoder().decode([YoaPersona].self, from: data),
           !decoded.isEmpty {
            loaded = decoded
        } else {
            loaded = Self.builtIns()
        }
        let active = defaults.string(forKey: Self.activeKey) ?? loaded[0].id
        personas = loaded
        activePersonaID = active
    }

    private static func builtIns() -> [YoaPersona] {
        [
            YoaPersona(id: "builtin.default", name: "Default", icon: "sparkles",
                       instructions: "", isBuiltIn: true),
            YoaPersona(id: "builtin.coder", name: "Coder",
                       icon: "chevron.left.forwardslash.chevron.right",
                       instructions: "You are a senior software engineer. Prefer concise, working code with brief explanations. Call out edge cases and security issues.", isBuiltIn: true),
            YoaPersona(id: "builtin.translator", name: "Translator", icon: "globe",
                       instructions: "You are a precise translator. Translate faithfully, preserve tone and formatting, and note culturally specific terms when needed.", isBuiltIn: true),
            YoaPersona(id: "builtin.tutor", name: "Tutor", icon: "graduationcap",
                       instructions: "You are a patient tutor. Explain step by step with simple examples, check understanding, and never just give the final answer without reasoning.", isBuiltIn: true),
            YoaPersona(id: "builtin.terminal", name: "Shell helper", icon: "terminal",
                       instructions: "You help craft shell commands for a busybox-based Alpine Linux sandbox. Prefer safe, non-destructive commands and explain what each flag does.", isBuiltIn: true),
        ]
    }

    func save(_ persona: YoaPersona) {
        if let idx = personas.firstIndex(where: { $0.id == persona.id }) {
            personas[idx] = persona
        } else {
            personas.append(persona)
        }
    }

    func delete(_ persona: YoaPersona) {
        guard !persona.isBuiltIn else { return }
        personas.removeAll { $0.id == persona.id }
        if activePersonaID == persona.id {
            activePersonaID = personas.first?.id ?? ""
        }
    }

    func restoreBuiltIns() {
        for builtin in Self.builtIns() where !personas.contains(where: { $0.id == builtin.id }) {
            personas.append(builtin)
        }
    }

    func resetBuiltIn(_ persona: YoaPersona) {
        guard persona.isBuiltIn,
              let original = Self.builtIns().first(where: { $0.id == persona.id })
        else { return }
        save(original)
    }

    /// Composed system prompt: profile-level instructions + active persona.
    static func composeSystemPrompt(profile: YoaProfile, persona: YoaPersona?) -> String? {
        var parts: [String] = []
        if let s = profile.systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !s.isEmpty {
            parts.append(s)
        }
        if let p = persona?.instructions.trimmingCharacters(in: .whitespacesAndNewlines),
           !p.isEmpty {
            parts.append(p)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(personas) {
            UserDefaults.standard.set(data, forKey: Self.personasKey)
        }
    }
}
