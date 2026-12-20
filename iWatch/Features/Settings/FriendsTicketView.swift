import CoreImage
import CoreImage.CIFilterBuiltins
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct FriendsTicketView: View {
    let displayName: String
    let handle: String
    let avatar: Data?
    let cardURL: URL
    let regenerate: () async throws -> URL

    @AppStorage("friendTicketAccent") private var accent: FriendsTicketAccent = .midnight
    @State private var updatedURL: URL?
    @State private var shareImage: UIImage?
    @State private var confirmsReset = false
    @State private var isResetting = false
    @State private var failedReset = false

    private var configuration: FriendsTicketDesign {
        .init(name: displayName, handle: handle, avatar: avatar, url: updatedURL ?? cardURL, accent: accent)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                FriendsTicketArtwork(design: configuration)
                    .accessibilityElement(children: .combine)
                Picker("Ticket Color", selection: $accent) {
                    ForEach(FriendsTicketAccent.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)

                if let shareImage, let png = shareImage.pngData(), !isResetting {
                    ShareLink(
                        item: FriendsTicketImage(png: png),
                        subject: Text("My iWatch Card"),
                        message: Text(configuration.url.absoluteString),
                        preview: SharePreview("iWatch Card", image: Image(uiImage: shareImage))
                    ) {
                        Label("Share Card", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button("Reset QR Code", role: .destructive) { confirmsReset = true }
                    .buttonStyle(.bordered)
                    .disabled(isResetting)
                Text("Scanning opens a friend request. It doesn’t share your watch history or add a friend automatically.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 360)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("My iWatch Card")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: configuration) {
            shareImage = configuration.render()
        }
        .confirmationDialog("Reset your QR code?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset QR Code", role: .destructive) {
                isResetting = true
                Task {
                    defer { isResetting = false }
                    do {
                        updatedURL = try await regenerate()
                        shareImage = nil
                    } catch {
                        failedReset = true
                    }
                }
            }
        } message: {
            Text("Cards you’ve shared will stop opening your profile. Your existing friends won’t change.")
        }
        .alert("Couldn’t reset the QR code", isPresented: $failedReset) {
            Button("OK", role: .cancel) {}
        }
    }
}

nonisolated enum FriendsTicketAccent: String, CaseIterable, Sendable {
    case midnight, marquee, forest

    var title: String { rawValue.capitalized }

    @MainActor var color: Color {
        switch self {
        case .midnight: Color(red: 0.16, green: 0.23, blue: 0.43)
        case .marquee: Color(red: 0.44, green: 0.17, blue: 0.31)
        case .forest: Color(red: 0.10, green: 0.34, blue: 0.29)
        }
    }
}

struct FriendsTicketDesign: Equatable {
    let name: String
    let handle: String
    let avatar: Data?
    let url: URL
    let accent: FriendsTicketAccent

    @MainActor func render() -> UIImage? {
        let renderer = ImageRenderer(content: FriendsTicketArtwork(design: self)
            .frame(width: 330)
            .padding(16)
            .background(Color(uiColor: .systemBackground))
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .large))
        renderer.scale = 3
        return renderer.uiImage
    }
}

private nonisolated struct FriendsTicketImage: Transferable {
    let png: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
    }
}

struct FriendsTicketArtwork: View {
    let design: FriendsTicketDesign

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Label("iWatch", systemImage: "ticket")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                AccountAvatar(localPhoto: design.avatar, size: 58)
                Text(design.name)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityIdentifier("friend-ticket-display-name")
                Text("@\(design.handle)")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 22)

            ticketSeam

            VStack(spacing: 9) {
                if let qr = FriendsTicketQR.image(for: design.url) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 148, height: 148)
                        .background(.white)
                        .environment(\.colorScheme, .light)
                        .accessibilityHidden(true)
                }
                Text("Scan to send a friend request")
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .background(.black.opacity(0.15))
        }
        .foregroundStyle(.white)
        .background(
            LinearGradient(colors: [design.accent.color, design.accent.color.opacity(0.91)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(.rect(cornerRadius: 19))
        .background(Color(uiColor: .systemBackground))
    }

    private var ticketSeam: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: 1)
            .overlay {
                Path { path in
                    path.move(to: .init(x: 0, y: 0.5))
                    path.addLine(to: .init(x: 500, y: 0.5))
                }
                .stroke(.white.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .padding(.horizontal, 12)
                .clipped()
            }
            .overlay(alignment: .leading) {
                Circle().fill(Color(uiColor: .systemBackground)).frame(width: 16, height: 16).offset(x: -8)
            }
            .overlay(alignment: .trailing) {
                Circle().fill(Color(uiColor: .systemBackground)).frame(width: 16, height: 16).offset(x: 8)
            }
            .accessibilityHidden(true)
    }
}

enum FriendsTicketQR {
    static func image(for url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        // Rasterize one pixel per module first. An opaque RGB bitmap avoids
        // fractional interpolation and leaves four real white modules on every edge.
        guard let modules = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let scale = 10
        let inset = 4 * scale
        let width = modules.width * scale + 2 * inset
        let height = modules.height * scale + 2 * inset
        guard let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        bitmap.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.interpolationQuality = .none
        bitmap.setShouldAntialias(false)
        bitmap.draw(modules, in: CGRect(x: inset, y: inset, width: modules.width * scale, height: modules.height * scale))
        return bitmap.makeImage()
    }
}

#Preview("iWatch Card") {
    FriendsTicketArtwork(design: .init(name: "Alex Example", handle: "alex", avatar: nil, url:
        URL(string: "https://tylerkeegan.com/iwatch/friends/card/preview")!, accent: .marquee))
        .frame(maxWidth: 330)
        .padding()
}
