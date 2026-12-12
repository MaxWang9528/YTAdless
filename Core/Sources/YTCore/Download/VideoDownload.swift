// VideoDownload — owner: Module D (PLAN.md §6.8 downloads).
//
// The pure half of Debug › Downloads (the app's DownloadController is the adapter). It follows
// yt-dlp 2026.12.06's JS-less default (`_DEFAULT_JSLESS_CLIENTS = ('visionos',)`): ask
// /youtubei/v1/player as the VISIONOS client, which answers with plain googlevideo URLs (no
// signatureCipher, no `n` challenge, no GVS PO token), and fetch them in 10 MiB ranges.
// Verified from WSL on 2026-12-12 (scratch probes, then the fixture below):
//   * VISIONOS on m.youtube.com with an anonymous visitorData (what this code sends):
//     0e3GPea1Tyg 720p video (204,566,760 B) and audio downloaded completely; its 1080p video
//     (itag 137) answered 206 for ranges at 0, 7 MiB, the middle and the end.
//   * VISIONOS on www.youtube.com without visitorData: "Sign in to confirm you're not a bot"
//     for 0e3GPea1Tyg (dQw4w9WgXcQ worked on m. without one), so visitorData is always sent.
//   * IOS / ANDROID_VR: plain URLs, but googlevideo answers 403 after 6 MiB (PO token enforced);
//     MWEB (what the app did first): itag 18 only, usually ciphered, 403 on device.
// VISIONOS offers no progressive formats: video (H.264, video/mp4) and audio (AAC, audio/mp4)
// come separately and the app muxes them (AVFoundation passthrough). VP9/AV1 are skipped so the
// result is a plain MP4 every Apple player opens.
// Fixture: js/fixtures/player/2026-12-12-player_visionos-0e3GPea1Tyg.json (trimmed, scrubbed).

import Foundation

public enum VideoDownload {
    // MARK: Client (everything YouTube can change)

    /// An innertube client for /player, copied from yt-dlp 2026.12.06 `INNERTUBE_CLIENTS`
    /// (yt_dlp/extractor/youtube/_base.py). When downloads start failing, compare with yt-dlp's
    /// current entry first: version bumps and client swaps land there within days.
    public struct Client: Equatable, Sendable {
        public var name: String
        /// `INNERTUBE_CONTEXT_CLIENT_NAME`, sent as X-YouTube-Client-Name.
        public var nameId: Int
        public var version: String
        public var deviceMake: String?
        public var deviceModel: String?
        /// Sent on the /player request and on every googlevideo range request.
        public var userAgent: String
        public var osName: String?
        public var osVersion: String?
        /// Extra `context.client` fields yt-dlp sends for this client.
        public var extraContext: [String: String] = [:]

        public static let visionOS = Client(
            name: "VISIONOS", nameId: 101, version: "1.02",
            deviceMake: "Apple", deviceModel: "RealityDevice17,1",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            osName: "visionOS", osVersion: "26.5.23O471")
    }

    public static let playerEndpoint = URL(string: "https://m.youtube.com/youtubei/v1/player?prettyPrint=false")!
    /// yt-dlp's Origin for API calls (`generate_api_headers`).
    public static let apiOrigin = "https://www.youtube.com"
    /// Any page carries an anonymous `VISITOR_DATA` in its ytcfg; m.youtube.com/ is the smallest.
    public static let visitorPage = URL(string: "https://m.youtube.com/")!
    /// yt-dlp's `CHUNK_SIZE = 10 << 20` for https formats (bigger single requests are throttled).
    public static let chunkBytes: Int64 = 10 << 20
    /// The tallest video downloaded (H.264 tops out at 1080p on YouTube anyway).
    public static let maxHeight = 1080

    // MARK: Visitor data

