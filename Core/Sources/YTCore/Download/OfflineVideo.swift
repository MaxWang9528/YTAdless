// OfflineVideo — owner: Module D (PLAN.md §6.8 downloads; offline player added 2026-12-15).
//
// The contract shared by the three halves of "a downloaded video opens in the normal player":
//   - WatchDetails: what the details fetcher (Media/WatchDetailsFetcher) saves next to a download
//     (title, views, likes, channel, description, the top comments with their first replies), and
//     what the offline watch page (YTAssets scripts/offline/) renders. Encoded with JSONEncoder's
//     defaults; the page reads exactly these keys. TestVectors/watch-details/sample.json is a
//     sample both the Swift and the Node tests read.
//   - OfflineVideo: the URLs the player webview loads for a download. One custom-scheme origin
//     (Web/OfflineSchemeHandler) serves the page, its script and style, the details, the images
//     and the MP4, so the page fetches everything same-origin. The page's URL is
//     `ytadless-offline://m.youtube.com/watch?v=ID`, so `location.pathname === '/watch'` and `?v=`
//     and every injected script's video-id parsing works unchanged.
//   - Where the details live on disk: Application Support/downloads-meta/<videoId>/details.json,
//     images in …/<videoId>/img/<name>. Never in Documents (Files shows Documents/downloads).
//   - Details not saved (a download made before details existed, or the details fetch failed):
//     the scheme handler still answers `/_offline/details?v=ID`, with a minimal WatchDetails made
//     from the Downloads list (title, the author as the channel name, no comments) and
//     `savedAt: ""`. The page treats `savedAt == ""` as "details weren't saved" and shows a short
//     note where the comments would be.

import Foundation

public enum OfflineVideo {
    public static let scheme = "ytadless-offline"
    public static let host = "m.youtube.com"
    /// Paths under this prefix are the page's own resources; everything else 404s except /watch.
    public static let resourcePrefix = "/_offline/"

    /// What the scheme handler serves for a URL.
    public enum Resource: Equatable, Sendable {
        /// `/watch?v=ID` → scripts/offline/watch.html
        case page(videoId: String)
        /// `/_offline/<file>` → scripts/offline/<file> (watch.js, watch.css; plain names only)
        case asset(name: String)
        /// `/_offline/details?v=ID` → details.json (404 when the details weren't saved)
        case details(videoId: String)
        /// `/_offline/media?v=ID` → the downloaded MP4, with Range support
        case media(videoId: String)
        /// `/_offline/image?v=ID&name=NAME` → img/NAME
        case image(videoId: String, name: String)
    }

    /// `ytadless-offline://m.youtube.com/watch?v=ID` (nil for something that isn't a video id).
    public static func watchURL(videoId: String) -> URL? {
        guard isVideoId(videoId) else { return nil }
        return URL(string: "\(scheme)://\(host)/watch?v=\(videoId)")
    }

