import Foundation

// Parsing core for "play an archive.org item or an M3U playlist" (#878/#880). Mirrors the
// Android implementation rule for rule; no UI here (that is #882). Track ids: the archive file
// name for archive items, the entry URL for M3U entries.

public enum ExternalSourceRef: Hashable, Sendable {
    case archive(String)
    case m3u(String)
    case youtube(YouTubeRef)
}

/// Parsed YouTube video, playlist, or channel URL (#1106, #1109, D388, D389). Kept separate from `ExternalSourceRef`
/// until the playback sub-issues wire it into the external-source UI.
public enum YouTubeChannelLocator: Hashable, Sendable {
    case channelId(String)
    case handle(String)
    case custom(String)
    case user(String)
}

public enum YouTubeRef: Hashable, Sendable {
    case video(String)
    case playlist(String, startVideoId: String?)
    case channel(YouTubeChannelLocator)
}

public struct ExternalQueue: Equatable, Sendable {
    public let title: String
    public let tracks: [PlayableTrack]
}

public struct M3uResult: Equatable, Sendable {
    public let entries: [PlayableTrack]
    /// Non-comment lines that were not absolute `https://` URLs.
    public let rejectedCount: Int
    /// HLS playlists (segments / variant streams) are not a track list; rejected whole.
    public let unsupportedHls: Bool
}

public enum ExternalSourceError: Error, Equatable {
    case invalidIdentifier
    case invalidUrl
    case badResponse
    case malformedMetadata
}

public func isValidArchiveIdentifier(_ id: String) -> Bool {
    !id.isEmpty && id.unicodeScalars.allSatisfy {
        ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "_" || $0 == "-")
    }
}

/// Absolute `https://` with a host; the same bar as Android's `requireHttps`.
private func isHttpsUrl(_ s: String) -> Bool {
    guard s.lowercased().hasPrefix("https://"), !s.contains(where: \.isWhitespace),
          let c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return false }
    return true
}

public func parseExternalSourceUrl(_ input: String) -> ExternalSourceRef? {
    if let yt = parseYouTubeUrl(input) {
        switch yt {
        case .video, .playlist: return .youtube(yt)
        case .channel: break
        }
    }
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isHttpsUrl(s), let c = URLComponents(string: s), let host = c.host?.lowercased() else { return nil }
    if host == "archive.org" || host == "www.archive.org" {
        let parts = c.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 2, parts[0] == "details" {
            return isValidArchiveIdentifier(parts[1]) ? .archive(parts[1]) : nil
        }
    }
    let path = c.path.lowercased()
    if path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") { return .m3u(s) }
    return nil
}

private let youtubeHosts: Set<String> = [
    "youtube.com",
    "www.youtube.com",
    "m.youtube.com",
    "music.youtube.com",
]

private let youtubeChannelTabs: Set<String> = [
    "videos",
    "playlists",
    "featured",
    "streams",
]

private func isAsciiId(_ id: String, min: Int, max: Int, allowDot: Bool = false) -> Bool {
    guard id.count >= min, id.count <= max else { return false }
    return id.unicodeScalars.allSatisfy { s in
        (s.value >= 65 && s.value <= 90)   // A-Z
            || (s.value >= 97 && s.value <= 122) // a-z
            || (s.value >= 48 && s.value <= 57)  // 0-9
            || s.value == 95 || s.value == 45    // _ -
            || (allowDot && s.value == 46)       // .
    }
}

func isValidYouTubeVideoId(_ id: String) -> Bool {
    isAsciiId(id, min: 11, max: 11)
}

func isValidYouTubePlaylistId(_ id: String) -> Bool {
    isAsciiId(id, min: 2, max: 64) && !id.hasPrefix("RD")
}

func isValidYouTubeChannelId(_ id: String) -> Bool {
    id.hasPrefix("UC") && id.count == 24 && isAsciiId(String(id.dropFirst(2)), min: 22, max: 22)
}

/// Follow key for a YouTube channel artist (`youtube:<channelId>`).
public func youtubeChannelArtistKey(_ channelId: String) -> String {
    "youtube:\(channelId)"
}

/// True when `key` is a `youtube:<channelId>` artist follow key (24-char `UC...` id, distinct from 11-char video progress keys).
public func isYouTubeChannelArtistKey(_ key: String) -> Bool {
    guard key.hasPrefix("youtube:") else { return false }
    return isValidYouTubeChannelId(String(key.dropFirst("youtube:".count)))
}

