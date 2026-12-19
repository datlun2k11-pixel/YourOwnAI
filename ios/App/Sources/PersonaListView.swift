// PersonaListView — activate, create, edit and delete instruction personas.

import SwiftUI

struct PersonaListView: View {
    @ObservedObject private var store = PersonaStore.shared
    @State private var editing: YoaPersona?
    @State private var isCreating = false

    var body: some View {
        List {
            Section {
                ForEach(store.personas) { persona in
                    Button {
                        store.activePersonaID = persona.id
                        Haptics.impact(.light)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: persona.icon)
                                .frame(width: 28)
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(persona.name)
                                    .foregroundStyle(.primary)
                                if !persona.instructions.isEmpty {
                                    Text(persona.instructions)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if persona.id == store.activePersonaID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            editing = persona
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                        if persona.isBuiltIn {
                            Button {
                                store.resetBuiltIn(persona)
                            } label: {
                                Label("Reset", systemImage: "arrow.counterclockwise")
                            }
                            .tint(.orange)
                        } else {
                            Button(role: .destructive) {
                                store.delete(persona)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text("The active persona's instructions are appended to every chat request")
            } footer: {
                Button("Restore built-in personas") {
                    store.restoreBuiltIns()
                }
                .font(.footnote)
            }
        }
        .navigationTitle("Personas")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isCreating = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isCreating) {
            PersonaEditView(persona: YoaPersona(
                id: UUID().uuidString, name: "", icon: "sparkles", instructions: "", isBuiltIn: false
            ), isNew: true)
        }
        .sheet(item: $editing) { persona in
            PersonaEditView(persona: persona, isNew: false)
        }
    }
}

struct PersonaEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State var persona: YoaPersona
    let isNew: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. Writing coach", text: $persona.name)
                }
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(PersonaStore.allowedIcons, id: \.self) { icon in
                            Image(systemName: icon)
                                .font(.title3)
                                .frame(width: 44, height: 44)
                                .background(
                                    persona.icon == icon
                                        ? Color.accentColor.opacity(0.25)
                                        : Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                                .onTapGesture { persona.icon = icon }
                        }
                    }
                }
                Section("Instructions") {
                    TextEditor(text: $persona.instructions)
                        .frame(minHeight: 140)
                        .font(.body)
                }
            }
            .navigationTitle(isNew ? "New persona" : "Edit persona")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        PersonaStore.shared.save(persona)
                        dismiss()
                    }
                    .disabled(persona.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
