import SwiftUI

@main
struct MiruApp: App {
    var body: some Scene {
        #if os(macOS)
        Window("Miru", id: "miru") {
            Home().preferredColorScheme(.dark).tint(.indigo)
                .frame(minWidth: 860, minHeight: 580)
        }.defaultSize(width: 1180, height: 780)
        #elseif os(tvOS)
        WindowGroup { Home().miruActions().preferredColorScheme(.dark) }
        #endif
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
    var aniPairURL: URL?
    #if os(macOS)
    private let auth = AniLogin()
    #elseif os(tvOS)
    private let tvPair = TVAniPair()
    #endif
    private var pending: Task<Void,Never>?
    private var aniPending: Task<Void,Never>?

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
                    try Vault.save(token, for:"plex")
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

    func cancelAni() {
        aniPending?.cancel()
        aniPending = nil
        #if os(tvOS)
        tvPair.stop()
        #endif
        aniPairURL = nil
        aniBusy = false
    }

    func connectAni(_ client:String?) {
        aniBusy = true
        aniError = ""
        aniPairURL = nil
        aniPending = Task {
            defer { aniBusy = false; aniPairURL = nil; aniPending = nil }
            do {
                let token: String
                #if os(macOS)
                if let client { token = try await auth.start(client) }
                else if let aniToken { token = aniToken }
                else { return }
                let name = try await AniList.viewer(token)
                #elseif os(tvOS)
                let name: String
                if let client {
                    let result = try await tvPair.start(defaultClientID:client) { url in
                        self.aniPairURL = url
                    }
                    token = result.token
                    name = result.username
                    if let savedClient = result.clientID {
                        UserDefaults.standard.set(savedClient,forKey:"anilist.tv.client")
                    }
                } else if let existing = self.aniToken {
                    token = existing
                    name = try await AniList.viewer(token)
                } else {
                    return
                }
                #endif
                if client != nil { try Vault.save(token, for:"anilist") }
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

    func logout(_ plex:Bool) {
        do {
            try Vault.save(nil, for:plex ? "plex" : "anilist")
            if plex {
                servers = []; plexToken = nil; plexUsername = ""; plexAvatar = nil; plexError = ""
                UserDefaults.standard.set(false, forKey: "onboarding.done")
            }
            else { aniToken = nil; username = ""; aniAvatar = nil; aniError = "" }
        } catch {
            if plex { plexError = error.localizedDescription }
            else { aniError = error.localizedDescription }
        }
    }
}

struct MiruLogoMark: View {
    var size: CGFloat = Layout.tv ? 86 : 58
    var body: some View {
        Text("見る")
            .font(.system(size: size, weight: .black))
            .foregroundStyle(Color(red: 0.52, green: 0.38, blue: 0.94))
    }
}

struct MiruSplashView: View {
    var body: some View {
        VStack(spacing: Layout.tv ? 52 : 28) {
            MiruLogoMark()
            ProgressView()
                .controlSize(.large)
                .tint(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.045).ignoresSafeArea())
    }
}

struct Home: View {
    @State private var accounts = Accounts()
    @AppStorage("server") private var selected = ""
    @AppStorage("onboarding.done") private var onboardingDone = false
    @State private var restored = false
    private var server: Server? { accounts.servers.first { $0.id == selected } ?? accounts.servers.first }
    private var isBooting: Bool {
        !restored || accounts.restoring || (accounts.plexToken != nil && accounts.plexBusy && server == nil && onboardingDone)
    }

    var body: some View {
        VStack(spacing:0) {
            if isBooting {
                MiruSplashView()
            } else if let server, onboardingDone {
                PlexView(server:server, token:accounts.aniToken, accounts:accounts)
                    .id(server.id)
            } else {
                WelcomeView(model: accounts, hasServer: server != nil) {
                    onboardingDone = true
                }
            }
        }
        .modifier(SyncLifecycle(accounts: accounts))
        .background(Color(red:0.04,green:0.04,blue:0.065).ignoresSafeArea())
        .onAppear {
            if !restored {
                restored = true
                // Existing users with a saved Plex login skip onboarding after splash.
                if (try? Vault.read("plex")) != nil {
                    onboardingDone = true
                }
                accounts.restore()
            }
        }
    }
}

#if os(tvOS)
struct PairingQRView: View {
    let title: String
    let qrValue: String?
    let loadingText: String
    let description: String
    var code: String? = nil
    var error: String = ""
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Text(title)
                .font(.system(size: 46, weight: .bold))

            if let qrValue, let qr = TVAniPair.qrImage(for: qrValue) {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(24)
                    .background(.white, in: RoundedRectangle(cornerRadius: 24))
                    .frame(width: 316, height: 316)
            } else {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text(loadingText)
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 316, height: 316)
            }

            Text(description)
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)

            if let code, !code.isEmpty {
                Text(code)
                    .font(.system(size: 74, weight: .bold, design: .monospaced))
                    .tracking(12)
            }

            if !error.isEmpty {
                Text(error)
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 680)
            }

            Button("Cancel", action: onCancel)
                .miruActions()
                .controlSize(Layout.controls)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }
}
#endif

