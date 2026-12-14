import Foundation
import Testing
@testable import DiskmapCore
@testable import DiskmapUI

@MainActor @Suite struct MapModelTests {
    func scanned(_ fx: Fixture) async throws -> MapModel {
        let model = MapModel()
        model.scan(fx.root)
        for _ in 0..<500 where model.result == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.result != nil)
        return model
    }

    @Test func searchTextFiltersTheList() async throws {
        let fx = try Fixture()
        try fx.file("Music/Track 1.mp3", bytes: 3_000)
        try fx.file("Music/Track 10.mp3", bytes: 9_000)
        try fx.file("Music/Track 2.mp3", bytes: 5_000)
        try fx.file("notes.txt", bytes: 100)
        let model = try await scanned(fx)
        await model.refreshSearch(limit: 1)
        #expect(model.found.nodes.map(\.name) == ["Track 10.mp3"])
        #expect(model.found.total == 4)
        model.query.text = "track 1"
        await model.refreshSearch()
        #expect(model.found.nodes.map(\.name) == ["Track 10.mp3", "Track 1.mp3"])
    }

    @Test func clickingOpensFoldersAndSelectsFiles() async throws {
        let fx = try Fixture()
        try fx.file("a/b/deep.bin", bytes: 50_000)
        try fx.file("top.txt", bytes: 20_000)
        let model = try await scanned(fx)
        let layout = model.layout(for: try #require(model.folder), size: CGSize(width: 400, height: 300))
        model.open(layout.tiles.first { $0.node?.name == "top.txt" })
        #expect(model.selection?.name == "top.txt")
        model.open(layout.tiles.first { $0.node?.name == "a" })
        #expect(model.folder?.name == "a")
        #expect(model.selection == nil)
        let deep = try #require(model.folder?.at("b/deep.bin"))
        model.reveal(deep)
        #expect(model.folder?.name == "b")
        #expect(model.selection === deep)
    }

    @Test func cleanupRefreshesAndRetainsFailedUndo() async throws {
        let fx = try Fixture()
        try fx.file("web/package.json", bytes: 42)
        try fx.file("web/node_modules/lib", bytes: 4096)
        let protection = Protection(home: fx.root)
        let trash = URL(fileURLWithPath: fx.path("fake-trash"))
        let model = MapModel(cleanup: Cleanup(protection: protection) { url in
            try FileManager.default.moveItem(at: url, to: trash)
            return trash
        })
        func waitForRefresh() async throws {
            for _ in 0..<500 where model.busy || model.progress != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!model.busy && model.progress == nil && model.failure == nil)
        }
        model.scan(fx.root)
        try await waitForRefresh()
        let result = try #require(model.result)
        let items = Junk.find(in: result.root, protection: protection).flatMap(\.items)
        model.move(items, in: result)
        try await waitForRefresh()
        #expect(model.history.count == 1)
        #expect(model.folder?.at("web/node_modules") == nil)
        try fx.folder("web/node_modules")
        model.undoCleanup()
        try await waitForRefresh()
        #expect(model.cleanupError != nil)
        #expect(model.history.count == 1)
        try FileManager.default.moveItem(atPath: fx.path("web/node_modules"), toPath: fx.path("replacement"))
        model.cleanupError = nil
        model.undoCleanup()
        try await waitForRefresh()
        #expect(model.cleanupError == nil)
        #expect(model.history.isEmpty)
        #expect(model.folder?.at("web/node_modules/lib") != nil)
    }
}