    /// The URL of a resource, for native code and tests (the page builds the same relative URLs).
    public static func url(_ resource: Resource) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        switch resource {
        case .page(let id):
            guard isVideoId(id) else { return nil }
            components.path = "/watch"
            components.queryItems = [URLQueryItem(name: "v", value: id)]
        case .asset(let name):
            guard isPlainName(name) else { return nil }
            components.path = resourcePrefix + name
        case .details(let id):
            guard isVideoId(id) else { return nil }
            components.path = resourcePrefix + "details"
            components.queryItems = [URLQueryItem(name: "v", value: id)]
        case .media(let id):
            guard isVideoId(id) else { return nil }
            components.path = resourcePrefix + "media"
            components.queryItems = [URLQueryItem(name: "v", value: id)]
        case .image(let id, let name):
            guard isVideoId(id), isPlainName(name) else { return nil }
            components.path = resourcePrefix + "image"
            components.queryItems = [URLQueryItem(name: "v", value: id), URLQueryItem(name: "name", value: name)]
        }
        return components.url
    }

    /// Parses a request URL. nil for another scheme or host, an unknown path, a bad video id, or
    /// a name with a path separator or `..` (the handler then answers 404).
    public static func resource(for url: URL) -> Resource? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = components.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let path = components.path
        if path == "/watch" {
            guard let id = value("v"), isVideoId(id) else { return nil }
            return .page(videoId: id)
        }
        guard path.hasPrefix(resourcePrefix) else { return nil }
        let rest = String(path.dropFirst(resourcePrefix.count))
        switch rest {
        case "details", "media":
            guard let id = value("v"), isVideoId(id) else { return nil }
            return rest == "details" ? .details(videoId: id) : .media(videoId: id)
        case "image":
            guard let id = value("v"), isVideoId(id), let name = value("name"), isPlainName(name) else { return nil }
            return .image(videoId: id, name: name)
        default:
            guard isPlainName(rest) else { return nil }
            return .asset(name: rest)
        }
    }

    // MARK: Files

    /// Application Support/downloads-meta: one folder per video.
    public static func metaFolder(in applicationSupport: URL) -> URL {
        applicationSupport.appending(path: "downloads-meta", directoryHint: .isDirectory)
    }

    public static func folder(videoId: String, in applicationSupport: URL) -> URL {
        metaFolder(in: applicationSupport).appending(path: videoId, directoryHint: .isDirectory)
    }

    public static func detailsFile(videoId: String, in applicationSupport: URL) -> URL {
        folder(videoId: videoId, in: applicationSupport).appending(path: "details.json")
    }

    public static func imageFolder(videoId: String, in applicationSupport: URL) -> URL {
        folder(videoId: videoId, in: applicationSupport).appending(path: "img", directoryHint: .isDirectory)
    }

    // MARK: Validation

    /// YouTube video ids: 11 characters of [A-Za-z0-9_-].
    public static func isVideoId(_ text: String) -> Bool {
        text.utf8.count == 11 && text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
    }

    /// A single file name: [A-Za-z0-9._-], not starting with a dot, at most 128 characters.
    public static func isPlainName(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 128 && !text.hasPrefix(".") && text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F || byte == 0x2E
        }
    }
}

