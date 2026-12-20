// ModelSwitcherSheet — in-chat model + provider-profile switcher (pass 4).
// Sections grouped by provider profile, live /models listing (cache lands in
// milestone (b)), favorites + recently used, per-conversation scoping, and
// "Set as default for new chats".

import SwiftUI

struct ModelSwitcherSheet: View {
    @ObservedObject var model: ChatViewModel
    var onManageProviders: () -> Void

    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var switcher = ModelSwitcherStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty, !switcher.favorites.isEmpty {
                    favoritesSection
                }
                if search.isEmpty, !switcher.recents.isEmpty {
                    recentsSection
                }
                profileSections
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .onAppear {
                switcher.loadIfNeeded(for: store.profiles)
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - sections

    private var recentsSection: some View {
        Section("Recently used") {
            ForEach(switcher.recents, id: \.self) { key in
                if let pair = ModelSwitcherStore.parse(key),
                   let profile = store.profiles.first(where: { $0.id == pair.profileID }) {
                    modelRow(profile: profile, modelID: pair.model)
                }
            }
        }
    }

    private var profileSections: some View {
        ForEach(orderedProfiles, id: \.id) { profile in
            Section {
                if switcher.failed.contains(profile.id) {
                    failedRow(profile)
                } else if let ids = switcher.models[profile.id] {
                    ForEach(filtered(ids), id: \.self) { modelID in
                        modelRow(profile: profile, modelID: modelID)
                    }
                    if filtered(ids).isEmpty {
                        Text("No models match “\(search)”")
                            .foregroundStyle(.secondary)
                            .font(.footnote)
                    }
                } else if switcher.loading.contains(profile.id) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading models…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        switcher.refresh(profile)
                    } label: {
                        Label("Load models", systemImage: "arrow.clockwise")
                            .font(.footnote)
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hue: profileHue(profile.id), saturation: 0.55, brightness: 0.75))
                        .frame(width: 7, height: 7)
                    Text(profile.name)
                    if profile.id == store.activeProfileID {
                        Text("· default")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var favoritesSection: some View {
        Section("Favorites") {
            ForEach(Array(switcher.favorites).sorted(), id: \.self) { key in
                if let pair = ModelSwitcherStore.parse(key),
                   let profile = store.profiles.first(where: { $0.id == pair.profileID }) {
                    modelRow(profile: profile, modelID: pair.model)
                }
            }
        }
    }

    /// Default profile first, the rest in saved order.
    private var orderedProfiles: [YoaProfile] {
        let active = store.activeProfileID
        return store.profiles.filter { $0.id == active }
            + store.profiles.filter { $0.id != active }
    }

    private func filtered(_ ids: [String]) -> [String] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return ids }
        return ids.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private func failedRow(_ profile: YoaProfile) -> some View {
        Button {
            switcher.refresh(profile)
        } label: {
            Label("Couldn't load models — tap to retry", systemImage: "exclamationmark.arrow.circlepath")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - rows

    private func modelRow(profile: YoaProfile, modelID: String) -> some View {
        let active = isActive(profile, modelID)
        return Button {
            select(profile, modelID)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: active ? "checkmark" : "circle.dotted")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(active ? Color.accentColor : Color(.systemGray3))
                    .frame(width: 22)
                Text(modelID)
                    .font(.subheadline)
                    .lineLimit(2)
                Spacer()
                Button {
                    switcher.toggleFavorite(profile.id, modelID)
                } label: {
                    Image(systemName: switcher.isFavorite(profile.id, modelID) ? "star.fill" : "star")
                        .font(.footnote)
                        .foregroundStyle(switcher.isFavorite(profile.id, modelID) ? Color.yellow : Color(.systemGray3))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    switcher.isFavorite(profile.id, modelID) ? "Unfavorite \(modelID)" : "Favorite \(modelID)"
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                setDefault(profile, modelID)
            } label: {
                Label("Set as default for new chats", systemImage: "globe")
            }
            Button {
                switcher.toggleFavorite(profile.id, modelID)
            } label: {
                Label(
                    switcher.isFavorite(profile.id, modelID) ? "Remove from favorites" : "Add to favorites",
                    systemImage: "star"
                )
            }
        }
    }

    private func isActive(_ profile: YoaProfile, _ modelID: String) -> Bool {
        if let override = model.conversationModelOverride {
            return override.profileID == profile.id && override.model == modelID
        }
        return profile.id == store.activeProfileID && profile.model == modelID
    }

    private func select(_ profile: YoaProfile, _ modelID: String) {
        model.setConversationModel(profileID: profile.id, modelID: modelID)
        switcher.noteUsed(profile.id, modelID)
        Haptics.impact(.light)
        dismiss()
    }

    private func setDefault(_ profile: YoaProfile, _ modelID: String) {
        var updated = profile
        updated.model = modelID
        store.save(updated, apiKey: nil)
        store.activeProfileID = updated.id
        Haptics.notify(.success)
    }

    // MARK: - footer

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                Button {
                    onManageProviders()
                } label: {
                    Label("Manage providers", systemImage: "slider.horizontal.3")
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                Divider()
                    .frame(height: 20)
                Button {
                    for profile in store.profiles {
                        switcher.refresh(profile)
                    }
                    Haptics.impact(.light)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .tint(.accentColor)
        .background(.bar)
    }
}

#Preview {
    ModelSwitcherSheet(model: ChatViewModel(), onManageProviders: {})
}
