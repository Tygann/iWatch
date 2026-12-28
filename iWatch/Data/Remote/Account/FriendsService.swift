import Foundation
import Supabase

@MainActor
protocol FriendsServing {
    func ownCard(owner: UUID) async throws -> FriendCard?
    func setHandle(_ handle: String, owner: UUID) async throws -> FriendCard
    func lookup(_ handle: String, owner: UUID) async throws -> FriendCard?
    func search(_ prefix: String, owner: UUID) async throws -> [FriendCard]
    func discoverability(owner: UUID) async throws -> Bool
    func setDiscoverability(_ enabled: Bool, owner: UUID) async throws -> Bool
    func block(_ handle: String, person: UUID, owner: UUID) async throws
    func unblock(_ person: UUID, owner: UUID) async throws
    func blockedPeople(owner: UUID) async throws -> [FriendCard]
    func createInvite(owner: UUID) async throws -> FriendInvite
    func previewCard(_ token: String, owner: UUID) async throws -> FriendCard?
    func card(regenerate: Bool, owner: UUID) async throws -> FriendCardLink
    func previewInvite(_ token: String, owner: UUID) async throws -> FriendCard?
    func sendRequest(to target: FriendsRequestTarget, expectedPerson: UUID, owner: UUID) async throws
    func connections(owner: UUID) async throws -> [FriendConnection]
    func respond(to id: UUID, accept: Bool, owner: UUID) async throws
    func remove(_ id: UUID, owner: UUID) async throws
    func history(of friend: UUID, owner: UUID) async throws -> [FriendWatch]
    func publish(_ items: [FriendWatch], owner: UUID) async throws
}

nonisolated enum FriendsRequestTarget: Equatable, Sendable {
    case handle(String), invite(String), card(String)

    static func link(_ value: String) -> Self? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let route = Self.link(url) { return route }
        return FriendInvite.token(from: trimmed).map(Self.invite)
    }

    static func link(_ url: URL) -> Self? {
        if let token = FriendCardLink.token(from: url) { return .card(token) }
        if let token = FriendInvite.token(from: url) { return .invite(token) }
        return nil
    }
}

@MainActor
struct SupabaseFriendsService: FriendsServing {
    let client: SupabaseClient

    private func validate(_ owner: UUID) throws {
        try Task.checkCancellation()
        guard client.auth.currentSession?.user.id == owner else { throw CancellationError() }
    }

    func ownCard(owner: UUID) async throws -> FriendCard? {
        try validate(owner)
        let rows: [FriendCard] = try await client.rpc("friends_me").execute().value
        return rows.first
    }

    func setHandle(_ handle: String, owner: UUID) async throws -> FriendCard {
        try validate(owner)
        return try await client.rpc("friends_set_handle", params: ["p_handle": handle]).single().execute().value
    }

    func lookup(_ handle: String, owner: UUID) async throws -> FriendCard? {
        try validate(owner)
        let rows: [FriendCard] = try await client.rpc("friends_lookup", params: ["p_handle": handle]).execute().value
        return rows.first
    }

    func search(_ prefix: String, owner: UUID) async throws -> [FriendCard] {
        try validate(owner)
        guard let prefix = FriendHandle.normalizedPrefix(prefix) else { return [] }
        let rows: [FriendCard] = try await client.rpc("friends_search", params: ["p_prefix": prefix]).execute().value
        try validate(owner)
        return rows
    }

    func discoverability(owner: UUID) async throws -> Bool {
        try validate(owner)
        let enabled: Bool = try await client.rpc("friends_discoverability").execute().value
        try validate(owner)
        return enabled
    }

    func setDiscoverability(_ enabled: Bool, owner: UUID) async throws -> Bool {
        try validate(owner)
        let result: Bool = try await client.rpc("friends_set_discoverability", params: ["p_discoverable": enabled]).execute().value
        try validate(owner)
        return result
    }

    func block(_ handle: String, person: UUID, owner: UUID) async throws {
        struct Params: Encodable { let p_handle: String; let p_expected_person: UUID }
        try validate(owner)
        try await client.rpc("friends_block", params: Params(p_handle: handle, p_expected_person: person)).execute()
        try validate(owner)
    }

