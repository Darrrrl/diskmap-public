import Foundation
import Testing
@testable import DiskmapCore

@Suite struct AppReviewTests {
    private func app(_ name: String, _ id: String, in fx: Fixture, folder: String = "Applications") throws {
        let path = try fx.file(folder + "/" + name + ".app/Contents/Info.plist", bytes: 1)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id],
                                           format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
    }

    @Test func similarNamesAndSharedData() throws {
        let fx = try Fixture()
        try app("Edit", "org.demo.edit", in: fx)
        try app("Edit Pro", "org.demo.edit.pro", in: fx)
        try app("Twin", "org.demo.shared", in: fx)
        try app("Twin Beta", "org.demo.shared", in: fx)
        try fx.file("Library/Preferences/org.demo.edit.plist", bytes: 4)
        try fx.file("Library/Caches/org.demo.edit.pro/cache", bytes: 5)
        try fx.file("Library/Application Support/Edit/user", bytes: 2)
        try fx.file("Library/Saved Application State/org.demo.edit.savedState/data", bytes: 2)
        try fx.file("Library/Application Support/org.demo.shared/data", bytes: 10)
        try fx.file("Library/Application Support/org.demo.edit.beta/data", bytes: 3)
        try fx.file("Library/Group Containers/org.demo.edit/shared", bytes: 3)
        try fx.file("Library/Application Support/org.demo/shared", bytes: 3)
        let result = try fx.scan()
        let protection = Protection(home: fx.root)
        let apps = AppReview.find(in: result.root, protection: protection)
        #expect(apps.count == 4)
        let edit = try #require(apps.first { $0.bundleID == "org.demo.edit" })
        #expect(edit.app.protectedReason == nil)
        #expect(protection.reason(for: edit.app.path) != nil)
        #expect(Set(edit.support.map { $0.node.name }) == ["org.demo.edit.plist", "Edit", "org.demo.edit.savedState"])
        #expect(edit.support.first { $0.node.name == "Edit" }?.match?.hasPrefix("Uncertain") == true)
        #expect(apps.first { $0.bundleID == "org.demo.edit.pro" }?.support.map { $0.node.name } == ["org.demo.edit.pro"])
        #expect(apps.filter { $0.bundleID == "org.demo.shared" }.allSatisfy { $0.support.isEmpty })
        #expect(AppReview.find(in: result.root.child(named: "Applications")!, protection: protection).allSatisfy { $0.support.isEmpty })
    }

    @Test func sharedApplicationsNeedAHomeScan() {
        #expect(AppReview.sharedApplications(for: Tree("/Volumes/Backup").root, home: "/Users/demo") == nil)
        #expect(AppReview.sharedApplications(for: Tree("/").root, home: "/Users/demo") == nil)
        #expect(AppReview.sharedApplications(for: Tree("/System/Volumes/Data").root, home: "/Users/demo") == nil)
    }

    @Test func sharedApplicationsAreReviewOnly() throws {
        let fx = try Fixture()
        try app("Edit", "org.demo.edit", in: fx)
        try app("Tool", "org.demo.tool", in: fx, folder: "Shared")
        try app("Safari", "com.apple.Safari", in: fx, folder: "Shared")
        try app("Edit", "org.demo.edit", in: fx, folder: "Shared")
        try fx.file("Library/Application Support/org.demo.tool/data", bytes: 4)
        try fx.file("Library/Preferences/org.demo.edit.plist", bytes: 4)
        let result = try fx.scan()
        let protection = Protection(home: fx.root)
        let apps = AppReview.find(in: result.root, protection: protection, shared: result.root.at("Shared"))
        let tool = try #require(apps.first { $0.bundleID == "org.demo.tool" })
        #expect(tool.app.protectedReason != nil)
        #expect(tool.support.map(\.node.name) == ["org.demo.tool"])
        #expect(tool.support.allSatisfy { $0.protectedReason == nil })
        #expect(!apps.contains { $0.bundleID.hasPrefix("com.apple.") })
        #expect(apps.filter { $0.bundleID == "org.demo.edit" }.allSatisfy { $0.support.isEmpty })
        #expect(protection.reason(for: "/Applications/Tool.app", application: true) == "In /Applications · uninstall it in Finder")
    }

    @Test func applicationAndSupportRoundTrip() async throws {
        let fx = try Fixture()
        try app("Edit", "org.demo.edit", in: fx)
        try fx.file("Library/Containers/org.demo.edit/data", bytes: 20)
        try fx.folder("fake-trash")
        let protection = Protection(home: fx.root)
        let result = try fx.scan()
        let edit = try #require(AppReview.find(in: result.root, protection: protection).first)
        let trash = URL(fileURLWithPath: fx.path("fake-trash"))
        let cleanup = Cleanup(protection: protection) { url in
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let moved = await cleanup.move([edit.app] + edit.support)
        #expect(moved.receipts.count == 2)
        #expect(!FileManager.default.fileExists(atPath: edit.app.path))
        let restored = await cleanup.undo(moved.receipts)
        #expect(restored.errors.isEmpty)
        #expect(FileManager.default.fileExists(atPath: edit.app.path))
        #expect(FileManager.default.fileExists(atPath: fx.path("Library/Containers/org.demo.edit/data")))
    }
}
