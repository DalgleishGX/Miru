import Foundation
import Observation
import CryptoKit

@MainActor @Observable final class Favourites {
    private var key = ""
    private var mapKey = ""
    private var aniMap:[String:Set<Int>] = [:]
    private var aniFavorites:[AniList.FavouriteAnime] = []
    private var aniIDs:Set<Int> = []
    private var aniToken:String?
    private var hasSynced = false
    private(set) var syncError: String?
    private(set) var syncing = false
    private var syncID = UUID()
    var hasRemoteFavorites: Bool { !aniFavorites.isEmpty }
    private(set) var ids:Set<String> = []

    func restore(server:String, token:String? = nil) {
        key = "favourites." + server
        mapKey = "favourites.anilist.map." + server
        ids = Set(UserDefaults.standard.stringArray(forKey:key) ?? [])
        let raw = UserDefaults.standard.dictionary(forKey:mapKey) ?? [:]
        aniMap = raw.compactMapValues { value -> Set<Int>? in
            if let old = value as? Int { return [old] }
            return (value as? [Int]).map { Set($0) }
        }
        let normalized = token?.isEmpty == false ? token : nil
        if aniToken != normalized {
            syncID = UUID()
            syncing = false
            syncError = nil
            aniToken = normalized
            aniFavorites = []
            aniIDs = []
            hasSynced = false
        }
    }

    private var pending: Set<String> = []

    private func updateShelf(_ id:String) {
        if let matches = aniMap[id], !matches.isDisjoint(with: aniIDs) {
            ids.insert(id)
        } else {
            ids.remove(id)
        }
    }

    func toggle(_ id:String, aniListID:Int? = nil) {
        guard !pending.contains(id) else { return }
        let desired = !ids.contains(id)
        if let aniListID, aniMap[id,default:[]].insert(aniListID).inserted { persistMap() }
        let known = aniMap[id] ?? []
        let targets: [Int]
        if desired {
            // Adding a show needs just one AniList entry. Never favorite every season.
            targets = (aniListID ?? known.min()).map { [$0] } ?? []
        } else {
            targets = known.intersection(aniIDs).sorted()
        }
        if desired { ids.insert(id) } else { ids.remove(id) }
        persistIDs()
        guard let token = aniToken, !targets.isEmpty, hasSynced else { return }
        pending.insert(id)
        Task {
            defer { pending.remove(id) }
            for remoteID in targets {
                guard aniToken == token, aniIDs.contains(remoteID) != desired else { continue }
                do {
                    try await AniList.toggleFavourite(animeID:remoteID,token:token)
                    guard aniToken == token else { return }
                    if desired { aniIDs.insert(remoteID) } else { aniIDs.remove(remoteID) }
                } catch {
                    guard aniToken == token else { return }
                    syncError = "Couldn’t update AniList favorites. " + error.localizedDescription
                    break
                }
            }
            guard aniToken == token else { return }
            updateShelf(id)
            persistIDs()
        }
    }

    func recordMatch(plexID:String, aniListID:Int) {
        if aniMap[plexID,default:[]].insert(aniListID).inserted { persistMap() }
        guard hasSynced, !pending.contains(plexID) else { return }
        updateShelf(plexID)
        persistIDs()
    }

    func syncFromAniList(token:String?, library:[Plex.Item]) async {
        let normalized = token?.isEmpty == false ? token : nil
        guard let normalized else {
            aniToken = nil
            aniFavorites = []
            aniIDs = []
            hasSynced = false
            return
        }
        let request = UUID()
        syncID = request
        syncing = true
        syncError = nil
        defer { if syncID == request { syncing = false } }
        aniToken = normalized
        do {
            let list = try await AniList.favouriteAnime(token:normalized)
            guard !Task.isCancelled, syncID == request, aniToken == normalized else { return }
            aniFavorites = list
            aniIDs = Set(list.map(\.id))
            hasSynced = true
            reconcile(library:library)
        } catch {
            guard !Task.isCancelled, syncID == request, aniToken == normalized else { return }
            syncError = "Couldn’t load AniList favorites. " + error.localizedDescription
        }
    }

    func reconcile(library:[Plex.Item]) {
        guard hasSynced else { return }
        var mapChanged = false
        if !library.isEmpty && !aniFavorites.isEmpty {
            var byTitle = [String:[String:Plex.Item]]()
            for item in library {
                for title in [item.title,item.originalTitle].compactMap({ $0 }) {
                    let key = SeasonMatch.clean(title)
                    if !key.isEmpty { byTitle[key,default:[:]][item.id] = item }
                }
            }
            for fav in aniFavorites {
                let series = ["TV","TV_SHORT","ONA"].contains(fav.format ?? "")
                let exact = Set(fav.allTitles.map(SeasonMatch.clean))
                let roots = series ? Set(fav.allTitles.map { SeasonLanding.titleParts($0).name }) : exact
                var candidates = [String:Plex.Item]()
                for key in roots.union(exact) {
                    guard let hits = byTitle[key] else { continue }
                    for (id,item) in hits {
                        if series && item.type != "show" { continue }
                        if fav.format == "MOVIE" && item.type != "movie" { continue }
                        candidates[id] = item
                    }
                }
                if candidates.count > 1, let year = fav.seasonYear {
                    candidates = candidates.filter { $0.value.year == year }
                }
                guard candidates.count == 1, let id = candidates.keys.first else { continue }
                if aniMap[id,default:[]].insert(fav.id).inserted { mapChanged = true }
            }
        }
        if mapChanged { persistMap() }

        var idsChanged = false
        for (plexID, matches) in aniMap where !pending.contains(plexID) {
            if !matches.isDisjoint(with: aniIDs) {
                if ids.insert(plexID).inserted { idsChanged = true }
            } else {
                if ids.remove(plexID) != nil { idsChanged = true }
            }
        }
        if idsChanged { persistIDs() }
    }

    private func persistIDs() {
        guard !key.isEmpty else { return }
        UserDefaults.standard.set(ids.sorted(),forKey:key)
    }

    private func persistMap() {
        guard !mapKey.isEmpty else { return }
        UserDefaults.standard.set(aniMap.mapValues { $0.sorted() },forKey:mapKey)
    }


}



struct Anime: Codable, Identifiable, Hashable {
    struct Title: Codable, Hashable { let english, romaji: String?; var native: String? }
    struct Cover: Codable, Hashable { let large: URL? }
    struct Entry: Codable, Hashable {
        var id: Int? = nil
        let status: String?
        let progress: Int?
        var score: Double? = nil
    }
    var mediaListEntry: Entry?
    let id: Int
    let title: Title
    let coverImage: Cover?
    let bannerImage: URL?
    let seasonYear, episodes, averageScore: Int?
    let genres: [String]
    let description: String?
    var premiere:Premiere? = nil
    var broadcastStatus:String? = nil
    var format:String? = nil
    var synonyms: [String]? = nil
    var name: String { title.english ?? title.romaji ?? "Untitled" }
    var info: String {
        [seasonYear.map(String.init), episodes.map { "\($0) episodes" }, averageScore.map { "\($0)% score" }].compactMap { $0 }.joined(separator: "   ·   ")
    }
}

enum AniListStatus: String, CaseIterable, Identifiable, Codable {
    case current = "CURRENT"
    case completed = "COMPLETED"
    case paused = "PAUSED"
    case dropped = "DROPPED"
    case planning = "PLANNING"
    case repeating = "REPEATING"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .current: "Watching"
        case .completed: "Completed"
        case .paused: "Paused"
        case .dropped: "Dropped"
        case .planning: "Planning"
        case .repeating: "Rewatching"
        }
    }
}

struct AniListEntry: Decodable, Identifiable, Hashable {
    let id: Int
    var status: AniListStatus?
    var progress: Int?
    var score: Double?
    let media: Anime
}

struct ThreadContentBlock: Identifiable, Hashable {
    enum Kind: Hashable {
        case text(String)
        case image(URL)
    }
    let id: Int
    let kind: Kind
}

struct AniListThread: Decodable, Identifiable, Hashable {
    struct Author: Decodable, Hashable {
        let name: String?
        let avatar: Avatar?
        struct Avatar: Decodable, Hashable { let medium: URL? }
    }
    struct Category: Decodable, Hashable { let name: String? }
    let id: Int
    let title: String?
    let body: String?
    let replyCount: Int?
    let viewCount: Int?
    let likeCount: Int?
    let isSticky: Bool?
    let repliedAt: Int?
    let createdAt: Int?
    let siteUrl: URL?
    let user: Author?
    let replyUser: Author?
    let categories: [Category]?
    var seasonTag: String?

    enum CodingKeys: String, CodingKey {
        case id, title, body, replyCount, viewCount, likeCount, isSticky, repliedAt, createdAt, siteUrl, user, replyUser, categories
    }

    var cleanBody: String {
        Self.clean(body ?? "")
    }

    var contentBlocks: [ThreadContentBlock] {
        Self.parseBlocks(body ?? "")
    }

