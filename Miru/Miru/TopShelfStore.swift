import Foundation
#if os(tvOS)
import TVServices
#endif

enum TopShelfMode: String, Codable, CaseIterable, Identifiable {
    case cycle
    case single
    case off

    var id: String { rawValue }
    var label: String {
        switch self {
        case .cycle: "Cycle"
        case .single: "Single"
        case .off: "None"
        }
    }
    var detail: String {
        switch self {
        case .cycle: "Rotate through your chosen backgrounds on the Apple TV Home Screen."
        case .single: "Show only your first chosen background."
        case .off: "Don’t show a custom Top Shelf background."
        }
    }
}

struct TopShelfEntry: Codable, Hashable, Identifiable {
    let id: String
    let showID: String
    let showTitle: String
    let provider: String?
    let filename: String
    let artworkKey: String
    var sourceURL: String? = nil

    var providerBadge: String {
        guard let raw = provider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return "Plex"
        }
        if raw.contains("themoviedb") || raw == "tmdb" { return "TMDB" }
        if raw.contains("thetvdb") || raw == "tvdb" { return "TVDB" }
        if raw.contains("fanart") { return "Fanart" }
        if raw.contains("local") { return "Local" }
        return raw.uppercased()
    }
}

struct TopShelfStatus: Codable, Equatable {
    let lastLoadedAt: Date
    let itemCount: Int
    let mode: TopShelfMode
    let usedSharedContainer: Bool
    let note: String
}

struct TopShelfManifest: Codable, Equatable {
    var mode: TopShelfMode
    var items: [TopShelfEntry]
    var updatedAt: Date

    static let empty = TopShelfManifest(mode: .cycle, items: [], updatedAt: .distantPast)
}

enum TopShelfStore {
    static let appGroupID = "group.com.dalgleishgx.miru.public"
    private static let folderName = "TopShelf"
    private static let imagesFolderName = "backgrounds"
    private static let manifestFileName = "manifest.json"
    private static let statusFileName = "status.json"
    static let maxItems = 12

    static let trustedArtworkHosts: Set<String> = [
        "image.tmdb.org",
        "images.plex.tv",
        "metadata-static.plex.tv",
        "artworks.thetvdb.com"
    ]

    static func trustedSourceURL(from raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              trustedArtworkHosts.contains(host) else { return nil }
        return url.absoluteString
    }

    /// Safe deterministic filename derived from an artwork key so extensions never collide or traverse paths.
    static func filename(for id: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "bg-%016llx.jpg", hash)
    }

    static func identifier(showID: String, artworkKey: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in "\(showID)|\(artworkKey)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    static func isUsingSharedContainer(fileManager: FileManager = .default) -> Bool {
        #if os(tvOS)
        return fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
        #else
        return true
        #endif
    }

    static func rootURL(fileManager: FileManager = .default) -> URL? {
        #if os(tvOS)
        // On tvOS, only Library/Caches is writable inside both the app sandbox and App Group containers.
        if let shared = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return shared
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Caches", isDirectory: true)
                .appendingPathComponent(folderName, isDirectory: true)
        }
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return caches
            .appendingPathComponent("Miru", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        #else
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support
            .appendingPathComponent("Miru", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        #endif
    }

    static func imagesURL(fileManager: FileManager = .default) -> URL? {
        rootURL(fileManager: fileManager)?.appendingPathComponent(imagesFolderName, isDirectory: true)
    }

    static func imageURL(for entry: TopShelfEntry, fileManager: FileManager = .default) -> URL? {
        guard !entry.filename.contains("/"), !entry.filename.contains("..") else { return nil }
        return imagesURL(fileManager: fileManager)?.appendingPathComponent(entry.filename)
    }

    static func load(fileManager: FileManager = .default) -> TopShelfManifest {
        guard let url = rootURL(fileManager: fileManager)?.appendingPathComponent(manifestFileName),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TopShelfManifest.self, from: data) else {
            return .empty
        }
        return decoded
    }

    static func save(_ manifest: TopShelfManifest, fileManager: FileManager = .default) throws {
        guard let root = rootURL(fileManager: fileManager) else { return }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var copy = manifest
        copy.updatedAt = Date()
        let data = try JSONEncoder().encode(copy)
        let target = root.appendingPathComponent(manifestFileName)
        try data.write(to: target, options: .atomic)
        notifySystem()
    }

    static func saveImage(_ data: Data, for entry: TopShelfEntry, fileManager: FileManager = .default) throws {
        guard let dir = imagesURL(fileManager: fileManager) else { return }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(entry.filename)
        try data.write(to: target, options: .atomic)
    }

    static func removeImage(for entry: TopShelfEntry, fileManager: FileManager = .default) {
        guard let url = imageURL(for: entry, fileManager: fileManager) else { return }
        try? fileManager.removeItem(at: url)
    }

    static func clearAllImages(keeping manifest: TopShelfManifest, fileManager: FileManager = .default) {
        guard let dir = imagesURL(fileManager: fileManager),
              let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let keep = Set(manifest.items.map(\.filename))
        for file in files where !keep.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    static func loadImageData(for entry: TopShelfEntry, fileManager: FileManager = .default) -> Data? {
        guard let url = imageURL(for: entry, fileManager: fileManager) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func saveStatus(_ status: TopShelfStatus, fileManager: FileManager = .default) {
        guard let root = rootURL(fileManager: fileManager) else { return }
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(status) else { return }
        try? data.write(to: root.appendingPathComponent(statusFileName), options: .atomic)
    }

    static func loadStatus(fileManager: FileManager = .default) -> TopShelfStatus? {
        guard let url = rootURL(fileManager: fileManager)?.appendingPathComponent(statusFileName),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TopShelfStatus.self, from: data) else {
            return nil
        }
        return decoded
    }

    static func activeItems(from manifest: TopShelfManifest, fileManager: FileManager = .default) -> [TopShelfEntry] {
        guard manifest.mode != .off else { return [] }
        let existing = manifest.items.filter { entry in
            if let url = imageURL(for: entry, fileManager: fileManager),
               fileManager.fileExists(atPath: url.path) {
                return true
            }
            return trustedSourceURL(from: entry.sourceURL) != nil
        }
        switch manifest.mode {
        case .off: return []
        case .single: return Array(existing.prefix(1))
        case .cycle: return existing
        }
    }

    static func deepLinkURL(for entry: TopShelfEntry) -> URL? {
        var components = URLComponents()
        components.scheme = "miru"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "id", value: entry.showID)]
        return components.url
    }

    static func notifySystem() {
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }
}
