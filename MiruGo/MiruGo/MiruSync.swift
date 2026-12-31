import SwiftUI
import CryptoKit

struct SyncKeyTransfer: Codable {
    let subject: String
    let code: String

    static func encode(_ key:SymmetricKey) -> String {
        key.withUnsafeBytes { Data($0).base64EncodedString() }
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"=",with:"")
    }
    static func decode(_ input:String) -> SymmetricKey? {
        let raw = input.filter { !$0.isWhitespace }.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        guard raw.count == 43, let data = Data(base64Encoded: raw + "="), data.count == 32 else { return nil }
        return SymmetricKey(data:data)
    }
    static func name(_ subject:String) -> String { "sync.key." + subject }
    func install() throws {
        guard !subject.isEmpty, subject.count <= 255, Self.decode(code) != nil else { throw SyncIssue("Invalid recovery key.") }
        let service = Self.name(subject)
        if let current = try Vault.read(service), current != code {
            throw SyncIssue("This device has a different key. Use the recovery code in Miru Sync.")
        }
        try Vault.save(code,for:service)
    }
}

@MainActor @Observable final class MiruSync {
    static let shared = MiruSync()
    private static let loginService = "sync.google"
    private var login:GoogleLogin?
    private var access:String?
    private var expires = Date.distantPast
    private var job:Task<Void,Never>?
    private var runID = UUID()
    private var lastInput:[String:String]?
    private var lastAttempt = Date.distantPast
    private var writer = ""
    private var retryAfter = Date.distantPast
    private var recoveryCandidate: String?
    var conflictingServices = ""
    var needsKey = false
    var needsLogin = false
    var busy = false
    var message = ""
    var deviceCode = ""
    var verificationURL = ""
    var lastSync: Date?
    var revision = 0
    var subject:String? { login?.subject }
    var email:String? { login?.email }
    var picture:URL? { login?.picture }
    #if os(iOS)
    private let browser = GoogleBrowser()
    #endif

    private init() {
        if let saved = try? Vault.read(Self.loginService) {
            login = try? JSONDecoder().decode(GoogleLogin.self,from:Data(saved.utf8))
        }
    }

    func transfer() -> SyncKeyTransfer? {
        guard !needsKey, let login, let code = try? Vault.read(SyncKeyTransfer.name(login.subject)) else { return nil }
        return SyncKeyTransfer(subject:login.subject,code:code)
    }

    func googleLogin() -> GoogleLogin? { login }

    func installSession(_ incoming:GoogleLogin?, key:SyncKeyTransfer?) throws {
        if let incoming {
            if let old = login, incoming.subject != old.subject {
                throw SyncIssue("Choose the same Google account or disconnect it first.")
            }
            if let key, key.subject != incoming.subject {
                throw SyncIssue("Google account and backup key don’t match.")
            }
            try key?.install()
            try Vault.save(String(decoding:try JSONEncoder().encode(incoming),as:UTF8.self),for:Self.loginService)
            login = incoming
            access = nil
            expires = .distantPast
            needsLogin = false
            retryAfter = .distantPast
            if key != nil { needsKey = false }
            return
        }
        try key?.install()
        if key != nil { needsKey = false }
    }

    func cancel() {
        runID = UUID()
        job?.cancel()
        job = nil
        #if os(iOS)
        browser.cancel()
        #endif
        busy = false
        deviceCode = ""
        verificationURL = ""
        recoveryCandidate = nil
    }

    func disconnect() {
        cancel()
        do {
            try Vault.save(nil,for:Self.loginService)
            conflictingServices = ""
            login = nil
            access = nil
            retryAfter = .distantPast
            needsKey = false
            needsLogin = false

            lastInput = nil
            message = ""
            lastSync = nil
        } catch { message = error.localizedDescription }
    }

    func automatic(_ accounts:Accounts, foreground:Bool = false) {
        guard let login, conflictingServices.isEmpty, !needsKey, !needsLogin, !busy, !accounts.restoring,
              !accounts.plexBusy, !accounts.aniBusy, Date() >= retryAfter else { return }
        if !foreground && Date().timeIntervalSince(lastAttempt) < 120 {
            guard let current = try? Self.snapshot(), current != lastInput else { return }
        }
        guard login.subject != "" else { return }
        start(accounts)
    }

