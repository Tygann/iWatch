#if DEBUG && targetEnvironment(simulator)
import Foundation

@MainActor
final class FriendsTestService: FriendsServing {
    private static var active: FriendsTestService?
    let owner: UUID
    private let viewer = UUID(uuidString: "F862A33F-45A8-4D04-AA59-C39D0199BE56")!
    private let contact = UUID(uuidString: "0E00942C-D384-4769-918E-65484C82127E")!
    private let lookupPerson = UUID(uuidString: "18C584D1-836E-40B4-B580-25CA7409BD3C")!
    private let slowPerson = UUID(uuidString: "417F5942-6469-4807-B540-969B772EE16F")!
    private(set) var publishes: [[FriendWatch]] = []
    private var rows: [FriendConnection]
    private var card: FriendCard
    private(set) var ownCardReads = 0
    var beforeNextOwnCardRead: (@MainActor () async -> Void)?
    private var discoveryEnabled = false
    private var blocked: [FriendCard] = []
    private var lookupFailureCount = 0
    private var failDiscoveryWrite = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_DISCOVERY_ERROR")
    private var failBlockedRead = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_BLOCKED_PEOPLE_ERROR")
    private let failsFriendsEntry = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_LOAD_ERROR")
    private let failsColdEntry = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_COLD_LOAD_ERROR")
    private let delaysFriendsRefresh = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_DELAY_REFRESH")
    private var cardToken = "60800f5dcc454d9db879ee57ba78e032"

