import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct FavouriteButton:View {
    let item:Plex.Item
    var aniListID:Int? = nil
    @Environment(Favourites.self) private var favourites
    var body:some View {
        let saved = favourites.ids.contains(item.id)
        Button { favourites.toggle(item.id,aniListID:aniListID) } label: {
            Image(systemName:saved ? "heart.fill" : "heart").foregroundStyle(saved ? Color.pink : .primary)
        }.miruActions().accessibilityLabel(saved ? "Remove from Favorites" : "Add to Favorites")
        #if os(macOS)
        .help(saved ? "Remove from Favorites" : "Add to Favorites")
        #endif
    }
}

private enum Shelf:String,CaseIterable,Identifiable {
    var id:String { rawValue }
    case favourites = "Favorites", home = "Home", television = "Television", movies = "Movies", search = "Search"
    var icon:String {
        switch self {
        case .favourites: "heart.fill"
        case .home: "house"
        case .television: "tv"
        case .movies: "film"
        case .search: "magnifyingglass"
        }
    }
    var iconOnly:Bool { self == .favourites || self == .search }
}

private struct UtilityButtonStyle:ViewModifier {
    @ViewBuilder func body(content:Content) -> some View {
        if #available(tvOS 26,macOS 26,*) {
            content.buttonStyle(.glass).buttonBorderShape(.circle).tint(nil)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.circle).tint(nil)
        }
    }
}

#if os(tvOS)
private struct ShelfRow:Identifiable {
    let id:String
    let entries:[(item:Plex.Item,focusKey:String)]
    let cardsY:CGFloat
    let scrollY:CGFloat
}

private struct TVLibraryShelf:View {
    let plex:Plex
    let all:[Plex.Item]
    let favourites:Favourites
    let fallbackFocusKey:String?
    var focused:FocusState<String?>.Binding
    let onSelect:(Plex.Item) -> Void
    let onMoveUpToTopBar:() -> Void

    private let cols = Layout.libraryColumns
    private let titleHeight:CGFloat = 36
    private let cardInternalGap:CGFloat = 10

    private func buildRows(cardHeight:CGFloat) -> [ShelfRow] {
        stride(from:0,to:all.count,by:cols).map { start in
            let row=start/cols
            let y=CGFloat(row)*(cardHeight+34)
            let slice=all[start..<min(start+cols,all.count)]
            return ShelfRow(id:"a-row-\(row)",entries:slice.map { ($0,"a-"+$0.id) },
                            cardsY:y,scrollY:max(0,y-14))
        }
    }

    private func position(of focusKey:String?, in rows:[ShelfRow]) -> (row:Int,col:Int)? {
        guard let focusKey else { return nil }
        for (r,row) in rows.enumerated() {
            if let c = row.entries.firstIndex(where:{ $0.focusKey == focusKey }) {
                return (r,c)
            }
        }
        return nil
    }

    private func move(direction:MoveCommandDirection, from currentKey:String, in rows:[ShelfRow]) {
        guard let pos = position(of:currentKey,in:rows) else { return }
        switch direction {
        case .left:
            if pos.col > 0 {
                focused.wrappedValue = rows[pos.row].entries[pos.col - 1].focusKey
            }
        case .right:
            let count = rows[pos.row].entries.count
            if pos.col + 1 < count {
                focused.wrappedValue = rows[pos.row].entries[pos.col + 1].focusKey
            }
        case .down:
            if pos.row + 1 < rows.count {
                let nextRow = rows[pos.row + 1]
                let nextCol = min(pos.col,nextRow.entries.count - 1)
                focused.wrappedValue = nextRow.entries[nextCol].focusKey
            }
        case .up:
            if pos.row > 0 {
                let prevRow = rows[pos.row - 1]
                let prevCol = min(pos.col,prevRow.entries.count - 1)
                focused.wrappedValue = prevRow.entries[prevCol].focusKey
            } else {
                onMoveUpToTopBar()
            }
        default: break
        }
    }

    var body:some View {
        GeometryReader { geo in
            let usableWidth = max(1,geo.size.width - 2 * Layout.inset)
            let posterWidth = Layout.libraryPosterWidth(usableWidth)
            let posterHeight = posterWidth * 1.5
            let cardHeight = posterHeight + cardInternalGap + titleHeight
            let rows = buildRows(cardHeight:cardHeight)
            let activeIndex = position(of:focused.wrappedValue ?? fallbackFocusKey,in:rows)?.row ?? 0
            let targetScrollY = rows.indices.contains(activeIndex) ? rows[activeIndex].scrollY : 0

            // Keep a tight sliding window of rows mounted (1 above, current, 3 below) so even huge libraries stay instant.
            let minRow = max(0,activeIndex - 1)
            let maxRow = min(rows.count - 1,activeIndex + 3)

            ZStack(alignment:.topLeading) {
                Color.clear
                if !rows.isEmpty {
                    let visibleRows = Array(rows[minRow...maxRow])
                    ZStack(alignment:.topLeading) {
                        ForEach(visibleRows) { row in
                            HStack(alignment:.top,spacing:Layout.gutter) {
                                ForEach(row.entries,id:\.focusKey) { slot in
                                    let item = slot.item
                                    let key = slot.focusKey
                                    let isFocused = focused.wrappedValue == key
                                    Button { onSelect(item) } label: {
                                        VStack(alignment:.leading,spacing:cardInternalGap) {
                                            Poster(plex:plex,item:item)
                                                .frame(width:posterWidth,height:posterHeight)
                                                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(isFocused ? Color.white : .clear,lineWidth:4))
                                                .overlay(alignment:.topTrailing) {
                                                    if favourites.ids.contains(item.id) {
                                                        Image(systemName:"heart.fill")
                                                            .foregroundStyle(.pink)
                                                            .padding(8)
                                                            .background(.black.opacity(0.75),in:Circle())
                                                            .padding(10)
                                                    }
                                                }
                                                .overlay(alignment:.bottomLeading) {
                                                    if item.type == "movie", let ts = item.resumeTimestamp {
                                                        Text(ts)
                                                            .font(.system(size:19,weight:.semibold))
                                                            .monospacedDigit()
                                                            .padding(.horizontal,8)
                                                            .padding(.vertical,4)
                                                            .background(.black.opacity(0.78),in:RoundedRectangle(cornerRadius:6))
                                                            .padding(EdgeInsets(top:0,leading:8,bottom:12,trailing:8))
                                                    }
                                                }
                                                .overlay(alignment:.bottom) {
                                                    if let frac = item.watchProgressFraction {
                                                        GeometryReader { bar in
                                                            ZStack(alignment:.leading) {
                                                                Rectangle().fill(.white.opacity(0.28))
                                                                Rectangle().fill(.white).frame(width:bar.size.width * frac)
                                                            }
                                                        }
                                                        .frame(height:5)
                                                        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius:12,bottomTrailingRadius:12))
                                                    }
                                                }
                                            Text(item.title)
                                                .font(.system(size:27,weight:.medium))
                                                .lineLimit(1)
                                                .frame(width:posterWidth,height:titleHeight,alignment:.topLeading)
                                        }
                                        .frame(width:posterWidth,height:cardHeight,alignment:.topLeading)
                                    }
                                    .artworkButton()
                                    .focused(focused,equals:key)
                                    .onMoveCommand { dir in
                                        move(direction:dir,from:key,in:rows)
                                    }
                                }
                                Spacer(minLength:0)
                            }
                            .frame(width:usableWidth,height:cardHeight,alignment:.leading)
                            .offset(x:Layout.inset,y:row.cardsY)
                        }
                    }
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    .offset(y:-targetScrollY)
                    .animation(.easeOut(duration:0.24),value:activeIndex)
                }
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.topLeading)
            .clipped()
            .onAppear {
                if focused.wrappedValue == nil, let last = fallbackFocusKey, position(of:last,in:rows) != nil {
                    focused.wrappedValue = last
                }
            }
        }
        .ignoresSafeArea(edges:.bottom)
    }
}

