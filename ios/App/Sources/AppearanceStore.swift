// AppearanceStore — appearance/accent/font/haptics preferences, persisted
// immediately and applied at the app root.

import SwiftUI
import UIKit

@MainActor
final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()

    private enum Keys {
        static let scheme = "yoa.appearance.scheme.v1"       // system|light|dark
        static let accent = "yoa.appearance.accent.v1"       // preset name
        static let fontCap = "yoa.appearance.fontCap.v1"     // index into sizes
        static let haptics = "yoa.haptics.v1"
        static let hapticsIntensity = "yoa.haptics.intensity.v1" // 0|1|2
        static let reduceMotion = "yoa.reduceMotion.v1"
    }

    enum Scheme: String, CaseIterable {
        case system, light, dark
        var colorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    static let accents: [(name: String, color: Color)] = [
        ("Blue", .blue), ("Indigo", .indigo), ("Purple", .purple), ("Pink", .pink),
        ("Red", .red), ("Orange", .orange), ("Green", .green), ("Teal", .teal),
    ]

    /// Caps the app-wide Dynamic Type size (slider in Font Size screen).
    static let sizeNames = [
        "X-Small", "Small", "Medium", "Large", "X-Large",
        "XX-Large", "XXX-Large",
        "Accessibility 1", "Accessibility 2", "Accessibility 3",
        "Accessibility 4", "Accessibility 5",
    ]

    static func sizeName(_ capIndex: Int) -> String {
        sizeNames[min(capIndex, sizeNames.count - 1)]
    }

    static let typeSizes: [DynamicTypeSize] = [
        .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
        .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
    ]

    @Published var scheme: Scheme {
        didSet { UserDefaults.standard.set(scheme.rawValue, forKey: Keys.scheme) }
    }
    @Published var accentName: String {
        didSet { UserDefaults.standard.set(accentName, forKey: Keys.accent) }
    }
    @Published var fontCapIndex: Int {
        didSet { UserDefaults.standard.set(fontCapIndex, forKey: Keys.fontCap) }
    }
    @Published var hapticsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hapticsEnabled, forKey: Keys.haptics)
            Haptics.isEnabled = hapticsEnabled
        }
    }
    /// 0 = light, 1 = medium (default), 2 = strong.
    @Published var hapticsIntensity: Int {
        didSet {
            UserDefaults.standard.set(hapticsIntensity, forKey: Keys.hapticsIntensity)
            Haptics.intensity = hapticsIntensity
        }
    }
    @Published var reduceMotion: Bool {
        didSet {
            UserDefaults.standard.set(reduceMotion, forKey: Keys.reduceMotion)
        }
    }

    var accentColor: Color {
        Self.accents.first { $0.name == accentName }?.color ?? .blue
    }

    var maxDynamicTypeSize: DynamicTypeSize {
        Self.typeSizes[min(fontCapIndex, Self.typeSizes.count - 1)]
    }

    private init() {
        let d = UserDefaults.standard
        scheme = Scheme(rawValue: d.string(forKey: Keys.scheme) ?? "") ?? .system
        accentName = d.string(forKey: Keys.accent) ?? "Blue"
        fontCapIndex = d.object(forKey: Keys.fontCap) as? Int ?? 4 // .large
        hapticsEnabled = d.object(forKey: Keys.haptics) as? Bool ?? true
        hapticsIntensity = d.object(forKey: Keys.hapticsIntensity) as? Int ?? 1
        reduceMotion = d.bool(forKey: Keys.reduceMotion)
        Haptics.isEnabled = hapticsEnabled
        Haptics.intensity = hapticsIntensity
    }
}
