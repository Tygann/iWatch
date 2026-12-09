import SwiftUI

struct MediaPosterGrid<Content: View>: View {
    private static var standardWidth: CGFloat { 110 }
    private static var spacing: CGFloat { 12 }

    var horizontalPadding: CGFloat = 12
    var rowSpacing: CGFloat = 12
    var alignment: HorizontalAlignment = .center
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        Group {
            if #available(iOS 27.1, *) {
                SideToolbarMediaPosterGrid(
                    standardWidth: Self.standardWidth,
                    spacing: Self.spacing,
                    rowSpacing: rowSpacing,
                    alignment: alignment,
                    content: content
                )
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: Self.standardWidth), spacing: Self.spacing)],
                    alignment: alignment,
                    spacing: rowSpacing
                ) {
                    content(Self.standardWidth)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
    }
}

@available(iOS 27.1, *)
private struct SideToolbarMediaPosterGrid<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarEdge
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var availableWidth: CGFloat = 0

    let standardWidth: CGFloat
    let spacing: CGFloat
    let rowSpacing: CGFloat
    let alignment: HorizontalAlignment
    let content: (CGFloat) -> Content

    private var compactWidth: CGFloat? {
        MediaPosterGridSizing.compactWidth(
            availableWidth: availableWidth,
            standardWidth: standardWidth,
            spacing: spacing,
            hasSideToolbar: toolbarEdge != nil,
            usesAccessibilitySize: textSize.isAccessibilitySize
        )
    }

    var body: some View {
        let width = compactWidth
        let columns = width.map { width in
            Array(repeating: GridItem(.fixed(width), spacing: spacing), count: 3)
        } ?? [GridItem(.adaptive(minimum: standardWidth), spacing: spacing)]

        LazyVGrid(columns: columns, alignment: alignment, spacing: rowSpacing) {
            content(width ?? standardWidth)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            floor(proxy.size.width)
        } action: { width in
            availableWidth = width
        }
    }
}

enum MediaPosterGridSizing {
    static func compactWidth(
        availableWidth: CGFloat,
        standardWidth: CGFloat = 110,
        spacing: CGFloat = 12,
        hasSideToolbar: Bool,
        usesAccessibilitySize: Bool
    ) -> CGFloat? {
        guard hasSideToolbar, !usesAccessibilitySize else { return nil }
        // Measure the grid after padding and the system side toolbar.
        let threeUpWidth = floor((availableWidth - 2 * spacing) / 3)
        guard (88..<standardWidth).contains(threeUpWidth) else { return nil }
        return threeUpWidth
    }
}
