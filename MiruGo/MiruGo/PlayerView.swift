import SwiftUI
import AVKit

// Present AVKit modally so it owns the system close button, transport,
// track picker and Picture in Picture as one coordinated set of controls.
struct NativeMoviePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    var allowPiP = true
    var autoplay = true
    var captions: ((UIViewController) -> Void)? = nil
    let onClose: () -> Void

    final class Presenter: UIViewController, AVPlayerViewControllerDelegate {
        let movie = AVPlayerViewController()
        var closed: (() -> Void)?
        var captions: ((UIViewController) -> Void)?
        @objc func showCaptions() {
            guard movie.presentedViewController == nil else { return }
            captions?(movie)
        }
        var started = false
        var autoplay = true
        var displayObserver: NSKeyValueObservation?
        var externalObserver: NSKeyValueObservation?

        func startWhenVisible() {
            guard autoplay, let player = movie.player else { return }
            guard movie.isReadyForDisplay || player.isExternalPlaybackActive else { return }
            autoplay = false
            displayObserver = nil
            externalObserver = nil
            player.play()
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            view.isOpaque = true
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if started {
                if presentedViewController == nil {
                    let action = closed
                    closed = nil
                    action?()
                }
                return
            }
            started = true
            movie.modalPresentationStyle = .fullScreen
            movie.delegate = self
            if captions != nil {
                let tap = UITapGestureRecognizer(target: self, action: #selector(showCaptions))
                tap.numberOfTouchesRequired = 2
                tap.cancelsTouchesInView = false
                movie.view.addGestureRecognizer(tap)
            }
            movie.view.backgroundColor = .black
            movie.view.isOpaque = true
            present(movie, animated: false) { [weak self] in
                guard let self, autoplay else { return }
                displayObserver = movie.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.startWhenVisible() }
                }
                externalObserver = movie.player?.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.startWhenVisible() }
                }
                startWhenVisible()
            }
        }

        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ playerViewController: AVPlayerViewController) -> Bool {
            false
        }
    }

    func makeUIViewController(context: Context) -> Presenter {
        let presenter = Presenter()
        presenter.movie.player = player
        presenter.movie.allowsPictureInPicturePlayback = allowPiP
        presenter.movie.canStartPictureInPictureAutomaticallyFromInline = allowPiP
        presenter.autoplay = autoplay
        presenter.closed = onClose
        presenter.captions = captions
        return presenter
    }
    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.captions = captions
        if presenter.movie.player !== player { presenter.movie.player = player }
    }
    static func dismantleUIViewController(_ presenter: Presenter, coordinator: ()) {
        presenter.autoplay = false
        presenter.displayObserver = nil
        presenter.externalObserver = nil
        presenter.closed = nil
        presenter.movie.player = nil
        if presenter.presentedViewController != nil { presenter.dismiss(animated: false) }
    }
}

struct GoPlayerView: View {
    let plex: Plex
    let title: Plex.Item
    let episodes: [Plex.Item]
    let initialItem: Plex.Item
    let machine: String
    let token: String?
    let onDismiss: () -> Void

    @State private var current: Plex.Item
    @State private var player = AVPlayer()
    @State private var autoplay = true
    @State private var loading = true
    @State private var started = false
    @State private var requestID = UUID()
    @State private var error = ""
    @State private var sessionID: String?
    @State private var observer: NSKeyValueObservation?
    @State private var endObserver: NSObjectProtocol?
    @State private var timelineTask: Task<Void, Never>?
    @State private var upNext: Plex.Item?
    @State private var ratingPrompt: GoRatingPrompt?
    @State private var ratingSaving = false

