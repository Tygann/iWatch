import AVFoundation
import Testing
import UIKit
import Vision
@testable import iWatch

@MainActor
struct FriendsTicketTests {
    @Test
    func ticketQRAndExportDecodeToTheSameDurableURL() throws {
        let url = try #require(URL(string:
            "https://tylerkeegan.com/iwatch/friends/card/12345678901234567890123456789012"))
        let raw = try #require(FriendsTicketQR.image(for: url))
        try expectQRCode(raw, contains: url)
        for accent in FriendsTicketAccent.allCases {
            let design = FriendsTicketDesign(name: "Alex Example with a Longer Name",
                                            handle: "alex.example",
                                            avatar: nil, url: url, accent: accent)
            let export = try #require(design.render()?.cgImage)
            try expectQRCode(export, contains: url)
        }
    }

    @Test
    func cameraPermissionOrHardwareUnavailableUsesTheNoncameraPath() {
        #expect(FriendsScannerAvailability(authorization: .authorized, supported: true, available: true) == .ready)
        #expect(FriendsScannerAvailability(authorization: .notDetermined, supported: true, available: false) == .requestPermission)
        #expect(FriendsScannerAvailability(authorization: .denied, supported: true, available: false) == .denied)
        #expect(FriendsScannerAvailability(authorization: .restricted, supported: true, available: false) == .denied)
        #expect(FriendsScannerAvailability(authorization: .authorized, supported: false, available: false) == .unavailable)
        #expect(FriendsScannerAvailability(authorization: .authorized, supported: true, available: false) == .unavailable)
    }

    private func expectQRCode(_ image: CGImage, contains url: URL) throws {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        #expect(request.results?.map(\.payloadStringValue) == [url.absoluteString])
    }
}
