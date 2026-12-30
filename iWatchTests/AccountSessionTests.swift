import AuthenticationServices
import CryptoKit
import Foundation
import Testing
@testable import iWatch

@MainActor
struct AccountSessionTests {
    @Test
    func guestIsAvailableWithoutBackendConfiguration() async {
        let account = AccountSession()
        await account.refresh()
        #expect(!account.isAvailable)
        #expect(account.title == "Guest")
        #expect(account.userID == nil)
    }

    #if DEBUG
    @Test
    func confirmedPresentationIsOwnerScopedAcrossColdSessionsAndClearedOnOwnerChange() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AccountPresentationStore(directory: directory)
        let firstOwner = UUID()
        let otherOwner = UUID()
        let first = AccountSession(previewDisplayName: "Sample Viewer", previewOwner: firstOwner, presentationStore: store)
        first.rememberUsername("sample_viewer", for: firstOwner)
        #expect(first.currentUsername == "sample_viewer")
        #expect(store.read(for: firstOwner)?.username == "sample_viewer")
        #expect(store.read(for: firstOwner)?.displayName == "Sample Viewer")

        let cold = AccountSession(previewDisplayName: nil, previewOwner: firstOwner, presentationStore: store)
        #expect(cold.title == "Sample Viewer")
        #expect(cold.currentUsername == "sample_viewer")
        #expect(cold.friendsPresentationModel == nil) // Presentation never grants Friends authorization.

        let other = AccountSession(previewDisplayName: nil, previewOwner: otherOwner, presentationStore: store)
        #expect(other.title == "Account")
        #expect(other.currentUsername == nil)
        #expect(store.read(for: firstOwner) == nil)
        other.rememberUsername("wrong_owner", for: firstOwner)
        #expect(other.currentUsername == nil)
        #expect(store.read(for: firstOwner) == nil)
        other.rememberUsername("other_viewer", for: otherOwner)
        other.clearPresentationForTesting()
        #expect(other.currentUsername == nil)
        #expect(store.read(for: otherOwner) == nil)
    }
    #endif

    @Test
    func displayNameUsesDatabaseCharacterLimitAfterTrimming() {
        #expect(AccountSession.validatedName("  Taylor  ") == "Taylor")
        #expect(AccountSession.validatedName(" \n ") == nil)
        let family = "👨‍👩‍👧‍👦"
        #expect(AccountSession.validatedName(String(repeating: family, count: 11)) != nil)
        #expect(AccountSession.validatedName(String(repeating: family, count: 12)) == nil)
    }

    @Test
    func appleRequestUsesHashOfFreshNonce() {
        let provider = ASAuthorizationAppleIDProvider()
        let first = provider.createRequest()
        let second = provider.createRequest()

        let firstNonce = AccountSession.configureSignIn(first)
        let secondNonce = AccountSession.configureSignIn(second)
        let digest = SHA256.hash(data: Data(firstNonce.utf8))
            .map { String(format: "%02x", $0) }.joined()

        #expect(first.nonce == digest)
        #expect(firstNonce != secondNonce)
        #expect(first.nonce != second.nonce)
    }
}
