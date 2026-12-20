// ModelSwitcherStore — model data for the in-chat switcher. Reads the
// Rust-backed per-profile cache (pass 4) for instant offline lists and
// refreshes via /models: auto on foreground when stale (interval from
// Settings), on profile save, and on the manual Refresh button. Diff
// results surface as the "N new models" banner.

import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class ModelSwitcherStore: ObservableObject {
    static let shared = ModelSwitcherStore()

    private static let favoritesKey = "yoa.modelFavorites.v1"
    private static let recentsKey = "yoa.modelRecents.v1"

    /// One switcher row: cached model + effective capabilities.
    struct Entry: Identifiable, Equatable {
        let id: String
        let isNew: Bool
        let unavailable: Bool
        let caps: ModelCaps
    }

    struct Announcement: Equatable {
        let profileName: String
        let count: Int
    }

    /// profileID → cached entries (empty until first refresh).
    @Published var entries: [String: [Entry]] = [:]
    @Published var loading: Set<String> = []
    @Published var failed: Set<String> = []
    /// "profileID|model" pairs pinned at the top of the switcher.
    @Published var favorites: Set<String>
    /// "profileID|model" pairs, most recent first (cap 8).
    @Published var recents: [String]
    /// Latest diff worth announcing (banner); nil once viewed.
    @Published var announcement: Announcement?

    private init() {
        let d = UserDefaults.standard
        favorites = Set(d.stringArray(forKey: Self.favoritesKey) ?? [])
        recents = d.stringArray(forKey: Self.recentsKey) ?? []
    }

    // MARK: - cache reads

    func reloadCache(for profile: YoaProfile) {
        let core = YoaCoreService.shared.core
        Task.detached { [weak self] in
            let cached = try? core.listCachedModels(profileId: profile.id)
            let ui: [Entry] = (cached ?? []).map { m in
                let caps = (try? core.modelCapabilities(
                    profileId: profile.id, model: m.id
                )) ?? ModelCaps(vision: false, thinking: false, tools: true, contextWindow: 0)
                return Entry(id: m.id, isNew: m.isNew, unavailable: m.unavailable, caps: caps)
            }
            await MainActor.run {
                guard let self else { return }
                self.entries[profile.id] = ui
                if ui.isEmpty { self.failed.insert(profile.id) } else { self.failed.remove(profile.id) }
            }
        }
    }

    func reloadCacheAll(for profiles: [YoaProfile]) {
        for profile in profiles {
            reloadCache(for: profile)
        }
    }

    // MARK: - refresh

    func refresh(_ profile: YoaProfile, announce: Bool = true) {
        let core = YoaCoreService.shared.core
        let ffi = ProfileStore.shared.ffiProfile(profile)
        loading.insert(profile.id)
        failed.remove(profile.id)
        Task.detached { [weak self] in
            // refresh_models blocks (runtime.block_on) — keep it off main.
            let result = try? core.refreshModels(profile: ffi)
            await MainActor.run {
                guard let self else { return }
                self.loading.remove(profile.id)
                if let result {
                    self.failed.remove(profile.id)
                    if announce, !result.added.isEmpty {
                        self.announcement = Announcement(
                            profileName: profile.name,
                            count: result.added.count
                        )
                        Self.maybeNotify(profileName: profile.name, count: result.added.count)
                    }
                } else {
                    // Silent failure: cached list stays; manual refresh shows
                    // the retry row.
                    if (self.entries[profile.id] ?? []).isEmpty {
                        self.failed.insert(profile.id)
                    }
                }
                self.reloadCache(for: profile)
            }
        }
    }

    func refreshAll(for profiles: [YoaProfile], announce: Bool = true) {
        for profile in profiles {
            refresh(profile, announce: announce)
        }
    }

    /// Foreground trigger: refresh profiles whose cache is older than the
    /// configured interval. Never blocks chat; failures stay silent.
    func autoRefreshIfNeeded(for profiles: [YoaProfile]) {
        guard AppSettings.modelsAutoRefresh else { return }
        let interval = TimeInterval(AppSettings.modelsRefreshIntervalHours) * 3600
        let now = Date().timeIntervalSince1970
        let core = YoaCoreService.shared.core
        for profile in profiles {
            let last = core.lastModelsRefresh(profileId: profile.id)
            if last == 0 || now - last > interval {
                refresh(profile)
            }
        }
    }

    func markSeen(profileID: String) {
        let core = YoaCoreService.shared.core
        Task.detached {
            try? core.markModelsSeen(profileId: profileID)
        }
    }

    // MARK: - favorites / recents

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

    // MARK: - optional local notification

    private nonisolated static func maybeNotify(profileName: String, count: Int) {
        guard AppSettings.modelsNotify else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = "New models on \(profileName)"
            content.body = "\(count) new model\(count == 1 ? "" : "s") available. Open YourOwnAI to view."
            let request = UNNotificationRequest(
                identifier: "yoa.models.\(profileName).\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    nonisolated static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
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