    init(plex: Plex, title: Plex.Item, episodes: [Plex.Item], initialItem: Plex.Item, machine: String, token: String?, onDismiss: @escaping () -> Void) {
        self.plex = plex
        self.title = title
        self.episodes = episodes
        self.initialItem = initialItem
        self.machine = machine
        self.token = token
        self.onDismiss = onDismiss
        _current = State(initialValue: initialItem)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !loading && error.isEmpty && upNext == nil && ratingPrompt == nil {
                NativeMoviePlayer(player: player, autoplay: autoplay, captions: showCaptions, onClose: close)
                    .id(requestID).ignoresSafeArea()
            }

            if loading {
                VStack(spacing: 16) {
                    ProgressView("Preparing stream…")
                    Button("Cancel", action: close)
                }
                .padding(20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else if !error.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(error).multilineTextAlignment(.center)
                    Button("Close", action: close)
                    VStack {
                        Button("Retry") { Task { await start(current, forceConvert: false, offset: current.resumeSeconds) } }.primaryAction()
                        Button("Convert with Plex") { Task { await start(current, forceConvert: true, offset: current.resumeSeconds) } }.miruActions()
                    }
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }

            VStack {
                Spacer()
                if let upNext {
                    HStack {
                        Spacer()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Up Next").font(.caption.bold()).foregroundStyle(.secondary)
                            Text("E\(upNext.episodeNumber) · \(upNext.title)").font(.subheadline.bold()).lineLimit(1)
                            HStack {
                                Button("Play") {
                                    let next = upNext
                                    loading = true
                                    self.upNext = nil
                                    Task { await start(next, forceConvert: false, offset: 0) }
                                }.primaryAction().controlSize(.small)
                                Button("Close", action: close).miruActions().controlSize(.small)
                            }
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding()
                    }
                } else if let prompt = ratingPrompt {
                    HStack {
                        Spacer()
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Completed on AniList").font(.caption.bold()).foregroundStyle(.secondary)
                            Text("Rate \(prompt.title)?").font(.subheadline.bold())
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(prompt.format.choices.filter { $0.raw > 0 }, id: \.raw) { choice in
                                        Button(choice.label) {
                                            submitRating(prompt, scoreRaw: choice.raw)
                                        }
                                        .miruActions()
                                        .controlSize(.small)
                                        .disabled(ratingSaving)
                                    }
                                }
                            }
                            Button("Skip", action: close).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: 320)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .presentationBackground(Color.black)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .task {
            guard !started else { return }
            started = true
            await start(current, forceConvert: false, offset: current.resumeSeconds)
        }
    }

    private func showCaptions(_ host: UIViewController) {
        let sheet = UIAlertController(title: "Plex Subtitles",
            message: current.subtitleTracks.isEmpty ? "No subtitle tracks available." : "Plex renders subtitles into the video. Switching tracks briefly restarts the stream.",
            preferredStyle: .actionSheet)
        let request = requestID
        let choices = [(0, "Off")] + current.subtitleTracks.map { ($0.id, $0.label) }
        for (id, label) in choices {
            let selected = id == activeSubtitle
            let action = UIAlertAction(title: selected ? "✓ " + label : label, style: .default) { _ in
                guard request == requestID else { return }
                let seconds = player.currentTime().seconds
                let paused = player.rate == 0
                Task {
                    guard request == requestID else { return }
                    await start(current, forceConvert: false, offset: seconds.isFinite ? seconds : 0,
                                subtitle: id, paused: paused)
                }
            }
            action.isEnabled = !selected
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = host.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        host.present(sheet, animated: true)
    }

    @State private var activeSubtitle = 0

    private func start(_ item: Plex.Item, forceConvert: Bool, offset: Double, subtitle: Int? = nil, paused: Bool = false) async {
        stop()
        let request = requestID
        current = item
        loading = true
        error = ""
        do {
            var details = (try? await plex.details(item)) ?? item
            guard requestID == request else { return }
            let preferred = AppDefaults.preferredSubtitle
            let english = details.subtitleTracks.first { ($0.language ?? $0.label).localizedCaseInsensitiveContains("English") }
            let target = subtitle ?? (preferred == "off" ? 0 : preferred == "eng" ? english?.id ?? details.subtitleID : details.subtitleID)
            if target != details.subtitleID && (target != 0 || subtitle != nil) {
                details = try await plex.setSubtitle(target, for: details)
                guard requestID == request else { return }
            }
            let full = details
            activeSubtitle = target
            current = full.retainingNumber(from: item)
            let direct = !forceConvert && full.directPath != nil && target == 0 && full.subtitleTracks.isEmpty
            let sid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
            if !direct { sessionID = sid }
            let avItem: AVPlayerItem
            do {
                if direct {
                    avItem = AVPlayerItem(url: try plex.streamURL(for: full, sessionID: sid, direct: true))
                } else {
                    let startURL = try plex.streamURL(for: full, sessionID: sid, direct: false,
                                                      subtitles: target > 0)
                    let url = try await plex.prepareHLS(startURL)
                    avItem = AVPlayerItem(url: url)
                }
            } catch {
                guard requestID == request else { return }
                if direct {
                    await start(item, forceConvert: true, offset: offset, subtitle: target, paused: paused)
                    return
                }
                throw error
            }
            if AppDefaults.preferredAudio != "auto",
               let group = try? await avItem.asset.loadMediaSelectionGroup(for: .audible) {
                let code = AppDefaults.preferredAudio == "jpn" ? "ja" : "en"
                if let audio = group.options.first(where: { $0.extendedLanguageTag?.hasPrefix(code) == true }) {
                    avItem.select(audio, in: group)
                }
            }
            guard requestID == request else { return }
            player.appliesMediaSelectionCriteriaAutomatically = false
            player.replaceCurrentItem(with: avItem)
            if offset > 0 {
                await player.seek(to: CMTime(seconds: offset, preferredTimescale: 1))
            }
            guard requestID == request else { return }
            observer = avItem.observe(\.status, options: [.initial, .new]) { obs, _ in
                DispatchQueue.main.async {
                    guard requestID == request else { return }
                    if obs.status == .readyToPlay {
                        autoplay = !paused
                        loading = false
                        startTimeline(full)
                    } else if obs.status == .failed {
                        if direct {
                            let time = player.currentTime().seconds
                            Task { await start(item, forceConvert: true, offset: time.isFinite && time > 0 ? time : offset, subtitle: target, paused: paused) }
                        } else {
                            loading = false
                            error = obs.error?.localizedDescription ?? "Playback failed."
                        }
                    }
                }
            }
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main) { _ in
                handleEnded(full)
            }
        } catch {
            loading = false
            self.error = error.localizedDescription
        }
    }

    private func handleEnded(_ finished: Plex.Item) {
        guard finished.subtype != "trailer" else { close(); return }
        if AppDefaults.autoPlayNext, let next = nextEpisode(after: finished) {
            upNext = next
        }
        let targetSeason = title.type == "movie" ? 0 : (finished.parentIndex ?? 1)
        let epNum = title.type == "movie" ? 1 : finished.episodeNumber
        Task {
            try? await plex.setWatched(true, for: finished)
            guard AppDefaults.autoAniList, let token, epNum > 0,
                  let matchedID = await CastLibrary.shared.matchedID(machine: machine, show: title.id, season: targetSeason),
                  let media = try? await AniList.match("", id: matchedID, token: token).first,
                  let entry = media.mediaListEntry,
                  let statusRaw = entry.status,
                  statusRaw == AniListStatus.current.rawValue || statusRaw == AniListStatus.repeating.rawValue else { return }
            let nextProgress = max(entry.progress ?? 0, epNum)
            let newStatus: AniListStatus? = (media.episodes.map { nextProgress >= $0 } ?? false) ? .completed : AniListStatus(rawValue: statusRaw)
            let updated = try? await AniList.updateProgress(mediaID: matchedID, progress: nextProgress, status: newStatus, token: token)
            if newStatus == .completed, (updated?.score ?? entry.score ?? 0) <= 0, upNext == nil {
                let format = await AniList.scoreFormat(token: token)
                ratingPrompt = GoRatingPrompt(mediaID: matchedID, title: media.name, format: format)
            }
        }
    }

    private func nextEpisode(after item: Plex.Item) -> Plex.Item? {
        guard title.type == "show" else { return nil }
        let s = item.parentIndex ?? 0
        let i = item.index ?? 0
        if let same = episodes.filter({ ($0.parentIndex ?? 0) == s && ($0.index ?? 0) > i }).min(by: { ($0.index ?? 0) < ($1.index ?? 0) }) {
            return same
        }
        return episodes.filter({ ($0.parentIndex ?? 0) > s }).min(by: { ($0.parentIndex ?? 0, $0.index ?? 0) < ($1.parentIndex ?? 0, $1.index ?? 0) })
    }

    private func submitRating(_ prompt: GoRatingPrompt, scoreRaw: Int) {
        guard let token, !ratingSaving else { return }
        ratingSaving = true
        Task {
            defer { ratingSaving = false }
            _ = try? await AniList.updateScore(mediaID: prompt.mediaID, scoreRaw: scoreRaw, token: token)
            close()
        }
    }

    private func startTimeline(_ item: Plex.Item) {
        timelineTask?.cancel()
        guard item.subtype != "trailer", let dur = item.duration, dur > 0 else { return }
        timelineTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                let secs = player.currentTime().seconds
                guard secs.isFinite, secs > 0 else { continue }
                await plex.reportTimeline(for: item, state: player.rate > 0 ? "playing" : "paused", timeMs: Int(secs * 1000), durationMs: dur)
            }
        }
    }

    private func close() {
        stop()
        onDismiss()
    }

    private func stop() {
        requestID = UUID()
        timelineTask?.cancel()
        timelineTask = nil
        observer?.invalidate()
        observer = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let sid = sessionID {
            sessionID = nil
            Task { await plex.stopStream(sid) }
        }
    }
}

