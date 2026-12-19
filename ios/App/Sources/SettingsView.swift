// Settings — provider profiles, model parameters, connection test.
// iOS-Settings-style grouped form; grows with each milestone.

import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = ProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.profiles) { profile in
                        NavigationLink {
                            ProfileEditView(profile: profile)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.body)
                                    Text(profile.model)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if profile.id == store.activeProfileID {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            store.delete(store.profiles[idx])
                        }
                    }
                } header: {
                    Text("Provider")
                } footer: {
                    Text("API keys are stored in the iOS Keychain and never leave this device.")
                }

                Section("Behavior") {
                    NavigationLink {
                        PersonaListView()
                    } label: {
                        HStack {
                            Image(systemName: PersonaStore.shared.activePersona?.icon ?? "sparkles")
                                .foregroundStyle(.tint)
                            Text("Persona")
                            Spacer()
                            Text(PersonaStore.shared.activePersona?.name ?? "Default")
                                .foregroundStyle(.secondary)
                        }
                    }
                    DisclosureGroup("Custom instructions") {
                        TextEditor(text: Binding(
                            get: { store.activeProfile?.systemPrompt ?? "" },
                            set: { newValue in
                                if var active = store.activeProfile {
                                    active.systemPrompt = newValue.isEmpty ? nil : newValue
                                    store.save(active, apiKey: nil)
                                }
                            }
                        ))
                        .frame(minHeight: 120)
                        Text("Applied to every chat with this provider. The active persona's instructions are appended.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Sandbox & tools") {
                    Toggle(isOn: Binding(
                        get: { AppSettings.sandboxToolsEnabled },
                        set: { AppSettings.sandboxToolsEnabled = $0 }
                    )) {
                        Label("Allow run_shell tool", systemImage: "terminal")
                    }
                    Toggle(isOn: Binding(
                        get: { AppSettings.askBeforeRun },
                        set: { AppSettings.askBeforeRun = $0 }
                    )) {
                        Label("Ask before running", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        TerminalScreen()
                    } label: {
                        Label("Terminal", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }

                Section("Memory") {
                    NavigationLink {
                        MemoryView()
                    } label: {
                        Label("Memory facts", systemImage: "brain.head.profile")
                    }
                }

                Section("About") {
                    LabeledContent("Core", value: YoaCoreService.shared.core.coreVersion())
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("License", value: "GPL-3.0")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.save(.makeDefault(), apiKey: nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}

struct ProfileEditView: View {
    @ObservedObject private var store = ProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    @State var profile: YoaProfile
    @State private var apiKey = ""
    @State private var models: [String] = []
    @State private var showKey = false
    @State private var testState: TestState = .idle
    @State private var fetchState: TestState = .idle
    @State private var isWorking = false

    enum TestState: Equatable {
        case idle, working, ok(String), failed(String)
    }

    var body: some View {
        Form {
            Section("Profile") {
                TextField("Name", text: $profile.name)
                TextField("Base URL", text: $profile.baseURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack {
                    Group {
                        if showKey {
                            TextField("API Key", text: $apiKey)
                        } else {
                            SecureField("API Key", text: $apiKey)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.plain)
                }
            }

            Section {
                TextField("Model name", text: $profile.model)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !models.isEmpty {
                    Picker("Known models", selection: $profile.model) {
                        ForEach(models, id: \.self) { Text($0) }
                    }
                }
                Button {
                    fetchModels()
                } label: {
                    HStack {
                        Label("Fetch /models", systemImage: "arrow.down.circle")
                        Spacer()
                        statusIcon(fetchState)
                    }
                }
                .disabled(isWorking)
            } header: {
                Text("Model")
            } footer: {
                Text("Type a model name manually, or fetch the list from the provider.")
            }

            Section("Parameters") {
                VStack(alignment: .leading) {
                    LabeledContent("Temperature", value: String(format: "%.2f", profile.temperature))
                    Slider(value: $profile.temperature, in: 0...2, step: 0.05)
                }
                Toggle("Streaming", isOn: $profile.stream)
                OptionalNumberField(title: "Top P", value: $profile.topP)
                OptionalIntField(title: "Max tokens", value: $profile.maxTokens)
                TextField("System prompt (optional)", text: Binding(
                    get: { profile.systemPrompt ?? "" },
                    set: { profile.systemPrompt = $0.isEmpty ? nil : $0 }
                ), axis: .vertical)
                    .lineLimit(3...8)
            }

            Section {
                Button {
                    testConnection()
                } label: {
                    HStack {
                        Label("Test connection", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        statusIcon(testState)
                    }
                }
                .disabled(isWorking || profile.baseURL.isEmpty || profile.model.isEmpty)
            } footer: {
                switch testState {
                case .ok(let msg): Text(msg).foregroundStyle(.green)
                case .failed(let msg): Text(msg).foregroundStyle(.red)
                default: Text("Sends a GET /models request with your key.")
                }
            }

            if let existing = store.profiles.first(where: { $0.id == profile.id }) {
                Section {
                    Button("Delete profile", role: .destructive) {
                        store.delete(existing)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(profile.name.isEmpty ? "Profile" : profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if apiKey.isEmpty, let existing = store.profiles.first(where: { $0.id == profile.id }) {
                apiKey = store.apiKey(for: existing)
            }
        }
        .onDisappear {
            store.save(profile, apiKey: nil) // key saved explicitly below
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    store.save(profile, apiKey: apiKey)
                    dismiss()
                }
                .disabled(profile.name.isEmpty || profile.baseURL.isEmpty || profile.model.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func statusIcon(_ state: TestState) -> some View {
        switch state {
        case .idle: EmptyView()
        case .working: ProgressView()
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func fetchModels() {
        persistLatest()
        fetchState = .working
        isWorking = true
        let profile = store.ffiProfile(profile)
        Task {
            defer { isWorking = false }
            do {
                let list = try YoaCoreService.shared.core.fetchModels(profile: profile)
                models = list
                fetchState = list.isEmpty ? .failed("No models in response") : .ok("\(list.count) models")
            } catch {
                fetchState = .failed(error.localizedDescription)
            }
        }
    }

    private func testConnection() {
        persistLatest()
        testState = .working
        isWorking = true
        let profile = store.ffiProfile(profile)
        Task {
            defer { isWorking = false }
            do {
                let list = try YoaCoreService.shared.core.fetchModels(profile: profile)
                testState = .ok("Connected — \(list.count) models available")
            } catch {
                testState = .failed(error.localizedDescription)
            }
        }
    }

    /// Push current field values into the store without dismissing, so the
    /// Rust calls use exactly what's on screen.
    private func persistLatest() {
        store.save(profile, apiKey: apiKey)
    }
}

/// Optional numeric parameter with an empty-means-unset affordance.
struct OptionalNumberField: View {
    let title: String
    @Binding var value: Double?
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .keyboardType(.decimalPad)
            .onAppear { text = value.map { String($0) } ?? "" }
            .onChange(of: text) { new in
                value = Double(new.replacingOccurrences(of: ",", with: "."))
            }
    }
}

struct OptionalIntField: View {
    let title: String
    @Binding var value: Int?
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .keyboardType(.numberPad)
            .onAppear { text = value.map { String($0) } ?? "" }
            .onChange(of: text) { new in
                value = Int(new.filter { $0.isNumber })
            }
    }
}

#Preview {
    NavigationStack { SettingsView() }
}
