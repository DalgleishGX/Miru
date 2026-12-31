import Foundation
#if os(macOS)
import AppKit
import AuthenticationServices
#else
import Network
import UIKit
import CoreImage.CIFilterBuiltins
#endif
import Security

enum Vault {
    static func key(_ service: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"com.dalgleishgx.miru.public",
         kSecAttrAccount as String:service]
    }
    static func read(_ service: String) throws -> String? {
        var query = key(service)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw LoginError.keychain }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String?, for service: String) throws {
        var query = key(service)
        guard let token else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginError.keychain }
            return
        }
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if status == errSecSuccess { return }
        if service.hasPrefix("sync.") {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        query[kSecValueData as String] = data
        guard status == errSecItemNotFound, SecItemAdd(query as CFDictionary,nil) == errSecSuccess else { throw LoginError.keychain }
    }
}

enum LoginError: LocalizedError {
    case keychain, denied, timeout, unavailable, noServers
    var errorDescription: String? {
        switch self {
        case .keychain: "Couldn’t access Miru’s login in Keychain. Check Keychain permissions."
        case .denied: "Sign-in didn’t complete. Please try again."
        case .timeout: "Plex sign-in expired. Please try again."
        case .unavailable: "Couldn’t reach this server securely. Check Plex remote access or choose another server."
        case .noServers: "No accessible Plex servers found. Check server sharing or refresh."
        }
    }
}

struct Server: Decodable, Identifiable {
    struct Connection: Decodable { let uri: String; let local: Bool; let relay: Bool? }
    let name, clientIdentifier, provides: String
    let accessToken: String?
    let connections: [Connection]?
    var id: String { clientIdentifier }

    func connect() async throws -> (Plex,[Plex.Section]) {
        guard let accessToken else { throw LoginError.unavailable }
        let options = (connections ?? []).sorted { a,b in
            func rank(_ c: Connection) -> Int { c.relay == true ? 2 : c.local ? 0 : 1 }
            return rank(a) < rank(b)
        }
        for option in options {
            try Task.checkCancellation()
            guard let client = try? Plex(address: option.uri, token: accessToken, isLocal: option.local && option.relay != true) else { continue }
            if let (sections, machine) = try? await client.libraries(all:true), machine == id {
                return (client,sections)
            }
        }
        throw LoginError.unavailable
    }
}

enum PlexAccount {
    struct Pin: Decodable { let id: Int; let code: String; let authToken: String? }
    static let identifier: String = {
        let id = UserDefaults.standard.string(forKey:"clientID") ?? UUID().uuidString
        UserDefaults.standard.set(id,forKey:"clientID")
        return id
    }()
    static func ask<T:Decodable>(_ path:String, token:String? = nil, post:Bool = false) async throws -> T {
        let host = path.hasPrefix("resources?") ? "clients.plex.tv" : "plex.tv"
        var r = URLRequest(url:URL(string:"https://\(host)/api/v2/" + path)!,timeoutInterval:20)
        r.httpMethod = post ? "POST" : "GET"
        r.setValue("application/json",forHTTPHeaderField:"Accept")
        r.setValue(identifier,forHTTPHeaderField:"X-Plex-Client-Identifier")
        r.setValue("Miru",forHTTPHeaderField:"X-Plex-Product")
        #if os(tvOS)
        r.setValue("tvOS",forHTTPHeaderField:"X-Plex-Platform")
        #else
        r.setValue("macOS",forHTTPHeaderField:"X-Plex-Platform")
        #endif
        r.setValue("0.7",forHTTPHeaderField:"X-Plex-Version")
        r.setValue(token,forHTTPHeaderField:"X-Plex-Token")
        let (bytes,response) = try await Plex.session.data(for:r)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw LoginError.denied }
        return try JSONDecoder().decode(T.self,from:bytes)
    }
    @MainActor static func signIn(showCode:(String)->Void = { _ in }) async throws -> String {
        #if os(macOS)
        let pin: Pin = try await ask("pins?strong=true",post:true)
        try Task.checkCancellation()
        var params = URLComponents()
        params.queryItems = [URLQueryItem(name:"clientID",value:identifier),URLQueryItem(name:"code",value:pin.code),URLQueryItem(name:"context[device][product]",value:"Miru")]
        guard let fragment = params.percentEncodedQuery, let url = URL(string:"https://app.plex.tv/auth#?" + fragment),
              NSWorkspace.shared.open(url) else { throw LoginError.denied }
        #else
        let pin: Pin = try await ask("pins?strong=false",post:true)
        try Task.checkCancellation()
        showCode(pin.code)
        #endif
        for _ in 0..<150 {
            try await Task.sleep(for:.seconds(2))
            let result: Pin = try await ask("pins/\(pin.id)")
            if let token = result.authToken, !token.isEmpty { return token }
        }
        throw LoginError.timeout
    }
    static func servers(_ token:String) async throws -> [Server] {
        let resources:[Server] = try await ask("resources?includeHttps=1&includeRelay=1&includeIPv6=1",token:token)
        return resources.filter { $0.provides.split(separator:",").contains("server") && $0.accessToken != nil }
    }
    struct Profile: Decodable {
        let username: String?
        let title: String?
        let thumb: URL?
        var displayName: String {
            let trimmedTitle = title?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            if !trimmedTitle.isEmpty { return trimmedTitle }
            return username?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        }
    }
    static func profile(_ token:String) async throws -> Profile {
        try await ask("user",token:token)
    }
}

