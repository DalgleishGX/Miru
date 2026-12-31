import SwiftUI

private enum SearchGridLayout {
    static let columns=6
    static let posterWidth:CGFloat=190
    static let gap:CGFloat=18
    static let maxWidth=CGFloat(columns)*posterWidth + CGFloat(columns-1)*gap
}

private extension View {
    @ViewBuilder func searchGridWidth()->some View {
        #if os(tvOS)
        self.frame(maxWidth:SearchGridLayout.maxWidth,alignment:.leading)
            .padding(.trailing,36)
            .frame(maxWidth:.infinity,alignment:.leading)
        #else
        self
        #endif
    }
}

struct DiscoveryView:View {
    let token:String?
    let plex:Plex
    let machine:String
    let libraryItems:[Plex.Item]
    let sections:[Plex.Section]
    let home:Bool
    @Binding var term:String
    let revision:Int
    let libraryReady:Bool
    let libraryError:Bool
    let retryLibrary:()->Void
    let openLocal:(Plex.Item,String?)->Void
    let close:()->Void
    @State private var lookup=LibraryLookup([],seasons:[])
    @State private var inventory:[Plex.Item]=[]
    @State private var entries:[AniListEntry]=[]
    private var explicitSort:Bool { query.mode != nil }
    @State private var scope:Availability = .all
    private enum Availability:String,CaseIterable { case all="All",owned="On Plex",missing="Not on Plex" }
    @FocusState private var filtersFocused:Bool
    @State private var optionsRetry=0
    @State private var optionsFailed=false
    @State private var query = DiscoverQuery()
    @State private var loaded:DiscoverQuery?
    @State private var completedPage = 0
    @State private var page = 1
    @State private var more = false
    @State private var options:DiscoverOptions?
    @State private var input=""
    @State private var catalog:[AniListDetail] = []
    @State private var listsReady = false
    @State private var statuses:[Int:AniListStatus] = [:]
    @State private var selected:AniListDetail?
    @State private var relatedPath:[AniListDetail] = []
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0
    @State private var showingFilters = false
    @State private var historyFailed = false
    private func refreshHiddenIDs() {
        let filters = query.filters
        query.hiddenIDs = statuses.compactMap { filters.hides($0.value) ? $0.key : nil }.sorted()
    }

    @State private var grid = false
    @State private var season = AnimeSeason()
    @State private var shelves:[DiscoverShelf:[AniListDetail]] = [:]
    @State private var shelfFailed = false
    @State private var shelfRetry = 0
    @State private var loadedSeason:AnimeSeason?

    private func openGrid(_ target:DiscoverQuery) {
        if query != target { page=1 }
        query = target
        refreshHiddenIDs()
        grid = true
    }

    private func clearFilters() {
        grid=false
        term=""
        input=""
        scope = .all
        query=DiscoverQuery(filters:DiscoverFilters())
        page=1
        completedPage=0
        loaded=nil
        catalog=[]
        more=false
        failed=false
        loading=false
    }

    private func back() {
        if grid { clearFilters() } else { close() }
    }

    private var recent:[Plex.Item] {
        Array(libraryItems.sorted { ($0.addedAt ?? 0)>($1.addedAt ?? 0) }.prefix(16))
    }

    private var localResults:[Plex.Item] {
        guard !explicitSort,scope != .missing,query.filters.count==0,!query.term.isEmpty || scope == .owned else { return [] }
        let needle=SeasonMatch.clean(query.term)
        return libraryItems.filter { item in
            needle.isEmpty || [item.title,item.originalTitle].compactMap{$0}.contains { SeasonMatch.clean($0).contains(needle) }
        }
    }

    private var remoteResults:[AniListDetail] {
        guard loaded==query else { return [] }
        let ids=Set(localResults.map(\.id))
        var first=[AniListDetail](),rest=[AniListDetail]()
        for media in catalog {
            if let local=lookup.match(media) {
                if scope == .missing { continue }
                if ids.contains(local.id) && (media.format=="MOVIE" || SeasonLanding.match(media,library:[local])?.season==1) { continue }
                first.append(media)
            } else if scope != .owned { rest.append(media) }
        }
        if (explicitSort || query.term.isEmpty) && scope == .all { return catalog }
        return first+rest
    }

    private func card(_ media:AniListDetail) -> DiscoverCard {
        let match=lookup.match(media)
        return DiscoverCard(media:media,reason:nil,status:statuses[media.id],owned:match != nil) {
            if let match,match.type=="movie" { openLocal(match,nil) }
            else { selected=media }
        }
    }

    private var landing:some View {
        Group {
            #if os(tvOS)
            TVDiscoverSurface(shelves:posterShelves,up:{ filtersFocused=true })
            #else
            desktopLanding
            #endif
        }
        .overlay {
            if shelfFailed {
                Button("Retry Discover") { shelfRetry += 1 }.miruActions()
            } else if shelves.isEmpty {
                ProgressView("Loading Discover…")
            }
        }
        .task(id:season.label + String(shelfRetry)) {
            guard loadedSeason != season else { return }
            shelfFailed = false
            do {
                let rows = try await AniList.discoverShelves(season)
                try Task.checkCancellation()
                shelves = rows
                loadedSeason = season
            } catch { if !Task.isCancelled { shelfFailed = true } }
        }
    }

    #if os(tvOS)
    private func localTile(_ pick:HomePick,compact:Bool)->TVDiscoverTile {
        let poster=PlexPosterCard(plex:plex,pick:pick,compact:compact,showLibraryBadge:true) {
            openLocal(pick.title,pick.episode?.id)
        }
        return .local(poster)
    }

    private var posterShelves:[TVDiscoverRow] {
        var rows=[TVDiscoverRow]()
        for shelf in DiscoverShelf.allCases {
            if shelf == .popular {
                let picks=HomePick.picks(recent,library:libraryItems)
                if !picks.isEmpty {
                    rows.append(TVDiscoverRow(title:"Recently Added to Plex",tiles:picks.map { localTile($0,compact:true) }))
                }
            }
            guard let items=shelves[shelf], !items.isEmpty else { continue }
            let tiles=items.map { TVDiscoverTile.media(card($0)) }
            rows.append(TVDiscoverRow(title:shelf.title(for:season),tiles:tiles + [.link("See All",{ openGrid(shelf.query(for:season)) })]))
        }
        return rows
    }
    #else
    private var desktopLanding:some View {
        ScrollView(.vertical,showsIndicators:false) {
            VStack(alignment:.leading,spacing:Layout.tv ? 28 : 20) {
                ForEach(DiscoverShelf.allCases,id:\.self) { shelf in
                    if shelf == .popular, !recent.isEmpty {
                        PlexRail(title:"Recently Added to Plex",plex:plex,picks:HomePick.picks(recent,library:libraryItems),showLibraryBadge:true,open:openLocal)
                    }
                    if let items = shelves[shelf], !items.isEmpty {
                        VStack(alignment:.leading,spacing:Layout.tv ? 10 : 8) {
                            Text(shelf.title(for:season)).font(Layout.sheetHeading)
                            ScrollView(.horizontal,showsIndicators:false) {
                                HStack(alignment:.top,spacing:Layout.tv ? 18 : 12) {
                                    ForEach(items) { media in
                                        card(media)
                                            .frame(width:Layout.tv ? 190 : 140)
                                    }
                                    ShelfLink { openGrid(shelf.query(for:season)) }
                                        .frame(width:Layout.tv ? 190 : 140,height:Layout.tv ? 264 : 194)
                                }.padding(.horizontal,2)
                            }
                            .scrollClipDisabled(false)
                            .frame(height:Layout.tv ? 370 : 270,alignment:.top)
                        }
                    }
                }
            }.padding(.bottom,22)
        }
        .scrollClipDisabled(false)
        .modifier(SearchViewport())
    }
    #endif

