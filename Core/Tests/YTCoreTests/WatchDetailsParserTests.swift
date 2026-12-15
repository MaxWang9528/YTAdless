// Offline watch details (PLAN.md §6.8, offline player 2026-12-15). Owner: Module D.
// Fixtures: js/fixtures/next/2026-12-15-*.json, anonymous WEB /next answers captured from WSL on
// 2026-12-15 and trimmed (tracking, onesie URLs with the client IP, visitorData removed):
//   next-0e3GPea1Tyg (MrBeast: /redirect description links, channel links),
//   next-rfscVS0vtbw (freeCodeCamp: 41 timestamps, other-video links, emoji before late spans),
//   next_comments-rfscVS0vtbw (page 1: pinned creator comment, 2 hearted, 35 timestamps in one),
//   next_comments_page2-0e3GPea1Tyg (appendContinuationItemsAction page),
//   next_replies-rfscVS0vtbw (10 replies of the pinned comment, @mention links),
//   next_comments_off-XqZsoesa55w (made for kids: "Comments are turned off.").

import Foundation
import Testing
@testable import YTCore

@Suite("Download › WatchDetailsParser")
struct WatchDetailsParserTests {
    static func fixture(_ name: String) throws -> Data {
        try Repo.data("js/fixtures/next/2026-12-15-\(name).json")
    }

    static let savedAt = "2026-12-15T10:00:00Z"

    /// The UTF-16 slice a Link covers (how the page will slice it in JS).
    static func slice(_ text: String, _ link: WatchDetails.Link) -> String? {
        let units = Array(text.utf16)
        guard link.start >= 0, link.start + link.length <= units.count else { return nil }
        return String(decoding: units[link.start..<(link.start + link.length)], as: UTF16.self)
    }

    // MARK: Requests

    @Test("nextRequest › 0e3GPea1Tyg › WEB client body and headers")
    func nextRequest() throws {
        let request = try #require(WatchDetailsParser.nextRequest(videoId: "0e3GPea1Tyg", visitorData: nil))
        #expect(request.url.absoluteString == "https://www.youtube.com/youtubei/v1/next?prettyPrint=false")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["videoId"] as? String == "0e3GPea1Tyg")
        let client = try #require((body["context"] as? [String: Any])?["client"] as? [String: Any])
        #expect(client["clientName"] as? String == "WEB")
        #expect(client["hl"] as? String == "en")
        #expect(client["visitorData"] == nil)
        #expect(request.headers["X-YouTube-Client-Name"] == "1")
        #expect(request.headers["X-YouTube-Client-Version"] == WatchDetailsParser.CONFIG.clientVersion)
        #expect(request.headers["X-Goog-Visitor-Id"] == nil)
        #expect(request.headers["Cookie"] == nil)
    }

