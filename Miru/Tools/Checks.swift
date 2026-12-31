import Foundation

@main struct Checks {
    static func main() throws {
        let good = URL(string:"miru://oauth/anilist#access_token=test%2Bvalue&state=ok")!
        precondition(AniLogin.parse(good,state:"ok") == "test+value")
        precondition(AniLogin.parse(good,state:"wrong") == nil)
        precondition(AniLogin.parse(URL(string:"miru://other/anilist#access_token=test&state=ok")!,state:"ok") == nil)
        precondition(AniLogin.parse(URL(string:"miru://oauth/anilist#access_token=test")!,state:"ok") == nil)
        let sample = #"{"id":10,"title":{"romaji":"Test"},"mediaListEntry":{"status":"CURRENT","progress":3},"genres":[]}"#
        let anime = try JSONDecoder().decode(Anime.self,from:Data(sample.utf8))
        precondition(anime.mediaListEntry?.progress == 3)
        let pin = try JSONDecoder().decode(PlexAccount.Pin.self,from:Data(#"{"id":1,"code":"sample","authToken":null}"#.utf8))
        precondition(pin.authToken == nil)
        let server = try JSONDecoder().decode(Server.self,from:Data(#"{"name":"Home","clientIdentifier":"123","provides":"server","connections":[{"uri":"https://example.org","local":true}]}"#.utf8))
        precondition(server.connections?.first?.local == true)
        precondition((try? Plex(address:"http://example.org",token:"sample")) == nil)
        let client = try Plex(address:"https://example.org:32400",token:"sample")
        let movie = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"10","type":"movie","title":"Test","Media":[{"container":"mp4","Part":[{"key":"/library/parts/3/1/movie.mp4"}]}]}"#.utf8))
        let episode = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"11","type":"episode","parentIndex":1,"index":5,"title":"Test","Media":[{"container":"mkv","Part":[{"key":"/library/parts/4/1/video.mkv"}]}]}"#.utf8))
        let file = try client.streamURL(for:movie,sessionID:"test",direct:true)
        precondition(file.path == "/library/parts/3/1/movie.mp4")
        precondition(episode.directPath == nil)
        precondition(episode.episodeLabel == "S1 E5  ·  Test")
        let hls = try client.streamURL(for:episode,sessionID:"test",direct:false)
        precondition(hls.path == "/video/:/transcode/universal/start.m3u8")
        let fields = URLComponents(url:hls,resolvingAgainstBaseURL:false)!.queryItems!
        precondition(fields.contains(URLQueryItem(name:"path",value:"/library/metadata/11")))
        precondition(fields.contains(URLQueryItem(name:"session",value:"test")))
        let master = "#EXTM3U\r\n#EXT-X-STREAM-INF:BANDWIDTH=5000000\r\nsession/test/base/index.m3u8?offset=0\r\n"
        let video = try client.rendition(master,base:hls)
        precondition(video.path == "/video/:/transcode/universal/session/test/base/index.m3u8")
        precondition(video.query?.contains("X-Plex-Token=sample") == true)
        precondition(video.query?.contains("offset=0") == true)
        precondition((try? client.rendition(master.replacingOccurrences(of:"session/",with:"https://other.example/"),base:hls)) == nil)
        precondition((try? client.rendition("<html>error</html>",base:hls)) == nil)
        let sub = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"12","title":"Sub","Media":[{"Part":[{"id":4,"Stream":[{"id":11,"streamType":2,"selected":true},{"id":12,"streamType":3,"selected":true,"displayTitle":"English (ASS)"}]}]}]}"#.utf8))
        precondition(sub.subtitleTracks.count == 1)
        precondition(sub.subtitleID == 12)
        precondition(sub.subtitleTracks.first?.label == "English (ASS)")
        let off = try client.streamURL(for:sub,sessionID:"test",direct:false,subtitles:false)
        precondition(off.query?.contains("subtitles=none") == true)
        let ass = Caption.parse("Dialogue: 0,0:00:01.23,0:00:05.20,Default,,0,0,0,,{\\i1}Hello, world\\Nsecond line")
        precondition(ass.count == 1 && ass[0].text == "Hello, world\nsecond line")
        precondition(ass[0].start == 1.23 && ass[0].end == 5.2)
        let srt = Caption.parse("1\r\n00:00:10,250 --> 00:00:11,500\r\nTest\r\n")
        precondition(srt.first?.start == 10.25 && srt.first?.text == "Test")
        let vtt = Caption.parse("WEBVTT\n\n01:23.500 --> 01:24.500 align:start\n<i>Test</i>\n")
        precondition(vtt.first?.text == "Test" && vtt.first?.end == 84.5)
        precondition(Caption.parse("Bad Request").isEmpty)
        func candidate(_ title:String,_ id:Int,_ year:Int,format:String = "TV") -> SeasonCandidate {
            SeasonCandidate(id:id,title:.init(english:title,romaji:nil),synonyms:nil,startDate:.init(year:year),episodes:12,format:format,relations:nil)
        }
        let options = [candidate("Example",1,2022),candidate("Example 2nd Season",2,2023),candidate("Example",3,1990),candidate("Example",4,2022,format:"MOVIE")]
        let first = SeasonMatch(names:["【Example】"],season:1,year:2022,count:12,movie:false)
        precondition(first.best(options)?.id == 1)
        let second = SeasonMatch(names:["Example"],season:2,year:2023,count:12,movie:false)
        precondition(second.best(options)?.id == 2)
        precondition(second.best([options[0]]) == nil)
        precondition(second.best([candidate("Different arc",8,2023)],previous:[8])?.id == 8)
        precondition(first.best(options + [candidate("Example",9,2022)]) == nil)
        precondition(SeasonMatch(names:["Example"],season:1,year:2022,count:1,movie:true).best(options)?.id == 4)
        precondition(CastLibrary.explicitSeason("Example Season 2") == 2)
        precondition(SeasonMatch.split("Example S3").number == 3)
        func included(_ label:String, _ type:String = "show") -> Bool {
            Plex.Section(key:"1",title:label,type:type).isAnime
        }
        precondition(included("Anime (TV)"))
        precondition(included("Anime (Movie)", "movie"))
        precondition(included(" anime (OVA) "))
        precondition(!included("TV"))
        precondition(!included("Anime"))
        precondition(!included("Other Anime (TV)"))
        precondition(!included("Anime (TV) Archive"))
        precondition(!included("Anime ( )"))
        precondition(!included("Anime (Music)","artist"))
        let character = try JSONDecoder().decode(CharacterProfile.self,from:Data(#"{"description":"**Hello** ~!Secret!~ [World](https://example.org)"}"#.utf8))
        precondition(character.biography == "Hello [Spoiler hidden] World")
        // Series includes seasons, extras and films once each.
        let formats = ["TV","OVA","TV","OVA","MOVIE","TV","MOVIE"]
        var graph:[Int:SeasonCandidate] = [:]
        for (i,format) in formats.enumerated() {
            let edges = [i-1,i+1].filter { (0...5).contains($0) && i != 6 }.map { j in
                SeasonCandidate.Relations.Edge(relationType:j < i ? "PREQUEL" : "SEQUEL",
                    node:.init(id:j,type:"ANIME",format:formats[j]))
            }
            graph[i] = SeasonCandidate(id:i,title:.init(english:i == 1 ? "Date A Live: Date to Date" : "Title",romaji:nil),synonyms:nil,
                startDate:nil,episodes:nil,format:format,relations:.init(edges:edges))
        }
        let related = RelatedTitle.resolve(0,in:graph)
        precondition(related.order.filter { !$0.mainSeries }.map(\.id) == [1,3,4])
        precondition(related.order[1].kind == "OVA")
        precondition(RelatedTitle.resolve(5,in:graph).order.map(\.id) == [0,1,2,3,4,5])
        precondition(related.order.map(\.id) == [0,1,2,3,4,5])
        precondition(related.order.compactMap(\.position) == [1,2,3,4,5,6])
        func fixture(_ type:String,_ name:String,_ season:Int = 0) throws -> Plex.Item {
            let data = try JSONSerialization.data(withJSONObject:["type":type,"ratingKey":"42","title":name,"parentIndex":season])
            return try JSONDecoder().decode(Plex.Item.self,from:data)
        }
        let series = try fixture("show","Date A Live")
        let special = try fixture("episode","Date to Date")
        let standalone = try fixture("movie","Date A Live: Date to Date")
        let normal = try fixture("episode","Date to Date",1)
        let unrelated = try fixture("episode","Date to Date Again")
        let ova = related.order[1]
        precondition(ova.matches(special,show:series))
        precondition(ova.matches(standalone,show:series))
        precondition(!ova.matches(normal,show:series))
        precondition(!ova.matches(unrelated,show:series))
        graph[3] = nil
        precondition(RelatedTitle.resolve(0,in:graph).missing == [3])
        precondition(!included("My Music","artist"))
        precondition(Plex.Section(key:"1",title:"Anime (TV)",type:"show").category == "Television")
        precondition(Plex.Section(key:"2",title:"Anime (Film)",type:"movie").category == "Movies")
        precondition(Plex.Section(key:"3",title:"Anime (Music)",type:"movie").category == "Movies")
        precondition(included("Anime (Music)","movie"))
        let serverID = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey:"favourites." + serverID) }
        let saved = Favourites()
        saved.restore(server:serverID)
        saved.toggle("42")
        let restored = Favourites()
        restored.restore(server:serverID)
        precondition(restored.ids == ["42"])
        saved.restore(server:serverID + "-other")
        precondition(saved.ids.isEmpty)
        restored.toggle("42")
        precondition(restored.ids.isEmpty)
        saved.restore(server:serverID)
        precondition(saved.ids.isEmpty)
        let logoItem = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"99","title":"Logo","Image":[{"type":"clearLogo","url":"/library/metadata/99/clearLogo/1"}]}"#.utf8))
        precondition(logoItem.clearLogo == "/library/metadata/99/clearLogo/1")
        let artOpt = try JSONDecoder().decode(Plex.ArtworkOption.self,from:Data(#"{"ratingKey":"/library/metadata/99/art/2","thumb":"/library/metadata/99/art/2","selected":true,"provider":"themoviedb"}"#.utf8))
        precondition(artOpt.selected == true && artOpt.selectionKey == "/library/metadata/99/art/2")
        let listEntry = try JSONDecoder().decode(AniListEntry.self,from:Data(#"{"id":5,"status":"CURRENT","progress":4,"media":{"id":10,"title":{"english":"Test"},"genres":[]}}"#.utf8))
        precondition(listEntry.status == .current && listEntry.progress == 4 && listEntry.media.name == "Test")
        precondition(AniListStatus.completed.label == "Completed")
        precondition(Plex.ArtworkKind.clearLogo.rawValue == "clearLogos" && Plex.ArtworkKind.clearLogo.target == "clearLogo")
        let thread = try JSONDecoder().decode(AniListThread.self,from:Data(#"{"id":7,"title":"Ep 1 Discussion","body":"Great ~!twist!~ **episode**!","replyCount":42}"#.utf8))
        precondition(thread.cleanBody == "Great [Spoiler hidden] episode!" && thread.replyCount == 42)
        ImageCache.shared.store(Data("ok".utf8),for:"test-key")
        precondition(ImageCache.shared.data(for:"test-key") == Data("ok".utf8))
        let diskKey = "disk-check-" + UUID().uuidString
        ImageCache.shared.store(Data("persisted".utf8),for:diskKey)
        precondition(ImageCache.shared.data(for:diskKey) == Data("persisted".utf8))
        ImageCache.shared.remove(for:diskKey)
        precondition(ImageCache.shared.data(for:diskKey) == nil)
        precondition(AppDefaults.autoPlayNextKey == "defaults.autoPlayNext")
        let priorAutoPlay = UserDefaults.standard.object(forKey:AppDefaults.autoPlayNextKey)
        UserDefaults.standard.removeObject(forKey:AppDefaults.autoPlayNextKey)
        precondition(AppDefaults.autoPlayNext)
        if let priorAutoPlay { UserDefaults.standard.set(priorAutoPlay,forKey:AppDefaults.autoPlayNextKey) }
        ImageCache.shared.storeLogoPath("/library/metadata/1/clearLogo/1",for:"1")
        precondition(ImageCache.shared.cachedLogoPath(for:"1").value == "/library/metadata/1/clearLogo/1")
        ImageCache.shared.invalidateLogoPath(for:"1")
        precondition(!ImageCache.shared.cachedLogoPath(for:"1").found)
        let blocks = AniListThread.parseBlocks("Intro\nimg420(https://example.org/a.jpg)\n![alt](https://example.org/b.png)\n<img src=\"https://example.org/c.webp\">\nDone")
        let imgCount = blocks.filter { if case .image = $0.kind { return true }; return false }.count
        precondition(imgCount == 3 && blocks.count == 5)
        let trailerDetail = try JSONDecoder().decode(AniListDetail.self,from:Data(#"{"id":5,"title":{"english":"Show"},"trailer":{"id":"abc123","site":"youtube"}}"#.utf8))
        precondition(trailerDetail.trailerURL?.absoluteString == "https://www.youtube.com/watch?v=abc123")
        precondition(trailerDetail.trailer?.tvAppURLs.first?.absoluteString == "youtube://watch?v=abc123")
        let extraItem = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"55","title":"Show","Extras":{"Metadata":[{"ratingKey":"56","title":"Official Trailer","type":"clip","subtype":"trailer"}]}}"#.utf8))
        precondition(extraItem.Extras?.Metadata?.first?.subtype == "trailer")
        precondition(AniListStatus.repeating.rawValue == "REPEATING" && AniListStatus.repeating.label == "Rewatching")
        let entryWithID = try JSONDecoder().decode(Anime.Entry.self,from:Data(#"{"id":77,"status":"REPEATING","progress":5}"#.utf8))
        precondition(entryWithID.id == 77 && entryWithID.status == "REPEATING" && entryWithID.progress == 5)
        precondition(AniTokenParser.extract(from:"https://anilist.co/api/v2/oauth/pin#access_token=abc123token&token_type=Bearer") == "abc123token")
        precondition(AniTokenParser.extract(from:"eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.sample") == "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.sample")
        precondition(AniTokenParser.extract(from:"short") == nil)
        precondition(AniTokenParser.extract(from:"Bearer eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.sample") == "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.sample")
        precondition(AniTokenParser.extract(from:"https://anilist.co/api/v2/oauth/pin?code=abcdef123456") == nil)
        precondition(AniTokenParser.extract(from:"12345678901234567890") == nil)
        precondition(AniTokenParser.validationHint(for:"12345").contains("Client ID"))
        let resumable = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"70","title":"Ep","viewOffset":120000,"duration":240000}"#.utf8))
        precondition(resumable.resumeSeconds == 120 && resumable.progressFraction == 0.5 && resumable.resumeTimestamp == "2:00")
        let almostDone = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"71","title":"Ep","viewOffset":235000,"duration":240000}"#.utf8))
        precondition(almostDone.resumeSeconds == 0 && almostDone.progressFraction == nil)
        let audioItem = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"72","title":"Dual","Media":[{"Part":[{"id":9,"Stream":[{"id":21,"streamType":2,"selected":true,"displayTitle":"Japanese"},{"id":22,"streamType":2,"displayTitle":"English"}]}]}]}"#.utf8))
        precondition(audioItem.audioTracks.count == 2 && audioItem.audioID == 21)
        let sizeKey = "size-check-" + UUID().uuidString
        let sizePayload = Data(repeating:42,count:64)
        ImageCache.shared.store(sizePayload,for:sizeKey)
        precondition(ImageCache.shared.diskUsageBytes() >= Int64(sizePayload.count))
        ImageCache.shared.remove(for:sizeKey)
        func epFixture(_ id:String,_ s:Int,_ e:Int,watched:Int = 0,last:Int = 0,offset:Int = 0,dur:Int = 100000,subtype:String? = nil) throws -> Plex.Item {
            var dict:[String:Any] = ["ratingKey":id,"type":"episode","title":id,"parentIndex":s,"index":e,"viewCount":watched,"lastViewedAt":last,"viewOffset":offset,"duration":dur]
            if let subtype { dict["subtype"] = subtype }
            return try JSONDecoder().decode(Plex.Item.self,from:JSONSerialization.data(withJSONObject:dict))
        }
        let ep1 = try epFixture("e1",1,1,watched:1,last:100)
        let ep2 = try epFixture("e2",1,2,watched:0,last:200,offset:30000)
        let ep3 = try epFixture("e3",1,3)
        precondition(Plex.Item.continueEpisode(in:[ep1,ep2,ep3])?.id == "e2")
        let ep2Done = try epFixture("e2",1,2,watched:1,last:200)
        precondition(Plex.Item.continueEpisode(in:[ep1,ep2Done,ep3])?.id == "e3")
        let ep1Rewatch = try epFixture("e1",1,1,watched:2,last:500)
        precondition(Plex.Item.continueEpisode(in:[ep1Rewatch,ep2Done,ep3])?.id == "e3")
        let ep3Done = try epFixture("e3",1,3,watched:1,last:300)
        let s2e1 = try epFixture("s2e1",2,1)
        precondition(Plex.Item.continueEpisode(in:[ep1,ep2Done,ep3Done,s2e1])?.id == "s2e1")
        let epSpecial = try epFixture("s0e1",0,1)
        let trailer = try epFixture("tr",1,0,subtype:"trailer")
        let fresh1 = try epFixture("e1",1,1)
        precondition(Plex.Item.continueEpisode(in:[trailer,epSpecial,fresh1])?.id == "e1")
        let showA = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"a","type":"show","title":"A Telephone","year":2021,"addedAt":200,"leafCount":12,"viewedLeafCount":12}"#.utf8))
        let showB = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"b","type":"show","title":"Beta","year":2023,"addedAt":300,"leafCount":12,"viewedLeafCount":6}"#.utf8))
        let showC = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"c","type":"show","title":"Gamma","year":2024,"addedAt":100,"leafCount":12,"viewedLeafCount":0}"#.utf8))
        // Simulate the server placing “A Telephone” under T. Never infer order from display names.
        let serverOrder = [showB,showC,showA]
        precondition(serverOrder.libraryTitles().map(\.id) == ["b","c","a"])
        precondition(serverOrder.libraryTitles(favourites:["a","b"]).map(\.id) == ["b","a"])
        precondition(serverOrder.libraryTitles(favourites:[]).isEmpty)
        precondition(showB.watchProgressFraction == 0.5 && showB.hasUnwatched)
        let themeShow = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"90","type":"show","title":"Theme","theme":"/library/metadata/90/theme/12345"}"#.utf8))
        let badTheme = try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"ratingKey":"91","type":"show","title":"Bad","theme":"/library/metadata/../secret"}"#.utf8))
        let themeURL = client.themeURL(for:themeShow)
        precondition(themeURL?.path == "/library/metadata/90/theme/12345" && themeURL?.query?.contains("X-Plex-Token=sample") == true)
        precondition(client.themeURL(for:badTheme) == nil)
        let priorTheme = UserDefaults.standard.object(forKey:AppDefaults.themeMusicKey)
        UserDefaults.standard.removeObject(forKey:AppDefaults.themeMusicKey)
        precondition(AppDefaults.themeMusic)
        if let priorTheme { UserDefaults.standard.set(priorTheme,forKey:AppDefaults.themeMusicKey) }
        let hls4K = try client.streamURL(for:episode,sessionID:"test",direct:false,quality:.max4K)
        let fields4K = URLComponents(url:hls4K,resolvingAgainstBaseURL:false)!.queryItems!
        precondition(fields4K.contains(URLQueryItem(name:"videoResolution",value:"3840x2160")) && fields4K.contains(URLQueryItem(name:"maxVideoBitrate",value:"40000")))
        let remoteClient = try Plex(address:"https://example.org:32400",token:"sample",isLocal:false)
        let priorRemote = UserDefaults.standard.object(forKey:AppDefaults.remoteQualityKey)
        UserDefaults.standard.removeObject(forKey:AppDefaults.remoteQualityKey)
        let hlsRemote = try remoteClient.streamURL(for:episode,sessionID:"test",direct:false)
        let fieldsRemote = URLComponents(url:hlsRemote,resolvingAgainstBaseURL:false)!.queryItems!
        precondition(fieldsRemote.contains(URLQueryItem(name:"maxVideoBitrate",value:"8000")) && fieldsRemote.contains(URLQueryItem(name:"videoQuality",value:"75")))
        if let priorRemote { UserDefaults.standard.set(priorRemote,forKey:AppDefaults.remoteQualityKey) }
        let alternate = try JSONDecoder().decode(AniListEntry.self,from:Data(#"{"id":50,"status":"PLANNING","media":{"id":5,"title":{"english":"Example","native":"見る","romaji":"Miru"},"synonyms":["Another Name"],"genres":[],"broadcastStatus":"NOT_YET_RELEASED"}}"#.utf8))
        precondition(AniListStatus.allCases.count == 6)
        precondition(alternate.matchesTitle("  example "))
        precondition(alternate.matchesTitle("MIRU"))
        precondition(alternate.matchesTitle("見る"))
        precondition(alternate.matchesTitle("another name"))
        precondition(!alternate.matchesTitle("unrelated"))
        precondition(alternate.tracksAirings)
        var retired = alternate
        retired.status = .dropped
        precondition(!retired.tracksAirings)
        retired.status = .completed
        precondition(!retired.tracksAirings)
        var localCalendar = Calendar(identifier:.gregorian)
        localCalendar.timeZone = TimeZone(identifier:"America/New_York")!
        let testDay = localCalendar.date(from:DateComponents(year:2025,month:3,day:7,hour:12))!
        let week = BroadcastWeek(now:testDay,calendar:localCalendar)
        precondition(week.days.count == 7 && localCalendar.component(.hour,from:week.days[0]) == 0)
        precondition(week.end.timeIntervalSince(week.days[0]) == 167 * 3600)
        let firstTime = Int(week.days[0].timeIntervalSince1970)
        let lastTime = Int(week.end.timeIntervalSince1970)
        let initial = BroadcastWeek.Event(mediaId:5,episode:1,airingAt:firstTime)
        let final = BroadcastWeek.Event(mediaId:5,episode:4,airingAt:lastTime-1)
        let agenda = week.eventsByDay([final,initial,initial,
            .init(mediaId:5,episode:0,airingAt:firstTime-1),
            .init(mediaId:6,episode:7,airingAt:firstTime),
            .init(mediaId:5,episode:2,airingAt:firstTime+2),
            .init(mediaId:5,episode:5,airingAt:lastTime)],ids:[5])
        precondition(agenda.count == 2)
        precondition(agenda[week.days[0]]?.map(\.episode) == [1,2])
        precondition(agenda[week.days[6]]?.map(\.episode) == [4])
        let gregorian = Calendar(identifier:.gregorian)
        let december = gregorian.date(from:DateComponents(year:2026,month:12,day:30))!
        let march = gregorian.date(from:DateComponents(year:2027,month:3,day:20))!
        precondition(AnimeSeason(date:december).label == "Fall 2026")
        precondition(AnimeSeason(date:december,following:true).label == "Winter 2027")
        precondition(AnimeSeason(date:march,following:true).label == "Spring 2027")
        precondition(Premiere(year:2028,month:nil,day:nil).label == "2028")
        precondition(Premiere(year:nil,month:nil,day:nil).label == "Date to be announced")
        func tracking(_ id:Int,_ status:AniListStatus,_ month:Int?) throws -> AniListEntry {
            var media:[String:Any] = ["id":id,"title":["english":"Series \(id)"],"genres":["Action","Mystery"],"broadcastStatus":"NOT_YET_RELEASED"]
            if let month { media["premiere"] = ["year":2027,"month":month,"day":12] }
            let json:[String:Any] = ["id":id,"media":media,"status":status.rawValue]
            return try JSONDecoder().decode(AniListEntry.self,from:JSONSerialization.data(withJSONObject:json))
        }
        let future = try tracking(100,.planning,6)
        let jan = try tracking(101,.planning,1)
        let feb = try tracking(102,.planning,2)
        let noDate = try tracking(103,.planning,nil)
        let following = try tracking(104,.current,nil)
        let past = try tracking(105,.completed,nil)
        let groups = PlanningGroups(entries:[future,jan,feb,noDate,following,past,jan],scheduled:[102])
        precondition(groups.dated.map(\.id) == [101,100])
        precondition(groups.unknown.map(\.id) == [103])
        precondition(groups.others.isEmpty)
        let suggestion = try JSONDecoder().decode(AniListDetail.self,from:Data(#"{"id":210,"title":{"english":"New"},"genres":["Mystery","Action"]}"#.utf8))
        let known = try JSONDecoder().decode(AniListDetail.self,from:Data(#"{"id":100,"title":{"english":"On list"},"genres":["Mystery","Action"]}"#.utf8))
        let picks = SeasonalPick.suggestions(in:[known,suggestion],history:[future,following,past])
        precondition(picks.map(\.id) == [210])
        precondition(picks[0].reason.contains("Series 104"))
        precondition(SeasonalPick.suggestions(in:[suggestion],history:[future]).isEmpty)
        let genreless = try JSONDecoder().decode(AniListDetail.self,from:Data(#"{"id":211,"title":{"english":"No genres yet"}}"#.utf8))
        let catalog = [known,genreless,suggestion]
        let all = DiscoveryCatalog(items:catalog,picks:picks,genre:nil,columns:4)
        precondition(all.suggestions.map(\.id) == [210])
        precondition(all.titles.map(\.id) == [100,211])
        precondition(DiscoveryCatalog(items:catalog,picks:[],genre:nil,columns:4).titles == catalog)
        precondition(DiscoveryCatalog(items:catalog,picks:[],genre:"",columns:4).titles == catalog)
        let action = DiscoveryCatalog(items:catalog,picks:picks,genre:"Action",columns:4)
        precondition(action.suggestions.isEmpty && action.titles.map(\.id) == [100,210])
        var tagged = catalog[0]
        precondition(tagged.rankedTags(showSpoilers:false).isEmpty)
        tagged.tags = [
            .init(name:"School",rank:40,isGeneralSpoiler:nil,isMediaSpoiler:nil),
            .init(name:"Twist",rank:95,isGeneralSpoiler:false,isMediaSpoiler:true),
            .init(name:"Magic",rank:81,isGeneralSpoiler:false,isMediaSpoiler:false),
            .init(name:"Ending",rank:nil,isGeneralSpoiler:true,isMediaSpoiler:false)
        ]
        precondition(tagged.rankedTags(showSpoilers:false).map(\.name) == ["Magic","School"])
        precondition(tagged.rankedTags(showSpoilers:true).map(\.name) == ["Twist","Magic","School","Ending"])
        precondition(tagged.tags?.filter(\.spoiler).count == 2)
        var multi = DiscoverFilters(genres:["Action","Comedy"],statuses:["FINISHED","RELEASING"])
        precondition(multi.count == 4)
        multi.statuses.remove("FINISHED")
        precondition(multi.count == 3 && multi.statuses == ["RELEASING"])
        multi.statuses.removeAll()
        precondition(multi.count == 2 && multi.genres == ["Action","Comedy"])
        let nextWinter=AnimeSeason(date:december,following:true)
        var split=DiscoverFilters(formats:["TV","MOVIE"],statuses:["NEXT_SEASON"])
        precondition(split.apiStatuses == ["NOT_YET_RELEASED"] && split.count == 3)
        precondition(split.includesRelease(status:"NOT_YET_RELEASED",code:"WINTER",year:2027,next:nextWinter))
        precondition(!split.includesRelease(status:"NOT_YET_RELEASED",code:nil,year:nil,next:nextWinter))
        split.statuses=["NOT_YET_RELEASED"]
        precondition(!split.includesRelease(status:"NOT_YET_RELEASED",code:"WINTER",year:2027,next:nextWinter))
        precondition(split.includesRelease(status:"NOT_YET_RELEASED",code:nil,year:nil,next:nextWinter))
        split.statuses.insert("NEXT_SEASON")
        precondition(split.apiStatuses == ["NOT_YET_RELEASED"])
        precondition(split.includesRelease(status:"NOT_YET_RELEASED",code:"WINTER",year:2027,next:nextWinter))
        var filters = DiscoverFilters(genres:["Action"],formats:["TV"])
        filters.toggle("Magic",excluding:false)
        precondition(filters.count == 3 && filters.include.contains("Magic"))
        filters.toggle("Magic",excluding:true)
        precondition(filters.include.isEmpty && filters.exclude == ["Magic"])
        filters.toggle("Magic",excluding:false)
        precondition(filters.exclude.isEmpty && filters.include == ["Magic"])
        filters.toggle("Magic",excluding:false)
        precondition(filters.count == 2 && filters.include.isEmpty)
        precondition(DiscoverQuery(filters:.seasonal(AnimeSeason(quarter:1,year:1998))).label == "Spring 1998")
        precondition(DiscoverQuery(term:"Frieren",filters:DiscoverFilters()).label == "Frieren")
        precondition(DiscoverQuery(filters:DiscoverFilters()).mode == nil)
        precondition(DiscoverMode.recent.sort == "ID_DESC")
        precondition(DiscoverMode.rated.sort == "SCORE_DESC")
        let quarters = [0,0,1,1,1,2,2,2,3,3,3,0]
        let smartSeasons = (1...12).map { month in
            AnimeSeason.smart(date:gregorian.date(from:DateComponents(year:2026,month:month,day:1))!)
        }
        precondition(smartSeasons.map(\.quarter) == quarters)
        precondition(smartSeasons.last?.label == "Winter 2027")
        precondition(DiscoverMode.release.sort == "START_DATE_DESC")
        var sortOnly=DiscoverQuery(mode:.alphabetical,filters:DiscoverFilters())
        precondition(!sortOnly.isUnfiltered && sortOnly.label.isEmpty && sortOnly.mode?.sort == "TITLE_ENGLISH")
        sortOnly.mode=nil
        precondition(sortOnly.isUnfiltered)
        sortOnly.filters.genres=["Action"]
        precondition(!sortOnly.isUnfiltered)
        filters.hideCompleted = true
        precondition(filters.hides(.completed) && !filters.hides(.dropped))
        filters.hideDropped = true
        precondition(filters.hides(.dropped) && !filters.hides(.planning))
        filters.hideTracked = true
        precondition(AniListStatus.allCases.allSatisfy(filters.hides))
        precondition(DiscoverFilters().count == 0)
        let winter = AnimeSeason.smart(date:december)
        let seasonalShelf = DiscoverShelf.seasonal.query(for:winter)
        precondition(seasonalShelf.filters.season == "WINTER" && seasonalShelf.filters.year == 2027)
        precondition(DiscoverShelf.seasonal.title(for:winter) == "Popular · " + seasonalShelf.label)
        let broad = DiscoverShelf.allCases.filter { $0 != .seasonal && $0 != .following }.map { $0.query(for:winter) }
        precondition(broad.allSatisfy { $0.filters.count == 0 && $0.term.isEmpty })
        precondition(broad.map(\.mode) == [.trending,.popular,.rated,.recent])
        let firstCour = try (1...13).map { try epFixture("A\($0)",1,$0) }
        let secondCour = try [14,15,16,17,19,20,21].map { try epFixture("Episode \($0)",2,$0) }
        let cour = Plex.Item.numbered(firstCour + secondCour)
        precondition(cour.suffix(7).map(\.episodeNumber) == [1,2,3,4,6,7,8])
        precondition(cour[13].episodeLabel == "S2 E1" && cour[13].episodeTitle == "Episode 1")
        precondition(cour[13].id == secondCour[0].id && cour[13].index == 14)
        precondition(secondCour[0].retainingNumber(from:cour[13]).episodeNumber == 1)
        let thirdCour = try epFixture("Real Title",3,22)
        precondition(Plex.Item.numbered(cour+[thirdCour]).last?.episodeLabel == "S3 E1  ·  Real Title")
        let localSeason = try epFixture("Local",2,1)
        precondition(Plex.Item.numbered(cour+[localSeason])[13].episodeNumber == 14)
        let specialZero = try epFixture("Special",2,0)
        precondition(Plex.Item.numbered(cour+[specialZero]).last?.episodeNumber == 0)
        precondition(Plex.Item.numbered(secondCour).first?.episodeNumber == 14)
        precondition(Plex.Item.numbered(firstCour+[secondCour[1]]).last?.episodeNumber == 15)
        let libraryShow=try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"type":"show","ratingKey":"44","title":"Example","year":2022}"#.utf8))
        let sequelDetail=try JSONDecoder().decode(AniListDetail.self,from:Data(#"{"id":42,"title":{"english":"Example 2nd Season"},"format":"TV","seasonYear":2023,"episodes":13,"status":"FINISHED"}"#.utf8))
        let route=SeasonLanding.match(sequelDetail,library:[libraryShow])
        precondition(route?.show.id=="44" && route?.season==2)
        precondition(SeasonLanding.match(sequelDetail,library:[movie])==nil)
        precondition(SeasonLanding.match(sequelDetail,library:[libraryShow,libraryShow])==nil)
        let mapped=Plex.CatalogEntry(index:14,parentIndex:1,title:"Runaway Senpai and You",summary:"Synopsis",thumb:nil,guid:nil)
        precondition(mapped.record(source:1,destination:2,offset:13)?.number==1)
        precondition(mapped.record(source:2,destination:2,offset:0)==nil)
        precondition(mapped.record(source:1,destination:2,offset:14)==nil)
        let record=EpisodeRecord(seasonNumber:2,number:1,name:"First Light",overview:"Example summary",image:nil)
        let corrected=cour[13].corrected(using:[record])
        precondition(corrected.episodeTitle=="First Light" && corrected.episodeSummary=="Example summary")
        precondition(corrected.index==14 && corrected.id==cour[13].id)
        precondition(secondCour[0].retainingNumber(from:corrected).episodeTitle=="First Light")
        precondition(cour[14].corrected(using:[record]).correction==nil)
        precondition(cour[13].corrected(using:[record,record]).correction==nil)
        let partial=SeasonInventory(local:Array(cour.suffix(7)),listed:[1,2,14,15,18],media:sequelDetail,fromDiscover:true)
        precondition(partial.missing==[18,22,23,24,25,26])
        precondition(SeasonInventory(local:[],listed:[],media:sequelDetail,fromDiscover:true).missing==full)
        precondition(SeasonInventory(local:[localSeason],listed:[1,2],media:sequelDetail,fromDiscover:true).missing==Array(2...13))
        precondition(SeasonLanding.titleParts("Date A Live IV").number==4)
        precondition(SeasonLanding.titleParts("Chitose Is in the Ramune Bottle 2nd Cour").number==2)
        precondition(SeasonLanding.titleParts("Example Cour 2").name=="example")
        precondition(SeasonLanding.titleParts("Example Part 2").name != "example")
        let ownedSeason=try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"type":"season","ratingKey":"71","parentRatingKey":"44","index":2,"title":"Season 2","leafCount":3}"#.utf8))
        precondition(LibraryLookup([libraryShow],seasons:[]).match(sequelDetail)==nil)
        precondition(LibraryLookup([libraryShow],seasons:[ownedSeason]).match(sequelDetail)?.id=="44")
        let freshEpisode=try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"type":"episode","ratingKey":"72","grandparentRatingKey":"44","index":2,"title":"Next"}"#.utf8))
        precondition(HomePick.picks([freshEpisode,freshEpisode,movie],library:[libraryShow]).count==1)
        precondition(HomePick.picks([freshEpisode],library:[libraryShow]).first?.target.id=="72")
        let followingSeason=DiscoverShelf.following.query(for:AnimeSeason(quarter:3,year:2026))
        precondition(followingSeason.filters.season=="WINTER" && followingSeason.filters.year==2027)
        let watchingSequel=try JSONDecoder().decode(AniListEntry.self,from:Data(#"{"id":51,"status":"REPEATING","progress":2,"media":{"id":9,"title":{"english":"Example II"},"format":"TV","genres":[]}}"#.utf8))
        let watchingMovie=try JSONDecoder().decode(AniListEntry.self,from:Data(#"{"id":52,"status":"CURRENT","media":{"id":11,"title":{"english":"Test"},"format":"MOVIE","genres":[]}}"#.utf8))
        precondition(HomePick.watchingEntry(for:libraryShow,in:[watchingMovie,watchingSequel])?.progress==2)
        precondition(HomePick.watchingEntry(for:movie,in:[watchingSequel,watchingMovie])?.id==52)
        precondition(HomePick.watchingEntry(for:movie,in:[])==nil)
        let pausedFilm=try JSONDecoder().decode(Plex.Item.self,from:Data(#"{"type":"movie","ratingKey":"77","title":"Film","duration":7200000,"viewOffset":1200000}"#.utf8))
        let pausedTrailer=try epFixture("trailer",0,0,offset:30000,subtype:"trailer")
        precondition(pausedFilm.shouldOfferResume(explicitOffset:nil) && pausedFilm.resumeTimestamp=="20:00")
        precondition(ep2.shouldOfferResume(explicitOffset:nil))
        precondition(!ep2.shouldOfferResume(explicitOffset:0))
        precondition(!ep3.shouldOfferResume(explicitOffset:nil))
        precondition(!almostDone.shouldOfferResume(explicitOffset:nil))
        precondition(!pausedTrailer.shouldOfferResume(explicitOffset:nil))
        // Every directional command must land on an adjacent cell or exit
        // through a named boundary. Include sparse final pages and See All.
        var moves=0
        for counts in [[13,13,13,16,13,13,13],[5,5,5,2],[4,4,1],[1],[1,12,1]] {
            for (row,count) in counts.enumerated() {
                for col in 0..<count {
                    let cursor=DiscoverCursor(row:row,column:col)
                    func cell(_ r:Int,_ c:Int)->DiscoverCursor.Destination {
                        .poster(DiscoverCursor(row:r,column:c))
                    }
                    let down=min(row+1,counts.count-1)
                    precondition(cursor.moving(.left,counts:counts) == (col==0 ? .keyboard : cell(row,col-1)))
                    precondition(cursor.moving(.right,counts:counts) == cell(row,min(col+1,count-1)))
                    precondition(cursor.moving(.up,counts:counts) == (row==0 ? .controls : cell(row-1,min(col,counts[row-1]-1))))
                    precondition(cursor.moving(.down,counts:counts) == cell(down,min(col,counts[down]-1)))
                    moves+=4
                }
            }
        }
        precondition(DiscoverCursor(row:2,column:4).clamped(to:[4,2]) == DiscoverCursor(row:1,column:1))
        precondition(DiscoverCursor(row:2,column:4).clamped(to:[]) == DiscoverCursor())
        let sixWide=Array(repeating:6,count:42)+[2]
        var ascending=DiscoverCursor(row:42,column:1)
        for row in (0..<42).reversed() {
            guard case .poster(let above)=ascending.moving(.up,counts:sixWide) else { preconditionFailure("Left posters before row zero") }
            precondition(above.row==row && above.column==1)
            ascending=above
        }
        precondition(ascending.moving(.up,counts:sixWide) == .controls)
        var pagedCursor=DiscoverCursor(row:41,column:4)
        for column in (0...3).reversed() {
            guard case .poster(let previous)=pagedCursor.leftDestination else { preconditionFailure("Keyboard took focus early") }
            precondition(previous.row==41 && previous.column==column)
            pagedCursor=previous
        }
        precondition(pagedCursor.leftDestination == .keyboard)
        print("Offline checks passed, including \(moves) Discover directional moves")
    }
}
