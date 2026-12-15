// The offline watch page ships in YTAssets (scripts/offline/, served by the app's
// OfflineSchemeHandler; PLAN.md §6.8, offline player 2026-12-15). Owner: Module D.

import Foundation
import Testing
@testable import YTAssets
@testable import YTCore

@Suite("Download › offline page assets")
struct OfflineAssetsTests {
    @Test("watch.html, watch.js and watch.css › bundled › every /_offline/ asset the page names resolves")
    func bundled() throws {
        let html = try YTAssets.text("scripts/offline/watch.html")
        for name in ["watch.js", "watch.css"] {
            #expect(html.contains("\"/_offline/\(name)\""), "watch.html loads \(name)")
            #expect(!(try YTAssets.text("scripts/offline/\(name)")).isEmpty)
            let url = try #require(OfflineVideo.url(.asset(name: name)))
            #expect(OfflineVideo.resource(for: url) == .asset(name: name))
        }
        #expect(try YTAssets.text("scripts/offline/watch.js").hasPrefix("// watch.js — owner: Module D (PLAN.md §6.8)."))
    }

    @Test("offline page › not in the manifest › never injected into YouTube's pages")
    func notInjected() throws {
        let manifest = try ScriptManifest.parse(YTAssets.text("manifest.json"))
        #expect(!manifest.scripts.contains { $0.file.contains("offline") || $0.file == "watch.js" })
    }

    @Test("synthesized details › savedAt empty › encodes with the keys the page reads")
    func fallbackDetails() throws {
        let details = WatchDetails(videoId: "0e3GPea1Tyg", title: "T", channel: .init(name: "A"), savedAt: "")
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(details)) as? [String: Any])
        #expect(object["savedAt"] as? String == "")
        #expect((object["channel"] as? [String: Any])?["name"] as? String == "A")
        #expect((object["comments"] as? [Any])?.isEmpty == true)
    }
}