#if os(macOS)
@MainActor
final class AniLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var window: NSWindow?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window! }

    func start(_ id: String) async throws -> String {
        guard session == nil, let anchor = NSApp.keyWindow, let number = Int(id), number > 0 else { throw LoginError.denied }
        window = anchor
        let state = UUID().uuidString
        let url = URL(string:"https://anilist.co/api/v2/oauth/authorize?client_id=\(number)&response_type=token&state=\(state)")!
        defer { session = nil; window = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url:url,callbackURLScheme:"miru") { callback,_ in
                guard let callback, let token = Self.parse(callback,state:state) else {
                    continuation.resume(throwing:LoginError.denied)
                    return
                }
                continuation.resume(returning:token)
            }
            session = auth
            auth.presentationContextProvider = self
            if !auth.start() { continuation.resume(throwing:LoginError.denied) }
        }
    }
    nonisolated static func parse(_ url:URL,state:String) -> String? {
        guard url.scheme == "miru", url.host == "oauth", url.path == "/anilist",
              let fragment = URLComponents(url:url,resolvingAgainstBaseURL:false)?.percentEncodedFragment,
              let items = URLComponents(string:"?" + fragment)?.queryItems,
              items.first(where:{$0.name == "state"})?.value == state,
              let token = items.first(where:{$0.name == "access_token"})?.value, !token.isEmpty else { return nil }
        return token
    }
}
#endif

enum AniTokenParser {
    nonisolated static func extract(from raw:String) -> String? {
        var trimmed = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        if trimmed.lowercased().hasPrefix("bearer ") {
            trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        if trimmed.contains("access_token=") {
            if let fragment = URLComponents(string:trimmed)?.percentEncodedFragment,
               let items = URLComponents(string:"?" + fragment)?.queryItems,
               let token = items.first(where:{ $0.name == "access_token" })?.value, !token.isEmpty {
                return token
            }
            if let items = URLComponents(string:"?" + trimmed.replacingOccurrences(of:"#",with:"&"))?.queryItems,
               let token = items.first(where:{ $0.name == "access_token" })?.value, !token.isEmpty {
                return token
            }
        }
        if trimmed.contains("?code=") || trimmed.contains("&code=") { return nil }
        guard trimmed.count >= 20, !trimmed.contains(where:\.isWhitespace), !trimmed.allSatisfy(\.isNumber) else { return nil }
        return trimmed
    }

    nonisolated static func validationHint(for raw:String) -> String {
        let trimmed = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if trimmed.isEmpty { return "Paste your AniList token first." }
        if trimmed.allSatisfy(\.isNumber) { return "That looks like a Client ID, not an access token. Tap Authorize first." }
        if trimmed.contains("?code=") || trimmed.contains("&code=") {
            return "That’s an authorization code, not a token. Make sure response_type=token is used."
        }
        if trimmed.contains("://") && !trimmed.contains("access_token=") {
            return "That URL doesn’t contain access_token=. Make sure you authorize using the link above."
        }
        return "Could not find a valid AniList access token. Copy the full token or #access_token= URL."
    }

    nonisolated static func formatDiagnostic(for token:String) -> String {
        let dots = token.filter { $0 == "." }.count
        let prefix = token.hasPrefix("eyJ")
        if token.count < 200 {
            return "(\(token.count) chars — too short; AniList access tokens are ~900+ chars starting with eyJ. Make sure you didn’t copy a secret, code, or partial string.)"
        }
        if dots != 2 || !prefix {
            return "(\(token.count) chars, \(dots) dots, startsWithEyJ: \(prefix) — expected a 3-part JWT starting with eyJ.)"
        }
        return "(\(token.count) chars, valid JWT shape — token may be expired, revoked, or malformed.)"
    }
}

#if os(tvOS)
@MainActor
final class TVAniPair {
    struct Result {
        let token:String
        let username:String
        let clientID:String?
    }
    private var listener:NWListener?
    private var continuation:CheckedContinuation<Result,Error>?
    private var secret = ""
    private var finished = false

