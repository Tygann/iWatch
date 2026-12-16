import Foundation
import CryptoKit
import Testing
@testable import iWatch

// MARK: - Trakt Authentication Tests

@MainActor
@Suite(.serialized)
struct TraktAuthHardeningTests {
    @Test
    func retryAfterAcceptsDelayAndHTTPDate() throws {
        func response(_ value: String, date: String? = nil) throws -> HTTPURLResponse {
            var headers = ["Retry-After": value]
            headers["Date"] = date
            return try #require(HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 429,
                                               httpVersion: nil, headerFields: headers))
        }
        let now = Date(timeIntervalSince1970: 784_111_777) // Sun, 06 Nov 1994 08:49:37 GMT
        #expect(APIClient.retryAfter(from: try response("7200"), now: now) == 7_200)
        #expect(APIClient.retryAfter(from: try response("Sun, 06 Nov 1994 08:50:37 GMT"), now: now) == 60)
        #expect(APIClient.retryAfter(from: try response("Sun, 06 Nov 1994 08:50:37 GMT",
                                                       date: "Sun, 06 Nov 1994 08:50:07 GMT"), now: now) == 30)
        #expect(APIClient.retryAfter(from: try response("Sun, 06 Nov 1994 08:49:36 GMT"), now: now) == 0)
        for invalid in ["", "-1", "0.5", "NaN", "Infinity"] {
            #expect(APIClient.retryAfter(from: try response(invalid), now: now) == nil)
        }
    }

    @Test
    func retryDelayHonorsServerAndBoundsFallbackJitter() {
        #expect(TraktRateLimitSchedule.retryDelay(attempt: 8, error: AppError.rateLimited(retryAfter: 7_200),
                                                 jitter: 0) == 7_200)
        #expect(TraktRateLimitSchedule.retryDelay(attempt: 1, error: AppError.rateLimited(retryAfter: nil),
                                                 jitter: 0) == 24)
        #expect(TraktRateLimitSchedule.retryDelay(attempt: 2, error: AppError.rateLimited(retryAfter: nil),
                                                 jitter: 1) == 60)
        #expect(TraktRateLimitSchedule.retryDelay(attempt: 20, error: AppError.rateLimited(retryAfter: nil),
                                                 jitter: 1) == 1_800)
    }

    @Test(arguments: [false, true])
    func historyUploadReadsItemResult(rejected: Bool) async throws {
        let authStore = InMemoryTraktAuthStore()
        await authStore.save(token: validToken())
        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.path == "/sync/history")
            #expect(request.httpMethod == "POST")
            let response = try #require(HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil))
            let body = rejected
                ? #"{"added":{"movies":0,"episodes":0},"not_found":{"episodes":[{"ids":{"tmdb":33}}]}}"#
                : #"{"added":{"movies":0,"episodes":1},"not_found":{"episodes":[]}}"#
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let service = makeTraktService(authStore: authStore)
        let play = SyncOperationPayload(mediaKind: .episode, tmdbID: 33, watchedAt: .now)
        if rejected {
            await #expect(throws: TraktHistoryUploadError.itemNotFound) { try await service.addToHistory(play) }
        } else {
            try await service.addToHistory(play)
        }
    }

    @Test
    func watchlistFollowsServerPageCountEvenWithShortPages() async throws {
        let auth = InMemoryTraktAuthStore()
        await auth.save(token: validToken())
        let requests = LockedRequestCounter()
        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.path == "/sync/watchlist")
            let pageValue = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "page" }?.value
            let page = try #require(pageValue.flatMap { Int($0) })
            requests.increment()
            let headerFields = ["X-Pagination-Page": String(page), "X-Pagination-Page-Count": "2",
                                "X-Pagination-Limit": "1"]
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headerFields))
            let body = """
            [{"type":"movie","movie":{"title":"Fixture","ids":{"tmdb":\(page)}}}]
            """
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let watchlist = try await makeTraktService(authStore: auth).getWatchlist()
        #expect(watchlist.count == 2)
        #expect(requests.value == 2)
    }

    @Test
    func disconnectCannotBeUndoneByAnInFlightRefresh() async throws {
        let auth = InMemoryTraktAuthStore()
        await auth.save(token: TokenResponse(accessToken: "old", tokenType: "bearer", expiresIn: 1,
            refreshToken: "refresh", scope: "public", createdAt: 0))
        let requests = LockedRequestCounter()
        MockTraktURLProtocol.handler = { request in
            requests.increment()
            Thread.sleep(forTimeInterval: 0.1)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"access_token":"new","token_type":"bearer","expires_in":86400,"refresh_token":"rotated","scope":"public"}"#.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let service = makeTraktService(authStore: auth)
        let refresh = Task { try await service.refreshTokenIfNeeded() }
        for _ in 0..<100 {
            if requests.value > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requests.value == 1)
        await service.clearAuth()
        _ = try? await refresh.value
        #expect(await auth.currentToken() == nil)
    }

    @Test
    func simultaneousRequestsShareTokenRefresh() async throws {
        let auth = InMemoryTraktAuthStore()
        await auth.save(token: TokenResponse(accessToken: "old", tokenType: "bearer", expiresIn: 1,
            refreshToken: "refresh", scope: "public", createdAt: 0))
        let requests = LockedRequestCounter()
        MockTraktURLProtocol.handler = { request in
            requests.increment()
            Thread.sleep(forTimeInterval: 0.1)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"access_token":"new","token_type":"bearer","expires_in":86400,"refresh_token":"rotated","scope":"public"}"#.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let service = makeTraktService(authStore: auth)
        async let first: Void = service.refreshTokenIfNeeded()
        async let second: Void = service.refreshTokenIfNeeded()
        _ = try await (first, second)
        #expect(requests.value == 1)
        #expect(await auth.currentToken()?.accessToken == "new")
    }

    @Test
    func identicalReadsShareAnHTTPTask() async throws {
        let requests = LockedRequestCounter()
        MockTraktURLProtocol.handler = { request in
            requests.increment()
            Thread.sleep(forTimeInterval: 0.1)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTraktURLProtocol.self]
        let api = APIClient(session: URLSession(configuration: config))
        let request = URLRequest(url: URL(string: "https://example.com/fixture")!)
        async let first: EmptyHTTPResponse = api.send(request, decode: EmptyHTTPResponse.self)
        async let second: EmptyHTTPResponse = api.send(request, decode: EmptyHTTPResponse.self)
        _ = try await (first, second)
        #expect(requests.value == 1)
    }

    @Test
    func authorizationRequestIncludesStateAndRedirectURI() throws {
        let service = makeTraktService()

        let request = try service.authorizationRequest(
            redirectURI: "com.tyler.iWatch://oauth/callback",
            state: "state-123"
        )

        let components = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        let queryItems = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })

        #expect(request.state == "state-123")
        #expect(components.host == "auth.trakt.tv")
        #expect(components.path == "/oauth/authorize")
        #expect(queryItems["response_type"] == "code")
        #expect(queryItems["client_id"] == "client-id")
        #expect(queryItems["redirect_uri"] == "com.tyler.iWatch://oauth/callback")
        #expect(queryItems["state"] == "state-123")
        #expect((43...128).contains(request.codeVerifier.count))
        let challenge = Data(SHA256.hash(data: Data(request.codeVerifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(queryItems["code_challenge"] == challenge)
        #expect(queryItems["code_challenge_method"] == "S256")
        #expect(!request.url.absoluteString.contains(request.codeVerifier))
        let another = try service.authorizationRequest(redirectURI: "https://tylerkeegan.com/iwatch/oauth/trakt", state: "other")
        #expect(another.codeVerifier != request.codeVerifier)
    }

    @Test
    func authorizationCodeRejectsStateMismatch() throws {
        let service = makeTraktService()
        let callbackURL = try #require(URL(string: "com.tyler.iWatch://oauth/callback?code=abc123&state=unexpected"))

        #expect(throws: TraktAuthError.stateMismatch) {
            try service.authorizationCode(from: callbackURL, expectedState: "expected")
        }
    }

    @Test
    func sessionStatusClearsTokenWhenRefreshIsRejected() async throws {
        let authStore = InMemoryTraktAuthStore()
        await authStore.save(token: TokenResponse(
            accessToken: "expired-access",
            tokenType: "bearer",
            expiresIn: 3600,
            refreshToken: "stale-refresh",
            scope: "public",
            createdAt: Int(Date().addingTimeInterval(-7200).timeIntervalSince1970)
        ))

        MockTraktURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 401,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"error":"invalid_grant","error_description":"Refresh token is no longer valid."}"#
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }

        let service = makeTraktService(authStore: authStore)
        let status = try await service.sessionStatus()

        #expect(status == .reauthorizationRequired(message: "Refresh token is no longer valid."))
        #expect(await authStore.currentToken() == nil)
    }

    @Test
    func exchangeCodeNormalizesAndStoresToken() async throws {
        let authStore = InMemoryTraktAuthStore()

        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.host == "auth.trakt.tv")
            #expect(url.path == "/oauth/token")
            #expect(request.httpMethod == "POST")

            let bodyData = try #require(request.bodyData)
            let object = try JSONSerialization.jsonObject(with: bodyData) as? [String: String]
            #expect(object?["code"] == "auth-code")
            #expect(object?["grant_type"] == "authorization_code")
            #expect(object?["client_id"] == "client-id")
            #expect(object?["client_secret"] == nil)
            #expect(object?["code_verifier"] == "fixture-verifier")
            #expect(object?["redirect_uri"] == "com.tyler.iWatch://oauth/callback")

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"access_token":"new-access","token_type":"bearer","expires_in":3600,"refresh_token":"new-refresh","scope":"public"}"#
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }

        let service = makeTraktService(authStore: authStore)
        let token = try await service.exchangeCodeForToken(
            code: "auth-code",
            redirectURI: "com.tyler.iWatch://oauth/callback",
            codeVerifier: "fixture-verifier"
        )

        let stored = await authStore.currentToken()
        #expect(token.accessToken == "new-access")
        #expect(token.createdAt != nil)
        #expect(stored?.accessToken == "new-access")
        #expect(stored?.createdAt != nil)
    }

    @Test
    func legacyRedirectMigratesWithoutChangingUnknownConfiguration() {
        #expect(TraktOAuthRedirect.migratingLegacy("com.tyler.iWatch://oauth/callback") == TraktOAuthRedirect.httpsURI)
        #expect(TraktOAuthRedirect.migratingLegacy("other://callback") == "other://callback")
    }

    @Test(arguments: [false, true])
    func watchlistChecksPerItemAcknowledgment(removing: Bool) async throws {
        let auth = InMemoryTraktAuthStore()
        await auth.save(token: validToken())
        let service = makeTraktService(authStore: auth)
        let movie = MediaID(kind: .movie, id: 11)
        let expectedPath = removing ? "/sync/watchlist/remove" : "/sync/watchlist"
        func setResponse(_ body: String) {
            MockTraktURLProtocol.handler = { request in
                let url = try #require(request.url)
                #expect(url.path == expectedPath)
                #expect(request.httpMethod == "POST")
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (response, Data(body.utf8))
            }
        }
        func update() async throws {
            if removing { try await service.removeFromWatchlist([movie]) }
            else { try await service.addToWatchlist([movie]) }
        }
        defer { MockTraktURLProtocol.handler = nil }

        setResponse(removing ? #"{"deleted":{"movies":1}}"# : #"{"added":{"movies":1}}"#)
        try await update()
        if !removing {
            setResponse(#"{"added":{"movies":0},"existing":{"movies":1}}"#)
            try await update()
        }
        setResponse(#"{"not_found":{"movies":[{"ids":{"tmdb":11}}]}}"#)
        await #expect(throws: TraktWatchlistWriteError.itemNotFound) { try await update() }
        setResponse("{}")
        await #expect(throws: TraktWatchlistWriteError.unconfirmed) { try await update() }
    }

    // MARK: Account Identity

    @Test
    func syncSessionRejectsDifferentAccountAndCannotSendAfterDisconnect() async throws {
        let auth = InMemoryTraktAuthStore()
        await auth.save(token: validToken())
        let writes = LockedRequestCounter()
        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            if request.httpMethod == "POST" { writes.increment() }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer valid-access")
            let body = url.path == "/users/settings"
                ? #"{"user":{"ids":{"trakt":42,"uuid":"fixture"}}}"#
                : #"{"added":{"movies":1},"not_found":{}}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let service = makeTraktService(authStore: auth)
        await #expect(throws: TraktSyncAccountCheck.differentAccount) { try await service.authorizeSync(accountKey: "trakt:43") }
        await #expect(throws: TraktSyncAccountCheck.notLinked) { try await service.authorizeSync(accountKey: nil) }
        let verified = try await service.authorizeSync(accountKey: "trakt:42")
        let session = try #require(verified)
        let movie = MediaID(kind: .movie, id: 11)

        let otherToken = TokenResponse(accessToken: "other-account", tokenType: "bearer", expiresIn: 86400,
            refreshToken: "other-refresh", scope: "public", createdAt: Int(Date().timeIntervalSince1970))
        try await TraktSyncSession.$current.withValue(session) {
            // Even if the stored credential changes, this run can only send with its verified bearer.
            await auth.save(token: otherToken)
            try await service.addToWatchlist([movie])
            await service.clearAuth()
            await auth.save(token: otherToken)
            await #expect(throws: CancellationError.self) { try await service.addToWatchlist([movie]) }
        }
        #expect(writes.value == 1)
    }

    @Test
    func syncSessionAcceptsVerifiedUUIDWithoutRekeyingLibrary() async throws {
        let authStore = InMemoryTraktAuthStore()
        await authStore.save(token: validToken())
        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.path == "/users/settings")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer valid-access")
            let body = #"{"user":{"ids":{"trakt":42,"uuid":"A12B34CD-5678"}}}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }
        let service = makeTraktService(authStore: authStore)
        let savedKey = "trakt:uuid:a12b34cd-5678"
        let alternate = try await service.authorizeSync(accountKey: savedKey)
        #expect(alternate?.accountKey == savedKey)
        #expect(alternate?.accessToken == "valid-access")
        let preferred = try await service.authorizeSync(accountKey: "trakt:42")
        #expect(preferred?.accountKey == "trakt:42")

        for wrongKey in ["trakt:43", "trakt:uuid:another-account", "trakt:uuid:"] {
            await #expect(throws: TraktSyncAccountCheck.differentAccount) {
                try await service.authorizeSync(accountKey: wrongKey)
            }
        }
    }

    @Test
    func accountWithoutAnIDCannotMatchAnEmptyKey() {
        let account = TraktAccount(username: nil, ids: TraktAccountIDs(trakt: nil, uuid: ""))
        #expect(!account.matchesSyncKey("trakt:uuid:"))
    }

    @Test
    func authenticatedAccountUsesUUIDWhenLegacyTraktIDIsNull() async throws {
        let authStore = InMemoryTraktAuthStore()
        await authStore.save(token: validToken())

        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.path == "/users/settings")

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"user":{"ids":{"trakt":null,"uuid":"A12B34CD-5678"}}}"#
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }

        let account = try await makeTraktService(authStore: authStore).authenticatedAccount()

        #expect(account.syncKey == "trakt:uuid:a12b34cd-5678")
    }

    @Test
    func authenticatedAccountPreservesLegacyTraktIDWhenAvailable() async throws {
        let authStore = InMemoryTraktAuthStore()
        await authStore.save(token: validToken())

        MockTraktURLProtocol.handler = { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"user":{"ids":{"trakt":42,"uuid":"A12B34CD-5678"}}}"#
            return (response, Data(body.utf8))
        }
        defer { MockTraktURLProtocol.handler = nil }

        let account = try await makeTraktService(authStore: authStore).authenticatedAccount()

        #expect(account.syncKey == "trakt:42")
    }
}

