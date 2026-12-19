// Haptics — one place that respects the in-app toggle and intensity.

import UIKit

enum Haptics {
    /// Set from AppearanceStore.
    static var isEnabled: Bool = true
    /// 0 = light, 1 = medium (default), 2 = strong.
    static var intensity: Int = 1

    private static func scaled(_ style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator.FeedbackStyle {
        guard intensity != 1 else { return style }
        switch style {
        case .light: return intensity == 0 ? .light : .medium
        case .medium: return intensity == 0 ? .light : .heavy
        default: return style
        }
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: scaled(style)).impactOccurred()
    }

    static func selection() {
        guard isEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}