private enum TopNavItem:Hashable { case watchlist, upcoming, tab(Shelf), settings }

private struct TVTopBar:View {
    @Binding var selection:Shelf
    var navFocus:FocusState<TopNavItem?>.Binding
    let onWatchlist:() -> Void
    let onUpcoming:() -> Void
    let onSettings:() -> Void
    @State private var hoverTask:Task<Void,Never>?
    @State private var didSetInitialFocus = false

    private var barHeight:CGFloat { 66 }

    var body:some View {
        ZStack {
            // Centered Liquid Glass tab pill.
            glassPill
            HStack(spacing:18) {
                HStack(spacing:4) {
                    tool(.watchlist,"AniList","list.bullet.rectangle",onWatchlist)
                    tool(.upcoming,"Upcoming","calendar",onUpcoming)
                }
                .padding(5)
                .glassChrome(in:Capsule())
                Spacer()
                HStack(spacing:4) {
                    tool(.settings,"Settings","gearshape",onSettings)
                }
                .padding(5)
                .glassChrome(in:Capsule())
            }
            .padding(.horizontal,Layout.inset)
        }
        .frame(maxWidth:.infinity)
        .frame(height:barHeight)
        .transaction { $0.animation = nil }
        .miruFocusSection()
        .onAppear {
            if !didSetInitialFocus {
                didSetInitialFocus = true
                navFocus.wrappedValue = .tab(selection)
            }
        }
        .onChange(of:navFocus.wrappedValue) { oldValue, newValue in
            hoverTask?.cancel()
            // When moving UP from content into the top bar, always land on the currently selected tab.
            if oldValue == nil, let newValue, newValue != .tab(selection) {
                navFocus.wrappedValue = .tab(selection)
                return
            }
            // Don't switch pages while rapidly swiping left/right across tabs toward Settings/Watchlist.
            // Pausing on a tab for 0.45s switches cleanly; pressing Select switches immediately.
            guard case .tab(let target) = newValue, target != selection else { return }
            hoverTask = Task {
                try? await Task.sleep(for:.milliseconds(450))
                guard !Task.isCancelled else { return }
                selection = target
            }
        }
        .onDisappear { hoverTask?.cancel() }
    }

