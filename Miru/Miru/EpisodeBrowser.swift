import SwiftUI
import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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

struct EpisodeBrowser: View {
    let plex: Plex
    let show: Plex.Item
    let machine:String
    let token:String?
    let landing:SeasonLanding?
    let openRelated:(Plex.Item)->Void
    @State private var order:[RelatedTitle] = []
    @State private var incomplete = false
    @State private var destination:Plex.Item?
    let allEpisodes:[Plex.Item]
    @State private var detail:RelatedTitle?
    let dismiss:()->Void
    let seasons: [Int]
    let episodes: [Plex.Item]
    @Binding var season: Int
    @Binding var lastEpisode: String?
    var onShowUpdated: ((Plex.Item) -> Void)? = nil
    var onEpisodeUpdated: ((Plex.Item) -> Void)? = nil
    let play: (Plex.Item, Double?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Favourites.self) private var favourites
    @State private var pagePosition=ScrollPosition(edge:.top)
    @FocusState private var focus:String?
    @State private var selectedMember:CastMember?
    @State private var returnFocus:String?
    @State private var cast:[CastMember] = []
    @State private var loading = true
    @State private var unavailable = false
    @State private var refresh = 0
    @State private var remembered:[Int:String] = [:]
    @State private var matchedAniID:Int?
    @State private var aniEntry:Anime.Entry?
    @State private var scoreFormat:AniList.ScoreFormat = .point10
    @State private var aniTotalEpisodes:Int?
    @State private var aniBusy = false
    @State private var aniError = ""
    @State private var backdropImage:PlatformImage?
    @State private var logoImage:PlatformImage?
    @State private var showingArtworkPicker = false
    @State private var showingMatchPicker = false
    @State private var plexTrailer:Plex.Item?
    @State private var threads:[AniListThread] = []
    @State private var threadsLoading = false
    @State private var selectedThread:AniListThread?
    @State private var aniDetail:AniListDetail?
    @State private var detailLoading = true
    @State private var showingInfo = false
    @State private var showingTrailerFallback = false
    @State private var playingTrailer:PresentedTrailer?
    @AppStorage(AppDefaults.missingEpisodesKey) private var showMissingEpisodes = true
    @AppStorage(AppDefaults.themeMusicKey) private var themeMusicEnabled = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var themePlayer = ThemePlayer()
    @State private var serverEpisodes:Set<Int> = []
    private struct EpisodeSlot:Identifiable {
        enum Kind {
            case local(Plex.Item)
            case missing(number:Int)
            case upcoming(number:Int,airDate:Date?)
        }
        let id:String
        let number:Int
        let kind:Kind
    }
    private func displayEpisode(_ release:Int) -> Int {
        let offset = episodes.compactMap(\.seasonOffset).first ?? 0
        return release > offset ? release-offset : release
    }
    private var discoverySeason:AniListDetail? { landing?.season == season ? landing?.media : nil }
    private var includeMissing:Bool { showMissingEpisodes || discoverySeason != nil }
    private var episodeSlots:[EpisodeSlot] {
        var slots = episodes.map { EpisodeSlot(id:$0.id,number:$0.index ?? 0,kind:.local($0)) }
        guard includeMissing, !movie, season > 0 else { return slots }
        let detail=aniDetail ?? discoverySeason
        let inventory=SeasonInventory(local:episodes,listed:serverEpisodes,media:detail,fromDiscover:discoverySeason != nil)
        for num in inventory.missing {
            slots.append(EpisodeSlot(id:"missing-\(season)-\(num)",number:num,kind:.missing(number:num)))
        }
        for num in inventory.upcoming {
            let next=detail?.nextAiringEpisode
            let date=next?.episode==num ? next?.airingAt.map { Date(timeIntervalSince1970:TimeInterval($0)) } : nil
            slots.append(EpisodeSlot(id:"upcoming-\(season)-\(num)",number:num+inventory.offset,kind:.upcoming(number:num,airDate:date)))
        }
        return slots.sorted { ($0.number,$0.id) < ($1.number,$1.id) }
    }
    private var movie:Bool { show.type == "movie" }
    private var current:Plex.Item? { episodes.first { $0.id == lastEpisode } ?? episodes.first }
    private func name(_ value:Int) -> String { value == 0 ? "Specials" : "Season \(value)" }

    private var progressLabel:String? {
        guard let entry = aniEntry else { return nil }
        let count = entry.progress ?? 0
        let total = aniTotalEpisodes.map { " / \($0)" } ?? ""
        let status = AniListStatus(rawValue:entry.status ?? "")?.label ?? "Tracked"
        return "\(status) · \(count)\(total)"
    }

