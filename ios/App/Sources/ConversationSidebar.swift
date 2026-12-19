// ConversationSidebar — slide-over drawer listing conversations grouped by
// date, pinned-first. Search, rename, pin, multi-select delete, export and
// per-conversation undo (via the shared ChatViewModel).

import SwiftUI

struct ConversationSidebar: View {
    @ObservedObject var model: ChatViewModel
    @State private var query = ""
    @State private var editMode = false
    @State private var selected: Set<String> = []
    @State private var renaming: SidebarConversation?
    @State private var renameDraft = ""

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                drawer(width: geo.size.width)
                    .frame(width: min(340, geo.size.width * 0.82))
                    .transition(.move(edge: .leading))
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { model.sidebarOpen = false } }
            }
        }
        .ignoresSafeArea()
    }

    private var pinned: [SidebarConversation] {
        filtered.filter { $0.pinned }
    }

    private var unpinned: [SidebarConversation] {
        filtered.filter { !$0.pinned }
    }

    private var filtered: [SidebarConversation] {
        guard !query.isEmpty else { return model.conversations }
        return model.conversations.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var sections: [(label: String, items: [SidebarConversation])] {
        let df = Date(timeIntervalSinceNow: 0)
        let cal = Calendar.current
        var today: [SidebarConversation] = []
        var yesterday: [SidebarConversation] = []
        var week: [SidebarConversation] = []
        var older: [SidebarConversation] = []
        for c in unpinned {
            let date = Date(timeIntervalSince1970: c.updatedAt)
            if cal.isDate(date, inSameDayAs: df) {
                today.append(c)
            } else if let days = cal.dateComponents([.day], from: date, to: df).day, days < 2 {
                yesterday.append(c)
            } else if let days = cal.dateComponents([.day], from: date, to: df).day, days < 7 {
                week.append(c)
            } else {
                older.append(c)
            }
        }
        var result: [(String, [SidebarConversation])] = []
        if !pinned.isEmpty { result.append(("Pinned", pinned)) }
        if !today.isEmpty { result.append(("Today", today)) }
        if !yesterday.isEmpty { result.append(("Yesterday", yesterday)) }
        if !week.isEmpty { result.append(("Previous 7 days", week)) }
        if !older.isEmpty { result.append(("Older", older)) }
        return result
    }

    private func drawer(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchField
            if editMode {
                editBar
            }
            List {
                ForEach(sections, id: \.label) { section in
                    Section(section.label) {
                        ForEach(section.items) { conversation in
                            row(conversation)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Color(.systemGroupedBackground))
        .alert("Rename conversation", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Title", text: $renameDraft)
            Button("Save") {
                if let target = renaming {
                    model.renameConversation(target.id, to: renameDraft)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var header: some View {
        HStack {
            Text(editMode ? "Select conversations" : "YourOwnAI")
                .font(.headline)
            Spacer()
            Button {
                if editMode { selected.removeAll() }
                editMode.toggle()
            } label: {
                Text(editMode ? "Done" : "Edit")
            }
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                    model.sidebarOpen = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline)
            }
            .padding(.leading, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 60)
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search conversations", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var editBar: some View {
        HStack {
            Text("\(selected.count) selected")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) {
                let ids = Array(selected)
                model.deleteConversations(ids)
                selected.removeAll()
                editMode = false
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.footnote)
            }
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func row(_ conversation: SidebarConversation) -> some View {
        HStack {
            if editMode {
                Image(systemName: selected.contains(conversation.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(conversation.id) ? Color.accentColor : Color.secondary)
                    .onTapGesture { toggleSelect(conversation.id) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.title.isEmpty ? "Untitled" : conversation.title)
                    .font(.subheadline)
                    .lineLimit(1)
                Text("\(conversation.messageCount) messages")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if editMode {
                    toggleSelect(conversation.id)
                } else {
                    model.selectConversation(conversation.id)
                }
            }
            Spacer()
            if !editMode {
                Menu {
                    Button {
                        renameDraft = conversation.title
                        renaming = conversation
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button {
                        model.setPinned(conversation.id, pinned: !conversation.pinned)
                    } label: {
                        Label(
                            conversation.pinned ? "Unpin" : "Pin",
                            systemImage: conversation.pinned ? "pin.slash" : "pin"
                        )
                    }
                    ShareLink(item: model.exportText(for: conversation.id) ?? "") {
                        Label("Export as Markdown", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        model.summarizeToMemory(conversation.id)
                    } label: {
                        Label("Save summary to memory", systemImage: "brain.head.profile")
                    }
                    Button(role: .destructive) {
                        model.deleteConversation(conversation.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func toggleSelect(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }
}
