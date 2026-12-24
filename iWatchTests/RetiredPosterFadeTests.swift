import Foundation
import Testing
@testable import iWatch

@MainActor
struct RetiredPosterFadeTests {
    #if DEBUG
    @Test
    func uiTestLaunchResetsOnlyTransitionLabPreferences() throws {
        let domain = "transition-lab-fixture-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let expectedUnrelated = "keep-me"
        let unrelatedKey = "unrelated-user-preference"
        defaults.set(expectedUnrelated, forKey: unrelatedKey)
        defaults.set(ArtworkNavigationStyle.zoom.rawValue, forKey: ArtworkNavigationStyle.storageKey)
        defaults.set(false, forKey: ArtworkNavigationStyle.slideKey)

        // A normal launch must never override saved user settings.
        ArtworkNavigationStyle.resetForUITestLaunch(arguments: ["iWatch"], defaults: defaults)
        #expect(defaults.string(forKey: ArtworkNavigationStyle.storageKey) == "zoom")
        #expect(defaults.bool(forKey: ArtworkNavigationStyle.slideKey) == false)

        ArtworkNavigationStyle.resetForUITestLaunch(arguments: ["iWatch", "UITEST_MODE"], defaults: defaults)
        #expect(defaults.string(forKey: ArtworkNavigationStyle.storageKey) == "automatic")
        #expect(defaults.bool(forKey: ArtworkNavigationStyle.slideKey))
        #expect(defaults.string(forKey: unrelatedKey) == expectedUnrelated)

        // Settings remain editable within a fixture launch, including the Lab.
        defaults.set(ArtworkNavigationStyle.crossFade.rawValue, forKey: ArtworkNavigationStyle.storageKey)
        defaults.set(false, forKey: ArtworkNavigationStyle.slideKey)
        #expect(defaults.string(forKey: ArtworkNavigationStyle.storageKey) == "crossFade")
        #expect(defaults.bool(forKey: ArtworkNavigationStyle.slideKey) == false)

        // The next test's fresh process must not inherit a prior test's edits.
        ArtworkNavigationStyle.resetForUITestLaunch(arguments: ["iWatch", "UITEST_MODE", "UITEST_TRANSITION_LAB"], defaults: defaults)
        #expect(defaults.string(forKey: ArtworkNavigationStyle.storageKey) == "automatic")
        #expect(defaults.bool(forKey: ArtworkNavigationStyle.slideKey))
        #expect(defaults.string(forKey: unrelatedKey) == expectedUnrelated)
    }
    #endif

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
