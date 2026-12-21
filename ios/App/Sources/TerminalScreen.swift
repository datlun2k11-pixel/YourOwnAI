// TerminalScreen — manual sandbox terminal + live log of AI-run commands.
// Replaces the M0 SandboxTestView.

import SwiftUI

struct TerminalScreen: View {
    @State private var command = ""
    @State private var output = ""
    @State private var isRunning = false
    @State private var currentPID: Int32 = 0
    @State private var bootStage: String?
    @ObservedObject private var model = SandboxLogModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            stateHeader
            logView
            inputBar
        }
        .padding()
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            YOASandbox.boot(progress: nil, completion: nil)
        }
    }

    private var stateHeader: some View {
        HStack(spacing: 8) {
            switch YOASandbox.state {
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Sandbox ready (Alpine aarch64)").font(.footnote)
            case .bootstrapping:
                ProgressView().controlSize(.small)
                Text(bootStage ?? "Booting…").font(.footnote)
            case .failed:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(YOASandbox.bootErrorText ?? "Boot failed").font(.footnote)
            case .disabled:
                Image(systemName: "slash.circle").foregroundStyle(.secondary)
                Text("Sandbox disabled").font(.footnote)
            case .notStarted:
                Image(systemName: "circle").foregroundStyle(.secondary)
                Text("Not started").font(.footnote)
            @unknown default:
                Text("Unknown state").font(.footnote)
            }
            Spacer()
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !output.isEmpty {
                        Text("Manual session")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Text(output)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !model.entries.isEmpty {
                        Text("AI commands (live)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(model.entries) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("$ \(entry.command)")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.tint)
                                Text(entry.lines)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(entry.id)
                        }
                    }
                    Color.clear.frame(height: 2).id("term-bottom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(.footnote, design: .monospaced))
            .padding(8)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: output) { _ in
                withAnimation { proxy.scrollTo("term-bottom", anchor: .bottom) }
            }
            .onChange(of: model.entries.count) { _ in
                withAnimation { proxy.scrollTo("term-bottom", anchor: .bottom) }
            }
        }
    }

    private var inputBar: some View {
        HStack {
            Text("$")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.tint)
            TextField("command", text: $command, axis: .vertical)
                .font(.system(.footnote, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(run)
            if isRunning {
                Button {
                    YOASandbox.killProcess(currentPID)
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .foregroundStyle(.red)
                }
            } else {
                Button(action: run) {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
                .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func run() {
        let cmd = command
        guard !cmd.trimmingCharacters(in: .whitespaces).isEmpty, !isRunning else { return }
        command = ""
        Haptics.impact(.light)
        if !output.isEmpty { output += "\n" }
        output += "$ \(cmd)\n"
        isRunning = true
        currentPID = YOASandbox.runCommand(
            cmd,
            timeout: 120,
            lineHandler: { line, _ in
                Task { @MainActor in
                    output += line + "\n"
                }
            },
            onStart: { pid in
                Task { @MainActor in
                    currentPID = pid
                }
            },
            completion: { exitCode, error in
                Task { @MainActor in
                    if let error, !error.localizedDescription.isEmpty {
                        output += "[error] \(error.localizedDescription)\n"
                    }
                    output += "exit \(exitCode)\n"
                    isRunning = false
                    Haptics.notify(exitCode == 0 ? .success : .warning)
                }
            }
        )
    }
}

/// Global feed of AI-initiated sandbox commands (from notifications).
@MainActor
final class SandboxLogModel: ObservableObject {
    static let shared = SandboxLogModel()

    struct Entry: Identifiable {
        let id: String
        var command: String
        var lines: String
    }

    @Published var entries: [Entry] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .YOASandboxCommandDidStart, object: nil, queue: .main
        ) { [weak self] note in
            guard let cmd = note.userInfo?["command"] as? String else { return }
            Task { @MainActor in
                guard let self else { return }
                self.entries.append(Entry(id: UUID().uuidString, command: cmd, lines: ""))
                if self.entries.count > 50 {
                    self.entries.removeFirst(self.entries.count - 50)
                }
            }
        })
        observers.append(center.addObserver(
            forName: .YOASandboxCommandDidOutput, object: nil, queue: .main
        ) { [weak self] note in
            guard let line = note.userInfo?["line"] as? String else { return }
            let isErr = (note.userInfo?["isStdErr"] as? Bool) ?? false
            Task { @MainActor in
                guard let last = self?.entries.indices.last else { return }
                let prefixed = isErr ? "[stderr] \(line)" : line
                self?.entries[last].lines += (self?.entries[last].lines.isEmpty == false ? "\n" : "") + prefixed
            }
        })
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }
}

#Preview {
    NavigationStack { TerminalScreen() }
}
