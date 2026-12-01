// PastedLink: YouTube links found in pasted text (PLAN.md §6.2). Owner: Module B.

import Foundation
import Testing
@testable import YTCore

@Suite("PastedLink")
struct PastedLinkTests {
    static let id = "dQw4w9WgXcQ"
    let id = Self.id

    func playerURL(_ text: String) -> String? {
        if case .openInPlayer(let request) = PastedLink.decision(for: text) { return request.watchURL.absoluteString }
        return nil
    }

    @Test("PastedLink › plain links › open in the player", arguments: [
        "https://youtu.be/\(id)",
        "https://www.youtube.com/watch?v=\(id)",
        "http://youtube.com/watch?v=\(id)&feature=share",
        "https://m.youtube.com/watch?v=\(id)",
        "https://music.youtube.com/watch?v=\(id)&si=abc",
        "  https://youtu.be/\(id)?si=XyZ  \n",
    ])
    func plainLinks(text: String) {
        #expect(playerURL(text) == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › start time and playlist › kept")
    func startAndPlaylist() {
        #expect(playerURL("https://youtu.be/\(id)?t=90") == "https://m.youtube.com/watch?v=\(id)&t=90s")
        #expect(playerURL("https://www.youtube.com/watch?v=\(id)&list=PL123&index=4")
                == "https://m.youtube.com/watch?v=\(id)&list=PL123&index=4")
    }

    @Test("PastedLink › Shorts and live › open in the player")
    func shortsAndLive() {
        #expect(playerURL("https://youtube.com/shorts/\(id)?si=1") == "https://m.youtube.com/shorts/\(id)")
        #expect(playerURL("https://www.youtube.com/live/\(id)") == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › link in share text › found", arguments: [
        "Never Gonna Give You Up https://youtu.be/\(id)?si=abc",
        "check this out: https://youtu.be/\(id).",
        "(https://youtu.be/\(id))",
        "<https://youtu.be/\(id)>",
        "“https://youtu.be/\(id)”",
        "first line\nhttps://youtu.be/\(id)\nlast line",
    ])
    func inShareText(text: String) {
        #expect(playerURL(text) == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › no scheme › found", arguments: [
        "youtu.be/\(id)",
        "www.youtube.com/watch?v=\(id)",
        "YouTube.com/watch?v=\(id)",
        "watch this youtube.com/watch?v=\(id)!",
    ])
    func noScheme(text: String) {
        #expect(playerURL(text) == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › bare video ID › opens in the player")
    func bareID() {
        #expect(playerURL(Self.id) == "https://m.youtube.com/watch?v=\(id)")
        #expect(playerURL(" \(Self.id)\n") == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › video beats an earlier page link")
    func videoWins() {
        let text = "channel https://www.youtube.com/@someone and video https://youtu.be/\(Self.id)"
        #expect(playerURL(text) == "https://m.youtube.com/watch?v=\(id)")
    }

    @Test("PastedLink › YouTube page › opens in browse")
    func page() {
        #expect(PastedLink.decision(for: "https://www.youtube.com/@someone")
                == .openInBrowse(URL(string: "https://m.youtube.com/@someone")!))
        #expect(PastedLink.decision(for: "youtube.com/playlist?list=PL123")
                == .openInBrowse(URL(string: "https://m.youtube.com/playlist?list=PL123")!))
    }

    @Test("PastedLink › not YouTube › nil", arguments: [
        "",
        "hello world",
        "https://example.com/watch?v=\(id)",
        "https://notyoutube.com/watch?v=\(id)",
        "youtube.community/watch?v=\(id)",
        "ftp://youtube.com/watch?v=\(id)",
        "https://accounts.google.com/",
        "dQw4w9WgXc",                       // 10 characters
        "a dQw4w9WgXcQ in a sentence",     // IDs only count on their own
    ])
    func notYouTube(text: String) {
        #expect(PastedLink.decision(for: text) == nil)
    }
}
