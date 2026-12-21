import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct ReleaseNotificationsSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var settingsOpenFailed = false

    @AppStorage(ReleaseNotificationPreferences.episodesEnabledKey) private var episodesEnabled = false
    @AppStorage(ReleaseNotificationPreferences.moviesEnabledKey) private var moviesEnabled = false
    @AppStorage(ReleaseNotificationPreferences.timingKey) private var timing = ReleaseNotificationTiming.atRelease

    @AppStorage(ReleaseNotificationPreferences.customAmountKey)
    private var customAmount = CustomReleaseReminder.defaultAmount
    @AppStorage(ReleaseNotificationPreferences.customUnitKey)
    private var customUnit = ReleaseReminderUnit.minutes

    @State private var isUpdatingAuthorization = false

    private var coordinator: ReleaseNotificationCoordinator {
        container.releaseNotificationCoordinator
    }

    var body: some View {
        Form {
            Section {
                SettingsStatusRow(title: "System Notifications", detail: permission.detail, symbol: "bell.badge",
                                  needsAttention: coordinator.authorizationStatus == .denied, badgeTint: .red) {
                    if isUpdatingAuthorization {
                        ProgressView().accessibilityLabel("Updating notification access")
                    } else if permission.action == .settings {
                        Button {
                            openNotificationSettings()
                        } label: {
                            Text("Settings")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Notification Settings")
                        .disabled(container.session.isReadOnlyPreview)
                    }
                }
            }

            if settingsOpenFailed {
                Section { Text("iOS Settings couldn’t be opened. Open Settings > Notifications > iWatch.") }
            }
            Section {
                Toggle("TV Episodes", isOn: $episodesEnabled)
                Toggle("Movies", isOn: $moviesEnabled)
            } header: {
                Text("Releases")
            } footer: {
                Text("Get reminders for releases already in your iWatch library.")
            }
            .disabled(isUpdatingAuthorization)

            Section {
                Picker("Notify Me", selection: $timing) {
                    ForEach(ReleaseNotificationTiming.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                if timing == .custom {
                    customAmountRow
                }
            } footer: {
                if timing == .custom {
                    Text("Choose up to 30 days in advance. Reminders that would fall in the past aren’t sent.")
                }
                Text("When an exact episode airtime isn’t available, iWatch sends the reminder at 9:00 AM local time. Movie reminders are always sent the morning of release.")
            }
            .disabled(!episodesEnabled && !moviesEnabled)

            if episodesEnabled || moviesEnabled {
                Section("Status") {
                    NavigationLink {
                        ScheduledReleaseRemindersView()
                    } label: {
                        LabeledContent("Scheduled Reminders", value: "\(coordinator.scheduledCount)")
                    }
                }
            }
        }
        .disabled(container.session.isReadOnlyPreview)
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await coordinator.refreshStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !container.session.isReadOnlyPreview else { return }
            Task { await coordinator.reconcile() }
        }
        .onChange(of: episodesEnabled) { _, enabled in updateReminders(requestPermission: enabled) }
        .onChange(of: moviesEnabled) { _, enabled in updateReminders(requestPermission: enabled) }
        .onChange(of: timing) { _, _ in updateReminders() }
        .onChange(of: customAmount) { _, _ in
            if timing == .custom { updateReminders() }
        }
        .onChange(of: customUnit) { _, unit in
            customAmount = CustomReleaseReminder(amount: customAmount, unit: unit).amount
            if timing == .custom { updateReminders() }
        }
    }

    @ViewBuilder
    private var customAmountRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text("Amount").accessibilityHidden(true)
            HStack(spacing: 4) {
                TextField("Amount", value: amount, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Custom reminder amount")
                Picker("Unit", selection: $customUnit) {
                    ForEach(ReleaseReminderUnit.allCases) { unit in
                        Text(unit.rawValue).tag(unit)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var amount: Binding<Int> {
        Binding(
            get: { CustomReleaseReminder(amount: customAmount, unit: customUnit).amount },
            set: { customAmount = CustomReleaseReminder(amount: $0, unit: customUnit).amount }
        )
    }

    private var permission: NotificationPermissionPresentation {
        .resolve(coordinator.authorizationStatus)
    }

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        openURL(url) { accepted in settingsOpenFailed = !accepted }
    }

    private func updateReminders(requestPermission: Bool = false) {
        guard !container.session.isReadOnlyPreview else { return }
        let shouldRequestPermission = requestPermission
            && coordinator.authorizationStatus == .notDetermined
            && !isUpdatingAuthorization
        if shouldRequestPermission {
            isUpdatingAuthorization = true
        }
        Task {
            if shouldRequestPermission {
                await coordinator.requestPermission()
                isUpdatingAuthorization = false
            }
            await coordinator.reconcile()
        }
    }
}

private struct ScheduledReleaseRemindersView: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let coordinator = container.releaseNotificationCoordinator
        List {
            if coordinator.scheduledReminders.isEmpty {
                ContentUnavailableView(
                    "No Scheduled Reminders", systemImage: "bell",
                    description: Text("Upcoming release alerts will appear here once scheduled.")
                )
            } else {
                Section {
                    ForEach(coordinator.scheduledReminders) { reminder in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(reminder.title)
                            Text(reminder.fireDate, format: .dateTime.month().day().year().hour().minute())
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Alert Time")
                } footer: {
                    Text("Times show when iWatch will send the alert, in your local time.")
                }
            }
        }
        .navigationTitle("Scheduled Reminders")
        .navigationBarTitleDisplayMode(.inline)
        .task { await coordinator.refreshStatus() }
    }
}

#Preview {
    let container = AppContainer.preview()
    NavigationStack {
        ReleaseNotificationsSettingsView()
    }
    .environment(container)
    .environment(container.session)
    .environment(container.router)
    .modelContainer(container.persistence.modelContainer)
}