    @ViewBuilder private var results:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 18 : 10) {
            if query.mode != nil || !query.label.isEmpty {
                HStack {
                    if let mode=query.mode { Text(mode.rawValue) }
                    if !query.label.isEmpty { Text(query.label).lineLimit(1).foregroundStyle(.secondary) }
                    Spacer()
                }.font(Layout.sheetHeading)
            }
            if failed {
                HStack {
                    Text(catalog.isEmpty ? "Couldn’t load titles." : "Couldn’t load more titles.")
                    Button("Retry") { retry += 1 }.miruActions()
                }
            }
            catalogGrid.overlay(alignment:.topTrailing) {
                if loading { ProgressView().controlSize(.small).allowsHitTesting(false) }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }

    private var currentQuery:DiscoverQuery {
        grid ? query : DiscoverQuery(filters:DiscoverFilters())
    }

    private func editQuery(_ edit:(inout DiscoverQuery)->Void) {
        var next=currentQuery
        edit(&next)
        if next.isUnfiltered && scope == .all { clearFilters(); return }
        openGrid(next)
    }

    private func selection(_ key:WritableKeyPath<DiscoverFilters,Set<String>>, _ value:String)->Binding<Bool> {
        Binding(get:{ currentQuery.filters[keyPath:key].contains(value) },set:{ selected in
            editQuery { next in
                if selected { next.filters[keyPath:key].insert(value) }
                else { next.filters[keyPath:key].remove(value) }
            }
        })
    }

    private var quickControls:some View {
        let filters=currentQuery.filters
        let advanced=filters.count-filters.genres.count-filters.statuses.count-filters.formats.count
        let statusNames=["RELEASING":"Airing","NEXT_SEASON":"Next Season","NOT_YET_RELEASED":"Other Upcoming","FINISHED":"Finished"]
        let formatNames=["TV_SHORT":"TV Short","MOVIE":"Movie","SPECIAL":"Special","MUSIC":"Music"]
        return HStack(spacing:Layout.tv ? 10 : 6) {
            DiscoverMenu(title:"Sort") {
                Button(currentQuery.mode == nil ? "✓ None" : "None") { editQuery { $0.mode=nil } }
                ForEach(DiscoverMode.allCases,id:\.self) { mode in
                    Button(currentQuery.mode == mode ? "✓ "+mode.rawValue : mode.rawValue) {
                        editQuery { $0.mode=mode }
                    }
                }
            }
            DiscoverMenu(title:"Genre",count:filters.genres.count) {
                Button("All genres") { editQuery { $0.filters.genres=[] } }
                if let options {
                    ForEach(options.genres,id:\.self) { genre in
                        Toggle(genre,isOn:selection(\.genres,genre))
                            #if os(tvOS)
                            .menuActionDismissBehavior(.disabled)
                            #endif
                    }
                } else if optionsFailed {
                    Button("Retry genres") { optionsRetry+=1 }
                } else { Button("Loading…") {}.disabled(true) }
            }
            DiscoverMenu(title:"Status",count:filters.statuses.count) {
                Button("All statuses") { editQuery { $0.filters.statuses=[] } }
                ForEach(["RELEASING","NEXT_SEASON","NOT_YET_RELEASED","FINISHED"],id:\.self) { code in
                    Toggle(statusNames[code] ?? code,isOn:selection(\.statuses,code))
                        #if os(tvOS)
                        .menuActionDismissBehavior(.disabled)
                        #endif
                }
            }
            DiscoverMenu(title:"Availability",value:scope == .all ? nil : scope.rawValue) {
                ForEach(Availability.allCases,id:\.self) { option in
                    Button((option == scope ? "✓ " : "")+option.rawValue) { chooseScope(option) }
                }
            }
            DiscoverMenu(title:"Format",count:filters.formats.count) {
                Button("All formats") { editQuery { $0.filters.formats=[] } }
                ForEach(["TV","TV_SHORT","MOVIE","SPECIAL","OVA","ONA","MUSIC"],id:\.self) { code in
                    Toggle(formatNames[code] ?? code,isOn:selection(\.formats,code))
                        #if os(tvOS)
                        .menuActionDismissBehavior(.disabled)
                        #endif
                }
            }
            Spacer(minLength:0)
            Button { showingFilters=true } label: {
                Label(advanced == 0 ? "Advanced" : "Advanced (\(advanced))",systemImage:"slider.horizontal.3")
                    .padding(.horizontal,Layout.tv ? 20 : 12).discoverControl(focused:filtersFocused)
            }.artworkButton().focusEffectDisabled().focused($filtersFocused)
        }
        .searchGridWidth()
    }

    private var searchContent:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 22 : 14) {
            #if os(macOS)
            TextField("Search Plex and AniList",text:$input)
                .onExitCommand { back() }
            #endif
            quickControls
            if historyFailed { Text("Your lists couldn’t load. List filters are unavailable.").font(.caption).foregroundStyle(.secondary) }
            if grid { results.searchGridWidth() } else { landing }
        }
        .padding(.horizontal,Layout.tv ? 0 : Layout.inset)
        .padding(.top,Layout.tv ? 6 : 14)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }

    private func chooseScope(_ option:Availability) {
        scope=option
        if !grid && option != .all {
            openGrid(DiscoverQuery(filters:DiscoverFilters()))
        } else if option == .all && query.isUnfiltered {
            clearFilters()
        }
    }

    private func liveSearch(_ text:String) {
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        if term != text { term=text }
        if clean.isEmpty {
            guard grid,!query.term.isEmpty else { return }
            if query.filters.count==0 && scope == .all && !explicitSort { grid=false }
            query.term=""
        } else if !grid || clean != query.term {
            var next=grid ? query : DiscoverQuery(filters:DiscoverFilters())
            next.term=clean
            openGrid(next)
        }
    }

    private var searchPage:some View {
        searchContent
        #if os(tvOS)
        .environment(\.seriesRowInset,0)
        .ignoresSafeArea(.container,edges:[.horizontal,.bottom])
        #endif
        .onChange(of:input) { _,value in liveSearch(value) }
        .onChange(of:term,initial:true) { _,value in
            if input != value {
                input=value
                liveSearch(value)
            }
        }
        .task(id:optionsRetry) {
            guard options == nil else { return }
            optionsFailed=false
            do { options=try await AniList.discoverOptions() }
            catch { if !Task.isCancelled { optionsFailed=true } }
        }
        .sheet(isPresented:$showingFilters) {
            DiscoverFilterPanel(filters:currentQuery.filters,options:$options,listsReady:listsReady) { filters in
                editQuery { $0.filters=filters }
            }.presentationSizing(.fitted)
        }
        #if os(tvOS)
        .onExitCommand { back() }
        #endif
    }

    var body:some View {
        Group {
            if home {
                MiruHome(plex:plex,sections:sections,library:libraryItems,entries:entries,token:token,
                    lookup:lookup,revision:revision,libraryReady:libraryReady,open:openLocal,show:{ selected=$0 })
            } else { searchPage }
        }
        .overlay(alignment:.bottom) {
            if libraryError { Button("Retry Plex library",action:retryLibrary).miruActions() }
        }
        .task(id:"\(libraryItems.count)-\(revision)") {
            lookup=LibraryLookup(libraryItems,seasons:inventory)
            guard !libraryItems.isEmpty else { return }
            if let result=try? await plex.shelfItems(sections,episodes:false),!Task.isCancelled {
                inventory=result
                lookup=LibraryLookup(libraryItems,seasons:result)
            }
        }
        #if os(tvOS)
        .fullScreenCover(item:$selected) { media in expanded(media) }
        #else
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .disabled(selected != nil)
        .overlay { if let selected { expanded(selected) } }
        #endif
        .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in
            season = AnimeSeason()
        }
        .task(id:LoadKey(query:query,page:page,retry:retry,grid:grid,scope:scope)) {
            guard grid else { return }
            if !explicitSort && scope == .owned && query.filters.count==0 && query.term.isEmpty {
                catalog=[]; more=false; loaded=nil; completedPage=0; loading=false; failed=false
                return
            }
            if loaded != query && page != 1 { page = 1; return }
            await load(query,number:page)
        }
        .task(id:token) {
            guard let token, !listsReady else { return }
            do {
                let list = try await AniList.watchList(token:token,statuses:AniListStatus.allCases)
                try Task.checkCancellation()
                entries=list
                historyFailed = false
                for entry in list where statuses[entry.media.id] == nil { statuses[entry.media.id] = entry.status }
                listsReady = true
                refreshHiddenIDs()
            } catch { if !Task.isCancelled { historyFailed = true } }
        }
    }

    private func expanded(_ root:AniListDetail) -> some View {
        let media=relatedPath.last ?? root
        let close:()->Void = {
            if relatedPath.isEmpty { selected=nil } else { relatedPath.removeLast() }
        }
        return DiscoveryDestination(media:media,plex:plex,machine:machine,token:token,library:libraryItems,
            status:statuses[media.id],close:close,openRelated:{ relatedPath.append($0) }) { status in
                statuses[media.id]=status
                refreshHiddenIDs()
            }.id(media.id)

    }

    private var catalogGrid:some View {
        let remote=remoteResults
        let local=localResults
        return Group {
        #if os(tvOS)
        let posters=TVDiscoverGrid(count:local.count+remote.count,query:query,scope:scope.rawValue) { index in
            if index<local.count {
                return localTile(HomePick(title:local[index],episode:nil),compact:false)
            }
            return .media(card(remote[index-local.count]))
        }
        let canPage=more && !loading && !failed && loaded==query
        let advance:()->Void = {
            guard more,!loading,!failed,loaded==query else { return }
            more=false
            page+=1
        }
        TVDiscoverSurface(grid:posters,up:{ filtersFocused=true },
            more:canPage ? advance : nil)
        #else
        desktopGrid(local:local,remote:remote)
        #endif
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .overlay {
            if local.isEmpty && remote.isEmpty && !more && !loading && !failed {
                ContentUnavailableView("No matches",systemImage:"magnifyingglass",description:Text("Try another title, season or filter."))
            }
        }
    }

    #if os(macOS)
    private func desktopGrid(local:[Plex.Item],remote:[AniListDetail])->some View {
        return ScrollView(.vertical,showsIndicators:!Layout.tv) {
            LazyVGrid(columns:Layout.posterColumns,alignment:.leading,spacing:Layout.tv ? 22 : 16) {
                ForEach(local) { item in
                    PlexPosterCard(plex:plex,pick:HomePick(title:item,episode:nil),showLibraryBadge:true,open:{ openLocal(item,nil) })
                }
                ForEach(remote) { media in
                    card(media).onAppear {
                        if remote.count>10 && more && !loading && !failed && loaded==query && remote.suffix(10).contains(where:{$0.id==media.id}) {
                            more=false
                            page+=1
                        }
                    }
                }
            }.padding(.horizontal,Layout.tv ? 0 : 5).padding(.bottom,24)
            if more && !loading && !failed {
                Button("Show more results") { more=false; page+=1 }.miruActions()
            }
        }
    }
    #endif

    private struct LoadKey:Hashable {
        let query:DiscoverQuery
        let page:Int
        let retry:Int
        let grid:Bool
        let scope:Availability
    }

    private func load(_ target:DiscoverQuery,number:Int) async {
        if loaded != target {
            catalog = []
            completedPage = 0
            loaded = target
            more = false
        }
        guard number > completedPage else { return }
        failed = false
        loading = true
        do {
            if number==1 && !target.term.isEmpty {
                try await Task.sleep(for:.milliseconds(330))
            }
            try Task.checkCancellation()
            let response = try await AniList.discover(target,page:number)
            try Task.checkCancellation()
            guard target == query, number == page else { return }
            var seen = Set(catalog.map(\.id))
            let new = response.media.filter { seen.insert($0.id).inserted }
            more = response.pageInfo.hasNextPage && !new.isEmpty
            completedPage = number
            let next=AnimeSeason(following:true)
            let matches=new.filter {
                target.filters.includesRelease(status:$0.status,code:$0.season,year:$0.seasonYear,next:next)
            }
            catalog += matches
            if matches.isEmpty && more && number < 5 { page+=1 }
        } catch {
            if Task.isCancelled { return }
            failed = true
        }
        loading = false
    }
}

