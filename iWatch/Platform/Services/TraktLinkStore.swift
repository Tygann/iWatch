import Foundation

enum TraktLinkStore {
    private nonisolated static let accountDefaultsKey = "trakt.activeAccountKey"

    nonisolated static var activeAccountKey: String? {
        get { UserDefaults.standard.string(forKey: accountDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: accountDefaultsKey) }
    }

    private nonisolated static let manualResumeDefaultsKey = "trakt.requiresManualResume"

    nonisolated static var requiresManualResume: Bool {
        get { UserDefaults.standard.bool(forKey: manualResumeDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: manualResumeDefaultsKey) }
    }

    nonisolated static func clear() { UserDefaults.standard.removeObject(forKey: accountDefaultsKey) }
}
