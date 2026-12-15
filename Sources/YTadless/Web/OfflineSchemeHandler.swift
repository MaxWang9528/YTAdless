// OfflineSchemeHandler — owner: Module D (PLAN.md §6.8; offline player 2026-12-15).
//
// Serves `ytadless-offline://m.youtube.com/…` (YTCore OfflineVideo) to the player webview, so a
// downloaded video plays in the normal player (modes, PiP, background audio, lock screen, queue)
// on a page that looks like mweb's watch page:
//   /watch?v=ID               → YTAssets scripts/offline/watch.html
//   /_offline/<file>          → scripts/offline/<file> (watch.js, watch.css)
//   /_offline/details?v=ID    → downloads-meta/ID/details.json, or, when the details weren't saved
//                               (an older download, or the fetch failed), a minimal WatchDetails
//                               made from the Downloads list with `savedAt: ""`
//   /_offline/image?v=ID&name → downloads-meta/ID/img/<name>
//   /_offline/media?v=ID      → the MP4, with Range support (ByteRange: 206 capped per response,
//                               416, 200 streamed in chunks when there is no Range)
// Anything else is 404. Files are read off the main thread; every callback to WebKit happens on
// the main thread and only while the task is still active (WebKit throws after `stop`).
// Registered on the player webview's configuration only (WebViewStore.makeWebView).

import Foundation
import UniformTypeIdentifiers
import WebKit
import YTAssets
import YTCore

@MainActor
final class OfflineSchemeHandler: NSObject, WKURLSchemeHandler {
    /// A finished download, as the Downloads list knows it.
    struct SavedVideo: Sendable {
        let file: URL
        let title: String
        let author: String?
    }

    /// Bytes per didReceive(data).
    private static let chunkSize = 1 << 20
    /// Bytes per 206 answer (ByteRange). If playback stalls at a cap boundary on device, raise it
    /// (e.g. 32 MiB). Never 0: an uncapped `bytes=0-` streams the whole file into WebKit as fast as
    /// the disk reads, with no backpressure, and a large download can get the app killed for memory.
    private static let rangeCap: Int64 = ByteRange.defaultCap
    private static let source = "Offline"

    /// Looks a video up in DownloadController at request time (WebViewStore is built before it).
    private let lookup: @MainActor (String) -> SavedVideo?
    private weak var log: DebugLog?
    /// The tasks WebKit hasn't stopped and we haven't finished.
    private var active: [ObjectIdentifier: any WKURLSchemeTask] = [:]

    init(log: DebugLog, lookup: @escaping @MainActor (String) -> SavedVideo?) {
        self.log = log
        self.lookup = lookup
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        active[key] = urlSchemeTask
        let request = urlSchemeTask.request
        guard let url = request.url, let resource = OfflineVideo.resource(for: url) else {
            log?.native(.warn, Self.source, "404 \(request.url?.absoluteString ?? "-")")
            respond(key, status: 404, headers: [:], data: Data())
            return
        }
        switch resource {
        case .page:
            serveAsset(key, name: "watch.html")
        case .asset(let name):
            serveAsset(key, name: name)
        case .details(let id):
            serveDetails(key, videoId: id)
        case .image(let id, let name):
            let file = OfflineVideo.imageFolder(videoId: id, in: URL.applicationSupportDirectory).appending(path: name)
            serveFile(key, file: file, rangeHeader: nil, extraHeaders: [:])
        case .media(let id):
            guard let saved = lookup(id) else {
                log?.native(.warn, Self.source, "media \(id): not downloaded (404)")
                respond(key, status: 404, headers: [:], data: Data())
                return
            }
            let range = request.value(forHTTPHeaderField: "Range")
            serveFile(key, file: saved.file, rangeHeader: range, extraHeaders: ["Accept-Ranges": "bytes"], logRange: true)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        active[ObjectIdentifier(urlSchemeTask)] = nil
    }

    // MARK: Resources

    private func serveAsset(_ key: ObjectIdentifier, name: String) {
        guard let file = try? YTAssets.url("scripts/offline/\(name)") else {
            respond(key, status: 404, headers: [:], data: Data())
            return
        }
        serveFile(key, file: file, rangeHeader: nil, extraHeaders: [:])
    }

    private func serveDetails(_ key: ObjectIdentifier, videoId: String) {
        let file = OfflineVideo.detailsFile(videoId: videoId, in: URL.applicationSupportDirectory)
        if FileManager.default.fileExists(atPath: file.path) {
            serveFile(key, file: file, rangeHeader: nil, extraHeaders: [:])
            return
        }
        // Details weren't saved: what the Downloads list knows, `savedAt: ""` (OfflineVideo.swift).
        guard let saved = lookup(videoId) else {
            respond(key, status: 404, headers: [:], data: Data())
            return
        }
        let details = WatchDetails(videoId: videoId, title: saved.title,
                                   channel: .init(name: saved.author ?? ""), savedAt: "")
        let data = (try? JSONEncoder().encode(details)) ?? Data()
        log?.native(.info, Self.source, "details \(videoId): not saved; serving the Downloads entry")
        respond(key, status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], data: data)
    }

