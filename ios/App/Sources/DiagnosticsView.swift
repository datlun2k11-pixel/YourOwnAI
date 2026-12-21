// DiagnosticsView — sandbox state plus real probe commands run in the guest.

import SwiftUI

struct DiagnosticsView: View {
    @State private var report = ""
    @State private var isRunning = false
    @State private var copied = false

    private let probes: [(title: String, command: String)] = [
        ("Kernel", "uname -a"),
        ("Alpine release", "cat /etc/alpine-release"),
        ("Busybox", "busybox | head -n 1"),
        ("Disk usage", "df -h / | tail -n 1"),
        ("Memory", "free -m 2>/dev/null || cat /proc/meminfo | head -n 2"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                stateCard
                chatEventsCard
                executorEventsCard
                SettingsSection(title: "Probes", footer: "These commands run inside the guest each time you tap Run — they never leave the device.") {
                    SettingsRow(
                        icon: "arrow.triangle.branch",
                        title: isRunning ? "Running…" : "Run all probes",
                        kind: .action { runAll() }
                    )
                    if !report.isEmpty {
                        SettingsDivider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text(report)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack {
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = report
                                    Haptics.impact(.light)
                                    withAnimation { copied = true }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        withAnimation { copied = false }
                                    }
                                } label: {
                                    Label("Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .tint(copied ? .green : .secondary)
                            }
                        }
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 12)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Sandbox diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { YOASandbox.boot(progress: nil, completion: nil) }
    }

    private var stateCard: some View {
        SettingsSection(title: "State") {
            HStack(spacing: 10) {
                switch YOASandbox.state {
                case .ready:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .bootstrapping:
                    ProgressView().controlSize(.small)
                case .failed:
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                case .disabled:
                    Image(systemName: "slash.circle").foregroundStyle(.secondary)
                case .notStarted:
                    Image(systemName: "circle").foregroundStyle(.secondary)
                @unknown default:
                    Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                }
                Text(stateText)
                    .font(.body)
                Spacer()
            }
            .padding(.horizontal, DS.hPadding)
            .frame(minHeight: DS.rowMinHeight)
        } footerView: {
            if YOASandbox.state == .failed, let err = YOASandbox.bootErrorText {
                Text(err)
            }
        }
    }

    private var chatEventsCard: some View {
        SettingsSection(
            title: "Chat events",
            footer: "Lifecycle of the last AI turn (send, tools, streaming, watchdog). If a turn dies silently, the last line shows where."
        ) {
            let events = ChatViewModel.recentEvents()
            if events.isEmpty {
                Text("No chat activity yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.hPadding)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(events.suffix(24).enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 2)
                }
            }
        }
    }

    private var executorEventsCard: some View {
        SettingsSection(
            title: "Executor events",
            footer: "Lifecycle of the last sandbox commands. If a command hangs, the last line shows which stage it stopped at (spawn-start = guest never started; no exit line = process never finished)."
        ) {
            let events = YOASandbox.recentExecutorEvents()
            if events.isEmpty {
                Text("No commands run yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.hPadding)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(events.suffix(20).enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 2)
                }
            }
        }
    }

    private var stateText: String {
        switch YOASandbox.state {
        case .ready: return "Ready — Alpine Linux (aarch64) running"
        case .bootstrapping: return "Bootstrapping (rootfs import + kernel boot)…"
        case .failed: return "Boot failed"
        case .disabled: return "Disabled in settings"
        case .notStarted: return "Not started"
        @unknown default: return "Unknown"
        }
    }

    private func runAll() {
        guard !isRunning else { return }
        isRunning = true
        report = ""
        Haptics.impact(.light)
        YOASandbox.boot(progress: nil) { error in
            Task { @MainActor in
                if let error {
                    report = "Boot failed: \(error.localizedDescription)"
                    isRunning = false
                    return
                }
                runProbes(index: 0)
            }
        }
    }

    private func runProbes(index: Int) {
        guard index < probes.count else {
            isRunning = false
            Haptics.notify(.success)
            return
        }
        let probe = probes[index]
        report += "\(probe.title):\n"
        _ = YOASandbox.runCommand(
            probe.command,
            timeout: 15,
            lineHandler: { line, isErr in
                Task { @MainActor in
                    report += (isErr ? "[stderr] " : "") + line + "\n"
                }
            },
            onStart: nil,
            completion: { code, _ in
                Task { @MainActor in
                    report += "exit \(code)\n\n"
                    runProbes(index: index + 1)
                }
            }
        )
    }
}

#Preview {
    NavigationStack { DiagnosticsView() }
}
