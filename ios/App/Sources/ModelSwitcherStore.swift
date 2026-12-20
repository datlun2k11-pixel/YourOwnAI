// ModelSwitcherStore — per-profile model lists (live /models fetch for now;
// milestone (b) replaces this with the Rust-backed cache + diffing), plus
// favorites and recently-used tracking for the in-chat switcher.

import Foundation
import SwiftUI

@MainActor
final class ModelSwitcherStore: ObservableObject {
    static let shared = ModelSwitcherStore()

    private static let favoritesKey = "yoa.modelFavorites.v1"
    private static let recentsKey = "yoa.modelRecents.v1"

    /// profileID → model ids (insertion order from the provider).
    @Published var models: [String: [String]] = [:]
    @Published var loading: Set<String> = []
    @Published var failed: Set<String> = []
    /// "profileID|model" pairs pinned at the top of the switcher.
    @Published var favorites: Set<String>
    /// "profileID|model" pairs, most recent first (cap 8).
    @Published var recents: [String]

    private init() {
        let d = UserDefaults.standard
        favorites = Set(d.stringArray(forKey: Self.favoritesKey) ?? [])
        recents = d.stringArray(forKey: Self.recentsKey) ?? []
    }

    func loadIfNeeded(for profiles: [YoaProfile]) {
        for profile in profiles where models[profile.id] == nil {
            if loading.contains(profile.id) { continue }
            fetch(profile)
        }
    }

    func refresh(_ profile: YoaProfile) {
        fetch(profile)
    }

    private func fetch(_ profile: YoaProfile) {
        let core = YoaCoreService.shared.core
        let ffi = ProfileStore.shared.ffiProfile(profile)
        loading.insert(profile.id)
        failed.remove(profile.id)
        Task.detached { [weak self] in
            // fetch_models blocks (runtime.block_on) — keep it off the main
            // actor; the UniFFI object is thread-safe (SQLite mutex + runtime).
            let ids = try? core.fetchModels(profile: ffi)
            await MainActor.run {
                guard let self else { return }
                self.loading.remove(profile.id)
                if let ids, !ids.isEmpty {
                    self.models[profile.id] = ids
                } else {
                    self.failed.insert(profile.id)
                }
            }
        }
    }

    func isFavorite(_ profileID: String, _ model: String) -> Bool {
        favorites.contains(Self.key(profileID, model))
    }

    func toggleFavorite(_ profileID: String, _ model: String) {
        let key = Self.key(profileID, model)
        if favorites.contains(key) {
            favorites.remove(key)
        } else {
            favorites.insert(key)
            Haptics.selection()
        }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: Self.favoritesKey)
    }

    func noteUsed(_ profileID: String, _ model: String) {
        let key = Self.key(profileID, model)
        recents.removeAll { $0 == key }
        recents.insert(key, at: 0)
        if recents.count > 8 {
            recents = Array(recents.prefix(8))
        }
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    static func key(_ profileID: String, _ model: String) -> String {
        "\(profileID)|\(model)"
    }

    static func parse(_ key: String) -> (profileID: String, model: String)? {
        guard let idx = key.firstIndex(of: "|") else { return nil }
        let profileID = String(key[key.startIndex..<idx])
        let model = String(key[key.index(after: idx)...])
        guard !profileID.isEmpty, !model.isEmpty else { return nil }
        return (profileID, model)
    }
}

/// Deterministic accent hue per provider profile (pill dot + section color).
func profileHue(_ id: String) -> Double {
    var hash = 5381
    for byte in id.utf8 {
        hash = ((hash &* 33) &+ Int(byte)) & 0xFFFF
    }
    return Double(hash % 1000) / 1000.0
}
