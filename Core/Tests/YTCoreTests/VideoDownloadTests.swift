// Downloads (PLAN.md §6.8). Owner: Module D.
// Fixtures: js/fixtures/player/2026-12-12-player_visionos-0e3GPea1Tyg.json (anonymous VISIONOS
// /player, trimmed and scrubbed; its 720p video + audio downloaded completely on 2026-12-12) and
// js/fixtures/player/2026-11-24-player-*.json (anonymous MWEB: SABR, itag 18 often ciphered).

import Foundation
import Testing
@testable import YTCore

@Suite("Download › VideoDownload")
struct VideoDownloadTests {
    static let visionFixture = "js/fixtures/player/2026-12-12-player_visionos-0e3GPea1Tyg.json"

    static func mweb(_ id: String) throws -> Data {
        try Repo.data("js/fixtures/player/2026-11-24-player-\(id).json")
    }

    @Test("choose › VISIONOS 0e3GPea1Tyg › 1080p H.264 video + default-track AAC audio")
    func visionChoice() throws {
        let choice = try VideoDownload.choose(fromPlayerResponse: try Repo.data(Self.visionFixture), videoId: "0e3GPea1Tyg")
        #expect(choice.video.itag == 137)
        #expect(choice.video.mimeType.hasPrefix("video/mp4"))
        #expect(choice.video.mimeType.contains("avc1"))
        #expect(choice.video.contentLength == 586_770_055)
        #expect(choice.qualityLabel == "1080p")
        // The video is dubbed into 23 languages: itag 140 exists once per language.
        let audio = try #require(choice.audio)
        #expect(audio.itag == 140)
        #expect(audio.contentLength == 24_944_676)
        #expect(choice.totalBytes == Int64(586_770_055 + 24_944_676))
        #expect(choice.title == "$456,000 Squid Game In Real Life!")
        #expect(choice.author == "MrBeast")
        #expect(choice.lengthSeconds == 1541)
    }

    @Test("choose › VISIONOS 0e3GPea1Tyg › maxHeight 720 picks itag 136")
    func visionMaxHeight() throws {
        let choice = try VideoDownload.choose(fromPlayerResponse: try Repo.data(Self.visionFixture), videoId: "0e3GPea1Tyg", maxHeight: 720)
        #expect(choice.video.itag == 136)
        #expect(choice.video.contentLength == 204_566_760)
    }

