import SwiftUI

/// Static placeholders use the same geometry as real content. They carry one
/// accessibility announcement, no fake controls, and no perpetual animation.
struct LoadingSkeletonShape: View {
    var radius: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct LoadingPosterTile: View {
    let width: CGFloat
    var showsCaption = true

    var body: some View {
        VStack(spacing: 6) {
            LoadingSkeletonShape(radius: PosterImage.defaultCornerRadius)
                .frame(width: width, height: width / PosterImage.aspectRatio)
            if showsCaption {
                Text("Loading title")
                    .font(.caption)
                    .lineLimit(2, reservesSpace: true)
                    .redacted(reason: .placeholder)
                    .frame(width: width)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct LoadingProviderTile: View {
    let size: CGFloat
    var showsCaption = false

    var body: some View {
        VStack(spacing: 6) {
            LoadingSkeletonShape(radius: max(10, size * 0.22))
                .frame(width: size, height: size)
            if showsCaption {
                Text("Loading")
                    .font(.caption)
                    .lineLimit(2, reservesSpace: true)
                    .redacted(reason: .placeholder)
                    .frame(width: size)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct LoadingPosterRail: View {
    var showsCaption = true
    var width: CGFloat = 110
    var label = "Loading titles"

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(0..<5, id: \.self) { _ in
                    LoadingPosterTile(width: width, showsCaption: showsCaption)
                }
            }
            .padding(.horizontal)
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .allowsHitTesting(false)
    }
}

struct LoadingPosterGrid: View {
    var label = "Loading titles"

    var body: some View {
        MediaPosterGrid { width in
            ForEach(0..<9, id: \.self) { _ in
                LoadingPosterTile(width: width)
            }
        }
        .padding(.top, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .allowsHitTesting(false)
    }
}

struct LoadingFriendRows: View {
    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 12) {
                    LoadingSkeletonShape(radius: 24).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 8) {
                        LoadingSkeletonShape().frame(width: 120, height: 13)
                        LoadingSkeletonShape().frame(width: 85, height: 10)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Friends")
        .allowsHitTesting(false)
    }
}
