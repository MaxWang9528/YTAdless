// WatchHistoryRecorder — owner: Module D (PLAN.md §6.7).
//
// The adapter around `WatchHistory` (YTCore, tested on Linux), which decides what a visit is.
// MediaCoordinator owns it, since AppServices is frozen. It feeds the model every main-frame
// `playback`/`videoMeta` message from the player and every change of `session.request` (a close
// ends the visit). Debug › History (HistoryView) shows, searches and edits the list.
//
// Saved as JSON in Application Support/watch-history.json, written off the main actor after each
// change. Changes are rare: one per new visit, plus one when its title arrives.

import Foundation
import Observation
import os
import YTCore

@MainActor
@Observable
final class WatchHistoryRecorder {
    private(set) var history = WatchHistory()

    @ObservationIgnored private let session: PlayerSession
    @ObservationIgnored private let hub: BridgeEventHub
    @ObservationIgnored private var started = false
    @ObservationIgnored private var subscription: AnyObject?
    @ObservationIgnored private var lastRequestId: String?
    @ObservationIgnored private var saveChain: Task<Void, Never>?

    nonisolated private static let logger = Logger(subsystem: "com.example.YTadless", category: "History")

    init(session: PlayerSession, hub: BridgeEventHub) {
        self.session = session
        self.hub = hub
    }

    /// Called from MediaCoordinator.start(), after AppServices subscribed its reducer, so
    /// `session.playback` already holds each message this sees.
    func start() {
        guard !started else { return }
        started = true
        load()
        lastRequestId = session.request?.id
        subscription = hub.subscribe { [weak self] event in
            self?.handle(event)
        }
        observeRequest()
    }

    // MARK: Editing

    func remove(_ entryId: UUID) {
        history.remove(entryId)
        save()
    }

    func clear() {
        history.clear()
        save()
        AppServices.shared.store.debugLog.native(.info, "History", "cleared")
    }

    // MARK: Recording

    private func handle(_ event: BridgeEventHub.Event) {
        guard event.role == .player, event.isMainFrame else { return }
        switch event.message {
        case .playback, .videoMeta:
            update()
        default:
            break
        }
    }

    private func update() {
        let before = history.entries.first?.id
        guard history.observe(session.playback, requestId: session.request?.id, now: .now) else { return }
        save()
        if let entry = history.entries.first, entry.id != before {
            Self.logger.info("visit \(entry.videoId, privacy: .public)")
        }
    }

    private func observeRequest() {
        withObservationTracking {
            _ = session.request?.id
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let id = self.session.request?.id
                if id != self.lastRequestId {
                    self.lastRequestId = id
                    self.update()
                }
                self.observeRequest()
            }
        }
    }

    // MARK: Persistence

    private static var fileURL: URL? {
        guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return folder.appendingPathComponent("watch-history.json")
    }

    /// Runs inside AppServices.init (via MediaCoordinator.start), so it logs to os.Logger only.
    private func load() {
        guard let url = Self.fileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let entries = try JSONDecoder().decode([WatchHistory.Entry].self, from: Data(contentsOf: url))
            history = WatchHistory(entries: entries)
        } catch {
            Self.logger.error("history unreadable; starting empty: \(String(describing: error), privacy: .public)")
        }
    }

    private func save() {
        guard let url = Self.fileURL else { return }
        let data: Data
        do {
            data = try JSONEncoder().encode(history.entries)
        } catch {
            Self.logger.error("encode: \(String(describing: error), privacy: .public)")
            return
        }
        // In order, off the main actor.
        let previous = saveChain
        saveChain = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                Self.logger.error("save: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
