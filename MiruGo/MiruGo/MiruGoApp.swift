import SwiftUI
import AVFAudio

@main
struct MiruGoApp: App {
    init() {
        // Enable playback audio session so audio & PiP continue even when the ring switch is silent.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()

                .tint(Color.primary)
        }
    }
}

@MainActor @Observable
final class Accounts {
    var servers: [Server] = []
    var plexToken: String?
    var aniToken: String?
    var username = ""
    var aniAvatar: URL?
    var plexUsername = ""
    var plexAvatar: URL?
    var restoring = false
    var plexBusy = false
    var aniBusy = false
    var plexError = ""
    var aniError = ""
    var linkCode = ""
    private let auth = AniLogin()
    private var pending: Task<Void, Never>?
    private var aniPending: Task<Void, Never>?

    func restore() {
        restoring = true
        plexBusy = true
        aniBusy = true
        Task {
            do { plexToken = try await Task.detached { try Vault.read("plex") }.value }
            catch { plexError = error.localizedDescription }
            restoring = false
            plexBusy = false
            if plexToken != nil { connect() }
            do { aniToken = try await Task.detached { try Vault.read("anilist") }.value }
            catch { aniError = error.localizedDescription }
            aniBusy = false
            if aniToken != nil { connectAni(nil) }
        }
    }

    func connect() {
        guard !plexBusy else { return }
        plexBusy = true
        plexError = ""
        pending = Task {
            defer { plexBusy = false; linkCode = "" }
            do {
                if plexToken == nil {
                    let token = try await PlexAccount.signIn { linkCode = $0 }
                    try Task.checkCancellation()
                    try Vault.save(token, for: "plex")
                    plexToken = token
                }
                guard let plexToken else { return }
                let list = try await PlexAccount.servers(plexToken)
                try Task.checkCancellation()
                servers = list
                if let profile = try? await PlexAccount.profile(plexToken), !Task.isCancelled {
                    plexUsername = profile.displayName
                    plexAvatar = profile.thumb
                }
                if list.isEmpty { throw LoginError.noServers }
            } catch {
                if !Task.isCancelled { plexError = error.localizedDescription }
            }
        }
    }

    func cancel() { pending?.cancel() }
    func cancelAni() { aniPending?.cancel(); aniPending = nil; aniBusy = false }

    func connectAni(_ client: String?) {
        aniBusy = true
        aniError = ""
        aniPending = Task {
            defer { aniBusy = false; aniPending = nil }
            do {
                let token: String
                if let client { token = try await auth.start(client) }
                else if let existing = aniToken { token = existing }
                else { return }
                let name = try await AniList.viewer(token)
                try Task.checkCancellation()
                try Vault.save(token, for: "anilist")
                aniToken = token
                username = name
                if let profile = try? await AniList.viewerProfile(token), !Task.isCancelled {
                    username = profile.name
                    aniAvatar = profile.avatar
                }
            } catch {
                if !Task.isCancelled { aniError = error.localizedDescription }
            }
        }
    }

    func connectAniWithToken(_ raw: String) {
        guard let token = AniTokenParser.extract(from: raw) else {
            aniError = AniTokenParser.validationHint(for: raw)
            return
        }
        aniBusy = true
        aniError = ""
        aniPending = Task {
            defer { aniBusy = false; aniPending = nil }
            do {
                let name = try await AniList.viewer(token)
                try Task.checkCancellation()
                try Vault.save(token, for: "anilist")
                aniToken = token
                username = name
                if let profile = try? await AniList.viewerProfile(token), !Task.isCancelled {
                    username = profile.name
                    aniAvatar = profile.avatar
                }
            } catch {
                if !Task.isCancelled { aniError = "Couldn’t verify that AniList token." }
            }
        }
    }

    func signOutPlex() {
        try? Vault.save(nil, for: "plex")
        plexToken = nil
        plexUsername = ""
        plexAvatar = nil
        servers = []
        plexError = ""
        UserDefaults.standard.removeObject(forKey: "plex.server")
        UserDefaults.standard.set(false, forKey: "onboarding.done")
    }

    func signOutAni() {
        try? Vault.save(nil, for: "anilist")
        aniToken = nil
        username = ""
        aniAvatar = nil
        aniError = ""
    }
}

