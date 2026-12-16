// SignedInDownloader — owner: Module D (PLAN.md §6.8 downloads, "Age-restricted videos").
//
// DownloadController's second route, for a video the anonymous VISIONOS /player age-gates (or
// keeps bot-checking): yt-dlp's signed-in default, the TV client with the account's cookies.
// Only with Settings › Downloads › "Use my account for age-restricted downloads" on (default on,
// user decision 2026-12-12). The pure parts and what was verified are in YTCore
// SignedInDownload.swift. Steps:
//   1. The youtube.com cookies of the app's one login (WKWebsiteDataStore.default(), D2), read
//      for this request only, sent only to www.youtube.com, never stored or logged (names only).
//   2. GET the www watch page with them → ytcfg: STS, player id, VISITOR_DATA, LOGGED_IN, session.
//   3. The player script (player_ias_tcl), fetched once per player id.
//   4. POST the TVHTML5 /player with Cookie + SAPISIDHASH (CryptoKit SHA-1) headers.
//   5. Solve the n and signature challenges with yt-dlp's EJS solver (scripts/ejs) in a
//      JavaScriptCore context on its own thread. The solver's preprocessed script is cached in
//      Caches/ejs/<player id>.js: a fresh parse takes seconds without a JIT, a cached one ~50 ms.
//   6. Report how long googlevideo will refuse the URLs (the pre-roll ad's length).

import CryptoKit
import Foundation
import JavaScriptCore
import WebKit
import YTAssets
import YTCore

@MainActor
final class SignedInDownloader {
    struct Plan {
        var choice: VideoDownload.Choice
        /// The User-Agent the media requests must carry (the client's).
        var userAgent: String
        /// googlevideo answers 403 before this.
        var availableAt: Date
    }

    private let urlSession: URLSession
    private let log: () -> DebugLog?
    private static let source = "Download"
    private static let client = VideoDownload.Client.tvDowngraded

    init(log: @escaping () -> DebugLog?) {
        self.log = log
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        // No jar: the Cookie header is set by hand on the two youtube.com requests only.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        urlSession = URLSession(configuration: configuration)
    }

    /// Whether the app's YouTube is signed in (an account cookie exists).
    static func isSignedIn() async -> Bool {
        VideoDownload.hasAccountCookie(await accountCookies().keys)
    }

    func plan(_ id: String) async throws -> Plan {
        // 1. Cookies.
        let cookies = await Self.accountCookies()
        guard VideoDownload.hasAccountCookie(cookies.keys) else {
            throw DownloadError("sign in to YouTube in the app (You tab) to download age-restricted videos")
        }
        let cookieHeader = cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        log()?.native(.info, Self.source, "\(id): age-gated anonymously; trying signed in (\(cookies.count) youtube.com cookies)")

        // 2. Watch page.
        guard let pageURL = VideoDownload.watchPageURL(videoId: id) else { throw DownloadError("not a video id: \(id)") }
        var pageRequest = URLRequest(url: pageURL)
        pageRequest.setValue(VideoDownload.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        pageRequest.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        pageRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (pageData, pageResponse) = try await urlSession.data(for: pageRequest)
        let pageStatus = (pageResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard pageStatus == 200 else { throw DownloadError("the watch page answered HTTP \(pageStatus)") }
        let page = VideoDownload.pageConfig(fromPage: String(decoding: pageData, as: UTF8.self))
        log()?.native(.info, Self.source,
                      "\(id): watch page: logged in \(page.loggedIn), player \(page.playerId ?? "none"), STS \(page.signatureTimestamp.map(String.init) ?? "none"), visitorData \(page.visitorData == nil ? "none" : "yes")")
        if !page.loggedIn {
            log()?.native(.warn, Self.source, "\(id): the watch page doesn't look signed in; asking anyway")
        }
        guard let playerId = page.playerId else { throw DownloadError("the watch page has no player script (YouTube changed it?)") }

        // 3. Player script.
        let player = try await playerScript(playerId)
        guard let sts = page.signatureTimestamp ?? player.sts else {
            throw DownloadError("no signatureTimestamp in the page or player \(playerId)")
        }

        // 4. /player.
        let authorization = VideoDownload.sidAuthorization(
            cookies: cookies, timestamp: Int(Date.now.timeIntervalSince1970), userSessionId: page.userSessionId,
            sha1Hex: { Insecure.SHA1.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() })
        guard let request = VideoDownload.signedInPlayerRequest(videoId: id, page: page, signatureTimestamp: sts,
                                                                authorization: authorization, client: Self.client)
        else { throw DownloadError("couldn't build the signed-in request") }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (data, response) = try await urlSession.data(for: urlRequest)
        let answeredAt = Date.now
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw DownloadError("YouTube's signed-in /player answered HTTP \(status)") }
        let unsolved: VideoDownload.Choice
        do {
            unsolved = try VideoDownload.choose(fromPlayerResponse: data, videoId: id, allowCipher: true)
        } catch {
            if VideoDownload.isAgeGated(error) {
                if !page.loggedIn {
                    throw DownloadError("YouTube didn't accept the app's sign-in (signed out, or the cookies were refused): \(error.description)")
                }
                throw DownloadError("YouTube still wants age confirmation for this account (\(error.description)); confirm your age on youtube.com once")
            }
            throw error
        }

        // 5. Challenges.
        let challenges = VideoDownload.challenges(for: unsolved)
        var choice = unsolved
        if !challenges.isEmpty {
            let started = Date.now
            let result = try await solve(challenges, playerId: playerId, player: player.text)
            choice = try VideoDownload.resolved(unsolved, n: result.n, sig: result.sig)
            log()?.native(.info, Self.source,
                          "\(id): solved \(challenges.n.count) n + \(challenges.sig.count) signature challenges in \(Int(Date.now.timeIntervalSince(started) * 1000)) ms")
        }

        // 6. Pre-roll wait.
        let wait = VideoDownload.preRollWaitSeconds(fromPlayerResponse: data)
        log()?.native(.info, Self.source, "\(id): signed-in /player OK" + (wait > 0 ? "; YouTube holds the links for \(Int(wait.rounded(.up))) s (its ad)" : ""))
        return Plan(choice: choice, userAgent: Self.client.userAgent, availableAt: answeredAt.addingTimeInterval(wait > 0 ? wait + 1 : 0))
    }

    // MARK: Cookies

    /// name → value of the app's youtube.com cookies (more specific domains win), unexpired.
    private static func accountCookies() async -> [String: String] {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var out: [String: String] = [:]
        let relevant = all.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            guard domain == "youtube.com" || domain == "www.youtube.com" else { return false }
            return cookie.expiresDate.map { $0 > .now } ?? true
        }
        for cookie in relevant.sorted(by: { $0.domain.count < $1.domain.count }) {
            out[cookie.name] = cookie.value
        }
        return out
    }

