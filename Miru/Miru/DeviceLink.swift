import SwiftUI
import CryptoKit
import Network

// Both targets use this wire format. Only the temporary invitation goes in the QR.
struct DeviceInvite {
    typealias Secret = Curve25519.KeyAgreement.PrivateKey
    let host: String
    let port: UInt16
    let publicKey: Data
    let salt: Data

    var text: String {
        "mirugo:1:\(host):\(port):\((publicKey + salt).base64EncodedString())"
    }

    static func parse(_ text: String) throws -> Self {
        let parts = text.components(separatedBy: ":")
        guard parts.count == 5, parts[0] == "mirugo", parts[1] == "1",
              let port = UInt16(parts[3]), port >= 1024,
              let data = Data(base64Encoded: parts[4]), data.count == 48 else { throw LoginError.denied }
        let ip = parts[2].split(separator: ".").compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({String($0)}).joined(separator: ".") == parts[2],
              ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) ||
              (ip[0] == 192 && ip[1] == 168) else { throw LoginError.denied }
        return Self(host: parts[2], port: port, publicKey: data.prefix(32), salt: data.suffix(16))
    }

    func key(_ secret: Secret, peer: Data) throws -> SymmetricKey {
        let shared = try secret.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
            sharedInfo: Data(text.utf8), outputByteCount: 32)
    }
}

struct DevicePreferences: Codable {
    let audio, subtitles, localQuality, remoteQuality, startup, lastTab, tv, movies: String
    let autoplay, updateAniList, missing, themes: Bool

    #if os(iOS)
    init(server: String) {
        let libraries = Plex.LibrarySelection(server: server)
        tv = libraries.tv
        movies = libraries.movies
        audio = AppDefaults.preferredAudio
        subtitles = AppDefaults.preferredSubtitle
        localQuality = AppDefaults.localStreamingQuality.rawValue
        remoteQuality = AppDefaults.remoteStreamingQuality.rawValue
        startup = AppDefaults.startupTab
        lastTab = UserDefaults.standard.string(forKey: "go.lastTab") ?? "Home"
        autoplay = AppDefaults.autoPlayNext
        updateAniList = AppDefaults.autoAniList
        missing = AppDefaults.showMissingEpisodes
        themes = AppDefaults.themeMusic
    }
    #endif

    #if os(tvOS)
    func apply(server: String?) {
        let defaults = UserDefaults.standard
        if ["auto","eng","jpn"].contains(audio) { defaults.set(audio, forKey: AppDefaults.audioKey) }
        if ["auto","eng","off"].contains(subtitles) { defaults.set(subtitles, forKey: AppDefaults.subtitleKey) }
        if StreamingQuality(rawValue: localQuality) != nil { defaults.set(localQuality, forKey: AppDefaults.localQualityKey) }
        if StreamingQuality(rawValue: remoteQuality) != nil { defaults.set(remoteQuality, forKey: AppDefaults.remoteQualityKey) }
        defaults.set(autoplay, forKey: AppDefaults.autoPlayNextKey)
        defaults.set(updateAniList, forKey: AppDefaults.autoAniListKey)
        defaults.set(missing, forKey: AppDefaults.missingEpisodesKey)
        defaults.set(themes, forKey: AppDefaults.themeMusicKey)
        let tabs = ["Home":"Home", "TV":"Television", "Movies":"Movies", "Favorites":"Favorites"]
        if startup == "last" || tabs[startup] != nil {
            defaults.set(tabs[startup] ?? "last", forKey: AppDefaults.startupTabKey)
        }
        guard let server else { return }
        if startup == "last", let tab = tabs[lastTab] { defaults.set(tab, forKey: "library." + server) }
        var libraries = Plex.LibrarySelection(server: server)
        libraries.tv = tv
        libraries.movies = movies
        libraries.save(server: server)
    }
    #endif
}

struct SyncSessionTransfer: Codable {
    let google: GoogleLogin?
    let key: SyncKeyTransfer?
}

struct DeviceAccounts: Codable {
    let plex: String
    let server: String
    let ani: String?
    let manual: String?
    let hostName: String?
    let preferences: DevicePreferences?
    var syncKey: SyncKeyTransfer? = nil
    var google: GoogleLogin? = nil
}

