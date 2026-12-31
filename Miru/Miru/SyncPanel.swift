import SwiftUI

struct SyncLifecycle: ViewModifier {
    let accounts: Accounts
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.task(id:phase) {
            guard phase == .active else { return }
            // Poll local changes only while active. Drive reads are rate limited separately.
            var foreground = true
            while !Task.isCancelled {
                if !accounts.restoring && !accounts.plexBusy && !accounts.aniBusy {
                    MiruSync.shared.automatic(accounts,foreground:foreground)
                    foreground = false
                }
                try? await Task.sleep(for:.seconds(6))
            }
        }
    }
}

struct GoogleConnection: View {
    let accounts: Accounts
    @State private var sync = MiruSync.shared
    @State private var presenting = false

    private var avatarSize: CGFloat { Layout.tv ? 68 : 44 }
    private var connected: Bool { sync.email != nil }
    private var subtitle: String {
        if sync.needsLogin { return "Google · Reconnect" }
        return "Google"
    }

    var body: some View {
        HStack(spacing: Layout.tv ? 24 : 14) {
            ZStack {
                Color.blue.opacity(0.2)
                if let url = sync.picture {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: "person.fill")
                                .font(.system(size: avatarSize * 0.44, weight: .medium))
                                .foregroundStyle(.blue)
                        }
                    }
                } else {
                    Image(systemName: connected ? "person.fill" : "cloud")
                        .font(.system(size: avatarSize * 0.44, weight: .medium))
                        .foregroundStyle(.blue)
                }
            }
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(sync.email ?? "Not connected")
                    .font(Layout.tv ? .system(size: 28, weight: .semibold) : .headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Layout.tv ? .system(size: 21) : .caption)
                    .foregroundStyle(sync.needsLogin ? Color.orange : .secondary)
            }

            Spacer(minLength: 12)

            if connected {
                Button("Disconnect") { sync.disconnect() }
                    .miruActions()
                    .controlSize(Layout.controls)
            } else {
                Button("Connect") { presenting = true }
                    .miruActions()
                    .controlSize(Layout.controls)
            }
        }
        .padding(.vertical, Layout.tv ? 14 : 6)
        .sheet(isPresented: $presenting) {
            #if os(tvOS)
            VStack(spacing: 24) {
                TVDevicePanel(
                    model: accounts,
                    title: "Connect Google",
                    subtitle: "Scan with Miru Go (Settings → Connections → Pair Apple TV)",
                    syncSubject: sync.subject ?? ""
                ) {
                    presenting = false
                    sync.start(accounts)
                }
                Button("Cancel") { presenting = false }
                    .miruActions()
                    .controlSize(Layout.controls)
            }
            .miruQRSheetFrame()
            .onExitCommand { presenting = false }
            #else
            SyncPanel(accounts: accounts)
            #endif
        }
    }
}

struct SyncPanel: View {
    let accounts: Accounts
    @Environment(\.dismiss) private var dismiss
    @State private var sync = MiruSync.shared
    @State private var pairing = false
    @State private var confirmDisconnect = false

    var body: some View {
        #if os(iOS)
        NavigationStack {
            ScrollView {
                controls.padding(22)
            }
            .navigationTitle("Miru Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { DoneButton { close() } } }
        }
        .sheet(isPresented:$pairing) { ConnectTVSheet(accounts:accounts) }
        .onDisappear { if !pairing && sync.busy { sync.cancel() } }
        #else
        VStack(alignment:.leading,spacing:20) {
            HStack {
                Text("Miru Sync").font(Layout.sheetTitle)
                Spacer()
                DoneButton { close() }
            }
            ScrollView { controls.padding(12) }
        }
        .miruSheetFrame()
        .sheet(isPresented:$pairing) {
            TVDevicePanel(model:accounts, syncSubject:sync.subject ?? "") {
                pairing = false
                sync.start(accounts)
            }
            .miruSheetFrame()
        }
        .onDisappear { if !pairing && sync.busy { sync.cancel() } }
        #endif
    }

    private func close() {
        if sync.busy { sync.cancel() }
        dismiss()
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:20) {
            if let email = sync.email {
                Label(email,systemImage:"person.crop.circle").font(.headline)
                if let date = sync.lastSync {
                    Text("Last synced \(date.formatted(date:.abbreviated,time:.shortened))").foregroundStyle(.secondary)
                }
            }
            if !sync.message.isEmpty {
                Text(sync.message).font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            if sync.busy {
                #if os(tvOS)
                if !sync.deviceCode.isEmpty {
                    HStack(spacing:32) {
                        if let qr = TVAniPair.qrImage(for:sync.verificationURL) {
                            Image(uiImage:qr).interpolation(.none).resizable().scaledToFit()
                                .frame(width:220,height:220).padding(20).background(.white,in:RoundedRectangle(cornerRadius:16))
                        }
                        VStack(alignment:.leading,spacing:12) {
                            Text("Scan with your camera or visit")
                            Text(sync.verificationURL).font(.headline)
                            Text("Enter this Google code")
                            Text(sync.deviceCode).font(.title.monospaced().bold())
                        }
                    }
                } else { ProgressView("Connecting…") }
                #else
                ProgressView("Connecting…")
                #endif
                Button("Cancel") { sync.cancel() }.miruActions()
            } else if sync.email == nil || sync.needsLogin {
                Text("Sync playback preferences, library choices and manual matches across your devices using your own Google Drive app folder. Changing or disconnecting a service syncs that change across linked devices.")
                    .fixedSize(horizontal:false,vertical:true)
                #if os(tvOS)
                Button(sync.email == nil ? "Connect with Miru Go" : "Reconnect with Miru Go") {
                    pairing = true
                }.primaryAction()
                #else
                Button(sync.email == nil ? "Log in with Google" : "Reconnect Google") {
                    sync.start(accounts,authorize:true)
                }.primaryAction()
                #endif
            } else if !sync.conflictingServices.isEmpty {
                Text("Using the backup will replace or remove those local sign-ins. Disconnect Google to keep this device separate.")
                    .font(.callout)
                Button("Use Backup on This Device") { sync.start(accounts,acceptBackup:true) }.primaryAction()
            } else {
                Button("Sync Now") { sync.start(accounts) }.primaryAction()
            }
            #if os(iOS)
            if !sync.busy && accounts.plexToken != nil {
                Divider()
                Button("Pair Apple TV",systemImage:"qrcode.viewfinder") { pairing = true }.miruActions()
                Text(sync.email == nil ? "Pair directly with your TV without Google, or sign into Google above to include automatic Drive sync." : "Scan a Miru code to share your sign-ins and Google Drive sync with your Apple TV.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
            if sync.email != nil && !sync.busy {
                Divider()
                Button("Disconnect Google",role:.destructive) { confirmDisconnect = true }
                    .confirmationDialog("Stop syncing on this device? Your service sign-ins and Drive backup will remain.",isPresented:$confirmDisconnect,titleVisibility:.visible) {
                        Button("Disconnect Google",role:.destructive) { sync.disconnect() }
                        Button("Cancel",role:.cancel) {}
                    }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}
