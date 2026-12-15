// WatchDetailsFetcher — owner: Module D (PLAN.md §6.8 downloads; offline player added 2026-12-15).
//
// Saves the watch page around a download (WatchDetails, YTCore OfflineVideo.swift), so the
// offline player page shows the title, counts, channel, description and the top comments with
// their first replies, as on wifi. The pure parts and what was verified are in YTCore
// WatchDetailsParser.swift. For one video:
//   1. POST /youtubei/v1/next {videoId} as WEB → metadata + the comments token. A failure here
//      throws: there is nothing worth saving without it.
//   2. Up to CONFIG.commentPages comment pages (20 threads each) until WatchDetails.commentLimit.
//   3. The replies of each thread that has some (at most CONFIG.concurrency in flight), the first
//      WatchDetails.replyLimit each.
//   4. Every image (thumbnail, avatars) into Application Support/downloads-meta/<id>/img/, at
//      most CONFIG.concurrency at once; a failed image just has no `images` entry.
//   5. details.json, written atomically.
// Steps 2–4 are best effort: a failure is logged and the details are saved with what arrived.
// Its own ephemeral session: no cookies sent or kept (the account never touches this). The log
// gets counts only, never comment text.

import Foundation
import YTCore

@MainActor
final class WatchDetailsFetcher {
    private enum CONFIG {
        static let requestTimeout: TimeInterval = 20
        /// Requests in flight at once for replies and for images.
        static let concurrency = 6
        /// Page 1 has 20 threads; one more page reaches WatchDetails.commentLimit (30).
        static let commentPages = 2
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private let urlSession: URLSession
    private let log: @MainActor () -> DebugLog?
    private static let source = "Details"

    init(log: @escaping @MainActor () -> DebugLog?) {
        self.log = log
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = CONFIG.requestTimeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        urlSession = URLSession(configuration: configuration)
    }

    /// Fetches and saves the details of `videoId` (replacing earlier ones). `lengthSeconds` comes
    /// from /player (DownloadController has it); /next doesn't carry the video's length.
    @discardableResult
    func save(videoId: String, visitorData: String?, lengthSeconds: Int? = nil) async throws -> WatchDetails {
        let session = urlSession

        // 1. /next
        guard let request = WatchDetailsParser.nextRequest(videoId: videoId, visitorData: visitorData) else {
            throw Failure(description: "bad video id or visitorData")
        }
        let watch = try WatchDetailsParser.watch(fromNext: try await Self.post(request, session: session),
                                                 videoId: videoId, savedAt: Self.now())
        var details = watch.details
        details.lengthSeconds = lengthSeconds

        // 2. Comment threads
        var threads: [WatchDetailsParser.Thread] = []
        var token = watch.commentsToken
        var pages = 0
        while let current = token, pages < CONFIG.commentPages, threads.count < WatchDetails.commentLimit {
            pages += 1
            do {
                guard let request = WatchDetailsParser.continuationRequest(token: current, visitorData: visitorData) else { break }
                let page = try WatchDetailsParser.commentsPage(try await Self.post(request, session: session), videoId: videoId)
                if details.commentCountText == nil { details.commentCountText = page.countText }
                threads += page.threads
                token = page.nextToken
                if page.threads.isEmpty { break }
            } catch {
                try Self.rethrowCancellation(error)
                log()?.native(.warn, Self.source, "\(videoId): comments page \(pages) failed: \(Self.describe(error))")
                break
            }
        }
        threads = Array(threads.prefix(WatchDetails.commentLimit))
        details.comments = threads.map(\.comment)

        // 3. Replies
        let wanted: [(index: Int, token: String)] = threads.enumerated().compactMap { index, thread in
            guard let token = thread.repliesToken, thread.comment.replyCountText != nil else { return nil }
            return (index, token)
        }
        let replies = try await Self.limited(wanted, concurrency: CONFIG.concurrency) { item -> (Int, [WatchDetails.Comment])? in
            guard let request = WatchDetailsParser.continuationRequest(token: item.token, visitorData: visitorData) else { return nil }
            do {
                return (item.index, try WatchDetailsParser.replies(try await Self.post(request, session: session), videoId: videoId))
            } catch {
                try Self.rethrowCancellation(error)
                return nil
            }
        }
        for (index, list) in replies.compactMap({ $0 }) { details.comments[index].replies = list }
        let replyFailures = wanted.count - replies.compactMap({ $0 }).count
        try Task.checkCancellation()

        // 4. Images
        let applicationSupport = URL.applicationSupportDirectory
        let imageFolder = OfflineVideo.imageFolder(videoId: videoId, in: applicationSupport)
        try? FileManager.default.removeItem(at: imageFolder)  // a re-download replaces the old set
        try FileManager.default.createDirectory(at: imageFolder, withIntermediateDirectories: true)
        let urls = WatchDetailsParser.imageURLs(in: details)
        let saved = try await Self.limited(urls, concurrency: CONFIG.concurrency) { url -> (String, String)? in
            let name = WatchDetailsParser.imageFileName(for: url)
            do {
                try await Self.download(url, to: imageFolder.appending(path: name), session: session)
                return (url, name)
            } catch {
                try Self.rethrowCancellation(error)
                return nil
            }
        }
        details.images = Dictionary(saved.compactMap { $0 }, uniquingKeysWith: { first, _ in first })
        try Task.checkCancellation()

        // 5. details.json
        let file = OfflineVideo.detailsFile(videoId: videoId, in: applicationSupport)
        try JSONEncoder().encode(details).write(to: file, options: .atomic)

        let replyCount = details.comments.reduce(0) { $0 + $1.replies.count }
        log()?.native(.info, Self.source, "\(videoId): saved \(details.comments.count) comments (\(pages) pages), "
            + "\(replyCount) replies (\(wanted.count) threads, \(replyFailures) failed), "
            + "\(details.images.count)/\(urls.count) images, \(details.description.links.count) description links")
        return details
    }

