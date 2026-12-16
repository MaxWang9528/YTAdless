// BackgroundTransfers — owner: Module D (PLAN.md §6.8 downloads; background transfers 2026-12-15).
//
// The app's one background URLSession ("com.example.YTadless.downloads"). iOS's transfer daemon
// runs its download tasks while the app is suspended, or even after iOS ended it for memory, and
// relaunches the app in the background when they finish (sessionSendsLaunchEvents). Created once
// per process, at launch (AppDelegate), so a background relaunch finds it before iOS delivers the
// events. Force-quitting the app from the app switcher cancels its transfers (an iOS rule);
// DownloadController re-schedules the lost parts at the next launch.
//
// It works without DownloadController: each task's taskDescription (YTCore DownloadJob.TaskTag)
// says which video, stream, itag and byte range it is, so a finished task is checked
// (DownloadJob.checkPart) and moved into Application Support/downloads-parts/<id>/ right inside
// didFinishDownloadingTo (iOS deletes the file once that returns). The first reply of a stream
// whose size wasn't known also leaves `<kind>-<itag>.length` there. What to do next (retry,
// re-plan, assemble) is DownloadController's, through BackgroundTransferListener.
// Delegate callbacks arrive on the main queue (delegateQueue = .main).

import Foundation
import UIKit
import YTCore

@MainActor
protocol BackgroundTransferListener: AnyObject {
    /// A task ended. `.filed` parts are already in their parts folder.
    func transferCompleted(tag: DownloadJob.TaskTag, taskIdentifier: Int, outcome: BackgroundTransfers.Outcome)
    /// Bytes written so far by a running task.
    func transferProgress(tag: DownloadJob.TaskTag, taskIdentifier: Int, written: Int64)
    /// iOS delivered every event it woke the app for; call `finishBackgroundEvents()` once the
    /// work those events started is done (or at least running under a UIKit background task).
    func transfersFinishedEvents()
}

@MainActor
final class BackgroundTransfers: NSObject {
    enum Outcome: Sendable {
        /// The range is in its parts folder. `total`: the stream's size, when the reply said.
        case filed(total: Int64?)
        /// 403/404/410: the URL expired or was refused.
        case refused(status: Int)
        /// Worth asking again (network error, 5xx, short reply). `resumeData` when iOS kept some.
        case transient(String, resumeData: Data?)
        /// Asking again won't help.
        case invalid(String)
        /// Cancelled (by the app, or by iOS).
        case cancelled
    }

    static let shared = BackgroundTransfers()
    static let identifier = "com.example.YTadless.downloads"

    private enum CONFIG {
        /// The URLs carry their own expiry (~6 h, then 403); this only stops a task waiting forever.
        static let resourceTimeout: TimeInterval = 24 * 3600
        static let requestTimeout: TimeInterval = 60
        /// googlevideo throttles many parallel connections; iOS's default is 6.
        static let connectionsPerHost = 4
        /// Calls iOS's completion handler even if DownloadController never says it's done.
        static let eventsCompletionFallback: Duration = .seconds(25)
    }

    weak var listener: BackgroundTransferListener?
    /// Makes the listener when iOS relaunched the app in the background for this session and
    /// nothing has created it yet (AppDelegate: AppServices.shared.media.downloads).
    var makeListener: (() -> BackgroundTransferListener)?
    /// iOS's handler from application(_:handleEventsForBackgroundURLSession:completionHandler:).
    var eventsCompletion: (() -> Void)?

    private var session: URLSession?
    /// What didFinishDownloadingTo decided, until didCompleteWithError reports it.
    private var outcomes: [Int: Outcome] = [:]
    private var live: [Int: URLSessionTask] = [:]
    /// Which wake the completion fallback belongs to.
    private var eventsGeneration = 0

    private override init() {
        super.init()
    }