    // MARK: Player script

    private var players: [String: (text: String, sts: Int?)] = [:]

    private func playerScript(_ playerId: String) async throws -> (text: String, sts: Int?) {
        if let cached = players[playerId] { return cached }
        guard let url = VideoDownload.playerScriptURL(playerId: playerId) else { throw DownloadError("bad player id") }
        var request = URLRequest(url: url)
        request.setValue(VideoDownload.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await urlSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw DownloadError("player script \(playerId) answered HTTP \(status)")
        }
        let entry = (text, VideoDownload.signatureTimestamp(fromPlayerScript: text))
        players = [playerId: entry]  // one player at a time: they are 3 MB
        return entry
    }

    // MARK: Solver

    private static var preprocessedFolder: URL {
        URL.cachesDirectory.appending(path: "ejs", directoryHint: .isDirectory)
    }

    private func solve(_ challenges: VideoDownload.Challenges, playerId: String, player: String) async throws -> VideoDownload.SolverResult {
        let script = VideoDownload.solverScript(lib: try YTAssets.text("scripts/ejs/yt.solver.lib.min.js"),
                                                core: try YTAssets.text("scripts/ejs/yt.solver.core.min.js"))
        let cacheFile = Self.preprocessedFolder.appending(path: "\(playerId).js")
        if let cached = try? String(contentsOf: cacheFile, encoding: .utf8), !cached.isEmpty {
            do {
                return try await Self.run(script, input: VideoDownload.solverInput(preprocessed: cached, challenges: challenges))
            } catch {
                log()?.native(.warn, Self.source, "cached solver script for \(playerId) failed (\(error)); solving from the player")
                try? FileManager.default.removeItem(at: cacheFile)
            }
        }
        let result = try await Self.run(script, input: VideoDownload.solverInput(player: player, challenges: challenges))
        if let preprocessed = result.preprocessedPlayer {
            let manager = FileManager.default
            try? manager.removeItem(at: Self.preprocessedFolder)  // older players are useless
            try? manager.createDirectory(at: Self.preprocessedFolder, withIntermediateDirectories: true)
            try? preprocessed.write(to: cacheFile, atomically: true, encoding: .utf8)
        }
        return result
    }

    /// Runs `jsc.default(input)` in a fresh JSContext on a thread with a large stack (the
    /// solver's parser recurses), and returns its parsed output.
    private static func run(_ script: String, input: [String: Any]) async throws -> VideoDownload.SolverResult {
        let inputData = try JSONSerialization.data(withJSONObject: input)
        let inputJSON = String(decoding: inputData, as: UTF8.self)
        let output: Result<String, VideoDownload.SolverError> = await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: evaluate(script, inputJSON: inputJSON))
            }
            thread.name = "YTadless EJS solver"
            thread.stackSize = 16 << 20
            thread.start()
        }
        return try VideoDownload.solverOutput(try output.get())
    }

    private nonisolated static func evaluate(_ script: String, inputJSON: String) -> Result<String, VideoDownload.SolverError> {
        guard let context = JSContext() else { return .failure(.init(message: "no JavaScriptCore context")) }
        context.evaluateScript(script)
        if let exception = context.exception {
            return .failure(.init(message: "loading: \(exception.toString() ?? "?")"))
        }
        context.setObject(inputJSON, forKeyedSubscript: "__ytadlessInput" as NSString)
        let value = context.evaluateScript("JSON.stringify(jsc.default(JSON.parse(__ytadlessInput)))")
        if let exception = context.exception {
            return .failure(.init(message: exception.toString() ?? "?"))
        }
        guard let value, value.isString, let text = value.toString() else {
            return .failure(.init(message: "no output"))
        }
        return .success(text)
    }
}