    var body: some View {
        ZStack {
            backdrop
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment:.leading,spacing:Layout.tv ? 26 : 16) {
                        overview
                            .miruFocusSection()
                        if movie {
                            Text("Movie").font(.title2.bold())
                            episodeRow(width:geometry.size.width)
                                .miruFocusSection()
                        } else {
                            HStack(alignment:.center,spacing:Layout.tv ? 22 : 14) {
                                Text("Episodes").font(.title2.bold())
                                Spacer(minLength:0)
                                if seasons.count > 1 {
                                    Menu {
                                        ForEach(seasons,id:\.self) { number in
                                            Button(number == season ? "✓ " + name(number) : name(number)) { choose(number) }
                                        }
                                    } label: {
                                        HStack(spacing:Layout.tv ? 10 : 6) {
                                            Text(name(season))
                                                .font(Layout.tv ? .system(size:27,weight:.semibold) : .subheadline.weight(.semibold))
                                            Image(systemName:"chevron.down")
                                                .font(Layout.tv ? .system(size:20,weight:.bold) : .caption.bold())
                                        }
                                        #if os(tvOS)
                                        .foregroundStyle(focus == "seasons" ? Color.black : Color.white.opacity(0.92))
                                        .padding(.horizontal,18)
                                        .padding(.vertical,10)
                                        .background(focus == "seasons" ? Color.white : Color.clear,in:RoundedRectangle(cornerRadius:12))
                                        .contentShape(Rectangle())
                                        #endif
                                    }
                                    .fixedSize()
                                    .artworkButton()
                                    .focused($focus,equals:"seasons")
                                    .accessibilityLabel("Change season, " + name(season))
                                }
                            }
                            .miruFocusSection()
                            episodeRow(width:geometry.size.width)
                                .miruFocusSection()
                            if let slot = episodeSlots.first(where:{ $0.id == focus }) {
                                switch slot.kind {
                                case .local(let ep):
                                    Text(ep.episodeSummary ?? ep.episodeLabel)
                                        .foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                                        .font(Layout.tv ? .system(size:28) : .body)
                                case .missing(let num):
                                    Text("Episode \(displayEpisode(num)) is not in your Plex library.")
                                        .foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                                        .font(Layout.tv ? .system(size:28) : .body)
                                case .upcoming(let num, let airDate):
                                    if let airDate {
                                        Text("Episode \(num) airs \(airDate.formatted(date:.abbreviated,time:.shortened)).")
                                            .foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                                            .font(Layout.tv ? .system(size:28) : .body)
                                    } else {
                                        Text("Episode \(num) hasn’t aired yet.")
                                            .foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                                            .font(Layout.tv ? .system(size:28) : .body)
                                    }
                                }
                            } else if let current {
                                Text(current.episodeSummary ?? current.episodeLabel)
                                    .foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                                    .font(Layout.tv ? .system(size:28) : .body)
                            }
                        }
                        CharacterRail(focus:$focus,returnFocus:$returnFocus,cast:cast,loading:loading,unavailable:unavailable,refresh:$refresh,selectedMember:$selectedMember)
                        if order.count > 1 || incomplete {
                            SeriesRail(focus:$focus,returnFocus:$returnFocus,entries:order) { detail = $0 }
                            if incomplete {
                                Button("Incomplete series · Retry") { refresh += 1 }.miruActions()
                            }
                        }
                        if threadsLoading || !threads.isEmpty {
                            DiscussionRail(focus:$focus,returnFocus:$returnFocus,threads:threads,threadsLoading:threadsLoading,selectedThread:$selectedThread)
                        }
                    }
                    .environment(\.seriesRowInset,Layout.inset + geometry.safeAreaInsets.leading)
                    .padding(Layout.inset).padding(.bottom,Layout.tv ? 24 : 16)
                    .frame(maxWidth:.infinity,alignment:.leading)
                }
                .scrollPosition($pagePosition)
                .scrollClipDisabled()
                .onAppear { focus = current?.id ?? episodeSlots.first?.id }
                .onChange(of:focus) { previous, id in
                    if let id, episodes.contains(where:{$0.id == id}) { lastEpisode = id }
                    #if os(tvOS)
                    let overviewControls: Set<String> = ["anilist-status", "anilist-score", "star", "trailer", "edit", "info"]
                    if previous == "seasons", let id, overviewControls.contains(id) {
                        let target = (token != nil && matchedAniID != nil && !aniBusy) ? "anilist-status" : "star"
                        if id != target {
                            focus = target
                            return
                        }
                    }
                    if let id, id=="seasons" || episodeSlots.contains(where:{$0.id==id}) {
                        guard previous != "seasons", !episodeSlots.contains(where:{$0.id==previous}) else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.4)) { pagePosition.scrollTo(edge:.top) }
                    }
                    #endif
                }
                #if os(macOS)
                .onKeyPress(keys:[.upArrow,.downArrow,.leftArrow,.rightArrow]) { key in
                    move(key.key)
                }
                #endif
            }
        }
        .sheet(isPresented:$showingArtworkPicker,onDismiss:{ focus = returnFocus }) {
            ArtworkPickerSheet(plex:plex,item:show) { updated in
                onShowUpdated?(updated)
            }
            #if os(tvOS)
            .presentationSizing(.fitted)
            #endif
        }
        .sheet(isPresented:$showingMatchPicker,onDismiss:{ focus = returnFocus }) {
            FixAniListMatchSheet(
                title:movie ? show.title : "\(show.title) · \(name(season))",
                initialQuery:show.title,
                currentID:matchedAniID,
                hasOverride:CastLibrary.manualMatchID(machine:machine,show:show.id,season:season) != nil,
                onSelect:{ newID in
                    Task {
                        await CastLibrary.shared.setManualMatch(newID,machine:machine,show:show.id,season:season)
                        order = []
                        incomplete = false
                        refresh += 1
                    }
                }
            )
            #if os(tvOS)
            .presentationSizing(.fitted)
            #endif
        }
        .sheet(item:$detail,onDismiss:{
            guard let target = destination else { focus = returnFocus; return }
            destination = nil
            if target.type == "episode" {
                choose(target.parentIndex ?? 0)
                lastEpisode = target.id
                focus = target.id
            } else { openRelated(target) }
        }) { item in
            RelatedInfo(item:item,plex:plex,show:show,episodes:allEpisodes,order:order) { destination = $0 }
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .sheet(item:$selectedMember,onDismiss:{ focus = returnFocus }) { member in
            CharacterView(member:member)
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .sheet(item:$selectedThread,onDismiss:{ focus = returnFocus }) { thread in
            ThreadDetailSheet(thread:thread)
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .sheet(isPresented:$showingInfo,onDismiss:{ focus = returnFocus }) {
            if let aniDetail {
                SeriesInfoSheet(
                    detail:aniDetail,
                    hasTrailer:plexTrailer != nil || aniDetail.trailerURL != nil,
                    onPlayTrailer:{
                        showingInfo = false
                        openTrailer()
                    }
                )
                    #if os(tvOS)
                    .presentationSizing(.fitted)
                    #endif
            }
        }
        .sheet(isPresented:$showingTrailerFallback,onDismiss:{ focus = returnFocus }) {
            if let trailer = aniDetail?.trailer {
                TrailerFallbackSheet(title:show.title,trailer:trailer)
                    #if os(tvOS)
                    .presentationSizing(.fitted)
                    #endif
            }
        }
        #if os(tvOS)
        .fullScreenCover(item:$playingTrailer,onDismiss:{ focus = returnFocus }) { presented in
            TrailerPlayerView(title:presented.title,trailer:presented.trailer,
                onDismiss:{ playingTrailer = nil },
                onFallback:{
                    playingTrailer = nil
                    openExternalTrailer(presented.trailer) { showingTrailerFallback = true }
                })
        }
        #else
        .overlay {
            if let presented = playingTrailer {
                TrailerPlayerView(title:presented.title,trailer:presented.trailer,
                    onDismiss:{ playingTrailer = nil },
                    onFallback:{
                        playingTrailer = nil
                        openExternalTrailer(presented.trailer) { showingTrailerFallback = true }
                    })
            }
        }
        #endif
        .task(id:"\(show.id)-\(show.theme ?? "")-\(themeMusicEnabled)-\(scenePhase == .active)-\(playingTrailer != nil)") {
            guard !movie, themeMusicEnabled, scenePhase == .active, playingTrailer == nil, let url = plex.themeURL(for:show) else {
                themePlayer.stop()
                return
            }
            themePlayer.play(url:url)
        }
        .onDisappear {
            themePlayer.stop()
        }
        .task(id:token) {
            guard let token else { return }
            scoreFormat = await AniList.scoreFormat(token:token)
        }
        .task(id:show.id) {
            if let detailed = try? await plex.details(show), !Task.isCancelled {
                ImageCache.shared.storeLogoPath(detailed.clearLogo,for:show.id)
                onShowUpdated?(detailed)
            }
            let cachedTrailer = ImageCache.shared.cachedPlexTrailer(for:show.id)
            if cachedTrailer.found {
                plexTrailer = cachedTrailer.value
            } else if let extra = try? await plex.trailerExtra(for:show), !Task.isCancelled {
                ImageCache.shared.storePlexTrailer(extra,for:show.id)
                plexTrailer = extra
            } else if !Task.isCancelled {
                ImageCache.shared.storePlexTrailer(nil,for:show.id)
            }
        }
        .task(id:show.art ?? "") {
            guard let art = show.art else { backdropImage = nil; return }
            if let cached = plex.cachedPoster(art,wide:true), let loaded = PlatformImage(data:cached) {
                backdropImage = loaded
                return
            }
            if let data = try? await plex.poster(art,wide:true), !Task.isCancelled {
                backdropImage = PlatformImage(data:data)
            }
        }
        .task(id:show.clearLogo ?? "") {
            guard let logo = show.clearLogo else { logoImage = nil; return }
            if let cached = plex.cachedArtworkPreview(logo,wide:true), let loaded = PlatformImage(data:cached) {
                logoImage = loaded
                return
            }
            if let data = try? await plex.artworkPreview(logo,wide:true), !Task.isCancelled {
                logoImage = PlatformImage(data:data)
            }
        }
        .task(id:discoverySeason?.id) {
            guard let media=discoverySeason,ImageCache.shared.cachedAniDetail(for:media.id)==nil,
                  let full=try? await AniList.mediaDetails(id:media.id),!Task.isCancelled else { return }
            ImageCache.shared.storeAniDetail(full,for:media.id)
            aniDetail=full
        }
        .task(id:"\(season)-\(refresh)") {
            loading = true
            cast = []
            unavailable = false
            matchedAniID = nil
            aniEntry = nil
            aniTotalEpisodes = nil
            aniError = ""
            threads = []
            threadsLoading = false
            detailLoading = true
            aniDetail = discoverySeason.map { ImageCache.shared.cachedAniDetail(for:$0.id) ?? $0 }
            do {
                try await Task.sleep(for:.milliseconds(250))
                let result = try await CastLibrary.shared.cast(show:show,season:season,episodes:episodes,machine:machine,preferred:discoverySeason?.id)
                try Task.checkCancellation()
                cast = result
                loading = false
                if let id = await CastLibrary.shared.matchedID(machine:machine,show:show.id,season:season) {
                    matchedAniID = id
                    favourites.recordMatch(plexID:show.id,aniListID:id)
                    if !movie, order.isEmpty || incomplete {
                        let results = await CastLibrary.shared.related(id)
                        try Task.checkCancellation()
                        order = results.order
                        incomplete = !results.missing.isEmpty
                    }
                    if let cachedDetail = ImageCache.shared.cachedAniDetail(for:id) {
                        aniDetail = cachedDetail
                        detailLoading = false
                    } else if let detail = try? await AniList.mediaDetails(id:id), !Task.isCancelled {
                        ImageCache.shared.storeAniDetail(detail,for:id)
                        aniDetail = detail
                        detailLoading = false
                    } else {
                        detailLoading = false
                    }
                    if let token, let media = try? await AniList.match("",id:id,token:token).first, !Task.isCancelled {
                        aniEntry = media.mediaListEntry
                        aniTotalEpisodes = media.episodes
                    }
                    await loadThreads(for:id)
                } else {
                    detailLoading = false
                }
            } catch {
                if !Task.isCancelled { loading = false; detailLoading = false; unavailable = true }
            }
        }
    }

    private var backdrop:some View {
        SeriesBackdrop {
            if let backdropImage {
                GeometryReader { geo in
                    Image(platformImage:backdropImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width:geo.size.width,height:geo.size.height)
                        .clipped()
                }
                .saturation(episodes.isEmpty && !movie ? 0 : 1)
                .opacity(0.42)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration:0.25),value:backdropImage != nil)
    }

    private var overview:some View {
        SeriesOverview {
            Poster(plex:plex,item:show).id(show.thumb ?? show.id)
        } content: {
                HStack(alignment:.top) {
                    if let logoImage {
                        Image(platformImage:logoImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth:Layout.tv ? 680 : 420,maxHeight:Layout.tv ? 130 : 88,alignment:.leading)
                            .shadow(color:.black.opacity(0.7),radius:10)
                            .accessibilityLabel(show.title)
                    } else {
                        Text(show.title).font(.system(size:Layout.tv ? 52 : 32,weight:.bold))
                            .lineLimit(2).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    #if os(macOS)
                    Button("Back",systemImage:"chevron.left",action:dismiss).backShortcut()
                    #endif
                }
                HStack(spacing:14) {
                    if let year = show.year { Text(String(year)) }
                    if movie {
                        if let duration = current?.duration ?? show.duration { Text("\(duration / 60000) min") }
                    } else {
                        Text(name(season))
                        Text("\(discoverySeason?.episodes ?? episodes.count) episodes")
                    }
                    if let progressLabel { Text(progressLabel).foregroundStyle(.white.opacity(0.9)) }
                }.font(Layout.tv ? .system(size:27,weight:.medium) : .headline).foregroundStyle(.secondary)
                if let summary = (discoverySeason != nil && aniDetail?.cleanDescription.isEmpty == false ? aniDetail?.cleanDescription : show.summary), !summary.isEmpty {
                    Text(summary).lineLimit(3).font(Layout.tv ? .system(size:29) : .body)
                        .lineSpacing(3).foregroundStyle(.white.opacity(0.9))
                }
                HStack(spacing:Layout.tv ? 22 : 12) {
                    let currentStatus = AniListStatus(rawValue:aniEntry?.status ?? "")
                    Menu {
                        Button(currentStatus == nil ? "✓ None" : "None") {
                            if let matchedAniID { clearAniStatus(mediaID:matchedAniID) }
                        }
                        Divider()
                        ForEach(AniListStatus.allCases) { status in
                            Button(currentStatus == status ? "✓ " + status.label : status.label) {
                                if let matchedAniID { updateAniStatus(mediaID:matchedAniID,status:status) }
                            }
                        }
                    } label: {
                        Label(currentStatus?.label ?? "Add to List",systemImage:currentStatus == nil ? "plus.circle" : "list.bullet")
                    }
                    .fixedSize()
                    .miruActions()
                    .disabled(token == nil || matchedAniID == nil || aniBusy)
                    .focused($focus,equals:"anilist-status")
                    .accessibilityLabel("AniList status")
                    Menu {
                        ForEach(scoreFormat.choices,id:\.raw) { choice in
                            let selected:Bool = {
                                if choice.raw == 0 { return (aniEntry?.score ?? 0) <= 0 }
                                return scoreFormat.format(aniEntry?.score) == scoreFormat.format(scoreValue(fromRaw:choice.raw))
                            }()
                            Button(selected ? "✓ " + choice.label : choice.label) {
                                if let matchedAniID { updateAniScore(mediaID:matchedAniID,scoreRaw:choice.raw) }
                            }
                        }
                    } label: {
                        let label = scoreFormat.format(aniEntry?.score) ?? "Rate"
                        Label(label,systemImage:(aniEntry?.score ?? 0) > 0 ? "star.fill" : "star")
                    }
                    .fixedSize()
                    .miruActions()
                    .disabled(token == nil || matchedAniID == nil || aniBusy)
                    .focused($focus,equals:"anilist-score")
                    .accessibilityLabel("AniList score")
                    FavouriteButton(item:show,aniListID:matchedAniID).focused($focus,equals:"star")
                    if plexTrailer != nil || aniDetail?.trailerURL != nil {
                        Button {
                            returnFocus = "trailer"
                            openTrailer()
                        } label: {
                            Image(systemName:"play.rectangle")
                        }
                        .miruActions()
                        .focused($focus,equals:"trailer")
                        .accessibilityLabel("Watch trailer")
                        #if os(macOS)
                        .help("Watch trailer")
                        #endif
                    }
                    Menu {
                        Button("Edit artwork…",systemImage:"photo.on.rectangle.angled") {
                            returnFocus = "edit"
                            showingArtworkPicker = true
                        }
                        Button("Fix AniList match…",systemImage:"magnifyingglass") {
                            returnFocus = "edit"
                            showingMatchPicker = true
                        }
                        if CastLibrary.manualMatchID(machine:machine,show:show.id,season:season) != nil {
                            Divider()
                            Button("Reset match to automatic",systemImage:"arrow.counterclockwise") {
                                Task {
                                    await CastLibrary.shared.setManualMatch(nil,machine:machine,show:show.id,season:season)
                                    order = []
                                    incomplete = false
                                    refresh += 1
                                }
                            }
                        }
                    } label: {
                        Image(systemName:"pencil")
                    }
                    .miruActions()
                    .focused($focus,equals:"edit")
                    .accessibilityLabel("Edit")
                    #if os(macOS)
                    .help("Edit artwork or AniList match")
                    #endif
                    Button {
                        returnFocus = "info"
                        showingInfo = true
                    } label: {
                        Image(systemName:"info.circle")
                    }
                    .miruActions()
                    .disabled(aniDetail == nil)
                    .focused($focus,equals:"info")
                    .accessibilityLabel("Series info")
                    #if os(macOS)
                    .help("Series info")
                    #endif
                }.controlSize(Layout.controls).padding(.top,4)
                if !aniError.isEmpty {
                    Text(aniError).font(.caption).foregroundStyle(.orange)
                }
        }
    }

    private func openTrailer() {
        // 1. Prefer Plex's built-in trailer extra so it plays natively inside Miru's AVPlayer.
        if let plexTrailer {
            play(plexTrailer,0)
            return
        }
        // 2. Otherwise resolve AniList's YouTube trailer natively into AVPlayer (falling back externally on error).
        guard let trailer = aniDetail?.trailer else { return }
        if trailer.site?.lowercased() == "youtube",
           let presented = PresentedTrailer(title:show.title,trailer:trailer) {
            playingTrailer = presented
            return
        }
        openExternalTrailer(trailer) { showingTrailerFallback = true }
    }

    private func loadThreads(for id:Int) async {
        threadsLoading = true
        defer { threadsLoading = false }
        var collected:[AniListThread] = []
        var seen = Set<Int>()
        // Put upcoming sequel discussions FIRST (they usually contain trailers & release dates).
        let upcoming = await CastLibrary.shared.upcomingSequels(for:id)
        for sequel in upcoming {
            guard !Task.isCancelled else { return }
            let tag = "Upcoming · " + (sequel.title.english ?? sequel.title.romaji ?? "Next Season")
            if let list = try? await AniList.threads(mediaID:sequel.id,seasonTag:tag,limit:6), !Task.isCancelled {
                for thread in list where seen.insert(thread.id).inserted { collected.append(thread) }
            }
        }
        if let current = try? await AniList.threads(mediaID:id,seasonTag:nil,limit:10), !Task.isCancelled {
            for thread in current where seen.insert(thread.id).inserted { collected.append(thread) }
        }
        if !Task.isCancelled { threads = collected }
    }

    private func updateAniProgress(mediaID:Int, progress:Int) {
        guard let token else { return }
        aniBusy = true
        aniError = ""
        let targetStatus:AniListStatus?
        if let total = aniTotalEpisodes, progress >= total { targetStatus = .completed }
        else if aniEntry?.status == nil || aniEntry?.status == AniListStatus.planning.rawValue { targetStatus = .current }
        else { targetStatus = nil }
        Task {
            defer { aniBusy = false }
            do {
                aniEntry = try await AniList.updateProgress(mediaID:mediaID,progress:progress,status:targetStatus,token:token)
            } catch {
                aniError = "Couldn’t update AniList progress."
            }
        }
    }

    private func clearAniStatus(mediaID:Int) {
        guard let token else { return }
        guard let entryID = aniEntry?.id else { aniEntry = nil; return }
        aniBusy = true
        aniError = ""
        Task {
            defer { aniBusy = false }
            do {
                try await AniList.deleteEntry(id:entryID,token:token)
                aniEntry = nil
            } catch {
                aniError = "Couldn’t remove from AniList."
            }
        }
    }

    private func updateAniStatus(mediaID:Int, status:AniListStatus) {
        guard let token else { return }
        aniBusy = true
        aniError = ""
        let count = status == .completed ? (aniTotalEpisodes ?? aniEntry?.progress ?? 0) : (aniEntry?.progress ?? 0)
        Task {
            defer { aniBusy = false }
            do {
                aniEntry = try await AniList.updateProgress(mediaID:mediaID,progress:count,status:status,token:token)
            } catch {
                aniError = "Couldn’t update AniList status."
            }
        }
    }

    private func scoreValue(fromRaw raw:Int) -> Double {
        switch scoreFormat {
        case .point100: return Double(raw)
        case .point10, .point10Decimal: return Double(raw) / 10.0
        case .point5: return Double(raw) / 20.0
        case .point3: return raw >= 80 ? 3 : (raw >= 40 ? 2 : 1)
        }
    }

    private func updateAniScore(mediaID:Int, scoreRaw:Int) {
        guard let token else { return }
        aniBusy = true
        aniError = ""
        Task {
            defer { aniBusy = false }
            do {
                aniEntry = try await AniList.updateScore(mediaID:mediaID,scoreRaw:scoreRaw,token:token)
            } catch {
                aniError = "Couldn’t update AniList score."
            }
        }
    }

    private func episodeRow(width:CGFloat) -> some View {
        let tileWidth = seriesTileWidth(width)
        return ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:Layout.gutter) {
                    ForEach(episodeSlots) { slot in
                        switch slot.kind {
                        case .local(let episode):
                            Button {
                                lastEpisode = episode.id
                                play(episode,nil)
                            } label: {
                                EpisodeTile(plex:plex,item:episode,highlighted:focus == episode.id)
                                    .frame(width:tileWidth)
                            }
                            .artworkButton().focused($focus,equals:episode.id).id(episode.id)
                            .accessibilityLabel(episode.episodeLabel)
                            #if os(macOS)
                            .focusEffectDisabled()
                            .onKeyPress(.return) { lastEpisode = episode.id; play(episode,nil); return .handled }
                            .onHover { if $0 { focus = episode.id } }
                            #endif
                        case .missing(let number):
                            PlaceholderEpisodeTile(number:displayEpisode(number),upcoming:false,airDate:nil,highlighted:focus == slot.id)
                                .frame(width:tileWidth)
                                .focusable().focusEffectDisabled().focused($focus,equals:slot.id).id(slot.id)
                                .accessibilityLabel("Episode \(displayEpisode(number)) not in Plex")
                                #if os(macOS)
                                .onHover { if $0 { focus = slot.id } }
                                #endif
                        case .upcoming(let number, let airDate):
                            PlaceholderEpisodeTile(number:number,upcoming:true,airDate:airDate,highlighted:focus == slot.id)
                                .frame(width:tileWidth)
                                .focusable().focusEffectDisabled().focused($focus,equals:slot.id).id(slot.id)
                                #if os(macOS)
                                .onHover { if $0 { focus = slot.id } }
                                #endif
                        }
                    }
                }.padding(.vertical,10)
            }
            .seriesRowViewport()
            .onChange(of:season,initial:true) { _, _ in
                if let id = current?.id ?? episodeSlots.first?.id {
                    reader.scrollTo(id,anchor:UnitPoint(x:0.5,y:0))
                    focus = id
                }
            }
            .onChange(of:focus) { _, id in
                if !Layout.tv, let id,episodeSlots.contains(where:{$0.id == id}) { reader.scrollTo(id) }
            }
        }
    }

    private func choose(_ number:Int) {
        if number != season {
            remembered[season] = current?.id
            lastEpisode = remembered[number]
            season = number
        }
    }

    #if os(macOS)
    private func move(_ key:KeyEquivalent) -> KeyPress.Result {
        guard let focus else { return .ignored }
        let characters = cast.map { "cast-\($0.id)" }
        var controls = ["anilist-status","anilist-score","star"]
        if plexTrailer != nil || aniDetail?.trailerURL != nil { controls.append("trailer") }
        controls += ["edit","info"]
        let seasonRow = !movie && seasons.count > 1 ? ["seasons"] : []
        let ids = episodeSlots.map(\.id)
        let timeline = order.count > 1 || incomplete ? order.map { "order-\($0.id)" } : []
        let threadIDs = threads.map { "thread-\($0.id)" }
        let rows = [controls,seasonRow,ids,characters,timeline,threadIDs].filter { !$0.isEmpty }
        guard let index = rows.firstIndex(where:{$0.contains(focus)}) else { return .ignored }
        let row = rows[index]
        if key == .upArrow || key == .downArrow {
            let next = index + (key == .upArrow ? -1 : 1)
            guard rows.indices.contains(next) else { return .ignored }
            self.focus = rows[next] == ids ? (current?.id ?? ids.first) : rows[next].first
        } else if let i = row.firstIndex(of:focus) {
            let n = i + (key == .rightArrow ? 1 : -1)
            if row.indices.contains(n) { self.focus = row[n] }
        } else { return .ignored }
        return .handled
    }
    #endif
}
struct PlaceholderEpisodeTile:View {
    let number:Int
    let upcoming:Bool
    let airDate:Date?
    let highlighted:Bool
    var statusLabel:String? = nil

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Color.white.opacity(0.06).aspectRatio(16.0/9,contentMode:.fit)
                .overlay {
                    VStack(spacing:8) {
                        Image(systemName:upcoming ? "calendar.badge.clock" : "film")
                            .font(.system(size:Layout.tv ? 42 : 28))
                            .foregroundStyle(.white.opacity(0.5))
                        Text(upcoming ? (airDate?.formatted(date:.abbreviated,time:.omitted) ?? "Upcoming") : (statusLabel ?? "Not in Plex"))
                            .font(Layout.tv ? .system(size:20,weight:.semibold) : .caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius:13))
                .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(highlighted ? Color.white : Color.white.opacity(0.16),style:StrokeStyle(lineWidth:highlighted ? 4 : 1.5,dash:highlighted ? [] : [6,5])))
            Text(statusLabel == nil ? "E\(number)  ·  " + (upcoming ? "Upcoming" : "Missing") : "Episode \(number)")
                .font(Layout.tv ? .system(size:28,weight:.semibold) : .title3.bold())
                .lineLimit(2,reservesSpace:true)
                .foregroundStyle(highlighted ? .white.opacity(0.9) : .white.opacity(0.45))
                .frame(maxWidth:.infinity,alignment:.topLeading)
        }
    }
}

