// Watch history (PLAN.md §6.7). Owner: Module D.
//
// The pure state behind WatchHistoryRecorder (Sources/YTadless/Media) and Debug › History: a
// browser-style list of the videos played in this app, newest first, each with when it started.
//
// - A visit is recorded when a video starts playing (`playing`/`buffering` with a known id).
//   Repeated `playback` messages, pauses and resumes of that video belong to the same visit.
//   Another video playing (a new request, or mweb's autoplay) starts a new visit, and so does
//   opening the same video again later, like a page in a browser.
// - Title, channel, length and thumbnail come from `videoMeta`, which can arrive before or
//   after playback starts; whichever comes second fills the visit in.
// - At most `maxEntries` visits are kept (the oldest go first). The list is Codable for the
//   recorder's JSON file.

import Foundation

public struct WatchHistory: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var videoId: String
        public var watchedAt: Date
        public var title: String?
        public var author: String?
        public var lengthSeconds: Double?
        public var thumbnailURL: String?

        public init(id: UUID = UUID(), videoId: String, watchedAt: Date, title: String? = nil,
                    author: String? = nil, lengthSeconds: Double? = nil, thumbnailURL: String? = nil) {
            self.id = id
            self.videoId = videoId
            self.watchedAt = watchedAt
            self.title = title
            self.author = author
            self.lengthSeconds = lengthSeconds
            self.thumbnailURL = thumbnailURL
        }

        /// The title, else the video id.
        public var displayTitle: String { title?.isEmpty == false ? title! : videoId }

        /// The page's thumbnail, else YouTube's standard one for the id.
        public var thumbnail: URL? {
            URL(string: thumbnailURL ?? "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg")
        }

        /// Where tapping the entry goes.
        public var watchURL: URL { URL(string: "https://m.youtube.com/watch?v=\(videoId)")! }
    }

    /// One calendar day of visits, newest first.
    public struct Day: Equatable, Sendable, Identifiable {
        /// Midnight at the start of the day, in the calendar used to group.
        public var start: Date
        public var entries: [Entry]
        public var id: Date { start }
    }

    public static let maxEntries = 2000

    /// Newest first.
    public private(set) var entries: [Entry]
    /// The visit that is open now: its video id and request. Not saved: after a relaunch,
    /// playing again is a new visit.
    private(set) var current: (videoId: String, requestId: String?, entryId: UUID)?

    public init(entries: [Entry] = []) {
        self.entries = Array(entries.sorted { $0.watchedAt > $1.watchedAt }.prefix(Self.maxEntries))
    }

    public static func == (lhs: WatchHistory, rhs: WatchHistory) -> Bool {
        lhs.entries == rhs.entries && lhs.current?.videoId == rhs.current?.videoId
            && lhs.current?.requestId == rhs.current?.requestId && lhs.current?.entryId == rhs.current?.entryId
    }

    public var isEmpty: Bool { entries.isEmpty }

    // MARK: Recording

    /// Feeds the player's state after every `playback` or `videoMeta` message. Returns true when
    /// the list changed (so the caller saves it).
    @discardableResult
    public mutating func observe(_ playback: PlaybackState, requestId: String?, now: Date) -> Bool {
        guard let requestId else {
            // Player closed: the next play is a new visit.
            current = nil
            return false
        }
        var changed = false
        let snapshot = playback.snapshot
        let playingId = snapshot.videoId ?? (playback.meta?.videoId ?? requestId)
        let started = snapshot.status == .playing || snapshot.status == .buffering
        if started, current?.videoId != playingId || current?.requestId != requestId {
            let entry = Entry(videoId: playingId, watchedAt: now)
            entries.insert(entry, at: 0)
            if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
            current = (playingId, requestId, entry.id)
            changed = true
        }
        if let meta = playback.meta, let current, meta.videoId == current.videoId,
           let index = entries.firstIndex(where: { $0.id == current.entryId }) {
            var entry = entries[index]
            entry.title = meta.title.isEmpty ? entry.title : meta.title
            entry.author = meta.author.isEmpty ? entry.author : meta.author
            entry.lengthSeconds = meta.lengthSeconds ?? entry.lengthSeconds
            entry.thumbnailURL = meta.thumbnailURL ?? entry.thumbnailURL
            if entry != entries[index] {
                entries[index] = entry
                changed = true
            }
        }
        return changed
    }

    // MARK: Editing

    /// Like a browser, removing the visit that is playing doesn't bring it back while it keeps
    /// playing; the next visit to it is recorded again.
    public mutating func remove(_ entryId: UUID) {
        entries.removeAll { $0.id == entryId }
    }

    public mutating func clear() {
        entries.removeAll()
    }

    // MARK: Reading

    /// Visits whose title, channel or video id contains `query` (case and diacritics ignored);
    /// all of them for an empty query.
    public func matching(_ query: String) -> [Entry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.title, entry.author, entry.videoId].contains { field in
                field?.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    /// `entries` grouped by calendar day, newest day first; the order inside a day is kept.
    public static func days(_ entries: [Entry], calendar: Calendar) -> [Day] {
        var days: [Day] = []
        for entry in entries {
            let start = calendar.startOfDay(for: entry.watchedAt)
            if let last = days.indices.last, days[last].start == start {
                days[last].entries.append(entry)
            } else if let index = days.firstIndex(where: { $0.start == start }) {
                days[index].entries.append(entry)
            } else {
                days.append(Day(start: start, entries: [entry]))
            }
        }
        return days.sorted { $0.start > $1.start }
    }
}
