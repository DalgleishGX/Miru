import SwiftUI
import AVFoundation

@MainActor private final class ThemePlayer {
    private var player: AVPlayer?
    private var activeURL: URL?
    private var statusObserver: NSKeyValueObservation?
    private var endTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private let targetVolume: Float = 0.28

    func play(url: URL?) {
        guard let url else { stop(); return }
        if activeURL == url, player != nil { return }
        stop()
        activeURL = url
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        self.player = player

        let expected = url
        endTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: item) {
                guard !Task.isCancelled, let self, self.activeURL == expected, let current = self.player else { break }
                _ = await current.seek(to: .zero)
                guard !Task.isCancelled, self.activeURL == expected else { break }
                current.play()
            }
        }
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor [weak self] in
                guard let self, self.activeURL == expected, let current = self.player else { return }
                switch status {
                case .readyToPlay:
                    current.play()
                    self.fadeIn(expected: expected)
                case .failed:
                    self.stop()
                default:
                    break
                }
            }
        }
    }

    private func fadeIn(expected: URL) {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            let steps = 12
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, self.activeURL == expected, let current = self.player else { return }
                current.volume = self.targetVolume * (Float(step) / Float(steps))
            }
        }
    }

    func stop() {
        fadeTask?.cancel()
        fadeTask = nil
        endTask?.cancel()
        endTask = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        activeURL = nil
    }
}



struct SeriesDetailView: View {
    let plex: Plex
    let machine: String
    let token: String?
    @State var show: Plex.Item
    var initialPlayID: String? = nil
    var initialSeason: Int? = nil
    let libraryItems: [Plex.Item]

    @Environment(Favourites.self) private var favourites
    @AppStorage(AppDefaults.themeMusicKey) private var themeEnabled = true
    @Environment(\.scenePhase) private var phase
    @State private var themePlayer = ThemePlayer()
    @State private var episodes: [Plex.Item] = []
    @State private var season = 1
    @State private var loading = true
    @State private var playingItem: Plex.Item?
    @State private var trackItem: Plex.Item?
    @State private var cast: [CastMember] = []
    @State private var order: [RelatedTitle] = []
    @State private var matchedAniID: Int?
    @State private var aniDetail: AniListDetail?
    @State private var aniEntry: Anime.Entry?
    @State private var aniTotalEpisodes: Int?
    @State private var scoreFormat: AniList.ScoreFormat = .point10
    @State private var aniBusy = false
    @State private var aniError = ""
    @State private var plexTrailer: Plex.Item?
    @State private var playingTrailer: PresentedTrailer?
    @State private var showingTrailerFallback = false
    @State private var showingArtworkPicker = false
    @State private var showingMatchPicker = false
    @State private var showingInfo = false
    @State private var selectedCharacter: CastMember?
    @State private var backdrop: PlatformImage?
    @State private var refresh = 0
    @State private var didAutoOpen = false
    @AppStorage(AppDefaults.missingEpisodesKey) private var showMissing = true

    private var movie: Bool { show.type == "movie" }
    private var seasons: [Int] {
        let found = Set(episodes.map { $0.parentIndex ?? 0 })
        return found.sorted { a, b in
            if a == 0 { return false }
            if b == 0 { return true }
            return a < b
        }
    }
    private var seasonEpisodes: [Plex.Item] {
        episodes.filter { ($0.parentIndex ?? 0) == season }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }
    private var continueTarget: Plex.Item? {
        movie ? show : (Plex.Item.continueEpisode(in: seasonEpisodes) ?? seasonEpisodes.first)
    }

