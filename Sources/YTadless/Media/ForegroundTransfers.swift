// ForegroundTransfers — owner: Module D (PLAN.md §6.8 downloads; in-app fallback 2026-12-15).
//
// Downloads ranges inside the app's own process, for a video whose googlevideo links the
// background session (BackgroundTransfers) gets refused (HTTP 403) while the same links work from
// the app. Seen on device 2026-12-15: every background range of every video answered 403 within
// milliseconds, through 4 fresh /player answers each, while the previous in-app downloader worked.
// DownloadController checks a refused link from here (`probe`) before it asks /player again.
//
// Same contract as BackgroundTransfers: ranges are files in downloads-parts/<id>/ (filed by
// BackgroundTransfers.file) and outcomes go to the same BackgroundTransferListener, with negative
// task identifiers so they never collide with the session's. At most CONFIG.concurrent ranges run.
// In the background a UIKit background task keeps them going for the time iOS allows; a range cut
// off by suspension goes back to the front of the queue (not counted as a failure) and the queue
// waits until the app is active again. Nothing here survives the process: after a relaunch the
// background session is tried again, and refused again, and the video comes back here.

import Foundation
import UIKit
import YTCore

@MainActor
final class ForegroundTransfers {
    private enum CONFIG {
        /// Ranges at once (googlevideo throttles many parallel connections).
        static let concurrent = 4
        /// The probe asks for this many bytes from the start of the stream.
        static let probeBytes: Int64 = 1024
    }

    weak var listener: BackgroundTransferListener?

    private struct Entry {
        let identifier: Int
        let tag: DownloadJob.TaskTag
        let request: URLRequest
        var notBefore: Date?
    }

    private let session: URLSession
    private var pending: [Entry] = []
    private var running: [Int: (entry: Entry, task: Task<Void, Never>)] = [:]
    private var nextIdentifier = -1
    /// A range was cut off in the background: start nothing until the app is active.
    private var holdUntilActive = false
    /// Counts entries into the background, to tell a range cut off by suspension from a failure.
    private var backgroundEntries = 0
    private var backgroundTask: BackgroundTask?
    private var observers: [NSObjectProtocol] = []

    init(session: URLSession) {
        self.session = session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundEntries += 1 }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.holdUntilActive = false
                self?.pump()
            }
        })
    }

    /// HTTP status of a small range of `url` fetched from the app (nil: no answer).
    func probe(_ url: URL, userAgent: String) async -> Int? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-\(CONFIG.probeBytes - 1)", forHTTPHeaderField: "Range")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    /// Queues one range. Returns its (negative) task identifier.
    @discardableResult
    func enqueue(_ tag: DownloadJob.TaskTag, url: URL, userAgent: String, notBefore: Date?) -> Int {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(tag.range.lowerBound)-\(tag.range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let identifier = nextIdentifier
        nextIdentifier -= 1
        pending.append(Entry(identifier: identifier, tag: tag, request: request, notBefore: notBefore))
        pump()
        return identifier
    }

    func cancel(taskIdentifier: Int) {
        pending.removeAll { $0.identifier == taskIdentifier }
        running.removeValue(forKey: taskIdentifier)?.task.cancel()
        pump()
    }

    func cancelAll(videoId: String) {
        pending.removeAll { $0.tag.part.videoId == videoId }
        for (identifier, run) in running where run.entry.tag.part.videoId == videoId {
            running[identifier] = nil
            run.task.cancel()
        }
        pump()
    }

    // MARK: Running

    private func pump() {
        defer { holdBackgroundTask() }
        guard !holdUntilActive || UIApplication.shared.applicationState == .active else { return }
        holdUntilActive = false
        while running.count < CONFIG.concurrent, !pending.isEmpty {
            start(pending.removeFirst())
        }
    }

    private func start(_ entry: Entry) {
        let entries = backgroundEntries
        let task = Task { [weak self, session] in
            if let notBefore = entry.notBefore, notBefore > .now {
                try? await Task.sleep(for: .seconds(notBefore.timeIntervalSinceNow))
            }
            let outcome: BackgroundTransfers.Outcome
            do {
                try Task.checkCancellation()
                let (location, response) = try await session.download(for: entry.request)
                let http = response as? HTTPURLResponse
                outcome = BackgroundTransfers.file(location, tag: entry.tag, status: http?.statusCode ?? 0,
                                                   contentRange: http?.value(forHTTPHeaderField: "Content-Range"))
                try? FileManager.default.removeItem(at: location)  // when it wasn't moved
            } catch is CancellationError {
                outcome = .cancelled
            } catch let error as URLError where error.code == .cancelled {
                outcome = .cancelled
            } catch {
                outcome = .transient(error.localizedDescription, resumeData: nil)
            }
            self?.finished(entry, outcome: outcome, backgroundEntriesAtStart: entries)
        }
        running[entry.identifier] = (entry, task)
    }

    private func finished(_ entry: Entry, outcome: BackgroundTransfers.Outcome, backgroundEntriesAtStart: Int) {
        // Cancelled by cancel()/cancelAll(): already gone from `running`, nobody to tell.
        guard running.removeValue(forKey: entry.identifier) != nil else { return }
        if case .transient = outcome,
           backgroundEntries != backgroundEntriesAtStart || UIApplication.shared.applicationState != .active {
            // Most likely cut off by suspension: again, first, once the app is active.
            var again = entry
            again.notBefore = nil
            pending.insert(again, at: 0)
            holdUntilActive = UIApplication.shared.applicationState != .active
            pump()
            return
        }
        listener?.transferCompleted(tag: entry.tag, taskIdentifier: entry.identifier, outcome: outcome)
        pump()
    }

    /// One UIKit background task while anything runs, so a lock or app switch doesn't stop at once.
    private func holdBackgroundTask() {
        if running.isEmpty {
            backgroundTask?.end()
            backgroundTask = nil
        } else if backgroundTask == nil {
            backgroundTask = BackgroundTask(name: "YTadless in-app download")
        }
    }
}
