// Watch history (PLAN.md §6.7). Owner: Module D.

import Foundation
import Testing
@testable import YTCore

@Suite("Playback › watch history")
struct WatchHistoryTests {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let a = "aaaaaaaaaaa"
    let b = "bbbbbbbbbbb"

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func state(_ status: PlaybackStatus, _ id: String?, meta: String? = nil, title: String = "Title") -> PlaybackState {
        PlaybackState(meta: meta.map { VideoMeta(videoId: $0, title: title, author: "Channel", lengthSeconds: 212,
                                                 thumbnailURL: "https://i.ytimg.com/vi/\($0)/hq.jpg") },
                      snapshot: PlaybackSnapshot(status: status, videoId: id))
    }

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: Recording

    @Test("a visit starts when the video plays, not when it loads")
    func startsOnPlaying() {
        var h = WatchHistory()
        let changed1 = h.observe(state(.loading, a), requestId: a, now: t0)
        #expect(!changed1)
        #expect(h.isEmpty)
        let changed2 = h.observe(state(.playing, a), requestId: a, now: at(2))
        #expect(changed2)
        #expect(h.entries.map(\.videoId) == [a])
        #expect(h.entries.first?.watchedAt == at(2))
    }

    @Test("repeated playback messages, pauses and resumes are the same visit")
    func sameVisit() {
        var h = WatchHistory()
        h.observe(state(.playing, a), requestId: a, now: t0)
        let changed3 = h.observe(state(.playing, a), requestId: a, now: at(1))
        #expect(!changed3)
        h.observe(state(.paused, a), requestId: a, now: at(60))
        h.observe(state(.playing, a), requestId: a, now: at(600))
        #expect(h.entries.count == 1)
        #expect(h.entries.first?.watchedAt == t0, "the time the visit started")
    }

    @Test("metadata fills the visit in, before or after playback starts")
    func metadata() {
        var before = WatchHistory()
        before.observe(state(.loading, a, meta: a), requestId: a, now: t0)
        before.observe(state(.playing, a, meta: a), requestId: a, now: at(1))
        var after = WatchHistory()
        after.observe(state(.playing, a), requestId: a, now: t0)
        #expect(after.entries.first?.displayTitle == a, "the id until the title arrives")
        let changed4 = after.observe(state(.playing, a, meta: a), requestId: a, now: at(1))
        #expect(changed4)
        for h in [before, after] {
            let e = h.entries.first
            #expect(e?.title == "Title")
            #expect(e?.author == "Channel")
            #expect(e?.lengthSeconds == 212)
            #expect(e?.thumbnail == URL(string: "https://i.ytimg.com/vi/\(a)/hq.jpg"))
        }
    }

    @Test("metadata for another video doesn't touch the visit")
    func otherMeta() {
        var h = WatchHistory()
        h.observe(state(.playing, a), requestId: a, now: t0)
        let changed5 = h.observe(state(.playing, a, meta: b, title: "Other"), requestId: a, now: at(1))
        #expect(!changed5)
        #expect(h.entries.first?.title == nil)
    }

    @Test("mweb autoplaying the next video is a new visit")
    func autoplay() {
        var h = WatchHistory()
        h.observe(state(.playing, a), requestId: a, now: t0)
        h.observe(state(.ended, a), requestId: a, now: at(200))
        h.observe(state(.playing, b), requestId: a, now: at(205))
        #expect(h.entries.map(\.videoId) == [b, a], "newest first")
    }

    @Test("opening the same video again after another, or after closing, is a new visit")
    func revisit() {
        var h = WatchHistory()
        h.observe(state(.playing, a), requestId: a, now: t0)
        h.observe(state(.playing, b), requestId: b, now: at(100))
        h.observe(state(.playing, a), requestId: a, now: at(200))
        #expect(h.entries.map(\.videoId) == [a, b, a])
        h.observe(PlaybackState(), requestId: nil, now: at(300))
        h.observe(state(.playing, a), requestId: a, now: at(400))
        #expect(h.entries.count == 4)
    }

