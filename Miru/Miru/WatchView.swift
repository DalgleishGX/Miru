import SwiftUI
import AVKit
#if os(tvOS)
import CoreMedia
#endif

#if os(macOS)
private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context:Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.showsSharingServiceButton = false
        view.player = player
        return view
    }
    func updateNSView(_ view:AVPlayerView,context:Context) { view.player = player }
}

#elseif os(tvOS)
private struct NativePlayer: UIViewControllerRepresentable {
    let player:AVPlayer
    let item:Plex.Item
    let direct:Bool
    let change:(Int)->Void
    let changeAudio:(Int)->Void
    let convert:()->Void
    let restart:()->Void
    let retryCaptions:(()->Void)?

    func makeUIViewController(context:Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller:AVPlayerViewController,context:Context) {
        if controller.player !== player { controller.player = player }
        var actions:[UIMenuElement] = []
        if item.audioTracks.count > 1 {
            let audioChoices = item.audioTracks.map { track in
                UIAction(title:track.label,state:track.id == item.audioID ? .on : .off) { _ in changeAudio(track.id) }
            }
            actions.append(UIMenu(title:"Audio",image:UIImage(systemName:"waveform"),options:.singleSelection,children:audioChoices))
        }
        if !item.subtitleTracks.isEmpty {
            var choices = [UIAction(title:"Off",state:item.subtitleID == 0 ? .on : .off) { _ in change(0) }]
            for track in item.subtitleTracks {
                choices.append(UIAction(title:track.label,state:track.id == item.subtitleID ? .on : .off) { _ in change(track.id) })
            }
            actions.append(UIMenu(title:"Plex subtitles",image:UIImage(systemName:"captions.bubble"),options:.singleSelection,children:choices))
        }
        if let retryCaptions {
            actions.append(UIAction(title:"Retry subtitles",image:UIImage(systemName:"arrow.clockwise")) { _ in retryCaptions() })
        }
        if direct {
            actions.append(UIAction(title:"Convert with Plex",image:UIImage(systemName:"arrow.triangle.2.circlepath")) { _ in convert() })
        }
        actions.append(UIAction(title:"Start over",image:UIImage(systemName:"arrow.counterclockwise")) { _ in restart() })
        controller.transportBarCustomMenuItems = actions
    }
}

#endif

