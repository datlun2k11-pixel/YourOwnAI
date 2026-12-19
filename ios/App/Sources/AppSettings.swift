// AppSettings — lightweight UserDefaults-backed feature flags.

import Foundation

enum AppSettings {
    private static let toolsKey = "yoa.sandboxTools.v1"
    private static let askKey = "yoa.askBeforeRun.v1"
    private static let memoryKey = "yoa.memoryEnabled.v1"

    /// Whether the model may call run_shell (M5).
    static var sandboxToolsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: toolsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: toolsKey) }
    }

    /// Prompt for confirmation before executing an AI-requested command.
    static var askBeforeRun: Bool {
        get { UserDefaults.standard.object(forKey: askKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: askKey) }
    }

    /// Whether memory facts are injected into the system prompt (M4).
    static var memoryEnabled: Bool {
        get { UserDefaults.standard.object(forKey: memoryKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: memoryKey) }
    }
}
