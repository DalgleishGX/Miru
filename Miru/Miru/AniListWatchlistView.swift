import SwiftUI

struct AniListWatchlistView:View {
    let token:String
    let onOpenTitle:(String) -> Void
    let onClose:() -> Void
    var upcomingOnly = false

    private enum Page:Hashable {
        case all, list(AniListStatus), calendar
        var name:String {
            switch self {
            case .all: "All titles"
            case .list(let status): status.label
            case .calendar: "Calendar"
            }
        }
        var icon:String {
            switch self {
            case .all: "rectangle.stack"
            case .list(.current): "play.circle"
            case .list(.repeating): "repeat"
            case .list(.planning): "bookmark"
            case .list(.completed): "checkmark.circle"
            case .list(.paused): "pause.circle"
            case .list(.dropped): "minus.circle"
            case .calendar: "calendar"
            }
        }
    }

    private let pages:[Page] = [.all,.list(.current),.list(.repeating),.list(.planning),.list(.paused),.list(.completed),.list(.dropped),.calendar]
    @State private var page:Page = .list(.current)
    @State private var entries:[AniListEntry] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var query = ""
    @State private var updatingID:Int?
    @State private var updateFailed = false
    @State private var scoreFormat:AniList.ScoreFormat = .point10
    @State private var ratingTarget:AniListEntry?
    @FocusState private var focusedPage:Page?
    @FocusState private var focusedItem:String?
    @State private var week = BroadcastWeek()
    @State private var schedule:[Date:[BroadcastWeek.Event]] = [:]
    @State private var scheduleFailed = false
    @State private var scheduleLoading = false
    @State private var scheduleKey = ""
    @State private var calendarRetry = 0
    @Environment(\.scenePhase) private var scenePhase

    private var tracked:[AniListEntry] { entries.filter(\.tracksAirings) }
    private var visible:[AniListEntry] {
        entries.filter { entry in
            if case .list(let status) = page, entry.status != status { return false }
            return entry.matchesTitle(query)
        }
    }

