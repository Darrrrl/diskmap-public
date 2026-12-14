import CoreGraphics
import Testing
@testable import DiskmapCore

@Suite struct TreemapTests {
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)

    func ratio(_ r: CGRect) -> Double { Double(max(r.width, r.height) / min(r.width, r.height)) }

    @Test func squarifyFillsTheRectInProportion() {
        let sizes: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let rects = TreemapLayout.squarify(sizes, in: bounds)
        let area = Double(bounds.width * bounds.height)
        #expect(rects.count == sizes.count)
        for (size, rect) in zip(sizes, rects) {
            #expect(abs(Double(rect.width * rect.height) - size / 24 * area) < 1e-6)
            #expect(bounds.insetBy(dx: -1e-6, dy: -1e-6).contains(rect))
            #expect(ratio(rect) < 3)
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let overlap = rects[i].intersection(rects[j])
                #expect(overlap.isNull || overlap.width * overlap.height < 1e-6)
            }
        }
    }

    @Test func equalSizesBecomeNearlySquare() {
        let rects = TreemapLayout.squarify(Array(repeating: 1, count: 100), in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        #expect(rects.allSatisfy { ratio($0) < 1.5 })
    }

    @Test func squarifyHandlesNothingToShow() {
        #expect(TreemapLayout.squarify([], in: bounds).isEmpty)
        #expect(TreemapLayout.squarify([0, 0], in: bounds).allSatisfy { $0.size == .zero })
        #expect(TreemapLayout.squarify([1, 2], in: .zero).allSatisfy { $0.size == .zero })
    }

    @Test func childrenSitInsideTheirFolderBelowItsName() {
        let tree = Tree()
        tree.file("big/a.mov", 4_000)
        tree.file("big/inner/b.png", 2_000)
        tree.file("big/inner/c.png", 1_000)
        tree.file("loose.txt", 3_000)
        let layout = TreemapLayout(folder: tree.done(), in: bounds)

        var rects: [ObjectIdentifier: Tile] = [:]
        for tile in layout.tiles { if let node = tile.node { rects[ObjectIdentifier(node)] = tile } }
        #expect(rects.count == 6)
        for tile in layout.tiles {
            guard let node = tile.node, let parent = node.parent, let parentTile = rects[ObjectIdentifier(parent)] else { continue }
            #expect(parentTile.rect.contains(tile.rect))
            #expect(tile.depth == parentTile.depth + 1)
            if parentTile.hasHeader { #expect(tile.rect.minY >= parentTile.rect.minY + TreemapLayout.headerHeight - 1e-9) }
        }
        let big = try! #require(layout.tiles.first { $0.node?.name == "big" })
        #expect(big.hasHeader)
        #expect(big.depth == 0)
        #expect(layout.tiles.first { $0.node?.name == "a.mov" }?.category == .video)
    }

    @Test func tinyItemsMergeIntoOneBlock() {
        let tree = Tree()
        tree.file("huge.bin", 1_000_000)
        for i in 0..<500 { tree.file("tiny\(i)", 1) }
        let layout = TreemapLayout(folder: tree.done(), in: CGRect(x: 0, y: 0, width: 200, height: 200))
        let rest = layout.tiles.compactMap { tile -> (Int, Int64)? in
            if case .rest(let count, let size) = tile.content { (count, size) } else { nil }
        }
        #expect(rest.count == 1)
        #expect(rest.first?.0 == 500)
        #expect(rest.first?.1 == 500)
        #expect(layout.tiles.count == 2)
    }

    @Test func foldersTooSmallToOpenTakeTheirBiggestFileColor() throws {
        let tree = Tree()
        tree.file("huge.bin", 1_000_000)
        tree.file("small/photo.png", 1_500)
        tree.file("small/notes.txt", 500)
        tree.folder("empty")
        let layout = TreemapLayout(folder: tree.done(), in: CGRect(x: 0, y: 0, width: 200, height: 200))
        let small = try #require(layout.tiles.first { $0.node?.name == "small" })
        #expect(small.category == .image)
        #expect(!layout.tiles.contains { $0.node?.name == "photo.png" })
    }

    @Test func hitTestFindsTheDeepestTile() throws {
        let tree = Tree()
        tree.file("folder/file.txt", 5_000)
        tree.file("folder/other.txt", 5_000)
        tree.file("side.txt", 10_000)
        let layout = TreemapLayout(folder: tree.done(), in: bounds)
        let file = try #require(layout.tiles.first { $0.node?.name == "file.txt" })
        #expect(layout.tile(at: CGPoint(x: file.rect.midX, y: file.rect.midY))?.node?.name == "file.txt")
        let folder = try #require(layout.tiles.first { $0.node?.name == "folder" })
        #expect(layout.tile(at: CGPoint(x: folder.rect.midX, y: folder.rect.minY + 4))?.node?.name == "folder")
        #expect(layout.tile(at: CGPoint(x: -5, y: -5)) == nil)
    }

    @Test func hugeFoldersStayCheapToDraw() {
        let tree = Tree()
        for i in 0..<100_000 { tree.file("d\(i % 100)/e\(i % 37)/f\(i)", Int64(i % 977 + 1)) }
        let layout = TreemapLayout(folder: tree.done(), in: bounds)
        #expect(layout.tiles.count <= Int(bounds.width * bounds.height / TreemapLayout.minimumArea))
        #expect(layout.tiles.count > 100)
    }

    @Test func filesAreSortedIntoColorCategories() {
        let expected: [String: FileCategory] = [
            "mp4": .video, "mov": .video, "mp3": .audio, "png": .image, "heic": .image, "zip": .archive,
            "dmg": .archive, "swift": .code, "py": .code, "pdf": .document, "txt": .document,
            "": .other, "zzunknown": .other,
        ]
        for (ext, category) in expected { #expect(FileCategory.of(extension: ext) == category, "\(ext)") }
    }
}
