// ProvidersListView — provider profiles with active checkmark, add/delete.

import SwiftUI

struct ProvidersListView: View {
    @ObservedObject private var store = ProfileStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(footer: "API keys are stored in the iOS Keychain and never leave this device.") {
                    ForEach(Array(store.profiles.enumerated()), id: \.element.id) { index, profile in
                        if index > 0 { SettingsDivider() }
                        providerRow(profile)
                    }
                    SettingsDivider()
                    NavigationLink {
                        ProfileEditView(profile: .makeDefault(), isNew: true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(.tint)
                                .frame(width: DS.iconColumn)
                            Text("Add provider")
                                .font(.body)
                                .foregroundStyle(.tint)
                            Spacer()
                        }
                        .padding(.horizontal, DS.hPadding)
                        .frame(minHeight: DS.rowMinHeight)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Providers")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func providerRow(_ profile: YoaProfile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: DS.iconColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.body)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                Text(profile.model)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if profile.id == store.activeProfileID {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, DS.hPadding)
        .frame(minHeight: DS.rowMinHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            store.activeProfileID = profile.id
            Haptics.selection()
        }
        .contextMenu {
            NavigationLink {
                ProfileEditView(profile: profile, isNew: false)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.delete(profile)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Provider \(profile.name), model \(profile.model)\(profile.id == store.activeProfileID ? ", active" : "")")
        .accessibilityHint("Double tap to activate, long press to edit or delete")
    }
}

#Preview {
    NavigationStack { ProvidersListView() }
}
