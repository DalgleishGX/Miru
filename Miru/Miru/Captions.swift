import Foundation

struct Caption: Sendable {
    let start, end:Double
    let text:String

    static func seconds(_ value:String) -> Double? {
        let fields = value.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:",",with:".").split(separator:":")
        guard (2...3).contains(fields.count) else { return nil }
        var time = 0.0
        for field in fields {
            guard let part = Double(field),part.isFinite,part >= 0 else { return nil }
            time = time * 60 + part
        }
        return time
    }

    static func parse(_ input:String) -> [Caption] {
        let lines = input.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        var cues = [Caption]()
        func add(_ from:String,_ to:String,_ raw:String) {
            guard let start = seconds(from),let end = seconds(to),end > start else { return }
            let text = raw.replacingOccurrences(of:#"\{[^}]*\}|<[^>]*>"#,with:"",options:.regularExpression)
                .replacingOccurrences(of:"\\N",with:"\n").replacingOccurrences(of:"\\n",with:"\n")
                .replacingOccurrences(of:"\\h",with:" ").replacingOccurrences(of:"&amp;",with:"&")
                .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            if !text.isEmpty { cues.append(Caption(start:start,end:end,text:text)) }
        }
        for (i,line) in lines.enumerated() {
            if line.hasPrefix("Dialogue:") {
                let fields = line.split(separator:",",maxSplits:9,omittingEmptySubsequences:false).map(String.init)
                if fields.count == 10 && !fields[9].contains("\\p1") { add(fields[1],fields[2],fields[9]) }
            } else if line.contains("-->") {
                let pair = line.components(separatedBy:"-->")
                guard pair.count == 2, let end = pair[1].split(whereSeparator:{$0.isWhitespace}).first else { continue }
                let body = lines.dropFirst(i+1).prefix { !$0.trimmingCharacters(in:.whitespaces).isEmpty }
                add(pair[0],String(end),body.joined(separator:"\n"))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }
}

extension Plex {
    func captions(_ item:Item) async throws -> [Caption] {
        let id = item.subtitleID
        guard id != 0 else { return [] }
        var attempts = [String]()
        for mode in 0..<4 {
            try Task.checkCancellation()
            let path = mode == 0 ? "library/streams/\(id)" : "video/:/transcode/universal/subtitles"
            var parts = URLComponents(url:server.appendingPathComponent(path),resolvingAgainstBaseURL:false)!
            var fields = ["format":"srt"]
            if mode > 0 {
                fields = ["path":"/library/metadata/" + item.id,"mediaIndex":"0","partIndex":"0","offset":"0",
                          "subtitles":"sidecar","advancedSubtitles":"text","protocol":"http","session":UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")]
                if mode == 1 { fields["X-Plex-Client-Profile-Extra"] = "add-transcode-target(type=subtitleProfile&context=streaming&protocol=http&container=srt&subtitleCodec=srt)" }
                if mode == 2 { fields["protocol"] = "hls"; fields["subtitles"] = "segmented" }
                if mode == 3 { fields = ["path":"/library/metadata/" + item.id, "mediaIndex":"0","partIndex":"0"] }
            }
            parts.queryItems = fields.map { URLQueryItem(name:$0.key,value:$0.value) }
            var request = URLRequest(url:parts.url!,timeoutInterval:15)
            request.setValue(token,forHTTPHeaderField:"X-Plex-Token")
            request.setValue(clientID,forHTTPHeaderField:"X-Plex-Client-Identifier")
            request.setValue("Miru",forHTTPHeaderField:"X-Plex-Product")
            request.setValue("macOS",forHTTPHeaderField:"X-Plex-Platform")
            do {
                let (bytes,response) = try await Self.session.data(for:request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let cues = status == 200 ? Caption.parse(String(decoding:bytes,as:UTF8.self)) : []
                print("Miru captions mode \(mode) HTTP \(status) bytes \(bytes.count) cues \(cues.count)")
                if !cues.isEmpty { return cues }
                attempts.append(String(status))
            } catch { attempts.append(String((error as NSError).code)) }
        }
        throw StreamFailure("Captions unavailable (" + attempts.joined(separator:", ") + ")")
    }
}
