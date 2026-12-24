//
//  iWatchApp.swift
//  iWatch
//
//  Created by Tyler Keegan on 8/15/25.
//

import BackgroundTasks
import SwiftUI

@main
struct iWatchApp: App {
    @UIApplicationDelegateAdaptor(ReleaseNotificationAppDelegate.self) private var appDelegate
    @State private var startup = AppStartupController()

    @AppStorage("appTheme") private var appTheme: AppTheme = .system

    init() {
        #if DEBUG
        ArtworkNavigationStyle.resetForUITestLaunch(arguments: ProcessInfo.processInfo.arguments)
        #endif
        ReleaseNotificationPreferences.migrateLegacyPreferences()
    }

     var body: some Scene {
         WindowGroup {
             AppStartupView(startup: startup)
                 .appTheme(appTheme)
                 .modifier(UITestDynamicType())
         }
         .backgroundTask(.appRefresh(BackgroundRefresh.appRefreshIdentifier)) {
             await startup.open()
             guard let container = await startup.container else { return }
             await container.session.handleBackgroundRefresh()
             await container.releaseNotificationCoordinator.reconcile()
             await LibraryWidgetPublisher.shared.refresh(
                 repository: container.libraryRepository, revision: container.session.libraryRevision,
                 prefersDubs: UserDefaults.standard.bool(forKey: EnglishDubTracking.preferenceKey),
                 loadArtwork: false
             )
         }
     }
}

private struct UITestDynamicType: ViewModifier {
    func body(content: Content) -> some View {
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_ACCESSIBILITY_TEXT") {
            content.environment(\.dynamicTypeSize, .accessibility5)
        } else {
            content
        }
    }
}
