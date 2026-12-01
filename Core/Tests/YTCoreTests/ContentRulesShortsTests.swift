// rules/shorts.txt is compiled as its own list (Settings › Hide Shorts; ContentRuleLoader,
// PLAN.md §6.2). Owner: Module B.

import Foundation
import Testing
@testable import YTAssets
@testable import YTCore

@Suite("ContentRules › shorts list")
struct ContentRulesShortsTests {
    static let shorts = (try? YTAssets.text("rules/shorts.txt")) ?? ""

    @Test("shorts.txt alone compiles to a non-empty list with zero diagnostics")
    func shortsAlone() {
        let compiled = ContentRules.compile(network: "", cosmetic: Self.shorts)
        #expect(!Self.shorts.isEmpty)
        #expect(compiled.diagnostics.isEmpty, "\(compiled.diagnostics)")
        #expect(compiled.json != "[]")
        #expect(!compiled.json.contains("\"block\""))
    }

    @Test("shorts.txt hides the Shorts tab and Shorts shelves")
    func coversTabAndShelves() {
        #expect(Self.shorts.contains("pivot-shorts"))
        #expect(Self.shorts.contains("ytm-shorts-lockup-view-model"))
        #expect(Self.shorts.contains("ytm-reel-shelf-renderer"))
    }

    @Test("the shorts list's identifier differs from the cosmetic list's")
    func distinctIdentifier() throws {
        let cosmetic = try YTAssets.text("rules/cosmetic.txt")
        #expect(ContentRules.compile(network: "", cosmetic: Self.shorts).identifier
                != ContentRules.compile(network: "", cosmetic: cosmetic).identifier)
    }
}

@Suite("ContentRules › search-history list")
struct ContentRulesSearchHistoryTests {
    static let text = (try? YTAssets.text("rules/search-history.txt")) ?? ""

    @Test("search-history.txt alone compiles to a non-empty list with zero diagnostics")
    func alone() {
        let compiled = ContentRules.compile(network: "", cosmetic: Self.text)
        #expect(!Self.text.isEmpty)
        #expect(compiled.diagnostics.isEmpty, "\(compiled.diagnostics)")
        #expect(compiled.json != "[]")
        #expect(compiled.json.contains("ytSuggestionComponentPersonalizedSuggestion"))
    }
}
