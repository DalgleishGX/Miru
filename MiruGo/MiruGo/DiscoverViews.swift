import SwiftUI

struct GoDiscoverView: View {
    @Environment(\.dismiss) private var dismiss
    let plex: Plex
    let machine: String
    let token: String?
    let sections: [Plex.Section]
    let libraryItems: [Plex.Item]

    @State private var searchText = ""
    @State private var scope: Availability = .all
    @State private var query = DiscoverQuery(filters: DiscoverFilters())
    @State private var shelves: [DiscoverShelf: [AniListDetail]] = [:]
    @State private var season = AnimeSeason()
    @State private var catalog: [AniListDetail] = []
    @State private var page = 1
    @State private var more = false
    @State private var loading = false
    @State private var failed = false
    @State private var showingFilters = false
    @State private var options: DiscoverOptions?
    @State private var lookup = LibraryLookup([], seasons: [])
    @State private var selectedAni: AniListDetail?
    @State private var path: [PlexDestination] = []

    enum Availability: String, CaseIterable, Identifiable {
        case all = "All", owned = "On Plex", missing = "Not on Plex"
        var id: String { rawValue }
    }

    private var activeGrid: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        query.mode != nil ||
        query.filters.count > 0 ||
        scope != .all
    }

    private var localMatches: [Plex.Item] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .missing, query.filters.count == 0, query.mode == nil, !term.isEmpty || scope == .owned else { return [] }
        let needle = SeasonMatch.clean(term)
        return libraryItems.filter { item in
            needle.isEmpty || [item.title, item.originalTitle].compactMap { $0 }.contains { SeasonMatch.clean($0).contains(needle) }
        }
    }

    private var remoteMatches: [AniListDetail] {
        let localIDs = Set(localMatches.map(\.id))
        return catalog.filter { media in
            if let local = lookup.match(media) {
                if scope == .missing { return false }
                if localIDs.contains(local.id) && media.format == "MOVIE" { return false }
                return true
            }
            return scope != .owned
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                filterBar
                if activeGrid {
                    gridResults
                } else {
                    shelfLanding
                }
            }
            .background(Color.miruSurface.ignoresSafeArea())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Plex and AniList")
            .onChange(of: searchText) { _, value in
                query.term = value.trimmingCharacters(in: .whitespacesAndNewlines)
                page = 1
                catalog = []
            }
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
            .sheet(isPresented: $showingFilters) {
                GoFilterSheet(query: $query, options: options)
            }
            .task(id: libraryItems.count) {
                lookup = LibraryLookup(libraryItems, seasons: [])
                if let seasons = try? await plex.shelfItems(sections, episodes: false), !Task.isCancelled {
                    lookup = LibraryLookup(libraryItems, seasons: seasons)
                }
            }
            .task {
                if options == nil { options = try? await AniList.discoverOptions() }
                if shelves.isEmpty, let loaded = try? await AniList.discoverShelves(season) {
                    shelves = loaded
                }
            }
            .task(id: "\(query)-\(page)-\(scope.rawValue)") {
                guard activeGrid else { return }
                await loadPage()
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button(query.mode == nil ? "✓ Default" : "Default") { query.mode = nil; page = 1; catalog = [] }
                    ForEach(DiscoverMode.allCases, id: \.self) { mode in
                        Button(query.mode == mode ? "✓ \(mode.rawValue)" : mode.rawValue) {
                            query.mode = mode; page = 1; catalog = []
                        }
                    }
                } label: {
                    Label(query.mode?.rawValue ?? "Sort", systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(.bordered).controlSize(.small)

                Menu {
                    ForEach(Availability.allCases) { opt in
                        Button(scope == opt ? "✓ \(opt.rawValue)" : opt.rawValue) { scope = opt }
                    }
                } label: {
                    Label(scope == .all ? "Availability" : scope.rawValue, systemImage: "books.vertical")
                }
                .buttonStyle(.bordered).controlSize(.small)

                Button { showingFilters = true } label: {
                    let count = query.filters.count
                    Label(count == 0 ? "Filters" : "Filters (\(count))", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered).controlSize(.small)

                if activeGrid {
                    Button("Clear") {
                        searchText = ""
                        query = DiscoverQuery(filters: DiscoverFilters())
                        scope = .all
                        catalog = []
                        page = 1
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 8)
        }
    }

    private var shelfLanding: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if shelves.isEmpty {
                    ProgressView("Loading Discover…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                } else {
                    ForEach(DiscoverShelf.allCases, id: \.self) { shelf in
                        if let items = shelves[shelf], !items.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(shelf.title(for: season)).font(.title3.bold())
                                    Spacer()
                                    Button("See All") {
                                        query = shelf.query(for: season)
                                        page = 1
                                        catalog = []
                                    }
                                    .font(.subheadline.weight(.medium))
                                }
                                .padding(.horizontal, Layout.inset)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(alignment: .top, spacing: Layout.gutter) {
                                        ForEach(items) { media in
                                            Button { openMedia(media) } label: {
                                                GoDiscoverPoster(media: media, owned: lookup.match(media) != nil)
                                                    .frame(width: 128)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, Layout.inset)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
    }

    private var gridResults: some View {
        let local = localMatches
        let remote = remoteMatches
        return ScrollView {
            if local.isEmpty && remote.isEmpty && !loading && !failed {
                ContentUnavailableView("No matches", systemImage: "magnifyingglass", description: Text("Try another title or filter."))
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: Layout.posterColumns, spacing: 18) {
                    ForEach(local) { item in
                        NavigationLink(value: PlexDestination(item: item)) {
                            GoLibraryCard(plex: plex, item: item, isFavorite: false)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(remote) { media in
                        Button { openMedia(media) } label: {
                            GoDiscoverPoster(media: media, owned: lookup.match(media) != nil)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if more && !loading && media.id == remote.last?.id {
                                more = false
                                page += 1
                            }
                        }
                    }
                }
                .padding(Layout.inset)
                if loading { ProgressView().padding() }
                if failed {
                    Button("Retry") { Task { await loadPage() } }.miruActions().padding()
                }
            }
        }
    }

    private func openMedia(_ media: AniListDetail) {
        if let local = lookup.match(media), local.type == "movie" {
            path.append(PlexDestination(item: local))
        } else {
            selectedAni = media
        }
    }

    private func loadPage() async {
        loading = true
        failed = false
        defer { loading = false }
        do {
            if page == 1 && !query.term.isEmpty {
                try await Task.sleep(for: .milliseconds(250))
            }
            try Task.checkCancellation()
            let response = try await AniList.discover(query, page: page)
            try Task.checkCancellation()
            if page == 1 { catalog = [] }
            var seen = Set(catalog.map(\.id))
            let newItems = response.media.filter { seen.insert($0.id).inserted }
            catalog += newItems
            more = response.pageInfo.hasNextPage && !newItems.isEmpty
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct GoFilterSheet: View {
    @Binding var query: DiscoverQuery
    let options: DiscoverOptions?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let genres = options?.genres, !genres.isEmpty {
                    Section("Genres") {
                        ForEach(genres, id: \.self) { genre in
                            Toggle(genre, isOn: Binding(
                                get: { query.filters.genres.contains(genre) },
                                set: { on in
                                    if on { query.filters.genres.insert(genre) } else { query.filters.genres.remove(genre) }
                                }
                            ))
                        }
                    }
                }
                Section("Format") {
                    ForEach(["TV", "TV_SHORT", "MOVIE", "SPECIAL", "OVA", "ONA"], id: \.self) { code in
                        Toggle(code.replacingOccurrences(of: "_", with: " ").capitalized, isOn: Binding(
                            get: { query.filters.formats.contains(code) },
                            set: { on in
                                if on { query.filters.formats.insert(code) } else { query.filters.formats.remove(code) }
                            }
                        ))
                    }
                }
                Section("Status") {
                    let pairs = [("RELEASING", "Airing"), ("NEXT_SEASON", "Next Season"), ("NOT_YET_RELEASED", "Upcoming"), ("FINISHED", "Finished")]
                    ForEach(pairs, id: \.0) { code, label in
                        Toggle(label, isOn: Binding(
                            get: { query.filters.statuses.contains(code) },
                            set: { on in
                                if on { query.filters.statuses.insert(code) } else { query.filters.statuses.remove(code) }
                            }
                        ))
                    }
                }
                Section {
                    Button("Clear all filters", role: .destructive) {
                        query.filters = DiscoverFilters()
                    }
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        }
    }
}

struct DiscoveryDetailView: View {
    let media: AniListDetail
    let plex: Plex
    let machine: String
    let token: String?
    let libraryItems: [Plex.Item]
    let openLocal: (Plex.Item, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var detail: AniListDetail?
    @State private var status: AniListStatus?
    @State private var entryID: Int?
    @State private var saving = false
    @State private var saveError = false
    @State private var playingTrailer: PresentedTrailer?
    @State private var showingTrailerFallback = false
    @State private var notice = ""
    @State private var landing: SeasonLanding?
    @State private var checkedLocal = false

    private var item: AniListDetail { detail ?? media }
    private var showID: String { "anilist-\(media.id)" }
    private var season: Int {
        for t in [media.title.english, media.title.romaji].compactMap({ $0 }) {
            if let n = SeasonLanding.titleParts(t).number, n > 0 { return n }
        }
        return 1
    }

    @ViewBuilder private var detailActions: some View {
        if let token {
            Menu {
                if status != nil {
                    Button("None", role: .destructive) {
                        guard !saving else { return }
                        saving = true; saveError = false
                        Task {
                            defer { saving = false }
                            do {
                                if let entryID { try await AniList.deleteEntry(id: entryID, token: token) }
                                status = nil
                                entryID = nil
                            } catch { saveError = true }
                        }
                    }
                    Divider()
                }
                ForEach(AniListStatus.allCases, id: \.rawValue) { option in
                    Button(status == option ? "✓ \(option.label)" : option.label) {
                        guard !saving else { return }
                        saving = true; saveError = false
                        Task {
                            defer { saving = false }
                            do {
                                let saved = try await AniList.updateProgress(mediaID: media.id, progress: 0, status: option, token: token)
                                status = saved.status.flatMap(AniListStatus.init(rawValue:)) ?? option
                                if let id = saved.id { entryID = id }
                            } catch { saveError = true }
                        }
                    }
                }
            } label: {
                Label(saving ? "Saving…" : (status?.label ?? "Add to list"), systemImage: status != nil ? "checkmark.circle.fill" : "bookmark")
                    .fontWeight(.semibold)
            }
            .primaryAction()

            .disabled(saving)
        }
        if item.trailerURL != nil {
            Button("Watch trailer", systemImage: "play.rectangle") {
                if item.trailer?.site?.lowercased() == "youtube",
                   let presented = PresentedTrailer(title: item.displayName, trailer: item.trailer) {
                    playingTrailer = presented
                } else if let trailer = item.trailer {
                    openExternalTrailer(trailer) { showingTrailerFallback = true }
                }
            }
            .miruActions()
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    Artwork(url: item.coverImage?.large)
                        .frame(width: 96, height: 144)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.displayName).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                        Text([item.formatLabel, item.episodes.map { "\($0) eps" }, item.averageScore.map { "\($0)%" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text(item.releaseLabel)
                            .font(.caption).foregroundStyle(.secondary)
                        if let statusLabel = item.statusLabel {
                            Text(statusLabel)
                                .font(.caption2.bold())
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.primary.opacity(0.12), in: Capsule())
                        }
                        if let local = landing {
                            Button("Open in Plex", systemImage: "play.fill") {
                                openLocal(local.show, local.season)
                            }
                            .primaryAction()
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, Layout.inset)
                .padding(.top, 108)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if let banner = item.bannerImage {
                        GeometryReader { geo in
                            let pull = max(0, geo.frame(in: .global).minY)
                            Artwork(url: banner)
                                .saturation(landing == nil ? 0 : 1)
                                .overlay {
                                    LinearGradient(colors: [Color.miruSurface.opacity(0.38), Color.miruSurface.opacity(0.88), Color.miruSurface],
                                                   startPoint: .top, endPoint: .bottom)
                                }
                                .frame(width: geo.size.width, height: geo.size.height + pull)
                                .offset(y: -pull)
                        }
                    }
                }
                .padding(.horizontal, -Layout.inset)

                if token != nil || item.trailerURL != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { detailActions }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 10) { detailActions }
                    }
                }
                if saveError { Text("Couldn’t update AniList.").font(.caption).foregroundStyle(.orange) }
                if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.primary) }

                if !item.cleanDescription.isEmpty {
                    GoSynopsis(text: item.cleanDescription)
                } else if detail == nil {
                    ProgressView()
                }

                if let count = item.episodes, count > 0, ["TV", "TV_SHORT", "ONA", "OVA", "SPECIAL"].contains(item.format ?? "") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Episodes").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 10) {
                                ForEach(1...count, id: \.self) { num in
                                    let next = item.nextAiringEpisode?.episode
                                    let upcoming = item.status == "NOT_YET_RELEASED" || (next.map { num >= $0 } ?? false)
                                    VStack(spacing: 4) {
                                        Text("E\(num)").font(.headline)
                                        Text(upcoming ? "Upcoming" : "Aired")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 96, height: 64)
                                    .background(.primary.opacity(upcoming ? 0.05 : 0.10), in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                        .contentMargins(.horizontal, Layout.inset, for: .scrollContent)
                        .padding(.horizontal, -Layout.inset)
                    }
                }
                GoDiscussions(mediaID: item.id).id(item.id)
            }
            .padding(.horizontal, Layout.inset)
            .padding(.bottom, 24)
        }
        .background(Color.miruSurface.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackground(Color.clear, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        .fullScreenCover(item: $playingTrailer) { presented in
            TrailerPlayerView(
                title: presented.title,
                trailer: presented.trailer,
                onDismiss: { playingTrailer = nil },
                onFallback: {
                    playingTrailer = nil
                    openExternalTrailer(presented.trailer) { showingTrailerFallback = true }
                }
            )
        }
        .sheet(isPresented: $showingTrailerFallback) {
            if let trailer = item.trailer {
                TrailerFallbackSheet(title: item.displayName, trailer: trailer)
            }
        }
        .task {
            if !checkedLocal {
                checkedLocal = true
                landing = SeasonLanding.match(media, library: libraryItems)
            }
            if let cached = ImageCache.shared.cachedAniDetail(for: media.id) { detail = cached }
            else if let loaded = try? await AniList.mediaDetails(id: media.id) {
                ImageCache.shared.storeAniDetail(loaded, for: media.id)
                detail = loaded
            }
            if let token, let match = try? await AniList.match("", id: media.id, token: token).first {
                status = match.mediaListEntry?.status.flatMap(AniListStatus.init(rawValue:))
                entryID = match.mediaListEntry?.id
            }
        }
    }
}
