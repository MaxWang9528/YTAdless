// PastedLink — owner: Module B (PLAN.md §6.2).
//
// Finds a YouTube link in pasted text (the top bar's Paste button, PasteLink) and says where it opens.
// Share sheets and chat apps rarely give a bare URL: "Title https://youtu.be/ID?si=…", a URL in
// quotes or brackets, a link without a scheme ("youtube.com/watch?v=…"), or just a video ID.
// The first video link wins; with none, the first other YouTube page opens in browse.

import Foundation

public enum PastedLink {
    /// Characters that end a URL token in running text (whitespace is split on separately).
    static let separators: Set<Character> = ["<", ">", "\"", "'", "`", "“", "”", "‘", "’", "«", "»", "(", ")", "[", "]", "{", "}", "|"]
    /// Trailing punctuation that belongs to the sentence, not the URL.
    static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?"]

    /// Where the pasted text should open: `.openInPlayer` for a video, Short or live link (or a
    /// bare 11-character video ID), `.openInBrowse` for another YouTube page, nil for anything else.
    public static func decision(for text: String) -> RouteDecision? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Router.isVideoID(trimmed),
           let url = URL(string: "https://\(Router.canonicalHost)/watch?v=\(trimmed)"),
           case .video(let request) = Router.classify(url) {
            return .openInPlayer(request)
        }
        var firstPage: URL?
        for url in candidates(in: trimmed) {
            switch Router.classify(url) {
            case .video(let request):
                return .openInPlayer(request)
            case .youtubePage(let page):
                if firstPage == nil { firstPage = page }
            case .ignore, .signIn, .external:
                continue
            }
        }
        return firstPage.map(RouteDecision.openInBrowse)
    }

    /// Every token that parses as an http(s) URL on a YouTube host, in order.
    static func candidates(in text: String) -> [URL] {
        let tokens = text.split { $0.isWhitespace || separators.contains($0) }
        return tokens.compactMap { token in
            var token = Substring(token)
            while let last = token.last, trailingPunctuation.contains(last) { token = token.dropLast() }
            guard !token.isEmpty else { return nil }
            var text = String(token)
            if !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") {
                guard startsWithYouTubeHost(text) else { return nil }
                text = "https://" + text
            }
            guard let url = URL(string: text), let host = url.host?.lowercased(),
                  Router.youtubeHosts.contains(host) else { return nil }
            return url
        }
    }

    /// "youtu.be/…", "www.youtube.com/…", "YouTube.com" and so on, without a scheme.
    static func startsWithYouTubeHost(_ text: String) -> Bool {
        let lower = text.lowercased()
        return Router.youtubeHosts.contains { host in
            lower == host || lower.hasPrefix(host + "/") || lower.hasPrefix(host + "?")
        }
    }
}
