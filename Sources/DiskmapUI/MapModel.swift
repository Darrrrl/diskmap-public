import CoreGraphics
import DiskmapCore
import Foundation
import Observation

/// Everything the window shows. Holding `result` keeps the whole scanned tree alive.
@MainActor @Observable
public final class MapModel {
    public private(set) var result: ScanResult?
    /// The folder the map shows.
    public private(set) var folder: Node?
    public private(set) var selection: Node?
    public private(set) var hovered: Tile?
    public private(set) var progress: ScanProgress?
    public private(set) var scanStarted = Date.now
    public private(set) var scanPath: String?
    public var failure: String?
    public var query = SearchQuery()
    public private(set) var found = SearchResult.empty

    @ObservationIgnored private var cachedLayout: TreemapLayout?

    private(set) var busy = false
    private(set) var history: [[Receipt]] = []
    var cleanupError: String?
    private let cleanup: Cleanup

    public init() { cleanup = Cleanup() }
    init(cleanup: Cleanup) { self.cleanup = cleanup }

    func move(_ items: [JunkItem], in scan: ScanResult) {
        guard !busy, progress == nil, result?.root === scan.root, !items.isEmpty else { return }
        busy = true
        Task {
            let report = await cleanup.move(items)
            finish(report, path: scan.root.path)
        }
    }

    func undoCleanup() {
        guard !busy, progress == nil, let batch = history.popLast() else { return }
        busy = true
        Task {
            let report = await cleanup.undo(batch)
            finish(report, path: result?.root.path)
        }
    }

    private func finish(_ report: CleanupReport, path: String?) {
        if !report.receipts.isEmpty { history.append(report.receipts) }
        busy = false
        if !report.errors.isEmpty { cleanupError = report.errors.joined(separator: "\n") }
        if let path { scan(path) }
    }

    /// Scans off the main thread; the window keeps working and shows live counts.
    public func scan(_ path: String) {
        guard !busy else { return }
        progress?.cancel()
        let progress = ScanProgress()
        self.progress = progress
        scanPath = path
        scanStarted = .now
        failure = nil
        Task {
            do {
                let result = try await Self.scanInBackground(path, progress)
                guard self.progress === progress else { return } // replaced by a newer scan
                show(result)
            } catch {
                guard self.progress === progress else { return }
                self.progress = nil
                if !(error is CancellationError) { failure = "Couldn't scan \(path): \(error.localizedDescription)" }
            }
        }
    }

    public func rescan() {
        if let scanPath { scan(scanPath) }
    }

    public func cancelScan() {
        progress?.cancel()
        progress = nil
    }

    /// Folders open in the map; files get selected.
    public func open(_ tile: Tile?) {
        guard let node = tile?.node else { return }
        if node.kind == .directory, !node.children.isEmpty { show(folder: node) } else { selection = node }
    }

    public func show(folder: Node) {
        self.folder = folder
        selection = nil
        hovered = nil
    }

    /// Opens the item's folder in the map and selects it.
    public func reveal(_ node: Node) {
        if let parent = node.parent, parent !== folder { show(folder: parent) }
        selection = node
    }

    public func hover(_ tile: Tile?) {
        if tile?.rect != hovered?.rect { hovered = tile }
    }

    /// Reuses the last layout while the folder and size are unchanged.
    public func layout(for folder: Node, size: CGSize) -> TreemapLayout {
        if let cachedLayout, cachedLayout.folder === folder, cachedLayout.bounds.size == size { return cachedLayout }
        let layout = TreemapLayout(folder: folder, in: CGRect(origin: .zero, size: size))
        cachedLayout = layout
        return layout
    }

    /// Runs the search for the current folder and query, after a short pause for typing.
    public func refreshSearch(limit: Int = 500) async {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, let result, let folder else { return found = .empty }
        let found = await Self.search(query, in: folder, keeping: result, limit: max(1, min(1000, limit)))
        if !Task.isCancelled { self.found = found }
    }

    private func show(_ result: ScanResult) {
        hovered = nil
        selection = nil
        found = .empty
        self.result = result
        folder = result.root
        progress = nil
    }

    @concurrent nonisolated private static func scanInBackground(_ path: String, _ progress: ScanProgress) async throws -> ScanResult {
        try Scanner.scan(path: path, progress: progress)
    }

    @concurrent nonisolated private static func search(_ query: SearchQuery, in folder: Node, keeping result: ScanResult, limit: Int) async -> SearchResult {
        withExtendedLifetime(result) { Search.run(query, in: folder, limit: limit) }
    }
}
