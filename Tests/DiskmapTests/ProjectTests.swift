import Foundation
import Testing
@testable import DiskmapCore

@Suite struct ProjectTests {
    @Test func activityAndScope() {
        let tree = Tree()
        tree.file("old/Package.swift", 90)
        tree.file("old/nested/package.json", 10)
        tree.file("new/Cargo.toml", 200)
        tree.file("new/src/main.rs", 1, modified: 99)
        tree.file("node_modules/lib/package.json", 500)
        tree.file("notes/readme", 100)
        tree.file("other/Example.xcodeproj/project.pbxproj", 1)
        let found = OldProject.find(in: tree.done(), now: Date(timeIntervalSince1970: 90 * 86400))
        #expect(found.map { $0.node.name } == ["old", "other"])
        #expect(found.first?.node.size == 100)
        #expect(found.first?.git == .absent)
    }

    @Test func localGit() throws {
        let fx = try Fixture()
        func git(_ args: String...) throws {
            try #require(Git.run(fx.root, args) != nil)
        }
        func state() throws -> GitState? {
            let result = try fx.scan()
            return OldProject.find(in: result.root, now: .now.addingTimeInterval(100 * 86400)).first?.git
        }
        try git("init", "-b", "main")
        try fx.file("source", bytes: 42)
        #expect(try state() == .checked(dirty: true, localCommits: false))
        try git("add", "source")
        try git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "fixture")
        #expect(try state() == .checked(dirty: false, localCommits: true))
        try git("update-ref", "refs/remotes/origin/main", "HEAD")
        #expect(try state() == .checked(dirty: false, localCommits: false))
        try git("branch", "backup")
        try git("switch", "backup")
        try fx.file("source", bytes: 64)
        try git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-am", "local")
        try git("switch", "main")
        try fx.file("source", bytes: 123)
        #expect(try state() == .checked(dirty: true, localCommits: true))
        try git("config", "filter.demo.clean", "false")
        #expect(try state() == .unknown)
    }
}