struct WatchView: View {
    let plex: Plex
    let title: Plex.Item
    let machine:String
    let token:String?
    var playID:String? = nil
    var landing:SeasonLanding? = nil
    let openRelated:(Plex.Item)->Void
    let dismiss: () -> Void
    @State private var cues:[Caption] = []
    @State private var captionError = ""
    @State private var captionTask:Task<Void,Never>?
    @State private var diagnostic = ""
    @State private var preparing: Task<Void,Never>?
    @State private var startingAt: Double = 0
    @State private var trackBusy = false
    @State private var timeout: Task<Void,Never>?
    @State private var timelineTask: Task<Void,Never>?
    #if os(tvOS)
    @State private var metadataTask: Task<Void,Never>?
    #endif
    @State private var upNextTask: Task<Void,Never>?
    @State private var upNext: Plex.Item?
    @State private var upNextCountdown = 5
    @State private var ratingPrompt: SeasonRatingPrompt?
    @State private var ratingSaving = false
    @State private var endedItemID: String?
    @State private var items: [Plex.Item] = []
    @State private var refreshedTitle: Plex.Item?
    @State private var resumeChoice:Plex.Item?
    @State private var selected: Plex.Item?
    @State private var season = 1
    @State private var lastEpisode: String?
    @State private var loading = true
    @State private var attempt = UUID()
    @State private var player = AVPlayer()
    @State private var sessionID: String?
    @State private var failure = false
    @State private var waiting = false
    @State private var direct = false
    @State private var observer: NSKeyValueObservation?
    private var seasons: [Int] { Set(items.map { $0.parentIndex ?? 0 } + [landing?.season].compactMap{$0}).sorted() }
    private var episodes: [Plex.Item] {
        items.filter { ($0.parentIndex ?? 0) == season }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    private var immersive:Bool { Layout.tv && selected != nil && !failure && !loading }
    var body: some View {
        VStack(spacing:14) {
            if !immersive && (selected != nil || loading || items.isEmpty) {
            HStack {
                if selected != nil {
                    Button(title.type == "show" ? "Episodes" : "Back",systemImage:"chevron.left") { stop(); selected = nil }.backShortcut()
                }
                Text(selected?.episodeLabel ?? title.title).font(.headline).lineLimit(1)
                Spacer()
                if let selected, selected.audioTracks.count > 1 {
                    Menu {
                        Text("Changes apply to this item in Plex")
                        ForEach(selected.audioTracks) { track in
                            Button((track.id == selected.audioID ? "✓ " : "") + track.label) {
                                switchAudio(track.id,selected)
                            }
                        }
                    } label: {
                        Label("Audio",systemImage:"waveform")
                    }.fixedSize().disabled(trackBusy)
                }
                if let selected, !selected.subtitleTracks.isEmpty {
                    Menu {
                        Text("Changes apply to this item in Plex")
                        Button(selected.subtitleID == 0 ? "✓ Off" : "Off") { switchTrack(0,selected) }
                        ForEach(selected.subtitleTracks) { track in
                            Button((track.id == selected.subtitleID ? "✓ " : "") + track.label) {
                                switchTrack(track.id,selected)
                            }
                        }
                    } label: {
                        Label(selected.subtitleID == 0 ? "Subtitles off" : "Subtitles on",systemImage:"captions.bubble")
                    }.fixedSize().disabled(trackBusy)
                }
                if let selected, direct {
                    Button("Convert with Plex") {
                        let seconds = player.currentTime().seconds
                        play(selected,convert:true,offset:seconds.isFinite ? seconds : 0)
                    }
                }
                if selected != nil {
                    DoneButton { stop(); dismiss() }
                } else {
                    Button("Back") { stop(); dismiss() }.backShortcut()
                }
            }
            if !captionError.isEmpty {
                HStack {
                    Text(captionError).foregroundStyle(.orange)
                    if let selected { Button("Retry subtitles") { loadCaptions(selected) } }
                }
            }
            }
            if loading {
                ProgressView("Loading from Plex…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label("No playable items found",systemImage:"film")
                } description: {
                    Text("Check that your Plex server is online and this title is available.")
                } actions: { Button("Retry") { attempt = UUID() } }
            } else if let selected {
                if failure {
                    ContentUnavailableView {
                        Label("Playback failed",systemImage:"exclamationmark.triangle")
                    } description: {
                        Text(diagnostic)
                    } actions: {
                        Button("Retry") { play(selected,offset:startingAt) }
                        Button("Retry with conversion") { play(selected,convert:true,offset:startingAt) }
                    }
                } else {
                    Group {
                        #if os(tvOS)
                        NativePlayer(player:player,item:selected,direct:direct,change:{ id in
                            switchTrack(id,selected)
                        },changeAudio:{ id in
                            switchAudio(id,selected)
                        },convert:{
                            let seconds = player.currentTime().seconds
                            play(selected,convert:true,offset:seconds.isFinite ? seconds : 0)
                        },restart:{
                            play(selected,offset:0)
                        },retryCaptions:captionError.isEmpty ? nil : { loadCaptions(selected) })
                        #else
                        NativePlayer(player:player)
                        #endif
                    }
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(.black)
                        .overlay(alignment:.top) {
                            if immersive && !captionError.isEmpty {
                                Text(captionError).font(.caption).padding().background(.black.opacity(0.7)).padding(.top,72)
                            }
                        }
                        .overlay(alignment:.bottom) {
                            if !cues.isEmpty { SubtitleOverlay(player:player,cues:cues).allowsHitTesting(false) }
                        }
                        .overlay {
                            if waiting { ProgressView("Preparing stream…").allowsHitTesting(false) }
                        }
                        .overlay(alignment:.bottomTrailing) {
                            if let upNext {
                                UpNextCard(
                                    plex:plex,
                                    item:upNext,
                                    fallbackThumb:title.thumb,
                                    countdown:upNextCountdown,
                                    onPlayNow:{ playNextNow(upNext) },
                                    onCancel:{ cancelUpNext() }
                                )
                                .padding(Layout.tv ? 44 : 20)
                                .transition(.move(edge:.bottom).combined(with:.opacity))
                            } else if let prompt = ratingPrompt {
                                SeasonRatingCard(
                                    prompt:prompt,
                                    saving:ratingSaving,
                                    onRate:{ raw in submitSeasonRating(prompt,scoreRaw:raw) },
                                    onSkip:{ withAnimation(.easeOut(duration:0.2)) { ratingPrompt = nil } }
                                )
                                .padding(Layout.tv ? 44 : 20)
                                .transition(.move(edge:.bottom).combined(with:.opacity))
                            }
                        }
                        .animation(.easeOut(duration:0.22),value:upNext?.id)
                }
            } else {
                EpisodeBrowser(plex:plex,show:refreshedTitle ?? title,machine:machine,token:token,landing:landing,openRelated:openRelated,allEpisodes:items,dismiss:dismiss,seasons:seasons,episodes:episodes,season:$season,lastEpisode:$lastEpisode,onShowUpdated:{ updated in
                    refreshedTitle = updated
                },onEpisodeUpdated:{ updated in
                    if let index = items.firstIndex(where:{ $0.id == updated.id }) {
                        items[index] = updated.retainingNumber(from:items[index])
                    }
                }) { episode, explicitOffset in
                    lastEpisode = episode.id
                    requestPlayback(episode,offset:explicitOffset)
                }
            }
        }
        .padding(Layout.tv ? 0 : 20).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(.black).font(Layout.tv ? .system(size:30) : .title3).controlSize(Layout.controls)
        .ignoresSafeArea(.container,edges:immersive ? .all : [])
        .alert("Continue watching?",isPresented:Binding(get:{ resumeChoice != nil },set:{ if !$0 { resumeChoice=nil } }),presenting:resumeChoice) { item in
            Button("Resume from " + (item.resumeTimestamp ?? "")) { play(item,offset:item.resumeSeconds) }
            Button("Restart") { play(item,offset:0) }
            Button("Cancel",role:.cancel) {}
        } message: { item in
            Text(item.episodeLabel)
        }
        .task(id:attempt) {
            loading = true
            let result = (try? await plex.playbackItems(title)) ?? []
            guard !Task.isCancelled else { return }
            items = result
            loading = false
            if let playID,let target=result.first(where:{ $0.id==playID }) {
                season=target.parentIndex ?? 0
                lastEpisode=target.id
                requestPlayback(target)
            } else if title.type == "movie" {
                season = 0
            } else if let landing {
                season=landing.season
                lastEpisode=Plex.Item.continueEpisode(in:result.filter { $0.parentIndex==landing.season })?.id
            } else if let target = Plex.Item.continueEpisode(in:result) {
                season = target.parentIndex ?? 0
                lastEpisode = target.id
            } else {
                season = seasons.first(where:{$0 > 0}) ?? 0
            }
        }
        .task(id:"\(attempt)-\(season)-\(loading)") {
            guard !loading,episodes.contains(where:{ $0.seasonOffset != nil && $0.correction == nil }) else { return }
            let records=await plex.correctedRecords(for:title,season:season,episodes:episodes)
            guard !Task.isCancelled,!records.isEmpty else { return }
            items=items.map { $0.parentIndex==season ? $0.corrected(using:records) : $0 }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.failedToPlayToEndTimeNotification)) { note in
            guard let current = note.object as? AVPlayerItem, current === player.currentItem else { return }
            let time = current.currentTime().seconds
            failed(offset:time.isFinite ? time : 0)
        }
        .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard let current = note.object as? AVPlayerItem, current === player.currentItem,
                  let finished = selected, finished.subtype != "trailer" else { return }
            endedItemID = finished.id
            if AppDefaults.autoPlayNext, let next = nextEpisode(after:finished) {
                startUpNext(next)
            }
            let targetSeason = title.type == "movie" ? 0 : (finished.parentIndex ?? season)
            let finishedEpisodeNum = title.type == "movie" ? 1 : finished.episodeNumber
            let showID = title.id
            Task {
                try? await plex.setWatched(true,for:finished)
                if let updated = try? await plex.details(finished),
                   let index = items.firstIndex(where:{ $0.id == updated.id }) {
                    items[index] = updated.retainingNumber(from:items[index])
                }
                // Automatically update AniList progress when status is Watching (CURRENT) or Rewatching (REPEATING).
                guard AppDefaults.autoAniList, let token, finishedEpisodeNum > 0,
                      let matchedID = await CastLibrary.shared.matchedID(machine:machine,show:showID,season:targetSeason),
                      let media = try? await AniList.match("",id:matchedID,token:token).first,
                      let entry = media.mediaListEntry,
                      let statusRaw = entry.status,
                      statusRaw == AniListStatus.current.rawValue || statusRaw == AniListStatus.repeating.rawValue else { return }
                let nextProgress = max(entry.progress ?? 0, finishedEpisodeNum)
                let newStatus:AniListStatus?
                if let total = media.episodes, nextProgress >= total { newStatus = .completed }
                else { newStatus = AniListStatus(rawValue:statusRaw) }
                let updatedEntry = try? await AniList.updateProgress(mediaID:matchedID,progress:nextProgress,status:newStatus,token:token)
                if newStatus == .completed, (updatedEntry?.score ?? entry.score ?? 0) <= 0, upNext == nil {
                    let format = await AniList.scoreFormat(token:token)
                    withAnimation(.easeOut(duration:0.24)) {
                        ratingPrompt = SeasonRatingPrompt(mediaID:matchedID,title:media.name,format:format)
                    }
                }
            }
        }
        #if os(tvOS)
        .onExitCommand {
            if ratingPrompt != nil { ratingPrompt = nil; return }
            if upNext != nil { cancelUpNext(); return }
            stop()
            if selected != nil { selected = nil }
            else { dismiss() }
        }
        #endif
        .onDisappear { stop() }
    }

    private func submitSeasonRating(_ prompt:SeasonRatingPrompt, scoreRaw:Int) {
        guard let token, !ratingSaving else { return }
        ratingSaving = true
        Task {
            defer { ratingSaving = false }
            _ = try? await AniList.updateScore(mediaID:prompt.mediaID,scoreRaw:scoreRaw,token:token)
            withAnimation(.easeOut(duration:0.2)) { ratingPrompt = nil }
        }
    }

    private func loadCaptions(_ item:Plex.Item) {
        captionTask?.cancel()
        cues = []
        captionError = ""
        guard item.subtitleID != 0 else { return }
        captionTask = Task {
            do {
                let result = try await plex.captions(item)
                if !Task.isCancelled { cues = result }
            } catch {
                if !Task.isCancelled { captionError = error.localizedDescription }
            }
        }
    }

    private func switchTrack(_ id:Int,_ item:Plex.Item) {
        guard id != item.subtitleID else { return }
        let clock = player.currentTime().seconds
        play(item,offset:clock.isFinite && clock > 0 ? clock : startingAt,track:id)
    }

    private func switchAudio(_ id:Int,_ item:Plex.Item) {
        guard id != item.audioID else { return }
        let clock = player.currentTime().seconds
        play(item,offset:clock.isFinite && clock > 0 ? clock : startingAt,audioTrack:id)
    }

    private func matchesLanguage(_ track:Plex.Item.Version.Track, code:String) -> Bool {
        let hay = [track.language,track.displayTitle,track.extendedDisplayTitle].compactMap { $0?.lowercased() }.joined(separator:" ")
        switch code {
        case "jpn": return hay.contains("jpn") || hay.contains("japanese") || hay.contains("ja ")
        case "eng": return hay.contains("eng") || hay.contains("english") || hay.contains("en ")
        default: return false
        }
    }

    private func requestPlayback(_ item:Plex.Item,offset:Double? = nil) {
        if item.shouldOfferResume(explicitOffset:offset) {
            resumeChoice=item
        } else {
            play(item,offset:offset ?? 0)
        }
    }

    private func play(_ item:Plex.Item,convert:Bool = false,offset:Double,track:Int? = nil,audioTrack:Int? = nil) {
        stop()
        endedItemID = nil
        startingAt = offset
        selected = item
        failure = false
        waiting = true
        direct = false
        diagnostic = ""
        trackBusy = true
        preparing = Task {
            do {
                var full: Plex.Item
                if let track { full = try await plex.setSubtitle(track,for:item) }
                else if let audioTrack { full = try await plex.setAudio(audioTrack,for:item) }
                else {
                    full = try await plex.details(item)
                    // Apply user default audio & subtitle preferences on initial start (non-trailer).
                    if full.subtype != "trailer" {
                        let prefAudio = AppDefaults.preferredAudio
                        if prefAudio != "auto", full.audioTracks.count > 1,
                           let match = full.audioTracks.first(where:{ matchesLanguage($0,code:prefAudio) }),
                           match.id != full.audioID,
                           let updated = try? await plex.setAudio(match.id,for:full) {
                            full = updated
                        }
                        let prefSub = AppDefaults.preferredSubtitle
                        if prefSub == "off", full.subtitleID != 0,
                           let updated = try? await plex.setSubtitle(0,for:full) {
                            full = updated
                        } else if prefSub != "auto", prefSub != "off", !full.subtitleTracks.isEmpty,
                                  let match = full.subtitleTracks.first(where:{ matchesLanguage($0,code:prefSub) }),
                                  match.id != full.subtitleID,
                                  let updated = try? await plex.setSubtitle(match.id,for:full) {
                            full = updated
                        }
                    }
                }
                try Task.checkCancellation()
                full = full.retainingNumber(from:item)
                selected = full
                let targetOffset = offset
                startingAt = targetOffset
                trackBusy = false
                direct = !convert && full.directPath != nil && full.subtitleID == 0
                let id = UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
                let url = try plex.streamURL(for:full,sessionID:id,direct:direct,subtitles:full.subtitleID != 0)
                if !direct { sessionID = id }
                let stream:URL
                if direct { stream = url }
                else {
                    do { stream = try await plex.prepareHLS(url) }
                    catch {
                        try Task.checkCancellation()
                        await plex.stopStream(id)
                        try await Task.sleep(for:.milliseconds(800))
                        let fallback = UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
                        sessionID = fallback
                        let retry = try plex.streamURL(for:full,sessionID:fallback,direct:false,subtitles:false,compatibility:true)
                        stream = try await plex.prepareHLS(retry)
                        if full.subtitleID != 0 { loadCaptions(full) }
                    }
                }
                try Task.checkCancellation()
                attach(stream,offset:targetOffset,for:full)
            } catch {
                guard !Task.isCancelled else { return }
                diagnostic = (error as? Plex.StreamFailure)?.errorDescription ?? "Could not prepare stream (\((error as NSError).code))."
                stop()
                failure = true
            }
        }
    }

    private func startTimelineReporting(for item:Plex.Item, media:AVPlayerItem) {
        timelineTask?.cancel()
        guard item.subtype != "trailer", let durationMs = item.duration, durationMs > 0 else { return }
        timelineTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(10))
                guard !Task.isCancelled, media === player.currentItem else { break }
                let seconds = media.currentTime().seconds
                guard seconds.isFinite && seconds > 0 else { continue }
                let state = player.rate > 0 ? "playing" : "paused"
                await plex.reportTimeline(for:item,state:state,timeMs:Int(seconds * 1000),durationMs:durationMs)
            }
        }
    }

    private func nextEpisode(after current:Plex.Item) -> Plex.Item? {
        guard title.type == "show", current.subtype != "trailer" else { return nil }
        let currentSeason = current.parentIndex ?? 0
        let currentIndex = current.index ?? 0
        let sameSeason = items
            .filter { ($0.parentIndex ?? 0) == currentSeason && ($0.index ?? 0) > currentIndex }
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        if let next = sameSeason.first { return next }
        guard currentSeason > 0 else { return nil }
        let nextSeasons = items
            .filter { ($0.parentIndex ?? 0) > currentSeason }
            .sorted {
                let ls = $0.parentIndex ?? 0, rs = $1.parentIndex ?? 0
                return ls == rs ? ($0.index ?? 0) < ($1.index ?? 0) : ls < rs
            }
        return nextSeasons.first
    }

    private func startUpNext(_ next:Plex.Item) {
        cancelUpNext()
        upNext = next
        upNextCountdown = 5
        upNextTask = Task {
            for remaining in stride(from:4,through:0,by:-1) {
                try? await Task.sleep(for:.seconds(1))
                guard !Task.isCancelled else { return }
                if remaining == 0 {
                    playNextNow(next)
                    return
                }
                upNextCountdown = remaining
            }
        }
    }

    private func playNextNow(_ next:Plex.Item) {
        cancelUpNext()
        season = next.parentIndex ?? season
        lastEpisode = next.id
        play(next,offset:0)
    }

    private func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        upNext = nil
    }

    #if os(tvOS)
    private func makeMetadataItem(_ identifier:AVMetadataIdentifier,value:NSCopying & NSObjectProtocol,dataType:String? = nil) -> AVMutableMetadataItem {
        let meta = AVMutableMetadataItem()
        meta.identifier = identifier
        meta.value = value
        if let dataType { meta.dataType = dataType }
        else { meta.extendedLanguageTag = "und" }
        return meta
    }

    private func populateMetadata(for item:Plex.Item,media:AVPlayerItem) {
        metadataTask?.cancel()
        var entries:[AVMetadataItem] = [
            makeMetadataItem(.commonIdentifierTitle,value:item.episodeTitle as NSString)
        ]
        if item.type == "episode" {
            let subtitle = "\(title.title) · S\(item.parentIndex ?? 0) E\(item.episodeNumber)"
            entries.append(makeMetadataItem(.iTunesMetadataTrackSubTitle,value:subtitle as NSString))
        }
        if let summary = item.episodeSummary?.trimmingCharacters(in:.whitespacesAndNewlines), !summary.isEmpty {
            entries.append(makeMetadataItem(.commonIdentifierDescription,value:summary as NSString))
        }
        media.externalMetadata = entries
        let artPath = item.thumb ?? title.thumb
        let wide = item.thumb != nil && item.type == "episode"
        let client = plex
        let baseEntries = entries
        metadataTask = Task {
            var still=await item.correction?.still()
            if still==nil,let artPath { still=try? await client.poster(artPath,wide:wide) }
            guard let data=still,
                  !data.isEmpty,
                  !Task.isCancelled,
                  media === player.currentItem else { return }
            let isPNG = data.count >= 4 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47
            let type = (isPNG ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            let artwork = makeMetadataItem(.commonIdentifierArtwork,value:data as NSData,dataType:type)
            media.externalMetadata = baseEntries + [artwork]
        }
    }
    #endif

    private func attach(_ url:URL,offset:Double,for item:Plex.Item) {
        let media = AVPlayerItem(url:url)
        #if os(tvOS)
        populateMetadata(for:item,media:media)
        #endif
        timeout = Task {
            try? await Task.sleep(for:.seconds(25))
            guard !Task.isCancelled, media === player.currentItem, waiting else { return }
            failed(offset:offset)
        }
        player.replaceCurrentItem(with:media)
        observer = media.observe(\.status,options:[.initial,.new]) { media,_ in
            Task { @MainActor in
                guard media === player.currentItem else { return }
                switch media.status {
                case .failed: failed(offset:offset)
                case .readyToPlay:
                    waiting = false
                    if offset > 0 { player.seek(to:CMTime(seconds:offset,preferredTimescale:600)) }
                    player.play()
                    if let currentItem = selected { startTimelineReporting(for:currentItem,media:media) }
                    Task { @MainActor in
                        try? await Task.sleep(for:.seconds(6))
                        guard media === player.currentItem else { return }
                        let time = media.currentTime().seconds
                        print("Miru playback advanced: " + String(time.isFinite && time > offset + 0.5))
                    }
                default: break
                }
            }
        }
    }

    private func failed(offset:Double) {
        let error = player.currentItem?.error as NSError?
        let status = player.currentItem?.errorLog()?.events.last?.errorStatusCode
        let underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError
        let reason = error.map { "\($0.domain) \($0.code)" } ?? "Stream stalled"
        diagnostic = reason + (status.map { " HTTP/stream \($0)" } ?? "") + (underlying.map { " \($0.domain) \($0.code)" } ?? "")
        print("Miru player diagnostic: " + diagnostic)
        if direct, let selected { play(selected,convert:true,offset:offset) }
        else { stop(); failure = true }
    }

    private func stop() {
        let stoppedItem = selected
        let wasEnded = stoppedItem != nil && stoppedItem?.id == endedItemID
        let wasReady = !waiting && player.currentItem != nil
        let stoppedSeconds = player.currentTime().seconds
        cancelUpNext()
        #if os(tvOS)
        metadataTask?.cancel()
        metadataTask = nil
        #endif
        timelineTask?.cancel()
        timelineTask = nil
        captionTask?.cancel()
        cues = []
        captionError = ""
        preparing?.cancel()
        trackBusy = false
        timeout?.cancel()
        observer?.invalidate()
        observer = nil
        player.pause()
        player.replaceCurrentItem(with:nil)
        if let stoppedItem, wasReady, !wasEnded, stoppedItem.subtype != "trailer",
           let durationMs = stoppedItem.duration, durationMs > 0,
           stoppedSeconds.isFinite, stoppedSeconds > 5 {
            let timeMs = Int(stoppedSeconds * 1000)
            let client = plex
            Task {
                await client.reportTimeline(for:stoppedItem,state:"stopped",timeMs:timeMs,durationMs:durationMs)
                if let updated = try? await client.details(stoppedItem),
                   let index = items.firstIndex(where:{ $0.id == updated.id }) {
                    items[index] = updated.retainingNumber(from:items[index])
                }
            }
        }
        if let sessionID {
            let client = plex
            Task { await client.stopStream(sessionID) }
            self.sessionID = nil
        }
        waiting = false
    }
}

