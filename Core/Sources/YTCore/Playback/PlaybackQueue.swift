// Play queue (PLAN.md §6.6). Owner: Module D.
//
// The pure state behind QueueController (Sources/YTadless/Media): an ordered list of videos the
// user picked to play after the current one. Videos are added from a link's long-press menu
// ("Play next" / "Add to queue") or the queue menu's "Add copied link". When the video the player
// loaded ends, the first entry is opened (a full load, D15), which replaces whatever mweb's own
// autoplay started.
//
// - One entry per video id; adding a queued video again moves it (Play next) or leaves it (Add).
// - The video the player has loaded is never queued (WebViewStore.open would only expand it).
// - Each `ended` advances once (`advancedFrom`), however many `playback` messages repeat it;
//   playing that video again (replay) re-arms it.
// - The sleep timer wins: while it is armed for the end of the video, or holding the next video
//   after pausing (SleepTimer.holdsNextVideo), the queue does not advance.
// - `Stored` is the Codable form kept in UserDefaults; entries re-classify their URL on load.

import Foundation

public struct PlaybackQueue: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public var request: VideoRequest
        /// Filled in later (oEmbed), so the menu shows the id until then.
        public var title: String?
        public var author: String?

        public var id: String { request.id }

        public init(request: VideoRequest, title: String? = nil, author: String? = nil) {
            self.request = request
            self.title = title
            self.author = author
        }

        /// The menu's label: the title, else the id.
        public var displayTitle: String { title?.isEmpty == false ? title! : request.id }
    }

    public enum Position: Equatable, Sendable {
        /// First in line ("Play next").
        case next
        /// Last in line ("Add to queue").
        case end
    }

    public enum AddResult: Equatable, Sendable {
        case added
        case moved
        /// Already queued at the end (`.end`), or the video the player has loaded.
        case unchanged
    }

    public private(set) var entries: [Entry] = []
    /// The request id that last advanced on `ended`; another `ended` for it is ignored.
    private(set) var advancedFrom: String?

    public init(entries: [Entry] = []) {
        var seen = Set<String>()
        self.entries = entries.filter { seen.insert($0.id).inserted }
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// Adds `request`. `currentId` is the id the player has loaded (never queued).
    @discardableResult
    public mutating func add(_ request: VideoRequest, at position: Position, currentId: String?,
                             title: String? = nil, author: String? = nil) -> AddResult {
        if request.id == currentId { return .unchanged }
        if let index = entries.firstIndex(where: { $0.id == request.id }) {
            if title != nil { entries[index].title = title }
            if author != nil { entries[index].author = author }
            guard position == .next, index != 0 else { return .unchanged }
            let entry = entries.remove(at: index)
            entries.insert(entry, at: 0)
            return .moved
        }
        let entry = Entry(request: request, title: title, author: author)
        switch position {
        case .next: entries.insert(entry, at: 0)
        case .end: entries.append(entry)
        }
        return .added
    }

    /// Removes the entry for `videoId`, if queued.
    public mutating func remove(_ videoId: String) {
        entries.removeAll { $0.id == videoId }
    }

    /// Moves entries the way SwiftUI's `onMove` reports it.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().filter { entries.indices.contains($0) }.map { entries[$0] }
        guard !moving.isEmpty else { return }
        let before = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where entries.indices.contains(index) {
            entries.remove(at: index)
        }
        let target = min(max(0, destination - before), entries.count)
        entries.insert(contentsOf: moving, at: target)
    }

    public mutating func clear() {
        entries.removeAll()
    }

    /// Sets the title and author of a queued video (from oEmbed).
    public mutating func setDetails(_ videoId: String, title: String?, author: String?) {
        guard let index = entries.firstIndex(where: { $0.id == videoId }) else { return }
        if let title { entries[index].title = title }
        if let author { entries[index].author = author }
    }

    /// Takes `videoId` out of the queue to play it now (the menu's tap). Nil if not queued.
    public mutating func take(_ videoId: String) -> VideoRequest? {
        guard let index = entries.firstIndex(where: { $0.id == videoId }) else { return nil }
        return entries.remove(at: index).request
    }

    /// The player loaded `videoId` (a new request, or nil when closed). A queued copy of it is
    /// dropped, since it is playing now.
    public mutating func requestChanged(to videoId: String?) {
        if let videoId { remove(videoId) }
    }

    /// Decides whether to open the next video. Returns it (and removes it) when the video in
    /// the player has just ended, a video is loaded (`currentRequestId`), the queue has one, and
    /// the sleep timer isn't holding playback. The ended video is `snapshot.videoId`, else the
    /// request's: mweb's autoplay can move to another video without a new request.
    public mutating func nextOnEnded(snapshot: PlaybackSnapshot, currentRequestId: String?,
                                     sleepTimerHolds: Bool) -> VideoRequest? {
        guard let currentRequestId else { return nil }
        let videoId = snapshot.videoId ?? currentRequestId
        switch snapshot.status {
        case .playing, .buffering:
            // Watching it again (replay) may advance again when it ends.
            if advancedFrom == videoId { advancedFrom = nil }
            return nil
        case .ended:
            break
        default:
            return nil
        }
        guard advancedFrom != videoId else { return nil }
        advancedFrom = videoId
        // The timer paused this ending on purpose; the queue waits for the next one.
        guard !sleepTimerHolds else { return nil }
        remove(videoId)
        guard !entries.isEmpty else { return nil }
        return entries.removeFirst().request
    }

    // MARK: Persistence

    /// The Codable form kept between launches.
    public struct Stored: Codable, Equatable, Sendable {
        public var url: String
        public var title: String?
        public var author: String?

        public init(url: String, title: String?, author: String?) {
            self.url = url
            self.title = title
            self.author = author
        }
    }

    public var stored: [Stored] {
        entries.map { Stored(url: $0.request.watchURL.absoluteString, title: $0.title, author: $0.author) }
    }

    /// Rebuilds a queue from `stored`, dropping anything that is no longer a video link.
    public init(stored: [Stored]) {
        let entries = stored.compactMap { item -> Entry? in
            guard let url = URL(string: item.url), case .video(let request) = Router.classify(url) else { return nil }
            return Entry(request: request, title: item.title, author: item.author)
        }
        self.init(entries: entries)
    }
}

extension SleepTimer {
    /// True while the timer would pause the next video: armed for the end of the video, or
    /// just paused at an end and guarding against autoplay. The play queue doesn't advance then.
    public func holdsNextVideo(now: Date) -> Bool {
        if case .endOfVideo = mode { return true }
        if let autoplayGuard, now < autoplayGuard.until { return true }
        return false
    }
}