private func rawQueryParams(_ percentEncodedQuery: String?) -> [String: String] {
    guard let q = percentEncodedQuery, !q.isEmpty else { return [:] }
    var result: [String: String] = [:]
    for part in q.split(separator: "&", omittingEmptySubsequences: true) {
        if let eq = part.firstIndex(of: "=") {
            let key = String(part[..<eq])
            let value = String(part[part.index(after: eq)...])
            if result[key] == nil { result[key] = value }
        } else {
            let key = String(part)
            if result[key] == nil { result[key] = "" }
        }
    }
    return result
}

public func parseYouTubeUrl(_ input: String) -> YouTubeRef? {
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = s.lowercased()
    let isHttps = lower.hasPrefix("https://")
    let isHttp = lower.hasPrefix("http://")
    guard (isHttps || isHttp), !s.contains(where: \.isWhitespace),
          let c = URLComponents(string: s), let host = c.host?.lowercased(), !host.isEmpty else { return nil }
    let segments = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)

    // Video and playlist URLs require https:// and always take precedence over channel parsing.
    if isHttps {
        if host == "youtu.be" {
            guard segments.count == 1, isValidYouTubeVideoId(segments[0]) else { return nil }
            return .video(segments[0])
        }

        guard youtubeHosts.contains(host) else { return nil }

        if segments.count == 2 && (segments[0] == "shorts" || segments[0] == "live") {
            return isValidYouTubeVideoId(segments[1]) ? .video(segments[1]) : nil
        }

        if segments.count == 1 {
            let params = rawQueryParams(c.percentEncodedQuery)
            switch segments[0] {
            case "playlist":
                guard let listId = params["list"], isValidYouTubePlaylistId(listId) else { return nil }
                return .playlist(listId, startVideoId: nil)
            case "watch":
                let listId = params["list"]
                let videoId = params["v"]
                if listId == nil || listId!.isEmpty || listId!.hasPrefix("RD") {
                    guard let videoId, isValidYouTubeVideoId(videoId) else { return nil }
                    return .video(videoId)
                } else {
                    guard let listId, isValidYouTubePlaylistId(listId) else { return nil }
                    let startVideoId: String?
                    if let videoId, !videoId.isEmpty {
                        guard isValidYouTubeVideoId(videoId) else { return nil }
                        startVideoId = videoId
                    } else {
                        startVideoId = nil
                    }
                    return .playlist(listId, startVideoId: startVideoId)
                }
            default:
                break
            }
        }
    }

    guard youtubeHosts.contains(host), let locator = parseYouTubeChannelSegments(segments) else { return nil }
    return .channel(locator)
}

private func parseYouTubeChannelSegments(_ segments: [String]) -> YouTubeChannelLocator? {
    guard !segments.isEmpty else { return nil }
    if segments[0].hasPrefix("@") {
        guard segments.count <= 2 else { return nil }
        if segments.count == 2, !youtubeChannelTabs.contains(segments[1]) { return nil }
        let handle = String(segments[0].dropFirst())
        return isAsciiId(handle, min: 3, max: 30, allowDot: true) ? .handle(handle) : nil
    }
    guard (2...3).contains(segments.count) else { return nil }
    if segments.count == 3, !youtubeChannelTabs.contains(segments[2]) { return nil }
    let rawName = segments[1]
    switch segments[0] {
    case "channel":
        return isValidYouTubeChannelId(rawName) ? .channelId(rawName) : nil
    case "c":
        return isAsciiId(rawName, min: 1, max: 100, allowDot: true) ? .custom(rawName) : nil
    case "user":
        return isAsciiId(rawName, min: 1, max: 100, allowDot: true) ? .user(rawName) : nil
    default:
        return nil
    }
}

// MARK: archive.org metadata

private struct ArchiveMetadata: Decodable {
    struct Meta: Decodable { let title: String? }
    struct File: Decodable {
        let name: String
        let title: String?
        let length: String?
        let track: String?
        let format: String?
        let original: String?
        let artist: String?
        let creator: String?
        enum CodingKeys: String, CodingKey { case name, title, length, track, format, original, artist, creator }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            title = try? c.decode(String.self, forKey: .title)
            // archive.org serializes these as strings, but tolerate numbers.
            length = Self.flexible(c, .length)
            track = Self.flexible(c, .track)
            format = try? c.decode(String.self, forKey: .format)
            original = try? c.decode(String.self, forKey: .original)
            artist = try? c.decode(String.self, forKey: .artist)
            creator = try? c.decode(String.self, forKey: .creator)
        }
        private static func flexible(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> String? {
            if let s = try? c.decode(String.self, forKey: k) { return s }
            if let d = try? c.decode(Double.self, forKey: k) { return String(d) }
            return nil
        }
    }
    let metadata: Meta?
    let files: [File]?
}