private extension View {
    func discoverControl(focused:Bool) -> some View {
        self.font(.system(size:Layout.tv ? 24 : 14,weight:.semibold))
            .lineLimit(1)
            .foregroundStyle(focused ? Color.black : Color.white.opacity(0.92))
            .frame(height:Layout.tv ? 66 : 40)
            .background(focused ? Color.white : .clear,in:RoundedRectangle(cornerRadius:13))
            .contentShape(Rectangle())
    }
}

private struct DiscoverMenu<Content:View>:View {
    let title:String
    var count:Int=0
    var value:String?
    @ViewBuilder var choices:()->Content
    @FocusState private var focused:Bool
    var body:some View {
        Menu {
            choices()
        } label: {
            HStack(spacing:8) {
                ZStack(alignment:.leading) {
                    Text(title).hidden()
                    Text(value ?? title)
                }
                ZStack {
                    if count > 0 {
                        Text(String(count)).monospacedDigit()
                    } else {
                        Image(systemName:"chevron.down").font(.system(size:Layout.tv ? 16 : 10,weight:.bold))
                    }
                }.frame(width:Layout.tv ? 32 : 19)
            }
            .padding(.horizontal,Layout.tv ? 10 : 4)
            .discoverControl(focused:focused)
        }
        #if os(macOS)
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        #else
        .artworkButton()
        #endif
        .focused($focused)
    }
}

private struct ShelfLink:View {
    let open:()->Void
    @FocusState private var focused:Bool
    var body:some View {
        Button(action:open) {
            HStack(spacing:6) {
                Text("See All")
                Image(systemName:"chevron.right").imageScale(.small)
            }
            .font(.system(size:Layout.tv ? 22 : 13,weight:.semibold))
            .padding(.horizontal,Layout.tv ? 18 : 10)
            .frame(height:Layout.tv ? 48 : 30)
            .foregroundStyle(focused ? Color.black : .white)
            .background(focused ? Color.white : Color.white.opacity(0.1),in:Capsule())
        }.artworkButton().focusEffectDisabled().focused($focused)
    }
}

private struct DiscoverCard:View {
    let media:AniListDetail
    let reason:String?
    let status:AniListStatus?
    var owned=false
    var onHome=false
    let open:()->Void
    @FocusState private var active:Bool