    static func parseBlocks(_ raw: String) -> [ThreadContentBlock] {
        // Normalize spoiler blocks first, and convert markdown / AniList / HTML image tags into tokens.
        let patterns: [(String, String)] = [
            (#"!\[[^\]]*\]\((https?://[^)\s]+)\)"#, "\n[[IMG:$1]]\n"),
            (#"(?i)img\d*%?\((https?://[^)\s]+)\)"#, "\n[[IMG:$1]]\n"),
            (#"(?i)<img[^>]+src\s*=\s*["'](https?://[^"']+)["'][^>]*>"#, "\n[[IMG:$1]]\n")
        ]
        var working = raw.replacingOccurrences(of:#"(?s)~!.*?(!~|$)"#,with:"[Spoiler hidden]",options:.regularExpression)
        for (pattern, replacement) in patterns {
            working = working.replacingOccurrences(of:pattern,with:replacement,options:.regularExpression)
        }
        working = working
            .replacingOccurrences(of:#"\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
            .replacingOccurrences(of:"**",with:"")
            .replacingOccurrences(of:"__",with:"")
            .replacingOccurrences(of:"<br\\s*/?>",with:"\n",options:.regularExpression)
            .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)

        var blocks: [ThreadContentBlock] = []
        var buffer: [String] = []
        var nextID = 0
        func flushText() {
            let text = buffer.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
            buffer.removeAll()
            if !text.isEmpty {
                blocks.append(ThreadContentBlock(id:nextID,kind:.text(text)))
                nextID += 1
            }
        }
        for line in working.components(separatedBy:.newlines) {
            let trimmed = line.trimmingCharacters(in:.whitespaces)
            if trimmed.hasPrefix("[[IMG:"), trimmed.hasSuffix("]]") {
                flushText()
                let urlText = String(trimmed.dropFirst(6).dropLast(2))
                if let url = URL(string:urlText), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                    blocks.append(ThreadContentBlock(id:nextID,kind:.image(url)))
                    nextID += 1
                }
            } else {
                buffer.append(line)
            }
        }
        flushText()
        return blocks
    }

    static func clean(_ raw: String) -> String {
        raw.replacingOccurrences(of:#"(?s)~!.*?(!~|$)"#,with:"[Spoiler hidden]",options:.regularExpression)
            .replacingOccurrences(of:#"!\[[^\]]*\]\((https?://[^)\s]+)\)"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"(?i)img\d*%?\((https?://[^)\s]+)\)"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"(?i)<img[^>]*>"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
            .replacingOccurrences(of:"**",with:"")
            .replacingOccurrences(of:"__",with:"")
            .replacingOccurrences(of:"<br\\s*/?>",with:"\n",options:.regularExpression)
            .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct AniListComment: Decodable, Identifiable, Hashable {
    let id: Int
    let comment: String?
    let likeCount: Int?
    let createdAt: Int?
    let user: AniListThread.Author?
    var cleanComment: String { AniListThread.clean(comment ?? "") }
    var contentBlocks: [ThreadContentBlock] { AniListThread.parseBlocks(comment ?? "") }
}

struct AniListDetail: Decodable, Identifiable, Hashable {
    var isAdult:Bool? = nil
    var type:String? = nil
    struct Trailer: Decodable, Hashable {
        let id: String?
        let site: String?
        let thumbnail: URL?
        var watchURL: URL? {
            guard let id, !id.isEmpty else { return nil }
            switch site?.lowercased() {
            case "youtube": return URL(string:"https://www.youtube.com/watch?v=\(id)")
            case "dailymotion": return URL(string:"https://www.dailymotion.com/video/\(id)")
            default: return nil
            }
        }
        var tvAppURLs: [URL] {
            guard let id, !id.isEmpty else { return [] }
            if site?.lowercased() == "youtube" {
                return [
                    URL(string:"youtube://watch?v=\(id)"),
                    URL(string:"vnd.youtube://\(id)"),
                    URL(string:"https://www.youtube.com/watch?v=\(id)")
                ].compactMap { $0 }
            }
            return [watchURL].compactMap { $0 }
        }
    }
    struct Studios: Decodable, Hashable {
        struct Studio: Decodable, Hashable { let name: String }
        let nodes: [Studio]
    }
    struct Airing: Decodable, Hashable {
        let episode: Int?
        let airingAt: Int?
    }
    let id: Int
    let title: Anime.Title
    let format: String?
    let status: String?
    let season: String?
    let seasonYear: Int?
    let episodes: Int?
    let duration: Int?
    let source: String?
    let averageScore: Int?
    let meanScore: Int?
    let popularity: Int?
    let genres: [String]?
    let description: String?
    let siteUrl: URL?
    let trailer: Trailer?
    struct Tag:Decodable,Hashable {
        let name:String
        let rank:Int?
        let isGeneralSpoiler:Bool?
        let isMediaSpoiler:Bool?
        var spoiler:Bool { isGeneralSpoiler == true || isMediaSpoiler == true }
    }
    var tags:[Tag]? = nil
    func rankedTags(showSpoilers:Bool) -> [Tag] {
        (tags ?? []).filter { showSpoilers || !$0.spoiler }
            .sorted { ($0.rank ?? -1) > ($1.rank ?? -1) }
    }
    let studios: Studios?
    var premiere:Premiere? = nil
    let nextAiringEpisode: Airing?
    let coverImage: Anime.Cover?
    let bannerImage: URL?

    var cleanDescription: String { AniListThread.clean(description ?? "") }
    var trailerURL: URL? { trailer?.watchURL }
    var mainStudio: String? { studios?.nodes.first?.name }
    var formatLabel: String? {
        switch format {
        case "TV": "TV Series"
        case "TV_SHORT": "TV Short"
        case "MOVIE": "Movie"
        case "SPECIAL": "Special"
        case "OVA": "OVA"
        case "ONA": "ONA"
        default: format?.replacingOccurrences(of:"_",with:" ").capitalized
        }
    }
    var statusLabel: String? {
        switch status {
        case "FINISHED": "Finished"
        case "RELEASING": "Airing"
        case "NOT_YET_RELEASED": "Upcoming"
        case "CANCELLED": "Cancelled"
        case "HIATUS": "Hiatus"
        default: status?.replacingOccurrences(of:"_",with:" ").capitalized
        }
    }
    var sourceLabel: String? {
        source?.replacingOccurrences(of:"_",with:" ").capitalized
    }
}

enum AniList {
    private struct Response: Decodable {
        struct DataNode: Decodable {
            struct PageNode: Decodable { let media: [Anime] }
            let Page: PageNode
        }
        let data: DataNode
    }
    static func viewerID(_ token:String) async throws -> Int {
        struct Response: Decodable {
            struct Node: Decodable {
                struct User: Decodable { let id: Int }
                let Viewer: User
            }
            let data: Node
        }
        let result:Response = try await request("query { Viewer { id } }", [:], token)
        return result.data.Viewer.id
    }

    static func viewer(_ token:String) async throws -> String {
        struct Response: Decodable {
            struct Node: Decodable {
                struct User: Decodable { let name: String }
                let Viewer: User
            }
            let data: Node
        }
        let result:Response = try await request("query { Viewer { name } }", [:], token)
        return result.data.Viewer.name
    }

    struct ViewerProfile: Sendable {
        let name: String
        let avatar: URL?
    }

    static func viewerProfile(_ token:String) async throws -> ViewerProfile {
        struct Response: Decodable {
            struct Node: Decodable {
                struct User: Decodable {
                    struct Avatar: Decodable { let large, medium: URL? }
                    let name: String
                    let avatar: Avatar?
                }
                let Viewer: User
            }
            let data: Node
        }
        let result:Response = try await request("query { Viewer { name avatar { large medium } } }", [:], token)
        let user = result.data.Viewer
        return ViewerProfile(name:user.name,avatar:user.avatar?.large ?? user.avatar?.medium)
    }

    static func watchList(token:String, statuses:[AniListStatus] = [.current,.planning,.paused]) async throws -> [AniListEntry] {
        struct Response:Decodable {
            struct DataNode:Decodable {
                struct Collection:Decodable {
                    struct List:Decodable { let entries:[AniListEntry] }
                    let lists:[List]
                    let hasNextChunk:Bool?
                }
                let MediaListCollection:Collection
            }
            let data:DataNode
        }
        let userID = try await viewerID(token)
        let query = """
        query ($userId:Int!, $statuses:[MediaListStatus], $chunk:Int!) {
          MediaListCollection(userId:$userId, type:ANIME, status_in:$statuses, sort:UPDATED_TIME_DESC, chunk:$chunk, perChunk:500) {
            hasNextChunk
            lists {
              entries {
                id status progress score
                media {
                  id title { english romaji native } synonyms coverImage { large }
                  seasonYear episodes genres format broadcastStatus:status premiere:startDate { year month day }
                }
              }
            }
          }
        }
        """
        var chunk = 1
        var entries:[AniListEntry] = []
        var seen = Set<Int>()
        while true {
            try Task.checkCancellation()
            let result:Response = try await request(query,["userId":userID,"statuses":statuses.map(\.rawValue),"chunk":chunk],token)
            let page = result.data.MediaListCollection
            let batch = page.lists.flatMap(\.entries)
            // A title can also occur in custom lists. Count each media ID just once.
            entries += batch.filter { seen.insert($0.media.id).inserted }
            guard page.hasNextChunk == true, !batch.isEmpty else { return entries }
            chunk += 1
        }
    }

    static func updateProgress(mediaID:Int, progress:Int, status:AniListStatus? = nil, token:String) async throws -> Anime.Entry {
        struct Response: Decodable {
            struct DataNode: Decodable {
                let SaveMediaListEntry: Anime.Entry
            }
            let data: DataNode
        }
        let query = """
        mutation ($mediaId: Int, $progress: Int, $status: MediaListStatus) {
          SaveMediaListEntry(mediaId: $mediaId, progress: $progress, status: $status) {
            id status progress score
          }
        }
        """
        var variables:[String:Any] = ["mediaId":mediaID,"progress":max(0,progress)]
        if let status { variables["status"] = status.rawValue }
        let result:Response = try await request(query, variables, token)
        return result.data.SaveMediaListEntry
    }

    enum ScoreFormat: String, Codable, Sendable {
        case point100 = "POINT_100"
        case point10Decimal = "POINT_10_DECIMAL"
        case point10 = "POINT_10"
        case point5 = "POINT_5"
        case point3 = "POINT_3"

        /// Formats a score stored in AniList's viewer-specific format.
        func format(_ score: Double?) -> String? {
            guard let score, score > 0 else { return nil }
            switch self {
            case .point100: return "\(Int(score.rounded()))/100"
            case .point10Decimal:
                let rounded = (score * 10).rounded() / 10
                return rounded.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(rounded))/10" : String(format: "%.1f/10", rounded)
            case .point10: return "\(Int(score.rounded()))/10"
            case .point5: return "\(Int(score.rounded()))/5"
            case .point3:
                switch Int(score.rounded()) {
                case 3: return "Good"
                case 2: return "Fine"
                default: return "Bad"
                }
            }
        }

        /// Choices as `(label, scoreRaw)` where `scoreRaw` is always 0...100 for AniList's API.
        var choices: [(label: String, raw: Int)] {
            switch self {
            case .point3:
                return [("Unrated", 0), ("Good", 85), ("Fine", 50), ("Bad", 20)]
            case .point5:
                return [("Unrated", 0)] + (1...5).reversed().map { ("\($0)/5 ★", $0 * 20) }
            case .point10, .point10Decimal, .point100:
                return [("Unrated", 0)] + (1...10).reversed().map { ("\($0)/10", $0 * 10) }
            }
        }
    }

    /// Reads the signed-in user's AniList scoring format (defaults to POINT_10 if unavailable).
    static func scoreFormat(token: String) async -> ScoreFormat {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct Viewer: Decodable {
                    struct Options: Decodable { let scoreFormat: String? }
                    let mediaListOptions: Options?
                }
                let Viewer: Viewer
            }
            let data: DataNode
        }
        let query = "query { Viewer { mediaListOptions { scoreFormat } } }"
        guard let result: Response = try? await request(query, [:], token),
              let raw = result.data.Viewer.mediaListOptions?.scoreFormat,
              let format = ScoreFormat(rawValue: raw) else {
            return .point10
        }
        return format
    }

    struct FavouriteAnime: Decodable, Sendable, Identifiable {
        let id: Int
        let title: Anime.Title
        let synonyms: [String]?
        let seasonYear: Int?
        let format: String?
        var allTitles: [String] {
            var list: [String] = []
            if let english = title.english, !english.isEmpty { list.append(english) }
            if let romaji = title.romaji, !romaji.isEmpty { list.append(romaji) }
            if let native = title.native, !native.isEmpty { list.append(native) }
            if let synonyms { list.append(contentsOf: synonyms) }
            return list
        }
    }

    static func favouriteAnime(token:String) async throws -> [FavouriteAnime] {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct ViewerNode: Decodable {
                    struct FavouritesNode: Decodable {
                        struct PageInfo: Decodable { let hasNextPage: Bool? }
                        struct AnimeNode: Decodable {
                            let pageInfo: PageInfo?
                            let nodes: [FavouriteAnime?]
                        }
                        let anime: AnimeNode
                    }
                    let favourites: FavouritesNode
                }
                let Viewer: ViewerNode
            }
            let data: DataNode
        }
        let query = """
        query ($page: Int, $perPage: Int) {
          Viewer {
            favourites {
              anime(page: $page, perPage: $perPage) {
                pageInfo { hasNextPage }
                nodes {
                  id
                  title { english romaji native }
                  synonyms
                  seasonYear
                  format
                }
              }
            }
          }
        }
        """
        var collected: [FavouriteAnime] = []
        var page = 1
        var seen = Set<Int>()
        while true {
            try Task.checkCancellation()
            let result: Response = try await request(query, ["page": page, "perPage": 50], token)
            let anime = result.data.Viewer.favourites.anime
            let nodes = anime.nodes.compactMap { $0 }
            let fresh = nodes.filter { seen.insert($0.id).inserted }
            collected.append(contentsOf: fresh)
            if !(anime.pageInfo?.hasNextPage ?? (anime.nodes.count == 50)) { break }
            guard !fresh.isEmpty else { throw Plex.StreamFailure("AniList returned an incomplete favorites page.") }
            page += 1
        }
        return collected
    }

    static func toggleFavourite(animeID:Int, token:String) async throws {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct ToggleResult: Decodable {
                    struct AnimePage: Decodable {
                        struct PageInfo: Decodable { let total: Int? }
                        let pageInfo: PageInfo?
                    }
                    let anime: AnimePage?
                }
                let ToggleFavourite: ToggleResult?
            }
            let data: DataNode
        }
        let query = """
        mutation ($animeId: Int) {
          ToggleFavourite(animeId: $animeId) {
            anime { pageInfo { total } }
          }
        }
        """
        let _: Response = try await request(query, ["animeId": animeID], token)
    }