    /// Answers with `file` (or the part `rangeHeader` asks for), read off the main thread and
    /// delivered in chunks.
    private func serveFile(_ key: ObjectIdentifier, file: URL, rangeHeader: String?, extraHeaders: [String: String],
                           logRange: Bool = false) {
        guard let size = Self.fileSize(file) else {
            log?.native(.warn, Self.source, "404 \(file.lastPathComponent): missing")
            respond(key, status: 404, headers: [:], data: Data())
            return
        }
        let plan = ByteRange.plan(rangeHeader: rangeHeader, fileSize: size, cap: Self.rangeCap)
        var headers = extraHeaders
        headers["Content-Type"] = Self.mimeType(file)
        headers["Content-Length"] = String(plan.length)
        headers["Cache-Control"] = "no-cache"
        if let contentRange = plan.contentRange { headers["Content-Range"] = contentRange }
        if logRange {
            log?.native(.debug, Self.source, "media \(rangeHeader ?? "(no Range)") → \(plan.status) \(plan.contentRange ?? "\(plan.length) bytes")")
        }
        guard let task = active[key] else { return }
        task.didReceive(Self.response(task.request.url, status: plan.status, headers: headers))
        guard plan.length > 0 else {
            finish(key)
            return
        }
        Task { [weak self] in
            var offset = plan.offset
            let end = plan.offset + plan.length
            while offset < end {
                let count = Int(min(Int64(Self.chunkSize), end - offset))
                let data: Data
                do {
                    data = try await Self.read(file, offset: offset, count: count)
                } catch {
                    self?.fail(key, error, file: file)
                    return
                }
                guard let self, let task = self.active[key] else { return }  // stopped
                if data.isEmpty {
                    self.fail(key, CocoaError(.fileReadCorruptFile), file: file)
                    return
                }
                task.didReceive(data)
                offset += Int64(data.count)
            }
            self?.finish(key)
        }
    }

    // MARK: Task callbacks (main thread, active tasks only)

    private func respond(_ key: ObjectIdentifier, status: Int, headers: [String: String], data: Data) {
        guard let task = active[key] else { return }
        var headers = headers
        headers["Content-Length"] = String(data.count)
        task.didReceive(Self.response(task.request.url, status: status, headers: headers))
        if !data.isEmpty { task.didReceive(data) }
        finish(key)
    }

    private func finish(_ key: ObjectIdentifier) {
        guard let task = active.removeValue(forKey: key) else { return }
        task.didFinish()
    }

    private func fail(_ key: ObjectIdentifier, _ error: Error, file: URL) {
        log?.native(.warn, Self.source, "read \(file.lastPathComponent) failed: \(error)")
        guard let task = active.removeValue(forKey: key) else { return }
        task.didFailWithError(error)
    }

    // MARK: Helpers

    private static func response(_ url: URL?, status: Int, headers: [String: String]) -> URLResponse {
        let url = url ?? URL(string: "\(OfflineVideo.scheme)://\(OfflineVideo.host)/")!
        var headers = headers
        // In case WebKit gives the custom scheme an opaque origin and treats the page's fetch as
        // cross-origin (WKURLSchemeTask: "Cross-origin requests require CORS header fields").
        headers["Access-Control-Allow-Origin"] = "*"
        return HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: headers["Content-Type"], expectedContentLength: 0, textEncodingName: nil)
    }

    private static func fileSize(_ file: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private static func mimeType(_ file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "mp4", "m4v": return "video/mp4"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    /// Reads `count` bytes at `offset` on a background executor.
    @concurrent
    private nonisolated static func read(_ file: URL, offset: Int64, count: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }
}
