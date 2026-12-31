import SwiftUI
import AVKit
import YouTubeKit
#if os(tvOS)
import UIKit
#else
import AppKit
#endif

@MainActor
func openExternalTrailer(_ trailer: AniListDetail.Trailer, showFallback: @escaping () -> Void) {
    #if os(macOS)
    if let url = trailer.watchURL {
        NSWorkspace.shared.open(url)
        return
    }
    showFallback()
    #else
    for url in trailer.tvAppURLs where UIApplication.shared.canOpenURL(url) {
        UIApplication.shared.open(url) { success in
            if !success { showFallback() }
        }
        return
    }
    showFallback()
    #endif
}

struct PresentedTrailer: Identifiable {
    let id: String
    let title: String
    let trailer: AniListDetail.Trailer
    init?(title: String, trailer: AniListDetail.Trailer?) {
        guard let trailer, let rawID = trailer.id, !rawID.isEmpty else { return nil }
        self.id = rawID
        self.title = title
        self.trailer = trailer
    }
}

struct TrailerStream: Sendable {
    let url: URL
    let qualityLabel: String
    let isHLS: Bool
}

enum YouTubeTrailerResolver {
    enum ResolveError: LocalizedError {
        case invalidID
        case noPlayableStream

        var errorDescription: String? {
            switch self {
            case .invalidID: "Invalid YouTube trailer ID."
            case .noPlayableStream: "No natively playable stream was found for this trailer."
            }
        }
    }

    static func sanitizedVideoID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            return nil
        }
        return trimmed
    }

    /// Resolves a YouTube trailer ID into a directly AVPlayer-playable stream URL.
    /// Prefers HLS adaptive manifests (1080p with AAC audio, falling back to 720p/lower via AVPlayer ABR),
    /// then natively playable muxed streams (preferring 1080p -> 720p -> highest available).
    static func resolve(videoID rawID: String) async throws -> TrailerStream {
        guard let videoID = sanitizedVideoID(rawID) else { throw ResolveError.invalidID }
        let youtube = YouTube(videoID: videoID, methods: [.local])

        // 1. Prefer HLS master manifest (gives 1080p/720p H.264 + AAC audio natively in AVPlayer).
        if let hlsList = try? await youtube.livestreams {
            for candidate in hlsList {
                try Task.checkCancellation()
                var request = URLRequest(url: candidate.url, timeoutInterval: 10)
                request.httpMethod = "GET"
                if let (data, response) = try? await URLSession.shared.data(for: request),
                   let http = response as? HTTPURLResponse,
                   (200...299).contains(http.statusCode) {
                    let body = String(decoding: data, as: UTF8.self)
                    if body.contains("#EXTM3U") {
                        let label = body.contains("1920x1080") ? "1080p" : (body.contains("1280x720") ? "720p" : "HD")
                        return TrailerStream(url: candidate.url, qualityLabel: label, isHLS: true)
                    }
                }
            }
        }

        // 2. Fallback to progressive muxed streams (video + audio in a single native MP4).
        let streams = try await youtube.streams
        try Task.checkCancellation()
        let playable = streams.filterVideoAndAudio().filter { $0.isNativelyPlayable }

        let pick: YouTubeKit.Stream? =
            playable.first { $0.videoResolution == 1080 } ??
            playable.first { $0.videoResolution == 720 } ??
            playable.filter { ($0.videoResolution ?? 0) <= 1080 }.highestResolutionStream() ??
            playable.highestResolutionStream()

        guard let pick else { throw ResolveError.noPlayableStream }
        try await pick.waitUntilAvailable()
        try Task.checkCancellation()

        let label = pick.videoResolution.map { "\($0)p" } ?? "Video"
        return TrailerStream(url: pick.url, qualityLabel: label, isHLS: false)
    }
}

#if os(macOS)
private struct TrailerNativePlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.showsSharingServiceButton = false
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
#elseif os(tvOS)
private struct TrailerNativePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = .resizeAspect
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
#endif

/// Standalone fullscreen trailer player using AVPlayer.
/// Intentionally isolated from Plex watch progress and AniList tracking.
struct TrailerPlayerView: View {
    let title: String
    let trailer: AniListDetail.Trailer
    let onDismiss: () -> Void
    let onFallback: () -> Void

    @State private var player: AVPlayer?
    @State private var qualityLabel = ""
    @State private var statusMessage = "Loading trailer…"
    @State private var ready = false
    @State private var didFail = false
    @State private var observer: NSKeyValueObservation?
    @State private var endObserver: NSObjectProtocol?
    @State private var timeoutTask: Task<Void, Never>?
    @State private var prepareTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                TrailerNativePlayerView(player: player)
                    .ignoresSafeArea()
            }
            if !ready {
                VStack(spacing: 18) {
                    ProgressView()
                        .controlSize(.large)
                    Text(statusMessage)
                        .font(Layout.tv ? .system(size: 28, weight: .medium) : .headline)
                        .foregroundStyle(.white.opacity(0.9))
                    Text("\(title) · Trailer")
                        .font(Layout.tv ? .system(size: 22) : .subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Cancel", action: close)
                        .miruActions()
                        .padding(.top, 8)
                }
                .padding(32)
            }
            #if os(macOS)
            if ready {
                VStack {
                    HStack {
                        Button("Done", systemImage: "xmark", action: close)
                            .backShortcut()
                        Spacer()
                        if !qualityLabel.isEmpty {
                            Text(qualityLabel)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                    }
                    .padding(16)
                    Spacer()
                }
            }
            #endif
        }
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .onAppear { start() }
        .onDisappear { teardown() }
    }

    private func start() {
        guard prepareTask == nil else { return }
        guard trailer.site?.lowercased() == "youtube", let videoID = trailer.id else {
            triggerFallback()
            return
        }
        prepareTask = Task {
            do {
                let resolved = try await YouTubeTrailerResolver.resolve(videoID: videoID)
                try Task.checkCancellation()
                qualityLabel = resolved.qualityLabel
                statusMessage = "Starting trailer (\(resolved.qualityLabel))…"
                beginPlayback(resolved)
            } catch {
                if !Task.isCancelled { triggerFallback() }
            }
        }
    }

    private func beginPlayback(_ stream: TrailerStream) {
        let asset = AVURLAsset(url: stream.url)
        let item = AVPlayerItem(asset: asset)
        // Prefer 1080p, allowing AVPlayer ABR to step down gracefully to 720p or lower if needed.
        if stream.isHLS {
            item.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
            item.preferredPeakBitRate = 8_000_000
        }
        #if os(tvOS)
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = "\(title) · Trailer" as NSString
        item.externalMetadata = [titleItem]
        #endif

        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer

        observer = item.observe(\.status, options: [.initial, .new]) { observed, _ in
            DispatchQueue.main.async {
                switch observed.status {
                case .readyToPlay:
                    self.timeoutTask?.cancel()
                    self.timeoutTask = nil
                    self.ready = true
                    avPlayer.play()
                case .failed:
                    self.triggerFallback()
                default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            self.close()
        }

        timeoutTask = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, !ready else { return }
            triggerFallback()
        }
    }

    private func triggerFallback() {
        guard !didFail else { return }
        didFail = true
        teardown()
        onFallback()
    }

    private func close() {
        teardown()
        onDismiss()
    }

    private func teardown() {
        prepareTask?.cancel()
        prepareTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        observer?.invalidate()
        observer = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
