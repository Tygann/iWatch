import Observation
import SwiftUI

// MARK: - Person Detail State

@MainActor
@Observable
private final class PersonDetailScreenModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(PersonDetails)
        case failed(String)
    }

    let personID: Int
    private let repository: PeopleRepository

    var loadState: LoadState = .idle
    var operationError: String?

    var person: PersonDetails? {
        guard case let .loaded(person) = loadState else { return nil }
        return person
    }

    init(personID: Int, repository: PeopleRepository) {
        self.personID = personID
        self.repository = repository
    }

    private func present(_ error: Error, context: UserFacingError.Context = .action) {
        guard !error.isCancelled else { return }
        let message = UserFacingError.message(for: error, context: context)
        if person == nil { loadState = .failed(message) }
        else { operationError = message }
    }

    func load() async {
        let previous = loadState
        operationError = nil
        if person == nil { loadState = .loading }

        do {
            loadState = .loaded(try await repository.personDetails(id: personID))
        } catch is CancellationError {
            loadState = previous
            return
        } catch {
            present(error, context: .details)
        }
    }
}

// MARK: - Person Detail Screen

struct PersonDetailView: View {
    let personID: Int
    let name: String

    @Environment(AppContainer.self) private var container
    @State private var model: PersonDetailScreenModel?

    var body: some View {
        Group {
            if let model {
                PersonDetailBody(model: model)
            } else {
                ProgressView()
            }
        }
        .artworkDetailNavigation()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let person = model?.person {
                ToolbarItem(placement: .topBarTrailing) {
                    PersonLinksMenu(person: person)
                }
            }
        }
        .task {
            guard model == nil else { return }

            let newModel = PersonDetailScreenModel(
                personID: personID,
                repository: container.peopleRepository
            )
            model = newModel
            await newModel.load()
        }
    }
}

// MARK: - Person Detail Content

private struct PersonDetailBody: View {
    @Bindable var model: PersonDetailScreenModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var biographyExpanded = false
    @State private var biographyFullLines = 0

    var body: some View {
        switch model.loadState {
        case .idle, .loading:
            ProgressView("Loading person…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .loaded(person):
            VStack(spacing: 0) {
                if let message = model.operationError {
                    RecoveryNotice(message: message, actionTitle: "Dismiss") { model.operationError = nil }
                }
                personContent(person)
            }

        case let .failed(message):
            ContentUnavailableView {
                Label("Unable to Load Person", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await model.load() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: Person Content

    private func personContent(_ person: PersonDetails) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 16) {
                    ProfileImage(
                        path: person.profilePath,
                        width: 180,
                        height: 240,
                        cornerRadius: 22
                    )
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .shadow(radius: 6)

                    Text(person.name)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)

                    metadata(for: person)
                }

                if let biography = person.biography?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !biography.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Biography")
                            .font(.title3.bold())

                        Text(biography)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(biographyExpanded || dynamicTypeSize.isAccessibilitySize ? nil : 6)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(biography)
                            .overlay {
                                Text(biography)
                                    .font(.callout)
                                    .lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .onNumberOfLinesChange { biographyFullLines = $0 }
                                    .opacity(0)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }

                        if !dynamicTypeSize.isAccessibilitySize, biographyFullLines > 6 {
                            Button(biographyExpanded ? "Less" : "More") {
                                withAnimation(.snappy) {
                                    biographyExpanded.toggle()
                                }
                            }
                            .font(.caption.bold())
                        }
                    }
                }

                if !person.knownFor.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink {
                            PersonFilmographyView(person: person)
                        } label: {
                            HStack(spacing: 6) {
                                Text("Known For")
                                    .font(.title3.bold())
                                Image(systemName: "chevron.right")
                                    .font(.callout.bold())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(person.knownFor) { item in
                                    PersonCreditPosterTile(credit: item)
                                }
                            }
                        }
                        .contentMargins(.horizontal, 20, for: .scrollContent)
                        .padding(.horizontal, -20)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .refreshable {
            await model.load()
        }
    }

