// SignedInDownload — owner: Module D (PLAN.md §6.8 downloads, "Age-restricted videos").
//
// Pure pieces of yt-dlp's authenticated path (yt-dlp 2026.12.06, `_DEFAULT_AUTHED_CLIENTS =
// ('tv_downgraded', 'web')`), used by DownloadController when the anonymous VISIONOS request is
// age-gated. VISIONOS doesn't accept cookies; the TV clients do and need no PO token, but their
// URLs carry an `n` challenge and often a `signatureCipher`, solved with yt-dlp's EJS solver
// (scripts/ejs, run in JavaScriptCore by the app). Verified from WSL on 2026-12-12 without an
// account (0e3GPea1Tyg plain URLs, dQw4w9WgXcQ ciphered): watch page → player_ias_tcl script →
// TVHTML5 /player → solver → URLs served 206 after the pre-roll wait (403 before it).
// The account part (cookies + SAPISIDHASH) can only be checked on the phone.

import Foundation

extension VideoDownload.Client {
    /// yt-dlp `INNERTUBE_CLIENTS['tv_downgraded']`: SUPPORTS_COOKIES, REQUIRE_JS_PLAYER, no GVS PO token.
    public static let tvDowngraded = VideoDownload.Client(
        name: "TVHTML5", nameId: 7, version: "5.20260707",
        deviceMake: nil, deviceModel: nil,
        userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
        osName: nil, osVersion: nil,
        extraContext: ["timeZone": "UTC"])
}

extension VideoDownload {
    // MARK: Endpoints (everything YouTube can change)

    /// yt-dlp's `INNERTUBE_HOST` for the TV clients.
    public static let tvPlayerEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!
    public static let wwwOrigin = "https://www.youtube.com"
    /// yt-dlp's default HTTP User-Agent ("Downloading webpage", player script).
    public static let desktopUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36"
    /// yt-dlp `_DEFAULT_PLAYER_JS_VARIANT_STS_V8 = 'tcl'`: the variant its solver is tested on.
    public static let playerScriptPath = "player_ias_tcl.vflset/en_US/base.js"

    /// yt-dlp's watch page URL (`bpctr`/`has_verified` skip the content-warning interstitial).
    public static func watchPageURL(videoId: String) -> URL? {
        guard Captions.isVideoId(videoId) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(videoId)&bpctr=9999999999&has_verified=1")
    }

    // MARK: Watch page ytcfg

    /// What the signed-in path needs from a www watch page's inline ytcfg.
    public struct PageConfig: Equatable, Sendable {
        public var visitorData: String?
        /// `STS`: the player script's signatureTimestamp (8 digits since late 2026: 20795001).
        public var signatureTimestamp: Int?
        /// From `jsUrl`/`PLAYER_JS_URL` `/s/player/<id>/…`.
        public var playerId: String?
        public var loggedIn: Bool
        public var sessionIndex: String?
        public var delegatedSessionId: String?
        public var userSessionId: String?
    }