    init(owner: UUID) {
        self.owner = owner
        let other = ProcessInfo.processInfo.arguments.contains("UITEST_ACCOUNT_OTHER_OWNER")
        card = FriendCard(id: owner, handle: other ? "other_viewer" : "sample_viewer",
                          displayName: other ? "Other Viewer" : "Sample Viewer")
        rows = ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_EMPTY") ? [] : [
            FriendConnection(id: UUID(), personID: viewer, handle: "violet_viewer",
                             displayName: "Violet Viewer", direction: .incoming),
            FriendConnection(id: UUID(), personID: contact, handle: "quiet_film",
                             displayName: "Quiet Film", direction: .outgoing)
        ]
    }

    static func shared(for owner: UUID) -> FriendsTestService {
        if let active, active.owner == owner { return active }
        let fixture = FriendsTestService(owner: owner)
        active = fixture
        return fixture
    }

    func ownCard(owner: UUID) async throws -> FriendCard? {
        ownCardReads += 1
        if let beforeNextOwnCardRead {
            self.beforeNextOwnCardRead = nil
            await beforeNextOwnCardRead()
        }
        // The shared account model preloads on Account, then refreshes on entry.
        // Distinguish a cold read failure from a warm navigation refresh failure.
        if (failsFriendsEntry && ownCardReads == 2) || (failsColdEntry && ownCardReads == 1) {
            try await Task.sleep(for: .seconds(5))
            throw CocoaError(.fileReadUnknown)
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_ACCOUNT_DELAY_PROFILE") && ownCardReads == 1 {
            try await Task.sleep(for: .seconds(20))
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS_SLOW_NAV_REFRESH") && ownCardReads > 1 {
            try await Task.sleep(for: .seconds(8))
        }
        if delaysFriendsRefresh && ownCardReads > 1 {
            try await Task.sleep(for: .seconds(3))
        }
        return card
    }

    func setHandle(_ handle: String, owner: UUID) async throws -> FriendCard {
        card = FriendCard(id: owner, handle: handle, displayName: card.displayName)
        return card
    }

    func lookup(_ handle: String, owner: UUID) async throws -> FriendCard? {
        if blocked.contains(where: { $0.handle == handle }) { return nil }
        if handle == "lookup_error" { throw CocoaError(.fileReadUnknown) }
        if handle == "slow_friend" {
            try await Task.sleep(for: .seconds(5))
            return FriendCard(id: slowPerson, handle: handle, displayName: "Slow Friend")
        }
        return handle == "arc_friend" ? FriendCard(id: lookupPerson, handle: handle, displayName: "Arc Friend") : nil
    }

    func search(_ prefix: String, owner: UUID) async throws -> [FriendCard] {
        // Invalid queries should be rejected before reaching the fixture service.
        guard FriendHandle.normalizedPrefix(prefix) == prefix else { throw CocoaError(.fileReadUnknown) }
        if prefix == "lookup_error" && lookupFailureCount == 0 {
            lookupFailureCount += 1
            throw CocoaError(.fileReadUnknown)
        }
        if prefix == "slow_friend" && !blocked.contains(where: { $0.id == slowPerson }) {
            try await Task.sleep(for: .seconds(5))
            return [FriendCard(id: slowPerson, handle: prefix, displayName: "Slow Friend")]
        }
        if "arc_friend".hasPrefix(prefix) && !blocked.contains(where: { $0.id == lookupPerson }) {
            return [FriendCard(id: lookupPerson, handle: "arc_friend", displayName: "Arc Friend")]
        }
        return []
    }

    func discoverability(owner: UUID) async throws -> Bool { discoveryEnabled }
    func setDiscoverability(_ enabled: Bool, owner: UUID) async throws -> Bool {
        if failDiscoveryWrite {
            failDiscoveryWrite = false
            throw CocoaError(.fileWriteUnknown)
        }
        discoveryEnabled = enabled
        return discoveryEnabled
    }

    func block(_ handle: String, person: UUID, owner: UUID) async throws {
        if blocked.contains(where: { $0.id == person }) { return }
        let identity: FriendCard
        if let row = rows.first(where: { $0.personID == person && $0.handle == handle }) {
            identity = FriendCard(id: person, handle: handle, displayName: row.displayName)
        } else if let found = try await lookup(handle, owner: owner), found.id == person {
            identity = found
        } else { throw CocoaError(.fileNoSuchFile) }
        blocked.append(identity)
        rows.removeAll { $0.personID == person }
    }

    func unblock(_ person: UUID, owner: UUID) async throws { blocked.removeAll { $0.id == person } }
    func blockedPeople(owner: UUID) async throws -> [FriendCard] {
        if failBlockedRead {
            failBlockedRead = false
            try await Task.sleep(for: .milliseconds(700))
            throw CocoaError(.fileReadUnknown)
        }
        return blocked
    }

    func createInvite(owner: UUID) async throws -> FriendInvite {
        FriendInvite(token: "da487fefb426479492021d8a13ddcabc")
    }

    func previewInvite(_ token: String, owner: UUID) async throws -> FriendCard? {
        token == "da487fefb426479492021d8a13ddcabc" && !blocked.contains(where: { $0.id == viewer })
            ? FriendCard(id: viewer, handle: "violet_viewer", displayName: "Violet Viewer") : nil
    }

    func previewCard(_ token: String, owner: UUID) async throws -> FriendCard? {
        token == cardToken && !blocked.contains(where: { $0.id == viewer })
            ? FriendCard(id: viewer, handle: "violet_viewer", displayName: "Violet Viewer") : nil
    }

    func card(regenerate: Bool, owner: UUID) async throws -> FriendCardLink {
        if regenerate { cardToken = "a98dfc0c003140ac859bf8845ac14279" }
        return FriendCardLink(token: cardToken)
    }

    func sendRequest(to target: FriendsRequestTarget, expectedPerson: UUID, owner: UUID) async throws {
        let person: FriendCard?
        switch target {
        case let .handle(handle):
            if handle == "slow_friend" {
                try await Task.sleep(for: .seconds(4))
                person = FriendCard(id: slowPerson, handle: handle, displayName: "Slow Friend")
            } else {
                person = try await lookup(handle, owner: owner)
            }
        case let .invite(token): person = try await previewInvite(token, owner: owner)
        case let .card(token): person = try await previewCard(token, owner: owner)
        }
        guard let person, person.id == expectedPerson, !blocked.contains(where: { $0.id == person.id }),
              !rows.contains(where: { $0.personID == person.id }) else {
            throw CocoaError(.fileWriteFileExists)
        }
        rows.append(FriendConnection(id: UUID(), personID: person.id, handle: person.handle,
                                     displayName: person.displayName, direction: .outgoing))
    }

    func connections(owner: UUID) async throws -> [FriendConnection] { rows }

    func respond(to id: UUID, accept: Bool, owner: UUID) async throws {
        guard let index = rows.firstIndex(where: { $0.id == id && $0.direction == .incoming }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let row = rows.remove(at: index)
        if accept {
            rows.append(FriendConnection(id: row.id, personID: row.personID, handle: row.handle,
                                         displayName: row.displayName, direction: .friend))
        }
    }

    func remove(_ id: UUID, owner: UUID) async throws { rows.removeAll { $0.id == id } }

    func history(of friend: UUID, owner: UUID) async throws -> [FriendWatch] {
        guard rows.contains(where: { $0.personID == friend && $0.direction == .friend }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        return FriendWatch.snapshot([
            WatchHistoryItem(id: UUID(), mediaID: MediaID(kind: .movie, id: 101),
                             showID: nil, seasonNumber: nil, episodeNumber: nil, watchedAt: .now)
        ])
    }

    func publish(_ items: [FriendWatch], owner: UUID) async throws { publishes.append(items) }
}
#endif