    // MARK: Network

    private nonisolated static func post(_ request: Captions.PlayerRequest, session: URLSession) async throws -> Data {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        urlRequest.httpShouldHandleCookies = false
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(description: "/next HTTP \(status)") }
        return data
    }

    private nonisolated static func download(_ url: String, to file: URL, session: URLSession) async throws {
        guard let remote = URL(string: url), remote.scheme == "https" else { throw Failure(description: "bad image URL") }
        var request = URLRequest(url: remote)
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, !data.isEmpty else { throw Failure(description: "image HTTP \(status)") }
        try data.write(to: file, options: .atomic)
    }

    /// Runs `work` over `items` with at most `concurrency` in flight; results keep the items'
    /// order. Throws only for cancellation (work reports its own failures as nil).
    private nonisolated static func limited<Item: Sendable, Output: Sendable>(
        _ items: [Item], concurrency: Int, _ work: @escaping @Sendable (Item) async throws -> Output?
    ) async throws -> [Output?] {
        try await withThrowingTaskGroup(of: (Int, Output?).self) { group in
            var results = [Output?](repeating: nil, count: items.count)
            var next = 0
            func start() {
                guard next < items.count else { return }
                let index = next, item = items[index]
                next += 1
                group.addTask { (index, try await work(item)) }
            }
            for _ in 0..<min(concurrency, items.count) { start() }
            while let (index, result) = try await group.next() {
                results[index] = result
                try Task.checkCancellation()
                start()
            }
            return results
        }
    }

    private nonisolated static func rethrowCancellation(_ error: any Error) throws {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        }
    }

    private static func describe(_ error: any Error) -> String {
        if let failure = error as? Failure { return failure.description }
        if let parse = error as? WatchDetailsParser.ParseError { return parse.description }
        if let url = error as? URLError { return "URLError \(url.code.rawValue)" }
        return String(describing: type(of: error))
    }

    private static func now() -> String {
        Date().formatted(.iso8601)
    }
}