    private func tool(_ key:TopNavItem,_ title:String,_ symbol:String,_ action:@escaping () -> Void,badge:Bool = false) -> some View {
        let focused = navFocus.wrappedValue == key
        return Button(action:action) {
            Image(systemName:symbol)
                .font(.system(size:26,weight:.semibold))
                .foregroundStyle(focused ? Color.black : Color.white)
                .frame(width:barHeight,height:barHeight - 10)
                .overlay(alignment:.topTrailing) {
                    if badge {
                        Circle()
                            .fill(Color.indigo)
                            .frame(width:11,height:11)
                            .padding(.top,8)
                            .padding(.trailing,12)
                    }
                }
                .background(focused ? Color.white : Color.clear,in:Capsule())
                .contentShape(Capsule())
        }
        .artworkButton()
        .focusEffectDisabled()
        .focused(navFocus,equals:key)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var glassPill:some View {
        let items = HStack(spacing:4) {
            ForEach(Shelf.allCases) { tab in
                let isFocused = navFocus.wrappedValue == .tab(tab)
                let isSelected = selection == tab
                Button {
                    hoverTask?.cancel()
                    selection = tab
                } label: {
                    Group {
                        if tab.iconOnly {
                            Image(systemName:tab.icon)
                                .symbolRenderingMode(.monochrome)
                                .symbolVariant(.none)
                                .font(.system(size:25,weight:.semibold))
                                .padding(.horizontal,20)
                        } else {
                            Text(tab.rawValue)
                            .font(.system(size:26,weight:.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal,24)
                        }
                    }
                    .foregroundStyle(isFocused ? Color.black : (isSelected ? Color.white : Color.white.opacity(0.75)))
                    .frame(height:barHeight - 10)
                    .background {
                        if isFocused {
                            Capsule().fill(Color.white)
                        } else if isSelected {
                            Capsule().fill(Color.white.opacity(0.18))
                        }
                    }
                    .contentShape(Capsule())
                }
                .artworkButton()
                .focusEffectDisabled()
                .focused(navFocus,equals:.tab(tab))
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(5)
        .animation(.easeOut(duration:0.12),value:navFocus.wrappedValue)

        if #available(tvOS 26,*) {
            GlassEffectContainer(spacing:0) {
                items.glassEffect(.regular,in:Capsule())
            }
        } else {
            items.background(.ultraThinMaterial,in:Capsule())
        }
    }
}

private extension View {
    @ViewBuilder func glassChrome<S:Shape>(in shape:S) -> some View {
        if #available(tvOS 26,*) {
            self.glassEffect(.regular.interactive(),in:shape)
        } else {
            self.background(.ultraThinMaterial,in:shape)
        }
    }
}

#endif

struct PlexView: View {
    let server: Server
    let token: String?
    let accounts: Accounts
    @State private var showingSettings = false
    @State private var showingAccounts = false
    @State private var showingWatchlist = false
    @State private var showingUpcoming = false
    @State private var searchItems:[Plex.Item] = []
    @State private var shelfRevision=0
    @State private var searchBusy = false
    @State private var searchError = false
    @State private var searchLoadedID:UUID?
    @State private var pendingOpenID:String?
    @State private var plex: Plex?
    @State private var availableSections: [Plex.Section] = []
    @State private var selection: Plex.LibrarySelection?
    private var sections: [Plex.Section] {
        (selection ?? Plex.LibrarySelection(server: server.id)).selected(availableSections)
    }
    @State private var favourites = Favourites()
    @State private var section:Shelf = .home
    private struct Destination:Hashable {
        let item:Plex.Item
        var playID:String? = nil
        static func == (lhs:Self,rhs:Self) -> Bool { lhs.item.id == rhs.item.id }
        func hash(into hasher:inout Hasher) { hasher.combine(item.id) }
    }
    @State private var path:[Destination] = []
    @State private var connectionID:UUID?
    @State private var loaded:Shelf?
    @State private var items: [Plex.Item] = []
    #if os(tvOS)
    @State private var keyboard=SearchKeyboard()
    #endif
    @State private var filter = ""
    @State private var error = ""
    @State private var busy = true
    @State private var reload = UUID()
    @State private var backgroundedAt: Date?
    @State private var silentRefreshTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    var visible:[Plex.Item] {
        items.libraryTitles(favourites:section == .favourites ? favourites.ids : nil)
    }
    private func baseItemID(from focusKey:String?) -> String? {
        guard let focusKey else { return nil }
        if focusKey.hasPrefix("a-") { return String(focusKey.dropFirst(2)) }
        return focusKey
    }
    private func select(_ item:Plex.Item) {
        lastID = item.id
        path.append(Destination(item:item))
    }

    @FocusState private var focused: String?
    #if os(tvOS)
    @FocusState private var topNavFocus:TopNavItem?
    #endif
    @State private var lastID: String?


    private var settingsButton:some View {
        Button { showingSettings = true } label: {
            Image(systemName:"gearshape")
                .font(.system(size:16,weight:.semibold))
                .frame(width:22,height:22)
        }
        .labelStyle(.iconOnly)
        .modifier(UtilityButtonStyle())
        .accessibilityLabel("Settings")
        #if os(macOS)
        .help("Settings")
        .popover(isPresented:$showingSettings,arrowEdge:.bottom) {
            settingsContent
        }
        #endif
    }

    var body: some View {
        NavigationStack(path:$path) {
            #if os(tvOS)
            ZStack(alignment:.top) {
                Group {
                    if section == .search || section == .home {
                        searchTab.id(section)
                    } else {
                        library.id(section)
                    }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)

                tvTopBar
                    .padding(.top,8)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
            .sheet(isPresented:$showingSettings) {
                settingsContent.presentationSizing(.fitted)
            }
            .sheet(isPresented:$showingWatchlist) {
                if let token {
                    AniListWatchlistView(token:token,onOpenTitle:{ query in
                        showingWatchlist = false
                        filter = query
                        section = .search
                    }) { showingWatchlist = false }
                    .presentationSizing(.fitted)
                } else {
                    VStack(alignment:.leading,spacing:24) {
                        HStack {
                            Text("AniList").font(Layout.sheetTitle)
                            Spacer()
                            DoneButton { showingWatchlist = false }
                        }
                        .miruFocusSection()
                        ContentUnavailableView("Connect AniList",systemImage:"person.crop.circle",
                            description:Text("Open Settings → Accounts to link your AniList account."))
                    }
                    .padding(44)
                    .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
                    .onExitCommand { showingWatchlist = false }
                    .presentationSizing(.fitted)
                }
            }
            .onChange(of:section) { _,_ in
                lastID = nil
                focused = nil
            }
            .navigationDestination(for:Destination.self) { destination in
                if let plex {
                    WatchView(plex:plex,title:destination.item,machine:server.id,token:token,playID:destination.playID,openRelated:{ item in
                        path.append(Destination(item:item))
                    }) {
                        if !path.isEmpty { path.removeLast() }
                    }
                    .tint(.indigo)
                }
            }
            #else
            TabView(selection:$section) {
                ForEach(Shelf.allCases) { tab in
                    Tab(value:tab) {
                        if tab == .search || tab == .home {
                            if section == tab { searchTab.id(tab) }
                        } else if section == tab {
                            library.id(tab)
                        }
                    } label: {
                        if tab.iconOnly {
                            Image(systemName:tab.icon)
                                .symbolRenderingMode(.monochrome)
                                .symbolVariant(.none)
                                .accessibilityLabel(tab.rawValue)
                        } else {
                            Text(tab.rawValue)
                        }
                    }
                }
            }
            .tint(.white)
            .toolbar {
                ToolbarItemGroup(placement:.navigation) {
                    Button { showingWatchlist.toggle() } label: {
                        Label("AniList",systemImage:"list.bullet.rectangle")
                    }
                    .help("AniList")
                    .disabled(token == nil)
                    Button("Upcoming",systemImage:"calendar") { showingUpcoming = true }.help("Upcoming")
                }
                ToolbarItemGroup(placement:.primaryAction) {
                    settingsButton
                }
            }
            .sheet(isPresented:$showingWatchlist) {
                if let token {
                    AniListWatchlistView(token:token,onOpenTitle:{ query in
                        showingWatchlist = false
                        filter = query
                        section = .search
                    }) { showingWatchlist = false }
                    .presentationSizing(.fitted)
                }
            }
            .onChange(of:section) { _,_ in
                lastID = nil
                focused = nil
            }
            .navigationDestination(for:Destination.self) { destination in
                if let plex {
                    WatchView(plex:plex,title:destination.item,machine:server.id,token:token,playID:destination.playID,openRelated:{ item in
                        path.append(Destination(item:item))
                    }) {
                        if !path.isEmpty { path.removeLast() }
                    }
                    .navigationBarBackButtonHidden()
                }
            }
            #endif
        }
        .sheet(isPresented:$showingUpcoming) {
            if let token {
                AniListWatchlistView(token:token,onOpenTitle:{ title in
                    showingUpcoming = false
                    filter = title
                    section = .search
                },onClose:{ showingUpcoming = false },upcomingOnly:true)
                .presentationSizing(.fitted)
            } else {
                VStack(alignment:.trailing,spacing:20) {
                    DoneButton { showingUpcoming = false }
                    ContentUnavailableView("Connect AniList",systemImage:"calendar",
                        description:Text("Link AniList in Settings → Accounts to see planned titles and broadcasts."))
                }.padding(36).frame(width:Layout.sheetWidth,height:Layout.sheetHeight)
            }
        }
        .environment(favourites)
        .onChange(of: MiruSync.shared.revision) { _, _ in selection = nil; reload = UUID() }
        .task(id:reload) {
            busy = true
            connectionID = nil
            searchLoadedID = nil
            searchItems = []
            error = ""
            do {
                let (connection,list) = try await server.connect()
                try Task.checkCancellation()
                let plexWasUnset = plex == nil
                plex = connection
                availableSections = list
                let rawStored = UserDefaults.standard.string(forKey:"library." + server.id) ?? ""
                let stored = rawStored == "Favourites" ? "Favorites" : (rawStored == "Watching" ? "Television" : rawStored)
                let old = sections.first { $0.id == stored }?.category
                if plexWasUnset {
                    let prefStart = AppDefaults.startupTab
                    if prefStart != "last", let preferred = Shelf(rawValue:prefStart), preferred != .search {
                        section = preferred
                    } else {
                        let candidate = Shelf(rawValue:old ?? stored)
                        if let candidate, candidate != .search {
                            section = candidate
                        } else {
                            section = sections.contains{$0.category == "Television"} ? .television : Shelf(rawValue:sections.first?.category ?? "") ?? .television
                        }
                    }
                }
                connectionID = reload
            } catch { if !Task.isCancelled { self.error = error.localizedDescription; busy = false } }
        }
        .task(id:connectionID == reload && section != .search && section != .home ? section.rawValue + reload.uuidString : "") {
            if connectionID == reload && section != .search && section != .home { await load() }
        }
        .task(id:connectionID == reload && (section == .search || section == .home) ? reload.uuidString : "") {
            if connectionID == reload && (section == .search || section == .home) && searchLoadedID != reload {
                await loadSearch()
            }
        }
        .task(id: reload.uuidString + (token ?? "")) {
            favourites.restore(server:server.id,token:token)
            await favourites.syncFromAniList(token:token,library:[])
            guard !Task.isCancelled else { return }
            // Read the current shelves after the request, even if Plex connected mid-sync.
            favourites.reconcile(library:searchItems.isEmpty ? items : searchItems)
        }
        .onChange(of:section) { _,target in
            if target == .home { UserDefaults.standard.set("Home",forKey:"library." + server.id) }
        }
        .onChange(of:path.count) { oldCount, newCount in
            if oldCount > 0 && newCount == 0 {
                silentRefresh()
            }
        }
        .onChange(of:scenePhase) { _, phase in
            switch phase {
            case .background:
                backgroundedAt = Date()
            case .active:
                if let left = backgroundedAt, Date().timeIntervalSince(left) >= 120 {
                    silentRefresh()
                }
                backgroundedAt = nil
            default:
                break
            }
        }
        .onDisappear { silentRefreshTask?.cancel() }
        .onOpenURL(perform:handleOpenURL)
        .task(id:"\(pendingOpenID ?? "")-\(connectionID == reload)") {
            guard let targetID = pendingOpenID, connectionID == reload, let plex else { return }
            pendingOpenID = nil
            dismissAllSheets()
            if let existing = (searchItems + items).first(where:{ $0.id == targetID }) {
                path = [Destination(item:existing)]
                return
            }
            if let fetched = try? await plex.details(id:targetID), !Task.isCancelled {
                path = [Destination(item:fetched)]
            }
        }
    }

    private func dismissAllSheets() {
        showingSettings = false
        showingWatchlist = false
        showingUpcoming = false
    }

    private func handleOpenURL(_ url:URL) {
        guard url.scheme?.lowercased() == "miru",
              url.host?.lowercased() == "open",
              let id = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{ $0.name == "id" })?.value,
              !id.isEmpty else { return }
        pendingOpenID = id
    }

    #if os(tvOS)
    private var tvTopBar:some View {
        TVTopBar(
            selection:$section,
            navFocus:$topNavFocus,
            onWatchlist:{ showingWatchlist = true },
            onUpcoming:{ showingUpcoming = true },
            onSettings:{ showingSettings = true }
        )
    }
    #endif

    private var settingsContent:some View {
        SettingsSheet(
            serverName:server.name,
            accounts:accounts,
            plex:plex,
            sections:sections,
            available:availableSections,
            libraries:Binding(get:{ selection ?? Plex.LibrarySelection(server:server.id) },set:{
                selection = $0
                $0.save(server:server.id)
                reload = UUID()
            }),
            libraryItems:searchItems.isEmpty ? items : searchItems,
            onRefresh:{
                showingSettings = false
                reload = UUID()
            },
            onClose:{ showingSettings = false }
        )
    }

    @ViewBuilder private var searchTab:some View {
        if let plex,connectionID==reload {
            let content = DiscoveryView(token:token,plex:plex,machine:server.id,libraryItems:searchItems,sections:sections,
                home:section == .home,term:$filter,revision:shelfRevision,libraryReady:searchLoadedID==reload,libraryError:searchError,retryLibrary:{ reload=UUID() },
                openLocal:{ item,episode in
                    path.append(Destination(item:item,playID:episode))
                },close:{ section = .home })
                .id(reload)
            #if os(tvOS)
            if section == .search {
                TVLiveSearch(input:$filter,keyboard:keyboard,
                    revision:"\(shelfRevision)-\(searchLoadedID==reload)-\(searchItems.count)-\(searchError)-\(token != nil)",
                    results:content.environment(keyboard).environment(favourites).preferredColorScheme(.dark))
                    .id(reload)
                    .padding(.top,Layout.heroTop)
                    .ignoresSafeArea(.container,edges:[.horizontal,.bottom])
            } else { content }
            #else
            content
            #endif
        } else if !error.isEmpty {
            ContentUnavailableView {
                Label("Plex unavailable",systemImage:"wifi.exclamationmark")
            } description: { Text(error) } actions: {
                Button("Retry") { reload=UUID() }.miruActions()
            }
        } else { ProgressView("Connecting to Plex…") }
    }

    private func fetchItems(for target:Shelf, using plex:Plex) async throws -> [Plex.Item] {
        var result:[Plex.Item] = []
        var seen = Set<String>()
        let sources = sections.filter {
            target == .favourites || $0.category == target.rawValue
        }
        for library in sources {
            let batch = try await plex.items(in:library)
            try Task.checkCancellation()
            result += batch.filter { seen.insert($0.id).inserted }
        }
        return result
    }

    private func fetchAllSearchItems(using plex:Plex) async throws -> [Plex.Item] {
        var result:[Plex.Item] = []
        var seen = Set<String>()
        for source in sections {
            let batch = try await plex.items(in:source)
            try Task.checkCancellation()
            result += batch.filter { seen.insert($0.id).inserted }
        }
        return result
    }

    private func silentRefresh() {
        guard let plex, connectionID == reload else { return }
        silentRefreshTask?.cancel()
        let currentReload = reload
        if section == .home || section == .search {
            guard searchLoadedID == currentReload, !searchBusy else { return }
            silentRefreshTask = Task {
                guard let result = try? await fetchAllSearchItems(using:plex),
                      !Task.isCancelled, currentReload == reload else { return }
                searchItems = result
                favourites.reconcile(library:result)
                shelfRevision+=1
            }
            return
        }
        let target = section
        guard loaded == target, !busy else { return }
        silentRefreshTask = Task {
            if let result = try? await fetchItems(for:target,using:plex),
               !Task.isCancelled, currentReload == reload, target == section {
                items = result
                favourites.reconcile(library:result)
            }
        }
    }

    private func loadSearch() async {
        guard let plex else { return }
        silentRefreshTask?.cancel()
        searchBusy = true
        searchError = false
        let currentReload = reload
        do {
            let result = try await fetchAllSearchItems(using:plex)
            guard !Task.isCancelled, currentReload == reload else { return }
            searchItems = result
            favourites.reconcile(library:result)
            searchLoadedID = currentReload
        } catch {
            if Task.isCancelled { return }
            searchError = true
        }
        searchBusy = false
    }

    private var library: some View {
        Group {
            if busy || (loaded != section && error.isEmpty) { ProgressView("Loading Plex…").frame(maxWidth:.infinity,maxHeight:.infinity) }
            else if !error.isEmpty {
                ContentUnavailableView("Library unavailable",systemImage:"server.rack",description:Text(error))
            } else if visible.isEmpty {
                if section == .favourites {
                    if favourites.syncing {
                        ProgressView("Loading AniList favorites…")
                    } else if let problem = favourites.syncError {
                        ContentUnavailableView("Favorites unavailable", systemImage:"heart", description:Text(problem))
                    } else if favourites.hasRemoteFavorites {
                        ContentUnavailableView("No Plex matches",systemImage:"heart",description:Text("None of your AniList favorites matched this Plex library."))
                    } else {
                        ContentUnavailableView("No favorites yet",systemImage:"heart",description:Text("Select the heart on a show or film to save it here."))
                    }
                } else {
                    ContentUnavailableView("No " + section.rawValue.lowercased() + " found",systemImage:section.icon,
                        description:Text("Choose your libraries in Settings under Plex Libraries."))
                }
            }
            else if let plex {
                let titles = visible
                let activeID = baseItemID(from:focused ?? lastID)
                let featured = titles.first { $0.id == activeID } ?? titles[0]
                let canvas = Color(red:0.04,green:0.04,blue:0.065)
                ZStack(alignment:.top) {
                    canvas.ignoresSafeArea()
                    // Full-bleed edge-to-edge backdrop ignoring all safe areas so there is no gap on the sides.
                    GeometryReader { full in
                        FeatureBackdrop(plex:plex,item:featured,canvas:canvas)
                            .frame(width:full.size.width,height:max(Layout.tv ? 490 : 300,full.size.height * (Layout.tv ? 0.50 : 0.44)))
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    // Pinned hero copy stays visible while posters slide cleanly underneath.
                    VStack(alignment:.leading,spacing:0) {
                        FeatureHero(plex:plex,item:featured)
                            .padding(.top,Layout.heroTop)
                            .padding(.horizontal,Layout.tv ? Layout.inset : 32)
                            .padding(.bottom,Layout.heroGap)
                        #if os(tvOS)
                        TVLibraryShelf(
                            plex:plex,
                            all:titles,
                            favourites:favourites,
                            fallbackFocusKey:lastID,
                            focused:$focused,
                            onSelect:select,
                            onMoveUpToTopBar:{ topNavFocus = .tab(section) }
                        )
                        .onChange(of:focused) { _, id in
                            if let id { lastID = id }
                        }
                        #else
                        ScrollViewReader { reader in
                            ScrollView {
                                VStack(alignment:.leading,spacing:20) {
                                    LazyVGrid(columns:Layout.posterColumns,spacing:24) {
                                        ForEach(titles) { item in
                                            let key = "a-" + item.id
                                            Button { select(item) } label: {
                                                VStack(alignment:.leading,spacing:10) {
                                                    Poster(plex:plex,item:item)
                                                        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(focused == key ? Color.white : .clear,lineWidth:4))
                                                        .overlay(alignment:.topTrailing) {
                                                            if favourites.ids.contains(item.id) {
                                                                Image(systemName:"heart.fill").foregroundStyle(.pink).padding(8).background(.black.opacity(0.75),in:Circle()).padding(10)
                                                            }
                                                        }
                                                        .overlay(alignment:.bottom) {
                                                            if let frac = item.watchProgressFraction {
                                                                GeometryReader { bar in
                                                                    ZStack(alignment:.leading) {
                                                                        Rectangle().fill(.white.opacity(0.28))
                                                                        Rectangle().fill(.white).frame(width:bar.size.width * frac)
                                                                    }
                                                                }
                                                                .frame(height:4)
                                                                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius:12,bottomTrailingRadius:12))
                                                            }
                                                        }
                                                    Text(item.title).font(.title3.bold()).lineLimit(2)
                                                }.scaleEffect(focused == key ? 1.035 : 1)
                                            }
                                            .buttonStyle(.plain).focusable().focused($focused,equals:key)
                                            .focusEffectDisabled().id(key)
                                            .onKeyPress(.return) { select(item); return .handled }
                                            .onHover { if $0 { lastID = key } }
                                        }
                                    }
                                    .padding(.horizontal,32)
                                    .padding(.bottom,20)
                                    .miruFocusSection()
                                }
                                .padding(.top,0)
                            }
                            .contentMargins(.top,0,for:.scrollContent)
                            .scrollClipDisabled(false)
                            .clipped()
                            .onAppear {
                                let id = "a-" + featured.id
                                reader.scrollTo(id,anchor:.top)
                                focused = id
                            }
                            .onChange(of:focused) { _, id in
                                lastID = id
                            }
                            .task(id:focused) {
                                guard let id = focused else { return }
                                lastID = id
                                withAnimation(.easeOut(duration:0.18)) {
                                    reader.scrollTo(id,anchor:.top)
                                }
                            }
                        }
                        #endif
                    }
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    func load() async {
        guard let plex else { return }
        silentRefreshTask?.cancel()
        busy = true
        error = ""
        let target = section
        UserDefaults.standard.set(target.rawValue,forKey:"library." + server.id)
        do {
            let result = try await fetchItems(for:target,using:plex)
            guard !Task.isCancelled, target == section else { return }
            items = result
            favourites.reconcile(library:result)
        } catch {
            if Task.isCancelled { return }
            self.error = "Couldn’t read this library. Use Refresh library in Settings or choose another library."
        }
        loaded = target
        busy = false
    }
}

struct Poster: View {
    let plex: Plex
    let item: Plex.Item
    @State private var image: PlatformImage?
    var body: some View {
        Color.indigo.opacity(0.2).aspectRatio(2.0/3,contentMode:.fit)
            .overlay {
                if let image { Image(platformImage:image).resizable().scaledToFill() }
                else { Image(systemName:"film").font(.largeTitle).foregroundStyle(.secondary) }
            }.clipShape(RoundedRectangle(cornerRadius:12))
            .task(id:item.thumb ?? item.id) {
                guard let thumb = item.thumb else { image = nil; return }
                if let cached = plex.cachedPoster(thumb), let loaded = PlatformImage(data:cached) {
                    image = loaded
                    return
                }
                image = nil
                if let data = try? await plex.poster(thumb), !Task.isCancelled {
                    image = PlatformImage(data:data)
                }
            }
    }
}

struct FeatureBackdrop:View {
    let plex:Plex
    let item:Plex.Item
    let canvas:Color
    @State private var image:PlatformImage?

    var body:some View {
        ZStack {
            canvas
            if let image {
                GeometryReader { geo in
                    Image(platformImage:image)
                        .resizable()
                        .scaledToFill()
                        .frame(width:geo.size.width,height:geo.size.height,alignment:.top)
                        .clipped()
                }
                .opacity(0.88)
                .transition(.opacity)
            }
            // Subtle top scrim so the floating TabView and Settings button stay crisp over bright art.
            LinearGradient(
                stops:[
                    .init(color:canvas.opacity(0.68),location:0.0),
                    .init(color:canvas.opacity(0.28),location:0.18),
                    .init(color:.clear,location:0.38)
                ],
                startPoint:.top,
                endPoint:.bottom
            )
            // Wide horizontal scrim for logo and synopsis legibility.
            LinearGradient(
                stops:[
                    .init(color:canvas.opacity(0.92),location:0.0),
                    .init(color:canvas.opacity(0.62),location:0.34),
                    .init(color:canvas.opacity(0.18),location:0.62),
                    .init(color:.clear,location:0.86)
                ],
                startPoint:.leading,
                endPoint:.trailing
            )
            // Keep the discovery backdrop restrained so the viewing page still feels dramatic.
            LinearGradient(
                stops:[
                    .init(color:.clear,location:0.0),
                    .init(color:.clear,location:0.25),
                    .init(color:canvas.opacity(0.45),location:0.55),
                    .init(color:canvas.opacity(0.85),location:0.80),
                    .init(color:canvas,location:1.0)
                ],
                startPoint:.top,
                endPoint:.bottom
            )
        }
        .animation(.easeOut(duration:0.35),value:image)
        .task(id:"\(item.id)-\(item.art ?? "")") {
            if let path = item.art, let cached = plex.cachedPoster(path,wide:true), let loaded = PlatformImage(data:cached) {
                image = loaded
                return
            }
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            if let path = item.art, let data = try? await plex.poster(path,wide:true), !Task.isCancelled,
               let loaded = PlatformImage(data:data) {
                image = loaded
            } else if !Task.isCancelled, item.art == nil {
                image = nil
            }
        }
    }
}

struct FeatureHero:View {
    let plex:Plex
    let item:Plex.Item
    @State private var logo:PlatformImage?
    @State private var logoItemID:String?

    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 10 : 8) {
            Spacer(minLength:0)
            Text([item.type == "show" ? "SERIES" : "MOVIE",item.year.map(String.init)].compactMap{$0}.joined(separator:"   •   "))
                .font(Layout.tv ? .system(size:21,weight:.semibold) : .subheadline.weight(.semibold))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.78))
            Group {
                if logoItemID == item.id, let logo {
                    Image(platformImage:logo)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth:Layout.tv ? 600 : 380,maxHeight:Layout.tv ? 96 : 64,alignment:.bottomLeading)
                        .shadow(color:.black.opacity(0.7),radius:12)
                        .accessibilityLabel(item.title)
                } else {
                    Text(item.title)
                        .font(.system(size:Layout.tv ? 50 : 34,weight:.bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .shadow(color:.black.opacity(0.65),radius:10)
                }
            }
            .frame(maxWidth:.infinity,minHeight:Layout.tv ? 96 : 64,maxHeight:Layout.tv ? 96 : 64,alignment:.bottomLeading)
            Text(item.summary ?? "")
                .font(Layout.tv ? .system(size:26) : .body)
                .lineSpacing(3)
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(3,reservesSpace:true)
                .fixedSize(horizontal:false,vertical:true)
                .shadow(color:.black.opacity(0.55),radius:6)
        }
        .frame(maxWidth:Layout.tv ? 940 : 620,alignment:.bottomLeading)
        .frame(height:Layout.tv ? 290 : 196,alignment:.bottomLeading)
        .fixedSize(horizontal:false,vertical:true)
        .task(id:"\(item.id)-\(item.clearLogo ?? "")") {
            let cachedMeta = ImageCache.shared.cachedLogoPath(for:item.id)
            if let immediatePath = item.clearLogo ?? (cachedMeta.found ? cachedMeta.value : nil),
               let cachedData = plex.cachedArtworkPreview(immediatePath,wide:true),
               let loaded = PlatformImage(data:cachedData) {
                logo = loaded
                logoItemID = item.id
                return
            }
            if cachedMeta.found && cachedMeta.value == nil && item.clearLogo == nil {
                logo = nil
                logoItemID = nil
                return
            }
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            let logoPath:String?
            if let existing = item.clearLogo {
                logoPath = existing
                ImageCache.shared.storeLogoPath(existing,for:item.id)
            } else if cachedMeta.found {
                logoPath = cachedMeta.value
            } else {
                logoPath = (try? await plex.details(item))?.clearLogo
                ImageCache.shared.storeLogoPath(logoPath,for:item.id)
            }
            if !Task.isCancelled, let logoPath, let data = try? await plex.artworkPreview(logoPath,wide:true),
               !Task.isCancelled, let loaded = PlatformImage(data:data) {
                logo = loaded
                logoItemID = item.id
            } else if !Task.isCancelled {
                logo = nil
                logoItemID = nil
            }
        }
    }
}

private struct SettingsSheet:View {
    let serverName:String
    let accounts:Accounts
    let plex:Plex?
    let sections:[Plex.Section]
    let available:[Plex.Section]
    @Binding var libraries:Plex.LibrarySelection
    let libraryItems:[Plex.Item]
    let onRefresh:() -> Void
    let onClose:() -> Void

