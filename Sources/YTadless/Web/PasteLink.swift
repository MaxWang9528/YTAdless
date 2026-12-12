// PasteLink — owner: Module B (PLAN.md §6.2 "Top bar buttons").
//
// iOS won't let YTadless open youtube.com links tapped in other apps, so the top bar has a Paste
// button (topbar.js → topbarAction{paste}). On a tap, native reads the clipboard; PastedLink
// (YTCore) finds the YouTube link in the text, and WebViewStore.perform opens it: videos in the
// player, other YouTube pages in browse. iOS asks "Allow Paste?" on each read unless Settings ›
// Apps › YTadless › Paste from Other Apps is Allow. Nothing reads the clipboard without a tap.
// PasteLinkToast shows a short message when the clipboard has no YouTube link.

import SwiftUI
import UIKit
import YTCore

@MainActor @Observable
final class PasteLink {
    static let shared = PasteLink()

    /// The message on screen, if any.
    private(set) var message: String?

    static let messageDuration: Duration = .seconds(2.5)

    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// The top bar's Paste button.
    func openFromClipboard(store: WebViewStore) {
        let board = UIPasteboard.general
        guard board.hasURLs || board.hasStrings else {
            show("The clipboard is empty")
            return
        }
        // Reading may show iOS's "Allow Paste?" prompt; both are nil after Don't Allow.
        let text = [board.url?.absoluteString, board.string].compactMap(\.self).joined(separator: "\n")
        guard !text.isEmpty else { return }
        guard let decision = PastedLink.decision(for: text) else {
            store.debugLog.native(.info, "PasteLink", "clipboard has no YouTube link (\(text.count) characters)")
            show("No YouTube link on the clipboard")
            return
        }
        store.debugLog.native(.info, "PasteLink", "paste → \(WebViewStore.describe(decision))")
        _ = store.perform(decision)
    }

    /// Shows `text` briefly under the top bar (QueueController uses it too).
    func show(_ text: String) {
        hideTask?.cancel()
        message = text
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.messageDuration)
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}

/// A short message under the top bar ("No YouTube link on the clipboard").
struct PasteLinkToast: View {
    let model: PasteLink

    var body: some View {
        VStack {
            if let message = model.message {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                    .transition(.opacity)
            }
        }
        .padding(.top, 56)  // below YouTube's 48 pt top bar
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: model.message)
        .allowsHitTesting(false)
    }
}
