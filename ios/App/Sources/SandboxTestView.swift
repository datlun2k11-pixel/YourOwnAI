// SandboxTestView — M0 verification surface: boots the iSH ARM64 guest and
// runs a couple of commands. Replaced by the full Terminal screen in M6.

import SwiftUI

struct SandboxTestView: View {
    @State private var state: String = "idle"
    @State private var output: String = ""
    @State private var command = "uname -a"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("State: \(state)")
                .font(.headline)
            HStack {
                TextField("command", text: $command)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Run") { run() }
                    .buttonStyle(.borderedProminent)
            }
            ScrollView {
                Text(output.isEmpty ? "—" : output)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
        }
        .padding()
        .navigationTitle("Sandbox")
        .onAppear { bootIfNeeded() }
    }

    private func bootIfNeeded() {
        guard YOASandbox.state == .notStarted || YOASandbox.state == .failed else { return }
        state = "booting"
        YOASandbox.boot { progress, stage in
            state = "booting \(Int(progress * 100))% — \(stage ?? "")"
        } completion: { error in
            if let error {
                state = "failed: \(error.localizedDescription)"
            } else {
                state = "ready"
            }
        }
    }

    private func run() {
        bootIfNeeded()
        output += "$ \(command)\n"
        YOASandbox.runCommand(command, timeout: 15, lineHandler: nil) { exitCode, error in
            if let error {
                output += "error: \(error.localizedDescription)\n"
            }
            output += "[exit \(exitCode)]\n"
        }
        // Live output arrives via notifications; append it here.
        NotificationCenter.default.addObserver(
            forName: .YOASandboxCommandDidOutput, object: nil, queue: .main
        ) { note in
            if let line = note.userInfo?["line"] as? String {
                output += line + "\n"
            }
        }
    }
}

private extension Notification.Name {
    // NSString constants ending in "Notification" import as
    // NSNotification.Name directly (clang importer).
    static var YOASandboxCommandDidOutput: Notification.Name {
        YOASandboxCommandDidOutputNotification
    }
}

#Preview {
    NavigationStack { SandboxTestView() }
}
