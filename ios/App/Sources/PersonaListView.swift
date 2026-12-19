// PersonaListView — activate, create, edit and delete instruction personas
// in the settings card style.

import SwiftUI

struct PersonaListView: View {
    @ObservedObject private var store = PersonaStore.shared
    @State private var editing: YoaPersona?
    @State private var isCreating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(
                    footer: "The active persona's instructions are appended to every chat request. Built-ins can be edited and reset; swipe via the row menu."
                ) {
                    ForEach(Array(store.personas.enumerated()), id: \.element.id) { index, persona in
                        if index > 0 { SettingsDivider() }
                        personaRow(persona)
                    }
                    SettingsDivider()
                    NavigationLink {
                        PersonaEditView(
                            persona: YoaPersona(
                                id: UUID().uuidString, name: "",
                                icon: "sparkles", instructions: "", isBuiltIn: false
                            ),
                            isNew: true
                        )
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(.tint)
                                .frame(width: DS.iconColumn)
                            Text("New persona")
                                .font(.body)
                                .foregroundStyle(.tint)
                            Spacer()
                        }
                        .padding(.horizontal, DS.hPadding)
                        .frame(minHeight: DS.rowMinHeight)
                    }
                    .buttonStyle(PressStyle())
                }

                SettingsSection {
                    SettingsRow(
                        icon: "arrow.counterclockwise",
                        title: "Restore built-in personas",
                        kind: .action { store.restoreBuiltIns() }
                    )
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Persona")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { persona in
            PersonaEditView(persona: persona, isNew: false)
        }
    }

    private func personaRow(_ persona: YoaPersona) -> some View {
        HStack(spacing: 10) {
            Image(systemName: persona.icon)
                .font(.system(size: 22))
                .foregroundStyle(.tint)
                .frame(width: DS.iconColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(persona.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                if !persona.instructions.isEmpty {
                    Text(persona.instructions)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if persona.id == store.activePersonaID {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, DS.hPadding)
        .frame(minHeight: DS.rowMinHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            store.activePersonaID = persona.id
            Haptics.selection()
        }
        .contextMenu {
            NavigationLink {
                PersonaEditView(persona: persona, isNew: false)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            if persona.isBuiltIn {
                Button {
                    store.resetBuiltIn(persona)
                } label: {
                    Label("Reset to default", systemImage: "arrow.counterclockwise")
                }
            } else {
                Button(role: .destructive) {
                    store.delete(persona)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Persona \(persona.name)\(persona.id == store.activePersonaID ? ", active" : "")")
        .accessibilityHint("Double tap to activate, long press to edit")
    }
}

// PersonaEditView lives in its original file — restyled form uses the same
// DS tokens; see PersonaListView sheet wiring above.

#Preview {
    NavigationStack { PersonaListView() }
}