extension NWConnection {
    func sendPacket(_ data: Data) async throws {
        guard (1...32768).contains(data.count) else { throw LoginError.denied }
        let header = Data([UInt8(data.count >> 8), UInt8(data.count & 255)])
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            send(content: header + data, completion: .contentProcessed { error in
                if let error { result.resume(throwing: error) } else { result.resume() }
            })
        }
    }

    private func readBytes(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { result in
            receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { result.resume(throwing: error) }
                else if let data, data.count == count { result.resume(returning: data) }
                else { result.resume(throwing: LoginError.denied) }
            }
        }
    }

    func packet() async throws -> Data {
        let header = try await readBytes(2)
        let count = header.reduce(0) { $0 * 256 + Int($1) }
        guard (1...32768).contains(count) else { throw LoginError.denied }
        return try await readBytes(count)
    }

    func writeSecure<T: Encodable>(_ payload: T, key: SymmetricKey, step: String) async throws {
        let box = try AES.GCM.seal(JSONEncoder().encode(payload), using: key, authenticating: Data(step.utf8))
        guard let bytes = box.combined else { throw LoginError.denied }
        try await sendPacket(bytes)
    }

    func readSecure<T: Decodable>(_ type: T.Type, key: SymmetricKey, step: String) async throws -> T {
        let bytes = try await packet()
        let clear = try AES.GCM.open(.init(combined: bytes), using: key, authenticating: Data(step.utf8))
        return try JSONDecoder().decode(type, from: clear)
    }
}

#if os(tvOS)
@MainActor @Observable final class TVDeviceLink {
    var qr: UIImage?
    var number = ""
    var message = ""
    private var listener: NWListener?
    private var peer: NWConnection?
    private var transfer: Task<Void,Never>?
    private var generation = UUID()

    func stop() {
        generation = UUID()
        transfer?.cancel()
        transfer = nil
        peer?.cancel()
        peer = nil
        listener?.cancel()
        listener = nil
        qr = nil
        number = ""
    }