    @Test("continuationRequest › token + visitorData › both in body, visitor header")
    func continuationRequest() throws {
        let visitor = "CgtYT0Zud2lnc29wVSjBpPfYBjIKCgJVUxIEGgAgOEgB"
        let token = "Eg0SCzBlM0dQZWExVHlnGAYyJSIRIgswZTNHUGVhMVR5ZzAAeAJCEGNvbW1lbnRzLXNlY3Rpb24%3D"
        let request = try #require(WatchDetailsParser.continuationRequest(token: token, visitorData: visitor))
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["continuation"] as? String == token)
        #expect(((body["context"] as? [String: Any])?["client"] as? [String: Any])?["visitorData"] as? String == visitor)
        #expect(request.headers["X-Goog-Visitor-Id"] == visitor)
    }

    @Test("requests › malformed id, token or visitorData › nil")
    func badRequests() {
        #expect(WatchDetailsParser.nextRequest(videoId: "short", visitorData: nil) == nil)
        #expect(WatchDetailsParser.nextRequest(videoId: "0e3GPea1Tyg", visitorData: "REDACTED") == nil)
        #expect(WatchDetailsParser.continuationRequest(token: "a\"b}c{d e", visitorData: nil) == nil)
        #expect(WatchDetailsParser.continuationRequest(token: "", visitorData: nil) == nil)
    }

    // MARK: /next

    @Test("watch › next-0e3GPea1Tyg › metadata, channel, comments token")
    func metadata() throws {
        let watch = try WatchDetailsParser.watch(fromNext: try Self.fixture("next-0e3GPea1Tyg"), videoId: "0e3GPea1Tyg", savedAt: Self.savedAt)
        let d = watch.details
        #expect(d.version == WatchDetails.currentVersion)
        #expect(d.videoId == "0e3GPea1Tyg")
        #expect(d.title == "$456,000 Squid Game In Real Life!")
        #expect(d.viewCountText == "995,726,984 views")
        #expect(d.shortViewCountText == "995M views")
        #expect(d.dateText == "Nov 24, 2021")
        #expect(d.relativeDateText == "5 years ago")
        #expect(d.likeCountText == "20M")
        #expect(d.lengthSeconds == nil)  // /next has none; the fetcher takes it from /player
        #expect(d.thumbnailURL == "https://i.ytimg.com/vi/0e3GPea1Tyg/hqdefault.jpg")
        #expect(d.channel == WatchDetails.Channel(
            name: "MrBeast", channelId: "UCX6OQ3DkcsbYNE6H8uQQuVA", path: "/@MrBeast",
            avatarURL: "https://yt3.ggpht.com/nxYrc_1_2f77DoBadyxMTmv7ZpRZapHR5jbuYe7PlPd5cIRJxtNNEYyOC0ZsxaDyJJzXrnJiuDE=s88-c-k-c0x00ffffff-no-rj",
            subscriberCountText: "531M subscribers", isVerified: true))
        #expect(d.comments.isEmpty)
        #expect(d.commentCountText == nil)
        #expect(d.savedAt == Self.savedAt)
        #expect(watch.commentsToken == "Eg0SCzBlM0dQZWExVHlnGAYyJSIRIgswZTNHUGVhMVR5ZzAAeAJCEGNvbW1lbnRzLXNlY3Rpb24%3D")
    }

    @Test("watch › next-0e3GPea1Tyg › /redirect links unwrapped, channel links absolute")
    func descriptionLinks0e3() throws {
        let d = try WatchDetailsParser.watch(fromNext: try Self.fixture("next-0e3GPea1Tyg"), videoId: "0e3GPea1Tyg", savedAt: Self.savedAt).details
        let text = d.description.text
        #expect(text.hasPrefix("MAKE SURE YOU WATCH UNTIL GLASS BRIDGE IT'S INSANE!"))
        let first = try #require(d.description.links.first)
        #expect(first.url == "https://www.beastgames.com/")
        #expect(Self.slice(text, first) == "https://www.beastgames.com")
        #expect(d.description.links.contains { $0.url == "https://prf.hn/l/6bNbQB3" })
        #expect(d.description.links.contains { $0.url == "https://m.youtube.com/channel/UCX6OQ3DkcsbYNE6H8uQQuVA" })
        #expect(!d.description.links.contains { $0.url?.contains("/redirect") ?? false })
        for link in d.description.links { #expect(Self.slice(text, link) != nil) }
    }

    @Test("watch › next-rfscVS0vtbw › timestamps seek, other videos link, UTF-16 offsets after emoji")
    func descriptionLinksPython() throws {
        let watch = try WatchDetailsParser.watch(fromNext: try Self.fixture("next-rfscVS0vtbw"), videoId: "rfscVS0vtbw", savedAt: Self.savedAt)
        let d = watch.details
        #expect(d.title == "Learn Python - Full Course for Beginners [Tutorial]")
        #expect(d.channel.path == "/@freecodecamp")
        #expect(d.channel.subscriberCountText == "12M subscribers")
        let text = d.description.text
        let links = d.description.links
        #expect(links.count == 47)
        // "0:00" has no startTimeSeconds (proto3 drops the zero).
        #expect(links[2] == WatchDetails.Link(start: 485, length: 4, seconds: 0))
        #expect(Self.slice(text, links[2]) == "0:00")
        #expect(links[3].seconds == 105)
        #expect(Self.slice(text, links[3]) == "1:45")
        #expect(links[36] == WatchDetails.Link(start: 1508, length: 7, seconds: 15643))
        #expect(Self.slice(text, links[36]) == "4:20:43")
        #expect(links.filter { $0.seconds != nil }.count == 35)
        // Other videos: absolute mweb watch URLs, no t= for a zero start.
        #expect(links[39].url == "https://m.youtube.com/watch?v=KJgsSFOSQv0")
        #expect(links[39].seconds == nil)
        // Late spans sit after emoji (surrogate pairs): a code-point slice would drift here.
        let late = try #require(links.last)
        #expect(late.url == "https://medium.freecodecamp.org/")
        #expect(Self.slice(text, late) == "https://medium.freecodecamp.org")
        #expect(text.unicodeScalars.contains { $0.value > 0xFFFF })
        #expect(links[37].url == "https://m.youtube.com/channel/UCvmINlrza7JHB1zkIOuXEbw")
        #expect(watch.commentsToken != nil)
    }

    @Test("watch › next_comments_off-XqZsoesa55w › no comments token")
    func commentsOff() throws {
        let watch = try WatchDetailsParser.watch(fromNext: try Self.fixture("next_comments_off-XqZsoesa55w"), videoId: "XqZsoesa55w", savedAt: Self.savedAt)
        #expect(watch.commentsToken == nil)
        #expect(!watch.details.title.isEmpty)
        #expect(watch.details.channel.isVerified)
    }

    @Test("watch › not a watch response › throws")
    func notWatch() {
        #expect(throws: WatchDetailsParser.ParseError.self) {
            try WatchDetailsParser.watch(fromNext: Data(#"{"playabilityStatus":{}}"#.utf8), videoId: "0e3GPea1Tyg", savedAt: Self.savedAt)
        }
        #expect(throws: WatchDetailsParser.ParseError.self) {
            try WatchDetailsParser.watch(fromNext: Data("<html>".utf8), videoId: "0e3GPea1Tyg", savedAt: Self.savedAt)
        }
    }

    @Test("watch › no like button › likeCountText nil")
    func noLikeButton() throws {
        let json = #"{"contents":{"twoColumnWatchNextResults":{"results":{"results":{"contents":[{"videoPrimaryInfoRenderer":{"title":{"runs":[{"text":"A"},{"text":"B"}]},"videoActions":{"menuRenderer":{"topLevelButtons":[]}}}}]}}}}}"#
        let d = try WatchDetailsParser.watch(fromNext: Data(json.utf8), videoId: "0e3GPea1Tyg", savedAt: Self.savedAt)
        #expect(d.details.title == "AB")
        #expect(d.details.likeCountText == nil)
        #expect(d.details.channel.name == "")
        #expect(d.commentsToken == nil)
    }

    // MARK: Comments

    @Test("commentsPage › next_comments-rfscVS0vtbw › 20 threads, count, next token")
    func commentsPage() throws {
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        #expect(page.countText == "46K")
        #expect(page.threads.count == 20)
        #expect(page.nextToken?.isEmpty == false)
        // Every thread but the one with no replies has a replies token.
        #expect(page.threads.filter { $0.repliesToken == nil }.map(\.comment.id) == ["UgwUX234p8riGOOLwhB4AaABAg"])
        #expect(page.threads[16].comment.replyCountText == nil)
        #expect(page.threads[16].comment.likeCountText == "2")
    }

    @Test("commentsPage › next_comments-rfscVS0vtbw › pinned creator comment joined by key")
    func pinned() throws {
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        let c = page.threads[0].comment
        #expect(c.id == "Ugxqcek3RUzxWv-4VqB4AaABAg")
        #expect(c.author == "@freecodecamp")
        #expect(c.authorChannelId == "UC8butISFwT-Wl7EV0hUK0BQ")
        #expect(c.authorAvatarURL?.hasSuffix("=s88-c-k-c0x00ffffff-no-rj") == true)
        #expect(c.isVerified && c.isCreator)
        #expect(c.pinnedText == "Pinned by @freecodecamp")
        #expect(c.heartText == nil)  // the tooltip is there, but heartState is UNHEARTED
        #expect(c.text == "Want more from Mike? He's starting a coding RPG/Bootcamp - https://simulator.dev/")
        #expect(c.links == [WatchDetails.Link(start: 59, length: 22, url: "https://simulator.dev/")])
        #expect(Self.slice(c.text, c.links[0]) == "https://simulator.dev/")
        #expect(c.publishedTime == "5 years ago")
        #expect(c.likeCountText == "4.7K")
        #expect(c.replyCountText == "148")
        #expect(c.replies.isEmpty)
    }

    @Test("commentsPage › next_comments-rfscVS0vtbw › hearted only where heartState says so")
    func hearts() throws {
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        let hearted = page.threads.filter { $0.comment.heartText != nil }
        #expect(hearted.map(\.comment.author) == ["@rajeswarynarasimman3728", "@davidlouda3305"])
        #expect(hearted.allSatisfy { $0.comment.heartText == "❤ by @freecodecamp" })
        #expect(page.threads.filter { $0.comment.pinnedText != nil }.count == 1)
        #expect(page.threads.filter(\.comment.isCreator).count == 1)
    }

    @Test("commentsPage › next_comments-rfscVS0vtbw › timestamp comment links seek (\\r\\n kept)")
    func commentTimestamps() throws {
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        let c = page.threads[6].comment
        #expect(c.author == "@sindid169")
        #expect(c.links.count == 35)
        #expect(c.links.allSatisfy { $0.seconds != nil && $0.url == nil })
        #expect(c.links[0] == WatchDetails.Link(start: 0, length: 4, seconds: 0))
        #expect(c.links[1].seconds == 105)
        #expect(Self.slice(c.text, c.links[1]) == "1:45")
        let last = try #require(c.links.last)
        #expect(last == WatchDetails.Link(start: 912, length: 7, seconds: 15643))
        #expect(Self.slice(c.text, last) == "4:20:43")
        #expect(c.text.contains("\r\n"))
    }

    @Test("commentsPage › next_comments_page2-0e3GPea1Tyg › append action: 20 threads, no header")
    func secondPage() throws {
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments_page2-0e3GPea1Tyg"), videoId: "0e3GPea1Tyg")
        #expect(page.countText == nil)
        #expect(page.threads.count == 20)
        #expect(page.nextToken != nil)
        #expect(page.threads.allSatisfy { !$0.comment.author.isEmpty && !$0.comment.id.isEmpty })
    }

    @Test("commentsPage › short list (hand-trimmed) › 2 threads, no next token, missing entity skipped")
    func shortList() throws {
        let json = #"""
        {"onResponseReceivedEndpoints":[
          {"reloadContinuationItemsCommand":{"continuationItems":[{"commentsHeaderRenderer":{"countText":{"runs":[{"text":"3"},{"text":" Comments"}]}}}]}},
          {"reloadContinuationItemsCommand":{"continuationItems":[
            {"commentThreadRenderer":{"commentViewModel":{"commentViewModel":{"commentKey":"k1","commentId":"c1","toolbarStateKey":"s1"}}}},
            {"commentThreadRenderer":{"commentViewModel":{"commentViewModel":{"commentKey":"missing","commentId":"c9"}}}},
            {"commentThreadRenderer":{"commentViewModel":{"commentViewModel":{"commentKey":"k2","commentId":"c2"}},
              "replies":{"commentRepliesRenderer":{"contents":[{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"REPLIES_TOKEN_2"}}}}]}}}}
          ]}}],
         "frameworkUpdates":{"entityBatchUpdate":{"mutations":[
          {"entityKey":"k1","payload":{"commentEntityPayload":{"key":"k1","properties":{"content":{"content":"hi"},"publishedTime":"1 day ago"},"author":{"displayName":"@a","avatarThumbnailUrl":"//yt3.ggpht.com/a=s88"},"toolbar":{"likeCountNotliked":"","replyCount":"","heartActiveTooltip":"❤ by @x"}}}},
          {"entityKey":"s1","payload":{"engagementToolbarStateEntityPayload":{"key":"s1","heartState":"TOOLBAR_HEART_STATE_HEARTED"}}},
          {"entityKey":"k2","payload":{"commentEntityPayload":{"key":"k2","properties":{"content":{"content":"yo"}},"author":{"displayName":"@b"},"toolbar":{"replyCount":"2"}}}}
         ]}}}
        """#
        let page = try WatchDetailsParser.commentsPage(Data(json.utf8), videoId: "0e3GPea1Tyg")
        #expect(page.countText == "3")  // no commentsCount: countText's first run
        #expect(page.threads.map(\.comment.id) == ["c1", "c2"])
        #expect(page.nextToken == nil)
        let first = page.threads[0]
        #expect(first.repliesToken == nil)
        #expect(first.comment.heartText == "❤ by @x")
        #expect(first.comment.likeCountText == "")
        #expect(first.comment.replyCountText == nil)
        #expect(first.comment.authorAvatarURL == "https://yt3.ggpht.com/a=s88")
        #expect(page.threads[1].repliesToken == "REPLIES_TOKEN_2")
        #expect(page.threads[1].comment.replyCountText == "2")
        #expect(page.threads[1].comment.heartText == nil)
    }

    @Test("commentsPage › empty object › no threads")
    func emptyPage() throws {
        let page = try WatchDetailsParser.commentsPage(Data("{}".utf8), videoId: "0e3GPea1Tyg")
        #expect(page == WatchDetailsParser.CommentsPage(countText: nil, threads: [], nextToken: nil))
    }

    // MARK: Replies

    @Test("replies › next_replies-rfscVS0vtbw › first 5 in YouTube's order, @mention links")
    func replies() throws {
        let replies = try WatchDetailsParser.replies(try Self.fixture("next_replies-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        #expect(replies.count == WatchDetails.replyLimit)
        #expect(replies.map(\.author) == ["@NiceGriffin", "@amineelarif7001", "@swallowedinthesea11", "@ML7Michael", "@ntg2793"])
        #expect(replies[0].id == "Ugxqcek3RUzxWv-4VqB4AaABAg.9KfqSt2yyXD9KfrpCoUbVk")
        #expect(replies[0].text == "Am I first? Would be kinda cool.")
        #expect(replies[0].replyCountText == nil)
        let mention = try #require(replies[1].links.first)
        #expect(mention == WatchDetails.Link(start: 0, length: 14, url: "https://m.youtube.com/channel/UC11MpIC39fj8peKbY6NLHvQ"))
        #expect(Self.slice(replies[1].text, mention)?.contains("@NiceGriffin") == true)
        #expect(replies[2].text.contains("😢"))
    }

    // MARK: Links

    @Test("link › url forms › unwrapped, absolute, non-http dropped")
    func linkForms() {
        func url(_ raw: String) -> String? { WatchDetailsParser.externalURL(raw) }
        #expect(url("https://www.youtube.com/redirect?event=comments&redir_token=x&q=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1") == "https://example.com/a?b=1")
        #expect(url("https://example.com/page") == "https://example.com/page")
        #expect(url("/hashtag/python") == "https://m.youtube.com/hashtag/python")
        #expect(url("https://www.youtube.com/redirect?event=x") == nil)
        #expect(url("javascript:alert(1)") == nil)
        #expect(url("https://www.youtube.com/redirect?q=javascript%3Aalert(1)") == nil)
        let other = WatchDetailsParser.link(["watchEndpoint": ["videoId": "dQw4w9WgXcQ", "startTimeSeconds": 42]], videoId: "0e3GPea1Tyg")
        #expect(other?.url == "https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=42s")
        let short = WatchDetailsParser.link(["reelWatchEndpoint": ["videoId": "dQw4w9WgXcQ"]], videoId: "0e3GPea1Tyg")
        #expect(short?.url == "https://m.youtube.com/shorts/dQw4w9WgXcQ")
        #expect(WatchDetailsParser.link(["searchEndpoint": ["query": "x"]], videoId: "0e3GPea1Tyg") == nil)
    }

    @Test("styledText › out-of-range and missing-length runs › dropped")
    func badRuns() {
        let object: [String: Any] = ["content": "ab😀c", "commandRuns": [
            ["startIndex": 2, "length": 2, "onTap": ["innertubeCommand": ["watchEndpoint": ["videoId": "0e3GPea1Tyg", "startTimeSeconds": 5]]]],
            ["startIndex": 4, "length": 2, "onTap": ["innertubeCommand": ["watchEndpoint": ["videoId": "0e3GPea1Tyg"]]]],
            ["startIndex": 0, "onTap": ["innertubeCommand": ["watchEndpoint": ["videoId": "0e3GPea1Tyg"]]]],
        ]]
        let text = WatchDetailsParser.styledText(object, videoId: "0e3GPea1Tyg")
        #expect(text.links == [WatchDetails.Link(start: 2, length: 2, seconds: 5)])
        #expect(Self.slice(text.text, text.links[0]) == "😀")
    }

    // MARK: Images and assembly

    @Test("imageFileName › URLs › stable, plain, extension kept or .jpg")
    func imageNames() {
        let avatar = "https://yt3.ggpht.com/nxYrc_1_2f77DoBadyxMTmv7ZpRZapHR5jbuYe7PlPd5cIRJxtNNEYyOC0ZsxaDyJJzXrnJiuDE=s88-c-k-c0x00ffffff-no-rj"
        let name = WatchDetailsParser.imageFileName(for: avatar)
        #expect(name == FNV1a.hex64(avatar) + ".jpg")
        #expect(name == WatchDetailsParser.imageFileName(for: avatar))
        #expect(OfflineVideo.isPlainName(name))
        #expect(WatchDetailsParser.imageFileName(for: "https://i.ytimg.com/vi/0e3GPea1Tyg/hqdefault.jpg").hasSuffix(".jpg"))
        #expect(WatchDetailsParser.imageFileName(for: "https://example.com/a.webp?x=1").hasSuffix(".webp"))
        #expect(WatchDetailsParser.imageFileName(for: "https://example.com/a.exe").hasSuffix(".jpg"))
        #expect(WatchDetailsParser.imageFileName(for: "https://a/1") != WatchDetailsParser.imageFileName(for: "https://a/2"))
    }

    @Test("assembled › rfscVS0vtbw fixtures › image URLs ordered and unique; encodes and decodes")
    func assembled() throws {
        var details = try WatchDetailsParser.watch(fromNext: try Self.fixture("next-rfscVS0vtbw"), videoId: "rfscVS0vtbw", savedAt: Self.savedAt).details
        let page = try WatchDetailsParser.commentsPage(try Self.fixture("next_comments-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        details.commentCountText = page.countText
        details.comments = page.threads.map(\.comment)
        details.comments[0].replies = try WatchDetailsParser.replies(try Self.fixture("next_replies-rfscVS0vtbw"), videoId: "rfscVS0vtbw")
        details.lengthSeconds = 16063

        let urls = WatchDetailsParser.imageURLs(in: details)
        #expect(urls.first == "https://i.ytimg.com/vi/rfscVS0vtbw/hqdefault.jpg")
        #expect(urls[1] == details.channel.avatarURL)
        #expect(Set(urls).count == urls.count)
        // The creator's comment avatar is the same image as the channel's? Either way it appears once.
        #expect(urls.count <= 2 + 20 + 5)
        #expect(urls.contains(try #require(details.comments[0].replies[4].authorAvatarURL)))
        details.images = Dictionary(uniqueKeysWithValues: urls.map { ($0, WatchDetailsParser.imageFileName(for: $0)) })
        #expect(details.images.values.allSatisfy(OfflineVideo.isPlainName))

        let data = try JSONEncoder().encode(details)
        let decoded = try JSONDecoder().decode(WatchDetails.self, from: data)
        #expect(decoded == details)
        // The page reads exactly the sample's keys.
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sample = try Repo.jsonObject("TestVectors/watch-details/sample.json")
        #expect(Set(object.keys) == Set(sample.keys))
    }
}
