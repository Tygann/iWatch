import SwiftUI

struct MediaCollectionRow<Destination: View, Content: View>: View {
    let title: String
    let alignment: VerticalAlignment
    let destination: (() -> Destination)?
    let content: () -> Content

    init(
        title: String,
        alignment: VerticalAlignment = .center,
        @ViewBuilder destination: @escaping () -> Destination,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.alignment = alignment
        self.destination = destination
        self.content = content
    }

    init(title: String, alignment: VerticalAlignment = .top,
         @ViewBuilder content: @escaping () -> Content) where Destination == EmptyView {
        self.title = title
        self.alignment = alignment
        self.destination = nil
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let destination {
                    NavigationLink {
                        destination()
                    } label: {
                        Text(title).font(.title3.weight(.bold))
                        Image(systemName: "chevron.right")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title).font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .padding(.leading)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: alignment, spacing: 12) {
                    content()
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
        }
        .padding(.top, 12)
    }
}

/// The shared left-corner countdown pill on Coming Up artwork.
struct ComingUpArtworkPill: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption2.bold())
            .padding(3)
            .glassEffect()
            .padding(3)
            .allowsHitTesting(false)
    }

    static func countdown(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                             to: calendar.startOfDay(for: date)).day ?? 0
        guard days >= 0 else { return nil }
        if days == 0 { return "Today" }
        if days == 1 { return "1 day" }
        return "\(days) days"
    }
}
