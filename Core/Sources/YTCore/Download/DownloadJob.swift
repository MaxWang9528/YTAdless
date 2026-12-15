// DownloadJob — owner: Module D (PLAN.md §6.8 downloads; background transfers added 2026-12-15).
//
// The pure half of background downloads. DownloadController plans a video (VideoDownload /
// SignedInDownload), turns the plan into a DownloadJob, and hands every 10 MiB range of both
// streams to a background URLSession at once (iOS rate-limits app wakes, so one-chunk-at-a-time
// would stall in the background). The job is persisted in downloads.json so a relaunch can finish
// it; this file decides everything that doesn't need Foundation networking or UIKit:
//   * the parts (ranges per stream) and their file names on disk,
//   * the URLSessionTask.taskDescription each part travels under (parsed back after a relaunch,
//     and enough on its own to check and file a finished part without the job),
//   * whether a finished range reply is usable (checkPart),
//   * progress, which parts are missing, the launch-time reconcile decision,
//   * whether a fresh plan can keep the parts already on disk (isCompatible),
//   * when the signed googlevideo URLs expire (their `expire=` query parameter, about 6 h).

import Foundation

public struct DownloadJob: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case video, audio
    }

    /// One googlevideo file to fetch.
    public struct Stream: Codable, Equatable, Sendable {
        public var kind: Kind
        public var itag: Int
        /// Signed; carries tokens and the requester's IP. Never log it.
        public var url: String
        public var mimeType: String
        /// nil until the first range reply says (the format didn't list `contentLength`).
        public var contentLength: Int64?

        public init(kind: Kind, itag: Int, url: String, mimeType: String, contentLength: Int64?) {
            self.kind = kind
            self.itag = itag
            self.url = url
            self.mimeType = mimeType
            self.contentLength = contentLength
        }
    }

    /// One range of one stream. Identity is (video, stream, itag, index); the byte range comes
    /// from the job (or, in flight, from the task's `TaskTag`).
    public struct Part: Hashable, Sendable, Comparable, CustomStringConvertible {
        public var videoId: String
        public var kind: Kind
        public var itag: Int
        public var index: Int

        public init(videoId: String, kind: Kind, itag: Int, index: Int) {
            self.videoId = videoId
            self.kind = kind
            self.itag = itag
            self.index = index
        }

        /// `video-137.3.part`, inside the video's parts folder.
        public var fileName: String { "\(kind.rawValue)-\(itag).\(index).part" }

        /// `video-137.length`: the stream's size, written next to the parts when the first reply
        /// of an unsized stream lands (possibly while no job is loaded).
        public static func lengthFileName(kind: Kind, itag: Int) -> String { "\(kind.rawValue)-\(itag).length" }

        public var description: String { "\(kind.rawValue) \(itag) #\(index)" }

        public static func < (a: Part, b: Part) -> Bool {
            (a.videoId, a.kind == .video ? 0 : 1, a.itag, a.index) < (b.videoId, b.kind == .video ? 0 : 1, b.itag, b.index)
        }
    }

    /// What a background task carries in `taskDescription`: the part and the exact range asked
    /// for, so a finished task can be checked and filed even when no job is loaded yet.
    public struct TaskTag: Equatable, Sendable {
        public static let prefix = "v1"
        public var part: Part
        public var range: ClosedRange<Int64>

        public init(part: Part, range: ClosedRange<Int64>) {
            self.part = part
            self.range = range
        }

        /// `v1|<videoId>|<video|audio>|<itag>|<index>|<start>|<end>`.
        public var taskDescription: String {
            [Self.prefix, part.videoId, part.kind.rawValue, String(part.itag), String(part.index),
             String(range.lowerBound), String(range.upperBound)].joined(separator: "|")
        }

        /// What every task of `videoId` starts with (cancel / remove filter on it).
        public static func descriptionPrefix(videoId: String) -> String { "\(prefix)|\(videoId)|" }

        public init?(taskDescription: String?) {
            guard let fields = taskDescription?.split(separator: "|", omittingEmptySubsequences: false),
                  fields.count == 7, fields[0] == Self.prefix,
                  Captions.isVideoId(String(fields[1])),
                  let kind = Kind(rawValue: String(fields[2])),
                  let itag = Int(fields[3]), itag >= 0,
                  let index = Int(fields[4]), index >= 0,
                  let start = Int64(fields[5]), let end = Int64(fields[6]),
                  start >= 0, end >= start
            else { return nil }
            part = Part(videoId: String(fields[1]), kind: kind, itag: itag, index: index)
            range = start...end
        }

        public var length: Int64 { range.upperBound - range.lowerBound + 1 }
    }

    public var videoId: String
    /// The client's User-Agent; every range request must carry it.
    public var userAgent: String
    /// googlevideo answers 403 before this (the signed-in route's pre-roll hold).
    public var availableAt: Date
    public var plannedAt: Date
    public var streams: [Stream]
    /// How many times the URLs were refreshed after a 403 or expiry.
    public var replans: Int

    public init(videoId: String, userAgent: String, availableAt: Date, plannedAt: Date, streams: [Stream], replans: Int = 0) {
        self.videoId = videoId
        self.userAgent = userAgent
        self.availableAt = availableAt
        self.plannedAt = plannedAt
        self.streams = streams
        self.replans = replans
    }

    /// The job for a chosen pair (video, plus audio when it isn't progressive).
    public init(choice: VideoDownload.Choice, userAgent: String, availableAt: Date, plannedAt: Date, replans: Int = 0) {
        var streams = [Stream(kind: .video, itag: choice.video.itag, url: choice.video.url,
                              mimeType: choice.video.mimeType, contentLength: choice.video.contentLength)]
        if let audio = choice.audio {
            streams.append(Stream(kind: .audio, itag: audio.itag, url: audio.url,
                                  mimeType: audio.mimeType, contentLength: audio.contentLength))
        }
        self.init(videoId: choice.videoId, userAgent: userAgent, availableAt: availableAt, plannedAt: plannedAt,
                  streams: streams, replans: replans)
    }

    public static let chunkBytes = VideoDownload.chunkBytes

    public func stream(_ kind: Kind) -> Stream? { streams.first { $0.kind == kind } }

    // MARK: Parts

    /// Every part to fetch now: all ranges of a sized stream; only the first range of an unsized
    /// one (its reply tells the size, then the rest follow).
    public var parts: [Part] { streams.flatMap(parts(of:)) }

    public func parts(of stream: Stream) -> [Part] {
        let count = stream.contentLength.map { VideoDownload.chunks(total: $0, chunk: Self.chunkBytes).count } ?? 1
        return (0..<count).map { Part(videoId: videoId, kind: stream.kind, itag: stream.itag, index: $0) }
    }

    /// The range to request for `part` (nil when the part isn't in this job).
    public func range(of part: Part) -> ClosedRange<Int64>? {
        guard part.videoId == videoId, let stream = stream(part.kind), stream.itag == part.itag, part.index >= 0 else { return nil }
        guard let total = stream.contentLength else {
            return part.index == 0 ? 0...(Self.chunkBytes - 1) : nil
        }
        let ranges = VideoDownload.chunks(total: total, chunk: Self.chunkBytes)
        return part.index < ranges.count ? ranges[part.index] : nil
    }

    /// The size a finished part has on disk. nil when unknowable yet (an unsized stream) or not
    /// in this job.
    public func expectedLength(of part: Part) -> Int64? {
        guard stream(part.kind)?.contentLength != nil, let range = range(of: part) else { return nil }
        return range.upperBound - range.lowerBound + 1
    }

    public func tag(_ part: Part) -> TaskTag? {
        range(of: part).map { TaskTag(part: part, range: $0) }
    }

    /// Every stream sized and every part done.
    public func isComplete(done: Set<Part>) -> Bool {
        streams.allSatisfy { $0.contentLength != nil } && parts.allSatisfy(done.contains)
    }

    /// Parts neither on disk nor in a pending task, in order.
    public func missingParts(done: Set<Part>, pending: Set<Part>) -> [Part] {
        parts.filter { !done.contains($0) && !pending.contains($0) }
    }

    /// Both streams' sizes added up, when known.
    public var totalBytes: Int64? {
        var sum: Int64 = 0
        for stream in streams {
            guard let length = stream.contentLength else { return nil }
            sum += length
        }
        return sum
    }

    /// Bytes on disk plus bytes in flight (`inFlight`: part → bytes written so far).
    public func received(done: Set<Part>, inFlight: [Part: Int64]) -> Int64 {
        var total: Int64 = 0
        for part in parts {
            if done.contains(part) {
                total += expectedLength(of: part) ?? 0
            } else if let bytes = inFlight[part] {
                total += max(0, min(bytes, range(of: part).map { $0.upperBound - $0.lowerBound + 1 } ?? bytes))
            }
        }
        return total
    }

    /// Records a stream's size learned from the first reply. false when it contradicts a known size.
    @discardableResult
    public mutating func learnLength(kind: Kind, itag: Int, total: Int64) -> Bool {
        guard total > 0, let index = streams.firstIndex(where: { $0.kind == kind && $0.itag == itag }) else { return false }
        if let known = streams[index].contentLength { return known == total }
        streams[index].contentLength = total
        return true
    }

    // MARK: Checking a finished range

    public enum PartCheck: Equatable, Sendable {
        /// Usable. `total` is the stream's size when the reply says (Content-Range, or a whole-file 200).
        case ok(total: Int64?)
        /// 403/404/410: the URL expired or YouTube refused it. Fresh URLs (a re-plan) may help.
        case refused(status: Int)
        /// Worth another try of the same range (5xx, 429, a short body).
        case transient(String)
        /// Won't get better by asking again.
        case invalid(String)
    }

    /// Whether a background task's file is the range it asked for. `status` is the HTTP status
    /// (a background session hands even a 403's error body over as a downloaded file).
    public static func checkPart(status: Int, requested: ClosedRange<Int64>, contentRange: String?, fileSize: Int64) -> PartCheck {
        let requestedLength = requested.upperBound - requested.lowerBound + 1
        switch status {
        case 206:
            let total = contentRange.flatMap(VideoDownload.totalFromContentRange)
            if let total, requested.lowerBound >= total { return .invalid("range starts past the end (\(total) bytes)") }
            let expected = total.map { min(requested.upperBound, $0 - 1) - requested.lowerBound + 1 } ?? requestedLength
            guard fileSize == expected else { return .transient("short reply: \(fileSize) of \(expected) bytes") }
            return .ok(total: total)
        case 200:
            // The whole file: only acceptable for a first range it fits in.
            guard requested.lowerBound == 0, fileSize > 0, fileSize <= requestedLength else {
                return .invalid("the server ignored the range at byte \(requested.lowerBound)")
            }
            return .ok(total: fileSize)
        case 403, 404, 410:
            return .refused(status: status)
        case 408, 429, 500...599:
            return .transient("HTTP \(status)")
        default:
            return .invalid("HTTP \(status) at byte \(requested.lowerBound)")
        }
    }

    // MARK: Expiry and re-planning

    /// The `expire=` (Unix seconds) of a googlevideo URL.
    public static func expiry(ofURL url: String) -> Date? {
        guard let components = URLComponents(string: url),
              let value = components.queryItems?.first(where: { $0.name == "expire" })?.value,
              let seconds = Double(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// googlevideo URLs live about 6 h; assumed when a URL doesn't say.
    public static let assumedLifetime: TimeInterval = 5 * 3600

    /// When the first of the job's URLs stops working.
    public var expiry: Date {
        streams.compactMap { Self.expiry(ofURL: $0.url) }.min() ?? plannedAt.addingTimeInterval(Self.assumedLifetime)
    }

    /// The URLs expire within `margin` of `now`.
    public func urlsExpired(now: Date, margin: TimeInterval = 600) -> Bool {
        expiry.timeIntervalSince(now) <= margin
    }

    /// A fresh plan fetches the very same bytes (same streams, itags and sizes), so parts already
    /// on disk stay valid. Otherwise the download starts over.
    public func isCompatible(with fresh: DownloadJob) -> Bool {
        guard videoId == fresh.videoId, streams.count == fresh.streams.count else { return false }
        return zip(streams, fresh.streams).allSatisfy { old, new in
            old.kind == new.kind && old.itag == new.itag && old.contentLength != nil && old.contentLength == new.contentLength
        }
    }

    /// `fresh`, with this re-plan counted.
    public func replanned(with fresh: DownloadJob) -> DownloadJob {
        var job = fresh
        job.replans = replans + 1
        return job
    }

    // MARK: Launch

    public enum LaunchAction: Equatable, Sendable {
        /// Every part is on disk: concatenate and mux.
        case assemble
        /// Everything not on disk is still in a background task.
        case wait
        /// Schedule these (they were lost: a force-quit, a failure while the app was gone).
        case enqueue([Part])
        /// Parts are missing and the URLs are (nearly) expired: ask /player again first.
        case replan
    }

    /// What to do with a persisted job on launch, given its parts on disk and the background
    /// session's live tasks.
    public func reconcile(done: Set<Part>, pending: Set<Part>, now: Date, margin: TimeInterval = 600) -> LaunchAction {
        if isComplete(done: done) { return .assemble }
        let missing = missingParts(done: done, pending: pending)
        if missing.isEmpty { return .wait }
        if urlsExpired(now: now, margin: margin) { return .replan }
        return .enqueue(missing)
    }
}
