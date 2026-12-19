// MemoryView — long-term memory facts (M4): on/off, add, edit, delete,
// clear all.

import SwiftUI

struct MemoryView: View {
    @State private var entries: [Entry] = []
    @State private var draft = ""
    @State private var editing: Entry?
    @State private var editDraft = ""
    @State private var confirmClear = false
    struct Entry: Identifiable {
        let id: String
        var content: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(title: "Injection", footer: "When on, the newest 20 facts are appended to every chat's system prompt.") {
                    SettingsRow(
                        icon: "brain.head.profile",
                        title: "Use memory in chats",
                        kind: .toggle(Binding(
                            get: { AppSettings.memoryEnabled },
                            set: { AppSettings.memoryEnabled = $0 }
                        ))
                    )
                }

                SettingsSection(title: "Add") {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.tint)
                            .frame(width: DS.iconColumn)
                        TextField("Add a fact the AI should always remember…", text: $draft, axis: .vertical)
                            .lineLimit(1...4)
                            .onSubmit(add)
                        Button {
                            add()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title3)
                        }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("Add memory")
                    }
                    .padding(.horizontal, DS.hPadding)
                    .frame(minHeight: DS.rowMinHeight)
                }

                if entries.isEmpty {
                    SettingsSection {
                        Text("No memories yet. Use “Save summary to memory” in a conversation's menu, or add facts above.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, DS.hPadding)
                            .padding(.vertical, 12)
                    }
                } else {
                    SettingsSection(title: "Memories (\(entries.count))") {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { SettingsDivider() }
                            Button {
                                editDraft = entry.content
                                editing = entry
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Image(systemName: "quote.opening")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.secondary)
                                        .frame(width: DS.iconColumn)
                                    Text(entry.content)
                                        .font(.footnote)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                }
                                .padding(.horizontal, DS.hPadding)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Memory: \(entry.content). Double tap to edit.")
                        }
                    }

                    SettingsSection {
                        SettingsRow(
                            icon: "trash",
                            title: "Clear all memories",
                            kind: .destructive { confirmClear = true }
                        )
                    }
                    .alert("Clear all memories?", isPresented: $confirmClear) {
                        Button("Clear", role: .destructive) {
                            let core = YoaCoreService.shared.core
                            for entry in entries {
                                try? core.deleteMemory(id: entry.id)
                            }
                            Haptics.notify(.warning)
                            reload()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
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
        entries = list.map { Entry(id: $0.id, content: $0.content) }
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
