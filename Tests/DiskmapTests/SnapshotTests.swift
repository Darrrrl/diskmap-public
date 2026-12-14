import AppKit
import SwiftUI
import Testing
@testable import DiskmapCore
@testable import DiskmapUI

/// Renders the map of a fixed in-memory tree and compares it with the PNGs in Snapshots/.
/// A missing reference is recorded and the test fails once; set DISKMAP_RECORD=1 to re-record after a deliberate change.
@MainActor @Suite struct SnapshotTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Snapshots")
    static let size = CGSize(width: 720, height: 450)

    static func home() -> Node {
        let tree = Tree("/Users/demo")
        let mb: Int64 = 1_000_000
        tree.file("Movies/Trip to Lisbon.mov", 4_200 * mb)
        tree.file("Movies/Screen Recording.mp4", 1_100 * mb)
        for i in 1...14 { tree.file("Music/Album/Track \(i).mp3", Int64(6 + i % 5) * mb) }
        for i in 1...60 { tree.file("Pictures/2026/IMG_\(1000 + i).heic", Int64(2 + i % 4) * mb) }
        for i in 1...120 { tree.file("Developer/shop/node_modules/package-\(i)/index.js", Int64(i * 37 % 900 + 50) * 10_000) }
        tree.file("Developer/shop/src/App.swift", 2 * mb)
        tree.file("Developer/engine/target/debug/engine", 640 * mb)
        tree.file("Downloads/Installer.dmg", 900 * mb)
        tree.file("Downloads/Backup.zip", 310 * mb)
        tree.file("Downloads/Manual.pdf", 24 * mb)
        for i in 1...400 { tree.file("Downloads/misc/note-\(i).txt", 4_000) }
        tree.file("Library/Caches/browser/cache.db", 450 * mb)
        tree.file("Library/Application Support/Editor/state.bin", 120 * mb)
        return tree.done()
    }

    @Test(arguments: ["light", "dark"])
    func treemap(_ appearance: String) throws {
        let scheme: ColorScheme = appearance == "dark" ? .dark : .light
        let layout = TreemapLayout(folder: Self.home(), in: CGRect(origin: .zero, size: Self.size))
        let view = TreemapCanvas(layout: layout, scheme: scheme)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(scheme == .dark ? Color(white: 0.1) : .white)
        try expectSnapshot(of: view, named: "treemap-\(appearance)")
    }

    private func expectSnapshot(of view: some View, named name: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let reference = Self.folder.appending(path: "\(name).png")
        if ProcessInfo.processInfo.environment["DISKMAP_RECORD"] != nil || !FileManager.default.fileExists(atPath: reference.path) {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try png.write(to: reference)
            Issue.record("Recorded \(name).png. Look at it, then run the tests again.")
            return
        }
        let expected = try #require(NSBitmapImageRep(data: Data(contentsOf: reference))?.cgImage)
        let changed = Self.changedFraction(image, expected)
        if changed > 0.002 {
            let actual = FileManager.default.temporaryDirectory.appending(path: "\(name)-actual.png")
            try png.write(to: actual)
            Issue.record("\(name) changed in \(String(format: "%.2f", changed * 100))% of pixels. New image: \(actual.path)")
        }
    }

    /// Share of pixels that differ visibly (any channel by more than 16 of 255). 1 if the sizes differ.
    static func changedFraction(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 1 }
        let pa = rgba(a), pb = rgba(b)
        var changed = 0
        for pixel in stride(from: 0, to: pa.count, by: 4) {
            for channel in 0..<4 where abs(Int(pa[pixel + channel]) - Int(pb[pixel + channel])) > 16 {
                changed += 1
                break
            }
        }
        return Double(changed) / Double(a.width * a.height)
    }

    static func rgba(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
