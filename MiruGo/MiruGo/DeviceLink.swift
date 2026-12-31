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

import VisionKit
import AVFoundation

@MainActor @Observable final class GoDeviceLink {
    enum Phase { case starting, scanning, connecting, confirming, sending, done, failed }
    var phase = Phase.starting
    var number = ""
    var message = ""
    var services = ""
    private var connection: NWConnection?
    private var operation: Task<Void,Never>?
    private var timeout: Task<Void,Never>?
    private var key: SymmetricKey?
    private var payload: DeviceAccounts?
    private(set) var keyOnly = false

    func close() {
        operation?.cancel()
        operation = nil
        timeout?.cancel()
        timeout = nil
        connection?.cancel()
        connection = nil
        key = nil
        payload = nil
        keyOnly = false
        number = ""
    }

    func fail(_ text: String) {
        close()
        phase = .failed
        message = text
    }

    func scan() async {
        close()
        phase = .starting
        guard DataScannerViewController.isSupported else {
            fail("This device doesn’t support scanning. Use the sign-in buttons on your TV.")
            return
        }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard !Task.isCancelled else { return }
        guard granted, DataScannerViewController.isAvailable else {
            fail("Camera unavailable. Allow camera access for Miru Go in Settings and try again.")
            return
        }
        phase = .scanning
    }

    func found(_ text: String, accounts: Accounts) {
        guard phase == .scanning else { return }
        guard let invite = try? DeviceInvite.parse(text) else {
            fail("Scan the code beside “OR” on Miru’s Apple TV setup screen.")
            return
        }
        guard let plex = accounts.plexToken, !plex.isEmpty else {
            fail("Connect Plex on this iPhone first.")
            return
        }
        let preferred = UserDefaults.standard.string(forKey: "plex.server") ?? ""
        let server = accounts.servers.first(where: { $0.id == preferred }) ?? accounts.servers.first
        payload = DeviceAccounts(plex: plex, server: server?.id ?? "", ani: accounts.aniToken,
                                 manual: nil, hostName: nil,
                                 preferences: DevicePreferences(server: server?.id ?? ""),
                                 syncKey: MiruSync.shared.transfer(),
                                 google: MiruSync.shared.googleLogin())
        services = ["Plex", accounts.aniToken == nil ? nil : "AniList", payload?.google == nil ? nil : "Google Sync", payload?.syncKey == nil ? nil : "Sync Key"]
            .compactMap { $0 }.joined(separator: " · ")
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        let socket = NWConnection(host: .init(invite.host), port: .init(rawValue:invite.port)!, using:parameters)
        connection = socket
        phase = .connecting
        socket.start(queue: .main)
        expire(after: 20)
        operation = Task {
            do {
                let secret = DeviceInvite.Secret()
                let shared = try invite.key(secret, peer: invite.publicKey)
                try await socket.sendPacket(secret.publicKey.rawRepresentation)
                try await socket.writeSecure("Miru Go", key: shared, step: "hello")
                let response = try await socket.readSecure(String.self, key: shared, step: "verify")
                guard !Task.isCancelled, connection === socket else { return }
                var digits = response
                if response.hasPrefix("key:") {
                    let parts = response.components(separatedBy:":")
                    guard parts.count == 3 else { throw LoginError.denied }
                    let expected = parts[1]
                    let currentSubject = payload?.google?.subject ?? payload?.syncKey?.subject
                    guard let currentSubject, expected.isEmpty || expected == currentSubject else {
                        fail("Sign into the same Google account on Miru Go first.")
                        return
                    }
                    keyOnly = true
                    services = payload?.google != nil ? "Google Sync & Backup Key" : "Miru Sync key only"
                    digits = parts[2]
                }
                guard digits.count == 4, digits.allSatisfy(\.isNumber) else { throw LoginError.denied }
                guard !Task.isCancelled, connection === socket else { return }
                number = digits
                key = shared
                phase = .confirming
                expire(after: 60)
            } catch {
                if !Task.isCancelled { fail("Couldn’t reach Miru. Check local network access and scan the current code.") }
            }
        }
    }

    private func expire(after seconds: Int) {
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            fail("Pairing timed out. Check your TV before trying again.")
        }
    }

    func approve() {
        guard phase == .confirming, let connection, let key, let payload else { return }
        phase = .sending
        expire(after: 30)
        operation = Task {
            do {
                if keyOnly {
                    let session = SyncSessionTransfer(google: payload.google, key: payload.syncKey)
                    guard session.google != nil || session.key != nil else { throw LoginError.denied }
                    try await connection.writeSecure(session,key:key,step:"sync-key")
                } else {
                    try await connection.writeSecure(payload, key: key, step: "accounts")
                }
                let result = try await connection.readSecure(String.self, key: key, step: "receipt")
                guard result == "ok" else { throw LoginError.denied }
                guard !Task.isCancelled else { return }
                close()
                phase = .done
            } catch {
                if !Task.isCancelled { fail("Sign-in wasn’t confirmed. Check the TV and your connected accounts before retrying.") }
            }
        }
    }
}

private struct TVCodeScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onError: () -> Void

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: TVCodeScanner
        init(_ parent: TVCodeScanner) { self.parent = parent }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                if let value = code.payloadStringValue {
                    dataScanner.stopScanning()
                    parent.onScan(value)
                    return
                }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.onError()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { onError() }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.delegate = nil
        controller.stopScanning()
    }
}

struct ConnectTVSheet: View {
    let accounts: Accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var link = GoDeviceLink()

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                switch link.phase {
                case .starting: ProgressView()
                case .scanning:
                    TVCodeScanner(onScan: { link.found($0, accounts: accounts) },
                                  onError: { link.fail("Camera unavailable. Try again.") })
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                    Text("Scan the Miru pairing code on your Apple TV. Both devices need to be on the same network.")
                        .font(.subheadline).foregroundStyle(.secondary)
                case .connecting: ProgressView("Connecting to Miru…")
                case .confirming:
                    Image(systemName: "appletv").font(.largeTitle)
                    Text("Does this match your TV?").font(.title2.bold())
                    Text(link.number).font(.system(size: 56, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(link.keyOnly ? "Only approve if your own TV displays this number. It will be able to decrypt your backup." : "Only approve if you see this number on your own Apple TV. Share these sign-ins, preferences and any listed backup key.")
                    Text(link.services).font(.subheadline.bold())
                    Button("Match and Sign In") { link.approve() }.primaryAction()
                case .sending: ProgressView("Signing in on Apple TV…")
                case .done:
                    Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(.green)
                    Text("Apple TV connected").font(.title2.bold())
                case .failed:
                    Text(link.message)
                    Button("Scan Again") { Task { await link.scan() } }.primaryAction()
                }
            }
            .padding(22)
            .multilineTextAlignment(.center)
            .navigationTitle("Connect a New Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(link.phase == .done ? "Done" : "Cancel") { link.close(); dismiss() }
                }
            }
        }
        .task { await link.scan() }
        .onDisappear { link.close() }
        .onChange(of: scene) { _, phase in
            if phase == .background && link.phase != .done { link.fail("Pairing paused. Scan again to reconnect.") }
        }
    }
}
