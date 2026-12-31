import SwiftUI

struct TopShelfSettingsView: View {
    let plex: Plex?
    let sections: [Plex.Section]
    let preloadedItems: [Plex.Item]
    let onBack: () -> Void

    @State private var manifest = TopShelfStore.load()
    @State private var library: [Plex.Item] = []
    @State private var loadingLibrary = false
    @State private var libraryError = false
    @State private var selectedShow: Plex.Item?
    @State private var options: [Plex.ArtworkOption] = []
    @State private var loadingOptions = false
    @State private var optionsError = ""
    @State private var busyIDs: Set<String> = []
    @State private var saveError = ""
    @State private var filterText = ""
    @State private var extStatus: TopShelfStatus?
    @FocusState private var focusedKey: String?

    private var filteredShows: [Plex.Item] {
        let base = library.isEmpty ? preloadedItems : library
        let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        let needle = SeasonMatch.clean(trimmed)
        return base.filter { item in
            [item.title, item.originalTitle].compactMap { $0 }.contains { SeasonMatch.clean($0).contains(needle) }
        }
    }

    var body: some View {
        Group {
            if let show = selectedShow, let plex {
                showArtworkPicker(show: show, plex: plex)
            } else {
                overview
            }
        }
        .task {
            manifest = TopShelfStore.load()
            extStatus = TopShelfStore.loadStatus()
            if !preloadedItems.isEmpty {
                library = preloadedItems
            } else {
                await fetchLibrary()
            }
        }
        #if os(tvOS)
        .onExitCommand {
            if selectedShow != nil { selectedShow = nil }
            else { onBack() }
        }
        #endif
    }

    private func fetchLibrary() async {
        guard let plex, !loadingLibrary else { return }
        loadingLibrary = true
        libraryError = false
        defer { loadingLibrary = false }
        do {
            var collected: [Plex.Item] = []
            var seen = Set<String>()
            for section in sections {
                let batch = try await plex.items(in: section)
                try Task.checkCancellation()
                collected += batch.filter { seen.insert($0.id).inserted }
            }
            library = collected
        } catch {
            if !Task.isCancelled { libraryError = true }
        }
    }

    private func loadOptions(for show: Plex.Item, plex: Plex) async {
        loadingOptions = true
        optionsError = ""
        options = []
        defer { loadingOptions = false }
        do {
            let result = try await plex.artworkOptions(.art, for: show)
            try Task.checkCancellation()
            options = result
            if result.isEmpty {
                optionsError = "Plex didn’t list any cached backgrounds for this title."
            }
        } catch {
            if !Task.isCancelled {
                optionsError = "Couldn’t load backgrounds from Plex."
            }
        }
    }

    private func setMode(_ mode: TopShelfMode) {
        manifest.mode = mode
        saveError = ""
        do {
            try TopShelfStore.save(manifest)
        } catch {
            saveError = "Couldn’t save Top Shelf settings."
        }
    }

