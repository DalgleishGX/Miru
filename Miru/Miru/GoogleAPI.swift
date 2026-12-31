import Foundation
import CryptoKit
#if os(iOS)
import AuthenticationServices
#endif

struct SyncIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct GoogleLogin: Codable {
    let subject: String
    let email: String
    let refresh: String
    var picture: URL? = nil
}

// Only Google's OAuth and Drive endpoints receive requests. Never forward a token
// through a redirect, log a response body, or cache account data on disk.
private final class SyncTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum GoogleAPI {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 25
        return URLSession(configuration:config, delegate:SyncTransport(), delegateQueue:nil)
    }()
    // Public native OAuth client ID (Google allows refreshing tokens issued to
    // this iOS client from both Miru Go and Apple TV).
    static let client = "715980224649-irui7kib5ntpojo0v7brusageanb440n.apps.googleusercontent.com"
    static let scheme = "com.googleusercontent.apps.715980224649-irui7kib5ntpojo0v7brusageanb440n"
    static let scopes = "openid email https://www.googleapis.com/auth/drive.appdata"

    static func encoded(_ input: [String:String]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        return input.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")
        }.joined(separator:"&")
    }

    struct Token: Decodable {
        let access_token, refresh_token, error: String?
    }

    static func post<T: Decodable>(_ path: String, fields: [String:String]) async throws -> T {
        var request = URLRequest(url: URL(string:"https://oauth2.googleapis.com/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(encoded(fields).utf8)
        let (bytes,response) = try await session.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode
        return try decodeReply(bytes, status:status ?? 0, devicePoll:fields["device_code"] != nil)
    }

    static func decodeReply<T:Decodable>(_ bytes:Data, status:Int, devicePoll:Bool) throws -> T {
        let decoder = JSONDecoder()
        if status == 200 { return try decoder.decode(T.self,from:bytes) }
        let reason = (try? decoder.decode(Token.self,from:bytes))?.error
        // Google returns 428 while the user enters the code and 403 for slow_down.
        // Only these explicit states should keep a pending device login alive.
        if devicePoll, let reason {
            switch (status,reason) {
            case (428,"authorization_pending"), (400,"authorization_pending"),
                 (403,"slow_down"), (400,"slow_down"):
                return try decoder.decode(T.self,from:bytes)
            case (_,"access_denied"): throw SyncIssue("Google sign-in was declined. Try again with an authorized test account.")
            case (_,"expired_token"), (_,"invalid_grant"): throw SyncIssue("The Google code expired or was already used. Request a new code.")
            default: break
            }
        }
        if !devicePoll, status == 400, reason == "invalid_grant", T.self == Token.self {
            return try decoder.decode(T.self,from:bytes)
        }
        switch reason {
        case "invalid_client", "unauthorized_client": throw SyncIssue("Google rejected this TV’s OAuth client. Check the TV build configuration.")
        case "invalid_scope": throw SyncIssue("Google rejected the TV’s requested permissions.")
        case "rate_limit_exceeded", "slow_down": throw SyncIssue("Google is limiting code requests. Try again later.")
        default: throw SyncIssue("Google sign-in failed (HTTP \(status)). Check the OAuth client and test account.")
        }
    }

    static func token(_ values:[String:String]) async throws -> Token {
        var fields = values
        fields["client_id"] = client
        return try await post("token",fields:fields)
    }

    static func identify(_ token:Token) async throws -> GoogleLogin {
        struct Identity: Decodable { let sub,email: String; let picture: URL? }
        guard let access = token.access_token, let refresh = token.refresh_token else {
            throw SyncIssue("Google didn’t grant offline access. Reconnect and allow Miru Sync to store its own app data.")
        }
        var request = URLRequest(url:URL(string:"https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer " + access,forHTTPHeaderField:"Authorization")
        let (data,response) = try await session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SyncIssue("Google couldn’t confirm this account.") }
        let identity = try JSONDecoder().decode(Identity.self,from:data)
        return GoogleLogin(subject:identity.sub,email:identity.email,refresh:refresh,picture:identity.picture)
    }

    static func fetchPicture(access: String) async -> URL? {
        struct Identity: Decodable { let picture: URL? }
        var request = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let identity = try? JSONDecoder().decode(Identity.self, from: data) else { return nil }
        return identity.picture
    }
}

#if os(iOS)
@MainActor final class GoogleBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: UIWindow?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor! }
    func cancel() { session?.cancel() }

    func signIn() async throws -> GoogleAPI.Token {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            throw SyncIssue("Open Miru Go to sign in.")
        }
        anchor = window
        defer { session = nil; anchor = nil }
        let verifier = UUID().uuidString + UUID().uuidString
        let challenge = Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
        let state = UUID().uuidString
        let redirect = GoogleAPI.scheme + ":/oauthredirect"
        let query = GoogleAPI.encoded(["response_type":"code","client_id":GoogleAPI.client,
            "redirect_uri":redirect,"scope":GoogleAPI.scopes,"state":state,"code_challenge":challenge,
            "code_challenge_method":"S256","prompt":"select_account consent","access_type":"offline"])
        let url = URL(string:"https://accounts.google.com/o/oauth2/v2/auth?" + query)!
        let code: String = try await withCheckedThrowingContinuation { result in
            let auth = ASWebAuthenticationSession(url:url,callbackURLScheme:GoogleAPI.scheme) { callback,_ in
                guard let callback, callback.path == "/oauthredirect",
                      let values = URLComponents(url:callback,resolvingAgainstBaseURL:false)?.queryItems,
                      values.first(where:{$0.name=="state"})?.value == state,
                      let value = values.first(where:{$0.name=="code"})?.value else {
                    result.resume(throwing:SyncIssue("Google sign-in was cancelled or denied.")); return
                }
                result.resume(returning:value)
            }
            session = auth
            auth.presentationContextProvider = self
            if !auth.start() { result.resume(throwing:SyncIssue("Couldn’t start Google sign-in.")) }
        }
        try Task.checkCancellation()
        return try await GoogleAPI.token(["code":code,"redirect_uri":redirect,"code_verifier":verifier,"grant_type":"authorization_code"])
    }
}
#endif