    public static func pageConfig(fromPage html: String) -> PageConfig {
        let playerPath = stringValue(html, key: "jsUrl") ?? stringValue(html, key: "PLAYER_JS_URL")
        let playerId = playerPath.flatMap { path -> String? in
            guard let range = path.range(of: "/s/player/") else { return nil }
            let id = path[range.upperBound...].prefix { $0 != "/" }
            return isToken(String(id), max: 32) ? String(id) : nil
        }
        return PageConfig(
            visitorData: visitorData(fromPage: html),
            signatureTimestamp: digitsValue(html, key: "STS").flatMap(Int.init),
            playerId: playerId,
            loggedIn: html.contains(#""LOGGED_IN":true"#),
            sessionIndex: stringValue(html, key: "SESSION_INDEX").flatMap { isToken($0, max: 4) ? $0 : nil }
                ?? digitsValue(html, key: "SESSION_INDEX"),
            delegatedSessionId: stringValue(html, key: "DELEGATED_SESSION_ID").flatMap { isToken($0, max: 64) ? $0 : nil },
            userSessionId: stringValue(html, key: "USER_SESSION_ID").flatMap { isToken($0, max: 64) ? $0 : nil })
    }

    /// `"key":"value"` → value (first occurrence; no escapes expected in these keys).
    private static func stringValue(_ html: String, key: String) -> String? {
        guard let start = html.range(of: "\"\(key)\":\"") else { return nil }
        let rest = html[start.upperBound...].prefix(512)
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    /// `"key":123` → "123".
    private static func digitsValue(_ html: String, key: String) -> String? {
        guard let start = html.range(of: "\"\(key)\":") else { return nil }
        let digits = html[start.upperBound...].prefix(12).prefix { ("0"..."9").contains($0) }
        return digits.isEmpty ? nil : String(digits)
    }

    private static func isToken(_ value: String, max: Int) -> Bool {
        (1...max).contains(value.count) && value.unicodeScalars.allSatisfy { s in
            s.isASCII && (CharacterSet.alphanumerics.contains(s) || s == "-" || s == "_")
        }
    }

    // MARK: Player script

    public static func playerScriptURL(playerId: String) -> URL? {
        guard isToken(playerId, max: 32) else { return nil }
        return URL(string: "https://www.youtube.com/s/player/\(playerId)/\(playerScriptPath)")
    }

    /// yt-dlp `_extract_signature_timestamp`: `(?:signatureTimestamp|sts)\s*:\s*([0-9]{5,8})`.
    public static func signatureTimestamp(fromPlayerScript script: String) -> Int? {
        for key in ["signatureTimestamp", "sts"] {
            var rest = Substring(script)
            while let found = rest.range(of: key) {
                var tail = rest[found.upperBound...].drop { $0 == " " }
                if tail.first == ":" {
                    tail = tail.dropFirst().drop { $0 == " " }
                    let digits = tail.prefix { ("0"..."9").contains($0) }
                    if (5...8).contains(digits.count), let value = Int(digits) { return value }
                }
                rest = rest[found.upperBound...]
            }
        }
        return nil
    }

    // MARK: Account authorization

    /// yt-dlp `_get_sid_authorization_header`: "SAPISIDHASH <ts>_<sha1>" for each of SAPISID,
    /// __Secure-1PAPISID, __Secure-3PAPISID present, joined by spaces; nil without any.
    /// `sha1Hex` is injected (CryptoKit lives in the app target, D3).
    public static func sidAuthorization(cookies: [String: String], origin: String = wwwOrigin, timestamp: Int,
                                        userSessionId: String?, sha1Hex: (String) -> String) -> String? {
        let sapisid = cookies["SAPISID"] ?? cookies["__Secure-3PAPISID"]
        let schemes: [(String, String?)] = [
            ("SAPISIDHASH", sapisid),
            ("SAPISID1PHASH", cookies["__Secure-1PAPISID"]),
            ("SAPISID3PHASH", cookies["__Secure-3PAPISID"]),
        ]
        let parts = schemes.compactMap { scheme, sid -> String? in
            guard let sid, !sid.isEmpty else { return nil }
            var hashParts: [String] = []
            if let userSessionId { hashParts.append(userSessionId) }
            hashParts += [String(timestamp), sid, origin]
            var pieces = [String(timestamp), sha1Hex(hashParts.joined(separator: " "))]
            if userSessionId != nil { pieces.append("u") }
            return "\(scheme) \(pieces.joined(separator: "_"))"
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Whether a cookie jar is signed in: it has the cookie the authorization is made from.
    public static func hasAccountCookie(_ names: some Sequence<String>) -> Bool {
        names.contains { $0 == "SAPISID" || $0 == "__Secure-3PAPISID" }
    }

    /// The signed-in TVHTML5 /player request (yt-dlp `generate_api_headers` +
    /// `_generate_cookie_auth_headers`), without the Cookie header (the app adds it). nil for a
    /// malformed videoId or visitorData.
    public static func signedInPlayerRequest(videoId: String, page: PageConfig, signatureTimestamp: Int,
                                             authorization: String?, client: Client = .tvDowngraded) -> Captions.PlayerRequest? {
        guard Captions.isVideoId(videoId), signatureTimestamp > 0 else { return nil }
        if let visitor = page.visitorData, !isVisitorData(visitor) { return nil }
        var context = clientContext(client)
        context.removeValue(forKey: "gl")  // yt-dlp's TV context has hl only
        let object: [String: Any] = [
            "context": ["client": context],
            "videoId": videoId,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS",
                                                           "signatureTimestamp": signatureTimestamp]],
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        var headers = [
            "Content-Type": "application/json",
            "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": String(client.nameId),
            "X-YouTube-Client-Version": client.version,
            "Origin": wwwOrigin,
        ]
        if let visitor = page.visitorData { headers["X-Goog-Visitor-Id"] = visitor }
        if let delegated = page.delegatedSessionId { headers["X-Goog-PageId"] = delegated }
        if page.delegatedSessionId != nil || page.sessionIndex != nil { headers["X-Goog-AuthUser"] = page.sessionIndex ?? "0" }
        if let authorization {
            headers["Authorization"] = authorization
            headers["X-Origin"] = wwwOrigin
        }
        if page.loggedIn { headers["X-Youtube-Bootstrap-Logged-In"] = "true" }
        return Captions.PlayerRequest(url: tvPlayerEndpoint, headers: headers, body: body)
    }

    // MARK: Age gate

    /// yt-dlp `_is_agegated` on a playability status and reason.
    public static func isAgeGated(_ error: Unavailable) -> Bool {
        guard case let .unplayable(status, reason) = error else { return false }
        let haystack = [status.lowercased(), (reason ?? "").lowercased()]
        let needles = ["confirm your age", "age-restricted", "inappropriate", "age_verification_required", "age_check_required"]
        return needles.contains { needle in haystack.contains { $0.contains(needle) } }
    }

    /// "Sign in to confirm you're not a bot".
    public static func isBotCheck(_ error: Unavailable) -> Bool {
        guard case let .unplayable(status, reason) = error else { return false }
        return status == "LOGIN_REQUIRED" && (reason ?? "").lowercased().contains("not a bot")
    }

    // MARK: signatureCipher and the n challenge

    /// `signatureCipher` ("s=…&sp=sig&url=https…") → the base URL and its cipher.
    static func parseCipher(_ text: String) -> (url: String, cipher: Cipher)? {
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            let value = String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])
            fields[String(kv[0])] = value
        }
        guard let url = fields["url"], url.hasPrefix("https://"), let s = fields["s"], !s.isEmpty else { return nil }
        return (url, Cipher(s: s, sp: fields["sp"].flatMap { $0.isEmpty ? nil : $0 } ?? "signature"))
    }

