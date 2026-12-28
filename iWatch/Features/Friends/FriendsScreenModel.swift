import Foundation
import Observation

@MainActor
@Observable
final class FriendsScreenModel {
    private let account: AccountSession
    private let service: any FriendsServing
    let owner: UUID
    private(set) var ownCard: FriendCard?
    private(set) var connections: [FriendConnection] = []
    private(set) var didLoad = false
    private(set) var isBusy = false
    private(set) var error: String?

    init(account: AccountSession, service: any FriendsServing, owner: UUID) {
        self.account = account
        self.service = service
        self.owner = owner
    }

    var isCurrent: Bool { !Task.isCancelled && account.userID == owner }

    var historySyncFailed: Bool { account.friendsHistoryUpdateFailed }

    func refresh() async {
        guard isCurrent, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        do {
            let ownCard = try await service.ownCard(owner: owner)
            let connections = try await service.connections(owner: owner)
            guard isCurrent else { return }
            self.ownCard = ownCard
            self.connections = connections
            didLoad = true
            account.refreshFriendsSharing()
        } catch {
            if isCurrent {
                self.ownCard = nil
                connections = []
                self.error = "Friends couldn’t be loaded. Try again."
            }
        }
    }

    func setHandle(_ input: String) async {
        guard let handle = FriendHandle.normalized(input) else { return }
        _ = await perform("That username couldn’t be saved. Try another.") {
            let card = try await service.setHandle(handle, owner: owner)
            if isCurrent { ownCard = card }
        }
    }

    func find(_ target: FriendsRequestTarget) async -> FriendCard? {
        switch target {
        case let .handle(handle):
            return await perform("The username couldn’t be looked up. Try again.") {
                try await service.lookup(handle, owner: owner)
            } ?? nil
        case let .invite(token):
            return await perform("The invite couldn’t be opened. Try again.") {
                try await service.previewInvite(token, owner: owner)
            } ?? nil
        case let .card(token):
            return await perform("The iWatch Card couldn’t be opened. Try again.") {
                try await service.previewCard(token, owner: owner)
            } ?? nil
        }
    }

    func search(_ prefix: String) async throws -> [FriendCard] {
        guard isCurrent, let prefix = FriendHandle.normalizedPrefix(prefix) else { return [] }
        let results = try await service.search(prefix, owner: owner)
        guard isCurrent else { throw CancellationError() }
        return results
    }

    func discoverability() async throws -> Bool {
        guard isCurrent else { throw CancellationError() }
        return try await service.discoverability(owner: owner)
    }

    func setDiscoverability(_ enabled: Bool) async throws -> Bool {
        guard isCurrent else { throw CancellationError() }
        return try await service.setDiscoverability(enabled, owner: owner)
    }

    func block(_ handle: String, person: UUID) async -> Bool {
        await perform("The block couldn’t be verified. Refresh before trying again.") {
            try await service.block(handle, person: person, owner: owner)
            if isCurrent {
                connections.removeAll { $0.personID == person }
                account.refreshFriendsSharing()
            }
        } != nil
    }

    func unblock(_ person: UUID) async -> Bool {
        await perform("The unblock couldn’t be verified. Refresh before trying again.") {
            try await service.unblock(person, owner: owner)
        } != nil
    }

    func blockedPeople() async throws -> [FriendCard] {
        guard isCurrent else { throw CancellationError() }
        let people = try await service.blockedPeople(owner: owner)
        guard isCurrent else { throw CancellationError() }
        return people
    }

    func invite() async -> FriendInvite? {
        await perform("The invite couldn’t be created. Try again.") {
            try await service.createInvite(owner: owner)
        }
    }

    func card(regenerate: Bool = false) async -> FriendCardLink? {
        await perform("The iWatch Card couldn’t be loaded. Try again.") {
            try await service.card(regenerate: regenerate, owner: owner)
        }
    }

    func request(_ target: FriendsRequestTarget, matching person: UUID) async -> Bool {
        await perform("The friend request couldn’t be sent. Try again.") {
            try await service.sendRequest(to: target, expectedPerson: person, owner: owner)
            if isCurrent { account.recordFriendsConsent(for: owner) }
        } != nil
    }

    func respond(_ connection: FriendConnection, accept: Bool) async -> Bool {
        guard connection.direction == .incoming else { return false }
        return await perform("The friend request couldn’t be updated. Try again.") {
            try await service.respond(to: connection.id, accept: accept, owner: owner)
            if isCurrent && accept { account.recordFriendsConsent(for: owner) }
        } != nil
    }

    func remove(_ connection: FriendConnection) async -> Bool {
        await perform("The connection couldn’t be removed. Try again.") {
            try await service.remove(connection.id, owner: owner)
            if isCurrent { account.refreshFriendsSharing() }
        } != nil
    }

    func watchHistory(of connection: FriendConnection) async throws -> [FriendWatch] {
        guard isCurrent, connection.direction == .friend,
              connections.contains(where: { $0.id == connection.id && $0.direction == .friend }) else {
            throw CancellationError()
        }
        let result = try await service.history(of: connection.personID, owner: owner)
        guard isCurrent else { throw CancellationError() }
        return result
    }

    private func perform<T>(_ message: String, _ operation: @MainActor () async throws -> T) async -> T? {
        guard isCurrent, !isBusy else { return nil }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let result = try await operation()
            return isCurrent ? result : nil
        } catch {
            if isCurrent { self.error = message }
            return nil
        }
    }
}
