import Foundation

enum AppError: LocalizedError {
    case network(String)
    case httpStatus(code: Int, message: String?)
    case rateLimited(retryAfter: TimeInterval?)
    case decoding(Error)
    case featureNotImplemented(String)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .network(let m): return m
        case .httpStatus(let code, let msg): return "HTTP \(code): \(msg ?? "Unknown")"
        case let .rateLimited(retryAfter):
            guard let retryAfter, retryAfter.isFinite, retryAfter >= 0,
                  retryAfter < Double(Int.max) else { return "Rate limited." }
            return "Rate limited. Retry after \(Int(retryAfter.rounded(.up))) seconds."
        case .decoding(let e): return "Decoding error: \(e.localizedDescription)"
        case .featureNotImplemented(let what): return "Not implemented: \(what)"
        case .unknown(let m): return m
        }
    }
}

/// Common helpers for NSError bridging
extension Error {
    nonisolated var isCancelled: Bool {
        if self is CancellationError { return true }
        let nsErr = self as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }
}