    /// `"VISITOR_DATA":"…"` from a page's inline ytcfg (URL-safe base64, often %-encoded). nil
    /// when missing, redacted (committed fixtures say "REDACTED") or not token-shaped.
    public static func visitorData(fromPage html: String) -> String? {
        guard let start = html.range(of: #""VISITOR_DATA":""#) else { return nil }
        let rest = html[start.upperBound...].prefix(4096)
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = String(rest[..<end])
        return isVisitorData(value) ? value : nil
    }

    static func isVisitorData(_ value: String) -> Bool {
        // 456 characters on m.youtube.com on 2026-12-12 (it carries more than the visitor id now);
        // a 300 cap here dropped every value on device, so every /player went out without one.
        (16...2048).contains(value.count) && value != "REDACTED" && value.unicodeScalars.allSatisfy { s in
            s.isASCII && (CharacterSet.alphanumerics.contains(s) || "-_%=".unicodeScalars.contains(s))
        }
    }

    // MARK: /player request

    /// An anonymous /player request as `client` (URLRequest is FoundationNetworking on Linux, so
    /// the app builds it). nil for a malformed videoId or visitorData.
    public static func playerRequest(videoId: String, visitorData: String?, client: Client = .visionOS) -> Captions.PlayerRequest? {
        guard Captions.isVideoId(videoId) else { return nil }
        if let visitorData, !isVisitorData(visitorData) { return nil }
        var context = clientContext(client)
        if let visitorData { context["visitorData"] = visitorData }
        let object: [String: Any] = [
            "context": ["client": context],
            "videoId": videoId,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        var headers = [
            "Content-Type": "application/json",
            "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": String(client.nameId),
            "X-YouTube-Client-Version": client.version,
            "Origin": apiOrigin,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        return Captions.PlayerRequest(url: playerEndpoint, headers: headers, body: body)
    }

    /// `context.client` for `client`: its fields, plus hl/gl.
    static func clientContext(_ client: Client) -> [String: Any] {
        var context: [String: Any] = ["clientName": client.name, "clientVersion": client.version,
                                      "userAgent": client.userAgent, "hl": "en", "gl": "US"]
        for (key, value) in [("deviceMake", client.deviceMake), ("deviceModel", client.deviceModel),
                             ("osName", client.osName), ("osVersion", client.osVersion)] {
            if let value { context[key] = value }
        }
        for (key, value) in client.extraContext { context[key] = value }
        if client.extraContext["timeZone"] == "UTC" { context["utcOffsetMinutes"] = 0 }  // as yt-dlp sends it
        return context
    }

    // MARK: Choosing formats

    /// One file to fetch.
    public struct Stream: Equatable, Sendable {
        /// The googlevideo URL (signed; expires after `expiresInSeconds`, about 6 h). With `cipher`
        /// it still lacks its signature; with an `n` parameter it still needs the n challenge
        /// solved (`challenges`/`resolved`, SignedInDownload.swift) before it serves more than a
        /// trickle.
        public var url: String
        /// `signatureCipher`'s `s` (encrypted signature) and `sp` (the query key it goes under).
        public var cipher: Cipher?
        public var itag: Int
        public var mimeType: String
        /// Bytes, when the response says (`contentLength`); otherwise the first range reply does.
        public var contentLength: Int64?
        public var height: Int?
        public var qualityLabel: String?
    }

    public struct Cipher: Equatable, Sendable {
        public var s: String
        public var sp: String
    }

    /// What to download: `video` alone when it is progressive (has audio), else `video` + `audio`.
    public struct Choice: Equatable, Sendable {
        public var videoId: String
        public var title: String
        public var author: String?
        public var lengthSeconds: Double?
        public var video: Stream
        public var audio: Stream?

        public var qualityLabel: String? { video.qualityLabel ?? video.height.map { "\($0)p" } }
        /// Both files together, when both sizes are known.
        public var totalBytes: Int64? {
            guard let v = video.contentLength else { return nil }
            guard let audio else { return v }
            return audio.contentLength.map { v + $0 }
        }
    }

    public enum Unavailable: Error, Equatable, Sendable, CustomStringConvertible {
        case malformed
        case unplayable(status: String, reason: String?)
        case otherVideo(String)
        case live
        /// Formats exist, but only with `signatureCipher` (would need the player script).
        case cipherOnly
        /// No downloadable format at all: playback is SABR only.
        case sabrOnly
        case noFormats

        public var description: String {
            switch self {
            case .malformed: "YouTube's answer couldn't be read"
            case let .unplayable(status, reason): "YouTube says \(status)" + (reason.map { ": \($0)" } ?? "")
            case let .otherVideo(id): "YouTube answered for another video (\(id))"
            case .live: "Live streams can't be downloaded"
            case .cipherOnly: "YouTube only offers encrypted links for this video"
            case .sabrOnly: "YouTube only streams this video (SABR); there is no file to download"
            case .noFormats: "YouTube offered no formats"
            }
        }
    }

    /// The best H.264 MP4 video up to `maxHeight` plus the best AAC audio of the default track;
    /// or, when there is no separate audio, the best progressive MP4. `allowCipher` also accepts
    /// `signatureCipher` formats (the TV client's; the caller then solves their signatures).
    public static func choose(fromPlayerResponse data: Data, videoId: String, maxHeight: Int = maxHeight,
                              allowCipher: Bool = false) throws(Unavailable) -> Choice {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw .malformed }
        let playability = object["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? "missing"
        guard status == "OK" else { throw .unplayable(status: status, reason: playability?["reason"] as? String) }
        let details = object["videoDetails"] as? [String: Any] ?? [:]
        if let answered = details["videoId"] as? String, answered != videoId { throw .otherVideo(answered) }
        if details["isLive"] as? Bool == true { throw .live }

        let streaming = object["streamingData"] as? [String: Any] ?? [:]
        let progressive = formats(streaming["formats"], allowCipher: allowCipher)
        let adaptive = formats(streaming["adaptiveFormats"], allowCipher: allowCipher)
        let plainProgressive = progressive.filter { $0.url != nil && $0.mime.hasPrefix("video/mp4") }
        let plainVideo = adaptive.filter { $0.url != nil && $0.mime.hasPrefix("video/mp4") && $0.isH264 && !$0.hasAudio }
        let plainAudio = adaptive.filter { $0.url != nil && $0.mime.hasPrefix("audio/mp4") }

        let video = plainVideo.filter { ($0.height ?? 0) <= maxHeight }.max { $0.rank < $1.rank }
            ?? plainVideo.min { ($0.height ?? 0) < ($1.height ?? 0) }
        // Dubbed videos list one audio per language: take the default track, never a DRC copy.
        let audio = plainAudio.filter { $0.isDefaultTrack && !$0.isDrc }.max { $0.bitrate < $1.bitrate }
            ?? plainAudio.filter { !$0.isDrc }.max { $0.bitrate < $1.bitrate }
            ?? plainAudio.max { $0.bitrate < $1.bitrate }

        let title = (details["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? videoId
        func choice(_ video: Format, _ audio: Format?) -> Choice {
            Choice(videoId: videoId, title: title, author: details["author"] as? String,
                   lengthSeconds: (details["lengthSeconds"] as? String).flatMap(Double.init),
                   video: video.stream, audio: audio?.stream)
        }
        let progressiveBest = plainProgressive.max { $0.rank < $1.rank }
        if let video, let audio {
            // A progressive file at least as tall needs no muxing (never happens with VISIONOS).
            if let progressiveBest, (progressiveBest.height ?? 0) >= (video.height ?? 0) { return choice(progressiveBest, nil) }
            return choice(video, audio)
        }
        if let progressiveBest { return choice(progressiveBest, nil) }
        let all = progressive + adaptive
        if all.contains(where: { $0.cipher }) { throw .cipherOnly }
        if streaming["serverAbrStreamingUrl"] != nil || !all.isEmpty { throw .sabrOnly }
        throw .noFormats
    }

    /// A format entry, reduced to what choosing needs.
    private struct Format {
        var url: String?
        var cipher: Bool
        var decodable: Cipher?
        var itag: Int
        var mime: String
        var height: Int?
        var bitrate: Int
        var contentLength: Int64?
        var qualityLabel: String?
        var isDefaultTrack: Bool
        var isDrc: Bool
        var hasAudio: Bool

        var isH264: Bool { mime.contains("avc1") }
        var rank: Rank { Rank(height: height ?? 0, bitrate: bitrate) }
        var stream: Stream {
            Stream(url: url ?? "", cipher: decodable, itag: itag, mimeType: mime, contentLength: contentLength,
                   height: height, qualityLabel: qualityLabel)
        }
    }

    private struct Rank: Comparable {
        var height: Int
        var bitrate: Int
        static func < (a: Rank, b: Rank) -> Bool { (a.height, a.bitrate) < (b.height, b.bitrate) }
    }

    private static func formats(_ value: Any?, allowCipher: Bool) -> [Format] {
        (value as? [Any] ?? []).compactMap { item in
            guard let f = item as? [String: Any], let mime = f["mimeType"] as? String else { return nil }
            var url = (f["url"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
            let cipherText = f["signatureCipher"] as? String ?? f["cipher"] as? String
            var decodable: Cipher?
            if url == nil, allowCipher, let cipherText, let parsed = parseCipher(cipherText) {
                url = parsed.url
                decodable = parsed.cipher
            }
            let track = f["audioTrack"] as? [String: Any]
            return Format(
                url: url, cipher: cipherText != nil, decodable: decodable,
                itag: f["itag"] as? Int ?? 0, mime: mime,
                height: f["height"] as? Int, bitrate: f["bitrate"] as? Int ?? 0,
                contentLength: (f["contentLength"] as? String).flatMap { Int64($0) },
                qualityLabel: f["qualityLabel"] as? String,
                isDefaultTrack: track == nil || track?["audioIsDefault"] as? Bool == true,
                isDrc: f["isDrc"] as? Bool == true,
                hasAudio: f["audioQuality"] != nil || f["audioChannels"] != nil)
        }
    }

    // MARK: Files and ranges

    /// "<title> [<videoId>].<ext>": characters Files or FAT dislike removed, at most 80 title chars.
    public static func fileName(title: String, videoId: String, fileExtension: String = "mp4") -> String {
        let banned = Set("/\\:*?\"<>|")
        var cleaned = String(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map(Character.init).filter { !banned.contains($0) })
        cleaned = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "\(videoId).\(fileExtension)" : "\(cleaned) [\(videoId)].\(fileExtension)"
    }

    /// Byte ranges (inclusive, for `Range: bytes=a-b`) covering `total` bytes in `chunk`-sized pieces.
    public static func chunks(total: Int64, chunk: Int64 = chunkBytes) -> [ClosedRange<Int64>] {
        guard total > 0, chunk > 0 else { return [] }
        var ranges: [ClosedRange<Int64>] = []
        var start: Int64 = 0
        while start < total {
            let end = min(start + chunk, total) - 1
            ranges.append(start...end)
            start = end + 1
        }
        return ranges
    }

    /// The total size from a `Content-Range: bytes 0-99/1234` header; nil for `*` or garbage.
    public static func totalFromContentRange(_ header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        return Int64(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }
}