private struct EpisodeTile: View {
    let plex:Plex
    let item:Plex.Item
    let highlighted:Bool
    @State private var image:PlatformImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Color.indigo.opacity(0.23).aspectRatio(16.0/9,contentMode:.fit)
                .overlay {
                    if let image { Image(platformImage:image).resizable().scaledToFill() }
                    else { Image(systemName:"film").font(.largeTitle).foregroundStyle(.secondary) }
                }
                .clipShape(RoundedRectangle(cornerRadius:13))
                .overlay(alignment:.bottomTrailing) {
                    if let ms = item.duration {
                        Text("\(max(1,ms/60000)) min").font(Layout.tv ? .system(size:24,weight:.semibold) : .headline)
                            .padding(.vertical,4).padding(.horizontal,8).background(.black.opacity(0.8),in:RoundedRectangle(cornerRadius:6)).padding(10)
                    }
                }
                .overlay(alignment:.topLeading) {
                    if (item.viewCount ?? 0) > 0 {
                        Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.black,.white).font(.title2).padding(10).accessibilityLabel("Watched")
                    }
                }
                .overlay {
                    if highlighted { Image(systemName:"play.circle.fill").font(.system(size:48)).shadow(radius:8) }
                }
                .overlay(alignment:.bottom) {
                    if let progress = item.progressFraction {
                        GeometryReader { geo in
                            ZStack(alignment:.leading) {
                                Rectangle().fill(.black.opacity(0.6))
                                Rectangle().fill(.white).frame(width:geo.size.width * progress)
                            }
                        }
                        .frame(height:Layout.tv ? 7 : 5)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(highlighted ? Color.white : .clear,lineWidth:4))
            Text(item.type=="movie" ? item.title : item.episodeTitle == "Episode \(item.episodeNumber)" ? item.episodeTitle : "E\(item.episodeNumber)  ·  " + item.episodeTitle)
                .font(Layout.tv ? .system(size:28,weight:.semibold) : .title3.bold())
                .lineLimit(2,reservesSpace:true)
                .foregroundStyle(highlighted ? .white : .white.opacity(0.78))
                .frame(maxWidth:.infinity,alignment:.topLeading)
        }
        .scaleEffect(highlighted && !Layout.tv && !reduceMotion ? 1.035 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:highlighted)
        .task(id:item.correction?.artwork?.absoluteString ?? item.thumb ?? item.id) {
            if let data=await item.correction?.still(),
               !Task.isCancelled,let still=PlatformImage(data:data) { image=still; return }
            guard let path = (item.type=="movie" ? item.art ?? item.thumb : item.thumb) else { image = nil; return }
            if let cached = plex.cachedPoster(path,wide:true), let loaded = PlatformImage(data:cached) {
                image = loaded
                return
            }
            image = nil
            if let data = try? await plex.poster(path,wide:true), !Task.isCancelled {
                image = PlatformImage(data:data)
            }
        }
    }
}

