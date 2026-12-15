// The seam between WatchDetailsParser (real /next fixtures) and the offline page (PLAN.md §6.8).
// Owner: Module D. The parser's assembled output for rfscVS0vtbw is kept as a TestVectors file
// that js/test/offline-page.test.mjs renders, so the page is tested against real-shaped data too
// (emoji offsets, hearts, pins, empty like counts). Regenerate the vector after a parser change:
//   YTADLESS_WRITE_VECTORS=1 swift test --package-path Core --filter WatchDetailsSeam

import Foundation
import Testing
@testable import YTCore

@Suite("Download › WatchDetails seam")
struct WatchDetailsSeamTests {
    static let vector = "TestVectors/watch-details/2026-12-15-assembled-rfscVS0vtbw.json"

    static func assembled() throws -> WatchDetails {
        let id = "rfscVS0vtbw"
        let watch = try WatchDetailsParser.watch(fromNext: Repo.data("js/fixtures/next/2026-12-15-next-rfscVS0vtbw.json"),
                                                 videoId: id, savedAt: "2026-12-15T00:00:00Z")
        var details = watch.details
        let page = try WatchDetailsParser.commentsPage(Repo.data("js/fixtures/next/2026-12-15-next_comments-rfscVS0vtbw.json"), videoId: id)
        details.commentCountText = page.countText
        details.comments = page.threads.prefix(WatchDetails.commentLimit).map(\.comment)
        let replies = try WatchDetailsParser.replies(Repo.data("js/fixtures/next/2026-12-15-next_replies-rfscVS0vtbw.json"), videoId: id)
        if let index = details.comments.firstIndex(where: { $0.replyCountText != nil }) {
            details.comments[index].replies = replies
        }
        // As if every other image was saved, so the page sees both mapped and unmapped URLs.
        for (n, url) in WatchDetailsParser.imageURLs(in: details).enumerated() where n % 2 == 0 {
            details.images[url] = WatchDetailsParser.imageFileName(for: url)
        }
        return details
    }

    @Test("assembled › rfscVS0vtbw fixtures › matches the committed vector the page tests render")
    func matchesVector() throws {
        let details = try Self.assembled()
        if ProcessInfo.processInfo.environment["YTADLESS_WRITE_VECTORS"] == "1" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(details).write(to: Repo.url(Self.vector))
        }
        let saved = try JSONDecoder().decode(WatchDetails.self, from: Repo.data(Self.vector))
        #expect(saved == details, "regenerate with YTADLESS_WRITE_VECTORS=1 if the parser changed on purpose")
        #expect(details.comments.count == 20)
        #expect(details.comments.contains { !$0.replies.isEmpty })
    }
}