    static func updateScore(mediaID: Int, scoreRaw: Int, token: String) async throws -> Anime.Entry {
        struct Response: Decodable {
            struct DataNode: Decodable {
                let SaveMediaListEntry: Anime.Entry
            }
            let data: DataNode
        }
        let query = """
        mutation ($mediaId: Int, $scoreRaw: Int) {
          SaveMediaListEntry(mediaId: $mediaId, scoreRaw: $scoreRaw) {
            id status progress score
          }
        }
        """
        let clamped = max(0, min(100, scoreRaw))
        let result: Response = try await request(query, ["mediaId": mediaID, "scoreRaw": clamped], token)
        return result.data.SaveMediaListEntry
    }

    static func deleteEntry(id:Int, token:String) async throws {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct Result: Decodable { let deleted: Bool }
                let DeleteMediaListEntry: Result
            }
            let data: DataNode
        }
        let query = "mutation ($id: Int) { DeleteMediaListEntry(id: $id) { deleted } }"
        let _:Response = try await request(query, ["id":id], token)
    }

    static func threads(mediaID:Int, seasonTag:String? = nil, limit:Int = 10) async throws -> [AniListThread] {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct PageNode: Decodable { let threads: [AniListThread] }
                let Page: PageNode
            }
            let data: DataNode
        }
        let query = """
        query ($mediaId: Int, $perPage: Int) {
          Page(page: 1, perPage: $perPage) {
            threads(mediaCategoryId: $mediaId, sort: [IS_STICKY, REPLIED_AT_DESC]) {
              id title body(asHtml: false) replyCount viewCount likeCount isSticky repliedAt createdAt siteUrl
              user { name avatar { medium } }
              replyUser { name }
              categories { name }
            }
          }
        }
        """
        let result:Response = try await request(query, ["mediaId":mediaID,"perPage":limit], nil)
        return result.data.Page.threads.map { thread in
            var copy = thread
            copy.seasonTag = seasonTag
            return copy
        }
    }

    static func threadComments(threadID:Int, limit:Int = 25) async throws -> [AniListComment] {
        struct Response: Decodable {
            struct DataNode: Decodable {
                struct PageNode: Decodable { let threadComments: [AniListComment] }
                let Page: PageNode
            }
            let data: DataNode
        }
        let query = """
        query ($threadId: Int, $perPage: Int) {
          Page(page: 1, perPage: $perPage) {
            threadComments(threadId: $threadId) {
              id comment(asHtml: false) likeCount createdAt
              user { name avatar { medium } }
            }
          }
        }
        """
        let result:Response = try await request(query, ["threadId":threadID,"perPage":limit], nil)
        return result.data.Page.threadComments
    }

    static func mediaDetails(id:Int) async throws -> AniListDetail {
        struct Response: Decodable {
            struct DataNode: Decodable { let Media: AniListDetail }
            let data: DataNode
        }
        let query = """
        query ($id: Int) {
          Media(id: $id, type: ANIME) {
            id format status season seasonYear episodes duration source premiere:startDate { year month day }
            averageScore meanScore popularity genres description(asHtml: false) siteUrl
            title { english romaji native }
            coverImage { large } bannerImage
            trailer { id site thumbnail }
            tags { name rank isGeneralSpoiler isMediaSpoiler }
            studios(isMain: true) { nodes { name } }
            nextAiringEpisode { episode airingAt }
          }
        }
        """
        let result:Response = try await request(query, ["id":id], nil)
        return result.data.Media
    }

    static func match(_ text:String, id:Int?, token:String?) async throws -> [Anime] {
        let query = """
        query ($search: String, $id: Int) {
          Page(page: 1, perPage: 10) {
            media(type: ANIME, search: $search, id: $id, sort: SEARCH_MATCH) {
              id title { english romaji } coverImage { large } bannerImage
              seasonYear episodes averageScore genres description(asHtml: false)
              \(token == nil ? "" : "mediaListEntry { id status progress score }")
            }
          }
        }
        """
        var variables:[String:Any] = ["search":text]
        if let id { variables = ["id":id] }
        let response: Response = try await request(query, variables, token)
        return response.data.Page.media
    }

    private struct ErrorPayload: Decodable {
        struct Entry: Decodable { let message: String? }
        let errors: [Entry]?
    }

    static func request<T:Decodable>(_ query:String,_ variables:[String:Any],_ token:String?) async throws -> T {
        var request = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField:"Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query":query, "variables":variables] as [String:Any])
        let (data, response) = try await Plex.session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let detail = (try? JSONDecoder().decode(ErrorPayload.self, from: data))?.errors?.compactMap(\.message).first
            if let detail, !detail.isEmpty {
                throw Plex.StreamFailure("AniList error (HTTP \(code)): \(detail)")
            }
            throw Plex.StreamFailure("AniList rejected the request (HTTP \(code)).")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// Never forward it to redirected hosts.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Plex {
    struct Section: Decodable, Identifiable {
        let key, title, type: String
        var id: String { key }
        var category:String {
            return type == "show" ? "Television" : "Movies"
        }
        var isAnime: Bool {
            guard type == "show" || type == "movie" else { return false }
            let label = title.trimmingCharacters(in:.whitespacesAndNewlines)
            return label.range(of:#"^anime\s+\(\s*[^()\s][^()]*\)$"#,options:[.regularExpression,.caseInsensitive]) != nil
        }
    }
    struct LibrarySelection: Equatable {
        var tv = "auto"
        var movies = "auto"

        init(server: String) {
            let saved = UserDefaults.standard.dictionary(forKey: "plex.sections." + server)
            tv = saved?["show"] as? String ?? "auto"
            movies = saved?["movie"] as? String ?? "auto"
        }

        func save(server: String) {
            UserDefaults.standard.set(["show":tv, "movie":movies], forKey: "plex.sections." + server)
        }

        static func choices(_ available: [Section], type: String, current: String) -> [(String,String)] {
            let matching = available.filter { $0.type == type }
            var result = [("auto","Automatic"),("all","All"),("none","None")]
            result += matching.map { ($0.key,$0.title) }
            if !result.contains(where: { $0.0 == current }) { result.append((current,"Unavailable")) }
            return result
        }

        func selected(_ available: [Section]) -> [Section] {
            let preferred = Set(available.filter { $0.isAnime }.map(\.type))
            return available.filter { section in
                guard section.type == "show" || section.type == "movie" else { return false }
                switch section.type == "show" ? tv : movies {
                case "auto": return !preferred.contains(section.type) || section.isAnime
                case "all": return true
                case "none": return false
                case let key: return section.key == key
                }
            }
        }
    }
    struct ArtworkRef: Decodable, Hashable {
        let alt, type, url: String?
    }
    struct ArtworkOption: Decodable, Identifiable, Hashable {
        let key: String?
        let ratingKey: String?
        let thumb: String?
        let selected: Bool?
        let provider: String?
        var id: String { ratingKey ?? key ?? thumb ?? UUID().uuidString }
        var selectionKey: String? { ratingKey ?? key }
    }
    enum ArtworkKind: String, CaseIterable, Identifiable {
        case art = "arts"
        case poster = "posters"
        case clearLogo = "clearLogos"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .art: "Background"
            case .poster: "Poster"
            case .clearLogo: "Logo"
            }
        }
        var target: String {
            switch self {
            case .art: "art"
            case .poster: "poster"
            case .clearLogo: "clearLogo"
            }
        }
    }
    struct Item: Decodable, Identifiable {
        let parentRatingKey,grandparentRatingKey:String?
        let ratingKey, title: String
        let year: Int?
        let thumb, art, theme, summary, type, subtype: String?
        let Image: [ArtworkRef]?
        let originallyAvailableAt, originalTitle: String?
        let index, parentIndex, viewOffset, duration, viewCount, addedAt, lastViewedAt, leafCount, viewedLeafCount: Int?
        struct ExtrasContainer: Decodable { let Metadata: [Item]? }
        let Extras: ExtrasContainer?
        var clearLogo: String? { Image?.first { $0.type == "clearLogo" }?.url }
        struct Version: Decodable {
            struct PartInfo: Decodable {
                let key: String?
                let id: Int?
                let Stream: [Track]?
            }
            struct Track: Decodable, Identifiable {
                let id, streamType: Int
                let language, displayTitle, extendedDisplayTitle, codec: String?
                let selected: Bool?
                var label: String { extendedDisplayTitle ?? displayTitle ?? language ?? "Track " + String(id) }
            }
            let container: String?
            let Part: [PartInfo]?
        }
        let Media: [Version]?
        // Keep Plex's index intact for identity, ordering, and release lookups.
        let guid:String?
        private(set) var correction:EpisodeRecord?
        var episodeSummary:String? { correction?.overview?.isEmpty == false ? correction?.overview : summary }
        func corrected(using records:[EpisodeRecord]) -> Self {
            guard seasonOffset != nil, type=="episode" else { return self }
            let hits=records.filter { $0.seasonNumber==parentIndex && $0.number==episodeNumber }
            guard hits.count==1 else { return self }
            var copy=self
            copy.correction=hits.first
            return copy
        }
        private(set) var seasonOffset:Int?
        var episodeNumber:Int { (index ?? 0) - (seasonOffset ?? 0) }
        var episodeTitle:String {
            guard type == "episode", let index, seasonOffset != nil else { return title }
            if let name=correction?.name,!name.isEmpty { return name }
            let generic = title.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            if generic.isEmpty || generic == "episode \(index)" || generic == "\(index)" {
                return "Episode \(episodeNumber)"
            }
            return title
        }
        var episodeLabel: String {
            guard type == "episode" else { return title }
            let label = "S\(parentIndex ?? 0) E\(episodeNumber)"
            return episodeTitle == "Episode \(episodeNumber)" ? label : label + "  ·  " + episodeTitle
        }
        func retainingNumber(from old:Self) -> Self {
            var copy = self
            if old.id == id && old.index == index && old.parentIndex == parentIndex { copy.seasonOffset = old.seasonOffset; copy.correction=old.correction }
            return copy
        }
        static func numbered(_ items:[Self]) -> [Self] {
            var bounds:[Int:(first:Int,last:Int)] = [:]
            for item in items where item.type == "episode" && item.subtype != "trailer" {
                guard let s=item.parentIndex,s>0,let n=item.index,n>0 else { continue }
                let old=bounds[s] ?? (n,n)
                bounds[s]=(min(old.first,n),max(old.last,n))
            }
            return items.map { item in
                var copy=item
                copy.seasonOffset=nil
                if item.type=="episode", item.subtype != "trailer",
                   let s=item.parentIndex,s>1,let n=item.index,n>0,
                   let first=bounds[s]?.first,first>1,bounds[s-1]?.last == first-1 {
                    copy.seasonOffset=first-1
                }
                return copy
            }
        }
        var directPath: String? {
            guard let media = Media?.first, ["mp4","mov","m4v"].contains(media.container?.lowercased() ?? ""),
                  let parts = media.Part, parts.count == 1, let path = parts.first?.key,
                  path.hasPrefix("/library/parts/"), !path.contains("..") else { return nil }
            return path
        }
        var id: String { ratingKey }
        var resumeSeconds: Double {
            guard let offset = viewOffset, let dur = duration, dur > 0, offset > 5000 else { return 0 }
            let fraction = Double(offset) / Double(dur)
            return fraction >= 0.95 ? 0 : Double(offset) / 1000.0
        }
        var progressFraction: Double? {
            guard let offset = viewOffset, let dur = duration, dur > 0, offset > 5000 else { return nil }
            let fraction = Double(offset) / Double(dur)
            return fraction >= 0.95 ? nil : min(1, max(0, fraction))
        }
        func shouldOfferResume(explicitOffset:Double?) -> Bool {
            explicitOffset == nil && subtype != "trailer" && resumeSeconds > 0
        }
        var resumeTimestamp: String? {
            let total = Int(resumeSeconds)
            guard total > 0 else { return nil }
            let h = total / 3600
            let m = (total % 3600) / 60
            let s = total % 60
            return h > 0 ? String(format:"%d:%02d:%02d",h,m,s) : String(format:"%d:%02d",m,s)
        }
        var hasUnwatched: Bool {
            if type == "show" {
                if let total = leafCount, let watched = viewedLeafCount, total > 0 { return watched < total }
                return true
            }
            return (viewCount ?? 0) == 0
        }
        var watchProgressFraction: Double? {
            if type == "show" {
                guard let total = leafCount, total > 0, let watched = viewedLeafCount, watched > 0 else { return nil }
                let fraction = Double(watched) / Double(total)
                return fraction >= 1 ? nil : min(1, max(0, fraction))
            }
            return progressFraction
        }
        static func continueEpisode(in episodes: [Item]) -> Item? {
            let playable = episodes.filter { $0.subtype != "trailer" }
            guard !playable.isEmpty else { return nil }
            func episodeSort(_ lhs: Item, _ rhs: Item) -> Bool {
                let ls = lhs.parentIndex ?? 0, rs = rhs.parentIndex ?? 0
                if ls != rs { return ls < rs }
                return (lhs.index ?? 0) < (rhs.index ?? 0)
            }
            let inProgress = playable.filter { $0.resumeSeconds > 0 }
            if let recent = inProgress.max(by: {
                let lt = $0.lastViewedAt ?? 0, rt = $1.lastViewedAt ?? 0
                if lt != rt { return lt < rt }
                return !episodeSort($0, $1)
            }) {
                return recent
            }
            let mainSeasons = playable.filter { ($0.parentIndex ?? 0) > 0 }.sorted(by: episodeSort)
            let ordered = mainSeasons.isEmpty ? playable.sorted(by: episodeSort) : mainSeasons
            if let latestWatched = ordered.filter({ ($0.viewCount ?? 0) > 0 && ($0.lastViewedAt ?? 0) > 0 })
                .max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }),
               let idx = ordered.firstIndex(where: { $0.id == latestWatched.id }),
               idx + 1 < ordered.count,
               (ordered[idx + 1].viewCount ?? 0) == 0 {
                return ordered[idx + 1]
            }
            return ordered.first { ($0.viewCount ?? 0) == 0 } ?? ordered.first
        }
    }
    private struct Response: Decodable {
        struct Container: Decodable {
            let Directory: [Section]?
            let Metadata: [Item]?
            let machineIdentifier: String?
        }
        let MediaContainer: Container
    }
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    let server: URL
    let token: String
    let clientID: String
    let isLocal: Bool
    init(address: String, token: String, isLocal: Bool = true) throws {
        guard let url = URL(string: address), let host = url.host,
              url.scheme == "https" || (url.scheme == "http" && ["localhost","127.0.0.1"].contains(host)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !token.isEmpty else { throw URLError(.badURL) }
        server = url
        self.token = token
        self.isLocal = isLocal
        let id = UserDefaults.standard.string(forKey: "clientID") ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: "clientID")
        clientID = id
    }
    private func get(_ path: String,query:[URLQueryItem]=[],limit:Int?=nil) async throws -> Response.Container {
        var url = server.appendingPathComponent(path)
        if !query.isEmpty { url.append(queryItems:query) }
        var request = URLRequest(url:url,timeoutInterval:7)
        if let limit {
            request.setValue("0",forHTTPHeaderField:"X-Plex-Container-Start")
            request.setValue(String(limit),forHTTPHeaderField:"X-Plex-Container-Size")
        }
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue(clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Response.self, from: data).MediaContainer
    }
    func libraries(all: Bool = false) async throws -> ([Section], String) {
        guard let id = try await get("identity").machineIdentifier else { throw URLError(.cannotParseResponse) }
        let sections = try await get("library/sections").Directory ?? []
        let video = sections.filter { $0.type == "movie" || $0.type == "show" }
        return (all ? video : LibrarySelection(server:id).selected(video), id)
    }
    func details(_ item:Item) async throws -> Item {
        guard let result = try await get("library/metadata/" + item.id).Metadata?.first else {
            throw URLError(.resourceUnavailable)
        }
        return result.retainingNumber(from:item)
    }

    func details(id:String) async throws -> Item {
        guard !id.isEmpty, id.allSatisfy(\.isNumber),
              let result = try await get("library/metadata/" + id).Metadata?.first else {
            throw URLError(.resourceUnavailable)
        }
        return result
    }

    func trailerExtra(for item:Item) async throws -> Item? {
        var parts = URLComponents(url:server.appendingPathComponent("library/metadata/" + item.id),resolvingAgainstBaseURL:false)!
        parts.queryItems = [URLQueryItem(name:"includeExtras",value:"1")]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url:url,timeoutInterval:7)
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        let (data,response) = try await Self.session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let detailed = try JSONDecoder().decode(Response.self,from:data).MediaContainer.Metadata?.first
        return detailed?.Extras?.Metadata?.first { $0.subtype == "trailer" }
    }

    func playbackItems(_ item:Item) async throws -> [Item] {
        let suffix = item.type == "show" ? "/allLeaves" : ""
        let list = try await get("library/metadata/" + item.id + suffix).Metadata ?? []
        return Item.numbered(list.filter { $0.type == "movie" || $0.type == "episode" })
    }
    func items(in section: Section) async throws -> [Item] {
        guard section.type == "show" || section.type == "movie" else { return [] }
        return try await get("library/sections/\(section.key)/all").Metadata ?? []
    }
}

