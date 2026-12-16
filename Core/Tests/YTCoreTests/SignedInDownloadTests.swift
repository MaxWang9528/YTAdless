// Signed-in (age-restricted) downloads (PLAN.md §6.8). Owner: Module D.
// The shapes mirror what yt-dlp 2026.12.06 sends and what the TVHTML5 /player answered on
// 2026-12-12 (scratch probes; raw responses carry the client IP, so they aren't fixtures).

import Foundation
import Testing
@testable import YTCore

@Suite("Download › SignedInDownload")
struct SignedInDownloadTests {
    @Test("pageConfig › mweb html fixture › STS, player id; redacted visitor; signed out")
    func pageConfigFixture() throws {
        let html = try #require(String(data: try Repo.data("js/fixtures/html/2026-11-24-watch-0e3GPea1Tyg.html"), encoding: .utf8))
        let config = VideoDownload.pageConfig(fromPage: html)
        #expect(config.signatureTimestamp == 20779)
        #expect(config.playerId == "b485e332")
        #expect(config.visitorData == nil)
        #expect(config.loggedIn == false)
    }

    @Test("pageConfig › signed-in ytcfg › session values")
    func pageConfigSignedIn() {
        let visitor = "CgtYT0Zud2lnc29wVSjBpPfYBjIKCgJVUxIEGgAgOEgB"
        let html = #"{"LOGGED_IN":true,"SESSION_INDEX":0,"DELEGATED_SESSION_ID":"1234567890","USER_SESSION_ID":"9876","VISITOR_DATA":""#
            + visitor + #"","STS":20795001,"jsUrl":"/s/player/b6fad11a/player_es6_tcl.vflset/en_US/base.js"}"#
        let config = VideoDownload.pageConfig(fromPage: html)
        #expect(config == VideoDownload.PageConfig(visitorData: visitor, signatureTimestamp: 20795001, playerId: "b6fad11a",
                                                   loggedIn: true, sessionIndex: "0", delegatedSessionId: "1234567890",
                                                   userSessionId: "9876"))
        #expect(VideoDownload.pageConfig(fromPage: #""jsUrl":"/s/player/../x/base.js""#).playerId == nil)
    }

    @Test("player script › tcl URL and signatureTimestamp")
    func playerScript() {
        #expect(VideoDownload.playerScriptURL(playerId: "b6fad11a")?.absoluteString
                == "https://www.youtube.com/s/player/b6fad11a/player_ias_tcl.vflset/en_US/base.js")
        #expect(VideoDownload.playerScriptURL(playerId: "a/b") == nil)
        #expect(VideoDownload.signatureTimestamp(fromPlayerScript: "x=location.toString(),signatureTimestamp:20795001},f=") == 20795001)
        #expect(VideoDownload.signatureTimestamp(fromPlayerScript: "var a={sts : 20779,b:1}") == 20779)
        #expect(VideoDownload.signatureTimestamp(fromPlayerScript: "signatureTimestamp:12 sts:abc") == nil)
    }

    @Test("sidAuthorization › yt-dlp's preimages and layout")
    func sidAuthorization() {
        let fake: (String) -> String = { "H(\($0))" }
        let cookies = ["SAPISID": "S", "__Secure-1PAPISID": "ONE", "__Secure-3PAPISID": "THREE", "SID": "never"]
        #expect(VideoDownload.sidAuthorization(cookies: cookies, timestamp: 1_700_000_000, userSessionId: nil, sha1Hex: fake)
                == "SAPISIDHASH 1700000000_H(1700000000 S https://www.youtube.com) "
                + "SAPISID1PHASH 1700000000_H(1700000000 ONE https://www.youtube.com) "
                + "SAPISID3PHASH 1700000000_H(1700000000 THREE https://www.youtube.com)")
        #expect(VideoDownload.sidAuthorization(cookies: ["SAPISID": "S"], timestamp: 5, userSessionId: "usid", sha1Hex: fake)
                == "SAPISIDHASH 5_H(usid 5 S https://www.youtube.com)_u")
        // No SAPISID: __Secure-3PAPISID stands in for it, as in yt-dlp.
        #expect(VideoDownload.sidAuthorization(cookies: ["__Secure-3PAPISID": "T"], timestamp: 5, userSessionId: nil, sha1Hex: fake)
                == "SAPISIDHASH 5_H(5 T https://www.youtube.com) SAPISID3PHASH 5_H(5 T https://www.youtube.com)")
        #expect(VideoDownload.sidAuthorization(cookies: ["SID": "x"], timestamp: 5, userSessionId: nil, sha1Hex: fake) == nil)
        #expect(VideoDownload.hasAccountCookie(["YSC", "SAPISID"]))
        #expect(!VideoDownload.hasAccountCookie(["YSC", "VISITOR_INFO1_LIVE"]))
    }

    @Test("signedInPlayerRequest › TVHTML5 body and auth headers")
    func signedInRequest() throws {
        let page = VideoDownload.PageConfig(visitorData: "CgtYT0Zud2lnc29wVSjBpPfYBjIKCgJVUxIEGgAgOEgB", signatureTimestamp: 20795001,
                                            playerId: "b6fad11a", loggedIn: true, sessionIndex: "0",
                                            delegatedSessionId: nil, userSessionId: nil)
        let request = try #require(VideoDownload.signedInPlayerRequest(videoId: "4IEbcOGYpz8", page: page,
                                                                       signatureTimestamp: 20795001, authorization: "SAPISIDHASH 1_x"))
        #expect(request.url.absoluteString == "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        #expect(request.headers["X-YouTube-Client-Name"] == "7")
        #expect(request.headers["X-YouTube-Client-Version"] == "5.20260707")
        #expect(request.headers["User-Agent"] == "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version")
        #expect(request.headers["Authorization"] == "SAPISIDHASH 1_x")
        #expect(request.headers["X-Origin"] == "https://www.youtube.com")
        #expect(request.headers["X-Goog-AuthUser"] == "0")
        #expect(request.headers["X-Youtube-Bootstrap-Logged-In"] == "true")
        #expect(request.headers["X-Goog-Visitor-Id"] == page.visitorData)
        #expect(request.headers["Cookie"] == nil)  // the app adds it
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let client = try #require((body["context"] as? [String: Any])?["client"] as? [String: Any])
        #expect(client["clientName"] as? String == "TVHTML5")
        #expect(client["timeZone"] as? String == "UTC")
        #expect(client["utcOffsetMinutes"] as? Int == 0)
        #expect(client["gl"] == nil)
        let playback = (body["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
        #expect(playback?["signatureTimestamp"] as? Int == 20795001)
    }

    @Test("age gate and bot check › yt-dlp's reasons")
    func gates() {
        #expect(VideoDownload.isAgeGated(.unplayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age")))
        #expect(VideoDownload.isAgeGated(.unplayable(status: "AGE_VERIFICATION_REQUIRED", reason: nil)))
        #expect(!VideoDownload.isAgeGated(.unplayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you’re not a bot")))
        #expect(VideoDownload.isBotCheck(.unplayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you’re not a bot")))
        #expect(!VideoDownload.isAgeGated(.cipherOnly))
    }

    static func tvResponse() -> Data {
        let object: [String: Any] = [
            "playabilityStatus": ["status": "OK"],
            "videoDetails": ["videoId": "dQw4w9WgXcQ", "title": "T"],
            "streamingData": ["adaptiveFormats": [
                ["itag": 136, "mimeType": "video/mp4; codecs=\"avc1.4d401f\"", "height": 720, "bitrate": 5, "contentLength": "100",
                 "signatureCipher": "s=AB%3DCD&sp=sig&url=https%3A%2F%2Frr1.googlevideo.com%2Fvideoplayback%3Fitag%3D136%26n%3DnChal1%26c%3DTVHTML5"],
                ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 128, "contentLength": "10",
                 "signatureCipher": "s=EF%3DGH&url=https%3A%2F%2Frr1.googlevideo.com%2Fvideoplayback%3Fitag%3D140%26n%3DnChal1"],
            ]],
            "adPlacements": [
                ["adPlacementRenderer": ["config": ["adPlacementConfig": ["kind": "AD_PLACEMENT_KIND_START"]],
                                         "renderer": ["instreamVideoAdRenderer": ["playerVars": "length_seconds=15&x=1"]]]],
                ["adPlacementRenderer": ["config": ["adPlacementConfig": ["kind": "AD_PLACEMENT_KIND_MILLISECONDS"]],
                                         "renderer": ["instreamVideoAdRenderer": ["playerVars": "length_seconds=30"]]]],
            ],
            "adSlots": [
                ["adSlotRenderer": ["adSlotMetadata": ["triggerEvent": "SLOT_TRIGGER_EVENT_BEFORE_CONTENT"],
                                    "fulfillmentContent": ["fulfilledLayout": ["playerBytesAdLayoutRenderer": ["renderingContent": [
                                        "instreamVideoAdRenderer": ["skipOffsetMilliseconds": 5000, "playerVars": "length_seconds=20"]]]]]]],
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test("choose allowCipher › TV formats › cipher parsed; challenges; resolved URLs")
    func cipherFlow() throws {
        #expect(throws: VideoDownload.Unavailable.cipherOnly) {
            try VideoDownload.choose(fromPlayerResponse: Self.tvResponse(), videoId: "dQw4w9WgXcQ")
        }
        let choice = try VideoDownload.choose(fromPlayerResponse: Self.tvResponse(), videoId: "dQw4w9WgXcQ", allowCipher: true)
        #expect(choice.video.url == "https://rr1.googlevideo.com/videoplayback?itag=136&n=nChal1&c=TVHTML5")
        #expect(choice.video.cipher == VideoDownload.Cipher(s: "AB=CD", sp: "sig"))
        #expect(choice.audio?.cipher == VideoDownload.Cipher(s: "EF=GH", sp: "signature"))
        let challenges = VideoDownload.challenges(for: choice)
        #expect(challenges == VideoDownload.Challenges(n: ["nChal1"], sig: ["AB=CD", "EF=GH"]))

        let resolved = try VideoDownload.resolved(choice, n: ["nChal1": "solvedN"], sig: ["AB=CD": "X=Y", "EF=GH": "Z"])
        #expect(resolved.video.url == "https://rr1.googlevideo.com/videoplayback?itag=136&n=solvedN&c=TVHTML5&sig=X%3DY")
        #expect(resolved.audio?.url == "https://rr1.googlevideo.com/videoplayback?itag=140&n=solvedN&signature=Z")
        #expect(resolved.video.cipher == nil)
        #expect(VideoDownload.challenges(for: resolved).sig.isEmpty)
        #expect(throws: VideoDownload.UnsolvedChallenge(kind: "signature")) {
            try VideoDownload.resolved(choice, n: ["nChal1": "solvedN"], sig: [:])
        }
        #expect(throws: VideoDownload.UnsolvedChallenge(kind: "n")) {
            try VideoDownload.resolved(choice, n: [:], sig: ["AB=CD": "X", "EF=GH": "Z"])
        }
    }

    @Test("preRollWaitSeconds › start placements and before-content slots (skip offset wins)")
    func preRoll() {
        #expect(VideoDownload.preRollWaitSeconds(fromPlayerResponse: Self.tvResponse()) == 20)
        #expect(VideoDownload.preRollWaitSeconds(fromPlayerResponse: Data("{}".utf8)) == 0)
        // The anonymous VISIONOS fixture has no ads.
        #expect(VideoDownload.preRollWaitSeconds(fromPlayerResponse: try! Repo.data(VideoDownloadTests.visionFixture)) == 0)
    }

    @Test("solver › script wraps lib and core like yt-dlp; input; output parsing")
    func solverIO() throws {
        let script = VideoDownload.solverScript(lib: "var lib={};", core: "var jsc={};")
        #expect(script.hasPrefix("var lib={};"))
        #expect(script.hasSuffix("var jsc={};"))
        #expect(script.contains("function require(name)"))
        #expect(script.contains("function structuredClone(x)"))
        let input = VideoDownload.solverInput(player: "P", challenges: .init(n: ["a"], sig: ["b"]))
        #expect(input["type"] as? String == "player")
        #expect((input["requests"] as? [[String: Any]])?.map { $0["type"] as? String } == ["n", "sig"])
        #expect(input["output_preprocessed"] as? Bool == true)
        let cached = VideoDownload.solverInput(preprocessed: "PP", challenges: .init(n: ["a"], sig: []))
        #expect(cached["type"] as? String == "preprocessed")
        #expect(cached["preprocessed_player"] as? String == "PP")

        let ok = #"{"type":"result","responses":[{"type":"result","data":{"a":"A"}},{"type":"result","data":{"b":"B"}}]}"#
        let out = try VideoDownload.solverOutput(ok)
        #expect(out.n == ["a": "A"])
        #expect(out.sig == ["b": "B"])
        #expect(out.preprocessedPlayer == nil)
        let withPP = #"{"type":"result","preprocessed_player":"PP","responses":[{"type":"result","data":{}},{"type":"result","data":{}}]}"#
        #expect(try VideoDownload.solverOutput(withPP).preprocessedPlayer == "PP")
        #expect(throws: VideoDownload.SolverError(message: "boom")) { try VideoDownload.solverOutput(#"{"type":"error","error":"boom"}"#) }
        #expect(throws: VideoDownload.SolverError(message: "bad n")) {
            try VideoDownload.solverOutput(#"{"type":"result","responses":[{"type":"error","error":"bad n"},{"type":"result","data":{}}]}"#)
        }
        #expect(throws: VideoDownload.SolverError(message: "unreadable output")) { try VideoDownload.solverOutput("nope") }
    }
}
