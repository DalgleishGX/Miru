import SwiftUI

struct GoSettingsTab: View {
    let serverName: String
    let accounts: Accounts
    let available: [Plex.Section]
    @Binding var libraries: Plex.LibrarySelection
    let onSelectServer: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("go.appearance") private var appearance = "system"
    let onRefresh: () -> Void

    @AppStorage(AppDefaults.startupTabKey) private var startupTab = "Home"
    @AppStorage(AppDefaults.themeMusicKey) private var themeMusic = true
    @AppStorage(AppDefaults.audioKey) private var audioLang = "auto"
    @AppStorage(AppDefaults.subtitleKey) private var subtitleLang = "auto"
    @AppStorage(AppDefaults.autoPlayNextKey) private var autoPlayNext = true
    @AppStorage(AppDefaults.autoAniListKey) private var autoAniList = true
    @AppStorage(AppDefaults.missingEpisodesKey) private var showMissing = true
    @AppStorage(AppDefaults.localQualityKey) private var localQuality = StreamingQuality.standard.rawValue
    @AppStorage(AppDefaults.remoteQualityKey) private var remoteQuality = StreamingQuality.balanced.rawValue
    @State private var showingAniSheet = false
    @State private var showingTVScanner = false
    @State private var cacheSize = ""
    @State private var clearedCache = false

    private func profileRow(name: String, service: String, avatar: URL?, fallbackIcon: String, accent: Color, onDisconnect: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            ZStack {
                accent.opacity(0.2)
                if let avatar {
                    AsyncImage(url: avatar) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: fallbackIcon)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(accent)
                        }
                    }
                } else {
                    Image(systemName: fallbackIcon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(accent)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? service : name)
                    .font(.headline)
                    .lineLimit(1)
                Text(service)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 10)

            Button("Disconnect", action: onDisconnect)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 6)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connections") {
                    GoogleConnection(accounts: accounts)
                    // Plex
                    profileRow(
                        name: accounts.plexUsername.isEmpty ? serverName : accounts.plexUsername,
                        service: "Plex",
                        avatar: accounts.plexAvatar,
                        fallbackIcon: "person.fill",
                        accent: .primary
                    ) {
                        accounts.signOutPlex()
                    }
                    if accounts.servers.count > 1 {
                        Menu("Switch server (\(serverName))") {
                            ForEach(accounts.servers) { s in
                                Button(s.name) { onSelectServer(s.id) }
                            }
                        }
                    }

                    // AniList
                    if accounts.aniToken != nil {
                        profileRow(
                            name: accounts.username.isEmpty ? "AniList Account" : accounts.username,
                            service: "AniList",
                            avatar: accounts.aniAvatar,
                            fallbackIcon: "person.fill",
                            accent: .primary
                        ) {
                            accounts.signOutAni()
                        }
                    } else {
                        HStack(spacing: 14) {
                            ZStack {
                                Color.primary.opacity(0.2)
                                Image(systemName: "person.fill")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(.primary)
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Not connected")
                                    .font(.headline)
                                    .lineLimit(1)
                                Text("AniList")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 10)

                            Button("Connect") { showingAniSheet = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .padding(.vertical, 6)
                    }
                    if !accounts.aniError.isEmpty {
                        Text(accounts.aniError).font(.caption).foregroundStyle(.orange)
                    }
                }

                if accounts.plexToken != nil {
                    Section {
                        Button {
                            showingTVScanner = true
                        } label: {
                            Label("Pair Apple TV (Scan QR)", systemImage: "qrcode.viewfinder")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    }
                }


                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                }
                .tint(.blue)

                Section("Playback") {
                    Picker("Audio", selection: $audioLang) {
                        Text("Server default").tag("auto")
                        Text("Japanese").tag("jpn")
                        Text("English").tag("eng")
                    }
                    Picker("Subtitles", selection: $subtitleLang) {
                        Text("Server default").tag("auto")
                        Text("Off").tag("off")
                        Text("English").tag("eng")
                    }
                    Toggle("Play next episode", isOn: $autoPlayNext).tint(.green)
                    Toggle("Update AniList progress", isOn: $autoAniList).tint(.green)
                }

                .tint(.blue)

                Section("Streaming Quality") {
                    Picker("Wi-Fi", selection: $localQuality) {
                        ForEach(StreamingQuality.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Remote", selection: $remoteQuality) {
                        ForEach(StreamingQuality.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }

                .tint(.blue)

                Section {
                    Picker("TV", selection: $libraries.tv) {
                        ForEach(Plex.LibrarySelection.choices(available, type: "show", current: libraries.tv), id: \.0) {
                            Text($0.1).tag($0.0)
                        }
                    }
                    Picker("Movies", selection: $libraries.movies) {
                        ForEach(Plex.LibrarySelection.choices(available, type: "movie", current: libraries.movies), id: \.0) {
                            Text($0.1).tag($0.0)
                        }
                    }
                } header: {
                    Text("Plex Libraries")
                } footer: {
                    Text("Automatic prefers Anime libraries for each type. Otherwise, it includes all libraries of that type on this server.")
                }
                .tint(.blue)

                Section("Library") {
                    Picker("Open on Launch", selection: $startupTab) {
                        Text("Home").tag("Home")
                        Text("Last used").tag("last")
                        ForEach(GoLibraryView.Filter.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }.tint(.blue)
                    Toggle("Show missing episodes", isOn: $showMissing).tint(.green)
                    Toggle("Play theme music", isOn: $themeMusic).tint(.green)
                    Button {
                        ImageCache.shared.clearAllImages()
                        clearedCache = true
                        cacheSize = "Empty"
                    } label: {
                        HStack {
                            Label(clearedCache ? "Image cache cleared" : "Clear image cache", systemImage: clearedCache ? "checkmark" : "trash")
                            Spacer()
                            Text(cacheSize).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button {
                        onRefresh()
                        dismiss()
                    } label: {
                        Label("Refresh Library", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                }
                Section {
                    VStack(spacing: 6) {
                        Image("JDSignature")
                        .resizable().scaledToFit()
                        .frame(maxWidth: 280)
                            .accessibilityLabel("Jason Dalgleish")
                        Text("Miru Go - Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .sheet(isPresented: $showingAniSheet) { AniListPairingSheet(accounts: accounts) }
            .sheet(isPresented: $showingTVScanner) { ConnectTVSheet(accounts: accounts) }
            .task {
                cacheSize = await Task.detached(priority: .utility) {
                    ImageCache.shared.formattedDiskUsage()
                }.value
            }
        }
    }
}