/// The watch page's text around a downloaded video, saved at download time (best effort) and
/// rendered by the offline page. Texts are YouTube's own display strings (English, `hl=en`), kept
/// as shown so the page looks like mweb's. Every field but `videoId`, `title` and `version` may be
/// missing: the page leaves out what it doesn't have.
public struct WatchDetails: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    /// How many top-level comments are saved, and how many replies of each (user request 2026-12-15).
    public static let commentLimit = 30
    public static let replyLimit = 5

    public var version: Int
    public var videoId: String
    public var title: String
    /// "995,724,280 views"
    public var viewCountText: String?
    /// "995M views"
    public var shortViewCountText: String?
    /// "Nov 24, 2021"
    public var dateText: String?
    /// "5 years ago"
    public var relativeDateText: String?
    /// "20M" (the like button's label)
    public var likeCountText: String?
    public var lengthSeconds: Int?
    /// The video's thumbnail (remote URL; `images` maps it to a saved file).
    public var thumbnailURL: String?
    public var channel: Channel
    public var description: Description
    /// "123K" (comments header), nil when unknown or comments are off.
    public var commentCountText: String?
    /// Top comments in YouTube's default ("Top") order, at most `commentLimit`, each with at most
    /// `replyLimit` replies in the order YouTube lists them.
    public var comments: [Comment]
    /// Remote image URL → file name in the video's img/ folder. A URL with no entry wasn't saved;
    /// the page draws a placeholder for it.
    public var images: [String: String]
    /// When the details were fetched, ISO 8601 ("2026-12-15T10:00:00Z").
    public var savedAt: String

    public init(videoId: String, title: String, viewCountText: String? = nil, shortViewCountText: String? = nil,
                dateText: String? = nil, relativeDateText: String? = nil, likeCountText: String? = nil,
                lengthSeconds: Int? = nil, thumbnailURL: String? = nil, channel: Channel,
                description: Description = Description(text: ""), commentCountText: String? = nil,
                comments: [Comment] = [], images: [String: String] = [:], savedAt: String) {
        self.version = Self.currentVersion
        self.videoId = videoId
        self.title = title
        self.viewCountText = viewCountText
        self.shortViewCountText = shortViewCountText
        self.dateText = dateText
        self.relativeDateText = relativeDateText
        self.likeCountText = likeCountText
        self.lengthSeconds = lengthSeconds
        self.thumbnailURL = thumbnailURL
        self.channel = channel
        self.description = description
        self.commentCountText = commentCountText
        self.comments = comments
        self.images = images
        self.savedAt = savedAt
    }

    public struct Channel: Codable, Equatable, Sendable {
        /// "MrBeast"
        public var name: String
        public var channelId: String?
        /// "/@MrBeast" (path on youtube.com)
        public var path: String?
        /// Remote URL (see `images`).
        public var avatarURL: String?
        /// "531M subscribers"
        public var subscriberCountText: String?
        public var isVerified: Bool

        public init(name: String, channelId: String? = nil, path: String? = nil, avatarURL: String? = nil,
                    subscriberCountText: String? = nil, isVerified: Bool = false) {
            self.name = name
            self.channelId = channelId
            self.path = path
            self.avatarURL = avatarURL
            self.subscriberCountText = subscriberCountText
            self.isVerified = isVerified
        }
    }

    /// Plain text plus the spans YouTube makes tappable.
    public struct Description: Codable, Equatable, Sendable {
        public var text: String
        public var links: [Link]

        public init(text: String, links: [Link] = []) {
            self.text = text
            self.links = links
        }
    }

    /// A span of a description or comment. `start` and `length` count UTF-16 code units (JS string
    /// indices, as YouTube's `commandRuns` do). A timestamp has `seconds` (seek in this video);
    /// anything else has `url`, absolute (YouTube's /redirect wrapper already removed).
    public struct Link: Codable, Equatable, Sendable {
        public var start: Int
        public var length: Int
        public var url: String?
        public var seconds: Int?

        public init(start: Int, length: Int, url: String? = nil, seconds: Int? = nil) {
            self.start = start
            self.length = length
            self.url = url
            self.seconds = seconds
        }
    }

    public struct Comment: Codable, Equatable, Sendable {
        public var id: String
        /// "@MrBeast"
        public var author: String
        public var authorChannelId: String?
        /// Remote URL (see `images`).
        public var authorAvatarURL: String?
        public var isVerified: Bool
        /// The video's own channel wrote it (mweb highlights the name).
        public var isCreator: Bool
        /// "Pinned by @MrBeast"
        public var pinnedText: String?
        /// "❤ by @MrBeast"
        public var heartText: String?
        public var text: String
        public var links: [Link]
        /// "5 years ago"
        public var publishedTime: String?
        /// "1.1M"; nil or "" when there are no likes.
        public var likeCountText: String?
        /// "741" (YouTube's count; `replies` holds at most `replyLimit` of them).
        public var replyCountText: String?
        public var replies: [Comment]

        public init(id: String, author: String, authorChannelId: String? = nil, authorAvatarURL: String? = nil,
                    isVerified: Bool = false, isCreator: Bool = false, pinnedText: String? = nil,
                    heartText: String? = nil, text: String, links: [Link] = [], publishedTime: String? = nil,
                    likeCountText: String? = nil, replyCountText: String? = nil, replies: [Comment] = []) {
            self.id = id
            self.author = author
            self.authorChannelId = authorChannelId
            self.authorAvatarURL = authorAvatarURL
            self.isVerified = isVerified
            self.isCreator = isCreator
            self.pinnedText = pinnedText
            self.heartText = heartText
            self.text = text
            self.links = links
            self.publishedTime = publishedTime
            self.likeCountText = likeCountText
            self.replyCountText = replyCountText
            self.replies = replies
        }
    }
}
