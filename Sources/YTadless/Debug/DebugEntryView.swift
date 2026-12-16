// DebugEntryView — owner: Module B (PLAN.md §5.5, §6.2 Debug tooling).
//
// RootView overlays this view over the whole screen, above the player. It draws nothing that
// takes touches, so they pass through to the webviews. It opens the Debug panel as a sheet when
// `ytadlessOpenDebug` is posted: by the ladybug button topbar.js adds to YouTube's top bar
// (topbarAction{debug}, WebViewStore), or by the ladybug in the expanded player's header
// (PlayerChrome). It also hosts PasteLinkToast (Web/), since RootView (P0) is frozen, and
// applies the settings that live outside any view (appearance, keep screen awake).

import SwiftUI
import UIKit

struct DebugEntryView: View {
    let store: WebViewStore
    let hub: BridgeEventHub
    let session: PlayerSession

    @State private var showsPanel = false

    private var settings: AppSettings { AppSettings.shared }

    init(store: WebViewStore, hub: BridgeEventHub, session: PlayerSession) {
        self.store = store
        self.hub = hub
        self.session = session
    }

    var body: some View {
        PasteLinkToast(model: PasteLink.shared)
            .sheet(isPresented: $showsPanel) {
                DebugPanelView(store: store, session: session, log: store.debugLog)
            }
            .onAppear { settings.applyAppearance() }
            .onReceive(NotificationCenter.default.publisher(for: .ytadlessOpenDebug)) { _ in
                guard !showsPanel else { return }
                store.debugLog.markErrorsSeen()
                showsPanel = true
            }
            .onChange(of: keepsScreenAwake, initial: true) { _, awake in
                UIApplication.shared.isIdleTimerDisabled = awake
            }
    }

    /// Settings › Keep screen awake: only while the player is playing (or about to).
    private var keepsScreenAwake: Bool {
        settings.keepScreenAwake && session.request != nil && session.playback.snapshot.status.isPlayingOrWaiting
    }
}

extension Notification.Name {
    /// Opens the Debug panel (DebugEntryView): the ladybug in the top bar or in the player header.
    static let ytadlessOpenDebug = Notification.Name("ytadless.openDebug")
}
