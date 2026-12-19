// AboutView — License (bundled GPL-3.0 text) and open-source credits.

import SwiftUI

struct LicenseView: View {
    @State private var text = "GPL-3.0 license text unavailable in this build."

    var body: some View {
        ScrollView {
            Text(text)
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .textSelection(.enabled)
        }
        .background(DS.pageBackground)
        .navigationTitle("License")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
           let raw = try? String(contentsOf: url, encoding: .utf8) {
            text = raw
        }
    }
}

struct CreditsView: View {
    private struct Credit: Identifiable {
        let id = UUID()
        let name: String
        let license: String
        let note: String
    }

    private let credits: [Credit] = [
        Credit(name: "iSH AOK", license: "GPL-3.0",
               note: "The x86-… ARM64 Linux emulator, threaded-code interpreter, fakefs and shell executor that power the sandbox."),
        Credit(name: "Rust + tokio + reqwest", license: "MIT/Apache-2.0",
               note: "Core runtime, async streaming HTTP client."),
        Credit(name: "rusqlite (SQLite)", license: "MIT",
               note: "Bundled SQLite storage for chats, messages and memory."),
        Credit(name: "UniFFI", license: "MPL-2.0",
               note: "Rust ↔ Swift bindings generated from the compiled library."),
        Credit(name: "MarkdownUI", license: "MIT",
               note: "GitHub-flavoured markdown rendering with syntax highlighting."),
        Credit(name: "SwiftUI + Alamofire-free stack", license: "—",
               note: "The entire UI is SwiftUI; no third-party UI dependencies."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(footer: "YourOwnAI is free software under GPL-3.0. Thank you to every project above.") {
                    ForEach(Array(credits.enumerated()), id: \.element.id) { index, credit in
                        if index > 0 { SettingsDivider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(credit.name)
                                    .font(.body.weight(.medium))
                                Spacer()
                                Text(credit.license)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(credit.note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 12)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Open-source credits")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { CreditsView() }
}
