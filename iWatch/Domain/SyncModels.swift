import Foundation

enum SyncProgress: Equatable, Sendable {
    case idle
    case checkingLocalData
    case downloadingWatchlist(Int)
    case downloadingHistory(Int)
    case saving(watchlistItems: Int, historyItems: Int)
    case uploadingChanges(Int)
    case complete
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "Idle"
        case .checkingLocalData: return "Checking local data…"
        case .downloadingWatchlist: return "Downloading watchlist…"
        case .downloadingHistory: return "Downloading history…"
        case .saving: return "Saving Trakt library…"
        case .uploadingChanges: return "Uploading local changes…"
        case .complete: return "Up to Date"
        case .failed: return "Needs Attention"
        }
    }

    var detail: String? {
        switch self {
        case let .downloadingWatchlist(count), let .downloadingHistory(count):
            return count == 1 ? "1 item received" : "\(count) items received"
        case let .saving(watchlistItems, historyItems):
            return "\(watchlistItems) watchlist items and \(historyItems) history entries"
        case let .uploadingChanges(count):
            return count == 1 ? "1 queued change" : "\(count) queued changes"
        case let .failed(message):
            return message
        default:
            return nil
        }
    }
}

struct SyncDiagnostics: Equatable, Sendable {
    let initialBaselineComplete: Bool
    let importedMovieCount: Int
    let importedShowCount: Int
    let importedHistoryCount: Int
    let pendingOperationCount: Int
    let processingOperationCount: Int
    let deadletterOperationCount: Int
    let duplicateCandidateCount: Int
    let lastSuccessfulPullAt: Date?
    let lastSuccessfulPushAt: Date?
    let lastSeenRemoteActivityAt: Date?
    let lastErrorDescription: String?

    var changes: [SyncPendingChange] = []
    var failure: SyncFailure?
    var interruption: SyncInterruption?

    nonisolated var hasPendingWork: Bool {
        pendingOperationCount > 0 || processingOperationCount > 0
    }

    nonisolated var hasIssues: Bool {
        deadletterOperationCount > 0 || duplicateCandidateCount > 0 || lastErrorDescription != nil
    }

    static let empty = SyncDiagnostics(
        initialBaselineComplete: false,
        importedMovieCount: 0,
        importedShowCount: 0,
        importedHistoryCount: 0,
        pendingOperationCount: 0,
        processingOperationCount: 0,
        deadletterOperationCount: 0,
        duplicateCandidateCount: 0,
        lastSuccessfulPullAt: nil,
        lastSuccessfulPushAt: nil,
        lastSeenRemoteActivityAt: nil,
        lastErrorDescription: nil
    )
}

struct SyncIntegrityRepairSummary: Equatable, Sendable {
    let mediaMerged: Int
    let episodesMerged: Int
    let watchlistMerged: Int
    let watchedEventsMerged: Int
    let showDispositionsMerged: Int
    let operationsMerged: Int
    let syncStatesMerged: Int
    let prunedCompletedOperations: Int

    nonisolated var totalChanges: Int {
        mediaMerged +
        episodesMerged +
        watchlistMerged +
        watchedEventsMerged +
        showDispositionsMerged +
        operationsMerged +
        syncStatesMerged +
        prunedCompletedOperations
    }

    static let empty = SyncIntegrityRepairSummary(
        mediaMerged: 0,
        episodesMerged: 0,
        watchlistMerged: 0,
        watchedEventsMerged: 0,
        showDispositionsMerged: 0,
        operationsMerged: 0,
        syncStatesMerged: 0,
        prunedCompletedOperations: 0
    )
}

/// Presentation-safe snapshots; never expose account keys or encoded outbox payloads to views.
nonisolated struct SyncPendingChange: Equatable, Sendable, Identifiable {
    let id: UUID
    let title: String
    let action: String
    let createdAt: Date
    let state: State
    let isOnThisDevice: Bool

    enum State: Equatable, Sendable {
        case waiting, uploading, failed, confirming
    }
}

/// Stable, share-safe diagnostics. No identifiers, payloads, provider text, or credentials.
nonisolated struct SyncInterruption: Equatable, Sendable {
    enum Stage: String, Sendable {
        case account = "Account check"
        case local = "Local library check"
        case watchlist = "Watchlist download"
        case history = "History download"
        case saving = "Saving downloaded changes"
        case upload = "Uploading queued changes"
    }

    enum Cause: String, Sendable {
        case accountChanged = "Signed-in account does not match the linked library"
        case noLinkedAccount = "Library account link unavailable"
        case diagnosticCurrentIDMatches = "Current Trakt ID matches; diagnostic only, no sync performed"
        case diagnosticAlternateIDMatches = "Alternate Trakt ID matches the saved library; diagnostic only, no sync performed"
        case diagnosticNoIDMatches = "Neither Trakt ID matches the saved library; diagnostic only, no sync performed"
        case cancelled = "Sync was interrupted"
        case rateLimited = "Trakt requested a pause"
        case network = "Network request interrupted"
        case server = "Trakt returned a server error"
        case other = "Sync request failed"
    }

    let stage: Stage
    let cause: Cause

    init(stage: Stage, error: any Error) {
        self.stage = stage
        if let accountCheck = error as? TraktSyncAccountCheck {
            switch accountCheck {
            case .differentAccount: cause = .accountChanged
            case .notLinked: cause = .noLinkedAccount
            case .diagnosticCurrentIDMatches: cause = .diagnosticCurrentIDMatches
            case .diagnosticAlternateIDMatches: cause = .diagnosticAlternateIDMatches
            case .diagnosticNoIDMatches: cause = .diagnosticNoIDMatches
            }
        } else if let error = error as? AppError {
            switch error {
            case .rateLimited: cause = .rateLimited
            case let .httpStatus(code, _) where (500...599).contains(code): cause = .server
            default: cause = .other
            }
        } else {
            cause = error.isCancelled ? .cancelled : (error is URLError ? .network : .other)
        }
    }

    var summary: String { "\(stage.rawValue): \(cause.rawValue)" }
}

nonisolated enum TraktSyncAccountCheck: LocalizedError, Equatable {
    case notLinked
    case differentAccount
    case diagnosticCurrentIDMatches
    case diagnosticAlternateIDMatches
    case diagnosticNoIDMatches

    var errorDescription: String? {
        switch self {
        case .notLinked: "iWatch couldn’t verify the linked Trakt account. Pending changes are still saved."
        case .differentAccount: "The signed-in Trakt account doesn’t match this library. No changes were sent."
        case .diagnosticCurrentIDMatches, .diagnosticAlternateIDMatches, .diagnosticNoIDMatches:
            "The account check finished. This diagnostic preview doesn’t sync changes."
        }
    }
}

nonisolated enum SyncFailure: Equatable, Sendable {
    case offline, confirmation, ambiguous, other
}
