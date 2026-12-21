// SettingsView — DeepSeek-style settings container presented as a
// full-height sheet over the chat (which scales down behind it on iOS 16.4+).

import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var personas = PersonaStore.shared
    @ObservedObject private var appearance = AppearanceStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDeleteAllStep = false
    @State private var confirmDeleteAllFinal = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    providerSection
                    aiSection
                    sandboxSection
                    appearanceSection
                    dataSection
                    aboutSection
                }
                .padding(.vertical, 8)
            }
            .background(DS.pageBackground)
            .scrollDismissesKeyboard(.immediately)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Settings")
                        .font(.system(size: 17, weight: .semibold))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.impact(.light)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(.thinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
    }

    // MARK: - sections

    private var providerSection: some View {
        SettingsSection(title: "Provider") {
            SettingsRow(
                icon: "square.stack.3d.up",
                title: "Providers",
                value: store.activeProfile?.name,
                kind: .push { ProvidersListView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "slider.horizontal.3",
                title: "Model & parameters",
                value: store.activeProfile?.model,
                kind: .push { ProviderParametersView() }
            )
        } footer: {
            "API keys are stored in the iOS Keychain and never leave this device."
        }
    }

    private var aiSection: some View {
        SettingsSection(title: "AI") {
            SettingsRow(
                icon: "text.bubble",
                title: "Custom instructions",
                kind: .push { InstructionsView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "brain.head.profile",
                title: "Memory",
                value: AppSettings.memoryEnabled ? "On" : "Off",
                kind: .push { MemoryView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "person.2",
                title: "Persona",
                value: personas.activePersona?.name ?? "Default",
                kind: .push { PersonaListView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "server.rack",
                title: "MCP servers",
                value: "Coming soon",
                kind: .info
            )
            SettingsDivider()
            SettingsRow(
                icon: "arrow.triangle.2.circlepath",
                title: "Auto-refresh models",
                kind: .toggle(Binding(
                    get: { AppSettings.modelsAutoRefresh },
                    set: { AppSettings.modelsAutoRefresh = $0 }
                ))
            )
            SettingsDivider()
            SettingsRow(
                icon: "clock",
                title: "Refresh interval",
                value: "\(AppSettings.modelsRefreshIntervalHours) h",
                kind: .menu(AnyView(refreshIntervalMenu))
            )
            SettingsDivider()
            SettingsRow(
                icon: "bell",
                title: "Notify about new models",
                kind: .toggle(Binding(
                    get: { AppSettings.modelsNotify },
                    set: { AppSettings.modelsNotify = $0 }
                ))
            )
        } footer: {
            "Model lists refresh in the background when the app opens. New models are badged in the switcher."
        }
    }

    private var refreshIntervalMenu: some View {
        ForEach([1, 6, 12, 24], id: \.self) { hours in
            Button {
                AppSettings.modelsRefreshIntervalHours = hours
            } label: {
                if AppSettings.modelsRefreshIntervalHours == hours {
                    Label("\(hours) h", systemImage: "checkmark")
                } else {
                    Text("\(hours) h")
                }
            }
        }
    }

    private var sandboxSection: some View {
        SettingsSection(title: "Sandbox") {
            SettingsRow(
                icon: "terminal",
                title: "AI shell access",
                kind: .toggle(Binding(
                    get: { AppSettings.sandboxToolsEnabled },
                    set: { AppSettings.sandboxToolsEnabled = $0 }
                ))
            )
            SettingsDivider()
            SettingsRow(
                icon: "hand.raised",
                title: "Ask before running commands",
                kind: .toggle(Binding(
                    get: { AppSettings.askBeforeRun },
                    set: { AppSettings.askBeforeRun = $0 }
                ))
            )
            SettingsDivider()
            HStack(spacing: 12) {
                Image(systemName: "repeat")
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Max tool rounds per turn")
                    Text("Consecutive commands per reply. 0 = unlimited")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField(
                    "6",
                    text: Binding(
                        get: { String(AppSettings.toolRoundLimit) },
                        set: { text in
                            let trimmed = text.trimmingCharacters(in: .whitespaces)
                            if let n = Int(trimmed), n >= 0, n <= 99 {
                                AppSettings.toolRoundLimit = n
                            }
                        }
                    )
                )
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
                .frame(width: 64)
                .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, DS.hPadding)
            .frame(minHeight: DS.rowMinHeight)
            SettingsDivider()
            SettingsRow(
                icon: "rectangle.expand.vertical",
                title: "Expand tool output while running",
                kind: .toggle(Binding(
                    get: { AppSettings.autoExpandRunning },
                    set: { AppSettings.autoExpandRunning = $0 }
                ))
            )
            SettingsDivider()
            SettingsRow(
                icon: "chevron.left.forwardslash.chevron.right",
                title: "Terminal",
                kind: .push { TerminalScreen() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "stethoscope",
                title: "Sandbox diagnostics",
                kind: .push { DiagnosticsView() }
            )
        } footer: {
            "The sandbox runs a real Alpine Linux guest. AI-run commands respect the two toggles above."
        }
    }

    private var appearanceSection: some View {
        SettingsSection(title: "App") {
            SettingsRow(
                icon: "paintbrush",
                title: "Appearance",
                value: appearance.scheme.rawValue.capitalized,
                kind: .menu(AnyView(appearanceMenu))
            )
            SettingsDivider()
            SettingsRow(
                icon: "swatchpalette",
                title: "Accent color",
                value: appearance.accentName,
                kind: .push { AccentColorView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "textformat.size",
                title: "Font size",
                value: AppearanceStore.sizeName(appearance.fontCapIndex),
                kind: .push { FontSizeView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "iphone.radiowaves.left.and.right",
                title: "Haptics & animations",
                kind: .push { HapticsMotionView() }
            )
        }
    }

    private var appearanceMenu: some View {
        ForEach(AppearanceStore.Scheme.allCases, id: \.self) { scheme in
            Button {
                appearance.scheme = scheme
                Haptics.selection()
            } label: {
                if appearance.scheme == scheme {
                    Label(scheme.rawValue.capitalized, systemImage: "checkmark")
                } else {
                    Text(scheme.rawValue.capitalized)
                }
            }
        }
    }

    private var dataSection: some View {
        SettingsSection(title: "Data") {
            SettingsRow(
                icon: "square.and.arrow.up",
                title: "Export chats",
                kind: .push { DataView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "trash",
                title: "Delete all chats",
                kind: .destructive { confirmDeleteAllStep = true }
            )
        }
        .alert("Delete all chats?", isPresented: $confirmDeleteAllStep) {
            Button("Continue", role: .destructive) { confirmDeleteAllFinal = true }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Really delete everything? This cannot be undone.", isPresented: $confirmDeleteAllFinal) {
            Button("Delete all", role: .destructive) {
                ProfileStore.shared.deleteAllConversations()
                Haptics.notify(.warning)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var aboutSection: some View {
        SettingsSection(title: "About") {
            SettingsRow(
                icon: "info.circle",
                title: "Version",
                value: Self.appVersion,
                kind: .info
            )
            SettingsDivider()
            SettingsRow(
                icon: "doc.plaintext",
                title: "License",
                value: "GPL-3.0",
                kind: .push { LicenseView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "chevron.left.forwardslash.chevron.right",
                title: "Source code",
                value: "GitHub",
                kind: .push { SourceCodeView() }
            )
            SettingsDivider()
            SettingsRow(
                icon: "heart",
                title: "Open-source credits",
                kind: .push { CreditsView() }
            )
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}

/// Opens the repo in Safari (no external package needed).
struct SourceCodeView: View {
    private let url = URL(string: "https://github.com/datlun2k11-pixel/YourOwnAI")!

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                Text("YourOwnAI is developed in the open.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                Link("Open github.com/datlun2k11-pixel/YourOwnAI", destination: url)
                    .font(.body.weight(.semibold))
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(DS.pageBackground)
        .navigationTitle("Source code")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Root") {
    SettingsView()
}

#Preview("Root — XL type, dark") {
    SettingsView()
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility1)
}
