import Foundation

/// Only the signed-in owner's own presentation text. No social relationships,
/// card links, credentials, permissions or account authorization are persisted.
struct AccountPresentationStore {
    struct Snapshot: Codable, Equatable {
        let owner: UUID
        var displayName: String?
        var username: String?
    }

    var directory = URL.applicationSupportDirectory.appending(path: "AccountPresentation", directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "profile.json") }

    func read(for owner: UUID) -> Snapshot? {
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.owner == owner else { return nil }
        return snapshot
    }

    func restore(for owner: UUID?) -> Snapshot? {
        guard let owner, let snapshot = read(for: owner) else {
            clear()
            return nil
        }
        return snapshot
    }

    func write(_ snapshot: Snapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtection])
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }

    func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}