    func label(active:Bool)->some View {
        VStack(alignment:.leading,spacing:8) {
            Color.clear.aspectRatio(0.72,contentMode:.fit)
                .overlay { Artwork(url:media.coverImage?.large).saturation(!onHome || owned || active ? 1 : 0).animation(.easeOut(duration:0.2),value:active) }
                .clipShape(RoundedRectangle(cornerRadius:14))
                .overlay(alignment:.topTrailing) { if owned && !onHome { LibraryBadge() } }
                .overlay(alignment:.topLeading) {
                    if let status {
                        Text(status.label).font(.system(size:Layout.tv ? 20 : 12,weight:.semibold))
                            .padding(.horizontal,10).padding(.vertical,6)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .background(.black.opacity(0.82),in:Capsule()).padding(10)
                            .padding(.trailing,owned && !onHome ? (Layout.tv ? 46 : 30) : 0)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(active ? Color.white : .clear,lineWidth:4))
            Text(media.displayName).font(.system(size:Layout.tv ? 24 : 14,weight:.semibold))
                .lineLimit(2,reservesSpace:true)
            Text(reason ?? media.releaseLabel)
                .font(.system(size:Layout.tv ? 20 : 12))
                .foregroundStyle(.secondary).lineLimit(reason == nil ? 1 : 3)
        }.multilineTextAlignment(.leading)
    }

    var body:some View {
        Button(action:open) {
            label(active:active)
        }
        .artworkButton().focusEffectDisabled().focused($active)
    }
}

private struct TagFlow:SwiftUI.Layout {
    let spacing:CGFloat

    private func arrange(_ views:Subviews,width:CGFloat) -> (frames:[CGRect],size:CGSize) {
        var frames:[CGRect] = []
        var x:CGFloat = 0
        var y:CGFloat = 0
        var bottom:CGFloat = 0
        var right:CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(ProposedViewSize(width:width,height:nil))
            if x > 0 && x + size.width > width {
                x = 0
                y = bottom + spacing
            }
            let frame = CGRect(origin:CGPoint(x:x,y:y),size:size)
            frames.append(frame)
            bottom = max(bottom,frame.maxY)
            right = max(right,frame.maxX)
            x = frame.maxX + spacing
        }
        return (frames,CGSize(width:width.isFinite ? width : right,height:bottom))
    }

    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        arrange(subviews,width:proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        for (view,frame) in zip(subviews,arrange(subviews,width:bounds.width).frames) {
            view.place(at:CGPoint(x:bounds.minX + frame.minX,y:bounds.minY + frame.minY),
                       anchor:.topLeading,proposal:ProposedViewSize(frame.size))
        }
    }
}

private struct DiscoveryDestination:View {
    let media:AniListDetail
    let plex:Plex?
    let machine:String
    let token:String?
    let library:[Plex.Item]?
    let status:AniListStatus?
    let close:()->Void
    let openRelated:(AniListDetail)->Void
    let saved:(AniListStatus?)->Void
    @State private var landing:SeasonLanding?
    @State private var resolving=true
    @State private var linked:[Plex.Item]=[]

    var body:some View {
        Group {
            if resolving {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity).background(.black)
                #if os(tvOS)
                    .onExitCommand(perform:close)
                #endif
            } else if let plex,let landing {
                let show=linked.last ?? landing.show
                WatchView(plex:plex,title:show,machine:machine,token:token,landing:linked.isEmpty ? landing : nil,
                    openRelated:{ linked.append($0) },dismiss:{ if linked.isEmpty { close() } else { linked.removeLast() } })
                    .id(show.id)
            } else {
                DiscoveryDetails(media:media,owned:library?.contains { item in
                    item.type=="movie" && media.format=="MOVIE" && [media.title.english,media.title.romaji,media.title.native].compactMap{$0}.contains { SeasonMatch.clean($0)==SeasonMatch.clean(item.title) }
                } == true,token:token,status:status,close:close,openRelated:openRelated,saved:saved)
            }
        }
        .task(id:library?.count) {
            guard let library else { return }
            var match=SeasonLanding.match(media,library:library)
            if match == nil, !library.isEmpty, ["TV","TV_SHORT","ONA"].contains(media.format ?? "") {
                let timeline=await CastLibrary.shared.related(media.id)
                match=SeasonLanding.match(media,library:library,timeline:timeline.order)
            }
            guard !Task.isCancelled else { return }
            landing=match
            resolving=false
        }
    }
}

private struct DiscoveryDetails:View {
    let media:AniListDetail
    let owned:Bool
    let token:String?
    @State var status:AniListStatus?
    let close:()->Void
    let openRelated:(AniListDetail)->Void
    let saved:(AniListStatus?)->Void
    @State private var detail:AniListDetail?
    @State private var failed = false
    @State private var retry = 0
    @State private var saving = false
    @State private var saveFailed = false
    @State private var showingInfo = false
    @State private var playingTrailer:PresentedTrailer?
    @State private var showingTrailerFallback = false
    @State private var notice = ""
    @State private var clearNotice:Task<Void,Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pagePosition=ScrollPosition(edge:.top)
    @FocusState private var focusedEpisode:Int?
    @FocusState private var overviewFocused:Bool

