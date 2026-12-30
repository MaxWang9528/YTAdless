// BrowseRefreshControl — owner: Module B (PLAN.md §6.2 "Pull to refresh").
//
// Pull down at the top of a browse tab to reload its page, like the YouTube app's feed. A
// UIRefreshControl on the webview's scroll view (WKWebView supports one) reloads the page the tab
// shows (SPA pushes included: `url` follows them) and spins until the load ends, or for at most
// `maxSpin`. Browse views only: the player's pull-down minimizes the video (VideoSwipeDown).

import UIKit
import WebKit

@MainActor
final class BrowseRefreshControl: UIRefreshControl {
    /// The spinner stops after this even if the page is still loading.
    static let maxSpin: Duration = .seconds(10)

    private weak var webView: WKWebView?
    private let fallbackURL: URL
    private let log: DebugLog
    private var loadingObservation: NSKeyValueObservation?
    private var timeout: Task<Void, Never>?

    /// Installs the control on `webView`. `fallbackURL` loads when the view has no page yet.
    @discardableResult
    static func install(on webView: WKWebView, fallbackURL: URL, log: DebugLog) -> BrowseRefreshControl {
        let control = BrowseRefreshControl(webView: webView, fallbackURL: fallbackURL, log: log)
        webView.scrollView.refreshControl = control
        return control
    }

    private init(webView: WKWebView, fallbackURL: URL, log: DebugLog) {
        self.webView = webView
        self.fallbackURL = fallbackURL
        self.log = log
        super.init(frame: .zero)
        addTarget(self, action: #selector(pulled), for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pulled() {
        guard let webView else { endRefreshing(); return }
        let target = webView.url.flatMap { $0.scheme == "https" ? $0 : nil }
        log.native(.info, "Refresh", "pull to refresh: \(target?.absoluteString ?? fallbackURL.absoluteString)")
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                if !view.isLoading { self?.finish() }
            }
        }
        if target != nil {
            webView.reload()
        } else {
            webView.load(URLRequest(url: fallbackURL))
        }
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.maxSpin)
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func finish() {
        loadingObservation = nil
        timeout?.cancel()
        timeout = nil
        if isRefreshing { endRefreshing() }
    }
}
