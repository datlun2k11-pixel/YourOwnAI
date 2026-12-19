// DesignSystem — shared tokens and the reusable settings component set
// (SettingsSection / SettingsRow). DeepSeek-style grouped cards.
//
// Surfaces adapt to light/dark from the system (never hardcoded hex outside
// the dark card color), radii/spacing are the single source of truth.

import SwiftUI

enum DS {
    static let cardRadius: CGFloat = 20
    static let rowMinHeight: CGFloat = 56
    static let hPadding: CGFloat = 16
    static let iconColumn: CGFloat = 28
    static let sectionSpacing: CGFloat = 24

    /// Card surface: #1C1C1E in dark, elevated white in light.
    static var cardSurface: Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1)
                : .secondarySystemGroupedBackground
        })
    }

    static var pageBackground: Color {
        Color(.systemGroupedBackground)
    }

    /// Divider inset aligns with the row label (icon column + card padding).
    static let dividerInset: CGFloat = hPadding + iconColumn
}

/// Motion helper: returns nil (no animation) when Reduce Motion is on.
enum Motion {
    static var reduceMotion: Bool {
        UserDefaults.standard.bool(forKey: "yoa.reduceMotion.v1")
            || UIAccessibility.isReduceMotionEnabled
    }

    static func spring(response: Double = 0.35, damping: Double = 0.85) -> Animation? {
        reduceMotion ? nil : .spring(response: response, dampingFraction: damping)
    }

    static func ease(_ duration: Double = 0.2) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }
}

/// Press feedback: subtle highlight + one light haptic per press.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed ? Color.secondary.opacity(0.12) : Color.clear
            )
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { Haptics.impact(.light) }
            }
    }
}

/// A grouped card with a small header OUTSIDE the card and an optional
/// footer below. Rows are composed manually; add SettingsDivider() between
/// rows (omitted on the last row by convention).
struct SettingsSection<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                    .padding(.leading, DS.hPadding + 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: DS.cardRadius))
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, DS.hPadding + 4)
            }
        }
        .padding(.horizontal, DS.hPadding)
    }
}

/// Full-width divider inset to align with the row label.
struct SettingsDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, DS.dividerInset)
    }
}

/// Rounded corners on the top edge only (iOS 16-safe).
struct TopRoundedCorners: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: radius, height: radius)
        ).cgPath)
    }
}

extension View {
    /// DeepSeek-style sheet chrome: on iOS 16.4+ the presentation background
    /// is cleared so the chat scales behind a floating rounded card with a
    /// dim scrim; earlier versions get the standard opaque sheet.
    @ViewBuilder
    func settingsSheetChrome() -> some View {
        if #available(iOS 16.4, *) {
            ZStack(alignment: .top) {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                self
                    .clipShape(TopRoundedCorners(radius: 24))
                    .shadow(color: .black.opacity(0.25), radius: 18, y: -2)
            }
            .presentationBackground(.clear)
        } else {
            self
        }
    }
}

/// One settings row. Kind controls the trailing affordance:
/// push → chevron.right, menu → up/down chevrons, toggle → UISwitch,
/// action → normal button, destructive → red title, info → plain value.
struct SettingsRow<Destination: View>: View {
    enum Kind {
        case push(() -> Destination)
        case menu(AnyView)
        case toggle(Binding<Bool>)
        case action(() -> Void)
        case destructive(() -> Void)
        case info
    }

    let icon: String
    let title: String
    var value: String? = nil
    var iconColor: Color = .secondary
    let kind: Kind

    var body: some View {
        switch kind {
        case .push(let destination):
            NavigationLink {
                destination()
            } label: {
                rowBody(trailing: trailingChevron)
            }
            .buttonStyle(PressStyle())

        case .menu(let menuContent):
            Menu {
                menuContent
            } label: {
                rowBody(trailing: menuChevron)
            }
            .onTapGesture { Haptics.selection() }

        case .toggle(let binding):
            rowBody(trailing: Toggle("", isOn: binding)
                .labelsHidden()
                .tint(.accentColor)
                .onChange(of: binding.wrappedValue) { _ in Haptics.selection() })

        case .action(let action):
            Button(action: action) {
                rowBody(trailing: EmptyView(), titleColor: .accentColor, iconColor: .accentColor)
            }
            .buttonStyle(PressStyle())

        case .destructive(let action):
            Button(action: action) {
                rowBody(trailing: EmptyView(), titleColor: .red, iconColor: .red)
            }
            .buttonStyle(PressStyle())

        case .info:
            rowBody(trailing: EmptyView())
        }
    }

    private var trailingChevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    private var menuChevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.caption)
            .foregroundStyle(.tertiary)
    }

    private func rowBody<Trailing: View>(
        trailing: Trailing,
        titleColor: Color = .primary,
        iconColor: Color? = nil
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(iconColor ?? self.iconColor)
                .frame(width: DS.iconColumn, alignment: .center)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .foregroundStyle(titleColor)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                Text(value)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            trailing
        }
        .padding(.horizontal, DS.hPadding)
        .frame(minHeight: DS.rowMinHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)\(value.map { ", \($0)" } ?? "")")
    }
}