    @Test("choose › VISIONOS fixture asked for another video › otherVideo")
    func otherVideo() throws {
        #expect(throws: VideoDownload.Unavailable.otherVideo("0e3GPea1Tyg")) {
            try VideoDownload.choose(fromPlayerResponse: try Repo.data(Self.visionFixture), videoId: "dQw4w9WgXcQ")
        }
    }

    @Test("choose › MWEB 0e3GPea1Tyg › falls back to plain progressive itag 18")
    func mwebPlainProgressive() throws {
        let choice = try VideoDownload.choose(fromPlayerResponse: try Self.mweb("0e3GPea1Tyg"), videoId: "0e3GPea1Tyg")
        #expect(choice.video.itag == 18)
        #expect(choice.audio == nil)
        #expect(choice.totalBytes == 134_042_170)
    }

    @Test("choose › MWEB dQw4w9WgXcQ and kJQP7kiw5Fk › cipherOnly")
    func mwebCipherOnly() throws {
        for id in ["dQw4w9WgXcQ", "kJQP7kiw5Fk"] {
            #expect(throws: VideoDownload.Unavailable.cipherOnly) {
                try VideoDownload.choose(fromPlayerResponse: try Self.mweb(id), videoId: id)
            }
        }
    }

    @Test("choose › synthetic responses › errors, DRC and dubbed audio, VP9 skipped")
    func synthetic() throws {
        func run(_ object: [String: Any]) throws(VideoDownload.Unavailable) -> VideoDownload.Choice {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return try VideoDownload.choose(fromPlayerResponse: data, videoId: "aaaaaaaaaaa")
        }
        let ok: [String: Any] = ["status": "OK"]
        #expect(throws: VideoDownload.Unavailable.unplayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you’re not a bot")) {
            try run(["playabilityStatus": ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"]])
        }
        #expect(throws: VideoDownload.Unavailable.live) {
            try run(["playabilityStatus": ok, "videoDetails": ["videoId": "aaaaaaaaaaa", "isLive": true]])
        }
        #expect(throws: VideoDownload.Unavailable.sabrOnly) {
            try run(["playabilityStatus": ok, "streamingData": ["serverAbrStreamingUrl": "https://x", "adaptiveFormats": []]])
        }
        #expect(throws: VideoDownload.Unavailable.noFormats) { try run(["playabilityStatus": ok]) }
        #expect(throws: VideoDownload.Unavailable.malformed) {
            try VideoDownload.choose(fromPlayerResponse: Data("[".utf8), videoId: "aaaaaaaaaaa")
        }
        let choice = try run(["playabilityStatus": ok, "videoDetails": ["title": ""], "streamingData": ["adaptiveFormats": [
            ["itag": 248, "mimeType": "video/webm; codecs=\"vp9\"", "height": 1080, "bitrate": 9, "url": "https://vp9"],
            ["itag": 136, "mimeType": "video/mp4; codecs=\"avc1.4d401f\"", "height": 720, "bitrate": 5, "url": "https://v720"],
            ["itag": 135, "mimeType": "video/mp4; codecs=\"avc1.4d401e\"", "height": 480, "bitrate": 3, "url": "https://v480"],
            ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 130, "isDrc": true, "url": "https://drc"],
            ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 128,
             "audioTrack": ["audioIsDefault": false, "id": "de.3"], "url": "https://dub"],
            ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 127,
             "audioTrack": ["audioIsDefault": true, "id": "en.4"], "url": "https://original"],
        ]]])
        #expect(choice.video.url == "https://v720")
        #expect(choice.audio?.url == "https://original")
        #expect(choice.title == "aaaaaaaaaaa")
        #expect(choice.totalBytes == nil)
    }

    @Test("playerRequest › VISIONOS body and headers, with and without visitorData")
    func playerRequest() throws {
        let visitor = "CgtBYmNEZWZHaElqSyiAgICABjIKCgJVUxIEGgAgOQ%3D%3D"
        let request = try #require(VideoDownload.playerRequest(videoId: "dQw4w9WgXcQ", visitorData: visitor))
        #expect(request.url.absoluteString == "https://m.youtube.com/youtubei/v1/player?prettyPrint=false")
        #expect(request.headers["X-YouTube-Client-Name"] == "101")
        #expect(request.headers["X-YouTube-Client-Version"] == "1.02")
        #expect(request.headers["X-Goog-Visitor-Id"] == visitor)
        #expect(request.headers["User-Agent"] == VideoDownload.Client.visionOS.userAgent)
        #expect(request.headers["Origin"] == "https://www.youtube.com")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["videoId"] as? String == "dQw4w9WgXcQ")
        let client = try #require((body["context"] as? [String: Any])?["client"] as? [String: Any])
        #expect(client["clientName"] as? String == "VISIONOS")
        #expect(client["deviceModel"] as? String == "RealityDevice17,1")
        #expect(client["visitorData"] as? String == visitor)

        let anonymous = try #require(VideoDownload.playerRequest(videoId: "dQw4w9WgXcQ", visitorData: nil))
        #expect(anonymous.headers["X-Goog-Visitor-Id"] == nil)
        #expect(VideoDownload.playerRequest(videoId: "bad", visitorData: nil) == nil)
        #expect(VideoDownload.playerRequest(videoId: "dQw4w9WgXcQ", visitorData: "a\"b<script>xxxxxxxxxxxx") == nil)
    }

    @Test("visitorData › page ytcfg › token-shaped values only")
    func visitorData() throws {
        #expect(VideoDownload.visitorData(fromPage: #"x"VISITOR_DATA":"CgtBYmNEZWZHaElqSyiAgICABg%3D%3D","y"#) == "CgtBYmNEZWZHaElqSyiAgICABg%3D%3D")
        #expect(VideoDownload.visitorData(fromPage: "<html></html>") == nil)
        // Today's values are long (456 chars on 2026-12-12); a 300-char cap dropped them on device.
        let long = "CgtYT0Zud2lnc29wVSjBpPfYBjIKCgJVUxIEGgAgOEgBYq0CCqoC" + String(repeating: "Q3R3QkNBVVNqZ0VC", count: 25) + "%3D%3D"
        #expect(long.count > 400)
        #expect(VideoDownload.visitorData(fromPage: #"\u0026hl\u003den","SEND_VISITOR_DATA":true,"VISITOR_DATA":""# + long + #"","x":1"#) == long)
        #expect(VideoDownload.playerRequest(videoId: "dQw4w9WgXcQ", visitorData: long)?.headers["X-Goog-Visitor-Id"] == long)
        // Committed fixtures are redacted.
        let html = try #require(String(data: try Repo.data("js/fixtures/html/2026-11-24-home-home.html"), encoding: .utf8))
        #expect(VideoDownload.visitorData(fromPage: html) == nil)
    }

    @Test("fileName › strips path and reserved characters, keeps the id")
    func fileNames() {
        #expect(VideoDownload.fileName(title: "a/b: c?", videoId: "dQw4w9WgXcQ") == "ab c [dQw4w9WgXcQ].mp4")
        #expect(VideoDownload.fileName(title: "  ..\n ", videoId: "dQw4w9WgXcQ") == "dQw4w9WgXcQ.mp4")
        #expect(VideoDownload.fileName(title: String(repeating: "x", count: 200), videoId: "id") == String(repeating: "x", count: 80) + " [id].mp4")
    }

    @Test("chunks (10 MiB default) and Content-Range")
    func ranges() {
        #expect(VideoDownload.chunks(total: 25, chunk: 10) == [0...9, 10...19, 20...24])
        #expect(VideoDownload.chunks(total: 10, chunk: 10) == [0...9])
        #expect(VideoDownload.chunks(total: 0, chunk: 10).isEmpty)
        #expect(VideoDownload.chunks(total: 204_566_760).count == 20)
        #expect(VideoDownload.totalFromContentRange("bytes 0-99/1234") == 1234)
        #expect(VideoDownload.totalFromContentRange("bytes 0-99/*") == nil)
    }
}
