import Foundation
import CryptoKit

// One writer per file. A device only updates its own Drive file, so simultaneous
// edits on another device cannot replace its work. Merge by field, then writer.
struct SyncRecord: Codable, Equatable {
    struct Field: Codable, Equatable {
        let value: String?
        let modified: Double
        let writer: String
    }
    var fields: [String:Field] = [:]

    mutating func merge(_ other: Self) {
        fields.merge(other.fields) { a,b in
            (a.modified,a.writer) < (b.modified,b.writer) ? b : a
        }
    }

    var values: [String:String] { fields.compactMapValues(\.value) }

    mutating func capture(_ local: [String:String], previous: Self?, writer: String, now: Double) {
        let keys = Set(local.keys).union(previous?.fields.keys.map { $0 } ?? [])
        for key in keys {
            if let previous {
                guard previous.fields[key]?.value != local[key] else { continue }
            } else if fields[key] != nil { continue }
            fields[key] = Field(value:local[key],modified:now,writer:writer)
        }
    }

    func encoded(account: String) throws -> Data {
        try JSONEncoder().encode(self)
    }

    static func open(_ bytes:Data, account:String) throws -> Self {
        try JSONDecoder().decode(Self.self,from:bytes)
    }
}

struct SyncDrive {
    enum Failure: Error { case expired }
    let access: String
    struct File: Decodable { let id,name: String }
    struct Page: Decodable { let nextPageToken: String?; let files:[File] }

    private func request(_ path:String, method:String = "GET", body:Data? = nil, content:String? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string:"https://www.googleapis.com/" + path) else { throw SyncIssue("Invalid Drive request.") }
        var request = URLRequest(url:url)
        request.httpMethod = method
        request.setValue("Bearer " + access,forHTTPHeaderField:"Authorization")
        request.httpBody = body
        if let content { request.setValue(content,forHTTPHeaderField:"Content-Type") }
        let (data,response) = try await GoogleAPI.session.data(for:request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200...299: return data
        case 401: throw Failure.expired
        case 403: throw SyncIssue("Drive access was denied. Allow access to Miru’s app data when signing in.")
        case 429: throw SyncIssue("Google is rate limiting sync. Try again later.")
        default: throw SyncIssue("Drive couldn’t finish syncing (HTTP \(status)).")
        }
    }

    func files() async throws -> [File] {
        var results = [File]()
        var next: String?
        repeat {
            var query = ["spaces":"appDataFolder","fields":"nextPageToken,files(id,name)",
                         "q":"trashed = false and name contains 'miru-v2-'","pageSize":"100"]
            query["pageToken"] = next
            let bytes = try await request("drive/v3/files?" + GoogleAPI.encoded(query))
            let page = try JSONDecoder().decode(Page.self,from:bytes)
            results += page.files.filter { $0.name.hasPrefix("miru-v2-") && $0.name.hasSuffix(".json") }
            next = page.nextPageToken
        } while next != nil
        return results
    }

    func download(_ file:File) async throws -> Data {
        try await request("drive/v3/files/\(file.id)?alt=media")
    }

    func save(_ data: Data, name:String, existing:File?) async throws {
        if let existing {
            _ = try await request("upload/drive/v3/files/\(existing.id)?uploadType=media",method:"PATCH",body:data,content:"application/json")
            return
        }
        let boundary = UUID().uuidString
        let metadata = try JSONSerialization.data(withJSONObject:["name":name,"parents":["appDataFolder"]] as [String:Any])
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        _ = try await request("upload/drive/v3/files?uploadType=multipart",method:"POST",body:body,content:"multipart/related; boundary=\(boundary)")
    }
}
