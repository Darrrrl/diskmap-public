@testable import DiskmapCore

/// Builds an in-memory tree for tests that need no real files.
final class Tree {
    let root: Node

    init(_ name: String = "/demo") {
        root = Node(name: name, parent: nil, kind: .directory)
    }

    @discardableResult
    func folder(_ path: String) -> Node {
        path.split(separator: "/").reduce(root) { parent, part in
            if let existing = parent.child(named: String(part)) { return existing }
            let made = Node(name: String(part), parent: parent, kind: .directory)
            parent.children.append(made)
            return made
        }
    }

    @discardableResult
    func file(_ path: String, _ size: Int64, modified: Int64 = 0) -> Node {
        let parts = path.split(separator: "/")
        let parent = folder(parts.dropLast().joined(separator: "/"))
        let made = Node(name: String(parts.last!), parent: parent, kind: .file, size: size, logicalSize: size, lastModified: modified)
        parent.children.append(made)
        return made
    }

    /// Adds up sizes and sorts, as a scan does.
    func done() -> Node {
        Scanner.total(root)
        return root
    }
}
