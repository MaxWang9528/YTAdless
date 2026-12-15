// Background downloads (PLAN.md §6.8). Owner: Module D.
// Sizes from js/fixtures/player/2026-12-12-player_visionos-0e3GPea1Tyg.json (itag 137: 586,770,055
// bytes; itag 140: 24,944,676 bytes).

import Foundation
import Testing
@testable import YTCore

@Suite("Download › DownloadJob")
struct DownloadJobTests {
    static let id = "0e3GPea1Tyg"
    static let mib: Int64 = 1 << 20
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func job(video: Int64? = 586_770_055, audio: Int64? = 24_944_676, expire: Date? = now.addingTimeInterval(6 * 3600),
                    plannedAt: Date = now) -> DownloadJob {
        let query = expire.map { "&expire=\(Int($0.timeIntervalSince1970))" } ?? ""
        var streams = [DownloadJob.Stream(kind: .video, itag: 137, url: "https://rr1.googlevideo.com/videoplayback?itag=137\(query)",
                                          mimeType: "video/mp4; codecs=\"avc1.640028\"", contentLength: video)]
        if let audio {
            streams.append(DownloadJob.Stream(kind: .audio, itag: 140, url: "https://rr1.googlevideo.com/videoplayback?itag=140\(query)",
                                              mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", contentLength: audio))
        }
        return DownloadJob(videoId: id, userAgent: "UA", availableAt: .distantPast, plannedAt: plannedAt, streams: streams)
    }

    static func part(_ kind: DownloadJob.Kind, _ index: Int) -> DownloadJob.Part {
        DownloadJob.Part(videoId: id, kind: kind, itag: kind == .video ? 137 : 140, index: index)
    }

    @Test("parts › 0e3GPea1Tyg › 56 video + 3 audio ranges of 10 MiB, the last ones short")
    func parts() {
        let job = Self.job()
        let video = job.parts.filter { $0.kind == .video }
        let audio = job.parts.filter { $0.kind == .audio }
        #expect(video.count == 56)  // ceil(586,770,055 / 10 MiB)
        #expect(audio.count == 3)
        #expect(job.range(of: Self.part(.video, 0)) == 0...(10 * Self.mib - 1))
        #expect(job.range(of: Self.part(.video, 55))?.upperBound == 586_770_054)
        #expect(job.expectedLength(of: Self.part(.audio, 2)) == 24_944_676 - 20 * Self.mib)
        #expect(job.range(of: Self.part(.video, 56)) == nil)
        #expect(job.range(of: DownloadJob.Part(videoId: Self.id, kind: .video, itag: 136, index: 0)) == nil)
        #expect(job.totalBytes == Int64(586_770_055 + 24_944_676))
        #expect(Self.part(.video, 3).fileName == "video-137.3.part")
    }

    @Test("parts › unsized stream › only the first range until the size is learned")
    func unsized() {
        var job = Self.job(video: nil, audio: nil)
        #expect(job.parts == [Self.part(.video, 0)])
        #expect(job.range(of: Self.part(.video, 0)) == 0...(10 * Self.mib - 1))
        #expect(job.expectedLength(of: Self.part(.video, 0)) == nil)
        #expect(job.totalBytes == nil)
        #expect(!job.isComplete(done: [Self.part(.video, 0)]))
        let learned = job.learnLength(kind: .video, itag: 137, total: 25 * Self.mib)
        #expect(learned)
        #expect(job.parts.count == 3)
        #expect(job.isComplete(done: Set(job.parts)))
        let contradicting = job.learnLength(kind: .video, itag: 137, total: 7)
        #expect(!contradicting, "a contradicting size is refused")
        let unknownItag = job.learnLength(kind: .video, itag: 999, total: 7)
        #expect(!unknownItag)
    }

    @Test("taskDescription › round trip, and malformed ones are refused")
    func taskTag() throws {
        let job = Self.job()
        let tag = try #require(job.tag(Self.part(.audio, 2)))
        #expect(tag.taskDescription == "v1|0e3GPea1Tyg|audio|140|2|20971520|24944675")
        #expect(DownloadJob.TaskTag(taskDescription: tag.taskDescription) == tag)
        #expect(tag.length == 24_944_676 - 20 * Self.mib)
        #expect(tag.taskDescription.hasPrefix(DownloadJob.TaskTag.descriptionPrefix(videoId: Self.id)))
        for bad in [nil, "", "v1", "v2|0e3GPea1Tyg|audio|140|2|0|9", "v1|not-an-id|audio|140|2|0|9",
                    "v1|0e3GPea1Tyg|subs|140|2|0|9", "v1|0e3GPea1Tyg|audio|x|2|0|9", "v1|0e3GPea1Tyg|audio|140|-1|0|9",
                    "v1|0e3GPea1Tyg|audio|140|2|9|0", "v1|0e3GPea1Tyg|audio|140|2|0|9|extra"] {
            #expect(DownloadJob.TaskTag(taskDescription: bad) == nil, "\(bad ?? "nil")")
        }
    }

    @Test("progress › parts on disk count in full, in-flight bytes as written")
    func progress() {
        let job = Self.job()
        let done: Set = [Self.part(.video, 0), Self.part(.audio, 2)]
        let inFlight = [Self.part(.video, 1): 3 * Self.mib, Self.part(.video, 0): 99 * Self.mib]
        let lastAudio = 24_944_676 - 20 * Self.mib
        #expect(job.received(done: done, inFlight: inFlight) == 10 * Self.mib + lastAudio + 3 * Self.mib)
        // In-flight bytes never exceed the range (a 200 for a whole file would).
        #expect(job.received(done: [], inFlight: [Self.part(.audio, 0): 50 * Self.mib]) == 10 * Self.mib)
    }

    @Test("missingParts › neither on disk nor pending")
    func missing() {
        let job = Self.job()
        let done = Set(job.parts.filter { $0.kind == .video })
        let pending: Set = [Self.part(.audio, 0)]
        #expect(job.missingParts(done: done, pending: pending) == [Self.part(.audio, 1), Self.part(.audio, 2)])
        #expect(!job.isComplete(done: done))
        #expect(job.isComplete(done: Set(job.parts)))
    }

    @Test("checkPart › 206 of the asked length is OK and reports the total")
    func check206() {
        let range: ClosedRange<Int64> = 0...(10 * Self.mib - 1)
        #expect(DownloadJob.checkPart(status: 206, requested: range, contentRange: "bytes 0-10485759/24944676", fileSize: 10 * Self.mib)
            == .ok(total: 24_944_676))
        // An unsized stream's first range is longer than the whole file.
        #expect(DownloadJob.checkPart(status: 206, requested: range, contentRange: "bytes 0-999/1000", fileSize: 1000) == .ok(total: 1000))
        if case .transient = DownloadJob.checkPart(status: 206, requested: range, contentRange: "bytes 0-10485759/24944676", fileSize: 5) {} else {
            Issue.record("a short body is retried")
        }
        if case .invalid = DownloadJob.checkPart(status: 206, requested: 2000...2999, contentRange: "bytes */1000", fileSize: 0) {} else {
            Issue.record("a range past the end is invalid")
        }
    }

    @Test("checkPart › 200 only for a first range the whole file fits in")
    func check200() {
        #expect(DownloadJob.checkPart(status: 200, requested: 0...9999, contentRange: nil, fileSize: 1234) == .ok(total: 1234))
        if case .invalid = DownloadJob.checkPart(status: 200, requested: 0...9999, contentRange: nil, fileSize: 20000) {} else {
            Issue.record("a whole file bigger than the range is invalid")
        }
        if case .invalid = DownloadJob.checkPart(status: 200, requested: 10000...19999, contentRange: nil, fileSize: 10000) {} else {
            Issue.record("a 200 for a later range is invalid")
        }
    }

    @Test("checkPart › 403/404/410 re-plan, 5xx and 429 retry, others fail")
    func checkErrors() {
        for status in [403, 404, 410] {
            #expect(DownloadJob.checkPart(status: status, requested: 0...9, contentRange: nil, fileSize: 120) == .refused(status: status))
        }
        for status in [429, 500, 503] {
            if case .transient = DownloadJob.checkPart(status: status, requested: 0...9, contentRange: nil, fileSize: 0) {} else {
                Issue.record("HTTP \(status) is retried")
            }
        }
        for status in [0, 301, 416] {
            if case .invalid = DownloadJob.checkPart(status: status, requested: 0...9, contentRange: nil, fileSize: 0) {} else {
                Issue.record("HTTP \(status) fails")
            }
        }
    }

    @Test("expiry › the URL's expire= parameter, or planned + 5 h")
    func expiry() {
        let expire = Self.now.addingTimeInterval(3600)
        #expect(DownloadJob.expiry(ofURL: "https://rr1.googlevideo.com/videoplayback?a=1&expire=\(Int(expire.timeIntervalSince1970))&b=2") == expire)
        #expect(DownloadJob.expiry(ofURL: "https://rr1.googlevideo.com/videoplayback?a=1") == nil)
        #expect(DownloadJob.expiry(ofURL: "https://x/?expire=soon") == nil)
        #expect(Self.job(expire: expire).expiry == expire)
        #expect(Self.job(expire: nil).expiry == Self.now.addingTimeInterval(5 * 3600))
        #expect(Self.job(expire: expire).urlsExpired(now: Self.now.addingTimeInterval(3000)))
        #expect(!Self.job(expire: expire).urlsExpired(now: Self.now))
    }

    @Test("reconcile › assemble, wait, enqueue the lost parts, or re-plan when the URLs expired")
    func reconcile() {
        let job = Self.job()
        let all = Set(job.parts)
        #expect(job.reconcile(done: all, pending: [], now: Self.now) == .assemble)
        #expect(job.reconcile(done: all.subtracting([Self.part(.audio, 1)]), pending: [Self.part(.audio, 1)], now: Self.now) == .wait)
        #expect(job.reconcile(done: all.subtracting([Self.part(.audio, 1)]), pending: [], now: Self.now) == .enqueue([Self.part(.audio, 1)]))
        #expect(job.reconcile(done: [], pending: [], now: Self.now.addingTimeInterval(7 * 3600)) == .replan)
        // Expired URLs with everything on disk still assemble; with everything pending, the 403s re-plan.
        #expect(job.reconcile(done: all, pending: [], now: Self.now.addingTimeInterval(7 * 3600)) == .assemble)
        #expect(job.reconcile(done: [], pending: all, now: Self.now.addingTimeInterval(7 * 3600)) == .wait)
    }

    @Test("isCompatible › same itags and sizes keep the parts; anything else starts over")
    func compatible() {
        let old = Self.job()
        var fresh = Self.job(expire: Self.now.addingTimeInterval(9 * 3600))
        fresh.streams[0].url += "&new=1"
        #expect(old.isCompatible(with: fresh))
        var otherItag = fresh
        otherItag.streams[0].itag = 136
        #expect(!old.isCompatible(with: otherItag))
        #expect(!old.isCompatible(with: Self.job(audio: nil)))
        #expect(!old.isCompatible(with: Self.job(video: 1)))
        #expect(!Self.job(video: nil).isCompatible(with: Self.job(video: nil)), "unsized streams can't be matched")
        #expect(old.replanned(with: fresh).replans == 1)
        #expect(old.replanned(with: fresh).streams == fresh.streams)
    }

    @Test("Codable › round trip; init(choice:) takes both streams")
    func codable() throws {
        let job = Self.job(video: nil)
        let decoded = try JSONDecoder().decode(DownloadJob.self, from: JSONEncoder().encode(job))
        #expect(decoded == job)
        let choice = try VideoDownload.choose(fromPlayerResponse: try Repo.data(VideoDownloadTests.visionFixture), videoId: Self.id)
        let fromChoice = DownloadJob(choice: choice, userAgent: "UA", availableAt: .distantPast, plannedAt: Self.now)
        #expect(fromChoice.streams.map(\.itag) == [137, 140])
        #expect(fromChoice.totalBytes == choice.totalBytes)
    }
}