    private enum Page:String,CaseIterable,Identifiable {
        case accounts = "Connections"
        case playback = "Playback"
        case quality = "Streaming Quality"
        case sources = "Plex Libraries"
        case browsing = "Library"
        case topShelf = "Top Shelf"
        var id:String { rawValue }
        var icon:String {
            switch self {
            case .accounts: "person.crop.circle"
            case .playback: "play.circle"
            case .quality: "network"
            case .sources: "server.rack"
            case .browsing: "rectangle.stack"
            case .topShelf: "photo.on.rectangle.angled"
            }
        }
    }
    @State private var page:Page?
    @State private var clearedCache = false
    @State private var cacheSize = ""
    @AppStorage(AppDefaults.audioKey) private var audioLang = "auto"
    @AppStorage(AppDefaults.subtitleKey) private var subtitleLang = "auto"
    @AppStorage(AppDefaults.autoPlayNextKey) private var autoPlayNext = true
    @AppStorage(AppDefaults.themeMusicKey) private var themeMusic = true
    @AppStorage(AppDefaults.autoAniListKey) private var autoAniList = true
    @AppStorage(AppDefaults.missingEpisodesKey) private var showMissing = true
    @AppStorage(AppDefaults.startupTabKey) private var startupTab = "Home"
    @AppStorage(AppDefaults.localQualityKey) private var localQuality = StreamingQuality.standard.rawValue
    @AppStorage(AppDefaults.remoteQualityKey) private var remoteQuality = StreamingQuality.balanced.rawValue