struct WelcomeView: View {
    @State private var google = false
    let model: Accounts
    let hasServer: Bool
    let onDone: () -> Void
    @AppStorage("anilist.tv.client") private var tvClient = ""
    private enum PairingMode {
        case plex, anilist
    }
    @State private var activePairing: PairingMode?
    @State private var lastFocus = "google"
    #if os(macOS)
    @State private var showAniSheet = false
    #endif
    @FocusState private var focus: String?

    private var buttonWidth: CGFloat { Layout.tv ? 520 : 320 }
    private var buttonHeight: CGFloat { Layout.tv ? 82 : 48 }

    private func cancelActivePairing() {
        switch activePairing {
        case .plex:
            model.cancel()
        case .anilist:
            model.cancelAni()
        case .none:
            break
        }
        activePairing = nil
    }


    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            #if os(tvOS)
            if model.plexBusy && model.plexToken == nil {
                plexPairingView.transition(.opacity)
            } else if let mode = activePairing {
                pairingView(for: mode).transition(.opacity)
            } else {
                welcomeMenu.transition(.opacity)
            }
            #else
            if model.plexBusy && model.plexToken == nil {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text("Finish signing in in your browser").font(.headline)
                    Button("Cancel") { model.cancel() }
                        .miruActions()
                        .padding(.top, 8)
                }
            } else {
                welcomeMenu
            }
            #endif

            Spacer()
        }
        .sheet(isPresented:$google) { SyncPanel(accounts:model) }
        .animation(.easeOut(duration: 0.24), value: hasServer)
        .animation(.easeOut(duration: 0.2), value: activePairing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Layout.tv ? 70 : 32)
        .onAppear {
            if focus == nil { focus = hasServer ? "done" : lastFocus }
        }
        .onChange(of: hasServer) { _, ready in
            if ready && activePairing == nil { focus = "done" }
        }
        .onChange(of: activePairing) { _, mode in
            if mode == nil { focus = hasServer ? "done" : lastFocus }
        }
        .onChange(of: model.plexBusy) { _, busy in
            if !busy && activePairing == .plex { activePairing = nil }
        }
        .onChange(of: model.aniBusy) { _, busy in
            if !busy && activePairing == .anilist { activePairing = nil }
        }
        .onChange(of: model.aniToken) { _, token in
            if token != nil && activePairing == .anilist { activePairing = nil }
            #if os(macOS)
            if token != nil && showAniSheet { showAniSheet = false }
            #endif
        }
        #if os(tvOS)
        .onExitCommand {
            if activePairing != nil { cancelActivePairing() }
        }
        .onDisappear {
            if activePairing == .anilist { model.cancelAni() }
        }
        #endif
        #if os(macOS)
        .sheet(isPresented: $showAniSheet, onDismiss: { model.cancelAni() }) {
            AccountFields(model: model)
                .padding(26)
                .frame(width: Layout.sheetWidth, alignment: .topLeading)
        }
        #endif
    }

    #if os(tvOS)
    private var plexPairingView: some View {
        PairingQRView(
            title: "Connect Plex",
            qrValue: model.linkCode.isEmpty ? nil : "https://plex.tv/link",
            loadingText: "Requesting a code…",
            description: "Scan with your phone or visit plex.tv/link and enter",
            code: model.linkCode,
            error: model.plexError
        ) {
            cancelActivePairing()
        }
    }

    @ViewBuilder
    private func pairingView(for mode: PairingMode) -> some View {
        switch mode {
        case .plex:
            plexPairingView
        case .anilist:
            PairingQRView(
                title: "Connect AniList",
                qrValue: model.aniPairURL?.absoluteString,
                loadingText: "Starting pairing…",
                description: "Scan with your phone on the same Wi-Fi to link AniList.",
                error: model.aniError
            ) {
                cancelActivePairing()
            }
        }
    }
    #endif

    private var manualButtons: some View {
        VStack(spacing: Layout.tv ? 20 : 12) {
            // 1. Connect Plex
            welcomeButton(
                id: "plex",
                title: model.plexToken != nil
                    ? (model.plexUsername.isEmpty ? "Plex connected" : "Plex · \(model.plexUsername)")
                    : "Connect Plex",
                icon: model.plexToken != nil ? "checkmark.circle.fill" : "play.tv",
                connected: model.plexToken != nil,
                busy: model.plexBusy
            ) {
                if model.plexToken == nil {
                    lastFocus = "plex"
                    activePairing = .plex
                    model.connect()
                }
            }

            // 2. Connect AniList
            welcomeButton(
                id: "anilist",
                title: model.aniToken != nil
                    ? (model.username.isEmpty ? "AniList connected" : "AniList · \(model.username)")
                    : "Connect AniList",
                icon: model.aniToken != nil ? "checkmark.circle.fill" : "list.bullet.rectangle",
                connected: model.aniToken != nil,
                busy: model.aniBusy
            ) {
                if model.aniToken == nil {
                    lastFocus = "anilist"
                    #if os(tvOS)
                    activePairing = .anilist
                    model.connectAni(tvClient)
                    #else
                    showAniSheet = true
                    #endif
                }
            }

            // 3. Connect Server (private builds only)

            if !model.plexError.isEmpty {
                Text(model.plexError)
                    .font(Layout.tv ? .system(size: 22) : .callout)
                    .foregroundStyle(.orange)
                    .padding(.top, 8)
            }
            if !model.aniError.isEmpty {
                Text(model.aniError)
                    .font(Layout.tv ? .system(size: 22) : .callout)
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
            }
        }
    }

    private var welcomeMenu: some View {
        VStack(spacing: 0) {
            VStack(spacing: Layout.tv ? 18 : 12) {
                MiruLogoMark()
                Text("Welcome to Miru")
                    .font(.system(size: Layout.tv ? 54 : 32, weight: .bold))
            }
            .padding(.bottom, Layout.tv ? 54 : 34)

            manualButtons

            if hasServer {
                Button(action: onDone) {
                    Text("Done")
                        .font(.system(size: Layout.tv ? 28 : 16, weight: .semibold))
                        .frame(width: buttonWidth, height: buttonHeight)
                }
                .primaryAction()
                .controlSize(Layout.controls)
                .focused($focus, equals: "done")
                .padding(.top, Layout.tv ? 36 : 24)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private func welcomeButton(id: String, title: String, icon: String, connected: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Layout.tv ? 16 : 10) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .foregroundStyle(connected ? Color.green : .primary)
                }
                Text(title)
                    .font(.system(size: Layout.tv ? 27 : 15, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(width: buttonWidth, height: buttonHeight)
        }
        .miruActions()
        .controlSize(Layout.controls)
        .focused($focus, equals: id)
    }
}

struct PlexActions: View {
    let model: Accounts
    var body: some View {
        if model.restoring { ProgressView("Reading Plex login from Keychain…") }
        else if model.plexBusy {
            #if os(macOS)
            VStack(spacing:24) {
                ProgressView().controlSize(.small)
                Text(model.plexToken == nil ? "Finish signing in in your browser" : "Loading servers…")
                Button("Cancel") { model.cancel() }
            }
            #else
            if model.plexToken == nil {
                PairingQRView(
                    title: "Connect Plex",
                    qrValue: model.linkCode.isEmpty ? nil : "https://plex.tv/link",
                    loadingText: "Requesting a code…",
                    description: "Scan with your phone or visit plex.tv/link and enter",
                    code: model.linkCode,
                    error: model.plexError
                ) { model.cancel() }
            } else {
                VStack(spacing: 20) {
                    ProgressView("Loading servers…")
                    Button("Cancel") { model.cancel() }
                }
            }
            #endif
        } else if model.plexToken == nil {
            Button("Sign in with Plex") { model.connect() }.controlSize(Layout.controls).primaryAction().tint(.orange)
        } else {
            HStack {
                Button("Refresh servers") { model.connect() }
                Button("Sign out of Plex") { model.logout(true) }
            }
        }
        if !model.plexError.isEmpty { Text(model.plexError).foregroundStyle(.orange) }
    }
}

struct AccountProfileRow: View {
    let name: String
    let service: String
    let avatar: URL?
    let fallbackIcon: String
    let accent: Color
    let onLogout: () -> Void

    private var avatarSize: CGFloat { Layout.tv ? 68 : 44 }

    var body: some View {
        HStack(spacing: Layout.tv ? 24 : 14) {
            ZStack {
                accent.opacity(0.2)
                if let avatar {
                    AsyncImage(url: avatar) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: fallbackIcon)
                                .font(.system(size: avatarSize * 0.44))
                                .foregroundStyle(accent)
                        }
                    }
                } else {
                    Image(systemName: fallbackIcon)
                        .font(.system(size: avatarSize * 0.44))
                        .foregroundStyle(accent)
                }
            }
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? service : name)
                    .font(Layout.tv ? .system(size: 28, weight: .semibold) : .headline)
                    .lineLimit(1)
                Text(service)
                    .font(Layout.tv ? .system(size: 21) : .caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Button("Disconnect", action: onLogout)
                .miruActions()
                .controlSize(Layout.controls)
        }
        .padding(.vertical, Layout.tv ? 14 : 6)
    }
}