    private func seasonName(_ n: Int) -> String { n == 0 ? "Specials" : "Season \(n)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                actionBar
                if !aniError.isEmpty {
                    Text(aniError).font(.caption).foregroundStyle(.orange).padding(.horizontal, Layout.inset)
                }
                if let summary = show.summary, !summary.isEmpty {
                    GoSynopsis(text: summary)
                        .padding(.horizontal, Layout.inset)
                }
                if !movie { episodeSection }
                if !cast.isEmpty { castSection }
                if order.count > 1 { relatedSection }
                if let matchedAniID {
                    GoDiscussions(mediaID: matchedAniID)
                        .id(matchedAniID)
                        .padding(.horizontal, Layout.inset)
                }
            }
            .padding(.bottom, 32)
        }
        .background(Color.miruSurface.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackground(Color.clear, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .fullScreenCover(item: $playingItem) { item in
            GoPlayerView(
                plex: plex,
                title: show,
                episodes: movie ? [show] : episodes,
                initialItem: item,
                machine: machine,
                token: token,
                onDismiss: {
                    playingItem = nil
                    Task { await reloadEpisodes() }
                }
            )
        }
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
            if let trailer = aniDetail?.trailer {
                TrailerFallbackSheet(title: show.title, trailer: trailer)
            }
        }
        .sheet(item: $trackItem) { item in
            PlexTrackSettings(plex: plex, item: item)
        }
        .sheet(isPresented: $showingArtworkPicker) {
            GoArtworkPickerSheet(plex: plex, item: show) { updated in show = updated }
        }
        .sheet(isPresented: $showingMatchPicker) {
            GoFixMatchSheet(
                title: movie ? show.title : "\(show.title) · \(seasonName(season))",
                initialQuery: show.title,
                currentID: matchedAniID,
                hasOverride: CastLibrary.manualMatchID(machine: machine, show: show.id, season: season) != nil
            ) { newID in
                Task {
                    await CastLibrary.shared.setManualMatch(newID, machine: machine, show: show.id, season: season)
                    order = []
                    refresh += 1
                }
            }
        }
        .sheet(isPresented: $showingInfo) {
            if let aniDetail {
                GoSeriesInfoSheet(detail: aniDetail, hasTrailer: plexTrailer != nil || aniDetail.trailerURL != nil) {
                    showingInfo = false
                    openTrailer()
                }
            }
        }
        .sheet(item: $selectedCharacter) { member in
            GoCharacterSheet(member: member)
        }
        .task(id: token) {
            guard let token else { return }
            scoreFormat = await AniList.scoreFormat(token: token)
        }
        .task(id: "\(show.id)-\(show.theme ?? "")-\(phase == .active)-\(themeEnabled)-\(playingItem != nil)-\(playingTrailer != nil)") {
            themePlayer.stop()
            guard themeEnabled, !movie, phase == .active, playingItem == nil, playingTrailer == nil else { return }
            let source = show.theme == nil ? try? await plex.details(show) : show
            guard !Task.isCancelled, let source else { return }
            themePlayer.play(url: plex.themeURL(for: source))
        }
        .onDisappear { themePlayer.stop() }
        .task(id: show.id) {
            await loadBackdrop()
            await reloadEpisodes()
            if let extra = try? await plex.trailerExtra(for: show), !Task.isCancelled {
                plexTrailer = extra
            }
            if !didAutoOpen, let initialPlayID {
                didAutoOpen = true
                if let match = episodes.first(where: { $0.id == initialPlayID }) {
                    season = match.parentIndex ?? season
                    playingItem = match
                }
            }
        }
        .task(id: "\(season)-\(refresh)") {
            await loadAniList()
        }
    }

    private var facts: String {
        var values = [String]()
        if let year = show.year { values.append(String(year)) }
        if movie {
            if let duration = show.duration { values.append("\(duration / 60000) min") }
        } else {
            if seasons.count <= 1 { values.append(seasonName(season)) }
            if !seasonEpisodes.isEmpty { values.append("\(seasonEpisodes.count) episodes") }
        }
        if let progress = aniEntry?.progress {
            values.append("AniList \(progress)" + (aniTotalEpisodes.map { "/\($0)" } ?? ""))
        }
        return values.joined(separator: "  ·  ")
    }

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 14) {
            if show.thumb != nil {
                Poster(plex: plex, item: show)
                    .frame(width: 96, height: 144)
                    .shadow(radius: 8)
            }
            VStack(alignment: .leading, spacing: 10) {
                ClearLogoView(plex: plex, item: show, maxHeight: 72)
                    .shadow(color: .black.opacity(0.45), radius: 4)
                    .accessibilityLabel(show.title)
                if !facts.isEmpty {
                    Text(facts)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Layout.inset)
        .padding(.top, 116)
        .frame(maxWidth: .infinity, minHeight: 304, alignment: .bottomLeading)
        .background {
            GeometryReader { geo in
                let pull = max(0, geo.frame(in: .global).minY)
                Color.primary.opacity(0.08)
                    .overlay {
                        if let backdrop {
                            Image(platformImage: backdrop).resizable().scaledToFill()
                        }
                    }
                    .clipped()
                    .overlay {
                        LinearGradient(colors: [Color.miruSurface.opacity(0.08), Color.miruSurface.opacity(0.54),
                                                 Color.miruSurface],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .frame(width: geo.size.width, height: geo.size.height + pull)
                    .offset(y: -pull)
                    .accessibilityHidden(true)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if let target = continueTarget {
                let verb = target.resumeSeconds > 0 ? "Resume" : "Play"
                Button { playingItem = target } label: {
                    Label(movie ? verb : "\(verb) E\(target.episodeNumber)", systemImage: "play.fill")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .primaryAction()
            } else {
                if loading { ProgressView() }
                Spacer()
            }
            FavouriteButton(item: show, aniListID: matchedAniID)
            if plexTrailer != nil || aniDetail?.trailerURL != nil {
                Button(action: openTrailer) {
                    Image(systemName: "play.rectangle").frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Watch trailer")
            }
            Menu {
                if let target = continueTarget {
                    Button("Audio & Subtitles", systemImage: "captions.bubble") { trackItem = target }
                }
                if aniDetail != nil {
                    Button("Series info", systemImage: "info.circle") { showingInfo = true }
                }
                if token != nil, matchedAniID != nil {
                    aniActions
                }
                Divider()
                Button("Edit artwork…", systemImage: "photo.on.rectangle.angled") { showingArtworkPicker = true }
                Button("Fix AniList match…", systemImage: "magnifyingglass") { showingMatchPicker = true }
                if CastLibrary.manualMatchID(machine: machine, show: show.id, season: season) != nil {
                    Divider()
                    Button("Reset match to automatic", systemImage: "arrow.counterclockwise") {
                        Task {
                            await CastLibrary.shared.setManualMatch(nil, machine: machine, show: show.id, season: season)
                            order = []
                            refresh += 1
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 30)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("More actions")
        }
        .tint(Color.primary)
        .padding(.horizontal, Layout.inset)
    }

    @ViewBuilder private var aniActions: some View {
        let currentStatus = AniListStatus(rawValue: aniEntry?.status ?? "")
        Menu {
            Button(currentStatus == nil ? "✓ None" : "None") {
                if let matchedAniID { clearAniStatus(mediaID: matchedAniID) }
            }
            Divider()
            ForEach(AniListStatus.allCases) { st in
                Button(currentStatus == st ? "✓ \(st.label)" : st.label) {
                    if let matchedAniID { updateAniStatus(mediaID: matchedAniID, status: st) }
                }
            }
        } label: {
            Label(currentStatus?.label ?? "Add to List", systemImage: currentStatus == nil ? "plus.circle" : "list.bullet")
        }
        .disabled(token == nil || matchedAniID == nil || aniBusy)
        Menu {
            ForEach(scoreFormat.choices, id: \.raw) { choice in
                Button(choice.label) {
                    if let matchedAniID { updateAniScore(mediaID: matchedAniID, scoreRaw: choice.raw) }
                }
            }
        } label: {
            Label(scoreFormat.format(aniEntry?.score) ?? "Rate", systemImage: (aniEntry?.score ?? 0) > 0 ? "star.fill" : "star")
        }
        .disabled(token == nil || matchedAniID == nil || aniBusy)
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Episodes").font(.title3.bold())
                Spacer()
                if seasons.count > 1 {
                    Menu {
                        ForEach(seasons, id: \.self) { num in
                            Button(season == num ? "✓ \(seasonName(num))" : seasonName(num)) { season = num }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(seasonName(season)).font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change season, " + seasonName(season))
                }
            }
            .padding(.horizontal, Layout.inset)

            if loading {
                ProgressView().padding(.horizontal, Layout.inset)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(seasonEpisodes) { ep in
                            Button { playingItem = ep } label: {
                                GoEpisodeCard(plex: plex, episode: ep)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Audio & Subtitles", systemImage: "captions.bubble") { trackItem = ep }
                            }
                        }
                        if showMissing, let total = aniTotalEpisodes ?? aniDetail?.episodes, total > seasonEpisodes.count, season > 0 {
                            let owned = Set(seasonEpisodes.compactMap(\.index))
                            ForEach((1...total).filter { !owned.contains($0) }, id: \.self) { num in
                                VStack(spacing: 4) {
                                    Text("E\(num)").font(.headline)
                                    Text("Missing").font(.caption2).foregroundStyle(.secondary)
                                }
                                .frame(width: 210, height: 118)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    .padding(.horizontal, Layout.inset)
                }
            }
        }
    }

    private var castSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Characters").font(.title3.bold()).padding(.horizontal, Layout.inset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(cast) { member in
                        Button { selectedCharacter = member } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Artwork(url: member.image?.medium)
                                    .frame(width: 96, height: 128)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(member.name.full ?? "Unknown")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(2)
                                    .frame(width: 96, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Layout.inset)
            }
        }
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Series").font(.title3.bold()).padding(.horizontal, Layout.inset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(order) { rel in
                        VStack(alignment: .leading, spacing: 6) {
                            Artwork(url: rel.media.coverImage?.large)
                                .frame(width: 112, height: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(rel.id == matchedAniID ? Color.primary : .clear, lineWidth: 2))
                            Text(rel.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(2)
                                .frame(width: 112, alignment: .leading)
                            Text(rel.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, Layout.inset)
            }
        }
    }

    private func openTrailer() {
        if let plexTrailer {
            playingItem = plexTrailer
            return
        }
        guard let trailer = aniDetail?.trailer else { return }
        if trailer.site?.lowercased() == "youtube",
           let presented = PresentedTrailer(title: show.title, trailer: trailer) {
            playingTrailer = presented
            return
        }
        openExternalTrailer(trailer) { showingTrailerFallback = true }
    }

    private func loadBackdrop() async {
        guard let art = show.art else { return }
        if let cached = plex.cachedPoster(art, wide: true), let loaded = PlatformImage(data: cached) {
            backdrop = loaded
            return
        }
        if let data = try? await plex.poster(art, wide: true), !Task.isCancelled {
            backdrop = PlatformImage(data: data)
        }
    }

    private func reloadEpisodes() async {
        guard !movie else { loading = false; return }
        loading = true
        defer { loading = false }
        if let eps = try? await plex.playbackItems(show), !Task.isCancelled {
            episodes = eps
            if let initialSeason, seasons.contains(initialSeason) { season = initialSeason }
            else if !seasons.contains(season) { season = seasons.first ?? 1 }
        }
    }

    private func loadAniList() async {
        if let result = try? await CastLibrary.shared.cast(show: show, season: season, episodes: seasonEpisodes, machine: machine),
           !Task.isCancelled {
            cast = result
        }
        guard let id = await CastLibrary.shared.matchedID(machine: machine, show: show.id, season: season) else { return }
        matchedAniID = id
        favourites.recordMatch(plexID: show.id, aniListID: id)
        let rel = await CastLibrary.shared.related(id)
        if !Task.isCancelled { order = rel.order }
        if let cached = ImageCache.shared.cachedAniDetail(for: id) {
            aniDetail = cached
        } else if let loaded = try? await AniList.mediaDetails(id: id), !Task.isCancelled {
            ImageCache.shared.storeAniDetail(loaded, for: id)
            aniDetail = loaded
        }
        if let token, let match = try? await AniList.match("", id: id, token: token).first, !Task.isCancelled {
            aniEntry = match.mediaListEntry
            aniTotalEpisodes = match.episodes
        }
    }

    private func updateAniStatus(mediaID: Int, status: AniListStatus) {
        guard let token else { return }
        aniBusy = true; aniError = ""
        let count = status == .completed ? (aniTotalEpisodes ?? aniEntry?.progress ?? 0) : (aniEntry?.progress ?? 0)
        Task {
            defer { aniBusy = false }
            do { aniEntry = try await AniList.updateProgress(mediaID: mediaID, progress: count, status: status, token: token) }
            catch { aniError = "Couldn’t update AniList status." }
        }
    }

    private func clearAniStatus(mediaID: Int) {
        guard let token, let entryID = aniEntry?.id else { aniEntry = nil; return }
        aniBusy = true; aniError = ""
        Task {
            defer { aniBusy = false }
            do { try await AniList.deleteEntry(id: entryID, token: token); aniEntry = nil }
            catch { aniError = "Couldn’t remove from AniList." }
        }
    }

    private func updateAniScore(mediaID: Int, scoreRaw: Int) {
        guard let token else { return }
        aniBusy = true; aniError = ""
        Task {
            defer { aniBusy = false }
            do { aniEntry = try await AniList.updateScore(mediaID: mediaID, scoreRaw: scoreRaw, token: token) }
            catch { aniError = "Couldn’t update AniList score." }
        }
    }
}

private struct GoEpisodeCard: View {
    let plex: Plex
    let episode: Plex.Item
    @State private var thumb: PlatformImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.primary.opacity(0.08)
                    .overlay {
                        if let thumb { Image(platformImage: thumb).resizable().scaledToFill() }
                        else { Image(systemName: "play.rectangle").foregroundStyle(.secondary) }
                    }
                if let frac = episode.progressFraction, frac > 0 {
                    ProgressView(value: frac).tint(.white).padding(6).background(.black.opacity(0.55))
                }
            }
            .frame(width: 210, height: 118)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) {
                if (episode.viewCount ?? 0) > 0 {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.black, .white)
                        .padding(6)
                }
            }
            Text("E\(episode.episodeNumber) · \(episode.title)")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(width: 210, alignment: .leading)
            if let summary = episode.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(width: 210, alignment: .leading)
            }
        }
        .task(id: episode.thumb ?? episode.id) {
            guard let path = episode.thumb else { return }
            if let cached = plex.cachedPoster(path, wide: true), let img = PlatformImage(data: cached) {
                thumb = img; return
            }
            if let data = try? await plex.poster(path, wide: true), !Task.isCancelled {
                thumb = PlatformImage(data: data)
            }
        }
    }
}

