import Darwin
import Foundation
import Testing
@testable import DiskmapCore

/// A throwaway folder under the temp directory. Tests never touch anything else.
final class Fixture {
    let root: String
    let block: Int64

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "diskmap-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        var fs = statfs()
        statfs(root, &fs)
        block = Int64(fs.f_bsize)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ relative: String) -> String { root + "/" + relative }

    /// Bytes a file of this length takes on disk.
    func onDisk(_ length: Int) -> Int64 { (Int64(length) + block - 1) / block * block }

    @discardableResult
    func file(_ relative: String, bytes: Int, modified: Int? = nil) throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: URL(fileURLWithPath: full))
        if let modified { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(modified))], ofItemAtPath: full) }
        return full
    }

    func folder(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    func scan(threads: Int = Scanner.defaultThreads) throws -> ScanResult {
        try Scanner.scan(path: root, threads: threads)
    }
}

extension Node {
    func at(_ relative: String) -> Node? {
        relative.split(separator: "/").reduce(self as Node?) { $0?.child(named: String($1)) }
    }
}

@Suite struct ScannerTests {
    @Test func sizesAddUpExactly() throws {
        let fx = try Fixture()
        try fx.file("a/one", bytes: 10_000)
        try fx.file("a/b/two", bytes: 5_000)
        try fx.file("a/b/c/three", bytes: 1)
        try fx.file("empty", bytes: 0)
        try fx.folder("nothing")

        let result = try fx.scan()
        let root = result.root
        #expect(root.size == fx.onDisk(10_000) + fx.onDisk(5_000) + fx.onDisk(1))
        #expect(root.logicalSize == 15_001)
        #expect(root.at("a/b")?.size == fx.onDisk(5_000) + fx.onDisk(1))
        #expect(root.at("a/b/c/three")?.logicalSize == 1)
        #expect(root.at("empty")?.size == 0)
        #expect(root.at("nothing")?.kind == .directory)
        #expect(result.fileCount == 4)
        #expect(result.errors.isEmpty)
        #expect(root.children.map(\.name) == ["a", "empty", "nothing"]) // largest first, then by name
        #expect(root.at("a/b/two")?.path == fx.path("a/b/two"))
    }

    @Test func hardLinksCountOnce() throws {
        let fx = try Fixture()
        let original = try fx.file("x/big", bytes: 100_000)
        try fx.folder("y")
        #expect(link(original, fx.path("y/link")) == 0)

        let root = try fx.scan().root
        #expect(root.size == fx.onDisk(100_000))
        #expect(root.at("x/big")?.size == fx.onDisk(100_000)) // first path keeps the size
        #expect(root.at("y/link")?.size == 0)
        #expect(root.at("y/link")?.flags.contains(.hardLink) == true)
        #expect(root.at("x/big")?.flags.contains(.hardLink) == true)
    }