struct MiruLogoMark: View {
    var size: CGFloat = 64
    var body: some View {
        HStack(alignment: .center, spacing: size * 0.08) {
            Text("見る")
                .font(.system(size: size, weight: .black))
                .tracking(-size * 0.06)
                .foregroundStyle(.primary)
            Text("Go")
                .font(.system(size: size * 1.08, weight: .black, design: .rounded).italic())
                .tracking(-size * 0.055)
                .foregroundStyle(Color(red: 0.52, green: 0.38, blue: 0.94))
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Miru Go")
    }
}

struct MiruSplashView: View {
    var body: some View {
        VStack(spacing: 24) {
            MiruLogoMark()
            ProgressView()
                .controlSize(.large)
                .tint(.primary.opacity(0.85))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.miruSurface.ignoresSafeArea())
    }
}

// Apply changes to the hosting window, including sheets already on screen.
private struct GoWindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    final class Anchor: UIView {
        var style: UIUserInterfaceStyle = .unspecified
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {
        view.style = style
        if let window = view.window, window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
    }
}

struct RootView: View {
    @AppStorage("go.appearance") private var appearance = "system"
    @State private var accounts = Accounts()
    @AppStorage("plex.server") private var selectedServerID = ""
    @AppStorage("onboarding.done") private var onboardingDone = false
    @State private var restored = false

    private var activeServer: Server? {
        accounts.servers.first { $0.id == selectedServerID } ?? accounts.servers.first
    }
    private var isBooting: Bool {
        !restored || accounts.restoring || (accounts.plexToken != nil && accounts.plexBusy && activeServer == nil && onboardingDone)
    }

    var body: some View {
        Group {
            if isBooting {
                MiruSplashView()
            } else if let server = activeServer, onboardingDone {
                MainShell(server: server, accounts: accounts, selectServer: { selectedServerID = $0 })
                    .id(server.id)
            } else {
                WelcomeView(accounts: accounts, hasServer: activeServer != nil) {
                    onboardingDone = true
                }
            }
        }
        .modifier(SyncLifecycle(accounts: accounts))
        .background(GoWindowAppearance(style: appearance == "dark" ? .dark : appearance == "light" ? .light : .unspecified))
        .task {
            guard !restored else { return }
            restored = true
            if (try? Vault.read("plex")) != nil {
                onboardingDone = true
            }
            accounts.restore()
        }
    }
}

private struct WelcomeView: View {
    @State private var sync = MiruSync.shared
    @State private var google = false
    @State private var askGoogleSync = false
    @State private var finishAfterGoogle = false
    let accounts: Accounts
    let hasServer: Bool
    let onDone: () -> Void

    @State private var showingAniSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 12) {
                    MiruLogoMark(size: 58)
                }
                .padding(.bottom, 36)