private struct GoCharacterSheet: View {
    let member: CastMember
    @Environment(\.dismiss) private var dismiss
    @State private var profile: CharacterProfile?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        Artwork(url: profile?.image?.large ?? member.image?.medium)
                            .frame(width: 110, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(member.name.full ?? "Unknown").font(.title3.bold())
                            if let native = member.name.native { Text(native).foregroundStyle(.secondary) }
                            if let role = member.role { Text(role.capitalized).font(.caption).foregroundStyle(.primary) }
                            if let age = profile?.age { Text("Age: \(age)").font(.caption).foregroundStyle(.secondary) }
                            if let dob = profile?.dateOfBirth?.display { Text("Birthday: \(dob)").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if let bio = profile?.biography, !bio.isEmpty {
                        Text(bio).font(.body)
                    } else if profile == nil {
                        ProgressView()
                    }
                    if !member.actors.isEmpty {
                        Text("Voice Actors").font(.headline)
                        ForEach(member.actors) { va in
                            HStack(spacing: 10) {
                                Artwork(url: va.image?.medium)
                                    .frame(width: 44, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading) {
                                    Text(va.name.full ?? "Unknown").font(.subheadline.weight(.medium))
                                    if let lang = va.languageV2 { Text(lang).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
                .padding(Layout.inset)
            }
            .navigationTitle(member.name.full ?? "Character")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .task { profile = try? await AniList.profile(member.id) }
        }
    }
}

private struct GoSeriesInfoSheet: View {
    let detail: AniListDetail
    let hasTrailer: Bool
    let onPlayTrailer: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(detail.displayName).font(.title2.bold())
                    if let native = detail.title.native { Text(native).foregroundStyle(.secondary) }
                    if hasTrailer {
                        Button("Watch trailer", systemImage: "play.rectangle", action: onPlayTrailer).primaryAction()
                    }
                    if let genres = detail.genres, !genres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(genres, id: \.self) { g in
                                    Text(g).font(.caption.weight(.medium))
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(.primary.opacity(0.1), in: Capsule())
                                }
                            }
                        }
                    }
                    if !detail.cleanDescription.isEmpty {
                        Text(detail.cleanDescription).font(.body)
                    }
                }
                .padding(Layout.inset)
            }
            .navigationTitle("Series Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        }
    }
}

