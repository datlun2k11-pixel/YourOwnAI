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

    /// Sidebar row fly-in: tune ALL constants here.
    enum SidebarRow {
        static let duration: Double = 0.5
        static let stagger: Double = 0.035
        static let maxStaggeredRows = 10
        static let startOffsetFactor: CGFloat = 0.6
        /// Hit testing stays off until the settle completes.
        static let interactiveAfter: Double = 0.6

        /// easeOutBack: f(t) = 1 + c3*(t-1)^3 + c1*(t-1)^2, c1 = 1.70158.
        static func easeOutBack(_ t: Double) -> Double {
            let c1 = 1.70158
            let c3 = c1 + 1
            let x = t - 1
            return 1 + c3 * x * x * x + c1 * x * x
        }

        static func delay(index: Int, reduceMotion: Bool) -> Double {
            reduceMotion ? 0 : Double(min(index, maxStaggeredRows - 1)) * stagger
        }

        static func startOffset(width: CGFloat, reduceMotion: Bool) -> CGFloat {
            reduceMotion ? 0 : -width * startOffsetFactor
        }

        static func offsetCurve(reduceMotion: Bool) -> Animation? {
            if reduceMotion { return .easeOut(duration: 0.2) }
            return .timingCurve(0.34, 1.56, 0.64, 1, duration: duration)
        }

        static func fadeCurve(reduceMotion: Bool) -> Animation? {
            .easeOut(duration: reduceMotion ? 0.2 : duration * 0.4)
        }

        /// Whether the staggered fly-in runs at all.
        static var enabled: Bool {
            AppSettings.sidebarAnimation
        }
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
    var footerView: AnyView? = nil
    var content: Content

    init(
        title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footerView = footer.map { AnyView(Text($0)) }
        self.content = content()
    }

    /// Multiple-trailing-closure spelling with a String/String? footer.
    init(
        title: String? = nil,
        @ViewBuilder content: () -> Content,
        footer: () -> String?
    ) {
        self.title = title
        self.footerView = footer().map { AnyView(Text($0)) }
        self.content = content()
    }

    /// Multiple-trailing-closure spelling with a styled View footer.
    init(
        title: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footerView: () -> some View
    ) {
        self.title = title
        let built = footerView()
        self.footerView = built is EmptyView ? nil : AnyView(built)
        self.content = content()
    }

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
                content
            }
            .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: DS.cardRadius))
            if let footerView {
                footerView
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
struct SettingsRow: View {
    enum Kind {
        case push(AnyView)
        case menu(AnyView)
        case toggle(Binding<Bool>)
        case action(() -> Void)
        case destructive(() -> Void)
        case info

        /// Trailing-closure sugar: `.push { Screen() }`.
        static func push<D: View>(_ destination: () -> D) -> Kind {
            .push(AnyView(destination()))
        }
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
                destination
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