    /// The raw value of a URL's `n` query parameter.
    public static func nChallenge(in url: String) -> String? {
        guard let query = url.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
        for pair in query.split(separator: "&") where pair.hasPrefix("n=") {
            let value = pair.dropFirst(2)
            return value.isEmpty ? nil : String(value)
        }
        return nil
    }

    /// The challenges a choice needs solved: n values and encrypted signatures (deduplicated).
    public struct Challenges: Equatable, Sendable {
        public var n: [String]
        public var sig: [String]
        public var isEmpty: Bool { n.isEmpty && sig.isEmpty }
    }

    public static func challenges(for choice: Choice) -> Challenges {
        let streams = [choice.video] + (choice.audio.map { [$0] } ?? [])
        var n: [String] = []
        var sig: [String] = []
        for stream in streams {
            if let value = nChallenge(in: stream.url), !n.contains(value) { n.append(value) }
            if let s = stream.cipher?.s, !sig.contains(s) { sig.append(s) }
        }
        return Challenges(n: n, sig: sig)
    }

    public struct UnsolvedChallenge: Error, Equatable, Sendable, CustomStringConvertible {
        public var kind: String
        public var description: String { "YouTube's player script couldn't be solved (\(kind))" }
    }

    /// The choice with every n replaced and every signature appended (yt-dlp: `url += "&sp=sig"`,
    /// `update_url_query(url, {n: result})`). Throws when a solution is missing.
    public static func resolved(_ choice: Choice, n: [String: String], sig: [String: String]) throws(UnsolvedChallenge) -> Choice {
        func resolve(_ stream: Stream) throws(UnsolvedChallenge) -> Stream {
            var stream = stream
            if let challenge = nChallenge(in: stream.url) {
                guard let solved = n[challenge], !solved.isEmpty else { throw UnsolvedChallenge(kind: "n") }
                stream.url = replacingQueryValue(in: stream.url, key: "n", with: percentEncoded(solved))
            }
            if let cipher = stream.cipher {
                guard let solved = sig[cipher.s], !solved.isEmpty else { throw UnsolvedChallenge(kind: "signature") }
                stream.url += "&\(cipher.sp)=\(percentEncoded(solved))"
                stream.cipher = nil
            }
            return stream
        }
        var out = choice
        out.video = try resolve(choice.video)
        if let audio = choice.audio { out.audio = try resolve(audio) }
        return out
    }

