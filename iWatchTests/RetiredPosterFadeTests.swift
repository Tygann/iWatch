import Foundation
import Testing
@testable import iWatch

@MainActor
struct RetiredPosterFadeTests {
    @Test
    func onlyRetiredPreferenceMigratesToNativeZoom() throws {
        let domain = "poster-fade-migration-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let key = ArtworkNavigationStyle.storageKey
        for value in [nil, "automatic", "zoom", "crossFade", "posterFade"] {
            defaults.set(value, forKey: key)
            ArtworkNavigationStyle.migrateRetiredPosterFade(in: defaults)
            #expect(defaults.string(forKey: key) == (value == "posterFade" ? "zoom" : value))
        }
    }
}
