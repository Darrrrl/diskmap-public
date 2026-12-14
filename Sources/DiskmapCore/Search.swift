import Foundation

/// Search and filters for finding big and old items inside a folder.
public struct SearchQuery: Hashable, Sendable {
    public enum Show: Hashable, Sendable, CaseIterable { case files, folders, both }

    /// Part of the name; ignores case and accents. Empty matches everything.
    public var text = ""
    public var show = Show.files
    public var minimumSize: Int64 = 0
    /// Only items unchanged for at least this long. Folders count as changed when anything inside changed.
    public var unchangedFor: TimeInterval?

    public init() {}
}

public struct SearchResult: Sendable {
    /// Largest first, at most the limit.
    public let nodes: [Node]
    /// All matches, including those past the limit.
    public let total: Int

    public static let empty = SearchResult(nodes: [], total: 0)
}

public enum Search {
    /// Everything inside `folder` (not the folder itself) that matches. Returns `.empty` early if the task is cancelled.
    public static func run(_ query: SearchQuery, in folder: Node, now: Date = .now, limit: Int = 500) -> SearchResult {
        let cutoff = query.unchangedFor.map { Int64(now.timeIntervalSince1970 - $0) }
        let text = query.text.trimmingCharacters(in: .whitespaces)
        var matches: [Node] = []
        var stack = folder.children
        var visited = 0
        while let node = stack.popLast() {
            visited += 1
            if visited % 8192 == 0, Task.isCancelled { return .empty }
            if node.size < query.minimumSize { continue } // nothing inside a folder is bigger than the folder
            let isFolder = node.kind == .directory
            if isFolder { stack += node.children }
            switch query.show {
            case .files where isFolder, .folders where !isFolder: continue
            default: break
            }
            if let cutoff, node.lastModified > cutoff { continue }
            if !text.isEmpty, node.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) == nil { continue }
            matches.append(node)
        }
        matches.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
        return SearchResult(nodes: Array(matches.prefix(limit)), total: matches.count)
    }
}
