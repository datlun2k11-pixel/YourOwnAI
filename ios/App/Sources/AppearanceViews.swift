// AppearanceViews — accent swatches, font-size slider with live preview,
// haptics & motion controls.

import SwiftUI

struct AccentColorView: View {
    @ObservedObject private var appearance = AppearanceStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(footer: "The accent colors buttons, toggles, sliders and highlights across the app.") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 18) {
                        ForEach(AppearanceStore.accents, id: \.name) { accent in
                            Button {
                                appearance.accentName = accent.name
                                Haptics.selection()
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Circle()
                                            .fill(accent.color)
                                            .frame(width: 48, height: 48)
                                        if appearance.accentName == accent.name {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 18, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    Text(accent.name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Accent \(accent.name)\(appearance.accentName == accent.name ? ", selected" : "")")
                        }
                    }
                    .padding(.vertical, 16)
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Accent color")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FontSizeView: View {
    @ObservedObject private var appearance = AppearanceStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(title: "Preview") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The quick brown fox jumps over the lazy dog.")
                            .font(.body)
                        Text("0123456789 — AI replies scale with this setting.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DS.hPadding)
                    .padding(.vertical, 14)
                }

                SettingsSection(title: "Maximum size", footer: "Caps Dynamic Type app-wide (helpful when long AI answers get too large). Labels never truncate; rows grow instead.") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent {
                            Text(sizeLabel)
                                .foregroundStyle(.secondary)
                                .font(.body)
                        } label: {
                            Text("Text size")
                                .font(.body)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(appearance.fontCapIndex) },
                                set: { newValue in
                                    appearance.fontCapIndex = Int(newValue.rounded())
                                    Haptics.selection()
                                }
                            ),
                            in: 0...Double(AppearanceStore.typeSizes.count - 1),
                            step: 1
                        )
                        .accessibilityLabel("Text size")
                        .accessibilityValue(sizeLabel)
                    }
                    .padding(.horizontal, DS.hPadding)
                    .padding(.vertical, 12)
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Font size")
        .navigationBarTitleDisplayMode(.inline)
        .dynamicTypeSize(appearance.maxDynamicTypeSize)
    }

    private var sizeLabel: String {
        let names = [
            "X-Small", "Small", "Medium", "Large", "X-Large",
            "XX-Large", "XXX-Large",
            "Accessibility 1", "Accessibility 2", "Accessibility 3",
            "Accessibility 4", "Accessibility 5",
        ]
        return names[appearance.fontCapIndex]
    }
}

struct HapticsMotionView: View {
    @ObservedObject private var appearance = AppearanceStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                SettingsSection(title: "Haptics", footer: "Light uses gentler generators; Strong promotes impacts one level up.") {
                    SettingsRow(
                        icon: "iphone.radiowaves.left.and.right",
                        title: "Haptic feedback",
                        kind: .toggle($appearance.hapticsEnabled)
                    )
                    if appearance.hapticsEnabled {
                        SettingsDivider()
                        Picker("Intensity", selection: $appearance.hapticsIntensity) {
                            Text("Light").tag(0)
                            Text("Medium").tag(1)
                            Text("Strong").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .padding(.horizontal, DS.hPadding)
                        .padding(.vertical, 12)
                    }
                }

                SettingsSection(title: "Animations", footer: "Reduce Motion also follows the system setting automatically.") {
                    SettingsRow(
                        icon: "rectangle.portrait.arrow.up.90",
                        title: "Reduce motion",
                        kind: .toggle($appearance.reduceMotion)
                    )
                    SettingsDivider()
                    SettingsRow(
                        icon: "sidebar.leading",
                        title: "Sidebar animation",
                        kind: .toggle(Binding(
                            get: { AppSettings.sidebarAnimation },
                            set: { AppSettings.sidebarAnimation = $0 }
                        ))
                    )
                }
            }
            .padding(.vertical, 8)
        }
        .background(DS.pageBackground)
        .navigationTitle("Haptics & animations")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { AccentColorView() }
}

#Preview {
    NavigationStack { FontSizeView() }
}

#Preview {
    NavigationStack { HapticsMotionView() }
}