    private func toggle(option: Plex.ArtworkOption, for show: Plex.Item, plex: Plex) {
        guard let key = option.selectionKey ?? option.thumb, !key.isEmpty else { return }
        let id = TopShelfStore.identifier(showID: show.id, artworkKey: key)
        guard !busyIDs.contains(id) else { return }
        saveError = ""

        if let index = manifest.items.firstIndex(where: { $0.id == id }) {
            let removed = manifest.items.remove(at: index)
            TopShelfStore.removeImage(for: removed)
            do {
                try TopShelfStore.save(manifest)
            } catch {
                saveError = "Couldn’t update Top Shelf backgrounds."
            }
            return
        }

        guard manifest.items.count < TopShelfStore.maxItems else {
            saveError = "You can save up to \(TopShelfStore.maxItems) backgrounds."
            return
        }

        let entry = TopShelfEntry(
            id: id,
            showID: show.id,
            showTitle: show.title,
            provider: option.provider,
            filename: TopShelfStore.filename(for: id),
            artworkKey: key,
            sourceURL: plex.trustedArtworkURL(for: option)
        )
        busyIDs.insert(id)
        Task {
            defer { busyIDs.remove(id) }
            let rawData: Data
            do {
                rawData = try await plex.topShelfArtwork(for: option)
                guard !rawData.isEmpty else { throw Plex.StreamFailure("Plex returned an empty image.") }
            } catch {
                saveError = "Couldn’t download that background (\(error.localizedDescription))."
                return
            }
            let jpegData = Self.normalizeTopShelfJPEG(rawData) ?? rawData
            do {
                try TopShelfStore.saveImage(jpegData, for: entry)
                if !manifest.items.contains(where: { $0.id == entry.id }) {
                    manifest.items.append(entry)
                }
                if manifest.mode == .off {
                    manifest.mode = .cycle
                }
                try TopShelfStore.save(manifest)
                extStatus = TopShelfStore.loadStatus()
            } catch {
                saveError = "Couldn’t save that background (\(error.localizedDescription))."
            }
        }
    }

