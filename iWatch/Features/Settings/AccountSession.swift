import AuthenticationServices
import CryptoKit
import Foundation
import Observation

@MainActor
@Observable
final class AccountSession {
    private let backend: AccountBackend?
    private let photoStore: AccountPhotoStore
    private let presentationStore: AccountPresentationStore?
    private var cachedUsername: String?
    @ObservationIgnored private var lastSavedPresentation: AccountPresentationStore.Snapshot?
    #if DEBUG
    private var fixtureProfileName: String?
    #endif
    private(set) var photo: Data?
    private(set) var userID: UUID? {
        didSet {
            if oldValue != userID {
                cachedFriendsModel?.invalidate()
                cachedFriendsModel = nil
                // A newly constructed session starts from nil before its
                // cached owner is restored. Do not erase that owner's cache
                // during initialization; owner changes away from an existing
                // identity and clear() still delete it immediately.
                if oldValue != nil { presentationStore?.clear() }
                cachedUsername = nil
                lastSavedPresentation = nil
            }
        }
    }
    @ObservationIgnored private var cachedFriendsModel: FriendsScreenModel?
    private(set) var displayName: String?
    private(set) var isBusy = false
    private(set) var isRefreshingProfile = false
    private(set) var profileFailed = false
    var message: String?
    private(set) var friendsSharingRevision = 0
    private(set) var friendsHistoryUpdateFailed = false

    func recordFriendsConsent(for owner: UUID) {
        guard userID == owner else { return }
        UserDefaults.standard.set(true, forKey: Self.consentKey(owner))
        refreshFriendsSharing()
    }

    func refreshFriendsSharing() { friendsSharingRevision += 1 }

    func mayPublishFriendsHistory(for owner: UUID, defaults: UserDefaults = .standard) -> Bool {
        userID == owner && defaults.bool(forKey: Self.consentKey(owner))
    }

    func setFriendsHistoryUpdateFailed(_ failed: Bool, owner: UUID) {
        guard userID == owner else { return }
        friendsHistoryUpdateFailed = failed
    }

    static func consentKey(_ owner: UUID) -> String { "FriendsHistoryConsent.\(owner.uuidString)" }
    static func publishedKey(_ owner: UUID) -> String { "FriendsHistoryPublished.\(owner.uuidString)" }


