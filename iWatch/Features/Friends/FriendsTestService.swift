#if DEBUG && targetEnvironment(simulator)
import Foundation

@MainActor
final class FriendsTestService: FriendsServing {
    private static var active: FriendsTestService?
    let owner: UUID
    private let viewer = UUID(uuidString: "F862A33F-45A8-4D04-AA59-C39D0199BE56")!
    private let contact = UUID(uuidString: "0E00942C-D384-4769-918E-65484C82127E")!
    private(set) var publishes: [[FriendWatch]] = []
    private var rows: [FriendConnection]
    private var card: FriendCard
    private var cardToken = "60800f5dcc454d9db879ee57ba78e032"

    init(owner: UUID) {
        self.owner = owner
        card = FriendCard(id: owner, handle: "sample_viewer", displayName: "Sample Viewer")
        rows = [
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

    func ownCard(owner: UUID) async throws -> FriendCard? { card }

    func setHandle(_ handle: String, owner: UUID) async throws -> FriendCard {
        card = FriendCard(id: owner, handle: handle, displayName: card.displayName)
        return card
    }

    func lookup(_ handle: String, owner: UUID) async throws -> FriendCard? {
        handle == "arc_friend" ? FriendCard(id: UUID(), handle: handle, displayName: "Arc Friend") : nil
    }

    func createInvite(owner: UUID) async throws -> FriendInvite {
        FriendInvite(token: "da487fefb426479492021d8a13ddcabc")
    }

    func previewInvite(_ token: String, owner: UUID) async throws -> FriendCard? {
        token == "da487fefb426479492021d8a13ddcabc"
            ? FriendCard(id: viewer, handle: "violet_viewer", displayName: "Violet Viewer") : nil
    }

    func previewCard(_ token: String, owner: UUID) async throws -> FriendCard? {
        token == cardToken
            ? FriendCard(id: viewer, handle: "violet_viewer", displayName: "Violet Viewer") : nil
    }

    func card(regenerate: Bool, owner: UUID) async throws -> FriendCardLink {
        if regenerate { cardToken = "a98dfc0c003140ac859bf8845ac14279" }
        return FriendCardLink(token: cardToken)
    }

    func sendRequest(to target: FriendsRequestTarget, expectedPerson: UUID, owner: UUID) async throws {
        rows.append(FriendConnection(id: UUID(), personID: UUID(), handle: "arc_friend",
                                     displayName: "Arc Friend", direction: .outgoing))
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