// MARK: - Fixtures

private func validToken() -> TokenResponse {
    TokenResponse(
        accessToken: "valid-access",
        tokenType: "bearer",
        expiresIn: 3600,
        refreshToken: "valid-refresh",
        scope: "public",
        createdAt: Int(Date().timeIntervalSince1970)
    )
}

private func makeTraktService(authStore: TraktAuthStore = InMemoryTraktAuthStore()) -> TraktService {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockTraktURLProtocol.self]
    let session = URLSession(configuration: config)
    let api = APIClient(session: session)
    return TraktService(
        apiClient: api,
        clientId: "client-id",
        clientSecret: "client-secret",
        authStore: authStore
    )
}

// MARK: - Test Support

private final class MockTraktURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URLRequest {
    var bodyData: Data? {
        if let httpBody {
            return httpBody
        }

        guard let stream = httpBodyStream else {
            return nil
        }

        stream.open()
        defer { stream.close() }

        let bufferSize = 1024
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while stream.hasBytesAvailable {
            let bytesRead = stream.read(buffer, maxLength: bufferSize)
            if bytesRead < 0 {
                return nil
            }
            if bytesRead == 0 {
                break
            }
            data.append(buffer, count: bytesRead)
        }

        return data
    }
}

private final class LockedRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
}

private nonisolated struct EmptyHTTPResponse: Decodable, Sendable {}
