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

    @Test func toolStoresAreNotProjects() {
        let tree = Tree("/Users/demo")
        tree.file(".cargo/registry/src/index/serde-1.0.0/Cargo.toml", 1)
        tree.file(".rustup/toolchains/stable/lib/rustlib/src/rust/library/core/Cargo.toml", 1)
        tree.file(".vscode/extensions/ms-python.python-2026.1.0/package.json", 1)
        tree.file("miniconda3/lib/python3.13/site-packages/pandas/pyproject.toml", 1)
        tree.file("go/pkg/mod/github.com/demo/lib@v1.0.0/go.mod", 1)
        tree.file("Library/Application Support/Editor/plugin/package.json", 1)
        tree.file("Library/Mobile Documents/com~apple~CloudDocs/cloud-app/Package.swift", 1)
        tree.file("Library/CloudStorage/Dropbox/site/Package.swift", 1)
        tree.file("code/app/Cargo.toml", 1)
        let found = OldProject.find(in: tree.done(), now: Date(timeIntervalSince1970: 90 * 86400))
        #expect(Set(found.map(\.node.name)) == ["cloud-app", "app", "site"])
    }

    @Test func libraryScanRootIsStillSearched() {
        let tree = Tree("/Users/demo/Library")
        tree.file("Application Support/Tool/Package.swift", 1)
        let found = OldProject.find(in: tree.done(), now: Date(timeIntervalSince1970: 90 * 86400))
        #expect(found.map(\.node.name) == ["Tool"])
    }

    @Test func hiddenScanRootIsStillSearched() {
        let tree = Tree("/Users/demo/.config")
        tree.file("nvim/Package.swift", 1)
        let found = OldProject.find(in: tree.done(), now: Date(timeIntervalSince1970: 90 * 86400))
        #expect(found.map(\.node.name) == ["nvim"])
    }
}
