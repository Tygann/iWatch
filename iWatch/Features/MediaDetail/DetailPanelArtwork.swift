import SwiftUI
import UIKit
import CoreImage

struct DetailBannerFeather: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.68),
                        .init(color: .black.opacity(0.55), location: 0.85),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
        } else {
            content
        }
    }
}

// The available width decides whether both panels can hold readable content.
struct DetailPanelWidths {
    static let minimumWindowHeight: CGFloat = 480
    private static let minimumWindowWidth: CGFloat = 720
    let header: CGFloat
    let details: CGFloat

    init?(availableWidth: CGFloat) {
        guard availableWidth.isFinite, availableWidth >= Self.minimumWindowWidth else { return nil }

        // Both panes meet at the seam; spacing belongs inside each pane.
        let minimumHeader: CGFloat = 336
        let minimumDetails: CGFloat = 364
        let preferredHeader = floor(availableWidth * 0.45)
        header = min(max(minimumHeader, preferredHeader), availableWidth - minimumDetails)
        details = availableWidth - header
    }
}

struct DetailPanelArtwork: View {
    let path: String
    let artwork: UIImage
    private let tonedImage: UIImage
    private let palette: PanelWashPalette?
    @Environment(\.colorScheme) private var detailColorScheme

    init(path: String, artwork: UIImage, rendered: PanelWashRenderer.Output?) {
        self.path = path
        self.artwork = artwork
        tonedImage = rendered?.toned.map {
            UIImage(cgImage: $0, scale: artwork.scale, orientation: artwork.imageOrientation)
        } ?? artwork
        palette = rendered?.palette
    }

    func pickerSelectionTint(for scheme: ColorScheme) -> Color? {
        scheme == .dark ? palette?.selectionOnDark : palette?.selectionOnLight
    }

    var body: some View {
        let image = detailColorScheme == .dark ? tonedImage : artwork
        GeometryReader { geometry in
            let bannerHeight = min(220, geometry.size.height)
            let reflectionHeight = max(0, geometry.size.height - bannerHeight)
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width, height: bannerHeight)
                .clipped()
                .backgroundExtensionEffect()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: reflectionHeight)
                }
        }
        .blur(radius: 46)
        .overlay {
            if detailColorScheme == .dark, let edgeTint = palette?.tint {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.30),
                        .init(color: edgeTint.opacity(0.30), location: 0.46),
                        .init(color: edgeTint.opacity(0.44), location: 0.72),
                        .init(color: edgeTint.opacity(0.44), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .overlay {
            if detailColorScheme == .dark {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.32),
                        .init(color: .black.opacity(0.08), location: 0.58),
                        .init(color: .black.opacity(0.24), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .background(Color(uiColor: .systemBackground))
        .overlay {
            if detailColorScheme == .dark, let palette, palette.shadowLift > 0 {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.31),
                        .init(color: palette.shadowFloor.opacity(0.52 * palette.shadowLift), location: 0.54),
                        .init(color: palette.shadowFloor.opacity(0.64 * palette.shadowLift), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .blendMode(.lighten)
            }
        }
        .compositingGroup()
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

}

nonisolated enum PanelWashRenderer {
    struct Output: Sendable {
        let toned: CGImage?
        let palette: PanelWashPalette?
    }

    static func prepare(_ original: CGImage) -> Output {
        let image = CIImage(cgImage: original)
        return Output(toned: tonedPanelArtwork(image), palette: panelWashPalette(image))
    }

    private static let panelArtworkContext = CIContext()

    // Use one curve for all artwork; preserve the dark tones and roll off highlights
    // before asking SwiftUI to mirror the background copy.
    private static func tonedPanelArtwork(_ input: CIImage) -> CGImage? {
        let softened = input.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.25, y: 0.23),
            "inputPoint2": CIVector(x: 0.50, y: 0.36),
            "inputPoint3": CIVector(x: 0.75, y: 0.44),
            "inputPoint4": CIVector(x: 1, y: 0.50)
        ])
        return Self.panelArtworkContext.createCGImage(softened, from: input.extent)
    }

    private static func panelWashPalette(_ input: CIImage) -> PanelWashPalette? {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rect = input.extent
        // Sample the lower middle, excluding the very edge and any dark border.
        let band = CGRect(x: rect.minX + rect.width * 0.20, y: rect.minY + rect.height * 0.08,
                          width: rect.width * 0.60, height: rect.height * 0.16)
        let average = input.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: band)])
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            Self.panelArtworkContext.render(
                average, toBitmap: base, rowBytes: 4, bounds: average.extent,
                format: .RGBA8, colorSpace: sRGB
            )
        }
        guard pixel[3] > 0 else { return nil }
        let r = Double(pixel[0]) / 255, g = Double(pixel[1]) / 255, b = Double(pixel[2]) / 255
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let scale = min(1, 0.43 / max(luma, 0.01))
        let tint = Color(red: r * scale, green: g * scale, blue: b * scale)
        let strength = min(1, max(0, (0.25 - luma) / 0.13))
        let floorScale = min(3, 0.16 / max(luma, 0.04))
        func floorComponent(_ channel: Double) -> Double {
            min(0.24, 0.026 + channel * floorScale)
        }
        let floor = Color(red: floorComponent(r), green: floorComponent(g), blue: floorComponent(b))
        let peak = max(r, g, b)
        func selectionColor(base: Double, range: Double) -> Color? {
            guard peak > 0.06 else { return nil }
            return Color(red: base + range * r / peak, green: base + range * g / peak, blue: base + range * b / peak)
        }
        return PanelWashPalette(
            tint: tint, shadowFloor: floor, shadowLift: strength * strength,
            selectionOnDark: selectionColor(base: 0.40, range: 0.52),
            selectionOnLight: selectionColor(base: 0.12, range: 0.39)
        )
    }
}


nonisolated struct PanelWashPalette: Sendable {
    let tint: Color
    let shadowFloor: Color
    let shadowLift: Double
    let selectionOnDark: Color?
    let selectionOnLight: Color?
}