private struct RelatedInfo:View {
    let item:RelatedTitle
    let plex:Plex
    let show:Plex.Item
    let episodes:[Plex.Item]
    let order:[RelatedTitle]
    let open:(Plex.Item)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var local:Plex.Item?
    @State private var message = "Checking Plex…"
    @State private var synopsis = ""

    var body:some View {
        HStack(alignment:.top,spacing:Layout.gutter) {
            Artwork(url:item.media.coverImage?.large)
                .frame(width:Layout.tv ? 310 : 180,height:Layout.tv ? 440 : 255)
                .clipShape(RoundedRectangle(cornerRadius:14))
            VStack(alignment:.leading,spacing:18) {
                HStack(alignment:.top,spacing:12) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.title).font(Layout.sheetTitle)
                        Text(item.subtitle).foregroundStyle(.secondary)
                    }
                    Spacer()
                    DoneButton { dismiss() }
                }
                .miruFocusSection()
                if let local {
                    Button(local.type == "episode" ? (local.parentIndex == 0 ? "Show special E\(local.index ?? 0)" : "Show Season \(local.parentIndex ?? 0)") : "Open in Plex library") { open(local); dismiss() }
                } else { Text(message).font(.caption) }
                ScrollView { Text(synopsis).padding(.bottom,24) }
                    #if os(tvOS)
                    .focusable(!synopsis.isEmpty)
                    #endif
            }
        }
        .padding(Layout.tv ? 44 : 24)
        .frame(width:Layout.sheetWidth,height:Layout.tv ? Layout.sheetHeight * 0.72 : 460,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task {
            if let text = try? await AniList.match("",id:item.id,token:nil).first?.description {
                synopsis = text.replacingOccurrences(of:#"(?s)~!.*?(!~|$)"#,with:"[Spoiler hidden]",options:.regularExpression)
                    .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
            }
        }
        .task {
            do {
                if item.extra {
                    let specials = episodes.filter { item.matches($0,show:show) }
                    if specials.count == 1 { local = specials.first; return }
                }
                if item.mainSeries {
                    let candidates = order.filter(\.mainSeries).map(\.media)
                    let groups = Dictionary(grouping:episodes,by:{$0.parentIndex ?? 0})
                    let starts = groups.compactMap { number, season -> Plex.Item? in
                        guard number > 0, let first = season.min(by:{ ($0.index ?? 0) < ($1.index ?? 0) }) else { return nil }
                        let year = first.originallyAvailableAt.flatMap { Int($0.prefix(4)) } ?? first.year
                        let match = SeasonMatch(names:[show.title,show.originalTitle].compactMap{$0},season:number,year:year,count:season.count,movie:false)
                        return match.best(candidates)?.id == item.id ? first : nil
                    }
                    if starts.count == 1 { local = starts.first; return }
                }
                let type = item.extra || item.media.format == "MOVIE" ? "movie" : "show"
                let sections = try await plex.libraries().0.filter { $0.type == type }
                var matches:[Plex.Item] = []
                for section in sections {
                    let titles = try await plex.items(in:section)
                    matches += titles.filter { $0.id != show.id && item.matches($0,show:show) }
                }
                if matches.count == 1 { local = matches.first }
                else { message = "No unique Plex match" }
            } catch { message = "Couldn’t check Plex" }
        }
    }

}