/// `ss`, `ss.fff`, `mm:ss` or `h:mm:ss` → milliseconds; 0 when missing or unparseable.
func parseArchiveLength(_ raw: String?) -> Int64 {
    guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return 0 }
    let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count <= 3 else { return 0 }
    var seconds = 0.0
    for (i, p) in parts.enumerated() {
        guard let v = Double(p), v >= 0, v.isFinite else { return 0 }
        // Only the last component may be fractional.
        if i < parts.count - 1, v != v.rounded() { return 0 }
        seconds = seconds * 60 + v
    }
    return Int64((seconds * 1000).rounded())
}

private let stPattern = try! NSRegularExpression(pattern: "s(\\d+)t(\\d+)\\.mp3$", options: .caseInsensitive)

private func setTrack(_ name: String) -> (Int, Int)? {
    let r = NSRange(name.startIndex..., in: name)
    guard let m = stPattern.firstMatch(in: name, range: r),
          let a = Range(m.range(at: 1), in: name), let b = Range(m.range(at: 2), in: name),
          let s = Int(name[a]), let t = Int(name[b]) else { return nil }
    return (s, t)
}

private func stem(_ name: String) -> String {
    var n = name
    if let dot = n.lastIndex(of: ".") { n = String(n[..<dot]) }
    return n
}

public func parseArchiveMetadata(identifier: String, data: Data) throws -> ExternalQueue {
    guard isValidArchiveIdentifier(identifier) else { throw ExternalSourceError.invalidIdentifier }
    let doc: ArchiveMetadata
    do { doc = try JSONDecoder().decode(ArchiveMetadata.self, from: data) } catch { throw ExternalSourceError.malformedMetadata }

    let mp3 = (doc.files ?? []).filter { $0.name.lowercased().hasSuffix(".mp3") }
    // Tracks stay MP3-led (ids key listening progress); a FLAC only adds the lossless URL (#1080).
    let flacNames = Set((doc.files ?? []).map(\.name).filter { $0.lowercased().hasSuffix(".flac") })
    var flacByStem: [String: String] = [:]
    for n in flacNames.sorted() where flacByStem[stem(n)] == nil { flacByStem[stem(n)] = n }
    func flacFor(_ f: ArchiveMetadata.File) -> String? {
        if let o = f.original, flacNames.contains(o) { return o }
        var s = stem(f.name)
        if s.lowercased().hasSuffix("_64kb") { s = String(s.dropLast(5)) }
        return flacByStem[s]
    }
    // One stem can appear as both a VBR MP3 and a 64Kbps MP3 derivative; keep the VBR.
    var chosen: [String: ArchiveMetadata.File] = [:]
    var order: [String] = []
    for f in mp3 {
        var key = f.original.map(stem) ?? stem(f.name)
        if f.original == nil, key.lowercased().hasSuffix("_64kb") { key = String(key.dropLast(5)) }
        if let existing = chosen[key] {
            let existingVbr = existing.format == "VBR MP3"
            if !existingVbr && f.format == "VBR MP3" { chosen[key] = f }
        } else {
            chosen[key] = f
            order.append(key)
        }
    }
    let kept = order.compactMap { chosen[$0] }
    let pairs = kept.map { setTrack($0.name) }
    let usePattern = !kept.isEmpty && pairs.allSatisfy { $0 != nil }

    let sorted: [ArchiveMetadata.File]
    if usePattern {
        sorted = zip(kept, pairs).sorted { l, r in
            let a = l.1!, b = r.1!
            return a != b ? a < b : l.0.name < r.0.name
        }.map(\.0)
    } else {
        sorted = kept.sorted { l, r in
            let a = Int(l.track ?? "") ?? Int.max, b = Int(r.track ?? "") ?? Int.max
            return a != b ? a < b : l.name < r.name
        }
    }

    let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
    let tracks = sorted.enumerated().map { (i, f) -> PlayableTrack in
        let encoded = f.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? f.name
        let url = "https://archive.org/download/\(identifier)/\(encoded)"
        let title = f.title.flatMap { $0.isEmpty ? nil : $0 } ?? stem(f.name)
        let flacUrl = flacFor(f).map {
            "https://archive.org/download/\(identifier)/\($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0)"
        }
        return PlayableTrack(
            id: f.name,
            title: title,
            setName: usePattern ? "Set \(setTrack(f.name)!.0)" : "",
            position: i,
            durationMs: parseArchiveLength(f.length),
            url: url,
            waveformURL: WaveformLoader.archiveOrgWaveformURL(from: url),
            flacUrl: flacUrl,
            artist: nonBlank(f.artist) ?? nonBlank(f.creator)
        )
    }
    let itemTitle = doc.metadata?.title.flatMap { $0.isEmpty ? nil : $0 } ?? identifier
    return ExternalQueue(title: itemTitle, tracks: tracks)
}

