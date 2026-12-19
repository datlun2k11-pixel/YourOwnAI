// MemoryView — list, add, edit and delete long-term memory facts (M4).

import SwiftUI

struct MemoryView: View {
    @State private var entries: [MemoryEntryLite] = []
    @State private var draft = ""
    @State private var editing: MemoryEntryLite?
    @State private var editDraft = ""

    struct MemoryEntryLite: Identifiable {
        let id: String
        var content: String
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 8) {
                    TextField("Add a fact the AI should always remember…", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                    Button {
                        add()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: {
                Text("Memory facts are injected into every chat as part of the system prompt (newest 20).")
            }

            if entries.isEmpty {
                Section {
                    Text("No memories yet. Use “Save summary to memory” in a conversation's menu, or add facts above.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Memories (\(entries.count))") {
                    ForEach(entries) { entry in
                        Button {
                            editDraft = entry.content
                            editing = entry
                        } label: {
                            Text(entry.content)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .onDelete { indexSet in
                        let core = YoaCoreService.shared.core
                        for idx in indexSet {
                            try? core.deleteMemory(id: entries[idx].id)
                        }
                        reload()
                    }
                }
            }
        }
        .navigationTitle("Memory")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .alert("Edit memory", isPresented: Binding(
            get: { editing != nil },
            set: { if !$0 { editing = nil } }
        )) {
            TextField("Content", text: $editDraft, axis: .vertical)
            Button("Save") {
                if let target = editing {
                    try? YoaCoreService.shared.core.updateMemory(id: target.id, content: editDraft)
                }
                editing = nil
                reload()
            }
            Button("Cancel", role: .cancel) { editing = nil }
        }
    }

    private func reload() {
        let core = YoaCoreService.shared.core
        let list = (try? core.listMemories()) ?? []
        entries = list.map { MemoryEntryLite(id: $0.id, content: $0.content) }
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        try? YoaCoreService.shared.core.addMemory(content: text, sourceConversationId: nil)
        Haptics.impact(.light)
        reload()
    }
}

#Preview {
    NavigationStack { MemoryView() }
}