    var friendsService: (any FriendsServing)? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("UITEST_FRIENDS"), let userID {
            return FriendsTestService.shared(for: userID)
        }
        #endif
        return backend?.friendsService
    }

    // In-memory only, scoped to the signed-in owner, not a transient navigation view.
    func ownsFriendsSession(_ owner: UUID) -> Bool {
        guard userID == owner else { return false }
        if let backend { return backend.cachedUserID == owner }
        return true // Synthetic preview account; service availability is checked below.
    }

    var friendsPresentationModel: FriendsScreenModel? {
        guard let owner = userID, ownsFriendsSession(owner), let service = friendsService else {
            cachedFriendsModel?.invalidate()
            cachedFriendsModel = nil
            return nil
        }
        if let model = cachedFriendsModel, model.owner == owner { return model }
        let model = FriendsScreenModel(account: self, service: service, owner: owner)
        cachedFriendsModel = model
        return model
    }

    var isAvailable: Bool { backend != nil }
    var title: String {
        guard let owner = userID, ownsFriendsSession(owner) else { return "Guest" }
        return displayName ?? "Account"
    }

    var currentUsername: String? {
        guard let owner = userID, ownsFriendsSession(owner) else { return nil }
        return cachedUsername
    }

    func rememberUsername(_ handle: String?, for owner: UUID) {
        guard ownsFriendsSession(owner) else { return }
        cachedUsername = handle.flatMap(FriendHandle.normalized)
        savePresentation(for: owner)
    }

    private func savePresentation(for owner: UUID) {
        guard ownsFriendsSession(owner), let presentationStore else { return }
        let snapshot = AccountPresentationStore.Snapshot(owner: owner, displayName: displayName, username: cachedUsername)
        guard snapshot != lastSavedPresentation else { return }
        do {
            try presentationStore.write(snapshot)
            lastSavedPresentation = snapshot
        } catch { /* Presentation is best-effort; current verified state remains usable. */ }
    }

    init(backend: AccountBackend? = nil, photoStore: AccountPhotoStore? = nil,
         presentationStore: AccountPresentationStore? = nil) {
        self.backend = backend
        let photoStore = photoStore ?? AccountPhotoStore()
        self.photoStore = photoStore
        self.presentationStore = backend == nil ? nil : (presentationStore ?? AccountPresentationStore())
        userID = backend?.cachedUserID
        photo = userID.flatMap { photoStore.photo(for: $0) }
        let restored = self.presentationStore?.restore(for: userID)
        displayName = restored?.displayName
        cachedUsername = restored?.username.flatMap(FriendHandle.normalized)
        lastSavedPresentation = restored
    }

    #if DEBUG
    init(previewDisplayName: String?, previewOwner: UUID = UUID(),
         presentationStore: AccountPresentationStore? = nil, fixtureProfileName: String? = nil) {
        backend = nil
        photoStore = AccountPhotoStore()
        self.presentationStore = presentationStore
        self.fixtureProfileName = fixtureProfileName
        userID = previewOwner
        let restored = presentationStore?.restore(for: previewOwner)
        displayName = previewDisplayName ?? restored?.displayName
        cachedUsername = restored?.username.flatMap(FriendHandle.normalized)
        lastSavedPresentation = restored
        if previewDisplayName != nil { savePresentation(for: previewOwner) }
    }

    func clearPresentationForTesting() { clear() }
    #endif

    func refresh() async {
        guard !isBusy, !isRefreshingProfile else { return }
        #if DEBUG && targetEnvironment(simulator)
        if let fixtureProfileName, let owner = userID {
            isRefreshingProfile = true
            defer { isRefreshingProfile = false }
            if ProcessInfo.processInfo.arguments.contains("UITEST_ACCOUNT_DELAY_PROFILE") {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
            guard ownsFriendsSession(owner) else { return }
            displayName = fixtureProfileName
            savePresentation(for: owner)
            return
        }
        #endif
        guard let backend else { return }
        let cachedID = backend.cachedUserID
        if userID != cachedID {
            displayName = nil
            friendsHistoryUpdateFailed = false
            userID = cachedID
            photo = cachedID.flatMap { photoStore.photo(for: $0) }
        }
        guard let cachedID else { return }
        isRefreshingProfile = true
        defer { isRefreshingProfile = false }
        if let appleID = backend.cachedAppleID,
           let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: appleID),
           state == .revoked || state == .notFound {
            guard ownsFriendsSession(cachedID), !Task.isCancelled else { return }
            try? await backend.signOut()
            if backend.cachedUserID == nil || userID == cachedID { clear() }
            return
        }
        guard ownsFriendsSession(cachedID), !Task.isCancelled else { return }
        await loadProfile(from: backend, for: cachedID)
    }

    func signIn(_ result: Result<ASAuthorization, any Error>, nonce: String?) async {
        guard let backend, userID == nil, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let credential = try result.get().credential
            guard let apple = credential as? ASAuthorizationAppleIDCredential,
                  let data = apple.identityToken, let token = String(data: data, encoding: .utf8),
                  let nonce else {
                message = "Apple sign-in couldn’t be completed. Please try again."
                return
            }
            let id = try await backend.signIn(identityToken: token, nonce: nonce)
            userID = id
            photo = photoStore.photo(for: id)
            await loadProfile(from: backend, for: id)
        } catch let error as ASAuthorizationError where error.code == .canceled {
        } catch {
            message = "Couldn’t sign in. Please try again."
        }
    }

    func saveName(_ name: String) async -> Bool {
        guard let backend, let userID, !isBusy, !isRefreshingProfile, let trimmed = Self.validatedName(name) else {
            return false
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await backend.saveProfile(.init(id: userID, displayName: trimmed))
            guard ownsFriendsSession(userID) else { return false }
            displayName = trimmed
            savePresentation(for: userID)
            profileFailed = false
            return true
        } catch {
            message = "Couldn’t save your name. Please try again."
            return false
        }
    }

    func signOut() async {
        guard let backend, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await backend.signOut()
            clear()
        } catch {
            if backend.cachedUserID == nil { clear() }
            else { message = "Couldn’t sign out. Please try again." }
        }
    }

    func delete(_ result: Result<ASAuthorization, any Error>) async {
        guard let backend, let userID, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let credential = try result.get().credential
            guard let apple = credential as? ASAuthorizationAppleIDCredential,
                  let data = apple.authorizationCode, let code = String(data: data, encoding: .utf8) else {
                message = "Apple couldn’t confirm your identity. Please try again."
                return
            }
            try await backend.deleteAccount(authorizationCode: code)
            UserDefaults.standard.removeObject(forKey: Self.consentKey(userID))
            UserDefaults.standard.removeObject(forKey: Self.publishedKey(userID))
            try? photoStore.setPhoto(nil, for: userID)
            try? await backend.signOut()
            clear()
        } catch let error as ASAuthorizationError where error.code == .canceled {
        } catch {
            message = "Couldn’t delete your account. Please try again."
        }
    }

    func setPhoto(_ data: Data?, for ownerID: UUID) throws {
        guard userID == ownerID, !isBusy else { throw CocoaError(.userCancelled) }
        try photoStore.setPhoto(data, for: ownerID)
        photo = data
    }

    static func validatedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...80).contains(trimmed.unicodeScalars.count) ? trimmed : nil
    }

    static func configureSignIn(_ request: ASAuthorizationAppleIDRequest) -> String {
        let nonce = UUID().uuidString + UUID().uuidString
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        return nonce
    }

    private func loadProfile(from backend: AccountBackend, for id: UUID) async {
        do {
            let profile = try await backend.profile(for: id)
            guard ownsFriendsSession(id) else { return }
            guard profile == nil || profile?.id == id else { throw CocoaError(.fileReadCorruptFile) }
            displayName = profile?.displayName
            savePresentation(for: id)
            profileFailed = false
        } catch {
            if backend.cachedUserID == nil { clear() }
            else if ownsFriendsSession(id) { profileFailed = true }
        }
    }

    private func clear() {
        userID = nil
        presentationStore?.clear()
        cachedUsername = nil
        lastSavedPresentation = nil
        photo = nil
        friendsHistoryUpdateFailed = false
        displayName = nil
        profileFailed = false
    }
}
