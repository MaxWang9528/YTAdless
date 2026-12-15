// WatchDetailsParser — owner: Module D (PLAN.md §6.8 downloads; offline player added 2026-12-15).
//
// The pure half of Media/WatchDetailsFetcher: builds the innertube /next requests and turns their
// answers into WatchDetails (OfflineVideo.swift), so a downloaded video's offline page shows the
// same title, counts, channel, description and top comments as the online watch page.
// Verified from WSL on 2026-12-15 (anonymous, no cookies; fixtures in js/fixtures/next/):
//   * POST www.youtube.com/youtubei/v1/next as WEB with {videoId} → twoColumnWatchNextResults:
//     videoPrimaryInfoRenderer (title, views, dates, like button), videoSecondaryInfoRenderer
//     (videoOwnerRenderer, attributedDescription {content, commandRuns}) and an itemSectionRenderer
//     "comment-item-section" holding the comments continuation (or a messageRenderer "Comments are
//     turned off."). /next has no thumbnail or length for the video itself.
//   * POST the same endpoint with {continuation} → onResponseReceivedEndpoints: page 1 is two
//     reloadContinuationItemsCommand (the commentsHeaderRenderer; 20 commentThreadRenderer + the
//     next page's continuationItemRenderer), later pages and replies are
//     appendContinuationItemsAction. Threads and replies only carry keys (commentViewModel); the
//     text, author and counts are frameworkUpdates.entityBatchUpdate.mutations[].payload
//     .commentEntityPayload (joined on commentKey). The default sort is "Top" (selected: true).
//   * Every comment carries toolbar.heartActiveTooltip ("❤ by @X"), hearted or not; only
//     engagementToolbarStateEntityPayload.heartState (joined on toolbarStateKey) says whether it is.
//   * commandRuns offsets count UTF-16 code units (spans after emoji prove it); a same-video
//     timestamp "0:00" has no startTimeSeconds. A missing startIndex is read as 0 (defensive).
// Fixtures: js/fixtures/next/2026-12-15-*.json (trimmed; IPs, visitorData and tracking removed).

import Foundation

public enum WatchDetailsParser {
    // MARK: CONFIG (everything YouTube can change)

    public enum CONFIG {
        /// The endpoint the WEB client calls (verified anonymous from WSL 2026-12-15).
        public static let nextEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/next?prettyPrint=false")!
        /// WEB client name/id/version; this version answered /next and its continuations anonymously
        /// (and with an m.youtube.com visitorData) in the WSL probes of 2026-12-15. When /next
        /// breaks, compare with yt-dlp's `web` entry (yt_dlp/extractor/youtube/_base.py).
        public static let clientName = "WEB"
        public static let clientNameId = 1
        public static let clientVersion = "2.20251210.01.00"
        /// A desktop Chrome UA, which the WEB client expects (what the WSL probes sent).
        public static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        public static let origin = "https://www.youtube.com"
        /// Links in descriptions and comments point at mweb, which the app's router handles.
        public static let linkOrigin = "https://m.youtube.com"
        /// The section that holds comments (fixture 2026-12-15-next-*.json).
        public static let commentsSection = "comment-item-section"
        static let heartedState = "TOOLBAR_HEART_STATE_HEARTED"
        static let verifiedBadges: Set<String> = ["BADGE_STYLE_TYPE_VERIFIED", "BADGE_STYLE_TYPE_VERIFIED_ARTIST"]
        /// The avatar size mweb draws (yt3.ggpht.com `=s88-…` URLs).
        static let avatarSize = 88
    }

    public struct ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    /// /next for a video: the details (no comments yet) and the comments continuation, nil when
    /// comments are off or missing.
    public struct Watch: Equatable, Sendable {
        public var details: WatchDetails
        public var commentsToken: String?
    }

    public struct Thread: Equatable, Sendable {
        public var comment: WatchDetails.Comment
        /// The replies continuation (nil when the thread has no replies).
        public var repliesToken: String?
    }

    public struct CommentsPage: Equatable, Sendable {
        /// "46K" (commentsHeaderRenderer.commentsCount; only page 1 has the header).
        public var countText: String?
        public var threads: [Thread]
        public var nextToken: String?
    }

    // MARK: Requests

