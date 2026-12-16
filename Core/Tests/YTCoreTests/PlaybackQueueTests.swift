// Play queue (PLAN.md §6.6). Owner: Module D.

import Foundation
import Testing
@testable import YTCore

@Suite("Playback › queue")
struct PlaybackQueueTests {
    func req(_ id: String) -> VideoRequest {
        guard case .video(let request) = Router.classify(URL(string: "https://m.youtube.com/watch?v=\(id)")!) else {
            preconditionFailure("not a video URL: \(id)")
        }
        return request
    }

    func ids(_ queue: PlaybackQueue) -> [String] { queue.entries.map(\.id) }

    func snap(_ status: PlaybackStatus, _ id: String? = "cur00000000") -> PlaybackSnapshot {
        PlaybackSnapshot(status: status, position: 100, duration: 100, videoId: id)
    }

    let cur = "cur00000000"
    let a = "aaaaaaaaaaa"
    let b = "bbbbbbbbbbb"
    let c = "ccccccccccc"

    // MARK: Adding

    @Test("add: end appends, next goes first")
    func addPositions() {
        var q = PlaybackQueue()
        #expect(q.add(req(a), at: .end, currentId: cur) == .added)
        #expect(q.add(req(b), at: .end, currentId: cur) == .added)
        #expect(q.add(req(c), at: .next, currentId: cur) == .added)
        #expect(ids(q) == [c, a, b])
    }

    @Test("add: a queued video is moved by Play next and left alone by Add to queue")
    func addDuplicate() {
        var q = PlaybackQueue(entries: [.init(request: req(a)), .init(request: req(b))])
        #expect(q.add(req(b), at: .end, currentId: cur) == .unchanged)
        #expect(ids(q) == [a, b])
        #expect(q.add(req(b), at: .next, currentId: cur) == .moved)
        #expect(ids(q) == [b, a])
        #expect(q.add(req(b), at: .next, currentId: cur) == .unchanged, "already first")
    }

    @Test("add: the loaded video is never queued")
    func addCurrent() {
        var q = PlaybackQueue()
        #expect(q.add(req(cur), at: .end, currentId: cur) == .unchanged)
        #expect(q.isEmpty)
    }

    @Test("init: drops duplicate ids, keeping the first")
    func initDedupes() {
        let q = PlaybackQueue(entries: [.init(request: req(a), title: "1"), .init(request: req(a), title: "2")])
        #expect(q.count == 1)
        #expect(q.entries.first?.title == "1")
    }

    // MARK: Editing

    @Test("move: follows SwiftUI onMove offsets")
    func move() {
        var q = PlaybackQueue(entries: [a, b, c].map { .init(request: req($0)) })
        q.move(fromOffsets: [0], toOffset: 3)
        #expect(ids(q) == [b, c, a])
        q.move(fromOffsets: [2], toOffset: 0)
        #expect(ids(q) == [a, b, c])
        q.move(fromOffsets: [0, 1], toOffset: 3)
        #expect(ids(q) == [c, a, b])
    }

    @Test("remove, take, clear and details")
    func editing() {
        var q = PlaybackQueue(entries: [a, b, c].map { .init(request: req($0)) })
        q.remove(b)
        #expect(ids(q) == [a, c])
        #expect(q.take(c)?.id == c)
        #expect(q.take(c) == nil)
        q.setDetails(a, title: "Title", author: "Channel")
        #expect(q.entries.first?.displayTitle == "Title")
        #expect(q.entries.first?.author == "Channel")
        q.clear()
        #expect(q.isEmpty)
    }

    @Test("displayTitle: the id until a title arrives")
    func displayTitle() {
        #expect(PlaybackQueue.Entry(request: req(a)).displayTitle == a)
        #expect(PlaybackQueue.Entry(request: req(a), title: "").displayTitle == a)
    }

    @Test("requestChanged: opening a queued video takes it out of the queue")
    func requestChanged() {
        var q = PlaybackQueue(entries: [a, b].map { .init(request: req($0)) })
        q.requestChanged(to: a)
        #expect(ids(q) == [b])
        q.requestChanged(to: nil)
        #expect(ids(q) == [b], "closing the player keeps the queue")
    }

    // MARK: Advancing