                if accounts.plexBusy && accounts.plexToken == nil {
                    VStack(spacing: 18) {
                        ProgressView().controlSize(.large)
                        if !accounts.linkCode.isEmpty {
                            Text("Confirm sign-in code in Safari:")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(accounts.linkCode)
                                .font(.title.monospaced().bold())
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        } else {
                            Text("Opening Plex…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Button("Cancel") { accounts.cancel() }
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                } else {
                    VStack(spacing: 12) {
                        welcomeButton(
                            title: sync.email.map { "Google · \($0)" } ?? "Log in with Google",
                            icon: sync.email != nil && !sync.needsLogin ? "checkmark.circle.fill" : "cloud",
                            connected: sync.email != nil && !sync.needsLogin,
                            busy: sync.busy
                        ) {
                            if sync.email == nil || sync.needsLogin {
                                if !sync.busy { sync.start(accounts, authorize: true) }
                            } else {
                                google = true
                            }
                        }

                        HStack(spacing: 12) {
                            Rectangle()
                                .fill(.primary.opacity(0.14))
                                .frame(height: 1)
                            Text("OR")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Rectangle()
                                .fill(.primary.opacity(0.14))
                                .frame(height: 1)
                        }
                        .padding(.vertical, 4)

                        welcomeButton(
                            title: accounts.plexToken != nil
                                ? (accounts.plexUsername.isEmpty ? "Plex connected" : "Plex · \(accounts.plexUsername)")
                                : "Connect Plex",
                            icon: accounts.plexToken != nil ? "checkmark.circle.fill" : "play.tv",
                            connected: accounts.plexToken != nil,
                            busy: accounts.plexBusy
                        ) {
                            if accounts.plexToken == nil { accounts.connect() }
                        }

                        welcomeButton(
                            title: accounts.aniToken != nil
                                ? (accounts.username.isEmpty ? "AniList connected" : "AniList · \(accounts.username)")
                                : "Connect AniList",
                            icon: accounts.aniToken != nil ? "checkmark.circle.fill" : "list.bullet.rectangle",
                            connected: accounts.aniToken != nil,
                            busy: accounts.aniBusy
                        ) {
                            if accounts.aniToken == nil { showingAniSheet = true }
                        }
                    }
                    .padding(.horizontal, 28)

                    if !sync.message.isEmpty {
                        Text(sync.message)
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .padding(.top, 14)
                    }
                    if !accounts.plexError.isEmpty {
                        Text(accounts.plexError)
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .padding(.top, 14)
                    }
                    if !accounts.aniError.isEmpty {
                        Text(accounts.aniError)
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .padding(.top, 8)
                    }

                    if hasServer {
                        Button {
                            if sync.email == nil || sync.needsLogin {
                                askGoogleSync = true
                            } else {
                                onDone()
                            }
                        } label: {
                            Text("Done")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.52, green: 0.38, blue: 0.94))
                        .foregroundStyle(.white)
                        .controlSize(.large)
                        .disabled(sync.busy)
                        .padding(.horizontal, 28)
                        .padding(.top, 26)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                Spacer()
            }
            .animation(.easeOut(duration: 0.24), value: hasServer)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.miruSurface.ignoresSafeArea())
            .onChange(of: accounts.aniToken) { _, token in
                if token != nil && showingAniSheet { showingAniSheet = false }
            }
            .onChange(of: sync.email) { _, email in
                if finishAfterGoogle, email != nil, !sync.needsLogin {
                    finishAfterGoogle = false
                    onDone()
                }
            }
            .onChange(of: sync.needsLogin) { _, needsLogin in
                if finishAfterGoogle, !needsLogin, sync.email != nil {
                    finishAfterGoogle = false
                    onDone()
                }
            }
            .onChange(of: sync.busy) { _, busy in
                if !busy, finishAfterGoogle, sync.email == nil || sync.needsLogin {
                    finishAfterGoogle = false
                }
            }
            .alert("Would you like to sync to Google?", isPresented: $askGoogleSync) {
                Button("Yes") {
                    finishAfterGoogle = true
                    if !sync.busy { sync.start(accounts, authorize: true) }
                }
                Button("No", role: .cancel) {
                    finishAfterGoogle = false
                    onDone()
                }
            } message: {
                Text("Keep your sign-ins, preferences, and matches synced across your devices using your own Google Drive app folder.")
            }
            .sheet(isPresented: $google) { SyncPanel(accounts: accounts) }
            .sheet(isPresented: $showingAniSheet, onDismiss: { accounts.cancelAni() }) {
                AniListPairingSheet(accounts: accounts)
            }
        }
    }

    private func welcomeButton(title: String, icon: String, connected: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .foregroundStyle(connected ? Color.green : .primary)
                }
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .miruActions()
        .controlSize(.large)
    }
}

enum GoTab: Hashable {
    case home
    case library(GoLibraryView.Filter)

    static var initial: GoTab {
        let preference = AppDefaults.startupTab
        let value = preference == "last" ? UserDefaults.standard.string(forKey: "go.lastTab") ?? "Home" : preference
        return GoLibraryView.Filter(rawValue: value).map(GoTab.library) ?? .home
    }

    var storedValue: String {
        switch self {
        case .home: "Home"
        case .library(let filter): filter.rawValue
        }
    }
}

enum GoPanel: String, Identifiable {
    case settings, search
    var id: String { rawValue }
}

struct GoRootBar: ViewModifier {
    let present: (GoPanel) -> Void

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) { MiruLogoMark(size: 27) }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { MiruLogoMark(size: 27) }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Search", systemImage: "magnifyingglass") { present(.search) }
                        .labelStyle(.iconOnly)
                    Button("Settings", systemImage: "gearshape") { present(.settings) }
                        .labelStyle(.iconOnly)
                }
            }
    }

}

struct PlexDestination: Hashable {
    let item: Plex.Item
    var playID: String? = nil
    var landingSeason: Int? = nil

    static func == (lhs: PlexDestination, rhs: PlexDestination) -> Bool {
        lhs.item.id == rhs.item.id && lhs.playID == rhs.playID && lhs.landingSeason == rhs.landingSeason
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(item.id)
        hasher.combine(playID)
        hasher.combine(landingSeason)
    }
}

