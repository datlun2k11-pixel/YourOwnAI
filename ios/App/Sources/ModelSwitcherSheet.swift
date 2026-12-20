// ModelSwitcherSheet — in-chat model + provider-profile switcher (pass 4).
// Reads the Rust model cache (instant, offline), badges New/Unavailable and
// capabilities, supports favorites + recently used, per-conversation pins,
// per-model capability overrides, and "Set as default for new chats".

import SwiftUI

struct ModelSwitcherSheet: View {
    @ObservedObject var model: ChatViewModel
    var onManageProviders: () -> Void

    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var switcher = ModelSwitcherStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var capsEditor: CapsEditorTarget?

    struct CapsEditorTarget: Identifiable {
        let profileID: String
        let modelID: String
        var id: String { "\(profileID)|\(modelID)" }
    }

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
            .searchable(
                text: $search,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search models"
            )
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .onAppear {
                switcher.reloadCacheAll(for: store.profiles)
                loadIfNeeded(for: store.profiles)
                for profile in store.profiles {
                    switcher.markSeen(profileID: profile.id)
                }
            }
            .sheet(item: $capsEditor) { target in
                ModelCapsEditorSheet(profileID: target.profileID, modelID: target.modelID)
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// First open of a profile with no cache: kick a refresh.
    private func loadIfNeeded(for profiles: [YoaProfile]) {
        for profile in profiles
        where (switcher.entries[profile.id] ?? []).isEmpty
            && !switcher.loading.contains(profile.id) {
            switcher.refresh(profile, announce: false)
        }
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

    private var profileSections: some View {
        ForEach(orderedProfiles, id: \.id) { profile in
            Section {
                if switcher.failed.contains(profile.id) {
                    failedRow(profile)
                } else if let rows = switcher.entries[profile.id] {
                    ForEach(filtered(rows, search: search)) { entry in
                        modelRow(profile: profile, modelID: entry.id)
                    }
                    if filtered(rows, search: search).isEmpty {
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

    /// Default profile first, the rest in saved order.
    private var orderedProfiles: [YoaProfile] {
        let active = store.activeProfileID
        return store.profiles.filter { $0.id == active }
            + store.profiles.filter { $0.id != active }
    }

    private func filtered(_ rows: [ModelSwitcherStore.Entry], search: String) -> [ModelSwitcherStore.Entry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.id.localizedCaseInsensitiveContains(q) }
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
        let entry = switcher.entries[profile.id]?.first { $0.id == modelID }
        return Button {
            select(profile, modelID)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: active ? "checkmark" : "circle.dotted")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(active ? Color.accentColor : Color(.systemGray3))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(modelID)
                        .font(.subheadline)
                        .lineLimit(2)
                    badges(for: entry)
                }
                Spacer()
                Button {
                    switcher.toggleFavorite(profile.id, modelID)
                } label: {
                    Image(systemName: switcher.isFavorite(profile.id, modelID) ? "star.fill" : "star")
                        .font(.footnote)
                        .foregroundStyle(
                            switcher.isFavorite(profile.id, modelID) ? Color.yellow : Color(.systemGray3)
                        )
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
            Button {
                capsEditor = CapsEditorTarget(profileID: profile.id, modelID: modelID)
            } label: {
                Label("Edit capabilities", systemImage: "slider.horizontal.3")
            }
        }
    }

    @ViewBuilder
    private func badges(for entry: ModelSwitcherStore.Entry?) -> some View {
        if let entry {
            HStack(spacing: 4) {
                if entry.isNew {
                    badge("New", color: .green)
                }
                if entry.unavailable {
                    badge("Unavailable", color: .red)
                }
                if entry.caps.vision {
                    badge("Vision", color: .accentColor)
                }
                if entry.caps.thinking {
                    badge("Thinking", color: .purple)
                }
                if entry.caps.tools {
                    badge("Tools", color: .teal)
                }
                if entry.caps.contextWindow > 0 {
                    Text(Self.contextLabel(Int(entry.caps.contextWindow)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
    }

    /// "131072 → 128K", "1000000 → 1M".
    static func contextLabel(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let m = Double(tokens) / 1_000_000
            return m == m.rounded() ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        if tokens >= 1000 {
            let k = Double(tokens) / 1000
            return k == k.rounded() ? "\(Int(k))K" : String(format: "%.1fK", k)
        }
        return "\(tokens)"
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
                    switcher.refreshAll(for: store.profiles)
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

/// Per-model capability overrides (pass 4): context window, vision, thinking
/// and tools, backed by the Rust model_caps table.
struct ModelCapsEditorSheet: View {
    let profileID: String
    let modelID: String

    @Environment(\.dismiss) private var dismiss
    @State private var vision = false
    @State private var thinking = false
    @State private var tools = true
    @State private var contextText = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Vision (image input)", isOn: $vision)
                    Toggle("Thinking / reasoning", isOn: $thinking)
                    Toggle("Tool calls", isOn: $tools)
                    TextField("Context window (tokens)", text: $contextText)
                        .keyboardType(.numberPad)
                } header: {
                    Text("Capabilities for \(modelID)")
                } footer: {
                    Text(
                        "Values are inferred from the model name; override anything the provider reports wrong. Context window powers the chat context meter."
                    )
                }
            }
            .navigationTitle("Model capabilities")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .onAppear { load() }
        }
        .presentationDetents([.medium])
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let core = YoaCoreService.shared.core
        if let caps = try? core.modelCapabilities(profileId: profileID, model: modelID) {
            vision = caps.vision
            thinking = caps.thinking
            tools = caps.tools
            if caps.contextWindow > 0 {
                contextText = "\(caps.contextWindow)"
            }
        }
    }

    private func save() {
        let core = YoaCoreService.shared.core
        let window = UInt32(contextText.trimmingCharacters(in: .whitespaces)) ?? 0
        try? core.setModelCapabilities(
            profileId: profileID,
            model: modelID,
            vision: vision,
            thinking: thinking,
            tools: tools,
            contextWindow: window
        )
        ModelSwitcherStore.shared.reloadCacheAll(for: ProfileStore.shared.profiles)
        Haptics.notify(.success)
        dismiss()
    }
}

#Preview {
    ModelSwitcherSheet(model: ChatViewModel(), onManageProviders: {})
}
