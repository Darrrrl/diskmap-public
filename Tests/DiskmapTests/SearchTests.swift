import Foundation
import Testing
@testable import DiskmapCore

@Suite struct SearchTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let year: TimeInterval = 365 * 24 * 3600

    func sample() -> Node {
        let tree = Tree()
        tree.file("Documents/Résumé.PDF", 300, modified: 1_990_000_000)
        tree.file("Documents/old/report.pdf", 5_000, modified: 1_000_000_000)
        tree.file("Movies/holiday.mov", 90_000, modified: 1_999_000_000)
        tree.file("Movies/old.mov", 40_000, modified: 1_000_000_000)
        tree.file("notes.txt", 10, modified: 1_999_999_000)
        return tree.done()
    }

    func names(_ q: SearchQuery, limit: Int = 500) -> [String] {
        Search.run(q, in: sample(), now: now, limit: limit).nodes.map(\.name)
    }

    @Test func emptyQueryListsLargestFiles() {
        #expect(names(SearchQuery()) == ["holiday.mov", "old.mov", "report.pdf", "Résumé.PDF", "notes.txt"])
    }

    @Test func textIgnoresCaseAndAccents() {
        var q = SearchQuery()
        q.text = "resume"
        #expect(names(q) == ["Résumé.PDF"])
        q.text = "  OLD "
        q.show = .both
        #expect(names(q) == ["old.mov", "old"])
    }

    @Test func filtersCombine() {
        var q = SearchQuery()
        q.minimumSize = 5_000
        #expect(names(q) == ["holiday.mov", "old.mov", "report.pdf"])
        q.unchangedFor = year
        #expect(names(q) == ["old.mov", "report.pdf"])
        q.show = .folders
        q.minimumSize = 0
        #expect(names(q) == ["old"]) // Movies and Documents changed recently inside
    }

    @Test func limitKeepsTheLargestAndCountsAll() {
        let result = Search.run(SearchQuery(), in: sample(), now: now, limit: 2)
        #expect(result.nodes.map(\.name) == ["holiday.mov", "old.mov"])
        #expect(result.total == 5)
    }
}
