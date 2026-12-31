import Foundation

struct CastMember: Decodable, Identifiable {
    struct Name: Decodable { let full, native:String? }
    struct Portrait: Decodable { let medium:URL? }
    let id:Int
    let name:Name
    let image:Portrait?
    var role:String?
    var actors:[VoiceCredit] = []
    enum CodingKeys:String,CodingKey { case id,name,image }
}

struct VoiceCredit:Decodable,Identifiable {
    let id:Int
    let name:CastMember.Name
    let image:CastMember.Portrait?
    let languageV2:String?
}

struct CharacterProfile:Decodable {
    struct Birthday:Decodable {
        let year, month, day:Int?
        var display:String? {
            guard let month, (1...12).contains(month) else { return year.map(String.init) }
            let name = Calendar(identifier:.gregorian).monthSymbols[month-1]
            return name + (day.map { " " + String($0) } ?? "") + (year.map { ", " + String($0) } ?? "")
        }
    }
    struct Picture:Decodable { let large:URL? }
    let image:Picture?
    let age,gender,bloodType,description:String?
    let dateOfBirth:Birthday?
    var biography:String {
        (description ?? "")
            .replacingOccurrences(of:#"(?s)~!.*?(!~|$)"#,with:"[Spoiler hidden]",options:.regularExpression)
            .replacingOccurrences(of:#"\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
            .replacingOccurrences(of:"**",with:"")
            .replacingOccurrences(of:"__",with:"")
            .replacingOccurrences(of:"<br>",with:"\n")
            .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct SeasonCandidate: Decodable {
    struct DateParts:Decodable { let year:Int?; var month,day:Int? }
    struct Relations:Decodable {
        struct Edge:Decodable {
            struct Node:Decodable { let id:Int; var type,format:String? }
            let relationType:String?
            let node:Node
        }
        let edges:[Edge]
    }
    let id:Int
    let title:Anime.Title
    let synonyms:[String]?
    let startDate:DateParts?
    let episodes:Int?
    let format:String?
    let relations:Relations?
    var coverImage:Anime.Cover?
    var status:String?
    var isAdult:Bool?
    var aliases:[String] { [title.english,title.romaji,title.native].compactMap{$0} + (synonyms ?? []) }
    var sequels:Set<Int> {
        Set((relations?.edges ?? []).filter{$0.relationType == "SEQUEL"}.map{$0.node.id})
    }
}

struct SeasonMatch {
    let names:[String]
    let season:Int
    let year:Int?
    let count:Int
    let movie:Bool

    static func clean(_ input:String) -> String {
        input.folding(options:[.diacriticInsensitive,.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted).filter{!$0.isEmpty}.joined(separator:" ")
    }

    static func split(_ title:String) -> (name:String,number:Int?) {
        let normalized = clean(title)
        let patterns = [#" (?:season |s)([0-9]+)$"#,#" ([0-9]+)(?:st|nd|rd|th) season$"#,#" ([2-9])$"#]
        for pattern in patterns {
            guard let range = normalized.range(of:pattern,options:.regularExpression) else { continue }
            return (String(normalized[..<range.lowerBound]),Int(normalized[range].filter(\.isNumber)))
        }
        return (normalized,nil)
    }

    func best(_ candidates:[SeasonCandidate], previous:Set<Int> = []) -> SeasonCandidate? {
        let roots = Set(names.map { Self.split($0).name }.filter{!$0.isEmpty})
        let ranked = candidates.compactMap { candidate -> (SeasonCandidate,Int)? in
            let format = candidate.format ?? ""
            if movie && format != "MOVIE" { return nil }
            if !movie && ["MOVIE","MUSIC"].contains(format) { return nil }
            let sequel = previous.contains(candidate.id)
            let exactYear = year != nil && candidate.startDate?.year == year
            let exactCount = count > 0 && count == candidate.episodes
            var affinity = 0
            for alias in candidate.aliases {
                let parsed = Self.split(alias)
                let exact = roots.contains(parsed.name)
                let related = roots.contains { $0.count >= 4 && parsed.name.hasPrefix($0 + " ") }
                if let n = parsed.number, n != season { continue }
                if exact {
                    if parsed.number == season { affinity = max(affinity,110) }
                    else if season <= 1 { affinity = max(affinity,80) }
                    else if exactYear { affinity = max(affinity,60) }
                } else if related && (exactYear || sequel) { affinity = max(affinity,54) }
            }
            if sequel && (exactYear || year == nil || exactCount) { affinity = max(affinity,84) }
            guard affinity > 0 else { return nil }
            if season == 0 && !["OVA","SPECIAL","TV_SPECIAL"].contains(format) { return nil }
            if let year, let y = candidate.startDate?.year, abs(year-y) > 1 && !sequel { return nil }
            let score = affinity + (exactYear ? 32 : 0) + (exactCount ? 12 : 0) + (sequel ? 25 : 0)
            return (candidate,score)
        }.sorted { $0.1 > $1.1 }
        guard let first = ranked.first, ranked.count == 1 || first.1 - ranked[1].1 >= 6 else { return nil }
        return first.0
    }
}

extension AniList {
    private static let candidateFields = """
      id format status isAdult coverImage { large } title { english romaji native } synonyms startDate { year month day } episodes
      relations { edges { relationType node { id type format } } }
    """

    static func candidates(_ title:String) async throws -> [SeasonCandidate] {
        struct Response:Decodable {
            struct Payload:Decodable {
                struct PageData:Decodable { let media:[SeasonCandidate] }
                let Page:PageData
            }
            let data:Payload
        }
        let query = """
        query($search:String!) {
            Page(perPage:25) {
                media(type:ANIME, search:$search, sort:SEARCH_MATCH) { \(candidateFields) }
            }
        }
        """
        let response:Response = try await request(query,["search":title],nil)
        return response.data.Page.media
    }

    static func profile(_ id:Int) async throws -> CharacterProfile {
        struct Response:Decodable {
            struct Payload:Decodable { let Character:CharacterProfile }
            let data:Payload
        }
        let query = """
        query($id:Int!) {
            Character(id:$id) {
                image { large } age gender bloodType dateOfBirth { year month day }
                description(asHtml:false)
            }
        }
        """
        let response:Response = try await request(query,["id":id],nil)
        return response.data.Character
    }

    static func characters(_ id:Int) async throws -> [CastMember] {
        struct Response:Decodable {
            struct Payload:Decodable {
                struct Show:Decodable {
                    struct Connection:Decodable {
                        struct Edge:Decodable { let role:String?; let node:CastMember; let voiceActors:[VoiceCredit]? }
                        let edges:[Edge]
                    }
                    let characters:Connection
                }
                let Media:Show
            }
            let data:Payload
        }
        let query = """
        query($id:Int!) {
            Media(id:$id,type:ANIME) {
                characters(page:1,perPage:25,sort:[ROLE,RELEVANCE]) {
                    edges {
                        role
                        node { id name { full native } image { medium } }
                        voiceActors { id name { full native } languageV2 image { medium } }
                    }
                }
            }
        }
        """
        let response:Response = try await request(query,["id":id],nil)
        return response.data.Media.characters.edges.map { edge in
            var member = edge.node
            member.role = edge.role
            member.actors = (edge.voiceActors ?? []).sorted { a,b in
                let left = a.languageV2 ?? ""
                let right = b.languageV2 ?? ""
                if left == right { return (a.name.full ?? "") < (b.name.full ?? "") }
                return left == "Japanese" || (right != "Japanese" && left < right)
            }
            return member
        }
    }
}

actor CastLibrary {
    static let shared = CastLibrary()
    private var titles:[String:[SeasonCandidate]] = [:]
    private var people:[Int:[CastMember]] = [:]
    private var matched: [String:Int] = [:]
    private var relationNodes:[Int:SeasonCandidate] = [:]
    private var relatedCache:[Int:Franchise] = [:]
    func matchedID(machine:String,show:String,season:Int) -> Int? { matched["\(machine).\(show).\(season)"] }

    nonisolated static func manualKey(machine:String,show:String,season:Int) -> String {
        "match.\(machine).\(show).\(season)"
    }

    nonisolated static func manualMatchID(machine:String,show:String,season:Int) -> Int? {
        let perSeason = UserDefaults.standard.integer(forKey:manualKey(machine:machine,show:show,season:season))
        if perSeason > 0 { return perSeason }
        if season == 1 || season == 0 {
            let legacy = UserDefaults.standard.integer(forKey:"match.\(machine).\(show)")
            if legacy > 0 { return legacy }
        }
        return nil
    }

    func setManualMatch(_ id:Int?, machine:String, show:String, season:Int) {
        let key = Self.manualKey(machine:machine,show:show,season:season)
        if let id, id > 0 {
            UserDefaults.standard.set(id,forKey:key)
            matched["\(machine).\(show).\(season)"] = id
        } else {
            UserDefaults.standard.removeObject(forKey:key)
            if season == 1 || season == 0 {
                UserDefaults.standard.removeObject(forKey:"match.\(machine).\(show)")
            }
            matched.removeValue(forKey:"\(machine).\(show).\(season)")
        }
    }

    static func explicitSeason(_ title:String) -> Int? {
        let name = SeasonMatch.clean(title)
        guard name.contains("season") || name.range(of:#" s[0-9]+$"#,options:.regularExpression) != nil else { return nil }
        return SeasonMatch.split(title).number
    }

    func cast(show:Plex.Item, season:Int, episodes:[Plex.Item], machine:String, preferred:Int? = nil) async throws -> [CastMember] {
        let movie = show.type == "movie"
        let number = movie ? 1 : (season == 1 ? Self.explicitSeason(show.title) ?? 1 : season)
        let manual = Self.manualMatchID(machine:machine,show:show.id,season:season)
        let legacy = UserDefaults.standard.integer(forKey:"match." + machine + "." + show.id)
        var id = manual ?? preferred ?? (number == 1 && legacy > 0 ? legacy : nil)
        if id == nil {
            let name = Self.explicitSeason(show.title) == nil ? SeasonMatch.clean(show.title) : SeasonMatch.split(show.title).name
            guard !name.isEmpty else { return [] }
            let names = [show.title,show.originalTitle].compactMap{$0}
            var candidates:[SeasonCandidate]
            if let cached = titles[name] { candidates = cached }
            else {
                candidates = try await AniList.candidates(name)
                try Task.checkCancellation()
                if candidates.isEmpty, let original = show.originalTitle { candidates = try await AniList.candidates(original) }
                titles[name] = candidates
            }
            let date = episodes.first?.originallyAvailableAt.flatMap { Int($0.prefix(4)) }
            let episodeYear = episodes.first?.year
            let year = date ?? (number > 1 && episodeYear == show.year ? nil : episodeYear) ?? (number == 1 ? show.year : nil)
            let target = SeasonMatch(names:names,season:number,year:year,count:episodes.count,movie:movie)
            var prior = Set<Int>()
            if number > 1 && number < 30 {
                for n in 1..<number {
                    let earlier = SeasonMatch(names:names,season:n,year:n == 1 ? show.year : nil,count:0,movie:false)
                    let entry = earlier.best(candidates,previous:prior)
                    prior = entry?.sequels ?? []
                    if n == 1 && legacy > 0 { prior = candidates.first{$0.id == legacy}?.sequels ?? prior }
                }
            }
            id = target.best(candidates,previous:prior)?.id
            if id == nil, number > 1, !movie {
                try Task.checkCancellation()
                let query = name + " season " + String(number)
                if titles[query] == nil { titles[query] = try await AniList.candidates(query) }
                id = target.best(titles[query] ?? [],previous:prior)?.id
            }
        }
        guard let id else { return [] }
        matched["\(machine).\(show.id).\(season)"] = id
        if let cached = people[id] { return cached }
        try Task.checkCancellation()
        let result = try await AniList.characters(id)
        people[id] = result
        return result
    }
}

struct Franchise {
    let order:[RelatedTitle]
    let missing:Set<Int>
}

struct RelatedTitle:Identifiable {
    static let extras = ["OVA","SPECIAL","TV_SPECIAL"]
    var extra:Bool { Self.extras.contains(media.format ?? "") }
    var mainSeries = false
    var position = 0
    var kind:String {
        if media.format == "MOVIE" { return "Film" }
        if extra { return media.format == "OVA" ? "OVA" : "Special" }
        return mainSeries ? "Series" : "Spin-off"
    }
    let media:SeasonCandidate
    var id:Int { media.id }
    var distinctName:String?
    var title:String { distinctName ?? media.aliases.first ?? "Untitled" }
    var subtitle:String {
        ["#\(position)",kind,media.startDate?.year.map(String.init)].compactMap{$0}.joined(separator:" · ")
    }

    // Only walk the main timeline. Branches are destinations, never bridges to other franchises.
    static func resolve(_ root:Int, in graph:[Int:SeasonCandidate]) -> Franchise {
        let series = ["TV","TV_SHORT","ONA"]
        var pending = [root], visited = Set<Int>(), missing = Set<Int>(), branches = Set<Int>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            guard let item = graph[id] else { missing.insert(id); continue }
            guard item.isAdult != true else { continue }
            for edge in item.relations?.edges ?? [] where edge.node.type == "ANIME" {
                let next = edge.node.id
                switch edge.relationType {
                case "PREQUEL","SEQUEL": pending.append(next)
                case "SIDE_STORY","SPIN_OFF","ALTERNATIVE":
                    if edge.node.format == "MOVIE" || extras.contains(edge.node.format ?? "") || (edge.relationType == "SPIN_OFF" && series.contains(edge.node.format ?? "")) {
                        branches.insert(next)
                        if graph[next] == nil { missing.insert(next) }
                    }
                default: break
                }
            }
        }
        let results = visited.union(branches).compactMap { id -> RelatedTitle? in
            guard let item = graph[id], item.isAdult != true, item.status != "NOT_YET_RELEASED",
                  item.status != "CANCELLED", item.format == "MOVIE" || extras.contains(item.format ?? "") || series.contains(item.format ?? "") else { return nil }
            return RelatedTitle(mainSeries:visited.contains(id) && series.contains(item.format ?? ""),media:item)
        }.sorted { lhs,rhs in
            let a = lhs.media.startDate, b = rhs.media.startDate
            return (a?.year ?? 9999,a?.month ?? 13,a?.day ?? 32,lhs.id) < (b?.year ?? 9999,b?.month ?? 13,b?.day ?? 32,rhs.id)
        }
        let groups = Dictionary(grouping:results,by:{$0.title})
        let entries = results.map { entry in
            var result = entry
            if (groups[entry.title]?.count ?? 0) > 1 { result.distinctName = entry.media.title.romaji }
            return result
        }
        // Follow explicit chronology first. Release date breaks ties between independent branches.
        var dependencies:[Int:Set<Int>] = [:]
        for entry in entries {
            for edge in entry.media.relations?.edges ?? [] {
                if edge.relationType == "PREQUEL" { dependencies[entry.id,default:[]].insert(edge.node.id) }
                if edge.relationType == "SEQUEL" { dependencies[edge.node.id,default:[]].insert(entry.id) }
            }
        }
        var remaining = entries, order:[RelatedTitle] = []
        while !remaining.isEmpty {
            let ids = Set(remaining.map(\.id))
            let index = remaining.firstIndex { dependencies[$0.id,default:[]].isDisjoint(with:ids) } ?? 0
            var next = remaining.remove(at:index)
            next.position = order.count + 1
            order.append(next)
        }
        return Franchise(order:order,missing:missing)
    }
}

extension AniList {
    static func relatedBatch(_ ids:[Int]) async throws -> [SeasonCandidate] {
        struct Response:Decodable {
            struct Payload:Decodable {
                struct Results:Decodable { let media:[SeasonCandidate] }
                let Page:Results
            }
            let data:Payload
        }
        let response:Response = try await request("""
        query($ids:[Int]) { Page(perPage:25) { media(type:ANIME,id_in:$ids) { \(candidateFields) } } }
        """,["ids":ids],nil)
        return response.data.Page.media
    }
}

extension CastLibrary {
    func related(_ root:Int) async -> Franchise {
        if let cached = relatedCache[root] { return cached }
        var graph = Dictionary(titles.values.joined().map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        graph.merge(relationNodes,uniquingKeysWith:{ first,_ in first })
        var result = RelatedTitle.resolve(root,in:graph)
        for _ in 0..<12 {
            if result.missing.isEmpty { break }
            guard !Task.isCancelled, let batch = try? await AniList.relatedBatch(Array(result.missing.sorted().prefix(25))), !batch.isEmpty else { break }
            for item in batch { graph[item.id] = item; relationNodes[item.id] = item }
            result = RelatedTitle.resolve(root,in:graph)
        }
        if result.missing.isEmpty { relatedCache[root] = result }
        return result
    }

    func upcomingSequels(for root:Int) async -> [SeasonCandidate] {
        if relationNodes[root] == nil, let fetched = try? await AniList.relatedBatch([root]) {
            for item in fetched { relationNodes[item.id] = item }
        }
        guard let current = relationNodes[root] else { return [] }
        let sequelIDs = (current.relations?.edges ?? [])
            .filter { $0.relationType == "SEQUEL" && $0.node.type == "ANIME" }
            .map(\.node.id)
        let missing = sequelIDs.filter { relationNodes[$0] == nil }
        if !missing.isEmpty, let fetched = try? await AniList.relatedBatch(missing) {
            for item in fetched { relationNodes[item.id] = item }
        }
        return sequelIDs.compactMap { id in
            guard let node = relationNodes[id], node.status == "NOT_YET_RELEASED", node.isAdult != true else { return nil }
            return node
        }
    }
}

extension RelatedTitle {
    func matches(_ candidate:Plex.Item,show:Plex.Item) -> Bool {
        let episode = candidate.type == "episode"
        if episode && (!extra || candidate.parentIndex != 0) { return false }
        if !episode, let year = candidate.year, let release = media.startDate?.year, year != release { return false }
        func normalize(_ title:String) -> String {
            SeasonMatch.clean(title).replacingOccurrences(of:"judgement",with:"judgment")
                .split(separator:" ").filter { !["movie","the","gekijouban","ova","oad","special","specials"].contains($0) }.joined()
        }
        let prefixes = [show.title,show.originalTitle].compactMap{$0}.map(normalize).filter{!$0.isEmpty}
        func keys(_ title:String) -> Set<String> {
            let full = normalize(title)
            var result = Set([full])
            if episode {
                if let colon = title.lastIndex(of:":"), prefixes.contains(where:{ full.hasPrefix($0) }) {
                    let suffix = normalize(String(title[title.index(after:colon)...]))
                    if suffix.count >= 4 { result.insert(suffix) }
                }
                for prefix in prefixes where full.hasPrefix(prefix) {
                    let short = String(full.dropFirst(prefix.count))
                    if short.count >= 4 { result.insert(short) }
                }
            }
            return result.subtracting([""])
        }
        let aliases = distinctName == nil ? media.aliases : [title,media.title.native].compactMap{$0}
        let names = Set(aliases.flatMap(keys))
        return [candidate.title,candidate.originalTitle].compactMap{$0}.contains { !keys($0).isDisjoint(with:names) }
    }
}

struct SeasonLanding {
    let show:Plex.Item
    let season:Int
    let media:AniListDetail

    static func titleParts(_ title:String) -> (name:String,number:Int?) {
        let basic=SeasonMatch.split(title)
        if basic.number != nil && !basic.name.hasSuffix(" cour") { return basic }
        let name=SeasonMatch.clean(title)
        for pattern in [#" (?:cour )([0-9]+)$"#,#" ([0-9]+)(?:st|nd|rd|th) cour$"#] {
            if let range=name.range(of:pattern,options:.regularExpression) {
                return (String(name[..<range.lowerBound]),Int(name[range].filter(\.isNumber)))
            }
        }
        let numerals=["ii":2,"iii":3,"iv":4,"v":5,"vi":6,"vii":7,"viii":8,"ix":9,"x":10]
        if let last=name.split(separator:" ").last,let number=numerals[String(last)],name.count>last.count+1 {
            return (String(name.dropLast(last.count+1)),number)
        }
        return basic
    }

    static func match(_ media:AniListDetail, library:[Plex.Item], timeline:[RelatedTitle] = []) -> Self? {
        guard ["TV","TV_SHORT","ONA"].contains(media.format ?? "") else { return nil }
        let titles=[media.title.english,media.title.romaji,media.title.native].compactMap{$0}
        let exact=Set(titles.map(SeasonMatch.clean)).subtracting([""])
        let parts=titles.map(titleParts)
        let declared=parts.compactMap(\.number).first
        let main=timeline.filter(\.mainSeries)
        let position=main.firstIndex { $0.id == media.id }
        var roots=Set(parts.map(\.name)).subtracting([""])
        var number=declared ?? 1
        if let position,position>0,let first=main.first {
            roots.formUnion(first.media.aliases.map { SeasonMatch.split($0).name }.filter { !$0.isEmpty })
            if declared == nil {
                guard !titles.contains(where:{ SeasonMatch.clean($0).range(of:#"\b(part|cour) \d+"#,options:.regularExpression) != nil }) else { return nil }
                number=position+1
            }
        }
        let candidates=library.filter { $0.type=="show" }
        func names(_ show:Plex.Item) -> Set<String> {
            Set([show.title,show.originalTitle].compactMap{$0}.map(SeasonMatch.clean))
        }
        let core=candidates.filter { !names($0).isDisjoint(with:roots) }
        let matches=core.isEmpty ? candidates.filter { !names($0).isDisjoint(with:exact) } : core
        let year=number==1 ? (media.premiere?.year ?? media.seasonYear) : main.first?.media.startDate?.year
        let filtered=matches.filter { year==nil || $0.year==nil || $0.year==year }
        guard filtered.count==1,let show=filtered.first else { return nil }
        return Self(show:show,season:core.isEmpty ? 1 : number,media:media)
    }
}

// All comparisons happen in season coordinates. Convert back only for release requests.
struct SeasonInventory {
    let offset:Int
    let missing:[Int]
    let upcoming:[Int]
    init(local:[Plex.Item],listed:Set<Int>,media:AniListDetail?,fromDiscover:Bool) {
        let shift=local.compactMap(\.seasonOffset).first ?? 0
        offset=shift
        let owned=Set(local.map(\.episodeNumber).filter { $0>0 })
        let first=owned.min() ?? 1, last=owned.max() ?? 0
        var possible=Set(listed.filter { $0>0 }.map { $0>shift ? $0-shift : $0 })
        if first<last,last-first<500 { possible.formUnion(first...last) }
        var future=Set<Int>()
        if let media,fromDiscover || first==1 {
            let total=media.episodes ?? 0
            let next=media.nextAiringEpisode?.episode ?? (media.status=="NOT_YET_RELEASED" ? 1 : nil)
            if let next,next>0 {
                if next>1 { possible.formUnion(1..<next) }
                possible=possible.filter { $0<next }
                future.formUnion(next...max(next,total))
            } else if total>0 && (media.status=="FINISHED" || fromDiscover) {
                possible.formUnion(1...total)
            }
            if fromDiscover,total>0 { possible=possible.filter { $0<=total } }
        }
        missing=possible.subtracting(owned).sorted().map { $0+shift }
        upcoming=future.subtracting(owned).sorted()
    }
}