    @ViewBuilder
    private func metadata(for person: PersonDetails) -> some View {
        let department = person.knownForDepartment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = person.placeOfBirth?.trimmingCharacters(in: .whitespacesAndNewlines)

        if department?.isEmpty == false || person.birthday != nil || place?.isEmpty == false {
            VStack(spacing: 4) {
                if let department, !department.isEmpty {
                    Text(department)
                }

                if let birthday = person.birthday {
                    if let deathday = person.deathday {
                        Text("\(birthday.formatted(date: .abbreviated, time: .omitted)) – \(deathday.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text("Born \(birthday.formatted(date: .abbreviated, time: .omitted))")
                    }
                }

                if let place, !place.isEmpty {
                    Text(place)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Credit Components

private struct PersonCreditPosterTile: View {
    let credit: PersonDetails.Credit
    var width: CGFloat = 110
    @Namespace private var navigation
    @Environment(\.artworkZoomEnabled) private var artworkZoomEnabled
    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var posterFrame: CGRect = .zero

    var body: some View {
        Group {
            if let openArtworkDetail {
                Button {
                    let useZoom = artworkZoomEnabled && credit.media.posterPath != nil
                    openArtworkDetail(ArtworkDetailRoute(
                        destination: .media(credit.media.mediaID), flight: useZoom ? nil : posterFlight,
                        zoomSource: useZoom ? ArtworkZoomSource(id: AnyHashable(credit.media.mediaID), namespace: navigation) : nil
                    ))
                } label: {
                    label
                }
            } else {
                NavigationLink {
                    MediaDetailView(ref: credit.media.mediaID, fadesInFromPoster: true)
                } label: {
                    label
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(creditAccessibilityLabel)
    }

    private var label: some View {
        VStack(spacing: 6) {
            if artworkZoomEnabled, credit.media.posterPath != nil {
                PosterImage(path: credit.media.posterPath, width: width)
                    .matchedTransitionSource(id: credit.media.mediaID, in: navigation)
            } else {
                PosterImage(path: credit.media.posterPath, width: width)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        posterFrame = $0
                    }
            }

            Text(credit.media.title)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)

            Text(credit.role ?? credit.departments.first ?? "")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(width: width, alignment: .top)
        .multilineTextAlignment(.center)
    }

    private var posterFlight: MoviePosterFlight? {
        guard !reduceMotion, !posterFrame.isEmpty, let path = credit.media.posterPath,
              let artwork = PosterImage.cachedTileArtwork(path: path, width: width, scale: displayScale)
        else { return nil }
        return MoviePosterFlight(path: path, artwork: artwork, source: posterFrame)
    }

    private var creditAccessibilityLabel: String {
        [credit.media.title, credit.media.year, credit.role ?? credit.departments.first]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

// MARK: - Filmography Screen

private struct PersonFilmographyView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case movies = "Movies"
        case television = "TV"

        var id: Self { self }
    }

    let person: PersonDetails
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filter: Filter = .all
    @State private var role: PersonDetails.RoleFilter = .all

    private var availableRoles: [PersonDetails.RoleFilter] {
        PersonDetails.RoleFilter.allCases.filter { role in
            role == .all || person.credits.contains { $0.matches(role) }
        }
    }

    private var filteredCredits: [PersonDetails.Credit] {
        person.credits.filter { credit in
            guard credit.matches(role) else { return false }
            switch filter {
            case .all: return true
            case .movies: return credit.media.kind == .movie
            case .television: return credit.media.kind == .show
            }
        }
    }

    private var groupedCredits: [(year: String, credits: [PersonDetails.Credit])] {
        let groups = Dictionary(grouping: filteredCredits) { $0.media.year ?? "Date Unknown" }
        return groups.map { (year: $0.key, credits: $0.value) }.sorted {
            if $0.year == "Date Unknown" { return false }
            if $1.year == "Date Unknown" { return true }
            return $0.year > $1.year
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Picker("Credit Type", selection: $filter) {
                    ForEach(Filter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                ForEach(groupedCredits, id: \.year) { group in
                    Section {
                        if dynamicTypeSize.isAccessibilitySize {
                            LazyVStack(spacing: 12) {
                                ForEach(group.credits) { credit in
                                    ArtworkMediaDetailLink(ref: credit.media.mediaID) {
                                        PersonFilmographyRow(credit: credit, subtitle: credit.subtitle(for: role))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else {
                            MediaPosterGrid(horizontalPadding: 0, alignment: .leading) { posterWidth in
                                ForEach(group.credits) { credit in
                                    DiscoveryPosterTile(
                                        item: credit.media,
                                        showTitle: true,
                                        showKindBadge: filter == .all,
                                        subtitle: credit.subtitle(for: role),
                                        showYearBadge: false,
                                        posterWidth: posterWidth
                                    )
                                }
                            }
                        }
                    } header: {
                        Text(group.year)
                            .font(.headline.bold())
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
        }
        .artworkDetailNavigation()
        .navigationTitle("Filmography")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if availableRoles.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Role", selection: $role) {
                            ForEach(availableRoles) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    } label: {
                        Label("Filter by Role", systemImage: "line.3.horizontal.decrease")
                    }
                    .accessibilityValue(role.rawValue)
                }
            }
        }
        .overlay {
            if filteredCredits.isEmpty {
                ContentUnavailableView(
                    "No Credits",
                    systemImage: "film.stack",
                    description: Text("No credits match the selected filters for \(person.name).")
                )
            }
        }
    }
}

// MARK: - Filmography Components

private struct PersonFilmographyRow: View {
    let credit: PersonDetails.Credit
    let subtitle: String?

    var body: some View {
        HStack(spacing: 12) {
            PosterImage(path: credit.media.posterPath, width: 48, cornerRadius: 7)

            VStack(alignment: .leading, spacing: 4) {
                Text(credit.media.title)
                    .font(.body.weight(.semibold))

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
    }
}

// MARK: - External Links

private struct PersonLinksMenu: View {
    let person: PersonDetails

    private var tmdbURL: URL {
        URL(string: "https://www.themoviedb.org/person/\(person.id)")!
    }

    var body: some View {
        Menu {
            ShareLink(item: tmdbURL, subject: Text(person.name)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            Link(destination: tmdbURL) {
                Label("View on TMDb", systemImage: "film")
            }

            if let homepage = person.homepage {
                Link(destination: homepage) {
                    Label("Official Website", systemImage: "globe")
                }
            }

            if !externalLinks.isEmpty {
                Divider()
                ForEach(externalLinks, id: \.label) { link in
                    Link(destination: link.url) {
                        Label(link.label, systemImage: link.systemImage)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    private var externalLinks: [(label: String, systemImage: String, url: URL)] {
        var links: [(String, String, URL)] = []
        appendLink(label: "IMDb", systemImage: "star", base: "https://www.imdb.com/name/", id: person.externalIDs.imdb, to: &links)
        appendLink(label: "Instagram", systemImage: "camera", base: "https://www.instagram.com/", id: person.externalIDs.instagram, to: &links)
        appendLink(label: "TikTok", systemImage: "play.rectangle", base: "https://www.tiktok.com/@", id: person.externalIDs.tiktok, to: &links)
        appendLink(label: "X", systemImage: "at", base: "https://x.com/", id: person.externalIDs.twitter, to: &links)
        appendLink(label: "Facebook", systemImage: "person.2", base: "https://www.facebook.com/", id: person.externalIDs.facebook, to: &links)
        appendLink(label: "YouTube", systemImage: "play.rectangle.fill", base: "https://www.youtube.com/channel/", id: person.externalIDs.youtube, to: &links)
        return links
    }

    private func appendLink(
        label: String,
        systemImage: String,
        base: String,
        id: String?,
        to links: inout [(String, String, URL)]
    ) {
        guard let id = id?.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")),
              !id.isEmpty,
              let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: base + encodedID) else { return }
        links.append((label, systemImage, url))
    }
}

// MARK: - Previews

#Preview {
    let container = AppContainer.preview()
    return NavigationStack {
        PersonDetailView(personID: 31, name: "Tom Hanks")
    }
    .environment(container)
    .environment(container.session)
}
