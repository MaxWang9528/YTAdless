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
//      SignedInDownloader asks again as the signed-in account (TV client, solved challenges).
//      Steps 1–2b take seconds and run right after the tap, under a UIKit background task.
//   3. The plan becomes a YTCore DownloadJob (persisted in the item) and EVERY 10 MiB range of
//      both streams goes to the background URLSession at once (BackgroundTransfers), so iOS keeps
//      downloading while the app is suspended or even gone, and relaunches it in the background
//      when tasks finish. The signed-in route's ad hold is the tasks' earliestBeginDate ("Starts in
//      N s"), not a sleep. Finished ranges land in Application Support/downloads-parts/<id>/.
//      A network error, 5xx or short reply retries that range (CONFIG.partAttempts, backing off
//      through earliestBeginDate); a 403/404/410 (expired or refused links) asks /player again
//      (a re-plan, CONFIG.maxReplans) and keeps the parts on disk when the fresh plan has the same
//      itags and sizes (DownloadJob.isCompatible).
//   3b. In-app fallback (2026-12-15): on device googlevideo refused every background range (403)
//      while the same links worked from the app. So the first 403 of a background range first
//      fetches 1 KiB of that link from the app (ForegroundTransfers.probe): if that works, the
//      video's remaining ranges download inside the app (ForegroundTransfers; in the background
//      only as long as iOS allows, then on return); if not, the links are bad and /player is asked
//      again as above. Per process: after a relaunch the background session is tried first again.
//   4. When the last range lands: the parts are concatenated per stream and muxed without
//      re-encoding (AVFoundation passthrough) into Documents/downloads/<title> [<id>].mp4, under
//      a UIKit background task; the parts are deleted after the move. If merging fails while the
//      app is in the background, the item says "Finishing when the app opens…" and merging runs
//      again when the app becomes active.
// Launch (reconcile): the session's live tasks are matched to the persisted jobs; parts on disk
// count as done; parts neither done nor pending are scheduled again (after a re-plan when the
// links expired); a job with every part on disk is assembled. An item that was still planning
// when the app died fails as "Interrupted"; Retry starts it again (keeping compatible parts).
// Force-quitting the app from the app switcher cancels its background transfers (an iOS rule);
// the next launch schedules the lost ranges again.
// The index (titles, states, jobs) is Application Support/downloads.json; the files are the
// truth: a finished item whose file is gone (deleted in Files) is dropped on launch.
// Details (offline player, 2026-12-15): right after a plan, WatchDetailsFetcher saves the watch
// page's title, counts, channel, description and top comments with their first replies, plus the
// images, to Application Support/downloads-meta/<id>/ (OfflineVideo). Best effort and in the
// foreground (plain URLSession, under a UIKit background task): a failure never fails the video.
// A download without details (made before this, or the fetch failed) is filled in later, once per
// launch, when the app is active: the offline page shows a note until then.
// Nothing here talks to the page. Only SignedInDownloader reads the webviews' cookies, and only
// for the age-gated case above. Logs never contain googlevideo URLs (they carry tokens and the IP).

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
        /// Tries of one range (network error, 5xx, short reply) before the download fails; the
        /// n-th retry waits 2^n s.
        static let partAttempts = 5
        /// Fresh /player answers after a 403 or expired links; reset whenever a range lands.
        static let maxReplans = 3
        /// An anonymous visitorData stays usable for hours; refreshed on LOGIN_REQUIRED anyway.
        static let visitorLifetime: TimeInterval = 6 * 3600
        /// /player attempts with a brand-new visitor after a LOGIN_REQUIRED.
        static let visitorAttempts = 2
        /// Item.received changes at most this often (the list redraws on every change).
        static let progressInterval: TimeInterval = 0.25
        /// Concatenation block size (background memory limits are tight).
        static let copyBlock = 4 << 20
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
        /// What a download is doing besides receiving bytes ("Starts in 15 s…"); nil otherwise.
        var note: String?
        /// The background job (streams, signed URLs, sizes) while downloading, and after a failure
        /// so Retry can keep the parts; nil once saved. Optional: older downloads.json lack it.
        var job: DownloadJob?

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
    @ObservationIgnored private let transfers = BackgroundTransfers.shared
    /// The in-app fallback for videos whose links the background session gets refused.
    @ObservationIgnored private let inApp: ForegroundTransfers
    /// Videos downloading inside the app (this process).
    @ObservationIgnored private var inAppVideos: Set<String> = []
    /// Videos whose refused link is being checked from the app.
    @ObservationIgnored private var probing: Set<String> = []
    @ObservationIgnored private var cachedVisitor: (value: String, date: Date)?
    @ObservationIgnored private let signedIn: SignedInDownloader
    @ObservationIgnored private let detailsFetcher: WatchDetailsFetcher
    /// Details being saved, per video (never part of `work`: they don't hold up a merge).
    @ObservationIgnored private var detailsTasks: [String: Task<Void, Never>] = [:]
    /// Videos whose details were already tried in this process (the backfill tries each once).
    @ObservationIgnored private var detailsTried: Set<String> = []
    @ObservationIgnored private var backfillTask: Task<Void, Never>?
    /// Planning, re-planning or assembling, one per video.
    @ObservationIgnored private var work: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// The live background task of each part.
    @ObservationIgnored private var current: [DownloadJob.Part: Int] = [:]
    /// Parts on disk with the right size, per video.
    @ObservationIgnored private var done: [String: Set<DownloadJob.Part>] = [:]
    /// Bytes written by running tasks, per video.
    @ObservationIgnored private var inFlight: [String: [DownloadJob.Part: Int64]] = [:]
    @ObservationIgnored private var attempts: [DownloadJob.Part: Int] = [:]
    @ObservationIgnored private var lastProgress: [String: Date] = [:]
    /// The session's live tasks were matched to the jobs (until then, outcomes are left to it).
    @ObservationIgnored private var reconciled = false
    /// Running reconcile/work; iOS's background-events handler waits for 0.
    @ObservationIgnored private var busy = 0
    @ObservationIgnored private var owesEventsCompletion = false
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var backgroundObserver: (any NSObjectProtocol)?
    /// Times the app went to the background (a merge that saw one may have been interrupted).
    @ObservationIgnored private var backgroundEntries = 0
    /// Merges restarted in the foreground after an interruption, per video.
    @ObservationIgnored private var mergeRestarts: [String: Int] = [:]
    /// Streams googlevideo refused since the last re-plan, per video; a part of one landing
    /// again resets the re-plan count.
    @ObservationIgnored private var refused: [String: Set<DownloadJob.Kind>] = [:]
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
        inApp = ForegroundTransfers(session: urlSession)
        signedIn = SignedInDownloader(log: { (player as? WebViewStore)?.debugLog })
        detailsFetcher = WatchDetailsFetcher(log: { (player as? WebViewStore)?.debugLog })
        load()
        // Where the previous (foreground-only) version kept its files.
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "downloads-tmp", directoryHint: .isDirectory))
        transfers.listener = self
        transfers.activate()
        inApp.listener = self
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishPendingAssemblies()
                self?.backfillDetails()
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundEntries += 1 }
        }
        busy += 1
        Task {
            await self.reconcile()
            self.backfillDetails()
        }
    }

    // MARK: Files

    /// Documents/downloads: Files › YTadless › downloads.
    static var folder: URL {
        URL.documentsDirectory.appending(path: "downloads", directoryHint: .isDirectory)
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
                stop(videoId)
                removeParts(videoId)
                items.remove(at: index)
            }
        }
        items.insert(Item(id: videoId, title: title ?? videoId, state: .queued, added: .now), at: 0)
        save()
        PasteLink.shared.show("Downloading… (Debug › Downloads)")
        start(videoId)
    }

    /// Starts a failed download again; parts already on disk are kept when YouTube offers the
    /// same files.
    func retry(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isActive else { return }
        items[index].state = .queued
        items[index].note = nil
        save()
        start(id)
    }

    func cancel(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isActive else { return }
        items[index].state = .failed("Cancelled")
        items[index].note = nil
        items[index].job = nil
        items[index].received = 0
        stop(id)
        removeParts(id)
        save()
        log?.native(.info, Self.source, "\(id): cancelled")
    }

    /// Cancels it if running, deletes its file, and forgets it.
    func remove(_ id: String) {
        stop(id)
        detailsTasks[id]?.cancel()
        detailsTasks[id] = nil
        removeParts(id)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let name = items[index].fileName {
            try? FileManager.default.removeItem(at: Self.folder.appending(path: name))
        }
        try? FileManager.default.removeItem(at: Self.metaFolder(videoId: id))
        items.remove(at: index)
        save()
    }

    // MARK: Details (offline player)

    /// Whether the watch-page details of `videoId` are on disk.
    func hasDetails(_ videoId: String) -> Bool {
        FileManager.default.fileExists(atPath: OfflineVideo.detailsFile(videoId: videoId, in: URL.applicationSupportDirectory).path)
    }

    /// Saves (or saves again) the details of `id`: description, counts, top comments, images.
    func saveDetails(_ id: String, lengthSeconds: Int? = nil) {
        detailsTasks[id]?.cancel()
        detailsTried.insert(id)
        let visitor = cachedVisitorIsFresh ? cachedVisitor?.value : nil
        detailsTasks[id] = Task { [weak self] in
            let background = BackgroundTask(name: "YTadless details \(id)")
            defer { background.end() }
            await self?.runDetails(id, visitorData: visitor, lengthSeconds: lengthSeconds)
        }
    }

    private func runDetails(_ id: String, visitorData: String?, lengthSeconds: Int?) async {
        defer { detailsTasks[id] = nil }
        do {
            let details = try await detailsFetcher.save(videoId: id, visitorData: visitorData, lengthSeconds: lengthSeconds)
            log?.native(.info, Self.source, "\(id): details saved (\(details.comments.count) comments, \(details.images.count) images)")
        } catch is CancellationError {
        } catch {
            log?.native(.warn, Self.source, "\(id): details not saved: \(Self.reason(error))")
        }
    }

    /// Fills in the details of downloads that lack them (made before details existed, or the fetch
    /// failed), one at a time, each once per launch, only while the app is active.
    private func backfillDetails() {
        guard backfillTask == nil, UIApplication.shared.applicationState == .active else { return }
        let missing = items.filter { $0.state == .finished && !detailsTried.contains($0.id)
            && detailsTasks[$0.id] == nil && !hasDetails($0.id) }.map(\.id)
        guard !missing.isEmpty else { return }
        log?.native(.info, Self.source, "details missing for \(missing.count) download(s); saving them")
        backfillTask = Task { [weak self] in
            for id in missing {
                guard let self, !Task.isCancelled, UIApplication.shared.applicationState == .active else { break }
                guard self.items.contains(where: { $0.id == id }), self.detailsTasks[id] == nil else { continue }
                self.saveDetails(id)
                await self.detailsTasks[id]?.value
            }
            self?.backfillTask = nil
        }
    }

    // MARK: Planning

    private func start(_ id: String) {
        runWork(id, "download") { [weak self] in
            await self?.planAndLaunch(id, replan: false)
        }
    }

    /// Runs `body` as the one piece of work of `id`, under a UIKit background task.
    private func runWork(_ id: String, _ name: String, _ body: @escaping @MainActor () async -> Void) {
        work[id]?.task.cancel()
        let token = UUID()
        busy += 1
        let task = Task { [weak self] in
            let background = BackgroundTask(name: "YTadless \(name) \(id)")
            await body()
            background.end()
            guard let self else { return }
            if self.work[id]?.token == token { self.work[id] = nil }
            self.busy -= 1
            self.finishPendingAssemblies()
            self.settle()
        }
        work[id] = (token, task)
    }

    /// Steps 1–3: plan, then hand the ranges to the background session.
    private func planAndLaunch(_ id: String, replan: Bool) async {
        update(id) {
            $0.state = .downloading
            $0.note = replan ? "Links expired; asking YouTube again…" : nil
        }
        do {
            let plan = try await plan(id)
            try Task.checkCancellation()
            guard let item = items.first(where: { $0.id == id }), item.isActive else { return }
            let choice = plan.choice
            update(id) {
                $0.title = choice.title
                $0.author = choice.author
                $0.quality = choice.qualityLabel
            }
            let audioText = choice.audio.map { " + audio itag \($0.itag)" } ?? " (with audio)"
            log?.native(.info, Self.source, "\(id): \(replan ? "re-plan: " : "")video itag \(choice.video.itag) \(choice.qualityLabel ?? "")\(audioText), \(choice.totalBytes.map { "\($0) bytes" } ?? "size unknown")")
            let fresh = DownloadJob(choice: choice, userAgent: plan.userAgent, availableAt: plan.availableAt, plannedAt: .now)
            launch(id, fresh: fresh, previous: item.job, replans: replan ? (item.job?.replans ?? 0) + 1 : 0)
            if !replan { saveDetails(id, lengthSeconds: choice.lengthSeconds.map { Int($0) }) }
        } catch is CancellationError {
            // cancel() / remove() already updated the item.
        } catch {
            fail(id, Self.reason(error))
        }
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case let error as VideoDownload.Unavailable: error.description
        case let error as DownloadError: error.description
        case let error as VideoDownload.UnsolvedChallenge: error.description
        case let error as VideoDownload.SolverError: error.description
        default: error.localizedDescription
        }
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


    // MARK: Background transfers

    /// Makes `fresh` the item's job and schedules what isn't on disk yet.
    private func launch(_ id: String, fresh: DownloadJob, previous: DownloadJob?, replans: Int) {
        var job = fresh
        job.replans = replans
        if let previous, previous.isCompatible(with: fresh) {
            log?.native(.info, Self.source, "\(id): same files as before; keeping the parts on disk")
        } else {
            removeParts(id)
        }
        learnLengths(&job)
        update(id) {
            $0.job = job
            $0.total = job.totalBytes
        }
        done[id] = doneOnDisk(job)
        inFlight[id] = [:]
        save()
        enqueueMissing(id)
    }

    /// Schedules every part of `id` that is neither on disk nor in a live task; assembles when
    /// all are on disk.
    private func enqueueMissing(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.isActive, let job = item.job else { return }
        let doneParts = done[id] ?? []
        if job.isComplete(done: doneParts) {
            assemble(id)
            return
        }
        let pending = Set(current.keys.filter { $0.videoId == id })
        let missing = job.missingParts(done: doneParts, pending: pending)
        refreshProgress(id, force: true)
        guard !missing.isEmpty else { return }
        let wait = job.availableAt.timeIntervalSinceNow
        let notBefore = wait > 0 ? job.availableAt : nil
        for part in missing {
            guard enqueue(part, job: job, notBefore: notBefore) else {
                fail(id, "bad format URL")
                return
            }
        }
        if wait > 0 {
            update(id) { $0.note = "Starts in \(Int(wait.rounded(.up))) s (YouTube holds the links)" }
        }
        log?.native(.info, Self.source,
                    "\(id): \(missing.count) range(s) queued \(inAppVideos.contains(id) ? "inside the app" : "in the background") (\(doneParts.count) on disk, \(pending.count) running)"
                        + (wait > 0 ? ", starting in \(Int(wait.rounded(.up))) s" : ""))
    }

    @discardableResult
    private func enqueue(_ part: DownloadJob.Part, job: DownloadJob, notBefore: Date?, resumeData: Data? = nil) -> Bool {
        guard let tag = job.tag(part), let stream = job.stream(part.kind), let url = URL(string: stream.url) else { return false }
        if inAppVideos.contains(part.videoId) {
            current[part] = inApp.enqueue(tag, url: url, userAgent: job.userAgent, notBefore: notBefore)
        } else {
            current[part] = transfers.enqueue(tag, url: url, userAgent: job.userAgent, notBefore: notBefore, resumeData: resumeData)
        }
        return true
    }

    /// Cancels one task of either kind (in-app identifiers are negative).
    private func cancelTask(_ identifier: Int) {
        if identifier < 0 {
            inApp.cancel(taskIdentifier: identifier)
        } else {
            transfers.cancel(taskIdentifier: identifier)
        }
    }

    /// A background range of `id` was refused: is it the link, or only the background session?
    /// Fetches the start of the same link from the app; downloads in the app when that works,
    /// asks /player again when it doesn't.
    private func checkInApp(_ id: String, kind: DownloadJob.Kind, status: Int) {
        guard let job = items.first(where: { $0.id == id })?.job, let stream = job.stream(kind),
              let url = URL(string: stream.url) else { return }
        probing.insert(id)
        stopTransfers(id)  // the other background ranges would only be refused too
        busy += 1
        let family = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "ip" })?.value.map { $0.contains(":") ? "IPv6" : "IPv4" } ?? "no ip"
        Task { [weak self] in
            guard let self else { return }
            let answer = await self.inApp.probe(url, userAgent: job.userAgent)
            self.probing.remove(id)
            defer {
                self.busy -= 1
                self.settle()
            }
            guard self.items.contains(where: { $0.id == id && $0.isActive }) else { return }
            let answerText = answer.map { "HTTP \($0)" } ?? "no answer"
            if answer == 206 || answer == 200 {
                self.log?.native(.warn, Self.source, "\(id): the background download got HTTP \(status) but the same link works from the app (\(answerText); link for \(family)); downloading inside the app")
                self.inAppVideos.insert(id)
                self.enqueueMissing(id)
            } else {
                self.log?.native(.warn, Self.source, "\(id): the link is refused from the app too (\(answerText); link for \(family))")
                self.refused[id, default: []].insert(kind)
                self.replan(id, because: "googlevideo answered HTTP \(status) for the \(kind.rawValue)")
            }
        }
    }

    /// Cancels every background task of `id` and any planning or assembling.
    private func stop(_ id: String) {
        work[id]?.task.cancel()
        work[id] = nil
        stopTransfers(id)
        done[id] = nil
        lastProgress[id] = nil
    }

    private func stopTransfers(_ id: String) {
        for (part, identifier) in current where part.videoId == id {
            cancelTask(identifier)
            current[part] = nil
        }
        inApp.cancelAll(videoId: id)
        for part in attempts.keys where part.videoId == id { attempts[part] = nil }
        inFlight[id] = nil
        Task { await transfers.cancelAll(videoId: id, keeping: { [weak self] in self.map { Set($0.current.values) } ?? [] }) }
    }

    /// Retries one range after `reason`, backing off; fails the download after CONFIG.partAttempts.
    private func retryPart(_ part: DownloadJob.Part, job: DownloadJob, reason: String, resumeData: Data?) {
        let attempt = attempts[part, default: 0] + 1
        attempts[part] = attempt
        guard attempt < CONFIG.partAttempts else {
            fail(part.videoId, "a range (\(part)) failed \(attempt) times: \(reason)")
            return
        }
        let delay = TimeInterval(1 << attempt)
        log?.native(.warn, Self.source, "\(part.videoId): \(part) failed (\(reason)); retry \(attempt) in \(Int(delay)) s"
                        + (resumeData == nil ? "" : " (resuming)"))
        enqueue(part, job: job, notBefore: .now.addingTimeInterval(delay), resumeData: resumeData)
    }

    /// Asks /player again for fresh URLs (a 403, or links that expired).
    private func replan(_ id: String, because reason: String) {
        guard work[id] == nil, let job = items.first(where: { $0.id == id })?.job else { return }
        guard job.replans < CONFIG.maxReplans else {
            fail(id, "YouTube refused the links (\(reason)), also after \(job.replans) fresh ones")
            return
        }
        log?.native(.warn, Self.source, "\(id): \(reason); asking YouTube for fresh links (re-plan \(job.replans + 1))")
        stopTransfers(id)
        runWork(id, "re-plan") { [weak self] in
            await self?.planAndLaunch(id, replan: true)
        }
    }

    /// Ends a download with `reason`. Its job and parts stay, so Retry can reuse them.
    private func fail(_ id: String, _ reason: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isActive else { return }
        log?.native(.warn, Self.source, "\(id): \(reason)")
        stopTransfers(id)
        items[index].state = .failed(reason)
        items[index].note = nil
        save()
    }

    private func refreshProgress(_ id: String, force: Bool = false) {
        let now = Date.now
        if !force, let last = lastProgress[id], now.timeIntervalSince(last) < CONFIG.progressInterval { return }
        lastProgress[id] = now
        guard let index = items.firstIndex(where: { $0.id == id }), let job = items[index].job else { return }
        let running = inFlight[id] ?? [:]
        let received = job.received(done: done[id] ?? [], inFlight: running)
        if items[index].received != received { items[index].received = received }
        if running.values.contains(where: { $0 > 0 }), items[index].note?.hasPrefix("Starts in") == true {
            items[index].note = nil
        }
    }

    // MARK: Assembling

    private func assemble(_ id: String) {
        guard work[id] == nil else { return }
        runWork(id, "merge") { [weak self] in
            await self?.assembleNow(id)
        }
    }

    /// Step 4: parts → one file per stream → the muxed MP4 in Documents/downloads.
    private func assembleNow(_ id: String) async {
        guard let item = items.first(where: { $0.id == id }), item.isActive, let job = item.job,
              let video = job.stream(.video) else { return }
        update(id) {
            $0.state = .merging
            $0.note = nil
        }
        let manager = FileManager.default
        let parts = BackgroundTransfers.partsFolder(videoId: id)
        let startedActive = UIApplication.shared.applicationState == .active
        let entriesAtStart = backgroundEntries
        do {
            try manager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            log?.native(.info, Self.source, "\(id): all \(job.parts.count) ranges on disk; merging")
            let videoFile = parts.appending(path: "video.mp4")
            try await Self.concatenate(job.parts(of: video).map { parts.appending(path: $0.fileName) }, to: videoFile)
            try Task.checkCancellation()
            let name = Self.uniqueName(VideoDownload.fileName(title: item.title, videoId: id))
            let output = Self.folder.appending(path: name)
            if let audio = job.stream(.audio) {
                let audioFile = parts.appending(path: "audio.m4a")
                try await Self.concatenate(job.parts(of: audio).map { parts.appending(path: $0.fileName) }, to: audioFile)
                let muxed = parts.appending(path: "muxed.mp4")
                try await Self.mux(video: videoFile, audio: audioFile, to: muxed)
                try Task.checkCancellation()
                try manager.moveItem(at: muxed, to: output)
            } else {
                try manager.moveItem(at: videoFile, to: output)
            }
            update(id) {
                $0.fileName = name
                $0.state = .finished
                $0.note = nil
                if let total = $0.total { $0.received = total }
                $0.job = nil
            }
            removeParts(id)
            done[id] = nil
            inFlight[id] = nil
            mergeRestarts[id] = nil
            save()
            log?.native(.info, Self.source, "\(id): saved downloads/\(name)")
        } catch is CancellationError {
            // cancel() / remove() already updated the item.
        } catch {
            let reason = Self.reason(error)
            // AVFoundation export may not run (or keep running) in the background: a merge that
            // started there, or saw the app leave, is tried again in the foreground.
            let interrupted = !startedActive || backgroundEntries != entriesAtStart
                || UIApplication.shared.applicationState != .active
            if interrupted, UIApplication.shared.applicationState == .active, mergeRestarts[id, default: 0] < 1 {
                mergeRestarts[id, default: 0] += 1
                log?.native(.warn, Self.source, "\(id): merging was interrupted (\(reason)); merging again")
                update(id) {
                    $0.state = .downloading
                    $0.note = "Finishing…"
                }
                // runWork() calls finishPendingAssemblies() once this work has ended.
            } else if interrupted, UIApplication.shared.applicationState != .active {
                log?.native(.warn, Self.source, "\(id): merging in the background failed (\(reason)); finishing when the app opens")
                update(id) {
                    $0.state = .downloading
                    $0.note = "Finishing when the app opens…"
                }
                save()
            } else {
                fail(id, reason)
            }
        }
    }

    /// Assembles every download whose parts are all on disk, in the foreground only (on becoming
    /// active, and after each piece of work, for a merge that was interrupted).
    private func finishPendingAssemblies() {
        guard reconciled, UIApplication.shared.applicationState == .active else { return }
        for item in items where item.state == .downloading && work[item.id] == nil {
            guard let job = item.job else { continue }
            if job.isComplete(done: done[item.id] ?? doneOnDisk(job)) { assemble(item.id) }
        }
    }

    /// The parts, in order, into one file, a block at a time.
    private nonisolated static func concatenate(_ parts: [URL], to output: URL) async throws {
        let block = CONFIG.copyBlock
        try await Task.detached(priority: .utility) {
            let manager = FileManager.default
            try? manager.removeItem(at: output)
            guard manager.createFile(atPath: output.path, contents: nil) else {
                throw DownloadError("couldn't create \(output.lastPathComponent)")
            }
            let writer = try FileHandle(forWritingTo: output)
            defer { try? writer.close() }
            for part in parts {
                let reader = try FileHandle(forReadingFrom: part)
                defer { try? reader.close() }
                while try autoreleasepool(invoking: {
                    guard let data = try reader.read(upToCount: block), !data.isEmpty else { return false }
                    try writer.write(contentsOf: data)
                    return true
                }) {}
            }
        }.value
    }

    // MARK: Launch

    /// Matches the session's live tasks to the persisted jobs, then finishes what each needs.
    private func reconcile() async {
        defer {
            busy -= 1
            settle()
        }
        let live = await transfers.liveTasks()
        for (identifier, tag) in live {
            let part = tag.part
            if let job = items.first(where: { $0.id == part.videoId && $0.isActive })?.job,
               job.range(of: part) != nil, current[part] == nil {
                current[part] = identifier
            } else {
                transfers.cancel(taskIdentifier: identifier)  // a cancelled or removed download's
            }
        }
        reconciled = true
        var changed = false
        for item in items where item.isActive && work[item.id] == nil {
            let id = item.id
            guard var job = item.job else {
                update(id) {
                    $0.state = .failed("Interrupted (the app was closed)")
                    $0.note = nil
                }
                changed = true
                continue
            }
            if learnLengths(&job) {
                update(id) {
                    $0.job = job
                    $0.total = job.totalBytes
                }
                changed = true
            }
            let doneParts = doneOnDisk(job)
            done[id] = doneParts
            let pending = Set(current.keys.filter { $0.videoId == id })
            let action = job.reconcile(done: doneParts, pending: pending, now: .now)
            log?.native(.info, Self.source, "\(id): launch: \(doneParts.count)/\(job.parts.count) ranges on disk, \(pending.count) running → \(action.logText)")
            switch action {
            case .assemble: assemble(id)
            case .wait: refreshProgress(id, force: true)
            case .enqueue: enqueueMissing(id)
            case .replan: replan(id, because: "the links expired")
            }
        }
        removeOrphanParts()
        if changed { save() }
    }

    /// Parts folders no download needs any more.
    private func removeOrphanParts() {
        let manager = FileManager.default
        let keep = Set(items.filter { $0.job != nil }.map(\.id))
        let folders = (try? manager.contentsOfDirectory(at: BackgroundTransfers.partsRoot, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !keep.contains(folder.lastPathComponent) {
            try? manager.removeItem(at: folder)
        }
    }

    /// Called when iOS has delivered the events it woke the app for.
    private func settle() {
        guard owesEventsCompletion, reconciled, busy == 0 else { return }
        owesEventsCompletion = false
        transfers.finishBackgroundEvents()
    }

    // MARK: Parts on disk

    private func removeParts(_ id: String) {
        try? FileManager.default.removeItem(at: BackgroundTransfers.partsFolder(videoId: id))
        done[id] = nil
    }

    /// The parts of `job` on disk with their expected size.
    private func doneOnDisk(_ job: DownloadJob) -> Set<DownloadJob.Part> {
        let folder = BackgroundTransfers.partsFolder(videoId: job.videoId)
        return Set(job.parts.filter { isOnDisk($0, job: job, folder: folder) })
    }

    private func isOnDisk(_ part: DownloadJob.Part, job: DownloadJob, folder: URL) -> Bool {
        guard let expected = job.expectedLength(of: part) else { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: part.fileName).path))?[.size] as? Int64
        return size == expected
    }

    /// Sizes of unsized streams, from the `.length` files BackgroundTransfers leaves. true if any changed.
    @discardableResult
    private func learnLengths(_ job: inout DownloadJob) -> Bool {
        let folder = BackgroundTransfers.partsFolder(videoId: job.videoId)
        var changed = false
        for stream in job.streams where stream.contentLength == nil {
            let file = folder.appending(path: DownloadJob.Part.lengthFileName(kind: stream.kind, itag: stream.itag))
            guard let data = try? Data(contentsOf: file),
                  let total = Int64(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            else { continue }
            if job.learnLength(kind: stream.kind, itag: stream.itag, total: total) { changed = true }
        }
        return changed
    }

    // MARK: Merging helpers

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

    /// Active items stay active: reconcile() decides what each needs once the session's tasks are known.
    private func load() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        items = saved.filter { item in
            guard item.state == .finished else { return true }
            guard let name = item.fileName else { return false }
            return FileManager.default.fileExists(atPath: Self.folder.appending(path: name).path)
        }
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

// MARK: - BackgroundTransferListener

extension DownloadController: BackgroundTransferListener {
    func transferProgress(tag: DownloadJob.TaskTag, taskIdentifier: Int, written: Int64) {
        let part = tag.part
        guard current[part] == taskIdentifier else { return }
        inFlight[part.videoId, default: [:]][part] = written
        refreshProgress(part.videoId)
    }

    func transferCompleted(tag: DownloadJob.TaskTag, taskIdentifier: Int, outcome: BackgroundTransfers.Outcome) {
        let part = tag.part
        let id = part.videoId
        let isCurrent = current[part] == taskIdentifier
        if isCurrent {
            current[part] = nil
            inFlight[id]?[part] = nil
        }
        // Before reconcile, the parts on disk and the session's task list say it all; while
        // planning or merging, launch()/assembleNow() look at the disk themselves.
        guard reconciled, work[id] == nil,
              let index = items.firstIndex(where: { $0.id == id }), items[index].isActive,
              var job = items[index].job, job.range(of: part) != nil else { return }
        switch outcome {
        case .filed:
            attempts[part] = nil
            if !isCurrent, let duplicate = current.removeValue(forKey: part) {
                cancelTask(duplicate)
                inFlight[id]?[part] = nil
            }
            let learned = learnLengths(&job)
            // The stream that was refused works again: allow re-plans later (links expire after
            // ~6 h). A stream that keeps being refused still runs out of re-plans.
            let wasReplanned = job.replans > 0 && refused[id]?.contains(part.kind) == true
            if wasReplanned {
                job.replans = 0
                refused[id] = nil
            }
            if learned || wasReplanned {
                items[index].job = job
                items[index].total = job.totalBytes
                save()
            }
            guard isOnDisk(part, job: job, folder: BackgroundTransfers.partsFolder(videoId: id)) else {
                retryPart(part, job: job, reason: "the part on disk has the wrong size", resumeData: nil)
                return
            }
            done[id, default: []].insert(part)
            if job.isComplete(done: done[id] ?? []) {
                refreshProgress(id, force: true)
                assemble(id)
            } else if learned {
                enqueueMissing(id)  // the rest of a stream whose size the first reply told
            } else {
                refreshProgress(id)
            }
        case .refused(let status):
            guard isCurrent, !probing.contains(id) else { return }
            if taskIdentifier > 0, !inAppVideos.contains(id) {
                checkInApp(id, kind: part.kind, status: status)
                return
            }
            refused[id, default: []].insert(part.kind)
            replan(id, because: "googlevideo answered HTTP \(status) for the \(part.kind.rawValue)")
        case .transient(let reason, let resumeData):
            guard isCurrent else { return }
            retryPart(part, job: job, reason: reason, resumeData: resumeData)
        case .invalid(let reason):
            guard isCurrent else { return }
            fail(id, reason)
        case .cancelled:
            // The app's own cancels are never current; this one is iOS's.
            guard isCurrent else { return }
            retryPart(part, job: job, reason: "cancelled by iOS", resumeData: nil)
        }
    }

    func transfersFinishedEvents() {
        owesEventsCompletion = true
        settle()
    }
}

private extension DownloadJob.LaunchAction {
    var logText: String {
        switch self {
        case .assemble: "merge"
        case .wait: "wait"
        case .enqueue(let parts): "queue \(parts.count) again"
        case .replan: "links expired, re-plan"
        }
    }
}

struct DownloadError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