    var body:some View {
        VStack(spacing:Layout.tv ? 26 : 18) {
            HStack {
                Text(upcomingOnly ? "Upcoming" : "AniList").font(Layout.sheetTitle)
                Spacer()
                DoneButton(action:onClose)
            }.miruFocusSection()
            if loading {
                ProgressView("Loading lists…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if loadFailed {
                VStack(spacing:20) {
                    Text("Couldn’t load your lists. Check your connection or AniList sign-in.")
                    Button("Retry") { retry += 1 }.miruActions()
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack(alignment:.top,spacing:Layout.tv ? 24 : 15) {
                    if !upcomingOnly { sidebar; Divider() }
                    VStack(alignment:.leading,spacing:Layout.tv ? 18 : 12) {
                        if upcomingOnly || page == .calendar {
                            calendarContent
                        } else {
                            listContent
                        }
                    }
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    .miruFocusSection()
                }
            }
        }
        .padding(Layout.tv ? 44 : 24)
        .frame(width:Layout.tv ? 1330 : 808,height:Layout.tv ? 840 : 548)
        .task(id:retry) { await load() }
        .onChange(of:page) { _,_ in
            query = ""
            updateFailed = false
        }
        .onChange(of:scenePhase) { _,phase in
            if phase == .active { week = BroadcastWeek() }
        }
        .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in week = BroadcastWeek() }
        .onReceive(NotificationCenter.default.publisher(for:.NSSystemTimeZoneDidChange)) { _ in week = BroadcastWeek() }
        .confirmationDialog(
            ratingTarget.map { "Rate \($0.media.name)" } ?? "Rate",
            isPresented:Binding(get:{ ratingTarget != nil },set:{ if !$0 { ratingTarget = nil } }),
            titleVisibility:.visible,
            presenting:ratingTarget
        ) { entry in
            ForEach(scoreFormat.choices,id:\.raw) { choice in
                Button(choice.label) { updateScore(entry,scoreRaw:choice.raw) }
            }
            Button("Cancel",role:.cancel) {}
        }
        #if os(tvOS)
        .onExitCommand(perform:onClose)
        #endif
    }

    private var sidebar:some View {
        VStack(spacing:Layout.tv ? 10 : 6) {
            ForEach(pages,id:\.self) { destination in
                let focused = focusedPage == destination
                let active = page == destination
                if destination == .calendar { Divider().padding(.vertical,4) }
                Button {
                    page = destination
                } label: {
                    HStack(spacing:Layout.tv ? 12 : 8) {
                        Image(systemName:destination.icon).frame(width:Layout.tv ? 34 : 20)
                        Text(destination.name)
                        Spacer(minLength:4)
                        if case .list(let status) = destination {
                            Text(String(entries.lazy.filter { $0.status == status }.count)).monospacedDigit().opacity(0.8)
                        } else if destination == .all {
                            Text(String(entries.count)).monospacedDigit().opacity(0.8)
                        }
                    }
                    .font(.system(size:Layout.tv ? 25 : 14,weight:active ? .bold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(focused ? Color.black : Color.white)
                    .padding(.horizontal,Layout.tv ? 18 : 12)
                    .frame(height:Layout.tv ? 61 : 40)
                    .background(focused ? Color.white : Color.white.opacity(active ? 0.19 : 0),in:RoundedRectangle(cornerRadius:13))
                    .contentShape(Rectangle())
                }
                .artworkButton().focusEffectDisabled().focused($focusedPage,equals:destination)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.frame(width:Layout.tv ? 302 : 184,alignment:.top).miruFocusSection()
    }

    @ViewBuilder private var listContent:some View {
        let results = visible
        TextField("Search " + page.name.lowercased(),text:$query)
            .controlSize(Layout.controls)
        if updateFailed { Text("Couldn’t save progress. Try again.").foregroundStyle(.orange).font(.caption) }
        if results.isEmpty {
            ContentUnavailableView(query.isEmpty ? "Nothing in " + page.name : "No matching titles",
                                   systemImage:query.isEmpty ? page.icon : "magnifyingglass")
        } else {
            ScrollView {
                LazyVStack(spacing:Layout.tv ? 14 : 10) {
                    ForEach(results) { entry in
                        HStack(spacing:Layout.tv ? 16 : 10) {
                            titleButton(entry)
                            Button {
                                ratingTarget = entry
                            } label: {
                                if let text = scoreFormat.format(entry.score) {
                                    Label(text,systemImage:"star.fill")
                                } else {
                                    Image(systemName:"star")
                                }
                            }
                            .miruActions()
                            .disabled(updatingID != nil)
                            .accessibilityLabel("Rate " + entry.media.name)
                            if entry.status != .completed && entry.status != .dropped {
                                Button("+1") { increment(entry) }
                                    .miruActions()
                                    .disabled(updatingID != nil)
                                    .accessibilityLabel("Increment progress for " + entry.media.name)
                            }
                        }
                    }
                }.padding(.vertical,8).padding(.horizontal,4)
            }.id(page.name + "|" + query)
        }
    }

    private func titleButton(_ entry:AniListEntry, event:BroadcastWeek.Event? = nil, note:String? = nil) -> some View {
        let key = event?.id ?? String(entry.id)
        let active = focusedItem == key
        let status = entry.status?.label ?? ""
        let total = entry.media.episodes.map { " / " + String($0) } ?? ""
        return Button {
            onOpenTitle(entry.media.name)
        } label: {
            HStack(spacing:Layout.tv ? 20 : 12) {
                Artwork(url:entry.media.coverImage?.large)
                    .frame(width:Layout.tv ? 62 : 42,height:Layout.tv ? 88 : 60)
                    .clipShape(RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading,spacing:6) {
                    Text(entry.media.name).font(.system(size:Layout.tv ? 25 : 15,weight:.semibold)).lineLimit(2)
                    Group {
                        if let event {
                            Text("Episode \(event.episode) · " + status)
                        } else {
                            let scoreText = scoreFormat.format(entry.score).map { " · ★ " + $0 } ?? ""
                            Text(note ?? ((page == .all ? status + " · " : "") + "Ep \(entry.progress ?? 0)" + total + scoreText))
                        }
                    }.font(.system(size:Layout.tv ? 23 : 14)).opacity(0.77)
                }
                Spacer(minLength:0)
                if let event {
                    Text(event.date,style:.time).font(Layout.tv ? .system(size:26,weight:.medium) : .headline)
                        .monospacedDigit().fixedSize()
                }
            }
            .foregroundStyle(active ? Color.black : Color.white)
            .padding(Layout.tv ? 14 : 8)
            .background(active ? Color.white : Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:14))
            .contentShape(Rectangle())
        }
        .artworkButton().focusEffectDisabled().focused($focusedItem,equals:key)
        .accessibilityHint("Search Plex for this title")
    }

    @ViewBuilder private var calendarContent:some View {
        let trackedByID = Dictionary(tracked.map { ($0.media.id,$0) },uniquingKeysWith:{ first,_ in first })
        let key = String(week.days[0].timeIntervalSince1970) + ":" + week.calendar.timeZone.identifier + ":" + trackedByID.keys.sorted().map(String.init).joined(separator:",")
        VStack(alignment:.leading,spacing:6) {
            Text("Next 7 days").font(Layout.sheetHeading)
            Text("Broadcast times · " + week.calendar.timeZone.identifier.replacingOccurrences(of:"_",with:" "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id:key + "-\(calendarRetry)") {
            guard scheduleKey != key else { return }
            await loadSchedule(key:key,ids:Array(trackedByID.keys))
        }
        if scheduleFailed {
            Text("Couldn’t load broadcast times.")
            Button("Retry") { calendarRetry += 1 }.miruActions()
            if upcomingOnly { ScrollView { LazyVStack(alignment:.leading,spacing:12) { planningSections } } }
        } else if scheduleLoading || scheduleKey != key {
            ProgressView("Loading calendar…")
        } else if schedule.isEmpty && !upcomingOnly {
            ContentUnavailableView("No broadcasts this week",systemImage:"calendar",
                description:Text("No airings are scheduled for your Watching, Rewatching, Planning or Paused titles."))
        } else {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:Layout.tv ? 16 : 10) {
                    if schedule.isEmpty {
                        Text("No broadcasts scheduled in the next seven days.").foregroundStyle(.secondary)
                    }
                    ForEach(week.days,id:\.self) { day in
                        if let events = schedule[day] {
                            Text(day,format:.dateTime.weekday(.wide).month(.abbreviated).day())
                                .font(Layout.sheetHeading).padding(.top,8)
                            ForEach(events) { event in
                                if let entry = trackedByID[event.mediaId] { titleButton(entry,event:event) }
                            }
                        }
                    }
                    if upcomingOnly { planningSections }
                }.padding(.bottom,18)
            }
        }
    }

    @ViewBuilder private var planningSections:some View {
        let scheduled = Set(schedule.values.flatMap { $0 }.map(\.mediaId))
        let groups = PlanningGroups(entries:entries,scheduled:scheduled)
        if !groups.dated.isEmpty {
            Text("Planning · Premieres").font(Layout.sheetHeading).padding(.top,16)
            ForEach(groups.dated) { entry in titleButton(entry,note:entry.media.premiere?.label) }
        }
        if !groups.unknown.isEmpty {
            Text("Planning · Date to be announced").font(Layout.sheetHeading).padding(.top,16)
            ForEach(groups.unknown) { entry in titleButton(entry,note:"Planning") }
        }
        if !groups.others.isEmpty {
            Text("Also on your Planning list").font(Layout.sheetHeading).padding(.top,16)
            ForEach(groups.others) { entry in titleButton(entry,note:"Planning") }
        }
    }

    private func loadSchedule(key:String,ids:[Int]) async {
        scheduleLoading = true
        scheduleFailed = false
        let requested = week
        do {
            let events = try await AniList.broadcasts(requested,ids:ids,token:token)
            try Task.checkCancellation()
            schedule = requested.eventsByDay(events,ids:Set(ids))
            scheduleKey = key
        } catch {
            if Task.isCancelled { return }
            scheduleFailed = true
        }
        scheduleLoading = false
    }

    private func load() async {
        loading = true
        loadFailed = false
        do {
            let result = try await AniList.watchList(token:token,statuses:upcomingOnly ? [.current,.repeating,.planning,.paused] : AniListStatus.allCases)
            try Task.checkCancellation()
            entries = result
            scoreFormat = await AniList.scoreFormat(token:token)
        } catch {
            if Task.isCancelled { return }
            loadFailed = true
        }
        loading = false
    }

    private func increment(_ entry:AniListEntry) {
        guard updatingID == nil else { return }
        updatingID = entry.id
        updateFailed = false
        let next = (entry.progress ?? 0) + 1
        let targetStatus:AniListStatus? = (entry.media.episodes.map { next >= $0 } ?? false) ? .completed : (entry.status == .planning ? .current : nil)
        Task {
            defer { updatingID = nil }
            do {
                let updated = try await AniList.updateProgress(mediaID:entry.media.id,progress:next,status:targetStatus,token:token)
                if let index = entries.firstIndex(where:{ $0.id == entry.id }) {
                    entries[index].progress = updated.progress
                    entries[index].status = updated.status.flatMap(AniListStatus.init(rawValue:)) ?? targetStatus ?? entry.status
                }
            } catch { updateFailed = true }
        }
    }

    private func updateScore(_ entry:AniListEntry, scoreRaw:Int) {
        guard updatingID == nil else { return }
        updatingID = entry.id
        updateFailed = false
        Task {
            defer { updatingID = nil }
            do {
                let updated = try await AniList.updateScore(mediaID:entry.media.id,scoreRaw:scoreRaw,token:token)
                if let index = entries.firstIndex(where:{ $0.id == entry.id }) {
                    entries[index].score = updated.score
                }
            } catch { updateFailed = true }
        }
    }
}
