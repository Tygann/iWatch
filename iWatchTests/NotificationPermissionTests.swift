import Foundation
import Testing
import UserNotifications
@testable import iWatch

@Suite @MainActor
struct NotificationPermissionTests {
    @Test
    func permissionPresentationDistinguishesSystemAccess() {
        #expect(NotificationPermissionPresentation.resolve(.denied).action == .settings)
        #expect(NotificationPermissionPresentation.resolve(.notDetermined).action == .allow)
        #expect(NotificationPermissionPresentation.resolve(.authorized).action == .none)
        #expect(NotificationPermissionPresentation.resolve(.provisional).detail.contains("quietly"))
    }

    @Test
    func refreshReflectsChangesMadeOutsideTheApp() async {
        let container = AppContainer.preview(seedCatalog: false)
        let status = TestValue(UNAuthorizationStatus.denied)
        let coordinator = ReleaseNotificationCoordinator(repository: container.libraryRepository,
            readAuthorization: { status.value }, requestAuthorization: { false })
        await coordinator.refreshStatus()
        #expect(coordinator.authorizationStatus == .denied)
        status.value = .authorized
        await coordinator.refreshStatus()
        #expect(coordinator.authorizationStatus == .authorized)
    }

    @Test
    func pendingListOnlyShowsManagedReleaseAlertsInFireDateOrder() {
        let calendar = Calendar.current
        let early = Date(timeIntervalSinceNow: 3_600)
        let later = Date(timeIntervalSinceNow: 7_200)
        func request(_ id: String, _ title: String, _ date: Date, movie: Bool = false) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = title
            if movie { content.userInfo["kind"] = MediaKind.movie.rawValue }
            let components = calendar.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date
            )
            return UNNotificationRequest(identifier: id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        }
        let list = ReleaseNotificationCoordinator.releaseReminders(from: [
            request("release.movie", "Example Film is out today", later, movie: true),
            request("unrelated", "Another notification", early),
            request("release.episode", "Example Show", early)
        ])
        #expect(list.map(\.title) == ["Example Show", "Example Film"])
        #expect(list.map(\.id) == ["release.episode", "release.movie"])
        #expect(list.first.map { abs($0.fireDate.timeIntervalSince(early)) < 1 } == true)
    }

    @Test(arguments: [false, true])
    func migrationPreservesEffectiveReminderChoices(legacyEnabled: Bool) throws {
        let suite = "NotificationPermissionTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(legacyEnabled, forKey: "releaseNotificationsEnabled")
        defaults.set(!legacyEnabled, forKey: "movieReleaseNotificationsEnabled")
        ReleaseNotificationPreferences.migrateLegacyPreferences(in: defaults)
        #expect(defaults.bool(forKey: ReleaseNotificationPreferences.episodesEnabledKey) == legacyEnabled)
        #expect(!defaults.bool(forKey: ReleaseNotificationPreferences.moviesEnabledKey))

        defaults.set(true, forKey: ReleaseNotificationPreferences.moviesEnabledKey)
        ReleaseNotificationPreferences.migrateLegacyPreferences(in: defaults)
        #expect(defaults.bool(forKey: ReleaseNotificationPreferences.moviesEnabledKey))
    }

    @Test
    func requestingPermissionDoesNotChangeReminderPreference() async {
        let container = AppContainer.preview(seedCatalog: false)
        let original = ReleaseNotificationPreferences.enabled
        let status = TestValue(UNAuthorizationStatus.notDetermined)
        let coordinator = ReleaseNotificationCoordinator(repository: container.libraryRepository,
            readAuthorization: { status.value }, requestAuthorization: { status.value = .authorized; return true })
        await coordinator.requestPermission()
        #expect(coordinator.authorizationStatus == .authorized)
        #expect(ReleaseNotificationPreferences.enabled == original)
    }
}