    private var showID:String { "anilist-\(media.id)" }
    private var season:Int {
        for title in [media.title.english,media.title.romaji].compactMap({$0}) {
            if let n=SeasonLanding.titleParts(title).number,n>0 { return n }
        }
        return 1
    }
    private func report(_ message:String) {
        clearNotice?.cancel()
        notice=message
        clearNotice=Task {
            try? await Task.sleep(for:.seconds(4))
            if !Task.isCancelled { notice="" }
        }
    }
    private func episodeRow(_ item:AniListDetail,width:CGFloat) -> some View {
        let next=item.nextAiringEpisode?.episode
        let count=item.episodes ?? (next ?? 0)
        return VStack(alignment:.leading,spacing:Layout.tv ? 14 : 8) {
            HStack {
                Text("Episodes").font(.title2.bold())
                if let total=item.episodes { Text(String(total)).foregroundStyle(.secondary) }
                Spacer()
                if !notice.isEmpty {
                    Text(notice).font(Layout.tv ? .system(size:23,weight:.medium) : .callout)
                        .lineLimit(2).padding(.horizontal,16).padding(.vertical,6).background(.indigo.opacity(0.55),in:Capsule())
                }
            }
            if count>0 {
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:Layout.gutter) {
                        ForEach(1...count,id:\.self) { number in
                            let future=item.status=="NOT_YET_RELEASED" || (next.map { number >= $0 } ?? false)
                            Button {
                                if future { report("This episode hasn’t aired yet."); return }
                                report("Not in your Plex library.")
                            } label: {
                                PlaceholderEpisodeTile(number:number,upcoming:future,
                                    airDate:next==number ? item.nextAiringEpisode?.airingAt.map { Date(timeIntervalSince1970:TimeInterval($0)) } : nil,
                                    highlighted:focusedEpisode==number,
                                    statusLabel:"Aired")
                                    .frame(width:seriesTileWidth(width))
                            }
                            .artworkButton().focusEffectDisabled().focused($focusedEpisode,equals:number)
                            .accessibilityLabel(future ? "Episode \(number), upcoming" : "Episode \(number)")
                        }
                    }.padding(.vertical,6)
                }.seriesRowViewport()
                .miruFocusSection()
            } else {
                Text("Episode count not yet available").foregroundStyle(.secondary)
            }
        }
    }

    var body:some View {
        let item = detail ?? media
        ZStack {
            SeriesBackdrop {
                if let banner=item.bannerImage {
                    Artwork(url:banner).saturation(owned ? 1 : 0).opacity(0.42)
                }
            }
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment:.leading,spacing:Layout.tv ? 26 : 16) {
                        overview(item)
                            .miruFocusSection()
                        if ["TV","TV_SHORT","ONA","OVA","SPECIAL"].contains(item.format ?? "") {
                            episodeRow(item,width:geometry.size.width)
                        }
                        DiscoveryRails(id:item.id,open:openRelated)
                    }
                    .environment(\.seriesRowInset,Layout.inset + geometry.safeAreaInsets.leading)
                    .padding(Layout.inset).padding(.bottom,Layout.tv ? 24 : 16)
                    .frame(maxWidth:.infinity,alignment:.leading)
                }
                .scrollPosition($pagePosition)
                .scrollClipDisabled()
                #if os(tvOS)
                .defaultFocus($overviewFocused,true)
                .onAppear {
                    pagePosition.scrollTo(edge:.top)
                    overviewFocused = true
                    Task { @MainActor in
                        await Task.yield()
                        pagePosition.scrollTo(edge:.top)
                        overviewFocused = true
                    }
                }
                .onChange(of:overviewFocused) { _,active in
                    if active {
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.25)) { pagePosition.scrollTo(edge:.top) }
                    }
                }
                .onChange(of:focusedEpisode != nil) { _,entered in
                    if entered {
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.4)) { pagePosition.scrollTo(edge:.top) }
                    }
                }
                #endif
            }
        }
        .sheet(isPresented:$showingInfo) {
            SeriesInfoSheet(
                detail:item,
                hasTrailer:item.trailerURL != nil,
                onPlayTrailer:{
                    showingInfo = false
                    openTrailer(item.trailer)
                }
            )
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .sheet(isPresented:$showingTrailerFallback) {
            if let trailer = item.trailer {
                TrailerFallbackSheet(title:item.displayName,trailer:trailer)
                    #if os(tvOS)
                    .presentationSizing(.fitted)
                    #endif
            }
        }
        #if os(tvOS)
        .fullScreenCover(item:$playingTrailer) { presented in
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
        .onDisappear { clearNotice?.cancel() }
        .task(id:retry) {
            failed = false
            do {
                let result:AniListDetail
                if let cached=ImageCache.shared.cachedAniDetail(for:media.id) { result=cached }
                else { result=try await AniList.mediaDetails(id:media.id) }
                detail=result
            }
            catch { if !Task.isCancelled { failed = true } }
        }
        #if os(tvOS)
        .onExitCommand { close() }
        #endif
    }

    private func overview(_ item:AniListDetail) -> some View {
        SeriesOverview {
            Color.clear.aspectRatio(2.0/3,contentMode:.fit)
                .overlay { Artwork(url:item.coverImage?.large) }
                .clipShape(RoundedRectangle(cornerRadius:12))
        } content: {
            HStack(alignment:.top) {
                Text(item.displayName).font(.system(size:Layout.tv ? 52 : 32,weight:.bold))
                    .lineLimit(2).minimumScaleFactor(0.8)
                Spacer()
                #if os(macOS)
                Button("Back",systemImage:"chevron.left",action:close).backShortcut()
                #endif
            }
            HStack(spacing:14) {
                Text(item.releaseLabel)
                if let format=item.formatLabel { Text(format) }
                if let count=item.episodes { Text("\(count) episodes") }
                if let duration=item.duration { Text("\(duration) min") }
                if let status=item.statusLabel { Text(status) }
            }.font(Layout.tv ? .system(size:27,weight:.medium) : .headline).foregroundStyle(.secondary)
            if !item.cleanDescription.isEmpty {
                Text(verbatim:item.cleanDescription).lineLimit(3).font(Layout.tv ? .system(size:29) : .body)
                    .lineSpacing(3).foregroundStyle(.white.opacity(0.9))
            } else if detail == nil && !failed { ProgressView() }
            HStack(spacing:Layout.tv ? 22 : 12) {
                planningAction
                if item.trailerURL != nil {
                    Button("Watch trailer",systemImage:"play.rectangle") {
                        openTrailer(item.trailer)
                    }
                    .miruActions()
                }
                Button { showingInfo=true } label: { Image(systemName:"info.circle") }
                    .miruActions().accessibilityLabel("Series info")
                if failed { Button("Retry details") { retry += 1 }.miruActions() }
            }.controlSize(Layout.controls).padding(.top,4)
        }
    }

    private func openTrailer(_ trailer:AniListDetail.Trailer?) {
        guard let trailer else { return }
        if trailer.site?.lowercased() == "youtube",
           let presented = PresentedTrailer(title:(detail ?? media).displayName,trailer:trailer) {
            playingTrailer = presented
            return
        }
        openExternalTrailer(trailer) { showingTrailerFallback = true }
    }

    @ViewBuilder private var planningAction:some View {
        if let token {
            Menu {
                Button(status == nil ? "✓ None" : "None") {
                    guard !saving else { return }
                    saving = true
                    saveFailed = false
                    Task {
                        defer { saving = false }
                        do {
                            if let entryID = (try? await AniList.match("",id:media.id,token:token).first)?.mediaListEntry?.id {
                                try await AniList.deleteEntry(id:entryID,token:token)
                            }
                            status = nil
                            saved(nil)
                        } catch { saveFailed = true }
                    }
                }
                Divider()
                ForEach(AniListStatus.allCases) { target in
                    Button(status == target ? "✓ " + target.label : target.label) {
                        guard !saving else { return }
                        saving = true
                        saveFailed = false
                        Task {
                            defer { saving = false }
                            do {
                                let existing = (try? await AniList.match("",id:media.id,token:token).first)?.mediaListEntry
                                let count = target == .completed ? ((detail ?? media).episodes ?? existing?.progress ?? 0) : (existing?.progress ?? 0)
                                _ = try await AniList.updateProgress(mediaID:media.id,progress:count,status:target,token:token)
                                status = target
                                saved(target)
                            } catch { saveFailed = true }
                        }
                    }
                }
            } label: {
                Label(saving ? "Saving…" : (status?.label ?? "Add to List"),systemImage:status == nil ? "plus.circle" : "list.bullet")
            }
            .fixedSize()
            .miruActions()
            .disabled(saving)
            .focused($overviewFocused)
            if saveFailed { Text("Couldn’t update your list status. Try again.").font(.caption).foregroundStyle(.orange) }
        } else {
            Text("Sign in under Settings → Accounts to add to Planning.")
                .font(.caption)
                .focused($overviewFocused)
        }
    }
}

struct SeriesTags:View {
    let item:AniListDetail
    @State private var spoilers=false
    var body:some View {
        let tags=item.rankedTags(showSpoilers:spoilers)
        VStack(alignment:.leading,spacing:14) {
            if let count=item.tags?.filter(\.spoiler).count,count>0 {
                Button(spoilers ? "Hide spoilers" : "Spoilers (\(count))") { spoilers.toggle() }.miruActions()
            }
            if !tags.isEmpty {
                Text("Tags").font(Layout.sheetHeading).padding(.top,10)
                TagFlow(spacing:Layout.tv ? 10 : 7) {
                    ForEach(tags,id:\.name) { tag in
                        HStack(spacing:Layout.tv ? 10 : 6) {
                            if tag.spoiler { Image(systemName:"eye.slash").accessibilityLabel("Spoiler") }
                            Text(tag.name)
                            if let rank = tag.rank {
                                Text("\(rank)%")
                                    .font(.system(size:Layout.tv ? 18 : 11,weight:.medium))
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size:Layout.tv ? 22 : 13,weight:.medium))
                        .padding(.horizontal,Layout.tv ? 16 : 10)
                        .padding(.vertical,Layout.tv ? 9 : 6)
                        .background(.primary.opacity(0.10),in:Capsule())
                        .accessibilityElement(children:.combine)
                        #if os(tvOS)
                        .focusable()
                        #endif
                    }
                }
            }
        }
    }
}

