import SwiftUI
import UIKit

// MARK: - About Screen

struct AboutView: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        GeometryReader { pane in
            aboutList(metrics: metrics(for: pane.size.height))
        }
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
    }

    private struct Metrics {
        let heroSize: CGFloat
        let sectionSpacing: CGFloat
        let verticalMargin: CGFloat
    }

    private func metrics(for height: CGFloat) -> Metrics {
        guard !typeSize.isAccessibilitySize else {
            return Metrics(heroSize: 88, sectionSpacing: 16, verticalMargin: 8)
        }
        // Assume the pane, not the display: 620/650/680pt gives a
        // 78/93/108pt hero and 7/10/13pt section gaps, respectively.
        let spare = max(0, height - 600)
        return Metrics(heroSize: min(120, max(48, 68 + (height - 600) / 2)),
                       sectionSpacing: min(16, 5 + spare / 10),
                       verticalMargin: min(12, 4 + spare / 12))
    }

    private func aboutList(metrics: Metrics) -> some View {
        List {
            Section {
                appIdentity(size: metrics.heroSize)
            }
            .listRowBackground(Color.clear)

            Section {
                Text("Keep track of movies and shows, follow your watchlist, and pick up where you left off.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            Section {
                NavigationLink { SyncSupportView() } label: {
                    SettingsNavigationLabel(title: "Contact Support", systemImage: "questionmark.circle", tint: .blue)
                }
                .accessibilityIdentifier("about-support")
            }

            Section {
                Link(destination: URL(string: "https://tylerkeegan.com/iwatch/privacy/")!) {
                    SettingsNavigationLabel(title: "Privacy Policy", systemImage: "hand.raised", tint: .indigo)
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about-privacy")
            }

            Section {
                creditsSection
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listSectionSpacing(metrics.sectionSpacing)
        .contentMargins(.top, metrics.verticalMargin, for: .scrollContent)
        .contentMargins(.bottom, metrics.verticalMargin, for: .scrollContent)
    }

    private var creditsSection: some View {
        VStack {
            VStack {
                Text("Data & Integrations")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if typeSize.isAccessibilitySize {
                    integrationColumn
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            tmdbLink
                            traktLink
                            animeScheduleLink
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        integrationColumn
                    }
                }
            }
            Text("iWatch is not endorsed or certified by TMDB or Trakt.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var integrationColumn: some View {
        VStack(spacing: 4) {
            tmdbLink
            traktLink
            animeScheduleLink
        }
    }

    private var animeScheduleLink: some View {
        Link(destination: URL(string: "https://animeschedule.net/")!) {
            Image("AnimeScheduleLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                // Match the pre-rounded Trakt badge (10.8 / 48 × 28).
                .clipShape(.rect(cornerRadius: 6.3, style: .circular))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("AnimeSchedule.net")
        .accessibilityIdentifier("about-animeschedule")
        .accessibilityHint("Opens the AnimeSchedule website")
    }

    private var tmdbLink: some View {
        Link(destination: URL(string: "https://www.themoviedb.org/")!) {
            Image("TMDBLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 28)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("The Movie Database (TMDB)")
        .accessibilityIdentifier("about-tmdb")
        .accessibilityHint("Opens the TMDB website")
    }

    private var traktLink: some View {
        Link(destination: URL(string: "https://trakt.tv/")!) {
            Image("TraktLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .frame(width: 44, height: 44, alignment: typeSize.isAccessibilitySize ? .center : .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Trakt")
        .accessibilityIdentifier("about-trakt")
        .accessibilityHint("Opens the Trakt website")
    }

    private func appIdentity(size: CGFloat) -> some View {
        VStack {
            Image("iWatchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
            VStack(spacing: 3) {
                Text("iWatch")
                    .font(.largeTitle.bold())
                Text("Version \(version) (\(build))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("about-app-identity")
        .contextMenu {
            Button("Copy Version", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = "iWatch \(version) (\(build))"
            }
        }
    }

}
// MARK: - Previews

#Preview {
    let container = AppContainer.preview()
    NavigationStack { AboutView() }.environment(container.session)
}