    @Test func clonesCountSharedBlocksOnce() throws {
        let fx = try Fixture()
        let original = try fx.file("original", bytes: 200_000)
        #expect(clonefile(original, fx.path("copy"), 0) == 0)
        #expect(clonefile(original, fx.path("edited"), 0) == 0)
        // Overwrite one block of one copy. APFS then gives it a new clone ID, so it is counted in full (see the shortcut in countShared).
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("edited")))
        try handle.write(contentsOf: Data(repeating: 0xFF, count: Int(fx.block)))
        try handle.synchronize()
        try handle.close()

        let root = try fx.scan().root
        #expect(root.size == 2 * fx.onDisk(200_000))
        #expect(root.at("copy")?.size == fx.onDisk(200_000)) // "copy" sorts before "original", so it carries the shared blocks
        #expect(root.at("original")?.size == 0)
        #expect(root.at("edited")?.size == fx.onDisk(200_000))
        #expect(root.children.allSatisfy { $0.flags.contains(.clone) })
        #expect(root.logicalSize == 600_000)
    }

    @Test func symlinksAreNotFollowed() throws {
        let fx = try Fixture()
        let outside = try Fixture()
        let big = try outside.file("big", bytes: 500_000)
        try fx.file("small", bytes: 100)
        #expect(symlink(big, fx.path("to-big")) == 0)
        #expect(symlink(".", fx.path("loop")) == 0)
        #expect(symlink(fx.root, fx.path("to-root")) == 0)

        let result = try fx.scan()
        #expect(result.root.size == fx.onDisk(100))
        #expect(result.root.at("loop")?.kind == .symlink)
        #expect(result.root.at("to-big")?.children.isEmpty == true)
        #expect(result.fileCount == 4)
    }

    @Test func unreadableFoldersAreReportedAndSkipped() throws {
        let fx = try Fixture()
        try fx.file("open/a", bytes: 8_000)
        try fx.file("locked/secret", bytes: 50_000)
        #expect(chmod(fx.path("locked"), 0) == 0)
        defer { chmod(fx.path("locked"), 0o755) } // so the fixture can be removed

        let result = try fx.scan()
        #expect(result.root.size == fx.onDisk(8_000))
        #expect(result.root.at("locked")?.flags.contains(.unreadable) == true)
        #expect(result.errors == [ScanError(path: fx.path("locked"), code: EACCES)])
    }

    @Test func cloudOnlyAndOtherVolumesAreNotEntered() {
        #expect(Scanner.classify(fileFlags: UInt32(SF_DATALESS), mountStatus: 0) == .cloudOnly)
        #expect(Scanner.classify(fileFlags: 0, mountStatus: UInt32(DIR_MNTSTATUS_MNTPOINT)) == .otherVolume)
        #expect(Scanner.classify(fileFlags: 0, mountStatus: UInt32(DIR_MNTSTATUS_TRIGGER)) == .otherVolume)
        #expect(Scanner.classify(fileFlags: UInt32(UF_HIDDEN), mountStatus: 0) == [])
        for flags: NodeFlags in [.cloudOnly, .otherVolume, .unreadable] {
            #expect(!Scanner.shouldEnter(Node(name: "x", parent: nil, kind: .directory, flags: flags)))
        }
        #expect(Scanner.shouldEnter(Node(name: "x", parent: nil, kind: .directory, flags: [.hardLink])))
        #expect(!Scanner.shouldEnter(Node(name: "x", parent: nil, kind: .symlink)))
    }

    @Test func newestChangeRollsUp() throws {
        let fx = try Fixture()
        try fx.file("old/file", bytes: 10, modified: 1_000_000_000)
        try fx.file("mixed/deep/new", bytes: 10, modified: 1_900_000_000)
        try fx.file("mixed/old", bytes: 10, modified: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: fx.path("old"))

        let root = try fx.scan().root
        #expect(root.at("old")?.lastModified == 1_000_000_000)
        #expect(root.at("mixed")?.lastModified == 1_900_000_000)
        #expect(root.at("mixed/old")?.lastModified == 1_000_000_000)
    }

    @Test func parallelScanMatchesExpectedTotals() throws {
        let fx = try Fixture()
        var expected: Int64 = 0
        var rng = SystemRandomNumberGenerator()
        for i in 0..<1_500 {
            let bytes = Int.random(in: 0...20_000, using: &rng)
            try fx.file("d\(i % 7)/e\(i % 13)/f\(i % 3)/file\(i)", bytes: bytes)
            expected += bytes == 0 ? 0 : fx.onDisk(bytes)
        }
        for threads in [1, 2, 8] {
            let result = try fx.scan(threads: threads)
            #expect(result.root.size == expected)
            #expect(result.fileCount == 1_500)
        }
    }

    @Test func unusualNamesSurvive() throws {
        let fx = try Fixture()
        let names = ["naïve 🗂.txt", "line\nbreak", " spaced ", "日本語", String(repeating: "x", count: 255)]
        for name in names { try fx.file("n/" + name, bytes: 1) }
        let result = try fx.scan()
        let folder = try #require(result.root.at("n"))
        withExtendedLifetime(result) {
            #expect(Set(folder.children.map(\.name)) == Set(names))
            for child in folder.children { #expect(FileManager.default.fileExists(atPath: child.path)) }
        }
    }

    @Test func rootCanBeAFileOrMissing() throws {
        let fx = try Fixture()
        let file = try fx.file("single", bytes: 9_000)
        let result = try Scanner.scan(path: file)
        #expect(result.root.size == fx.onDisk(9_000))
        #expect(result.root.kind == .file)
        #expect(throws: POSIXError.self) { try Scanner.scan(path: fx.path("missing")) }
    }
}

@Suite struct ScanProgressTests {
    @Test func progressMatchesTheResult() throws {
        let fx = try Fixture()
        for i in 0..<300 { try fx.file("p\(i % 9)/f\(i)", bytes: 100) }
        let progress = ScanProgress()
        let result = try Scanner.scan(path: fx.root, progress: progress)
        #expect(progress.fileCount == result.fileCount)
        #expect(progress.bytesFound == result.root.size)
    }

    @Test func cancelStopsTheScan() throws {
        let fx = try Fixture()
        try fx.file("a/b", bytes: 10)
        let progress = ScanProgress()
        progress.cancel()
        #expect(throws: CancellationError.self) { try Scanner.scan(path: fx.root, progress: progress) }
    }
}
