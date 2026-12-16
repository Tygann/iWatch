import Foundation

enum MediaDetails: Equatable, Sendable {
    case movie(MovieDetails)
    case show(ShowDetails)
}

extension MediaDetails {
    var title: String          { base.title }
    var overview: String?      { base.overview }
    var tagline: String?       { base.tagline }
    var posterPath: String?    { base.posterPath }
    var backdropPath: String?  { base.backdropPath }
    var rating: Double?        { base.rating }
    var ratingCount: Int?      { base.ratingCount }
    var genres: [String]       { base.genres }
//    var releaseYear: String?   { base.releaseYear }
    var releaseDate: Date? {
        if case let .movie(movie) = self { return movie.releaseCalendar?.releaseDate() ?? base.releaseDate }
        return base.releaseDate
    }

    var displaysReleaseDay: Bool {
        if case let .movie(movie) = self {
            return movie.releaseCalendar?.releaseDate() != nil || movie.releaseDayVerified != false
        }
        return true
    }

    var movieRuntimeMinutes: Int? {
        if case let .movie(m) = self { return m.runtimeMinutes }
        return nil
    }

    var showStatusDisplayName: String? {
        guard case let .show(show) = self,
              let status = show.status?.trimmingCharacters(in: .whitespacesAndNewlines),
              !status.isEmpty else {
            return nil
        }

        switch status.lowercased() {
        case "returning series":
            return "Returning"
        case "canceled", "cancelled":
            return "Canceled"
        case "ended":
            return "Ended"
        case "in production":
            return "In Production"
        case "planned":
            return "Planned"
        case "pilot":
            return "Pilot"
        default:
            return status
        }
    }

    var mediaID: MediaID {
        switch self {
        case .movie(let movie):
            return MediaID(kind: .movie, id: movie.common.id, traktID: movie.common.traktID)
        case .show(let show):
            return MediaID(kind: .show, id: show.common.id, traktID: show.common.traktID)
        }
    }

    var showSeasons: [ShowDetails.Season] {
        if case let .show(s) = self { return s.seasons }
        return []
    }

    // Return the MediaCommon directly (no tuple)
    private var base: MediaCommon {
        switch self {
        case .movie(let m): return m.common
        case .show(let s):  return s.common
        }
    }
}

/// The item the person actually tapped; never used as an alternate catalog key.
nonisolated struct MovieCatalogSelection {
    enum Origin: String { case savedLibrary = "Saved library", browse = "Browse", other = "Other entry point" }
    let origin: Origin
    let title: String
    let posterPath: String?
}

nonisolated enum MovieCatalogLookupOutcome: Equatable {
    case success(runtime: Int?)
    case notFound, http(Int), decoding, offline, timedOut, rateLimited, other

    init(error: Error) {
        if let error = error as? AppError {
            switch error {
            case .httpStatus(404, _): self = .notFound
            case .httpStatus(429, _), .rateLimited: self = .rateLimited
            case let .httpStatus(code, _): self = (100...599).contains(code) ? .http(code) : .other
            case .decoding: self = .decoding
            case .network: self = .offline
            default: self = .other
            }
        } else if let error = error as? URLError {
            switch error.code {
            case .timedOut: self = .timedOut
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost: self = .offline
            default: self = .other
            }
        } else {
            self = .other
        }
    }

    var diagnosticText: String {
        switch self {
        case let .success(runtime): return runtime.map { "OK (runtime \($0) min)" } ?? "OK (runtime not provided)"
        case .notFound: return "HTTP 404"
        case let .http(code): return "HTTP \(code)"
        case .decoding: return "Unreadable catalog data"
        case .offline: return "Network unavailable"
        case .timedOut: return "Network timeout"
        case .rateLimited: return "Rate limited"
        case .other: return "Other failure"
        }
    }

    var savedEntryMessage: String {
        switch self {
        case .notFound: return "The catalog couldn’t find this saved movie ID. Your saved entry hasn’t changed."
        case .offline, .timedOut: return "Couldn’t reach the catalog. Check your connection and try again. Your saved entry is still here."
        case .decoding: return "The catalog returned unreadable details for this movie. Your saved entry hasn’t changed."
        default: return "The catalog couldn’t load details for this movie. Your saved entry is still here."
        }
    }
}

nonisolated enum MovieCatalogDiagnostic {
    static func report(ref: MediaID, origin: MovieCatalogSelection.Origin, outcome: MovieCatalogLookupOutcome,
                       version: String, build: String) -> String {
        // Only public title identifiers and a fixed error category. Never add
        // a provider response body, account identifier, history or saved title.
        var lines = [
            "iWatch \(version) (\(build))", "Movie Catalog Details", "Entry: \(origin.rawValue)",
            "TMDB movie ID: \(ref.tmdbID)"
        ]
        if let traktID = ref.traktID { lines.append("Trakt movie ID: \(traktID)") }
        lines.append("Lookup: \(outcome.diagnosticText)")
        return lines.joined(separator: "\n")
    }
}