    func run(model: Accounts, syncSubject: String?, done: @escaping () -> Void) async {
        stop()
        message = ""
        while !Task.isCancelled {
            guard let host = TVAniPair.localIPv4(), let socket = try? NWListener(using: .tcp) else {
                message = "Connect Apple TV to your local network."
                return
            }
            let ticket = UUID()
            generation = ticket
            listener = socket
            let secret = DeviceInvite.Secret()
            let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            var invitation: DeviceInvite?
            socket.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.generation == ticket else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener?.port?.rawValue else { return }
                        let code = DeviceInvite(host: host, port: port, publicKey: secret.publicKey.rawRepresentation, salt: salt)
                        guard (try? DeviceInvite.parse(code.text)) != nil else {
                            self.message = "Use a private home network to pair."
                            return
                        }
                        invitation = code
                        self.qr = TVAniPair.qrImage(for: code.text)
                    case .failed, .waiting:
                        self.message = "Check local network access on Apple TV."
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.generation == ticket, self.peer == nil,
                          let invitation else { connection.cancel(); return }
                    self.peer = connection
                    connection.start(queue: .main)
                    self.transfer = Task {
                        let expiry = Task {
                            try? await Task.sleep(for: .seconds(8))
                            if !Task.isCancelled && self.number.isEmpty { connection.cancel() }
                        }
                        defer { expiry.cancel(); connection.cancel() }
                        do {
                            let phoneKey = try await connection.packet()
                            let key = try invitation.key(secret, peer: phoneKey)
                            let greeting = try await connection.readSecure(String.self, key: key, step: "hello")
                            guard greeting == "Miru Go", self.generation == ticket else { throw LoginError.denied }
                            self.number = String(Int.random(in: 1000...9999))
                            self.qr = nil
                            self.message = "Confirm this number in Miru Go"
                            let challenge = syncSubject.map { "key:" + $0 + ":" + self.number } ?? self.number
                            try await connection.writeSecure(challenge, key: key, step: "verify")
                            if let syncSubject {
                                let transfer = try await connection.readSecure(SyncSessionTransfer.self,key:key,step:"sync-key")
                                guard self.generation == ticket else { throw LoginError.denied }
                                if !syncSubject.isEmpty {
                                    let incomingSubject = transfer.google?.subject ?? transfer.key?.subject
                                    guard incomingSubject == syncSubject else { throw LoginError.denied }
                                }
                                guard transfer.google != nil || transfer.key != nil else { throw LoginError.denied }
                                try MiruSync.shared.installSession(transfer.google, key: transfer.key)
                                try? await connection.writeSecure("ok",key:key,step:"receipt")
                                guard self.generation == ticket else { return }
                                self.stop()
                                done()
                                return
                            }
                            let payload = try await connection.readSecure(DeviceAccounts.self, key: key, step: "accounts")
                            try Task.checkCancellation()
                            self.message = "Signing in…"
                            let servers = try await PlexAccount.servers(payload.plex)
                            guard !servers.isEmpty else { throw LoginError.noServers }
                            let profile: AniList.ViewerProfile?
                            if let token = payload.ani {
                                profile = try await AniList.viewerProfile(token)
                            } else {
                                profile = nil
                            }
                            try Task.checkCancellation()
                            guard self.generation == ticket, !model.plexBusy, !model.aniBusy else { throw LoginError.denied }
                            try Self.install(payload, model: model, servers: servers, profile: profile)
                            self.message = "Connected"
                            self.listener?.cancel()
                            try? await connection.writeSecure("ok", key: key, step: "receipt")
                            guard self.generation == ticket else { return }
                            self.stop()
                            done()
                        } catch {
                            guard self.generation == ticket else { return }
                            self.peer = nil
                            if !self.number.isEmpty {
                                self.number = ""
                                self.message = "Pairing stopped. Scan the new code to retry."
                                self.listener?.cancel()
                                self.listener = nil
                            }
                        }
                    }
                }
            }
            socket.start(queue: .main)
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, generation == ticket else { return }
                if listener == nil { break }
                if !number.isEmpty { break }
            }
            if !number.isEmpty {
                for _ in 0..<90 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, generation == ticket else { return }
                    if number.isEmpty { break }
                }
            }
            stop()
        }
    }

    private static func install(_ payload: DeviceAccounts, model: Accounts, servers: [Server], profile: AniList.ViewerProfile?) throws {
        guard model.plexToken == nil || model.plexToken == payload.plex,
              model.aniToken == nil || payload.ani == nil || model.aniToken == payload.ani else {
            throw LoginError.denied
        }
        var writes = [("plex",payload.plex)]
        if let ani = payload.ani { writes.append(("anilist",ani)) }
        var added: [String] = []
        do {
            for (service,token) in writes {
                if let existing = try Vault.read(service) {
                    guard existing == token else { throw LoginError.denied }
                } else {
                    try Vault.save(token, for: service)
                    added.append(service)
                }
            }
            try MiruSync.shared.installSession(payload.google, key: payload.syncKey)
        } catch {
            for service in added { try? Vault.save(nil, for: service) }
            throw error
        }
        let matchedServer = servers.first { $0.id == payload.server }
        payload.preferences?.apply(server: matchedServer?.id)
        if matchedServer != nil {
            UserDefaults.standard.set(payload.server, forKey:"server")
        }
        model.plexToken = payload.plex
        model.servers = servers
        if let ani = payload.ani, let profile {
            model.username = profile.name
            model.aniAvatar = profile.avatar
            model.aniError = ""
            model.aniToken = ani
        }
    }
}

struct TVDevicePanel: View {
    let model: Accounts
    var title: String = "Log in with Miru Go"
    var subtitle: String = "Settings → Connections → Pair Apple TV"
    var syncSubject: String? = nil
    let done: () -> Void
    @State private var link = TVDeviceLink()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 18) {
            Text(title).font(.system(size: 33, weight: .semibold))
            Group {
                if !link.number.isEmpty {
                    Text(link.number).font(.system(size: 88, weight: .bold, design: .rounded)).monospacedDigit()
                } else if let image = link.qr {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .padding(24).background(.white, in: RoundedRectangle(cornerRadius: 24))
                } else if link.message.isEmpty { ProgressView() }
            }.frame(width: 316, height: 316)
            Text(link.message.isEmpty ? subtitle : link.message)
                .font(.system(size: 24)).foregroundStyle(.secondary)
            Text("Use the same local network.").font(.system(size: 21)).foregroundStyle(.secondary)
        }
        .frame(width: 560)
        .multilineTextAlignment(.center)
        .task(id: phase) {
            if phase == .active { await link.run(model: model, syncSubject: syncSubject, done: done) }
            else { link.stop() }
        }
        .onDisappear { link.stop() }
    }
}
#endif