    /// Creates the session (once per process). Idempotent.
    @discardableResult
    func activate() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForResource = CONFIG.resourceTimeout
        configuration.timeoutIntervalForRequest = CONFIG.requestTimeout
        configuration.httpMaximumConnectionsPerHost = CONFIG.connectionsPerHost
        // googlevideo needs no cookies; never send the app's.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        return session
    }

    // MARK: Parts on disk

    /// Application Support/downloads-parts (not Caches: iOS may purge that mid-download; excluded
    /// from backups).
    nonisolated static var partsRoot: URL {
        URL.applicationSupportDirectory.appending(path: "downloads-parts", directoryHint: .isDirectory)
    }

    nonisolated static func partsFolder(videoId: String) -> URL {
        partsRoot.appending(path: videoId, directoryHint: .isDirectory)
    }

    nonisolated static func createPartsFolder(videoId: String) throws -> URL {
        let folder = partsFolder(videoId: videoId)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = partsRoot
        try? root.setResourceValues(values)
        return folder
    }

    // MARK: Tasks

    /// Schedules one range. Returns the task's identifier.
    @discardableResult
    func enqueue(_ tag: DownloadJob.TaskTag, url: URL, userAgent: String, notBefore: Date?, resumeData: Data? = nil) -> Int {
        let session = activate()
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: url)
            request.setValue("bytes=\(tag.range.lowerBound)-\(tag.range.upperBound)", forHTTPHeaderField: "Range")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            task = session.downloadTask(with: request)
        }
        task.taskDescription = tag.taskDescription
        task.countOfBytesClientExpectsToSend = 512
        task.countOfBytesClientExpectsToReceive = tag.length
        if let notBefore, notBefore > .now { task.earliestBeginDate = notBefore }
        live[task.taskIdentifier] = task
        task.resume()
        return task.taskIdentifier
    }

    /// The session's unfinished tasks that carry a tag (after a relaunch, iOS's list is the truth).
    func liveTasks() async -> [(identifier: Int, tag: DownloadJob.TaskTag)] {
        let tasks = await activate().allTasks
        var result: [(identifier: Int, tag: DownloadJob.TaskTag)] = []
        for task in tasks where task.state == .running || task.state == .suspended {
            guard let tag = DownloadJob.TaskTag(taskDescription: task.taskDescription) else {
                task.cancel()  // not ours (no other code uses this session)
                continue
            }
            live[task.taskIdentifier] = task
            result.append((task.taskIdentifier, tag))
        }
        return result
    }

    func cancel(taskIdentifier: Int) {
        live.removeValue(forKey: taskIdentifier)?.cancel()
    }

    /// Cancels every task of `videoId`, including ones this process hasn't seen yet, except those
    /// `keeping` names once iOS's list arrives (tasks scheduled again in the meantime).
    func cancelAll(videoId: String, keeping: @MainActor () -> Set<Int> = { [] }) async {
        let prefix = DownloadJob.TaskTag.descriptionPrefix(videoId: videoId)
        let tasks = await activate().allTasks
        let kept = keeping()
        for task in tasks where task.taskDescription?.hasPrefix(prefix) == true && !kept.contains(task.taskIdentifier) {
            live[task.taskIdentifier] = nil
            task.cancel()
        }
    }

    /// Calls iOS's background-events completion handler (once).
    func finishBackgroundEvents() {
        guard let completion = eventsCompletion else { return }
        eventsCompletion = nil
        completion()
    }

    // MARK: Delegate work (main queue)

    private func filed(taskIdentifier: Int, outcome: Outcome) {
        outcomes[taskIdentifier] = outcome
    }

    private func completed(taskIdentifier: Int, description: String?, error: TaskError?) {
        live[taskIdentifier] = nil
        let stored = outcomes.removeValue(forKey: taskIdentifier)
        guard let tag = DownloadJob.TaskTag(taskDescription: description) else { return }
        let outcome: Outcome
        if let error {
            outcome = error.cancelled ? .cancelled : .transient(error.text, resumeData: error.resumeData)
        } else {
            outcome = stored ?? .transient("no file arrived", resumeData: nil)
        }
        listener?.transferCompleted(tag: tag, taskIdentifier: taskIdentifier, outcome: outcome)
    }

    private func progress(taskIdentifier: Int, description: String?, written: Int64) {
        guard let tag = DownloadJob.TaskTag(taskDescription: description) else { return }
        listener?.transferProgress(tag: tag, taskIdentifier: taskIdentifier, written: written)
    }

    private func eventsDelivered() {
        if listener == nil, let makeListener { listener = makeListener() }
        if let listener {
            listener.transfersFinishedEvents()
        }
        eventsGeneration += 1
        let generation = eventsGeneration
        Task { [weak self] in
            try? await Task.sleep(for: CONFIG.eventsCompletionFallback)
            guard let self, self.eventsGeneration == generation else { return }
            self.finishBackgroundEvents()
        }
        if listener == nil { finishBackgroundEvents() }
    }

    /// A task error reduced to Sendable parts (never its URL).
    fileprivate struct TaskError: Sendable {
        var cancelled: Bool
        var text: String
        var resumeData: Data?
    }

    /// Checks a finished range and moves it into its parts folder. Runs inside
    /// didFinishDownloadingTo, before iOS deletes `location` (and by ForegroundTransfers).
    nonisolated static func file(_ location: URL, tag: DownloadJob.TaskTag, status: Int, contentRange: String?) -> Outcome {
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: location.path))?[.size] as? Int64 ?? 0
        switch DownloadJob.checkPart(status: status, requested: tag.range, contentRange: contentRange, fileSize: size) {
        case .ok(let total):
            do {
                let folder = try createPartsFolder(videoId: tag.part.videoId)
                let destination = folder.appending(path: tag.part.fileName)
                try? manager.removeItem(at: destination)
                try manager.moveItem(at: location, to: destination)
                if tag.part.index == 0, let total {
                    let lengthFile = folder.appending(path: DownloadJob.Part.lengthFileName(kind: tag.part.kind, itag: tag.part.itag))
                    try Data(String(total).utf8).write(to: lengthFile, options: .atomic)
                }
                return .filed(total: total)
            } catch {
                return .invalid("couldn't save a downloaded part: \(error.localizedDescription)")
            }
        case .refused(let status):
            return .refused(status: status)
        case .transient(let reason):
            return .transient(reason, resumeData: nil)
        case .invalid(let reason):
            return .invalid(reason)
        }
    }
}

extension BackgroundTransfers: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let description = downloadTask.taskDescription
        let identifier = downloadTask.taskIdentifier
        guard let tag = DownloadJob.TaskTag(taskDescription: description) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let outcome = Self.file(location, tag: tag, status: http?.statusCode ?? 0,
                                contentRange: http?.value(forHTTPHeaderField: "Content-Range"))
        MainActor.assumeIsolated {
            self.filed(taskIdentifier: identifier, outcome: outcome)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let description = downloadTask.taskDescription
        let identifier = downloadTask.taskIdentifier
        MainActor.assumeIsolated {
            self.progress(taskIdentifier: identifier, description: description, written: totalBytesWritten)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let description = task.taskDescription
        let identifier = task.taskIdentifier
        let taskError = error.map { error -> TaskError in
            let nsError = error as NSError
            return TaskError(cancelled: nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled,
                             text: nsError.localizedDescription,
                             resumeData: nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data)
        }
        MainActor.assumeIsolated {
            self.completed(taskIdentifier: identifier, description: description, error: taskError)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            self.eventsDelivered()
        }
    }
}
