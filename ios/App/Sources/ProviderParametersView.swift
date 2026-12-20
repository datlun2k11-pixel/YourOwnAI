// ProviderParametersView — sampling parameters of the ACTIVE profile.

import SwiftUI

struct ProviderParametersView: View {
    @ObservedObject private var store = ProfileStore.shared

    private var binding: Binding<YoaProfile> {
        Binding(
            get: { store.activeProfile ?? .makeDefault() },
            set: { store.save($0, apiKey: nil) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                if store.activeProfile == nil {
                    SettingsSection(footer: "Add and activate a provider first.") {
                        Text("No active provider")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, DS.hPadding)
                            .frame(minHeight: DS.rowMinHeight)
                    }
                } else {
                    parameters
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Model & parameters")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var parameters: some View {
        SettingsSection(title: "Sampling", footer: "Changes apply immediately to the active provider.") {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent {
                    Text(String(format: "%.2f", binding.temperature.wrappedValue))
                        .foregroundStyle(.secondary)
                        .font(.body)
                } label: {
                    Text("Temperature")
                        .font(.body)
                }
                Slider(value: binding.temperature, in: 0...2, step: 0.05)
            }
            .padding(.horizontal, DS.hPadding)
            .padding(.vertical, 12)
            SettingsDivider()
            toggleRow("Streaming", icon: "waveform", binding: binding.stream)
            SettingsDivider()
            optionalRow(title: "Top P", icon: "percent", value: binding.topP, isDecimal: true)
            SettingsDivider()
            optionalRow(title: "Max tokens", icon: "number", value: binding.maxTokens.asDouble, isDecimal: false)
        }

        SettingsSection(title: "Instructions") {
            SettingsRow(
                icon: "text.bubble",
                title: "Custom instructions",
                kind: .push { InstructionsView() }
            )
        } footer: {
            "Per-provider system instructions. The active persona's instructions are appended separately."
        }
    }

    private func toggleRow(_ title: String, icon: String, binding: Binding<Bool>) -> some View {
        SettingsRow(icon: icon, title: title, kind: .toggle(binding))
    }

    private struct OptionalNumberField: View {
        let title: String
        @Binding var value: Double?
        let placeholder: String
        @State private var text: String = ""

        var body: some View {
            TextField(title, text: $text, prompt: Text(placeholder))
                .onChange(of: text) { newValue in
                    value = Double(newValue)
                }
                .onAppear {
                    guard let v = value else { return }
                    text = v.truncatingRemainder(dividingBy: 1) == 0
                        ? String(Int(v))
                        : String(v)
                }
        }
    }

    private func optionalRow(title: String, icon: String, value: Binding<Double?>, isDecimal: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: DS.iconColumn)
            Text(title)
                .font(.body)
            Spacer(minLength: 8)
            OptionalNumberField(title: "unset", value: value, placeholder: "unset")
                .multilineTextAlignment(.trailing)
                .font(.body)
                .frame(width: 90)
                .keyboardType(isDecimal ? .decimalPad : .numberPad)
        }
        .padding(.horizontal, DS.hPadding)
        .frame(minHeight: DS.rowMinHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value.wrappedValue.map { String($0) } ?? "unset")")
    }
}

extension Binding where Value == Int? {
    /// Int field is handled through the same Double field, stored as Int.
    var asDouble: Binding<Double?> {
        Binding<Double?>(
            get: { wrappedValue.map(Double.init) },
            set: { wrappedValue = $0.map(Int.init) }
        )
    }
}

#Preview {
    NavigationStack { ProviderParametersView() }
}