final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    static let maxDiskBytes: Int64 = 250 * 1024 * 1024
    private let cache = NSCache<NSString, NSData>()
    private let diskQueue = DispatchQueue(label:"com.dalgleishgx.Miru.imageCache",qos:.utility)
    private let diskURL: URL?
    private var writesSinceTrim = 0
    private var logoPaths: [String: String?] = [:]
    private let lock = NSLock()

    private init() {
        cache.countLimit = 450
        cache.totalCostLimit = 140 * 1024 * 1024
        let root = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("MiruImageCache",isDirectory:true)
        diskURL = root
        if let root {
            try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            diskQueue.async { [self] in
                trimDiskUnlocked(to:Self.maxDiskBytes)
            }
        }
    }

    private func fileURL(for key: String) -> URL? {
        guard let diskURL else { return nil }
        let digest = SHA256.hash(data:Data(key.utf8))
        let name = digest.map { String(format:"%02x",$0) }.joined()
        return diskURL.appendingPathComponent(name)
    }

    func data(for key: String) -> Data? {
        if let mem = cache.object(forKey:key as NSString) as Data? { return mem }
        guard let url = fileURL(for:key),
              let disk = try? Data(contentsOf:url),
              !disk.isEmpty else { return nil }
        cache.setObject(disk as NSData,forKey:key as NSString,cost:disk.count)
        diskQueue.async {
            var mutable = url
            var values = URLResourceValues()
            values.contentModificationDate = Date()
            try? mutable.setResourceValues(values)
        }
        return disk
    }

    func store(_ data: Data, for key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        guard let url = fileURL(for:key) else { return }
        diskQueue.async { [self] in
            try? data.write(to:url,options:.atomic)
            writesSinceTrim += 1
            if writesSinceTrim >= 20 {
                writesSinceTrim = 0
                trimDiskUnlocked(to:Self.maxDiskBytes)
            }
        }
    }

    func diskUsageBytes() -> Int64 {
        diskQueue.sync {
            guard let diskURL else { return 0 }
            let keys:[URLResourceKey] = [.isRegularFileKey,.fileSizeKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at:diskURL,includingPropertiesForKeys:keys) else { return 0 }
            return files.reduce(Int64(0)) { total, url in
                guard let vals = try? url.resourceValues(forKeys:Set(keys)),
                      vals.isRegularFile == true else { return total }
                return total + Int64(vals.fileSize ?? 0)
            }
        }
    }

    func formattedDiskUsage() -> String {
        let bytes = diskUsageBytes()
        guard bytes > 0 else { return "Empty" }
        return ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }

    func trimDisk(to maxBytes: Int64 = ImageCache.maxDiskBytes) {
        diskQueue.sync {
            trimDiskUnlocked(to:maxBytes)
        }
    }

    private func trimDiskUnlocked(to maxBytes: Int64) {
        guard let diskURL, maxBytes >= 0 else { return }
        let keys:[URLResourceKey] = [.isRegularFileKey,.fileSizeKey,.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at:diskURL,includingPropertiesForKeys:keys) else { return }
        var entries:[(url:URL,size:Int64,modified:Date)] = []
        var total:Int64 = 0
        for url in files {
            guard let vals = try? url.resourceValues(forKeys:Set(keys)),
                  vals.isRegularFile == true else { continue }
            let size = Int64(vals.fileSize ?? 0)
            total += size
            entries.append((url,size,vals.contentModificationDate ?? .distantPast))
        }
        guard total > maxBytes else { return }
        let target = maxBytes * 4 / 5
        for entry in entries.sorted(by:{ $0.modified < $1.modified }) {
            guard total > target else { break }
            if (try? FileManager.default.removeItem(at:entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    func remove(for key: String) {
        cache.removeObject(forKey: key as NSString)
        guard let url = fileURL(for:key) else { return }
        diskQueue.sync {
            try? FileManager.default.removeItem(at:url)
        }
    }

    func cachedLogoPath(for itemID: String) -> (found: Bool, value: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let entry = logoPaths[itemID] { return (true, entry) }
        return (false, nil)
    }

    func storeLogoPath(_ path: String?, for itemID: String) {
        lock.lock()
        logoPaths[itemID] = path
        lock.unlock()
    }

    func invalidateLogoPath(for itemID: String) {
        lock.lock()
        logoPaths.removeValue(forKey: itemID)
        lock.unlock()
    }

    private var aniDetails: [Int: AniListDetail] = [:]
    private var plexTrailers: [String: Plex.Item?] = [:]

    func cachedAniDetail(for id: Int) -> AniListDetail? {
        lock.lock()
        defer { lock.unlock() }
        return aniDetails[id]
    }

    func storeAniDetail(_ detail: AniListDetail, for id: Int) {
        lock.lock()
        aniDetails[id] = detail
        lock.unlock()
    }

    func cachedPlexTrailer(for showID: String) -> (found: Bool, value: Plex.Item?) {
        lock.lock()
        defer { lock.unlock() }
        if let entry = plexTrailers[showID] { return (true, entry) }
        return (false, nil)
    }

    func storePlexTrailer(_ trailer: Plex.Item?, for showID: String) {
        lock.lock()
        plexTrailers[showID] = trailer
        lock.unlock()
    }

    func clearAllImages() {
        cache.removeAllObjects()
        if let root = diskURL {
            diskQueue.sync {
                try? FileManager.default.removeItem(at:root)
                try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            }
        }
        lock.lock()
        logoPaths.removeAll()
        aniDetails.removeAll()
        plexTrailers.removeAll()
        lock.unlock()
    }
}

enum StreamingQuality: String, CaseIterable, Identifiable {
    case max4K = "4k"
    case high = "high"
    case standard = "standard"
    case balanced = "balanced"
    case saver = "720p"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .max4K: "4K Max (40 Mbps)"
        case .high: "1080p High (20 Mbps)"
        case .standard: "1080p Standard (12 Mbps)"
        case .balanced: "1080p Balanced (8 Mbps)"
        case .saver: "720p (4 Mbps)"
        }
    }
    var resolution: String {
        switch self {
        case .max4K: "3840x2160"
        case .high, .standard, .balanced: "1920x1080"
        case .saver: "1280x720"
        }
    }
    var maxBitrateKbps: Int {
        switch self {
        case .max4K: 40000
        case .high: 20000
        case .standard: 12000
        case .balanced: 8000
        case .saver: 4000
        }
    }
    var videoQuality: Int {
        switch self {
        case .max4K: 100
        case .high: 99
        case .standard: 90
        case .balanced: 75
        case .saver: 60
        }
    }
}

// The order returned by Plex includes server sort titles and library-specific rules.
extension Array where Element == Plex.Item {
    func libraryTitles(favourites:Set<String>? = nil) -> Self {
        guard let favourites else { return self }
        return filter { favourites.contains($0.id) }
    }
}

enum AppDefaults {
    static let audioKey = "defaults.audioLanguage"
    static let subtitleKey = "defaults.subtitleLanguage"
    static let autoAniListKey = "defaults.autoAniList"
    static let autoPlayNextKey = "defaults.autoPlayNext"
    static let themeMusicKey = "defaults.themeMusic"
    static let missingEpisodesKey = "defaults.missingEpisodes"
    static let startupTabKey = "defaults.startupTab"
    static let localQualityKey = "defaults.localStreamingQuality"
    static let remoteQualityKey = "defaults.remoteStreamingQuality"

    static var preferredAudio: String { UserDefaults.standard.string(forKey: audioKey) ?? "auto" }
    static var preferredSubtitle: String { UserDefaults.standard.string(forKey: subtitleKey) ?? "auto" }
    static var autoAniList: Bool { UserDefaults.standard.object(forKey: autoAniListKey) as? Bool ?? true }
    static var autoPlayNext: Bool { UserDefaults.standard.object(forKey: autoPlayNextKey) as? Bool ?? true }
    static var themeMusic: Bool { UserDefaults.standard.object(forKey: themeMusicKey) as? Bool ?? true }
    static var showMissingEpisodes: Bool { UserDefaults.standard.object(forKey: missingEpisodesKey) as? Bool ?? true }
    static var startupTab: String { UserDefaults.standard.string(forKey: startupTabKey) ?? "Home" }
    static var localStreamingQuality: StreamingQuality {
        StreamingQuality(rawValue: UserDefaults.standard.string(forKey: localQualityKey) ?? "") ?? .standard
    }
    static var remoteStreamingQuality: StreamingQuality {
        StreamingQuality(rawValue: UserDefaults.standard.string(forKey: remoteQualityKey) ?? "") ?? .balanced
    }
}

extension Plex {
    private struct ArtworkResponse: Decodable {
        struct Container: Decodable {
            let Metadata: [ArtworkOption]?
        }
        let MediaContainer: Container
    }

    func cachedPoster(_ path:String, wide:Bool = false) -> Data? {
        ImageCache.shared.data(for:"poster:\(wide):\(path)")
    }

    func cachedArtworkPreview(_ path:String, wide:Bool = false) -> Data? {
        ImageCache.shared.data(for:"preview:\(wide):\(path)")
    }

    func themeURL(for item: Item) -> URL? {
        guard let path = item.theme,
              path.hasPrefix("/library/metadata/"),
              !path.contains("..") else { return nil }
        var parts = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        parts?.queryItems = [
            URLQueryItem(name: "X-Plex-Token", value: token),
            URLQueryItem(name: "X-Plex-Client-Identifier", value: clientID)
        ]
        return parts?.url
    }

    func poster(_ path:String, wide:Bool = false) async throws -> Data {
        guard path.hasPrefix("/library/metadata/") else { throw URLError(.badURL) }
        let cacheKey = "poster:\(wide):\(path)"
        if let cached = ImageCache.shared.data(for:cacheKey) { return cached }
        var parts = URLComponents(url:server.appendingPathComponent("photo/:/transcode"),resolvingAgainstBaseURL:false)!
        parts.queryItems = [URLQueryItem(name:"url",value:path),URLQueryItem(name:"width",value:wide ? "1600" : "440"),URLQueryItem(name:"height",value:wide ? "900" : "660")]
        var r = URLRequest(url:parts.url!)
        r.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        r.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let data = try await Self.session.data(for:r).0
        if !data.isEmpty { ImageCache.shared.store(data,for:cacheKey) }
        return data
    }

    func artworkPreview(_ path:String, wide:Bool = false, width:Int? = nil, height:Int? = nil, cache:Bool = true) async throws -> Data {
        guard !path.contains("..") else { throw URLError(.badURL) }
        let w = width ?? (wide ? 960 : 440)
        let h = height ?? (wide ? 540 : 660)
        let cacheKey = width == nil && height == nil ? "preview:\(wide):\(path)" : "preview:\(w)x\(h):\(path)"
        if cache, let cached = ImageCache.shared.data(for:cacheKey) { return cached }
        let url: URL
        if path.hasPrefix("/library/metadata/") || path.hasPrefix("https://") || path.hasPrefix("http://") {
            var parts = URLComponents(url:server.appendingPathComponent("photo/:/transcode"),resolvingAgainstBaseURL:false)!
            parts.queryItems = [
                URLQueryItem(name:"url",value:path),
                URLQueryItem(name:"width",value:String(w)),
                URLQueryItem(name:"height",value:String(h))
            ]
            guard let built = parts.url else { throw URLError(.badURL) }
            url = built
        } else if path.hasPrefix("/photo/:/transcode") {
            guard let resolved = URL(string:path,relativeTo:server)?.absoluteURL,
                  resolved.host == server.host, resolved.scheme == server.scheme, resolved.port == server.port else {
                throw URLError(.badURL)
            }
            url = resolved
        } else {
            throw URLError(.badURL)
        }
        var r = URLRequest(url:url,timeoutInterval:20)
        r.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        r.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let (data,response) = try await Self.session.data(for:r)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw StreamFailure("Plex returned HTTP \(http.statusCode).")
        }
        guard !data.isEmpty else { throw StreamFailure("Plex returned an empty image.") }
        if cache { ImageCache.shared.store(data,for:cacheKey) }
        return data
    }

    static let trustedArtworkHosts: Set<String> = [
        "image.tmdb.org",
        "images.plex.tv",
        "metadata-static.plex.tv",
        "artworks.thetvdb.com"
    ]

    func trustedArtworkURL(for option:ArtworkOption) -> String? {
        for raw in [option.selectionKey, option.thumb, option.key] {
            guard let value = raw?.trimmingCharacters(in:.whitespacesAndNewlines),
                  let url = URL(string:value),
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  Self.trustedArtworkHosts.contains(host) else { continue }
            return url.absoluteString
        }
        return nil
    }

    func topShelfArtwork(for option:ArtworkOption) async throws -> Data {
        let trustedHosts = Self.trustedArtworkHosts
        var candidates: [String] = []
        for raw in [option.thumb, option.selectionKey, option.key] {
            guard let value = raw?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !value.isEmpty, !candidates.contains(value) else { continue }
            if value.hasPrefix("/library/metadata/") || value.hasPrefix("https://") ||
               value.hasPrefix("http://") || value.hasPrefix("/photo/:/transcode") {
                candidates.append(value)
            }
        }
        // Prefer full-res HTTP/metadata candidates before a /photo/:/transcode thumbnail URL when both exist.
        let ordered = candidates.sorted { lhs, rhs in
            let lIsTranscode = lhs.hasPrefix("/photo/:/transcode")
            let rIsTranscode = rhs.hasPrefix("/photo/:/transcode")
            return !lIsTranscode && rIsTranscode
        }
        var lastError: Error = StreamFailure("No usable image URL for this background.")
        for candidate in ordered {
            // Try direct HTTPS fetch first for external TMDB/TVDB/Plex artwork URLs (gets original high-res art).
            if let remote = URL(string:candidate),
               let scheme = remote.scheme?.lowercased(), scheme == "https",
               let host = remote.host?.lowercased(), trustedHosts.contains(host) {
                if let (data, response) = try? await Self.session.data(for:URLRequest(url:remote,timeoutInterval:20)),
                   let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   !data.isEmpty {
                    return data
                }
            }
            // Try Plex photo transcoder at 1920x1080.
            do {
                return try await artworkPreview(candidate,wide:true,width:1920,height:1080,cache:false)
            } catch {
                lastError = error
            }
            // Fall back to standard wide preview size (matches ArtworkOptionThumb).
            do {
                return try await artworkPreview(candidate,wide:true,cache:true)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func artworkOptions(_ kind:ArtworkKind, for item:Item) async throws -> [ArtworkOption] {
        let url = server.appendingPathComponent("library/metadata/\(item.id)/\(kind.rawValue)")
        var request = URLRequest(url:url,timeoutInterval:12)
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        let (data,response) = try await Self.session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(ArtworkResponse.self,from:data).MediaContainer.Metadata ?? []
    }

    func selectArtwork(_ kind:ArtworkKind, option:ArtworkOption, for item:Item) async throws {
        guard let key = option.selectionKey, !key.isEmpty else { throw URLError(.badURL) }
        var parts = URLComponents(url:server.appendingPathComponent("library/metadata/\(item.id)/\(kind.target)"),resolvingAgainstBaseURL:false)!
        parts.queryItems = [URLQueryItem(name:"url",value:key)]
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:12)
        request.httpMethod = "PUT"
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let (_,response) = try await Self.session.data(for:request)
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(code) else {
            throw StreamFailure("Plex could not update the \(kind.label.lowercased()).")
        }
    }

    func setWatched(_ watched:Bool, for item:Item) async throws {
        let endpoint = watched ? ":/scrobble" : ":/unscrobble"
        var parts = URLComponents(url:server.appendingPathComponent(endpoint),resolvingAgainstBaseURL:false)!
        parts.queryItems = [URLQueryItem(name:"identifier",value:"com.plexapp.plugins.library"),URLQueryItem(name:"key",value:item.id)]
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:12)
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let (_,response) = try await Self.session.data(for:request)
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(code) else {
            throw StreamFailure("Plex could not update watched status.")
        }
    }

    func reportTimeline(for item:Item, state:String, timeMs:Int, durationMs:Int) async {
        guard durationMs > 0, timeMs >= 0 else { return }
        var parts = URLComponents(url:server.appendingPathComponent(":/timeline"),resolvingAgainstBaseURL:false)!
        parts.queryItems = [
            URLQueryItem(name:"ratingKey",value:item.id),
            URLQueryItem(name:"key",value:"/library/metadata/" + item.id),
            URLQueryItem(name:"state",value:state),
            URLQueryItem(name:"time",value:String(min(timeMs,durationMs))),
            URLQueryItem(name:"duration",value:String(durationMs)),
            URLQueryItem(name:"identifier",value:"com.plexapp.plugins.library")
        ]
        guard let url = parts.url else { return }
        var request = URLRequest(url:url,timeoutInterval:7)
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        _ = try? await Self.session.data(for:request)
    }
}

extension Plex {
    // Use the selected server's resource token, never the Plex account token.
    func streamURL(for item: Item, sessionID: String, direct: Bool, subtitles:Bool = true, compatibility:Bool = false, quality:StreamingQuality? = nil) throws -> URL {
        let selectedQuality = quality ?? (isLocal ? AppDefaults.localStreamingQuality : AppDefaults.remoteStreamingQuality)
        let path: String
        var fields = ["X-Plex-Token":token, "X-Plex-Client-Identifier":clientID,
                      "X-Plex-Product":"Miru", "X-Plex-Platform":"tvOS", "X-Plex-Version":"0.7"]
        if direct, let file = item.directPath {
            path = file
        } else {
            path = "video/:/transcode/universal/start.m3u8"
            fields.merge([
                "path":"/library/metadata/" + item.id, "mediaIndex":"0", "partIndex":"0",
                "protocol":"hls", "directPlay":"0", "directStream":"0", "session":sessionID,
                "videoResolution":selectedQuality.resolution, "maxVideoBitrate":String(selectedQuality.maxBitrateKbps), "videoQuality":String(selectedQuality.videoQuality),
                "audioBoost":"100", "subtitleSize":"100", "subtitles":subtitles ? "burn" : "none", "advancedSubtitles":"burn", "offset":"0", "fastSeek":"1", "hasMDE":"1", "X-Plex-Session-Identifier":sessionID,
                "X-Plex-Client-Profile-Extra":"add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"
            ]) { _, new in new }
            if compatibility {
                fields = ["path":"/library/metadata/" + item.id,"mediaIndex":"0","partIndex":"0",
                          "protocol":"hls","directPlay":"0","directStream":"1","session":sessionID,
                          "subtitles":"none","X-Plex-Platform":"iOS","X-Plex-Product":"Miru",
                          "X-Plex-Client-Identifier":clientID,"X-Plex-Token":token]
            }
        }
        var parts = URLComponents(url:server.appendingPathComponent(path),resolvingAgainstBaseURL:false)
        parts?.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = parts?.url else { throw URLError(.badURL) }
        return url
    }

    func stopStream(_ sessionID: String) async {
        var parts = URLComponents(url:server.appendingPathComponent("video/:/transcode/universal/stop"),resolvingAgainstBaseURL:false)
        parts?.queryItems = [URLQueryItem(name:"session",value:sessionID)]
        guard let url = parts?.url else { return }
        var request = URLRequest(url:url,timeoutInterval:5)
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        _ = try? await Self.session.data(for:request)
    }
}

extension Plex.Item {
    var audioTracks: [Version.Track] {
        Media?.first?.Part?.first?.Stream?.filter { $0.streamType == 2 } ?? []
    }
    var audioID: Int { audioTracks.first { $0.selected == true }?.id ?? 0 }
    var subtitleTracks: [Version.Track] {
        Media?.first?.Part?.first?.Stream?.filter { $0.streamType == 3 } ?? []
    }
    var subtitleID: Int { subtitleTracks.first { $0.selected == true }?.id ?? 0 }
}

extension Plex {
    struct StreamFailure: LocalizedError {
        let errorDescription:String?
        init(_ message:String) { errorDescription = message }
    }

    func setAudio(_ id:Int, for item:Item) async throws -> Item {
        guard let part = item.Media?.first?.Part?.first?.id,
              item.audioTracks.contains(where:{ $0.id == id }) else {
            throw StreamFailure("Audio track unavailable.")
        }
        var parts = URLComponents(url:server.appendingPathComponent("library/parts/\(part)"),resolvingAgainstBaseURL:false)
        parts?.queryItems = [URLQueryItem(name:"audioStreamID",value:String(id)),URLQueryItem(name:"allParts",value:"0")]
        guard let url = parts?.url else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:12)
        request.httpMethod = "PUT"
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let (_,response) = try await Self.session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw StreamFailure("Plex could not select audio (HTTP \(code)).") }
        let refreshed = try await details(item)
        guard refreshed.audioID == id else { throw StreamFailure("Plex did not confirm the selected audio track.") }
        return refreshed
    }

    func setSubtitle(_ id:Int, for item:Item) async throws -> Item {
        guard let part = item.Media?.first?.Part?.first?.id,
              id == 0 || item.subtitleTracks.contains(where:{$0.id == id}) else {
            throw StreamFailure("Subtitle track unavailable.")
        }
        var parts = URLComponents(url:server.appendingPathComponent("library/parts/\(part)"),resolvingAgainstBaseURL:false)
        parts?.queryItems = [URLQueryItem(name:"subtitleStreamID",value:String(id)),URLQueryItem(name:"allParts",value:"0")]
        guard let url = parts?.url else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:12)
        request.httpMethod = "PUT"
        request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
        let (_,response) = try await Self.session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw StreamFailure("Plex could not select subtitles (HTTP \(code)).") }
        let refreshed = try await details(item)
        guard refreshed.subtitleID == id else { throw StreamFailure("Plex did not confirm the selected subtitle track.") }
        return refreshed
    }

    // Resolve the single rendition Plex generates for this transcode. Keep the
    // token on the same server, even if a playlist supplies an absolute URL.
    func rendition(_ body:String, base:URL) throws -> URL {
        let lines = body.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in:.whitespaces) }
        guard lines.first == "#EXTM3U" else { throw StreamFailure("Plex returned an invalid HLS playlist.") }
        guard let index = lines.firstIndex(where:{$0.hasPrefix("#EXT-X-STREAM-INF:")}) else {
            throw StreamFailure("Plex returned no video rendition.")
        }
        guard let ref = lines.dropFirst(index+1).first(where:{ !$0.isEmpty && !$0.hasPrefix("#") }),
              let url = URL(string:ref,relativeTo:base)?.absoluteURL,
              url.host == server.host, url.scheme == server.scheme, url.port == server.port,
              url.user == nil, url.password == nil,
              var parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else {
            throw StreamFailure("Plex returned an unexpected video location.")
        }
        var query = parts.queryItems ?? []
        if !query.contains(where:{$0.name.lowercased() == "x-plex-token"}) {
            query.append(URLQueryItem(name:"X-Plex-Token",value:token))
        }
        parts.queryItems = query
        guard let result = parts.url else { throw URLError(.badURL) }
        return result
    }

    func prepareHLS(_ url:URL) async throws -> URL {
        var decision = URLComponents(url:url,resolvingAgainstBaseURL:false)!
        decision.path = decision.path.replacingOccurrences(of:"start.m3u8",with:"decision")
        var probe = URLRequest(url:decision.url!,timeoutInterval:12)
        probe.setValue("application/json",forHTTPHeaderField:"Accept")
        if let (bytes,reply) = try? await Self.session.data(for:probe) {
            let status = (reply as? HTTPURLResponse)?.statusCode ?? 0
            let object = (try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any]
            let node = object?["MediaContainer"] as? [String:Any]
            if let node, let metadata = node["Metadata"] as? [[String:Any]], let media = metadata.first?["Media"] as? [[String:Any]], let parts = media.first?["Part"] as? [[String:Any]], let streams = parts.first?["Stream"] as? [[String:Any]] {
                print("Miru decision subtitle burn " + String(streams.contains { ($0["decision"] as? String) == "burn" }))
            }
            let keys = ["generalDecisionCode","transcodeDecisionCode","directPlayDecisionCode","transcodeDecisionText","generalDecisionText"]
            let info = keys.compactMap { key -> String? in
                guard let value = node?[key] else { return nil }
                let text = String(describing:value)
                guard !text.contains("/"), !text.lowercased().contains("token") else { return nil }
                return String(text.prefix(120))
            }.joined(separator:" ")
            print("Miru decision HTTP \(status) \(info)")
        }
        try Task.checkCancellation()
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        request.setValue("application/vnd.apple.mpegurl, application/x-mpegURL, */*",forHTTPHeaderField:"Accept")
        let (data,response) = try await Self.session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let text = String(decoding:data.prefix(4096),as:UTF8.self).lowercased()
            let hints = ["not enough bandwidth","not enough cpu","no transcode profile","transcoder failed","failed to start","not enough space","not available","no transcode","invalid argument","conversion failed","not found","not authorized","too many","not allowed","not supported","bad request"]
            let hint = hints.first { text.contains($0) } ?? "conversion unavailable"
            print("Miru HLS HTTP \(code) \(hint) length \(data.count) type \(response.mimeType ?? "-")")
            throw StreamFailure("Plex HTTP \(code) • \(hint)")
        }
        let body = String(decoding:data,as:UTF8.self)
        if body.contains("#EXTINF:") && !body.contains("#EXT-X-STREAM-INF:") { return url }
        return try rendition(body,base:url)
    }
}