struct MainShell: View {
    let server: Server
    let accounts: Accounts
    let selectServer: (String) -> Void

    @State private var tab: GoTab = .initial
    @State private var plex: Plex?
    @State private var availableSections: [Plex.Section] = []
    @State private var selection: Plex.LibrarySelection?
    private var sections: [Plex.Section] {
        (selection ?? Plex.LibrarySelection(server: server.id)).selected(availableSections)
    }
    @State private var libraryItems: [Plex.Item] = []
    @State private var connecting = true
    @State private var connectError = ""
    @State private var reload = UUID()
    @State private var favourites = Favourites()
    @State private var panel: GoPanel?
    @State private var aniEntries: [AniListEntry] = []

    var body: some View {
        Group {
            if connecting && plex == nil {
                VStack(spacing: 14) {
                    ProgressView("Connecting to \(server.name)…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.miruSurface.ignoresSafeArea())
            } else if !connectError.isEmpty && plex == nil {
                ContentUnavailableView {
                    Label("Plex unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(connectError)
                } actions: {
                    Button("Retry") { reload = UUID() }.primaryAction()
                    Button("Switch Server / Sign Out") { accounts.signOutPlex() }.miruActions()
                }
            } else if let plex {
                let bar = GoRootBar { panel = $0 }
                TabView(selection: $tab) {
                    Tab("Home", systemImage: "house.fill", value: GoTab.home) {
                        GoHomeView(
                            plex: plex, machine: server.id, token: accounts.aniToken,
                            sections: sections, libraryItems: libraryItems, entries: aniEntries,
                            bar: bar, onRefresh: { await loadLibrary(using: plex) }
                        )
                    }
                    ForEach(GoLibraryView.Filter.allCases) { filter in
                        Tab(filter.rawValue, systemImage: filter.icon, value: GoTab.library(filter)) {
                            GoLibraryView(
                                plex: plex, machine: server.id, token: accounts.aniToken,
                                libraryItems: libraryItems, onRefresh: { await loadLibrary(using: plex) },
                                filter: filter, bar: bar
                            )
                        }
                    }
                }
                .onChange(of: tab, initial: true) { _, selected in
                    UserDefaults.standard.set(selected.storedValue, forKey: "go.lastTab")
                }
                .sheet(item: $panel) { page in
                    switch page {
                    case .search:
                        GoDiscoverView(plex: plex, machine: server.id, token: accounts.aniToken,
                                       sections: sections, libraryItems: libraryItems)
                    case .settings:
                        GoSettingsTab(serverName: server.name, accounts: accounts,
                                      available: availableSections,
                                      libraries: Binding(get: { selection ?? Plex.LibrarySelection(server: server.id) }, set: {
                                          libraryItems = []
                                          selection = $0
                                          $0.save(server: server.id)
                                          reload = UUID()
                                      }),
                                      onSelectServer: { panel = nil; selectServer($0) },
                                      onRefresh: { reload = UUID() })
                    }
                }
                .environment(favourites)
            }
        }
        .onChange(of: MiruSync.shared.revision) { _, _ in selection = nil; reload = UUID() }
        .task(id: reload) {
            connecting = true
            connectError = ""
            do {
                let (connection, list) = try await server.connect()
                try Task.checkCancellation()
                plex = connection
                availableSections = list
                await loadLibrary(using: connection)
            } catch {
                if !Task.isCancelled { connectError = error.localizedDescription }
            }
            connecting = false
        }
        .task(id: reload.uuidString + (accounts.aniToken ?? "")) {
            favourites.restore(server: server.id, token: accounts.aniToken)
            guard let token = accounts.aniToken else {
                aniEntries = []
                await favourites.syncFromAniList(token: nil, library: libraryItems)
                return
            }
            async let favSync: Void = favourites.syncFromAniList(token: token, library: libraryItems)
            if let list = try? await AniList.watchList(token: token, statuses: [.planning]), !Task.isCancelled {
                aniEntries = list
            }
            await favSync
            guard !Task.isCancelled else { return }
            favourites.reconcile(library: libraryItems)
        }
    }

    private func loadLibrary(using connection: Plex) async {
        var collected: [Plex.Item] = []
        var seen = Set<String>()
        for source in sections {
            if let batch = try? await connection.items(in: source) {
                collected += batch.filter { seen.insert($0.id).inserted }
            }
        }
        guard !Task.isCancelled else { return }
        libraryItems = collected
        favourites.reconcile(library: collected)
    }
}
