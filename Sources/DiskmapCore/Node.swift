public enum Kind: UInt8, Sendable {
    case file, directory, symlink, other
}

public struct NodeFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// iCloud placeholder: the data is not on this Mac. Folders like this are not entered.
    public static let cloudOnly = NodeFlags(rawValue: 1 << 0)
    /// One of several names for the same file. Counted once, under the first path.
    public static let hardLink = NodeFlags(rawValue: 1 << 1)
    /// May share disk blocks with an APFS copy; trashing it can free less than its size.
    public static let clone = NodeFlags(rawValue: 1 << 2)
    /// Could not be read (permissions, Full Disk Access). Its contents are missing from the totals.
    public static let unreadable = NodeFlags(rawValue: 1 << 3)
    /// Mount point of another volume. Not entered.
    public static let otherVolume = NodeFlags(rawValue: 1 << 4)
}

/// One file or folder in a scan.
// shortcut: @unchecked because each folder's fields are written only by the one worker reading it, and the whole tree is read-only once scan() returns.
public final class Node: @unchecked Sendable {
    /// File name; for the scan root, its full path.
    public let name: String
    /// nil for the scan root, and once the scan result (which owns the tree) is released.
    public private(set) weak var parent: Node?
    public let kind: Kind
    var fileID: UInt64 = 0
    var device: Int32 = 0
    public internal(set) var flags: NodeFlags
    /// Bytes used on disk, counting hard links and APFS clones once. Folders: the sum of their contents.
    public internal(set) var size: Int64
    /// File length in bytes; iCloud-only files have a length but use no space here. Folders: the sum.
    public internal(set) var logicalSize: Int64
    /// Seconds since 1970. Folders: the newest change anywhere inside, including the folder itself.
    public internal(set) var lastModified: Int64
    /// Largest first, once the scan is done.
    public internal(set) var children: [Node] = []

    init(name: String, parent: Node?, kind: Kind, flags: NodeFlags = [], size: Int64 = 0, logicalSize: Int64 = 0, lastModified: Int64 = 0) {
        self.name = name
        self.parent = parent
        self.kind = kind
        self.flags = flags
        self.size = size
        self.logicalSize = logicalSize
        self.lastModified = lastModified
    }

    /// Folders from the scan root down to this node, root first.
    public var ancestors: [Node] {
        var chain: [Node] = []
        var next = parent
        while let node = next {
            chain.append(node)
            next = node.parent
        }
        return chain.reversed()
    }

    public var path: String {
        guard let parent else { return name }
        let base = parent.path
        return base.hasSuffix("/") ? base + name : base + "/" + name
    }

    public func child(named name: String) -> Node? {
        children.first { $0.name == name }
    }
}

/// Identity is the object itself; `id` comes free for classes.
extension Node: Identifiable {}