    func unblock(_ person: UUID, owner: UUID) async throws {
        try validate(owner)
        try await client.rpc("friends_unblock", params: ["p_person": person]).execute()
        try validate(owner)
    }

    func blockedPeople(owner: UUID) async throws -> [FriendCard] {
        try validate(owner)
        let rows: [FriendCard] = try await client.rpc("friends_blocked_people").execute().value
        try validate(owner)
        return rows
    }

    func createInvite(owner: UUID) async throws -> FriendInvite {
        try validate(owner)
        return try await client.rpc("friends_create_invite").single().execute().value
    }

    func previewInvite(_ token: String, owner: UUID) async throws -> FriendCard? {
        try validate(owner)
        let rows: [FriendCard] = try await client.rpc("friends_preview_invite", params: ["p_token": token]).execute().value
        return rows.first
    }

    func previewCard(_ token: String, owner: UUID) async throws -> FriendCard? {
        try validate(owner)
        let rows: [FriendCard] = try await client.rpc("friends_preview_card", params: ["p_token": token]).execute().value
        return rows.first
    }

    func card(regenerate: Bool, owner: UUID) async throws -> FriendCardLink {
        try validate(owner)
        return try await client.rpc(regenerate ? "friends_regenerate_card" : "friends_card").single().execute().value
    }

    func sendRequest(to target: FriendsRequestTarget, expectedPerson: UUID, owner: UUID) async throws {
        try validate(owner)
        switch target {
        case let .handle(handle):
            struct Params: Encodable {
                let p_handle: String
                let p_expected_person: UUID
            }
            let requestID: UUID? = try await client.rpc("friends_request", params: Params(
                p_handle: handle, p_expected_person: expectedPerson
            )).execute().value
            guard requestID != nil else { throw CocoaError(.fileNoSuchFile) }
        case let .invite(token):
            try await client.rpc("friends_request_invite", params: ["p_token": token]).execute()
        case let .card(token):
            struct Params: Encodable {
                let p_token: String
                let p_expected_person: UUID
            }
            let requestID: UUID? = try await client.rpc("friends_request_card", params: Params(
                p_token: token, p_expected_person: expectedPerson
            )).execute().value
            guard requestID != nil else { throw CocoaError(.fileNoSuchFile) }
        }
    }

    func connections(owner: UUID) async throws -> [FriendConnection] {
        try validate(owner)
        return try await client.rpc("friends_list").execute().value
    }

    func respond(to id: UUID, accept: Bool, owner: UUID) async throws {
        struct Params: Encodable {
            let p_id: UUID
            let p_accept: Bool
        }
        try validate(owner)
        try await client.rpc("friends_respond", params: Params(p_id: id, p_accept: accept)).execute()
    }

    func remove(_ id: UUID, owner: UUID) async throws {
        try validate(owner)
        try await client.rpc("friends_remove", params: ["p_id": id]).execute()
    }

    func history(of friend: UUID, owner: UUID) async throws -> [FriendWatch] {
        try validate(owner)
        return try await client.rpc("friends_history", params: ["p_friend": friend]).execute().value
    }

    func publish(_ items: [FriendWatch], owner: UUID) async throws {
        // Use a timestamp string explicitly: PostgREST JSON arguments need ISO 8601, not Swift's Date defaults.
        struct Item: Encodable {
            let media_kind: String
            let tmdb_id: Int
            let season: Int
            let episode: Int
            let watched_at: String
        }
        struct Params: Encodable {
            let p_items: [Item]
            let p_expected_owner: UUID
        }
        try validate(owner)
        let rows = items.map {
            Item(media_kind: $0.kind.rawValue, tmdb_id: $0.tmdbID, season: $0.season, episode: $0.episode,
                 watched_at: ISO8601DateFormatter.iWatch.string(from: $0.watchedAt))
        }
        try await client.rpc("friends_publish_history", params: Params(p_items: rows, p_expected_owner: owner)).execute()
    }
}