struct GoDiscussions: View {
    let mediaID: Int
    @State private var selected: AniListThread?

    var body: some View {
        DiscussionFeed(title: "Discussions", load: { try await AniList.threads(mediaID: mediaID, page: $0) }) { thread in
            Button { selected = thread } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(thread.title ?? "Discussion")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(thread.replyCount ?? 0) replies").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .padding(12)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain)
        }
        .sheet(item: $selected) { GoThreadSheet(thread: $0) }
    }
}

private struct DiscussionFeed<Entry: Decodable & Identifiable, Row: View>: View {
    let title: String
    let load: (Int) async throws -> AniList.DiscussionPage<Entry>
    @ViewBuilder let row: (Entry) -> Row
    @State private var entries: [Entry] = []
    @State private var next = 1
    @State private var more = false
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if !entries.isEmpty || failed {
                Text(title).font(.title3.bold())
                ForEach(entries) { row($0) }
            }
            if busy { ProgressView() }
            else if more || failed {
                Button(failed ? "Retry \(title.lowercased())" : "More \(title.lowercased())") {
                    Task { await fetch() }
                }.miruActions()
            }
        }
        .task { if next == 1 { await fetch() } }
    }

    private func fetch() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await load(next)
            try Task.checkCancellation()
            var seen = Set(entries.map(\.id))
            entries += result.entries.filter { seen.insert($0.id).inserted }
            next += 1
            more = result.pageInfo.hasNextPage
            failed = false
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct GoThreadSheet: View {
    let thread: AniListThread
    @Environment(\.dismiss) private var dismiss

    private func content(_ blocks: [ThreadContentBlock]) -> some View {
        ForEach(blocks) { block in
            switch block.kind {
            case .text(let text):
                Text(verbatim: text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            case .image(let url):
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                    else if phase.error != nil { Link("Open image", destination: url) }
                    else { ProgressView() }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(thread.title ?? "Discussion").font(.title3.bold())
                    content(thread.contentBlocks)
                    if let url = thread.siteUrl { Link("View on AniList", destination: url) }
                    DiscussionFeed(title: "Replies", load: { try await AniList.threadComments(threadID: thread.id, page: $0) }) { reply in
                        Divider()
                        Text(reply.user?.name ?? "Anonymous").font(.subheadline.bold())
                        content(reply.contentBlocks)
                    }
                }.padding(Layout.inset)
            }
            .navigationTitle("Discussion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        }
    }
}

private struct GoArtworkPickerSheet: View {
    let plex: Plex
    let item: Plex.Item
    let onUpdated: (Plex.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Plex.ArtworkKind = .art
    @State private var options: [Plex.ArtworkOption] = []
    @State private var loading = true
    @State private var error = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Kind", selection: $kind) {
                    ForEach(Plex.ArtworkKind.allCases) { k in Text(k.label).tag(k) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Layout.inset)
                if loading {
                    ProgressView().frame(maxHeight: .infinity)
                } else if !error.isEmpty {
                    Text(error).foregroundStyle(.orange).padding()
                } else {
                    ScrollView {
                        let cols = kind == .poster ? Layout.posterColumns : Layout.wideColumns
                        LazyVGrid(columns: cols, spacing: 12) {
                            ForEach(options) { opt in
                                Button { apply(opt) } label: {
                                    GoArtworkThumb(plex: plex, option: opt, wide: kind != .poster)
                                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(opt.selected == true ? Color.primary : .clear, lineWidth: 3))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(Layout.inset)
                    }
                }
            }
            .navigationTitle("Edit Artwork")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .task(id: kind) {
                loading = true; error = ""
                do { options = try await plex.artworkOptions(kind, for: item) }
                catch { self.error = "Couldn’t load artwork options." }
                loading = false
            }
        }
    }

    private func apply(_ opt: Plex.ArtworkOption) {
        Task {
            do {
                try await plex.selectArtwork(kind, option: opt, for: item)
                if let refreshed = try? await plex.details(item) {
                    ImageCache.shared.storeLogoPath(refreshed.clearLogo, for: item.id)
                    onUpdated(refreshed)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct GoArtworkThumb: View {
    let plex: Plex
    let option: Plex.ArtworkOption
    let wide: Bool
    @State private var image: PlatformImage?
    var body: some View {
        Color.primary.opacity(0.08)
            .aspectRatio(wide ? 16.0 / 9.0 : 2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image { Image(platformImage: image).resizable().scaledToFill() }
                else { ProgressView().controlSize(.small) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task(id: option.id) {
                guard let path = option.thumb ?? option.selectionKey else { return }
                if let data = try? await plex.artworkPreview(path, wide: wide), !Task.isCancelled {
                    image = PlatformImage(data: data)
                }
            }
    }
}

private struct GoFixMatchSheet: View {
    let title: String
    let initialQuery: String
    let currentID: Int?
    let hasOverride: Bool
    let onSelect: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SeasonCandidate] = []
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if hasOverride {
                    Button("Reset to automatic match", systemImage: "arrow.counterclockwise", role: .destructive) {
                        onSelect(nil); dismiss()
                    }
                }
                if loading { ProgressView() }
                ForEach(results, id: \.id) { c in
                    Button { onSelect(c.id); dismiss() } label: {
                        HStack(spacing: 12) {
                            Artwork(url: c.coverImage?.large)
                                .frame(width: 44, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(c.title.english ?? c.title.romaji ?? "Untitled").font(.subheadline.weight(.semibold))
                                Text([c.format, c.startDate?.year.map(String.init), c.episodes.map { "\($0) eps" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if c.id == currentID {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search AniList title")
            .onSubmit(of: .search) { Task { await runSearch() } }
            .navigationTitle("Fix Match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .task {
                if query.isEmpty { query = initialQuery; await runSearch() }
            }
        }
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        loading = true
        defer { loading = false }
        results = (try? await AniList.candidates(term)) ?? []
    }
}