private struct FilterChoice:View {
    let title:String
    let selected:Bool
    let action:()->Void
    @FocusState private var focused:Bool
    var body:some View {
        Button(action:action) {
            HStack {
                Text(title).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength:4)
                if selected { Image(systemName:"checkmark") }
            }
            .font(.system(size:Layout.tv ? 25 : 15,weight:.medium))
            .padding(.horizontal,Layout.tv ? 20 : 12)
            .frame(minHeight:Layout.tv ? 56 : 34)
            .foregroundStyle(focused ? Color.black : .white)
            .background(focused ? Color.white : Color.white.opacity(selected ? 0.22 : 0.07),in:RoundedRectangle(cornerRadius:12))
            .contentShape(Rectangle())
        }.artworkButton().focusEffectDisabled().focused($focused)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DiscoverFilterPanel:View {
    private enum SectionName:String,CaseIterable {
        case season = "Season", year = "Year"
        case include = "Include tags", exclude = "Exclude tags", lists = "My Lists"
    }
    @Environment(\.dismiss) private var dismiss
    @State var filters:DiscoverFilters
    @Binding var options:DiscoverOptions?
    let listsReady:Bool
    let apply:(DiscoverFilters)->Void
    @State private var section = SectionName.season
    @State private var pinned:Set<String> = []
    @State private var term = ""
    @State private var failed = false
    @State private var retry = 0
    private var tags:Bool { section == .include || section == .exclude }
    private var values:[String] {
        switch section {
        case .season: return ["All","WINTER","SPRING","SUMMER","FALL"]
        case .year: return ["All"] + (1900...AnimeSeason().year+1).reversed().map(String.init)
        case .include,.exclude:
            let matches = (options?.tags ?? []).filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }
            return matches.filter(pinned.contains) + matches.filter { !pinned.contains($0) }
        case .lists: return ["Hide completed","Hide dropped","Hide all tracked titles"]
        }
    }
    private func label(_ value:String) -> String {
        section == .season ? value.capitalized : value
    }
    private func active(_ value:String) -> Bool {
        switch section {
        case .season: (filters.season ?? "All") == value
        case .year: (filters.year.map(String.init) ?? "All") == value
        case .include: filters.include.contains(value)
        case .exclude: filters.exclude.contains(value)
        case .lists: value == "Hide completed" ? filters.hides(.completed) : value == "Hide dropped" ? filters.hides(.dropped) : filters.hideTracked
        }
    }
    private func toggle(_ value:String) {
        let choice = value == "All" ? nil : value
        switch section {
        case .season: filters.season = choice
        case .year: filters.year = Int(value)
        case .include,.exclude: filters.toggle(value,excluding:section == .exclude)
        case .lists:
            if value == "Hide all tracked titles" { filters.hideTracked.toggle() }
            else {
                let hide = !active(value)
                if filters.hideTracked {
                    filters.hideTracked = false
                    filters.hideCompleted = true
                    filters.hideDropped = true
                }
                if value == "Hide completed" { filters.hideCompleted = hide }
                else { filters.hideDropped = hide }
            }
        }
    }
    private func title(_ item:SectionName) -> String {
        let suffix:String
        switch item {
        case .season: suffix = filters.season?.capitalized ?? "All"
        case .year: suffix = filters.year.map(String.init) ?? "All"
        case .include: suffix = String(filters.include.count)
        case .exclude: suffix = String(filters.exclude.count)
        case .lists: suffix = filters.hideTracked ? "All hidden" : String([filters.hideCompleted,filters.hideDropped].filter { $0 }.count)
        }
        return item.rawValue + " · " + suffix
    }
    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 20 : 12) {
            HStack {
                Text("Advanced").font(Layout.sheetTitle)
                Spacer()
                Button("Cancel") { dismiss() }.miruActions()
                Button("Reset Advanced") {
                    filters = DiscoverFilters(genres:filters.genres,formats:filters.formats,statuses:filters.statuses)
                    pinned = []
                    term = ""
                }.miruActions()
                Button("Apply") { apply(filters); dismiss() }.miruActions()
            }.miruFocusSection()
            HStack(alignment:.top,spacing:Layout.tv ? 28 : 16) {
                VStack(spacing:Layout.tv ? 7 : 5) {
                    ForEach(SectionName.allCases,id:\.self) { item in
                        FilterChoice(title:title(item),selected:section == item) {
                            pinned = item == .include ? filters.include : filters.exclude
                            section = item
                            term = ""
                        }
                    }
                }.frame(width:Layout.tv ? 392 : 240).miruFocusSection()
                VStack(alignment:.leading,spacing:10) {
                    if tags { TextField("Find a tag",text:$term) }
                    if section == .lists && !listsReady {
                        Text("These filters need a connected AniList account and a loaded list.").font(Layout.sheetHeading)
                    } else if tags && options == nil {
                        if failed { Button("Retry") { retry += 1 }.miruActions() }
                        else { ProgressView() }
                    } else if values.isEmpty {
                        Text("No matches").foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(spacing:8) {
                                ForEach(values,id:\.self) { value in
                                    FilterChoice(title:label(value),selected:active(value)) { toggle(value) }
                                }
                            }
                        }.id(section.rawValue + term)
                    }
                }.frame(maxWidth:.infinity).miruFocusSection()
            }
        }
        .miruSheetFrame()
        .task(id:retry) {
            guard options == nil else { return }
            failed = false
            do { options = try await AniList.discoverOptions() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private struct DiscoveryRails:View {
    let id:Int
    let open:(AniListDetail)->Void
    @FocusState private var focus:String?
    @State private var returnFocus:String?
    @State private var cast:[CastMember] = []
    @State private var selectedMember:CastMember?
    @State private var selectedThread:AniListThread?
    @State private var threads:[AniListThread] = []
    @State private var related:[RelatedTitle] = []
    @State private var refresh = 0
    @State private var loading = true
    @State private var unavailable = false
    @State private var incomplete = false
    @State private var threadFailure = false
    @State private var target:Int?
    @State private var failedTitle = false

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 24 : 16) {
            CharacterRail(focus:$focus,returnFocus:$returnFocus,cast:cast,loading:loading,unavailable:unavailable,refresh:$refresh,selectedMember:$selectedMember)
            if !related.isEmpty {
                SeriesRail(focus:$focus,returnFocus:$returnFocus,entries:related,heading:"Related") {
                    failedTitle=false
                    target=$0.id
                }
            }
            if target != nil { ProgressView() }
            if failedTitle { Text("Couldn’t open title. Select it to retry.") }
            if !threads.isEmpty {
                DiscussionRail(focus:$focus,returnFocus:$returnFocus,threads:threads,threadsLoading:false,selectedThread:$selectedThread,heading:"Discussions")
            }
            if incomplete || threadFailure {
                Button("Retry missing sections") { refresh += 1 }.miruActions()
            }
        }
        .sheet(item:$selectedMember,onDismiss:{ focus=returnFocus }) { member in
            CharacterView(member:member)
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .sheet(item:$selectedThread,onDismiss:{ focus=returnFocus }) { thread in
            ThreadDetailSheet(thread:thread)
                #if os(tvOS)
                .presentationSizing(.fitted)
                #endif
        }
        .task(id:refresh) {
            loading=true
            let members=try? await AniList.characters(id)
            guard !Task.isCancelled else { return }
            unavailable=members == nil
            cast=members ?? []
            loading=false
            let results=await CastLibrary.shared.related(id)
            guard !Task.isCancelled else { return }
            related=results.order.filter { $0.id != id }
            incomplete = !results.missing.isEmpty
            let posts=try? await AniList.threads(mediaID:id)
            guard !Task.isCancelled else { return }
            threads=posts ?? []
            threadFailure=posts == nil
        }
        .task(id:target) {
            guard let target else { return }
            let next=try? await AniList.mediaDetails(id:target)
            guard !Task.isCancelled else { return }
            self.target=nil
            if let next { ImageCache.shared.storeAniDetail(next,for:next.id); open(next) } else { failedTitle=true }
        }
    }
}

private struct MiruHome:View {
    let plex:Plex
    let sections:[Plex.Section]
    let library:[Plex.Item]
    let entries:[AniListEntry]
    let token:String?
    let lookup:LibraryLookup
    let revision:Int
    let libraryReady:Bool
    let open:(Plex.Item,String?)->Void
    let show:(AniListDetail)->Void
    @State private var continuing:[HomePick]=[]
    @State private var added:[HomePick]=[]
    @State private var featured:HomePick?
    @State private var today:[BroadcastWeek.Event]=[]
    @State private var suggestions:[AniListDetail]=[]
    @State private var week=BroadcastWeek()
    @State private var loaded=false
    @State private var retry=0
    @State private var failed=false
    private var recent:[HomePick] {
        library.sorted { ($0.addedAt ?? 0)>($1.addedAt ?? 0) }.prefix(18).map { HomePick(title:$0,episode:nil) }
    }
    private var seed:AniListEntry? {
        entries.first { $0.status == .completed && ($0.score ?? 0)>0 } ??
        entries.first { $0.status == .current || $0.status == .completed || $0.status == .repeating }
    }
    private var planned:[AniListDetail] { entries.filter { $0.status == .planning }.map { $0.media.homeDetail } }
    private var airing:[AniListDetail] {
        var seen=Set<Int>()
        return today.compactMap { event in
            guard seen.insert(event.mediaId).inserted else { return nil }
            return entries.first(where:{ $0.media.id==event.mediaId })?.media.homeDetail
        }
    }
    private func feature(_ pick:HomePick) {
        withAnimation(.easeInOut(duration:0.24)) { featured=pick }
    }
    private func animeRow(_ title:String,_ titles:[AniListDetail],width:CGFloat,broadcasts:Bool=false) -> some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 14 : 10) {
            Text(title).font(Layout.sheetHeading).lineLimit(1)
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:Layout.gutter) {
                    ForEach(titles) { media in
                        let local=lookup.match(media)
                        let event=broadcasts ? today.first(where:{ $0.mediaId==media.id }) : nil
                        DiscoverCard(media:media,reason:event.map { "E\($0.episode) · " + $0.date.formatted(date:.omitted,time:.shortened) },
                                     status:nil,owned:local != nil,onHome:true) {
                            if let local,local.type=="movie" { open(local,nil) } else { show(media) }
                        }.frame(width:width)
                    }
                }.padding(.vertical,4)
            }.seriesRowViewport().frame(height:width/0.72+(Layout.tv ? 122 : 82),alignment:.top)
        }.miruFocusSection()
    }
    @State private var watching:[HomePick]=[]
    @State private var progress:[String:String]=[:]

    private func rows(width:CGFloat) -> some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 28 : 22) {
            if !continuing.isEmpty {
                PlexRail(title:"Continue Watching",plex:plex,picks:continuing,highlight:feature,posterWidth:width,open:open)
            }
            if !watching.isEmpty {
                PlexRail(title:"Watching",plex:plex,picks:watching,highlight:feature,posterWidth:width,progress:progress,open:open)
            }
            if !added.isEmpty {
                PlexRail(title:"Newly Available Episodes",plex:plex,picks:added,highlight:feature,posterWidth:width,open:open)
            }
            if !recent.isEmpty {
                PlexRail(title:"Recently Added",plex:plex,picks:recent,highlight:feature,posterWidth:width,open:open)
            }
            if !airing.isEmpty { animeRow("Airing Today",airing,width:width,broadcasts:true) }
            if !planned.isEmpty { animeRow("Planning",planned,width:width) }
            if let seed,!suggestions.isEmpty { animeRow("Because You Watched "+seed.media.name,suggestions,width:width) }
            if failed { Button("Retry Home") { retry+=1 }.miruActions() }
            if library.isEmpty && planned.isEmpty {
                if loaded || libraryReady { ContentUnavailableView("No anime in Plex",systemImage:"tv") }
                else { ProgressView("Loading Home…").frame(maxWidth:.infinity) }
            }
        }
        .padding(.bottom,42)
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        let current=featured ?? continuing.first ?? added.first ?? recent.first
        let inset:CGFloat=Layout.tv ? Layout.inset : 32
        GeometryReader { geometry in
            VStack(alignment:.leading,spacing:0) {
                if let current {
                    FeatureHero(plex:plex,item:current.title)
                        .padding(.horizontal,inset)
                        .padding(.bottom,Layout.heroGap)
                }
                ScrollView(.vertical,showsIndicators:false) {
                    rows(width:Layout.libraryPosterWidth(geometry.size.width-2*inset))
                        .padding(.horizontal,inset+geometry.safeAreaInsets.leading)
                        .environment(\.seriesRowInset,inset+geometry.safeAreaInsets.leading)
                }
                .frame(maxHeight:.infinity)
                .padding(.horizontal,-geometry.safeAreaInsets.leading)
            }
            .padding(.top,Layout.heroTop)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }
        .ignoresSafeArea(edges:.bottom)
        .background {
            if let current {
                FeatureBackdrop(plex:plex,item:current.title,canvas:Color(red:0.027,green:0.032,blue:0.055))
                    .ignoresSafeArea()
            }
        }
        .task(id:"\(entries.count)-\(library.count)-\(revision)") {
            let active=entries.filter { $0.status == .current || $0.status == .repeating }
            var labels=[String:String]()
            var picks=[HomePick]()
            for item in library {
                guard let entry=HomePick.watchingEntry(for:item,in:active) else { continue }
                picks.append(HomePick(title:item,episode:nil))
                if let count=entry.progress,count>0,item.type=="show" {
                    labels[item.id]="Ep \(count)" + (entry.media.episodes.map { "/\($0)" } ?? "")
                }
            }
            watching=picks
            progress=labels
        }
        .task(id:"\(library.count)-\(retry)-\(revision)") {
            guard !library.isEmpty else { continuing=[]; added=[]; featured=nil; return }
            async let resume=try? plex.continueShelf()
            async let newEpisodes=try? plex.shelfItems(sections,episodes:true)
            let (queue,newest)=await (resume,newEpisodes)
            guard !Task.isCancelled else { return }
            continuing=HomePick.picks(queue ?? [],library:library)
            if let previous=featured {
                featured=continuing.first { $0.id==previous.id }
            }
            let unwatched=(newest ?? []).filter { ($0.viewCount ?? 0)==0 && ($0.parentIndex ?? 0)>0 }
                .sorted { ($0.addedAt ?? 0)>($1.addedAt ?? 0) }
            added=Array(HomePick.picks(unwatched,library:library).prefix(18))
            failed=queue==nil || newest==nil
            loaded=true
        }
        .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in week=BroadcastWeek() }
        .task(id:week.days[0].description+String(entries.count)) {
            let ids=entries.filter(\.tracksAirings).map { $0.media.id }
            guard !ids.isEmpty else { today=[]; return }
            let events=(try? await AniList.broadcasts(week,ids:ids,token:token)) ?? []
            if !Task.isCancelled { today=week.eventsByDay(events,ids:Set(ids))[week.days[0]] ?? [] }
        }
        .task(id:seed?.media.id) {
            guard let seed else { return }
            let matches=(try? await AniList.similar(to:seed.media.id)) ?? []
            let tracked=Set(entries.map { $0.media.id })
            if !Task.isCancelled { suggestions=matches.filter { !tracked.contains($0.id) } }
        }
    }
}