    /// Re-encode arbitrary Plex/TMDB/TVDB formats (WebP/PNG/4K) into a clean 1920x1080 sRGB JPEG for tvOS Top Shelf.
    private static func normalizeTopShelfJPEG(_ data: Data) -> Data? {
        #if os(tvOS)
        guard let source = UIImage(data: data) else { return nil }
        let target = CGSize(width: 1920, height: 1080)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let rendered = renderer.image { _ in
            let scale = max(target.width / max(1, source.size.width), target.height / max(1, source.size.height))
            let drawSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
            let origin = CGPoint(x: (target.width - drawSize.width) / 2, y: (target.height - drawSize.height) / 2)
            source.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return rendered.jpegData(compressionQuality: 0.9)
        #else
        guard let source = NSImage(data: data),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let target = CGSize(width: 1920, height: 1080)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: Int(target.width),
                  height: Int(target.height),
                  bitsPerComponent: 8,
                  bytesPerRow: Int(target.width) * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let scale = max(target.width / max(1, CGFloat(cg.width)), target.height / max(1, CGFloat(cg.height)))
        let drawW = CGFloat(cg.width) * scale
        let drawH = CGFloat(cg.height) * scale
        ctx.draw(cg, in: CGRect(x: (target.width - drawW) / 2, y: (target.height - drawH) / 2, width: drawW, height: drawH))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        #endif
    }

    private func removeEntry(_ entry: TopShelfEntry) {
        manifest.items.removeAll { $0.id == entry.id }
        TopShelfStore.removeImage(for: entry)
        do {
            try TopShelfStore.save(manifest)
        } catch {
            saveError = "Couldn’t remove background."
        }
    }

    private func moveFirst(_ entry: TopShelfEntry) {
        guard let idx = manifest.items.firstIndex(where: { $0.id == entry.id }), idx > 0 else { return }
        manifest.items.remove(at: idx)
        manifest.items.insert(entry, at: 0)
        do {
            try TopShelfStore.save(manifest)
        } catch {
            saveError = "Couldn’t reorder backgrounds."
        }
    }

    private func clearAll() {
        manifest.items.removeAll()
        TopShelfStore.clearAllImages(keeping: manifest)
        do {
            try TopShelfStore.save(manifest)
        } catch {
            saveError = "Couldn’t clear backgrounds."
        }
    }

    // MARK: - Overview

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.tv ? 28 : 18) {
                #if os(tvOS)
                if !TopShelfStore.isUsingSharedContainer() {
                    Text("Shared App Group (\(TopShelfStore.appGroupID)) isn’t active on this build. Check Signing & Capabilities in Xcode so the Apple TV Home Screen can read your chosen backgrounds.")
                        .font(.system(size: 22))
                        .foregroundStyle(.orange)
                }
                #endif
                modeSection
                selectedSection
                if !saveError.isEmpty {
                    Text(saveError)
                        .font(Layout.tv ? .system(size: 24) : .callout)
                        .foregroundStyle(.orange)
                }
                showsSection
            }
            .padding(.horizontal, Layout.tv ? 2 : 22)
            .padding(.vertical, Layout.tv ? 6 : 16)
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: Layout.tv ? 14 : 10) {
            Text("Display mode")
                .font(Layout.tv ? .system(size: 26, weight: .semibold) : .headline)
            HStack(spacing: Layout.tv ? 14 : 10) {
                ForEach(TopShelfMode.allCases) { mode in
                    let active = manifest.mode == mode
                    let isFocused = focusedKey == "mode-\(mode.rawValue)"
                    Button { setMode(mode) } label: {
                        HStack(spacing: 8) {
                            if active {
                                Image(systemName: mode == .off ? "eye.slash" : "checkmark")
                                    .font(.system(size: Layout.tv ? 20 : 12, weight: .bold))
                            }
                            Text(mode.label)
                                .font(.system(size: Layout.tv ? 25 : 14, weight: .semibold))
                        }
                        .padding(.horizontal, Layout.tv ? 26 : 14)
                        .frame(height: Layout.tv ? 60 : 34)
                        .foregroundStyle(isFocused ? Color.black : Color.white)
                        .background(
                            isFocused ? Color.white : (active ? Color.indigo.opacity(0.62) : Color.white.opacity(0.10)),
                            in: Capsule()
                        )
                    }
                    .artworkButton()
                    .focusEffectDisabled()
                    .focused($focusedKey, equals: "mode-\(mode.rawValue)")
                }
            }
            Text(manifest.mode.detail)
                .font(Layout.tv ? .system(size: 22) : .caption)
                .foregroundStyle(.secondary)
            #if os(tvOS)
            let statusText: String = {
                let readyCount = TopShelfStore.activeItems(from: manifest).count
                let shared = TopShelfStore.isUsingSharedContainer() ? "Shared storage OK" : "No shared group"
                if let extStatus {
                    let time = extStatus.lastLoadedAt.formatted(date: .omitted, time: .shortened)
                    return "\(shared) · \(readyCount) active · Home Screen last loaded \(time) (\(extStatus.note))"
                }
                return "\(shared) · \(readyCount) active · Waiting for Apple TV Home Screen (keep Miru in the top row)"
            }()
            Text(statusText)
                .font(.system(size: 19))
                .foregroundStyle(.secondary)
            #endif
        }
    }

    private var selectedSection: some View {
        VStack(alignment: .leading, spacing: Layout.tv ? 14 : 10) {
            HStack {
                Text("Chosen backgrounds (\(manifest.items.count)/\(TopShelfStore.maxItems))")
                    .font(Layout.tv ? .system(size: 26, weight: .semibold) : .headline)
                Spacer()
                if !manifest.items.isEmpty {
                    Button("Clear all", action: clearAll)
                        .miruActions()
                        .focused($focusedKey, equals: "clear-all")
                }
            }
            if manifest.items.isEmpty {
                Text(manifest.mode == .off
                     ? "Top Shelf background is turned off."
                     : "No backgrounds picked yet. Choose a show below to browse TMDB and TVDB art cached by Plex.")
                    .font(Layout.tv ? .system(size: 23) : .callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: Layout.tv ? 18 : 12) {
                        ForEach(Array(manifest.items.enumerated()), id: \.element.id) { index, entry in
                            let cardKey = "selected-\(entry.id)"
                            let isFocused = focusedKey == cardKey
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .topLeading) {
                                    TopShelfSavedThumb(entry: entry)
                                        .frame(width: Layout.tv ? 340 : 210, height: Layout.tv ? 191 : 118)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                    HStack(spacing: 6) {
                                        Text(entry.providerBadge)
                                            .font(.system(size: Layout.tv ? 16 : 10, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(.black.opacity(0.76), in: Capsule())
                                        if manifest.mode == .single && index == 0 {
                                            Text("Active")
                                                .font(.system(size: Layout.tv ? 16 : 10, weight: .bold))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(Color.indigo.opacity(0.88), in: Capsule())
                                        }
                                    }
                                    .padding(8)
                                }
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isFocused ? Color.white : .clear, lineWidth: 4))

                                HStack {
                                    Text(entry.showTitle)
                                        .font(.system(size: Layout.tv ? 21 : 12, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                }
                                .frame(width: Layout.tv ? 340 : 210)
                                HStack(spacing: 8) {
                                    if index > 0 {
                                        Button("Make first") { moveFirst(entry) }
                                            .font(.system(size: Layout.tv ? 18 : 11, weight: .semibold))
                                            .miruActions()
                                    }
                                    Button("Remove", role: .destructive) { removeEntry(entry) }
                                        .font(.system(size: Layout.tv ? 18 : 11, weight: .semibold))
                                        .miruActions()
                                }
                            }
                            #if os(tvOS)
                            .focusSection()
                            #endif
                            .focused($focusedKey, equals: cardKey)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var showsSection: some View {
        VStack(alignment: .leading, spacing: Layout.tv ? 14 : 10) {
            HStack(spacing: 14) {
                Text("Browse show backgrounds")
                    .font(Layout.tv ? .system(size: 26, weight: .semibold) : .headline)
                Spacer()
                HStack(spacing: 10) {
                    #if os(macOS)
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search shows", text: $filterText)
                        .focused($focusedKey, equals: "search-shows")
                        .textFieldStyle(.plain)
                        .frame(width: 200)
                    #else
                    TextField("Search shows", text: $filterText)
                        .focused($focusedKey, equals: "search-shows")
                        .submitLabel(.search)
                        .frame(width: 380)
                    #endif
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .artworkButton()
                        .accessibilityLabel("Clear search")
                    }
                }
                #if os(macOS)
                .font(.callout)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Color.white.opacity(0.10), in: Capsule())
                #endif
            }
            if plex == nil {
                Text("Connect to a Plex server to browse backgrounds.")
                    .foregroundStyle(.secondary)
            } else if loadingLibrary {
                ProgressView("Loading library…")
            } else if libraryError {
                Button("Retry library") {
                    Task { await fetchLibrary() }
                }
                .miruActions()
            } else if filteredShows.isEmpty {
                Text("No shows found in your eligible anime libraries.")
                    .foregroundStyle(.secondary)
            } else if let plex {
                let columns = [GridItem(.adaptive(minimum: Layout.tv ? 170 : 120, maximum: Layout.tv ? 210 : 150), spacing: Layout.tv ? 18 : 12)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: Layout.tv ? 20 : 14) {
                    ForEach(filteredShows) { item in
                        let key = "show-\(item.id)"
                        let active = focusedKey == key
                        let count = manifest.items.filter { $0.showID == item.id }.count
                        Button {
                            selectedShow = item
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Poster(plex: plex, item: item)
                                    .overlay(alignment: .topTrailing) {
                                        if count > 0 {
                                            Text("\(count)")
                                                .font(.system(size: Layout.tv ? 18 : 11, weight: .bold))
                                                .foregroundStyle(.white)
                                                .frame(width: Layout.tv ? 34 : 22, height: Layout.tv ? 34 : 22)
                                                .background(Color.indigo, in: Circle())
                                                .padding(8)
                                        }
                                    }
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(active ? Color.white : .clear, lineWidth: 4))
                                Text(item.title)
                                    .font(.system(size: Layout.tv ? 21 : 12, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                        .artworkButton()
                        .focusEffectDisabled()
                        .focused($focusedKey, equals: key)
                    }
                }
            }
        }
    }

    // MARK: - Per-show TMDB/TVDB Background Picker

    private func showArtworkPicker(show: Plex.Item, plex: Plex) -> some View {
        VStack(alignment: .leading, spacing: Layout.tv ? 18 : 12) {
            HStack(spacing: 14) {
                Button("Shows", systemImage: "chevron.left") {
                    selectedShow = nil
                    saveError = ""
                }
                .miruActions()
                Text(show.title)
                    .font(Layout.tv ? .system(size: 32, weight: .bold) : .title3.bold())
                    .lineLimit(1)
                Spacer()
                Text("Select one or more")
                    .font(Layout.tv ? .system(size: 22) : .caption)
                    .foregroundStyle(.secondary)
            }
            if !saveError.isEmpty {
                Text(saveError)
                    .font(Layout.tv ? .system(size: 24) : .callout)
                    .foregroundStyle(.orange)
            }
            if loadingOptions {
                ProgressView("Loading TMDB & TVDB backgrounds…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !optionsError.isEmpty {
                ContentUnavailableView(optionsError, systemImage: "photo.on.rectangle")
            } else {
                let columns = [GridItem(.adaptive(minimum: Layout.tv ? 360 : 220, maximum: Layout.tv ? 460 : 300), spacing: Layout.tv ? 22 : 14)]
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: Layout.tv ? 22 : 14) {
                        ForEach(options) { option in
                            let key = option.selectionKey ?? option.thumb ?? option.id
                            let id = TopShelfStore.identifier(showID: show.id, artworkKey: key)
                            let chosen = manifest.items.contains { $0.id == id }
                            let busy = busyIDs.contains(id)
                            let focusID = "art-\(option.id)"
                            let active = focusedKey == focusID
                            let badge = TopShelfEntry(
                                id: id, showID: show.id, showTitle: show.title,
                                provider: option.provider, filename: "", artworkKey: key
                            ).providerBadge

                            Button {
                                toggle(option: option, for: show, plex: plex)
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    TopShelfOptionThumb(plex: plex, option: option)
                                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
                                            active ? Color.white : (chosen ? Color.indigo : .clear),
                                            lineWidth: active ? 4 : 3
                                        ))
                                        .overlay(alignment: .topLeading) {
                                            Text(badge)
                                                .font(.system(size: Layout.tv ? 18 : 11, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(.black.opacity(0.78), in: Capsule())
                                                .padding(10)
                                        }
                                    if busy {
                                        ProgressView()
                                            .padding(10)
                                            .background(.black.opacity(0.68), in: Circle())
                                            .padding(10)
                                    } else if chosen {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: Layout.tv ? 34 : 22))
                                            .foregroundStyle(.white, Color.indigo)
                                            .padding(10)
                                    }
                                }
                            }
                            .artworkButton()
                            .focusEffectDisabled()
                            .focused($focusedKey, equals: focusID)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(.horizontal, Layout.tv ? 2 : 22)
        .padding(.vertical, Layout.tv ? 6 : 16)
        .task(id: show.id) {
            await loadOptions(for: show, plex: plex)
        }
    }
}

private struct TopShelfSavedThumb: View {
    let entry: TopShelfEntry
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: entry.id) {
            let data = await Task.detached(priority: .utility) {
                TopShelfStore.loadImageData(for: entry)
            }.value
            if let data {
                image = PlatformImage(data: data)
            }
        }
    }
}

private struct TopShelfOptionThumb: View {
    let plex: Plex
    let option: Plex.ArtworkOption
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: option.id) {
            guard let path = option.thumb ?? option.selectionKey else { return }
            if let cached = plex.cachedArtworkPreview(path, wide: true), let loaded = PlatformImage(data: cached) {
                image = loaded
                return
            }
            if let data = try? await plex.artworkPreview(path, wide: true), !Task.isCancelled {
                image = PlatformImage(data: data)
            }
        }
    }
}
