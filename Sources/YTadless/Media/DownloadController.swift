// DownloadController — owner: Module D (PLAN.md §6.8 downloads).
//
// Saves videos to Files › YTadless › downloads (Documents/downloads; UIFileSharingEnabled).
// Started from the long-press menu on a video link (WebNavigationDelegate) or the expanded
// player's download button (PlayerChrome); listed in Debug › Downloads (DownloadsView).
// It does what yt-dlp does without a JS runtime (YTCore VideoDownload says why and what was
// verified). For each video:
//   1. visitorData: an anonymous GET of m.youtube.com (VideoDownload.visitorData) in the
//      download session's own in-memory cookie jar, so the cookies YouTube sets there go back
//      with /player, as in yt-dlp. Cached for CONFIG.visitorLifetime.
//   2. Anonymous POST /youtubei/v1/player as the VISIONOS client → VideoDownload.choose: H.264
//      video up to 1080p + the default AAC audio track. On "Sign in to confirm you're not a bot"
//      (LOGIN_REQUIRED; seen on device 2026-12-12, never from WSL) it retries with a brand-new
//      visitor (jar cleared, page fetched again), up to CONFIG.visitorAttempts. Every attempt,
//      and anything odd about the visitor page, is logged.
//   2b. Age-gated (or still bot-checked): with Settings › Downloads › "Use my account…" on,
//      SignedInDownloader asks again as the signed-in account (TV client, solved challenges),
//      and the fetch waits out the pre-roll time YouTube holds the URLs for.
//   3. GET both googlevideo URLs in 10 MiB ranges into Caches/downloads-tmp (never shown in
//      Files), then mux them without re-encoding (AVFoundation passthrough) into
//      Documents/downloads/<title> [<id>].mp4. A UIKit background task covers a short trip to
//      the home screen; a longer one (or a relaunch) marks the download failed; Retry restarts.
// The index (titles, states) is Application Support/downloads.json; the files are the truth:
// a finished item whose file is gone (deleted in Files) is dropped on launch.
// Nothing here talks to the page. Only SignedInDownloader reads the webviews' cookies, and only
// for the age-gated case above.

import AVFoundation
import Foundation
import Observation
import UIKit
import YTCore

@MainActor
@Observable
final class DownloadController {
    private enum CONFIG {
        /// js/test/harness.mjs IPHONE_SAFARI_UA, so m.youtube.com serves its usual page (and ytcfg).
        static let pageUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        static let chunkAttempts = 3
        /// An anonymous visitorData stays usable for hours; refreshed on LOGIN_REQUIRED anyway.
        static let visitorLifetime: TimeInterval = 6 * 3600
        /// /player attempts with a brand-new visitor after a LOGIN_REQUIRED.
        static let visitorAttempts = 2
    }

    struct Item: Identifiable, Codable, Equatable {
        enum State: Codable, Equatable {
            case queued, downloading, merging, finished
            case failed(String)
        }

        var id: String  // videoId
        var title: String
        var author: String?
        var quality: String?
        var fileName: String?
        var state: State
        var received: Int64 = 0
        var total: Int64?
        var added: Date
        /// What a download is doing before bytes arrive ("Waiting 15 s…"); nil otherwise.
        var note: String?

