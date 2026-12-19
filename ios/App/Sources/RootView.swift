// RootView — M0 shell: proves the whole toolchain (Rust core via UniFFI +
// iSH ARM64 sandbox) end-to-end. Milestones M1+ replace this with the real
// chat-first UI (see ARCHITECTURE.md).

import SwiftUI

struct RootView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Chat (placeholder)") {
                        ChatPlaceholderView()
                    }
                    NavigationLink("Sandbox") {
                        SandboxTestView()
                    }
                } header: {
                    Text("YourOwnAI")
                } footer: {
                    Text("Core: \(coreVersion())")
                }
            }
            .navigationTitle("YourOwnAI")
        }
    }
}

#Preview {
    RootView()
}