    func start(_ accounts:Accounts, authorize:Bool = false, recovery:String? = nil, acceptBackup:Bool = false) {
        guard !busy else { return }
        if let recovery, SyncKeyTransfer.decode(recovery) == nil {
            message = "Check the 43-character recovery code."; return
        }
        recoveryCandidate = recovery?.filter { !$0.isWhitespace }
        busy = true
        message = ""
        let run = UUID()
        runID = run
        lastAttempt = Date()
        job = Task {
            defer {
                if runID == run {
                    busy = false
                    recoveryCandidate = nil
                    verificationURL = ""
                    deviceCode = ""
                }
            }
            do {
                if authorize {
                    #if os(iOS)
                    let token = try await browser.signIn()
                    let account = try await GoogleAPI.identify(token)
                    try Task.checkCancellation()
                    guard runID == run else { return }
                    if let old = login, account.subject != old.subject {
                        throw SyncIssue("Choose the same Google account or disconnect it first.")
                    }
                    try Vault.save(String(decoding:try JSONEncoder().encode(account),as:UTF8.self),for:Self.loginService)
                    login = account
                    access = token.access_token
                    expires = Date().addingTimeInterval(3000)
                    needsLogin = false
                    deviceCode = ""
                    #else
                    throw SyncIssue("Connect Google from Miru Go on your iPhone using the QR code.")
                    #endif
                }
                guard let login else { return }
                try await synchronize(login,accounts:accounts,acceptBackup:acceptBackup)
                try Task.checkCancellation()
                lastSync = Date()
                retryAfter = .distantPast
            } catch {
                guard runID == run, !Task.isCancelled else { return }
                retryAfter = Date().addingTimeInterval(45)
                if case SyncDrive.Failure.expired = error { access = nil; needsLogin = true; message = "Reconnect Google to continue syncing."; return }
                message = (error as? SyncIssue)?.message ?? "Sync couldn’t finish. Check your connection and try again."
            }
        }
    }

    private func synchronize(_ login:GoogleLogin, accounts:Accounts, acceptBackup:Bool) async throws {
        if access == nil || Date() >= expires {
            let reply = try await GoogleAPI.token(["refresh_token":login.refresh,"grant_type":"refresh_token"])
            try Task.checkCancellation()
            guard let token = reply.access_token else {
                needsLogin = true
                throw SyncIssue("Google authorization expired. Reconnect Google to continue.")
            }
            access = token
            expires = Date().addingTimeInterval(3000)
        }
        guard let access else { return }
        if login.picture == nil, let pic = await GoogleAPI.fetchPicture(access: access) {
            let updated = GoogleLogin(subject: login.subject, email: login.email, refresh: login.refresh, picture: pic)
            if let bytes = try? JSONEncoder().encode(updated) {
                try? Vault.save(String(decoding: bytes, as: UTF8.self), for: Self.loginService)
            }
            self.login = updated
        }
        let drive = SyncDrive(access:access)
        let files = try await drive.files()
        let subject = login.subject
        if writer.isEmpty {
            if let known = try Vault.read("sync.writer") { writer = known }
            else {
                writer = UUID().uuidString
                try Vault.save(writer,for:"sync.writer")
            }
        }
        let fileName = "miru-v2-" + writer + ".json"
        let baselineKey = "sync.previous.v2." + subject + "." + writer
        let defaults = UserDefaults.standard
        var merged = SyncRecord()
        var own:SyncRecord?
        for file in files {
            let data = try await drive.download(file)
            guard let remote = try? SyncRecord.open(data,account:subject) else { continue }
            merged.merge(remote)
            if file.name == fileName { own = remote }
        }
        try Task.checkCancellation()
        needsKey = false
        let previous = files.isEmpty ? nil : defaults.data(forKey:baselineKey).flatMap { try? SyncRecord.open($0,account:subject) }
        let local = try Self.snapshot()
        merged.capture(local,previous:previous,writer:writer,now:Date().timeIntervalSince1970)
        let conflicts = Self.services.filter { service in
            previous == nil && local[service] != nil && merged.fields[service] != nil && local[service] != merged.fields[service]?.value
        }.map(Self.serviceName).joined(separator:", ")
        if !conflicts.isEmpty && (!acceptBackup || conflictingServices != conflicts) {
            conflictingServices = conflicts
            throw SyncIssue("This device has different sign-ins for " + conflicts + ".")
        }
        conflictingServices = ""
        // A failed read/decryption must never be interpreted as a new, empty vault.
        guard !accounts.plexBusy, !accounts.aniBusy, !accounts.restoring else {
            throw SyncIssue("Waiting for account sign-in to finish. Try Sync Now shortly.")
        }
        if own != merged {
            let payload = try merged.encoded(account:subject)
            try await drive.save(payload,name:fileName,existing:files.first { $0.name == fileName })
        }
        try Task.checkCancellation()
        guard !accounts.plexBusy, !accounts.aniBusy, !accounts.restoring, try Self.snapshot() == local else {
            lastInput = nil
            throw SyncIssue("Settings changed while syncing. Retrying automatically.")
        }
        try apply(merged,local:local,accounts:accounts)
        defaults.set(try merged.encoded(account:subject),forKey:baselineKey)
        lastInput = try Self.snapshot()
    }

