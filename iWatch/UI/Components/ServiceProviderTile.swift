import SwiftUI

struct ServiceProviderTile: View {
    let name: String
    let logoPath: String?
    let size: CGFloat
    let caption: String?
    var captionLineLimit = 2
    var captionWeight: Font.Weight = .semibold
    var onLogoFrameChange: ((CGRect) -> Void)? = nil
    var previewTransitionSource: (id: Int, namespace: Namespace.ID)? = nil

    private var cornerRadius: CGFloat {
        max(10, size * 0.22)
    }

    private var logo: some View {
        let measuresLogoFrame = onLogoFrameChange != nil
        return CachedArtworkImage(
            url: ImageURLBuilder.make(logoPath, size: .profile),
            targetSize: CGSize(width: size, height: size)
        ) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.gray.opacity(0.12))
                .overlay {
                    Image(systemName: "play.tv")
                        .foregroundStyle(.secondary)
                }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        .onGeometryChange(for: CGRect.self) { geometry in
            measuresLogoFrame ? geometry.frame(in: .global) : .zero
        } action: { frame in
            onLogoFrameChange?(frame)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if let source = previewTransitionSource {
                logo.matchedTransitionSource(id: source.id, in: source.namespace)
            } else {
                logo
            }
            if let caption {
                Text(caption)
                    .font(.caption.weight(captionWeight))
                    .lineLimit(captionLineLimit, reservesSpace: captionLineLimit > 1)
                    .multilineTextAlignment(.center)
                    .frame(width: size)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        guard let caption, caption != name else { return name }
        return "\(name), \(caption)"
    }
}
