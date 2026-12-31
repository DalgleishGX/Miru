import SwiftUI

struct GoHomeView: View {
    let plex: Plex
    let machine: String
    let token: String?
    let sections: [Plex.Section]
    let libraryItems: [Plex.Item]
    let entries: [AniListEntry]
    let bar: GoRootBar
    let onRefresh: () async -> Void

    @State private var continuing: [HomePick] = []
    @State private var newlyAvailable: [HomePick] = []
    @State private var selectedAni: AniListDetail?
    @State private var path: [PlexDestination] = []

    private var recent: [HomePick] {
        libraryItems
            .sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
            .prefix(20)
            .map { HomePick(title: $0, episode: nil) }
    }

    private var planned: [AniListDetail] {
        entries.filter { $0.status == .planning }.prefix(20).map { $0.media.homeDetail }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !continuing.isEmpty {
                        GoPlexRail(title: "Continue Watching", plex: plex, picks: continuing) { pick in
                            path.append(PlexDestination(item: pick.title, playID: pick.episode?.id))
                        }
                    }
                    if !newlyAvailable.isEmpty {
                        GoPlexRail(title: "New Episodes", plex: plex, picks: newlyAvailable) { pick in
                            path.append(PlexDestination(item: pick.title, playID: pick.episode?.id))
                        }
                    }
                    if !recent.isEmpty {
                        GoPlexRail(title: "Recently Added", plex: plex, picks: recent) { pick in
                            path.append(PlexDestination(item: pick.title))
                        }
                    }
                    if !planned.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Planning").font(.title3.bold()).padding(.horizontal, Layout.inset)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: Layout.gutter) {
                                    ForEach(planned) { media in
                                        Button { selectedAni = media } label: {
                                            GoDiscoverPoster(media: media)
                                                .frame(width: 128)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, Layout.inset)
                            }
                        }
                    }
                    if continuing.isEmpty && newlyAvailable.isEmpty && recent.isEmpty && planned.isEmpty {
                        ContentUnavailableView(
                            "Your shelf is empty",
                            systemImage: "sparkles.tv",
                            description: Text("Choose your TV and movie libraries in Settings under Plex Libraries.")
                        )
                        .padding(.top, 60)
                    }
                }
                .padding(.vertical, 16)
            }
            .refreshable {
                await onRefresh()
                await loadDynamicRails()
            }
            .background(Color.miruSurface.ignoresSafeArea())
            .modifier(bar)
            .navigationDestination(for: PlexDestination.self) { dest in
                SeriesDetailView(
                    plex: plex,
                    machine: machine,
                    token: token,
                    show: dest.item,
                    initialPlayID: dest.playID,
                    initialSeason: dest.landingSeason,
                    libraryItems: libraryItems
                )
            }
            .sheet(item: $selectedAni) { media in
                NavigationStack {
                    DiscoveryDetailView(
                        media: media,
                        plex: plex,
                        machine: machine,
                        token: token,
                        libraryItems: libraryItems,
                        openLocal: { item, landingSeason in
                            selectedAni = nil
                            path.append(PlexDestination(item: item, landingSeason: landingSeason))
                        }
                    )
                }
            }
            .task(id: sections.map(\.id) + ["|"] + libraryItems.map(\.id)) {
                await loadDynamicRails()
            }
        }
    }

    private func loadDynamicRails() async {
        continuing = []
        newlyAvailable = []
        guard !sections.isEmpty, !libraryItems.isEmpty else { return }
        if let eps = try? await plex.shelfItems(sections, episodes: true), !Task.isCancelled {
            let resume = eps.filter { ($0.viewOffset ?? 0) > 0 && ($0.viewCount ?? 0) == 0 }
            var seenShows = Set<String>()
            var contPicks: [HomePick] = []
            for ep in resume.sorted(by: { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }) {
                guard let showID = ep.grandparentRatingKey, seenShows.insert(showID).inserted,
                      let show = libraryItems.first(where: { $0.id == showID }) else { continue }
                contPicks.append(HomePick(title: show, episode: ep))
            }
            continuing = Array(contPicks.prefix(16))

            var seenNew = Set<String>()
            var newPicks: [HomePick] = []
            for ep in eps.filter({ ($0.viewCount ?? 0) == 0 && ($0.parentIndex ?? 0) > 0 })
                .sorted(by: { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }) {
                guard let showID = ep.grandparentRatingKey, seenNew.insert(showID).inserted,
                      let show = libraryItems.first(where: { $0.id == showID }) else { continue }
                newPicks.append(HomePick(title: show, episode: ep))
            }
            newlyAvailable = Array(newPicks.prefix(16))
        }
    }
}

struct GoLibraryView: View {
    let plex: Plex
    let machine: String
    let token: String?
    let libraryItems: [Plex.Item]
    let onRefresh: () async -> Void

