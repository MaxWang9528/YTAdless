// App delegate — owner: Module D (PLAN.md §6.8 downloads, background transfers 2026-12-15;
// the user approved adding it to the frozen composition root).
//
// Only for the background download session (BackgroundTransfers): it exists from launch, so a
// background relaunch finds it before iOS delivers the finished tasks, and iOS's
// background-events completion handler is kept until DownloadController has handled them.

import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let transfers = BackgroundTransfers.shared
        // A background relaunch may never build the UI; the downloads controller (and with it
        // AppServices) is made when the session's events need it.
        transfers.makeListener = { AppServices.shared.media.downloads }
        transfers.activate()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundTransfers.identifier else {
            completionHandler()
            return
        }
        BackgroundTransfers.shared.eventsCompletion = completionHandler
        BackgroundTransfers.shared.activate()
    }
}