private struct SearchViewport:ViewModifier {
    @Environment(\.seriesRowInset) private var inset
    func body(content:Content) -> some View {
        content
            .contentMargins(.leading,Layout.tv ? 0 : Layout.inset,for:.scrollContent)
            .contentMargins(.trailing,inset,for:.scrollContent)
            .padding(.leading,Layout.tv ? 0 : -Layout.inset)
            .padding(.trailing,-inset)
    }
}

#if os(tvOS)
private enum TVDiscoverTile {
    case media(DiscoverCard)
    case local(PlexPosterCard)
    case link(String,()->Void)

    var name:String {
        switch self {
        case .media(let card): card.media.displayName
        case .local(let card): card.pick.title.title
        case .link(let title,_): title
        }
    }

    func open() {
        switch self {
        case .media(let card): card.open()
        case .local(let card): card.open()
        case .link(_,let action): action()
        }
    }

    @ViewBuilder func label(selected:Bool)->some View {
        switch self {
        case .media(let card): card.label(active:selected)
        case .local(let card): card.label(focused:selected)
        case .link(let title,_):
            Label(title,systemImage:"chevron.right")
                .font(.system(size:22,weight:.semibold))
                .padding(16)
                .foregroundStyle(selected ? Color.black : .white)
                .background(selected ? Color.white : .white.opacity(0.1),in:Capsule())
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
}

private struct TVDiscoverGrid {
    let count:Int
    let query:DiscoverQuery
    let scope:String
    let tile:(Int)->TVDiscoverTile
}

private struct TVDiscoverRow {
    let title:String
    let tiles:[TVDiscoverTile]
}

// One focus target for the poster pane. The remote moves a logical cursor;
// UIKit only manages transitions between this pane, the filters and keyboard.
private struct TVDiscoverSurface:View {
    var shelves:[TVDiscoverRow]=[]
    var grid:TVDiscoverGrid?
    let up:()->Void
    var more:(()->Void)?=nil
    @Environment(SearchKeyboard.self) private var keyboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused:Bool
    @State private var cursor=DiscoverCursor()
    @State private var focusOwner=UUID()
    @State private var railOffsets:[Int:CGFloat]=[:]

    private func tile(row:Int,column:Int,columns:Int)->TVDiscoverTile {
        if let grid { return grid.tile(row*columns+column) }
        return shelves[row].tiles[column]
    }

    var body:some View {
        GeometryReader { bounds in
            let isGrid=grid != nil
            let gap=SearchGridLayout.gap
            let columns=SearchGridLayout.columns
            let available=bounds.size.width-CGFloat(columns-1)*gap
            let width=isGrid ? max(1,available/CGFloat(columns)) : SearchGridLayout.posterWidth
            let total=grid?.count ?? 0
            let counts=isGrid ? stride(from:0,to:total,by:columns).map { min(columns,total-$0) } : shelves.map { $0.tiles.count }
            let current=cursor.clamped(to:counts)
            if !counts.isEmpty {
                let selected=tile(row:current.row,column:current.column,columns:columns)
                Button { selected.open() } label: {
                    canvas(size:bounds.size,counts:counts,current:current,width:width,gap:gap,columns:columns)
                }
                .artworkButton()
                .focused($focused)
                .onChange(of:focused ? counts : [],initial:true) { _,rows in
                    guard !rows.isEmpty else { keyboard.detach(focusOwner); return }
                    let position=$cursor, offsets=$railOffsets
                    keyboard.attach(focusOwner) {
                        let previous=position.wrappedValue
                        guard case .poster(let next)=previous.leftDestination else { return false }
                        if !isGrid {
                            let x=CGFloat(next.column)*(width+gap)
                            let old=offsets.wrappedValue[next.row] ?? 0
                            offsets.wrappedValue[next.row]=min(x,old)
                        }
                        position.wrappedValue=next
                        return true
                    }
                }
                .onDisappear { keyboard.detach(focusOwner) }
                .accessibilityLabel(selected.name)
                .accessibilityValue("Row \(current.row+1) of \(counts.count), item \(current.column+1) of \(counts[current.row])")
                .onMoveCommand { direction in
                    let step:DiscoverCursor.Direction
                    switch direction {
                    case .left:
                        if !keyboard.consumeLeft() { keyboard.focus() }
                        return
                    case .right: step = .right
                    case .up: step = .up
                    case .down: step = .down
                    default: return
                    }
                    switch cursor.moving(step,counts:counts) {
                    case .keyboard: keyboard.focus()
                    case .controls: up()
                    case .poster(let next):
                        if !isGrid {
                            let x=CGFloat(next.column)*(width+gap)
                            let old=railOffsets[next.row] ?? 0
                            railOffsets[next.row]=min(x,max(old,x+width-bounds.size.width+12))
                        }
                        cursor=next
                        if isGrid && next.row >= counts.count-2 { more?() }
                    }
                }
                .onChange(of:counts) { _,newCounts in cursor=cursor.clamped(to:newCounts) }
            } else if let more {
                Button("Show more results",action:more).miruActions()
            }
        }
        .onChange(of:grid?.query) { cursor=DiscoverCursor() }
        .onChange(of:grid?.scope) { cursor=DiscoverCursor() }
    }

    private func canvas(size:CGSize,counts:[Int],current:DiscoverCursor,width:CGFloat,gap:CGFloat,columns:Int)->some View {
        let isGrid=grid != nil
        let header:CGFloat=isGrid ? 0 : 52
        let height=width*1.5+104
        let pitch=height+header+22
        let visible=max(1,Int(ceil(size.height/pitch)))
        let scrollY=min(CGFloat(current.row)*pitch,max(0,CGFloat(counts.count)*pitch-size.height))
        let start=max(0,Int(scrollY/pitch)-1)
        let end=min(counts.count,current.row+visible+1)
        return ZStack(alignment:.topLeading) {
            ForEach(start..<end,id:\.self) { row in
                let scrollX=railOffsets[row] ?? 0
                VStack(alignment:.leading,spacing:0) {
                    if !isGrid {
                        Text(shelves[row].title).font(Layout.sheetHeading).lineLimit(1)
                            .frame(height:header,alignment:.topLeading)
                    }
                    HStack(alignment:.top,spacing:gap) {
                        ForEach(0..<counts[row],id:\.self) { col in
                            tile(row:row,column:col,columns:columns).label(selected:focused && current.row==row && current.column==col)
                                .frame(width:width,height:height,alignment:.topLeading)
                        }
                    }
                    .fixedSize()
                    .offset(x:-scrollX)
                    .animation(reduceMotion ? nil : .easeOut(duration:0.18),value:scrollX)
                }
                .frame(width:size.width,alignment:.leading)
                .offset(y:CGFloat(row)*pitch-scrollY)
                .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:scrollY)
            }
        }
        .frame(width:size.width,height:size.height,alignment:.topLeading)
        .clipped()
        .contentShape(Rectangle())
    }
}
#endif