extension AniListEntry {
    func matchesTitle(_ query:String) -> Bool {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let names = [media.title.english,media.title.romaji,media.title.native].compactMap{$0} + (media.synonyms ?? [])
        return names.contains { $0.localizedStandardContains(term) }
    }

    var tracksAirings:Bool {
        guard let status, status != .dropped, status != .completed else { return false }
        return !["FINISHED","CANCELLED"].contains(media.broadcastStatus ?? "")
    }
}

struct BroadcastWeek {
    struct Event:Decodable,Identifiable {
        let mediaId,episode,airingAt:Int
        var date:Date { Date(timeIntervalSince1970:TimeInterval(airingAt)) }
        var id:String { "\(mediaId)-\(episode)-\(airingAt)" }
    }
    let calendar:Calendar
    let days:[Date]
    let end:Date
    init(now:Date = Date(),calendar:Calendar = .current) {
        self.calendar = calendar
        let start = calendar.startOfDay(for:now)
        days = (0..<7).compactMap { calendar.date(byAdding:.day,value:$0,to:start) }
        end = calendar.date(byAdding:.day,value:7,to:start)!
    }

    func eventsByDay(_ events:[Event],ids:Set<Int>) -> [Date:[Event]] {
        var seen = Set<String>()
        let selected = events.filter {
            ids.contains($0.mediaId) && $0.date >= days[0] && $0.date < end && seen.insert($0.id).inserted
        }.sorted { $0.airingAt < $1.airingAt }
        return Dictionary(grouping:selected) { calendar.startOfDay(for:$0.date) }
    }
}