private struct ArtworkPickerSheet:View {
    let plex:Plex
    let item:Plex.Item
    let onUpdated:(Plex.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind:Plex.ArtworkKind = .art
    @State private var options:[Plex.ArtworkOption] = []
    @State private var loading = true
    @State private var savingID:String?
    @State private var error = ""
    @FocusState private var focused:String?

    private var columns:[GridItem] {
        if kind == .art || kind == .clearLogo {
            return Layout.tv
                ? [GridItem(.flexible(),spacing:28),GridItem(.flexible(),spacing:28),GridItem(.flexible(),spacing:28)]
                : [GridItem(.adaptive(minimum:220,maximum:320),spacing:16)]
        } else {
            return Layout.tv
                ? Array(repeating:GridItem(.flexible(),spacing:24),count:5)
                : [GridItem(.adaptive(minimum:125,maximum:170),spacing:14)]
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 26 : 16) {
            HStack {
                Text("Edit artwork").font(Layout.sheetTitle)
                Spacer()
                DoneButton { dismiss() }
            }
            Picker("Artwork type",selection:$kind) {
                ForEach(Plex.ArtworkKind.allCases) { type in
                    Text(type.label).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth:Layout.tv ? 680 : 340)

            if !error.isEmpty {
                Text(error).foregroundStyle(.orange)
            }

            if loading {
                ProgressView("Loading artwork from Plex…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if options.isEmpty {
                ContentUnavailableView("No \(kind.label.lowercased()) options found",systemImage:"photo")
            } else {
                ScrollView {
                    LazyVGrid(columns:columns,spacing:Layout.tv ? 28 : 16) {
                        ForEach(options) { option in
                            Button {
                                apply(option)
                            } label: {
                                VStack(alignment:.leading,spacing:8) {
                                    ArtworkOptionThumb(plex:plex,option:option,wide:kind == .art || kind == .clearLogo,fit:kind == .clearLogo)
                                        .overlay(alignment:.topTrailing) {
                                            if savingID == option.id {
                                                ProgressView().padding(8).background(.black.opacity(0.75),in:Circle()).padding(8)
                                            } else if option.selected == true {
                                                Image(systemName:"checkmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.black,.white)
                                                    .font(.title2)
                                                    .padding(8)
                                            }
                                        }
                                        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(focused == option.id ? Color.white : (option.selected == true ? Color.white.opacity(0.5) : .clear),lineWidth:focused == option.id ? 4 : 2))
                                    if let provider = option.provider, !provider.isEmpty {
                                        Text(provider.replacingOccurrences(of:"com.plexapp.agents.",with:""))
                                            .font(Layout.tv ? .system(size:22) : .caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .artworkButton()
                            .focused($focused,equals:option.id)
                            .disabled(savingID != nil)
                        }
                    }
                    .padding(Layout.tv ? 12 : 4)
                    .padding(.bottom,Layout.tv ? 40 : 12)
                }
            }
        }
        .padding(Layout.tv ? 44 : 24)
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task(id:kind) {
            await loadOptions()
        }
    }

    private func loadOptions() async {
        loading = true
        error = ""
        do {
            let list = try await plex.artworkOptions(kind,for:item)
            try Task.checkCancellation()
            options = list
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t load \(kind.label.lowercased()) options from Plex." }
        }
        loading = false
    }

    private func apply(_ option:Plex.ArtworkOption) {
        savingID = option.id
        error = ""
        Task {
            defer { savingID = nil }
            do {
                try await plex.selectArtwork(kind,option:option,for:item)
                let refreshed = try await plex.details(item)
                ImageCache.shared.invalidateLogoPath(for:item.id)
                ImageCache.shared.storeLogoPath(refreshed.clearLogo,for:item.id)
                onUpdated(refreshed)
                await loadOptions()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ArtworkOptionThumb:View {
    let plex:Plex
    let option:Plex.ArtworkOption
    let wide:Bool
    var fit:Bool = false
    @State private var image:PlatformImage?

    var body:some View {
        Color.white.opacity(fit ? 0.08 : 0.05)
            .aspectRatio(wide ? 16.0/9 : 2.0/3,contentMode:.fit)
            .overlay {
                if let image {
                    if fit {
                        Image(platformImage:image).resizable().scaledToFit().padding(Layout.tv ? 20 : 14)
                    } else {
                        Image(platformImage:image).resizable().scaledToFill()
                    }
                } else {
                    Image(systemName:"photo").font(.title).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:12))
            .task(id:option.id) {
                guard let path = option.thumb ?? option.ratingKey ?? option.key else { image = nil; return }
                if let cached = plex.cachedArtworkPreview(path,wide:wide), let loaded = PlatformImage(data:cached) {
                    image = loaded
                    return
                }
                image = nil
                if let data = try? await plex.artworkPreview(path,wide:wide), !Task.isCancelled {
                    image = PlatformImage(data:data)
                }
            }
    }
}

private struct ThreadBlocksView:View {
    let blocks:[ThreadContentBlock]

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 16 : 10) {
            ForEach(blocks) { block in
                switch block.kind {
                case .text(let text):
                    Text(verbatim:text)
                        .font(Layout.tv ? .system(size:25) : .body)
                        .lineSpacing(4)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .fixedSize(horizontal:false,vertical:true)
                        #if os(tvOS)
                        .focusable().focusEffectDisabled()
                        #else
                        .textSelection(.enabled)
                        #endif
                case .image(let url):
                    AsyncImage(url:url) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth:Layout.tv ? 980 : 580,maxHeight:Layout.tv ? 520 : 360,alignment:.leading)
                                .clipShape(RoundedRectangle(cornerRadius:12))
                        case .failure:
                            EmptyView()
                        default:
                            RoundedRectangle(cornerRadius:12)
                                .fill(.white.opacity(0.06))
                                .frame(width:Layout.tv ? 320 : 200,height:Layout.tv ? 180 : 120)
                                .overlay(ProgressView())
                        }
                    }
                    #if os(tvOS)
                    .focusable().focusEffectDisabled()
                    #endif
                }
            }
        }
    }
}

struct ThreadDetailSheet:View {
    let thread:AniListThread
    @Environment(\.dismiss) private var dismiss
    @State private var comments:[AniListComment] = []
    @State private var loading = true

    var body:some View {
        ZStack(alignment:.topTrailing) {
            ScrollView {
                VStack(alignment:.leading,spacing:Layout.tv ? 20 : 14) {
                    VStack(alignment:.leading,spacing:6) {
                        if let tag = thread.seasonTag {
                            Text(tag).font(.caption.weight(.semibold)).foregroundStyle(.orange)
                        }
                        Text(thread.title ?? "Discussion").font(Layout.sheetTitle).lineLimit(3)
                        HStack(spacing:12) {
                            if let avatar = thread.user?.avatar?.medium {
                                AsyncImage(url:avatar) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                                    .frame(width:Layout.tv ? 36 : 22,height:Layout.tv ? 36 : 22)
                                    .clipShape(Circle())
                            }
                            Text(thread.user?.name ?? "AniList")
                            if let replies = thread.replyCount { Text("\(replies) replies") }
                        }.font(Layout.tv ? .system(size:22) : .caption).foregroundStyle(.secondary)
                    }
                    .padding(.trailing,Layout.tv ? 160 : 96)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    #if os(tvOS)
                    .focusable().focusEffectDisabled()
                    #endif

                    let bodyBlocks = thread.contentBlocks
                    if !bodyBlocks.isEmpty {
                        ThreadBlocksView(blocks:bodyBlocks)
                    }

                    Divider()
                    Text("Replies").font(.headline)
                    if loading {
                        ProgressView()
                    } else if comments.isEmpty {
                        Text("No replies loaded.").foregroundStyle(.secondary)
                    } else {
                        ForEach(comments) { comment in
                            VStack(alignment:.leading,spacing:8) {
                                HStack(spacing:8) {
                                    if let avatar = comment.user?.avatar?.medium {
                                        AsyncImage(url:avatar) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                                            .frame(width:Layout.tv ? 32 : 20,height:Layout.tv ? 32 : 20)
                                            .clipShape(Circle())
                                    }
                                    Text(comment.user?.name ?? "User")
                                        .font(Layout.tv ? .system(size:22,weight:.semibold) : .subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                ThreadBlocksView(blocks:comment.contentBlocks)
                            }
                            .padding(Layout.tv ? 18 : 12)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:12))
                            #if os(tvOS)
                            .focusable().focusEffectDisabled()
                            #endif
                        }
                    }
                }
                .padding(Layout.tv ? 36 : 24)
            }

            DoneButton { dismiss() }
                .padding(Layout.tv ? 28 : 18)
        }
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task(id:thread.id) {
            loading = true
            comments = (try? await AniList.threadComments(threadID:thread.id)) ?? []
            loading = false
        }
    }
}

struct SeriesInfoSheet:View {
    let detail:AniListDetail
    var hasTrailer:Bool = false
    var onPlayTrailer:(() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var stats:[(String,String)] {
        var rows:[(String,String)] = []
        if let score = detail.averageScore { rows.append(("Score","\(score)%")) }
        if let format = detail.formatLabel { rows.append(("Format",format)) }
        if let status = detail.statusLabel { rows.append(("Status",status)) }
        if let seasonYear = detail.seasonYear {
            let label = [detail.season?.capitalized,String(seasonYear)].compactMap{$0}.joined(separator:" ")
            rows.append(("Season",label))
        }
        if let episodes = detail.episodes { rows.append(("Episodes",String(episodes))) }
        if let duration = detail.duration { rows.append(("Duration","\(duration) min")) }
        if let studio = detail.mainStudio { rows.append(("Studio",studio)) }
        if let source = detail.sourceLabel { rows.append(("Source",source)) }
        if let popularity = detail.popularity { rows.append(("Popularity",popularity.formatted())) }
        if let next = detail.nextAiringEpisode, let ep = next.episode, let ts = next.airingAt {
            let date = Date(timeIntervalSince1970:TimeInterval(ts))
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            rows.append(("Next Episode","Ep \(ep) · \(formatter.localizedString(for:date,relativeTo:.now))"))
        }
        return rows
    }

    var body:some View {
        ZStack(alignment:.topTrailing) {
            ScrollView {
                VStack(alignment:.leading,spacing:Layout.tv ? 20 : 14) {
                    VStack(alignment:.leading,spacing:6) {
                        Text(detail.title.english ?? detail.title.romaji ?? "Series Info").font(Layout.sheetTitle)
                        if let native = detail.title.native {
                            Text(native).foregroundStyle(.secondary)
                        }
                        if let romaji = detail.title.romaji, romaji != detail.title.english {
                            Text(romaji).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing,Layout.tv ? 160 : 96)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    #if os(tvOS)
                    .focusable().focusEffectDisabled()
                    #endif

                    if hasTrailer, let onPlayTrailer {
                        Button("Watch trailer",systemImage:"play.rectangle",action:onPlayTrailer)
                            .fixedSize()
                            .miruActions()
                    }

                    if let genres = detail.genres, !genres.isEmpty {
                        ScrollView(.horizontal,showsIndicators:false) {
                            HStack(spacing:10) {
                                ForEach(genres,id:\.self) { genre in
                                    Text(genre)
                                        .font(Layout.tv ? .system(size:22,weight:.medium) : .caption.weight(.medium))
                                        .padding(.horizontal,14)
                                        .padding(.vertical,6)
                                        .background(.white.opacity(0.12),in:Capsule())
                                }
                            }
                        }
                    }

                    LazyVGrid(columns:[GridItem(.adaptive(minimum:Layout.tv ? 280 : 160),spacing:16)],alignment:.leading,spacing:14) {
                        ForEach(stats,id:\.0) { label, value in
                            VStack(alignment:.leading,spacing:4) {
                                Text(label).font(.caption).foregroundStyle(.secondary)
                                Text(value).font(Layout.tv ? .system(size:25,weight:.semibold) : .headline)
                            }
                            .padding(Layout.tv ? 16 : 12)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
                            #if os(tvOS)
                            .focusable().focusEffectDisabled()
                            #endif
                        }
                    }

                    SeriesTags(item:detail)
                    if !detail.cleanDescription.isEmpty {
                        Text("Synopsis").font(.headline)
                        Text(verbatim:detail.cleanDescription)
                            .font(Layout.tv ? .system(size:25) : .body)
                            .lineSpacing(4)
                            #if os(tvOS)
                            .focusable().focusEffectDisabled()
                            #else
                            .textSelection(.enabled)
                            #endif
                    }
                }
                .padding(Layout.tv ? 36 : 24)
            }

            DoneButton { dismiss() }
                .padding(Layout.tv ? 28 : 18)
        }
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }
}

struct FixAniListMatchSheet:View {
    let title:String
    let initialQuery:String
    let currentID:Int?
    let hasOverride:Bool
    let onSelect:(Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results:[SeasonCandidate] = []
    @State private var loading = false
    @State private var failed = false
    @State private var searchTick = 0
    @FocusState private var focusedID:String?

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 20 : 14) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("Fix AniList Match").font(Layout.sheetTitle)
                    Text(title).font(Layout.tv ? .system(size:23) : .subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if hasOverride {
                    Button("Reset",systemImage:"arrow.counterclockwise") {
                        onSelect(nil)
                        dismiss()
                    }
                    .miruActions()
                }
                DoneButton { dismiss() }
            }
            .miruFocusSection()

            HStack(spacing:12) {
                TextField("Search AniList title",text:$query)
                    #if os(macOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .submitLabel(.search)
                    .onSubmit { searchTick += 1 }
                    .focused($focusedID,equals:"search")
                Button("Search") { searchTick += 1 }
                    .miruActions()
                    .disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            .miruFocusSection()

            if loading {
                ProgressView("Searching AniList…")
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if failed {
                ContentUnavailableView("Couldn’t search AniList",systemImage:"wifi.exclamationmark")
            } else if results.isEmpty {
                ContentUnavailableView("No matches found",systemImage:"magnifyingglass",
                    description:Text("Try the English or romaji title."))
            } else {
                ScrollView {
                    LazyVStack(spacing:Layout.tv ? 14 : 10) {
                        ForEach(results,id:\.id) { candidate in
                            let isCurrent = candidate.id == currentID
                            let active = focusedID == "cand-\(candidate.id)"
                            let display = candidate.title.english ?? candidate.title.romaji ?? candidate.title.native ?? "Untitled"
                            let meta = [
                                candidate.format?.replacingOccurrences(of:"_",with:" "),
                                candidate.startDate?.year.map(String.init),
                                candidate.episodes.map { "\($0) eps" }
                            ].compactMap { $0 }.joined(separator:" · ")
                            Button {
                                onSelect(candidate.id)
                                dismiss()
                            } label: {
                                HStack(spacing:Layout.tv ? 20 : 12) {
                                    Artwork(url:candidate.coverImage?.large)
                                        .frame(width:Layout.tv ? 68 : 44,height:Layout.tv ? 98 : 64)
                                        .clipShape(RoundedRectangle(cornerRadius:8))
                                    VStack(alignment:.leading,spacing:6) {
                                        Text(display)
                                            .font(.system(size:Layout.tv ? 25 : 15,weight:.semibold))
                                            .lineLimit(2)
                                        if let romaji = candidate.title.romaji, romaji != display {
                                            Text(romaji)
                                                .font(.system(size:Layout.tv ? 20 : 12))
                                                .opacity(0.72)
                                                .lineLimit(1)
                                        }
                                        if !meta.isEmpty {
                                            Text(meta)
                                                .font(.system(size:Layout.tv ? 20 : 12))
                                                .opacity(0.72)
                                        }
                                    }
                                    Spacer(minLength:8)
                                    if isCurrent {
                                        Label("Current",systemImage:"checkmark.circle.fill")
                                            .font(.system(size:Layout.tv ? 21 : 12,weight:.semibold))
                                            .foregroundStyle(active ? Color.black : Color.green)
                                    }
                                }
                                .foregroundStyle(active ? Color.black : Color.white)
                                .padding(Layout.tv ? 14 : 10)
                                .background(active ? Color.white : Color.white.opacity(isCurrent ? 0.14 : 0.07),in:RoundedRectangle(cornerRadius:14))
                                .contentShape(Rectangle())
                            }
                            .artworkButton()
                            .focusEffectDisabled()
                            .focused($focusedID,equals:"cand-\(candidate.id)")
                        }
                    }
                    .padding(.vertical,4)
                }
            }
        }
        .padding(Layout.tv ? 44 : 24)
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
        .controlSize(Layout.controls)
        .onAppear {
            if query.isEmpty {
                query = initialQuery
                searchTick += 1
            }
        }
        .task(id:searchTick) {
            let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            loading = true
            failed = false
            defer { loading = false }
            do {
                let found = try await AniList.candidates(term)
                try Task.checkCancellation()
                results = found
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }
}

struct TrailerFallbackSheet:View {
    let title:String
    let trailer:AniListDetail.Trailer
    @Environment(\.dismiss) private var dismiss

    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            HStack {
                Text("\(title) · Trailer").font(Layout.sheetTitle).lineLimit(2)
                Spacer()
                DoneButton { dismiss() }
            }
            .miruFocusSection()
            if let thumb = trailer.thumbnail {
                AsyncImage(url:thumb) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                    .aspectRatio(16.0/9,contentMode:.fit)
                    .clipShape(RoundedRectangle(cornerRadius:14))
            }
            if let url = trailer.watchURL {
                Text("Install the YouTube app on Apple TV to open trailers directly on your TV, or open this link:")
                    .foregroundStyle(.secondary)
                Text(url.absoluteString)
                    .font(.system(.callout,design:.monospaced))
                    .lineLimit(2)
            }
        }
        .padding(Layout.tv ? 44 : 24)
        .frame(width:Layout.sheetWidth,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }
}

struct DiscussionRail:View {
    @FocusState.Binding var focus:String?
    @Binding var returnFocus:String?
    let threads:[AniListThread]
    let threadsLoading:Bool
    @Binding var selectedThread:AniListThread?
    var heading = "Threads"
    var body:some View {
        Text(heading).font(.title2.bold())
        if threadsLoading && threads.isEmpty {
            ProgressView()
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:Layout.gutter) {
                        ForEach(threads) { thread in
                            let key = "thread-\(thread.id)"
                            Button {
                                returnFocus = key
                                selectedThread = thread
                            } label: {
                                VStack(alignment:.leading,spacing:10) {
                                    HStack(spacing:8) {
                                        if thread.isSticky == true {
                                            Image(systemName:"pin.fill").font(.caption).foregroundStyle(.orange)
                                        }
                                        if let tag = thread.seasonTag {
                                            Text(tag)
                                                .font(Layout.tv ? .system(size:20,weight:.semibold) : .caption.weight(.semibold))
                                                .foregroundStyle(.orange)
                                                .lineLimit(1)
                                        } else if let cat = thread.categories?.first?.name {
                                            Text(cat)
                                                .font(Layout.tv ? .system(size:20) : .caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength:0)
                                    }
                                    Text(thread.title ?? "Discussion")
                                        .font(Layout.tv ? .system(size:26,weight:.semibold) : .headline)
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength:0)
                                    HStack(spacing:12) {
                                        Text(thread.user?.name ?? "AniList")
                                            .lineLimit(1)
                                        Spacer(minLength:0)
                                        Label("\(thread.replyCount ?? 0)",systemImage:"bubble.left")
                                    }
                                    .font(Layout.tv ? .system(size:21) : .caption)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(Layout.tv ? 22 : 16)
                                .frame(width:Layout.tv ? 420 : 280,height:Layout.tv ? 200 : 140,alignment:.topLeading)
                                .background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
                                .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(focus == key ? Color.white : .clear,lineWidth:4))
                            }
                            .artworkButton().focusEffectDisabled().focused($focus,equals:key).id(key)
                            #if os(macOS)
                            .onKeyPress(.return) { returnFocus = key; selectedThread = thread; return .handled }
                            #endif
                        }
                    }
                    .padding(.vertical,12)
                }
                .seriesRowViewport()
                .onChange(of:focus) { _,id in if !Layout.tv, let id,id.hasPrefix("thread-") { reader.scrollTo(id) } }
            }
        }
    }
}

struct CharacterRail:View {
    @FocusState.Binding var focus:String?
    @Binding var returnFocus:String?
    let cast:[CastMember]
    let loading:Bool
    let unavailable:Bool
    @Binding var refresh:Int
    @Binding var selectedMember:CastMember?
    var body:some View {
        Text("Characters").font(.title2.bold())
        if loading { ProgressView() }
        else if unavailable {
            Button("Retry loading characters") { refresh += 1 }.miruActions()
        } else if cast.isEmpty {
            Text("No confirmed cast for this selection.").foregroundStyle(.secondary)
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:Layout.gutter) {
                        ForEach(cast) { member in
                            let key = "cast-\(member.id)"
                            Button {
                                returnFocus = key
                                selectedMember = member
                            } label: {
                            VStack(spacing:12) {
                                AsyncImage(url:member.image?.medium) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color.indigo.opacity(0.25).overlay(Image(systemName:"person.fill"))
                                }
                                .frame(width:Layout.tv ? 175 : 116,height:Layout.tv ? 175 : 116)
                                .clipShape(Circle()).overlay(Circle().strokeBorder(focus == key ? .white : .clear,lineWidth:4))
                                Text(member.name.full ?? "Unknown").font(Layout.tv ? .system(size:26,weight:.medium) : .headline)
                                    .lineLimit(2).multilineTextAlignment(.center)
                            }
                            .frame(width:Layout.tv ? 205 : 140)
                            }
                            .artworkButton().focusEffectDisabled().focused($focus,equals:key).id(key)
                            .accessibilityLabel(member.name.full ?? "Character")
                            #if os(macOS)
                            .onKeyPress(.return) { returnFocus = key; selectedMember = member; return .handled }
                            #endif
                        }
                    }.padding(.vertical,12)
                }.seriesRowViewport()
                .onChange(of:focus) { _,id in if !Layout.tv, let id,id.hasPrefix("cast-") { reader.scrollTo(id) } }
            }
        }
    }
}

struct SeriesRail:View {
    @FocusState.Binding var focus:String?
    @Binding var returnFocus:String?
    let entries:[RelatedTitle]
    var heading = "Series"
    let prefix = "order-"
    let select:(RelatedTitle)->Void
    var body:some View {
        Text(heading).font(.title2.bold())
        ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:Layout.gutter) {
                    ForEach(entries) { item in
                        let key = prefix + String(item.id)
                        Button {
                            returnFocus = key
                            select(item)
                        } label: {
                            VStack(alignment:.leading,spacing:10) {
                                Artwork(url:item.media.coverImage?.large)
                                    .frame(width:Layout.tv ? 300 : 180,height:Layout.tv ? 420 : 252)
                                    .clipShape(RoundedRectangle(cornerRadius:14))
                                    .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(focus == key ? .white : .clear,lineWidth:4))
                                Text(item.subtitle).font(Layout.tv ? .system(size:24) : .caption).lineLimit(1).minimumScaleFactor(0.74).foregroundStyle(.secondary)
                                Text(item.title).font(Layout.tv ? .system(size:27,weight:.medium) : .headline).lineLimit(3)
                            }.frame(width:Layout.tv ? 300 : 180,alignment:.leading)
                        }.artworkButton().focusEffectDisabled().focused($focus,equals:key).id(key)
                        #if os(macOS)
                        .onKeyPress(.return) { returnFocus = key; select(item); return .handled }
                        #endif
                    }
                }.padding(.vertical,12)
            }.seriesRowViewport()
            .onChange(of:focus) { _,id in if !Layout.tv, let id,id.hasPrefix(prefix) { reader.scrollTo(id) } }
        }
    }
}

func seriesTileWidth(_ width:CGFloat) -> CGFloat {
    max(220,(width-2*Layout.inset-3*Layout.gutter)/4)
}

struct SeriesOverview<Cover:View,Content:View>:View {
    @ViewBuilder let cover:()->Cover
    @ViewBuilder let content:()->Content
    var body:some View {
        HStack(alignment:.center,spacing:Layout.tv ? 46 : 28) {
            cover().frame(width:Layout.tv ? 250 : 150)
            VStack(alignment:.leading,spacing:Layout.tv ? 18 : 11) {
                content()
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.bottom,Layout.tv ? 10 : 4)
    }
}

struct SeriesBackdrop<Art:View>:View {
    @ViewBuilder let art:()->Art
    var body:some View {
        ZStack {
            Color.black
            art()
            LinearGradient(
                colors:[.black.opacity(0.92),.black.opacity(0.55),.black.opacity(0.28)],
                startPoint:.leading,
                endPoint:.trailing
            )
            LinearGradient(
                colors:[.black.opacity(0.35),.black.opacity(0.72),.black.opacity(0.96)],
                startPoint:.top,
                endPoint:.bottom
            )
        }
        .ignoresSafeArea()
    }
}
