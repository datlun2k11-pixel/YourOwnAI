// DataView — export all chats (Markdown / JSON). Import arrives later.

import SwiftUI

struct DataView: View {
    @State private var exportURL: URL?
    @State private var isExporting = false
    @State private var exportError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(title: "Export", footer: "Includes every conversation with all messages. The file is shared via the standard share sheet — nothing leaves the device until you pick a destination.") {
                    exportRow(title: "Export as Markdown", icon: "doc.richtext", format: .markdown)
                    SettingsDivider()
                    exportRow(title: "Export as JSON", icon: "curlybraces.square", format: .json)
                }

                SettingsSection(title: "Danger zone") {
                    SettingsRow(
                        icon: "trash",
                        title: "Delete all chats",
                        kind: .destructive { confirmDelete = true }
                    )
                } footer: {
                    "Removes every conversation and message. Memory facts are kept."
                }
                .alert("Delete all chats?", isPresented: $confirmDelete) {
                    Button("Delete all", role: .destructive) {
                        ProfileStore.shared.deleteAllConversations()
                        Haptics.notify(.warning)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This cannot be undone.")
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Export chats")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $exportURL) { url in
            ShareSheet(url: url)
        }
        .alert("Export failed", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private enum ExportFormat: String, Identifiable {
        case markdown, json
        var id: String { rawValue }
        var ext: String { rawValue == .markdown ? "md" : "json" }
    }

    @State private var confirmDelete = false

    private func exportRow(title: String, icon: String, format: ExportFormat) -> some View {
        SettingsRow(
            icon: icon,
            title: title,
            kind: .action { runExport(format) }
        )
        .disabled(isExporting)
    }

    // Reuse the destructive row visual (red) but this is a normal action —
    // wrap it through the same component for consistent layout.
    private func runExport(_ format: ExportFormat) {
        isExporting = true
        let core = YoaCoreService.shared.core
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        Task { @MainActor in
            defer { isExporting = false }
            guard let convs = try? core.listConversations(), !convs.isEmpty else {
                exportError = "No conversations to export."
                return
            }
            var md = "# YourOwnAI export — \(df.string(from: Date()))\n\n"
            var json: [[String: Any]] = []
            for conv in convs {
                guard let msgs = try? core.getMessages(conversationId: conv.id) else { continue }
                md += "## \(conv.title)\n\n"
                var jm: [[String: Any]] = []
                for m in msgs where m.role == "user" || m.role == "assistant" {
                    let who = m.role == "user" ? "You" : "Assistant"
                    let when = df.string(from: Date(timeIntervalSince1970: m.createdAt))
                    md += "**\(who)** — \(when)\n\n\(m.content)\n\n---\n\n"
                    jm.append(["role": m.role, "content": m.content, "created_at": m.createdAt])
                }
                json.append([
                    "id": conv.id, "title": conv.title,
                    "created_at": conv.createdAt, "updated_at": conv.updatedAt,
                    "messages": jm,
                ])
            }
            let stamp = Int(Date().timeIntervalSince1970)
            let name = "yourownai-export-\(stamp).\(format.ext)"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                let data = format == .markdown
                    ? Data(md.utf8)
                    : try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: url, options: .atomic)
                exportURL = url
            } catch {
                exportError = error.localizedDescription
            }
        }
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#Preview {
    NavigationStack { DataView() }
}
