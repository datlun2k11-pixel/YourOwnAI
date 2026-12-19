// InstructionsView — per-provider custom instructions (system prompt).

import SwiftUI

struct InstructionsView: View {
    @ObservedObject private var store = ProfileStore.shared

    private var binding: Binding<String> {
        Binding(
            get: { store.activeProfile?.systemPrompt ?? "" },
            set: { newValue in
                if var active = store.activeProfile {
                    active.systemPrompt = newValue.isEmpty ? nil : newValue
                    store.save(active, apiKey: nil)
                }
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(
                    footer: "Applied to every chat with \(store.activeProfile?.name ?? "the active provider"). The active persona's instructions are appended after these."
                ) {
                    TextEditor(text: binding)
                        .frame(minHeight: 220)
                        .padding(12)
                        .accessibilityLabel("Custom instructions editor")
                }
                SettingsSection {
                    SettingsRow(
                        icon: "brain.head.profile",
                        title: "Memory facts",
                        value: AppSettings.memoryEnabled ? "On" : "Off",
                        kind: .push { MemoryView() }
                    )
                } footer: {
                    "Long-term memory is injected after your instructions."
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Custom instructions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { InstructionsView() }
}
