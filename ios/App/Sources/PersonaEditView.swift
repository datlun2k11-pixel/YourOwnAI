// PersonaEditView — create/edit a persona (name, icon, instructions).

import SwiftUI

struct PersonaEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State var persona: YoaPersona
    let isNew: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    SettingsSection(title: "Name") {
                        HStack(spacing: 10) {
                            Image(systemName: "character.cursor.ibeam")
                                .font(.system(size: 22))
                                .foregroundStyle(.secondary)
                                .frame(width: DS.iconColumn)
                            TextField("e.g. Writing coach", text: $persona.name)
                                .font(.body)
                        }
                        .padding(.horizontal, DS.hPadding)
                        .frame(minHeight: DS.rowMinHeight)
                    }

                    SettingsSection(title: "Icon") {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible()), count: 6),
                            spacing: 14
                        ) {
                            ForEach(PersonaStore.allowedIcons, id: \.self) { icon in
                                Button {
                                    persona.icon = icon
                                    Haptics.selection()
                                } label: {
                                    Image(systemName: icon)
                                        .font(.title3)
                                        .frame(width: 44, height: 44)
                                        .background(
                                            persona.icon == icon
                                                ? Color.accentColor.opacity(0.25)
                                                : DS.cardSurface,
                                            in: RoundedRectangle(cornerRadius: 12)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12)
                                                .stroke(
                                                    persona.icon == icon
                                                        ? Color.accentColor
                                                        : .clear,
                                                    lineWidth: 1.5
                                                )
                                        )
                                }
                                .buttonStyle(PressStyle())
                                .accessibilityLabel("Icon \(icon)")
                            }
                        }
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 14)
                    }

                    SettingsSection(
                        title: "Instructions",
                        footer: "Appended to every chat request while this persona is active."
                    ) {
                        TextEditor(text: $persona.instructions)
                            .frame(minHeight: 180)
                            .padding(12)
                            .accessibilityLabel("Persona instructions editor")
                    }
                }
                .padding(.vertical, 8)
            }
            .background(DS.pageBackground)
            .navigationTitle(isNew ? "New persona" : "Edit persona")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        PersonaStore.shared.save(persona)
                        Haptics.notify(.success)
                        dismiss()
                    }
                    .disabled(persona.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

#Preview {
    PersonaEditView(
        persona: YoaPersona(
            id: "1", name: "Coder",
            icon: "chevron.left.forwardslash.chevron.right",
            instructions: "Writes code.", isBuiltIn: false
        ),
        isNew: false
    )
}
