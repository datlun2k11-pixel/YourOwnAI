// AppSettings — lightweight UserDefaults-backed feature flags.

import Foundation

enum AppSettings {
    private static let toolsKey = "yoa.sandboxTools.v1"
    private static let askKey = "yoa.askBeforeRun.v1"
    private static let roundLimitKey = "yoa.toolRoundLimit.v1"
    private static let memoryKey = "yoa.memoryEnabled.v1"
    private static let sidebarAnimKey = "yoa.sidebarAnimation.v1"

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

    /// Expand a tool card while its command runs, so live output is visible
    /// without tapping (default on).
    static var autoExpandRunning: Bool {
        get { UserDefaults.standard.object(forKey: "yoa.autoExpandRunning.v1") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "yoa.autoExpandRunning.v1") }
    }

    /// Consecutive tool rounds the model may run per turn; 0 = unlimited.
    static var toolRoundLimit: Int {
        get { UserDefaults.standard.object(forKey: roundLimitKey) as? Int ?? 6 }
        set { UserDefaults.standard.set(newValue, forKey: roundLimitKey) }
    }

    /// Whether memory facts are injected into the system prompt (M4).
    static var memoryEnabled: Bool {
        get { UserDefaults.standard.object(forKey: memoryKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: memoryKey) }
    }

    /// Staggered sidebar fly-in (default on; Reduce Motion overrides).
    static var sidebarAnimation: Bool {
        get { UserDefaults.standard.object(forKey: sidebarAnimKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: sidebarAnimKey) }
    }

    /// Auto-refresh the per-profile model cache on foreground (pass 4).
    static var modelsAutoRefresh: Bool {
        get { UserDefaults.standard.object(forKey: "yoa.modelsAutoRefresh.v1") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "yoa.modelsAutoRefresh.v1") }
    }

    /// Hours between model-cache auto-refreshes.
    static var modelsRefreshIntervalHours: Int {
        get { UserDefaults.standard.object(forKey: "yoa.modelsRefreshInterval.v1") as? Int ?? 6 }
        set { UserDefaults.standard.set(newValue, forKey: "yoa.modelsRefreshInterval.v1") }
    }

    /// Local notification when a refresh finds new models.
    static var modelsNotify: Bool {
        get { UserDefaults.standard.object(forKey: "yoa.modelsNotify.v1") as? Bool ?? false }
        set {
            UserDefaults.standard.set(newValue, forKey: "yoa.modelsNotify.v1")
            if newValue {
                ModelSwitcherStore.requestNotificationPermission()
            }
        }
    }
}
