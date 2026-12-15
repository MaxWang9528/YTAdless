// App entry point. Owner: P0 (frozen; AppDelegate added for background downloads, user-approved
// 2026-12-15).

import SwiftUI

@main
struct YTadlessApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView(services: AppServices.shared)
        }
    }
}