extension AniList {
    static func broadcasts(_ week:BroadcastWeek,ids:[Int],token:String?) async throws -> [BroadcastWeek.Event] {
        struct Payload:Decodable {
            struct DataNode:Decodable {
                struct Results:Decodable {
                    struct Info:Decodable { let hasNextPage:Bool }
                    let pageInfo:Info
                    let airingSchedules:[BroadcastWeek.Event]
                }
                let Page:Results
            }
            let data:DataNode
        }
        let query = """
        query($ids:[Int],$start:Int,$end:Int,$page:Int) {
          Page(page:$page,perPage:50) {
            pageInfo { hasNextPage }
            airingSchedules(mediaId_in:$ids,airingAt_greater:$start,airingAt_lesser:$end,sort:TIME) {
              mediaId episode airingAt
            }
          }
        }
        """
        var results:[BroadcastWeek.Event] = []
        for offset in stride(from:0,to:ids.count,by:100) {
            let batch = Array(ids.dropFirst(offset).prefix(100))
            var page = 1
            while true {
                try Task.checkCancellation()
                let response:Payload = try await request(query,[
                    "ids":batch,"start":Int(week.days[0].timeIntervalSince1970)-1,
                    "end":Int(week.end.timeIntervalSince1970),"page":page
                ],token)
                let result = response.data.Page
                results += result.airingSchedules
                guard result.pageInfo.hasNextPage && !result.airingSchedules.isEmpty else { break }
                page += 1
            }
        }
        return results
    }
}

struct Premiere:Codable,Hashable {
    let year,month,day:Int?
    var order:Int { (year ?? 9999)*10000 + (month ?? 13)*100 + (day ?? 32) }
    var label:String {
        guard let year else { return "Date to be announced" }
        guard let month, (1...12).contains(month) else { return String(year) }
        var calendar = Calendar(identifier:.gregorian)
        calendar.locale = .current
        let name = calendar.shortMonthSymbols[month-1]
        guard let day else { return "\(name) \(year)" }
        return "\(name) \(day), \(year)"
    }
}

struct AnimeSeason:Hashable {
    let quarter:Int
    let year:Int
    init(quarter:Int,year:Int) { self.quarter = quarter; self.year = year }
    init(date:Date = Date(),following:Bool = false) {
        let calendar = Calendar(identifier:.gregorian)
        let index = (calendar.component(.month,from:date)-1)/3 + (following ? 1 : 0)
        year = calendar.component(.year,from:date) + index/4
        quarter = index%4
    }
    static func smart(date:Date = Date()) -> AnimeSeason {
        let month = Calendar(identifier:.gregorian).component(.month,from:date)
        return AnimeSeason(date:date,following:month.isMultiple(of:3))
    }
    var code:String { ["WINTER","SPRING","SUMMER","FALL"][quarter] }
    var label:String { code.capitalized + " " + String(year) }
}