    private static func replacingQueryValue(in url: String, key: String, with value: String) -> String {
        let halves = url.split(separator: "?", maxSplits: 1)
        guard halves.count == 2 else { return url }
        let pairs = halves[1].split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            pair.hasPrefix("\(key)=") ? "\(key)=\(value)" : String(pair)
        }
        return "\(halves[0])?\(pairs.joined(separator: "&"))"
    }

    private static func percentEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: Pre-roll wait

    /// Seconds to wait after /player before googlevideo serves the TV client's URLs (403 until
    /// then): yt-dlp `_get_available_at_timestamp`, the sum over pre-roll ads of their skip offset
    /// or length. Verified 2026-12-12: 403 at once, 206 after the 15 s (0e3GPea1Tyg) / 6 s wait.
    public static func preRollWaitSeconds(fromPlayerResponse data: Data) -> Double {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        var renderers: [[String: Any]] = []
        for placement in object["adPlacements"] as? [Any] ?? [] {
            let renderer = (placement as? [String: Any])?["adPlacementRenderer"] as? [String: Any]
            let kind = ((renderer?["config"] as? [String: Any])?["adPlacementConfig"] as? [String: Any])?["kind"] as? String
            guard kind == "AD_PLACEMENT_KIND_START",
                  let ad = (renderer?["renderer"] as? [String: Any])?["instreamVideoAdRenderer"] as? [String: Any]
            else { continue }
            renderers.append(ad)
        }
        for slot in object["adSlots"] as? [Any] ?? [] {
            let renderer = (slot as? [String: Any])?["adSlotRenderer"] as? [String: Any]
            let trigger = (renderer?["adSlotMetadata"] as? [String: Any])?["triggerEvent"] as? String
            guard trigger == "SLOT_TRIGGER_EVENT_BEFORE_CONTENT" else { continue }
            let layout = ((renderer?["fulfillmentContent"] as? [String: Any])?["fulfilledLayout"] as? [String: Any])?["playerBytesAdLayoutRenderer"] as? [String: Any]
            guard let content = layout?["renderingContent"] as? [String: Any] else { continue }
            if let ad = content["instreamVideoAdRenderer"] as? [String: Any] { renderers.append(ad) }
            let sequential = (content["playerBytesSequentialLayoutRenderer"] as? [String: Any])?["sequentialLayouts"] as? [Any] ?? []
            for layout in sequential {
                let inner = ((layout as? [String: Any])?["playerBytesAdLayoutRenderer"] as? [String: Any])?["renderingContent"] as? [String: Any]
                if let ad = inner?["instreamVideoAdRenderer"] as? [String: Any] { renderers.append(ad) }
            }
        }
        return renderers.reduce(0) { total, ad in
            if let skip = ad["skipOffsetMilliseconds"] as? Double { return total + skip / 1000 }
            if let skip = ad["skipOffsetMilliseconds"] as? Int { return total + Double(skip) / 1000 }
            let vars = ad["playerVars"] as? String ?? ""
            let length = vars.split(separator: "&").first { $0.hasPrefix("length_seconds=") }
                .flatMap { Double($0.dropFirst("length_seconds=".count)) }
            return total + (length ?? 0)
        }
    }

    // MARK: EJS solver input and output

    /// The JS that defines `jsc` from yt-dlp-ejs's lib and core scripts, exactly as yt-dlp's
    /// `EJSBaseJCP._construct_stdin` wraps them (minus its console.log call).
    public static func solverScript(lib: String, core: String) -> String {
        lib + """

        function require(name) {
          const result = (lib?.lib ?? lib)[name];
          if (!result) {
            throw `Missing library: ${name}`;
          }
          return result;
        }
        if (typeof structuredClone !== "function") {
          function structuredClone(x) { return JSON.parse(JSON.stringify(x)); }
        }

        """ + core
    }

    /// `jsc.default(input)`'s input. With the raw player script it also asks for the preprocessed
    /// script (output_preprocessed), which the app caches per player id: parsing the 2.6 MB script
    /// is the slow part, and JavaScriptCore in an app has no JIT.
    public static func solverInput(player: String, challenges: Challenges) -> [String: Any] {
        ["type": "player", "player": player, "output_preprocessed": true, "requests": solverRequests(challenges)]
    }

    /// The same with a cached preprocessed script.
    public static func solverInput(preprocessed: String, challenges: Challenges) -> [String: Any] {
        ["type": "preprocessed", "preprocessed_player": preprocessed, "requests": solverRequests(challenges)]
    }

    private static func solverRequests(_ challenges: Challenges) -> [[String: Any]] {
        [["type": "n", "challenges": challenges.n], ["type": "sig", "challenges": challenges.sig]]
    }

    public struct SolverResult: Equatable, Sendable {
        public var n: [String: String]
        public var sig: [String: String]
        public var preprocessedPlayer: String?
    }

    public struct SolverError: Error, Equatable, Sendable, CustomStringConvertible {
        public var message: String
        public init(message: String) { self.message = message }
        public var description: String { "challenge solver: \(message)" }
    }

    /// `JSON.stringify(jsc.default(input))` → solutions by challenge, for n and sig.
    public static func solverOutput(_ json: String) throws(SolverError) -> SolverResult {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw SolverError(message: "unreadable output")
        }
        if object["type"] as? String == "error" { throw SolverError(message: object["error"] as? String ?? "error") }
        let responses = object["responses"] as? [Any] ?? []
        guard responses.count == 2 else { throw SolverError(message: "\(responses.count) responses for 2 requests") }
        func data(_ index: Int) throws(SolverError) -> [String: String] {
            let response = responses[index] as? [String: Any] ?? [:]
            if response["type"] as? String == "error" {
                throw SolverError(message: response["error"] as? String ?? "error")
            }
            return (response["data"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        }
        return SolverResult(n: try data(0), sig: try data(1), preprocessedPlayer: object["preprocessed_player"] as? String)
    }
}