        var progress: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(received) / Double(total))
        }

        var isActive: Bool { state == .queued || state == .downloading || state == .merging }
    }

    /// Newest first.
    private(set) var items: [Item] = []

    @ObservationIgnored private let session: PlayerSession
    @ObservationIgnored private let player: any PlayerControlling
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var cachedVisitor: (value: String, date: Date)?
    @ObservationIgnored private let signedIn: SignedInDownloader
    private var log: DebugLog? { (player as? WebViewStore)?.debugLog }

    private static let source = "Download"
    private static let client = VideoDownload.Client.visionOS

    init(session: PlayerSession, player: any PlayerControlling) {
        self.session = session
        self.player = player
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        // The ephemeral session's own in-memory jar (never the webviews' store), like yt-dlp's:
        // the anonymous cookies YouTube sets on the visitor page go back with /player.
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        urlSession = URLSession(configuration: configuration)
        signedIn = SignedInDownloader(log: { (player as? WebViewStore)?.debugLog })
        load()
        try? FileManager.default.removeItem(at: Self.tempFolder)  // leftovers of an interrupted run
    }

    // MARK: Files

    /// Documents/downloads: Files › YTadless › downloads.
    static var folder: URL {
        URL.documentsDirectory.appending(path: "downloads", directoryHint: .isDirectory)
    }

    private static var tempFolder: URL {
        URL.cachesDirectory.appending(path: "downloads-tmp", directoryHint: .isDirectory)
    }

    private static var indexURL: URL {
        URL.applicationSupportDirectory.appending(path: "downloads.json")
    }

    func fileURL(_ item: Item) -> URL? {
        guard item.state == .finished, let name = item.fileName else { return nil }
        return Self.folder.appending(path: name)
    }

    /// The saved MP4 of `videoId`, if it is downloaded and still on disk (OfflineSchemeHandler
    /// serves it to the offline player page).
    func savedFile(videoId: String) -> URL? {
        guard let item = items.first(where: { $0.id == videoId }), let url = fileURL(item),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Application Support/downloads-meta/<id>: the saved watch-page details and images
    /// (OfflineVideo, WatchDetailsFetcher).
    static func metaFolder(videoId: String) -> URL {
        OfflineVideo.folder(videoId: videoId, in: URL.applicationSupportDirectory)
    }

    // MARK: Actions

    /// Starts downloading `videoId` (no-op while it is already downloading or saved).
    func download(videoId: String, title: String? = nil) {
        if let index = items.firstIndex(where: { $0.id == videoId }) {
            switch items[index].state {
            case .queued, .downloading, .merging:
                PasteLink.shared.show("Already downloading")
                return
            case .finished where fileURL(items[index]).map({ FileManager.default.fileExists(atPath: $0.path) }) == true:
                PasteLink.shared.show("Already downloaded (Debug › Downloads)")
                return
            default:
                items.remove(at: index)
            }
        }
        items.insert(Item(id: videoId, title: title ?? videoId, state: .queued, added: .now), at: 0)
        save()
        PasteLink.shared.show("Downloading… (Debug › Downloads)")
        start(videoId)
    }

    func retry(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isActive else { return }
        items[index].state = .queued
        items[index].received = 0
        items[index].note = nil
        save()
        start(id)
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    /// Cancels it if running, deletes its file, and forgets it.
    func remove(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let name = items[index].fileName {
            try? FileManager.default.removeItem(at: Self.folder.appending(path: name))
        }
        removeTemp(id)
        try? FileManager.default.removeItem(at: Self.metaFolder(videoId: id))
        items.remove(at: index)
        save()
    }

    // MARK: Running

    private func start(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = Task { [weak self] in
            await self?.run(id)
        }
    }

    private func run(_ id: String) async {
        let background = BackgroundTask(name: "YTadless download \(id)")
        defer {
            background.end()
            tasks[id] = nil
        }
        update(id) { $0.state = .downloading }
        do {
            let plan = try await plan(id)
            let choice = plan.choice
            update(id) {
                $0.title = choice.title
                $0.author = choice.author
                $0.quality = choice.qualityLabel
                $0.total = choice.totalBytes
                $0.received = 0
            }
            save()
            let audioText = choice.audio.map { " + audio itag \($0.itag)" } ?? " (with audio)"
            log?.native(.info, Self.source, "\(id): video itag \(choice.video.itag) \(choice.qualityLabel ?? "")\(audioText), \(choice.totalBytes.map { "\($0) bytes" } ?? "size unknown")")
            let wait = plan.availableAt.timeIntervalSinceNow
            if wait > 0 {
                update(id) { $0.note = "YouTube holds the links for \(Int(wait.rounded(.up))) s (its ad)…" }
                try await Task.sleep(for: .seconds(wait))
            }
            update(id) { $0.note = nil }
            let name = try await fetch(choice, userAgent: plan.userAgent)
            update(id) {
                $0.fileName = name
                $0.state = .finished
                if let total = $0.total { $0.received = total }
            }
            log?.native(.info, Self.source, "\(id): saved downloads/\(name)")
        } catch is CancellationError {
            update(id) { $0.state = .failed("Cancelled") }
        } catch {
            let reason = switch error {
            case let error as VideoDownload.Unavailable: error.description
            case let error as DownloadError: error.description
            case let error as VideoDownload.UnsolvedChallenge: error.description
            case let error as VideoDownload.SolverError: error.description
            default: error.localizedDescription
            }
            log?.native(.warn, Self.source, "\(id): \(reason)")
            update(id) { $0.state = .failed(reason) }
        }
        update(id) { $0.note = nil }
        removeTemp(id)
        save()
    }

    /// Steps 1–2b: the anonymous route, then the signed-in one for an age gate or a bot check
    /// that new visitors didn't clear.
    private func plan(_ id: String) async throws -> SignedInDownloader.Plan {
        do {
            let choice = try await chooseAnonymously(id)
            return SignedInDownloader.Plan(choice: choice, userAgent: Self.client.userAgent, availableAt: .distantPast)
        } catch let error as VideoDownload.Unavailable where VideoDownload.isAgeGated(error) || VideoDownload.isBotCheck(error) {
            guard AppSettings.shared.signedInDownloads else {
                log?.native(.info, Self.source, "\(id): \(error.description); Use my account is off")
                throw DownloadError(error.description + " (Settings › Downloads › Use my account can download it)")
            }
            update(id) { $0.note = "Asking YouTube as your account…" }
            return try await signedIn.plan(id)
        }
    }

    /// Steps 1–2: what to fetch. LOGIN_REQUIRED ("Sign in to confirm you're not a bot") retries
    /// with a brand-new visitor; every attempt is logged.
    private func chooseAnonymously(_ id: String) async throws -> VideoDownload.Choice {
        var useCached = cachedVisitorIsFresh
        var last: VideoDownload.Unavailable = .noFormats
        for attempt in 1...(CONFIG.visitorAttempts + (useCached ? 1 : 0)) {
            try Task.checkCancellation()
            let label = useCached ? "cached visitor" : "new visitor"
            let visitor = useCached ? cachedVisitor?.value : await freshVisitorData()
            useCached = false
            guard let request = VideoDownload.playerRequest(videoId: id, visitorData: visitor, client: Self.client) else {
                throw DownloadError("not a video id: \(id)")
            }
            var urlRequest = URLRequest(url: request.url)
            urlRequest.httpMethod = "POST"
            urlRequest.httpBody = request.body
            for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await urlSession.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw DownloadError("YouTube's /player answered HTTP \(status)") }
            do {
                let choice = try VideoDownload.choose(fromPlayerResponse: data, videoId: id)
                log?.native(.info, Self.source, "\(id): /player OK (attempt \(attempt), \(label))")
                return choice
            } catch .unplayable(let status, let reason) where status == "LOGIN_REQUIRED" {
                // An age gate isn't about the visitor: keep it and go straight to the signed-in route.
                let error = VideoDownload.Unavailable.unplayable(status: status, reason: reason)
                if VideoDownload.isAgeGated(error) { throw error }
                let cookies = cookieNames()
                log?.native(.warn, Self.source,
                            "\(id): /player says \(status) (\(reason ?? "no reason")) — attempt \(attempt), \(label), "
                                + (visitor == nil ? "no visitorData" : "visitorData \(visitor!.prefix(8))…")
                                + ", cookies: \(cookies.isEmpty ? "none" : cookies.joined(separator: " "))")
                last = .unplayable(status: status, reason: reason)
                cachedVisitor = nil
            }
        }
        throw last
    }

    private var cachedVisitorIsFresh: Bool {
        cachedVisitor.map { Date.now.timeIntervalSince($0.date) < CONFIG.visitorLifetime } ?? false
    }

    /// A brand-new anonymous visitor: the session's jar cleared, m.youtube.com fetched again (its
    /// Set-Cookie fills the jar). nil, logged, when the page has no visitorData.
    private func freshVisitorData() async -> String? {
        if let jar = urlSession.configuration.httpCookieStorage {
            for cookie in jar.cookies ?? [] { jar.deleteCookie(cookie) }
        }
        var request = URLRequest(url: VideoDownload.visitorPage)
        request.setValue(CONFIG.pageUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let html: String
        do {
            let (data, response) = try await urlSession.data(for: request)
            html = String(data: data, encoding: .utf8) ?? ""
            let http = response as? HTTPURLResponse
            let finalURL = response.url?.absoluteString ?? "?"
            // A consent or sorry page instead of m.youtube.com shows up here.
            if http?.statusCode != 200 || !finalURL.hasPrefix("https://m.youtube.com") {
                log?.native(.warn, Self.source, "visitor page: HTTP \(http?.statusCode ?? 0) at \(finalURL)")
            }
        } catch {
            log?.native(.warn, Self.source, "visitor page failed: \(error.localizedDescription)")
            return nil
        }
        guard let visitor = VideoDownload.visitorData(fromPage: html) else {
            log?.native(.warn, Self.source, "no visitorData in the m.youtube.com page (\(html.count) characters); asking /player without one")
            return nil
        }
        cachedVisitor = (visitor, .now)
        return visitor
    }

    /// The names of the cookies in the session's own jar, for the log.
    private func cookieNames() -> [String] {
        (urlSession.configuration.httpCookieStorage?.cookies ?? []).map(\.name).sorted()
    }

    /// Step 3: both files, then the muxed MP4 in Documents/downloads. Returns its name.
    private func fetch(_ choice: VideoDownload.Choice, userAgent: String) async throws -> String {
        let manager = FileManager.default
        try manager.createDirectory(at: Self.tempFolder, withIntermediateDirectories: true)
        try manager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let id = choice.videoId
        let videoFile = Self.tempFolder.appending(path: "\(id).video.mp4")
        try await fetch(choice.video, to: videoFile, videoId: id, alreadyReceived: 0, userAgent: userAgent)

        let name = Self.uniqueName(VideoDownload.fileName(title: choice.title, videoId: id))
        let output = Self.folder.appending(path: name)
        if let audioStream = choice.audio {
            let audioFile = Self.tempFolder.appending(path: "\(id).audio.m4a")
            let videoBytes = (try? manager.attributesOfItem(atPath: videoFile.path))?[.size] as? Int64 ?? 0
            try await fetch(audioStream, to: audioFile, videoId: id, alreadyReceived: videoBytes, userAgent: userAgent)
            try Task.checkCancellation()
            update(id) { $0.state = .merging }
            let muxed = Self.tempFolder.appending(path: "\(id).muxed.mp4")
            try await Self.mux(video: videoFile, audio: audioFile, to: muxed)
            try manager.moveItem(at: muxed, to: output)
        } else {
            try manager.moveItem(at: videoFile, to: output)
        }
        return name
    }

    /// One stream in CONFIG ranges. `alreadyReceived` is what earlier streams added to progress.
    private func fetch(_ stream: VideoDownload.Stream, to file: URL, videoId: String, alreadyReceived: Int64,
                       userAgent: String) async throws {
        guard let url = URL(string: stream.url) else { throw DownloadError("bad format URL") }
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var total = stream.contentLength
        var offset: Int64 = 0
        while total == nil || offset < total! {
            try Task.checkCancellation()
            let end = total.map { min(offset + VideoDownload.chunkBytes, $0) - 1 } ?? offset + VideoDownload.chunkBytes - 1
            let (data, rangeTotal) = try await chunk(url, from: offset, to: end, userAgent: userAgent)
            if total == nil { total = rangeTotal ?? (offset + Int64(data.count)) }
            if data.isEmpty { throw DownloadError("empty reply at byte \(offset)") }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            let received = alreadyReceived + offset
            update(videoId) { $0.received = received }
        }
    }

    /// One range, retried; returns its bytes and the total from Content-Range.
    private func chunk(_ url: URL, from start: Int64, to end: Int64, userAgent: String) async throws -> (Data, Int64?) {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        var lastError: Error = DownloadError("no attempt")
        for attempt in 1...CONFIG.chunkAttempts {
            try Task.checkCancellation()
            do {
                let (data, response) = try await urlSession.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status == 206 || status == 200 {
                    // A 200 is the whole file: only acceptable for the first range.
                    if status == 200, start != 0 { throw DownloadError("server ignored the range at byte \(start)") }
                    let total = (http?.value(forHTTPHeaderField: "Content-Range")).flatMap(VideoDownload.totalFromContentRange)
                    return (data, status == 200 ? Int64(data.count) : total)
                }
                lastError = DownloadError("HTTP \(status) at byte \(start)" + (status == 403 ? " (YouTube refused the link)" : ""))
                if status == 403 || status == 404 || status == 410 { break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
            if attempt < CONFIG.chunkAttempts { try await Task.sleep(for: .seconds(attempt)) }
        }
        throw lastError
    }

    /// Video + audio → one MP4, without re-encoding (H.264 and AAC pass through).
    private static func mux(video: URL, audio: URL, to output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw DownloadError("the downloaded video has no video track")
        }
        guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw DownloadError("the downloaded audio has no audio track")
        }
        let videoRange = try await videoTrack.load(.timeRange)
        let audioRange = try await audioTrack.load(.timeRange)
        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw DownloadError("couldn't set up merging") }
        try compositionVideo.insertTimeRange(videoRange, of: videoTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)
        try compositionAudio.insertTimeRange(audioRange, of: audioTrack, at: .zero)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw DownloadError("couldn't start merging")
        }
        try? FileManager.default.removeItem(at: output)
        do {
            try await export.export(to: output, as: .mp4)
        } catch {
            throw DownloadError("merging video and audio failed: \(error.localizedDescription)")
        }
    }

    private func removeTemp(_ id: String) {
        let manager = FileManager.default
        for suffix in ["video.mp4", "audio.m4a", "muxed.mp4"] {
            try? manager.removeItem(at: Self.tempFolder.appending(path: "\(id).\(suffix)"))
        }
    }

    private static func uniqueName(_ name: String) -> String {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.appending(path: name).path) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for n in 2... {
            let candidate = "\(base) \(n).\(ext)"
            if !manager.fileExists(atPath: folder.appending(path: candidate).path) { return candidate }
        }
        return name
    }

    // MARK: State

    private func update(_ id: String, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              var saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        saved = saved.compactMap { item in
            var item = item
            switch item.state {
            case .finished:
                guard let name = item.fileName,
                      FileManager.default.fileExists(atPath: Self.folder.appending(path: name).path) else { return nil }
            case .queued, .downloading, .merging:
                item.state = .failed("Interrupted (the app was closed)")
            case .failed:
                break
            }
            return item
        }
        items = saved
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: Self.indexURL, options: .atomic)
        } catch {
            log?.native(.warn, Self.source, "couldn't save the download list: \(error)")
        }
    }
}

struct DownloadError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