private struct UpNextCard:View {
    let plex:Plex
    let item:Plex.Item
    let fallbackThumb:String?
    let countdown:Int
    let onPlayNow:() -> Void
    let onCancel:() -> Void

    @State private var thumbnail:PlatformImage?
    @FocusState private var focusPlay:Bool

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 18 : 12) {
            HStack(spacing:Layout.tv ? 18 : 12) {
                RoundedRectangle(cornerRadius:10)
                    .fill(.white.opacity(0.08))
                    .frame(width:Layout.tv ? 220 : 140,height:Layout.tv ? 124 : 79)
                    .overlay {
                        if let thumbnail {
                            Image(platformImage:thumbnail).resizable().scaledToFill()
                        } else {
                            Image(systemName:"play.rectangle").font(.title2).foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:Layout.tv ? 6 : 4) {
                    Text("UP NEXT")
                        .font(Layout.tv ? .system(size:18,weight:.bold) : .caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                    Text(item.episodeLabel)
                        .font(Layout.tv ? .system(size:25,weight:.semibold) : .headline)
                        .lineLimit(2)
                        .foregroundStyle(.white)
                    Text("Starting in \(countdown)s")
                        .font(Layout.tv ? .system(size:21) : .subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack(spacing:Layout.tv ? 14 : 10) {
                Button("Play now",action:onPlayNow)
                    .primaryAction()
                    .focused($focusPlay)
                Button("Cancel",action:onCancel)
                    .miruActions()
            }
        }
        .padding(Layout.tv ? 24 : 16)
        .frame(width:Layout.tv ? 560 : 360,alignment:.leading)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
        .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.white.opacity(0.18),lineWidth:1))
        .shadow(color:.black.opacity(0.45),radius:24,y:10)
        #if os(tvOS)
        .miruFocusSection()
        .onAppear { focusPlay = true }
        #endif
        .task(id:item.id) {
            if let data=await item.correction?.still(),let image=PlatformImage(data:data) { thumbnail=image; return }
            let path = item.thumb ?? fallbackThumb
            let wide = item.thumb != nil
            guard let path else { thumbnail = nil; return }
            if let cached = plex.cachedPoster(path,wide:wide), let loaded = PlatformImage(data:cached) {
                thumbnail = loaded
                return
            }
            if let data = try? await plex.poster(path,wide:wide), !Task.isCancelled {
                thumbnail = PlatformImage(data:data)
            }
        }
    }
}

private struct SeasonRatingPrompt:Identifiable {
    let mediaID:Int
    let title:String
    let format:AniList.ScoreFormat
    var id:Int { mediaID }
}

private struct SeasonRatingCard:View {
    let prompt:SeasonRatingPrompt
    let saving:Bool
    let onRate:(Int)->Void
    let onSkip:()->Void
    @FocusState private var focusSkip:Bool

    private var quickChoices:[(label:String,raw:Int)] {
        prompt.format.choices.filter { $0.raw > 0 }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 16 : 12) {
            Text("Completed on AniList")
                .font(.system(size:Layout.tv ? 20 : 12,weight:.semibold))
                .foregroundStyle(.secondary)
            Text("Rate \(prompt.title)?")
                .font(.system(size:Layout.tv ? 28 : 16,weight:.bold))
                .lineLimit(2)
            let cols = [GridItem(.adaptive(minimum:Layout.tv ? 110 : 62),spacing:Layout.tv ? 10 : 6)]
            LazyVGrid(columns:cols,spacing:Layout.tv ? 10 : 6) {
                ForEach(quickChoices,id:\.raw) { choice in
                    Button(choice.label) { onRate(choice.raw) }
                        .miruActions()
                        .disabled(saving)
                }
            }
            HStack {
                Spacer()
                Button("Skip",action:onSkip)
                    .miruActions()
                    .focused($focusSkip)
                    .disabled(saving)
            }
        }
        .padding(Layout.tv ? 24 : 16)
        .frame(width:Layout.tv ? 600 : 380,alignment:.leading)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
        .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.white.opacity(0.18),lineWidth:1))
        .shadow(color:.black.opacity(0.45),radius:24,y:10)
        #if os(tvOS)
        .miruFocusSection()
        .onAppear { focusSkip = true }
        #endif
    }
}

private struct SubtitleOverlay:View {
    let player:AVPlayer
    let cues:[Caption]
    var body:some View {
        GeometryReader { geometry in
            TimelineView(.periodic(from:.now,by:0.1)) { _ in
                let time = player.currentTime().seconds
                let text = cues.filter { $0.start <= time && time < $0.end }.suffix(4).map(\.text).joined(separator:"\n")
                if !text.isEmpty {
                    Text(verbatim:text).font(.system(size:max(18,geometry.size.width*0.024),weight:.semibold))
                        .multilineTextAlignment(.center).foregroundStyle(.white)
                        .padding(.horizontal,10).padding(.vertical,4)
                        .background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:6))
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
                        .padding(.bottom,geometry.size.height*0.12)
                }
            }
        }
    }
}
