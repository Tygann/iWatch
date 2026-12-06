// BackdropImage.swift
import SwiftUI

struct BackdropImage: View {
    let path: String?
    var height: CGFloat = 220

    var body: some View {
        let url = ImageURLBuilder.make(path, size: .backdrop)

        CachedArtworkImage(
            url: url,
            targetSize: CGSize(width: 780.0 / 3.0, height: height)
        ) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            Rectangle().fill(.gray.opacity(0.12))
        }
        .frame(height: height)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// A layout value, not a hardware check: a Duo can move its bars back to the top.
struct DetailToolbarLayout<Content: View>: View {
    @ViewBuilder let content: (HorizontalEdge?) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            VerticalToolbarReader(content: content)
        } else {
            content(nil)
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalToolbarReader<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    let content: (HorizontalEdge?) -> Content

    var body: some View { content(edge) }
}

/// Paint the actual artwork under the native rail instead of reflecting a blurred copy.
/// Its layout and hit testing stay in the detail column.
struct DetailRailBackdrop: View {
    let path: String
    let edge: HorizontalEdge

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .background {
                BackdropImage(path: path)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: edge == .leading ? .leading : .trailing) {
                        LinearGradient(
                            colors: [.black.opacity(0.28), .clear],
                            startPoint: edge == .leading ? .leading : .trailing,
                            endPoint: edge == .leading ? .trailing : .leading
                        )
                        .frame(width: 72)
                    }
                    .ignoresSafeArea(.container, edges: edge == .leading ? .leading : .trailing)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .stretchy()
    }
}