private struct GoRatingPrompt: Identifiable {
    let mediaID: Int
    let title: String
    let format: AniList.ScoreFormat
    var id: Int { mediaID }
}

// Some Plex tracks must be selected on the server before it can generate a stream.
struct PlexTrackSettings: View {
    let plex: Plex
    let item: Plex.Item
    @Environment(\.dismiss) private var dismiss
    @State private var details: Plex.Item?
    @State private var audio = 0
    @State private var subtitles = 0
    @State private var saving = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                if let details {
                    Section {
                        Text(item.title)
                        if !details.audioTracks.isEmpty {
                            Picker("Audio", selection: $audio) {
                                if details.audioID == 0 { Text("Default").tag(0) }
                                ForEach(details.audioTracks) { Text($0.label).tag($0.id) }
                            }
                        }
                        Picker("Subtitles", selection: $subtitles) {
                            Text("Off").tag(0)
                            ForEach(details.subtitleTracks) { Text($0.label).tag($0.id) }
                        }
                    } footer: {
                        Text("These choices apply to this item on Plex. During playback, tap the video with two fingers to switch burned-in subtitles.")
                    }
                } else if error.isEmpty { ProgressView() }
                if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            }
            .navigationTitle("Audio & Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || details == nil || (details?.audioID == audio && details?.subtitleID == subtitles))
                }
            }
            .task {
                do {
                    let full = try await plex.details(item)
                    audio = full.audioID
                    subtitles = full.subtitleID
                    details = full
                } catch { self.error = error.localizedDescription }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard var full = details, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            if audio != full.audioID {
                full = try await plex.setAudio(audio, for: full)
                details = full
            }
            if subtitles != full.subtitleID { _ = try await plex.setSubtitle(subtitles, for: full) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
