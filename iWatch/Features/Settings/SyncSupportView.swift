import SwiftUI
import UIKit

extension MovieCatalogDiagnostic {
    @MainActor
    static func copyToClipboard(_ report: String) {
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": report]],
            options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(300)]
        )
    }
}

struct SyncSupportView: View {
    static let contactURL = URL(string: "https://tylerkeegan.com/iwatch/support/")!

    @Environment(AppSession.self) private var session

    @State private var copiedCatalogDetails = false

    private var report: String {
        SyncSupportReport.make(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—",
            connected: session.traktConnected, cloudStatus: session.cloudSyncStatus,
            lastCloudActivity: session.lastCloudActivityAt, diagnostics: session.syncDiagnostics)
    }

    var body: some View {
        Form {
            Section {
                Link("Contact Support", destination: Self.contactURL)
            } footer: {
                Text("Describe what happened and what you expected. A screenshot can help explain the problem.")
            }
            Section {
                DisclosureGroup("Review Diagnostic Report") {
                    Text(report).font(.footnote.monospaced()).textSelection(.enabled)
                }
                ShareLink(item: report) {
                    Label("Share Diagnostic Report", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("Includes app version, sync status, transfer dates, queue counts, and the stage where sync stopped. Excludes account details, library titles, and raw service errors. Nothing is sent automatically.")
            }
            if let catalogReport = session.latestMovieCatalogReport {
                Section {
                    Button("Copy Catalog Details", systemImage: "doc.on.doc") {
                        MovieCatalogDiagnostic.copyToClipboard(catalogReport)
                        copiedCatalogDetails = true
                    }
                } header: {
                    Text("Movie Catalog")
                } footer: {
                    Text("Copies the movie IDs and result of your latest movie lookup to this device for five minutes. Nothing is sent automatically.")
                }
            }
        }
        .alert("Catalog details copied", isPresented: $copiedCatalogDetails) {
            Button("OK", role: .cancel) {}
        }
        .navigationTitle("Contact Support")
        .navigationBarTitleDisplayMode(.inline)
        .task { await session.refreshSyncDiagnostics() }
    }
}

/// An allowlist: never export provider errors, pending-change payloads, or account identity.
enum SyncSupportReport {
    static func make(version: String, build: String, connected: Bool,
                     cloudStatus: AppSession.CloudSyncStatus, lastCloudActivity: Date?,
                     diagnostics: SyncDiagnostics) -> String {
        func date(_ value: Date?) -> String { value?.ISO8601Format() ?? "Not recorded" }
        return """
        iWatch Support Report
        Version: \(version) (\(build))
        Trakt connected: \(connected ? "Yes" : "No")
        iCloud status: \(cloudStatus.title)
        Last iCloud activity: \(date(lastCloudActivity))
        Initial Trakt import complete: \(diagnostics.initialBaselineComplete ? "Yes" : "No")
        Last Trakt download: \(date(diagnostics.lastSuccessfulPullAt))
        Last Trakt upload pass: \(date(diagnostics.lastSuccessfulPushAt))
        Latest sync interruption: \(diagnostics.interruption?.summary ?? "Not recorded")
        Waiting uploads: \(diagnostics.pendingOperationCount)
        Processing uploads: \(diagnostics.processingOperationCount)
        Stopped uploads: \(diagnostics.deadletterOperationCount)
        Unconfirmed changes: \(diagnostics.changes.filter { $0.state == .confirming }.count)
        Possible duplicates: \(diagnostics.duplicateCandidateCount)
        """
    }
}
