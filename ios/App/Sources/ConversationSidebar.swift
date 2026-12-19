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
    /// Drives the fly-in: false = rows at start offset (invisible), true =
    /// settled. Reset without animation on close so the next open replays.
    @State private var rowsShown = false
    @State private var rowsInteractive = true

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

    /// Global visible order for the stagger (pinned first, then sections).
    private var rowIndex: [String: Int] {
        var map: [String: Int] = [:]
        var i = 0
        for section in sections {
            for item in section.items {
                map[item.id] = i
                i += 1
            }
        }
        return map
    }

    private var sections: [(label: String, items: [SidebarConversation])] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        var today: [SidebarConversation] = []
        var yesterday: [SidebarConversation] = []
        var week: [SidebarConversation] = []
        var older: [SidebarConversation] = []
        for c in unpinned {
            let date = Date(timeIntervalSince1970: c.updatedAt)
            let dayStart = cal.startOfDay(for: date)
            let days = cal.dateComponents([.day], from: dayStart, to: todayStart).day ?? 999
            if days <= 0 {
                today.append(c)
            } else if days == 1 {
                yesterday.append(c)
            } else if days < 7 {
                week.append(c)
            } else {
                older.append(c)
            }
        }
        var result: [(label: String, items: [SidebarConversation])] = []
        if !pinned.isEmpty {
            result.append((label: "Pinned", items: pinned))
        }
        if !today.isEmpty {
            result.append((label: "Today", items: today))
        }
        if !yesterday.isEmpty {
            result.append((label: "Yesterday", items: yesterday))
        }
        if !week.isEmpty {
            result.append((label: "Previous 7 days", items: week))
        }
        if !older.isEmpty {
            result.append((label: "Older", items: older))
        }
        return result
    }

    private func drawer(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchField
                .modifier(SidebarChromeSlide(rowsShown: rowsShown, width: width))
            if editMode {
                editBar
            }
            List {
                ForEach(sections, id: \.label) { section in
                    sidebarSection(section, width: width)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .animation(Motion.ease(duration: 0.2), value: model.conversations.count)
        }
        .background(Color(.systemGroupedBackground))
        .onChange(of: model.sidebarOpen) { open in
            if open {
                runStagger()
            } else {
                resetStagger()
            }
        }
        .onAppear {
            if model.sidebarOpen { runStagger() }
        }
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

    private func sidebarSection(
        _ section: (label: String, items: [SidebarConversation]),
        width: CGFloat
    ) -> some View {
        Section(header: sectionHeader(section.label, width: width)) {
            ForEach(section.items) { conversation in
                animatedRow(conversation, width: width)
            }
        }
    }

    private func sectionHeader(_ label: String, width: CGFloat) -> some View {
        Text(label)
            .modifier(SidebarChromeSlide(rowsShown: rowsShown, width: width))
    }

    private func animatedRow(_ conversation: SidebarConversation, width: CGFloat) -> some View {
        row(conversation)
            .modifier(SidebarRowSlide(
                index: rowIndex[conversation.id] ?? 0,
                rowsShown: rowsShown,
                width: width,
                interactive: rowsInteractive
            ))
    }

    /// Flip rowsShown with per-row delay curves; hard-disable hit testing
    /// until settle. Reduce Motion / setting off → plain 0.2s fade.
    private func runStagger() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            rowsShown = false
            rowsInteractive = false
        }
        let reduce = Motion.reduceMotion || !Motion.SidebarRow.enabled
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000)
            rowsShown = true
            let settle = reduce ? 0.2 : Motion.SidebarRow.interactiveAfter
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
                rowsInteractive = true
            }
            if !reduce {
                // Soft haptic when the first row lands.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(Motion.SidebarRow.duration * 1_000_000_000))
                    Haptics.impact(.light)
                }
            }
        }
    }

    private func resetStagger() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            rowsShown = false
            rowsInteractive = true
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

/// Chrome (search field, section headers): same curve, one step earlier
/// than the first row (delay clamps to 0).
private struct SidebarChromeSlide: ViewModifier {
    let rowsShown: Bool
    let width: CGFloat

    func body(content: Content) -> some View {
        let reduce = Motion.reduceMotion || !Motion.SidebarRow.enabled
        content
            .opacity(rowsShown ? 1 : 0)
            .animation(Motion.SidebarRow.fadeCurve(reduceMotion: reduce), value: rowsShown)
            .offset(x: rowsShown ? 0 : Motion.SidebarRow.startOffset(width: width, reduceMotion: reduce))
            .animation(Motion.SidebarRow.offsetCurve(reduceMotion: reduce), value: rowsShown)
    }
}

/// One conversation row: offset + opacity only (layout untouched). Opacity
/// settles within the first ~40% without overshoot; the offset uses
/// easeOutBack (overshoots ~8-12% of travel, then lands exactly at 0).
/// Hit testing stays off until the settle window ends.
private struct SidebarRowSlide: ViewModifier {
    let index: Int
    let rowsShown: Bool
    let width: CGFloat
    let interactive: Bool

    func body(content: Content) -> some View {
        let reduce = Motion.reduceMotion || !Motion.SidebarRow.enabled
        let delay = Motion.SidebarRow.delay(index: index, reduceMotion: reduce)
        content
            .opacity(rowsShown ? 1 : 0)
            .animation(Motion.SidebarRow.fadeCurve(reduceMotion: reduce)?.delay(delay), value: rowsShown)
            .offset(x: rowsShown ? 0 : Motion.SidebarRow.startOffset(width: width, reduceMotion: reduce))
            .animation(Motion.SidebarRow.offsetCurve(reduceMotion: reduce)?.delay(delay), value: rowsShown)
            .disabled(!interactive)
    }
}

#Preview("Sidebar motion") {
    ConversationSidebar(model: ChatViewModel())
}