    var body:some View {
        Group {
            #if os(tvOS)
            tvSettings
            #else
            macSettings
            #endif
        }
        .task {
            cacheSize = await Task.detached(priority:.utility) {
                ImageCache.shared.formattedDiskUsage()
            }.value
        }
    }

    #if os(tvOS)
    @FocusState private var rowFocus:String?
    @State private var restoreRow:String?

    private func row(_ name:String, icon:String, value:String = "", accessory:String = "chevron.right", action:@escaping () -> Void) -> some View {
        let active = rowFocus == name
        return Button(action:action) {
            HStack(spacing:20) {
                Image(systemName:icon).frame(width:40)
                Text(name).fontWeight(.medium)
                Spacer(minLength:12)
                if !value.isEmpty {
                    Text(value).foregroundStyle(active ? Color.black.opacity(0.78) : Color.white.opacity(0.72))
                }
                if !accessory.isEmpty {
                    Image(systemName:accessory).font(.system(size:23,weight:.semibold))
                }
            }
            .font(.system(size:29))
            .lineLimit(1).minimumScaleFactor(0.82)
            .padding(.horizontal,26)
            .frame(height:page == nil ? 68 : 84)
            .foregroundStyle(active ? Color.black : Color.white)
            .background(active ? Color.white : Color.white.opacity(0.09),in:RoundedRectangle(cornerRadius:16))
            .contentShape(Rectangle())
        }
        .artworkButton()
        .focused($rowFocus,equals:name)
    }