    /// An anonymous /next for `videoId` (nil for a malformed id or visitorData).
    public static func nextRequest(videoId: String, visitorData: String?) -> Captions.PlayerRequest? {
        guard OfflineVideo.isVideoId(videoId) else { return nil }
        return request(["videoId": videoId], visitorData: visitorData)
    }

    /// A /next continuation (comments page or replies).
    public static func continuationRequest(token: String, visitorData: String?) -> Captions.PlayerRequest? {
        guard isToken(token) else { return nil }
        return request(["continuation": token], visitorData: visitorData)
    }

    static func request(_ fields: [String: Any], visitorData: String?) -> Captions.PlayerRequest? {
        if let visitorData, !VideoDownload.isVisitorData(visitorData) { return nil }
        var client: [String: Any] = ["clientName": CONFIG.clientName, "clientVersion": CONFIG.clientVersion,
                                     "hl": "en", "gl": "US"]
        if let visitorData { client["visitorData"] = visitorData }
        var object = fields
        object["context"] = ["client": client]
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        var headers = [
            "Content-Type": "application/json",
            "User-Agent": CONFIG.userAgent,
            "X-YouTube-Client-Name": String(CONFIG.clientNameId),
            "X-YouTube-Client-Version": CONFIG.clientVersion,
            "Origin": CONFIG.origin,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        return Captions.PlayerRequest(url: CONFIG.nextEndpoint, headers: headers, body: body)
    }

    /// Continuation tokens are URL-safe base64, %-encoded ("…%3D").
    static func isToken(_ token: String) -> Bool {
        (8...8192).contains(token.utf8.count) && token.unicodeScalars.allSatisfy { s in
            s.isASCII && (CharacterSet.alphanumerics.contains(s) || "-_%=+/".unicodeScalars.contains(s))
        }
    }

    // MARK: /next

    public static func watch(fromNext data: Data, videoId: String, savedAt: String) throws -> Watch {
        let root = try object(data)
        guard let contents = array(root, "contents", "twoColumnWatchNextResults", "results", "results", "contents") else {
            throw ParseError("no watch results")
        }
        let primary = contents.lazy.compactMap { dict($0, "videoPrimaryInfoRenderer") }.first
        let secondary = contents.lazy.compactMap { dict($0, "videoSecondaryInfoRenderer") }.first
        guard let primary, let title = text(primary["title"]), !title.isEmpty else { throw ParseError("no title") }

        let views = dict(primary, "viewCount", "videoViewCountRenderer")
        let owner = secondary.flatMap { dict($0, "owner", "videoOwnerRenderer") }
        let channel = owner.map(channel(from:)) ?? WatchDetails.Channel(name: "")

        var description = WatchDetails.Description(text: "")
        if let attributed = secondary.flatMap({ dict($0, "attributedDescription") }) {
            description = styledText(attributed, videoId: videoId)
        }

        let details = WatchDetails(
            videoId: videoId, title: title,
            viewCountText: text(views?["viewCount"]), shortViewCountText: text(views?["shortViewCount"]),
            dateText: text(primary["dateText"]), relativeDateText: text(primary["relativeDateText"]),
            likeCountText: likeCountText(primary),
            thumbnailURL: thumbnailURL(videoId: videoId),
            channel: channel, description: description, savedAt: savedAt)

        let section = contents.lazy.compactMap { dict($0, "itemSectionRenderer") }
            .first { ($0["sectionIdentifier"] as? String) == CONFIG.commentsSection }
        let token = section.flatMap { array($0, "contents") }?.lazy
            .compactMap { continuationToken(dict($0, "continuationItemRenderer")) }.first
        return Watch(details: details, commentsToken: token)
    }

    /// The video's thumbnail. /next has none for the video itself; this URL exists for every video.
    public static func thumbnailURL(videoId: String) -> String {
        "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
    }

    static func channel(from owner: [String: Any]) -> WatchDetails.Channel {
        let run = array(owner, "title", "runs")?.first as? [String: Any]
        let browse = dict(run, "navigationEndpoint", "browseEndpoint") ?? dict(owner, "navigationEndpoint", "browseEndpoint")
        let badges = array(owner, "badges") ?? []
        let verified = badges.contains { badge in
            (dict(badge, "metadataBadgeRenderer")?["style"] as? String).map(CONFIG.verifiedBadges.contains) ?? false
        }
        return WatchDetails.Channel(
            name: text(owner["title"]) ?? "",
            channelId: browse?["browseId"] as? String,
            path: browse?["canonicalBaseUrl"] as? String,
            avatarURL: avatar(array(owner, "thumbnail", "thumbnails")),
            subscriberCountText: text(owner["subscriberCountText"]),
            isVerified: verified)
    }

    /// The like button's label ("20M"): the LIKE button view model under videoActions.
    static func likeCountText(_ primary: [String: Any]) -> String? {
        for button in array(primary, "videoActions", "menuRenderer", "topLevelButtons") ?? [] {
            if let model = dict(button, "segmentedLikeDislikeButtonViewModel", "likeButtonViewModel", "likeButtonViewModel",
                                "toggleButtonViewModel", "toggleButtonViewModel", "defaultButtonViewModel", "buttonViewModel"),
               let title = model["title"] as? String, !title.isEmpty {
                return title
            }
        }
        return nil
    }

    /// The thumbnail closest to mweb's 88 px avatars: exactly 88, else the smallest larger one,
    /// else the largest.
    static func avatar(_ thumbnails: [Any]?) -> String? {
        let all = (thumbnails ?? []).compactMap { item -> (url: String, width: Int)? in
            guard let item = item as? [String: Any], let url = item["url"] as? String else { return nil }
            return (absoluteImageURL(url), (item["width"] as? Int) ?? 0)
        }
        if let exact = all.first(where: { $0.width == CONFIG.avatarSize }) { return exact.url }
        if let bigger = all.filter({ $0.width > CONFIG.avatarSize }).min(by: { $0.width < $1.width }) { return bigger.url }
        return all.max(by: { $0.width < $1.width })?.url
    }

    /// yt3 URLs sometimes come protocol-relative ("//yt3.ggpht.com/…").
    static func absoluteImageURL(_ url: String) -> String {
        url.hasPrefix("//") ? "https:" + url : url
    }

    // MARK: Comments

    public static func commentsPage(_ data: Data, videoId: String) throws -> CommentsPage {
        let root = try object(data)
        let entities = Entities(root)
        var page = CommentsPage(countText: nil, threads: [], nextToken: nil)
        for item in continuationItems(root) {
            if let header = dict(item, "commentsHeaderRenderer") {
                // commentsCount is mweb's short form ("46K"); countText is "46,068" + " Comments".
                page.countText = text(header["commentsCount"])
                    ?? nonEmpty((array(header, "countText", "runs")?.first as? [String: Any])?["text"] as? String)
            } else if let thread = dict(item, "commentThreadRenderer") {
                let model = dict(thread, "commentViewModel", "commentViewModel") ?? dict(thread, "commentViewModel")
                guard let model, let comment = entities.comment(model, videoId: videoId) else { continue }
                let replies = array(thread, "replies", "commentRepliesRenderer", "contents")?.lazy
                    .compactMap { continuationToken(dict($0, "continuationItemRenderer")) }.first
                page.threads.append(Thread(comment: comment, repliesToken: replies))
            } else if let next = continuationToken(dict(item, "continuationItemRenderer")) {
                page.nextToken = next
            }
        }
        return page
    }

    /// The first `WatchDetails.replyLimit` replies, in YouTube's order.
    public static func replies(_ data: Data, videoId: String) throws -> [WatchDetails.Comment] {
        let root = try object(data)
        let entities = Entities(root)
        let comments = continuationItems(root).compactMap { item -> WatchDetails.Comment? in
            guard let model = dict(item, "commentViewModel", "commentViewModel") ?? dict(item, "commentViewModel") else { return nil }
            return entities.comment(model, videoId: videoId)
        }
        return Array(comments.prefix(WatchDetails.replyLimit))
    }

    /// Every item of every reload/append action, in order.
    static func continuationItems(_ root: [String: Any]) -> [Any] {
        var items: [Any] = []
        for endpoint in array(root, "onResponseReceivedEndpoints") ?? [] {
            for key in ["reloadContinuationItemsCommand", "appendContinuationItemsAction"] {
                items += array(endpoint, key, "continuationItems") ?? []
            }
        }
        return items
    }

    /// A continuationItemRenderer's token: continuationEndpoint (comments) or a "Show more
    /// replies" button (replies).
    static func continuationToken(_ renderer: [String: Any]?) -> String? {
        guard let renderer else { return nil }
        let token = (dict(renderer, "continuationEndpoint", "continuationCommand")
            ?? dict(renderer, "button", "buttonRenderer", "command", "continuationCommand"))?["token"] as? String
        return token.flatMap { isToken($0) ? $0 : nil }
    }

    /// frameworkUpdates' comment entities, by key.
    struct Entities {
        var comments: [String: [String: Any]] = [:]
        var toolbarStates: [String: [String: Any]] = [:]

        init(_ root: [String: Any]) {
            for mutation in array(root, "frameworkUpdates", "entityBatchUpdate", "mutations") ?? [] {
                guard let mutation = mutation as? [String: Any], let payload = mutation["payload"] as? [String: Any] else { continue }
                if let comment = payload["commentEntityPayload"] as? [String: Any],
                   let key = (comment["key"] as? String) ?? (mutation["entityKey"] as? String) {
                    comments[key] = comment
                } else if let state = payload["engagementToolbarStateEntityPayload"] as? [String: Any],
                          let key = (state["key"] as? String) ?? (mutation["entityKey"] as? String) {
                    toolbarStates[key] = state
                }
            }
        }

        func comment(_ model: [String: Any], videoId: String) -> WatchDetails.Comment? {
            guard let key = model["commentKey"] as? String, let entity = comments[key] else { return nil }
            let properties = entity["properties"] as? [String: Any] ?? [:]
            let author = entity["author"] as? [String: Any] ?? [:]
            let toolbar = entity["toolbar"] as? [String: Any] ?? [:]
            guard let id = (model["commentId"] as? String) ?? (properties["commentId"] as? String) else { return nil }
            let content = (properties["content"] as? [String: Any]).map { styledText($0, videoId: videoId) }
                ?? WatchDetails.Description(text: "")
            let stateKey = (model["toolbarStateKey"] as? String) ?? (properties["toolbarStateKey"] as? String)
            let hearted = stateKey.flatMap { toolbarStates[$0]?["heartState"] as? String } == CONFIG.heartedState
            let replyCount = toolbar["replyCount"] as? String
            return WatchDetails.Comment(
                id: id,
                author: (author["displayName"] as? String) ?? "",
                authorChannelId: author["channelId"] as? String,
                authorAvatarURL: (author["avatarThumbnailUrl"] as? String).map(absoluteImageURL),
                isVerified: (author["isVerified"] as? Bool) ?? false,
                isCreator: (author["isCreator"] as? Bool) ?? false,
                pinnedText: nonEmpty(model["pinnedText"] as? String),
                heartText: hearted ? nonEmpty(toolbar["heartActiveTooltip"] as? String) : nil,
                text: content.text, links: content.links,
                publishedTime: nonEmpty(properties["publishedTime"] as? String),
                likeCountText: toolbar["likeCountNotliked"] as? String,
                replyCountText: nonEmpty(replyCount))
        }
    }

    // MARK: Text and links

    /// `{content, commandRuns}` (attributedDescription, a comment's content) → text + links.
    static func styledText(_ object: [String: Any], videoId: String) -> WatchDetails.Description {
        let text = object["content"] as? String ?? ""
        let units = text.utf16.count
        var links: [WatchDetails.Link] = []
        for run in object["commandRuns"] as? [Any] ?? [] {
            guard let run = run as? [String: Any], let length = run["length"] as? Int, length > 0 else { continue }
            let start = run["startIndex"] as? Int ?? 0  // proto3 JSON omits zeros
            guard start >= 0, start + length <= units,
                  let command = dict(run, "onTap", "innertubeCommand"),
                  var link = link(command, videoId: videoId) else { continue }
            link.start = start
            link.length = length
            links.append(link)
        }
        return WatchDetails.Description(text: text, links: links)
    }

    /// One innertube command → a Link (offsets filled in by the caller); nil for commands that
    /// don't navigate (hashtag search menus, unknown endpoints).
    static func link(_ command: [String: Any], videoId: String) -> WatchDetails.Link? {
        if let watch = command["watchEndpoint"] as? [String: Any] {
            let target = watch["videoId"] as? String ?? videoId
            let seconds = watch["startTimeSeconds"] as? Int ?? 0
            if target == videoId { return WatchDetails.Link(start: 0, length: 0, seconds: max(0, seconds)) }
            guard OfflineVideo.isVideoId(target) else { return nil }
            return WatchDetails.Link(start: 0, length: 0, url: CONFIG.linkOrigin + "/watch?v=\(target)" + (seconds > 0 ? "&t=\(seconds)s" : ""))
        }
        if let reel = command["reelWatchEndpoint"] as? [String: Any], let target = reel["videoId"] as? String,
           OfflineVideo.isVideoId(target) {
            return WatchDetails.Link(start: 0, length: 0, url: CONFIG.linkOrigin + "/shorts/\(target)")
        }
        if let browse = command["browseEndpoint"] as? [String: Any] {
            if let path = browse["canonicalBaseUrl"] as? String, path.hasPrefix("/") {
                return WatchDetails.Link(start: 0, length: 0, url: CONFIG.linkOrigin + path)
            }
            guard let id = browse["browseId"] as? String, id.hasPrefix("UC") else { return nil }
            return WatchDetails.Link(start: 0, length: 0, url: CONFIG.linkOrigin + "/channel/\(id)")
        }
        if let endpoint = command["urlEndpoint"] as? [String: Any], let url = endpoint["url"] as? String,
           let resolved = externalURL(url) {
            return WatchDetails.Link(start: 0, length: 0, url: resolved)
        }
        return nil
    }

    /// An urlEndpoint's target: YouTube's /redirect wrapper removed (its `q`), relative paths made
    /// absolute on mweb. nil for anything that isn't http(s).
    static func externalURL(_ url: String) -> String? {
        if url.hasPrefix("/") { return url.hasPrefix("//") ? "https:" + url : CONFIG.linkOrigin + url }
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        let host = components.host?.lowercased() ?? ""
        if (host == "youtube.com" || host.hasSuffix(".youtube.com")) && components.path == "/redirect" {
            guard let target = components.queryItems?.first(where: { $0.name == "q" })?.value else { return nil }
            return externalURL(target)
        }
        return url
    }

    // MARK: Images

    /// A stable, plain file name for an image URL: FNV-1a 64 of the URL in hex + its extension
    /// (`.jpg` when the URL has none, as yt3.ggpht.com avatars don't).
    public static func imageFileName(for url: String) -> String {
        var ext = "jpg"
        if let path = URLComponents(string: url)?.path, let dot = path.lastIndex(of: ".") {
            let candidate = path[path.index(after: dot)...].lowercased()
            if ["jpg", "jpeg", "png", "webp", "gif"].contains(candidate) { ext = candidate }
        }
        return FNV1a.hex64(url) + "." + ext
    }

    /// Every image the offline page shows: the thumbnail, the channel avatar, then each comment's
    /// and its replies' avatars; de-duplicated, in that order.
    public static func imageURLs(in details: WatchDetails) -> [String] {
        var seen = Set<String>()
        var urls: [String] = []
        func add(_ url: String?) {
            guard let url, !url.isEmpty, seen.insert(url).inserted else { return }
            urls.append(url)
        }
        add(details.thumbnailURL)
        add(details.channel.avatarURL)
        for comment in details.comments {
            add(comment.authorAvatarURL)
            for reply in comment.replies { add(reply.authorAvatarURL) }
        }
        return urls
    }

    // MARK: JSON helpers

    static func object(_ data: Data) throws -> [String: Any] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ParseError("not a JSON object")
        }
        return root
    }

    static func dict(_ value: Any?, _ path: String...) -> [String: Any]? {
        walk(value, path) as? [String: Any]
    }

    static func array(_ value: Any?, _ path: String...) -> [Any]? {
        walk(value, path) as? [Any]
    }

    private static func walk(_ value: Any?, _ path: [String]) -> Any? {
        var current = value
        for key in path { current = (current as? [String: Any])?[key] }
        return current
    }

    /// `{simpleText}` or `{runs: [{text}]}` → the text (nil when empty or missing).
    static func text(_ value: Any?) -> String? {
        guard let value = value as? [String: Any] else { return nil }
        if let simple = value["simpleText"] as? String { return nonEmpty(simple) }
        if let content = value["content"] as? String { return nonEmpty(content) }
        let runs = (value["runs"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["text"] as? String }
        return nonEmpty(runs.joined())
    }

    static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
