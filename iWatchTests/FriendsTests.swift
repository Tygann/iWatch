import Foundation
import Testing
@testable import iWatch

struct FriendsTests {
    @Test func initialsUseOnlyExistingDisplayNameOrHandle() {
        #expect(FriendIdentity.initials(displayName: " Violet Viewer ", handle: "violet_viewer") == "VV")
        #expect(FriendIdentity.initials(displayName: "arc", handle: "arc_friend") == "A")
        #expect(FriendIdentity.initials(displayName: " ", handle: "quiet_film") == "Q")
        #expect(FriendIdentity.initials(displayName: "", handle: "") == "?")
    }

    @Test func usernamesAreExactCaseInsensitiveASCIIHandles() {
        #expect(FriendHandle.normalized(" @PoPcOrN_8 ") == "popcorn_8")
        for invalid in ["aa", "a b", "_sam", "@@sam", "a/b", "café", "Kate", String(repeating: "b", count: 25)] {
            #expect(FriendHandle.normalized(invalid) == nil)
        }
    }

    @Test func usernameSearchAcceptsOneLiteralASCIIPrefixCharacter() {
        #expect(FriendHandle.normalizedPrefix(" @T ") == "t")
        #expect(FriendHandle.normalizedPrefix("0") == "0")
        #expect(FriendHandle.normalizedPrefix(" @Ty ") == "ty")
        #expect(FriendHandle.normalizedPrefix("TY_") == "ty_")
        #expect(FriendHandle.normalized("T") == nil)
        #expect(FriendHandle.normalized("Ty") == nil)
        for input in ["", " ", "\n", "@", " @ ", "a%", "a b", "_t", "a\\b", "café", String(repeating: "b", count: 25)] {
            #expect(FriendHandle.normalizedPrefix(input) == nil)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    @Test func invalidatedFriendsModelCannotRestoreOwnerSnapshot() async throws {
        let account = AccountSession(previewDisplayName: "Sample Viewer")
        let owner = try #require(account.userID)
        let service = FriendsTestService(owner: owner)
        let model = FriendsScreenModel(account: account, service: service, owner: owner)
        await model.refresh()
        #expect(model.didLoad)
        #expect(model.connectionsVerified)
        #expect(model.ownCard?.id == owner)
        model.invalidate()
        #expect(!model.isCurrent)
        #expect(model.ownCard == nil)
        #expect(model.connections.isEmpty)
        #expect(!model.didLoad)
        #expect(!model.connectionsVerified)
        await model.refresh()
        #expect(model.ownCard == nil)
        #expect(!model.didLoad)
    }

    @MainActor
    @Test func invitePreviewWaitsForOverlappingSnapshotAndDoesNotDuplicateLookupOrSend() async throws {
        let account = AccountSession(previewDisplayName: "Sample Viewer")
        let owner = try #require(account.userID)
        let service = FriendsTestService(owner: owner)
        let model = FriendsScreenModel(account: account, service: service, owner: owner)
        await model.refresh()
        let (started, startSignal) = AsyncStream<Void>.makeStream()
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        service.beforeNextOwnCardRead = {
            startSignal.yield(())
            for await _ in release { break }
        }
        let refresh = Task { await model.refresh() }
        var startedIterator = started.makeAsyncIterator()
        _ = await startedIterator.next()
        #expect(model.isBusy)
        #expect(model.connectionsVerified)
        let resume = Task {
            // The first snapshot has entered the controlled suspension. The
            // caller below enters prepareRequestPreview before this is released.
            await Task.yield()
            releaseSignal.yield(())
        }
        #expect(await model.prepareRequestPreview())
        let preview = await model.find(.invite("da487fefb426479492021d8a13ddcabc"))
        #expect(preview?.handle == "violet_viewer")
        await refresh.value
        await resume.value
        #expect(service.ownCardReads == 2)
        #expect(try await service.connections(owner: owner).count == 2)
        model.invalidate()
        #expect(!(await model.prepareRequestPreview()))
    }

    @MainActor
    @Test func blockingFixtureRemovesAcceptedRelationshipAndDoesNotRestoreHistory() async throws {
        let owner = UUID()
        let service = FriendsTestService(owner: owner)
        let rows = try await service.connections(owner: owner)
        let row = try #require(rows.first { $0.direction == .incoming })
        try await service.respond(to: row.id, accept: true, owner: owner)
        #expect(!(try await service.history(of: row.personID, owner: owner)).isEmpty)
        try await service.block(row.handle, person: row.personID, owner: owner)
        try await service.block(row.handle, person: row.personID, owner: owner)
        #expect((try await service.blockedPeople(owner: owner)).map(\.id) == [row.personID])
        #expect(!(try await service.connections(owner: owner)).contains { $0.personID == row.personID })
        await #expect(throws: CocoaError.self) { try await service.history(of: row.personID, owner: owner) }
        try await service.unblock(row.personID, owner: owner)
        #expect((try await service.blockedPeople(owner: owner)).isEmpty)
        #expect(!(try await service.connections(owner: owner)).contains { $0.personID == row.personID })
        await #expect(throws: CocoaError.self) { try await service.history(of: row.personID, owner: owner) }
    }

    @MainActor
    @Test func prefixFixtureRespectsBlocksAndPreferenceReadsBackConfirmedValue() async throws {
        let owner = UUID()
        let service = FriendsTestService(owner: owner)
        #expect(try await service.discoverability(owner: owner) == false)
        #expect(try await service.setDiscoverability(true, owner: owner))
        #expect(try await service.discoverability(owner: owner))
        let results = try await service.search("a", owner: owner)
        let person = try #require(results.first)
        try await service.block(person.handle, person: person.id, owner: owner)
        #expect(try await service.search("a", owner: owner).isEmpty)
        #expect(try await service.lookup(person.handle, owner: owner) == nil)
        try await service.unblock(person.id, owner: owner)
        #expect(try await service.search("a", owner: owner) == [person])
        #expect(!(try await service.connections(owner: owner)).contains { $0.personID == person.id })
        #expect(try await service.setDiscoverability(false, owner: owner) == false)
        #expect(try await service.discoverability(owner: owner) == false)
    }
    #endif

    @Test func inviteTargetsOnlyTheExactAppDomainAndRoute() throws {
        let token = "da487fefb426479492021d8a13ddcabc"
        let invite = FriendInvite(token: token)
        let url = try #require(invite.url)
        #expect(FriendInvite.token(from: url) == token)
        #expect(FriendInvite.token(from: token.uppercased()) == token)
        #expect(FriendInvite.token(from: "iwatch-friends://invite/\(token)") == token)
        for invalid in [
            "https://tylerkeegan.com.evil.invalid/iwatch/friends/invite/\(token)",
            "https://tylerkeegan.com:8000/iwatch/friends/invite/\(token)",
            "http://tylerkeegan.com/iwatch/friends/invite/\(token)",
            "https://someone@tylerkeegan.com/iwatch/friends/invite/\(token)",
            "https://tylerkeegan.com/iwatch/friends/invite/\(token)?next=https://example.com",
            "https://tylerkeegan.com/iwatch/friends/invite/\(token)/extra",
            "iwatch-widget://library/invite/\(token)"
        ] {
            #expect(FriendInvite.token(from: invalid) == nil)
        }
    }

    @Test func persistentCardsAreDistinctFromInvitesAndDoNotAcceptArbitraryLinks() throws {
        let token = "60800f5dcc454d9db879ee57ba78e032"
        let url = try #require(FriendCardLink(token: token).url)
        #expect(FriendsRequestTarget.link(url) == .card(token))
        #expect(FriendsRequestTarget.link(url.absoluteString) == .card(token))
        #expect(FriendsRequestTarget.link(token) == .invite(token))
        #expect(FriendsRequestTarget.link("iwatch-friends://card/\(token)") == .card(token))
        #expect(FriendsRequestTarget.link("https://nottylerkeegan.com/iwatch/friends/card/\(token)") == nil)
    }

    @Test func acceptsPostgRESTTimestampsWithOrWithoutFractionalSeconds() throws {
        for timestamp in ["2026-12-19T20:00:00+00:00", "2026-12-19T20:00:00.123456+00:00"] {
            let data = Data("""
                {"media_kind":"movie","tmdb_id":44,"season":0,"episode":0,"watched_at":"\(timestamp)"}
                """.utf8)
            let decoded = try JSONDecoder().decode(FriendWatch.self, from: data)
            #expect(decoded.tmdbID == 44)
            #expect(decoded.watchedAt.timeIntervalSince1970 > 1_700_000_000)
        }
    }

    @Test func snapshotUsesOnlyShareableFieldsAndPreservesRewatches() throws {
        let latest = Date(timeIntervalSince1970: 1_800_000_000)
        let show = MediaID(kind: .show, id: 12, traktID: 99)
        let movie = MediaID(kind: .movie, id: 8, traktID: 97)
        func event(_ media: MediaID, _ date: Date, showID: MediaID? = nil, season: Int? = nil, episode: Int? = nil) -> WatchHistoryItem {
            WatchHistoryItem(id: UUID(), mediaID: media, showID: showID, seasonNumber: season,
                             episodeNumber: episode, watchedAt: date)
        }
        let ep = MediaID(kind: .episode, id: 52, traktID: 95)
        let items = FriendWatch.snapshot([
            event(movie, latest.addingTimeInterval(-30)),
            event(ep, latest, showID: show, season: 2, episode: 5),
            event(ep, latest, showID: show, season: 2, episode: 5),
            event(ep, latest, showID: nil, season: 2, episode: 5),
            event(movie, latest.addingTimeInterval(-10)),
            event(show, latest),
            event(MediaID(kind: .person, id: 3), latest)
        ])
        #expect(items.count == 3)
        let first = try #require(items.first)
        #expect(first.kind == .episode)
        #expect(first.tmdbID == 12)
        #expect(first.season == 2)
        #expect(first.episode == 5)
        #expect(items.last?.watchedAt == latest.addingTimeInterval(-30))
        let fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        #expect(Set(fields.keys) == ["media_kind", "tmdb_id", "season", "episode", "watched_at"])
    }
}