    private func toggleRow(_ name:String, icon:String, setting:Binding<Bool>) -> some View {
        row(name,icon:icon,value:setting.wrappedValue ? "On" : "Off",accessory:setting.wrappedValue ? "checkmark.circle.fill" : "circle") {
            setting.wrappedValue.toggle()
        }
    }

    private func choiceRow(_ name:String, icon:String, setting:Binding<String>, choices:[(String,String)]) -> some View {
        let value = choices.first { $0.0 == setting.wrappedValue }?.1 ?? "Default"
        return row(name,icon:icon,value:value,accessory:"chevron.up.chevron.down") {
            choice = SettingChoice(title:name,setting:setting,items:choices)
        }
    }

    private struct SettingChoice:Identifiable {
        let title:String
        let setting:Binding<String>
        let items:[(String,String)]
        var id:String { title }
    }
    @State private var choice:SettingChoice?

    private var tvSettings:some View {
        VStack(alignment:.leading,spacing:22) {
            HStack(spacing:18) {
                if page != nil {
                    Button("Back",systemImage:"chevron.left",action:back)
                        .labelStyle(.iconOnly).miruActions()
                }
                Text(page?.rawValue ?? "Settings").font(Layout.sheetTitle)
                Spacer()
                DoneButton(action:onClose)
            }.focusSection()

            if page == .accounts {
                AccountFields(model:accounts)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.top,10)
                    .miruActions()
                    .focusSection()
            } else if page == .topShelf {
                TopShelfSettingsView(plex:plex,sections:sections,preloadedItems:libraryItems,onBack:back)
                    .focusSection()
            } else {
                VStack(spacing:14) {
                    switch page {
                    case .none:
                        ForEach(Page.allCases) { destination in
                            row(destination.rawValue,icon:destination.icon,value:destination == .accounts ? serverName : "") {
                                restoreRow = destination.rawValue
                                page = destination
                            }
                        }
                        row("Refresh library",icon:"arrow.clockwise",accessory:"",action:onRefresh)
                    case .playback:
                        choiceRow("Audio",icon:"speaker.wave.2",setting:$audioLang,choices:[("auto","Server default"),("jpn","Japanese"),("eng","English")])
                        choiceRow("Subtitles",icon:"captions.bubble",setting:$subtitleLang,choices:[("auto","Server default"),("off","Off"),("eng","English")])
                        toggleRow("Play next episode",icon:"forward.end",setting:$autoPlayNext)
                        toggleRow("Update AniList progress",icon:"checkmark.rectangle",setting:$autoAniList)
                    case .quality:
                        let limits = StreamingQuality.allCases.map { ($0.rawValue,$0.label) }
                        choiceRow("Home network",icon:"house",setting:$localQuality,choices:limits)
                        choiceRow("Remote or relay",icon:"network",setting:$remoteQuality,choices:limits)
                    case .sources:
                        choiceRow("TV",icon:"tv",setting:$libraries.tv,choices:Plex.LibrarySelection.choices(available,type:"show",current:libraries.tv))
                        choiceRow("Movies",icon:"film",setting:$libraries.movies,choices:Plex.LibrarySelection.choices(available,type:"movie",current:libraries.movies))
                    case .browsing:
                        choiceRow("Open on launch",icon:"rectangle.on.rectangle",setting:$startupTab,choices:[("Home","Home"),("last","Last used"),("Favorites","Favorites"),("Television","Television"),("Movies","Movies")])
                        toggleRow("Missing and upcoming episodes",icon:"calendar",setting:$showMissing)
                        toggleRow("Play theme music",icon:"music.note",setting:$themeMusic)
                        row("Clear image cache",icon:clearedCache ? "checkmark" : "trash",value:cacheSize,accessory:"") {
                            ImageCache.shared.clearAllImages()
                            clearedCache = true
                            cacheSize = "Empty"
                        }
                    case .accounts, .topShelf: EmptyView()
                    }
                }.focusSection()
                if page == .sources {
                    hint("Automatic prefers Anime libraries for each type. Otherwise, it includes all libraries of that type on this server.")
                } else if page == .quality {
                    hint("These limits apply when Plex converts video. Direct Play uses the original file.")
                } else if rowFocus == "Update AniList progress" {
                    hint("Updates Watching and Rewatching entries when you finish an episode.")
                } else if rowFocus == "Clear image cache" {
                    hint("Miru keeps up to 250 MB of artwork on this device.")
                }
            }
            Spacer(minLength:0)
            if page == nil {
                HStack {
                    Image("JDSignature")
                        .resizable().scaledToFit().frame(width: 320)
                        .offset(x: -58)
                        .frame(width: 220, height: 38, alignment: .leading)
                        .accessibilityLabel("Jason Dalgleish")
                    Spacer()
                    Text("Miru - Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.7")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .miruSheetFrame()
        .task(id:page) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            switch page {
            case .none: rowFocus = restoreRow ?? Page.accounts.rawValue
            case .playback: rowFocus = "Audio"
            case .quality: rowFocus = "Home network"
            case .sources: rowFocus = "TV"
            case .browsing: rowFocus = "Open on launch"
            case .accounts, .topShelf: break
            }
        }
        .confirmationDialog(choice?.title ?? "",isPresented:Binding(get:{choice != nil},set:{ if !$0 { choice = nil } }),titleVisibility:.visible,presenting:choice) { current in
            ForEach(current.items.indices,id:\.self) { index in
                let item = current.items[index]
                Button((item.0 == current.setting.wrappedValue ? "✓  " : "") + item.1) {
                    current.setting.wrappedValue = item.0
                }
            }
            Button("Cancel",role:.cancel) {}
        }
        .onExitCommand { if page != .topShelf { back() } }
        .onDisappear { accounts.cancelAni() }
    }

    private func hint(_ message:String) -> some View {
        Text(message).font(.system(size:24)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    #endif

    #if os(macOS)
    private var macSettings:some View {
        VStack(spacing:12) {
            HStack {
                if page != nil {
                    Button("Back",systemImage:"chevron.left",action:back)
                        .labelStyle(.iconOnly)
                }
                Text(page?.rawValue ?? "Settings").font(Layout.sheetTitle)
                Spacer()
                DoneButton(action:onClose)
            }
            .miruFocusSection()
            .padding(.horizontal,22)
            .padding(.top,18)

            if page == .accounts {
                ScrollView {
                    AccountFields(model:accounts)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(24)
                }
            } else if page == .topShelf {
                TopShelfSettingsView(plex:plex,sections:sections,preloadedItems:libraryItems,onBack:back)
            } else {
                Form {
                    switch page {
                    case .none: overview
                    case .playback: playback
                    case .quality: quality
                    case .sources: EmptyView()
                    case .browsing: browsing
                    case .accounts, .topShelf: EmptyView()
                    }
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
                .id(page)
            }
        }
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight)
        .buttonStyle(.automatic)
        .tint(nil)
    }
    #endif

    private func back() {
        if page == nil { onClose(); return }
        if page == .accounts { accounts.cancelAni() }
        page = nil
    }

    #if os(macOS)
    @ViewBuilder private var overview:some View {
        Section {
            ForEach(Page.allCases) { destination in
                Button {
                    page = destination
                } label: {
                    HStack {
                        Label(destination.rawValue,systemImage:destination.icon)
                        Spacer()
                        if destination == .accounts {
                            Text(serverName).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        Section {
            Button("Refresh library",systemImage:"arrow.clockwise",action:onRefresh)
        }
    }

    @ViewBuilder private var playback:some View {
        Section("Languages") {
            Picker("Audio",selection:$audioLang) {
                Text("Server default").tag("auto")
                Text("Japanese").tag("jpn")
                Text("English").tag("eng")
            }
            Picker("Subtitles",selection:$subtitleLang) {
                Text("Server default").tag("auto")
                Text("Off").tag("off")
                Text("English").tag("eng")
            }
        }
        Section {
            Toggle("Play next episode",isOn:$autoPlayNext)
        }
        Section {
            Toggle("Update AniList progress",isOn:$autoAniList)
        } footer: {
            Text("Updates Watching and Rewatching entries when you finish an episode.")
        }
    }

    private var quality:some View {
        Section {
            Picker("Home network",selection:$localQuality) {
                ForEach(StreamingQuality.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Remote or relay",selection:$remoteQuality) {
                ForEach(StreamingQuality.allCases) { Text($0.label).tag($0.rawValue) }
            }
        } footer: {
            Text("These limits apply when Plex converts a video. Direct Play uses the original file.")
        }
    }

    @ViewBuilder private var browsing:some View {
        Section {
            Picker("Open on launch",selection:$startupTab) {
                Text("Last used").tag("last")
                ForEach([Shelf.favourites,.home,.television,.movies]) { Text($0.rawValue).tag($0.rawValue) }
            }
            Toggle("Show missing and upcoming episodes",isOn:$showMissing)
            Toggle("Play theme music",isOn:$themeMusic)
        }
        Section {
            Button {
                ImageCache.shared.clearAllImages()
                clearedCache = true
                cacheSize = "Empty"
            } label: {
                HStack {
                    Label(clearedCache ? "Image cache cleared" : "Clear image cache",
                          systemImage:clearedCache ? "checkmark" : "trash")
                    Spacer()
                    Text(cacheSize).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Miru keeps up to 250 MB of artwork on this device.")
        }
    }
    #endif
}

struct LibraryBadge:View {
    var body:some View {
        Image(systemName:"books.vertical.fill")
            .font(.system(size:Layout.tv ? 23 : 14,weight:.semibold))
            .foregroundStyle(.white)
            .padding(Layout.tv ? 9 : 6)
            .background(.black.opacity(0.78),in:Circle())
            .padding(Layout.tv ? 10 : 6)
            .accessibilityLabel("In Plex library")
    }
}

struct PlexPosterCard:View {
    let plex:Plex
    let pick:HomePick
    var highlight:((HomePick)->Void)? = nil
    var progressLabel:String? = nil
    var compact=false
    var showLibraryBadge=false
    let open:()->Void
    @FocusState private var focused:Bool

    func label(focused:Bool)->some View {
        VStack(alignment:.leading,spacing:8) {
            Poster(plex:plex,item:pick.title)
                .overlay(alignment:.topTrailing) { if showLibraryBadge { LibraryBadge() } }
                .overlay(alignment:.bottomLeading) {
                    if let progressLabel {
                        Text(progressLabel).font(Layout.tv ? .system(size:19,weight:.semibold) : .caption)
                            .padding(.horizontal,8).padding(.vertical,4)
                            .background(.black.opacity(0.78),in:RoundedRectangle(cornerRadius:6)).padding(10)
                    }
                }
                .overlay(alignment:.bottom) {
                    if let fraction=pick.target.progressFraction,fraction>0 {
                        ProgressView(value:fraction).tint(.white).padding(10).background(.black.opacity(0.62))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(focused ? .white : .clear,lineWidth:4))
            Text(pick.title.title).font(.system(size:Layout.tv ? 27 : 15,weight:.medium))
                .lineLimit(compact ? 1 : 2,reservesSpace:true)
            Text(pick.episode?.episodeLabel ?? [pick.title.type=="movie" ? "Movie" : "TV",pick.title.year.map(String.init)].compactMap{$0}.joined(separator:" · "))
                .font(.system(size:Layout.tv ? 20 : 12)).foregroundStyle(.secondary).lineLimit(1)
        }.multilineTextAlignment(.leading)
    }

    var body:some View {
        Button(action:open) {
            label(focused:focused)
        }.artworkButton().focusEffectDisabled().focused($focused)
        .onChange(of:focused) { _,active in if active { highlight?(pick) } }
        #if os(macOS)
        .onHover { active in if active { highlight?(pick) } }
        #endif
    }
}

struct PlexRail:View {
    let title:String
    let plex:Plex
    let picks:[HomePick]
    var highlight:((HomePick)->Void)? = nil
    var posterWidth:CGFloat = Layout.tv ? 196 : 140
    var progress:[String:String]=[:]
    var showLibraryBadge=false
    let open:(Plex.Item,String?)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 14 : 10) {
            Text(title).font(Layout.sheetHeading)
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:Layout.gutter) {
                    ForEach(picks) { pick in
                        PlexPosterCard(plex:plex,pick:pick,highlight:highlight,progressLabel:progress[pick.id],compact:true,showLibraryBadge:showLibraryBadge) {
                            open(pick.title,pick.episode?.id)
                        }.frame(width:posterWidth)
                    }
                }.padding(.vertical,4)
            }.seriesRowViewport().frame(height:posterWidth*1.5+(Layout.tv ? 92 : 66),alignment:.top)
        }.miruFocusSection()
    }
}

#if os(tvOS)
// Keep the native search controller inside the tab, below the navigation bar.
// Measure the outer view, so changing the child's insets cannot feed back into layout.
private final class SearchViewportController:UIViewController {
    let search:UISearchContainerViewController

    init(_ controller:UISearchController) {
        search=UISearchContainerViewController(searchController:controller)
        super.init(nibName:nil,bundle:nil)
    }

    @available(*,unavailable)
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(search)
        search.view.translatesAutoresizingMaskIntoConstraints=false
        view.addSubview(search.view)
        // Keep the keyboard's overscan compensation constant across focus updates.
        let left=search.view.leftAnchor.constraint(equalTo:view.leftAnchor,constant:-72)
        let right=search.view.rightAnchor.constraint(equalTo:view.rightAnchor,constant:96)
        NSLayoutConstraint.activate([left,right,
            search.view.topAnchor.constraint(equalTo:view.topAnchor),
            search.view.bottomAnchor.constraint(equalTo:view.bottomAnchor)])
        search.didMove(toParent:self)
        for controller in [search as UIViewController,search.searchController] {
            controller.viewRespectsSystemMinimumLayoutMargins=false
            controller.view.preservesSuperviewLayoutMargins=false
            controller.view.directionalLayoutMargins = .zero
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let sides=view.safeAreaInsets
        search.additionalSafeAreaInsets=UIEdgeInsets(top:0,left:-(sides.left+72),bottom:-sides.bottom,right:-(sides.right+96))
    }
}

// Search has a fixed header above independent scrolling shelves. Never let
// UISearchController treat a nested poster rail as a full-screen scroll view.
private final class SearchResultsHost<Content:View>:UIHostingController<Content> {
    weak var keyboard:SearchKeyboard?

    override func shouldUpdateFocus(in context:UIFocusUpdateContext)->Bool {
        guard super.shouldUpdateFocus(in:context) else { return false }
        // UIKit can target a control inside this host (Up) or the keyboard
        // outside it (Left) before SwiftUI receives the same move command.
        if let previous=context.previouslyFocusedItem, contains(previous) {
            // Up is handled by the poster pane's move command. Focus
            // proposals may be evaluated repeatedly, so never step here.
            if context.focusHeading == .up, keyboard?.postersFocused == true { return false }
            if context.focusHeading == .left, let next=context.nextFocusedItem,
               !contains(next), keyboard?.consumeLeft() == true { return false }
        }
        return true
    }

    override func contentScrollView(for edge:NSDirectionalRectEdge)->UIScrollView? {
        nil
    }
}

@MainActor @Observable final class SearchKeyboard {
    @ObservationIgnored weak var bar:UISearchBar?
    @ObservationIgnored private var owner:UUID?
    @ObservationIgnored private var moveLeft:(()->Bool)?
    @ObservationIgnored private var consumedLeft=false
    var postersFocused:Bool { owner != nil }

    func attach(_ id:UUID,move:@escaping ()->Bool) {
        owner=id
        moveLeft=move
    }
    func detach(_ id:UUID) {
        guard owner==id else { return }
        owner=nil
        moveLeft=nil
        consumedLeft=false
    }

    // UIKit and SwiftUI may both see the same directional event. Only
    // hand off to the neighboring control at the cursor's actual boundary.
    func consumeLeft()->Bool {
        if consumedLeft { return true }
        guard moveLeft?() == true else { return false }
        consumedLeft=true
        DispatchQueue.main.async { [weak self] in self?.consumedLeft=false }
        return true
    }

    func focus() {
        guard let bar else { return }
        let system=UIFocusSystem.focusSystem(for:bar)
        system?.requestFocusUpdate(to:bar)
        system?.updateFocusIfNeeded()
    }
}

private struct TVLiveSearch<Results:View>:UIViewControllerRepresentable {
    @Binding var input:String
    let keyboard:SearchKeyboard
    let revision:String
    let results:Results

    @MainActor final class Coordinator:NSObject,UISearchResultsUpdating {
        var input:Binding<String>
        var revision:String
        weak var host:UIHostingController<Results>?
        init(_ input:Binding<String>,_ revision:String) {
            self.input=input
            self.revision=revision
        }
        func updateSearchResults(for searchController:UISearchController) {
            let text=searchController.searchBar.text ?? ""
            if input.wrappedValue != text { input.wrappedValue=text }
        }
    }

    func makeCoordinator()->Coordinator { Coordinator($input,revision) }

    func makeUIViewController(context:Context)->SearchViewportController {
        let host=SearchResultsHost(rootView:results)
        host.keyboard=keyboard
        host.viewRespectsSystemMinimumLayoutMargins=false
        host.view.directionalLayoutMargins = .zero
        host.view.backgroundColor = .clear
        context.coordinator.host=host
        let controller=UISearchController(searchResultsController:host)
        controller.obscuresBackgroundDuringPresentation=false
        controller.hidesNavigationBarDuringPresentation=false
        controller.searchBar.placeholder="Search Plex and AniList"
        controller.searchBar.text=input
        keyboard.bar=controller.searchBar
        controller.searchResultsUpdater=context.coordinator
        return SearchViewportController(controller)
    }

    func updateUIViewController(_ container:SearchViewportController,context:Context) {
        let coordinator=context.coordinator
        coordinator.input=$input
        let bar=container.search.searchController.searchBar
        if (bar.text ?? "") != input { bar.text=input }
        // Keep the results focus hierarchy stable while the keyboard changes the binding.
        if coordinator.revision != revision {
            coordinator.revision=revision
            coordinator.host?.rootView=results
        }
    }
}
#endif
