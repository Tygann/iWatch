import Foundation

@MainActor
final class FriendsHistoryPublisher {
    private struct Published: Equatable {
        let owner: UUID
        let relationships: Set<UUID>
        let snapshot: [FriendWatch]
    }

    private let defaults: UserDefaults
    private var tail: Task<Void, Never>?
    private var lastPublished: Published?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Serialize writes from foreground and library events. An older request
    /// cannot finish after the latest refresh and replace a newer snapshot.
    func refresh(account: AccountSession, history: @escaping @MainActor () async throws -> [WatchHistoryItem]) async {
        guard let owner = account.userID, account.mayPublishFriendsHistory(for: owner, defaults: defaults),
              let service = account.friendsService else {
            lastPublished = nil
            return
        }
        let predecessor = tail
        let current = Task {
            await predecessor?.value
            guard isAuthorized(account, owner: owner) else { return }
            do {
                let relationships = Set(try await service.connections(owner: owner)
                    .filter { $0.direction == .friend }.map(\.id))
                guard isAuthorized(account, owner: owner) else { return }
                if relationships.isEmpty {
                    lastPublished = nil
                    account.setFriendsHistoryUpdateFailed(false, owner: owner)
                    return
                }
                let snapshot = FriendWatch.snapshot(try await history())
                guard isAuthorized(account, owner: owner) else { return }
                let new = Published(owner: owner, relationships: relationships, snapshot: snapshot)
                let key = AccountSession.publishedKey(owner)
                // An empty store on an uninitialized device may not erase a shared snapshot.
                if (!snapshot.isEmpty || defaults.bool(forKey: key)), new != lastPublished {
                    try await service.publish(snapshot, owner: owner)
                    guard isAuthorized(account, owner: owner) else { return }
                    lastPublished = new
                    defaults.set(!snapshot.isEmpty, forKey: key)
                }
                account.setFriendsHistoryUpdateFailed(false, owner: owner)
            } catch {
                if isAuthorized(account, owner: owner) {
                    account.setFriendsHistoryUpdateFailed(true, owner: owner)
                }
            }
        }
        tail = current
        await withTaskCancellationHandler {
            await current.value
        } onCancel: {
            current.cancel()
        }
    }

    private func isAuthorized(_ account: AccountSession, owner: UUID) -> Bool {
        !Task.isCancelled && account.mayPublishFriendsHistory(for: owner, defaults: defaults)
    }
}