    func start(defaultClientID:String, onReady:@escaping (URL) -> Void) async throws -> Result {
        stop()
        guard let ip = Self.localIPv4() else { throw LoginError.unavailable }
        let code = UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
        secret = code
        finished = false

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let server = try NWListener(using:params,on:.any)
        listener = server

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                continuation = cont
                server.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, !self.finished else { return }
                        switch state {
                        case .ready:
                            if let port = server.port?.rawValue,
                               let url = URL(string:"http://\(ip):\(port)/pair/\(code)") {
                                onReady(url)
                            } else {
                                self.finish(throwing:LoginError.unavailable)
                            }
                        case .failed:
                            self.finish(throwing:LoginError.unavailable)
                        default: break
                        }
                    }
                }
                server.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        self?.handle(connection,clientID:defaultClientID)
                    }
                }
                server.start(queue:.main)

                // Expire pairing session after 5 minutes.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for:.seconds(300))
                    guard let self, !self.finished, self.secret == code else { return }
                    self.finish(throwing:LoginError.timeout)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(throwing:CancellationError())
            }
        }
    }

    func stop() {
        finished = true
        listener?.cancel()
        listener = nil
        continuation = nil
    }

    private func finish(returning result:Result) {
        guard !finished else { return }
        finished = true
        let cont = continuation
        continuation = nil
        listener?.cancel()
        listener = nil
        cont?.resume(returning:result)
    }

    private func finish(throwing error:Error) {
        guard !finished else { return }
        finished = true
        let cont = continuation
        continuation = nil
        listener?.cancel()
        listener = nil
        cont?.resume(throwing:error)
    }

    private func handle(_ connection:NWConnection, clientID:String) {
        connection.start(queue:.main)
        receiveHTTP(connection,buffer:Data(),clientID:clientID)
    }

    private func receiveHTTP(_ connection:NWConnection, buffer:Data, clientID:String) {
        connection.receive(minimumIncompleteLength:1,maximumLength:32768) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                var combined = buffer
                if let data { combined.append(data) }
                if let headerEnd = combined.range(of:Data("\r\n\r\n".utf8)) {
                    let headerText = String(decoding:combined[..<headerEnd.lowerBound],as:UTF8.self)
                    let lines = headerText.components(separatedBy:"\r\n")
                    let requestLine = lines.first ?? ""
                    let contentLength = lines.compactMap { line -> Int? in
                        let lower = line.lowercased()
                        guard lower.hasPrefix("content-length:") else { return nil }
                        return Int(line.dropFirst("content-length:".count).trimmingCharacters(in:.whitespaces))
                    }.first ?? 0
                    let bodyStart = headerEnd.upperBound
                    let body = combined[bodyStart...]
                    if body.count < contentLength && !isComplete && error == nil {
                        self.receiveHTTP(connection,buffer:combined,clientID:clientID)
                        return
                    }
                    self.route(requestLine:requestLine,body:Data(body),clientID:clientID,connection:connection)
                } else if isComplete || error != nil || combined.count > 65536 {
                    connection.cancel()
                } else {
                    self.receiveHTTP(connection,buffer:combined,clientID:clientID)
                }
            }
        }
    }

    private func route(requestLine:String, body:Data, clientID:String, connection:NWConnection) {
        let parts = requestLine.split(separator:" ")
        guard parts.count >= 2 else { send(connection,status:"400 Bad Request",type:"text/plain",body:"Invalid request"); return }
        let method = String(parts[0])
        let path = String(parts[1])
        let basePath = "/pair/\(secret)"

        if method == "GET" && path == basePath {
            send(connection,status:"200 OK",type:"text/html; charset=utf-8",body:Self.htmlPage(basePath:basePath,clientID:clientID))
        } else if method == "POST" && path == "\(basePath)/token" {
            struct Payload:Decodable { let token:String; let clientID:String? }
            let payload = try? JSONDecoder().decode(Payload.self,from:body)
            let raw = payload?.token ?? String(decoding:body,as:UTF8.self)
            let submittedClient = payload?.clientID?.filter(\.isNumber)
            guard let token = AniTokenParser.extract(from:raw) else {
                send(connection,status:"400 Bad Request",type:"text/plain; charset=utf-8",body:AniTokenParser.validationHint(for:raw))
                return
            }
            Task { @MainActor [weak self] in
                do {
                    let username = try await AniList.viewer(token)
                    guard let self, !self.finished else { connection.cancel(); return }
                    self.send(connection,status:"200 OK",type:"text/plain; charset=utf-8",body:"Connected as \(username)! You can close this page.")
                    try? await Task.sleep(for:.milliseconds(200))
                    self.finish(returning:Result(token:token,username:username,clientID:submittedClient?.isEmpty == false ? submittedClient : nil))
                } catch {
                    let message = error.localizedDescription + " " + AniTokenParser.formatDiagnostic(for:token)
                    self?.send(connection,status:"400 Bad Request",type:"text/plain; charset=utf-8",body:message)
                }
            }
        } else {
            send(connection,status:"404 Not Found",type:"text/plain",body:"Not found")
        }
    }

    private func send(_ connection:NWConnection, status:String, type:String, body:String) {
        let payload = Data(body.utf8)
        let response = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var full = Data(response.utf8)
        full.append(payload)
        connection.send(content:full,completion:.contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func htmlPage(basePath:String, clientID:String) -> String {
        let escapedClient = clientID.filter(\.isNumber)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Connect AniList to Miru</title>
        <style>
          body{margin:0;padding:24px 18px;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif;background:#fff;color:#111;line-height:1.5}
          main{max-width:440px;margin:0 auto}
          h1{font-size:20px;font-weight:600;margin:0 0 12px}
          p{font-size:14px;margin:8px 0;color:#222}
          .muted{font-size:12px;color:#555}
          label{display:block;font-size:13px;font-weight:600;margin:18px 0 6px}
          input,textarea{width:100%;box-sizing:border-box;border:1px solid #bbb;border-radius:4px;background:#fff;color:#111;padding:10px;font-size:15px;font-family:inherit}
          button,a.btn{display:block;width:100%;box-sizing:border-box;text-align:center;margin-top:12px;padding:11px;border-radius:4px;border:1px solid #111;font-size:14px;font-weight:600;cursor:pointer;text-decoration:none}
          .primary{background:#111;color:#fff}
          .secondary{background:#fff;color:#111}
          .row{display:flex;gap:8px;align-items:center;margin:6px 0 10px}
          .row code{flex:1;padding:8px;border:1px solid #ddd;border-radius:4px;background:#f7f7f7;font-size:12px;word-break:break-all}
          .row button{width:auto;margin:0;padding:8px 12px;font-size:12px}
          ol{padding-left:20px;margin:8px 0 12px;font-size:14px;color:#222}
          ol li{margin:4px 0}
          code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}
          a{color:#111}
          .ok{color:#166534;font-weight:600;margin-top:12px;font-size:14px}
          .err{color:#b91c1c;font-weight:600;margin-top:12px;font-size:14px}
          hr{border:0;border-top:1px solid #e5e5e5;margin:18px 0}
        </style>
        </head>
        <body>
        <main>
          <h1>Connect AniList to Miru</h1>
          <ol>
            <li>Open <a href="https://anilist.co/settings/developer" target="_blank" rel="noopener">AniList</a> in a web browser.</li>
            <li>Go to <b>Settings → Developer → Create New Client</b>.</li>
            <li>Paste this URL into <b>Redirect URL</b> and save:</li>
          </ol>
          <div class="row">
            <code>https://anilist.co/api/v2/oauth/pin</code>
            <button type="button" class="secondary" onclick="copyPin(this)">Copy</button>
          </div>
          <hr>
          <label for="cid">Client ID (numbers only)</label>
          <input id="cid" inputmode="numeric" placeholder="12345" value="\(escapedClient)">
          <a id="auth" class="btn secondary" href="#" target="_blank" rel="noopener">Authorize on AniList</a>
          <p class="muted">Opens in a new tab. Copy the full token (starts with <code>eyJ</code>), close the tab, and paste it below.</p>
          <label for="tok">Access token</label>
          <textarea id="tok" rows="3" placeholder="Paste token or full #access_token=... URL"></textarea>
          <button class="btn primary" type="button" onclick="sendToken()">Connect Apple TV</button>
          <div id="msg"></div>
        </main>
        <script>
        const cidEl = document.getElementById('cid');
        const authEl = document.getElementById('auth');
        function syncAuthLink() {
          const id = cidEl.value.trim();
          if (/^[0-9]+$/.test(id)) {
            authEl.href = 'https://anilist.co/api/v2/oauth/authorize?client_id=' + encodeURIComponent(id) + '&response_type=token';
            authEl.style.opacity = '1';
          } else {
            authEl.href = '#';
            authEl.style.opacity = '0.5';
          }
        }
        try {
          if (!cidEl.value && localStorage.getItem('miruAniTVClient')) {
            cidEl.value = localStorage.getItem('miruAniTVClient');
          }
        } catch (e) {}
        syncAuthLink();
        cidEl.addEventListener('input', () => {
          syncAuthLink();
          try { localStorage.setItem('miruAniTVClient', cidEl.value.trim()); } catch (e) {}
        });
        authEl.addEventListener('click', (e) => {
          if (!/^[0-9]+$/.test(cidEl.value.trim())) {
            e.preventDefault();
            const msg = document.getElementById('msg');
            msg.className = 'err';
            msg.textContent = 'Enter a valid numeric Client ID first.';
          }
        });
        function copyPin(btn) {
          const text = 'https://anilist.co/api/v2/oauth/pin';
          if (navigator.clipboard) {
            navigator.clipboard.writeText(text).then(() => { btn.textContent = 'Copied'; setTimeout(() => btn.textContent = 'Copy', 1500); });
          } else {
            const ta = document.createElement('textarea'); ta.value = text; document.body.appendChild(ta); ta.select();
            document.execCommand('copy'); ta.remove(); btn.textContent = 'Copied'; setTimeout(() => btn.textContent = 'Copy', 1500);
          }
        }
        async function sendToken() {
          const raw = document.getElementById('tok').value.trim();
          const id = cidEl.value.trim();
          const msg = document.getElementById('msg');
          if (!raw) { msg.className='err'; msg.textContent='Paste your token first.'; return; }
          msg.className=''; msg.textContent='Verifying with AniList…';
          try {
            const r = await fetch('\(basePath)/token', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({token:raw,clientID:id}) });
            const text = await r.text();
            msg.className = r.ok ? 'ok' : 'err';
            msg.textContent = text;
          } catch (e) {
            msg.className='err'; msg.textContent='Could not reach Apple TV. Check you are on the same Wi-Fi.';
          }
        }
        </script>
        </body>
        </html>
        """
    }

    static func qrImage(for string:String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by:CGAffineTransform(scaleX:10,y:10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled,from:scaled.extent) else { return nil }
        return UIImage(cgImage:cgImage)
    }

    static func localIPv4() -> String? {
        var addrList:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrList) == 0, let first = addrList else { return nil }
        defer { freeifaddrs(addrList) }
        var fallback:String?
        var ptr:UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating:0,count:Int(NI_MAXHOST))
                if getnameinfo(addr,socklen_t(addr.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST) == 0 {
                    let ip = String(cString:host)
                    let name = String(cString:current.pointee.ifa_name)
                    if name == "en0" { return ip }
                    if fallback == nil && !ip.hasPrefix("169.254.") { fallback = ip }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallback
    }
}
#endif
