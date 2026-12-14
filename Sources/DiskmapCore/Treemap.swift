import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// One rectangle of the map. Coordinates are y-down, as in SwiftUI.
public struct Tile: Sendable {
    public enum Content: Sendable {
        case node(Node)
        /// Items too small to draw one by one, shown as one block.
        case rest(count: Int, size: Int64)
    }

    public let content: Content
    public let rect: CGRect
    /// 0 for the children of the folder being shown.
    public let depth: Int
    /// Folders big enough to show their name in a strip at the top.
    public let hasHeader: Bool
    /// Files, and folders too small to show their contents (taken from their biggest file). nil for open folders.
    public let category: FileCategory?

    public var node: Node? {
        if case .node(let node) = content { node } else { nil }
    }

    public var size: Int64 {
        switch content {
        case .node(let node): node.size
        case .rest(_, let size): size
        }
    }
}

/// A nested squarified treemap of one folder's contents.
// shortcut: @unchecked because it is never mutated after init; the nodes it holds are read-only after the scan.
public final class TreemapLayout: @unchecked Sendable {
    public static let headerHeight: CGFloat = 16
    public static let padding: CGFloat = 2
    /// Items that would get less area than this (in points²) are merged into one "rest" block.
    public static let minimumArea: CGFloat = 36

    public let folder: Node
    public let bounds: CGRect
    /// Parents come before their children, so drawing in order paints children on top.
    public let tiles: [Tile]

    public init(folder: Node, in bounds: CGRect) {
        self.folder = folder
        self.bounds = bounds
        var builder = Builder()
        builder.addChildren(of: folder, in: bounds, depth: 0)
        tiles = builder.tiles
    }

    /// The deepest tile under the point.
    public func tile(at point: CGPoint) -> Tile? {
        tiles.last { $0.rect.contains(point) }
    }

    /// Splits `rect` into rectangles whose areas are proportional to `sizes`, keeping them close to square.
    /// Works best with sizes sorted largest first. Sizes must not be negative.
    public static func squarify(_ sizes: [Double], in rect: CGRect) -> [CGRect] {
        let total = sizes.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else {
            return sizes.map { _ in CGRect(origin: rect.origin, size: .zero) }
        }
        let scale = Double(rect.width * rect.height) / total
        let areas = sizes.map { $0 * scale }
        var rects: [CGRect] = []
        rects.reserveCapacity(areas.count)
        var free = rect
        var start = 0
        while start < areas.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { // only rounding leftovers remain
                rects += Array(repeating: CGRect(origin: free.origin, size: .zero), count: areas.count - start)
                break
            }
            // Grow the row while that makes its worst rectangle more square.
            var end = start + 1
            var sum = areas[start], low = areas[start], high = areas[start]
            var worst = worstRatio(sum: sum, low: low, high: high, side: side)
            while end < areas.count {
                let next = areas[end]
                let candidate = worstRatio(sum: sum + next, low: min(low, next), high: max(high, next), side: side)
                if candidate > worst { break }
                worst = candidate
                sum += next
                low = min(low, next)
                high = max(high, next)
                end += 1
            }
            // Lay the row along the shorter side of the free space.
            if free.width >= free.height {
                let width = sum / Double(free.height)
                var y = Double(free.minY)
                for area in areas[start..<end] {
                    let height = area / width
                    rects.append(CGRect(x: Double(free.minX), y: y, width: width, height: height))
                    y += height
                }
                free = CGRect(x: free.minX + width, y: free.minY, width: max(free.width - width, 0), height: free.height)
            } else {
                let height = sum / Double(free.width)
                var x = Double(free.minX)
                for area in areas[start..<end] {
                    let width = area / height
                    rects.append(CGRect(x: x, y: Double(free.minY), width: width, height: height))
                    x += width
                }
                free = CGRect(x: free.minX, y: free.minY + height, width: free.width, height: max(free.height - height, 0))
            }
            start = end
        }
        return rects
    }

    /// The largest long-side/short-side ratio among a row's rectangles.
    private static func worstRatio(sum: Double, low: Double, high: Double, side: Double) -> Double {
        let sum2 = sum * sum, side2 = side * side
        return max(side2 * high / sum2, sum2 / (side2 * low))
    }

    private struct Builder {
        var tiles: [Tile] = []
        var categories: [String: FileCategory] = [:]

        mutating func addChildren(of folder: Node, in rect: CGRect, depth: Int) {
            guard folder.size > 0, rect.width * rect.height >= TreemapLayout.minimumArea else { return }
            let scale = rect.width * rect.height / CGFloat(folder.size)
            var shown: [Node] = []
            var shownSize: Int64 = 0
            for child in folder.children { // largest first
                if CGFloat(child.size) * scale < TreemapLayout.minimumArea { break }
                shown.append(child)
                shownSize += child.size
            }
            let restSize = folder.size - shownSize
            var sizes = shown.map { Double($0.size) }
            if restSize > 0 { sizes.append(Double(restSize)) }
            let rects = TreemapLayout.squarify(sizes, in: rect)
            for (child, childRect) in zip(shown, rects) {
                add(child, in: childRect, depth: depth)
            }
            if restSize > 0 {
                tiles.append(Tile(content: .rest(count: folder.children.count - shown.count, size: restSize),
                                  rect: rects[rects.count - 1], depth: depth, hasHeader: false, category: nil))
            }
        }

        mutating func add(_ node: Node, in rect: CGRect, depth: Int) {
            let isFolder = node.kind == .directory
            let header = isFolder && rect.width >= 60 && rect.height >= 40
            tiles.append(Tile(content: .node(node), rect: rect, depth: depth, hasHeader: header,
                              category: isFolder ? nil : category(of: node.name)))
            guard isFolder else { return }
            var inner = rect.insetBy(dx: TreemapLayout.padding, dy: TreemapLayout.padding)
            if header {
                inner.origin.y += TreemapLayout.headerHeight - TreemapLayout.padding
                inner.size.height -= TreemapLayout.headerHeight - TreemapLayout.padding
            }
            let index = tiles.count - 1
            if inner.width > 0, inner.height > 0 { addChildren(of: node, in: inner, depth: depth + 1) }
            if tiles.count == index + 1, let biggest = biggestFile(in: node) { // nothing inside fit
                tiles[index] = Tile(content: .node(node), rect: rect, depth: depth, hasHeader: false, category: category(of: biggest.name))
            }
        }

        /// Children are sorted largest first, so follow the first child down.
        func biggestFile(in folder: Node) -> Node? {
            var node = folder
            while node.kind == .directory, let first = node.children.first { node = first }
            return node.kind == .directory ? nil : node
        }

        mutating func category(of name: String) -> FileCategory {
            let ext = (name as NSString).pathExtension.lowercased()
            if let known = categories[ext] { return known }
            let found = FileCategory.of(extension: ext)
            categories[ext] = found
            return found
        }
    }
}

/// What a file is, for coloring the map.
public enum FileCategory: CaseIterable, Sendable {
    case video, audio, image, archive, code, app, document, other

    public static func of(extension ext: String) -> FileCategory {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return .code }
        if type.conforms(to: .executable) || type.conforms(to: .application) { return .app }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .compositeContent) { return .document }
        return .other
    }
}
