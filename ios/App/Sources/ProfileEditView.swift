// ProfileEditView — provider form in the settings card style.
// Name / Base URL / API Key (Keychain) / Model (searchable picker fed by
// "Fetch /models") / Test connection with latency. Save validates fields.

import SwiftUI

struct ProfileEditView: View {
    @ObservedObject private var store = ProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    @State var profile: YoaProfile
    let isNew: Bool
    @State private var apiKey = ""
    @State private var showKey = false
    @State private var models: [String] = []
    @State private var fetchState: TestState = .idle
    @State private var testState: TestState = .idle
    @State private var isWorking = false
    @State private var showModelPicker = false
    @State private var modelQuery = ""
    @State private var testLatencyMs: Int?
    @State private var confirmDelete = false

    enum TestState: Equatable {
        case idle, working, ok(String), failed(String)
    }

    private var isValid: Bool {
        !profile.name.trimmingCharacters(in: .whitespaces).isEmpty
            && urlIsValid
            && !profile.model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var urlIsValid: Bool {
        guard let url = URL(string: profile.baseURL.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                identitySection
                modelSection
                testSection
                if !isNew {
                    deleteSection
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(isNew ? "Add provider" : profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if apiKey.isEmpty, let existing = store.profiles.first(where: { $0.id == profile.id }) {
                apiKey = store.apiKey(for: existing)
            }
        }
        .onDisappear {
            if isValid { store.save(profile, apiKey: nil) }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    store.save(profile, apiKey: apiKey)
                    Haptics.notify(.success)
                    dismiss()
                }
                .disabled(!isValid)
            }
        }
        .sheet(isPresented: $showModelPicker) { modelPicker }
        .alert("Delete profile?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let existing = store.profiles.first(where: { $0.id == profile.id }) {
                    store.delete(existing)
                }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The API key stored in the Keychain is removed too.")
        }
    }

    // MARK: - sections

    private var identitySection: some View {
        SettingsSection(title: "Identity") {
            fieldRow(icon: "tag", title: "Name") {
                TextField("e.g. OpenRouter", text: $profile.name)
                    .textInputAutocapitalization(.words)
            }
            SettingsDivider()
            fieldRow(icon: "link", title: "Base URL") {
                TextField("https://api.openai.com/v1", text: $profile.baseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SettingsDivider()
            fieldRow(icon: "key", title: "API Key") {
                HStack(spacing: 6) {
                    Group {
                        if showKey {
                            TextField("Key", text: $apiKey)
                        } else {
                            SecureField("Key", text: $apiKey)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button {
                        withAnimation(Motion.ease()) { showKey.toggle() }
                        Haptics.impact(.light)
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        } footer: {
            urlIsValid ? nil : "Base URL must be a valid http(s) URL, e.g. https://api.openai.com/v1"
        }
    }

    private var modelSection: some View {
        SettingsSection(title: "Model", footer: "Fetch the list from the provider, or type a model name manually.") {
            Button {
                showModelPicker = true
                Haptics.impact(.light)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "cpu")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                        .frame(width: DS.iconColumn)
                    Text("Model")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(profile.model.isEmpty ? "Select" : profile.model)
                        .font(.body)
                        .foregroundStyle(profile.model.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, DS.hPadding)
                .frame(minHeight: DS.rowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            SettingsDivider()
            SettingsRow(
                icon: "arrow.down.circle",
                title: "Fetch /models",
                value: fetchValue,
                kind: .action { fetchModels() }
            )
        }
    }

    private var fetchValue: String? {
        switch fetchState {
        case .idle: return nil
        case .working: return "…"
        case .ok(let msg): return msg
        case .failed: return "Failed"
        }
    }

    private var testSection: some View {
        SettingsSection(title: "Connection") {
            SettingsRow(
                icon: "bolt.horizontal.circle",
                title: "Test connection",
                value: testValue,
                kind: .action { testConnection() }
            )
        } footerView: {
            switch testState {
            case .ok(let msg): Text(msg).foregroundStyle(.green)
            case .failed(let msg): Text(msg).foregroundStyle(.red)
            default: Text("Sends a GET /models request with your key and measures latency.")
            }
        }
    }

    private var testValue: String? {
        switch testState {
        case .idle: return nil
        case .working: return "…"
        case .ok: return testLatencyMs.map { "\($0) ms" } ?? "OK"
        case .failed: return "Failed"
        }
    }

    private var deleteSection: some View {
        SettingsSection {
            SettingsRow(
                icon: "trash",
                title: "Delete profile",
                kind: .destructive { confirmDelete = true }
            )
        }
    }

    // MARK: - helpers

    private func fieldRow<Content: View>(
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: DS.iconColumn)
            Text(title)
                .font(.body)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 12)
            content()
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, DS.hPadding)
        .frame(minHeight: DS.rowMinHeight)
    }

    private var modelPicker: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Model name", text: $profile.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Manual entry")
                } footer: {
                    Text("Pick a fetched model below or type any name your provider accepts.")
                }
                if !filteredModels.isEmpty {
                    Section("Fetched (\(filteredModels.count))") {
                        ForEach(filteredModels, id: \.self) { model in
                            Button {
                                profile.model = model
                                Haptics.selection()
                                showModelPicker = false
                            } label: {
                                HStack {
                                    Text(model)
                                        .font(.footnote.monospaced())
                                        .lineLimit(1)
                                    Spacer()
                                    if model == profile.model {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }
            }
            .searchable(text: $modelQuery, prompt: "Filter models")
            .navigationTitle("Choose model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showModelPicker = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if fetchState == .working {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Fetch") { fetchModels() }
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var filteredModels: [String] {
        guard !modelQuery.isEmpty else { return models }
        return models.filter { $0.localizedCaseInsensitiveContains(modelQuery) }
    }

    private func fetchModels() {
        persistLatest()
        fetchState = .working
        isWorking = true
        let ffi = store.ffiProfile(profile)
        Task {
            defer { isWorking = false }
            do {
                let list = try YoaCoreService.shared.core.fetchModels(profile: ffi)
                models = list
                fetchState = list.isEmpty ? .failed("No models in response") : .ok("\(list.count)")
                Haptics.notify(list.isEmpty ? .warning : .success)
            } catch {
                fetchState = .failed(error.localizedDescription)
                Haptics.notify(.error)
            }
        }
    }

    private func testConnection() {
        persistLatest()
        testState = .working
        isWorking = true
        testLatencyMs = nil
        let ffi = store.ffiProfile(profile)
        let start = Date()
        Task {
            defer { isWorking = false }
            do {
                let list = try YoaCoreService.shared.core.fetchModels(profile: ffi)
                testLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
                testState = .ok("Connected — \(list.count) models available")
                Haptics.notify(.success)
            } catch {
                testState = .failed(error.localizedDescription)
                Haptics.notify(.error)
            }
        }
    }

    /// Push current field values into the store without dismissing, so the
    /// Rust calls use exactly what's on screen.
    private func persistLatest() {
        store.save(profile, apiKey: apiKey)
    }
}

#Preview {
    NavigationStack { ProfileEditView(profile: .makeDefault(), isNew: true) }
}