// MARK: M3U

public func parseM3u(_ text: String) -> M3uResult {
    var body = text
    if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
    let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    if lines.contains(where: { $0.hasPrefix("#EXT-X-TARGETDURATION") || $0.hasPrefix("#EXT-X-STREAM-INF") }) {
        return M3uResult(entries: [], rejectedCount: 0, unsupportedHls: true)
    }
    var entries: [PlayableTrack] = []
    var rejected = 0
    var pendingMs: Int64 = 0
    var pendingLabel = ""
    for line in lines where !line.isEmpty {
        if line.hasPrefix("#") {
            if line.uppercased().hasPrefix("#EXTINF:") {
                let rest = line.dropFirst("#EXTINF:".count)
                let comma = rest.firstIndex(of: ",")
                let secs = comma.map { rest[..<$0] } ?? rest
                pendingLabel = comma.map { String(rest[rest.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
                // The duration may be followed by key=value attributes; only the leading number counts.
                let first = secs.split(separator: " ").first.map(String.init) ?? ""
                if let d = Double(first), d > 0, d.isFinite { pendingMs = Int64((d * 1000).rounded()) } else { pendingMs = 0 }
            }
            continue
        }
        defer { pendingMs = 0; pendingLabel = "" }
        guard isHttpsUrl(line) else { rejected += 1; continue }
        let split = splitArtistTitle(pendingLabel)
        let title = pendingLabel.isEmpty ? titleFromUrl(line) : (split?.title ?? pendingLabel)
        entries.append(PlayableTrack(
            id: line,
            title: title,
            position: entries.count,
            durationMs: pendingMs,
            url: line,
            waveformURL: WaveformLoader.archiveOrgWaveformURL(from: line),
            artist: split?.artist
        ))
    }
    return M3uResult(entries: entries, rejectedCount: rejected, unsupportedHls: false)
}

private func nonBlank(_ s: String?) -> String? {
    guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    return t
}

private let dateToken = try! NSRegularExpression(pattern: "\\b\\d{4}-\\d{1,2}-\\d{1,2}\\b|\\b\\d{1,2}/\\d{1,2}/\\d{2,4}\\b")

/// `Artist - Title` (the common #EXTINF convention) → parts, split at the first ` - `. A label
/// carrying a date (`Phish - 1997-12-31 Set 2`) names a show, not a song, so it stays whole.
func splitArtistTitle(_ label: String) -> (artist: String, title: String)? {
    guard let sep = label.range(of: " - ") else { return nil }
    if dateToken.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil { return nil }
    guard let artist = nonBlank(String(label[..<sep.lowerBound])),
          let title = nonBlank(String(label[sep.upperBound...])) else { return nil }
    return (artist, title)
}

private func titleFromUrl(_ url: String) -> String {
    let path = URLComponents(string: url)?.path ?? ""
    let last = path.split(separator: "/").last.map(String.init) ?? ""
    let decoded = last.removingPercentEncoding ?? last
    return stem(decoded).isEmpty ? decoded : stem(decoded)
}

// MARK: Fetchers

/// Bypasses the URL cache: a saved M3U is re-fetched on open so edits show up, and a server's
/// max-age would otherwise serve the stale copy.
func externalSourceRequest(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.cachePolicy = .reloadIgnoringLocalCacheData
    return request
}

func fetchData(_ url: URL, session: URLSession = .shared) async throws -> Data {
    let request = externalSourceRequest(url)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        throw ExternalSourceError.badResponse
    }
    return data
}

public func fetchArchiveItem(identifier: String) async throws -> ExternalQueue {
    guard isValidArchiveIdentifier(identifier),
          let url = URL(string: "https://archive.org/metadata/\(identifier)") else {
        throw ExternalSourceError.invalidIdentifier
    }
    return try parseArchiveMetadata(identifier: identifier, data: try await fetchData(url))
}

public func fetchM3u(url playlistURL: String) async throws -> M3uResult {
    let trimmed = playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isHttpsUrl(trimmed), let url = URL(string: trimmed) else { throw ExternalSourceError.invalidUrl }
    let data = try await fetchData(url)
    let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    return parseM3u(text)
}
