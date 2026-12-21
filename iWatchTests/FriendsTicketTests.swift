import AVFoundation
import CoreImage
import SwiftUI
import Testing
import UIKit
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
            let png = try #require(design.render()?.pngData())
            let export = try #require(UIImage(data: png)?.cgImage)
            try expectQRCode(export, contains: url)
        }
    }

    @Test
    func foldedAccessibilityTicketKeepsQRCodeReadable() throws {
        let url = try #require(URL(string:
            "https://tylerkeegan.com/iwatch/friends/card/12345678901234567890123456789012"))
        let design = FriendsTicketDesign(name: "Alex Example with a Longer Name",
                                        handle: "alex.example", avatar: nil,
                                        url: url, accent: .midnight)
        let renderer = ImageRenderer(content: FriendsTicketArtwork(design: design)
            .frame(width: 280)
            .environment(\.dynamicTypeSize, .accessibility3))
        renderer.scale = 3
        let image = try #require(renderer.uiImage?.cgImage)
        #expect(image.width == 840)
        try expectQRCode(image, contains: url)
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

    // Simulators do not always return Vision barcode observations. Still decode
    // the actual artwork independently, including the complete exported PNG.
    private func expectQRCode(_ image: CGImage, contains url: URL) throws {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let detector = try #require(CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: context,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))
        let features = detector.features(in: CIImage(cgImage: image))
        let values: [String] = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(values == [url.absoluteString])
    }
}
