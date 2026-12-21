import SwiftUI

struct TraktSettingsSection: View {
    @Environment(AppSession.self) private var session

    private var health: TraktSyncPresentation { session.traktSyncPresentation }

    var body: some View {
        Section("Trakt") {
            TraktConnectionStatus()
            if session.pendingTraktAccountKey != nil {
                TraktResumeAction()
            } else if session.traktConnected {
                let hasPendingChanges = !session.syncDiagnostics.changes.isEmpty
                if hasPendingChanges {
                    TraktPendingChangesSection()
                }
                if let interruption = session.syncDiagnostics.interruption, health.needsAttention {
                    DisclosureGroup("Sync Error Details") {
                        Text(interruption.summary)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                }
                TraktSyncActionButton()
                if !hasPendingChanges && health.needsAttention {
                    Link("Trakt Service Status", destination: URL(string: "https://status.trakt.tv")!)
                }
            }
            if !session.traktIsConnecting {
                TraktConnectionAction()
            }
        }
        .task { await session.refreshSyncDiagnostics() }
    }
}

private struct TraktResumeAction: View {
    @Environment(AppSession.self) private var session
    @State private var accountToConfirm: TraktAccount?
    @State private var showsConfirmation = false

    var body: some View {
        Group {
            if let title = session.syncMaintenanceTitle {
                ProgressView(title)
            } else {
                Button("Resume Trakt Sync") {
                    accountToConfirm = session.pendingTraktAccount
                    showsConfirmation = accountToConfirm != nil
                }
                .disabled(session.syncActionsUnavailable)
            }
            if let error = session.traktLastError {
                DisclosureGroup("Error Details") {
                    Text(error).font(.subheadline).textSelection(.enabled)
                }
            }
        }
        .alert("Resume Trakt Sync?", isPresented: $showsConfirmation, presenting: accountToConfirm) { account in
            Button("Resume Sync") {
                Task { await session.resumeTraktSync(confirmedAccountKey: account.syncKey) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            if let username = account.username, !username.isEmpty {
                Text("Sync your iWatch library with @\(username)? iWatch merges changes from both sides and sends pending edits from this device. It won’t replace your library.")
            } else {
                Text("Sync your iWatch library with the signed-in Trakt account? iWatch merges changes from both sides and sends pending edits from this device. It won’t replace your library.")
            }
        }
    }
}

private struct TraktConnectionStatus: View {
    @Environment(AppSession.self) private var session

    var body: some View {
        let health = session.traktSyncPresentation

        if session.traktIsConnecting {
            ProgressView("Connecting to Trakt…")
        } else if !health.isWorking || session.pendingTraktAccountKey != nil {
            let status = summary(for: health)
            VStack(alignment: .leading, spacing: 4) {
                Text(status.title)
                Text(status.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("trakt-connection")
        }
    }

    private func summary(for health: TraktSyncPresentation) -> (title: String, detail: String) {
        if let account = session.pendingTraktAccount {
            if let username = account.username, !username.isEmpty {
                return ("Trakt Sync Paused", "Signed in as @\(username). Confirm this account to start syncing.")
            }
            return ("Trakt Sync Paused", "Confirm the signed-in account to start syncing.")
        }
        if health.needsAttention || health.title == "Changes Pending" || !session.traktConnected {
            return (health.title, health.detail)
        }
        return ("Connected", "Your Watchlist and watched history sync automatically.")
    }
}

private struct TraktConnectionAction: View {
    @Environment(AppSession.self) private var session
    @State private var showDisconnect = false

    var body: some View {
        Group {
            if session.traktConnected {
                Button("Disconnect Trakt") { showDisconnect = true }
            } else {
                Button("Connect Trakt") { session.startTraktOAuth() }
            }
        }
        .disabled(session.syncActionsUnavailable)
        .confirmationDialog("Disconnect Trakt?", isPresented: $showDisconnect, titleVisibility: .visible) {
            Button("Disconnect Trakt", role: .destructive) { session.logoutTrakt() }
        } message: {
            Text("Your iWatch library will remain. Future changes won’t sync with Trakt until you reconnect.")
        }
    }
}

struct TraktSyncActionButton: View {
    @Environment(AppSession.self) private var session
    @State private var retryOffer: SyncEngine.HistoryRetry?
    @State private var showsRetryConfirmation = false

    var body: some View {
        Group {
            if session.traktSyncPresentation.isWorking {
                let health = session.traktSyncPresentation
                ProgressView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(health.title)
                        if !health.detail.isEmpty {
                            Text(health.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trakt-sync-progress")
            } else {
                Button("Sync Now") {
                    Task {
                        retryOffer = await session.syncTraktNow()
                        showsRetryConfirmation = retryOffer != nil
                    }
                }
                .disabled(session.syncActionsUnavailable)
            }
        }
        .alert("Retry Missing Plays?", isPresented: $showsRetryConfirmation, presenting: retryOffer) { offer in
            Button("Retry Upload") {
                Task { _ = await session.syncTraktNow(historyRetry: offer) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { offer in
            let count = offer.ids.count
            Text("iWatch couldn’t find ^[\(count) watched play](inflect: true) in Trakt history. It will check again before retrying. A play could be duplicated if it hasn’t appeared on Trakt yet.")
        }
    }
}

#if DEBUG
#Preview {
    let container = AppContainer.preview()
    NavigationStack { LibrarySettingsView() }
        .environment(container.session)
        .environment(container)
        .environment(container.router)
}
#endif