    static let services = ["plex","anilist"]
    static func serviceName(_ key:String) -> String {
        key == "plex" ? "Plex" : "AniList"
    }
    #if os(iOS)
    private static let serverKey = "plex.server"
    #else
    private static let serverKey = "server"
    #endif
    static func snapshot() throws -> [String:String] {
        let defaults = UserDefaults.standard
        var result = [
            "audio":AppDefaults.preferredAudio, "subs":AppDefaults.preferredSubtitle,
            "next":String(AppDefaults.autoPlayNext), "tracking":String(AppDefaults.autoAniList),
            "theme":String(AppDefaults.themeMusic), "missing":String(AppDefaults.showMissingEpisodes),
            "launch":AppDefaults.startupTab == "TV" ? "Television" : AppDefaults.startupTab
        ]
        for service in services { result[service] = try Vault.read(service) }
        if let server = defaults.string(forKey:serverKey), !server.isEmpty { result["server"] = server }
        for (key,value) in defaults.dictionaryRepresentation() {
            if key.hasPrefix("match."), let id = value as? Int, id > 0 { result[key] = String(id) }
            if key.hasPrefix("plex.sections."), let choices = value as? [String:String] {
                for kind in ["show","movie"] { result[kind + "." + key] = choices[kind] }
            }
        }
        return result
    }

    private func apply(_ record:SyncRecord,local:[String:String],accounts:Accounts) throws {
        let defaults = UserDefaults.standard
        var refresh = false
        var changed = false
        for (key,field) in record.fields where local[key] != field.value {
            let value = field.value
            if Self.services.contains(key) {
                try Vault.save(value,for:key)
                changed = true
                continue
            }
            switch key {
            case "audio": defaults.set(value,forKey:AppDefaults.audioKey)
            case "subs": defaults.set(value,forKey:AppDefaults.subtitleKey)
            case "launch":
                #if os(iOS)
                defaults.set(value == "Television" ? "TV" : value,forKey:AppDefaults.startupTabKey)
                #else
                defaults.set(value,forKey:AppDefaults.startupTabKey)
                #endif
            case "next": defaults.set(value == "true",forKey:AppDefaults.autoPlayNextKey)
            case "tracking": defaults.set(value == "true",forKey:AppDefaults.autoAniListKey)
            case "theme": defaults.set(value == "true",forKey:AppDefaults.themeMusicKey)
            case "missing": defaults.set(value == "true",forKey:AppDefaults.missingEpisodesKey)
            case "server": defaults.set(value,forKey:Self.serverKey)
            default:
                if key.hasPrefix("match.") {
                    defaults.set(value.flatMap(Int.init),forKey:key)
                    refresh = true
                } else if key.hasPrefix("show.plex.sections.") || key.hasPrefix("movie.plex.sections.") {
                    let parts = key.split(separator:".",maxSplits:1)
                    let libraryKey = String(parts[1])
                    var choices = defaults.dictionary(forKey:libraryKey) as? [String:String] ?? [:]
                    choices[String(parts[0])] = value
                    defaults.set(choices,forKey:libraryKey)
                    refresh = true
                }
            }
        }
        if changed {
            let values = record.values
            if accounts.plexToken != values["plex"] {
                accounts.servers = []
                accounts.plexUsername = ""
                accounts.plexAvatar = nil
                accounts.plexToken = values["plex"]
                defaults.set(accounts.plexToken != nil,forKey:"onboarding.done")
                if accounts.plexToken != nil { accounts.connect() }
            }
            if accounts.aniToken != values["anilist"] {
                accounts.username = ""
                accounts.aniAvatar = nil
                accounts.aniToken = values["anilist"]
                if accounts.aniToken != nil { accounts.connectAni(nil) }
            }
        }
        if refresh || changed { revision += 1 }
    }
}
