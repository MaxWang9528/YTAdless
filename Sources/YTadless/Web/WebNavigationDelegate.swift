// WebNavigationDelegate — owner: Module B (PLAN.md §6.2 layer 3).
//
// WKNavigationDelegate + WKUIDelegate for one webview. Full loads, server redirects,
// target=_blank and window.open all go through WebViewStore.route (Router.decide). In-page taps
// and SPA pushes are router.js's; they never reach here. A long-press on a video link adds
// "Play next" / "Add to queue" (QueueController, Media/) and "Download" (DownloadController) to
// WebKit's link menu.

import UIKit
import WebKit
import YTCore

@MainActor
final class WebNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let role: WebRole
    private weak var store: WebViewStore?

    /// NSURLErrorCancelled, and WebKit's "frame load interrupted by policy change" (our own cancels).
    private static let ignoredErrors: Set<Int> = [NSURLErrorCancelled, 102]

    init(role: WebRole, store: WebViewStore) {
        self.role = role
        self.store = store
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let store, let url = navigationAction.request.url else { return .allow }
        guard let targetFrame = navigationAction.targetFrame else {
            // target=_blank: route it, and keep an allowed web page in this webview.
            if store.route(url, role: role, trigger: .windowOpen), Self.isWebURL(url) {
                webView.load(navigationAction.request)
            }
            return .cancel
        }
        guard targetFrame.isMainFrame else { return .allow }
        let trigger: NavigationTrigger =
            navigationAction.navigationType == .linkActivated ? .click : (webView.url == nil ? .initial : .location)
        return store.route(url, role: role, trigger: trigger) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if role == .browse {
            store?.updateBrowseTitle(webView.title, from: webView)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error, phase: "load", in: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error, phase: "provisional load", in: webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        store?.debugLog.native(.error, "WebView", "\(role.rawValue): web content process terminated; reloading \(webView.url?.absoluteString ?? "-")")
        webView.reload()
    }

    // MARK: WKUIDelegate

    /// window.open that slipped past router.js: route it and never create a second webview.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let store, let url = navigationAction.request.url, Self.isWebURL(url) else { return nil }
        if store.route(url, role: role, trigger: .windowOpen) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    /// Long-press on a link. For a video link, "Play next", "Add to queue" (QueueController) and
    /// "Download" (DownloadController) come first, above WebKit's own items; other links keep WebKit's menu as is.
    func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let url = elementInfo.linkURL, case .video(let request) = Router.classify(url) else {
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { suggested in
                UIMenu(children: suggested)
            }
        }
        store?.debugLog.native(.debug, "Queue", "\(role.rawValue) long-press on \(request.id)")
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { suggested in
            let queueActions = UIMenu(options: .displayInline, children: [
                UIAction(title: "Play next", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
                    MainActor.assumeIsolated { AppServices.shared.media.queue.add(request, at: .next) }
                },
                UIAction(title: "Add to queue", image: UIImage(systemName: "text.badge.plus")) { _ in
                    MainActor.assumeIsolated { AppServices.shared.media.queue.add(request, at: .end) }
                },
                UIAction(title: "Download", image: UIImage(systemName: "arrow.down.circle")) { _ in
                    MainActor.assumeIsolated { AppServices.shared.media.downloads.download(videoId: request.id) }
                },
            ])
            return UIMenu(children: [queueActions] + suggested)
        }
    }

    /// A tap on the long-press preview opens the link the way a tap on it would.
    func webView(_ webView: WKWebView, contextMenuForElement elementInfo: WKContextMenuElementInfo,
                 willCommitWithAnimator animator: any UIContextMenuInteractionCommitAnimating) {
        guard let url = elementInfo.linkURL else { return }
        let role = role
        animator.addCompletion { [weak self] in
            MainActor.assumeIsolated {
                guard let store = self?.store else { return }
                if store.route(url, role: role, trigger: .click), Self.isWebURL(url) {
                    webView.load(URLRequest(url: url))
                }
            }
        }
    }

    // MARK: Helpers

    private func report(_ error: Error, phase: String, in webView: WKWebView) {
        let ns = error as NSError
        if Self.ignoredErrors.contains(ns.code) { return }
        let failing = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? webView.url?.absoluteString ?? "-"
        store?.debugLog.native(.warn, "WebView", "\(role.rawValue) \(phase) failed (\(ns.domain) \(ns.code)): \(ns.localizedDescription) — \(failing)")
    }

    private static func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }
}