    @Test("ended: opens the first entry, once per ending")
    func advance() {
        var q = PlaybackQueue(entries: [a, b].map { .init(request: req($0)) })
        #expect(q.nextOnEnded(snapshot: snap(.playing), currentRequestId: cur, sleepTimerHolds: false) == nil)
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false)?.id == a)
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false) == nil,
                "a repeated ended message doesn't skip another")
        #expect(ids(q) == [b])
    }

    @Test("ended: a replay of the same video advances again")
    func replay() {
        var q = PlaybackQueue(entries: [a, b].map { .init(request: req($0)) })
        _ = q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false)
        _ = q.nextOnEnded(snapshot: snap(.playing), currentRequestId: cur, sleepTimerHolds: false)
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false)?.id == b)
    }

    @Test("ended: nothing loaded, other statuses or an empty queue do nothing")
    func noAdvance() {
        var q = PlaybackQueue(entries: [.init(request: req(a))])
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: nil, sleepTimerHolds: false) == nil)
        for status in [PlaybackStatus.idle, .loading, .paused] {
            #expect(q.nextOnEnded(snapshot: snap(status), currentRequestId: cur, sleepTimerHolds: false) == nil)
        }
        var empty = PlaybackQueue()
        #expect(empty.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false) == nil)
    }

    @Test("ended: a video mweb autoplayed advances too, keyed by its own id")
    func autoplayedVideoEnds() {
        var q = PlaybackQueue(entries: [b, a].map { .init(request: req($0)) })
        // The request is `cur`, but mweb's autoplay moved on to `b` (which was also queued).
        #expect(q.nextOnEnded(snapshot: snap(.ended, b), currentRequestId: cur, sleepTimerHolds: false)?.id == a,
                "the video that just ended is dropped, not opened again")
    }

    @Test("ended: a missing snapshot id counts as the loaded video")
    func missingId() {
        var q = PlaybackQueue(entries: [.init(request: req(a))])
        #expect(q.nextOnEnded(snapshot: snap(.ended, nil), currentRequestId: cur, sleepTimerHolds: false)?.id == a)
    }

    // MARK: Sleep timer

    @Test("sleep timer: holding playback stops the advance for that ending")
    func sleepTimerHolds() {
        var q = PlaybackQueue(entries: [.init(request: req(a))])
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: true) == nil)
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur, sleepTimerHolds: false) == nil,
                "the same ending doesn't advance once the hold is gone")
        #expect(ids(q) == [a])
    }

    @Test("sleep timer: holdsNextVideo while armed for end of video and during the autoplay guard")
    func holdsNextVideo() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let playing = PlaybackState(snapshot: snap(.playing))
        var timer = SleepTimer()
        #expect(!timer.holdsNextVideo(now: t0))

        timer.arm(.minutes(15), now: t0, playback: playing)
        #expect(!timer.holdsNextVideo(now: t0), "a running duration doesn't hold the queue")

        timer.arm(.endOfVideo, now: t0, playback: playing)
        #expect(timer.holdsNextVideo(now: t0))

        let action = timer.evaluate(now: t0, snapshot: snap(.ended))
        #expect(action != .none)
        #expect(!timer.isArmed)
        #expect(timer.holdsNextVideo(now: t0.addingTimeInterval(1)), "guarding against autoplay")
        #expect(!timer.holdsNextVideo(now: t0.addingTimeInterval(SleepTimer.autoplayGuardSeconds + 1)))
    }

    @Test("sleep timer: the queue doesn't advance after the timer paused at the end")
    func sleepTimerThenQueue() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var timer = SleepTimer()
        timer.arm(.endOfVideo, now: t0, playback: PlaybackState(snapshot: snap(.playing)))
        var q = PlaybackQueue(entries: [.init(request: req(a))])
        // SleepTimerController sees `ended` first (it subscribes first), then QueueController.
        _ = timer.evaluate(now: t0, snapshot: snap(.ended))
        #expect(q.nextOnEnded(snapshot: snap(.ended), currentRequestId: cur,
                              sleepTimerHolds: timer.holdsNextVideo(now: t0)) == nil)
    }

    // MARK: Persistence

    @Test("stored: round-trips through JSON and drops links that are not videos")
    func persistence() throws {
        var q = PlaybackQueue()
        q.add(req(a), at: .end, currentId: nil, title: "A", author: "Chan")
        q.add(req(b), at: .end, currentId: nil)
        let data = try JSONEncoder().encode(q.stored + [.init(url: "https://m.youtube.com/feed/library", title: nil, author: nil)])
        let restored = PlaybackQueue(stored: try JSONDecoder().decode([PlaybackQueue.Stored].self, from: data))
        #expect(restored == q)
    }
}