    enum Filter: String, CaseIterable, Identifiable {
        case television = "TV"
        case movies = "Movies"
        case favorites = "Favorites"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .television: "tv"
            case .movies: "film"
            case .favorites: "heart.fill"
            }
        }
    }

    @Environment(Favourites.self) private var favourites
    let filter: Filter
    let bar: GoRootBar
    @State private var path: [PlexDestination] = []

    private var filtered: [Plex.Item] {
        switch filter {
        case .favorites:
            return libraryItems.filter { favourites.ids.contains($0.id) }
        case .television:
            return libraryItems.filter { $0.type == "show" }
        case .movies:
            return libraryItems.filter { $0.type == "movie" }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if filter == .favorites {
                    LazyVStack(spacing: 14) {
                        ForEach(filtered) { item in
                            NavigationLink(value: PlexDestination(item: item)) {
                                GoFavoriteBannerCard(plex: plex, item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(Layout.inset)
                } else {
                    LazyVGrid(columns: Layout.posterColumns, spacing: 18) {
                        ForEach(filtered) { item in
                            NavigationLink(value: PlexDestination(item: item)) {
                                GoLibraryCard(plex: plex, item: item, isFavorite: favourites.ids.contains(item.id))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(Layout.inset)
                }
            }
            .overlay {
                if filter == .favorites && filtered.isEmpty && favourites.syncing {
                    ProgressView("Loading AniList favorites…")
                } else if filter == .favorites && filtered.isEmpty, let problem = favourites.syncError {
                    ContentUnavailableView("Favorites unavailable", systemImage: filter.icon, description: Text(problem))
                } else if filter == .favorites && filtered.isEmpty && favourites.hasRemoteFavorites {
                    ContentUnavailableView("No Plex matches", systemImage: filter.icon, description: Text("None of your AniList favorites matched this Plex library."))
                } else if filtered.isEmpty {
                    ContentUnavailableView(
                        filter == .favorites ? "No favorites yet" : "No \(filter.rawValue) titles yet",
                        systemImage: filter.icon,
                        description: Text(filter == .favorites ? "Tap the heart on a show or movie to save it here." : "Pull to refresh your Plex library.")
                    ).allowsHitTesting(false)
                }
            }
            .refreshable { await onRefresh() }
            .background(Color.miruSurface.ignoresSafeArea())
            .modifier(bar)
            .navigationDestination(for: PlexDestination.self) { dest in
                SeriesDetailView(
                    plex: plex,
                    machine: machine,
                    token: token,
                    show: dest.item,
                    initialPlayID: dest.playID,
                    initialSeason: dest.landingSeason,
                    libraryItems: libraryItems
                )
            }
        }
    }
}

struct GoFavoriteBannerCard: View {
    let plex: Plex
    let item: Plex.Item
    @State private var backdrop: PlatformImage?

    private var metaText: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if item.type == "movie" {
            if let duration = item.duration, duration > 0 {
                parts.append("\(duration / 60000) min")
            }
        } else {
            parts.append("Series")
        }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.indigo.opacity(0.22)
                .overlay {
                    if let backdrop {
                        Image(platformImage: backdrop)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipped()

            LinearGradient(
                colors: [.black.opacity(0.05), .black.opacity(0.45), .black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                ClearLogoView(plex: plex, item: item, maxHeight: 54)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
                    .accessibilityLabel(item.title)
                if !metaText.isEmpty {
                    Text(metaText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .aspectRatio(16.0 / 8.5, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Image(systemName: "heart.fill")
                .font(.caption.bold())
                .foregroundStyle(.pink)
                .padding(8)
                .background(.black.opacity(0.62), in: Circle())
                .padding(12)
        }
        .overlay(alignment: .bottom) {
            if let frac = item.watchProgressFraction, frac > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.25))
                        Rectangle().fill(.white).frame(width: geo.size.width * frac)
                    }
                }
                .frame(height: 4)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18))
            }
        }
        .task(id: item.art ?? item.thumb ?? item.id) {
            guard let source = item.art ?? item.thumb else { backdrop = nil; return }
            let wide = item.art != nil
            if let cached = plex.cachedPoster(source, wide: wide), let loaded = PlatformImage(data: cached) {
                backdrop = loaded
                return
            }
            if let data = try? await plex.poster(source, wide: wide), !Task.isCancelled {
                backdrop = PlatformImage(data: data)
            }
        }
    }
}

struct GoLibraryCard: View {
    let plex: Plex
    let item: Plex.Item
    let isFavorite: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Poster(plex: plex, item: item)
                .overlay(alignment: .topTrailing) {
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.72), in: Circle())
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let frac = item.watchProgressFraction, frac > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.28))
                                Rectangle().fill(.white).frame(width: geo.size.width * frac)
                            }
                        }
                        .frame(height: 4)
                        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
                    }
                }
            Text(item.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
    }
}

struct GoPlexRail: View {
    let title: String
    let plex: Plex
    let picks: [HomePick]
    let open: (HomePick) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).padding(.horizontal, Layout.inset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Layout.gutter) {
                    ForEach(picks) { pick in
                        Button { open(pick) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Poster(plex: plex, item: pick.title)
                                    .frame(width: 128)
                                    .overlay(alignment: .bottom) {
                                        if let frac = pick.target.progressFraction, frac > 0 {
                                            ProgressView(value: frac)
                                                .tint(.white)
                                                .padding(8)
                                                .background(.black.opacity(0.6))
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                Text(pick.title.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .frame(width: 128, alignment: .leading)
                                if let ep = pick.episode {
                                    Text(ep.episodeLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 128, alignment: .leading)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Layout.inset)
            }
        }
    }
}

struct GoDiscoverPoster: View {
    let media: AniListDetail
    var owned = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(0.70, contentMode: .fit)
                .overlay { Artwork(url: media.coverImage?.large) }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topTrailing) {
                    if owned {
                        Image(systemName: "books.vertical.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.76), in: Circle())
                            .padding(6)
                    }
                }
            Text(media.displayName)
                .font(.caption.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            Text(media.releaseLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