    @Test("a missing snapshot id falls back to the metadata's, then the request's")
    func missingId() {
        var h = WatchHistory()
        h.observe(state(.playing, nil), requestId: a, now: t0)
        #expect(h.entries.first?.videoId == a)
        var m = WatchHistory()
        m.observe(state(.playing, nil, meta: b), requestId: a, now: t0)
        #expect(m.entries.first?.videoId == b)
    }

    @Test("only the newest maxEntries are kept")
    func cap() {
        let old = (0..<WatchHistory.maxEntries).map {
            WatchHistory.Entry(videoId: "old\($0)", watchedAt: t0.addingTimeInterval(TimeInterval(-$0 - 1)))
        }
        var h = WatchHistory(entries: old)
        h.observe(state(.playing, a), requestId: a, now: t0)
        #expect(h.entries.count == WatchHistory.maxEntries)
        #expect(h.entries.first?.videoId == a)
        #expect(!h.entries.contains { $0.videoId == "old\(WatchHistory.maxEntries - 1)" })
    }

    // MARK: Editing and reading

    @Test("remove and clear; the playing visit isn't re-added until it is visited again")
    func editing() {
        var h = WatchHistory()
        h.observe(state(.playing, a), requestId: a, now: t0)
        h.observe(state(.playing, b), requestId: b, now: at(10))
        let newest = h.entries[0].id
        h.remove(newest)
        #expect(h.entries.map(\.videoId) == [a])
        let changed6 = h.observe(state(.playing, b, meta: b), requestId: b, now: at(20))
        #expect(!changed6)
        h.clear()
        #expect(h.isEmpty)
        h.observe(state(.playing, a), requestId: a, now: at(30))
        #expect(h.entries.map(\.videoId) == [a], "the next visit is recorded")
    }

    @Test("search matches title, channel or id, ignoring case and accents")
    func search() {
        let h = WatchHistory(entries: [
            .init(videoId: a, watchedAt: at(2), title: "Crème brûlée at home", author: "Chef"),
            .init(videoId: b, watchedAt: at(1), title: "Rust in 100 seconds", author: "Fireship"),
        ])
        #expect(h.matching("").count == 2)
        #expect(h.matching("  creme ").map(\.videoId) == [a])
        #expect(h.matching("FIRESHIP").map(\.videoId) == [b])
        #expect(h.matching("bbbb").map(\.videoId) == [b])
        #expect(h.matching("nothing").isEmpty)
    }

    @Test("days: grouped by calendar day, newest day first, order kept inside a day")
    func days() {
        let day = 86_400.0
        let midnight = utc.startOfDay(for: t0)
        let entries = [
            WatchHistory.Entry(videoId: "c", watchedAt: midnight.addingTimeInterval(day + 60)),
            WatchHistory.Entry(videoId: "b", watchedAt: midnight.addingTimeInterval(day - 60)),
            WatchHistory.Entry(videoId: "a", watchedAt: midnight.addingTimeInterval(60)),
        ]
        let days = WatchHistory.days(WatchHistory(entries: entries).entries, calendar: utc)
        #expect(days.map(\.start) == [midnight.addingTimeInterval(day), midnight])
        #expect(days.map { $0.entries.map(\.videoId) } == [["c"], ["b", "a"]])
    }

    @Test("entries round-trip through JSON; init sorts newest first")
    func persistence() throws {
        let h = WatchHistory(entries: [
            .init(videoId: a, watchedAt: at(1)),
            .init(videoId: b, watchedAt: at(5), title: "B", author: "C", lengthSeconds: 9, thumbnailURL: "https://x/y.jpg"),
        ])
        #expect(h.entries.map(\.videoId) == [b, a])
        let data = try JSONEncoder().encode(h.entries)
        #expect(WatchHistory(entries: try JSONDecoder().decode([WatchHistory.Entry].self, from: data)) == h)
    }
}
