// QueueController — owner: Module D (PLAN.md §6.6).
//
// The adapter around `PlaybackQueue` (YTCore, tested on Linux). MediaCoordinator owns it, since
// AppServices is frozen. Videos come in from:
// - a link's long-press menu in any webview ("Play next" / "Add to queue"; WebNavigationDelegate),
// - the queue sheet's "Add copied link" (PastedLink, like the top bar's Paste).
// With no video loaded, adding one just opens it. Titles and channels come from YouTube's oEmbed
// endpoint (anonymous, ephemeral session), so the sheet shows the id only until that answers.
//
// Advancing: on every main-frame `playback` message from the player, `nextOnEnded` decides; the
// next video opens with a full load (WebViewStore.open, D15), which replaces mweb's own autoplay.
// The sleep timer wins (SleepTimer.holdsNextVideo). The advance holds a background task until
// the new video plays (or `advanceKeepAlive` runs out), so a locked phone isn't suspended between
// the end of one video and the start of the next.
//
// The queue survives relaunch (UserDefaults "ytadless.queue", PlaybackQueue.Stored).

import Foundation
import Observation
import os
import UIKit
import YTCore

@MainActor
@Observable
final class QueueController {
    private(set) var queue = PlaybackQueue()

    @ObservationIgnored private let session: PlayerSession
    @ObservationIgnored private let player: any PlayerControlling
    @ObservationIgnored private let hub: BridgeEventHub
    @ObservationIgnored private let sleepTimer: SleepTimerController
    @ObservationIgnored private var started = false
    @ObservationIgnored private var subscription: AnyObject?
    @ObservationIgnored private var lastRequestId: String?
    @ObservationIgnored private var advanceTask: BackgroundTask?
    @ObservationIgnored private var advanceTimeout: Task<Void, Never>?
    @ObservationIgnored private var detailFetches: Set<String> = []

    static let defaultsKey = "ytadless.queue"
    /// How long an advance keeps the app awake waiting for the next video to play.
    static let advanceKeepAlive: Duration = .seconds(25)

    private static let logger = Logger(subsystem: "com.example.YTadless", category: "Queue")
    private static let oEmbedSession = URLSession(configuration: .ephemeral)

    init(session: PlayerSession, player: any PlayerControlling, hub: BridgeEventHub, sleepTimer: SleepTimerController) {
        self.session = session
        self.player = player
        self.hub = hub
        self.sleepTimer = sleepTimer
    }

    /// Called from MediaCoordinator.start(), after the sleep timer started (so on `ended` the
    /// timer has already decided by the time this looks).
    func start() {
        guard !started else { return }
        started = true
        load()
        lastRequestId = session.request?.id
        subscription = hub.subscribe { [weak self] event in
            self?.handle(event)
        }
        observeRequest()
        for entry in queue.entries where entry.title == nil { fetchDetails(entry.id) }
    }

    // MARK: Adding and editing

    /// "Play next" / "Add to queue". With nothing loaded, opens the video instead.
    func add(_ request: VideoRequest, at position: PlaybackQueue.Position) {
        guard session.request != nil else {
            log(.info, "nothing playing; opening \(request.id)")
            player.open(request)
            return
        }
        let result = queue.add(request, at: position, currentId: session.request?.id)
        log(.info, "\(position == .next ? "play next" : "add") \(request.id): \(result) (\(queue.count) queued)")
        switch result {
        case .added, .moved:
            PasteLink.shared.show(position == .next ? "Playing next" : "Added to queue")
            save()
            fetchDetails(request.id)
        case .unchanged:
            PasteLink.shared.show(request.id == session.request?.id ? "That video is playing" : "Already in the queue")
        }
    }

    /// The sheet's "Add copied link": the clipboard's YouTube video link, added at the end.
    func addFromClipboard() {
        let board = UIPasteboard.general
        let text = [board.url?.absoluteString, board.string].compactMap(\.self).joined(separator: "\n")
        guard !text.isEmpty, case .openInPlayer(let request)? = PastedLink.decision(for: text) else {
            PasteLink.shared.show("No YouTube video link on the clipboard")
            return
        }
        add(request, at: .end)
    }

