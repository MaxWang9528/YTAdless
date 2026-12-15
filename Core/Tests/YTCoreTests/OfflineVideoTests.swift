// The offline-player contract (YTCore/Download/OfflineVideo.swift, PLAN.md §6.8). Owner: Module D.

import Foundation
import Testing
@testable import YTCore

@Suite("Download › OfflineVideo")
struct OfflineVideoTests {
    @Test("watchURL › video id › custom-scheme /watch?v= that resource(for:) reads back")
    func watchURL() throws {
        let url = try #require(OfflineVideo.watchURL(videoId: "0e3GPea1Tyg"))
        #expect(url.absoluteString == "ytadless-offline://m.youtube.com/watch?v=0e3GPea1Tyg")
        #expect(OfflineVideo.resource(for: url) == .page(videoId: "0e3GPea1Tyg"))
        #expect(OfflineVideo.watchURL(videoId: "not an id") == nil)
    }

    @Test("resource › every kind › round-trips through url(_:)")
    func roundTrip() throws {
        let resources: [OfflineVideo.Resource] = [
            .page(videoId: "0e3GPea1Tyg"), .asset(name: "watch.js"), .details(videoId: "0e3GPea1Tyg"),
            .media(videoId: "0e3GPea1Tyg"), .image(videoId: "0e3GPea1Tyg", name: "a1b2c3d4.jpg"),
        ]
        for resource in resources {
            let url = try #require(OfflineVideo.url(resource))
            #expect(OfflineVideo.resource(for: url) == resource, "\(url)")
        }
    }

    @Test("resource › hostile or foreign URLs › nil")
    func rejects() {
        let bad = [
            "https://m.youtube.com/watch?v=0e3GPea1Tyg",
            "ytadless-offline://evil.example/watch?v=0e3GPea1Tyg",
            "ytadless-offline://m.youtube.com/watch?v=short",
            "ytadless-offline://m.youtube.com/_offline/image?v=0e3GPea1Tyg&name=../details.json",
            "ytadless-offline://m.youtube.com/_offline/image?v=0e3GPea1Tyg&name=.hidden",
            "ytadless-offline://m.youtube.com/_offline/sub/watch.js",
            "ytadless-offline://m.youtube.com/_offline/%2E%2E%2Fx",
            "ytadless-offline://m.youtube.com/results?search_query=x",
        ]
        for text in bad {
            #expect(OfflineVideo.resource(for: URL(string: text)!) == nil, "\(text)")
        }
    }

    @Test("WatchDetails › TestVectors sample › decodes and re-encodes unchanged")
    func sample() throws {
        let data = try Repo.data("TestVectors/watch-details/sample.json")
        let details = try JSONDecoder().decode(WatchDetails.self, from: data)
        #expect(details.version == WatchDetails.currentVersion)
        #expect(details.comments.count == 2)
        #expect(details.comments[0].replies.count == 2)
        #expect(details.description.links.map(\.seconds) == [0, 65, nil])
        let again = try JSONDecoder().decode(WatchDetails.self, from: JSONEncoder().encode(details))
        #expect(again == details)
    }

    @Test("files › video folder › under Application Support/downloads-meta")
    func files() {
        let root = URL(filePath: "/support", directoryHint: .isDirectory)
        #expect(OfflineVideo.detailsFile(videoId: "0e3GPea1Tyg", in: root).path == "/support/downloads-meta/0e3GPea1Tyg/details.json")
        #expect(OfflineVideo.imageFolder(videoId: "0e3GPea1Tyg", in: root).path == "/support/downloads-meta/0e3GPea1Tyg/img")
    }
}