struct SeasonalPage:Decodable {
    struct Info:Decodable { let hasNextPage:Bool }
    let pageInfo:Info
    let media:[AniListDetail]
}

enum DiscoverMode:String,CaseIterable,Hashable {
    case popular = "Popular"
    case trending = "Trending"
    case rated = "Top Rated"
    case recent = "Recently Added"
    case release = "Release Date"
    case alphabetical = "Alphabetical"
    var sort:String {
        switch self {
        case .popular: "POPULARITY_DESC"
        case .trending: "TRENDING_DESC"
        case .rated: "SCORE_DESC"
        case .recent: "ID_DESC"
        case .release: "START_DATE_DESC"
        case .alphabetical: "TITLE_ENGLISH"
        }
    }
}

struct DiscoverFilters:Hashable {
    var season:String?
    var year:Int?
    var genres:Set<String> = []
    var formats:Set<String> = []
    var statuses:Set<String> = []
    var include:Set<String> = []
    var exclude:Set<String> = []
    var hideCompleted = false
    var hideDropped = false
    var hideTracked = false
    static func seasonal(_ target:AnimeSeason) -> Self {
        Self(season:target.code,year:target.year)
    }
    // NEXT_SEASON is a Miru subdivision of AniList's NOT_YET_RELEASED.
    var apiStatuses:Set<String> {
        var selected=statuses
        if selected.remove("NEXT_SEASON") != nil { selected.insert("NOT_YET_RELEASED") }
        return selected
    }
    func includesRelease(status:String?,code:String?,year:Int?,next:AnimeSeason)->Bool {
        guard status == "NOT_YET_RELEASED", !statuses.isEmpty else { return true }
        let upcomingQuarter=code == next.code && year == next.year
        return statuses.contains(upcomingQuarter ? "NEXT_SEASON" : "NOT_YET_RELEASED")
    }
    func hides(_ status:AniListStatus) -> Bool {
        hideTracked || (hideCompleted && status == .completed) || (hideDropped && status == .dropped)
    }
    var count:Int {
        let singles = [season,year.map(String.init)].compactMap { $0 }.count
        let lists = hideTracked ? 1 : [hideCompleted,hideDropped].filter { $0 }.count
        return singles + formats.count + statuses.count + lists + genres.count + include.count + exclude.count
    }
    mutating func toggle(_ tag:String,excluding:Bool) {
        if excluding {
            include.remove(tag)
            if !exclude.insert(tag).inserted { exclude.remove(tag) }
        } else {
            exclude.remove(tag)
            if !include.insert(tag).inserted { include.remove(tag) }
        }
    }
}

struct DiscoverQuery:Hashable {
    var mode:DiscoverMode?
    var term = ""
    var filters = DiscoverFilters.seasonal(.smart())
    var hiddenIDs:[Int] = []
    var isUnfiltered:Bool { mode == nil && filters.count == 0 && term.isEmpty }
    var label:String {
        let date = [filters.season?.capitalized,filters.year.map(String.init)].compactMap { $0 }.joined(separator:" ")
        return [term,date].filter { !$0.isEmpty }.joined(separator:" · ")
    }
}

struct DiscoverOptions:Decodable {
    struct Tag:Decodable { let name:String; let isAdult:Bool? }
    let GenreCollection:[String]
    let MediaTagCollection:[Tag]
    var genres:[String] { GenreCollection.filter { $0 != "Hentai" }.sorted() }
    var tags:[String] { MediaTagCollection.filter { $0.isAdult != true }.map(\.name).sorted() }
}

extension AniList {
    static func discoverOptions() async throws -> DiscoverOptions {
        struct Reply:Decodable { let data:DiscoverOptions }
        let reply:Reply = try await request("query { GenreCollection MediaTagCollection { name isAdult } }",[:],nil)
        return reply.data
    }

    static func seasonal(_ season:AnimeSeason,page:Int) async throws -> SeasonalPage {
        try await discover(DiscoverQuery(mode:.popular,filters:.seasonal(season)),page:page)
    }

    static func discover(_ query:DiscoverQuery,page:Int) async throws -> SeasonalPage {
        struct Reply:Decodable {
            struct Node:Decodable { let Page:SeasonalPage }
            let data:Node
        }
        var variables:[String:Any] = ["page":page]
        var declarations = ["$page:Int!"]
        var arguments = ["type:ANIME","isAdult:false","status_not:CANCELLED"]
        if let mode=query.mode { arguments.append("sort:[\(mode.sort),ID]") }
        func add(_ key:String,_ type:String,_ value:Any) {
            declarations.append("$\(key):\(type)!")
            arguments.append("\(key):$\(key)")
            variables[key] = value
        }
        let filters = query.filters
        let next=AnimeSeason(following:true)
        let nextOnly=filters.statuses == ["NEXT_SEASON"]
        if let season = filters.season ?? (nextOnly ? next.code : nil) { add("season","MediaSeason",season) }
        if let year = filters.year ?? (nextOnly ? next.year : nil) { add("seasonYear","Int",year) }
        if !query.term.isEmpty { add("search","String",query.term) }
        if !filters.genres.isEmpty { add("genre_in","[String]",filters.genres.sorted()) }
        if !filters.statuses.isEmpty { add("status_in","[MediaStatus]",filters.apiStatuses.sorted()) }
        if !query.hiddenIDs.isEmpty { add("id_not_in","[Int]",query.hiddenIDs) }
        if !filters.formats.isEmpty { add("format_in","[MediaFormat]",filters.formats.sorted()) }
        if !filters.include.isEmpty { add("tag_in","[String]",filters.include.sorted()) }
        if !filters.exclude.isEmpty { add("tag_not_in","[String]",filters.exclude.sorted()) }
        let reply:Reply = try await request("""
        query(\(declarations.joined(separator:","))) {
          Page(page:$page,perPage:50) {
            pageInfo {hasNextPage}
            media(\(arguments.joined(separator:","))) {
              id format status season seasonYear averageScore title { english romaji native }
              genres episodes premiere:startDate {year month day} coverImage {large}
            }
          }
        }
        """,variables,nil)
        return reply.data.Page
    }

    // Never reset progress or knowingly replace a different status when saving from Discover.
    static func planIfAbsent(id:Int,token:String) async throws -> AniListStatus {
        guard let media = try await match("",id:id,token:token).first, media.id == id else { throw URLError(.badServerResponse) }
        if let entry = media.mediaListEntry {
            guard let status = entry.status.flatMap(AniListStatus.init(rawValue:)) else { throw URLError(.badServerResponse) }
            return status
        }
        struct Reply:Decodable {
            struct Node:Decodable { let SaveMediaListEntry:Anime.Entry }
            let data:Node
        }
        let reply:Reply = try await request("""
        mutation($id:Int!) { SaveMediaListEntry(mediaId:$id,status:PLANNING) {id status progress} }
        """,["id":id],token)
        guard reply.data.SaveMediaListEntry.status == "PLANNING" else { throw URLError(.badServerResponse) }
        return .planning
    }
}

extension AniListDetail {
    var displayName:String { title.english ?? title.romaji ?? title.native ?? "Untitled" }
    var releaseLabel:String {
        if let premiere, premiere.year != nil { return premiere.label }
        if let season, let seasonYear { return season.capitalized + " " + String(seasonYear) }
        return "Date to be announced"
    }
}

struct SeasonalPick:Identifiable {
    let media:AniListDetail
    let reason:String
    var id:Int { media.id }

    static func suggestions(in catalog:[AniListDetail],history:[AniListEntry]) -> [SeasonalPick] {
        let known = Set(history.map { $0.media.id })
        let sources = history.filter { [.current,.repeating,.completed].contains($0.status) && !$0.media.genres.isEmpty }
        guard sources.count >= 2 else { return [] }
        var used = Set<Int>()
        var picks:[SeasonalPick] = []
        for item in catalog where !known.contains(item.id) {
            guard let genres = item.genres, genres.count >= 2 else { continue }
            var best:(Anime,[String])?
            for entry in sources where !used.contains(entry.media.id) {
                let common = genres.filter { entry.media.genres.contains($0) }
                if common.count > (best?.1.count ?? 1) { best = (entry.media,common) }
                if common.count >= 3 { break }
            }
            if let (reference,shared) = best {
                used.insert(reference.id)
                let reason = shared.prefix(2).joined(separator:" + ") + " · Like " + reference.name
                picks.append(SeasonalPick(media:item,reason:reason))
            }
            if picks.count == 5 { break }
        }
        return picks
    }
}

struct PlanningGroups {
    let dated,unknown,others:[AniListEntry]

    init(entries:[AniListEntry],scheduled:Set<Int>) {
        var seen = scheduled
        let planned = entries.filter { $0.status == .planning && seen.insert($0.media.id).inserted }
        let future = planned.filter { $0.media.broadcastStatus == "NOT_YET_RELEASED" }
        dated = future.filter { $0.media.premiere?.year != nil }.sorted {
            ($0.media.premiere?.order ?? Int.max) < ($1.media.premiere?.order ?? Int.max)
        }
        unknown = future.filter { $0.media.premiere?.year == nil }
        others = planned.filter { $0.media.broadcastStatus != "NOT_YET_RELEASED" }
    }
}

struct DiscoveryCatalog {
    let suggestions:[SeasonalPick]
    let titles:[AniListDetail]

    init(items:[AniListDetail],picks:[SeasonalPick],genre:String?,columns:Int) {
        if let genre, !genre.isEmpty {
            suggestions = []
            titles = items.filter { $0.genres?.contains(genre) == true }
        } else {
            let featured = Array(picks.prefix(columns))
            let ids = Set(featured.map(\.id))
            suggestions = featured
            titles = items.filter { !ids.contains($0.id) }
        }
    }
}
// Navigation works in logical cells, independently of poster geometry.
struct DiscoverCursor:Equatable {
    enum Direction:CaseIterable { case left,right,up,down }
    enum Destination:Equatable { case poster(DiscoverCursor),keyboard,controls }
    var row=0
    var column=0

    func clamped(to counts:[Int])->Self {
        guard !counts.isEmpty else { return Self() }
        let r=min(max(0,row),counts.count-1)
        return Self(row:r,column:max(0,min(column,counts[r]-1)))
    }
    // Left depends only on the live column. Pagination may add rows while
    // the same keyboard handoff handler remains installed.
    var leftDestination:Destination {
        column > 0 ? .poster(Self(row:row,column:column-1)) : .keyboard
    }
    func moving(_ direction:Direction,counts:[Int])->Destination {
        var next=clamped(to:counts)
        switch direction {
        case .left: return next.leftDestination
        case .right: next.column+=1
        case .up:
            if next.row == 0 { return .controls }
            next.row-=1
        case .down: next.row+=1
        }
        return .poster(next.clamped(to:counts))
    }
}

enum DiscoverShelf:String,CaseIterable,Hashable {
    case trending, seasonal, following, popular, rated, recent

    func query(for season:AnimeSeason) -> DiscoverQuery {
        switch self {
        case .following: DiscoverQuery(mode:.popular,filters:.seasonal(AnimeSeason(quarter:(season.quarter+1)%4,year:season.year+(season.quarter==3 ? 1 : 0))))
        case .seasonal: DiscoverQuery(mode:.popular,filters:.seasonal(season))
        case .trending: DiscoverQuery(mode:.trending,filters:DiscoverFilters())
        case .popular: DiscoverQuery(mode:.popular,filters:DiscoverFilters())
        case .rated: DiscoverQuery(mode:.rated,filters:DiscoverFilters())
        case .recent: DiscoverQuery(mode:.recent,filters:DiscoverFilters())
        }
    }
    func title(for season:AnimeSeason) -> String {
        switch self {
        case .trending: "Trending Now"
        case .seasonal: "Popular · " + season.label
        case .following: "Next Season · " + AnimeSeason(quarter:(season.quarter+1)%4,year:season.year+(season.quarter==3 ? 1 : 0)).label
        default: (query(for:season).mode ?? .popular).rawValue
        }
    }
}