    /// A tap on a queued video: play it now.
    func play(_ videoId: String) {
        guard let request = queue.take(videoId) else { return }
        save()
        log(.info, "play \(videoId) from the queue")
        player.open(request)
    }

    func remove(_ videoId: String) {
        queue.remove(videoId)
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        queue.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func clear() {
        queue.clear()
        save()
        log(.info, "cleared")
    }

    // MARK: Advancing

    private func handle(_ event: BridgeEventHub.Event) {
        guard event.role == .player, event.isMainFrame, case .playback = event.message else { return }
        // AppServices subscribed first, so session.playback already holds this message.
        let snapshot = session.playback.snapshot
        if snapshot.status == .playing, advanceTask != nil, snapshot.videoId == session.request?.id {
            endAdvanceKeepAlive()
        }
        guard let next = queue.nextOnEnded(snapshot: snapshot, currentRequestId: session.request?.id,
                                           sleepTimerHolds: sleepTimer.timer.holdsNextVideo(now: .now)) else {
            if snapshot.status == .ended, sleepTimer.timer.holdsNextVideo(now: .now), !queue.isEmpty {
                log(.info, "video ended; the sleep timer holds the queue")
            }
            return
        }
        save()
        log(.info, "video ended; opening \(next.id) (\(queue.count) left)")
        beginAdvanceKeepAlive()
        player.open(next)
    }

    private func beginAdvanceKeepAlive() {
        endAdvanceKeepAlive()
        advanceTask = BackgroundTask(name: "ytadless.queue.advance")
        advanceTimeout = Task { [weak self] in
            try? await Task.sleep(for: Self.advanceKeepAlive)
            guard !Task.isCancelled else { return }
            self?.endAdvanceKeepAlive()
        }
    }

    private func endAdvanceKeepAlive() {
        advanceTimeout?.cancel()
        advanceTimeout = nil
        advanceTask?.end()
        advanceTask = nil
    }

    // MARK: Request (a video opened)

    private func observeRequest() {
        withObservationTracking {
            _ = session.request?.id
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let id = self.session.request?.id
                if id != self.lastRequestId {
                    self.lastRequestId = id
                    let before = self.queue.count
                    self.queue.requestChanged(to: id)
                    if self.queue.count != before { self.save() }
                }
                self.observeRequest()
            }
        }
    }

    // MARK: Titles (oEmbed)

    private struct OEmbed: Decodable {
        let title: String?
        let author_name: String?
    }

    private func fetchDetails(_ videoId: String) {
        guard !detailFetches.contains(videoId),
              var components = URLComponents(string: "https://www.youtube.com/oembed") else { return }
        components.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)"),
            URLQueryItem(name: "format", value: "json"),
        ]
        guard let url = components.url else { return }
        detailFetches.insert(videoId)
        Task { [weak self] in
            defer { self?.detailFetches.remove(videoId) }
            do {
                let (data, response) = try await Self.oEmbedSession.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
                let details = try JSONDecoder().decode(OEmbed.self, from: data)
                guard let self else { return }
                self.queue.setDetails(videoId, title: details.title, author: details.author_name)
                self.save()
            } catch {
                Self.logger.debug("oEmbed \(videoId, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey) else { return }
        do {
            queue = PlaybackQueue(stored: try JSONDecoder().decode([PlaybackQueue.Stored].self, from: data))
        } catch {
            // Not `log`: this runs inside AppServices.init, before AppServices.shared exists.
            Self.logger.error("saved queue unreadable; starting empty: \(String(describing: error), privacy: .public)")
        }
    }

    private func save() {
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(queue.stored), forKey: Self.defaultsKey)
        } catch {
            Self.logger.error("save: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Logging

    private func log(_ level: LogLevel, _ message: String) {
        Self.logger.info("\(message, privacy: .public)")
        // Never reached during AppServices.init (only from taps, events and tasks).
        AppServices.shared.store.debugLog.native(level, "Queue", message)
    }
}