struct AccountFields: View {
    let model: Accounts
    @AppStorage("anilist.client") private var client = ""
    @AppStorage("anilist.tv.client") private var tvClient = ""
    @State private var copied = false
    @State private var pairingAni = false
    @AppStorage("server") private var selectedServer = ""
    var body: some View {
        VStack(alignment:.leading,spacing:Layout.tv ? 14 : 10) {
            GoogleConnection(accounts:model)
            Divider()
            if model.plexToken != nil && !model.plexBusy && !model.restoring {
                VStack(alignment:.leading,spacing:Layout.tv ? 12 : 8) {
                    AccountProfileRow(
                        name:model.plexUsername,
                        service:"Plex",
                        avatar:model.plexAvatar,
                        fallbackIcon:"person.fill",
                        accent:.orange
                    ) { model.logout(true) }
                    if model.servers.count > 1 {
                        Picker("Server",selection:Binding(get:{model.servers.first{$0.id == selectedServer}?.id ?? model.servers.first?.id ?? ""}, set:{selectedServer = $0})) {
                            ForEach(model.servers) { server in Text(server.name).tag(server.id) }
                        }
                    }
                    if !model.plexError.isEmpty { Text(model.plexError).foregroundStyle(.orange) }
                }
            } else {
                Text("Plex").font(.headline)
                PlexActions(model:model)
            }

            Divider()

            if model.aniToken != nil {
                AccountProfileRow(
                    name:model.username.isEmpty ? "AniList Account" : model.username,
                    service:"AniList",
                    avatar:model.aniAvatar,
                    fallbackIcon:"person.fill",
                    accent:.indigo
                ) { model.logout(false) }
            } else {
                HStack(spacing: Layout.tv ? 24 : 14) {
                    ZStack {
                        Color.indigo.opacity(0.2)
                        Image(systemName: "list.bullet.rectangle")
                            .font(.system(size: (Layout.tv ? 68 : 44) * 0.44, weight: .medium))
                            .foregroundStyle(.indigo)
                    }
                    .frame(width: Layout.tv ? 68 : 44, height: Layout.tv ? 68 : 44)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not connected")
                            .font(Layout.tv ? .system(size: 28, weight: .semibold) : .headline)
                            .lineLimit(1)
                        Text("AniList")
                            .font(Layout.tv ? .system(size: 21) : .caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    Button("Connect") {
                        pairingAni = true
                        #if os(tvOS)
                        model.connectAni(tvClient)
                        #endif
                    }
                    .miruActions()
                    .controlSize(Layout.controls)
                }
                .padding(.vertical, Layout.tv ? 14 : 6)
            }
            if !model.aniError.isEmpty { Text(model.aniError).foregroundStyle(.orange) }
        }
        .onChange(of: model.aniToken) { _, token in
            if token != nil && pairingAni { pairingAni = false }
        }
        .sheet(isPresented: $pairingAni, onDismiss: { model.cancelAni() }) {
            #if os(tvOS)
            PairingQRView(
                title: "Connect AniList",
                qrValue: model.aniPairURL?.absoluteString,
                loadingText: "Starting pairing…",
                description: "Scan with your phone on the same Wi-Fi to link AniList.",
                error: model.aniError
            ) {
                model.cancelAni()
                pairingAni = false
            }
            .miruQRSheetFrame()
            .onExitCommand {
                model.cancelAni()
                pairingAni = false
            }
            #else
            ProgressView("Connecting to AniList…").padding(32)
            #endif
        }
    }
    @State private var expanded = UserDefaults.standard.string(forKey:"anilist.client")?.isEmpty ?? true
}
struct Artwork: View {
    let url: URL?
    var body: some View {
        GeometryReader { geo in
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { LinearGradient(colors: [.indigo, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                        .overlay(Text("見る").font(.largeTitle.bold()).foregroundStyle(Color(red: 0.52, green: 0.38, blue: 0.94)).opacity(0.35)) }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }
    }
}

