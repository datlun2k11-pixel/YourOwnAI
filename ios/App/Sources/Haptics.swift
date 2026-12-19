// Haptics — one place that respects both the system and the in-app toggle.
// M7 wires the Settings toggles; the calls are already centralized here.

import UIKit

enum Haptics {
    /// Set from Settings (M7). Defaults to on.
    static var isEnabled: Bool = true

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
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