extension AniList {
    static func discoverShelves(_ season:AnimeSeason) async throws -> [DiscoverShelf:[AniListDetail]] {
        struct Row:Decodable { let media:[AniListDetail] }
        struct Reply:Decodable { let data:[String:Row] }
        let rows = DiscoverShelf.allCases.map { shelf in
            let date = shelf == .seasonal ? ",season:$season,seasonYear:$year" : (shelf == .following ? ",season:$next,seasonYear:$nextYear" : "")
            let sort = (shelf.query(for:season).mode ?? .popular).sort
            return """
            \(shelf.rawValue):Page(page:1,perPage:12) {
                media(type:ANIME,isAdult:false,status_not:CANCELLED,sort:[\(sort),ID]\(date)) {
                    id format status season seasonYear title { english romaji native }
                    genres episodes premiere:startDate {year month day} coverImage {large}
                }
            }
            """
        }
        let reply:Reply = try await request("""
        query($season:MediaSeason!,$year:Int!,$next:MediaSeason!,$nextYear:Int!) {
            \(rows.joined(separator:"\n"))
        }
        """,["season":season.code,"year":season.year,"next":AnimeSeason(quarter:(season.quarter+1)%4,year:season.year).code,"nextYear":season.year+(season.quarter==3 ? 1 : 0)],nil)
        return Dictionary(uniqueKeysWithValues:DiscoverShelf.allCases.map { ($0,reply.data[$0.rawValue]?.media ?? []) })
    }
}


struct EpisodeRecord:Decodable {
    let seasonNumber:Int
    let number:Int
    let name:String?
    let overview:String?
    let image:String?
    var artwork:URL? {
        guard let image,let url=URL(string:image),url.scheme=="https",
              let host=url.host,["image.tmdb.org","images.plex.tv","metadata-static.plex.tv","artworks.thetvdb.com"].contains(host) else { return nil }
        return url
    }
}

extension EpisodeRecord {
    func still() async -> Data? {
        guard let artwork else { return nil }
        let key="episode-still:"+artwork.absoluteString
        if let data=ImageCache.shared.data(for:key) { return data }
        guard let (data,response)=try? await Plex.session.data(from:artwork),
              response.mimeType?.hasPrefix("image/")==true,!data.isEmpty else { return nil }
        ImageCache.shared.store(data,for:key)
        return data
    }
}

extension Plex {
    struct CatalogEntry:Decodable {
        let index,parentIndex:Int?
        let title,summary,thumb,guid:String?
        func record(source:Int,destination:Int,offset:Int) -> EpisodeRecord? {
            guard parentIndex==source,let index,index>offset else { return nil }
            return EpisodeRecord(seasonNumber:destination,number:index-offset,name:title,overview:summary,image:thumb)
        }
    }

    private func catalogChildren(_ guid:String?,kind:String,account:String) async -> [CatalogEntry] {
        struct Page:Decodable {
            struct Container:Decodable { let Metadata:[CatalogEntry]; let totalSize:Int? }
            let MediaContainer:Container
        }
        guard let guid,guid.hasPrefix("plex://"+kind+"/"),let id=guid.split(separator:"/").last,
              id.count==24,id.allSatisfy({$0.isHexDigit}) else { return [] }
        var rows=[CatalogEntry]()
        while !Task.isCancelled {
            let url=URL(string:"https://metadata.provider.plex.tv/library/metadata/\(id)/children?X-Plex-Container-Start=\(rows.count)&X-Plex-Container-Size=100")!
            var request=URLRequest(url:url,timeoutInterval:10)
            request.setValue(account,forHTTPHeaderField:"X-Plex-Token")
            request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
            request.setValue("Miru",forHTTPHeaderField:"X-Plex-Product")
            request.setValue("application/json",forHTTPHeaderField:"Accept")
            guard let (data,_)=try? await Self.session.data(for:request),
                  let page=try? JSONDecoder().decode(Page.self,from:data).MediaContainer,
                  let first=page.Metadata.first,!rows.contains(where:{$0.index==first.index}) else { break }
            rows+=page.Metadata
            if rows.count >= (page.totalSize ?? rows.count) { break }
        }
        return rows
    }

    func correctedRecords(for show:Item,season:Int,episodes:[Item]) async -> [EpisodeRecord] {
        guard let shift=episodes.compactMap(\.seasonOffset).first,shift>0,
              let account=try? Vault.read("plex") else { return [] }
        let local=try? await get("library/metadata/"+show.id+"/children").Metadata
        let localID=local?.first(where:{$0.index==season})?.guid
        let direct=await catalogChildren(localID,kind:"season",account:account)
        if !direct.isEmpty {
            return direct.compactMap { $0.record(source:season,destination:season,offset:0) }
        }
        let seasons=await catalogChildren(show.guid,kind:"show",account:account)
        if let exact=seasons.first(where:{$0.index==season}) {
            let entries=await catalogChildren(exact.guid,kind:"season",account:account)
            return entries.compactMap { $0.record(source:season,destination:season,offset:0) }
        }
        // A single catalog season can span multiple local cour folders.
        let regular=seasons.filter { ($0.index ?? 0)>0 }
        guard regular.count==1,regular.first?.index==1,season>1 else { return [] }
        let entries=await catalogChildren(regular.first?.guid,kind:"season",account:account)
        guard entries.contains(where:{$0.index==shift}),entries.contains(where:{$0.index==shift+1}) else { return [] }
        return entries.compactMap { $0.record(source:1,destination:season,offset:shift) }
    }
}

extension Plex {
    func continueShelf() async throws -> [Item] {
        try await get("hubs/home/continueWatching").Metadata ?? []
    }

    func shelfItems(_ sections:[Section],episodes:Bool) async throws -> [Item] {
        var list=[Item]()
        for section in sections where section.type=="show" {
            try Task.checkCancellation()
            var query=[URLQueryItem(name:"type",value:episodes ? "4" : "3")]
            if episodes { query.append(URLQueryItem(name:"sort",value:"addedAt:desc")) }
            let page=try await get("library/sections/"+section.key+"/all",query:query,limit:episodes ? 100 : nil)
            list += page.Metadata ?? []
        }
        return list
    }
}

struct HomePick:Identifiable {
    let title:Plex.Item
    let episode:Plex.Item?
    var id:String { title.id }
    var target:Plex.Item { episode ?? title }
    static func picks(_ rows:[Plex.Item],library:[Plex.Item]) -> [Self] {
        let byID=Dictionary(library.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        var seen=Set<String>()
        return rows.compactMap { row in
            guard let title=byID[row.grandparentRatingKey ?? row.id],seen.insert(title.id).inserted else { return nil }
            return Self(title:title,episode:row.type=="episode" ? row : nil)
        }
    }
}

struct LibraryLookup {
    let names:[String:[Plex.Item]]
    let seasons:[String:Set<Int>]
    init(_ items:[Plex.Item],seasons:[Plex.Item]) {
        var map=[String:[Plex.Item]]()
        for item in items {
            for key in Set([item.title,item.originalTitle].compactMap{$0}.map(SeasonMatch.clean)) where !key.isEmpty {
                map[key,default:[]].append(item)
            }
        }
        self.names=map
        var available=[String:Set<Int>]()
        for season in seasons {
            if let show=season.parentRatingKey,let index=season.index,(season.leafCount ?? 1)>0 {
                available[show,default:[]].insert(index)
            }
        }
        self.seasons=available
    }
    func match(_ media:AniListDetail) -> Plex.Item? {
        var seen=Set<String>()
        let candidates=[media.title.english,media.title.romaji,media.title.native].compactMap{$0}.flatMap { title in
            (names[SeasonMatch.clean(title)] ?? []) + (names[SeasonLanding.titleParts(title).name] ?? [])
        }.filter { seen.insert($0.id).inserted }
        if media.format=="MOVIE" {
            let exact=Set([media.title.english,media.title.romaji,media.title.native].compactMap{$0}.map(SeasonMatch.clean))
            let hits=candidates.filter { $0.type=="movie" && !exact.isDisjoint(with:[$0.title,$0.originalTitle].compactMap{$0}.map(SeasonMatch.clean)) && ($0.year==nil || media.seasonYear==nil || $0.year==media.seasonYear) }
            return hits.count==1 ? hits.first : nil
        }
        guard let match=SeasonLanding.match(media,library:candidates) else { return nil }
        if let available=seasons[match.show.id],!available.contains(match.season) { return nil }
        if match.season>1 && seasons[match.show.id]==nil { return nil }
        return match.show
    }
}

extension Anime {
    var homeDetail:AniListDetail {
        AniListDetail(id:id,title:title,format:format,status:broadcastStatus,season:nil,seasonYear:seasonYear,
            episodes:episodes,duration:nil,source:nil,averageScore:averageScore,meanScore:nil,popularity:nil,
            genres:genres,description:description,siteUrl:nil,trailer:nil,
            studios:nil,premiere:premiere,nextAiringEpisode:nil,coverImage:coverImage,bannerImage:bannerImage)
    }
}

extension AniList {
    static func similar(to id:Int) async throws -> [AniListDetail] {
        struct Result:Decodable {
            struct DataNode:Decodable {
                struct Title:Decodable {
                    struct Recommendations:Decodable {
                        struct Node:Decodable { let mediaRecommendation:AniListDetail? }
                        let nodes:[Node]
                    }
                    let recommendations:Recommendations
                }
                let Media:Title
            }
            let data:DataNode
        }
        let result:Result=try await request("""
        query($id:Int!) {
          Media(id:$id,type:ANIME) {
            recommendations(sort:RATING_DESC,perPage:16) {
              nodes { mediaRecommendation { id isAdult type format status title { english romaji native }
                seasonYear episodes genres coverImage { large } premiere:startDate {year month day} } }
            }
          }
        }
        """,["id":id],nil)
        return result.data.Media.recommendations.nodes.compactMap(\.mediaRecommendation).filter { $0.isAdult==false && $0.type=="ANIME" && $0.status != "CANCELLED" }
    }
}

extension HomePick {
    static func watchingEntry(for item:Plex.Item,in watchingEntries:[AniListEntry]) -> AniListEntry? {
        guard !watchingEntries.isEmpty else { return nil }
        let plexRoots = Set([item.title,item.originalTitle]
            .compactMap { $0 }
            .map { Self.matchRoot($0) }
            .filter { !$0.isEmpty })
        guard !plexRoots.isEmpty else { return nil }
        return watchingEntries.first { entry in
            if let format=entry.media.format,(format=="MOVIE") != (item.type=="movie") { return false }
            let entryNames = ([entry.media.title.english,entry.media.title.romaji,entry.media.title.native] + (entry.media.synonyms ?? []))
                .compactMap { $0 }
                .map { Self.matchRoot($0) }
                .filter { !$0.isEmpty }
            return entryNames.contains { eName in
                plexRoots.contains { pName in
                    eName == pName ||
                    (pName.count >= 5 && eName.hasPrefix(pName + " ")) ||
                    (eName.count >= 5 && pName.hasPrefix(eName + " "))
                }
            }
        }
    }

    private static func matchRoot(_ raw:String) -> String {
        var name = SeasonMatch.split(raw).name
        // Strip trailing Roman-numeral / Part / Cour season tags (e.g. "Date A Live V", "Show Part 2").
        let suffixes = [
            #" (?:part|cour) [0-9]+$"#,
            #" (?:ii|iii|iv|v|vi|vii|viii|ix|x)$"#,
            #" the final season$"#,
            #" final season$"#
        ]
        for pattern in suffixes {
            if let range = name.range(of:pattern,options:.regularExpression) {
                name = String(name[..<range.lowerBound]).trimmingCharacters(in:.whitespaces)
            }
        }
        return name
    }
}
